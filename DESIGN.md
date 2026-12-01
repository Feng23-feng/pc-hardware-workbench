# SkillDock Design System

## Direction

SkillDock is a consumer-professional local diagnostic surface. It should feel
quiet, trustworthy, continuous, and native to the current Task. It is not a SaaS
admin console, a hardware monitoring wall, or an independent chat client.

Reference intent:

- Apple system tools for restraint, component consistency, and state clarity.
- Google PageSpeed Insights for conclusion-first information architecture.
- Codex for continuity between the source conversation and the local Task.

Do not copy another product's palette, score rings, glass effects, or component
chrome.

## Information Architecture

Primary task flow:

`describe problem → provide data → confirm permission when required → check → conclusion → next action → evidence`

Result hierarchy:

`status → result title → reason/limitation → next action → key metrics → data overview → detailed evidence → technical information`

Technical information is available but collapsed by default.

## Typography

- UI family: Segoe UI Variable, Segoe UI, Microsoft YaHei UI, sans-serif.
- Data family: Cascadia Mono or Consolas only for measurements, hashes, logs,
  and technical identifiers.
- Desktop page title: 32px, weight 600–700.
- Mobile page title: 26–28px.
- Result title: 28–32px.
- Module title: 18px, weight 600.
- Body: 14–15px with 1.6 line height.
- Explanatory copy in wide forms and results may use 680–760px measures; avoid
  narrow fixed measures that create one-character final lines.
- Supporting text: 12–13px.
- Button text: 14px, weight 600–680.
- Key values: 28–32px desktop; first mobile value 24–26px.

## Color Tokens

| Token | Value | Purpose |
| --- | --- | --- |
| Canvas | `#F7F7F5` | page |
| Surface | `#FFFFFF` | primary surface |
| Surface Muted | `#EAE8E5` | grouped data and secondary surfaces |
| Border | `#DED9D1` | dividers and card edges |
| Control Border | `#99938A` | inputs and interactive boundaries |
| Ink | `#202124` | primary text and main buttons |
| Ink Muted | `#6B635B` | secondary text |
| Copper | `#B87348` | icons, status and restrained accent |
| Copper Action | `#9F5D38` | copper text and high-contrast action states |
| Copper Soft | `#F4E9E1` | restoration and quiet informational states |

Red is reserved for actual errors or destructive actions. Amber is reserved for
pending warnings. Blue is reserved for meaningful data semantics.

## Spacing and Shape

- Base rhythm: 4px and 8px.
- Tight label groups: 8px.
- Related controls: 12px.
- Card padding: 16px.
- Module spacing: 24px.
- Major sections: 32px.
- Inputs: 8–12px radius.
- Cards: 8–12px radius.
- Large forms: 12px radius.
- Buttons: 8px radius.

## Core Components

- Primary button: graphite fill, white text, 44–48px minimum height.
- Secondary button: light or transparent surface with subtle border.
- Tertiary action: text or text with a small functional icon.
- File card: compact by default, file identity and status on the left, secondary
  actions on the right, natural expansion for previews.
- Upload area: one dashed horizontal region with a centered add action and
  format guidance.
- Metric card: meaningful label, prominent value, clear unit, no inferred
  health state.
- Notice: semantic state without relying on color alone.
- Permission card: explicit resource, scope, duration, allow-once, optional
  eligible repeat grant, and deny; technical identifiers stay collapsed.
- While permission is pending, the permission decision is the only task action;
  show a compact current-check summary instead of the full editor. A denied
  request remains a neutral unexecuted state, not an error.
- Disclosure row: entire row clickable, visible label, count, icon, and chevron.
- Attachment groups use one consistent `检查数据` heading across draft and saved
  states, with human-readable file types.
- Removing a draft attachment uses the neutral verb `移除`; danger treatment is
  reserved for persistent data deletion with a confirmation flow.
- Upload regions stay around 88–96px high with 16–24px separation from the
  related attachment group.
- At 1440×900, the completed-result first view should show the full data
  overview and expose the detailed-evidence entry without shrinking fonts.
- Metric range explanations are rendered only when the metric values are
  actually ranges; they describe record minima and maxima without implying
  normal operating limits.
- Completion state uses an inline SVG circle-and-check icon rather than an
  ambiguous standalone dot.
- The `检查与安全信息` disclosure uses a visible chevron and the full summary row
  as its click and keyboard target.
- The storage dialog keeps cleanup/export actions horizontal, collapses
  technical backup names, and favors user-facing terms over Runtime/Task jargon.

## Responsive Rules

- Preserve one main column.
- Design board: 1440×900; compact desktop acceptance: 1280×720.
- Desktop content width remains 900px through 1280px viewports, expands to
  1040px from 1440px, and reaches a 1120px maximum from 1920px. It stays
  centered and never stretches to the full 4K canvas.
- Standard breakpoints: 480px, 768px, 1024px, and 1440px.
- Large screens add a 1920px content breakpoint.
- Desktop page side margin: at least 32px; tablet: 24px; mobile: 16px.
- Clean initial tasks stay directly below the header. When the viewport is at
  least 1440×1000px, the workspace fills the remaining height so the footer is
  anchored to the bottom without vertically moving the task content.
- Desktop header: 64px; mobile header: 56px.
- Page side padding: 16px on mobile.
- Desktop metrics: independent cards; five metrics use 2×2 plus one full-width
  row.
- Mobile metrics: one bordered warm-gray container with compact rows.
- Primary actions are full width on mobile.
- Compact-height mode applies below 800px viewport height for desktop windows.
- No horizontal scrolling at 320, 375, 390, 600, 768, 960, 1024, 1280, 1366,
  1440, 1920, 2560, or 3840px.
- Validate 125% and 150% display scaling without clipped controls or text.

## Motion and States

- Use motion only for state changes and disclosures.
- Standard transition duration: 150–220ms.
- Every action includes default, hover, active, focus, disabled, and loading
  states.
- Disabled controls explain the real blocking condition.
- Reduced-motion preferences are respected.

## Prohibited

- Fake health scores, unsupported anomaly labels, and hard-coded diagnoses.
- Independent chat entry or a second Agent conversation.
- Automatic hardware changes or permission broadening.
- Decorative illustrations, glassmorphism, gradient text, large shadows, or
  ornamental step indicators.
- Changing product architecture to solve a local visual problem.
