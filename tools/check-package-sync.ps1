<#
.SYNOPSIS
    比较两棵 Skill 树，或按构建期预期清单验证完整发行目录。

.DESCRIPTION
    默认 TreeCompare 模式保留原有完整树比较：
      1) 原始字节完全一致          -> SAME
      2) 去 BOM / CRLF 归一化后一致 -> EOL-ONLY（可忽略）
      3) 其他差异 / onlyLeft / onlyRight -> FAIL

    ManifestCompare 模式按 CSV RelativePath,Length,Sha256 逐项验证真实解包树：
      - 精确检查文件集合、每个文件长度与原始 SHA-256；
      - 缺少、额外、长度、哈希或重复/异常路径均失败；
      - 不提供忽略差异或仅检查计数的开关。
#>
[CmdletBinding(DefaultParameterSetName = 'TreeCompare')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'TreeCompare')]
    [string]$LeftRoot,

    [Parameter(Mandatory = $true)]
    [string]$RightRoot,

    [Parameter(Mandatory = $true, ParameterSetName = 'ManifestCompare')]
    [string]$ExpectedManifest,

    [Parameter(ParameterSetName = 'TreeCompare')]
    [switch]$IgnoreEolOnly,

    [Parameter(ParameterSetName = 'TreeCompare')]
    [switch]$IgnoreTrailingWhitespace
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'release-payload.ps1')

function Resolve-Root([string]$Path, [string]$Name) {
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        Write-Host ("[{0}] 目录不存在: {1}" -f $Name, $Path) -ForegroundColor Red
        exit 2
    }
    return (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\')
}

if ($PSCmdlet.ParameterSetName -eq 'ManifestCompare') {
    $right = Resolve-Root $RightRoot 'right'
    if (-not (Test-Path -LiteralPath $ExpectedManifest -PathType Leaf)) {
        Write-Host ("[expected] 清单不存在: {0}" -f $ExpectedManifest) -ForegroundColor Red
        exit 2
    }
    try {
        $expectedRows = @(Import-Csv -LiteralPath $ExpectedManifest -Encoding UTF8)
    }
    catch {
        Write-Host ("[expected] 清单无法读取: {0}" -f $_.Exception.Message) -ForegroundColor Red
        exit 2
    }
    if ($expectedRows.Count -eq 0) {
        Write-Host '[expected] 清单为空。' -ForegroundColor Red
        exit 2
    }
    $expected = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::OrdinalIgnoreCase)
    $manifestErrors = New-Object 'System.Collections.Generic.List[string]'
    foreach ($row in $expectedRows) {
        $names = @($row.PSObject.Properties.Name)
        foreach ($required in @('RelativePath', 'Length', 'Sha256')) {
            if ($names -notcontains $required) {
                $manifestErrors.Add("清单缺少列: $required") | Out-Null
            }
        }
        if ($manifestErrors.Count -gt 0) {
            continue
        }
        try {
            $relative = ConvertTo-ReleaseRelativePath ([string]$row.RelativePath)
        }
        catch {
            $manifestErrors.Add("异常路径: $($row.RelativePath)") | Out-Null
            continue
        }
        if ($expected.ContainsKey($relative)) {
            $manifestErrors.Add("重复路径（忽略大小写）: $relative") | Out-Null
            continue
        }
        $length = [int64]0
        if (-not [int64]::TryParse([string]$row.Length, [ref]$length) -or $length -lt 0) {
            $manifestErrors.Add("无效长度: $relative") | Out-Null
            continue
        }
        if ([string]$row.Sha256 -notmatch '^[0-9A-Fa-f]{64}$') {
            $manifestErrors.Add("无效 SHA-256: $relative") | Out-Null
            continue
        }
        $expected.Add($relative, [pscustomobject]@{
            RelativePath = $relative
            Length = $length
            Sha256 = ([string]$row.Sha256).ToUpperInvariant()
        })
    }
    if ($manifestErrors.Count -gt 0) {
        Write-Host "Manifest compare: FAIL (expected manifest)" -ForegroundColor Red
        foreach ($errorMessage in $manifestErrors) {
            Write-Host ("- " + $errorMessage) -ForegroundColor Red
        }
        exit 2
    }
    try {
        $actual = Get-ReleaseTreeFileMap $right
    }
    catch {
        Write-Host ("[right] 目录无法验证: {0}" -f $_.Exception.Message) -ForegroundColor Red
        exit 2
    }

    $onlyExpected = New-Object 'System.Collections.Generic.List[string]'
    $onlyActual = New-Object 'System.Collections.Generic.List[string]'
    $lengthMismatch = New-Object 'System.Collections.Generic.List[string]'
    $hashMismatch = New-Object 'System.Collections.Generic.List[string]'
    $matched = 0
    foreach ($relative in @($expected.Keys | Sort-Object -CaseSensitive)) {
        if (-not $actual.ContainsKey($relative)) {
            $onlyExpected.Add($relative) | Out-Null
            continue
        }
        $expectedRow = $expected[$relative]
        $actualPath = [string]$actual[$relative]
        $actualLength = (Get-Item -LiteralPath $actualPath).Length
        if ($actualLength -ne $expectedRow.Length) {
            $lengthMismatch.Add(("{0} (expected={1}, actual={2})" -f $relative, $expectedRow.Length, $actualLength)) | Out-Null
            continue
        }
        $actualHash = (Get-FileHash -LiteralPath $actualPath -Algorithm SHA256).Hash.ToUpperInvariant()
        if ($actualHash -cne $expectedRow.Sha256) {
            $hashMismatch.Add(("{0} (expected={1}, actual={2})" -f $relative, $expectedRow.Sha256, $actualHash)) | Out-Null
            continue
        }
        $matched++
    }
    foreach ($relative in @($actual.Keys | Sort-Object -CaseSensitive)) {
        if (-not $expected.ContainsKey($relative)) {
            $onlyActual.Add($relative) | Out-Null
        }
    }

    Write-Host ''
    Write-Host ('right : ' + $right)
    Write-Host ('manifest: ' + (Resolve-Path -LiteralPath $ExpectedManifest).ProviderPath)
    Write-Host ('files: expected={0} actual={1} matched={2} only-expected={3} only-actual={4} length-mismatch={5} sha256-mismatch={6}' -f `
        $expected.Count, $actual.Count, $matched, $onlyExpected.Count, $onlyActual.Count, $lengthMismatch.Count, $hashMismatch.Count)
    foreach ($label in @('ONLY-EXPECTED', 'ONLY-ACTUAL', 'LENGTH-MISMATCH', 'SHA256-MISMATCH')) {
        $values = @(switch ($label) {
            'ONLY-EXPECTED' { $onlyExpected }
            'ONLY-ACTUAL' { $onlyActual }
            'LENGTH-MISMATCH' { $lengthMismatch }
            default { $hashMismatch }
        })
        if ($values.Count -gt 0) {
            Write-Host ("[{0}]" -f $label) -ForegroundColor Red
            foreach ($value in $values) {
                Write-Host ('  - ' + $value) -ForegroundColor Red
            }
        }
    }
    $failing = (
        $onlyExpected.Count -gt 0 -or
        $onlyActual.Count -gt 0 -or
        $lengthMismatch.Count -gt 0 -or
        $hashMismatch.Count -gt 0
    )
    if ($failing) {
        Write-Host ''
        Write-Host 'RESULT: FAIL' -ForegroundColor Red
        exit 1
    }
    Write-Host ''
    Write-Host 'RESULT: PASS' -ForegroundColor Green
    exit 0
}

function Read-NormalizedText([string]$FullPath) {
    $bytes = [System.IO.File]::ReadAllBytes($FullPath)
    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    $text = $text -replace "`r`n", "`n"
    $text = $text -replace "`r", "`n"
    if ($script:IgnoreTrailingWhitespace) {
        $text = ($text -split "`n" | ForEach-Object { $_.TrimEnd() }) -join "`n"
    }
    return $text.TrimEnd("`n")
}

function Get-RelativeFiles([string]$Root) {
    $map = @{}
    Get-ChildItem -LiteralPath $Root -Recurse -File -Force | ForEach-Object {
        $rel = $_.FullName.Substring($Root.Length).TrimStart('\')
        $map[$rel] = $_.FullName
    }
    return $map
}

$left  = Resolve-Root $LeftRoot  'left'
$right = Resolve-Root $RightRoot 'right'

$leftFiles  = Get-RelativeFiles $left
$rightFiles = Get-RelativeFiles $right

$onlyLeft  = @($leftFiles.Keys  | Where-Object { -not $rightFiles.ContainsKey($_) } | Sort-Object)
$onlyRight = @($rightFiles.Keys | Where-Object { -not $leftFiles.ContainsKey($_) } | Sort-Object)

$eolOnly = New-Object System.Collections.ArrayList
$content = New-Object System.Collections.ArrayList
$same = 0

foreach ($rel in ($leftFiles.Keys | Sort-Object)) {
    if (-not $rightFiles.ContainsKey($rel)) { continue }
    $lf = $leftFiles[$rel]
    $rf = $rightFiles[$rel]

    $lb = [System.IO.File]::ReadAllBytes($lf)
    $rb = [System.IO.File]::ReadAllBytes($rf)
    $rawSame = ($lb.Length -eq $rb.Length)
    if ($rawSame) {
        for ($i = 0; $i -lt $lb.Length; $i++) { if ($lb[$i] -ne $rb[$i]) { $rawSame = $false; break } }
    }
    if ($rawSame) { $same++; continue }

    $lt = Read-NormalizedText $lf
    $rt = Read-NormalizedText $rf
    if ($lt -ceq $rt) { [void]$eolOnly.Add($rel); continue }

    $ll = $lt -split "`n"
    $rl = $rt -split "`n"
    $first = 0
    $min = [Math]::Min($ll.Count, $rl.Count)
    while ($first -lt $min -and $ll[$first] -ceq $rl[$first]) { $first++ }
    [void]$content.Add([pscustomobject]@{
        Path     = $rel
        Line     = $first + 1
        LeftLen  = $ll.Count
        RightLen = $rl.Count
        LeftText = if ($first -lt $ll.Count) { $ll[$first] } else { '<EOF>' }
        RightText= if ($first -lt $rl.Count) { $rl[$first] } else { '<EOF>' }
    })
}

Write-Host ''
Write-Host ('left : ' + $left)
Write-Host ('right: ' + $right)
Write-Host ('files: left={0} right={1} same={2} eol-only={3} content={4} only-left={5} only-right={6}' -f `
    $leftFiles.Count, $rightFiles.Count, $same, $eolOnly.Count, $content.Count, $onlyLeft.Count, $onlyRight.Count)
Write-Host ''

if ($onlyLeft.Count -gt 0) {
    Write-Host '[ONLY-LEFT]' -ForegroundColor Yellow
    $onlyLeft | ForEach-Object { Write-Host ('  - ' + $_) }
}
if ($onlyRight.Count -gt 0) {
    Write-Host '[ONLY-RIGHT]' -ForegroundColor Yellow
    $onlyRight | ForEach-Object { Write-Host ('  + ' + $_) }
}
if ($eolOnly.Count -gt 0) {
    Write-Host '[EOL-ONLY] 仅换行符/BOM 不同，运行时等价' -ForegroundColor DarkGray
    $eolOnly | ForEach-Object { Write-Host ('  ~ ' + $_) -ForegroundColor DarkGray }
}
if ($content.Count -gt 0) {
    Write-Host '[CONTENT] 真实内容差异' -ForegroundColor Red
    foreach ($d in $content) {
        Write-Host ('  ! {0} (line {1}, left={2} lines, right={3} lines)' -f $d.Path, $d.Line, $d.LeftLen, $d.RightLen) -ForegroundColor Red
        Write-Host ('      left : ' + $d.LeftText) -ForegroundColor Red
        Write-Host ('      right: ' + $d.RightText) -ForegroundColor Red
    }
}

$failing = ($content.Count -gt 0) -or ($onlyLeft.Count -gt 0) -or ($onlyRight.Count -gt 0) -or ((-not $IgnoreEolOnly) -and ($eolOnly.Count -gt 0))
if ($failing) {
    Write-Host ''
    Write-Host 'RESULT: FAIL' -ForegroundColor Red
    exit 1
}
Write-Host ''
Write-Host 'RESULT: PASS' -ForegroundColor Green
exit 0
