# Configuration comparison (comparison-v1)

Use this view for completed configurations when a structured comparison or a
visual comparison clearly helps the user compare records. For text-only or
non-visual structured results, use the supported `-SummaryOnly`/query contracts
under [common non-visual operating rules](analysis-routing.md#common-non-visual-operating-rules);
do not read `chart-delivery.md`. For SVG/visual delivery, use the chart permission,
path, privacy and delivery rules in [chart delivery](chart-delivery.md). Get
authorization for every write including any new intermediate. Use an approved,
de-identified `comparison-v1` attachment or prepare it from authorized, verified
run summaries. Never reinterpret a rejected file, raw log or `run-summary-v1`
table as `comparison-v1` to bypass a reader. Use the dedicated renderer directly
with PowerShell 7 in MXC after the normal policy check. Stop on policy denial.
This is independent of PCWB and chart packs.

```powershell
pwsh -NoProfile -File ./scripts/render-run-comparison.ps1 `
  -Path ./runs.csv -OutputPath ./compare.svg -Layout Desktop

pwsh -NoProfile -File ./scripts/render-run-comparison.ps1 `
  -Path ./runs.csv -SummaryOnly
```

Use `Mobile` for a narrow SVG. Supply a new local SVG path. Check exit 0 and
parse the resulting SVG. A rejection ends this path. Never send private errors.
The SVG includes the SHA-256 of the prepared bytes, group aliases, mode,
comparison state, counts, labels, units and statistics. Keep the original source
binding and transformation record separately. Do not include paths, names,
serials or private identifiers even as labels. Inspect before sharing.

## Data and responsibility

Use UTF-8 with optional BOM, unquoted commas, LF or CRLF, one row per run.
The first five header cells are literal, then one or more distinct `Name[unit]`
columns. Keep the same unit and measurement definition throughout a column.

```text
group,label,upscaling,comparison,run,平均帧率[FPS],平均板卡功耗[W]
A,默认,quality,base,1,120,425
B,降压,quality,matched,1,124,370
C,降压,balanced,different,1,134,370
```

- Use group aliases starting with A–Z, followed by up to five uppercase letters
  or digits. Run IDs are positive integers up to nine digits, unique per group.
  Repeat metadata exactly. Labels up to 48 characters and metric names up to 32
  use Chinese or ASCII letters and digits, internal spaces, parentheses, plus,
  underscore or hyphen. Metric names also allow `%`. Units up to 12 characters
  support e.g. `FPS`, `W`, `°C`, `FPS/W` and `%`. Never infer units from
  magnitudes.
- Select exactly one base group. Set upscaling to `native`, `quality`,
  `balanced`, `performance`, `other` or `unknown`. Declare `matched` only after
  the user or source has verified the same device, workload, scene, resolution,
  graphics and frame generation settings, measurement method, duration and
  thermal conditions except the intended change. The renderer checks only that
  a `matched` group is not `other`/`unknown` and that its upscaling mode matches
  the base. It cannot establish the other conditions. Record any discrepancy.
- Use `different` for changed conditions, `unknown` for insufficient evidence
  and `incompatible` for non-comparable tests. Each retains its own descriptive
  statistics, but none produces a cross-configuration difference. Keep
  incompatible measurements with different semantics in separate figures.
  Explain confounders and suggest the smallest controlled retest. No causal,
  stability, safety or keep/revert verdict follows from this view.
- Supply finite signed decimal cells (up to nine digits either side, no
  exponent, no redundant leading zeros) or empty for missing. Never substitute
  zero. For efficiency supply per-run FPS divided by positive mean board watts
  from that same window. Leave unpaired values empty. Never divide group means
  or derive 1% Low from average FPS. Document any rounding and aggregation
  method.
- To change the comparison basis, prepare a new table with exactly one `base`
  declaration on the selected group and obtain fresh authorization for any SVG
  write. State the chosen basis and why it fits the user's question. Changing a
  row label does not change a basis, and group order never chooses it.

## Structured summary without SVG

`-SummaryOnly` uses the same `Read-TableBytes` and `Parse-Table` path, first
appearance order, configuration metadata, base selection, matched-mode gate,
equal-weight Decimal statistics and `Get-Delta-Result` calculation as the SVG
path. `Parse-Table` skips only the SVG canvas prechecks in this mode and applies
the separate resource budget below. Summary mode never calls
`Draw-Comparison`, a drawing helper, layout, coordinate, font or SVG builder,
and never writes a file, directory, temporary artifact or persistent record.

On success, stdout contains exactly one compact UTF-8 JSON object plus a
newline, stderr is empty and exit is 0. Rejection exits 2 with empty stdout and
only `Run comparison summary rejected. Check local path and prepared table.`.
`-SummaryOnly` conflicts with `-OutputPath` or an explicitly supplied `-Layout`,
including explicit default `Layout Desktop`. Passing `-SummaryOnly:$false`
preserves the original SVG command and rejection protocol, including required
`OutputPath`. Existing 1 MiB, UTF-8, CSV, column, field, metadata, numeric,
path and privacy validation continues to apply.

The whitelisted object starts with `summaryVersion: "1.0"`,
`kind: "run-comparison-summary"` and `inputSchemaVersion: "comparison-v1"`.

- `deltaConvention` fixes `referenceSide` as `base`,
  `absoluteDelta` as `candidateMean - baseMean`,
  `relativeChangePercent` as `(candidateMean / baseMean - 1) * 100`,
  relative unit `%`, and the absolute unit for a percent metric as
  `percentage-points`.
- `metrics` follows input column order. Each definition appears once as
  `{index, label, unit, absoluteDeltaUnit, absoluteDifferenceSemantics}` instead
  of repeating names and units inside every configuration. For `%`,
  `absoluteDeltaUnit` and `absoluteDifferenceSemantics` are both
  `percentage-points` and relative change is in `%`. For other units,
  `absoluteDeltaUnit` preserves the original unit and the semantics are
  `same-unit-difference`. A Celsius absolute difference is a temperature-scale
  interval; its arithmetic percentage is retained only for compatibility and
  is not automatically a proportional benefit.
- `analysis` distinguishes configuration counts, metric counts, raw run-record
  count, base group ID, counts by declared comparison state, and counts in the
  explicit unit `configuration-x-metric`. It reports configuration-metric cells,
  non-base comparison cells, available/unavailable absolute and relative
  changes, unavailable metric cells, missing raw observations, unavailable
  reason counts, and the two resource limits.
- `configurations` stays in first-appearance `order`. Each records its ID,
  de-identified label, normalized `upscaling` and `comparison` declaration,
  `isBase`, `runCount`, and
  `upscalingModeConsistencyStatus` (`reference`,
  `matches-base-upscaling-mode` or `not-evaluated`). The last value reports only
  the upscaling-mode check; it is not a claim that the script independently
  verified devices, workloads, scenes or all test conditions.
- Each configuration has one `metrics` item per input metric, referenced by
  `metricIndex`. It reports `validCount`, `totalCount`, `missingCount`, exact
  `min`/`mean`/`max`, `availability` and `unavailableReason`. Every valid run
  has equal weight. Missing values use `null`, never zero. A constant or
  singleton has equal bounds and mean. A fully missing metric has
  `validCount: 0`, `availability: "unavailable"`,
  `unavailableReason: "no-valid-observations"`, and null statistics. Each
  metric uses its own valid/total denominator.
- The base configuration has `change: null` for every metric and never
  fabricates `0%`. Every non-base configuration and metric has a `change`
  object with the base reference ID, independent `absoluteAvailable` /
  `absoluteDelta` and `relativeAvailable` / `relativeChangePercent`, plus
  nullable `absoluteUnavailableReasonCode` and
  `relativeUnavailableReasonCode`. An available value has a reason `null`; an
  unavailable value is `null` with a stable code.

Stable gate priority is fixed to preserve the existing SVG behavior:

1. A missing candidate metric returns `candidate-unavailable` for both changes.
2. A declared `different`, `unknown` or `incompatible` state returns
   `declared-different`, `declared-unknown` or `declared-incompatible`; its own
   statistics remain available.
3. With candidate data but a missing base metric, both changes are unavailable
   with `base-unavailable`.
4. Otherwise the declared state is `matched` and both means exist, so
   `absoluteDelta` is available even when the base mean is zero/negative, the
   candidate mean is negative, or the series cross zero. Relative change is
   gated independently: a zero/negative base mean returns
   `base-mean-nonpositive`; otherwise a negative minimum on either side returns
   `negative-observation`. Both suppress percentage even when a positive group
   mean contains negative observations.

All numeric strings use invariant-culture `[decimal]`, never a double or visible
SVG text such as `<0.1%`, `>9999%`, `基准`, `缺失`, `不可比`, `待确认`, `单列` or
`—`. Real zero is `"0"`; missing or unavailable is `null`. Tiny signed changes
retain their exact sign and magnitude, and changes above 9,999% retain their
computed Decimal value. The summary keeps the finite precision and
operation-order rounding of the existing Decimal core; it does not claim
infinite precision or introduce a second statistical formula.

Fixed `limitations` are:

`results-rely-on-input-declarations-and-observations`;
`script-cannot-independently-verify-all-test-conditions`;
`valid-run-counts-may-differ-by-metric`;
`unbalanced-missingness-may-cause-selection-bias`;
`observed-differences-do-not-exclude-measurement-error-or-normal-variation`;
`min-max-describe-existing-records-only`;
`mean-difference-is-not-paired-run-difference`;
`arithmetic-percent-change-does-not-automatically-mean-improvement`;
`metric-direction-not-inferred`;
`no-statistical-significance-certification`;
`does-not-prove-long-term-stability-or-recommend-adoption`;
`decimal-results-are-limited-by-existing-decimal-precision`.

Do not infer direction from metric names, units or magnitudes. Low latency,
low power and high frame rate have different value directions; the Agent
explains direction from the user's goal and evidence. Do not derive 1% Low from
mean FPS, divide group mean FPS by group mean power, join different windows,
impute missing values, treat run numbers as pairing, invent conditions, rank or
score configurations, or claim long-term stability or safety. An already
supplied per-run `FPS/W` column is valid because each cell is an observed input
value.

The input remains bounded to 1 MiB. Summary projection adds two fail-closed
resource bounds: at most 4,096 metric definitions and at most 16,384
configuration-by-metric cells. Each cell allocates both the parser statistic
and the projected statistic/change objects; bounding their product before
allocating a new configuration's statistics prevents a compact CSV with many
empty cells from amplifying each input cell into an unbounded object
projection. These are memory/projection limits rather than fixed configuration
or retest targets.
Exceeding either rejects the entire summary safely and never trims metrics,
configurations or runs. The full summary reports both limits. Default SVG
continues to enforce its unchanged 32,760-unit canvas and 8-million UTF-16
construction limits.

## Structured query projections

The stable `comparison-v1` input still uses `-SummaryOnly` for structured
reading. Without additional parameters it returns the complete
`run-comparison-summary` v1 bytes above. New projections require `-SummaryOnly`
and are selected only through `-View Overview` or `-View Detail`; they never
change the default SVG path. `-View Full` is an optional explicit spelling of
the unchanged complete v1 summary and emits no new wrapper. `Auto` is not a
script option: the Agent chooses the depth from the task and evidence.

```powershell
pwsh -NoProfile -NonInteractive -File ./scripts/render-run-comparison.ps1 `
  -Path ./runs.csv -SummaryOnly -View Overview

pwsh -NoProfile -NonInteractive -File ./scripts/render-run-comparison.ps1 `
  -Path ./runs.csv -SummaryOnly -View Detail -Configuration A,B -Metric 1,2

pwsh -NoProfile -NonInteractive -File ./scripts/render-run-comparison.ps1 `
  -Path ./runs.csv -SummaryOnly -View Detail `
  -Catalog Configuration -CatalogStart 1 -CatalogCount 50
```

### Discovery: configuration and metric catalogs

An Overview does not embed either catalog. This keeps it global and small;
an Agent that does not yet know IDs or indices reads only the directory needed.
`-View Detail -Catalog Configuration|Metric -CatalogCount N` is a whitelisted
catalog projection. `-CatalogStart` defaults to 1 and `-CatalogCount` is a
required positive integer when a catalog is requested. Both accept canonical
positive integers only; invalid values or use with statistic selectors are
query errors.

A configuration entry has `index` (1-based first-appearance order), `id`,
`label`, `upscaling`, `comparison`, `isBase` and `runCount`. A metric entry has
`index`, `label` and `unit`. Labels may repeat and are never selectors.
Catalog output does not construct or return per-configuration statistics.

The coverage records `status`, `totalCount`, `requestedStart`,
`requestedCount`, `returnedStart`, `returnedEnd`, `returnedCount`, `hasMore`,
`nextStart`, `notReturned` and `furtherQueries`. A range extending past the end
returns only the remaining real entries and sets `hasMore: false`. A start past
the end is a successful JSON `not-found` response with zero entries and the
true total. `nextStart` and `furtherQueries.nextRange` show how to continue.
Every legal object is therefore reachable without a sampling limit, truncation
or an inferred “all objects fit” assumption.

### Statistics Detail selectors

`-Configuration` accepts comma-separated stable IDs and/or original 1-based
configuration indices. IDs are ordinal case-sensitive: `A` is valid input ID
syntax while `a` is a query error, never an alias. `-Metric` accepts
comma-separated positive 1-based metric indices; there is no label lookup.
`-AllConfigurations` and `-AllMetrics` explicitly select that whole dimension.
The two forms cannot be mixed on the same dimension.

At least one dimension must be selected. When only configurations are supplied,
metrics are implicitly all; when only metrics are supplied, configurations are
implicitly all. The response states `explicit`, `all` or `implicit-all` in
`selection`. IDs and indices may be mixed. Duplicate tokens, two selectors that
resolve to the same object, malformed IDs/indices, empty tokens, and invalid
mode/range combinations reject the entire request. Results always use original
configuration and metric order, regardless of request order.

Well-formed but unknown uppercase IDs and positive indices beyond the real
count are not malformed syntax. They return exit 0 JSON with
`coverage.status: "not-found"`, `result: null`, the full global analysis and
the safe unresolved selector kind/value; a mixed request never returns partial
detail. Lowercase/non-ID text, zero, leading-zero indices and non-integers are
query errors instead.

### New response objects

Both new views start with `queryVersion: "1.0"`, `kind:
"run-comparison-query"`, `view`, and `evidenceVersion`. `evidenceVersion`
contains `algorithm: "sha256"`, `canonical: "raw-input-bytes"`, `value:
"sha256:<lowercase hex>"` and `inputBytes`, all derived from the one byte array
that was actually parsed. `-ExpectedEvidenceVersion` accepts that exact
lowercase token. A mismatch rejects before parsing/output with exit 4. A new
input produces a new version even at the same length; callers must not join
different versions.

Overview top-level fields are `queryVersion`, `kind`, `view`, `evidenceVersion`,
`global`, `coverage` and `limitations`. It never has `result`. `global` carries
the full `deltaConvention` and `analysis` from all input objects, including the
global base, all state/reason counts, denominators and resource limits.
`coverage.returned` is explicit that configuration, metric-definition and
statistic detail count is zero. `coverage.notReturned` gives each omitted kind,
its count and `available-not-returned` (or `none`), while `furtherQueries`
names the catalog/statistics selectors. The view completes full validation and
global counting before projecting; it does not build complete summary DTOs and
filter JSON text.

Statistics Detail has `selection`, full `global`, `result`, `coverage` and the
same limitations. `result.metrics` contains only selected definitions and
`result.configurations` only selected configurations, in original order;
each projected configuration/metric is the exact existing v1 object. Selecting
a legal incompatible configuration, an unavailable metric or a configuration
while omitting the base remains a successful read of those real objects.
Missing statistics stay null with stable unavailable reason codes; the global
base and analysis are unchanged. `coverage.wholeInputMatrixSelected` is true
only when every configuration and metric is returned; a subset is never
reported as the full experiment.

Catalog uses the same outer identity/evidence fields, `selection.kind:
"catalog"`, `result.catalog`, `result.entries`, coverage range fields and the
same limitations. `selection.range` records the requested start/count.

`limitations` retains the exact stable v1 code list. Success stdout remains one
compact UTF-8 JSON object plus a platform newline; stderr is empty. New views
perform no file, directory, temporary, cache or persistent write.

### Query errors and fixed diagnostics

- Exit 2 keeps the existing summary input/path rejection message for invalid
  prepared data or the existing `SummaryOnly` option conflicts.
- Exit 3 with empty stdout and only `Run comparison query rejected. Check view
  and selectors.` covers unsupported/mismatched view syntax, new parameters
  outside `-SummaryOnly`, Overview selectors, empty/duplicate/conflicting
  selections and invalid catalog ranges/expected-version syntax.
- Exit 4 with empty stdout and only `Run comparison query rejected. Evidence
  version does not match the current input.` covers a well-formed stale
  expected version.

All three reject without raw exceptions, paths, filenames, internal script
locations or user-entered invalid tokens. A successful `not-found` is distinct
from invalid syntax, unavailable data and a version mismatch.

## Reading the chart

Each metric uses its own zero-inclusive scale. Rows show valid/total, range,
arithmetic mean and relative change from unrounded means. Interpret all rounds
with equal weight. Mention unequal coverage and possible selection effects.
A dark interval spans minimum to maximum. Short ticks outside the bar locate
the mean. A singleton or constant has no artificial spread. Signed intervals
may cross zero. If the base mean is nonpositive or either series includes a
negative reading, omit percentages. Read the three visible detail lines below a
row when compact endpoint labels would coincide, a span is below 0.001 SVG
units or an absolute endpoint reaches 100,000. These lines show the stored
decimal bounds and mean, including for large singletons. The shaded span
remains proportional even when too small to resolve at screen scale. Never
infer zero variation from its appearance. No ranking by color. Group order
follows first appearance and non-base colors cycle. Do not infer stability from
narrow ranges.

Input is bounded to 1 MiB, canvas height to 32,760 units and SVG construction
to 8 Mi UTF-16 code units. If a view exceeds resources, disclose the constraint
and propose explicit smaller views preserving the baseline and all groups.
Never silently trim runs or configuration rows.
