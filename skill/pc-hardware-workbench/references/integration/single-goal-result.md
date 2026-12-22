# Single-round goal result (single-goal-v1)

Read this only when the user asks whether one adjustment reached the goals they
set. For a text-only result, use `-SummaryOnly` under
[common non-visual operating rules](analysis-routing.md#common-non-visual-operating-rules);
do not read `chart-delivery.md`. For SVG/visual delivery, use the chart
permission, local-path and privacy rules in [chart delivery](chart-delivery.md).
This is an on-demand evidence view, not a collector, tuning action or default chart.

One comparable before/after pair is enough. Never require three repeats or ask
the user to run another experiment merely to create the figure. If only one
side exists, show the current value and gap. Continue with D5-03 for adjacent
benefit and with D3/D4 for their existing comparison routes.

## Prepare the table

Get permission for every write. Prepare a de-identified `single-goal-v1` JSON
document from authorized, verified records. Never reinterpret a rejected file,
raw log or another schema as this input. Keep the original source and
transformation record separately.

```powershell
pwsh -NoProfile -File ./scripts/render-single-goal-result.ps1 `
  -Path ./result.json -OutputPath ./result.svg -Layout Desktop
```

Use `Mobile` for a 390-wide view. Supply a new local SVG path. Success writes
one static SVG. Rejection writes no partial output and returns a fixed message
without private paths. Inspect original records and the SVG before sharing.

## Deterministic summary without SVG

When the user needs the same deterministic result as text rather than a figure,
use the summary-only output from the same renderer:

```powershell
pwsh -NoProfile -File ./scripts/render-single-goal-result.ps1 `
  -Path ./result.json -SummaryOnly
```

Summary mode accepts the same `single-goal-v1` document and path, size, encoding,
privacy and structural validation. It runs the same parser, conditions, Decimal
goal evaluation and change calculation as the default SVG path, then projects a
new explicit object. It does not draw SVG, measure or paginate text, read
presentation fields into the result, write a file, or require `OutputPath`.
Success exits 0, leaves stderr empty and writes one compact UTF-8 JSON object
plus a newline to stdout. It creates no SVG or other file.

`-OutputPath` or an explicitly supplied `-Layout` conflicts with
`-SummaryOnly`; summary mode rejects both instead of ignoring them. The default
Desktop value alone does not conflict. `-SummaryOnly:$false` keeps the default
SVG protocol and its existing requirements. Handled summary rejection exits 2,
writes nothing to stdout or disk and returns only
`Single-goal summary rejected. Check local path and prepared input.`

The compact object has stable field order:

- `summaryVersion`: `1.0`; `kind`: `single-goal-summary`;
  `inputSchemaVersion`: the accepted `single-goal-v1` contract.
- `overall`: the computed `pass`, `fail`, `unknown`, `observe`, `incompatible`
  or `interrupted` result.
- `afterRun`: `status`, nullable reason code and nullable reason. An interrupted
  run uses reason code `after-run-interrupted` and retains its required reason.
- `comparison`: `declaredState`, final `effectiveState`, nullable reason code
  and reason. A declared `matched` pair whose required facts conflict reports
  `effectiveState: incompatible` and reason code
  `matched-declaration-conflict`; other non-matched declarations use
  `declared-different`, `declared-unknown` or `declared-incompatible`.
- `metrics`: input order. Each item contains `key`, `label`, `unit`,
  `definition`, `changeMode`, `before`, `after`, `changes` and deterministic
  `rowStatus`. A cell contains `status`, canonical decimal string `value` or
  `null`, and `reason` or `null`. A measured zero is `"0"`; missing and invalid
  values are always `null`. Labels and definitions remain because they carry
  required metric semantics; source, workload, goal labels and presentation
  copy are not copied.
- `changes`: three stable fields `absolute`, `relativePercent` and
  `percentagePoint`. `absolute` is requested for `absolute` and `both`, plus
  the existing `relative_percent` fallback when a valid base is zero or
  negative, and includes the metric `unit`; `relativePercent` is requested for
  `relative_percent` and `both`; `percentagePoint` is requested only for
  `percentage_point`. Each field has `status` and `value`. Available
  values are canonical unrounded Decimal strings. `not-requested` has a null
  value. An unavailable value is null and carries a stable reason code:
  `after-run-interrupted`, `comparison-<effective-state>`,
  `before-<status>`/`after-<status>` (joined with `+` when both are non-valid),
  or `nonpositive-base` for a relative rate. A zero or negative base therefore
  never produces a fake relative rate; an applicable absolute change remains
  available where that mode requests it.
- `goals`: original goal order, including every goal on the same metric. Each
  item contains `id`, `metric`, `measure`, exact `op` (`<`, `<=`, `>`, `>=`),
  canonical decimal `target`, exact computed `actual` or `null`, and `status`.
  Interrupted or non-comparable samples do not borrow an actual value. With no
  goals the array is empty and `overall` is `observe`.
- `limitations`: stable evidence codes `single-round-only`,
  `does-not-prove-long-term-stability`,
  `does-not-decide-hardware-safety-or-recommend-configuration` and
  `does-not-infer-subjective-satisfaction`.

Calculated values use the existing Decimal precision and canonical formatting;
they are never parsed back from SVG text or converted through binary floating
point. SVG may round a human-readable display, while its exact `data-*` value
and the summary retain the canonical value. The summary grows with legal
metrics and goals, is not paginated, and offers no alternate field-query mode.
It contains no SVG, coordinates, colors, font sizes, pagination, layout object,
input path, raw exception, whole input, Agent title, lead, next step or raw
presentation object.

Top-level fields:

- `schemaVersion`: literal `single-goal-v1`.
- `source`, `workload`: short de-identified display aliases.
- `beforeLabel`, `afterLabel`: safe table headings; defaults are `调整前` and
  `调整后`.
- `comparison`: `state` is `matched`, `different`, `unknown` or
  `incompatible`, with a reason for non-matched states.
  `beforeConditions` and `afterConditions` each provide non-empty `device`,
  `workload`, `resolution`, `quality`, `upscaling`, `frameGeneration`,
  `window` and `metricDefinition`. Use `unknown` or `待确认` for an unconfirmed
  fact. A `matched` declaration is accepted only when all required facts are
  known and equal.
- `afterRun`: `completed` or `interrupted`. An interrupted run requires a
  reason and may not also carry valid after values.
- `metrics`: one or more dynamic records. Each has an ASCII `key`, safe `label`,
  explicit `unit`, `definition`, `changeMode`, and `before`/`after` cells.
  `changeMode` is `absolute`, `relative_percent`, `percentage_point` or
  `both`. A cell has status `valid`, `missing` or `invalid`; valid values are
  signed decimal text, while other statuses have no numeric value.
  `percentage_point` display mode requires unit `%`.
- `goals`: zero or more necessary constraints. Each references an existing
  metric and supplies `measure` (`delta`, `after_value`,
  `relative_delta_percent` or `percentage_point_delta`), `op` (`<`, `<=`, `>`,
  `>=`) and decimal `value`. An optional safe `label` restates the user's
  requirement; otherwise the renderer generates a generic constraint label.
- `presentation`: optional Agent-authored display material. `forOverall`, when
  present, is one of the six computed result tokens. `lead` and `nextStep` are
  displayed only when this structured token matches the renderer's computed
  result. A lead with no `title` or `nextStep` may be used as a descriptive-only
  caption **only when `forOverall` is absent**; an explicitly supplied token
  that conflicts with the computed result rejects the associated lead and
  suggestion. The renderer always displays its own deterministic
  core title; `presentation.title` is never allowed to replace it.
  `nextStep` contains `body`, optional `heading` (default `下一步`) and
  optional `note`. Omit it when no evidence-grounded next action is known.

A metric without a goal is a reference when at least one goal exists. When
there are no goals at all, the figure omits target/result columns and explains
once at the top that this round records change only. Goals attached to a
missing metric remain visible and are never silently removed.

## Decimal evaluation

All calculations use the stored decimal values before display rounding.

- `delta = B - A`; `percentage_point_delta` compares numeric values whose
  unit is `%` and displays the result in `pp`.
- Relative change is `100 * (B - A) / A` only for a positive base.
  Zero or negative bases get absolute change and any relative goal is
  `待确认`.
- `after_value` compares B directly and does not require a before value once
  comparison conditions are valid. `<`, `<=`, `>`, `>=` retain their strict
  or inclusive meaning.
- A valid numeric zero stays a measured value. Missing and invalid data are
  never replaced by zero.
- An interrupted after run, incompatible comparison or unknown key condition
  suppresses cross-round differences. Values remain visible without rankings
  or attribution.
- Necessary goals all pass before the round can be called passed. A known fail
  is listed separately from unknown goals; any fail prevents an overall pass.
  References never participate.
- Toleranced decrease goals follow the constraint, not a generic notion that
  lower is always better. A small score decrease may pass; a score increase can
  also satisfy a decrease-limit goal.

Display colors follow computed status, not numeric direction: teal for pass,
copper for fail/interrupted, blue-gray for unknown/reference. Before values use
secondary gray; after values are brighter and bold. Values retain up to nine
fractional digits and only trim zeros, so a critical value such as
`66.0000001 °C` cannot appear as a passing `66 °C`.

## Narrative and action boundary

The renderer recomputes every status, core title and data attribute. Structured
matching of `presentation.forOverall` prevents stale Agent copy from attaching
to a different computed outcome; unbound or mismatched narrative packages are
suppressed without inspecting arbitrary natural-language keywords. The Agent
should derive optional explanation and action from the user's intent, computed
result and existing safety rules; the renderer has no default best setting and
invents no suggestion.

Physical danger and unresolved instability keep the original entry priority.
Short-run pass does not prove long-term stability, permission to write settings
or a reason to continue increasing a parameter. A static figure does not
replace the original records.

## Limits

Rows, goals and units are dynamic. Long labels wrap, spacing grows and rows
paginate without dropping data. Input is limited to 1 MiB, SVG construction to
8 Mi UTF-16 code units and canvas height to 32,760 SVG units. The SVG contains
the prepared-input SHA-256, exact statuses and values in data attributes, and
contains no script, active content, image, foreign object or external link.
