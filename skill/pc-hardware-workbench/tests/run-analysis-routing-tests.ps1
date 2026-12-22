[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SkillRoot
)

$ErrorActionPreference = "Stop"
$resolvedRoot = (Resolve-Path -LiteralPath $SkillRoot).Path
$script:checkCount = 0
$script:failures = New-Object System.Collections.Generic.List[string]

function Get-Text {
    param([string]$RelativePath)
    $path = Join-Path $resolvedRoot $RelativePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        $script:failures.Add("Missing routing test input: $RelativePath") | Out-Null
        return ""
    }
    $text = [IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding($false, $true)))
    return $text.Replace("`r`n", "`n").Replace("`r", "`n")
}

function Get-LfBytes {
    param([string]$Text)
    return [Text.Encoding]::UTF8.GetByteCount($Text.Replace("`r`n", "`n").Replace("`r", "`n"))
}

function Fold-Space {
    param([string]$Text)
    return ([regex]::Replace($Text, '\s+', ' ')).Trim()
}

function Get-Section {
    param([string]$Text, [string]$Heading)
    return [regex]::Match($Text, "(?ms)^## " + [regex]::Escape($Heading) + "\n(.*?)(?=^## |\z)").Groups[1].Value
}

function Get-Intro {
    param([string]$Text)
    $index = $Text.IndexOf("`n## ")
    if ($index -lt 0) { return $Text }
    return $Text.Substring(0, $index)
}

function Get-HeadingSlugs {
    param([string]$Text)
    $slugs = New-Object System.Collections.Generic.List[string]
    foreach ($match in [regex]::Matches($Text, '(?m)^#{1,6}\s+(.+)$')) {
        $slug = $match.Groups[1].Value.Trim().ToLowerInvariant()
        $slug = $slug.Replace('`', '')
        $slug = [regex]::Replace($slug, '[^\p{L}\p{N}\s_-]', '')
        $slug = [regex]::Replace($slug, '\s+', '-')
        $slugs.Add($slug) | Out-Null
    }
    return $slugs.ToArray()
}

function Check-True {
    param([bool]$Condition, [string]$Message)
    $script:checkCount += 1
    if (-not $Condition) { $script:failures.Add($Message) | Out-Null }
}

function Check-Text {
    param([string]$Text, [string]$Expected, [string]$Message)
    Check-True ($Text.Contains($Expected)) $Message
}

function Check-Match {
    param([string]$Text, [string]$Pattern, [string]$Message)
    Check-True ($Text -match $Pattern) $Message
}

$skill = Get-Text 'SKILL.md'
$skillFolded = Fold-Space $skill
$metadata = [regex]::Match($skill, '(?ms)\A---\n(.*?)\n---\n').Groups[1].Value
$router = Get-Text 'references/integration/analysis-routing.md'
$threeDMark = Get-Text 'references/integration/3dmark-result.md'
$adjacentContract = Get-Text 'references/integration/adjacent-benefit-contract.md'
$evidencePackage = Get-Text 'references/integration/evidence-package.md'
$chart = Get-Text 'references/integration/chart-delivery.md'
$guides = [ordered]@{
    'D3' = 'references/integration/run-comparison.md'
    'D4' = 'references/integration/vf-comparison.md'
    'D5-01' = 'references/integration/single-goal-result.md'
    'D5-02' = 'references/integration/performance-cost.md'
    'D5-03' = 'references/integration/adjacent-benefit.md'
}
$guideText = @{}
foreach ($key in $guides.Keys) { $guideText[$key] = Get-Text $guides[$key] }
$routerFolded = Fold-Space $router
$threeDMarkFolded = Fold-Space $threeDMark
$adjacentFolded = Fold-Space $guideText['D5-03']
$adjacentContractFolded = Fold-Space $adjacentContract
$evidencePackageFolded = Fold-Space $evidencePackage

# Entry and direct graph: the non-visual route must not traverse chart delivery.
Check-Text $skill 'references/integration/analysis-routing.md' 'SKILL.md does not expose analysis routing.'
Check-Text $skillFolded 'use [analysis routing](references/integration/analysis-routing.md) on demand' 'Analysis routing is not explicitly on demand at the entry.'
Check-True ($metadata -match '(?im)^description:.*PC hardware questions.*read-only inventory' -and
    $metadata -match '(?im)^description:.*HWiNFO/PresentMon.*local 3DMark results' -and
    $metadata -match '(?i)troubleshooting.*manual tuning.*GPU starting candidates.*upgrade decisions') 'Skill metadata lost general or local-result discovery.'
$analysisRouteTrigger = [regex]::Match($skillFolded, '(?is)local \.3dmark-result files.{0,500}?\[analysis routing\]\(references/integration/analysis-routing\.md\) on demand\.').Value
Check-True ($analysisRouteTrigger.Length -gt 0 -and
    $analysisRouteTrigger -match '(?i)local \.3dmark-result files' -and
    $analysisRouteTrigger -match '(?i)explicitly authorized\s+folder lookup' -and
    $analysisRouteTrigger -match '(?i)run/setting comparisons' -and
    $analysisRouteTrigger -match '(?i)\bgoals?\b') 'Root structured trigger does not cover identified files, authorized folders, comparison or goals.'
Check-True ($skill -notmatch '\]\([^)]*3dmark-result\.md\)') 'Root entry preloads the specialist 3DMark guide.'
$routeSection = Get-Section $router 'Route from the practical question'
Check-True ($routeSection.Length -gt 0) 'Analysis routing has no practical-question section.'
$routeSemantics = [ordered]@{
    localResult = '\.3dmark-result'
    fileAndFolder = '(?is)single-file.*directory mode'
    authorizedFolder = '(?i)(?:specific )?authorized folder'
    scoreBridge = '(?is)(?:minimum scores|retention goals?).*-Analysis.*(?:score key|ScoreKey)'
}
foreach ($name in $routeSemantics.Keys) {
    Check-Match $routeSection $routeSemantics[$name] "Practical routing omits 3DMark semantic: $name"
}
Check-True ($threeDMarkFolded -match 'Full device access alone does not grant search scope' -and
    $threeDMarkFolded -match 'explicitly authorized, trusted, stable results folder' -and
    $threeDMarkFolded -match 'Never crawl drives') '3DMark authorization or anti-crawl boundary changed.'
Check-True ($routeSection -notmatch 'chart-delivery\.md') 'Capability selection depends on chart delivery.'
$commonAnchor = 'common-non-visual-operating-rules'
$routerSlugs = @(Get-HeadingSlugs $router)
Check-True ($routerSlugs -contains $commonAnchor) 'The common non-visual operating-rules heading has no matching anchor.'
$commonSection = Get-Section $router 'Common non-visual operating rules'
Check-True ($commonSection.Length -gt 0) 'Common non-visual operating rules are missing.'
Check-Text $chart 'use [analysis routing](analysis-routing.md)' 'Chart delivery has no non-visual cross-reference.'

foreach ($key in $guides.Keys) {
    $relative = $guides[$key]
    $name = [IO.Path]::GetFileName($relative)
    $text = $guideText[$key]
    $intro = Get-Intro $text
    Check-True ($routeSection.Contains("($name)")) "Analysis routing does not directly link $name."
    Check-True (Test-Path -LiteralPath (Join-Path $resolvedRoot $relative) -PathType Leaf) "Missing linked guide: $relative"
    Check-Text $text '-SummaryOnly' "$name does not retain structured text output."
    Check-Text $intro 'analysis-routing.md#common-non-visual-operating-rules' "$name intro does not route non-visual use to the common rules."
    Check-Match $intro '(?i)text-only|non-visual' "$name intro does not distinguish non-visual use."
    Check-Match (Fold-Space $intro) '(?i)do not (?:read|require)(?: a figure)?(?: or)? `chart-delivery\.md`' "$name intro does not release the text path from chart delivery."
    Check-True ($intro -notmatch '(?i)(?:always|must)\s+(?:read|use|require).*?chart-delivery\.md') "$name requires chart delivery on the non-visual path."

    $chartLink = '[chart delivery](chart-delivery.md)'
    $linkIndex = $intro.IndexOf($chartLink)
    Check-True ($linkIndex -ge 0) "$name visual path lost chart delivery."
    if ($linkIndex -ge 0) {
        $start = [Math]::Max(0, $linkIndex - 130)
        $length = [Math]::Min($intro.Length - $start, $linkIndex - $start + $chartLink.Length)
        $window = $intro.Substring($start, $length)
        Check-Match $window '(?i)SVG|visual' "$name chart delivery is not scoped to visual delivery."
    }
    Check-True ($intro -notmatch '(?is)(?:all|use|apply|follow|require|read)\s+\[chart delivery\]\(chart-delivery\.md\)') "$name unconditionally requires chart delivery."
    Check-Match $text '(?i)authoriz|permission' "$name lost an authorization or permission rule."
    Check-Match $text '(?i)de-identif|privacy' "$name lost a privacy or de-identification rule."
    Check-Match $text '(?i)local[- ]path|path' "$name lost a local-path rule."
    Check-Match $text '(?i)write|file' "$name lost its write or file boundary."
}

# Common non-visual rules must carry authorization, privacy, local-path,
# execution-policy, provenance and intermediate-file boundaries.
$commonFolded = Fold-Space $commonSection
foreach ($category in @(
    @('read-only', 'authorizes.*write'),
    @('new output', 'needs authorization', 'prepared input', 'intermediate', 'temporary file', 'directory'),
    @('authorized, verified, de-identified local inputs', 'path validation', 'bypass a rejected path or policy'),
    @('private paths', 'identifiers', 'diagnostics'),
    @('original source records', 'source binding', 'transformation record', 'not promote raw logs'),
    @('permitted host/engine', 'effective execution policy', 'Restricted or blocked', 'stop and report', 'never change policy', 'external resources')
)) {
    foreach ($pattern in $category) {
        Check-Match $commonFolded $pattern "Common non-visual rules omit required boundary: $pattern"
    }
}
Check-Match $commonFolded 'text `SummaryOnly` and structured queries create no file' 'Non-visual text rules do not promise a file-free output path.'

# Progressive depth and ordinary-question burden.
$direct = Get-Section $skill 'Direct answers'
Check-Text $direct 'without tools or extra files' 'Direct answers no longer avoid tools and extra files.'
Check-True ($direct -notmatch 'references/|scripts/') 'Direct answers load a procedure.'
Check-True ($direct -notmatch '(?i)3dmark|\.3dmark-result') 'Ordinary direct answers are forced into benchmark-result reading.'
Check-Match $routerFolded 'Answer general concepts and simple arithmetic directly' 'Simple questions no longer have a direct-answer path.'
Check-Text $routerFolded 'give the supported part first' 'Partial evidence cannot produce a conditional partial answer first.'
Check-Match $routerFolded 'depth is a judgment, not a user mode or Agent stage' 'Progressive analysis is described as a forced mode ladder.'
Check-Match $routerFolded 'Explain mechanisms or validation for learning' 'Learning and deeper explanation are no longer allowed.'
Check-Match $routerFolded 'Structured output is internal evidence, not the reply' 'Structured output is treated as the user-facing answer.'
Check-Match $routerFolded 'Answer the actual question; unless raw or auditable output is requested' 'The raw-output exception or actual-question priority is missing.'
Check-Match $routerFolded 'normally omit JSON fields, statuses, reason or coverage codes, selectors, versions, hashes, debug detail and full limitation lists' 'Internal structured detail is no longer kept out of ordinary replies.'
Check-Match $routerFolded '(?:Translate|Explain|Convey) (?:their|the) meaning' 'Internal fields are not translated into practical meaning.'
Check-Match $routerFolded 'keep material measured numbers, units, comparison basis' 'Material numbers or comparison context may be dropped.'
Check-Match $routerFolded 'simulated, historical or user-reported provenance' 'Evidence provenance may be hidden with internal fields.'
Check-Match $routerFolded 'missing, failed or incomparable data, interrupted comparison, absent pairing' 'Decision-changing data quality limits may be hidden.'
Check-Match $routerFolded 'uncertainty and safety boundaries' 'Uncertainty or safety boundaries may be hidden.'
Check-Match $routerFolded 'Never hide a fact because its field is internal' 'Internal fields can be used as a reason to omit material facts.'
$depthGuidance = Fold-Space (Get-Section $router 'Keep depth proportional')
Check-True ($depthGuidance.Length -gt 0) 'The proportional-depth guidance is missing.'
Check-True (($depthGuidance -match '(?i)\bsampl(?:e|es|ing)\b[^.]{0,80}\bwindows?\b') -or ($depthGuidance -match '(?i)\bwindows?\b[^.]{0,80}\bsampl(?:e|es|ing)\b')) 'Sample or time-window limits may be hidden.'
$adviceSentences = (@([regex]::Matches($depthGuidance, '(?i)[^.]*\b(?:advice|recommend\w*)\b[^.]*\.') | ForEach-Object { $_.Value })) -join ' '
Check-True ($adviceSentences.Length -gt 0) 'Advice guidance is missing.'
Check-Match $adviceSentences '(?i)\b(?:when|if)\b[^.]{0,80}\b(?:help|helps|helpful|useful)\b' 'Advice is not scoped to when it would help.'
Check-True ($adviceSentences -notmatch '(?i)(?:^|[.;])\s*(?:always|unconditionally)\b[^.]{0,100}\b(?:advice|recommend\w*)\b') 'Advice is presented as unconditional.'
Check-Match $adviceSentences '(?i)\bclear\b[^.]{0,50}\bconditional\b[^.]{0,50}\b(?:advice|recommend\w*)\b' 'Clear conditional advice is no longer allowed when useful.'
Check-Match $adviceSentences '(?i)\bevidence\b[^.]{0,100}\bpriorit(?:y|ies)\b|\bpriorit(?:y|ies)\b[^.]{0,100}\bevidence\b' 'Advice is not tied to evidence and user priorities.'
$softAdvice = (@([regex]::Matches($depthGuidance, '(?i)[^.]*\b(?:do not|don\.t|never|avoid)\b[^.]*\b(?:force|require|oblige|compel|add|append|offer|provide|give|insist on)\b[^.]*\b(?:advice|recommend\w*)\b[^.]*\.') | ForEach-Object { $_.Value })) -join ' '
Check-True ($softAdvice.Length -gt 0) 'Advice is presented without a non-forcing rule.'
Check-Match $softAdvice '(?i)\bfact' 'Factual requests are not covered by the non-forcing rule.'
Check-Match $softAdvice '(?i)\bcalculat' 'Calculation requests are not covered by the non-forcing rule.'
Check-Match $softAdvice '(?i)\bdata\b' 'Data requests are not covered by the non-forcing rule.'
Check-Match $depthGuidance '(?i)\b(?:respect|preserve|honou?r|keep)\b[^.]{0,50}\bgoals?\b[^.]{0,30}\bthresholds?\b|\bgoals?\b[^.]{0,30}\bthresholds?\b[^.]{0,50}\b(?:remain|still)\b[^.]{0,20}\b(?:valid|apply|respected)' 'User-set goals or comparison thresholds are not preserved.'
Check-Match $routerFolded 'Separate observation, calculation, inference and judgment' 'Evidence types are no longer distinguished in recommendations.'
Check-Match $routerFolded 'no universal optimum, gain threshold, hidden score or automatic parameter advice' 'The recommendation boundary became a universal optimum or automatic advice.'
Check-True ($router -notmatch '(?m)^\s*\|') 'The lightweight route grew into a keyword or template table.'
Check-True ((Get-LfBytes $router) -le 8192) 'The on-demand routing reference exceeds its 8192-byte design budget.'
Check-True ((Get-LfBytes $skill) -le 10752) 'SKILL.md exceeds the 10,752-byte daily target.'

# F2: running measurements are separated from completed evidence without a
# forced wait mode, mandatory question or resource guarantee.
$running = Fold-Space (Get-Section $router 'While a measurement is running')
Check-True ($running.Length -gt 0) 'Running-measurement guidance is missing.'
foreach ($pattern in @(
    'running test and completed evidence separately',
    'never count an incomplete round as completed',
    'Prefer a direct answer from matching results or current context',
    'load-sensitive measurement, avoid unnecessary scripts, repeated analysis, charts and file creation by default',
    'stated purpose, available evidence and measurement sensitivity',
    'defer it, briefly explain the likely effect, or ask when material',
    'Keep lawful analysis available when the user explicitly needs live analysis',
    'Read-only work does not promise zero resource use',
    "Do not automatically stop a user's test or other programs",
    'change existing capture',
    'add background resource monitoring',
    'not a wait mode or a standing question for every running test'
)) {
    Check-Match $running ([regex]::Escape($pattern)) "Running-measurement guidance omits: $pattern"
}
Check-True ($running -notmatch '(?i)always (?:wait|ask|defer|refuse|reject|stop|interrupt|pause)|must (?:wait|interrupt|stop|refuse|reject|pause)') 'Running measurements impose a blanket stop, refusal or question.'

# F3: all five have SummaryOnly; only D3, D4 and D5-03 expose the structured
# Overview/Detail/explicit Full query family.
$contacts = Fold-Space (Get-Section $router 'Use existing results and contracts')
Check-Match $contacts 'All five guides provide independent `SummaryOnly` text analysis' 'The five independent SummaryOnly capabilities are not stated.'
Check-Match $contacts 'Only D3.*D4.*D5-03.*`Overview`, `Detail` and explicit `View Full`' 'The limited Overview/Detail/View Full family is not stated.'
Check-Match $contacts 'Never infer a View, selector or query parameter for D5-01 or D5-02' 'The D5-01/D5-02 non-query boundary is missing.'
Check-Match $contacts 'use their actual interfaces' 'The actual guide interface is not authoritative for D5-01/D5-02.'
Check-True ($contacts -notmatch '(?i)D5-01[^.]{0,100}(?:supports?|provides?|defines?)[^.]{0,60}(?:Overview|Detail)') 'D5-01 is falsely assigned a query view.'
Check-True ($contacts -notmatch '(?i)D5-02[^.]{0,100}(?:supports?|provides?|defines?)[^.]{0,60}(?:Overview|Detail)') 'D5-02 is falsely assigned a query view.'
foreach ($key in @('D5-01', 'D5-02')) {
    Check-True ($guideText[$key] -notmatch '(?i)-View\s+(?:Overview|Detail|Full)|-Catalog(?:Start|Count)?\b') "$key guide exposes a query option its runtime contract does not support."
}
foreach ($key in @('D3', 'D4', 'D5-03')) {
    Check-Match $guideText[$key] '(?i)-View\s+(?:Overview|Detail|Full)' "$key guide does not expose its actual query views."
}
Check-Match $contacts 'Known objects can justify direct `Detail`' 'Direct Detail for known objects is not permitted.'
Check-Match $contacts 'related objects or metrics can be requested together' 'Related selectors can no longer be combined.'
Check-Match $contacts 'small input or a need for the whole picture can justify `Full`' 'Direct Full for suitable evidence is not permitted.'
Check-Match $contacts 'Do not require `Overview` before `Detail`' 'Overview became a mandatory prerequisite.'
Check-Match $contacts 'do not introduce a byte threshold, fixed call limit, automatic sampling, silent truncation or script-level `Auto` mode' 'The route introduced a mechanical query policy.'

# Reuse, text-only delivery, evidence boundaries and preserved gates.
Check-Match $contacts 'Reuse a matching result already available in the current task; do not run the same tool again' 'Completed results can be rerun without a reason.'
Check-True ($contacts -notmatch '(?i)(?:always|must|required to)\s+(?:rerun|run the same tool)') 'A matching existing result can be rerun without a new question.'
Check-Match $routerFolded 'When the user requests text only, create no SVG or other visual file' 'The text-only no-visual contract was lost.'
Check-Match $routerFolded 'Do not require that guide for non-visual discovery or analysis' 'Chart delivery became a prerequisite for non-visual analysis.'
Check-True ($chart -match 'Chart delivery applies only when the visual deliverable is wanted') 'Chart delivery no longer limits itself to visual output.'
Check-Match $routerFolded 'A zero is evidence only when it was observed as zero' 'Missing data can be treated as zero.'
Check-Match $routerFolded 'not silently promoted into another prepared schema' 'Ordinary evidence can be promoted into a prepared schema.'
Check-Match $routerFolded 'infer pairing merely because configurations have the same count' 'Equal counts can be used to invent pairing.'
Check-Match $routerFolded 'Never require a fixed number of reruns merely to make a view usable' 'The route permits a fixed repeat requirement.'
Check-Match $routerFolded 'Read only the guide for the needed view; do not preload all five' 'All five guides can be preloaded.'
Check-Match $routerFolded 'hard-stop rule in `SKILL.md` takes precedence over every route here' 'The routing reference does not defer to physical-danger precedence.'
Check-Match $routerFolded 'do not waive the tuning entry gate, recovery or other controls for a new parameter suggestion' 'Read-only analysis can bypass the tuning gate for new advice.'
Check-Match $routerFolded 'Do not turn a clock change into a claim that temperature was the only cause' 'D4 runs can overclaim temperature as the sole cause.'
Check-True ($skill.IndexOf('## Hard-stop precedence') -ge 0 -and $skill.IndexOf('## Hard-stop precedence') -lt $skill.IndexOf('## Direct answers')) 'Hard stop no longer precedes direct answers.'

# Minimal semantic guards for D5-03 unmatched/group behavior and PresentMon boundaries.
Check-True ($adjacentFolded -match '(?i)Legacy SummaryOnly/SVG.*comparisonAvailable' -and
    $adjacentFolded -match '(?i)comparisonAvailable=false.*coverageStatus=not-applicable' -and
    $adjacentFolded -match '(?i)not.*proof.*all rounds.*matched' -and
    $adjacentFolded -match '(?i)Full and Detail.*valid-round counts' -and
    $adjacentFolded -match '(?i)Overview.*documented projection') 'D5-03 unmatched guidance lost availability gating or real-round boundaries.'
Check-True ($adjacentContractFolded -match '(?i)Legacy numeric unmatched counts are interpretable only when `comparisonAvailable` is true' -and
    $adjacentContractFolded -match '(?i)comparisonAvailable=false.*coverageStatus=not-applicable.*numeric zero is not proof' -and
    $adjacentContractFolded -match '(?i)Full and Detail.*valid-round counts') 'D5-03 detailed contract lost legacy or structured unmatched semantics.'
Check-True ($adjacentFolded -match '(?i)group duplicate detection and matching are case-insensitive' -and
    $adjacentFolded -match '`g1` and `G1`.*duplicates.*match across configurations' -and
    $adjacentFolded -match '(?i)paired-difference.*later.*observation spelling' -and
    $adjacentContractFolded -match '(?i)duplicate detection and matching are case-insensitive' -and
    $adjacentContractFolded -match '`g1` and `G1`.*duplicates.*match across configurations' -and
    $adjacentContractFolded -match '`differences\[\]\.group`.*B observation spelling') 'Group case semantics are not documented consistently.'
Check-True ($evidencePackageFolded -match 'generic `analyze-telemetry\.ps1` path' -and
    $evidencePackageFolded -match '(?i)single-stream frame-time column.*generic telemetry' -and
    $evidencePackageFolded -match 'does not provide dedicated PresentMon PID, SwapChain, Presented/Displayed' -and
    $evidencePackageFolded -match '`scripts/analyze-presentmon\.ps1`.*\[presentmon-frame-time\.md\]' -and
    $evidencePackageFolded -match '(?i)generic package is not a substitute') 'Evidence-package documentation exceeds generic telemetry boundaries.'

# Relative link and actual Markdown-anchor integrity for the router and guides.
$linkTextByPath = @{
    'references/integration/analysis-routing.md' = $router
    'references/integration/3dmark-result.md' = $threeDMark
    'references/integration/adjacent-benefit-contract.md' = $adjacentContract
    'references/integration/evidence-package.md' = $evidencePackage
}
foreach ($key in $guides.Keys) { $linkTextByPath[$guides[$key]] = $guideText[$key] }
$linkSources = @($linkTextByPath.Keys | Sort-Object)
foreach ($sourceRel in $linkSources) {
    $sourcePath = Join-Path $resolvedRoot $sourceRel
    $sourceText = $linkTextByPath[$sourceRel]
    foreach ($link in [regex]::Matches($sourceText, '\[[^\]]+\]\(([^)]+)\)')) {
        $rawTarget = $link.Groups[1].Value.Trim()
        if ($rawTarget.StartsWith(('#', 'http://', 'https://', 'mailto:'))) { continue }
        $parts = [regex]::Split($rawTarget, '#', 2)
        $targetPath = [IO.Path]::GetFullPath((Join-Path (Split-Path $sourcePath -Parent) $parts[0]))
        $exists = Test-Path -LiteralPath $targetPath -PathType Leaf
        Check-True $exists "Broken relative link in $sourceRel`: $rawTarget"
        if ($exists -and $parts.Count -eq 2 -and $parts[1].Length -gt 0) {
            $targetText = [IO.File]::ReadAllText($targetPath, (New-Object System.Text.UTF8Encoding($false, $true)))
            $slugs = @(Get-HeadingSlugs $targetText)
            Check-True ($slugs -contains $parts[1].ToLowerInvariant()) "Missing Markdown anchor in $sourceRel`: $rawTarget"
        }
    }
}

if ($script:failures.Count -gt 0) {
    Write-Host "Analysis routing tests: FAIL ($($script:failures.Count)/$script:checkCount)" -ForegroundColor Red
    foreach ($failure in $script:failures) { Write-Host "- $failure" -ForegroundColor Red }
    exit 1
}

Write-Host "Analysis routing tests: PASS ($script:checkCount checks)" -ForegroundColor Green
