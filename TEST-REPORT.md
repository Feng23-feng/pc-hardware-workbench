# PCHW 2.9.3-test.3 test report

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
  `B8D8DED647FC5D8C9FDC00098A413AE771299477BE9CCA5F9BC79E0791098D66`
- Orrery page SHA-256:
  `1E7CE271A5974222EE714B6942AC422ABE34DE0B187DAFAB18044FE47FC37BC0`
- Orrery page bytes: 180,473
- Skill evolution site check: PASS
- Version consistency: PASS (`2.9.3`)
- Release index smoke: PASS; Codex Skill 92, Portable 84, DSH 53 releases
  indexed using the environment-neutral default releases path.

## Acceptance boundary

Model-assisted local PASS:

- healthy rc.7 temporary Runtime started;
- synthetic CSV attachment uploaded;
- one-time local read plus Task-artifact permission recorded;
- local HWiNFO analysis completed.

PENDING:

- SkillDock source-agent visual writeback through a real source Thread;
- independent human sign-off;
- clean Windows install/upgrade/repair/restart/uninstall lifecycle;
- multi-platform and final release-byte Edge acceptance.

No automated or model-assisted result is promoted to independent human sign-off.
