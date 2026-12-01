# SkillDock rc.8 handoff

Updated: 2026-12-01 (+08:00)

## Current result

- Preserve the reviewed Graphite Copper 2.0 result-first UI. No redesign or new
  product feature was introduced in this integration pass.
- Preserve the completed Runtime result, schema, recovery, artifact ownership,
  permission, and evidence behavior.
- Integrate PCHW `2.9.4-test.1` from release commit
  `abe3410ab4bf967355f2e025ad3e2f5d638bab7a`.
- Isolate `runtime_binding_hint` cookies by Runtime launch ID so two local ports
  no longer overwrite each other's binding evidence.
- Prepare local rc.8 integrated, user, and Runtime-only packages. Nothing was
  pushed, uploaded, tagged, or formally released.

## Source state

- Branch: `codex/skilldock-rc8-integration`
- Candidate source commit recorded by `RC-MANIFEST.json`:
  `eb44253eee5547955f9c2d73df439bb2d5cd25d0`
- This `HANDOFF.md` commit is documentation-only and does not alter the already
  built candidate.
- Pre-integration backup ref:
  `refs/backups/skilldock/pre-rc8-20261201`
- Backup commit: `92f93aa5d9185538ba18f219175876bafca50500`
- Backup ZIP:
  `C:\Users\28271\Documents\Codex\skill-surface-backups\skill-surface-pre-rc8-20261201.zip`
- Backup ZIP SHA-256:
  `0CC983F1BE5D399A770C2845EB4F74D657C1B2D67F9E54A49C76D051E7E07089`

## PCHW identity

- Public asset: `2.9.4-test.1`
- Skill metadata version: `2.9.4`
- Source tree SHA-256:
  `ae0a1fec5e9afca8b6c6c6f8fef68f47fa5abf25a378b7ae71c4398f67f7b841`
- Source tree files: `157`
- Packaged tree SHA-256 after excluding `tests`:
  `46a631ba3c737a37ef39f0fe5d3f6fb2896276a38eb22bbc94a7bfb176dc081d`
- Packaged tree files: `114`
- Installer asset SHA-256:
  `6E526D7ACB89A33661A083AB6CADE8369C8F42A50724F4711014B005EF1CD9BB`

## Local candidate packages

| Package | Bytes | SHA-256 |
| --- | ---: | --- |
| `dist/SkillDock-PCHW-0.1.0-rc.8-win-x64.zip` | 35,804,637 | `6ab067ac73333dceaf94e6c1874bfa308d4625eec1ccc9fdd1a704670e959bdd` |
| `dist/SkillDock-PCHW-0.1.0-rc.8-win-x64-user.zip` | 35,566,456 | `cf2d0265dc286e0ceb4b2a22e8f5cc4d0caff9124f151a1ac5f98687b0c6c6a2` |
| `dist/SkillDock-Runtime-0.1.0-rc.8-win-x64.zip` | 35,251,334 | `a43519c1f5ef2bb4519845a238c52aa67ac953dffdab5ea91ab665c9e011d1d0` |

Each archive has a matching `.sha256` sidecar. The integrated package also has
a verification receipt; the user and Runtime-only packages have passed their
dedicated verifiers.

## Verified on 2026-12-01

- Frozen Node `24.22.1` and SQLite `3.53.4`; `verify:frozen` passed.
- SkillDock schema, Task/Artifact ownership, Runtime recovery, permissions,
  source-hosted contract, and full source regression passed.
- Two simultaneous Runtime ports received separate binding cookies; the
  isolation regression passed.
- PCHW full automated Skill suite passed.
- PCHW and embedded Skill validators returned `Skill is valid!`.
- Integrated, user, and Runtime-only package verification passed.
- Desktop and 390 px storage UI regression passed.
- Visible Edge automatic source-result refresh passed.
- Packaged Skill upgrade, portable launcher discovery, and Explorer handoff
  passed.

## Pending or skipped

- `PENDING`: clean Windows install/upgrade/restart/uninstall acceptance.
- `PENDING`: independent human user signoff.
- `PENDING`: real Codex source Thread write-back as a final release gate.
- `SKIP`: Live Collector and Live LHM; no authorized live environment was
  supplied.
- `NOT PERFORMED`: GitHub push, tag, upload, and formal release.

## Next action

Send the local integrated/user packages for external review. Do not start a new
redesign, broaden scope, or publish until the review and clean-Windows/manual
signoff decisions are recorded.
