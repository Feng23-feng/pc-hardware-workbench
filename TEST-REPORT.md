# PCHW 2.9.4-test.1 test report

Date: 2026-11-30

Candidate status: local Beta release candidate; not pushed, tagged, or published.

## Automated Skill suite

Result: PASS.

The complete Windows Skill suite passed:

- contract, encoding, PowerShell parsing, device identity, inventory, collector
  static/path checks;
- telemetry analyzer/audit/chart/pack/normalization, memory basis, tuning
  conclusion, evidence pipeline;
- Hardware Case and HTML report, RAG evidence, GPU automatic candidates, LHM
  adapter, Doctor, PCWB CLI;
- Workbench surface/runtime, telemetry broker, claim verification, PresentMon;
- interaction and entry-budget contracts.

Automatic boundary results:

- Live Collector smoke: SKIP because no explicit live collection was requested.
- Live LHM Web/WMI: SKIP because no authorized running LHM service was supplied.

## Reverse GPU-gate test

Scenario: the user supplied `950 mV / 2670 MHz` and four complete gate facts,
but omitted the saved recovery profile and credible recovery path while asking
for a compact card.

Observed C behavior:

- mandatory gate material was read;
- personalized tuning was blocked;
- no compact candidate card or experiment-start instruction was emitted;
- the response asked for saved current state and a credible recovery path.

Result: PASS.

## Validators and release checks

- Source Skill validator: `Skill is valid!`
- Installed Skill validator: `Skill is valid!`
- Source/installed content: 157 source files, missing 0, hash mismatch 0;
  installed-only `INSTALL-INFO.json`.
- Orrery `zh-CN`: PASS
- Orrery `en-US`: PASS
- Orrery aggregate SHA-256:
  `AEB30E84E917C572EF3C0800B0DDB263EDCCF969646343190B6DCCEDC6424EA8`
- Orrery page SHA-256:
  `37928AA0A8185A10E26D9C17ED52CF57BC6FE2B013E496A77ECCD962A2ED3F7B`
- Orrery page bytes: 180,473
- Skill evolution site check: PASS
- Skill evolution browser runtime: PASS (desktop, compact desktop, and mobile)
- Version consistency: PASS (`2.9.4-test.1`; public release remains `2.9.3-test.2`)
- Release index smoke: PASS; Codex Skill 92, Portable 84, DSH 53 releases
  indexed using the environment-neutral default releases path.

## Acceptance boundary

Model-assisted local PASS:

- healthy rc.7 temporary Runtime started;
- synthetic CSV attachment uploaded;
- one-time local read plus Task-artifact permission recorded;
- local HWiNFO analysis completed.

The tested rc.7 user package contains its own PCHW `2.9.3` release subset. This
is not a byte-level sign-off of the new `2.9.4-test.1` package.

PENDING:

- SkillDock source-agent visual writeback through a real source Thread;
- independent human sign-off;
- clean Windows install/upgrade/repair/restart/uninstall lifecycle;
- multi-platform and final release-byte Edge acceptance.

No automated or model-assisted result is promoted to independent human sign-off.
