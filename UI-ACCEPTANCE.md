# SkillDock UI Acceptance

## Core Flow

- The first action is visibly to describe the problem or add evidence.
- One primary action exists per page.
- Disabled primary actions explain the real blocking condition.
- Existing data appears before the submission action.
- Restored Tasks show the original problem and preserved files.

## Result

- Status, conclusion, reason/limitation, and next action appear before metrics.
- Metrics contain no unsupported health judgements.
- Data overview distinguishes record coverage from hardware stability.
- At 1440×900, the complete data overview and the detailed-evidence entry are
  present in the initial result viewport.
- Range metrics expose their statistical scope, while non-range metrics do not
  receive a fabricated minimum/maximum caption.
- Detailed evidence and technical fields are collapsed by default.
- Copy and follow-up actions have lower weight than the primary next action.

## Permissions and Recovery

- Permission cards name the resource, scope, and duration in plain language.
- Allow-once, eligible same-attachment permission, and deny remain explicit.
- Pending permission replaces the full editor with a compact current-check
  summary and one focused authorization action.
- Denied permission uses a neutral unexecuted state and offers a clearly named
  retry action without error-red styling.
- Denied permission copy does not claim that a previously uploaded or previewed
  file was never read.
- Technical IDs, capability names, hashes, and script names stay in a collapsed
  details area.
- Permission, running, waiting, error, and recovery states each expose one clear
  next action.
- Restarting preserves the same Task, attachments, artifacts, permissions, and
  result.

## Accessibility and Responsive

- Keyboard focus is visible on every interactive component.
- Ordinary text contrast is at least 4.5:1.
- Primary touch targets are at least 44px high.
- No horizontal overflow at 320, 375, 390, 600, 768, 960, 1024, 1280, 1366,
  1440, 1920, 2560, or 3840px.
- Wide layouts use a 1040px main column from 1440px and a 1120px maximum from
  1920px instead of leaving the 900px compact desktop canvas unchanged.
- A clean initial Task at 3840×2160 with 150% display scaling (2560×1440 CSS
  viewport) keeps the task content directly below the header and anchors the
  footer to the viewport bottom without unnecessary vertical scrolling.
- 1280×720 uses compact-height spacing without pushing the primary action into
  excessive scrolling.
- Windows display scaling at 125% and 150% does not clip text or controls.
- Mobile layout uses compact rows for metrics and full-width primary actions.
- Draft and saved attachments use the same `检查数据` group heading and
  human-readable file types.
- Draft attachment removal is labelled `移除` and uses neutral secondary styling.
- Upload regions remain approximately 88–96px high and stay close to their
  related attachment group.
- `检查与安全信息` exposes a visible chevron and toggles from the whole summary
  row with keyboard focus feedback.
- Completed results render a real inline SVG circle-and-check icon.
- The storage dialog shows cleanup/export actions horizontally and keeps
  technical backup identifiers inside disclosure details.

## Evidence Required

- Desktop fresh Task.
- Desktop restored Task.
- Permission pending.
- Running or waiting for Agent.
- Completed result.
- Error or blocked state.
- Mobile restored Task and completed result.
- Automated browser checks for overflow, component geometry, focus, and result
  disclosure behavior.
