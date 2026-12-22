[CmdletBinding()]
param(
    [string]$RepositoryRoot,

    [string]$OutputRoot,

    [string]$Label = "test",

    [string]$ValidatorPath,

    [string]$TestReportPath,

    [string]$ReleaseBodyPath,

    [string]$HumanAcceptanceStatus = "PENDING"
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "release-payload.ps1")
if ([string]::IsNullOrWhiteSpace($RepositoryRoot)) {
    $RepositoryRoot = Split-Path -Parent $PSScriptRoot
}
$invariant = [System.Globalization.CultureInfo]::InvariantCulture
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom
if ([string]::IsNullOrWhiteSpace($OutputRoot)) {
    $OutputRoot = Join-Path (Split-Path -Parent $RepositoryRoot) "releases"
}

function Stop-WithBuildError {
    param([Parameter(Mandatory = $true)][string]$Message)
    [Console]::Error.WriteLine($Message)
    exit 1
}

function Copy-TrackedTree {
    param(
        [Parameter(Mandatory = $true)][string]$TrackedPrefix,
        [Parameter(Mandatory = $true)][string]$DestinationRoot,
        [Parameter(Mandatory = $true)][string]$StagingRoot,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$SourceEntries,
        [switch]$ExcludeSkillTests
    )
    $files = New-Object 'System.Collections.Generic.List[string]'
    $prefix = $TrackedPrefix.TrimEnd('/')
    $gitOutput = @(
        & git -C $RepositoryRoot -c core.quotepath=false ls-files -- $TrackedPrefix
    )
    if ($LASTEXITCODE -ne 0) {
        throw "git ls-files failed for $TrackedPrefix."
    }
    $stagingFull = [IO.Path]::GetFullPath($StagingRoot).TrimEnd('\')
    foreach ($relativeFile in $gitOutput) {
        $normalized = ([string]$relativeFile).Replace('\', '/')
        if (-not $normalized.StartsWith($prefix + '/', [StringComparison]::Ordinal)) {
            throw "git ls-files returned a path outside $TrackedPrefix : $relativeFile"
        }
        $relativeWithin = $normalized.Substring($prefix.Length + 1)
        if ($ExcludeSkillTests -and (Test-ReleaseSkillExcludedPath $relativeWithin)) {
            continue
        }
        $source = Join-Path $RepositoryRoot ($normalized -replace '/', '\')
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
            throw "Tracked release source is missing: $normalized"
        }
        $destination = Join-Path $DestinationRoot ($relativeWithin -replace '/', '\')
        $parent = Split-Path -Parent $destination
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        if (Test-Path -LiteralPath $destination) {
            throw "Duplicate release target path: $normalized"
        }
        Copy-Item -LiteralPath $source -Destination $destination
        $targetFull = [IO.Path]::GetFullPath($destination)
        $stagingPrefix = $stagingFull + '\'
        if (-not $targetFull.StartsWith($stagingPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Release target escaped its staging root: $destination"
        }
        $targetRelative = $targetFull.Substring($stagingFull.Length).TrimStart('\').Replace('\', '/')
        $SourceEntries.Add([pscustomobject]@{
            RelativePath = ConvertTo-ReleaseRelativePath $targetRelative
            SourcePath = $source
        }) | Out-Null
        $files.Add($normalized) | Out-Null
    }
    return $files.ToArray()
}

function Copy-ReleaseFile {
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$DestinationPath,
        [Parameter(Mandatory = $true)][string]$StagingRoot,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$SourceEntries,
        [string]$SourceTransform = ""
    )
    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) {
        throw "Release source is missing: $SourcePath"
    }
    $stagingFull = [IO.Path]::GetFullPath($StagingRoot).TrimEnd('\')
    $destinationFull = [IO.Path]::GetFullPath($DestinationPath)
    $stagingPrefix = $stagingFull + '\'
    if (-not $destinationFull.StartsWith($stagingPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Release target escaped its staging root: $DestinationPath"
    }
    if (Test-Path -LiteralPath $destinationFull) {
        throw "Duplicate release target path: $DestinationPath"
    }
    $parent = Split-Path -Parent $destinationFull
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $sourceBytes = Get-ReleaseSourceBytes -SourcePath $SourcePath -SourceTransform $SourceTransform
    if ([string]::IsNullOrWhiteSpace($SourceTransform)) {
        Copy-Item -LiteralPath $SourcePath -Destination $destinationFull
    }
    else {
        [IO.File]::WriteAllBytes($destinationFull, $sourceBytes)
    }
    $targetRelative = $destinationFull.Substring($stagingFull.Length).TrimStart('\').Replace('\', '/')
    $SourceEntries.Add([pscustomobject]@{
        RelativePath = ConvertTo-ReleaseRelativePath $targetRelative
        SourcePath = $SourcePath
        SourceTransform = $SourceTransform
    }) | Out-Null
}

function Write-Manifest {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Path
    )
    $lines = New-Object System.Collections.Generic.List[string]
    $files = @(Get-ChildItem -LiteralPath $Root -Recurse -File | Sort-Object FullName)
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($Root.Length).TrimStart('\')
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        $lines.Add("$hash  $($relative -replace '\\','/')") | Out-Null
    }
    [IO.File]::WriteAllLines($Path, $lines, $utf8NoBom)
}

function Resolve-ReleaseInputPath {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$DisplayName
    )
    $candidate = if ([IO.Path]::IsPathRooted($Path)) {
        $Path
    }
    else {
        Join-Path $RepositoryRoot $Path
    }
    if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
        Stop-WithBuildError "$DisplayName was not found: $candidate"
    }
    return (Resolve-Path -LiteralPath $candidate).Path
}

function Assert-MarkdownSections {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$DisplayName,
        [Parameter(Mandatory = $true)][object[]]$Sections
    )
    $text = Get-Content -Raw -LiteralPath $Path -Encoding UTF8
    foreach ($section in $Sections) {
        if ($text -notmatch $section.Pattern) {
            Stop-WithBuildError "$DisplayName is missing required section: $($section.Name) ($Path)"
        }
    }
    return $text
}

function Write-PublicChecksums {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string[]]$FileNames
    )
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($fileName in $FileNames) {
        $filePath = Join-Path $Root $fileName
        if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) {
            Stop-WithBuildError "Public ZIP is missing before checksum generation: $fileName"
        }
        $hash = (Get-FileHash -LiteralPath $filePath -Algorithm SHA256).Hash
        $lines.Add("$hash  $fileName") | Out-Null
    }
    [IO.File]::WriteAllLines($Path, $lines, $utf8NoBom)
}

function Assert-PublicAssetSet {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string[]]$ExpectedFileNames
    )
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
        Stop-WithBuildError "Public release asset directory is missing: $Root"
    }
    $unexpectedDirectories = @(
        Get-ChildItem -LiteralPath $Root -Force | Where-Object PSIsContainer
    )
    if ($unexpectedDirectories.Count -gt 0) {
        Stop-WithBuildError "Public release asset directory contains an unexpected subdirectory: $($unexpectedDirectories[0].Name)"
    }
    $actualFileNames = @(
        Get-ChildItem -LiteralPath $Root -File -Force |
            ForEach-Object Name |
            Sort-Object
    )
    $sortedExpectedNames = @($ExpectedFileNames | Sort-Object)
    $difference = @(Compare-Object -ReferenceObject $sortedExpectedNames -DifferenceObject $actualFileNames)
    if ($difference.Count -gt 0) {
        $details = ($difference | ForEach-Object {
            "$($_.SideIndicator) $($_.InputObject)"
        }) -join ", "
        Stop-WithBuildError "Public release asset set does not match the six-file allowlist: $details"
    }
}

function Assert-PublicChecksums {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string[]]$ExpectedZipNames
    )
    $lines = @(
        Get-Content -LiteralPath $Path -Encoding UTF8 |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )
    if ($lines.Count -ne $ExpectedZipNames.Count) {
        Stop-WithBuildError "SHA256SUMS.txt must contain exactly $($ExpectedZipNames.Count) ZIP entries."
    }
    $seenNames = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($line in $lines) {
        if ($line -notmatch '^([0-9A-Fa-f]{64})  ([^\\/]+\.zip)$') {
            Stop-WithBuildError "SHA256SUMS.txt contains an invalid line: $line"
        }
        $expectedHash = $matches[1].ToUpperInvariant()
        $fileName = $matches[2]
        if (-not $seenNames.Add($fileName)) {
            Stop-WithBuildError "SHA256SUMS.txt contains a duplicate ZIP entry: $fileName"
        }
        if ($ExpectedZipNames -notcontains $fileName) {
            Stop-WithBuildError "SHA256SUMS.txt contains an unexpected ZIP entry: $fileName"
        }
        $zipPath = Join-Path $Root $fileName
        if (-not (Test-Path -LiteralPath $zipPath -PathType Leaf)) {
            Stop-WithBuildError "SHA256SUMS.txt references a missing ZIP: $fileName"
        }
        $actualHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
        if ($actualHash -ne $expectedHash) {
            Stop-WithBuildError "SHA256 verification failed for $fileName"
        }
    }
    foreach ($expectedZipName in $ExpectedZipNames) {
        if (-not $seenNames.Contains($expectedZipName)) {
            Stop-WithBuildError "SHA256SUMS.txt does not cover required ZIP: $expectedZipName"
        }
    }
}

$skillRoot = (Resolve-Path -LiteralPath (Join-Path $RepositoryRoot "skill\pc-hardware-workbench")).Path
$portableRoot = (Resolve-Path -LiteralPath (Join-Path $RepositoryRoot "portable")).Path
$skillText = Get-Content -Raw -LiteralPath (Join-Path $skillRoot "SKILL.md") -Encoding UTF8
$versionMatch = [regex]::Match($skillText, '(?m)^\s*version:\s*"([^"]+)"\s*$')
if (-not $versionMatch.Success) {
    Stop-WithBuildError "Skill version was not found."
}
$version = $versionMatch.Groups[1].Value
$label = $Label.Trim().TrimStart('-')
if ([string]::IsNullOrWhiteSpace($label)) {
    $label = "test"
}
$releaseName = "$version-$label"
$gitCommit = (& git -C $RepositoryRoot rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0) {
    Stop-WithBuildError "Could not read Git commit."
}
$gitStatus = @(& git -C $RepositoryRoot status --porcelain --untracked-files=no)
if ($LASTEXITCODE -ne 0) {
    Stop-WithBuildError "Could not read Git status."
}
if ($gitStatus.Count -gt 0) {
    Stop-WithBuildError "Working tree is not clean. Commit intended source changes before building a release package."
}

if ([string]::IsNullOrWhiteSpace($TestReportPath)) {
    $TestReportPath = Join-Path $RepositoryRoot "TEST-REPORT.md"
}
if ([string]::IsNullOrWhiteSpace($ReleaseBodyPath)) {
    $ReleaseBodyPath = Join-Path $RepositoryRoot "docs\releases\$releaseName.md"
}
$TestReportPath = Resolve-ReleaseInputPath -Path $TestReportPath -DisplayName "Test report"
$ReleaseBodyPath = Resolve-ReleaseInputPath -Path $ReleaseBodyPath -DisplayName "Release body"

$releaseBodyText = Assert-MarkdownSections `
    -Path $ReleaseBodyPath `
    -DisplayName "Release body" `
    -Sections @(
        @{ Name = "version title"; Pattern = '(?m)^# PC Hardware Workbench ' + [regex]::Escape($releaseName) + '\s*$' },
        @{ Name = "release highlights"; Pattern = '(?m)^## \u672C\u7248\u91CD\u70B9\s*$' },
        @{ Name = "downloads"; Pattern = '(?m)^## \u4E0B\u8F7D\u6587\u4EF6\s*$' },
        @{ Name = "verified scope"; Pattern = '(?m)^## \u5DF2\u9A8C\u8BC1\u8303\u56F4\s*$' },
        @{ Name = "known limitations"; Pattern = '(?m)^## (\u5DF2\u77E5\u9650\u5236|\u5DF2\u77E5\u95EE\u9898)\s*$' }
    )
if ($releaseBodyText -notmatch '[\u4e00-\u9fff]') {
    Stop-WithBuildError "Release body must use Chinese as its primary language: $ReleaseBodyPath"
}

$testReportText = Assert-MarkdownSections `
    -Path $TestReportPath `
    -DisplayName "Test report" `
    -Sections @(
        @{ Name = "automated acceptance results"; Pattern = '(?m)^## \u81EA\u52A8\u5316\u9A8C\u6536\u7ED3\u679C\s*$' },
        @{ Name = "verified scope"; Pattern = '(?m)^## \u5DF2\u9A8C\u8BC1\u8303\u56F4\s*$' },
        @{ Name = "pending validation"; Pattern = '(?m)^## \u672A\u9A8C\u8BC1\u9879\u76EE\s*$' },
        @{ Name = "known issues"; Pattern = '(?m)^## \u5DF2\u77E5\u95EE\u9898\s*$' },
        @{ Name = "test environment and limits"; Pattern = '(?m)^## \u6D4B\u8BD5\u73AF\u5883\u53CA\u9650\u5236\s*$' }
    )
if ($testReportText -notmatch [regex]::Escape($releaseName)) {
    Stop-WithBuildError "Test report does not identify current release $releaseName : $TestReportPath"
}
if ($testReportText -notmatch '(?im)^\s*(Result|\u7ED3\u679C)\s*[:\uFF1A]\s*PASS\s*$') {
    Stop-WithBuildError "Test report does not contain an explicit PASS result: $TestReportPath"
}
foreach ($status in @("PASS", "PENDING", "SKIP")) {
    if ($testReportText -notmatch "(?i)\b$status\b") {
        Stop-WithBuildError "Test report is missing required status $status : $TestReportPath"
    }
}

$skillReleaseRoot = Join-Path (Join-Path $OutputRoot "pc-hardware-workbench") $releaseName
$portableReleaseRoot = Join-Path (Join-Path $OutputRoot "pc-hardware-portable") $releaseName
$dshReleaseRoot = Join-Path (Join-Path $OutputRoot "deepseek-harness-adapter") $releaseName
$publicAssetsParent = Join-Path $OutputRoot "release-assets"
$publicAssetsRoot = Join-Path $publicAssetsParent $releaseName
if (Test-Path -LiteralPath $publicAssetsParent -PathType Container) {
    $staleStagingDirectories = @(
        Get-ChildItem -LiteralPath $publicAssetsParent -Directory -Force -Filter ".staging-$releaseName-*"
    )
    if ($staleStagingDirectories.Count -gt 0) {
        Stop-WithBuildError "Stale public-asset staging directory exists and must be inspected before rebuilding: $($staleStagingDirectories[0].FullName)"
    }
}
foreach ($path in @($skillReleaseRoot, $portableReleaseRoot, $dshReleaseRoot, $publicAssetsRoot)) {
    if (Test-Path -LiteralPath $path) {
        Stop-WithBuildError "Release target already exists and will not be overwritten: $path"
    }
}

$skillBundleRoot = Join-Path $skillReleaseRoot "bundle"
$portableBundleRoot = Join-Path $portableReleaseRoot "bundle"
$dshBundleRoot = Join-Path $dshReleaseRoot "bundle"
$skillBundleFolder = Join-Path $skillBundleRoot "pc-hardware-workbench-v$releaseName"
$manualBundleRoot = Join-Path $skillReleaseRoot "manual-bundle"
$manualSkillFolder = Join-Path $manualBundleRoot "pc-hardware-workbench"
$portableBundleFolder = Join-Path $portableBundleRoot "pc-hardware-portable-v$releaseName"
$dshBundleFolder = Join-Path $dshBundleRoot "pc-hardware-workbench-deepseek-harness-v$releaseName"
New-Item -ItemType Directory -Path $skillBundleFolder,$manualSkillFolder,$portableBundleFolder,$dshBundleFolder -Force | Out-Null
$packageInstallerRoot = Join-Path $RepositoryRoot "tools\release-package"
if (-not (Test-Path -LiteralPath $packageInstallerRoot -PathType Container)) {
    Stop-WithBuildError "Release package installer templates are missing: $packageInstallerRoot"
}

$installGuideName = (-join @([char]0x5B89, [char]0x88C5, [char]0x8BF4, [char]0x660E)) + ".txt"
$skillGeneratedNames = @("BUILD-INFO.json", $installGuideName, "MANIFEST-SHA256.txt")
$portableGeneratedNames = @("README-PACKAGE.txt", "BUILD-INFO.json", "MANIFEST-SHA256.txt")
$dshGeneratedNames = @("BUILD-INFO.json", "MANIFEST-SHA256.txt")

$skillInstallerSources = New-Object 'System.Collections.Generic.List[object]'
$manualSources = New-Object 'System.Collections.Generic.List[object]'
$portableSources = New-Object 'System.Collections.Generic.List[object]'
$dshSources = New-Object 'System.Collections.Generic.List[object]'

$skillFiles = @(Copy-TrackedTree -TrackedPrefix "skill/pc-hardware-workbench" -DestinationRoot (Join-Path $skillBundleFolder "pc-hardware-workbench") -StagingRoot $skillBundleRoot -SourceEntries $skillInstallerSources -ExcludeSkillTests)
$manualSkillFiles = @(Copy-TrackedTree -TrackedPrefix "skill/pc-hardware-workbench" -DestinationRoot $manualSkillFolder -StagingRoot $manualBundleRoot -SourceEntries $manualSources -ExcludeSkillTests)
$portableFiles = @(Copy-TrackedTree -TrackedPrefix "portable" -DestinationRoot $portableBundleFolder -StagingRoot $portableBundleRoot -SourceEntries $portableSources)
$adapterFiles = @(Copy-TrackedTree -TrackedPrefix "adapters/dsh" -DestinationRoot $dshBundleFolder -StagingRoot $dshBundleRoot -SourceEntries $dshSources)
$dshSkillFiles = @(Copy-TrackedTree -TrackedPrefix "skill/pc-hardware-workbench" -DestinationRoot (Join-Path $dshBundleFolder "skill\pc-hardware-workbench") -StagingRoot $dshBundleRoot -SourceEntries $dshSources -ExcludeSkillTests)

$candidateRootDocs = @(
    "LICENSE",
    "README.md",
    "README.en.md",
    "CHANGELOG.md",
    "CONTRIBUTING.md",
    "SECURITY.md",
    "KNOWN-ISSUES.md"
)
$skillRootDocs = @(
    $candidateRootDocs |
        Where-Object { -not (Test-ReleaseInstallerExcludedPath $_) }
)
foreach ($docName in $skillRootDocs) {
    Copy-ReleaseFile -SourcePath (Join-Path $RepositoryRoot $docName) -DestinationPath (Join-Path $skillBundleFolder $docName) -StagingRoot $skillBundleRoot -SourceEntries $skillInstallerSources
}

$candidateBundleDocs = @(
    "docs\installation.md",
    "docs\privacy-and-safety.md",
    "docs\usage.md",
    "docs\architecture.md",
    "docs\troubleshooting.md",
    "docs\testing.md",
    "docs\AI-INSTALL.md",
    "docs\en\installation.md",
    "docs\en\privacy-and-safety.md",
    "adapters\dsh\README.md",
    "docs\skill-evolution\assets\orrery-preview.png",
    "docs\skill-evolution\assets\pchw-start-desktop.png",
    "docs\skill-evolution\assets\pchw-permission-desktop.png",
    "docs\skill-evolution\assets\pchw-result-desktop.png",
    "docs\skill-evolution\assets\pchw-result-mobile.png"
)
$bundleDocs = @(
    $candidateBundleDocs |
        Where-Object { -not (Test-ReleaseInstallerExcludedPath ($_ -replace '\\', '/')) }
)
foreach ($relativeDoc in $bundleDocs) {
    $normalizedBundleDoc = $relativeDoc.Replace('\', '/')
    $sourceTransform = if ($normalizedBundleDoc -ceq 'docs/architecture.md') { "installer-skill-root-link" } else { "" }
    Copy-ReleaseFile -SourcePath (Join-Path $RepositoryRoot $relativeDoc) -DestinationPath (Join-Path $skillBundleFolder $relativeDoc) -StagingRoot $skillBundleRoot -SourceEntries $skillInstallerSources -SourceTransform $sourceTransform
}

$installerNames = @(
    "Install-PC-Hardware-Workbench.ps1",
    "Install-PC-Hardware-Workbench.cmd"
)
foreach ($installerName in $installerNames) {
    Copy-ReleaseFile -SourcePath (Join-Path $packageInstallerRoot $installerName) -DestinationPath (Join-Path $skillBundleFolder $installerName) -StagingRoot $skillBundleRoot -SourceEntries $skillInstallerSources
}

$releaseDocRelative = "docs/releases/$releaseName.md"
$releaseDocDestination = Join-Path $skillBundleFolder ($releaseDocRelative -replace '/', '\')
Copy-ReleaseFile -SourcePath $ReleaseBodyPath -DestinationPath $releaseDocDestination -StagingRoot $skillBundleRoot -SourceEntries $skillInstallerSources
Copy-ReleaseFile -SourcePath $TestReportPath -DestinationPath (Join-Path $skillBundleFolder "TEST-REPORT.md") -StagingRoot $skillBundleRoot -SourceEntries $skillInstallerSources

Copy-ReleaseFile -SourcePath (Join-Path $RepositoryRoot "LICENSE") -DestinationPath (Join-Path $manualSkillFolder "LICENSE") -StagingRoot $manualBundleRoot -SourceEntries $manualSources
Copy-ReleaseFile -SourcePath (Join-Path $RepositoryRoot "LICENSE") -DestinationPath (Join-Path $portableBundleFolder "LICENSE") -StagingRoot $portableBundleRoot -SourceEntries $portableSources
Copy-ReleaseFile -SourcePath (Join-Path $RepositoryRoot "LICENSE") -DestinationPath (Join-Path $dshBundleFolder "LICENSE") -StagingRoot $dshBundleRoot -SourceEntries $dshSources

Assert-ReleaseStagingMatchesSources -Root $skillBundleRoot -Sources $skillInstallerSources.ToArray()
Assert-ReleaseStagingMatchesSources -Root $manualBundleRoot -Sources $manualSources.ToArray()
Assert-ReleaseStagingMatchesSources -Root $portableBundleRoot -Sources $portableSources.ToArray()
Assert-ReleaseStagingMatchesSources -Root $dshBundleRoot -Sources $dshSources.ToArray()

$shareGuide = @"
PC Hardware Workbench $releaseName

Install

1. Extract this ZIP.
2. Double-click Install-PC-Hardware-Workbench.cmd.
3. The installer copies the packaged Skill into:
   C:\Users\<user>\.codex\skills\pc-hardware-workbench
4. If an old installation exists, it is moved outside the Codex Skill scan
   directory to:
   C:\Users\<user>\.codex\skill-backups\pc-hardware-workbench
5. Restart Codex or start a new conversation.
6. Invoke:
   `$pc-hardware-workbench

Documentation

- README.md (Chinese)
- README.en.md (English)
- CHANGELOG.md and KNOWN-ISSUES.md
- TEST-REPORT.md
- docs/installation.md and docs/privacy-and-safety.md
- docs/en/installation.md and docs/en/privacy-and-safety.md
- docs/releases/$releaseName.md

This is a test candidate. Independent human acceptance is incomplete.
Repository tests and developer-only files are intentionally omitted from this
user package; the source repository keeps them for CI and review.

Included capabilities

- deterministic local evidence CLI with a fixed JSON envelope, structured status
  and exit codes, SHA-256-linked artifacts, and read-only command routing;
- structured analysis views and SummaryOnly queries for run, V/F, single-goal,
  performance/cost, and adjacent-benefit results;
- read-only local 3DMark result-file and explicitly authorized directory
  discovery, preview, comparison, and score analysis;
- HWiNFO and PresentMon analysis, telemetry normalization, evidence packs,
  dependency-free charts, tuning conclusions, and hardware-case reports;
- supervised, bounded child-process lifecycle handling with explicit cleanup
  results and no automatic hardware writes;
- strict memory-clock and tuning evidence boundaries, claim verification,
  official-source RAG evidence, and explicit-consent LHM loopback reads;
- runtime-owned visual evidence rules for screenshots and photos;
- read-only Skill Doctor.

Safety

- HardwareWrite: none
- Automatic elevation: none
- BIOS/firmware/frequency/voltage/power/fan writes: none
- Live LHM read: requires an already-running LHM and explicit consent
- Broad distribution approval: no
"@
$installGuidePath = Join-Path $skillBundleFolder $installGuideName
if (Test-Path -LiteralPath $installGuidePath) {
    throw "Generated release target already exists: $installGuidePath"
}
[IO.File]::WriteAllText($installGuidePath, $shareGuide, $utf8NoBom)

$portableGuide = @"
PC Hardware Portable $releaseName

This package contains the complete Git-tracked portable tree plus the repository
root LICENSE. It excludes tests, local hardware reports, CSV files, evidence
caches, screenshots, developer-only files, and output folders.

Run:
1. Extract this ZIP.
2. Open the included portable folder.
3. Run the start command.
4. Use -SelfTest for a non-hardware check.

HardwareWrite: none
Automatic elevation: none
Live collection: explicit opt-in only
"@
$portableReadmePath = Join-Path $portableBundleFolder "README-PACKAGE.txt"
if (Test-Path -LiteralPath $portableReadmePath) {
    throw "Generated release target already exists: $portableReadmePath"
}
[IO.File]::WriteAllText($portableReadmePath, $portableGuide, $utf8NoBom)

$skillPackageFiles = $skillInstallerSources.Count + $skillGeneratedNames.Count
$portablePackageFiles = $portableSources.Count + $portableGeneratedNames.Count
$dshPackageFiles = $dshSources.Count + $dshGeneratedNames.Count

$buildTime = [datetimeoffset]::Now.ToString("o", $invariant)
$installerBuildInfo = [pscustomobject]@{
    Product = "PC Hardware Workbench"
    Version = $version
    Label = $label
    ReleaseName = $releaseName
    GitCommit = $gitCommit
    BuiltAt = $buildTime
    SkillFiles = $skillFiles.Count
    StaticSourceFiles = $skillInstallerSources.Count
    GeneratedFiles = $skillGeneratedNames.Count
    PackageFiles = $skillPackageFiles
    HardwareWrite = "none"
    HumanAcceptance = $HumanAcceptanceStatus
    BroadDistributionApproved = $false
}
$portableBuildInfo = [pscustomobject]@{
    Product = "PC Hardware Workbench Portable"
    Version = $version
    Label = $label
    ReleaseName = $releaseName
    GitCommit = $gitCommit
    BuiltAt = $buildTime
    PortableFiles = $portableSources.Count
    StaticSourceFiles = $portableSources.Count
    GeneratedFiles = $portableGeneratedNames.Count
    PackageFiles = $portablePackageFiles
    HardwareWrite = "none"
    HumanAcceptance = $HumanAcceptanceStatus
    BroadDistributionApproved = $false
}
$installerBuildJson = $installerBuildInfo | ConvertTo-Json -Depth 8
$portableBuildJson = $portableBuildInfo | ConvertTo-Json -Depth 8
$skillBuildInfoPath = Join-Path $skillBundleFolder "BUILD-INFO.json"
$portableBuildInfoPath = Join-Path $portableBundleFolder "BUILD-INFO.json"
foreach ($generatedPath in @($skillBuildInfoPath, $portableBuildInfoPath)) {
    if (Test-Path -LiteralPath $generatedPath) {
        throw "Generated release target already exists: $generatedPath"
    }
}
[IO.File]::WriteAllText($skillBuildInfoPath, $installerBuildJson, $utf8NoBom)
[IO.File]::WriteAllText($portableBuildInfoPath, $portableBuildJson, $utf8NoBom)

$dshBuildInfo = [pscustomobject]@{
    Product = "PC Hardware Workbench / DeepSeek Harness"
    Version = $version
    Label = $label
    ReleaseName = $releaseName
    GitCommit = $gitCommit
    BuiltAt = $buildTime
    AdapterFiles = $adapterFiles.Count
    SkillFiles = $dshSkillFiles.Count
    StaticSourceFiles = $dshSources.Count
    GeneratedFiles = $dshGeneratedNames.Count
    PackageFiles = $dshPackageFiles
    HardwareWrite = "none"
    HumanAcceptance = $HumanAcceptanceStatus
    BroadDistributionApproved = $false
}
$dshBuildJson = $dshBuildInfo | ConvertTo-Json -Depth 8
$dshBuildInfoPath = Join-Path $dshBundleFolder "BUILD-INFO.json"
if (Test-Path -LiteralPath $dshBuildInfoPath) {
    throw "Generated release target already exists: $dshBuildInfoPath"
}
[IO.File]::WriteAllText($dshBuildInfoPath, $dshBuildJson, $utf8NoBom)

$skillManifestPath = Join-Path $skillBundleFolder "MANIFEST-SHA256.txt"
$portableManifestPath = Join-Path $portableBundleFolder "MANIFEST-SHA256.txt"
$dshManifestPath = Join-Path $dshBundleFolder "MANIFEST-SHA256.txt"
foreach ($generatedPath in @($skillManifestPath, $portableManifestPath, $dshManifestPath)) {
    if (Test-Path -LiteralPath $generatedPath) {
        throw "Generated release target already exists: $generatedPath"
    }
}
Write-Manifest -Root $skillBundleFolder -Path $skillManifestPath
Write-Manifest -Root $portableBundleFolder -Path $portableManifestPath
Write-Manifest -Root $dshBundleFolder -Path $dshManifestPath

$observedInstallerFiles = (Get-ReleaseTreeFileMap $skillBundleRoot).Count
$observedManualFiles = (Get-ReleaseTreeFileMap $manualBundleRoot).Count
$observedPortableFiles = (Get-ReleaseTreeFileMap $portableBundleRoot).Count
$observedDshFiles = (Get-ReleaseTreeFileMap $dshBundleRoot).Count
if ($observedInstallerFiles -ne $skillPackageFiles) {
    throw "Installer package file count mismatch: expected=$skillPackageFiles observed=$observedInstallerFiles"
}
if ($observedManualFiles -ne $manualSources.Count) {
    throw "Manual package file count mismatch: expected=$($manualSources.Count) observed=$observedManualFiles"
}
if ($observedPortableFiles -ne $portablePackageFiles) {
    throw "Portable package file count mismatch: expected=$portablePackageFiles observed=$observedPortableFiles"
}
if ($observedDshFiles -ne $dshPackageFiles) {
    throw "DSH package file count mismatch: expected=$dshPackageFiles observed=$observedDshFiles"
}
foreach ($manifestCheck in @(
    @{ Path = (Join-Path $skillBundleFolder "MANIFEST-SHA256.txt"); Expected = $skillPackageFiles - 1 },
    @{ Path = (Join-Path $portableBundleFolder "MANIFEST-SHA256.txt"); Expected = $portablePackageFiles - 1 },
    @{ Path = (Join-Path $dshBundleFolder "MANIFEST-SHA256.txt"); Expected = $dshPackageFiles - 1 }
)) {
    $manifestLines = @(Get-Content -LiteralPath $manifestCheck.Path -Encoding UTF8 | Where-Object { $_ })
    if ($manifestLines.Count -ne $manifestCheck.Expected) {
        throw "MANIFEST line count mismatch: $($manifestCheck.Path) expected=$($manifestCheck.Expected) observed=$($manifestLines.Count)"
    }
}

$skillVerificationRoot = Join-Path $skillReleaseRoot "verification"
$portableVerificationRoot = Join-Path $portableReleaseRoot "verification"
$dshVerificationRoot = Join-Path $dshReleaseRoot "verification"
New-Item -ItemType Directory -Path $skillVerificationRoot,$portableVerificationRoot,$dshVerificationRoot -Force | Out-Null
$expectedInstallerManifest = Join-Path $skillVerificationRoot "expected-installer.csv"
$expectedManualManifest = Join-Path $skillVerificationRoot "expected-manual.csv"
$expectedPortableManifest = Join-Path $portableVerificationRoot "expected-portable.csv"
$expectedDshManifest = Join-Path $dshVerificationRoot "expected-dsh.csv"
Write-ReleaseExpectedManifest -Root $skillBundleRoot -Path $expectedInstallerManifest
Write-ReleaseExpectedManifest -Root $manualBundleRoot -Path $expectedManualManifest
Write-ReleaseExpectedManifest -Root $portableBundleRoot -Path $expectedPortableManifest
Write-ReleaseExpectedManifest -Root $dshBundleRoot -Path $expectedDshManifest

$skillZipName = "pc-hardware-workbench-v$releaseName-installer.zip"
$manualSkillZipName = "pc-hardware-workbench-v$releaseName-manual.zip"
$portableZipName = "pc-hardware-portable-v$releaseName.zip"
$dshZipName = "pc-hardware-workbench-deepseek-harness-v$releaseName.zip"
$skillZip = Join-Path $skillReleaseRoot $skillZipName
$manualSkillZip = Join-Path $skillReleaseRoot $manualSkillZipName
$portableZip = Join-Path $portableReleaseRoot $portableZipName
$dshZip = Join-Path $dshReleaseRoot $dshZipName
Compress-Archive -LiteralPath $skillBundleFolder -DestinationPath $skillZip -CompressionLevel Optimal
Compress-Archive -LiteralPath $manualSkillFolder -DestinationPath $manualSkillZip -CompressionLevel Optimal
Compress-Archive -LiteralPath $portableBundleFolder -DestinationPath $portableZip -CompressionLevel Optimal
Compress-Archive -LiteralPath $dshBundleFolder -DestinationPath $dshZip -CompressionLevel Optimal

$verifyRoot = Join-Path ([IO.Path]::GetTempPath()) "pcwb-release-verify-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $verifyRoot -Force | Out-Null
try {
    Expand-Archive -LiteralPath $skillZip -DestinationPath (Join-Path $verifyRoot "skill-installer")
    Expand-Archive -LiteralPath $manualSkillZip -DestinationPath (Join-Path $verifyRoot "skill-manual")
    Expand-Archive -LiteralPath $portableZip -DestinationPath (Join-Path $verifyRoot "portable")
    Expand-Archive -LiteralPath $dshZip -DestinationPath (Join-Path $verifyRoot "dsh")
    $packagedInstallerRoot = Join-Path $verifyRoot "skill-installer"
    $packagedManualRoot = Join-Path $verifyRoot "skill-manual"
    $packagedPortableRoot = Join-Path $verifyRoot "portable"
    $packagedDshRoot = Join-Path $verifyRoot "dsh"
    $packagedSkillOuter = Join-Path $packagedInstallerRoot "pc-hardware-workbench-v$releaseName"
    $packagedPortableOuter = Join-Path $packagedPortableRoot "pc-hardware-portable-v$releaseName"
    $packagedDshOuter = Join-Path $packagedDshRoot "pc-hardware-workbench-deepseek-harness-v$releaseName"
    $packagedSkill = Join-Path $packagedSkillOuter "pc-hardware-workbench"
    $packagedManualSkill = Join-Path $packagedManualRoot "pc-hardware-workbench"
    $packagedPortable = $packagedPortableOuter
    $packagedDshSkill = Join-Path $packagedDshOuter "skill\pc-hardware-workbench"

    foreach ($packageCheck in @(
        @{ Label = "Installer"; Root = $packagedInstallerRoot; Manifest = $expectedInstallerManifest },
        @{ Label = "Manual"; Root = $packagedManualRoot; Manifest = $expectedManualManifest },
        @{ Label = "Portable"; Root = $packagedPortableRoot; Manifest = $expectedPortableManifest },
        @{ Label = "DSH"; Root = $packagedDshRoot; Manifest = $expectedDshManifest }
    )) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepositoryRoot "tools\check-package-sync.ps1") -RightRoot $packageCheck.Root -ExpectedManifest $packageCheck.Manifest
        if ($LASTEXITCODE -ne 0) {
            throw "$($packageCheck.Label) ZIP does not match its expected release manifest."
        }
        Assert-ReleaseDocumentLinks -Root $packageCheck.Root
    }

    foreach ($excludedDoc in @("CONTRIBUTING.md", "docs\skill-evolution\assets\orrery-preview.png")) {
        if (Test-Path -LiteralPath (Join-Path $packagedSkillOuter $excludedDoc)) {
            throw "Scheme B excluded document is present in Installer ZIP: $excludedDoc"
        }
    }
    foreach ($packagedDoc in @($skillRootDocs + $bundleDocs)) {
        if (-not (Test-Path -LiteralPath (Join-Path $packagedSkillOuter $packagedDoc) -PathType Leaf)) {
            throw "Packaged Codex release is missing $packagedDoc."
        }
    }
    foreach ($packagedDoc in @($releaseDocRelative, "TEST-REPORT.md")) {
        if (-not (Test-Path -LiteralPath (Join-Path $packagedSkillOuter ($packagedDoc -replace '/', '\')) -PathType Leaf)) {
            throw "Packaged Codex release is missing $packagedDoc."
        }
    }
    foreach ($installerName in $installerNames) {
        if (-not (Test-Path -LiteralPath (Join-Path $packagedSkillOuter $installerName) -PathType Leaf)) {
            throw "Packaged Codex release is missing $installerName."
        }
    }
    foreach ($requiredLayout in @(
        @{ Path = (Join-Path $packagedSkill "SKILL.md"); Label = "Installer inner Skill entry" },
        @{ Path = (Join-Path $packagedSkill "scripts"); Label = "Installer inner Skill scripts" },
        @{ Path = (Join-Path $packagedSkill "references"); Label = "Installer inner Skill references" },
        @{ Path = (Join-Path $packagedManualSkill "LICENSE"); Label = "Manual root LICENSE" },
        @{ Path = (Join-Path $packagedManualSkill "SKILL.md"); Label = "Manual Skill entry" },
        @{ Path = (Join-Path $packagedDshOuter "LICENSE"); Label = "DSH root LICENSE" },
        @{ Path = (Join-Path $packagedDshSkill "SKILL.md"); Label = "DSH inner Skill entry" },
        @{ Path = (Join-Path $packagedPortableOuter "LICENSE"); Label = "Portable root LICENSE" }
    )) {
        if (-not (Test-Path -LiteralPath $requiredLayout.Path)) {
            throw "Packaged layout is missing $($requiredLayout.Label): $($requiredLayout.Path)"
        }
    }
    foreach ($adapterFile in @("AGENTS.md", "DEEPSEEK.md", "README.md")) {
        if (-not (Test-Path -LiteralPath (Join-Path $packagedDshOuter $adapterFile) -PathType Leaf)) {
            throw "Packaged DSH adapter is missing $adapterFile."
        }
    }
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $packagedPortable "start.ps1") -SelfTest
    if ($LASTEXITCODE -ne 0) {
        throw "Packaged portable self-test failed."
    }
    if (-not [string]::IsNullOrWhiteSpace($ValidatorPath)) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $ValidatorPath $packagedSkill
        if ($LASTEXITCODE -ne 0) {
            throw "Packaged Skill validator failed."
        }
        & powershell -NoProfile -ExecutionPolicy Bypass -File $ValidatorPath $packagedManualSkill
        if ($LASTEXITCODE -ne 0) {
            throw "Packaged Manual Skill validator failed."
        }
        & powershell -NoProfile -ExecutionPolicy Bypass -File $ValidatorPath $packagedDshSkill
        if ($LASTEXITCODE -ne 0) {
            throw "Packaged DSH Skill validator failed."
        }
    }
}
finally {
    if (Test-Path -LiteralPath $verifyRoot) {
        Remove-Item -LiteralPath $verifyRoot -Recurse -Force
    }
}

$publicZipNames = @($skillZipName, $manualSkillZipName, $portableZipName, $dshZipName)
$publicZipSources = @($skillZip, $manualSkillZip, $portableZip, $dshZip)
$publicAssetFileNames = @($publicZipNames + @("SHA256SUMS.txt", "TEST-REPORT.md"))
$stagingRoot = Join-Path $publicAssetsParent (".staging-$releaseName-$([guid]::NewGuid().ToString('N'))")
New-Item -ItemType Directory -Path $stagingRoot -Force | Out-Null
try {
    for ($index = 0; $index -lt $publicZipSources.Count; $index++) {
        $sourceHash = (Get-FileHash -LiteralPath $publicZipSources[$index] -Algorithm SHA256).Hash
        Copy-Item -LiteralPath $publicZipSources[$index] -Destination (Join-Path $stagingRoot $publicZipNames[$index])
        $copiedHash = (Get-FileHash -LiteralPath (Join-Path $stagingRoot $publicZipNames[$index]) -Algorithm SHA256).Hash
        if ($copiedHash -ne $sourceHash) {
            Stop-WithBuildError "Public ZIP copy changed bytes: $($publicZipNames[$index])"
        }
    }
    $testReportHash = (Get-FileHash -LiteralPath $TestReportPath -Algorithm SHA256).Hash
    Copy-Item -LiteralPath $TestReportPath -Destination (Join-Path $stagingRoot "TEST-REPORT.md")
    $stagedTestReportHash = (Get-FileHash -LiteralPath (Join-Path $stagingRoot "TEST-REPORT.md") -Algorithm SHA256).Hash
    if ($stagedTestReportHash -ne $testReportHash) {
        Stop-WithBuildError "Public TEST-REPORT.md copy changed bytes."
    }
    Write-PublicChecksums `
        -Root $stagingRoot `
        -Path (Join-Path $stagingRoot "SHA256SUMS.txt") `
        -FileNames $publicZipNames
    Assert-PublicAssetSet -Root $stagingRoot -ExpectedFileNames $publicAssetFileNames
    Assert-PublicChecksums `
        -Root $stagingRoot `
        -Path (Join-Path $stagingRoot "SHA256SUMS.txt") `
        -ExpectedZipNames $publicZipNames
    Move-Item -LiteralPath $stagingRoot -Destination $publicAssetsRoot
}
finally {
    if (Test-Path -LiteralPath $stagingRoot) {
        $resolvedOutput = [IO.Path]::GetFullPath($OutputRoot).TrimEnd('\') + '\'
        $resolvedStaging = [IO.Path]::GetFullPath($stagingRoot)
        if (-not $resolvedStaging.StartsWith($resolvedOutput, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Refusing to remove staging directory outside OutputRoot: $resolvedStaging"
        }
        Remove-Item -LiteralPath $stagingRoot -Recurse -Force
    }
}
Assert-PublicAssetSet -Root $publicAssetsRoot -ExpectedFileNames $publicAssetFileNames
Assert-PublicChecksums `
    -Root $publicAssetsRoot `
    -Path (Join-Path $publicAssetsRoot "SHA256SUMS.txt") `
    -ExpectedZipNames $publicZipNames

$skillCurrent = @"
Current PC Hardware Workbench release: $releaseName

Path:
$releaseName\$skillZipName

Skill: $version
Git commit: $gitCommit
HardwareWrite: none
Live LHM: explicit consent only
Human acceptance: $HumanAcceptanceStatus
Approved for broad distribution: NO
"@
$portableCurrent = @"
Current PC Hardware Portable release: $releaseName

Path:
$releaseName\$portableZipName

Product banner: $version
Git commit: $gitCommit
HardwareWrite: none
Live collection: explicit opt-in only
Human acceptance: $HumanAcceptanceStatus
Approved for broad distribution: NO
"@
$dshCurrent = @"
Current DeepSeek Harness adapter release: $releaseName

Path:
$releaseName\$dshZipName

Skill: $version
Git commit: $gitCommit
HardwareWrite: none
Human acceptance: $HumanAcceptanceStatus
Approved for broad distribution: NO
"@
[IO.File]::WriteAllText((Join-Path (Join-Path $OutputRoot "pc-hardware-workbench") "CURRENT.txt"), $skillCurrent, $utf8NoBom)
[IO.File]::WriteAllText((Join-Path (Join-Path $OutputRoot "pc-hardware-portable") "CURRENT.txt"), $portableCurrent, $utf8NoBom)
[IO.File]::WriteAllText((Join-Path (Join-Path $OutputRoot "deepseek-harness-adapter") "CURRENT.txt"), $dshCurrent, $utf8NoBom)

Write-Host "Release build: PASS ($releaseName)" -ForegroundColor Green
Write-Host "Release body source: $ReleaseBodyPath"
Write-Host "Test report source: $TestReportPath"
Write-Host "Public upload assets: $publicAssetsRoot"
Write-Host "Skill ZIP: $skillZip"
Write-Host "Portable ZIP: $portableZip"
Write-Host "DSH ZIP: $dshZip"
