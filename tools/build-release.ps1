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
        [Parameter(Mandatory = $true)][string]$DestinationRoot
    )
    $files = @(
        & git -C $RepositoryRoot -c core.quotepath=false ls-files -- $TrackedPrefix
    )
    if ($LASTEXITCODE -ne 0) {
        throw "git ls-files failed for $TrackedPrefix."
    }
    foreach ($relativeFile in $files) {
        $source = Join-Path $RepositoryRoot ($relativeFile -replace '/', '\')
        $relativeWithin = $relativeFile.Substring($TrackedPrefix.Length).TrimStart('/')
        $destination = Join-Path $DestinationRoot ($relativeWithin -replace '/', '\')
        $parent = Split-Path -Parent $destination
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        Copy-Item -LiteralPath $source -Destination $destination
    }
    return $files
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

$skillFiles = @(Copy-TrackedTree `
    -TrackedPrefix "skill/pc-hardware-workbench" `
    -DestinationRoot (Join-Path $skillBundleFolder "pc-hardware-workbench"))
$manualSkillFiles = @(Copy-TrackedTree `
    -TrackedPrefix "skill/pc-hardware-workbench" `
    -DestinationRoot $manualSkillFolder)
$portableFiles = @(Copy-TrackedTree `
    -TrackedPrefix "portable" `
    -DestinationRoot $portableBundleFolder)
$adapterFiles = @(Copy-TrackedTree `
    -TrackedPrefix "adapters/dsh" `
    -DestinationRoot $dshBundleFolder)
$dshSkillFiles = @(Copy-TrackedTree `
    -TrackedPrefix "skill/pc-hardware-workbench" `
    -DestinationRoot (Join-Path $dshBundleFolder "skill\pc-hardware-workbench"))

foreach ($docName in @("LICENSE", "README.md", "README.en.md", "CHANGELOG.md", "CONTRIBUTING.md", "SECURITY.md")) {
    Copy-Item -LiteralPath (Join-Path $RepositoryRoot $docName) -Destination (Join-Path $skillBundleFolder $docName)
}
$bundleDocs = @(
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
foreach ($relativeDoc in $bundleDocs) {
    $docSource = Join-Path $RepositoryRoot $relativeDoc
    $docDestination = Join-Path $skillBundleFolder $relativeDoc
    $docParent = Split-Path -Parent $docDestination
    New-Item -ItemType Directory -Path $docParent -Force | Out-Null
    Copy-Item -LiteralPath $docSource -Destination $docDestination
}
foreach ($installerName in @(
    "Install-PC-Hardware-Workbench.ps1",
    "Install-PC-Hardware-Workbench.cmd"
)) {
    Copy-Item -LiteralPath (Join-Path $packageInstallerRoot $installerName) -Destination (Join-Path $skillBundleFolder $installerName)
}
Copy-Item -LiteralPath (Join-Path $RepositoryRoot "LICENSE") -Destination (Join-Path $portableBundleFolder "LICENSE")
Copy-Item -LiteralPath (Join-Path $RepositoryRoot "LICENSE") -Destination (Join-Path $dshBundleFolder "LICENSE")

$installGuideName = (-join @([char]0x5B89, [char]0x88C5, [char]0x8BF4, [char]0x660E)) + ".txt"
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
- docs/installation.md and docs/privacy-and-safety.md
- docs/en/installation.md and docs/en/privacy-and-safety.md

This is a test candidate. Independent human acceptance is incomplete.

Included capabilities

- deterministic local evidence CLI with a fixed JSON envelope, structured status
  and exit codes, SHA-256-linked artifacts, and read-only command routing;
- deterministic evidence-only chart packs for FirstPass, GPU tuning, and CPU
  tuning, plus a separate conclusion renderer;
- ordered GPU overviews with memory clock immediately after the core/effective
  clock and flat-series-safe emphasis;
- strict memory-clock crosswalk profiles bound to exact GPU aliases, raw-tool
  and display-tool versions, with provisional profiles failing closed by default;
- evidence-gated troubleshooting with deterministic GPU starting candidates;
- user-claim verification that distinguishes measured, user-confirmed, historical,
  estimated, conflicting, and unverifiable values;
- read-only PresentMon CSV frame-time analysis with low-FPS and spike metrics;
- dependency-free CSV SVG overviews and timed-plan Gantt charts;
- unified CSV and SensorSnapshot telemetry normalization;
- SVG telemetry charts and static HTML hardware-case reports;
- official-source RAG evidence cards with expiry and conflict checks;
- explicit-consent, read-only LibreHardwareMonitor loopback Web adapter with WMI fallback;
- runtime-owned visual evidence rules for screenshots and photos;
- read-only Skill Doctor and full non-live regression tests.

Safety

- HardwareWrite: none
- Automatic elevation: none
- BIOS/firmware/frequency/voltage/power/fan writes: none
- Live LHM read: requires an already-running LHM and explicit consent
- Broad distribution approval: no
"@
[IO.File]::WriteAllText((Join-Path $skillBundleFolder $installGuideName), $shareGuide, $utf8NoBom)

$portableGuide = @"
PC Hardware Portable $releaseName

This package uses Git-tracked portable files only. No local hardware reports,
CSV files, evidence caches, screenshots, or output folders are included.

Run:
1. Extract this ZIP.
2. Open the included portable folder.
3. Run the start command.
4. Use -SelfTest for a non-hardware check.

HardwareWrite: none
Automatic elevation: none
Live collection: explicit opt-in only
"@
[IO.File]::WriteAllText((Join-Path $portableBundleFolder "README-PACKAGE.txt"), $portableGuide, $utf8NoBom)

$buildTime = [datetimeoffset]::Now.ToString("o", $invariant)
$buildInfo = [pscustomobject]@{
    Product = "PC Hardware Workbench"
    Version = $version
    Label = $label
    ReleaseName = $releaseName
    GitCommit = $gitCommit
    BuiltAt = $buildTime
    SkillFiles = $skillFiles.Count
    PortableFiles = $portableFiles.Count
    HardwareWrite = "none"
    HumanAcceptance = $HumanAcceptanceStatus
    BroadDistributionApproved = $false
}
$buildJson = $buildInfo | ConvertTo-Json -Depth 8
[IO.File]::WriteAllText((Join-Path $skillBundleFolder "BUILD-INFO.json"), $buildJson, $utf8NoBom)
[IO.File]::WriteAllText((Join-Path $portableBundleFolder "BUILD-INFO.json"), $buildJson, $utf8NoBom)
$dshBuildInfo = [pscustomobject]@{
    Product = "PC Hardware Workbench / DeepSeek Harness"
    Version = $version
    Label = $label
    ReleaseName = $releaseName
    GitCommit = $gitCommit
    BuiltAt = $buildTime
    AdapterFiles = $adapterFiles.Count
    SkillFiles = $dshSkillFiles.Count
    HardwareWrite = "none"
    HumanAcceptance = $HumanAcceptanceStatus
    BroadDistributionApproved = $false
}
$dshBuildJson = $dshBuildInfo | ConvertTo-Json -Depth 8
[IO.File]::WriteAllText((Join-Path $dshBundleFolder "BUILD-INFO.json"), $dshBuildJson, $utf8NoBom)

Write-Manifest -Root $skillBundleFolder -Path (Join-Path $skillBundleFolder "MANIFEST-SHA256.txt")
Write-Manifest -Root $portableBundleFolder -Path (Join-Path $portableBundleFolder "MANIFEST-SHA256.txt")
Write-Manifest -Root $dshBundleFolder -Path (Join-Path $dshBundleFolder "MANIFEST-SHA256.txt")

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
    $packagedSkillOuter = Join-Path (Join-Path $verifyRoot "skill-installer") "pc-hardware-workbench-v$releaseName"
    $packagedPortableOuter = Join-Path (Join-Path $verifyRoot "portable") "pc-hardware-portable-v$releaseName"
    $packagedDshOuter = Join-Path (Join-Path $verifyRoot "dsh") "pc-hardware-workbench-deepseek-harness-v$releaseName"
    $packagedSkill = Join-Path $packagedSkillOuter "pc-hardware-workbench"
    $packagedManualSkill = Join-Path (Join-Path $verifyRoot "skill-manual") "pc-hardware-workbench"
    $packagedPortable = $packagedPortableOuter
    $packagedDshSkill = Join-Path $packagedDshOuter "skill\pc-hardware-workbench"
    & powershell -NoProfile -ExecutionPolicy Bypass `
        -File (Join-Path $RepositoryRoot "tools\check-package-sync.ps1") `
        -LeftRoot $skillRoot -RightRoot $packagedSkill -IgnoreEolOnly
    if ($LASTEXITCODE -ne 0) {
        throw "Packaged Skill does not match the repository."
    }
    & powershell -NoProfile -ExecutionPolicy Bypass `
        -File (Join-Path $RepositoryRoot "tools\check-package-sync.ps1") `
        -LeftRoot $skillRoot -RightRoot $packagedManualSkill -IgnoreEolOnly
    if ($LASTEXITCODE -ne 0) {
        throw "Manual Skill ZIP does not match the repository."
    }
    & powershell -NoProfile -ExecutionPolicy Bypass `
        -File (Join-Path $RepositoryRoot "tools\check-package-sync.ps1") `
        -LeftRoot $skillRoot -RightRoot $packagedDshSkill -IgnoreEolOnly
    if ($LASTEXITCODE -ne 0) {
        throw "Packaged DSH Skill does not match the repository."
    }
    foreach ($adapterFile in @("AGENTS.md", "DEEPSEEK.md", "README.md")) {
        if (-not (Test-Path -LiteralPath (Join-Path $packagedDshOuter $adapterFile) -PathType Leaf)) {
            throw "Packaged DSH adapter is missing $adapterFile."
        }
    }
    foreach ($packagedDoc in @(
        "README.en.md",
        "CONTRIBUTING.md",
        "SECURITY.md",
        "docs\en\installation.md",
        "docs\en\privacy-and-safety.md",
        "adapters\dsh\README.md",
        "docs\skill-evolution\assets\orrery-preview.png",
        "docs\skill-evolution\assets\pchw-start-desktop.png",
        "docs\skill-evolution\assets\pchw-permission-desktop.png",
        "docs\skill-evolution\assets\pchw-result-desktop.png",
        "docs\skill-evolution\assets\pchw-result-mobile.png"
    )) {
        if (-not (Test-Path -LiteralPath (Join-Path $packagedSkillOuter $packagedDoc) -PathType Leaf)) {
            throw "Packaged Codex release is missing $packagedDoc."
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
