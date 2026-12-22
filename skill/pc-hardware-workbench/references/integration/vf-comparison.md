# GPU voltage and core clock comparison (vf-v1)

Use this standalone view for two confirmed, comparable runtime windows of the
same device, profile B, workload, scene, settings and sampling method. It
answers questions such as how clocks changed after warm-up, what was observed at
one exact voltage, or how supplied V/F setting nodes compare with runtime
evidence.

For text-only or non-visual structured results, use the supported
`-SummaryOnly`/query contracts under [common non-visual operating rules](analysis-routing.md#common-non-visual-operating-rules);
do not read `chart-delivery.md`. For SVG/visual delivery, the
[chart delivery](chart-delivery.md) privacy, authorization, execution, provenance
and local path rules apply. No host or PCWB API change.

The two windows are early and late runtime observations of profile B. They are
not configuration A versus configuration B. Do not split one trace into
arbitrary cold/hot sections, infer a complete curve from runtime readings, call
A factory stock without separate evidence, or treat a screenshot as prepared
input. For a raw timeline use the existing telemetry route. Ask only for the
missing evidence that changes the comparison; give a limited answer when that is
all the available evidence supports.

## Prepare the two inputs

Use authorized, verified, de-identified local UTF-8 CSV: optional BOM, LF or
CRLF, at most 1 MiB per file, exact headers and column order, plain numeric
cells with no spaces, quotes, exponents, internal commas, blank rows or formulas.
Never round observations to a nearby node or silently filter invalid rows.
Retain the original source, selected windows, conversion and missing-data record
separately. SVG embeds raw SHA-256 hashes of the prepared files. Complete/default
SummaryOnly carries caller declarations and results but no `evidenceVersion`.
Overview and Detail carry a role-tagged `evidenceVersion` over the raw runtime
and optional settings bytes. None of these hashes verifies caller declarations.

Runtime input has header `profile,window,second,mV,core_MHz,core_C`:

- Every row uses profile `B`; window `1` precedes window `2`, with at least one
  row in each. `second` is a whole elapsed second and increases strictly across
  both windows from 0 through 9,999,999. A gap remains a gap.
- `mV` is the simultaneous GPU core voltage at that observation and
  `core_MHz` is reported core clock, not memory or effective clock. Each clock or
  voltage cell is positive with 1–5 integer and up to 3 fractional digits.
- `core_C` is optional per row. A present value has an optional minus sign, 1–3
  integer and up to 3 fractional digits. An incomplete temperature series in
  one window suppresses only that window's mean, not voltage or the other
  window.

Example:

```csv
profile,window,second,mV,core_MHz,core_C
B,1,0,950,2820,
B,1,1,950,2816,
B,2,1800,950,2790,74
B,2,1801,950,2786,74
```

This is a synthetic demonstration and must be run with `-Simulated`. The two
windows share one elapsed-time axis: do not reset `second` at window 2, invent
measured timestamps or automatically fill a gap. The values 1800 and 1801 are
deliberate synthetic offsets showing that window 2 continues the same timeline;
real input uses the elapsed seconds actually recorded. Temperature is missing
throughout window 1 while window 2 has a complete normal series. Only window 1's
temperature mean is unavailable; its voltage and clock observations and window
2's results remain valid.

Optional settings input has header `mV,A_MHz,B_MHz`: two or more strictly
increasing positive-voltage nodes, each with positive integer/decimal settings
under the same numeric grammar. Confirm what supplied reference `A` and adjusted
`B` mean. Omit `-NodesPath` when unavailable; never supply guessed defaults.
Only an exact numeric voltage match links a setting node and runtime row.
Subsecond data is outside this prepared view.

## Run an ordinary text analysis

`-MatchedWorkload` is mandatory and is a caller attestation, not automatic
proof. Use `-Simulated` for synthetic inputs. In an allowed, policy-checked
PowerShell child process, representative commands are:

```powershell
# Complete text summary. Add -NodesPath when confirmed settings are available.
pwsh -NoProfile -NonInteractive -File ./scripts/render-vf-comparison.ps1 `
  -Path ./runtime.csv -MatchedWorkload -SummaryOnly

# Lightweight global answer; no runtime-row table.
pwsh -NoProfile -NonInteractive -File ./scripts/render-vf-comparison.ps1 `
  -Path ./runtime.csv -NodesPath ./nodes.csv -MatchedWorkload `
  -SummaryOnly -View Overview

# Direct answers for exact voltage(s), a closed range, or setting-node position(s).
pwsh -NoProfile -NonInteractive -File ./scripts/render-vf-comparison.ps1 `
  -Path ./runtime.csv -NodesPath ./nodes.csv -MatchedWorkload `
  -SummaryOnly -View Detail -Voltage 1000

pwsh -NoProfile -NonInteractive -File ./scripts/render-vf-comparison.ps1 `
  -Path ./runtime.csv -NodesPath ./nodes.csv -MatchedWorkload `
  -SummaryOnly -View Detail -VoltageMin 950 -VoltageMax 1050

pwsh -NoProfile -NonInteractive -File ./scripts/render-vf-comparison.ps1 `
  -Path ./runtime.csv -NodesPath ./nodes.csv -MatchedWorkload `
  -SummaryOnly -View Detail -SettingNode 1,2
```

For SVG, confirm comparability and permission to write a fresh local file, then
use `-Layout Desktop` (default) or `Mobile` and a new `-OutputPath ./vf.svg`.
The existing visual contract and no-overwrite rule remain.

## Choose the smallest useful view

- Use ordinary `-SummaryOnly` for the complete deterministic text result. It is
  usually enough for warm-up change, all voltages, focus, settings and a
  requested distribution.
- Use `-View Overview` when only global counts, temperature completeness, focus
  metadata and availability are needed, especially for a large voltage set.
- Use `-View Detail` when the user already named exact voltage(s), asks for one
  closed voltage range, or names original 1-based setting nodes. Known objects
  do not require Overview first.
- Add `-Distribution` only when the user wants actual sparse clock-frequency
  counts. Ordinary summaries and Overview omit distribution entries. Overview
  with Distribution reports global counts only; Detail returns only the
  selected local runtime voltages. Full `-Distribution` returns the complete
  sparse distribution.
- Explicit `-View Full` is the same complete SummaryOnly result as omitting
  `-View`. There is no script-level Auto view. Choose from the question and
  evidence; do not impose a byte threshold or fixed call sequence.

All query views require `-SummaryOnly`. `-VoltageMin` and `-VoltageMax` are used
together with inclusive bounds; `-Voltage`, a range and `-SettingNode` are the
ordinary selector forms. `-Voltage` accepts a comma-separated list of exact mV
values, for example `-Voltage 950,975,1000`; related known objects can be
combined in one query. Only actual values/nodes are returned: values are not
interpolated, filled, fitted or rounded to a neighbour. For the full selector
grammar, catalogs, combining selectors and exact response fields, read the
[detailed V/F contract](vf-comparison-contract.md) only when that task needs it.

## Read the numbers correctly

- Each window keeps its own sample denominator. For an exact voltage, the
  median is over all observations at that voltage in that window; the reported
  change is late median minus early median. Sample share is count divided by
  that window's samples, not duration.
- Focus is the exact common voltage with the largest combined sample count,
  with lower voltage winning a tie. It may differ from either window's most
  common voltage and is a reference point, not a recommended operating point.
- A supplied setting node records A and B settings, `B - A`, and, when the same
  voltage was observed, the runtime medians and `observed B median - B setting`
  deviation. A is only the supplied reference node. Deviation from a setting is
  not proof of automatic throttling, performance loss or instability.
- No common voltage makes the focus unavailable with `no-common-voltage`; it
  does not mean zero change. A voltage seen in only one window has a real count
  and median on that side and null median/delta plus a missing-side reason on the
  other. A missing setting node's exact runtime match likewise stays null.
- Real observed zero is `"0"`; unavailable values are `null`. Temperature is
  context. Coincident temperature and clock change does not prove that
  temperature was the only cause. Thin samples, different cadences, workload
  changes and unobserved intervals limit interpretation.
- Sparse distribution entries are actual observed clock/voltage pairs and exact
  counts. No Cartesian product or invented frequency is created.

The view reports observed runtime values. It does not reconstruct the complete
V/F curve, prove performance gain, safety, daily stability or a tuning endpoint,
or choose safe voltage/frequency limits or rankings. Existing tuning gates still
apply to any new setting.

## Failure, stale evidence and visual delivery

A successful text view writes one compact UTF-8 JSON object to stdout, exits 0
and leaves stderr empty; it writes no SVG, cache, index or temporary file.
Prepared-input or path failure exits 2 with the fixed summary refusal. Query
syntax, view or selector failure exits 3; a well-formed stale
`-ExpectedEvidenceVersion` exits 4. Never forward raw exceptions, paths or
command diagnostics.

Overview and Detail include an `evidenceVersion` identifying the raw runtime
and optional settings bytes. Pass a trusted prior version as
`-ExpectedEvidenceVersion sha256:<64 lowercase hex>` when the task must detect a
changed input. A stale value means reread the current inputs and analyze again;
do not ignore exit 4. That switch is not available for Full or SVG, and an
evidence version does not verify caller declarations.

Text-only work never requires a chart. When a visual deliverable is wanted or a
visual materially helps and the visual contract fits, use the original
Desktop/Mobile SVG path. Check exit 0 and the complete static SVG; never
overwrite. The [detailed V/F contract](vf-comparison-contract.md) carries the
complete Full/Distribution object, every query/catalog/local-distribution field,
evidence-digest algorithm, resource bounds, exact diagnostics and visual rules.
Read it on demand for those details, not as a prerequisite for ordinary use.
