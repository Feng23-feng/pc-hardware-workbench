# PCHW Project Handoff

Last updated: 2026-11-30

Current stage: the V6 website baseline remains deployed and live-verified on
commit `ad22c29`; the PCHW `2.9.3-test.3` beta candidate is frozen locally for
release review and has not been pushed, tagged, published, or deployed. The
public PCHW release remains `2.9.3-test.2`.

**Maintenance rule:** update this file whenever an important implementation,
review, release, or deployment stage completes. Keep it concise: update status,
verification, and next action; put detailed evidence in linked artifacts instead
of copying logs or the full conversation.

## Current objective

Keep the deployed V6 website as the current public baseline while awaiting
explicit approval to publish the frozen PCHW `2.9.3-test.3` beta candidate. Any
later release or behavior change requires a new commit, exact-commit CI/Pages
verification, and live re-validation.

The PCHW Skill and website are the mainline. Personal hardware tuning remains a
secondary workstream and does not block software development.

## Current state

| Area | State |
|---|---|
| Repository | `<repository-root>` |
| Branch / HEAD | `codex/token-efficiency-c` / frozen local beta candidate |
| Upstream | `origin/main` / deployed baseline `ad22c29` |
| PCHW release | public `2.9.3-test.2`; local frozen `2.9.3-test.3` candidate |
| SkillDock release | `0.1.0-rc.7` |
| Cross-package sign-off | Pending |
| Formal website baseline | Deployed and live-verified on GitHub Pages |
| Local quality line | Frozen locally; not pushed, tagged, or deployed |
| Commit / deployment | `ad22c29`; CI and Pages both successful for the baseline |

The worktree contains pre-existing untracked design and review directories.
Preserve them. Do not clean, reset, overwrite, or commit unrelated content.

## Current quality remediation

The implementation basis was the user-supplied PCHW quality-improvement plan.
The local document path is intentionally omitted. The approved approach is
audit first and then the smallest supported correction, without an architecture
refactor or a safety-boundary downgrade.

- Response-shape rules no longer impose fixed paragraph, recommendation, or
  question counts. Concept answers may end without an action; Gantt charts are
  conditional on timing changing the decision.
- Tuning intake accepts user-provided gate facts or a requested complete
  checklist while retaining the five-item gate, one-variable experiment,
  recovery path, and safety-stop precedence.
- HWiNFO download-card labels, mirror order, and advertisement names are treated
  as dated troubleshooting references that apply only after checking the
  current official page.
- CSV analysis starts with the analyzer summary. Charts are added only for a
  trend, comparison, correlation, or explicit request.
- Effective clock, PerfCap, TGP, TDP, SPL, and P95 now state their platform,
  sampling, and interpretation boundaries.
- Registered vendor domains establish publisher identity and a maximum tier,
  not automatic A-level support for every page. Registered sources default to
  tier B; `-SourceTier A` is explicit and limited to directly applicable
  official technical or support material. Tier choice remains the Agent's
  semantic judgement; registry membership, URL checks, and local hashes do not
  verify current remote page content or claim truth.
- PresentMon preserves the existing selected primary basis while separately
  reporting `frameTimeBases.present` and `frameTimeBases.displayChange` when
  both columns exist. Process IDs, `SwapChainAddress` values, and presentation
  streams are recorded with ambiguity warnings for same-name/multiple-PID and
  same-PID/multiple-swap-chain captures.
- Display latency now records valid, missing, invalid, and included Dropped
  sample counts. The selected frame-time basis is filtered before latency
  statistics, and Dropped remains a separate marker rather than a hidden
  exclusion rule. Average FPS is documented as
  `1000 / mean(selected frame-time column)`.
- Ten quality-improvement behavior prompts were added to the manual acceptance
  template. They are not yet independently executed.

The current local Orrery snapshot is `2.9.3`, dated `2026-11-30`, with 157 files,
aggregate digest
`AACDDD827A43E19AA9DB57B443F0B1A2722FA3C6E67493AE4A603E8E7009BEA7`,
180,511 bytes, and page SHA-256
`CC176DF45E485CD672F8F6AC000AE3873DC02B470F3BF73A8744DFFC6F2D03F7`.
This is a local generated candidate, not the live page.

## Website candidate

- Latest staging page:
  `Open Design/pchw-github-pages/final-site/index.html`
- Current page SHA-256:
  `9F236E0CE03054886F2223124417582AB26BB0A9D770AFED52CE0A23D473E882`
- Synchronized formal page:
  `docs/skill-evolution/index.html`
- Current formal page SHA-256:
  `1E7B80896C28B7791D333BC20A6BB34F1C13428C27659D98CB945A9A3F32A61A`
- Current formal interactive page SHA-256:
  `81154730D177A4EA10666D0945D26855058665D5A17E60B866D5CD5F68E022A9`
- Live page:
  `https://feng23-feng.github.io/pc-hardware-workbench/skill-evolution/`
- Accepted design baseline package:
  `Open Design/pchw-github-pages/exports/PCHW-UI-review-V4.zip`
- Reviewed predecessor:
  `Open Design/pchw-github-pages/exports/PCHW-UI-review-V5.zip`
- V5 ZIP SHA-256:
  `B8B7D19FDA7EDE704FD28DDA285BC67E72674EEBCD9296ADDC37DD564F1D8C9B`
- Current external-review package:
  `Open Design/pchw-github-pages/exports/PCHW-UI-review-V6.zip`
- V6 ZIP SHA-256:
  `093D8E06B2AB04432B096C93E9B885E625AD6B8B6B58ED8AB8C7F17BC618499C`
- Staged orbiter renderer source:
  `Open Design/pchw-github-pages/orrery-build-candidate/tools/templates/orrery-renderer.html`

V4 is the accepted design baseline. V5 is the reviewed predecessor. V6 was
accepted as the website visual baseline, but its ZIP predates the final
version-evolution illustration and four-card CTA alignment fix. Do not claim
that an existing ZIP matches the current source bytes.

Local candidate, reviewed package, formal source, commit, deployment, and live
verification are separate states.

## Latest decisions

- Keep Graphite Copper Dark and the V3 page structure as the design baseline.
- Do not reopen the overall layout or replace the design system.
- The version-evolution illustration uses a left-to-right four-stage 2.5D
  progression, with the largest and brightest form at the upper-right endpoint.
  A single shallow trajectory and restrained orbital arc establish sequence
  without labels or chart axes.
- Stage forms use low-opacity copper top and side faces with visible thickness.
  Brightness rises from the first stage to the final state; no engineering
  decoration, concentric rings, or redundant stage markers are used.
- Use deliberate whitespace. Text must not sit flush against container edges,
  and navigation or major modules must not touch adjacent sections.
- Current spacing: archive uses 48 px desktop / 24 px mobile insets;
  navigation-to-workbench gap is 28 px desktop / 22 px narrow screen.
- The exploration area is titled “探索 PCHW” and uses four distinct diagrams
  without nested illustration frames.
- Interaction links use light copper; the file-orbiter keeps multicolor
  classification nodes and deep-space rendering.
- Interactive and orbiter subpage navigation, controls, focus states, and
  peripheral brand accents now use Graphite Copper Dark.
- Keep data, classification, and safety colors independent from brand copper.
- Preserve local preview, formal sync, commit, deployment, and live verification
  as distinct release states.

## Verification

- Latest targeted layout checks: 320, 390, 768, 960, 1440, and 1920 px.
- Final version-evolution SVG has no text labels, chart axes, bottom ellipse, or
  duplicate stage-node markers. Its 390 px layout has no horizontal overflow,
  keeps the CTA at the card bottom, and reports no console or resource errors.
- The four exploration cards use one coordinated grid: desktop 4 columns,
  tablet 2 columns and mobile 1 column. Title, description and CTA baselines
  align within each row; the former 10 px version-card CTA offset is removed.
- No observed horizontal overflow.
- Open Design preflight: 0 errors. Ten existing warnings come from geometry
  checks inside collapsed details; opening those details at 960, 390 and
  320 px produced no measured overlap.
- All five interactive modes switch with one visible panel at 1440 and 390 px;
  keyboard focus uses copper outlines and no controls overflow.
- File-orbiter group selection, file selection, zoom, auto-view, back navigation,
  and reduced-motion mode were exercised without console or request errors.
- The previously deployed file orrery reports 157 files and aggregate
  `F59B5ECAFB54517961D9798BD2CDBC5E9028E67A4B6FE4CBD37A026E3C6E184A`;
  `FROZEN.json` matches the 180,457-byte generated page hash
  `4A29D63528096D69023C43599E8E143BBEE290E87CE6CD5582ABCA34AC982F8D`.
- Representative visible text contrast checks passed at 4.5:1 or better.
- Repository-required Orrery, evolution-site, version-consistency, and diff
  checks pass on the synchronized formal site.
- Orrery checks pass under both `zh-CN` and `en-US`.
- Formal page links, hover states, keyboard focus, reduced-motion mode, and the
  interactive and file-planet subpages load without console or request errors.
- The hero now uses the approved redacted example:
  `已定位到掉帧场景 / 证据可继续判断 / 固定场景补录对照数据`.
  Desktop and mobile use separate 1440×900 and 390×844 assets, and the caption
  reads `实际界面 · 脱敏示例`.
- Full site runtime regression passes for desktop, compact desktop, tablet,
  mobile, and compact mobile viewports.
- Windows CI passed on exact commit `ad22c2943ce06792b4d0b16205723ee56a9e1313`.
- GitHub Pages passed on the same commit.
- Live HTML exposes the new four-stage illustration and no old version-stack
  artwork. Four cards align at 1440, 960, 390, and 320 px without horizontal
  overflow.
- Interactive archive introduction, selected status and merge state all identify
  the current `2.9.3-test.2` public test release; the `2.7.4` entry remains only
  as historical data.
- Live home, interactive and file-planet pages return HTTP 200. Live
  `FROZEN.json` reports 157 files, 180,457 bytes, page hash `4A29D635…F8D`, and
  aggregate digest `F59B5ECA…6E184A`.
- Current local Skill baseline tests: PASS across contract, encoding,
  PowerShell 7 parsing, telemetry, chart packs, hardware cases, RAG, GPU
  candidates, Doctor, PCWB CLI, Workbench Runtime, interaction, and PresentMon.
- Second-round PresentMon regression covers simultaneous present/display-change
  columns, differing valid samples per basis, same-name/multiple-PID scope,
  same-PID/multiple-`SwapChainAddress` ambiguity, and display-latency
  missing/invalid/Dropped filtering.
- Live collector smoke and Live LHM Web/WMI remain `SKIP` because the required
  live collector authorization is absent. They are not failures or PASS.
- The source and installed Skill both return `Skill is valid!`.
- The installed copy was refreshed to 157 matching Skill files, excluding the
  installer-generated `INSTALL-INFO.json`. Rollback backup:
  `%USERPROFILE%\.codex\skill-backups\pc-hardware-workbench\pc-hardware-workbench-20261130-151605`.
- Portable `-SelfTest` passes without live collection;
  `check-portable-sync.ps1` reports 25 shared scripts synchronized.
- Orrery build check, evolution-site check, version consistency, `git diff
  --check`, and both `zh-CN` / `en-US` reproducibility checks pass locally.

## Next actions

1. Push the local quality-remediation commit only after a separate publication
   decision; do not include unrelated untracked design, review, or historical
   directories.
2. After pushing, verify Windows CI and Pages on the exact new commit before
   calling the website update deployed.
3. Execute the ten quality-improvement prompts against independent Codex and
   DSH Agent threads and record `PASS / FAIL / SKIP / PENDING` before broad
   release approval.
4. Rebuild or retag a public release only after a separate explicit release
   decision. Do not alter the published `2.9.3-test.2` or
   `0.1.0-rc.7` assets in place.
5. Keep `ad22c29` as the current deployed website baseline until a later exact
   commit passes CI, Pages, and live verification.

## Hard boundaries

- Never automatically modify BIOS/UEFI, firmware, drivers, clocks, voltages,
  power limits, fans, memory timings, or operating-system settings.
- Do not describe a Pre-release as stable.
- Do not treat a local preview or a successful Pages job as full acceptance.
- Do not clean, reset, overwrite, or commit unrelated untracked work.

## Detailed references

- Dated detailed snapshot:
  `HANDOFF-DETAILS-2026-11-28.md`
- V4 review instructions:
  `Open Design/pchw-github-pages/exports/PCHW-UI-review-V4/README.txt`
- Full V4 design proposal:
  `Open Design/pchw-github-pages/proposal.md`
- Repository UI and verification rules:
  `AGENTS.md`
