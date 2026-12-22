[CmdletBinding()]
param(
    [string]$RepositoryRoot,
    [string]$ReleaseOutputRoot = '',
    [string]$TestRoot = ''
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$OutputEncoding = [Console]::OutputEncoding
if ([string]::IsNullOrWhiteSpace($RepositoryRoot)) {
    $RepositoryRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
}
$RepositoryRoot = (Resolve-Path -LiteralPath $RepositoryRoot).ProviderPath
. (Join-Path $RepositoryRoot 'tools\release-payload.ps1')
$syncScript = Join-Path $RepositoryRoot 'tools\check-package-sync.ps1'
if ([string]::IsNullOrWhiteSpace($TestRoot)) {
    $TestRoot = [IO.Path]::GetTempPath()
}
$workRoot = Join-Path $TestRoot ('pcwb-release-payload-tests-' + [guid]::NewGuid().ToString('N'))
$failures = New-Object 'System.Collections.Generic.List[string]'
$checks = 0
$utf8NoBom = New-Object Text.UTF8Encoding($false)
$lf = [string][char]10
$crlf = [string][char]13 + [string][char]10

function Assert-Check {
    param([bool]$Condition, [string]$Message)
    $script:checks++
    if (-not $Condition) {
        $script:failures.Add($Message) | Out-Null
        Write-Host ('FAIL: ' + $Message) -ForegroundColor Red
    }
}

function Write-TestFile {
    param([string]$Path, [string]$Text, [bool]$Bom = $false)
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $encoding = New-Object Text.UTF8Encoding($Bom)
    [IO.File]::WriteAllText($Path, $Text, $encoding)
}

function Invoke-Sync {
    param([string[]]$Arguments)
    $output = @(
        & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $syncScript @Arguments 2>&1
    )
    return [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Text = ($output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    }
}

function Reset-Directory {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Recurse -Force
    }
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
}

function Write-ManifestRows {
    param([string]$Path, [string[]]$Rows)
    [IO.File]::WriteAllLines($Path, $Rows, $utf8NoBom)
}

function Assert-ZipEntries {
    param([string]$ZipPath, [string]$Destination, [int]$ExpectedFiles)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $fileEntries = @($archive.Entries | Where-Object { $_.FullName -notmatch '[/\\]$' })
        Assert-Check ($fileEntries.Count -eq $ExpectedFiles) "ZIP entry count mismatch: $ZipPath"
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($entry in $fileEntries) {
            $normalized = $entry.FullName.Replace('\', '/')
            Assert-Check ($seen.Add((ConvertTo-ReleaseRelativePath $normalized))) "Duplicate ZIP target: $($entry.FullName)"
        }
    }
    finally {
        $archive.Dispose()
    }
    Expand-Archive -LiteralPath $ZipPath -DestinationPath $Destination
}

function Assert-ManifestFileAgainstExpansion {
    param([string]$ExpandedRoot, [string]$TopFolder, [string]$BuildInfoPath)
    $map = Get-ReleaseTreeFileMap $ExpandedRoot
    $info = [IO.File]::ReadAllText($BuildInfoPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
    Assert-Check ([int]$info.PackageFiles -eq $map.Count) "BUILD-INFO PackageFiles does not match expanded files: $BuildInfoPath"
    Assert-Check ([int]$info.PackageFiles -eq ([int]$info.StaticSourceFiles + [int]$info.GeneratedFiles)) "BUILD-INFO file count fields are inconsistent: $BuildInfoPath"
    $manifestPath = Join-Path $ExpandedRoot ($TopFolder + '\MANIFEST-SHA256.txt')
    Assert-Check (Test-Path -LiteralPath $manifestPath -PathType Leaf) "MANIFEST-SHA256.txt is missing: $ExpandedRoot"
    $lines = @(Get-Content -LiteralPath $manifestPath -Encoding UTF8 | Where-Object { $_ })
    Assert-Check ($lines.Count -eq ($map.Count - 1)) "MANIFEST line count mismatch: $manifestPath"
    $listed = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($line in $lines) {
        if ($line -notmatch '^([0-9A-Fa-f]{64})  (.+)$') {
            Assert-Check $false "Invalid MANIFEST line: $manifestPath"
            continue
        }
        $relativeTop = $matches[2].Replace('\', '/')
        $full = Join-Path $ExpandedRoot (($TopFolder + '/' + $relativeTop) -replace '/', '\')
        Assert-Check (Test-Path -LiteralPath $full -PathType Leaf) "MANIFEST target missing: $relativeTop"
        Assert-Check ($listed.Add(($TopFolder + '/' + $relativeTop))) "Duplicate MANIFEST target: $relativeTop"
        if (Test-Path -LiteralPath $full -PathType Leaf) {
            $hash = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash
            Assert-Check ($hash -ieq $matches[1]) "MANIFEST hash mismatch: $relativeTop"
        }
    }
    $manifestTopRelative = $TopFolder + '/MANIFEST-SHA256.txt'
    foreach ($key in @($map.Keys)) {
        if ($key -ine $manifestTopRelative) {
            Assert-Check ($listed.Contains($key)) "Expanded file missing from MANIFEST: $key"
        }
    }
    return $info
}

try {
    New-Item -ItemType Directory -Path $workRoot -Force | Out-Null

    Assert-Check (Test-ReleaseSkillExcludedPath 'tests/run-all-tests.ps1') 'Skill tests root must be excluded.'
    Assert-Check (-not (Test-ReleaseSkillExcludedPath 'tests-extra/keep.ps1')) 'tests-name-similar directory must not be excluded.'
    Assert-Check (-not (Test-ReleaseSkillExcludedPath 'references/tests/keep.md')) 'nested tests-like directory must not be excluded.'
    Assert-Check (Test-ReleaseInstallerExcludedPath 'CONTRIBUTING.md') 'CONTRIBUTING.md must be excluded.'
    Assert-Check (Test-ReleaseInstallerExcludedPath 'docs/skill-evolution/assets/orrery-preview.png') 'orrery-preview.png must be excluded.'
    Assert-Check (-not (Test-ReleaseInstallerExcludedPath 'docs/CONTRIBUTING.md')) 'CONTRIBUTING exclusion must be root-scoped.'
    Assert-Check (-not (Test-ReleaseInstallerExcludedPath 'docs/skill-evolution/assets/orrery-preview.png.bak')) 'preview exclusion must be exact.'

    $targets = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    Add-ReleaseTargetClaim -Targets $targets -RelativePath 'Skill/FILE.TXT'
    $duplicateCaught = $false
    try { Add-ReleaseTargetClaim -Targets $targets -RelativePath 'skill/file.txt' } catch { $duplicateCaught = $true }
    Assert-Check $duplicateCaught 'Case-insensitive duplicate target must be rejected.'
    foreach ($badPath in @('../escape.txt', '/absolute.txt', 'C:\absolute.txt', 'a//b.txt', 'a/./b.txt', 'a\..\b.txt')) {
        $badCaught = $false
        try { ConvertTo-ReleaseRelativePath $badPath | Out-Null } catch { $badCaught = $true }
        Assert-Check $badCaught "Abnormal path must be rejected: $badPath"
    }

    $left = Join-Path $workRoot 'tree-left'
    $right = Join-Path $workRoot 'tree-right'
    Reset-Directory $left
    Reset-Directory $right
    Write-TestFile (Join-Path $left 'SKILL.md') ('line1' + $lf + 'line2' + $lf) $false
    Write-TestFile (Join-Path $right 'SKILL.md') ('line1' + $crlf + 'line2' + $crlf) $true
    $r = Invoke-Sync @('-LeftRoot', $left, '-RightRoot', $right)
    Assert-Check ($r.ExitCode -eq 1 -and $r.Text -match 'EOL-ONLY') 'Tree mode must fail raw EOL/BOM-only changes by default.'
    $r = Invoke-Sync @('-LeftRoot', $left, '-RightRoot', $right, '-IgnoreEolOnly')
    Assert-Check ($r.ExitCode -eq 0 -and $r.Text -match 'RESULT: PASS') ('Tree mode -IgnoreEolOnly must retain EOL tolerance. exit=' + $r.ExitCode + ' output=' + $r.Text)
    Write-TestFile (Join-Path $right 'SKILL.md') ('line1' + $crlf + 'changed' + $crlf) $true
    $r = Invoke-Sync @('-LeftRoot', $left, '-RightRoot', $right, '-IgnoreEolOnly')
    Assert-Check ($r.ExitCode -eq 1 -and $r.Text -match 'CONTENT') 'Tree mode must reject content changes.'
    Write-TestFile (Join-Path $right 'SKILL.md') ('line1' + $lf + 'line2' + $lf) $false
    Write-TestFile (Join-Path $left 'left-only.txt') 'left'
    $r = Invoke-Sync @('-LeftRoot', $left, '-RightRoot', $right)
    Assert-Check ($r.ExitCode -eq 1 -and $r.Text -match 'ONLY-LEFT') 'Tree mode must reject only-left files.'
    Remove-Item -LiteralPath (Join-Path $left 'left-only.txt') -Force
    Write-TestFile (Join-Path $right 'extra.txt') 'extra'
    $r = Invoke-Sync @('-LeftRoot', $left, '-RightRoot', $right)
    Assert-Check ($r.ExitCode -eq 1 -and $r.Text -match 'ONLY-RIGHT') 'Tree mode must reject only-right files.'

    $manifestRoot = Join-Path $workRoot 'manifest-root'
    Reset-Directory $manifestRoot
    Write-TestFile (Join-Path $manifestRoot 'SKILL.md') ('line1' + $lf + 'line2' + $lf) $false
    Write-TestFile (Join-Path $manifestRoot 'scripts\run.ps1') ("Write-Output 'ok'" + $lf) $false
    Write-TestFile (Join-Path $manifestRoot 'LICENSE') ("license" + $lf) $false
    Write-TestFile (Join-Path $manifestRoot 'nested\data.json') '{}' $false
    $manifest = Join-Path $workRoot 'expected.csv'
    Write-ReleaseExpectedManifest -Root $manifestRoot -Path $manifest
    $r = Invoke-Sync @('-RightRoot', $manifestRoot, '-ExpectedManifest', $manifest)
    Assert-Check ($r.ExitCode -eq 0 -and $r.Text -match 'RESULT: PASS') 'Manifest mode must accept an exact tree.'
    $runtime = Join-Path $manifestRoot 'scripts\run.ps1'
    $savedRuntime = [IO.File]::ReadAllBytes($runtime)
    Remove-Item -LiteralPath $runtime -Force
    $r = Invoke-Sync @('-RightRoot', $manifestRoot, '-ExpectedManifest', $manifest)
    Assert-Check ($r.ExitCode -eq 1 -and $r.Text -match 'ONLY-EXPECTED') 'Manifest mode must reject a missing runtime file.'
    [IO.File]::WriteAllBytes($runtime, $savedRuntime)
    [IO.File]::WriteAllText($runtime, ("Write-Output 'ok'" + $crlf), $utf8NoBom)
    $r = Invoke-Sync @('-RightRoot', $manifestRoot, '-ExpectedManifest', $manifest)
    Assert-Check ($r.ExitCode -eq 1 -and ($r.Text -match 'LENGTH-MISMATCH|SHA256-MISMATCH')) 'Manifest mode must reject EOL/content modification.'
    [IO.File]::WriteAllBytes($runtime, $savedRuntime)
    Write-TestFile (Join-Path $manifestRoot 'extra.txt') 'extra'
    $r = Invoke-Sync @('-RightRoot', $manifestRoot, '-ExpectedManifest', $manifest)
    Assert-Check ($r.ExitCode -eq 1 -and $r.Text -match 'ONLY-ACTUAL') 'Manifest mode must reject an extra file.'
    Remove-Item -LiteralPath (Join-Path $manifestRoot 'extra.txt') -Force
    Write-TestFile (Join-Path $manifestRoot 'tests\run-injected.ps1') 'injected'
    $r = Invoke-Sync @('-RightRoot', $manifestRoot, '-ExpectedManifest', $manifest)
    Assert-Check ($r.ExitCode -eq 1 -and $r.Text -match 'ONLY-ACTUAL') 'Manifest mode must reject a test file injected into a user tree.'
    Remove-Item -LiteralPath (Join-Path $manifestRoot 'tests') -Recurse -Force

    $sampleHash = ('A' * 64)
    $badManifest = Join-Path $workRoot 'bad-manifest.csv'
    Write-ManifestRows $badManifest @(
        '"RelativePath","Length","Sha256"',
        ('"SKILL.md",6,"' + $sampleHash + '"'),
        ('"skill.md",6,"' + $sampleHash + '"')
    )
    $r = Invoke-Sync @('-RightRoot', $manifestRoot, '-ExpectedManifest', $badManifest)
    Assert-Check ($r.ExitCode -eq 2 -and $r.Text -match '重复路径') 'Manifest mode must reject duplicate case-insensitive paths.'
    Write-ManifestRows $badManifest @(
        '"RelativePath","Length","Sha256"',
        ('"../escape.txt",6,"' + $sampleHash + '"')
    )
    $r = Invoke-Sync @('-RightRoot', $manifestRoot, '-ExpectedManifest', $badManifest)
    Assert-Check ($r.ExitCode -eq 2 -and $r.Text -match '异常路径') 'Manifest mode must reject traversal paths.'

    if (-not [string]::IsNullOrWhiteSpace($ReleaseOutputRoot)) {
        $ReleaseOutputRoot = (Resolve-Path -LiteralPath $ReleaseOutputRoot).ProviderPath
        $zipInstaller = @(Get-ChildItem -LiteralPath $ReleaseOutputRoot -Recurse -File -Filter '*-installer.zip' | Where-Object { $_.Directory.Name -match '^2\.' } | Sort-Object FullName | Select-Object -First 1)
        $zipManual = @(Get-ChildItem -LiteralPath $ReleaseOutputRoot -Recurse -File -Filter '*-manual.zip' | Where-Object { $_.Directory.Name -match '^2\.' } | Sort-Object FullName | Select-Object -First 1)
        $zipPortable = @(Get-ChildItem -LiteralPath $ReleaseOutputRoot -Recurse -File -Filter 'pc-hardware-portable-*.zip' | Where-Object { $_.Directory.Name -match '^2\.' } | Sort-Object FullName | Select-Object -First 1)
        $zipDsh = @(Get-ChildItem -LiteralPath $ReleaseOutputRoot -Recurse -File -Filter 'pc-hardware-workbench-deepseek-harness-*.zip' | Where-Object { $_.Directory.Name -match '^2\.' } | Sort-Object FullName | Select-Object -First 1)
        Assert-Check ($zipInstaller.Count -eq 1 -and $zipManual.Count -eq 1 -and $zipPortable.Count -eq 1 -and $zipDsh.Count -eq 1) 'Expected exactly one test ZIP per channel.'
        if ($zipInstaller.Count -eq 1 -and $zipManual.Count -eq 1 -and $zipPortable.Count -eq 1 -and $zipDsh.Count -eq 1) {
            $expandedInstaller = Join-Path $workRoot 'expanded-installer'
            $expandedManual = Join-Path $workRoot 'expanded-manual'
            $expandedPortable = Join-Path $workRoot 'expanded-portable'
            $expandedDsh = Join-Path $workRoot 'expanded-dsh'
            $mInstaller = @(Get-ChildItem -LiteralPath $ReleaseOutputRoot -Recurse -File -Filter 'expected-installer.csv' | Select-Object -First 1)
            $mManual = @(Get-ChildItem -LiteralPath $ReleaseOutputRoot -Recurse -File -Filter 'expected-manual.csv' | Select-Object -First 1)
            $mPortable = @(Get-ChildItem -LiteralPath $ReleaseOutputRoot -Recurse -File -Filter 'expected-portable.csv' | Select-Object -First 1)
            $mDsh = @(Get-ChildItem -LiteralPath $ReleaseOutputRoot -Recurse -File -Filter 'expected-dsh.csv' | Select-Object -First 1)
            Assert-Check ($mInstaller.Count -eq 1 -and $mManual.Count -eq 1 -and $mPortable.Count -eq 1 -and $mDsh.Count -eq 1) 'Expected manifest was not unique for every package.'
            if ($mInstaller.Count -eq 1 -and $mManual.Count -eq 1 -and $mPortable.Count -eq 1 -and $mDsh.Count -eq 1) {
                $countInstaller = @(Import-Csv -LiteralPath $mInstaller[0].FullName).Count
                $countManual = @(Import-Csv -LiteralPath $mManual[0].FullName).Count
                $countPortable = @(Import-Csv -LiteralPath $mPortable[0].FullName).Count
                $countDsh = @(Import-Csv -LiteralPath $mDsh[0].FullName).Count
                Assert-ZipEntries $zipInstaller[0].FullName $expandedInstaller $countInstaller
                Assert-ZipEntries $zipManual[0].FullName $expandedManual $countManual
                Assert-ZipEntries $zipPortable[0].FullName $expandedPortable $countPortable
                Assert-ZipEntries $zipDsh[0].FullName $expandedDsh $countDsh
                foreach ($pair in @(
                    @{ Root = $expandedInstaller; Manifest = $mInstaller[0].FullName },
                    @{ Root = $expandedManual; Manifest = $mManual[0].FullName },
                    @{ Root = $expandedPortable; Manifest = $mPortable[0].FullName },
                    @{ Root = $expandedDsh; Manifest = $mDsh[0].FullName }
                )) {
                    $r = Invoke-Sync @('-RightRoot', $pair.Root, '-ExpectedManifest', $pair.Manifest)
                    Assert-Check ($r.ExitCode -eq 0 -and $r.Text -match 'RESULT: PASS') "Actual ZIP expansion failed manifest sync: $($pair.Root)"
                    Assert-ReleaseDocumentLinks -Root $pair.Root
                }

                $mapInstaller = Get-ReleaseTreeFileMap $expandedInstaller
                $mapManual = Get-ReleaseTreeFileMap $expandedManual
                $mapPortable = Get-ReleaseTreeFileMap $expandedPortable
                $mapDsh = Get-ReleaseTreeFileMap $expandedDsh
                $topInstaller = @($mapInstaller.Keys)[0].Split('/')[0]
                $topManual = @($mapManual.Keys)[0].Split('/')[0]
                $topPortable = @($mapPortable.Keys)[0].Split('/')[0]
                $topDsh = @($mapDsh.Keys)[0].Split('/')[0]
                $installerInfo = Assert-ManifestFileAgainstExpansion $expandedInstaller $topInstaller (Join-Path $expandedInstaller ($topInstaller + '\BUILD-INFO.json'))
                $portableInfo = Assert-ManifestFileAgainstExpansion $expandedPortable $topPortable (Join-Path $expandedPortable ($topPortable + '\BUILD-INFO.json'))
                $dshInfo = Assert-ManifestFileAgainstExpansion $expandedDsh $topDsh (Join-Path $expandedDsh ($topDsh + '\BUILD-INFO.json'))

                $trackedSkill = @(& git -C $RepositoryRoot -c core.quotepath=false ls-files -- 'skill/pc-hardware-workbench')
                $expectedSkillRel = @($trackedSkill | ForEach-Object { $_.Substring('skill/pc-hardware-workbench/'.Length) } | Where-Object { -not (Test-ReleaseSkillExcludedPath $_) })
                $expectedPortableRel = @(& git -C $RepositoryRoot -c core.quotepath=false ls-files -- 'portable' | ForEach-Object { $_.Substring('portable/'.Length) })
                $expectedAdapterRel = @(& git -C $RepositoryRoot -c core.quotepath=false ls-files -- 'adapters/dsh' | ForEach-Object { $_.Substring('adapters/dsh/'.Length) })
                Assert-Check ($trackedSkill.Count -gt $expectedSkillRel.Count) 'Full development tree tests must remain tracked and excluded from packages.'
                Assert-Check (Test-Path -LiteralPath (Join-Path $RepositoryRoot 'skill\pc-hardware-workbench\tests\run-all-tests.ps1') -PathType Leaf) 'Full repository test runner must remain present.'

                foreach ($item in @(
                    @{ Root = $expandedInstaller; Top = $topInstaller; Prefix = $topInstaller + '/pc-hardware-workbench/'; Extra = @() },
                    @{ Root = $expandedManual; Top = $topManual; Prefix = $topManual + '/'; Extra = @('LICENSE') },
                    @{ Root = $expandedDsh; Top = $topDsh; Prefix = $topDsh + '/skill/pc-hardware-workbench/'; Extra = @() }
                )) {
                    $map = Get-ReleaseTreeFileMap $item.Root
                    foreach ($relative in $expectedSkillRel) {
                        Assert-Check ($map.ContainsKey($item.Prefix + $relative)) "Required Skill file missing from package: $($item.Prefix + $relative)"
                    }
                    $inside = @($map.Keys | Where-Object { $_.StartsWith($item.Prefix, [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object { $_.Substring($item.Prefix.Length) })
                    Assert-Check ($inside.Count -eq ($expectedSkillRel.Count + $item.Extra.Count)) "Unexpected file count under packaged Skill root: $($item.Root)"
                    foreach ($insideFile in $inside) {
                        if ($expectedSkillRel -notcontains $insideFile) {
                            Assert-Check ($item.Extra -contains $insideFile) "Unexpected extra file under packaged Skill root: $insideFile"
                        }
                    }
                    foreach ($key in $map.Keys) {
                        Assert-Check ($key -notmatch '(?:^|/)pc-hardware-workbench/tests/') "Test path leaked into Skill package: $key"
                    }
                }
                foreach ($relative in $expectedPortableRel) {
                    Assert-Check ($mapPortable.ContainsKey($topPortable + '/' + $relative)) "Required Portable file missing: $relative"
                }
                foreach ($relative in $expectedAdapterRel) {
                    Assert-Check ($mapDsh.ContainsKey($topDsh + '/' + $relative)) "Required DSH adapter file missing: $relative"
                }
                Assert-Check ($mapManual.ContainsKey($topManual + '/LICENSE')) 'Manual package is missing root LICENSE.'
                Assert-Check ($mapPortable.ContainsKey($topPortable + '/LICENSE')) 'Portable package is missing root LICENSE.'
                Assert-Check ($mapDsh.ContainsKey($topDsh + '/LICENSE')) 'DSH package is missing root LICENSE.'
                Assert-Check (-not $mapInstaller.ContainsKey($topInstaller + '/CONTRIBUTING.md')) 'CONTRIBUTING.md leaked into Installer.'
                Assert-Check (-not $mapInstaller.ContainsKey($topInstaller + '/docs/skill-evolution/assets/orrery-preview.png')) 'orrery-preview.png leaked into Installer.'
                foreach ($requiredInstaller in @('README.md', 'KNOWN-ISSUES.md', 'TEST-REPORT.md', 'SECURITY.md', 'CHANGELOG.md', 'docs/architecture.md', 'docs/testing.md', 'adapters/dsh/README.md', 'docs/skill-evolution/assets/pchw-start-desktop.png', 'docs/skill-evolution/assets/pchw-result-desktop.png')) {
                    Assert-Check ($mapInstaller.ContainsKey($topInstaller + '/' + $requiredInstaller)) "Required Installer document missing: $requiredInstaller"
                }
                Assert-Check (@($mapInstaller.Keys | Where-Object { $_ -match ('^' + [regex]::Escape($topInstaller) + '/docs/releases/.+\.md$') }).Count -ge 1) 'Installer is missing its release note.'
                Assert-Check ([int]$installerInfo.SkillFiles -eq $expectedSkillRel.Count) 'Installer BUILD-INFO SkillFiles count is wrong.'
                Assert-Check ([int]$portableInfo.PortableFiles -eq ($expectedPortableRel.Count + 1)) 'Portable BUILD-INFO PortableFiles count is wrong.'
                Assert-Check ([int]$dshInfo.SkillFiles -eq $expectedSkillRel.Count) 'DSH BUILD-INFO SkillFiles count is wrong.'
                Assert-Check ([int]$dshInfo.AdapterFiles -eq $expectedAdapterRel.Count) 'DSH BUILD-INFO AdapterFiles count is wrong.'

                $repoArchitecture = [IO.File]::ReadAllText((Join-Path $RepositoryRoot 'docs\architecture.md'), [Text.Encoding]::UTF8)
                $pkgArchitecture = [IO.File]::ReadAllText((Join-Path $expandedInstaller ($topInstaller + '\docs\architecture.md')), [Text.Encoding]::UTF8)
                Assert-Check ($repoArchitecture.Contains('../skill/pc-hardware-workbench/')) 'Repository architecture links should remain repo-layout paths.'
                Assert-Check ($pkgArchitecture.Contains('../pc-hardware-workbench/') -and -not $pkgArchitecture.Contains('../skill/pc-hardware-workbench/')) 'Installer architecture links were not adapted to the packaged layout.'
                $probeImage = Join-Path $expandedInstaller ($topInstaller + '\docs\skill-evolution\assets\pchw-start-desktop.png')
                $hiddenImage = $probeImage + '.link-probe-hidden'
                Move-Item -LiteralPath $probeImage -Destination $hiddenImage
                $missingLinkFailed = $false
                try { Assert-ReleaseDocumentLinks -Root $expandedInstaller } catch { $missingLinkFailed = $true }
                Assert-Check $missingLinkFailed 'Release link checker must reject a missing packaged README image.'
                Move-Item -LiteralPath $hiddenImage -Destination $probeImage
            }
        }
    }
}
finally {
    if (Test-Path -LiteralPath $workRoot) {
        Remove-Item -LiteralPath $workRoot -Recurse -Force
    }
}

if ($failures.Count -gt 0) {
    Write-Host ('Release payload tests: FAIL ({0} checks, {1} failures)' -f $checks, $failures.Count) -ForegroundColor Red
    exit 1
}
Write-Host ('Release payload tests: PASS ({0} checks)' -f $checks) -ForegroundColor Green
exit 0
