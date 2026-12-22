# Adjacent benefit detailed contract (adjacency-v1)

This on-demand contract accompanies the [adjacent-benefit main guide](adjacent-benefit.md). Read it only when complete returned fields, selector and unresolved result contracts, provenance declarations, objective-phenomenon codes, detailed version rules, resource boundaries or full visual rules are needed. Ordinary analysis stays in the main guide.

The summary identifies itself with `summaryVersion: "1.0"`,
`kind: "adjacent-benefit-summary"` and
`inputSchemaVersion: "adjacency-v1"`. It projects:

- `metrics` in input order as `{key, role, label, unit}`;
  `hasCost` says whether a cost definition exists. Metric definitions are
  not copied;
- `analysis` with `configurationCount`, `adjacentPairCount`,
  `conditionComparablePairCount` (the pure condition gate),
  `comparisonEligiblePairCount` (recorded endpoints, declared matched and
  conditions pass), `explicitlyPairedPairCount`,
  `validBenefitDeltaPairCount` and `validCostDeltaPairCount`;
- `configurations` in real `order`. Each keeps ID, de-identified
  label, order, status, whether a status reason exists and the original declared
  comparison state. Its independent `benefit` and optional `cost`
  statistics state the adopted value, `sourceType`
  (`round`/`summary`/`none`), evidence state, unavailable reason,
  adopted observation IDs and counts for valid/total rounds, summaries,
  adopted/ignored summaries and failed/invalid/missing observations. A summary
  value never creates a round count;
- `pairs` only for real consecutive order. Each retains raw declared and
  effective states, `conditionsComparable`, `comparisonEligible`,
  fixed `reasonCodes`, separate benefit/cost delta objects and explicit
  pairing. Raw reason text, paths and condition values are excluded;
- `pairs[].benefitDelta` and `pairs[].costDelta` use
  `to-minus-from`: `delta = B - A` for full adopted means. A positive
  cost delta is an increase and a negative cost delta is a decrease; chart
  mirroring never reverses the numeric value. Unavailable delta values are JSON
  `null` with a stable reason code, never zero;
- `pairing` uses only valid benefit `round` observations with the
  same explicit non-empty `group`. Duplicate detection and matching are
  case-insensitive for a metric: `g1` and `G1` are duplicates within one
  configuration and match across configurations; `differences[].group` preserves
  the B observation spelling. It reports independent valid-round counts,
  matched count, A/B unmatched counts, `matchedVolume`
  (`none`/`single`/`multiple`), `coverageStatus`
  (`not-applicable`/`no-valid-rounds`/`no-explicit-matches`/`partial-match`/`complete-match`),
  `blockedByConfiguration`, every `{group, delta}` in B observation
  order (duplicates retained), paired mean/minimum/maximum and separate
  up/equal/down counts. With no match, matched count is 0 and paired
  mean/min/max are null. One matched group reports its observed delta without
  claiming a variation range.

All numeric fields are invariant-culture strings taken directly from the
existing model's `[decimal]` values via `Num`. No SVG display text,
double conversion or extra display rounding is used. Real zero is `"0"`;
missing/unavailable is `null`. Repeating values retain the finite precision
and operation-order rounding of the existing Decimal core; the summary does not
claim mathematical infinite precision or recalculate values in a new rational
framework.

Fixed `limitations` tokens are:

`differences-are-observed-values`;
`measurement-error-and-normal-test-variation-not-excluded`;
`single-result-does-not-prove-stable-benefit`;
`pairs-represent-only-explicitly-confirmed-matches`;
`paired-min-max-describe-observed-values-only`;
`zero-difference-means-numeric-equality-only`;
`no-statistical-significance-test`;
`does-not-prove-long-term-stability-or-hardware-capability-limit`;
`does-not-recommend-configuration-or-stopping-threshold`;
`decimal-results-are-limited-by-existing-decimal-precision`.

The summary sets no new configuration, retest or byte-count hard cap and does
not truncate legal evidence. It adds no Compact/Detail mode, recommendation,
significance test, value threshold or automatic stopping rule.

## Structured views (R1)

The complete v1 summary remains the default. Three logical views are accepted
only together with `-SummaryOnly`:

```powershell
# Unchanged complete v1 summary. These two commands are byte-identical.
pwsh -NoProfile -File ./scripts/render-adjacent-benefit.ps1 `
  -Path ./step.json -SummaryOnly
pwsh -NoProfile -File ./scripts/render-adjacent-benefit.ps1 `
  -Path ./step.json -SummaryOnly -View Full

# Compact global directory and objective counts.
pwsh -NoProfile -File ./scripts/render-adjacent-benefit.ps1 `
  -Path ./step.json -SummaryOnly -View Overview

# Selected adjacent pairs, with complete explicit-group differences.
pwsh -NoProfile -File ./scripts/render-adjacent-benefit.ps1 `
  -Path ./step.json -SummaryOnly -View Detail -Pair R3:R4,R4:R5
```

`-Pair` accepts a comma-separated list in one argument; PowerShell 5.1 and 7
also allow an unquoted comma list or a `string[]` value. Each item is trimmed.
Supported items are:

- a 1-based adjacent-pair ordinal in the original configuration order, such as
  `1` or `4`;
- the exact ordered stable IDs of two adjacent configurations, such as
  `R3:R4`.

Display labels are never selectors. `R4:R3` is a reversed request, not an alias
for `R3:R4`. A known ID pair that is not adjacent is not an alias for the
nearest pair. Unknown well-formed IDs and ordinals outside `1..adjacentPairCount`
are legal unanswered selectors: exit is 0 and the response has structured
`coverage.status: "not-found"`, `result: null`, and one `unresolved` entry per
such request. A reversed request additionally carries `status:
"direction-reversed"` and `allowedSelector`; known non-adjacent IDs carry
`status: "not-adjacent"`; unknown IDs carry `unknownIds`. If a request mixes a
known and an unresolved selector, the response is also `not-found` with no
partial pair or configuration body.

Malformed tokens, an empty selection, `-View Detail` without `-Pair`, a
selector passed to Overview or Full, a new-view parameter without
`-SummaryOnly`, an unknown view name, and OutputPath/Layout use with a new view
are query errors. They exit 3 with empty stdout and exactly:
`Adjacent benefit query rejected. Check view, selectors and evidence version.`
The message never echoes a selector, path, exception, input, or script
location. A well-formed stale ExpectedEvidenceVersion exits 4 with empty stdout
and exactly: `Adjacent benefit query rejected. Evidence version does not match
the current input.` Ordinary v1 summary and SVG rejections keep their original
messages and exit 2. In PowerShell command mode, a native script `exit` may be
normalized by the host; file invocation is the protocol of record.

When a request resolves completely, selectors are deduplicated and returned in
original adjacent-pair order regardless of request order. A numeric ordinal and
an ID token that resolve to the same pair are both recorded in
`selection.resolved[].requestedBy`, while that pair is returned once.
`requestedReferenceCount`, `resolvedPairCount` and
`deduplicatedReferenceCount` make the normalization explicit. Shared endpoints
are likewise projected once, in original configuration order.

### Evidence version and declared provenance

Both new views start with `queryVersion: "1.0"`,
`kind: "adjacent-benefit-query"`, `view: "overview"` or `"detail"`, and:

```json
{"algorithm":"sha256","canonical":"raw-input-bytes","value":"sha256:<64 lowercase hex>","inputBytes":9229}
```

The digest covers every raw byte of the single prepared input actually read,
including whitespace and ignored fields. It therefore changes for an
equal-length content edit and is identical for different selections of the
same bytes. `-ExpectedEvidenceVersion sha256:<digest>` is accepted only by
Overview and Detail; it is never inferred from a filename or recomputed from a
subset.

`provenance` mirrors the input contract without upgrading an assertion into a
verified fact. `sourceAlias` is the root `source` text and is explicitly an
opaque display alias that is not verified. `inputSchemaVersion` is
`adjacency-v1`. `sourceType` and `simulated` are JSON `null` because that
contract has no typed origin or simulation declaration;
`originDeclarationStatus` is `not-provided-by-input-contract`. A fixture named
"simulated", a path, numbers, labels or words inside the free-text alias are
not promoted into a provenance declaration. Existing inputs and Full output
are unchanged.

### Overview contract

Overview top-level keys, in order, are `queryVersion`, `kind`, `view`,
`evidenceVersion`, `provenance`, `deltaConvention`, `metrics`,
`configurationOrder`, `analysis`, `adjacentPairs`, `objectivePhenomena`,
`coverage`, `limitations`. It is a global overview: every legal input object is
represented, with no sampling, truncation or favorable-pair selection.

- `deltaConvention` is `to-minus-from`; `metrics` lists input-order `key`,
  `role`, `label`, `unit`, and `configurationOrder` lists original `order` and
  stable `id` values.
- `analysis` retains the seven v1 global counts and adds unavailable-delta
  counts, `issueCounts`, `configurationStatusCounts`
  (`recorded`/`failed`/`invalid`), raw `observationStatusCounts`
  (`total`/`valid`/`failed`/`invalid`/`missing`),
  `configurationMetricEvidenceStateCounts`, `pairEffectiveStateCounts`, and
  `pairingCoverageCounts`. A valid summary is counted as a valid observation
  even when ignored; adoption remains visible only in Detail endpoint
  statistics.
- `adjacentPairs` is the complete compact directory. Each entry has
  `pairIndex`, `selector`, `from`, `to`, `effectiveState`,
  `conditionsComparable`, `comparisonEligible`, `reasonCodes`, compact
  `benefitDelta`/`costDelta` (`available`, `value`, `reasonCode`), compact
  `pairing` (`comparisonAvailable`, `matchedCount`, nullable unmatched counts,
  `coverageStatus`), and matching `phenomenonCodes`. Global metric definitions
  supply names, units and roles; they are not repeated per delta.
- `coverage.status` is `overview-complete`. Returned directory counts and
  `notReturned` objects state what Detail can obtain: full endpoint statistics,
  raw observations and every explicit-group difference are intentionally not
  duplicated in Overview. `furtherQueries.detail` gives the selector parameter
  and accepted forms.
- `limitations` uses stable tokens for unverified input declarations, unverified
  free-text alias, absence of typed origin/simulation declarations, numeric
  direction, explicit-group constraints, separate denominators, null versus
  zero, descriptive-only phenomena and existing Decimal limits.

Overview never serializes Full JSON and filters it. Like Full it first runs the
same `Parse-Input`; it then constructs whitelisted compact projections and
objective facts directly from that model.

### Detail contract

Detail has the same identity, evidence version, provenance, convention and
metric metadata, followed by `selection`, `result`, `objectivePhenomena`,
`coverage`, `limitations`. A resolved response has
`coverage.status: "complete-for-selection"` and contains only:

- `result.pairs`: selected adjacent pairs in original order. Each carries
  `pairIndex`, `selector`, `from`, `to`, original `declaredComparison`,
  `effectiveState`, the two comparison gates, fixed `reasonCodes`, full
  benefit/cost delta objects, full `pairing`, and local `phenomenonCodes`.
- `result.configurations`: the distinct selected endpoints in original order.
  Each is the same independent benefit/cost endpoint projection used by v1:
  labels, status, original declaration, adopted value/source, adopted IDs and
  total/round/summary/failed/invalid/missing counts. Only these endpoints are
  returned; shared endpoints appear once.
- `result.pairs[].pairing.differences`: every measured explicit-group
  `{group, delta}` for that selected pair by default, in B observation order,
  duplicates retained. No second Evidence call is required. `pairedMean`,
  `pairedMin`, `pairedMax`, `upCount`, `equalCount`, `downCount` and valid-round
  denominators are never replaced by the endpoint full means.
- `coverage.returned` reports selected pairs, unique endpoints, paired
  differences and fully supported phenomena. `notReturned` distinguishes
  unselected legal pairs and configurations; it is not data loss inside the
  selection.

With `comparisonAvailable` true, unmatched A/B counts remain numeric, including
a genuine zero, and equal the independent valid-round counts minus the matched
count. With `comparisonAvailable` false, coverage is `not-applicable`,
unmatched counts are JSON `null`, and matched count is zero. Full and Detail keep
the independent from/to valid-round counts; the compact Overview keeps its
documented projection. This new null rule applies to Overview and Detail only.
Legacy SummaryOnly/Full and SVG retain their original bytes,
including the known `01-simulated` R5→R6 display difference (`Full` numeric 0,
SVG `data-unmatched-a=3`). Legacy numeric unmatched counts are interpretable only
when `comparisonAvailable` is true; with `comparisonAvailable=false` or
`coverageStatus=not-applicable`, numeric zero is not proof that all rounds matched.
A comparable pair with no valid rounds reports
`no-valid-rounds`; comparable valid rounds without an explicit match report
`no-explicit-matches`; partial and complete matching retain their own status.
These are distinct from the `not-applicable` gate and from a legal unresolved
selector.

### Objective phenomena

`objectivePhenomena` contains only facts supported by the returned evidence:
global for Overview, wholly contained in the selected pairs for Detail. Empty
means none of the listed predicates was observed; it is not a claim of no
effect. Every fact has a stable `code`, `scope`, original `pairIndexes` and
`selectors`, compact `evidence`, `mathematicalBasis`, and `applicability`.
Values use the same invariant Decimal strings and `to-minus-from` direction as
the deltas. No fact adds a weight, threshold, significance test, ranking,
recommendation, safety conclusion or tuning endpoint.

| Stable code | Predicate over exact model values | Scope |
| --- | --- | --- |
| `benefit-positive-gain-narrowing` | Full benefit-mean deltas `d(i)`, `d(i+1)` are both positive and the next is strictly smaller. | Maximal run of consecutive original adjacent pairs. |
| `cost-positive-increment-expanding` | Full cost-mean deltas are both positive and the next is strictly larger. | Same; a cost delta is numeric to-minus-from, so positive means an increase. |
| `benefit-narrowing-with-cost-increment-expanding` | Both strict predicates hold at the same transition. | Same pair run, requiring both full deltas. |
| `full-and-paired-benefit-mean-opposite-direction` | Full benefit-mean delta and explicit paired benefit mean are both nonzero and have opposite signs. | One admitted adjacent pair with both values. |
| `paired-range-strictly-spans-zero` | `pairedMin < 0` and `pairedMax > 0`. | One pair with explicit matched differences; touching zero is insufficient. |
| `paired-differences-include-zero-and-nonzero` | At least one actual paired delta equals numeric zero and at least one is positive or negative. | One pair with explicit matched differences; `equalCount` counts only real zero deltas. |
| `adjacent-comparison-interruption` | `comparisonEligible` is false for a failed, invalid, condition-incompatible or otherwise unadmitted adjacent pair. | One original adjacent pair; trends never compare across it. |

A single positive delta is only one adjacent change; it is not a narrowing or
expanding run. Equal successive values never satisfy a strict trend. Negative
or zero values do not satisfy positive-trend predicates. A missing, failed,
invalid or unavailable required mean cannot become zero or bridge a gap.
Benefit-only facts require available benefit means, cost-only facts require
available cost means, and joint facts require both. Facts for a run crossing a
selected scope boundary are omitted conservatively; they are not generalized
from a partial trend. These rules report observed numeric patterns only. They
do not assume that an unfamiliar metric's higher number is a performance win.

### New-view resources and privacy

Successful Overview/Detail stdout is one compact UTF-8 JSON object without BOM
plus one newline; stderr is empty. Both reuse the existing 1 MiB input limit,
schema, evidence precedence, condition gate, Decimal mean, adjacent-delta and
explicit-group pairing code. They neither resample nor change denominators and
write no SVG, cache, index, temporary file or other persistent output. Detail
does not construct Full JSON first. PowerShell 5.1 may escape characters such
as `<` and `>` in JSON strings; parsed semantics and numeric strings are the
same as PowerShell 7. Raw paths, exception text, raw reasons, condition values,
observation source text and metric definitions are not copied into the new
queries. Safe declared aliases/labels already permitted by the prepared
contract remain the only display text projected.

## Reading and limits

The two roles mirror around the central `A → B` label. A cost increase extends
left and a cost decrease extends right; a benefit increase extends right and a
benefit decrease extends left. Numeric ticks follow that direction. Direction
words and Unicode minus signs preserve the same meaning. Each region keeps its
own unit and shared scale.

In the paired lane, negative benefit points are copper, positive points are
cyan, and zero points are neutral. Only the negative-benefit side of the paired
background uses the copper tint. The range line remains neutral. The paired
lane is separate from the adopted benefit-mean bar. No-match and incomparable
text keeps negative means signed.

The renderer paginates dense output while retaining one common domain and all
records. Input is limited to 1 MiB, generated SVG construction to 8 Mi UTF-16
code units, and canvas height to 32,760 SVG units. These are resource limits,
not fixed repeat or configuration limits. If a legal view exceeds them, fail
closed and propose explicit smaller views that preserve all observations,
configuration order, counts and failed states.

The SVG contains the prepared input SHA-256, aliases, evidence counts, units,
dynamic step/tick values and exact display values in data attributes.
Data-dependent coordinates are serialized at decimal precision: a very small
nonzero bar remains nonzero and proportional, without a minimum display width.
Mobile evidence labels use literal wording such as `逐轮`, `摘要值`,
`摘要未计` and `摘要不回填`; they are never shortened to ambiguous
single-character codes.
The SVG contains no script, active content, image, foreign object or external
link. A static chart cannot establish long-term stability and does not replace
the original records.
