# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Stack

Local Node.js service, static HTML/CSS/JavaScript browser surface, and installed
Skill runtimes.

## Users

PC Hardware Workbench serves Windows users who need to understand a hardware
problem, inspect local telemetry, decide what evidence to collect next, or make
a safer upgrade and tuning decision. SkillDock is used inside a supported Codex
current conversation; DSH and other hosts may use the PCHW chat and analysis
skills without the panel.

## Product Purpose

SkillDock provides a local graphical surface for the current Agent Task. It
shows the active problem, attachments, permission decisions, validated
artifacts, conclusions, evidence, uncertainty, and the next action while
keeping Agent reasoning and hardware-domain rules in their proper layers.
Success means a user can understand what was checked, what remains unknown, and
what to do next without reading implementation internals.

## Positioning

SkillDock is not an independent Agent or a general dashboard. PCHW supplies
hardware rules and evidence analysis; the Agent supplies reasoning and
conclusions; SkillDock supplies task continuity, local interaction, permission
confirmation, visualization, recovery, and result return to the source
conversation.

## Operating Context

The normal entry is Skill-triggered from the current Agent conversation. The
panel binds to one current Task and one source conversation. Simple questions
remain in chat. A graphical surface appears when permission confirmation,
charts, evidence tables, artifacts, or guided interaction add value.

## Capabilities and Constraints

- Windows-first hardware inventory, troubleshooting, telemetry, PresentMon, and
  upgrade/tuning guidance through PCHW.
- Local-only loopback surface with authenticated API and artifact delivery.
- Explicit, scoped permission confirmation before local analysis.
- Same-Task recovery after panel or Runtime restart.
- Attachment preview, artifact download, result return, storage inventory,
  protected Runtime backup, and export-gated Task cleanup.
- No arbitrary shell execution, background model turns, fake diagnostic scores,
  automatic hardware modification, or unsupported host claims.
- The current public SkillDock panel promise is Codex current conversation only.

## Brand Commitments

The product name is SkillDock, Chinese name 技能坞. Its brand subtitle reflects
the active Skill and falls back to PC Hardware Workbench. PC Hardware Workbench
remains the hardware-domain Skill. The approved visual direction is Graphite
Copper: warm neutral surfaces, graphite primary actions, restrained copper
emphasis, and steel blue only for meaningful data/information states.

## Evidence on Hand

The repository contains package verification, frozen-runtime tests, real Edge
DOM evidence, PCHW surface-contract tests, task recovery evidence, storage
export/cleanup evidence, responsive captures from 320 through 3840 CSS pixels,
and a 3840×2160 physical capture at 150% display scaling. Clean Windows
installation and final human signoff remain pending.

## Product Principles

1. Show progress toward solving the user's problem, not the system's execution
   steps.
2. Keep one clear primary action per page.
3. Present conclusion and next action first; reveal technical evidence on
   demand.
4. Keep safety and permissions visible and explicit even when the interface is
   simplified.
5. Never generate a diagnosis, health score, or hardware change that the
   available evidence cannot support.

## Accessibility & Inclusion

Primary flows must support keyboard access, visible focus, readable contrast,
disabled-state explanations, and responsive layouts without horizontal
overflow. Interactive targets should meet a 44px touch target where practical.
