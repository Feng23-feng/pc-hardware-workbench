# Fixed workloads and one-screen experiment card

Keep the same fixed workload for both rounds. For a first baseline record
the unchanged starting setup, scene, window, goal metric and guard signals.
State stop and recovery conditions. One run cannot establish stability.
Repeat only if safe to estimate variation.

## Required fixed conditions

Record only relevant conditions:

- exact application/game and version or build;
- GPU driver and tuning-tool version;
- profile name and stock/candidate state;
- resolution, refresh rate, window mode, and frame cap;
- graphics preset, ray tracing, upscaling, frame generation, and synchronization settings;
- fan mode, Windows power mode, AC/battery state, ambient conditions, and relevant background applications;
- cooling baseline: desktop cooler/airflow answer, or laptop model and official power-envelope reference;
- for formal noise comparison: SPL/device, microphone distance and position, background noise, ambient temperature, duration, and repeated samples;
- warm-up, start point, route or operation, and measurement window.

Do not change an unrelated test condition between baseline and candidate. If it must change, mark the comparison as inconclusive and repeat the baseline.

For a deep record, read
[workload-record-templates.md](workload-record-templates.md) only when the user
needs the full game, synthetic, production, or stability template.

## Complete gate with a supplied candidate

When all five gate facts and one bounded candidate are explicit, validate
control identity/unit, exposure, recovery, one-variable scope, and pass/abort
without repeating intake or deriving another candidate. Load only the
control/advice references that apply. Missing facts return to the
incomplete-gate path. Run the helper only to derive a candidate, never merely to
validate an existing one, and do not inspect its source. A supplied GPU curve
uses only [../tuning/gpu-curve-baseline.md](../tuning/gpu-curve-baseline.md) and
[../tuning/gpu-clock-behavior.md](../tuning/gpu-clock-behavior.md) unless safety
is unclear.

## One-screen experiment card

Before application use compact prose by default. Preserve required fields and notice placement. Choose order and wording
to fit the decision. A settings card, table, or fenced block is content
to retain when requested. For beginner GPU work use the compact card in
`references/tuning/beginner-gpu-auto-oc.md`.
This full template is a data checklist, not a form to dump on a novice.

- Route, goal, stable baseline, cooling/power evidence and one variable.
- Explanation (depth adapted to the user and risk) covering change, constants,
  tradeoff, useful analogy, stop and recovery.
- Before -> candidate (same paragraph) with localized safety notice from SKILL.md.
- Expected gain, pass criteria, abort signals and rollback.
- Persistence required (test only, reboot or normal use), sensor limits
  and noise measurement limits.
- Decision after test — keep, continue, revert or stop. If inconclusive,
  repeat-or-diagnose without forcing a verdict.

Quick uses the minimum useful set within the gate. Deep attaches the record.
Never place a mode label in the body or card. Mention depth once in natural
prose only if useful. Avoid repeated status lines and decorative subheadings.
