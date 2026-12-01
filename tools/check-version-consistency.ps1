[CmdletBinding()]
param(
    [string]$RepositoryRoot
)

$ErrorActionPreference = "Stop"
if ([string]::IsNullOrWhiteSpace($RepositoryRoot)) {
    $RepositoryRoot = Split-Path -Parent $PSScriptRoot
}
$errors = New-Object System.Collections.Generic.List[string]
$skillFile = Join-Path $RepositoryRoot "skill\pc-hardware-workbench\SKILL.md"
$readmeFile = Join-Path $RepositoryRoot "README.md"
$changelogFile = Join-Path $RepositoryRoot "CHANGELOG.md"
$portableGuideName = (-join @(
    [char]0x4F7F,
    [char]0x7528,
    [char]0x8BF4,
    [char]0x660E
)) + ".txt"
$portableGuide = Join-Path (Join-Path $RepositoryRoot "portable") $portableGuideName
$portableStart = Join-Path $RepositoryRoot "portable\start.ps1"
$indexFile = Join-Path $RepositoryRoot "docs\skill-evolution\index.html"
$interactiveFile = Join-Path $RepositoryRoot "docs\skill-evolution\interactive\index.html"
$readmeEnFile = Join-Path $RepositoryRoot "README.en.md"
$installationFile = Join-Path $RepositoryRoot "docs\installation.md"
$installationEnFile = Join-Path $RepositoryRoot "docs\en\installation.md"
$usageFile = Join-Path $RepositoryRoot "docs\usage.md"
$troubleshootingFile = Join-Path $RepositoryRoot "docs\troubleshooting.md"
$releaseNotesFile = Join-Path $RepositoryRoot "docs\releases\2.9.4-test.1.md"

foreach ($path in @(
    $skillFile,
    $readmeFile,
    $readmeEnFile,
    $changelogFile,
    $portableGuide,
    $portableStart,
    $indexFile,
    $interactiveFile,
    $installationFile,
    $installationEnFile,
    $usageFile,
    $troubleshootingFile,
    $releaseNotesFile
)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        $errors.Add("Missing version source: $path") | Out-Null
    }
}

if ($errors.Count -eq 0) {
    $skillText = Get-Content -Raw -LiteralPath $skillFile -Encoding UTF8
    $match = [regex]::Match($skillText, '(?m)^\s*version:\s*"([^"]+)"\s*$')
    if (-not $match.Success) {
        $errors.Add("SKILL.md version is missing.") | Out-Null
        $version = "unknown"
    }
    else {
        $version = $match.Groups[1].Value
    }
    $candidateVersion = "$version-test.1"
    $publishedVersion = "2.9.4"
    $publishedTag = "$publishedVersion-test.1"
    $skillDockVersion = "0.1.0-rc.8"
    $skillDockPchwLineage = "2.9.4-test.1"

    $readmeText = Get-Content -Raw -LiteralPath $readmeFile -Encoding UTF8
    $readmeVersionPattern = '\u5f53\u524d\u6e90\u7801\u7248\u672c\u4e3a \*\*' + [regex]::Escape($version) + '[^*]*\*\*'
    if ($readmeText -notmatch $readmeVersionPattern) {
        $errors.Add("README current source version does not match $version.") | Out-Null
    }
    $readmeEnText = Get-Content -Raw -LiteralPath $readmeEnFile -Encoding UTF8
    if ($readmeEnText -notmatch [regex]::Escape("**$candidateVersion**")) {
        $errors.Add("English README beta candidate does not match $candidateVersion.") | Out-Null
    }
    foreach ($path in @(
        $readmeFile,
        $readmeEnFile,
        $installationFile,
        $installationEnFile,
        $usageFile,
        $troubleshootingFile,
        $releaseNotesFile,
        $changelogFile
    )) {
        $publicText = Get-Content -Raw -LiteralPath $path -Encoding UTF8
        if ($publicText -notmatch [regex]::Escape($skillDockVersion)) {
            $errors.Add("Current SkillDock release is missing from $path.") | Out-Null
        }
        if ($publicText -notmatch [regex]::Escape($skillDockPchwLineage)) {
            $errors.Add("Bundled PCHW release lineage is missing from $path.") | Out-Null
        }
        if ($publicText -match 'local candidate;\s*not published') {
            $errors.Add("Public docs still describe rc.8 as an unpublished local candidate: $path") | Out-Null
        }
    }

    $changelogText = Get-Content -Raw -LiteralPath $changelogFile -Encoding UTF8
    if ($changelogText -notmatch [regex]::Escape("## $candidateVersion ")) {
        $errors.Add("CHANGELOG top version does not match $candidateVersion.") | Out-Null
    }

    $portableGuideText = Get-Content -Raw -LiteralPath $portableGuide -Encoding UTF8
    $portableTitlePattern = "\u7535\u8111\u786C\u4EF6\u4FBF\u643A\u5DE5\u5177\u5305 " + [regex]::Escape($version)
    if ($portableGuideText -notmatch $portableTitlePattern) {
        $errors.Add("Portable guide version does not match $version.") | Out-Null
    }

    $portableStartText = Get-Content -Raw -LiteralPath $portableStart -Encoding UTF8
    if ($portableStartText -notmatch $portableTitlePattern) {
        $errors.Add("Portable start title does not match $version.") | Out-Null
    }

    $siteVersionRecordPattern = '\["' + [regex]::Escape($publishedVersion) + '"[^\r\n]*CURRENT PRE-RELEASE'
    foreach ($path in @($indexFile, $interactiveFile)) {
        $html = Get-Content -Raw -LiteralPath $path -Encoding UTF8
        if ($html -notmatch $siteVersionRecordPattern) {
            $errors.Add("Site version archive does not contain current public record $publishedTag : $path") | Out-Null
        }
        if ($html -notmatch [regex]::Escape("v$skillDockVersion")) {
            $errors.Add("Site does not reference current SkillDock release v$skillDockVersion : $path") | Out-Null
        }
    }

    if ($errors.Count -eq 0) {
        Write-Host "Version consistency: PASS ($candidateVersion; public $publishedTag; SkillDock $skillDockVersion)" -ForegroundColor Green
        exit 0
    }
}

Write-Host "Version consistency: FAIL" -ForegroundColor Red
foreach ($errorMessage in $errors) {
    Write-Host "- $errorMessage" -ForegroundColor Red
}
exit 1
