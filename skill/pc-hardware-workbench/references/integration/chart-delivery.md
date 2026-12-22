# Chart delivery

Use this reference when a telemetry analysis should produce one or more SVG
figures. A chart is an evidence view, not a new measurement source and not a
stability or safety verdict.

To analyze structured runs, voltage/clock observations, goals, performance/cost
or adjacent benefit without a chart, use [analysis routing](analysis-routing.md).
Chart delivery applies only when the visual deliverable is wanted.

For a same-profile GPU voltage and core clock comparison across two
confirmed workload windows, see [vf-v1](vf-comparison.md). Keep the
existing clock/voltage time series for timeline requests.

For a visual comparison of completed configuration runs, use the
[comparison-v1 guide](run-comparison.md) and its standalone renderer.
Keep run conditions and the reference group explicit. Do not overlay raw logs
or use this route as a fallback for rejected inputs.

When the question is whether one tuning step in a known debugging order
produced an adjacent gain, use the on-demand
[adjacency-v1 guide](adjacent-benefit.md). One valid match is sufficient;
never require three repeats or infer pairing from equal counts or row order.

When the user asks whether one before/after adjustment met their own necessary
goals, use the on-demand [single-goal-v1 guide](single-goal-result.md). One
comparable pair is enough; status follows the user's direction and tolerances,
and an Agent-supplied next step is optional.

When the user wants to compare several configurations' performance trade-offs
against average power, use the on-demand
[performance-cost-v1 guide](performance-cost.md). One valid record is enough;
keep same-round metric/power pairing, failed-configuration exclusion and any
temperature-definition limitation explicit.

## Two separate deliverables

Keep these outputs distinct:

- **evidence-only charts** contain measured curves, units, run boundaries,
  missing-data markers, and recorded extrema; they do not contain keep/revert,
  recommendation, or pass/fail language;
- **conclusion charts** summarize a decision after the objective, comparison
  context, and evidence are available. They reference the supporting curves and
  keep limitations visible.

When both are useful, produce the evidence pack first and derive the conclusion
from it. Do not repeat a verdict in every curve, and do not make the conclusion
chart the only copy of the underlying data.

## Choosing the first deliverable

For a timestamped HWiNFO-style CSV with no stated tuning goal, start with the
analyzer summary. Do not generate a chart pack merely because the input is a CSV.

- A single-value lookup, extrema query, or narrow status question normally stays
  summary-only.
- When a trend, comparison, correlation, or visual artifact would change the
  decision, generate the smallest useful evidence view. A first-pass pack is
  usually one to four charts.
- Use the full `FirstPass` preset when the user requests a broad visual
  diagnostic export or the task is a complex multi-signal comparison.
- An explicit user request takes priority. A requested chart or evidence package
  may be larger, but it still keeps evidence separate from conclusions.

For a requested four-track GPU comparison from one authorized timestamped
CSV, use the direct renderer with `-GpuMultiTrack` after the same host,
policy and fresh-output checks. Confirm the source columns refer to one
device, especially for multi-GPU logs. The analyzer selects the first
compatible column per role. Do not use this view for ambiguous sources.
It requires GPU core clock (not effective clock), core voltage, power
and temperature, all unthinned on the same timestamp grid.

```powershell
pwsh -NoProfile -File .\scripts\render-telemetry-chart.ps1 -Path .\input.csv -OutputPath .\gpu.svg -GpuMultiTrack -TrendLayout Desktop -PeakTrack Power
```

Use Mobile for narrow output. Keep titles short. Only pass scene switches
confirmed by the user or log, with the same time convention as below.
No automatic scene inference. Color identifies the metric across scenes.
Missing bands are per track and span between neighboring valid observations
or the window edges. Labels give missing sample times only. Continuous
series connect across switches. The optional shared guide marks the first
maximum in the selected track (Power by default, Clock, Voltage, Temperature,
or None to disable). A coincident scene boundary carries both events.
Ties use chart values rounded to six decimals. The guide never supplies
a reading in another track. Each axis is independent. Check the analysis
warnings and original units before interpreting the plot. Apparent alignment
does not prove cause or stability. Do not generate the panel for a simple
lookup, incomplete sensor set or a request for one metric.

For a requested single-metric SVG from a timestamped CSV, prefer the direct
renderer below with an exact analyzer metric. Use a new authorized output
path and the same host/policy checks as for packs. Example (replace values):

```powershell
pwsh -NoProfile -File .\scripts\render-telemetry-chart.ps1 -Path .\input.csv -OutputPath .\trend.svg -TrendMetric "GPU power (W)" -TrendLayout Desktop
```

Use Mobile for a narrow export. This view has Chinese labels. Optionally pass
`-SceneStartsSeconds "30,90"` ONLY for confirmed switches (seconds on the
analyzer time axis, including after windowing). The initial scene is implicit.
Both views accept a comma-separated list of strictly increasing nonnegative
seconds with up to three fractional digits. There is no fixed scene or
switch count. Each scene needs a recorded row in the selected window,
including rows with null readings. Keep confirmed boundaries between
samples at their actual times. Do not infer a scene change from values.
A boundary sample belongs
to the new scene. Do not infer events from the curve. Times are relative,
not wall-clock. Use a short safe title. Avoid sensitive identifiers.
This view requires all chart points (default 480, explicit MaxPoints up to
5000). It uses chart values rounded to six decimals for scene means and
ties, excludes nulls, and marks only retained rows lacking usable readings.
Hatching reaches the adjacent valid points or window edges. Dots mark valid
endpoints. A neutral line joins adjacent valid samples across a scene change
without adding a sample. Never connect across a null.
Labels show only the actual missing sample times.
A gap does not establish a cause or duration. Check original warnings and
sampling before comparing. Disclose any omitted events. For absolute time
requests supplement from verified timestamps or report the limitation.

Beyond four scenes the scene strip cycles colors, numbers scenes in order,
and thins crowded labels and vertical rules. Read the SVG scene rectangles'
data-scene, data-start, data-end and data-rows attributes for the full list.
The compact single trend also retains data-valid and data-mean (empty if
no usable samples). Ranges exclude the right edge except at the window end.
Host command-line length, row/point, file size and memory limits still apply.
Never silently drop switches to fit the host. For large lists use a trusted
PowerShell caller passing an in-memory string rather than expanding the
entire list on the native command line.

The renderer returns fixed rejection messages for path and rendering
failures after parameter binding. Never forward a host exception or raw
terminal transcript. Launch, parse, policy and parameter-binding diagnostics
are outside the renderer. Success returns a local output path for the caller,
not for public display. Use a safe title with no identifiers.

For a standard overview (including precomputed input), use `scripts/render-telemetry-chart.ps1` with
`-Path`, a new authorized `-OutputPath` and `-MaxSeries 1`. With multiple
columns confirm the exact series and verify the rendered label and unit.
Do not substitute a pack or the first available metric for the requested SVG.
The standard overview breaks lines at retained nulls. Verify gaps and peak
times against the original window, especially after downsampling. It does
not automatically label scene changes or peak times. Use confirmed boundaries
only. Disclose missing annotations rather than claiming a complete delivery.

When a first-pass evidence pack is justified, generate these evidence-only
charts and no conclusion:

1. telemetry overview with data window, sample count, warnings, run segments,
   and a small set of performance/context series, including memory clock when
   the source exposes it;
2. GPU clock-and-voltage timeline when effective/core clock and core voltage
   both exist;
3. GPU power and thermal timeline when power/temperature columns exist;
4. laptop CPU/GPU shared-budget timeline when CPU package power/temperature and
   GPU power/temperature exist.

Do not expand every recognized metric unless the user asks for a full diagnostic
export.

Generate it with:

In Windows MXC check `Get-Command pwsh` and
`pwsh -NoProfile -Command "Get-ExecutionPolicy"`. If Restricted or blocked,
stop and report it. Do not change policy. File output needs authorized writes.

```powershell
pwsh -NoProfile `
  -File "<suite-folder>\scripts\render-telemetry-pack.ps1" `
  -Path "<telemetry.csv>" `
  -OutputDirectory "<new-pack-folder>" `
  -Preset FirstPass
```

`GpuTuning` and `CpuTuning` use the same command and change the required chart
families. The pack returns a manifest and never writes a conclusion.

## GPU tuning

Always start with the applicable evidence-only charts:

- tuning summary: baseline/candidate identity, fixed workload, repeat count,
  performance delta, frame delivery, and noise/variance, with memory clock
  immediately after the selected GPU core/effective clock;
- GPU clock-and-voltage timeline when both signals exist; do not split memory
  frequency into a standalone default chart;
- GPU power/thermal/limit evidence;
- GPU memory clock in the ordered overview and memory-junction evidence in the
  thermal chart;
- laptop shared CPU/GPU power and temperature evidence.

Add these only when the experiment needs them:

- frame-delivery timeline for gameplay, stutter, or frame-time claims;
- a deeper memory-only analysis when memory is the primary variable and the
  user explicitly requests it. Use a verified memory profile so the raw field
  and tool-equivalent display remain separate;
- stability/event evidence when WHEA, crashes, resets, artifacts, reboot, or a
  long validation run is available.

If core voltage is absent, do not invent a V/F figure. If limit flags are
absent, do not label a chart as proof of a specific limiting reason.

Render an explicitly requested deep memory view with:

```powershell
pwsh -NoProfile `
  -File "<suite-folder>\scripts\render-memory-basis.ps1" `
  -Path "<telemetry.csv>" `
  -OutputPath "<new-memory-basis.svg>" `
  -ProfilePath "<suite-folder>\references\tuning\memory-clock-profiles.json" `
  -ProfileId "<verified-profile-id>" `
  -GpuIdentity "<exact GPU identity or profile alias>" `
  -RawToolIdentity "<exact raw-tool identity from the profile>" `
  -DisplayToolIdentity "<exact display-tool identity from the profile>"
```

This explicit deep view is not a default extra panel. In the default sequence,
memory clock stays immediately after the selected GPU core/effective clock.
Use `-AllowProvisional` only when the user explicitly accepts a provisional
profile; the output must remain visibly marked `provisional`. A missing or
mismatched GPU, raw tool, display tool, version, source field, or profile shape
fails closed and shows no derived equivalent value.

## CPU tuning

Use CPU summary and CPU core/power/thermal evidence as the base. On a laptop,
include shared GPU/CPU power and temperature. Add voltage-response evidence only
for a supported undervolt/curve experiment, gaming latency only when reliable
frame or PresentMon data exists, and stability evidence only when the required
event/test data exists.

Group P-core/E-core, CCD/core-complex, or representative cores instead of
plotting every thread by default. A per-core anomaly map is a diagnostic view,
not a normal conclusion chart.

## Visual rules

- Use a shared time axis for time-series evidence from the same run.
- Do not overlay frequency and voltage when the traces follow the same shape;
  use aligned lanes.
- Put numeric extrema and summary text outside the plotted data area. Inside the
  plot, use point markers only.
- Inset right-aligned `min / mean / max / samples` text from the panel edge;
  never let the final unit or letter touch the border.
- Preserve units, sample counts, window, missing values, and warnings.
- Mark a missing sensor as unavailable or omit its chart. Never estimate,
  interpolate, or fabricate a hidden sensor.
- Keep category mappings and colors stable across baseline and candidate views.
- Give the memory-clock series a stable distinct color, slightly heavier but
  secondary stroke, and sparse point markers so a flat line remains visible
  without outranking the core clock, power, or temperature signals.
- A potentially flat SVG series must not rely on an object-bounding filter
  region; use `filterUnits="userSpaceOnUse"` or no filter so a zero-height line
  is not clipped.

## Pack manifest and naming

Give pack files a stable order and descriptive names such as
`01-telemetry-overview.svg`, `02-gpu-vf-timeline.svg`,
`03-gpu-power-thermal.svg`, and `04-laptop-shared-budget.svg`. Record:

- preset and status (`complete` or `partial`);
- source file hash, window, and analyzed-row count;
- each chart's title, relative path, SHA-256, dimensions, and semantic role;
- skipped optional charts and their reasons.

Never label a partial pack as complete. Never overwrite an existing chart;
create a new output directory or fail closed.

## Conclusion renderer

When a conclusion is justified, provide the evidence pack in the conversation
or Task and generate the separate summary from a grounded JSON document:

```powershell
pwsh -NoProfile `
  -File "<suite-folder>\scripts\render-tuning-conclusion.ps1" `
  -InputPath "<conclusion.json>" `
  -OutputPath "<new-conclusion.svg>"
```

The input contains the title, verdict tone and label, context, performance or
other metrics, telemetry observations, up to three decisions, limitations,
sources, and an optional safety notice. Do not put unsupported claims into the
conclusion merely to fill the layout.

The three-row limit applies only to this compact SVG layout. It does not cap the
chat response or the number of supported next actions. Select the decisions that
change the next step; keep additional detail in the conversation or evidence
record when the user asks for it.

`SchemaVersion` `1.0` remains accepted for existing callers. For that legacy
shape, Celsius metrics with `Baseline` and `Candidate` are rendered as the
absolute temperature difference, never as a relative percentage. A legacy
Celsius metric that supplies only `DeltaPercent` is rejected because it cannot
support a truthful absolute display.

New callers should write `SchemaVersion` `1.1` and state the meaning of every
change explicitly:

```json
{
  "Label": "GPU temperature",
  "Unit": "°C",
  "Baseline": 77.583,
  "Candidate": 73.601,
  "Change": { "Kind": "absolute", "Value": -3.982 },
  "Tone": "neutral"
}
```

`Change` has three distinct states:

- **Values only:** write `"Change": { "Kind": "none" }` to show raw values
  without a derived change. The renderer also accepts an omitted `Change` for
  compatibility with the first `1.1` inputs, but new callers that provide
  `Baseline` and `Candidate` should declare `none` when no change is intended.
- **Available change:** use `absolute`, `relative`, or `percentage-point` and
  provide a finite `Value`. `absolute` displays the signed difference with the
  metric unit; `relative` displays a percentage; `percentage-point` displays
  `pp`.
- **Unavailable change:** write `"Kind": "unavailable"` with a non-empty
  `Reason`. It has no numeric `Value` and no bar; the card shows the declared
  reason as text rather than inventing a number.

`none` and `unavailable` reject `Value`. Do not use legacy `DeltaPercent` in
version `1.1`. When `Baseline` and `Candidate` are also present, the renderer
checks that their derived change agrees with `Change.Value`.

The kind must match the limited unit semantics already known by this renderer:

- `absolute` requires an explicit non-percentage `Unit`. An absolute difference
  of a percentage-valued metric is a `percentage-point` change.
- `percentage-point` requires a `%` unit and is rejected for watts, clocks,
  voltage, temperature, and other non-percentage quantities.
- `relative` is dimensionless. It may be used for a percentage-valued metric
  to state its relative ratio, but Celsius metrics accept only `absolute`.
- A provided `Baseline` of zero makes `relative` undefined. Version `1.1`
  rejects such a declared change even when the caller supplies a `Value`.
  Version `1.0` rejects an explicit `DeltaPercent` when `Baseline` is zero and
  otherwise emits no percentage when it cannot infer one.

Bar lengths are normalized independently within each change kind and absolute
unit. Their lengths therefore do not compare different dimensions or suggest a
single common percentage scale. Metric labels, observations, decisions,
limitations, sources, and the optional safety notice wrap without truncation.
The SVG height grows with the rendered content, and sources and any safety
notice receive separate vertical space.
