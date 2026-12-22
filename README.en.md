# PC Hardware Workbench

[中文](README.md) | [English](README.en.md)

**A Windows hardware diagnostic and safe-tuning Agent Skill.** Use it from
Codex, DeepSeek Harness, or another compatible Agent to read local hardware
inventory, analyze HWiNFO, PresentMon and local 3DMark results, logs, and
screenshots, and
turn the evidence into troubleshooting, tuning, or upgrade guidance. Every
persistent hardware change remains manual.

The current source version is **2.9.5**, a public test release with the
**2.9.5-test.1** public test tag. There is no stable release yet; final
published attachments, publication time and checksums are authoritative on
GitHub Releases. Local prebuild and offline validation completed on
2026-12-22.

See the [2.9.5-test.1 release notes](docs/releases/2.9.5-test.1.md),
[known issues](KNOWN-ISSUES.md), and [test report](TEST-REPORT.md).

[Download PCHW Skill](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-workbench-v2.9.5-test.1-installer.zip) ·
[Download SkillDock rc.8 user bundle](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v0.1.0-rc.8/SkillDock-PCHW-0.1.0-rc.8-win-x64-user.zip) ·
[Download Portable](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-portable-v2.9.5-test.1.zip) ·
[Project site](https://feng23-feng.github.io/pc-hardware-workbench/skill-evolution/)

<p align="center">
  <img src="docs/skill-evolution/assets/pchw-start-desktop.png"
       alt="SkillDock start screen for describing a problem and adding HWINFO CSV, logs, or screenshots"
       width="960">
</p>

## What it helps with

- **Inspect the current system.** Read visible CPU, GPU, motherboard, memory,
  storage, display, and battery information, and state which fields could not be
  read without guessing missing models.
- **Investigate stutter, frame drops, and thermal issues.** Read HWiNFO and
  PresentMon CSV files, sensor snapshots, and logs while preserving time range,
  sample interval, missing values, and source for traceable charts and evidence.
- **Reduce blind tuning risk.** CPU/GPU tuning first checks device identity,
  baseline, fixed workload, recovery path, and stop conditions. Incomplete
  evidence produces the smallest useful next step, not values to apply directly.
- **Choose between keep, repair, and upgrade.** Compare the device, workload,
  budget, and available evidence instead of reducing the decision to one score.

PCHW is an Agent Skill, not a separate chatbot. The Agent handles conversation
and reasoning; local tools provide read-only collection, deterministic analysis,
and evidence checks. SkillDock is the optional graphical layer.


## What changes in 2.9.5

- **Work directly with local results.** Read one `.3dmark-result`, or preview and
  select results from an explicitly authorized folder. Supported records such as
  Time Spy Custom and Steel Nomad Stress Test can also be recognized and read,
  with run status, not-computed/not-run placeholders, and stress-loop handling;
  standard score comparison, goal progress, and retention analysis apply only to
  eligible projects, versions, completed states, score objects, and comparable
  conditions. Drives are never crawled automatically, SI/monitoring payloads are
  not read, and this is not online certification.
- **Compare several runs and configurations.** Review run/config comparisons,
  GPU voltage-frequency distributions, single-goal outcomes, performance/cost,
  and adjacent benefits. All five can return structured text summaries without
  first generating a chart; run/config comparisons, V/F distributions, and
  adjacent benefits also offer overview, detail, or an explicit full expansion,
  while single-goal results and performance/cost do not have that layered view.
  Summary size and resource use depend on the input.
- **Get the right analysis for the question.** Natural language routing selects
  score, frame-time, telemetry, tuning, or upgrade analysis; text comes first,
  and charts are created only when visual delivery helps.
- **Fewer interruptions and less process noise.** Reuse facts the user already
  confirmed and ask only what changes the decision. Simple concepts, short
  results, and read-only analysis can finish naturally without a full template.
- **More transparent local execution.** Child processes have timeout and cleanup
  boundaries, and owned temporary folders are closed with their task. Zero
  measurement interference is not promised, and hardware settings remain manual.
- **Leaner, verifiable user packages.** Ordinary user ZIPs omit repository tests;
  the Installer additionally omits the contribution guide and site preview image
  that are not used in the user flow, while retaining runtime scripts, user docs,
  required images, and the license. Portable keeps its complete runtime tree and
  license, and generated manifests record the actual package contents.

## Choose an installation

| Your situation | Choose | What you get |
| --- | --- | --- |
| Chat, collect, and analyze from Codex or another compatible Agent | **PCHW Skill** | Full Skill, scripts, evidence rules, and local analysis; no panel |
| You want a graphical workspace centered on the current result and next action | **SkillDock + PCHW** | Local panel, attachments, charts, and results in the current Codex conversation; the rc.8 user package bundles PCHW `2.9.4-test.1`, while Runtime-only supports keeping independent PCHW `2.9.5-test.1` |
| You do not use an Agent, or want no installation | **PCHW Portable** | Standalone Windows menu plus bundled collection, CSV-analysis, and specialist scripts |

### 1. PCHW Skill

[Download the PCHW Skill installer](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-workbench-v2.9.5-test.1-installer.zip)

1. Verify and extract `pc-hardware-workbench-v2.9.5-test.1-installer.zip`.
2. Double-click `Install-PC-Hardware-Workbench.cmd`.
3. Restart Codex or start a new conversation.
4. Invoke `$pc-hardware-workbench`.

This package does not include SkillDock, Node.js, or the DSH-specific adapter.
The default Codex path is
`%USERPROFILE%\.codex\skills\pc-hardware-workbench`.

### 2. SkillDock panel

[Download the SkillDock rc.8 user bundle](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v0.1.0-rc.8/SkillDock-PCHW-0.1.0-rc.8-win-x64-user.zip)

The current public panel test bundle is **SkillDock `0.1.0-rc.8`**. Its user
package bundles PCHW `2.9.4-test.1` and uses `pchw-source-hosted` contract
`1.0.0`, UI schema `1.2`, event schema `1.0`, and the
`telemetry.csv.analyze` capability. Codex Desktop users should normally choose
this integrated user bundle. Independent PCHW `2.9.5-test.1` plus Runtime-only
rc.8 is contract-compatible but remains a distinct cross-package combination
without integrated human signoff.

1. With Codex Desktop already installed, download the `win-x64-user.zip` above.
2. Verify it, extract it, and double-click `Install.cmd`.
3. Wait for installation, then open the current Codex user conversation.
4. Describe the hardware problem; after explicit consent, the Skill opens the
   panel for that current task.

SkillDock is not another Agent and does not replace Codex. The panel is promised
only for the current Codex user conversation. DSH and other hosts continue to use
the non-panel PCHW Skill. The rc.8 user bundle backs up and replaces an existing
PCHW Skill and installs its embedded PCHW `2.9.4-test.1`. To keep independent
`2.9.5-test.1`, install that Skill first and use Runtime-only from Advanced
options instead of running the integrated user bundle.

### 3. PCHW Portable

[Download PCHW Portable](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-portable-v2.9.5-test.1.zip)

1. Verify and extract `pc-hardware-portable-v2.9.5-test.1.zip`.
2. Double-click `开始使用.cmd`.
3. Use the main menu for inventory, the beginner guide (troubleshooting, tuning,
   upgrades), generic monitoring-CSV analysis, guided manual tuning, review, or help.

Portable needs no Codex, DSH, API key, installer, or administrator rights. It
does not provide Agent conversation or the SkillDock panel. The menu's monitoring
analysis calls the generic `analyze-telemetry.ps1` analyzer and writes a text
summary. Dedicated PresentMon analysis, evidence packages, telemetry charts,
3DMark reading, hardware-case, and PCWB scripts are bundled for advanced direct
invocation and are not main-menu entries. Conversational judgement and automatic
routing come from the full Skill/Agent workflow; the graphical panel comes from
SkillDock.

## A redacted GPU frame-drop case

This example uses a redacted GPU frame-drop record. The page does not produce a
“hardware health score.” It gives the judgement the evidence currently supports:
frame-time spikes are concentrated in one repeated game scene, which narrows the
investigation but does not identify one hardware cause. The example contains 12
minutes and 12 valid samples from one repeated scene, with `59–118 FPS`, GPU
temperature `73–87 °C`, effective clock `1760–2670 MHz`, and power `176–312 W`.
The next step is one controlled follow-up recording in the same scene, comparing
background GPU usage, power, and frame time. Do not change hardware parameters
until the evidence supports that step.
This is the core PCHW rule: **state what the evidence can and cannot prove before
recommending the next action.**

<p align="center">
  <picture>
    <source media="(max-width: 700px)" srcset="docs/skill-evolution/assets/pchw-result-mobile.png">
    <img src="docs/skill-evolution/assets/pchw-result-desktop.png"
         alt="SkillDock redacted example showing a located frame-drop scene, a controlled retest, and key metrics without an immediate hardware change"
         width="960">
  </picture>
</p>

## Permission and safety boundaries

<p align="center">
  <img src="docs/skill-evolution/assets/pchw-permission-desktop.png"
       alt="SkillDock one-time read-only permission card for the current file and check"
       width="760">
</p>

- No automatic changes to BIOS/UEFI, clocks, voltage, power limits, fans, memory
  timings, or firmware.
- No automatic elevation, driver installation, or monitoring-software startup,
  and no bypass of permissions, anti-cheat, vendor locks, or safety controls.
- Local analysis requires explicit consent. “Allow this time only” covers only
  the current file and current check.
- CSV analysis binds artifacts to source hashes; cross-file reuse and integrity
  mismatches fail closed.
- Stop when there is a burning smell, spark, liquid, melted connector, swollen
  battery, or visible damage.
- GPU tuning requires current control values, a baseline, fixed workload,
  recovery path, and stop conditions.

Read [Privacy and safety boundaries](docs/en/privacy-and-safety.md) for details.

## Current release status

- The current source version is `2.9.5`, with the `2.9.5-test.1` public test
  tag; no stable release exists yet.
- Local validation (2026-12-22): the fixed local release baseline completed a
  four-package prebuild and offline acceptance covering actual ZIP members and
  SHA-256 values, isolated installer regression, Portable non-hardware self-test,
  Skill validation, payload checks and user flows, and desktop/mobile site checks.
  These results do not replace remote CI, official publication, or real-environment acceptance.
- SkillDock: [`v0.1.0-rc.8`](https://github.com/Feng23-feng/pc-hardware-workbench/releases/tag/v0.1.0-rc.8),
  a public Pre-release. Its user bundle contains PCHW `2.9.4-test.1`.
- SkillDock rc.8 and the embedded PCHW `2.9.4-test.1` user bundle passed
  automated, release-package, desktop/mobile UI, and visible Edge refresh
  acceptance. Independent PCHW `2.9.5-test.1` plus Runtime-only rc.8 remains a
  contract-compatible but distinct cross-package combination pending human signoff.
- Installing the rc.8 user bundle backs up and replaces an existing Skill with
  its embedded `2.9.4-test.1`; to keep independent `2.9.5-test.1`, use a separate
  Skill installation plus Runtime-only instead.
- The two channels use independent release lines, and incompatible panel versions
  fail closed.
- `BroadDistributionApproved: false`.
- `SKIP`: Live LHM Web/WMI reads when no authorized running LibreHardwareMonitor
  environment is available.
- `PENDING`: remote Windows CI, the official GitHub asset build from the final
  release commit and online Pages verification, SkillDock source-agent visual
  writeback, independent human signoff, real long-running Agent behavior, clean
  Windows install/upgrade/repair/uninstall, multi-platform, and live experience
  acceptance of the final published bytes.
- The historical model-assisted local acceptance of the healthy rc.7 bundle
  remains historical evidence. That bundle contains a subset based on
  `2.9.3-test.1`; it is not `2.9.5-test.1`, real Agent-writeback, or final-byte
  acceptance.

Local automation and historical evidence do not rewrite these items to `PASS`,
and they do not establish a stable release.

## Advanced options

The following paths preserve existing capabilities but are not the first choice
for most users.

<details>
<summary><strong>DSH, manual install, Runtime-only, support matrix, and historical builds</strong></summary>

### DeepSeek Harness

[Download the DSH adapter](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-workbench-deepseek-harness-v2.9.5-test.1.zip)

The package contains PCHW 2.9.5 Skill and DSH adapter files. DSH supports
configuration, troubleshooting, collection, and CSV analysis, but not the
SkillDock panel.

### Manual install

[Download the manual package](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-workbench-v2.9.5-test.1-manual.zip)

Use this when you need to inspect the package contents or install without the
bundled installer. Do not leave multiple PCHW versions containing `SKILL.md` in
one host scan directory.

### SkillDock Runtime-only

[Download SkillDock Runtime-only](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v0.1.0-rc.8/SkillDock-Runtime-0.1.0-rc.8-win-x64.zip)

Use this only when a compatible PCHW Skill is already installed and only the
SkillDock application and Node.js are missing. rc.8 preserves exact PCHW `2.8.0`
as a legacy bridge. Later versions must declare a compatible
`surface_contracts["pchw-source-hosted"]`, satisfy the minimum version and
required capabilities, and use the expected UI/event schemas; mismatches fail
closed. This is the advanced path for keeping PCHW `2.9.5-test.1` and adding only
the panel runtime, but that cross-package combination is still PENDING.

### Support matrix

| Host | PCHW chat, collection, CSV | SkillDock panel |
| --- | --- | --- |
| Current Codex user conversation | Supported | Supported |
| DeepSeek Harness | Supported | Not provided |
| Other Agent hosts | Use according to host file access | Not promised |

`v0.1.0-rc.5 + PCHW 2.9.0` and `v0.1.0-rc.4 + PCHW 2.8.0` remain historical
panel test builds only. See [Installation and upgrade](docs/en/installation.md)
for setup, upgrade, and troubleshooting.

</details>

## Technical capabilities

<details>
<summary><strong>Deterministic evidence, memory-clock bases, hardware cases, RAG, and the local evidence CLI</strong></summary>

- `pcwb.ps1` exposes read-only inventory, telemetry, PresentMon, evidence-package,
  claim-verification, and Doctor routes through a fixed JSON envelope, structured
  status/exit codes, and SHA-256-linked inputs and artifacts.
- Raw HWiNFO memory-clock values remain the default. The explicit deep view
  derives an Afterburner-equivalent value only when GPU, raw tool, display tool,
  and versions match a controlled profile; provisional profiles fail closed.
- Telemetry analysis preserves sampled span, missing values, source, time
  window, and selected-row categorical counts. Plain text analysis returns a
  summary by default and creates chart artifacts only when requested.
- Claim verification distinguishes measured current values, user confirmation,
  historical records, estimates, conflicts, and unverifiable values.
- Multi-turn, multi-evidence, or parameter-change work can keep a private local
  case and resume a new conversation from a compact packet without treating old
  values as current measurements.
- A local RAG evidence cache, host-supported web lookup, an already-running local
  LibreHardwareMonitor instance, screenshots, and cross-session hardware cases are
  optional inputs.

- All five renderer families, D3 run/config comparison, D4 GPU V/F comparison,
  D5-01 single-goal result, D5-02 performance/cost, and D5-03 adjacent benefit,
  support `SummaryOnly`. Only D3, D4, and D5-03 also support `Overview`, `Detail`,
  and explicit `-View Full`; D5-01 and D5-02 have no such layered interface.
  `SummaryOnly` returns a structured result without generating SVG; it does not
  promise that every summary is small or always saves resources.
- Controlled-process helpers and the job supervisor own timeout, output-drain,
  exit-code, and temporary-directory cleanup boundaries. Portable uses its
  matching PowerShell lifecycle implementation without depending on SkillDock.
</details>

## Feedback and documentation

- [Report a problem or share feedback](https://github.com/Feng23-feng/pc-hardware-workbench/issues/new/choose)
- [Installation and upgrade](docs/en/installation.md)
- [Privacy and safety](docs/en/privacy-and-safety.md)
- [Chinese usage guide](docs/usage.md)
- [Chinese troubleshooting](docs/troubleshooting.md)
- [Chinese architecture](docs/architecture.md)
- [SkillDock Chinese guide](https://github.com/Feng23-feng/pc-hardware-workbench/blob/main/docs/skilldock/README.md)
- [SkillDock English README](https://github.com/Feng23-feng/pc-hardware-workbench/blob/main/docs/skilldock/README.en.md)
- [Changelog](CHANGELOG.md)
- [GitHub Releases](https://github.com/Feng23-feng/pc-hardware-workbench/releases)
- [Project site](https://feng23-feng.github.io/pc-hardware-workbench/skill-evolution/) ·
  [Scenario Walkthrough](https://feng23-feng.github.io/pc-hardware-workbench/skill-evolution/interactive/) ·
  [File orrery](https://feng23-feng.github.io/pc-hardware-workbench/skill-evolution/orrery/)

Before posting, remove usernames, serial numbers, absolute paths, API keys, and
other personal data. For hardware logs, prefer a redacted CSV with the device,
time range, and sample interval still visible.

## Version and license

Use [GitHub Releases](https://github.com/Feng23-feng/pc-hardware-workbench/releases)
and [CHANGELOG.md](CHANGELOG.md) as the source of version status. The `main`
branch may be ahead of the latest public release.

Source code is available under the [MIT License](LICENSE).
Copyright (c) 2026 Feng23-feng.

Third-party software, installers, images, and vendor materials remain subject to
their own licenses and may not be redistributed without separate permission.
