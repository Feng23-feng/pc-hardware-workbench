# PresentMon frame-time evidence

Use this reference when the user supplies a PresentMon CSV or asks why FPS is
acceptable but gameplay still stutters.

PresentMon is an input source under the Telemetry route. It is not a new
top-level workflow, a diagnosis, or permission to change settings.

## Capture boundary

- Accept a CSV exported by the user.
- Do not download, install, start, or elevate PresentMon automatically.
- Do not attach to a game, bypass anti-cheat, or modify graphics settings.
- Analyze the file locally. Do not upload the raw trace.
- A capture can contain application names, process IDs, and paths. Treat it as
  private evidence and redact before sharing.

If the user asks for help producing a capture, explain the capture target,
workload, duration, process filter, and output location before giving steps.
The user performs the capture.

## Expected evidence

The analyzer accepts version-dependent column names. It recognizes common
columns for:

- application or process name;
- process ID;
- `SwapChainAddress` when the export exposes it;
- capture time or CPU start time;
- presented frame interval, usually `msBetweenPresents`;
- display-change interval, usually `msBetweenDisplayChange`;
- displayed latency, usually `msUntilDisplayed`;
- present mode and synchronization interval;
- dropped-frame markers when present.

When both `msBetweenPresents` and `msBetweenDisplayChange` exist, the analyzer
keeps the existing top-level result on the presented cadence and adds a separate
`frameTimeBases.present` / `frameTimeBases.displayChange` comparison. If only one
is usable, the existing single-basis result remains valid. The exact selected
column and all recognized frame-time columns remain part of the result.
Valid and invalid row counts are recorded per basis; a row invalid for the
selected primary basis can still contribute to the other usable basis.

## Scope and presentation streams

A process name alone does not identify one presentation stream. Record:

- all process IDs attributed to the selected application name;
- `SwapChainAddress` values when available;
- a summary of each application/PID/swap-chain stream and its count of rows
  usable by at least one recognized frame-time basis;
- same-name/multiple-PID and same-PID/multiple-swap-chain ambiguities.

Do not automatically select a PID or swap chain. Warn when the aggregate can mix
different presentation streams, and ask for a narrower capture or user-confirmed
target before attributing the result to the main game window. Missing
`SwapChainAddress` is reported as unavailable rather than inferred; a present
column with no populated values is distinguished from an observed address.

## Metrics

- average FPS as `1000 / mean(selected frame-time column)`. It is mathematically
  equivalent to selected valid frames divided by their summed intervals; it is
  not the arithmetic mean of per-frame instantaneous FPS values;
- median, P95, P99, and maximum frame time;
- 1% low and 0.1% low FPS from the mean of the slowest frames;
- spike threshold relative to the median;
- spike frame count and consecutive spike clusters;
- optional dropped-frame count;
- the selected frame-time basis and separate available metrics for presented and
  display-change cadence;
- optional display-latency sample count, average, and P95;
- display-latency missing, invalid, and included Dropped sample counts;
- top spike timestamps;
- source SHA-256, row count, application names, process IDs, presentation-stream
  scope, and analysis warnings.

Do not interpret a low average or a single spike as a hardware fault.

Display-latency statistics consider only frames that are valid for the selected
frame-time basis and contain a numeric `msUntilDisplayed` between 0 and 600,000
ms. Missing fields, non-numeric values, negative sentinels, and implausible
values are excluded and counted separately. A `Dropped` marker is reported
separately and is not an implicit latency exclusion filter; latency samples
whose row is marked Dropped are included only when their latency value is
otherwise valid, and their count is exposed for interpretation.

Frame-time percentiles and low-FPS metrics likewise do not silently exclude rows
because `Dropped` is true. The dropped-frame count covers selected valid frames
and is reported alongside those metrics.

## Frame generation and display path

Keep the following concepts separate:

- render completion and presented-frame cadence;
- displayed cadence after the compositor and display path;
- frame generation or interpolation, when the user confirms the setting;
- end-to-end input-to-display latency, which the supplied CSV may not measure.

The analyzer records which PresentMon frame-time basis is primary and, when both
columns exist, reports both bases separately. Label `msBetweenPresents` as
presented cadence and `msBetweenDisplayChange` as displayed cadence; do not call
either one render completion rate without a matching measurement. Their sample
counts can differ because each basis applies validity checks independently.

If `msUntilDisplayed` exists, its average and P95 describe that specific field
and capture path, not click-to-photon latency. If rendered FPS, displayed FPS,
latency, or frame-generation state are absent, report them as unknown rather
than inferring them from one FPS value.

When comparing runs, record the same game scene, resolution, graphics preset,
ray tracing, upscaling, frame-generation mode, V-Sync/VRR state, frame cap,
refresh rate, power mode, and capture window. A higher displayed FPS with similar
render cadence can coexist with worse responsiveness; explain the observation,
not an unmeasured causal conclusion.

## Reuse and targeted review

When the analyzer exits successfully, the requested metrics are present, and
there is no source, window, or scope warning that can change the answer, use the
analyzer result directly. Do not reopen the CSV or manually recompute the same
frame statistics.

Return to the relevant source rows or request a narrower capture when:

- status is `review`, or a warning concerns parsing, invalid rows, differing
  frame-time bases, multiple applications, process IDs, swap chains, or another
  presentation-stream ambiguity;
- the requested metric is absent or has no usable samples;
- the capture window, workload, units, or supplied evidence conflict;
- the user explicitly requests a row-level audit.

Inspect only the relevant warning and rows or range. Preserve the warning, scope
boundary, and short-sample limitation even when the aggregate values remain
usable. A clean analyzer result does not prove stability or identify a hardware
fault.

The JSON `topSpikes` and `spikeClusters` fields already carry the reported frame
times and times. Do not reopen the CSV or inspect analyzer implementation merely
to restate those values. If a requested range or timestamp is not present,
inspect only the timestamp and frame-time columns needed to answer it.

## Decision order

When frame-time evidence shows a problem, keep these hypotheses separate:

1. workload or scene change;
2. CPU or GPU frame-generation limit;
3. driver, DPC/ISR, or operating-system scheduling;
4. background process or storage I/O;
5. display path, synchronization, or capture limitation;
6. thermal or power throttling;
7. application-level hitch or shader compilation.

Correlate the spike window with HWiNFO, WHEA, event logs, and user-visible
symptoms before selecting one next diagnostic. A correlation is not causation.

## Command

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\scripts\analyze-presentmon.ps1 `
  -InputPath .\capture.csv `
  -ProcessName "example.exe" `
  -Format Markdown `
  -OutputPath .\capture-report.md
```

Use `-Format Json` for a machine-readable result. The script refuses to
overwrite an existing output file.
