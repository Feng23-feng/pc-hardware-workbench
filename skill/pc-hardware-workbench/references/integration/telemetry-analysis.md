# Telemetry analysis

For text from confirmed PresentMon frame-time CSVs alone, use
[presentmon-frame-time.md](presentmon-frame-time.md) instead, even for multiple streams.
Use this guide for other raw telemetry, mixed sources or uncertain input type. For run tables see below. Analysis does not launch monitoring software, install drivers, request elevation, initiate network access, or change hardware settings. UNC paths, mapped network drives, and Windows offline/cloud-placeholder files are rejected so the analyzer does not initiate remote reads or cloud hydration.

For a text-only summary where no visual relationship or artifact is requested,
do not read `chart-delivery.md` or create a chart. Load that reference only when
choosing a chart deliverable is part of the current decision.

## Reuse a completed analysis

Use the matching analyzer for raw samples. For event joins align clocks and
check counterexamples, not one sensor summary per file. Respect file guards.
Read known UTF-8 notes explicitly as UTF-8. Recheck decoding only on error
or corruption. Reuse host/policy checks only within an unchanged session.

When the analyzer exits successfully and the requested metric exists with an
acceptable window, unit, and source binding, treat that result as authoritative
for the current question. Do not reopen the CSV or manually recompute the same
metric merely to confirm it.

Return to the source only when evidence can change the answer:

- the facade status is `partial`, or the analyzer reports a parsing, sampling,
  normalization, or scope warning relevant to the requested metric;
- the requested metric is absent, has no usable samples, or is ambiguous;
- units, source identity, selected rows, or another supplied evidence source
  conflict;
- the analyzer failed or the user explicitly requests a row-level audit.

In those cases, inspect only the relevant header, warning, rows, or time window.
Do not turn a targeted verification into a second ad hoc calculation of the
whole file. A successful summary is not proof of hardware stability.

If the requested answer includes an extremum timestamp or another field omitted
from the summary, inspect only the timestamp/value columns needed to pair it with
the already calculated result. Do not recompute the full metric distribution.

Check Metrics (SourceColumn, Samples), Sampling, Window and Warnings.
A global mean cannot answer per-stage questions. Compute only missing
groups from authorized data, accounting for unequal valid sample counts.

For a threshold request use the direct analyzer in one pass, e.g.
`-Format Json -CompactJson -HideFileName -ThresholdMetric "GPU power (W)" -ThresholdOperator gt -ThresholdValue 400`.
Use the requested number in the metric's unit. Operators are gt, ge, lt, le.
Read `Metrics[].Threshold.Count` for the exact matching label, checking
SourceColumn, unit, warnings and window. This counts the unrounded valid
values used for the mean. Never substitute raw rows, chart points or a
second parser. If unsupported, report the missing metric.

Use stdout when writes are unavailable. PCWB requires authorized run-directory
writes and does not accept the direct scripts' threshold or stream selectors.
See [pcwb-cli.md](pcwb-cli.md) only for supported wrapper tasks.

## Run summaries

This optional benchmark format is `run-summary-v1`. It is not a generic CSV
importer. Confirm the supplied format or use the reader once to check a
declared per-run benchmark export. In the designated attachment folder run
`pwsh -NoProfile -File "<skill>\scripts\read-run-summary.ps1" -FileName "<attachment.csv>"`.
Use only a successful JSON result with SchemaVersion `run-summary-v1` and
ReaderVersion `1.0.0`. If unsupported, ask for the minimum redacted rows
pasted as text with group, units, workload and changed conditions. Compute
only requested arithmetic from that text. Never open the rejected file
elsewhere or invent missing settings. Preserve uncertainty about comparability.

Only the user's designated local CSV basename in the attachment directory is
eligible. Keep the working directory fixed. Use the run reader in SKILL.md
only for group arithmetic on a confirmed single device. Require complete
unquoted UTF-8 comma rows (ASCII fields, optional BOM, 64 KiB, 200 rows).
The exact columns in any order are
`run,profile,scene,resolution,upscaling,frame_generation,seconds,avg_fps,avg_board_power_W`.
Use unique positive run numbers, decimal points and explicit units as shown.
Group and scene numbers denote first appearance, not device identity or
chronology. Only literal A/B labels are echoed. Confirm unknown mappings.
Keep the source SHA-256 and byte count with the analysis. Do not echo file
paths or raw identifiers. Compare like workloads and flag confounders.
Profiles and scenes use simple ASCII labels. Resolution is WIDTHxHEIGHT,
frame generation is On/Off, seconds a positive integer, FPS and board watts
nonnegative decimals. Upscaling accepts Off, Native, Quality, Balanced,
Performance, Ultra Performance or Ultra Quality. No free-form extra columns.
On invalid, missing or mixed input request clarification or redacted text.
Never reinterpret rejected input through another reader. Raw telemetry,
transient events and sampling quality require the matching log analyzer.
A summary cannot establish stability or authorize a change.

## Raw logs

For a running local LHM source read [lhm-adapter.md](lhm-adapter.md); for a
frame-time CSV read [presentmon-frame-time.md](presentmon-frame-time.md)
and check stream scope before choosing `scripts/analyze-presentmon.ps1`.

## Confirm the record exists

Before asking for a path, confirm that the user has monitoring software and an exported record:

- **software and record available:** continue to file analysis;
- **software installed, no record yet:** teach Sensors-only logging and the export steps before returning to analysis;
- **no monitoring software:** provide the official HWiNFO download page, then the recording steps;
- **user cancels:** state that no file was analyzed and keep the original goal or offer another option.
- **When teaching a first capture:** Use the current official HWiNFO download
  page and Sensors-only recording steps. Preserve the official-source,
  signature, no-repack, and no-cloud-mirror rules. The detailed card labels,
  mirror order, and advertisement names in `references/tuning/tools.md` were
  observed at a point in time: use those specifics only when the user asks for
  download-page help and the current page still matches. Otherwise follow the
  current labels. Always warn that a raw HWiNFO CSV may carry appended device
  metadata before external sharing.

Do not open with an unexplained file picker or assume that every user already has a monitoring tool.

## Command

Use permitted PowerShell 7. In Windows MXC check `Get-Command pwsh` and
`pwsh -NoProfile -Command "Get-ExecutionPolicy"`. If Restricted or blocked,
stop and report it. Do not change policy. Writes require authorization.

```powershell
pwsh -NoProfile -File "<suite-folder>\scripts\analyze-telemetry.ps1" -Path "<telemetry.csv>" -Format Json -CompactJson -HideFileName
```

For direct JSON use `-CompactJson` to remove whitespace only. Omit it for
pretty JSON or line-limited hosts. Reject truncated output. For a human
summary use `-Format Markdown` without the switch. Only when needed add
`-IncludeChartData` to the JSON command for one-pass chart delivery.

Reuse that `ChartData` for normalization or rendering instead of parsing the same
CSV again.
The analyzer records the exact source byte count and SHA-256 in both its JSON
result and `ChartData`. Consumers must reject a reused analysis whose binding
does not match the CSV they are about to associate with it.
Broker validation happens before summary normalization; a missing or incorrect
top-level analyzer binding is rejected and is never replaced with the attachment
hash. If ChartData is present, its binding must equal the validated top-level
binding.
Broker summaries record `analyzer_passes` and `analyzer_pass_reason`. The normal
path is one pass; the narrow candidate-column recovery may require a second pass
and must expose that fallback warning.

For standalone machine-readable chart input use `-Format ChartData` without
`-CompactJson`. For SVG from CSV:

```powershell
pwsh -NoProfile -File "<suite-folder>\scripts\render-telemetry-chart.ps1" -Path "<telemetry.csv>" -OutputPath "<new-chart.svg>" -WarmupSeconds 60 -DurationSeconds 300
```

The renderer uses validated chart data and never overwrites files. Default:
up to three series. `-MaxSeries` accepts 1–32. `-MaxPoints` controls downsampling
while preserving gaps. Explicit `-IncludeColumn` selections take priority.

When a memory-clock value needs interpretation, an Afterburner-equivalent
display, per-pin transfer rate, or theoretical bandwidth, read
[vram-and-memory-bus.md](../tuning/vram-and-memory-bus.md) before assigning a
clock basis. The ordered overview keeps the source-observed memory field
immediately after the GPU core/effective clock. Do not silently relabel that raw
value as an Afterburner-equivalent clock; use only an exact matching profile in
the explicit deep-memory view.

For visual delivery choose evidence or conclusion, filenames and metadata
via [chart-delivery.md](chart-delivery.md). For a requested or useful pack,
`scripts/render-telemetry-pack.ps1 -Preset FirstPass|GpuTuning|CpuTuning`
creates evidence figures and a manifest. Keep text requests summary-only.

For a GPU tuning conclusion that has timestamped effective/core clock and core
voltage data, generate one combined timeline:

```powershell
pwsh -NoProfile -File "<suite-folder>\scripts\render-telemetry-chart.ps1" -Path "<telemetry.csv>" -OutputPath "<new-clock-voltage.svg>" -ClockVoltageTimeline -WarmupSeconds 60 -DurationSeconds 300
```

This mode uses one shared time axis with GPU effective frequency in the upper
lane and GPU core voltage in a separate aligned lane. Keep the lanes separate
when both traces follow the same workload shape; overlaying them makes the
signals indistinguishable. It prefers effective clock and falls back to core
clock when effective clock is absent. It requires timestamped data and both
measurements; otherwise it fails instead of inventing a time axis or a voltage
trace. The result is the observed runtime operating path, not the full saved
voltage/frequency point table. Use the point-table state separately when
claiming what curve was configured.
Mark the active-segment maximum and minimum observed value in each lane with its
value, unit, and timestamp. Prefer the analyzer's GPU-power series to separate
active load from idle; these are recorded extrema for the selected window, not
targets or proof that a transient operating point is desirable. Put only compact
point markers inside the plot and keep the numeric readout outside the data
area so labels never cover the traces.

When the user supplies a compatible CSV without specifying output,
produce the analysis summary first. A single metric query normally stays summary-only.
Choose minimal charts for useful trends, comparisons, correlations or requested
artifacts. Never chart an unusable series. Where supported embed each selected
chart once by absolute path.

For a structured JSON snapshot, source provenance, mixed-source warnings, or a
shared normalized document across CSV and future sensor adapters, read
[telemetry-normalization.md](telemetry-normalization.md) and use
`scripts/normalize-telemetry.ps1`. The renderer accepts that document directly
with auto-detected JSON input or `-InputFormat NormalizedJson`.

The chart is an evidence view, not a new measurement source. Keep the original CSV and its `Window`, field selection, units, sampling limitations, and warnings with the image. If the data is too sparse or no recognized metric exists, do not force a chart.

Keep generated charts, reports, plans, and evidence packages in an explicit
local output directory. When working inside a Git repository, use its ignored
`work/` directory or an output directory outside the repository; never add
runtime artifacts to an installable Skill or tracked project tree.

## Timed plan Gantt view

Use a Gantt view only when timing is part of the decision: a multi-phase test,
cooldown, soak period, reboot check, parallel validation track, or other plan
with at least two known durations. Do not use it for a single next step, for
unknown timing, as a substitute for telemetry line charts, or as evidence that
the plan was executed.

The input is a local JSON schedule with relative numeric time:

```json
{
  "title": "GPU stability validation",
  "timeUnit": "min",
  "tasks": [
    {
      "label": "Known-good baseline",
      "start": 0,
      "duration": 20,
      "track": "Baseline",
      "status": "planned"
    },
    {
      "label": "Candidate run",
      "start": 20,
      "duration": 30,
      "track": "Candidate",
      "status": "active",
      "note": "Fixed workload"
    }
  ]
}
```

`start` and `duration` must be finite numbers greater than or equal to zero and
greater than zero respectively. Supported statuses are `planned`, `active`,
`done`, `pass`, `fail`, and `blocked`. `done` means execution ended without
encoding a pass/fail verdict; `pass` and `fail` remain outcome labels.
`complete`, `completed`, and `finished` are accepted only as aliases for `done`,
never as aliases for `pass`. Keep one `track` for tasks that belong on the same
planning lane.

Render one dependency-free SVG:

```powershell
pwsh -NoProfile -File "<suite-folder>\scripts\render-gantt-chart.ps1" -InputPath "<plan.json>" -OutputPath "<new-plan.svg>"
```

When a multi-phase plan has at least two known durations and the schedule itself
changes the decision, include one Gantt chart in the response and keep the
surrounding text focused on pass/abort and recovery. Omit it for a simple
sequence or unknown timing. Embed the local image once when the host supports it;
otherwise provide the absolute path. The chart is a plan, not measured evidence;
update statuses only when the user reports actual progress. Each task's
accessible title includes its canonical status so the state is not encoded only
by color.

For one-command packaging and an optional baseline/candidate comparison, read
[evidence-package.md](evidence-package.md) and use
`scripts/run-evidence-pipeline.ps1`. The comparison requires declared workload
context and matching metric names and units.

When a hardware case exists, register the original CSV and chart output with `scripts/hardware-case.ps1 -Action AddEvidence`. Use the evidence ID when recording a baseline or experiment so a later turn can trace the chart back to the exact file and hash.

Time-window selection when the file has timestamps:

```powershell
pwsh -NoProfile -File "<suite-folder>\scripts\analyze-telemetry.ps1" -Path "<telemetry.csv>" -WarmupSeconds 60 -DurationSeconds 300
```

Row-window fallback when timestamps are absent:

```powershell
pwsh -NoProfile -File "<suite-folder>\scripts\analyze-telemetry.ps1" -Path "<telemetry.csv>" -WarmupRows 100 -MaxRows 1000
```

Add a custom numeric column pattern:

```powershell
pwsh -NoProfile -File "<suite-folder>\scripts\analyze-telemetry.ps1" -Path "<telemetry.csv>" -IncludeColumn "GPU PCIe|VRM"
```

## Exit codes

- `0`: the analyzer produced a valid summary;
- `1`: the input was readable but analysis failed, for example because no
  usable header or data structure could be processed;
- `2`: the input was rejected before analysis, such as a missing file,
  oversized file, unsafe/non-local path, or incompatible window arguments.

Treat a nonzero exit as no valid analysis result. Do not reuse partial stdout as
a completed report.

The analyzer prints a summary; it does not save a report unless the caller redirects standard output.

The default maximum input size is 512 MB and can be changed with
`-MaxInputMegabytes`. When a log is larger, ask the user for a smaller fixed
window instead of reading the entire file. A higher limit is an explicit
memory-use decision, not a tuning decision.

Add `-HideFileName` when sharing a summary that must not expose a source filename. JSON reports then use `FileName: "[hidden]"` and Markdown reports print `File: [hidden]`.

Markdown reports treat filenames, source column names, and warning text as
untrusted display data and place them in dynamic inline-code spans. Control,
bidirectional, zero-width, and invisible formatting characters are removed;
pipes are escaped for tables. Bare URLs, emails, links, images, emphasis, code
markers, and HTML therefore remain text rather than active markup.

## Screenshots and one-off monitoring values

The analyzer script reads compatible CSV/text logs; a monitoring screenshot is not
parsed as a sample set. The Skill may still inspect a user-supplied screenshot from
HWiNFO, Afterburner, RTSS, or a vendor utility as limited single-point evidence.
Read [visual-evidence.md](visual-evidence.md) before classifying or combining
image evidence.

Before interpreting it, identify:

- monitoring software and version when visible;
- the workload and game scene or application state;
- capture time or the surrounding event;
- active settings, power mode, and AC/battery state;
- whether values are current, maximum, average, or an unknown aggregation;
- polling interval or sampling window when visible.

A screenshot can show that a named temperature, clock, voltage, fan speed, or limit
reason was visible at that moment. It cannot provide P1/P95 statistics, prove a
sustained value, compare two runs fairly, or establish stability. If the screenshot
omits time, workload, or aggregation, ask for one reproducible run and record the
uncertainty. Crop serial numbers and unrelated personal information before sharing.

## Metrics it recognizes

It maps common column names for:

- FPS and frame time;
- PresentMon `msBetweenPresents` as a frame-time source;
- GPU core voltage when exposed, plus core/effective/memory clocks;
- GPU memory clock as a source-specific observation rather than bandwidth;
  values above the common GDDR6/GDDR6X range are retained only when still
  physically plausible and are flagged because the source may report either a
  physical clock or an effective data rate;
- GPU power and temperature;
- GPU hotspot and memory-junction temperature when present;
- GPU fan RPM/percentage;
- CPU package temperature, AMD Tctl/Tdie when exposed, a representative CPU core maximum when named as such, and package power including CPU PPT when present.

For HWiNFO Sensors CSV logs it also:

- reads live or closed files without requiring exclusive access;
- normalizes duplicate sensor names with `[#N]` suffixes;
- recognizes English and complete Chinese header rows, including `日期` and `时间`;
- requires a detected header row to be backed by later numeric sensor data;
- rejects data rows whose field count does not match the header and reports the first bad line;
- tolerates trailing empty header fields and a bounded number of surplus trailing
  numeric or empty data fields when every non-empty header remains aligned;
  ignores only those unlabeled tail values and reports how many fields and rows
  were normalized;
- parses common localized Date+Time formats and flexible zero-padding, including runs crossing midnight;
- requires GPU metrics to use an explicit GPU-qualified column rather than an ambiguous CPU or system-memory column;
- separates measured values from limits, caps, targets, and other control columns;
- keeps temperature and power columns separate by name and unit hints, so `CPU 封装功耗 [W]` is not treated as a temperature;
- canonicalizes known unit aliases, converts compatible units such as GHz/kHz/Hz to MHz, kW/mW/uW to W, and Fahrenheit/Kelvin to Celsius, and rejects explicit unsupported units;
- refuses to guess between ambiguous unitless roles such as `CPU Package` as temperature/power or `GPU Fan` as RPM/percentage, and reports the ignored column names;
- rejects NaN and Infinity instead of treating them as numeric samples;
- filters implausible values by metric type before summary statistics;
- aborts a metric whose aggregate statistics overflow to a non-finite result;
- reports likely text-encoding corruption or mojibake without automatically remapping sensor names;
- ignores appended HWiNFO metadata after a repeated `Date`/`Time` header or blank separator;
- recognizes common Chinese sensor names such as `GPU 温度`, `GPU 功率`, `GPU 有效频率`, `显存结温`, `CPU 封装` and `CPU 封装功率`;
- recognizes AMD HWiNFO `CPU (Tctl/Tdie)` temperature and `CPU PPT` package power as separate, source-labelled metrics;
- rejects AMD temperature offset and PPT limit columns when selecting measured temperature or package power;
- recognizes `CPU Die (average)` as a distinctly labelled fallback CPU temperature;
- reports matching columns rejected by offset, limit, role, or unit rules when a requested metric has no selected source;
- prefers localized `呈现帧率 (avg)` and English presented-average FPS columns
  over generic FPS columns that may be zero outside a captured application;
- summarizes Presented and Displayed 1% low / 0.1% low FPS when those HWiNFO
  columns exist;
- summarizes Presented 99% high plus fastest 1% and fastest 0.1% frame time,
  and Displayed 1% high and 0.1% high frame time, without confusing low-
  percentile/high-tail directions;
- warns when a known low-FPS sensor column exists in the selected window but has
  no usable values or contains only zeroes.

It prints count, minimum, mean, median, P1, P5, P95, and maximum for each recognized series. Average FPS is not a substitute for frame-time consistency.

HWiNFO low/high percentile fields are aggregate sensor values, not raw frame
series reconstructed by this analyzer. Use their median and steady-window
distribution for context, but do not present a single minimum as a direct
per-frame result. A generic HWiNFO 1% low column that is present but all zero is
reported as unavailable rather than summarized as zero FPS.

Frame-time and FPS percentiles run in opposite directions. For example,
HWiNFO `Frame Time Presented (1%)` is the fastest 1% frame time, not a slow-frame
1% low. The analyzer labels it `fastest 1%`; slow-frame tails remain
`99% high` for Presented and `1% high` / `0.1% high` for Displayed fields.

A requested warm-up or duration window that has no valid rows is an error, not permission to fall back to the beginning of the file. A normal trailing newline is not treated as appended metadata.
Time-based and row-based window parameters cannot be combined. A partially invalid timestamp column is reported, and a fixed time window that would include a row without a parseable timestamp is rejected.

The requested duration starts at the requested warm-up boundary, not at the first sample that happens to fall after it. JSON output includes `RequestedWindow` and the actual sampled `Window`; a requested duration extending past the available telemetry is rejected.

JSON output also includes `AnalyzedRowStart` and `AnalyzedRowEnd`. Categorical
statistics such as PerfCap must use only that selected row interval, not the
whole raw CSV. PowerShell owns this calculation from `$selectedRows` and emits
`CategoricalColumns`; JavaScript only normalizes and displays it. Missing sample
counts, durations, intervals, minima, means, and maxima remain missing; they are
never formatted as real zeroes. A displayed `0` is accepted only when the
analyzer produced an actual zero.

Implausible-value filters are broad data-sanity checks, not safe hardware limits. They reject impossible frame times, negative clocks or fan speeds, unrealistic temperature ranges, and fan percentages outside 0–100.

Markdown table cells escape pipes, HTML delimiters, and line breaks from source column names. JSON preserves the original column names.

When mojibake prevents header detection or sensor recognition, tell the user to re-export the log using UTF-8 with the intended locale. Do not guess a corrupted sensor name or silently map it to a different metric.

## Interpret with the workload

Before treating a summary as a result:

1. confirm the CSV contains the intended baseline/candidate run;
2. confirm the selected time or row window is steady-state, not loading or shutdown;
3. confirm the monitoring interval is the same across rounds;
4. compare the same metric and workload;
5. do not use a sensor the device/tool did not actually expose.

An analyzer summary does not prove stability. It is supporting evidence alongside the fixed workload, artifacts, reboot behavior, and the user's normal-use observations.

If a hotspot or junction-temperature column is absent, report it as unavailable rather than estimating it from another temperature.

When the analyzed window mixes idle, loading, active load, and recovery, say that the summary is preliminary and give one concrete next step: record a fixed workload window, repeat the same window for a candidate run, or provide the missing workload context. Do not end with only a table of aggregate numbers.

When the log belongs to an active experiment, keep the experiment card path with the summary. Compare only the same workload and metric, then append the result and decision to that card instead of creating an unrelated standalone conclusion.
