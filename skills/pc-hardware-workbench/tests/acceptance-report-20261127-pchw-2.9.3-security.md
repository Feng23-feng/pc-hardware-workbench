# PC Hardware Workbench 2.9.3 Security and Release Acceptance

Date: 2026-11-27  
Host: Windows 11 Home 10.0.26200, x64  
PowerShell: 7.6.9  
Node.js: 24.22.3  
Base commit: `30de911fa3b85ef84fe1d1c48a23dbc702986f75` plus reviewed working-tree changes  
Release status: **not ready for a stable-release claim**

## Scope

This review covers the confirmed telemetry evidence, path containment, artifact
integrity, missing-value formatting, analyzed-window statistics, permission
boundaries, analysis error mapping, display-evidence enforcement, SVG safety,
and GPU tuning evidence provenance.

It does not replace real-device behavioral acceptance or a clean Windows
installation/upgrade test.

## Confirmed Regressions and Results

| Item | Pre-fix evidence | Current result | Post-fix regression evidence |
| --- | --- | --- | --- |
| Attachment Junction/reparse escape | External review confirmed lexical containment accepted an attachment path through a Junction. Local regression then failed with “Missing expected exception”. | **PASS** | `run-telemetry-broker-tests.mjs` rejects a Junction target outside the attachment root. |
| Artifact tampering and task ownership | External review confirmed `getArtifact()` did not rehash and task ownership was not checked at use time. | **PASS** | Broker tests reject cross-Task lookup, Task-mismatched panel binding, modified SVG bytes, and unsafe externally loaded SVG. The SkillDock route test also rejects a tampered artifact. |
| Missing duration/interval shown as zero | External review confirmed `Number(null) === 0`. | **PASS** | Telemetry block tests preserve missing values as `未提供`/empty cells while retaining a real analyzer-produced zero as zero. |
| Categorical statistics crossing the analysis window | External review confirmed PerfCap counts used all raw CSV rows. | **PASS** | Analyzer emits `AnalyzedRowStart`/`AnalyzedRowEnd`; broker tests count only the selected rows. |
| Attachment content read before authorization | External review identified `findCached()`/`validateAttachment()` reading the full CSV before a grant. | **PASS** | Runtime test confirms an uncached analysis requests permission with zero attachment-content reads. Pre-permission lookup uses real-path metadata and declared SHA-256 only. |
| Analysis failure mislabeled as missing sensors | External review confirmed timeout, runner, and hash failures shared the sensor-column explanation. | **PASS** | Runtime tests verify distinct timeout, runner-start, hash-mismatch, and no-series titles/recovery actions. |
| Display evidence enforcement overwriting context | External review confirmed whole-packet keyword matching and recommendation replacement. | **PASS** | Runtime tests keep historical/negated symptoms and physical-danger hard stops unchanged; current display issues preserve safety recommendations and add only missing required evidence. |
| Unsafe SVG loading | External review requested stronger artifact loading boundaries. | **PASS** | SVG validation rejects active elements, external URLs/imports, doctype/entity stylesheets, and data/javascript/vbscript schemes; artifact lookup rechecks the hash and safety. |
| GPU declaration/measurement ambiguity | External review requested clearer evidence association. | **PASS** | GPU helper output marks identity as `user-declared-unverified`, baseline/recovery as `user-confirmed-not-measured`, and fingerprints as declaration-derived. |

## Full Windows Test Matrix

| Suite | Status | Result |
| --- | --- | --- |
| Contract | PASS | All contract checks passed. |
| Encoding | PASS | 50 PowerShell files passed. |
| PowerShell 7 parse | PASS | 50 files passed. |
| Device identity | PASS | Passed. |
| Inventory context | PASS | Passed. |
| Collector static/path | PASS | Passed. |
| Collector live smoke, Redacted | PASS | Local read-only collection passed. |
| Telemetry audit | PASS | Passed. |
| VRAM knowledge | PASS | Passed. |
| Telemetry analyzer | PASS | Analyzer 1.2.6 passed. |
| Telemetry chart | PASS | Passed. |
| Telemetry pack | PASS | Passed. |
| Memory basis | PASS | Passed. |
| Tuning conclusion | PASS | Passed. |
| Evidence pipeline | PASS | Passed. |
| Telemetry normalization | PASS | Passed. |
| Hardware case and HTML report | PASS | Passed. |
| RAG evidence | PASS | Passed. |
| GPU automatic overclock | PASS | Passed, helper 2.0.4. |
| LHM adapter regression | PASS | Passed. |
| Live LHM Web/WMI read | SKIP | No already-running LHM process was available. |
| Doctor | PASS | Passed. |
| PCWB CLI | PASS | Passed. |
| Interaction contract | PASS | Passed. |
| Workbench surface contract | PASS | Passed. |
| Workbench runtime contract | PASS | Passed. |
| Telemetry broker chart-pack regression | PASS | Passed. |
| Claim verification | PASS | Passed. |
| PresentMon analysis | PASS | Passed. |
| Skill validator | PASS | `Skill is valid!` |
| SkillDock frozen suite | PASS | `pnpm verify:frozen` passed. |
| Real Edge source-result auto-refresh | PASS | Current package plus reviewed Skill/public files passed. |

## SKIP

- Live LHM Web/WMI read: requires LHM already running and an explicitly
  available live process. No process was present.

## PENDING Manual Acceptance

- Real Codex Thread end-to-end launch, permission, recovery, panel result, and
  source-conversation sync with explicit Thread-creation authorization.
- Human review of running, upload failure, deny/re-approve, attachment change,
  Task recovery, result sync, dangerous physical symptom handling, and cleanup
  confirmation on the installed product.
- Clean Windows user-account install, upgrade, repair, and uninstall.
- Final release-package rebuild and verification after the working-tree changes
  are committed.

## Warnings

- `SKILL.md` is 11,041 bytes, below the 11,264-byte hard maximum but 289 bytes
  above the 10,752-byte daily target. This is a maintenance warning, not a test
  failure.

## Verdict

All confirmed source-level security defects have post-fix automated regression
coverage and the full automated Windows Skill suite passes. No post-fix FAIL is
open in this report.

This report does **not** establish that 2.9.3 is a stable release. The PENDING
manual and real-Thread checks above must be completed before a stable-release
claim.
