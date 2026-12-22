# Known issues

Date: 2026-12-22

This file tracks release boundaries for the PCHW 2.9.5 public test version
with the public test tag `v2.9.5-test.1`.

## Validation status and real-environment checks

- `COMPLETED (2026-12-22)`: local four-package prebuild and offline acceptance,
  including actual ZIP members and SHA-256 values, generated manifests,
  BUILD-INFO source binding, isolated installer regression, Portable self-test,
  Skill validation, payload checks, user flows, and desktop/mobile site checks.
- `PENDING`: remote Windows CI, the official GitHub asset build from the final
  release commit, final checksum regeneration, GitHub Pre-release publication,
  and Pages deployment/live verification.
- `PENDING`: independent human sign-off and real long-running Agent behavior.
- `PENDING`: SkillDock source-agent visual writeback observed through a real
  source Thread.
- `PENDING`: clean Windows install, upgrade, repair, restart, and uninstall
  lifecycle acceptance.
- `PENDING`: multi-platform acceptance and final release-byte Edge acceptance.
- `PENDING`: integrated Skill-only plus Runtime-only sign-off. SkillDock rc.8
  publicly embeds PCHW `2.9.4-test.1`; independent PCHW `2.9.5-test.1` plus
  Runtime-only rc.8 is contract-compatible but is not the same integrated bundle.
- `SKIP`: Live Collector and Live LHM Web/WMI when no explicit authorized live
  environment is available.

## Accepted product limitations

- 3DMark v1 can recognize and read supported local `.3dmark-result` records from
  an explicit file or an explicitly authorized folder preview/selection. This
  includes Time Spy Custom and Steel Nomad Stress Test, with run status,
  not-computed/not-run placeholders, and stress-loop protocol handling. Standard
  score comparison, goal progress, and retention analysis apply only to eligible
  completed standard records that pass project, version, status, score-object,
  and comparability checks. It does not crawl drives, read SI/monitoring payloads,
  certify online scores, or interpret unsupported projects/versions.
- D3, D4, D5-01, D5-02, and D5-03 all support `SummaryOnly`, which returns a
  structured result without generating SVG; summary size and resource use depend
  on the input. Only D3, D4, and D5-03 support `Overview`, `Detail`, and explicit
  `-View Full`; D5-01 and D5-02 have no layered interface. The legacy D5-03
  `SummaryOnly` / SVG path can still show zero unmatched entries when comparison
  is unavailable; interpret unmatched results only when `comparisonAvailable=true`.
- Portable keeps specialist readers, renderers, evidence packs, hardware-case
  and PCWB scripts as direct advanced entry points; the main menu does not list
  every specialist script.
- SkillDock `0.1.0-rc.8` user packages embed PCHW `2.9.4-test.1`. They do not
  contain independent PCHW `2.9.5-test.1` bytes. Installing the integrated user
  bundle replaces an existing Skill; keeping `2.9.5-test.1` requires a separate
  Skill installation plus Runtime-only, which is a distinct cross-package path.
- API exact currency cost remains `UNAVAILABLE`; subscription usage is not
  converted into invented API cost.

## Historical evidence retained

- SkillDock rc.8 records automated, release-package, desktop/mobile UI, and
  visible Edge refresh acceptance for its embedded PCHW `2.9.4-test.1`; it remains
  a public Pre-release without real source-agent writeback or independent human signoff.
- The healthy rc.7 local workflow and its model-assisted acceptance remain
  historical evidence for the older PCHW `2.9.3-test.1` subset.
- Measured non-wins from earlier retention measurements remain visible and are
  not repackaged as speed or token-savings claims.

## Safety status

- No hardware setting is changed automatically.
- Permission and sandbox boundaries are unchanged.
- Physical-danger hard stops are unchanged.
- A supplied GPU candidate cannot enter the compact path while any of the five
  tuning gates is missing.
- `HardwareWrite: none` and `BroadDistributionApproved: false`.
