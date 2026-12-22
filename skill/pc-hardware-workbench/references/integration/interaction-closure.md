# Interaction closure

Use for panel results, interruptions and handoffs. In ordinary chat, answer
directly and stop when complete. Keep material uncertainty visible.

## Result envelope

Keep one internal decision record across turns and surfaces:
`status`, `judgement`, `evidence`, `conflict`, `uncertainty`,
`recommendations`, `priority_action`, and `artifact_refs`. These fields support
continuity; they are not a response template.

Give a direct explanation for a concept question. For ongoing work, show
evidence that changes the next decision and supported actions without a fixed count.

### Current unresolved item

Expose at most one **current unresolved item** in a user-facing status
projection. Its subject must come from the strongest decision-changing
uncertainty that remains unresolved in the current evidence, not from a fixed
topic or a previous turn.

- When the subject is not established, use a compact localized form such as
  `<subject>待确认` or `<subject> pending confirmation`; example subjects are
  `热限制`, `功耗限制`, `采样窗口`, or `驱动证据`.
- Do not hard-code `热限制待确认`, reuse a resolved item, or use a decorative
  placeholder.
- When new evidence confirms or removes the subject, replace it with the next
  unresolved decision-changing subject. If none remains, omit the pending
  status instead of keeping “待确认” for visual consistency.
- In panel JSON, place the compact label at `uncertainty[0]`; later uncertainty
  entries may explain the evidence gap. The host may render that first item as
  a status chip; it must not choose a different subject from metric names.

Omit empty fields and internal labels unless the user asks for a record. Put a
proposition in one place: the action should state what to do, not restate the
whole diagnosis. A safety stop may lead with `unsafe` or `stop`, but no other
user-facing answer should render the envelope as a checklist.

## Resume projection

A Resume Packet or return summary is continuity state, not a routine response.
Create one only for an ongoing Task that must continue in another surface or
conversation. Do not show one for a concept answer, one-off result, ordinary
clarification, or a Task that ends in the current view.

Keep machine references and user-visible content separate. The machine packet may
carry stable Task, device, evidence, artifact, hash, and surface-preference refs.
The visible summary reports the Task/objective, device snapshot label and date,
only the relevant evidence labels or safe refs, the current judgement, one
decision-changing uncertainty or open question, one priority action, safe
artifact refs, and a return instruction.

Apply the result-envelope de-duplication rule to the summary. Do not repeat the
judgement as a status, conclusion, and action. Omit the raw transcript, exhaustive
evidence, capability tokens, handoff secrets, signing or TTL details, nonces,
local attachment paths, and absolute private paths. If native thread attachment
cannot be established, say `independent continuation`; do not call it the same
conversation.

## Required end state

A completed answer with no required action is valid when uncertainty remains visible.
Omit unnecessary panel recommendations and priorityAction. If work is unfinished,
report the actual blocker, cancellation or remaining decision. Explain what was
not done and how to continue without restarting. Distinguish physical danger
from missing consent or evidence. For unreadable or conflicting identity follow
[device-identity.md](device-identity.md) without echoing unsafe characters.

## Collection and handoff

Reuse the relevant snapshot and resume the original flow if inventory filled
a gap. Hardware identity alone establishes neither stability, active settings,
controls, recovery nor a bottleneck. For independent reuse of an experiment,
retain the evidence, one variable, pass/abort criteria and rollback.

## Task context

Maintain a lightweight current-Task context when the work spans several modes:

- active device/report path;
- current tuning card path and status;
- component and objective;
- fixed workload and guard metrics;
- last decision and next single test.

Reuse that context without asking again unless the user changes device, hardware, workload, or goal. When multiple device reports exist, keep the selected report active for the Task. For a durable checkpoint, use `hardware-case.md`; for a switch between chat, panel, or another agent surface, use `workbench-surface.md`.

When the user switches devices, keep each device's context separate. Never
carry over the previous device's baseline, tuning values, or recovery path;
confirm only the identity and conditions that can change the current decision.

Keep internal IDs private except when working with saved cards. If prior
state is unavailable, identify what must be re-established.

## Analysis and execution

- A mixed telemetry window needs a concrete next step such as recording a fixed window or repeating the same baseline.
- A completed experiment card needs the next manual test or a keep/continue/revert/stop decision.
- After a result, link the telemetry summary to the same card, append the result/decision and next step, and mark the card reviewed.
- A cancelled file selection needs “no analysis was produced” and a route back to select a file or change task.
