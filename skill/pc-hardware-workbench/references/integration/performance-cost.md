# Performance and cost comparison (performance-cost-v1)

Use this on-demand view when the user wants to compare the trade-offs between
several configurations: one higher-is-better performance metric, average
power, and optionally temperature. Use single-goal-v1 for goal pass/fail and
adjacency-v1 when the question is whether one step in a known debugging order
was worth taking. This view does not decide stability, a tuning limit, or a
default winner.

One valid record per configuration is enough. Never ask for another run,
another template, a higher score, or a more extreme setting merely to create
the figure. Text-only or non-visual structured results do not require a figure
or `chart-delivery.md`; use
[common non-visual operating rules](analysis-routing.md#common-non-visual-operating-rules).
For visual delivery, apply the permission, local-path and privacy rules in
[chart delivery](chart-delivery.md).

~~~powershell
pwsh -NoProfile -NonInteractive -File ./scripts/render-performance-cost.ps1 `
  -Path ./performance.json -OutputPath ./performance.svg -Layout Desktop

pwsh -NoProfile -NonInteractive -File ./scripts/render-performance-cost.ps1 `
  -Path ./performance.json -SummaryOnly
~~~

Use `Mobile` for a 390-wide view and omit `-Layout` for the 1200-wide default.
Add `-Simulated` only for synthetic input. The SVG command requires an explicit
new local SVG path, writes no file on rejection, and never overwrites. Success
creates one static SVG and exits 0. Rejection exits 2 with one fixed message;
do not forward raw diagnostics. `-SummaryOnly` returns a compact structured
JSON object on stdout instead, as described below.

## Prepare de-identified evidence

Prepare a UTF-8 JSON document of at most 1 MiB from authorized, verified
records. The renderer never reads a raw log, trace, path, account, serial or
device name from this schema. Keep source binding and preparation notes
separately. A source alias is displayed, so it must already be de-identified.

Top-level fields:

- `schemaVersion`: literal `performance-cost-v1`.
- `source`: short de-identified display alias.
- `simulated`: boolean. It must agree with `-Simulated`.
- `metric`: `label`, explicit `unit`, and boolean `ratio`. `ratio` is true
  only when the metric has a proportional meaning, such as a score or mean
  FPS. Set it false for utilization percentages, temperatures, ratios and
  other quantities that do not support `B/A`. The selected metric is
  higher-is-better; a lower-is-better metric belongs on another view.
- `power`: dynamic `label` and literal unit `W`. It means the same-window mean
  power selected for the main metric. Never substitute peak, board and system
  power for one another.
- `temperature`: dynamic `label` and literal unit `°C`.
- `configurations`: one or more records in display order. Each has a unique
  ASCII/CJK alias `id`, a safe display `label`, a confirmed
  `temperatureDefinition`, and a `conditions` object described below.
- `reference`: `highest` or one exact configuration ID. `highest` selects a
  unique comparable maximum. A tie leaves no implicit reference. An explicit
  ID that failed or lacks a valid point stays unavailable; never fall back to
  another ID.
- `focus`: zero or more unique configuration IDs chosen by the user or tied
  to an explicit objective. Preserve this order. The reference itself is not
  repeated as a comparison. No selection omits the trade-off card.
- `order`: null when the real debugging order is unknown, otherwise unique
  configuration IDs in actual order. Never sort by score and never insert the
  default, reference or unselected configuration. Comparisons are only
  between consecutive entries.
- `records`: zero or more evidence records defined below.

Each configuration's `conditions` has non-empty `device`, `workload`,
`window`, `resolution`, `quality`, `upscaling`, `frameGeneration`,
`metricDefinition`, and `powerDefinition`. Use `unknown`, `未知` or `待确认`
when a fact is not confirmed. Metric/power comparison requires every one of
these facts to be known and equal among configurations that otherwise have a
valid point. A changed multi-setting configuration describes the whole set,
not one attributed setting. A different or unknown condition leaves the view
in records-only mode.

`temperatureDefinition` is separate. Temperature may cover only some of the
paired rounds. A definition mismatch or an unconfirmed definition suppresses
only the temperature difference; it does not suppress the valid metric and
power comparison.

## Record shape and evidence precedence

Every record has:

- unique `id`, `configuration`, `kind` (`round` or `summary`), and `state`
  (`completed`, `failed`, `invalid` or `missing`);
- non-empty `reason` for failed, invalid and missing states;
- optional de-identified `source` and `window`; both are required for a
  summary so its common source and window are explicit;
- `metric`, `power`, and `temperature` cells.

A cell has `status` (`valid`, `missing` or `invalid`). A valid cell has an
exact decimal string `value`; missing and invalid cells have a non-empty
`reason`. Numeric text is signed decimal without exponent or redundant leading
zero and has at most nine fractional digits. A measured zero is valid. Never
replace missing, invalid or failed data with zero.

A failed record may retain a reported number for audit, but the whole
configuration is excluded conservatively from candidates, ranking, common
scatter and every adjacent comparison. Its other valid records remain
visible. This prevents a failed high reading from becoming the maximum or
being backfilled from a summary.

Select evidence independently for each configuration before comparing:

1. If any round record exists, use all and only the rounds whose record is
   completed and whose main metric and average power are both valid. Average
   them with equal weight over that same intersection. A metric from one
   round can never be paired with power from another. If rounds exist but the
   intersection is empty, do not fall back to a summary.
2. With no round records, one completed summary may supply the point only
   after its main metric and power are both valid. Multiple summaries are
   ambiguous and are not averaged. A summary never creates a round count.
3. A temperature comparison uses valid temperatures only from the already
   selected round intersection or selected summary. Report its coverage as
   used/selected when it is partial. Its mean does not change the selected
   metric/power denominator. Definition conflicts keep both independent
   original temperature summaries and state that no difference was computed.
   Missing and invalid temperature cells are counted separately.
4. Equal-weight means, not duration-weighted means, are explicit. A summary
   present beside rounds is listed as ignored and never counted again.

The common scatter and highest set contain only gated configurations with a
metric/power point and no failed record. Missing values stay in the original
record view with their reason. “Highest” always means the highest among points
that passed these gates, with every tie retained in input order.

The source table summarizes each field independently for display. If a round
has a valid score but no power, the score remains visible; conversely valid
power and temperature are not erased with the missing score. This display-only
summary never opens a comparison point, ranking, adjacent bar or scatter
position. Partial temperature coverage is printed beside that field, while a
normal complete 1/1 coverage is omitted as repeated noise. If independent
display statistics use a different sample count or mean from the valid paired
intersection used for the temperature difference, the anomaly copy states
both ranges and explains the difference. A computed partial temperature
difference is never also described as completely missing.

## What the renderer computes

All calculations use exact rational arithmetic from the stored decimal values.
Display rounding happens only after subtraction, averaging, ratio selection
and geometry mapping.

For reference A and focus B:

- the metric difference is `B - A`, in its real unit; a unit of `%` shows an
  absolute difference in percentage points;
- retention is `100 * B / A` only when `ratio` is true, `A > 0`, and `B >= 0`;
- a result above 100% is labelled “提高”; a value below 100% is labelled
  “保留” and never displays as a rounded 100%; an equal value says “持平”;
- power saving is `100 * (A - B) / A` only when A power is positive. A
  negative saving is shown as “增加” with a positive magnitude; a saving is
  labelled “降低”;
- temperature uses an absolute difference only. Partial coverage remains
  visible, and a missing/conflicting definition never becomes zero.

The direction word is always visible text, never inferred from colour or a
small auxiliary number. Mobile shows the same meanings as desktop: “保留
99.43%”, “提高 5%”, “平均功耗降低 10.43%”, “平均功耗增加 6.48%”, “持平”,
or “比例不适用” according to the actual field, reference and ratio rules.

Percent displays normally use two decimals. If ordinary rounding would turn
a nonzero change into zero or a value just below 100 into 100, the renderer
adds precision before displaying it. Both boundaries apply to retention: for
example, 1/100000 is 0.001%, never 0%; an exact zero remains measured zero,
and an exact equal value says “持平”. Exact absolute differences are also
shown, so a large-value micro-difference remains traceable. If ratio rules do
not apply, the absolute difference remains valid and the ratio says it is not
applicable.

When exactly two comparable focus configurations exist, the card adds one
sentence comparing the second with the first using their explicit labels.
Multiple focus entries remain in input order and paginate without omission.

## Structured summary (SummaryOnly)

`-SummaryOnly` runs the same input validation and the same
`Parse-PerformanceInput`, `Get-Evidence`, `Get-Core-Condition-Issues`,
`Test-Temperature-Comparable` and `Analyze-Performance` calculation path
before SVG layout or drawing begins. It never calls the SVG builder and never
writes an SVG, directory, or temporary file.

On success stdout contains exactly one compact UTF-8 JSON object followed by a
newline, stderr is empty, and the process exits 0. On rejection the process
exits 2, stdout is empty, and stderr is the fixed safe diagnostic
`Performance and cost summary rejected. Check local path and prepared input.`.
`-SummaryOnly` cannot be combined with `OutputPath` or `Layout`, including
an explicitly supplied default `Layout Desktop`. Passing
`-SummaryOnly:$false` retains the original SVG command and rejection
protocol.

The object identifies itself with `summaryVersion: "1.0"`,
`kind: "performance-cost-summary"` and
`inputSchemaVersion: "performance-cost-v1"`. Its explicitly projected
fields are:

- `simulated`, `metric` (`label`, `unit`, `ratio`), `power` and
  `temperature` model metadata;
- `analysis`: `mode` (`compare` or `records`), configuration counts,
  and structured `issues` such as `condition-conflict`,
  `condition-unknown` or `insufficient-joint-point-configurations`.
  `configurationCount` is the number of prepared configurations;
  `jointPointConfigurationCount` counts configurations whose
  `evidence.joint.available` is true, including a configuration with a valid
  joint metric/power point that is excluded from comparison by another failed
  record; `comparableConfigurationCount` counts configurations whose
  `evidence.comparison.eligible` is true and remains zero in records-only
  mode;
- `reference`: the original `requested` value, `effective` value,
  `selectionMethod` (`unique-highest` or `explicit-id`), the evaluated
  `highest` ID set/tie state, and a stable `unavailableReasonCode`;
- `configurations` in input order. Each keeps its ID and de-identified label,
  independent field summaries, the paired metric/power/temperature mean and
  coverage, record counts, comparison eligibility/exclusion codes, and a
  whitelisted record list. Each record identifies `sourceType` (`round` or
  `summary`), state, whether it entered the joint point and which independent
  fields adopted it, plus cell status/value. Raw reasons, source aliases,
  windows, condition strings and temperature-definition text are not copied;
  only fixed reason codes and `reasonPresent` booleans are exposed;
- `focus` in the requested order, including non-participating entries. A
  compared candidate carries `metricDelta`, `retentionPercent`,
  `powerDelta`, `powerSavingPercent`, `temperatureDelta` and
  per-result `unavailableReasons`. Missing, failed, reference and otherwise
  excluded candidates keep their stable `reasonCodes` and null results;
- `adjacent`: whether `order` was actually supplied, that exact order, and
  only its consecutive pairs. Each pair states `valid`, `from`, `to`,
  changes and interruption reason codes. A failed or unavailable endpoint
  breaks the pair; an absent order creates no inferred sequence;
- fixed `limitations`: `differences-are-observed-values` and
  `measurement-error-and-run-variation-not-excluded` state that observed
  differences do not exclude measurement error or run variation;
  `does-not-quantify-run-variation` keeps the evidence boundary that the
  summary does not estimate unsupported variance. The remaining tokens state
  that it does not certify daily-use stability, establish a hardware
  capability limit, rank or recommend configurations, or set an
  efficiency/value threshold.

The summary uses this exact rational precision contract:

- A real terminating rational is emitted as one canonical exact decimal
  string. For example `100`, `99.995` and measured zero `"0"` are exact;
  missing or inapplicable results are JSON `null`, never zero.
- A non-terminating or otherwise non-decimal rational is emitted as
  `{"numerator":"…","denominator":"…","approximate":"…"}`. The first two
  fields are reduced exact BigInteger strings; `approximate` is explicitly a
  readable approximation and may use decimal or scientific notation. Never
  treat `approximate` as the exact value when the fraction is available.
- No value is reconstructed from SVG text, geometry, a formatted percentage
  or binary floating-point arithmetic. `metricDelta`, `powerDelta` and
  `temperatureDelta` remain candidate minus reference;
  `retentionPercent` remains `100 * candidate / reference`;
  `powerSavingPercent` remains
  `100 * (referencePower - candidatePower) / referencePower`. Existing ratio,
  positive-denominator and temperature-definition gates still decide whether
  each result exists.

Stable codes distinguish why a result is absent. Examples include
`ratio-disabled`, `retention-reference-not-positive`,
`retention-candidate-negative`, `power-saving-reference-not-positive`,
`temperature-missing`, `temperature-definition-conflict`,
`temperature-definition-unconfirmed`, `candidate-is-reference`,
`reference-unavailable`, `analysis-records-only` and prefixed
`from-`/`to-` endpoint codes. The JSON is a deterministic projection for
text answers and Agent decisions; it does not add a recommendation, composite
score, stopping threshold, retest requirement or stability certification.

## Reading the chart

The scatter uses actual average power on x and the main metric on y. Its
domain and ticks are generated from the current exact values. The upper-left
direction means lower power and higher metric. Focus points use a cyan outer
ring, every highest point uses a copper diamond, and the reference is stated
separately when it differs. Other points are blue. Coincident exact points
share one marker and list every ID. Dense point sets use numbered markers and
a complete legend below the plot instead of discarding or moving a centre.

Adjacent rows subtract later minus earlier. Metric and power have independent
scales, each shared across all rows and pages in that section and each
including a real zero position. A positive bar extends right, a negative bar
extends left, and a zero has no bar. Titles, signs and text colours follow the
computed direction. Bar lengths in the two columns are never compared as an
efficiency ratio. A failed, missing, invalid or otherwise unavailable
endpoint breaks that pair; the renderer never bridges the gap.

Desktop uses the V4 hierarchy: two focus candidates side by side, scatter and
adjacent change side by side, then a compact source table with configurations
as columns. The two candidate columns share name, metric-label, primary-value
and auxiliary-value baselines. The scatter plot and adjacent data rows share
one top and bottom grid; row height grows from the common available height,
and each name/bar/value group is vertically centred. Scatter labels prefer a
position above their exact, unmoved data point and avoid collisions only when
necessary. Outermost long axis ticks use an edge-aware anchor and may omit
crowded interior captions while preserving both exact range endpoints.

Multiple focus entries paginate in pairs. Mobile shares numeric column
headings and keeps configurations in rows. Legal long Chinese, English or
mixed names wrap and increase the affected header, row or page height; they
are never compressed with `textLength`, clipped or dropped. Space-constrained
scatter and adjacent labels use unique short IDs, while the full legal names
remain in the focus comparison and compact source table. Normal rows use
short local zero guides; rows with a failed, missing or otherwise
non-comparable endpoint break the pair and do not draw a zero guide through
the explanation text.

The compact source table retains all configurations with at least one valid
original field. Failed-only configurations with no valid field stay visible in
the anomaly note together with any reported values. The same evidence
mechanism is not repeated under every normal row: complete 1/1 coverage,
normal summary mechanics and ordinary round counts remain in evidence
metadata or a single shared caption. Missing, invalid, failed, partial
coverage, ignored summaries and source conflicts appear in one visible anomaly
block. One record may show that a score difference could lie within ordinary
run variation; it never demands a retest and does not prove long-term
stability, equal application scaling or a tuning ceiling. An unambiguous
`base`/`base` pair is shown as “默认配置” in Chinese views instead of repeating
the ID. Shared limitations are stated once as a caption rather than repeated
under every ordinary configuration.

The browser geometry audit, independent numeric recalculation, semantic
checks and mutation harness are release-review tools outside the Skill
runtime. The renderer and Portable copy require only PowerShell and emit one
static SVG; they do not load a browser, Python, network resource or paid
model during normal use.

## Safety, privacy and limits

Physical danger and unresolved instability retain the existing stop rules.
Historical analysis remains read-only unless separate permission authorizes a
new action. The renderer does not collect hardware, change a setting, choose
a best profile or imply that one has enough evidence for tuning.

Input follows local read and explicit-output path checks. Network paths,
reparse-point traversal, existing outputs and partial failure writes are
rejected. The SVG contains the prepared-input SHA-256, mode, aliases, exact
displayed calculations in static metadata, dynamic domains and data-driven
geometry. It contains no script, active content, image, foreign object or
external link. There is no general canvas-height cap: dense evidence grows
vertically or paginates so names, values, failures and limitations remain
readable. Construction is still limited to 8 Mi UTF-16 code units. If a legal
view exceeds that construction resource, fail closed and request explicitly
narrower authorized views rather than dropping records, shrinking essential
text to an unreadable size or hiding anomalies. Exact calculations use the
same rational representation in Windows PowerShell 5.1 and PowerShell 7, and
metadata escaping is normalized so identical prepared evidence produces
byte-identical SVG output across both supported engines.
