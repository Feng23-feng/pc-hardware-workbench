#Requires -Version 7.0
[CmdletBinding()]
param([Parameter(Mandatory)][string]$FileName)

# run-summary-v1 only. No free-form strings, paths or identifiers in stdout.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'local-path-safety.ps1')
    if ($FileName -notmatch '\A[a-zA-Z0-9_][a-zA-Z0-9_. -]{0,120}\.csv\z' -or
        $FileName -match '^(con|prn|aux|nul|com[0-9]|lpt[0-9]) *(\.|$)' -or
        (Get-Location).Provider.Name -ne 'FileSystem') { throw 'scope' }
    $path = Assert-LocalReadFilePath -Path $FileName
    # Reject reparse, offline and recall-on-access attributes before opening.
    $item = Get-Item -LiteralPath $path -Force
    if ($item.DirectoryName -ne (Get-Location).Path -or
        ([int]$item.Attributes -band 0x441400) -ne 0) { throw 'local only' }
    $stream = [IO.File]::Open($path,'Open','Read','Read')
    try {
        if ($stream.Length -lt 1 -or $stream.Length -gt 65536) { throw 'size' }
        $bytes = [byte[]]::new([int]$stream.Length)
        $pos = 0
        while ($pos -lt $bytes.Length) {
            $n = $stream.Read($bytes,$pos,$bytes.Length-$pos)
            if (!$n) { throw 'short input' }
            $pos += $n
        }
        if ($stream.ReadByte() -ne -1) { throw 'file grew' }
    } finally { $stream.Dispose() }

    $text = [Text.UTF8Encoding]::new($false,$true).GetString($bytes)
    if ($text[0] -eq [char]0xfeff) { $text = $text.Substring(1) }
    $lines = ($text -replace '\r?\n\z','') -split '\r?\n'
    if ($lines.Count -lt 2 -or $lines.Count -gt 201 -or $text -match '[^\x20-\x7e\r\n]') { throw 'layout' }
    $header = $lines[0].ToLowerInvariant().Split(',')
    $required = 'run','profile','scene','resolution','upscaling','frame_generation','seconds','avg_fps','avg_board_power_w'
    if ($header.Count -ne $required.Count) { throw 'schema' }
    foreach ($key in $required) { if ($key -notin $header) { throw 'schema' } }
    $seen = @{}
    $groups = [hashtable]::new([StringComparer]::Ordinal)
    $scenes = [hashtable]::new([StringComparer]::Ordinal)
    $records = foreach ($line in $lines[1..($lines.Count-1)]) {
        $fields = $line.Split(',')
        if ($fields.Count -ne $header.Count) { throw 'row' }
        $row = @{}
        for ($i=0; $i -lt $fields.Count; $i++) { $row[$header[$i]] = $fields[$i] }
        if ($row.run -notmatch '\A[1-9][0-9]{0,5}\z' -or $seen.ContainsKey($row.run) -or
            $row.profile -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_ -]{0,31}\z' -or
            $row.scene -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_ -]{0,47}\z' -or
            $row.resolution -notmatch '\A[1-9][0-9]{1,4}x[1-9][0-9]{1,4}\z' -or
            $row.upscaling -notmatch '\A(Off|Native|Quality|Balanced|Performance|Ultra Performance|Ultra Quality)\z' -or
            $row.frame_generation -notmatch '\A(On|Off)\z' -or
            $row.seconds -notmatch '\A[1-9][0-9]{0,5}\z') { throw 'condition' }
        $seen[$row.run] = $true
        foreach ($key in 'avg_fps','avg_board_power_w') {
            if ($row[$key] -notmatch '\A[0-9]{1,6}(\.[0-9]{1,9})?\z') { throw 'numeric' }
            $row[$key] = [double]::Parse($row[$key],[Globalization.CultureInfo]::InvariantCulture)
        }
        if ($row.avg_fps -gt 100000 -or $row.avg_board_power_w -gt 5000) { throw 'range' }
        if (!$groups.ContainsKey($row.profile)) { $groups[$row.profile] = 1 + $groups.Count }
        if (!$scenes.ContainsKey($row.scene)) { $scenes[$row.scene] = 1 + $scenes.Count }
        [pscustomobject]@{
            run = [int]$row.run
            group = $groups[$row.profile]
            profileAB = if ($row.profile -cmatch '\A[AB]\z') { $row.profile } else { $null }
            sceneId = $scenes[$row.scene]
            resolution = $row.resolution
            upscaling = $row.upscaling
            frame_generation = $row.frame_generation
            seconds = [int]$row.seconds
            avg_fps = $row.avg_fps
            avg_board_power_W = $row.avg_board_power_w
        }
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','') }
    finally { $sha.Dispose() }
    [pscustomobject]@{
        SchemaVersion = 'run-summary-v1'
        ReaderVersion = '1.0.0'
        SourceSha256 = $digest
        SourceBytes = $bytes.Length
        Rows = @($records)
    } | ConvertTo-Json -Compress -Depth 4
} catch {
    [Console]::Error.WriteLine('run-summary-v1 unavailable. Request minimal redacted values and units in chat. Do not retry with a raw reader.')
    exit 2
}
