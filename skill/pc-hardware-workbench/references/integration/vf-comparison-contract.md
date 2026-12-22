# V/F comparison detailed contract (vf-v1)

This on-demand contract accompanies the [V/F comparison main guide](vf-comparison.md). Read it only when complete fields, advanced selectors, catalogs, local distributions, evidence-version details, resource boundaries or full visual rules are needed. Ordinary analysis stays in the main guide.

The whitelisted object has this stable top-level order:
`summaryVersion, kind, inputSchemaVersion, declarations, conventions, units,
analysis, windows, voltages, focus, settings, distribution, limitations`.
It identifies itself as `summaryVersion: "1.0"`,
`kind: "vf-comparison-summary"` and `inputSchemaVersion: "vf-v1"`.

- `declarations` records caller declarations: `simulated`,
`matchedWorkloadDeclared`, `settingsProvided` and
`distributionRequested`. These flags do not claim automatic verification.
- `conventions` defines sample share as
`windowVoltageSampleCount / windows[].sampleCount` in fraction units and states
that it is not a duration share. Median delta is
`lateMedianMHz - earlyMedianMHz` and setting deviation is
`observedMedianMHz - bSettingMHz`. `units` records mV, MHz and °C.
- `analysis` gives profile B, window count, total sample count, distinct voltage
count, common/early-only/late-only voltage counts, setting-node count, focus
selection method/tie-break/result, and the two resource limits plus any
distribution counts.
- `windows` is always in window 1 then 2 order with role `early`/`late`,
actual first and last observed seconds, sample count, distinct voltage count
and temperature evidence. `firstObservedSecond`/`lastObservedSecond` are real
input timestamps; their difference is not labeled duration. Temperature
reports observed/missing counts, `completeness` (`complete`, `partial` or
`missing`), exact `meanC` only when complete, and a reason when unavailable:
`incomplete-temperature-series` or `no-temperature-observations`. Partial or
missing temperature in one window never suppresses the other window or the
voltage analysis.
- `voltages` preserves every actual runtime voltage in ascending exact mV
order. Each row gives exact `voltageMv`, `earlyCount`, `earlySampleShare`,
`earlyMedianMHz`, `lateCount`, `lateSampleShare`, `lateMedianMHz`, `common`,
`medianDeltaAvailable`, `medianDeltaMHz` and `unavailableReason`. A missing
side has count 0, share `"0"`, null median and null delta with
`missing-early-observation` or `missing-late-observation`. Shares use their
own window denominator, never a combined denominator or SVG bar length.
- `focus` is null with `analysis.focusSelection.unavailableReason:
  "no-common-voltage"` when no exact common voltage exists. Otherwise it
identifies the voltage by index and value and records the selection method
`highest-combined-sample-count-among-common-exact-voltage` with
`lower-voltage` tie-break, combined and per-window counts/shares, both
medians, `lateMinusEarlyMedianMHz`, `exactSettingNodeAvailable` and nullable
1-based `settingNodeIndex`. Focus can differ from either single-window mode;
single-sided voltages never become nearest-neighbour matches.
- `settings` always reports `provided`, `unavailableReason` (`nodes-not-provided`
or null) and `nodes` in original supplied order. Each node records exact
voltage, `aSettingMHz`, `bSettingMHz`, `settingDeltaMHz = B - A`,
`exactRuntimeVoltage`, both observed medians when that side has the exact
voltage, and both `observedMedianMHz - bSettingMHz` deviations when
calculable. Missing exact runtime voltage yields null deviations and
`no-exact-runtime-voltage`; one-sided runtime coverage yields a side reason
`early-observation-unavailable` or `late-observation-unavailable`. A is only
a supplied node and never a fabricated runtime observation.
- `distribution` is null unless `-Distribution` was explicitly requested.
When present it is sparse, ordered by ascending voltage and descending core
clock within each voltage, and contains separate `early`/`late` arrays of
`voltageMv, coreClockMHz, count` plus their `sampleCount` and aggregate
`entryCount`/`combinationCount`. Only actually observed non-empty pairs are
stored; no Cartesian product exists, no frequency is discarded or merged and
the sums must equal each window's sample count and each voltage's count.

All analysis numbers are invariant-culture `[decimal]` strings with the finite
operation-order precision of the existing Decimal core. The four-decimal SVG
`Num` formatter is never used to project analysis values. Real zero is `"0"`;
unavailable values are null. Decimal division limits repeating temperature
means and shares rather than rounding them to chart labels. The summary uses
explicit fail-closed resource bounds: at most 8,192 voltage rows and 32,768
sparse distribution entries across both windows. These bound projected
objects and strings, not a fixed sample or retest target. A legal summary is
independent of SVG canvas height, label layout and distribution-table height;
the original SVG geometry limits remain unchanged. If a projection limit is
exceeded, the entire summary is rejected safely and never truncated.

Fixed `limitations` tokens are:

`a-and-b-are-supplied-setting-nodes`;
`a-is-not-assumed-to-be-a-vendor-default`;
`both-windows-are-runtime-observations-of-profile-b`;
`matched-workload-is-a-caller-attestation`;
`observed-core-frequency-does-not-reconstruct-complete-vf-settings`;
`sample-share-is-not-duration-share`;
`missing-intervals-have-no-invented-samples`;
`common-focus-is-not-a-recommended-operating-point`;
`small-samples-and-different-sampling-cadence-limit-interpretation`;
`temperature-change-is-context-only`;
`coincident-temperature-and-frequency-change-does-not-prove-causation`;
`vf-observation-cannot-prove-performance-gain-hardware-safety-daily-stability-or-tuning-endpoint`;
`decimal-results-are-limited-by-existing-decimal-precision`.

Do not derive tuning advice, safe voltage/frequency limits, temperature
thresholds, configuration rankings or composite scores. Do not describe focus
as best/recommended/stable, runtime medians minus setting as performance loss
or automatic throttling, or coincident temperature and clock change as cause.

## Structured Overview and Detail queries

The deterministic `-SummaryOnly` core also offers two explicit projections for
agents that know only part of the voltage domain. They are available only with
`-SummaryOnly`; there is no script-level `Auto` view. Omitting `-View` and
passing `-View Full` without new selectors both execute the original complete
summary and return its original bytes. `-View`: `Overview` and `Detail` are
case-sensitive. Default SVG, Desktop/Mobile, legacy `-Distribution`, the
complete summary, its statistics and its refusal protocol are unchanged.

~~~powershell
# One lightweight global object; -Distribution here reports counts only.
pwsh -NoProfile -NonInteractive -File ./scripts/render-vf-comparison.ps1 `
  -Path ./runtime.csv -NodesPath ./nodes.csv -MatchedWorkload -SummaryOnly `
  -View Overview -Distribution

# Discover objects without detailed statistics.
pwsh -NoProfile -NonInteractive -File ./scripts/render-vf-comparison.ps1 `
  -Path ./runtime.csv -NodesPath ./nodes.csv -MatchedWorkload -SummaryOnly `
  -View Detail -Catalog RuntimeVoltage -CatalogStart 1 -CatalogCount 64

# Exact values, a closed interval, or original 1-based setting-node positions.
pwsh -NoProfile -NonInteractive -File ./scripts/render-vf-comparison.ps1 `
  -Path ./runtime.csv -NodesPath ./nodes.csv -MatchedWorkload -SummaryOnly `
  -View Detail -Voltage 950,975,1000 -Distribution
pwsh -NoProfile -NonInteractive -File ./scripts/render-vf-comparison.ps1 `
  -Path ./runtime.csv -NodesPath ./nodes.csv -MatchedWorkload -SummaryOnly `
  -View Detail -VoltageMin 800 -VoltageMax 1025 -Distribution
pwsh -NoProfile -NonInteractive -File ./scripts/render-vf-comparison.ps1 `
  -Path ./runtime.csv -NodesPath ./nodes.csv -MatchedWorkload -SummaryOnly `
  -View Detail -SettingNode 1,2 -Distribution
~~~

`Overview` accepts only `-View`, optional `-Distribution` and optional
`-ExpectedEvidenceVersion`. `Detail` needs exactly one of the three selector
families below, or a catalog. The three representations are deliberately
separate:

- `-Voltage` takes one or more comma-separated exact mV values. A value is a
  legal object when it exists in either the runtime observations or supplied
  setting nodes. Runtime observations and the exact setting node are returned
  together when both exist. An unsampled setting node remains a node with
  unavailable observation fields; a runtime-only voltage remains an observed
  voltage with `exactSettingNodeIndex: null`. Several values are a union and do
  not create intermediate voltages.
- `-VoltageMin` and `-VoltageMax` must be given together and define an inclusive
  closed interval. Both runtime voltages and setting nodes numerically inside
  the interval are selected, including a setting node with no runtime sample.
  Equal bounds are allowed; an inverted interval or a missing bound is invalid.
  Only actual objects are returned. No value is interpolated, filled, fitted,
  rounded to a neighbour or synthesized between sampled seconds.
- `-SettingNode` takes one or more original 1-based indices from the supplied
  settings file, in ascending file order. Selected nodes keep the original A/B
  settings and B deviation fields. Each also brings in the exact runtime
  voltage when observed. `-AllVoltages` selects every actual runtime voltage;
  `-AllSettingNodes` selects every supplied node. Each dimension adds only its
  exact counterparts. Supplying both switches selects every legal object.

`-Voltage` and a range are mutually exclusive. Either may be combined with
`-SettingNode` (or `-AllSettingNodes`), which adds that node selection and its
exact runtime link. `-Voltage` cannot be combined with `-AllVoltages`, and
`-SettingNode` cannot be combined with `-AllSettingNodes`. With no setting-node
file, index selectors are legal and resolve to a structured not-found result;
`-AllSettingNodes` alone then has no object to return. Exact selectors use the
same Decimal grammar as the input core: a positive value with 1–5 integer digits
and at most three fractional digits, parsed invariantly. Leading zeroes and
trailing fractional zeroes are accepted spells of the same numeric value, so
`1000`, `01000`, `1000.0` and `1000.000` match one another. Decimal equality is
exact. A zero, negative, exponent, sign-prefixed, over-precision or otherwise
malformed selector is a query error rather than a guess about units. Repeating
one numeric value under different spellings, or repeating a node index, is
also a query error. Selector request order is recorded but never changes output
order.

### Result ordering and linkage

Successful object results have
`runtimeVoltages`, `settingNodes` and `distribution`. Runtime rows are in the
same ascending exact-voltage order as the Full summary; node rows retain
original settings-file order even if `-SettingNode 2,1` was written. A runtime
row uses the original Full row fields followed by nullable
`exactSettingNodeIndex`. A node row uses the original Full node fields followed
by nullable `exactRuntimeVoltageIndex`. Both indices are original 1-based
positions. Counterpart inclusion is transitive only through this exact numeric
equality; it never walks to a nearby node or voltage.

Every successful new-view response (exit 0), including object Detail, either
catalog, a legal empty-range/unknown-object `not-found`, and a catalog
`not-found` past the end, carries the same ordered `declarations` object:
`simulated`, `matchedWorkloadDeclared`, `settingsProvided`,
`distributionRequested`. Its four values come from the actual caller switch
presence, mandatory matched-workload declaration, whether `-NodesPath` was
provided and whether `-Distribution` was requested. They are never inferred
from paths, filenames, content, fixture names or voltage values. In particular,
an omitted `-Simulated` is recorded as `false`; that records only the caller's
attestation and does not independently certify real hardware measurements.
The same values appear in legacy Full, explicit Full and the already-correct
Overview without changing their output contract.

The object query has top-level order
`queryVersion,kind,view,evidenceVersion,declarations,selection,global,result,coverage,limitations`.
`queryVersion` is `1.0`, `kind` is `vf-comparison-query`, and `view` is lower
case. `selection` records `runtimeVoltages.mode` (`none`, `exact`, `range` or
`all`), the raw `requested` voltage tokens, canonical nullable bounds and
`inclusive`, and `matchedIndexes`. `settingNodes.mode` is `none`, `explicit`,
`all` or `matched-by-voltage-selection`, with its raw requested indices and
matched indices. These arrays describe directly requested matches; the result
arrays also include their exact counterparts. `distributionRequested` records
the effective request.

`global` is the same projection used by Overview: `conventions`, `units`,
`analysis`, `windows`, `focus` and the nullable lightweight
`focus.exactSettingNode`. Analysis counts, window sample denominators, complete
or partial temperature evidence, medians, combined counts, shares, focus and
its lower-voltage tie-break were computed once from the whole input. Focus may
be outside the selection and stays unchanged. Shares always divide by their
original window's `sampleCount`; a selected subset is never a new denominator.
Real zero remains `"0"`, while unavailable observations are null with their
original reason. B deviations remain observed minus profile-B setting and A/B
change remains `B - A`. No local recommendation, best node, tuning score or
stability decision is calculated.

### Overview and catalogs

Overview has only
`queryVersion,kind,view,evidenceVersion,declarations,global,coverage,limitations`.
`declarations` repeats simulated, matched-workload, settings-present and
distribution-requested attestations. `global.analysis` retains every original
aggregate field, including both resource limits. With `-Distribution`, its
global entry and combination counts are computed with a count-only pass;
Overview emits no distribution group or entry DTO. Without it those two counts
stay null. `coverage.status` is `overview-complete`; `returned` reports zero
runtime rows, nodes, groups and entries, while `notReturned` gives the real
runtime-row count, node count and either the count-only distribution entry
count or `status: "not-requested"` with null count. `furtherQueries` names both
catalogs and valid Detail selectors; each `indexRange` is `[1,count]`, or null
when that collection has no objects.

Catalog uses `Detail` as its entry point and is exclusive of object selectors
and `-Distribution`. Its top-level order is
`queryVersion,kind,view,evidenceVersion,declarations,selection,result,coverage,limitations`:

- `-Catalog RuntimeVoltage -CatalogStart 1 -CatalogCount 64` returns original
  `index`, exact `voltageMv`, `earlyObserved`, `lateObserved`, `common` and the
  lightweight per-window `earlyCount`/`lateCount`. It contains no median, share,
  delta, unavailable-observation detail or distribution.
- `-Catalog SettingNode -CatalogStart 1 -CatalogCount 64` returns `index`,
  `voltageMv`, `aSettingMHz`, `bSettingMHz`, `settingDeltaMHz`,
  `exactRuntimeVoltage`, `earlyObserved` and `lateObserved`. It contains no
  observed medians, deviations, unavailable reasons or distribution.

`CatalogStart` defaults to 1. Both start and count must be positive decimal
integers; the count is required explicitly. A page can cross the end and never
silently truncates. Coverage gives `totalCount`, requested and returned
bounds/count, `hasMore`, nullable `nextStart`, omitted count and an exact
`nextRange`. Starting beyond the end is exit 0 JSON with `status: "not-found"`,
an empty entries array and the real total. There is no sampling or page-size
hard cap: sequential pages reach every legal object. The 8,192 runtime-voltage
global bound described below still rejects an over-bound input before a
catalog is projected.

### Sparse local distributions

Ordinary Overview/catalog/object queries return no distribution entries. On an
object query, `-Distribution` materializes sparse groups only for runtime
voltages present in that result. Node-only linked runtime rows count as
selected runtime voltages; a setting node with no sample contributes none.
The local object has `sparse`, `ordering`, `scope`
(`selected-runtime-voltages-only`), `selectedRuntimeVoltageCount`,
`returnedEntryCount`, `returnedCombinationCount`, `early` and `late`. Each side
keeps the original window `sampleCount` denominator and contains only actual
`voltageMv, coreClockMHz, count` entries in ascending voltage then descending
clock order. Entries from other voltages are neither built nor returned.

Global analysis distribution counts use the whole input whenever Distribution
was requested. Local distribution counts use only this result and are named
`returnedEntryCount`/`returnedCombinationCount`; they never stand in for the
global count. Coverage `returned.distributionEntries` is the local count and
its omitted distribution item is the true global-minus-local remainder.
Without Distribution, both global counts and the omitted count are null with
explicit not-requested status. Sparse output distinguishes not requested
(`distribution: null`), no selected observed voltage (empty entries with real
window denominators), a genuinely zero count only where the existing boolean
or integer field supplies it, and an unavailable sampling distribution.

### Resource boundaries, evidence and refusals

The existing 8,192 distinct-runtime-voltage boundary is a global SummaryOnly
bound and applies to Full, Overview, catalogs and Detail. Violation rejects the
whole request with exit 2 and the existing fixed summary refusal message; it
is never truncated. The existing 32,768 sparse-entry boundary continues to
bound the complete Full `-Distribution` projection. For new Detail views it
bounds only entries actually projected in the local result: exactly 32,768 is
accepted and 32,769 is rejected with exit 2 before a truncated object is
emitted. Overview's count-only pass can truthfully report a global count above
32,768 without constructing that DTO, and a bounded local selection may remain
available while its coverage reports the unreturned global remainder. This
does not relax Full or SVG bounds and adds no node cap, silent sampling cap or
automatic truncation.

Every new query envelope carries:

`evidenceVersion: {algorithm:"sha256", canonical:"role-tagged-length-prefixed-raw-input-bytes-v1", value:"sha256:<64 lowercase hex>", inputBytes:<total raw bytes>}`.

The digest is SHA-256 over these ASCII markers and exact bytes in this order:
`pchw-d4-vf-evidence-v1` + LF; `runtime` + NUL + decimal runtime byte length +
LF + all raw runtime bytes; then either `settings` + NUL + `missing` + LF, or
`settings` + NUL + `present` + LF + decimal settings byte length + LF + all raw
settings bytes. Decimal lengths are ASCII. BOM and original line endings are
therefore covered. Runtime and settings roles and settings absence are domain
separated, so changing content at equal length, adding or removing settings,
or recombining roles changes the version. Query, view, selector, order,
Distribution and caller declarations (including `Simulated` switching) do not
enter the digest. One `evidenceVersion` therefore identifies the raw input
byte collection, not a fixed declaration state: the same value may accompany
different `declarations`, and a caller must not infer that declarations were
identical across two responses. `-ExpectedEvidenceVersion` accepts only
`sha256:` plus 64 lowercase hex digits; an identical input succeeds and a
stale version is exit 4 with empty stdout. It is valid for Overview/Detail,
not Full or SVG.

New-view syntax, view, selector, catalog or evidence-format errors exit 3 with
empty stdout and only
`V/F comparison query rejected. Check view and selectors.`. A well-formed stale
expected version exits 4 with only
`V/F comparison query rejected. Evidence version does not match the current input.`.
Prepared-input, path, global-bound and local-projection failures retain the
fixed exit-2 summary refusal. Successful stdout is one compact UTF-8 JSON
object plus one platform newline, with empty stderr. No new view writes a file,
directory, cache, index or service. Fixed privacy rules still forbid paths,
names, raw exceptions, script locations, debug text, SVG or natural-language
reports. New views use the same thirteen `limitations` tokens listed above.

## Reading the chart

Compare only exact mV matches. Within each window, show the median of all
observations at that voltage (middle pair averaged for even counts). Highlight
the common voltage with largest combined count, ties by lower mV. Report late
minus early. The focus can differ from either window's mode. Single-sided
nodes have one marker. Equal medians share a concentric mark, very close
unequal points use an outline. Plot centres stay at actual values. Read the
numeric table for overlapping or subpixel marks. Axes use the same voltage
range and independent vertical scales.

Each bar is count divided by its own window's total observations, scaled
against the largest share across both. These are sample shares, not duration.
Missing groups have zero share and no median. Thin samples, different
cadences, workload changes and unobserved intervals limit interpretation.
Temperature is context only. No causal, performance, safe-value, stability or
stopping-point claim follows from this view. Apply existing tuning gates.
