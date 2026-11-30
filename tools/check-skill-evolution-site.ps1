[CmdletBinding()]
param(
    [string]$RepositoryRoot
)

$ErrorActionPreference = "Stop"
if ([string]::IsNullOrWhiteSpace($RepositoryRoot)) {
    $RepositoryRoot = Split-Path -Parent $PSScriptRoot
}

$errors = New-Object System.Collections.Generic.List[string]
$siteRoot = Join-Path $RepositoryRoot "docs\skill-evolution"
$pagesIndexPath = Join-Path $RepositoryRoot "docs\index.html"
$indexPath = Join-Path $siteRoot "index.html"
$interactivePath = Join-Path $siteRoot "interactive\index.html"
$homeTemplatePath = Join-Path $RepositoryRoot "tools\templates\skill-evolution-home.html"
$interactiveTemplatePath = Join-Path $RepositoryRoot "tools\templates\skill-evolution-interactive.html"
$crtCssPath = Join-Path $siteRoot "crt-backdrop.css"
$crtJsPath = Join-Path $siteRoot "crt-backdrop.js"
$orreryPreviewPath = Join-Path $siteRoot "assets\orrery-preview.png"
$orreryPath = Join-Path $siteRoot "orrery\index.html"
$frozenPath = Join-Path $siteRoot "orrery\FROZEN.json"
$skillSourcePath = Join-Path $RepositoryRoot "skill\pc-hardware-workbench\SKILL.md"

foreach ($path in @(
    $pagesIndexPath,
    $indexPath,
    $interactivePath,
    $homeTemplatePath,
    $interactiveTemplatePath,
    $crtCssPath,
    $crtJsPath,
    $orreryPreviewPath,
    $orreryPath,
    $frozenPath,
    $skillSourcePath
)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        $errors.Add("Missing site file: $path") | Out-Null
    }
}

if ($errors.Count -eq 0) {
    $skillSource = Get-Content -Raw -LiteralPath $skillSourcePath -Encoding UTF8
    $skillVersionMatch = [regex]::Match($skillSource, '(?m)^\s*version:\s*"([^"]+)"\s*$')
    if (-not $skillVersionMatch.Success) {
        $errors.Add("Skill source version is missing.") | Out-Null
        $expectedVersion = "unknown"
    }
    else {
        $expectedVersion = $skillVersionMatch.Groups[1].Value
    }
    $pagesIndex = Get-Content -Raw -LiteralPath $pagesIndexPath -Encoding UTF8
    if (
        $pagesIndex -notmatch
            '<meta http-equiv="refresh" content="0; url=\./skill-evolution/">' -or
        $pagesIndex -notmatch 'href="\./skill-evolution/"'
    ) {
        $errors.Add(
            "docs/index.html must redirect the Pages root to skill-evolution."
        ) | Out-Null
    }
}

if ($errors.Count -eq 0) {
    $homeTemplate = Get-Content -Raw -LiteralPath $homeTemplatePath -Encoding UTF8
    $interactiveTemplate = Get-Content -Raw -LiteralPath $interactiveTemplatePath -Encoding UTF8
    $pages = @(
        @{ Name = "Index"; Path = $indexPath; Template = $homeTemplate; SiteView = "index"; AssetPrefix = "." },
        @{ Name = "Interactive"; Path = $interactivePath; Template = $interactiveTemplate; SiteView = "interactive"; AssetPrefix = ".." }
    )

    foreach ($entry in $pages) {
        $html = Get-Content -Raw -LiteralPath $entry.Path -Encoding UTF8
        if (-not $html.Contains($entry.Template)) {
            $errors.Add("$($entry.Name) is not generated from its canonical source template.") | Out-Null
        }
        if ($html -notmatch [regex]::Escape("data-site-view=`"$($entry.SiteView)`"")) {
            $errors.Add("$($entry.Name) has the wrong data-site-view.") | Out-Null
        }
        if ($html -notmatch '<main id="dse-root"') {
            $errors.Add("$($entry.Name) does not use a main landmark for the site root.") | Out-Null
        }
        $styleHref = "$($entry.AssetPrefix)/crt-backdrop.css"
        $scriptSrc = "$($entry.AssetPrefix)/crt-backdrop.js"
        if ($html -notmatch [regex]::Escape("href=`"$styleHref`"")) {
            $errors.Add("$($entry.Name) does not load the shared CRT backdrop stylesheet.") | Out-Null
        }
        if ($html -notmatch [regex]::Escape("src=`"$scriptSrc`"")) {
            $errors.Add("$($entry.Name) does not load the shared CRT backdrop script.") | Out-Null
        }
        if ($html -notmatch '2\.5\.0' -or $html -notmatch 'PENDING') {
            $errors.Add("$($entry.Name) does not preserve version-archive metadata or pending verification status.") | Out-Null
        }
        if ($html -notmatch '\u6D4B\u8BD5\u7248') {
            $errors.Add("$($entry.Name) does not use the public test-release label.") | Out-Null
        }
        if ($html -match '\u672C\u5730\u6D4B\u8BD5\u5019\u9009|\u672C\u5730\u5019\u9009') {
            $errors.Add("$($entry.Name) still exposes the old local-candidate label.") | Out-Null
        }
        if ($html -match '\u6587\u4EF6\u661F\u7CFB|\u6D4F\u89C8\u6587\u4EF6\u661F\u7403') {
            $errors.Add("$($entry.Name) still uses an alternate name for the file planet.") | Out-Null
        }
        if ($entry.SiteView -eq "index" -and [regex]::Matches($html, 'class="dse-hero-action primary"').Count -ne 1) {
            $errors.Add("$($entry.Name) must expose exactly one primary hero action.") | Out-Null
        }
        if ($entry.SiteView -eq "interactive" -and $html -match 'class="dse-hero-action primary"') {
            $errors.Add("Interactive page still exposes a simple-mode hero action.") | Out-Null
        }
        if ($html -match '\u5B9E\u673A\u8BFB\u53D6\s*\d+\s*\u4E2A\u4F20\u611F\u5668|\u663E\u5B58\u65F6\u949F\s*\d{3,}\s*MHz|LHM Web \u5B9E\u8BFB|\u53EA\u5728\u672C\u673A\u4FDD\u7559') {
            $errors.Add("$($entry.Name) still exposes machine-specific observation copy.") | Out-Null
        }
        foreach ($privateMarker in @(
            "14700KF",
            "i7-14700K",
            "284 effective",
            ("284 " + [char]0x4E2A + [char]0x4F20 + [char]0x611F + [char]0x5668),
            "concrete GPU hardware path"
        )) {
            if ($html.IndexOf($privateMarker, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $errors.Add("$($entry.Name) contains blocked private marker '$privateMarker'.") | Out-Null
            }
        }
        foreach ($headingMatch in [regex]::Matches($html, '(?is)<h[1-4][^>]*>(.*?)</h[1-4]>')) {
            $headingText = [regex]::Replace($headingMatch.Groups[1].Value, '<[^>]+>', '')
            $headingText = [Net.WebUtility]::HtmlDecode($headingText)
            if ($headingText -match '[\u3001\u3002\x21\x3F\uFF01\uFF1F\uFF0C\uFF1B\uFF1A]') {
                $errors.Add("$($entry.Name) display heading contains sentence punctuation: $headingText") | Out-Null
            }
        }
        $invalidWeights = [regex]::Matches($html, 'font-weight:\s*(\d+)', 'IgnoreCase') |
            ForEach-Object { $_.Groups[1].Value } |
            Where-Object { $_ -notin @('400', '500', '600') } |
            Sort-Object -Unique
        if ($invalidWeights.Count -gt 0) {
            $errors.Add("$($entry.Name) uses unsupported font weights: $($invalidWeights -join ', ').") | Out-Null
        }
        foreach ($spacingMatch in [regex]::Matches($html, 'letter-spacing:\s*(-\d*\.\d+)em', 'IgnoreCase')) {
            $spacingValue = [double]::Parse($spacingMatch.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
            if ($spacingValue -lt -0.03) {
                $errors.Add("$($entry.Name) uses excessively tight letter spacing: $($spacingValue)em.") | Out-Null
                break
            }
        }
        if ($html -match 'text-transform:\s*uppercase') {
            $errors.Add("$($entry.Name) still contains uppercase label styling.") | Out-Null
        }
        if ($html -match 'animation:[^;]*infinite|repeatCount="indefinite"') {
            $errors.Add("$($entry.Name) still contains an infinite decorative animation.") | Out-Null
        }

        $ids = [regex]::Matches($html, '(?i)\sid="([^"]+)"') |
            ForEach-Object { $_.Groups[1].Value }
        foreach ($duplicate in ($ids | Group-Object | Where-Object { $_.Count -gt 1 })) {
            $errors.Add("$($entry.Name) contains duplicate id '$($duplicate.Name)'.") | Out-Null
        }

        $baseDirectory = Split-Path -Parent $entry.Path
        $baseMatch = [regex]::Match($html, '(?i)<base\s+href="([^"]+)"')
        if ($baseMatch.Success) {
            $baseDirectory = [IO.Path]::GetFullPath((Join-Path $baseDirectory $baseMatch.Groups[1].Value))
        }
        foreach ($match in [regex]::Matches($html, '(?i)<a\b[^>]*\shref="([^"]+)"')) {
            $href = [Net.WebUtility]::HtmlDecode($match.Groups[1].Value)
            if ($href.StartsWith("#")) {
                $fragment = $href.Substring(1)
                if ($fragment -and $ids -notcontains $fragment) {
                    $errors.Add("$($entry.Name) has missing fragment target $href.") | Out-Null
                }
                continue
            }
            if ($href -match '^(?:https?:|mailto:|data:|javascript:)') {
                continue
            }
            $pathOnly = ($href -split '[?#]', 2)[0]
            if ([string]::IsNullOrWhiteSpace($pathOnly)) {
                continue
            }
            $target = [IO.Path]::GetFullPath((Join-Path $baseDirectory $pathOnly))
            if (Test-Path -LiteralPath $target -PathType Container) {
                $target = Join-Path $target "index.html"
            }
            if (-not (Test-Path -LiteralPath $target -PathType Leaf)) {
                $errors.Add("$($entry.Name) has missing local link target $href.") | Out-Null
            }
        }
    }

    $indexHtml = Get-Content -Raw -LiteralPath $indexPath -Encoding UTF8
    $crtCss = Get-Content -Raw -LiteralPath $crtCssPath -Encoding UTF8
    $crtJs = Get-Content -Raw -LiteralPath $crtJsPath -Encoding UTF8
    if ($crtCss -notmatch '@view-transition' -or $crtCss -notmatch '::view-transition-new\(root\)') {
        $errors.Add("Shared CRT stylesheet is missing the cross-document page transition.") | Out-Null
    }
    if ($crtJs -notmatch 'let hasScanned = false' -or $crtJs -match 'loopTimer = window\.setTimeout\(startScan') {
        $errors.Add("CRT backdrop must scan once per page and then remain static.") | Out-Null
    }
    if ($indexHtml -match '<section class="dse-about"') {
        $errors.Add("Index still contains the removed philosophy and three-column section.") | Out-Null
    }
    if ($indexHtml -match '\u5148\u770B\u61C2 \u518D\u52A8\u624B|\u53EA\u8BFB</strong>|\u6709\u8BC1\u636E</strong>|\u4E0D\u8D8A\u754C</strong>') {
        $errors.Add("Index still contains removed philosophy copy.") | Out-Null
    }
    if ($indexHtml -notmatch '<a class="dse-hero-action primary" href="#dse-downloads">') {
        $errors.Add("Index primary CTA does not lead to the current downloads.") | Out-Null
    }
    if ($indexHtml -notmatch '<a class="dse-hero-action secondary" href="#dse-home-flow">') {
        $errors.Add("Index secondary CTA does not lead to the guided usage section.") | Out-Null
    }
    foreach ($marker in @(
        'id="dse-how-title"',
        'class="dse-howto dse-home-flow"',
        'id="dse-home-step-1"',
        'id="dse-home-step-2"',
        'id="dse-home-step-3"',
        'id="dse-home-question-options"',
        'id="dse-home-quick-paths"',
        'id="dse-home-unknown-panel"',
        'id="dse-home-evidence-options"',
        'id="dse-home-evidence-priority"',
        'id="dse-home-no-evidence"',
        'id="dse-home-result"',
        'id="dse-home-result-detail"',
        'id="dse-home-open-advanced"',
        'dse-hero-safety',
        'dse-home-status-line',
        'class="dse-advanced-entry"',
        'class="dse-explore dse-explore-primary"',
        'class="dse-file-map"',
        'SKILL.md',
        'href="interactive/"',
        'href="orrery/"',
        'aria-controls="dse-home-technical-content"',
        'class="dse-home-technical"',
        'id="dse-home-technical-summary"'
    )) {
        if ($indexHtml -notmatch [regex]::Escape($marker)) {
            $errors.Add("Index hierarchy is missing $marker.") | Out-Null
        }
    }
    if ([regex]::Matches($indexHtml, 'class="dse-explore dse-explore-primary"[^>]*>\s*<a\b').Count -ne 1) {
        $errors.Add("Index primary-path navigation is missing.") | Out-Null
    }
    if ($indexHtml -notmatch '\u8FDB\u5165\u6587\u4EF6\u661F\u7403' -or
        $indexHtml -notmatch 'src="assets/orrery-preview\.png"') {
        $errors.Add("Index does not use the unified file planet action and preview image.") | Out-Null
    }
    $statusPosition = $indexHtml.IndexOf('dse-home-status-line')
    $secondaryPosition = $indexHtml.IndexOf('class="dse-advanced-entry"')
    $technicalPosition = $indexHtml.IndexOf('<details class="dse-home-technical"')
    if ($statusPosition -lt 0 -or $secondaryPosition -lt 0 -or $technicalPosition -lt 0 -or
        $statusPosition -gt $secondaryPosition -or $secondaryPosition -gt $technicalPosition) {
        $errors.Add("Index status, secondary links and technical archive are not ordered by priority.") | Out-Null
    }
    if ($indexHtml -notmatch 'Windows \u786C\u4EF6\u8BCA\u65AD' -or
        $indexHtml -notmatch '\u67E5\u770B\u5F53\u524D\u914D\u7F6E' -or
        $indexHtml -notmatch '\u8003\u8651\u5347\u7EA7') {
        $errors.Add("Index does not state the full configuration, troubleshooting, tuning and upgrade scope.") | Out-Null
    }
    if ($indexHtml -notmatch '\u6D4B\u8BD5\u7248.*\u53EA\u8BFB.*\u4E0D\u4F1A\u81EA\u52A8\u4FEE\u6539\u786C\u4EF6' -and
        $indexHtml -notmatch '\u6D4B\u8BD5\u7248.*\u53EA\u8BFB.*\u81EA\u52A8\u4FEE\u6539\u786C\u4EF6') {
        $errors.Add("Index status line does not state test state, read-only behavior and hardware safety.") | Out-Null
    }
    if ($indexHtml -match '\u67E5\u770B\u6280\u672F\u4E0E\u53D1\u5E03\u8BF4\u660E|\u8DEF\u5F84\uFF1A\u5B89\u5168\u8FB9\u754C|\u4EA4\u4E92\u5B9E\u9A8C\u5BA4') {
        $errors.Add("Index still exposes a duplicate technical entry or internal maintenance language.") | Out-Null
    }
    $mapFilters = [regex]::Matches($indexHtml, '<button[^>]*class="dse-filter"[^>]*data-filter="([^"]+)"')
    $mapFilterNames = @($mapFilters | ForEach-Object { $_.Groups[1].Value })
    if (($mapFilterNames -join ",") -ne "core,triage") {
        $errors.Add("Index public map must expose only the current Workbench and Triage tracks.") | Out-Null
    }
    if ($indexHtml -match '<section class="dse-track prototype"|data-merge-id=|class="dse-convergence"|data-filter="prototype"|data-filter="merge"') {
        $errors.Add("Index still exposes the retired prototype or merge track as a public map entry.") | Out-Null
    }
    if ($indexHtml -notmatch '\u0047\u0050\u0055 \u81EA\u52A8\u5019\u9009\u6574\u5408\u53F2 / 3\.x' -or
        $indexHtml -notmatch '\u0047\u0050\u0055 \u81EA\u52A8\u5019\u9009\u6574\u5408') {
        $errors.Add("Index does not preserve GPU candidate history in the technical archive.") | Out-Null
    }
    if ($indexHtml -match 'NEXT / NOT STARTED|\u878D\u5408\u76EE\u6807|\u672A\u5B8C\u5584 \u00B7 \u5C1A\u672A\u53D1\u5E03') {
        $errors.Add("Index still exposes stale pre-integration project-map status.") | Out-Null
    }

    $interactiveHtml = Get-Content -Raw -LiteralPath $interactivePath -Encoding UTF8
    if ($homeTemplate -notmatch 'animateHomeEntry' -or $interactiveTemplate -notmatch 'animateAdvancedEntry') {
        $errors.Add("Motion helpers for home steps and advanced panels are missing.") | Out-Null
    }
    if ($interactiveHtml -match '<base\b') {
        $errors.Add("Interactive page must not use a base tag that changes same-page hash navigation.") | Out-Null
    }
    if ($interactiveHtml -notmatch '<nav class="dse-global-nav"[^>]*>\s*<a href="\.\./" id="dse-return-home">\u2190 \u8FD4\u56DE\u9996\u9875</a>') {
        $errors.Add("Interactive page has no clear return-home action.") | Out-Null
    }
    foreach ($marker in @(
        'class="dse-advanced-page-head"',
        'id="dse-interactive-technical"',
        'id="dse-interactive-technical-summary"',
        'aria-controls="dse-interactive-technical-content"',
        'id="dse-advanced-shell"',
        'id="dse-advanced-summary"',
        'aria-controls="dse-advanced-content"',
        'data-demo-mode="terms"',
        'data-demo-mode="skilldock"',
        'data-demo-mode="tune"',
        'data-demo-mode="triage"',
        'data-demo-mode="record"',
        'class="dse-term-more"',
        'id="dse-scenario-picker"',
        'id="dse-gate-detail"',
        'id="dse-gate-extra"',
        'id="dse-gate-extra-checks"',
        'data-tune-step-link="review"',
        'id="dse-tune-review-panel"',
        'id="dse-open-review"',
        'data-sim-result="no-benefit"',
        'id="dse-triage-category-grid"',
        'id="dse-triage-workflow"',
        'id="dse-triage-evidence-state"',
        'class="dse-secondary-actions dse-triage-evidence-guide"',
        'audioStutter',
        'Windows Performance Analyzer',
        'WinDbg',
        'id="dse-context-bridge"',
        'id="dse-context-title"',
        'id="dse-context-summary"',
        'id="dse-direct-feedback"',
        'id="dse-direct-feedback-title"',
        'data-gate-action="direct"',
        'class="dse-interactive-technical"'
    )) {
        if ($interactiveHtml -notmatch [regex]::Escape($marker)) {
            $errors.Add("Interactive hierarchy is missing $marker.") | Out-Null
        }
    }
    if ($interactiveHtml -match '\u4EA4\u4E92\u5B9E\u9A8C\u5BA4|\u4EA4\u4E92\u6F14\u793A|\u9AD8\u7EA7\u6A21\u5F0F\u4E0E\u6280\u672F\u6863\u6848|\u8FD4\u56DE\u4E0A\u4E00\u6B65') {
        $errors.Add("Interactive page still exposes inconsistent advanced-mode naming or return copy.") | Out-Null
    }
    if ($interactiveHtml -match 'class="dse-guided"|id="dse-guided-(?:scenario|next|prev|reset|evidence|outcome|recommendation|show-reason|open-advanced)') {
        $errors.Add("Interactive page still contains the migrated simple-mode flow.") | Out-Null
    }
    if ($interactiveHtml -match 'NEXT / NOT STARTED|\u878D\u5408\u76EE\u6807') {
        $errors.Add("Interactive page still exposes stale pre-integration status.") | Out-Null
    }
    if ($interactiveHtml -notmatch 'name:\s*"MoDT"') {
        $errors.Add("Interactive page does not expose a MoDT term definition.") | Out-Null
    }
    $demoModeButtons = [regex]::Matches($interactiveHtml, '<button[^>]*class="dse-filter"[^>]*data-demo-mode="([^"]+)"')
    $demoModeNames = @($demoModeButtons | ForEach-Object { $_.Groups[1].Value })
    if (
        $demoModeButtons.Count -ne 5 -or
        @($demoModeNames | Sort-Object -Unique).Count -ne 5 -or
        @($demoModeNames | Where-Object { $_ -match '^(identity|evidence)$' }).Count -gt 0
    ) {
        $errors.Add("Interactive page must expose exactly five consolidated demo themes.") | Out-Null
    }
    if ($interactiveHtml -match 'class="dse-guided-reason"[^>]*\sopen(?:\s|>)') {
        $errors.Add("Interactive evidence reasoning must be collapsed by default.") | Out-Null
    }

    $start = $homeTemplate.IndexOf('const versionSeries = [')
    $end = $homeTemplate.IndexOf('const versionRecords =', $start)
    if ($start -lt 0 -or $end -le $start) {
        $errors.Add("Home source versionSeries data is missing.") | Out-Null
    }
    else {
        $segment = $homeTemplate.Substring($start, $end - $start)
        $versionCount = [regex]::Matches($segment, '(?m)^\s*\["\d+\.\d+\.\d+(?:-r\d+)?",').Count
        if ($versionCount -ne 120) {
            $errors.Add("Home source version count is $versionCount, expected 120.") | Out-Null
        }
        $currentVersionPattern = '\["' + [regex]::Escape($expectedVersion) + '"[^\r\n]*(?:CURRENT PRE-RELEASE|LOCAL BETA CANDIDATE)'
        if ($segment -notmatch $currentVersionPattern) {
            $errors.Add("Home source current $expectedVersion archive record is missing.") | Out-Null
        }
        if ($segment -notmatch '\["2\.7\.4"[^\r\n]*PREVIOUS LOCAL') {
            $errors.Add("Home source previous 2.7.4 archive record is missing.") | Out-Null
        }
        if ($segment -notmatch '\["2\.6\.0"[^\r\n]*PREVIOUS LOCAL') {
            $errors.Add("Home source previous 2.6.0 archive record is missing.") | Out-Null
        }
    }

    $node = Get-Command "node.exe" -ErrorAction SilentlyContinue
    if ($null -eq $node) {
        $errors.Add("node.exe is required for embedded site JavaScript syntax checks.") | Out-Null
    }
    else {
        foreach ($path in @($indexPath, $interactivePath)) {
            $html = Get-Content -Raw -LiteralPath $path -Encoding UTF8
            $scripts = [regex]::Matches($html, '(?is)<script(?:\s[^>]*)?>(.*?)</script>')
            $temporary = Join-Path ([IO.Path]::GetTempPath()) "pcwb-site-$([guid]::NewGuid().ToString('N')).js"
            try {
                $source = ($scripts | ForEach-Object { $_.Groups[1].Value }) -join "`r`n"
                [IO.File]::WriteAllText($temporary, $source, (New-Object System.Text.UTF8Encoding($false)))
                & $node.Source --check $temporary
                if ($LASTEXITCODE -ne 0) {
                    $errors.Add("Embedded JavaScript syntax check failed: $path") | Out-Null
                }
            }
            finally {
                if (Test-Path -LiteralPath $temporary) {
                    Remove-Item -LiteralPath $temporary -Force
                }
            }
        }
        & $node.Source --check $crtJsPath
        if ($LASTEXITCODE -ne 0) {
            $errors.Add("CRT backdrop JavaScript syntax check failed: $crtJsPath") | Out-Null
        }
    }

    $frozen = Get-Content -Raw -LiteralPath $frozenPath -Encoding UTF8 | ConvertFrom-Json
    $expectedFileCount = [int]$frozen.fileCount
    $fileCountLabel = "$expectedFileCount " + [regex]::Unescape('\u4E2A\u6587\u4EF6')
    $orreryHtml = Get-Content -Raw -LiteralPath $orreryPath -Encoding UTF8
    if ($orreryHtml -notmatch '@view-transition' -or $orreryHtml -notmatch 'orrery-view-in') {
        $errors.Add("Orrery is missing the shared cross-document page transition.") | Out-Null
    }
    $orreryIds = [regex]::Matches($orreryHtml, '(?i)\sid="([^"]+)"') |
        ForEach-Object { $_.Groups[1].Value }
    foreach ($duplicate in ($orreryIds | Group-Object | Where-Object { $_.Count -gt 1 })) {
        $errors.Add("Orrery contains duplicate id '$($duplicate.Name)'.") | Out-Null
    }
    if ($orreryHtml -notmatch '<nav class="global-nav"[^>]*>\s*<a href="\.\./">\u2190 \u8FD4\u56DE\u9879\u76EE\u5730\u56FE</a>') {
        $errors.Add("Orrery has no persistent global return to the project map.") | Out-Null
    }
    if ($orreryHtml -notmatch '\u5F53\u524D\u6587\u4EF6\u661F\u7CFB|\u5F53\u524D\u5FEB\u7167') {
        $errors.Add("Orrery does not identify its current snapshot.") | Out-Null
    }
    if ($orreryHtml -notmatch [regex]::Escape($fileCountLabel)) {
        $errors.Add("Orrery does not expose the current $expectedFileCount-file snapshot.") | Out-Null
    }
    if ($orreryHtml -match 'archive/1\.5\.2/') {
        $errors.Add("Orrery still exposes the local-only 1.5.2 archive.") | Out-Null
    }
    if ($orreryHtml -notmatch 'const CAMERA_PITCH_LIMIT = 1\.55;' -or
        $orreryHtml -notmatch '-CAMERA_PITCH_LIMIT,\s*CAMERA_PITCH_LIMIT') {
        $errors.Add("Orrery camera pitch does not use the intended symmetric free-orbit limit.") | Out-Null
    }
    if ($orreryHtml -notmatch 'id="selectionReset"[^>]*>\u91CD\u7F6E\u9009\u62E9</button>' -or
        $orreryHtml -notmatch 'function clearFileSelection\(\)' -or
        $orreryHtml -notmatch 'selectionReset\.addEventListener\("click", clearFileSelection\)') {
        $errors.Add("Orrery does not provide a visible reset-selection control.") | Out-Null
    }
    if ($orreryHtml -notmatch 'rel="icon"') {
        $errors.Add("Orrery has no favicon declaration.") | Out-Null
    }

    $frozenVersionPattern = [regex]::Escape([string]$frozen.version)
    $archiveFileCountLabel = [regex]::Unescape('\u6587\u4EF6\u661F\u7403') + " $fileCountLabel"
    if ($homeTemplate -notmatch [regex]::Escape($fileCountLabel)) {
        $errors.Add("Home source file-planet entry does not match FROZEN file count $expectedFileCount.") | Out-Null
    }
    if ($interactiveTemplate -notmatch ('\["' + $frozenVersionPattern + '"[^\r\n]*' + [regex]::Escape($archiveFileCountLabel))) {
        $errors.Add("Interactive current archive does not match FROZEN file count $expectedFileCount.") | Out-Null
    }
    $orreryText = [IO.File]::ReadAllText($orreryPath, [Text.UTF8Encoding]::new($false, $true))
    $orreryText = $orreryText.Replace("`r`n", "`n").Replace("`r", "`n")
    $orreryBytes = [Text.UTF8Encoding]::new($false).GetBytes($orreryText)
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try {
        $orreryHash = -join (
            $sha256.ComputeHash($orreryBytes) |
                ForEach-Object { $_.ToString("X2") }
        )
    }
    finally {
        $sha256.Dispose()
    }
    $declaredFrozenFallback = $homeTemplate -match [regex]::Escape(
        "文件星球保留 $($frozen.version)/$expectedFileCount 文件冻结快照"
    )
    if (
        $frozen.status -ne "frozen" -or
        ($frozen.version -ne $expectedVersion -and -not $declaredFrozenFallback)
    ) {
        $errors.Add("Orrery FROZEN.json version/status is unexpected.") | Out-Null
    }
    if ([int]$frozen.bytes -ne $orreryBytes.Length -or $frozen.sha256 -ne $orreryHash) {
        $errors.Add("Orrery FROZEN.json metadata is stale.") | Out-Null
    }
}

if ($errors.Count -gt 0) {
    Write-Host "Skill evolution site check: FAIL" -ForegroundColor Red
    foreach ($errorMessage in $errors) {
        Write-Host "- $errorMessage" -ForegroundColor Red
    }
    exit 1
}

Write-Host "Skill evolution site check: PASS (two canonical templates, single visible path, technical archives folded, $expectedFileCount-file orrery, JavaScript syntax)" -ForegroundColor Green
