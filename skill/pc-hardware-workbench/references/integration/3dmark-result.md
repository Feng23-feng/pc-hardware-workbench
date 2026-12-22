# Local 3DMark results

## Find saved runs

Use one explicitly authorized, trusted, stable results folder. Full device
access alone does not grant search scope. If the user already gave a file,
go straight to -Path. Never crawl drives, infer a profile folder, follow links,
launch 3DMark, or start a watcher. Defer discovery during a sensitive run.
Follow the execution and privacy rules below in both modes.

Examples in PowerShell with $dir set to the approved local folder:

~~~powershell
.\scripts\read-3dmark-result.ps1 -Directory $dir -ModifiedDay 2026-12-06
.\scripts\read-3dmark-result.ps1 -Directory $dir -SelectId $ids
.\scripts\read-3dmark-result.ps1 -Directory $dir -ModifiedDay 2026-12-06 -InspectDay -Project steel-nomad
~~~

1. Preview lists metadata only, newest file modification first, ID ascending
   for ties. Optional -ModifiedDay uses yyyy-MM-dd in the Windows local zone.
   -Start is a 1-based preview offset, default 1. Use nextStart only if
   needed. Pages are live views, not a frozen snapshot.
2. Read contents only within the user's scope. Set $ids to one returned ID or
   a quoted comma-separated string of up to 12 (duplicates collapse). Unknown
   or stale IDs reject the whole request before opening archives. For explicit
   permission to inspect a whole modification day, -InspectDay can skip
   preview. It requires -ModifiedDay and rejects more than 12 eligible files.
   Never auto-page through history to evade this bound.
3. Optional -Project takes one exact projectKey from the table below. This
   filters output **after** opening selected files, so authorization must
   cover those reads. Unknown projects remain visible. A known mismatch
   returns only metadata and other-project. No filename-based guesses.
4. For "last two yesterday", resolve the intended calendar day and time zone.
   Check embedded start values against that day and sort matching runs by
   startUtc, not save order. Copied files and midnight crossings can fall
   outside the modification day. Say "among the checked files" when coverage
   is partial. Preserve ties, report failed attempts separately and avoid
   counting copies (same sha256) or repeated run aliases as independent runs.
   Use completed, comparable records and valid fields only. Keep Custom,
   standard, Extreme and stress protocols distinct. No automatic log joins.

### Directory output

3dmark-directory-v1.0 is one compact JSON line. Each item carries an opaque
metadata ID, modifiedUtc, bytes and state. The ID uses path, size and timestamps
for reselection only. It cannot prove content equality. Keep IDs and hashes
internal. A read item adds the source hash, run alias, parser status, test,
times, normalized startUtc (null if unavailable), run, component scores,
stress and limitations from the single-file core. Use the explicit file for
settings and subtests. A read state alone says nothing about score validity.

eligibleInScope counts eligible files after the optional day filter. outsideDay
and skipped count eligible files outside it and excluded result candidates,
respectively. unreturned counts eligible files outside this response, attempted
counts content attempts, unread counts rejected/unavailable items. Check all
counts and run states before drawing conclusions. A zero count on a filtered
day does not establish that no benchmark ran.

Use an absolute fixed-drive subfolder, without wildcards, dot segments, network
paths or reparse points. Top level only, exact .3dmark-result suffix ignoring
case. Over 4,096 directory entries rejects the inventory. Up to 12 items per
call, serial in one process with the per-file bounds below. SelectId and
InspectDay are alternatives. Never mix -Path and directory arguments.
Exit 0 includes partial results. Handled request rejections exit 2, read
failures that stop the inventory exit 1, both with empty stdout. Use a bounded
host timeout. Metadata checks cannot exclude concurrent replacement with the
same metadata. Avoid active, shared-writer and cloud-managed folders.

## Compare selected scores or check a target

Use only for a requested calculation on authorized saved results. Reuse adequate
evidence. For a score lookup use the existing reader. Name the metric explicitly
(overall, graphics or cpu). Do not substitute another score or a subtest.

~~~powershell
.\scripts\read-3dmark-result.ps1 -Path $run -Analysis Goal -ScoreKey graphics -MinimumScore 17000
.\scripts\read-3dmark-result.ps1 -Path $base -AfterPath $candidate -Analysis Compare -ScoreKey overall -SameConditions -Upscaling native
.\scripts\read-3dmark-result.ps1 -Directory $dir -SelectId "$baseId,$candidateId" -Analysis Goal -ScoreKey overall -RetainPercent 99 -SameConditions -Upscaling native
~~~

Examples assume known targets and conditions. Choose either explicit paths or
one authorized directory with current IDs in the requested order (optional
-ModifiedDay, no -Project, -InspectDay or -Start). Use one record for a floor,
two distinct runs for a comparison or retention. The first is the baseline,
even if newer. Never substitute directory order, date, maximum or missing IDs.
Confirm content access before selecting. A stale selection requires a fresh
preview. Defer work during sensitive measurements unless requested.

For a pair, supply -SameConditions only with evidence or a user declaration
covering device, workload, resolution, quality, scaling, frame generation,
window and metric definition except the adjustment under study. Set -Upscaling
to the known shared mode (native, quality, balanced or performance). Reuse prior
context. If uncertain, show the individual readings and identify the gap.
The flags describe declarations. Matching exported settings alone cannot
verify external conditions. The bridge checks project, versions, preset, run
type and serialized projected settings conservatively, including field order.

Use nonnegative decimal strings (up to nine digits on each side, no exponent
or leading zero padding). A floor is inclusive. Retention 0..100 uses a positive
base and tests relative change >= requested percent minus 100. The result is
the relative change, not the retained percentage. D3 Compare reports candidate
minus base and leaves a zero-base rate unavailable. D5-01 evaluates Goal.
A single floor uses the current record for context, no prior value or delta.
Both paths use in-memory prepared inputs. No SVG, input table or subprocess
is needed. PreparedSummaryBytes is internal to these scripts.

In 3dmark-analysis-v1.0 inspect state first. Exit 0 with blocked and null summary
means reasons prevent a verdict, including incomplete, conflicting, unsupported,
Custom or stress runs, unavailable scores or unconfirmed conditions. Never
promote reportedValue to a valid score. With evaluated, read summary alongside
the ordered sources, evidence limitations and declared conditions. Keep
observations distinct from stability, online validity and causal claims.
Exit 2 rejects invalid requests or direct inputs. Exit 1 stops on processing
failure or an unreadable selected record. No partial comparison or automatic retry.

## Single file

Use read-3dmark-result.ps1 -Path only when the user explicitly identifies one local
.3dmark-result file and wants a structured account of that existing record.
The plain -Path mode is read-only and does not discover files, accept directories or
globs, batch other records, start an application through a file association,
write files, use the network, request elevation, or change execution policy.

The output is evidence for the Agent. It is not a fixed user-facing report, a
tuning verdict, official online certification, or proof of long-term stability.

## Single-file command and output

Requires Windows PowerShell 5.1 or PowerShell 7 and only framework/.NET
standard compression, XML, cryptography and text APIs. Follow the existing
main-route execution-policy rules. The business example does not add an
execution-policy override; if policy blocks the call, report it and do not
change policy, elevate or bypass.

~~~powershell
powershell.exe -NoProfile -File <skill>\scripts\read-3dmark-result.ps1 -Path <explicit-local-result>
~~~

Success writes exactly one compact ASCII-safe UTF-8 JSON object and one
terminal newline to stdout; stderr is empty. The file extension is only a
discovery hint and is not trusted. The actual content must be a supported ZIP
result container.

Structured non-valid outcomes still use exit 0 when the container and core XML
were safely parsed. This includes canceled/failed records, cross-member
conflicts and unsupported project/version metadata. Exit 1 means the source
could not be read consistently, was locked/changed/unavailable, or processing
stopped safely without output. Exit 2 means parameter, path, archive, XML or
resource-bound rejection. On either nonzero exit stdout is empty and stderr is
one fixed sentence with no path, identifier, XML, exception text or raw
diagnostic.

The script emits no persistent output or extraction directory. It does not
forward the five optional diagnostic switches offered by unrelated tools.

## Schema 3dmark-run-summary-v1.0

Property order is stable. The schema remains 3dmark-run-summary-v1.0; R2
reliability fixes bump the reader version to 1.1.0.

### schemaVersion and parser

schemaVersion is the literal 3dmark-run-summary-v1.0.

parser contains:

- name: pchw-3dmark-result-reader; version: 1.1.0.
- status: supported, limited or conflict. Limited means the known fields that
  were emitted remain bounded, but an unsupported identity, unexpected score
  field or missing auxiliary precision prevents a full claim. Conflict means
  independently read members or project-scoped evidence disagree.
- capability: core-result-v1 for a known project/version table; metadata-only
  for an unknown project/version.
- structureVersion: 3dmark-result-core-v1.
- hardwareRequested: always false in v1.

An unknown project, internal test name or test version returns exit 0 with
parser.status limited, capability metadata-only, run.status unsupported, an
empty scores array and no inferred project, score, preset or unit. A safe
filename never changes that decision.

### source

source contains type local-3dmark-result, the actual bytes read and SHA-256 of
exactly those bytes. The in-memory buffer that is hashed is also the ZIP input,
so the binding cannot mix two file versions. membersRead is always
Result.xml and Arielle.xml for core reading.

runAlias is run- followed by 16 lowercase hex characters: the truncated SHA-256
of the domain prefix pchw-3dmark-run-alias-v1: plus the canonical lowercase
hyphenated GUID parsed from the embedded run identity. Equivalent accepted GUID
forms therefore normalize to the same identity and alias. It is generated only
when cross-member identity is confirmed. Every actual benchmarkRunId child of
every Result result and every Arielle identity occurrence is inspected before
any filtering; a second sibling identity cannot hide behind the first.

- runIdentityCrossMemberConsistent=true only when Arielle and Result each have
  at least one occurrence, every occurrence is a well-formed GUID, repeated
  occurrences agree, and every normalized value across both members is equal.
  Repeating the same valid value is allowed and an alias may be emitted.
- false means affirmative identity inconsistency: any present malformed value,
  different values, or a different valid value between members. This is
  run-identity-format-invalid and/or run-identity-conflict; run status becomes
  conflict and runAlias is null.
- null means evidence is insufficient: both members contain no identity
  (run-identity-unavailable), or exactly one side has a single distinct valid
  identity, possibly repeated (run-identity-incomplete). No alias is emitted.
  Conflicting IDs within one member take precedence over a missing peer.

Raw run IDs never enter output. Installation, upgrade/licence and machine
identifiers are never copied into the reader's retained application-info map.

### test

test contains projectKey, projectName, internalName, version,
applicationVersion, mode, preset and runType. The table is deliberately finite:

| projectKey | Project | Internal name and version | mode |
|---|---|---|---|
| steel-nomad | Steel Nomad | SteelNomadDX 1.0 | standard |
| steel-nomad-light | Steel Nomad Light | SteelNomadDXLT 1.0 | standard |
| speed-way | Speed Way | SpeedWayP 1.1 | standard |
| time-spy | Time Spy | Time_SpyP 1.2 | standard |
| time-spy-extreme | Time Spy Extreme | Time_SpyX 1.2 | standard |
| time-spy-custom | Time Spy Custom | Time_SpyC 1.2 | custom |
| steel-nomad-stress-test | Steel Nomad Stress Test | SteelNomadDXST 1.0 | stress-test |

The match is exact and ordinal. No Port Royal or other label is recognized.
applicationVersion is emitted only for the observed numeric 3DMark 2.32 form;
an unrecognized value becomes null with application-version-rejected. runType
is only the observed EXPLICIT value; other text becomes null with
run-type-rejected.
preset is emitted only when workload settings explicitly provide one distinct
value; it is not inferred for Steel Nomad, Speed Way or an unsupported project.
mode is semantic, not inferred from the filename. For an unsupported project
or version, internalName, version and runType are controlled null values; raw
sentinel-like names never leave the reader.

### times

times.start and times.finish each have status valid, missing or invalid. A valid
object preserves the embedded ISO-8601 value, its original UTC offset in
minutes and fractional-digit count. Missing/invalid objects use null values
and no guessed timestamp. Filesystem modification time and the filename token
are never read for this object.

times.duration.wallClockSeconds is a canonical decimal string computed from the
two explicit-offset embedded times, bounded to .NET 100 ns tick precision.
scope is whole-run-envelope when available. workloadSpecificSeconds is always
null in v1: package wall time includes setup/finalization and is not a pure
workload or steady-state window. Invalid or reversed times produce a conflict.

### settings

Only comparison-relevant explicit settings are projected. Output names and
values are typed business values, not arbitrary safe-looking tokens:

- settings.benchmark: rendering_resolution, fullscreen, loop_count,
  is_looping_enabled, is_windowed, is_borderless, scaling_mode, enable_vsync,
  is_audio_enabled, run_all_performance_sections and test_id, subject to the
  type/enum rules below.
- settings.workloads: one object only for a project-controlled known set and
  workload identity, with that known set/workload token and typed settings.
  Unknown set or workload names are omitted and add
  unrecognized-workload-identity-omitted. They never appear as output text and
  never fill required workloads. Workload setting names are the same finite
  comparison whitelist plus swapchain_resolution, preset, edition,
  directx_feature_level, disable_async_compute, is_pso_cache_enabled,
  is_shader_cache_enabled, max_gpu_count and allow_fail.
- settings.resolutions: explicit resolution objects in document order, with
  scope benchmark/workload, kind rendering/swapchain, set, workload, width and
  height. Benchmark-level objects use null set/workload. Width or height zero
  is retained as the explicit sentinel it is, not presented as a normal panel
  size.

Types were selected by actual field semantics:

- rendering_resolution/swapchain_resolution require exactly two bounded
  nonnegative decimal integers and become width/height numbers;
- fullscreen, loop_count flags, window flags, synchronization/audio/cache/
  fail flags require literal true or false;
- loop_count permits -1 or an integer 1..1000; max_gpu_count permits integer
  1..16;
- preset permits only exact ordinal P, X or C; edition only advanced;
  directx_feature_level only 11_0; test_id only exact ordinal gt1, gt2, auto or
  demo_high; scaling_mode only centered. Case variants are rejected rather than
  echoed.

Unknown settings are ignored. A rejected value under a recognized name is
omitted, adds setting-value-rejected and limits the parser. Debug paths,
adapter/display names, LUIDs, arbitrary text and private sentinels cannot pass
as strings merely because the setting name is whitelisted.

### run

run.status is one of completed, failed, canceled, incomplete, unknown, conflict
or unsupported. reasonCodes is a stable unique list. Non-completed valid
records still use exit 0.

The decision combines run_errors, completion/status and primary_result
availability of actual workloads, and the relevant project mode:

- explicit CANCEL/CANCELED/CANCELLED run_errors take cancellation precedence;
- other nonempty run_errors produce failed; a recognized completed record with
  a nonzero workload status produces failed when no higher conflict/terminal
  reason applies;
- missing required verified workload records produce incomplete;
- a matching result_type and the project-controlled set/workload identity are
  both required. A known workload with the wrong result_type is an explicit
  workload-identity-result-type-conflict and cannot fill either field; an
  unknown workload/result_type never fills GT1, GT2, CPU or single graphics.
  Unknown set names are omitted and limited;
- a completed ordinary Steel/Speed run needs its exact single graphics
  identity; Time Spy P/X needs GT1, GT2 and CPU each exactly once; a duplicated
  required key is duplicate-required-workload and missing or duplicated keys
  do not satisfy one another;
- Custom requires Time Spy GT1-and-GT2-custom identities each exactly once;
  zero CPU records is legal not-run, one is evaluated, more or malformed CPU
  evidence is conflict/incomplete rather than silently ignored;
- Demo records and auxiliary primary results never count as required scores.
  Stress uses the separate protocol rules below.
- A numeric Result.xml label drawn from another supported project's known
  score table is project-score-field-conflict and makes the whole run conflict,
  even when all expected labels for the declared project also reconcile.
  Independently reconciled score fields keep their local valid state. A label
  outside the complete known table remains an omitted, limited
  unexpected-result-score-field. Fuzzy name matching is never used to classify
  or fill a workload.

Field failures stay local where evidence is independent. For example duplicated
GT1 plus missing GT2 makes Overall/Graphics/GT1 conflicted or missing while a
valid CPU score remains valid when its identity/result evidence is sound.
Similarly a CPU result_type conflict invalidates CPU and Overall but a valid
GT2 FPS and Graphics Score can remain independently useful. Identity conflicts
alone do not erase otherwise structurally valid scores, but make the whole run
status conflict and prevent treating it as a clean comparable record.

Top-level Arielle result status OK is not a completion certificate: the real
failed Time Spy shape has top status OK while run_errors is CANCEL. Conversely
fsm_state is not used. Contradictory known evidence becomes conflict rather
than choosing the favorable copy.

run.localConsistency.status is consistent, limited, conflict or
consistent-with-noncompleted-run. limited is used when bounded omissions
remain. Its reasonCodes explain conflicts/limits. run.officialValidity is always unverified.
No network or trusted signature validation exists.

### scores for standard and Custom

scores is an ordered array; each object has key, label, kind, status, value,
reportedValue and unit, plus optional reasonCodes. value and reportedValue are
canonical decimal strings or null. Canonical form removes redundant zeroes but
never rounds; raw XML values may use up to 18 fractional digits while Decimal
operations still use .NET Decimal precision. Scores use exact Decimal
comparison and a displayed-rounding tolerance derived from the decimals in the
Result.xml value. Reasonable Arielle precision versus a shorter Result display
is not a conflict.

For a valid row, reportedValue comes from the base Result.xml field and value
uses the more precise Arielle value when present. Graphic/CPU/overall fields
are independent:

- overall, graphics and (where applicable) cpu are kind component, unit score.
- A single-graphics project uses key graphics-subtest-1 and label Graphics Test.
- Time Spy P/X/C use graphics-test-1, graphics-test-2 and cpu-subtest.
- CPU subtest unit is copied from its explicit Arielle primary_result unit,
  exactly fps or ms. It is never inferred from its label. TSE therefore keeps
  ms while Time Spy P and the observed Custom CPU section keep fps.

Status values are:

- valid: the completed applicable field is available and reconciled. A zero
  in this state is a measured valid zero.
- not-computed: Custom overall is reported as zero but no valid Custom overall
  score is calculated; value is null and reportedValue keeps "0".
- not-run: the applicable component is absent; for Custom CPU this occurs when
  no CPU workload was executed. It is not a measured zero.
- missing: a required field/result is absent or a Custom optional subtest was
  not present.
- invalid: invalid number/unit, negative score or unexpected nonzero Custom
  overall value.
- canceled-run, failed-run, incomplete-run, unknown-run, invalid-run: the run
  is not complete/valid, so even reported zeros do not become valid scores.
- conflict: independent known fields disagree. Only that field loses value;
  unrelated fields remain independently valid while run status is conflict.

Observed core Result tags and component values follow the project table. The
reader never recomputes vendor formulas, never substitutes Graphics Score for
Overall Score, and never derives one component from another.

### stress

For a stress-test record scores is empty. stress is null for ordinary records.
For the observed Steel Nomad Stress Test shape, stress contains:

- unitOfAnalysis: one-stress-protocol. The recorded loops are one protocol's
  subresults, never twenty independent ordinary runs.
- protocolPassed is the usable local protocol conclusion, not merely a copied
  flag. true requires a clean completed protocol with consistent summary,
  required loop records/units/identities and legal flag 1. false requires the
  same clean evidence with flag 0. It is null for canceled, failed, incomplete,
  malformed, conflicting or otherwise unconfirmed evidence. A legacy Passed=1
  left beside CANCEL/FAILED never becomes true.
- recordedLoopResults is the count of recognized stress-loop records that
  actually contain a primary result. recordedLoopRateUnit is fps only when
  those records explicitly and consistently carry fps; otherwise it is null,
  never an arbitrary or private raw unit token.
- fields: stability (percent), bestScore and worstScore (score), loopsDone
  (count), passed (pass-flag). Each uses the same status/value/reportedValue/
  unit shape as scores. Arielle's precise Stability can have more digits than
  the Result.xml display; both are retained separately.

The required local stress summary fields must exist and reconcile. Status
precedence is explicit:

1. CANCEL run_errors -> run.status canceled; other run_errors -> failed.
   Reported summary values may remain in reportedValue but field values are
   not adoptable and protocolPassed is null.
2. A recognized loop with nonzero status -> failed, protocolPassed null, even
   if its primary_result remains present.
3. Missing or blank Passed/summary fields, a loop with missing status, missing
   loop records or missing contiguous loop identity -> incomplete,
   protocolPassed null. Legal missing Custom CPU is unrelated to this stress
   rule.
4. Illegal Passed (not integer 0/1), LoopsDone nonpositive/noninteger,
   LoopsDone versus actual count conflict, duplicate/gapped/malformed loop
   identity, missing/abnormal rate unit, invalid loop number, Best < Worst,
   nonzero Arielle stress-summary status, or Result/Arielle summary
   disagreement -> conflict or field invalid as applicable, protocolPassed
   null. Conflicts take precedence over missing evidence for the final run
   status. An integral LoopsDone larger than the record bound is retained as a
   reported claim and cannot overflow into an internal stop.
5. Only after all evidence is clean does Passed=1 produce true and Passed=0
   produce false with run.status completed.

A field's reportedValue remains traceable on conflict/failure. Status invalid
or conflict for Passed, LoopsDone, Best/Worst does not erase unrelated valid
summary fields, but protocolPassed is null whenever any required protocol fact
is unusable. The reader never calculates a vendor stability formula and never
introduces a numeric pass threshold. Passed does not establish daily stability,
and no loop is promoted to an independent ordinary benchmark run.

### limitations

Stable codes are included only as facts needed downstream:
official-online-validity-unverified, hardware-summary-not-included,
embedded-monitoring-not-included, whole-run-duration-not-pure-workload-time,
unexpected-result-score-field, unexpected-top-level-result,
run-identity-unavailable, run-identity-incomplete, run-identity-conflict,
run-identity-format-invalid, unrecognized-workload-identity-omitted,
setting-value-rejected, required-workload-result-missing,
duplicate-required-workload, workload-identity-result-type-conflict,
stress-loop-records-missing, stress-loop-status-missing,
stress-loop-identity-duplicate, stress-loop-unit-missing,
stress-loop-unit-invalid, stress-summary-status-invalid, pass-flag-invalid,
stress-loops-done-invalid, project-score-field-conflict and mode-specific
bounded omissions.

## Deliberate v1 exclusions

There is no -IncludeHardware option in this first candidate. SI.xml is a very
large inventory containing serial numbers, UUIDs, machine/user fields, device
keys and unrelated installed software. A separate future phase should evaluate
a much smaller, separately bounded hardware projection. The current reader
lists SI.xml among known member names in the central directory but never opens
it. The same is true of Monitoring.csv, RawMonitoringData.json,
product-info-level.log and hash.txt.

No monitoring/raw series parsing, recursive search, bulk history
comparison, multi-source association, online validity, official formula,
GPU voltage, power or FPS-per-watt analysis is included. These belong to later
authorized stages. Device choice is not inferred from the adapter count.

## Path, archive and XML bounds

Each source path must be a nonempty local ordinary file (maximum 1024 characters
for syntax). Existing local-path-safety rules reject UNC/device paths, mapped
network drives, symlinks/junctions/reparse points, offline/cloud placeholders
and paths already changed into non-files. The reader opens with FileAccess.Read
and FileShare.Read, denying concurrent writers/deleters. The file is read once
through an actual hard 4,194,304-byte cap and closing/changing length is a safe
read failure (exit 1), not a partial result.

Observed approved samples are below 0.8 MiB, contain seven members and under
6.8 MB declared uncompressed data. Conservative v1 limits are:

| Bound | Limit | Reason |
|---|---:|---|
| input bytes actually read | 4,194,304 | over 5x largest approved sample |
| central-directory entries | 16 | over 2x observed 7, while rejecting bundle ambiguity |
| one declared uncompressed member | 8 MiB | about 2x largest observed SI, which is not opened in core mode |
| total declared uncompressed bytes | 16 MiB | over 2x observed largest total |
| Result.xml actual uncompressed bytes | 65,536 | over 40x observed core Result |
| Arielle.xml actual uncompressed bytes | 262,144 | over 4x observed largest approved Arielle |
| cumulative actual core bytes read | 327,680 | bounded sum for both core members |
| XML characters per core document | 262,144 | also enforced by XmlReader |
| XML elements / depth | 4,096 / 32 | above observed benchmark envelope with safety margin |
| attributes per element / characters per attribute | 16 / 4,096 | rejects complexity outside observed settings |

ZIP central and local headers are cross-checked. ZIP64, multi-disk, strong or
standard encryption flags, unsupported compression, duplicate exact names,
case-only aliases, duplicate local offsets, inconsistent local names/flags,
absolute/drive/path-traversal names and non-ASCII member names are rejected.
Only the seven observed direct names are accepted; Result.xml and Arielle.xml
are required. Names are never enumerated into output except the two fixed
membersRead values. The compressed core stream uses actual read caps in
addition to declared sizes, verifies exact length and never extracts to disk.

XML uses DTD prohibition, no resolver, no external entities/resources, bounded
characters, streaming pre-scan for elements/depth/attributes and then a second
bounded load into XmlDocument from the same small in-memory member. Only
explicit paths and whitelist tags/attributes are read into output. Unknown
score-like fields are not echoed as output fields; supported known results are
marked limited where appropriate.

## What this reader does not claim

- It does not authenticate the machine, user, UL account or online submission.
- It does not decide whether two configurations are comparable; Agent/user
  must still confirm workload, settings, device and other conditions.
- It does not produce a user-facing explanation, ranking, stability verdict or
  parameter recommendation.
- It does not turn whole-run wall time into workload duration.
- It does not treat SI clocks or hardware nominal/Boost values as runtime
  telemetry because v1 does not read SI.
- It does not infer an unknown project, version, mode, preset, unit or score
  from similar tags, extension or filename.
- It does not modify the original archive or create any output file.
