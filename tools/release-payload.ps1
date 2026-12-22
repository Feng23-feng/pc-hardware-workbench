Set-StrictMode -Version 2.0

function ConvertTo-ReleaseRelativePath {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        throw "Release relative path is empty."
    }
    $normalized = $Path.Replace('\', '/')
    if ($normalized.StartsWith("/") -or $normalized -match '^[A-Za-z]:') {
        throw "Release relative path must stay below its package root: $Path"
    }
    foreach ($segment in $normalized.Split('/')) {
        if (
            [string]::IsNullOrEmpty($segment) -or
            $segment -eq "." -or
            $segment -eq ".." -or
            $segment.IndexOfAny([char[]]@(':', '*', '?', '"', '<', '>', '|')) -ge 0
        ) {
            throw "Release relative path contains an invalid segment: $Path"
        }
    }
    return $normalized
}

function Test-ReleaseSkillExcludedPath {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$SkillRelativePath)

    $normalized = ConvertTo-ReleaseRelativePath $SkillRelativePath
    return $normalized.StartsWith(
        "tests/",
        [StringComparison]::OrdinalIgnoreCase
    )
}

function Test-ReleaseInstallerExcludedPath {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$RepositoryRelativePath)

    $normalized = ConvertTo-ReleaseRelativePath $RepositoryRelativePath
    $exact = @(
        "CONTRIBUTING.md",
        "docs/skill-evolution/assets/orrery-preview.png"
    )
    foreach ($item in $exact) {
        if ($normalized.Equals($item, [StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Add-ReleaseTargetClaim {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$Targets,
        [Parameter(Mandatory = $true)][string]$RelativePath
    )

    $normalized = ConvertTo-ReleaseRelativePath $RelativePath
    if (-not $Targets.Add($normalized)) {
        throw "Duplicate release target path: $normalized"
    }
}

function Get-ReleaseTreeFileMap {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root)

    $resolved = (Resolve-Path -LiteralPath $Root).ProviderPath.TrimEnd('\')
    if (-not (Test-Path -LiteralPath $resolved -PathType Container)) {
        throw "Release tree root is not a directory: $Root"
    }
    $map = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::OrdinalIgnoreCase)
    $pending = New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($resolved)
    while ($pending.Count -gt 0) {
        $directory = $pending.Pop()
        foreach ($entry in @(Get-ChildItem -LiteralPath $directory -Force)) {
            if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "Reparse point is not allowed in a release tree: $($entry.FullName)"
            }
            if ($entry.PSIsContainer) {
                $pending.Push($entry.FullName)
                continue
            }
            $relative = $entry.FullName.Substring($resolved.Length).TrimStart('\').Replace('\', '/')
            $relative = ConvertTo-ReleaseRelativePath $relative
            if ($map.ContainsKey($relative)) {
                throw "Case-colliding release paths: $relative"
            }
            $map.Add($relative, $entry.FullName)
        }
    }
    return ,$map
}

function Get-ReleaseSourceBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [string]$SourceTransform = ""
    )

    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) {
        throw "Expected release source is missing: $SourcePath"
    }
    $bytes = [IO.File]::ReadAllBytes($SourcePath)
    if ([string]::IsNullOrWhiteSpace($SourceTransform)) {
        return ,$bytes
    }
    if ($SourceTransform -ceq 'installer-skill-root-link') {
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        $rewritten = $text.Replace('../skill/pc-hardware-workbench/', '../pc-hardware-workbench/')
        if ($rewritten -ceq $text) {
            throw "Configured release source transform made no change: $SourcePath"
        }
        return ,(New-Object Text.UTF8Encoding($false)).GetBytes($rewritten)
    }
    throw "Unknown release source transform: $SourceTransform"
}

function Get-ReleaseBytesSha256 {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][byte[]]$Bytes)

    $algorithm = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($algorithm.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $algorithm.Dispose()
    }
}

function Assert-ReleaseStagingMatchesSources {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Sources
    )

    $expected = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($source in $Sources) {
        $relative = ConvertTo-ReleaseRelativePath ([string]$source.RelativePath)
        if ($expected.ContainsKey($relative)) {
            throw "Duplicate expected source target: $relative"
        }
        if (-not (Test-Path -LiteralPath ([string]$source.SourcePath) -PathType Leaf)) {
            throw "Expected release source is missing: $($source.SourcePath)"
        }
        $expected.Add($relative, $source)
    }

    $actual = Get-ReleaseTreeFileMap $Root
    $failures = New-Object 'System.Collections.Generic.List[string]'
    $rootFull = (Resolve-Path -LiteralPath $Root).ProviderPath.TrimEnd('\')
    foreach ($relative in @($expected.Keys | Sort-Object)) {
        if (-not $actual.ContainsKey($relative)) {
            $failures.Add("missing source target: $relative") | Out-Null
            continue
        }
        $sourceEntry = $expected[$relative]
        $sourcePath = [string]$sourceEntry.SourcePath
        $transform = ""
        if (@($sourceEntry.PSObject.Properties.Name) -contains 'SourceTransform') {
            $transform = [string]$sourceEntry.SourceTransform
        }
        $sourceBytes = Get-ReleaseSourceBytes -SourcePath $sourcePath -SourceTransform $transform
        $targetPath = [string]$actual[$relative]
        $targetLength = (Get-Item -LiteralPath $targetPath).Length
        if ($sourceBytes.Length -ne $targetLength) {
            $failures.Add("length mismatch: $relative") | Out-Null
            continue
        }
        $sourceHash = Get-ReleaseBytesSha256 -Bytes $sourceBytes
        $targetHash = (Get-FileHash -LiteralPath $targetPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($sourceHash -cne $targetHash) {
            $failures.Add("content mismatch: $relative") | Out-Null
        }
    }
    foreach ($relative in @($actual.Keys | Sort-Object)) {
        if (-not $expected.ContainsKey($relative)) {
            $failures.Add("unexpected staged file: $relative") | Out-Null
        }
    }
    if ($failures.Count -gt 0) {
        throw ("Release staging source set mismatch:" + [Environment]::NewLine + (($failures | ForEach-Object { "- $_" }) -join [Environment]::NewLine))
    }
    Write-Verbose ("Release source staging: PASS ({0} files)" -f $expected.Count)
}

function Write-ReleaseExpectedManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $map = Get-ReleaseTreeFileMap $Root
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add('"RelativePath","Length","Sha256"') | Out-Null
    foreach ($relative in @($map.Keys | Sort-Object -CaseSensitive)) {
        $fullPath = [string]$map[$relative]
        $length = (Get-Item -LiteralPath $fullPath).Length
        $hash = (Get-FileHash -LiteralPath $fullPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $quoted = $relative.Replace('"', '""')
        $lines.Add(('"{0}",{1},"{2}"' -f $quoted, $length, $hash)) | Out-Null
    }
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    [IO.File]::WriteAllLines($Path, $lines.ToArray(), $utf8NoBom)
}

function Get-ReleaseMarkdownLinkTargets {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Text)

    $scrubbed = [regex]::Replace($Text, '(?s)```.*?```', ' ')
    $scrubbed = [regex]::Replace($scrubbed, '`[^`\r\n]*`', ' ')
    $matches = [regex]::Matches(
        $scrubbed,
        '!?\[[^\]]*\]\(([^)\s]+)(?:\s+[^)]*)?\)'
    )
    foreach ($match in $matches) {
        $match.Groups[1].Value
    }
    foreach ($match in [regex]::Matches($scrubbed, '(?i)(?:src|href)\s*=\s*["'']([^"'']+)["'']')) {
        $match.Groups[1].Value
    }
    foreach ($match in [regex]::Matches($scrubbed, '(?i)srcset\s*=\s*["'']([^"'']+)["'']')) {
        foreach ($candidate in $match.Groups[1].Value.Split(',')) {
            $token = ($candidate.Trim() -split '\s+', 2)[0]
            if (-not [string]::IsNullOrWhiteSpace($token)) {
                $token
            }
        }
    }
}

function Assert-ReleaseDocumentLinks {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root)

    $resolvedRoot = (Resolve-Path -LiteralPath $Root).ProviderPath.TrimEnd('\')
    $map = Get-ReleaseTreeFileMap $resolvedRoot
    $failures = New-Object 'System.Collections.Generic.List[string]'
    $checked = 0
    foreach ($relative in @($map.Keys | Sort-Object -CaseSensitive)) {
        if (-not $relative.EndsWith('.md', [StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        $sourcePath = [string]$map[$relative]
        $text = [IO.File]::ReadAllText($sourcePath, [Text.Encoding]::UTF8)
        foreach ($rawTarget in @(Get-ReleaseMarkdownLinkTargets $text)) {
            $target = $rawTarget.Trim().Trim('<', '>')
            if (
                [string]::IsNullOrWhiteSpace($target) -or
                $target.StartsWith("#") -or
                $target -match '^(?i)(?:https?|mailto|data|javascript):'
            ) {
                continue
            }
            $pathPart = ($target -split '[?#]', 2)[0]
            if ([string]::IsNullOrWhiteSpace($pathPart)) {
                continue
            }
            try {
                $pathPart = [Uri]::UnescapeDataString($pathPart).Replace('/', '\')
            }
            catch {
                $failures.Add("$relative -> $rawTarget (invalid URI escape)") | Out-Null
                continue
            }
            $candidate = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $sourcePath) $pathPart))
            $rootPrefix = $resolvedRoot + '\'
            if (
                -not $candidate.Equals($resolvedRoot, [StringComparison]::OrdinalIgnoreCase) -and
                -not $candidate.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)
            ) {
                $failures.Add("$relative -> $rawTarget (escapes package root)") | Out-Null
                continue
            }
            $checked++
            if (-not (Test-Path -LiteralPath $candidate)) {
                $failures.Add("$relative -> $rawTarget (missing local target)") | Out-Null
            }
        }
    }
    if ($failures.Count -gt 0) {
        throw ("Release document link check failed:" + [Environment]::NewLine + (($failures | ForEach-Object { "- $_" }) -join [Environment]::NewLine))
    }
    Write-Verbose ("Release document links: PASS ({0} local targets)" -f $checked)
}
