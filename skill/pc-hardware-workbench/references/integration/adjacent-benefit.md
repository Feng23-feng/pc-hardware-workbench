# Adjacent benefit and retest (adjacency-v1)

Read this when the user asks whether one tuning step was worth taking and has
two or more configurations in a known real debugging order. It compares each
original adjacent pair, its benefit and optional cost, and explicit retest
matches. It is an on-demand evidence view, not a collector, tuning action or
default chart.

For text-only or non-visual structured results, use the supported
`-SummaryOnly`/query contracts under
[common non-visual operating rules](analysis-routing.md#common-non-visual-operating-rules);
do not read `chart-delivery.md`. For SVG/visual delivery, use the chart
permission, local-path and privacy rules in [chart delivery](chart-delivery.md).

One valid adjacent comparison is enough. Never require three repeats, a higher
score, a new setting, or a delayed result merely to strengthen the evidence. A
single recorded configuration shows its current value and gap. If the real
order is unknown, the file cannot be prepared into a trustworthy adjacency
view; do not invent an order or turn it into an invented trend.

## Prepare `step.json`

Get permission for every write. Prepare a de-identified `adjacency-v1` JSON
document of at most 1 MiB from authorized, verified records. Keep the original
source binding, conversion and preparation record separately. Never reinterpret
a raw log, screenshot, ordinary table or `run-summary-v1` file as this schema.

The document needs:

- `schemaVersion`: literal `adjacency-v1`; `source`: a short de-identified alias,
  never a device name, serial, path or private identifier.
- `metrics`: one or two definitions, each with `key`, `role` (`benefit` or
  `cost`), `label`, `unit` and `definition`. Supply one benefit metric and
  optionally one cost metric. Keys are unique and match
  `[a-z][a-z0-9_-]{0,31}`.
- `configurations`: at least one record with uppercase alias `id`, safe `label`,
  positive integer `order` in real experiment order, `status` (`recorded`,
  `failed` or `invalid`) and `reason`. IDs are unique and match
  `[A-Z][A-Z0-9]{0,11}`. A `recorded` configuration omits `reason` or uses an
  empty string. `failed` and `invalid` require a non-empty configuration
  `reason` and may not carry any valid observation.
- `comparison` is a nested object `{"state":"...","reason":"..."}`, not a
  bare string. In order, the first configuration is `base`; each later one is
  `matched`, `different`, `unknown` or `incompatible` relative to the immediately
  preceding configuration. `different`, `unknown` and `incompatible` require a
  reason; `base` and `matched` may omit it or use an empty string.
- `conditions`: non-empty `device`, `workload`, `resolution`, `quality`,
  `upscaling`, `frameGeneration`, `window` and `thermal`. Use `unknown` or
  `待确认` when unconfirmed. `matched` is effective only when all required
  values are known and equal; otherwise conditions remain separate.
- `observations`: each has `metric`, unique `id`, `kind` (`round` or `summary`),
  `status` (`valid`, `failed`, `invalid` or `missing`), optional explicit
  `group` and `source`, and `reason`. Observation IDs match
  `[A-Za-z0-9][A-Za-z0-9_.-]{0,31}` and are unique within one configuration and
  metric. A non-empty `group` uses the same character pattern and may occur only
  once per metric in that configuration. Group duplicate detection and matching are
  case-insensitive: `g1` and `G1` are duplicates within one configuration and match
  across configurations; a returned paired-difference `group` preserves the later
  (`to`/B) observation spelling. `source` is an optional de-identified alias.
- A valid observation must come from a `recorded` configuration and contain a
  JSON string in `value`, whose decoded contents match
  `-?(0|[1-9][0-9]{0,8})(\.[0-9]{1,9})?`. For example, `"value": "100"` and
  `"value": "0"` are correct. Apply this decimal grammar to the decoded string
  contents; do not embed extra quote characters inside the string. The string
  contents `-0` and `-0.0`, exponents and redundant leading zeroes are invalid.
  `failed`, `invalid` and `missing` observations require a non-empty observation
  `reason` and omit `value` (or supply null or an empty string); they are never
  converted to zero.

### Order, identity and continuity

In the submitted document, `order` values are unique positive integers. After
sorting by order they must be continuous `1..N`; gaps and duplicates are
rejected. The ID is a stable identity independent of this submitted ordinal: a
document containing two genuinely adjacent configurations `R3` and `R4` may keep
those IDs while assigning `order` 1 and 2.

That flexibility does not allow manufacturing adjacency. Never omit an
intermediate failed/invalid configuration, reorder results by score, or renumber
to turn non-adjacent records into neighbours. A submitted pair is usable only
when no experiment configuration between them was hidden. A failed or invalid
configuration that remains in the document blocks comparison across it. A
multi-setting configuration describes the whole set, not one setting. Only
consecutive submitted positions are compared.

### Minimal runnable synthetic example

This de-identified document is illustrative test data, not a measured profile,
tuning recommendation or general performance claim. It has two adjacent IDs,
continuous submitted order, matching conditions, one shared benefit `group`, and
one optional cost observation per configuration. Save it as `step.json` or
extract the same JSON block for the commands below.

```json
{
  "schemaVersion": "adjacency-v1",
  "source": "synthetic-demo",
  "metrics": [
    {
      "key": "score",
      "role": "benefit",
      "label": "Synthetic score",
      "unit": "pt",
      "definition": "Illustrative higher-is-better score"
    },
    {
      "key": "power",
      "role": "cost",
      "label": "Synthetic power",
      "unit": "W",
      "definition": "Illustrative same-window mean power"
    }
  ],
  "configurations": [
    {
      "id": "R3",
      "label": "Synthetic R3",
      "order": 1,
      "status": "recorded",
      "reason": "",
      "comparison": { "state": "base", "reason": "" },
      "conditions": {
        "device": "synthetic-device",
        "workload": "synthetic-load",
        "resolution": "1920x1080",
        "quality": "quality",
        "upscaling": "quality",
        "frameGeneration": "off",
        "window": "180s",
        "thermal": "controlled"
      },
      "observations": [
        {
          "metric": "score",
          "id": "r3-score",
          "kind": "round",
          "status": "valid",
          "value": "100",
          "group": "g1",
          "source": "synthetic"
        },
        {
          "metric": "power",
          "id": "r3-power",
          "kind": "round",
          "status": "valid",
          "value": "200",
          "source": "synthetic"
        }
      ]
    },
    {
      "id": "R4",
      "label": "Synthetic R4",
      "order": 2,
      "status": "recorded",
      "reason": "",
      "comparison": { "state": "matched", "reason": "" },
      "conditions": {
        "device": "synthetic-device",
        "workload": "synthetic-load",
        "resolution": "1920x1080",
        "quality": "quality",
        "upscaling": "quality",
        "frameGeneration": "off",
        "window": "180s",
        "thermal": "controlled"
      },
      "observations": [
        {
          "metric": "score",
          "id": "r4-score",
          "kind": "round",
          "status": "valid",
          "value": "106",
          "group": "g1",
          "source": "synthetic"
        },
        {
          "metric": "power",
          "id": "r4-power",
          "kind": "round",
          "status": "valid",
          "value": "215",
          "source": "synthetic"
        }
      ]
    }
  ]
}
```

For this example, the full benefit mean rises by `106 - 100 = 6`, cost rises by
`215 - 200 = 15`, and explicit group `g1` contributes one paired benefit
difference `+6`. R3/R4 are stable aliases with orders 1/2; the numbers do not
describe real tuning settings or a universal result.

## Run an ordinary analysis

Representative text queries are:

```powershell
# Complete deterministic text result.
pwsh -NoProfile -File ./scripts/render-adjacent-benefit.ps1 `
  -Path ./step.json -SummaryOnly

# Compact global directory and counts for a large set.
pwsh -NoProfile -File ./scripts/render-adjacent-benefit.ps1 `
  -Path ./step.json -SummaryOnly -View Overview

# One known adjacent pair, or several real consecutive pairs, in one query.
pwsh -NoProfile -File ./scripts/render-adjacent-benefit.ps1 `
  -Path ./step.json -SummaryOnly -View Detail -Pair R3:R4

pwsh -NoProfile -File ./scripts/render-adjacent-benefit.ps1 `
  -Path ./step.json -SummaryOnly -View Detail -Pair R3:R4,R4:R5
```

`-Pair` also accepts original 1-based adjacent-pair ordinals such as `1` or
`4`. IDs are ordered stable IDs, not display labels: `R4:R3` is not `R3:R4`, and
a non-adjacent ID pair is not mapped to the nearest pair. Explicit
`-View Full` with `-SummaryOnly` is byte-identical to omitting `-View`.

For SVG, use a new authorized local output path such as
`-OutputPath ./step.svg -Layout Desktop` (or `Mobile`); never overwrite. Text
output and all three query views use `-SummaryOnly`; there is no script Auto
mode. Known R3→R4 does not require Overview first.

## Statistics and pairing in plain language

Apply evidence precedence independently to each configuration and metric:

- If valid `round` observations exist, use all and only those rounds for the
  main value and ignore valid summaries. If round records exist but none is
  valid, do not fall back to a summary. With no round records, one valid summary
  may supply the main value; multiple or inconsistent summaries are ambiguous.
- Failed, invalid and missing observations never enter the mean and never become
  zero. A summary records available evidence but is never an independent retest
  point. Cost and benefit have independent units and valid counts.
- The main, or full-mean, difference is `to-minus-from`: adopted mean of B minus
  adopted mean of A. A positive benefit delta is an increase in that metric; a
  positive cost delta is an increase in cost. Cost is not a benefit merely
  because a chart mirrors its direction.
- Pair only valid benefit `round` observations with the same explicit non-empty
  `group`, from a shared test identifier or the user's recorded confirmation.
  Equal counts, row positions, adjacent times, similar values and score order
  are not matching evidence. Duplicate groups reject; summaries never pair.
- For matched observations, the paired difference is `d = B score - A score`.
  Report every matched `d`, its observed minimum-to-maximum range, and separate
  up/equal/down counts. With partial matching, the full adopted mean keeps its
  own denominator; paired mean, matched count and unmatched A/B counts are
  additional facts and never replace the full mean. With no match, keep the
  main row and omit a paired comparison rather than inventing one.

A benefit gain that is still positive but becomes smaller between successive
full means is narrowing; a positive cost increment that becomes larger is
expanding. A full-mean benefit direction can differ from the explicit paired
mean. A paired range may strictly span zero, or include both a real zero and a
nonzero difference. Equal successive values are not a strict trend. These are
descriptive observations only. No fixed gain threshold, universal optimum,
significance test, stopping rule or recommendation is created.

## Choose the view and interpret it

- Ordinary `-SummaryOnly` is the complete v1 text result. Use it for a typical
  “is R3→R4 still worth it?” question, benefit/cost deltas, independent valid
  counts, explicit pairing and limitations.
- `-View Overview` is a global directory with objective counts and compact pair
  summaries. It omits detailed endpoint statistics and individual paired
  differences. Use it for a large set or to see which real pairs exist.
- `-View Detail -Pair ...` returns only selected original adjacent pairs, their
  endpoint statistics and every measured explicit-group difference. Use it for
  a known pair or several consecutive pairs. Non-consecutive selection never
  creates a trend across the omitted segments.
- `Full` retains the original complete SummaryOnly bytes. D5-01 answers whether
  user-set goals passed; this D5-03 view asks what changed between ordered steps
  and whether retests were explicitly matched. A user's daily-use preference,
  exploration limit and achieved goal are different decisions: do not convert
  an observed gain into a universal recommendation or force more tests after the
  user has enough evidence and wants to stop.

Compare costs and benefits in their own units. A zero delta means numeric
equality only, not proof of no meaningful change. Ordinary run-to-run variation
and measurement error are not estimated by significance tests here, so do not
claim statistical significance or long-term stability. Single observations do
not establish a stable benefit. Long-term stability, a hardware capability
limit and permission to apply settings remain outside this view.

## Missing, failed, stale and advanced cases

Failed, invalid, incompatible or otherwise unadmitted adjacent pairs interrupt
the sequence. Missing data, no valid rounds, no explicit match, a partial match
and a complete match are distinct. In Overview/Detail, unavailable unmatched
counts are `null`, while a genuine unmatched count of zero is numeric zero. Legacy
SummaryOnly/SVG numeric unmatched counts are interpretable only when
`comparisonAvailable` is true. When `comparisonAvailable=false` or
`coverageStatus=not-applicable`, do not read numeric `0` as proof that all rounds
were successfully matched. Full and Detail keep the
independent from/to valid-round counts; the compact Overview keeps its documented
projection without inventing counts or substituting zeros. Legacy Full/SVG bytes
retain their original compatibility contract. Never bridge a failed configuration
or present a summary as an extra retest.

Successful text output is one compact UTF-8 JSON object on stdout with exit 0
and empty stderr; it writes no SVG, cache, index or temporary file. Ordinary
summary rejection exits 2 with its fixed message. Malformed query/view/selector
or a new-view option without `-SummaryOnly` exits 3; a well-formed stale
`-ExpectedEvidenceVersion` exits 4. Never forward raw paths, exceptions or
command diagnostics.

Overview and Detail carry an `evidenceVersion` over the raw prepared input.
Pass a trusted earlier value as `-ExpectedEvidenceVersion sha256:<64 lowercase
hex>` to detect a changed file. Exit 4 means reread and re-evaluate the current
input; an evidence version is not inferred from a filename or selection and
does not upgrade the input's provenance declarations.

The [detailed adjacency contract](adjacent-benefit-contract.md) is for advanced
work: complete Full/Overview/Detail field contracts, every catalog and
unresolved-selector result, provenance declaration null rules, the seven
objective-phenomenon codes and mathematics, exact evidence-version rules,
resource limits, diagnostics and full visual rules. Read it only when those
details change the task; ordinary analysis and explanation stay in this guide.
