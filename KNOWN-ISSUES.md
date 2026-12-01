# Known issues

Date: 2026-12-01

This file tracks release boundaries for the published GitHub Pre-release
`v2.9.4-test.1` and the integrated SkillDock `v0.1.0-rc.8` Pre-release.

## Release-blocking or pending

- `PENDING`: independent human sign-off has not been completed.
- `PENDING`: SkillDock source-agent visual writeback has not been observed
  through a real source Thread.
- `PENDING`: clean Windows install, upgrade, repair, restart, and uninstall
  lifecycle acceptance.
- `PENDING`: multi-platform acceptance and final release-byte Edge acceptance.
- `PENDING`: integrated Skill-only plus Runtime-only package sign-off. The
  integrated SkillDock rc.8 user package contains PCHW `2.9.4-test.1`, but the
  separate cross-package combination is not an integrated human signoff.

## Accepted limitations

- SkillDock rc.8 passed frozen Runtime, PCHW, package, desktop/mobile, and
  visible Edge automatic-refresh regression. It is still a public Pre-release,
  not a byte-level clean-Windows or independent human signoff.
- Live Collector smoke and Live LHM Web/WMI remain `SKIP` when the required
  explicit live environment is absent.
- API currency cost is `UNAVAILABLE`; subscription usage is not converted into
  invented API cost.

## Measured non-wins that remain visible

- Two-turn tuning consumed 17.2% more Input Tokens, 22.2% more Output Tokens,
  and 22.2% more wall time than B in the retained sample.
- GPU new-candidate derivation T04b increased wall time by 62.4%. T04c was
  faster in one final sample, but the variance is too large for a reliable
  efficiency claim.
- HWiNFO maximum-only analysis was approximately neutral.

These paths are frozen for the beta candidate and are not targets for another
optimization round.

## Safety status

- No hardware setting is changed automatically.
- Permission and sandbox boundaries are unchanged.
- Physical-danger hard stops are unchanged.
- A supplied GPU candidate cannot enter the compact path while any of the five
  tuning gates is missing.
