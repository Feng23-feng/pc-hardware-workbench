# Structured analysis routing

Use this short guide on demand when the user's question or available evidence
may benefit from an existing structured analysis view. It only routes to
capabilities already defined in the linked guides; it adds no calculation,
schema, collector, conversion or automatic mode.

## Route from the practical question

- To compare completed runs or configurations across metrics, choose a
  baseline, or account for test conditions and independent valid runs, use
  [configuration comparison](run-comparison.md).
- To separate GPU voltage/frequency settings from runtime observations, compare
  two confirmed windows, inspect warm-up changes or voltage distributions, or
  pair setting nodes with observed evidence, use
  [voltage and core-clock comparison](vf-comparison.md).
- To decide whether one adjustment met the user's own one or many goals, use
  [single-round goal result](single-goal-result.md). Preserve missing goals,
  conflicts, interruption and incomparable outcomes.
- To compare several configurations by performance, performance retention and
  observed cost such as average power or temperature, including a user's
  preference between daily, faster or lower-power use, use
  [performance and cost](performance-cost.md).
- To ask whether another step is worthwhile, compare adjacent gains and costs,
  examine retest variation or partial explicit groups, or account for a failed
  step that blocks comparison, use
  [adjacent benefit and retest](adjacent-benefit.md).
- For an identified local .3dmark-result or finding saved runs in a specific
  authorized folder, see the [single-file 3DMark result reader](3dmark-result.md)
  and its separate directory mode. Preview metadata first unless a narrow
  content read is already authorized. File dates are hints. Use embedded times
  and project keys for conclusions. No monitoring, hardware or log joins.
  For standard score comparisons, minimum scores or retention goals use its
  -Analysis bridge with an explicit score key and baseline where applicable.
  Reuse known conditions. Never assume equal settings or invent a target.

One question may need more than one view, and some questions fit more than one.
Use only the view needed for the unanswered part. Read only the guide for the
needed view; do not preload all five. Do not run every view in sequence or infer
pairing merely because configurations have the same count. Never require a fixed
number of reruns merely to make a view usable.

## Keep depth proportional

Answer general concepts and simple arithmetic directly. With incomplete evidence,
give the supported part first; ask only what changes the answer, safety or action.

Use a structured view when statistics, telemetry, comparison, exact pairing or
evidence extraction helps. Explain mechanisms or validation for learning; depth
is a judgment, not a user mode or Agent stage.

Structured output is internal evidence, not the reply. Answer the actual question;
unless raw or auditable output is requested, normally omit JSON fields, statuses,
reason or coverage codes, selectors, versions, hashes, debug detail and full
limitation lists. Translate their meaning: keep material measured numbers, units,
comparison basis, simulated, historical or user-reported provenance, sample or
window limits, missing, failed or incomparable data, interrupted comparison,
absent pairing, uncertainty and safety boundaries. Never hide a fact because its
field is internal.

When helpful, give clear conditional advice from available evidence and user priorities;
do not force advice on factual, calculation or data requests. Separate observation,
calculation, inference and judgment; no universal optimum, gain threshold, hidden score
or automatic parameter advice. Respect user-set goals and thresholds.

## While a measurement is running

Treat a running test and completed evidence separately; never count an
incomplete round as completed. Prefer a direct answer from matching results or
current context. For a load-sensitive measurement, avoid unnecessary scripts,
repeated analysis, charts and file creation by default. For additional work
that may affect the measurement, use the user's stated purpose, available
evidence and measurement sensitivity to defer it, briefly explain the likely
effect, or ask when material. Keep lawful analysis available when the user
explicitly needs live analysis. Read-only work does not promise zero resource
use. Do not automatically stop a user's test or other programs, change existing
capture, or add background resource monitoring. This is a judgment, not a wait
mode or a standing question for every running test.

## Use existing results and contracts

Reuse a matching result already available in the current task; do not run the
same tool again. A zero is evidence only when it was observed as zero.

All five guides provide independent `SummaryOnly` text analysis. Only D3
(`run-comparison`), D4 (`vf-comparison`) and D5-03 (`adjacent-benefit`) also
define `Overview`, `Detail` and explicit `View Full` contracts. Never infer a
View, selector or query parameter for D5-01 or D5-02; use their actual
interfaces. Within the supported query views, known objects can justify direct
`Detail`, and related objects or metrics can be requested together. A small
input or a need for the whole picture can justify `Full`. Do not require
`Overview` before `Detail`, and do not introduce a byte threshold, fixed call
limit, automatic sampling, silent truncation or script-level `Auto` mode.

Raw telemetry, mixed logs and uncertain raw inputs keep the
[telemetry route](telemetry-analysis.md). PresentMon-only frame-time text keeps
the [PresentMon route](presentmon-frame-time.md). A screenshot, prose table,
ordinary CSV or `run-summary-v1` output is not silently promoted into another
prepared schema. If the exact contract cannot be met, use only an existing
permitted reader or calculation, give a clearly limited answer and state the
smallest useful evidence gap.

## Common non-visual operating rules

These rules apply to all five views for text-only or structured non-visual
output.

- Treat analysis as read-only unless the user authorizes a particular write.
  Any new output, prepared input, intermediate, temporary file or directory
  needs authorization. Prefer authorized existing inputs and stdout; text
  `SummaryOnly` and structured queries create no file.
- Use only authorized, verified, de-identified local inputs and the chosen
  guide's path validation. Do not bypass a rejected path or policy. Keep
  private paths, identifiers and raw shell or exception diagnostics out of
  user-facing output.
- Preserve original source records, source binding and the transformation
  record. Do not promote raw logs, screenshots, other schemas or declared facts
  into stronger evidence than the chosen guide accepts.
- Before scripts, check the permitted host/engine and effective execution
  policy required by the chosen guide. If unavailable, Restricted or blocked,
  stop and report; never change policy, self-elevate or use external resources.

## Text and visual delivery are independent

Text output is a complete delivery. When the user requests text only, create no
SVG or other visual file. When no chart is requested, use the applicable
structured text result directly whenever it answers the question.

Use the visual path only when the user wants a chart, or a visual would
materially help understanding and the chosen guide's visual contract fits. Read
[chart delivery](chart-delivery.md) for visual output, layout, naming, packs and
delivery rules. Do not require that guide for non-visual discovery or analysis.

## Preserve the gates

These views are read-only evidence analysis. They neither grant permission nor
authenticate hardware stability, and they do not waive the tuning entry gate,
recovery or other controls for a new parameter suggestion. Do not turn a clock
change into a claim that temperature was the only cause. If a physical-danger
signal appears, the hard-stop rule in `SKILL.md` takes precedence over every
route here.
