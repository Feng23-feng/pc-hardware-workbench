# Known issues

Date: 2026-11-30

This file tracks release boundaries for the frozen local `2.9.4-test.1` beta
candidate. It does not claim that the candidate has been published.

## Release-blocking or pending

- `PENDING`: independent human sign-off has not been completed.
- `PENDING`: SkillDock source-agent visual writeback has not been observed
  through a real source Thread.
- `PENDING`: clean Windows install, upgrade, repair, restart, and uninstall
  lifecycle acceptance.
- `PENDING`: multi-platform acceptance and final release-byte Edge acceptance.
- `PENDING`: integrated Skill-only plus Runtime-only package sign-off. SkillDock
  rc.7 remains contract-compatible but is not the same release byte.

## Accepted limitations

- The healthy rc.7 local workflow passed model-assisted startup, attachment
  upload, one-time permission, and local HWiNFO analysis. Its package contains
  the older PCHW `2.9.3` subset, so this is not a byte-level sign-off of the new
  `2.9.4-test.1` package and not a complete Agent-writeback acceptance.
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
