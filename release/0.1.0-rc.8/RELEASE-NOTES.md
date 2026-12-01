# Release notes: 0.1.0-rc.8

## Components

| Component | Version |
| --- | --- |
| SkillDock application | `0.1.0-rc.8` |
| PC Hardware Workbench Skill | `2.9.4-test.1` |
| SkillSurface contract | `1.0` |
| SkillRuntime contract | `1.0` |
| AgentDriver contract | `1.0` |
| Bundled Node | `24.22.1` |
| Bundled SQLite | `3.53.4` |

## Highlights

- Preserve the reviewed Graphite Copper 2.0 result-first interface and its
  desktop/mobile interaction design.
- Preserve the completed Runtime result, schema, recovery, artifact ownership,
  permission, uncertainty, and evidence behavior.
- Integrate PCHW `2.9.4-test.1`, including dual PresentMon timing-scope
  analysis, evidence-semantics clarifications, and updated regression tests.
- Scope Runtime binding cookies by launch ID and remove the legacy shared cookie
  that could cause `runtime_hint_mismatch` when two local ports stayed open.
- Fix the release builder so it no longer removes the attachment
  `interactive: true` UI flag while stripping development permission labels.

## Compatibility

- PCHW `2.8.0` remains the only exact legacy bridge without a surface contract.
- PCHW versions after `2.8.0` must declare `pchw-source-hosted` contract `1.x`
  satisfying minimum version and capability requirements.
- UI state schema must be exactly `1.2`; event schema must be exactly `1.0`.
- Contract major `2` and later fail closed until a compatible adapter exists.

## Release status

This is a public GitHub Pre-release. Clean Windows installation/uninstallation,
real source-agent visual write-back, and complete user signoff remain `PENDING`.
The formal default entry, default traffic, background write, coordinator
recovery, and automatic hardware changes remain closed. This is not a stable
release.
