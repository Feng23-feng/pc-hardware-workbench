# SkillDock / PCHW 0.1.0-rc.8

Status: **public Pre-release; not a stable release**.

This release combines SkillDock application `0.1.0-rc.8` with PC Hardware
Workbench `2.9.4-test.1`. Its graphical workflow puts the current result and
next action first. It does not enable the formal default entry, default traffic,
background write, coordinator recovery, or automatic hardware changes.

## What changed

- Present the current judgment, recommended next step, and key evidence first,
  while keeping attachments, charts, permission confirmations, and task recovery
  in one workflow.
- Runtime continues to cover results, schema checks, recovery,
  artifact ownership, permissions, and evidence.
- Integrate the exact PCHW `2.9.4-test.1` release tree from commit
  `abe3410ab4bf967355f2e025ad3e2f5d638bab7a`.
- Isolate Runtime binding cookies by launch ID so two local Runtime ports do not
  overwrite each other's binding evidence.
- Preserve attachment re-analysis actions in the release package by removing an
  over-broad build-time rewrite of `interactive: true`.

## Public test package

```text
dist/SkillDock-PCHW-0.1.0-rc.8-win-x64.zip
dist/SkillDock-PCHW-0.1.0-rc.8-win-x64.zip.sha256
dist/SkillDock-PCHW-0.1.0-rc.8-win-x64-user.zip
dist/SkillDock-Runtime-0.1.0-rc.8-win-x64.zip
```

The adjacent `.sha256` sidecar and verification JSON are authoritative for the
exact archive bytes and digest.

The integrated user package is the recommended download for Codex Desktop users.
The integrated RC is for release verification, and Runtime-only is for advanced
installation when a compatible PCHW Skill is already present.

## Current gates

| Gate | State |
| --- | --- |
| Frozen Node/SQLite check and full automated regression | PASS on 2026-12-01 |
| PCHW Skill validator, full test suite, and release-source identity | PASS on 2026-12-01 |
| RC, integrated user, and Runtime-only package verification | PASS on 2026-12-01 |
| Visible Edge desktop/mobile regression | PASS on 2026-12-01 |
| Clean Windows installation and uninstallation | PENDING |
| User release signoff | PENDING |
| Formal stable release | NOT PERFORMED |
| GitHub Pre-release and asset upload | COMPLETED BY RELEASE PROCESS |

Read [RELEASE-NOTES.md](RELEASE-NOTES.md),
[KNOWN-LIMITATIONS.md](KNOWN-LIMITATIONS.md),
[INSTALL.md](INSTALL.md),
[SUPPORT-MATRIX.md](SUPPORT-MATRIX.md), and
[CLEAN-WINDOWS-ACCEPTANCE.md](CLEAN-WINDOWS-ACCEPTANCE.md) before using this
test build.
