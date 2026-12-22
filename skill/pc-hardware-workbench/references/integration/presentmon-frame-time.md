# PresentMon frame-time evidence

Use this reference when the user supplies a PresentMon CSV or asks why FPS is
acceptable but gameplay still stutters.

For text from confirmed PresentMon frame-time CSVs alone this is the only
log guide needed, even with several streams or an unidentified target.
Check stream scope here. Use the general telemetry guide for mixed sources
or uncertain input type. A trace grants no permission to change settings.

## Capture boundary

For text alone skip charts. Use only authorized local attachments. Reject
network, reparse and cloud-placeholder paths. Never bypass rejection.
A nonzero exit or truncated JSON is not evidence. Keep source hash, workload,
scope and warnings. For mixed logs also use [telemetry-analysis.md](telemetry-analysis.md).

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

Column names vary by version. Check process, PID, swap chain, capture or CPU
start time, intervals, latency, present mode, sync interval and dropped markers.
With both cadence columns, presented is primary. Compare
`frameTimeBases.present` / `frameTimeBases.displayChange` when available.
Each basis has separate valid and invalid counts. A row rejected by one can
still contribute to the other. Retain selected and recognized column names.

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

For a confirmed target use the direct analyzer with `-Format Json` and
`-ProcessName` (trimmed, case-insensitive). Optional `-ProcessId` matches
positive decimal IDs numerically (1..2147483647). For a PID filter, after
name matching but before chain and frame validity checks, blank, malformed,
zero or out-of-range IDs count once in excludedRowsWithinProcessName and
also in its subset invalidPidRows. Without a PID filter the latter is null. Optional `-SwapChainAddress` matches a 0x-prefixed
1-16 digit hex value ignoring case and leading zeros. All supplied identifiers
must match. Inspect identifierFilter and remaining stream warnings. Missing
fields or no usable match cannot justify an aggregate fallback. Use only
the intended capture window. For a subwindow request a scoped export.
`-CountAboveMs` counts strictly greater valid intervals on the primary
frame-time basis before rounding. Check the reported basis. The wrapper
does not forward these options.

## Metrics

- average FPS as `1000 / mean(selected frame-time column)`. It is mathematically
  equivalent to selected valid frames divided by their summed intervals; it is
  not the arithmetic mean of per-frame instantaneous FPS values;
- median/P95/P99/max intervals, slowest-frame means for 1% and 0.1% lows;
- median-based threshold, spike counts, times and clusters, Dropped counts;
- selected and available bases, latency count/mean/P95, missing, invalid and
  included Dropped latency counts;
- SHA-256, rows, applications, PIDs, presentation streams and warnings.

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

Label `msBetweenPresents` as presented cadence and `msBetweenDisplayChange`
as displayed cadence. Neither measures render completion. Label the primary
basis and compare both when available. `msUntilDisplayed` mean and P95 are
capture-path metrics, not click-to-photon latency. Report missing rendered
FPS, displayed FPS and latency as unknown. Never infer frame generation
or interpolation from FPS. Confirm the setting with the user.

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

Full JSON `topSpikes` and `spikeClusters` differ: the ten longest spikes at most
versus all consecutive spike groups. Use analysis.spikeFrameCount for the
total, analysis.maximumFrameTimeMs for the maximum and cluster startMs
differences for spacing. A cluster may contain several frames. Do not reopen the CSV or inspect analyzer implementation
to restate them. For missing times inspect only the timestamp and frame-time columns
within authorized scope. Offsets are ms from the first ordered valid frame
in the selected stream or aggregate. Align origins and units before joining
other logs. Reconstructed times cannot prove exact event alignment.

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

In Windows MXC check `Get-Command pwsh` and
`pwsh -NoProfile -Command "Get-ExecutionPolicy"`. If Restricted or blocked,
stop and report it. Do not change policy. File output needs authorized writes.

For statistics alone use the direct script with `-SummaryOnly` (JSON).
Its `summaryVersion=1` replaces the full schema tag. Only the two detail
arrays are omitted. Stream lists, warnings and counts remain, so size can
still grow. For individual spikes, timing or clusters use full JSON from
the start. In MXC return stdout directly without an outer object builder.

For a confirmed target pass all known selectors together on the first run.
Replace example values and omit unknown selectors. Never infer missing IDs.

```powershell
pwsh -NoProfile -File .\scripts\analyze-presentmon.ps1 -InputPath .\capture.csv `
  -ProcessName "example.exe" -ProcessId 1234 -SwapChainAddress "0xAB" `
  -Format Json -SummaryOnly -CompactJson
```

Direct JSON only: `-CompactJson` removes whitespace, not evidence. Omit on
line-limited hosts. Never use a partial response. If requested, include
`-CountAboveMs` in that call and read analysis.strictlyAbove.count.
Reuse each complete result for its scope. Only if an all-stream comparison
is needed, run once without process, PID and chain filters for that separate
summary. Compare the same time basis and window. Never substitute that mix
for the target. On failure correct the cause before retrying. If even the
summary is truncated, report the gap or request a narrower capture.
For a name-only human report use `-Format Markdown` without summary, compact,
exact or threshold options. Only with authorized writes add `-OutputPath`
for a new file. Existing files are not overwritten.
