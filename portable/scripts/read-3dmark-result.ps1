#Requires -Version 5.1
[CmdletBinding(PositionalBinding=$false)]
param(
    [Parameter(Position=0)]
    [AllowNull()]
    [AllowEmptyString()]
    [string]$Path = "",
    [string]$Directory = "",
    [string]$ModifiedDay = "",
    [string]$Start = "1",
    [string]$SelectId = "",
    [switch]$InspectDay,
    [string]$Project = '',
    [string]$Analysis = '',
    [string]$ScoreKey = '',
    [string]$AfterPath = '',
    [switch]$SameConditions,
    [string]$Upscaling = '',
    [string]$MinimumScore = '',
    [string]$RetainPercent = ''
)

# One local file or explicitly scoped directory discovery. No writes,
# extraction to disk, hardware inventory, telemetry parsing, or network access.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ReaderVersion = '1.1.0'
$script:SchemaVersion = '3dmark-run-summary-v1.0'
$script:MaxInputBytes = 4194304
$script:MaxArchiveEntries = 16
$script:MaxSingleUncompressedBytes = 8388608
$script:MaxTotalUncompressedBytes = 16777216
$script:MaxResultXmlBytes = 65536
$script:MaxArielleXmlBytes = 262144
$script:MaxCoreBytes = 327680
$script:MaxXmlCharacters = 262144
$script:MaxXmlElements = 4096
$script:MaxXmlDepth = 32
$script:MaxXmlAttributes = 16
$script:MaxXmlAttributeChars = 4096
$script:FailureKind = ''
$script:FailureCode = ''
$script:CumulativeCoreBytes = 0
$script:Conflicts = New-Object 'System.Collections.Generic.List[string]'
$script:LimitedReasons = New-Object 'System.Collections.Generic.List[string]'

function Stop-Safe {
    param(
        [Parameter(Mandatory=$true)][ValidateSet('reject','read','internal')][string]$Kind,
        [Parameter(Mandatory=$true)][string]$Code
    )
    $script:FailureKind = $Kind
    $script:FailureCode = $Code
    throw [System.InvalidOperationException]::new('pchw-safe-stop')
}

function Add-UniqueReason {
    param(
        [Parameter(Mandatory=$true)][object]$Collection,
        [Parameter(Mandatory=$true)][string]$Value
    )
    if (-not $Collection.Contains($Value)) {
        [void]$Collection.Add($Value)
    }
}

function ConvertTo-CanonicalDecimalString {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return $null }
    $text = ([string]$Value).Trim()
    if ($text -cnotmatch '\A-?(?:0|[1-9][0-9]{0,11})(?:\.[0-9]{1,18})?\z') {
        return $null
    }
    $negative = $text.StartsWith('-')
    if ($negative) { $text = $text.Substring(1) }
    $parts = $text.Split('.')
    $whole = $parts[0]
    $fraction = if ($parts.Count -gt 1) { $parts[1].TrimEnd('0') } else { '' }
    $canonical = if ($fraction.Length -gt 0) { $whole + '.' + $fraction } else { $whole }
    if ($negative -and $canonical -notmatch '\A0(?:\.0+)?\z') { $canonical = '-' + $canonical }
    return $canonical
}

function ConvertTo-InvariantDecimal {
    param([AllowNull()][object]$Value)
    $canonical = ConvertTo-CanonicalDecimalString -Value $Value
    if ($null -eq $canonical) { return $null }
    $number = [decimal]0
    if (-not [decimal]::TryParse(
        $canonical,
        [System.Globalization.NumberStyles]::AllowLeadingSign -bor [System.Globalization.NumberStyles]::AllowDecimalPoint,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [ref]$number
    )) {
        return $null
    }
    return $number
}

function Get-DecimalPlaces {
    param([Parameter(Mandatory=$true)][string]$Text)
    if ($Text.IndexOf('.') -lt 0) { return 0 }
    return $Text.Length - $Text.IndexOf('.') - 1
}

function Test-DisplayedDecimalEquivalent {
    param(
        [Parameter(Mandatory=$true)][decimal]$MorePrecise,
        [Parameter(Mandatory=$true)][string]$DisplayedText
    )
    $displayed = ConvertTo-InvariantDecimal -Value $DisplayedText
    if ($null -eq $displayed) { return $false }
    $places = Get-DecimalPlaces -Text $DisplayedText
    $scale = [decimal]1
    for ($index = 0; $index -lt $places; $index++) { $scale = $scale * [decimal]10 }
    $half = [decimal]0.5 / $scale
    return ([Math]::Abs($MorePrecise - $displayed) -le ($half + [decimal]0.0000000001))
}

function Test-SafeToken {
    param(
        [AllowNull()][object]$Value,
        [int]$MaximumLength = 64,
        [string]$Pattern = '\A[A-Za-z0-9_.:-]{1,64}\z'
    )
    if ($null -eq $Value) { return $false }
    $text = [string]$Value
    return ($text.Length -gt 0 -and $text.Length -le $MaximumLength -and $text -cmatch $Pattern)
}

function Read-BoundedSourceBytes {
    param([AllowNull()][AllowEmptyString()][string]$InputPath)
    if ([string]::IsNullOrWhiteSpace($InputPath) -or $InputPath.Length -gt 1024 -or $InputPath.IndexOfAny([char[]]@(0,10,13)) -ge 0) {
        Stop-Safe -Kind reject -Code 'path-syntax'
    }
    try {
        . (Join-Path $PSScriptRoot 'local-path-safety.ps1')
        $resolved = Assert-LocalReadFilePath -Path $InputPath
    }
    catch {
        if ($script:FailureKind) { throw }
        Stop-Safe -Kind reject -Code 'path-safety'
    }
    try {
        $item = Get-Item -LiteralPath $resolved -Force
    }
    catch {
        if ($script:FailureKind) { throw }
        Stop-Safe -Kind reject -Code 'file-metadata'
    }
    if ($item.PSIsContainer -or $item.LinkType -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        Stop-Safe -Kind reject -Code 'not-regular-local-file'
    }
    if (($item.Attributes -band ([IO.FileAttributes]::Offline -bor [IO.FileAttributes]::Device -bor [IO.FileAttributes]::Temporary)) -ne 0) {
        Stop-Safe -Kind reject -Code 'not-local-regular-file'
    }
    if ([int64]$item.Length -le 0 -or [int64]$item.Length -gt $script:MaxInputBytes) {
        Stop-Safe -Kind reject -Code 'input-size-limit'
    }
    $stream = $null
    $memory = $null
    try {
        try {
            # FileShare.Read denies writers and delete while this handle is active.
            $stream = [IO.FileStream]::new(
                $resolved,
                [IO.FileMode]::Open,
                [IO.FileAccess]::Read,
                [IO.FileShare]::Read,
                65536,
                [IO.FileOptions]::SequentialScan
            )
        }
        catch {
            if ($script:FailureKind) { throw }
            Stop-Safe -Kind read -Code 'open-or-share-conflict'
        }
        $initialLength = $stream.Length
        if ($initialLength -le 0 -or $initialLength -gt $script:MaxInputBytes) {
            Stop-Safe -Kind reject -Code 'input-size-limit'
        }
        $memory = [IO.MemoryStream]::new()
        $buffer = [byte[]]::new(65536)
        [int64]$total = 0
        while ($true) {
            try { $read = $stream.Read($buffer, 0, $buffer.Count) }
            catch {
                if ($script:FailureKind) { throw }
                Stop-Safe -Kind read -Code 'stream-read'
            }
            if ($read -eq 0) { break }
            $total += $read
            if ($total -gt $script:MaxInputBytes) {
                Stop-Safe -Kind reject -Code 'actual-read-size-limit'
            }
            $memory.Write($buffer, 0, $read)
        }
        try { $finalLength = $stream.Length }
        catch {
            if ($script:FailureKind) { throw }
            Stop-Safe -Kind read -Code 'source-length-recheck'
        }
        if ($total -ne $initialLength -or $finalLength -ne $initialLength -or $memory.Length -ne $initialLength) {
            Stop-Safe -Kind read -Code 'source-changed-during-read'
        }
        $completeBytes=$memory.ToArray()
        return ,$completeBytes
    }
    finally {
        if ($null -ne $memory) { $memory.Dispose() }
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

function Get-UInt16LE {
    param([byte[]]$Bytes, [int]$Offset)
    if ($Offset -lt 0 -or $Offset + 2 -gt $Bytes.Length) { Stop-Safe -Kind reject -Code 'zip-central-directory' }
    return [int]$Bytes[$Offset] -bor ([int]$Bytes[$Offset + 1] -shl 8)
}

function Get-UInt32LE {
    param([byte[]]$Bytes, [int]$Offset)
    if ($Offset -lt 0 -or $Offset + 4 -gt $Bytes.Length) { Stop-Safe -Kind reject -Code 'zip-central-directory' }
    return [uint32](
        [uint32]$Bytes[$Offset] -bor
        ([uint32]$Bytes[$Offset + 1] -shl 8) -bor
        ([uint32]$Bytes[$Offset + 2] -shl 16) -bor
        ([uint32]$Bytes[$Offset + 3] -shl 24)
    )
}

function Read-ZipCentralDirectory {
    param([byte[]]$Bytes)
    $minimum = [Math]::Max(0, $Bytes.Length - 65557)
    $eocd = -1
    for ($position = $Bytes.Length - 22; $position -ge $minimum; $position--) {
        if ((Get-UInt32LE -Bytes $Bytes -Offset $position) -eq [uint32]0x06054b50) {
            $commentLength = Get-UInt16LE -Bytes $Bytes -Offset ($position + 20)
            if ($position + 22 + $commentLength -eq $Bytes.Length) { $eocd = $position; break }
        }
    }
    if ($eocd -lt 0) { Stop-Safe -Kind reject -Code 'invalid-zip' }
    $diskNumber = Get-UInt16LE -Bytes $Bytes -Offset ($eocd + 4)
    $centralDisk = Get-UInt16LE -Bytes $Bytes -Offset ($eocd + 6)
    $diskEntries = Get-UInt16LE -Bytes $Bytes -Offset ($eocd + 8)
    $entryCount = Get-UInt16LE -Bytes $Bytes -Offset ($eocd + 10)
    $centralSize = [int64](Get-UInt32LE -Bytes $Bytes -Offset ($eocd + 12))
    $centralOffset = [int64](Get-UInt32LE -Bytes $Bytes -Offset ($eocd + 16))
    if ($diskNumber -ne 0 -or $centralDisk -ne 0 -or $diskEntries -ne $entryCount) {
        Stop-Safe -Kind reject -Code 'multi-disk-zip'
    }
    if ($entryCount -eq 65535 -or $centralSize -eq 4294967295L -or $centralOffset -eq 4294967295L) {
        Stop-Safe -Kind reject -Code 'zip64-unsupported'
    }
    if ($entryCount -le 0 -or $entryCount -gt $script:MaxArchiveEntries) {
        Stop-Safe -Kind reject -Code 'archive-entry-limit'
    }
    if ($centralOffset -lt 0 -or $centralSize -lt 0 -or $centralOffset + $centralSize -ne $eocd) {
        Stop-Safe -Kind reject -Code 'zip-central-directory'
    }
    $entries = New-Object 'System.Collections.Generic.List[object]'
    [int64]$cursor = $centralOffset
    [int64]$declaredTotal = 0
    $seenExact = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $seenFolded = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $seenOffsets = New-Object 'System.Collections.Generic.HashSet[uint32]'
    for ($index = 0; $index -lt $entryCount; $index++) {
        if ($cursor + 46 -gt $centralOffset + $centralSize) { Stop-Safe -Kind reject -Code 'zip-central-directory' }
        $at = [int]$cursor
        if ((Get-UInt32LE -Bytes $Bytes -Offset $at) -ne [uint32]0x02014b50) { Stop-Safe -Kind reject -Code 'zip-central-directory' }
        $flags = Get-UInt16LE -Bytes $Bytes -Offset ($at + 8)
        $method = Get-UInt16LE -Bytes $Bytes -Offset ($at + 10)
        $compressed = [int64](Get-UInt32LE -Bytes $Bytes -Offset ($at + 20))
        $uncompressed = [int64](Get-UInt32LE -Bytes $Bytes -Offset ($at + 24))
        $nameLength = Get-UInt16LE -Bytes $Bytes -Offset ($at + 28)
        $extraLength = Get-UInt16LE -Bytes $Bytes -Offset ($at + 30)
        $commentLength = Get-UInt16LE -Bytes $Bytes -Offset ($at + 32)
        $entryDisk = Get-UInt16LE -Bytes $Bytes -Offset ($at + 34)
        $localOffset = Get-UInt32LE -Bytes $Bytes -Offset ($at + 42)
        $next = $cursor + 46 + $nameLength + $extraLength + $commentLength
        if ($nameLength -le 0 -or $next -gt $centralOffset + $centralSize) { Stop-Safe -Kind reject -Code 'zip-central-directory' }
        if (($flags -band 1) -ne 0 -or ($flags -band 64) -ne 0) { Stop-Safe -Kind reject -Code 'encrypted-zip-member' }
        if ($entryDisk -ne 0 -or $compressed -eq 4294967295L -or $uncompressed -eq 4294967295L -or $localOffset -eq 4294967295L) {
            Stop-Safe -Kind reject -Code 'unsupported-zip-entry'
        }
        if ($method -ne 0 -and $method -ne 8) { Stop-Safe -Kind reject -Code 'unsupported-compression' }
        for ($nameIndex = 0; $nameIndex -lt $nameLength; $nameIndex++) {
            if ($Bytes[$at + 46 + $nameIndex] -lt 32 -or $Bytes[$at + 46 + $nameIndex] -gt 126) {
                Stop-Safe -Kind reject -Code 'ambiguous-member-name'
            }
        }
        $name = [Text.Encoding]::ASCII.GetString($Bytes, $at + 46, $nameLength)
        if ($name.Contains('/') -or $name.Contains('\') -or $name.Contains(':') -or $name -eq '.' -or $name -eq '..') {
            Stop-Safe -Kind reject -Code 'unsafe-member-name'
        }
        if (-not $seenExact.Add($name) -or -not $seenFolded.Add($name)) {
            Stop-Safe -Kind reject -Code 'duplicate-or-case-alias-member'
        }
        if (-not $seenOffsets.Add($localOffset)) { Stop-Safe -Kind reject -Code 'duplicate-local-header' }
        if ($uncompressed -gt $script:MaxSingleUncompressedBytes) { Stop-Safe -Kind reject -Code 'single-member-size-limit' }
        $declaredTotal += $uncompressed
        if ($declaredTotal -gt $script:MaxTotalUncompressedBytes) { Stop-Safe -Kind reject -Code 'total-uncompressed-size-limit' }
        if ($compressed -gt $Bytes.Length -or $localOffset -gt $centralOffset) { Stop-Safe -Kind reject -Code 'zip-size-inconsistent' }
        $local = [int]$localOffset
        if ($local + 30 -gt $centralOffset -or (Get-UInt32LE -Bytes $Bytes -Offset $local) -ne [uint32]0x04034b50) {
            Stop-Safe -Kind reject -Code 'zip-local-header'
        }
        $localFlags = Get-UInt16LE -Bytes $Bytes -Offset ($local + 6)
        $localMethod = Get-UInt16LE -Bytes $Bytes -Offset ($local + 8)
        $localNameLength = Get-UInt16LE -Bytes $Bytes -Offset ($local + 26)
        $localExtraLength = Get-UInt16LE -Bytes $Bytes -Offset ($local + 28)
        if ($localNameLength -ne $nameLength -or $local + 30 + $localNameLength + $localExtraLength -gt $centralOffset) {
            Stop-Safe -Kind reject -Code 'zip-local-header'
        }
        if (($localFlags -band 65) -ne 0 -or $localMethod -ne $method) { Stop-Safe -Kind reject -Code 'zip-header-conflict' }
        $localName = [Text.Encoding]::ASCII.GetString($Bytes, $local + 30, $localNameLength)
        if ($localName -cne $name) { Stop-Safe -Kind reject -Code 'zip-member-name-conflict' }
        [void]$entries.Add([pscustomobject]@{
            Name=$name; Flags=$flags; Method=$method; CompressedBytes=$compressed; UncompressedBytes=$uncompressed; LocalOffset=$localOffset
        })
        $cursor = $next
    }
    if ($cursor -ne $centralOffset + $centralSize) { Stop-Safe -Kind reject -Code 'zip-central-directory-trailing-data' }
    return $entries.ToArray()
}

function Read-ZipEntryBytes {
    param(
        [Parameter(Mandatory=$true)][System.IO.Compression.ZipArchiveEntry]$Entry,
        [Parameter(Mandatory=$true)][int64]$DeclaredBytes,
        [Parameter(Mandatory=$true)][int]$MaximumBytes,
        [Parameter(Mandatory=$true)][string]$LogicalName
    )
    if ($DeclaredBytes -gt $MaximumBytes -or $Entry.Length -ne $DeclaredBytes) {
        Stop-Safe -Kind reject -Code ('member-size-limit:' + $LogicalName)
    }
    if ($script:CumulativeCoreBytes + $DeclaredBytes -gt $script:MaxCoreBytes) {
        Stop-Safe -Kind reject -Code 'cumulative-core-size-limit'
    }
    $stream = $null
    $memory = $null
    try {
        try { $stream = $Entry.Open() }
        catch {
            if ($script:FailureKind) { throw }
            Stop-Safe -Kind reject -Code ('core-member-open-failed:' + $LogicalName)
        }
        $memory = [IO.MemoryStream]::new()
        $buffer = [byte[]]::new(16384)
        [int64]$total = 0
        while ($true) {
            try { $read = $stream.Read($buffer, 0, $buffer.Count) }
            catch {
                if ($script:FailureKind) { throw }
                Stop-Safe -Kind reject -Code ('core-member-read-failed:' + $LogicalName)
            }
            if ($read -eq 0) { break }
            $total += $read
            if ($total -gt $MaximumBytes) { Stop-Safe -Kind reject -Code ('actual-member-size-limit:' + $LogicalName) }
            $memory.Write($buffer, 0, $read)
        }
        if ($total -ne $DeclaredBytes -or $memory.Length -ne $DeclaredBytes) {
            Stop-Safe -Kind reject -Code ('member-size-mismatch:' + $LogicalName)
        }
        $script:CumulativeCoreBytes = $script:CumulativeCoreBytes + $total
        $completeBytes=$memory.ToArray()
        return ,$completeBytes
    }
    finally {
        if ($null -ne $memory) { $memory.Dispose() }
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

function Get-SafeXmlSettings {
    $settings = [System.Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $settings.MaxCharactersFromEntities = 0
    $settings.MaxCharactersInDocument = [int64]$script:MaxXmlCharacters
    $settings.CheckCharacters = $true
    $settings.IgnoreComments = $true
    $settings.IgnoreProcessingInstructions = $true
    $settings.ConformanceLevel = [System.Xml.ConformanceLevel]::Document
    $settings.CloseInput = $true
    return $settings
}

function Get-SafeXmlDocument {
    param(
        [Parameter(Mandatory=$true)][byte[]]$Bytes,
        [Parameter(Mandatory=$true)][string]$LogicalName
    )
    $settings = Get-SafeXmlSettings
    $memory = $null
    $reader = $null
    try {
        $memory = [IO.MemoryStream]::new($Bytes, $false)
        $reader = [System.Xml.XmlReader]::Create($memory, $settings)
        $elements = 0
        while ($reader.Read()) {
            if ($reader.NodeType -eq [System.Xml.XmlNodeType]::Element) {
                $elements++
                if ($elements -gt $script:MaxXmlElements -or $reader.Depth -gt $script:MaxXmlDepth) {
                    Stop-Safe -Kind reject -Code ('xml-complexity-limit:' + $LogicalName)
                }
                if ($reader.AttributeCount -gt $script:MaxXmlAttributes) {
                    Stop-Safe -Kind reject -Code ('xml-attribute-count-limit:' + $LogicalName)
                }
                if ($reader.MoveToFirstAttribute()) {
                    do {
                        if ($reader.Value.Length -gt $script:MaxXmlAttributeChars) {
                            Stop-Safe -Kind reject -Code ('xml-attribute-size-limit:' + $LogicalName)
                        }
                    } while ($reader.MoveToNextAttribute())
                    [void]$reader.MoveToElement()
                }
            }
        }
    }
    catch {
        if ($script:FailureKind) { throw }
        Stop-Safe -Kind reject -Code ('xml-prohibited-or-malformed:' + $LogicalName)
    }
    finally {
        if ($null -ne $reader) { $reader.Dispose() }
        if ($null -ne $memory) { $memory.Dispose() }
    }
    $document = New-Object System.Xml.XmlDocument
    $document.XmlResolver = $null
    $settings = Get-SafeXmlSettings
    $memory = $null
    $reader = $null
    try {
        $memory = [IO.MemoryStream]::new($Bytes, $false)
        $reader = [System.Xml.XmlReader]::Create($memory, $settings)
        $document.Load($reader)
    }
    catch {
        if ($script:FailureKind) { throw }
        Stop-Safe -Kind reject -Code ('xml-load-failed:' + $LogicalName)
    }
    finally {
        if ($null -ne $reader) { $reader.Dispose() }
        if ($null -ne $memory) { $memory.Dispose() }
    }
    return $document
}

function Get-NodeText {
    param([AllowNull()][object]$Node)
    if ($null -eq $Node) { return $null }
    $text = [string]$Node.InnerText
    return $text.Trim()
}

function Get-DirectChild {
    param([Parameter(Mandatory=$true)][System.Xml.XmlNode]$Node, [Parameter(Mandatory=$true)][string]$Name)
    foreach ($child in @($Node.ChildNodes)) {
        if ($child.NodeType -eq [System.Xml.XmlNodeType]::Element -and $child.Name -ceq $Name) { return $child }
    }
    return $null
}

function Get-TestSpec {
    param([AllowNull()][object]$InternalName, [AllowNull()][object]$Version)
    if (-not (Test-SafeToken -Value $InternalName) -or -not (Test-SafeToken -Value $Version)) { return $null }
    $name = [string]$InternalName
    $ver = [string]$Version
    $metric = {
        param($Key,$Label,$Kind,$PrimaryTag,$CheckTags,$TopCategory,$DisplayPlaces)
        return [pscustomobject]@{Key=$Key;Label=$Label;Kind=$Kind;PrimaryTag=$PrimaryTag;CheckTags=@($CheckTags);TopCategory=$TopCategory;DisplayPlaces=$DisplayPlaces}
    }
    if ($name -ceq 'SteelNomadDX' -and $ver -ceq '1.0') {
        return [pscustomobject]@{Key='steel-nomad';Name='Steel Nomad';InternalName=$name;Version=$ver;Mode='standard';Profile='steel-nomad-v1';ExpectedGraphics=1;ExpectedCpu=$false;Metrics=@(
            (& $metric 'overall' 'Overall Score' 'component' 'SteelNomadDx123DMarkScore' @('SteelNomadDx123DMarkScoreForPass') 'overall' 0),
            (& $metric 'graphics' 'Graphics Score' 'component' 'SteelNomadDx12GraphicsScore' @('SteelNomadDx12GraphicsScoreForPass') 'graphics' 0),
            (& $metric 'graphics-subtest-1' 'Graphics Test' 'subtest' 'SteelNomadDx12GraphicsTest' @() $null 2)
        )}
    }
    if ($name -ceq 'SteelNomadDXLT' -and $ver -ceq '1.0') {
        return [pscustomobject]@{Key='steel-nomad-light';Name='Steel Nomad Light';InternalName=$name;Version=$ver;Mode='standard';Profile='steel-nomad-light-v1';ExpectedGraphics=1;ExpectedCpu=$false;Metrics=@(
            (& $metric 'overall' 'Overall Score' 'component' 'SteelNomadDx12Light3DMarkScore' @('SteelNomadDx12Light3DMarkScoreForPass') 'overall' 0),
            (& $metric 'graphics' 'Graphics Score' 'component' 'SteelNomadDx12LightGraphicsScore' @('SteelNomadDx12LightGraphicsScoreForPass') 'graphics' 0),
            (& $metric 'graphics-subtest-1' 'Graphics Test' 'subtest' 'SteelNomadDX12LightGraphicsTest' @() $null 2)
        )}
    }
    if ($name -ceq 'SpeedWayP' -and $ver -ceq '1.1') {
        return [pscustomobject]@{Key='speed-way';Name='Speed Way';InternalName=$name;Version=$ver;Mode='standard';Profile='speed-way-v1';ExpectedGraphics=1;ExpectedCpu=$false;Metrics=@(
            (& $metric 'overall' 'Overall Score' 'component' 'SpeedWayPerformance3DMarkScore' @('SpeedWayPerformance3DMarkScoreForPass') 'overall' 0),
            (& $metric 'graphics' 'Graphics Score' 'component' 'SpeedWayPerformanceGraphicsScore' @('SpeedWayPerformanceGraphicsScoreForPass') 'graphics' 0),
            (& $metric 'graphics-subtest-1' 'Graphics Test' 'subtest' 'SpeedWayPerformanceGraphicsTest' @() $null 2)
        )}
    }
    if ($name -ceq 'Time_SpyP' -and $ver -ceq '1.2') {
        return [pscustomobject]@{Key='time-spy';Name='Time Spy';InternalName=$name;Version=$ver;Mode='standard';Profile='time-spy-performance-v1';ExpectedGraphics=2;ExpectedCpu=$true;Metrics=@(
            (& $metric 'overall' 'Overall Score' 'component' 'TimeSpyPerformance3DMarkScore' @('TimeSpyPerformance3DMarkScoreForPass') 'overall' 0),
            (& $metric 'graphics' 'Graphics Score' 'component' 'TimeSpyPerformanceGraphicsScore' @('TimeSpyPerformanceGraphicsScoreForPass') 'graphics' 0),
            (& $metric 'cpu' 'CPU Score' 'component' 'TimeSpyPerformanceCPUScore' @('TimeSpyPerformanceCPUScoreForPass') 'cpu' 0),
            (& $metric 'graphics-test-1' 'Graphics Test 1' 'subtest' 'TimeSpyPerformanceGraphicsTest1' @() $null 2),
            (& $metric 'graphics-test-2' 'Graphics Test 2' 'subtest' 'TimeSpyPerformanceGraphicsTest2' @() $null 2),
            (& $metric 'cpu-subtest' 'CPU Subtest' 'subtest' 'TimeSpyPerformanceCpuSection2' @() $null 2)
        )}
    }
    if ($name -ceq 'Time_SpyX' -and $ver -ceq '1.2') {
        return [pscustomobject]@{Key='time-spy-extreme';Name='Time Spy Extreme';InternalName=$name;Version=$ver;Mode='standard';Profile='time-spy-extreme-v1';ExpectedGraphics=2;ExpectedCpu=$true;Metrics=@(
            (& $metric 'overall' 'Overall Score' 'component' 'TimeSpyExtreme3DMarkScore' @('TimeSpyExtreme3DMarkScoreForPass') 'overall' 0),
            (& $metric 'graphics' 'Graphics Score' 'component' 'TimeSpyExtremeGraphicsScore' @('TimeSpyExtremeGraphicsScoreForPass') 'graphics' 0),
            (& $metric 'cpu' 'CPU Score' 'component' 'TimeSpyExtremeCPUScore' @('TimeSpyExtremeCPUScoreForPass') 'cpu' 0),
            (& $metric 'graphics-test-1' 'Graphics Test 1' 'subtest' 'TimeSpyExtremeGraphicsTest1' @() $null 2),
            (& $metric 'graphics-test-2' 'Graphics Test 2' 'subtest' 'TimeSpyExtremeGraphicsTest2' @() $null 2),
            (& $metric 'cpu-subtest' 'CPU Subtest' 'subtest' 'TimeSpyExtremeCpuSection0' @() $null 1)
        )}
    }
    if ($name -ceq 'Time_SpyC' -and $ver -ceq '1.2') {
        return [pscustomobject]@{Key='time-spy-custom';Name='Time Spy Custom';InternalName=$name;Version=$ver;Mode='custom';Profile='time-spy-custom-v1';ExpectedGraphics=2;ExpectedCpu=$null;Metrics=@(
            (& $metric 'overall' 'Overall Score' 'component' 'TimeSpyCustom3DMarkScore' @('TimeSpyCustom3DMarkScoreForPass') 'overall' 0),
            (& $metric 'graphics' 'Graphics Score' 'component' 'TimeSpyCustomGraphicsScore' @('TimeSpyCustomGraphicsScoreForPass') 'graphics' 0),
            (& $metric 'cpu' 'CPU Score' 'component' 'TimeSpyCustomCPUScore' @('TimeSpyCustomCPUScoreForPass') 'cpu' 0),
            (& $metric 'graphics-test-1' 'Graphics Test 1' 'subtest' 'TimeSpyCustomGraphicsTest1' @() $null 2),
            (& $metric 'graphics-test-2' 'Graphics Test 2' 'subtest' 'TimeSpyCustomGraphicsTest2' @() $null 2),
            (& $metric 'cpu-subtest' 'CPU Subtest' 'subtest' 'TimeSpyCustomCpuSection2' @() $null 2)
        )}
    }
    if ($name -ceq 'SteelNomadDXST' -and $ver -ceq '1.0') {
        return [pscustomobject]@{Key='steel-nomad-stress-test';Name='Steel Nomad Stress Test';InternalName=$name;Version=$ver;Mode='stress-test';Profile='steel-nomad-stress-test-v1';ExpectedGraphics=0;ExpectedCpu=$false;Metrics=@()}
    }
    return $null
}

function Read-ResultDocument {
    param([System.Xml.XmlDocument]$Document)
    $groups = New-Object 'System.Collections.Generic.List[object]'
    $root = $Document.DocumentElement
    if ($null -eq $root -or $root.Name -cne 'benchmark') {
        return [pscustomobject]@{RootValid=$false;ScoreTags=@{};RunIds=@();DuplicateConflict=$false}
    }
    $results = @($Document.SelectNodes('/benchmark/results/result'))
    $scoreTags = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $runIds = New-Object 'System.Collections.Generic.List[string]'
    $duplicateConflict = $false
    foreach ($node in $results) {
        $pass = Get-DirectChild -Node $node -Name 'passIndex'
        if ($null -ne $pass) { [void]$groups.Add((Get-NodeText $pass)) }
        foreach ($runNode in @($node.ChildNodes)) {
            if ($runNode.NodeType -eq [System.Xml.XmlNodeType]::Element -and $runNode.Name -ceq 'benchmarkRunId') {
                [void]$runIds.Add((Get-NodeText $runNode))
            }
        }
        foreach ($child in @($node.ChildNodes)) {
            if ($child.NodeType -ne [System.Xml.XmlNodeType]::Element) { continue }
            if ($child.Name -ceq 'passIndex' -or $child.Name -ceq 'benchmarkRunId') { continue }
            if ($child.HasChildNodes -and @($child.ChildNodes | Where-Object { $_.NodeType -eq [System.Xml.XmlNodeType]::Element }).Count -gt 0) { continue }
            $raw = Get-NodeText $child
            if ($null -eq (ConvertTo-CanonicalDecimalString $raw)) { continue }
            if ($scoreTags.ContainsKey($child.Name)) {
                $old = [string]$scoreTags[$child.Name]
                if ($old -cne $raw) { $duplicateConflict = $true }
            }
            else { $scoreTags.Add($child.Name, $raw) }
        }
    }
    return [pscustomobject]@{RootValid=$true;ScoreTags=$scoreTags;RunIds=$runIds.ToArray();DuplicateConflict=$duplicateConflict}
}

function Read-ArielleDocument {
    param([System.Xml.XmlDocument]$Document)
    $root = $Document.DocumentElement
    $safeInfoNames = @('application_version','application_name','benchmark_run_id','workload_platform','platform','benchmark_start_time','display_connected_to_gpu','benchmark_finish_time')
    $info = @{}
    $runIdOccurrences = New-Object 'System.Collections.Generic.List[string]'
    $topResults = New-Object 'System.Collections.Generic.List[object]'
    $workloads = New-Object 'System.Collections.Generic.List[object]'
    $benchmarkSettingsRaw = New-Object 'System.Collections.Generic.List[object]'
    $runErrors = New-Object 'System.Collections.Generic.List[string]'
    if ($null -eq $root -or $root.Name -cne 'benchmark') {
        return [pscustomobject]@{RootValid=$false;Info=$info;RunIds=@();TopResults=@();Workloads=@();BenchmarkSettings=@();RunErrors=@();Tests=@()}
    }
    foreach ($node in @($Document.SelectNodes('/benchmark/application_info/info'))) {
        $name = Get-NodeText (Get-DirectChild -Node $node -Name 'name')
        if ($safeInfoNames -ccontains $name) {
            $value = Get-NodeText (Get-DirectChild -Node $node -Name 'value')
            if ($name -ceq 'benchmark_run_id') { [void]$runIdOccurrences.Add($value) }
            else { $info[$name] = $value }
        }
    }
    foreach ($node in @($Document.SelectNodes('/benchmark/results/result'))) {
        $name = Get-NodeText (Get-DirectChild -Node $node -Name 'name')
        $valueNode = Get-DirectChild -Node $node -Name 'value'
        $statusNode = Get-DirectChild -Node $node -Name 'status'
        [void]$topResults.Add([pscustomobject]@{
            Name=$name;Value=(Get-NodeText $valueNode);Unit=$(if($null -ne $valueNode){$valueNode.GetAttribute('unit')}else{$null});
            PassIndex=$node.GetAttribute('pass_index');StatusCode=$(if($null -ne $statusNode){$statusNode.GetAttribute('code')}else{$null})
        })
    }
    foreach ($setNode in @($Document.SelectNodes('/benchmark/sets/set'))) {
        $setName = Get-NodeText (Get-DirectChild -Node $setNode -Name 'name')
        foreach ($workloadNode in @($setNode.SelectNodes('./workloads/workload'))) {
            $workloadName = Get-NodeText (Get-DirectChild -Node $workloadNode -Name 'name')
            $records = New-Object 'System.Collections.Generic.List[object]'
            foreach ($resultNode in @($workloadNode.SelectNodes('./results/result'))) {
                $primary = Get-DirectChild -Node $resultNode -Name 'primary_result'
                $status = Get-DirectChild -Node $resultNode -Name 'status'
                [void]$records.Add([pscustomobject]@{
                    PassIndex=$resultNode.GetAttribute('pass_index');PrimaryRaw=(Get-NodeText $primary);PrimaryUnit=$(if($null -ne $primary){$primary.GetAttribute('unit')}else{$null});
                    ResultType=$(if($null -ne $primary){$primary.GetAttribute('result_type')}else{$null});StatusCode=$(if($null -ne $status){$status.GetAttribute('code')}else{$null});StatusText=(Get-NodeText $status)
                })
            }
            $settings = New-Object 'System.Collections.Generic.List[object]'
            foreach ($settingNode in @($workloadNode.SelectNodes('./settings/setting'))) {
                [void]$settings.Add([pscustomobject]@{Name=(Get-NodeText (Get-DirectChild -Node $settingNode -Name 'name'));Value=(Get-NodeText (Get-DirectChild -Node $settingNode -Name 'value'))})
            }
            [void]$workloads.Add([pscustomobject]@{SetName=$setName;Name=$workloadName;Records=$records.ToArray();Settings=$settings.ToArray()})
        }
    }
    foreach ($settingNode in @($Document.SelectNodes('/benchmark/settings/setting'))) {
        [void]$benchmarkSettingsRaw.Add([pscustomobject]@{Name=(Get-NodeText (Get-DirectChild -Node $settingNode -Name 'name'));Value=(Get-NodeText (Get-DirectChild -Node $settingNode -Name 'value'))})
    }
    foreach ($errorNode in @($Document.SelectNodes('/benchmark/run_errors/run_errors'))) {
        $status = [string]$errorNode.GetAttribute('status')
        if (-not [string]::IsNullOrWhiteSpace($status)) { [void]$runErrors.Add($status) }
    }
    $tests = New-Object 'System.Collections.Generic.List[object]'
    foreach ($testNode in @($Document.SelectNodes('/benchmark/test_info/benchmark_tests/benchmark_test'))) {
        [void]$tests.Add([pscustomobject]@{Name=[string]$testNode.GetAttribute('name');Version=[string]$testNode.GetAttribute('version');RunType=[string]$testNode.GetAttribute('test_run_type')})
    }
    return [pscustomobject]@{RootValid=$true;Info=$info;RunIds=$runIdOccurrences.ToArray();TopResults=$topResults.ToArray();Workloads=$workloads.ToArray();BenchmarkSettings=$benchmarkSettingsRaw.ToArray();RunErrors=$runErrors.ToArray();Tests=$tests.ToArray()}
}

function Get-RunAlias {
    param([AllowNull()][object]$RunId)
    if ($null -eq $RunId) { return $null }
    $text = ([string]$RunId).Trim().ToLowerInvariant()
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes('pchw-3dmark-run-alias-v1:' + $text)
        $hash = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant()
        return 'run-' + $hash.Substring(0,16)
    }
    finally { $sha.Dispose() }
}

function Get-ValidRunIdentity {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return $null }
    $text = ([string]$Value).Trim()
    if ($text.Length -eq 0) { return $null }
    $guid = [guid]::Empty
    if (-not [guid]::TryParse($text, [ref]$guid)) { return $null }
    return $guid.ToString('D').ToLowerInvariant()
}

function Get-EmbeddedTime {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return [pscustomobject]@{Valid=$false;Output=[ordered]@{status='missing';value=$null;offsetMinutes=$null;fractionalDigits=$null}} }
    $raw = [string]$Value
    if ($raw.Length -gt 64 -or $raw -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?(?:Z|[+-][0-9]{2}:[0-9]{2})\z') {
        return [pscustomobject]@{Valid=$false;Output=[ordered]@{status='invalid';value=$null;offsetMinutes=$null;fractionalDigits=$null;reason='invalid-embedded-time'}}
    }
    $parsed = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse($raw, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed)) {
        return [pscustomobject]@{Valid=$false;Output=[ordered]@{status='invalid';value=$null;offsetMinutes=$null;fractionalDigits=$null;reason='invalid-embedded-time'}}
    }
    $digits = 0
    if ($raw -match '\.([0-9]+)') { $digits = $Matches[1].Length }
    return [pscustomobject]@{Valid=$true;Output=[ordered]@{status='valid';value=$raw;offsetMinutes=[int]$parsed.Offset.TotalMinutes;fractionalDigits=$digits};UtcTicks=$parsed.UtcDateTime.Ticks}
}

function Convert-SafeSetting {
    param([Parameter(Mandatory=$true)][string]$Name, [AllowNull()][object]$Raw)
    if ($null -eq $Raw) { return $null }
    $text = ([string]$Raw).Trim()
    if ($Name -ceq 'rendering_resolution' -or $Name -ceq 'swapchain_resolution') {
        if ($text -cmatch '\A[0-9]{1,5},[0-9]{1,5}\z') {
            $parts=$text.Split(',')
            $width=[int]$parts[0];$height=[int]$parts[1]
            if ($width -le 65535 -and $height -le 65535) {
                return [ordered]@{width=$width;height=$height}
            }
        }
        return $null
    }
    $booleanNames = @('fullscreen','is_looping_enabled','is_windowed','is_borderless','enable_vsync','is_audio_enabled','run_all_performance_sections','disable_async_compute','is_pso_cache_enabled','is_shader_cache_enabled','allow_fail')
    if ($booleanNames -ccontains $Name) {
        if ($text -ceq 'true') { return $true }
        if ($text -ceq 'false') { return $false }
        return $null
    }
    if ($Name -ceq 'loop_count') {
        if ($text -cnotmatch '\A-?(?:0|[1-9][0-9]{0,3})\z') { return $null }
        $number=[int64]0
        if (-not [int64]::TryParse($text,[Globalization.NumberStyles]::AllowLeadingSign,[Globalization.CultureInfo]::InvariantCulture,[ref]$number)) { return $null }
        if ($number -eq -1 -or ($number -ge 1 -and $number -le 1000)) { return $number }
        return $null
    }
    if ($Name -ceq 'max_gpu_count') {
        if ($text -cnotmatch '\A[1-9][0-9]?\z') { return $null }
        $number=[int64]0
        if ([int64]::TryParse($text,[Globalization.NumberStyles]::None,[Globalization.CultureInfo]::InvariantCulture,[ref]$number) -and $number -ge 1 -and $number -le 16) { return $number }
        return $null
    }
    if ($Name -ceq 'preset' -and @('P','X','C') -ccontains $text) { return $text }
    if ($Name -ceq 'edition' -and $text -ceq 'advanced') { return $text }
    if ($Name -ceq 'directx_feature_level' -and $text -ceq '11_0') { return $text }
    if ($Name -ceq 'test_id' -and @('gt1','gt2','auto','demo_high') -ccontains $text) { return $text }
    if ($Name -ceq 'scaling_mode' -and $text -ceq 'centered') { return $text }
    return $null
}

function Get-AllowedWorkloadDefinition {
    param($Spec,[AllowNull()][object]$SetName,[AllowNull()][object]$WorkloadName)
    $setText=[string]$SetName;$workText=[string]$WorkloadName
    if ($setText -cne $workText) { return $null }
    $category=$null;$types=@()
    switch ($Spec.Key) {
        'steel-nomad' { if($workText -ceq 'SteelNomadGt1DX'){$category='graphics-subtest-1';$types=@('SteelNomadGt1DX')} }
        'steel-nomad-light' { if($workText -ceq 'SteelNomadGt1DXLT'){$category='graphics-subtest-1';$types=@('SteelNomadGt1DXLT')} }
        'speed-way' { if($workText -ceq 'SpeedWayGt1P'){$category='graphics-subtest-1';$types=@('SpeedWayGt1P')} }
        'time-spy' {
            switch -CaseSensitive ($workText) {
                'TimeSpyDemoP'{$category='demo';$types=@('TimeSpyDemoP')}
                'TimeSpyGt1P'{$category='graphics-test-1';$types=@('TimeSpyGt1P')}
                'TimeSpyGt2P'{$category='graphics-test-2';$types=@('TimeSpyGt2P')}
                'TimeSpyCpuP'{$category='cpu-subtest';$types=@('TimeSpyCpuSection2P')}
            }
        }
        'time-spy-extreme' {
            switch -CaseSensitive ($workText) {
                'TimeSpyDemoX'{$category='demo';$types=@('TimeSpyDemoX')}
                'TimeSpyGt1X'{$category='graphics-test-1';$types=@('TimeSpyGt1X')}
                'TimeSpyGt2X'{$category='graphics-test-2';$types=@('TimeSpyGt2X')}
                'TimeSpyCpuX'{$category='cpu-subtest';$types=@('TimeSpyCpuSection0X')}
            }
        }
        'time-spy-custom' {
            switch -CaseSensitive ($workText) {
                'TimeSpyDemoC'{$category='demo';$types=@('TimeSpyDemoC')}
                'TimeSpyGt1C'{$category='graphics-test-1';$types=@('TimeSpyGt1Custom')}
                'TimeSpyGt2C'{$category='graphics-test-2';$types=@('TimeSpyGt2Custom')}
                'TimeSpyCpuC'{$category='cpu-subtest';$types=@('TimeSpyCpuSection2Custom')}
            }
        }
        'steel-nomad-stress-test' { if($workText -ceq 'SteelNomadGt1LoopDX'){$category='stress-loop';$types=@('SteelNomadGt1LoopDX')} }
    }
    if ($null -eq $category) { return $null }
    return [pscustomobject]@{Category=$category;ResultTypes=@($types);SetName=$setText;WorkloadName=$workText}
}

function Get-KnownResultScoreTags {
    $tags=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($test in @(
        @('SteelNomadDX','1.0'),@('SteelNomadDXLT','1.0'),@('SpeedWayP','1.1'),
        @('Time_SpyP','1.2'),@('Time_SpyX','1.2'),@('Time_SpyC','1.2')
    )){
        $known=Get-TestSpec -InternalName $test[0] -Version $test[1]
        if($null -eq $known){Stop-Safe -Kind internal -Code 'known-tag-table'}
        foreach($metric in @($known.Metrics)){
            [void]$tags.Add([string]$metric.PrimaryTag)
            foreach($checkTag in @($metric.CheckTags)){[void]$tags.Add([string]$checkTag)}
        }
    }
    foreach($stressTag in @(
        'SteelNomadStressTestDx12Stability','SteelNomadStressTestDx12BestScore','SteelNomadStressTestDx12WorstScore',
        'SteelNomadStressTestTestLoopsDone','SteelNomadStressTestDx12Passed','SteelNomadStressTestDx12GraphicsScoreForPass',
        'SteelNomadStressTestDx123DMarkScoreForPass','SteelNomadStressTestDx12GraphicsTest'
    )){[void]$tags.Add($stressTag)}
    return [pscustomobject]@{Tags=$tags}
}

function Read-SafeSettings {
    param($Arielle,$Spec)
    $benchmarkWhitelist=@('rendering_resolution','fullscreen','loop_count','is_looping_enabled','is_windowed','is_borderless','scaling_mode','enable_vsync','is_audio_enabled','run_all_performance_sections','test_id')
    $workloadWhitelist=@('rendering_resolution','swapchain_resolution','preset','edition','test_id','directx_feature_level','disable_async_compute','is_pso_cache_enabled','is_shader_cache_enabled','run_all_performance_sections','enable_vsync','is_looping_enabled','loop_count','max_gpu_count','allow_fail')
    $benchmark=[ordered]@{}
    $resolutions=New-Object 'System.Collections.Generic.List[object]'
    foreach($setting in @($Arielle.BenchmarkSettings)) {
        if ($benchmarkWhitelist -cnotcontains $setting.Name) { continue }
        $value=Convert-SafeSetting -Name $setting.Name -Raw $setting.Value
        if ($null -eq $value) { Add-UniqueReason $script:LimitedReasons 'setting-value-rejected'; continue }
        $benchmark[$setting.Name]=$value
        if ($setting.Name -ceq 'rendering_resolution') {
            [void]$resolutions.Add([ordered]@{scope='benchmark';kind='rendering';set=$null;workload=$null;width=$value.width;height=$value.height})
        }
    }
    $workloadSettings=New-Object 'System.Collections.Generic.List[object]'
    $presets=New-Object 'System.Collections.Generic.List[string]'
    foreach($workload in @($Arielle.Workloads)) {
        $definition=Get-AllowedWorkloadDefinition -Spec $Spec -SetName $workload.SetName -WorkloadName $workload.Name
        if ($null -eq $definition) {
            Add-UniqueReason $script:LimitedReasons 'unrecognized-workload-identity-omitted'
            continue
        }
        $safe=[ordered]@{}
        foreach($setting in @($workload.Settings)) {
            if ($workloadWhitelist -cnotcontains $setting.Name) { continue }
            $value=Convert-SafeSetting -Name $setting.Name -Raw $setting.Value
            if ($null -eq $value) { Add-UniqueReason $script:LimitedReasons 'setting-value-rejected'; continue }
            $safe[$setting.Name]=$value
            if ($setting.Name -ceq 'preset' -and $value -is [string]) {
                if (-not $presets.Contains($value)) { [void]$presets.Add($value) }
            }
            if ($setting.Name -ceq 'rendering_resolution' -or $setting.Name -ceq 'swapchain_resolution') {
                $kind=if($setting.Name -ceq 'rendering_resolution'){'rendering'}else{'swapchain'}
                [void]$resolutions.Add([ordered]@{scope='workload';kind=$kind;set=$workload.SetName;workload=$workload.Name;width=$value.width;height=$value.height})
            }
        }
        if ($safe.Count -gt 0) {
            [void]$workloadSettings.Add([ordered]@{set=$workload.SetName;workload=$workload.Name;settings=$safe})
        }
    }
    $preset=$null
    if ($presets.Count -eq 1) { $preset=$presets[0] }
    elseif ($presets.Count -gt 1) { Add-UniqueReason $script:Conflicts 'preset-conflict' }
    return [pscustomobject]@{Preset=$preset;Output=[ordered]@{benchmark=$benchmark;workloads=@($workloadSettings.ToArray());resolutions=@($resolutions.ToArray())}}
}

function Get-RunIdentityAssessment {
    param([AllowNull()][object]$ArielleIds,[AllowNull()][object]$ResultIds)
    $aRaw=@($ArielleIds);$rRaw=@($ResultIds)
    $aValid=New-Object 'System.Collections.Generic.List[string]'
    $rValid=New-Object 'System.Collections.Generic.List[string]'
    $invalid=0
    foreach($raw in $aRaw){
        $normalized=Get-ValidRunIdentity $raw
        if($null -ne $normalized){[void]$aValid.Add($normalized)}else{$invalid++}
    }
    foreach($raw in $rRaw){
        $normalized=Get-ValidRunIdentity $raw
        if($null -ne $normalized){[void]$rValid.Add($normalized)}else{$invalid++}
    }
    $alias=$null;$consistent=$null;$conflictReasons=New-Object 'System.Collections.Generic.List[string]';$limitedReasons=New-Object 'System.Collections.Generic.List[string]'
    $aDistinct=@($aValid.ToArray()|Sort-Object -Unique);$rDistinct=@($rValid.ToArray()|Sort-Object -Unique)
    if($invalid -gt 0){
        $consistent=$false;Add-UniqueReason $conflictReasons 'run-identity-format-invalid'
        if($aDistinct.Count -gt 1 -or $rDistinct.Count -gt 1 -or ($aDistinct.Count -eq 1 -and $rDistinct.Count -eq 1 -and $aDistinct[0] -cne $rDistinct[0])){Add-UniqueReason $conflictReasons 'run-identity-conflict'}
    } elseif($aDistinct.Count -gt 1 -or $rDistinct.Count -gt 1){
        $consistent=$false;Add-UniqueReason $conflictReasons 'run-identity-conflict'
    } elseif($aRaw.Count -eq 0 -and $rRaw.Count -eq 0){
        Add-UniqueReason $limitedReasons 'run-identity-unavailable'
    } elseif($aRaw.Count -eq 0 -or $rRaw.Count -eq 0){
        Add-UniqueReason $limitedReasons 'run-identity-incomplete'
    } elseif($aDistinct[0] -cne $rDistinct[0]){
        $consistent=$false;Add-UniqueReason $conflictReasons 'run-identity-conflict'
    } else {
        $consistent=$true;$alias=Get-RunAlias $aDistinct[0]
    }
    return [pscustomobject]@{Consistent=$consistent;Alias=$alias;ConflictReasons=@($conflictReasons.ToArray());LimitedReasons=@($limitedReasons.ToArray())}
}

function Get-CategoryAssessment {
    param($Observed,[string]$Category,[string[]]$AllowedUnits)
    $records=@($Observed|Where-Object{$_.Category -ceq $Category})
    if($records.Count -eq 0){return [pscustomobject]@{State='missing';Record=$null;Reasons=@('required-workload-result-missing')}}
    if($records.Count -gt 1){return [pscustomobject]@{State='conflict';Record=$null;Reasons=@('duplicate-required-workload')}}
    $record=$records[0];$reasons=New-Object 'System.Collections.Generic.List[string]'
    if($record.StatusCode -cne '0'){
        if([string]::IsNullOrWhiteSpace([string]$record.StatusCode)){Add-UniqueReason $reasons 'workload-status-missing'}else{Add-UniqueReason $reasons 'workload-status-nonzero'}
        return [pscustomobject]@{State='status-invalid';Record=$record;Reasons=@($reasons.ToArray())}
    }
    if($record.UnitState -ceq 'missing'){return [pscustomobject]@{State='unit-missing';Record=$record;Reasons=@('explicit-unit-missing')}}
    if($record.UnitState -cne 'valid'){return [pscustomobject]@{State='unit-invalid';Record=$record;Reasons=@('explicit-unit-invalid')}}
    if($AllowedUnits -cnotcontains $record.Unit){return [pscustomobject]@{State='unit-invalid';Record=$record;Reasons=@('explicit-unit-invalid-for-field')}}
    if($null -eq (ConvertTo-InvariantDecimal $record.Value)){return [pscustomobject]@{State='value-invalid';Record=$record;Reasons=@('invalid-workload-result-number')}}
    return [pscustomobject]@{State='valid';Record=$record;Reasons=@()}
}

function Get-ScoreFieldStatusForRun {
    param([string]$Lifecycle)
    if ($Lifecycle -ceq 'canceled') { return 'canceled-run' }
    if ($Lifecycle -ceq 'failed') { return 'failed-run' }
    if ($Lifecycle -ceq 'incomplete') { return 'incomplete-run' }
    if ($Lifecycle -ceq 'unknown') { return 'unknown-run' }
    return 'invalid-run'
}

function New-ScoreEntry {
    param($Metric,[AllowNull()][object]$ReportedRaw,[AllowNull()][object]$PreciseRaw,[AllowNull()][object]$Unit,[string]$Status,[string[]]$Reasons)
    $reportedCanonical=ConvertTo-CanonicalDecimalString $ReportedRaw
    $preciseCanonical=ConvertTo-CanonicalDecimalString $PreciseRaw
    $value=$null
    if ($Status -ceq 'valid') { $value=$preciseCanonical }
    $entry=[ordered]@{key=$Metric.Key;label=$Metric.Label;kind=$Metric.Kind;status=$Status;value=$value;reportedValue=$reportedCanonical;unit=$Unit}
    if (@($Reasons).Count -gt 0) { $entry.reasonCodes=@($Reasons) }
    return $entry
}

function Invoke-Read3DMarkResult {
    param([AllowNull()][object]$InputPath)
    $sourceBytes = Read-BoundedSourceBytes -InputPath ([string]$InputPath)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $sourceHash = [BitConverter]::ToString($sha.ComputeHash($sourceBytes)).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
    $central = @(Read-ZipCentralDirectory -Bytes $sourceBytes)
    $known=@('Result.xml','Arielle.xml','SI.xml','hash.txt','Monitoring.csv','RawMonitoringData.json','product-info-level.log')
    $byName=@{}
    foreach($entry in $central) {
        if ($known -cnotcontains $entry.Name) { Stop-Safe -Kind reject -Code ('unexpected-archive-member:' + $entry.Name) }
        $byName[$entry.Name]=$entry
    }
    if (-not $byName.ContainsKey('Result.xml') -or -not $byName.ContainsKey('Arielle.xml')) {
        Stop-Safe -Kind reject -Code 'missing-core-member'
    }
    Add-Type -AssemblyName System.IO.Compression
    $archive=$null
    $zipMemory=$null
    $archiveMap=@{}
    try {
        $zipMemory=[IO.MemoryStream]::new($sourceBytes,$false)
        try { $archive=[System.IO.Compression.ZipArchive]::new($zipMemory,[System.IO.Compression.ZipArchiveMode]::Read,$true) }
        catch {
            if($script:FailureKind){throw}
            Stop-Safe -Kind reject -Code 'invalid-zip'
        }
        foreach($entry in @($archive.Entries)) {
            if ($archiveMap.ContainsKey($entry.FullName)) { Stop-Safe -Kind reject -Code 'duplicate-archive-member' }
            $archiveMap[$entry.FullName]=$entry
        }
        if ($archiveMap.Count -ne $central.Count) { Stop-Safe -Kind reject -Code 'zip-entry-count-mismatch' }
        foreach($meta in $central) {
            if (-not $archiveMap.ContainsKey($meta.Name)) { Stop-Safe -Kind reject -Code 'zip-entry-name-mismatch' }
        }
        $resultBytes=Read-ZipEntryBytes -Entry $archiveMap['Result.xml'] -DeclaredBytes $byName['Result.xml'].UncompressedBytes -MaximumBytes $script:MaxResultXmlBytes -LogicalName 'Result.xml'
        $arielleBytes=Read-ZipEntryBytes -Entry $archiveMap['Arielle.xml'] -DeclaredBytes $byName['Arielle.xml'].UncompressedBytes -MaximumBytes $script:MaxArielleXmlBytes -LogicalName 'Arielle.xml'
    }
    finally {
        if($null -ne $archive){$archive.Dispose()}
        if($null -ne $zipMemory){$zipMemory.Dispose()}
    }
    $resultDoc=Get-SafeXmlDocument -Bytes $resultBytes -LogicalName 'Result.xml'
    $arielleDoc=Get-SafeXmlDocument -Bytes $arielleBytes -LogicalName 'Arielle.xml'
    $resultData=Read-ResultDocument -Document $resultDoc
    $arielleData=Read-ArielleDocument -Document $arielleDoc
    $applicationVersion=$null
    $appRaw=[string]$arielleData.Info['application_version']
    if($appRaw -cmatch '\A2\.32\.[0-9]{4}(?: s64)?\z'){$applicationVersion=$appRaw}
    elseif(-not [string]::IsNullOrEmpty($appRaw)){Add-UniqueReason $script:LimitedReasons 'application-version-rejected'}
    $internalName=$null;$testVersion=$null;$runType=$null
    if(@($arielleData.Tests).Count -eq 1){
        $testNode=$arielleData.Tests[0]
        if(Test-SafeToken -Value $testNode.Name){$internalName=[string]$testNode.Name}
        if(Test-SafeToken -Value $testNode.Version){$testVersion=[string]$testNode.Version}
        if($testNode.RunType -ceq 'EXPLICIT'){$runType='EXPLICIT'}
        elseif(-not [string]::IsNullOrEmpty($testNode.RunType)){Add-UniqueReason $script:LimitedReasons 'run-type-rejected'}
    } elseif(@($arielleData.Tests).Count -gt 1){Add-UniqueReason $script:Conflicts 'test-identity-conflict'}
    $spec=Get-TestSpec -InternalName $internalName -Version $testVersion
    if($null -eq $spec){
        # Unknown or version-mismatched records stay metadata-only.
        $identity=Get-RunIdentityAssessment -ArielleIds $arielleData.RunIds -ResultIds $resultData.RunIds
        $unsupportedReasons=New-Object 'System.Collections.Generic.List[string]'
        [void]$unsupportedReasons.Add('unsupported-test-or-version')
        foreach($reason in @($identity.ConflictReasons+$identity.LimitedReasons)){Add-UniqueReason $unsupportedReasons $reason}
        $start=Get-EmbeddedTime $arielleData.Info['benchmark_start_time']
        $end=Get-EmbeddedTime $arielleData.Info['benchmark_finish_time']
        $duration=$null;$durationScope='unavailable'
        if($start.Valid -and $end.Valid){
            $ticks=[decimal]$end.UtcTicks-[decimal]$start.UtcTicks
            if($ticks -ge 0){$duration=ConvertTo-CanonicalDecimalString ([decimal]($ticks/[decimal]10000000));$durationScope='whole-run-envelope'}
        }
        return [ordered]@{
            schemaVersion=$script:SchemaVersion
            parser=[ordered]@{name='pchw-3dmark-result-reader';version=$script:ReaderVersion;status=$(if($identity.ConflictReasons.Count -gt 0){'conflict'}else{'limited'});capability='metadata-only';structureVersion='3dmark-result-core-v1';hardwareRequested=$false}
            source=[ordered]@{type='local-3dmark-result';bytes=[int64]$sourceBytes.Length;sha256=$sourceHash;runAlias=$identity.Alias;runIdentityCrossMemberConsistent=$identity.Consistent;membersRead=@('Result.xml','Arielle.xml')}
            test=[ordered]@{projectKey='unknown';projectName=$null;internalName=$null;version=$null;applicationVersion=$applicationVersion;mode='unknown';preset=$null;runType=$null}
            times=[ordered]@{start=$start.Output;finish=$end.Output;duration=[ordered]@{wallClockSeconds=$duration;scope=$durationScope;workloadSpecificSeconds=$null}}
            settings=[ordered]@{benchmark=[ordered]@{};workloads=@();resolutions=@()}
            run=[ordered]@{status=$(if($identity.ConflictReasons.Count -gt 0){'conflict'}else{'unsupported'});reasonCodes=@($unsupportedReasons.ToArray());localConsistency=[ordered]@{status=$(if($identity.ConflictReasons.Count -gt 0){'conflict'}else{'limited'});reasonCodes=@($unsupportedReasons.ToArray())};officialValidity='unverified'}
            scores=@()
            stress=$null
            limitations=@(@('official-online-validity-unverified','hardware-summary-not-included','embedded-monitoring-not-included','unsupported-test-or-version-not-interpreted')+@($identity.LimitedReasons))
        }
    }
    if(@($arielleData.Tests).Count -ne 1){Add-UniqueReason $script:LimitedReasons 'test-identity-missing-or-ambiguous'}
    $settings=Read-SafeSettings -Arielle $arielleData -Spec $spec
    # Run identity is compared only in memory; raw values never enter output.
    $identity=Get-RunIdentityAssessment -ArielleIds $arielleData.RunIds -ResultIds $resultData.RunIds
    $runAlias=$identity.Alias;$identityConsistent=$identity.Consistent
    foreach($reason in @($identity.ConflictReasons)){Add-UniqueReason $script:Conflicts $reason}
    foreach($reason in @($identity.LimitedReasons)){Add-UniqueReason $script:LimitedReasons $reason}
    if($resultData.DuplicateConflict){Add-UniqueReason $script:Conflicts 'result-document-field-conflict'}
    $start=Get-EmbeddedTime $arielleData.Info['benchmark_start_time']
    $end=Get-EmbeddedTime $arielleData.Info['benchmark_finish_time']
    if(-not $start.Valid){Add-UniqueReason $script:Conflicts 'start-time-invalid'}
    if(-not $end.Valid){Add-UniqueReason $script:Conflicts 'finish-time-invalid'}
    $wallSeconds=$null;$timeScope='unavailable'
    if($start.Valid -and $end.Valid){
        $tickDelta=[decimal]$end.UtcTicks-[decimal]$start.UtcTicks
        if($tickDelta -ge 0){$wallSeconds=ConvertTo-CanonicalDecimalString ([decimal]($tickDelta/[decimal]10000000));$timeScope='whole-run-envelope'}
        else{Add-UniqueReason $script:Conflicts 'finish-before-start'}
    }
    # Build only verified workload identities. Raw names/units never become output.
    $observed=New-Object 'System.Collections.Generic.List[object]'
    $stressRecords=New-Object 'System.Collections.Generic.List[object]'
    $categoryEvidenceCount=@{}
    $unknownWorkloadStatus=$false
    $workloadStatusMissing=$false
    foreach($workload in @($arielleData.Workloads)){
        $definition=Get-AllowedWorkloadDefinition -Spec $spec -SetName $workload.SetName -WorkloadName $workload.Name
        if($null -eq $definition){continue}
        foreach($record in @($workload.Records)){
            $primary=$record.PrimaryRaw
            $primaryPresent=($null -ne $primary -and $primary -ne '')
            $code=[string]$record.StatusCode
            $codePresent=(-not [string]::IsNullOrWhiteSpace($code))
            if($codePresent -and $code -cne '0'){$unknownWorkloadStatus=$true}
            $unitRaw=([string]$record.PrimaryUnit).Trim()
            $unitState='missing';$unit=$null
            if(-not [string]::IsNullOrWhiteSpace($unitRaw)){
                $canonicalUnit=$unitRaw.ToLowerInvariant()
                if($canonicalUnit -ceq 'fps' -or $canonicalUnit -ceq 'ms'){$unitState='valid';$unit=$canonicalUnit}
                else{$unitState='unrecognized'}
            }
            if($definition.Category -ceq 'demo'){
                if($primaryPresent){Add-UniqueReason $script:LimitedReasons 'demo-result-not-interpreted'}
                continue
            }
            if($definition.Category -ceq 'stress-loop'){
                [void]$stressRecords.Add([pscustomobject]@{Value=$primary;PrimaryPresent=$primaryPresent;Unit=$unit;UnitState=$unitState;StatusCode=$record.StatusCode;PassIndex=$record.PassIndex;ResultType=$record.ResultType;ExpectedTypes=$definition.ResultTypes})
                continue
            }
            $hasEvidence=$primaryPresent -or ($codePresent -and $code -cne '0')
            if($definition.ResultTypes -cnotcontains [string]$record.ResultType){
                if($primaryPresent){Add-UniqueReason $script:Conflicts 'workload-identity-result-type-conflict'}
                continue
            }
            if(-not $categoryEvidenceCount.ContainsKey($definition.Category)){$categoryEvidenceCount[$definition.Category]=0}
            $categoryEvidenceCount[$definition.Category]=[int]$categoryEvidenceCount[$definition.Category]+1
            if($hasEvidence -and -not $codePresent){$workloadStatusMissing=$true}
            if($primaryPresent -and $null -eq (ConvertTo-CanonicalDecimalString $primary)){Add-UniqueReason $script:Conflicts 'invalid-workload-result-number'}
            if($primaryPresent){
                [void]$observed.Add([pscustomobject]@{Category=$definition.Category;Value=$primary;Unit=$unit;UnitState=$unitState;StatusCode=$code;PassIndex=$record.PassIndex})
            }
        }
    }
    $runErrors=@($arielleData.RunErrors)
    $statusCodes=New-Object 'System.Collections.Generic.List[string]'
    $lifecycle='unknown'
    if(@($runErrors | Where-Object { $_ -match '^(?i:CANCEL|CANCELED|CANCELLED)$' }).Count -gt 0){
        $lifecycle='canceled';[void]$statusCodes.Add('run-errors-cancel')
    } elseif(@($runErrors).Count -gt 0){
        $lifecycle='failed';[void]$statusCodes.Add('run-errors-failure')
    } elseif($unknownWorkloadStatus -and $observed.Count -eq 0){
        $lifecycle='failed';[void]$statusCodes.Add('workload-status-nonzero')
    }
    $categoryAssessment=@{}
    if($spec.Mode -ceq 'standard' -or $spec.Mode -ceq 'custom'){
        $requiredKeys=New-Object 'System.Collections.Generic.List[string]'
        if($spec.ExpectedGraphics -eq 1){[void]$requiredKeys.Add('graphics-subtest-1')}
        else{[void]$requiredKeys.Add('graphics-test-1');[void]$requiredKeys.Add('graphics-test-2')}
        if($spec.ExpectedCpu){[void]$requiredKeys.Add('cpu-subtest')}
        $missingRequired=$false;$duplicateRequired=$false;$invalidUnit=$false
        foreach($key in $requiredKeys){
            $allowedUnits=if($key -ceq 'cpu-subtest'){@('fps','ms')}else{@('fps')}
            $assessment=Get-CategoryAssessment -Observed $observed -Category $key -AllowedUnits $allowedUnits
            $categoryAssessment[$key]=$assessment
            if($assessment.State -ceq 'missing'){$missingRequired=$true}
            elseif($assessment.State -ceq 'conflict'){$duplicateRequired=$true;Add-UniqueReason $script:Conflicts 'duplicate-required-workload'}
            elseif($assessment.State -ceq 'unit-missing' -or $assessment.State -ceq 'unit-invalid'){
                $invalidUnit=$true
                if($key -ceq 'cpu-subtest'){Add-UniqueReason $script:Conflicts 'cpu-subtest-unit-invalid'}
                else{Add-UniqueReason $script:Conflicts 'graphics-subtest-unit-conflict'}
            }
        }
        if($spec.Mode -ceq 'custom'){
            $cpuEvidence=if($categoryEvidenceCount.ContainsKey('cpu-subtest')){[int]$categoryEvidenceCount['cpu-subtest']}else{0}
            if($cpuEvidence -gt 0){
                $cpuAssessment=Get-CategoryAssessment -Observed $observed -Category 'cpu-subtest' -AllowedUnits @('fps','ms')
                $categoryAssessment['cpu-subtest']=$cpuAssessment
                if($cpuAssessment.State -ceq 'conflict'){Add-UniqueReason $script:Conflicts 'duplicate-required-workload'}
                elseif($cpuAssessment.State -ceq 'unit-missing' -or $cpuAssessment.State -ceq 'unit-invalid'){Add-UniqueReason $script:Conflicts 'cpu-subtest-unit-invalid'}
            }
        }
        if($missingRequired){Add-UniqueReason $statusCodes 'required-workload-result-missing'}
        if($duplicateRequired){Add-UniqueReason $statusCodes 'duplicate-required-workload'}
        if($unknownWorkloadStatus){Add-UniqueReason $statusCodes 'workload-status-nonzero'}
        if($workloadStatusMissing){Add-UniqueReason $statusCodes 'workload-status-missing'}
        if($lifecycle -eq 'unknown'){
            if($script:Conflicts.Count -gt 0){$lifecycle='conflict'}
            elseif($unknownWorkloadStatus){$lifecycle='failed'}
            elseif($missingRequired -or $workloadStatusMissing){$lifecycle='incomplete'}
            else{$lifecycle='completed'}
        }
    }
    # Score maps and precision reconciliation.
    $scoreTags=$resultData.ScoreTags
    $knownResultScoreTags=(Get-KnownResultScoreTags).Tags
    $topByCategory=@{
        overall=New-Object 'System.Collections.Generic.List[object]';
        graphics=New-Object 'System.Collections.Generic.List[object]';
        cpu=New-Object 'System.Collections.Generic.List[object]'
    }
    $invalidTopCategories=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($top in @($arielleData.TopResults)){
        $category=$null
        if($spec.Mode -cne 'stress-test'){
            if($top.Name -cmatch 'OverallScore|3DMarkScore'){$category='overall'}
            elseif($top.Name -cmatch 'GraphicsScore'){$category='graphics'}
            elseif($top.Name -cmatch 'CpuScore|CPUScore'){$category='cpu'}
            if($null -ne $category){
                $canonical=ConvertTo-CanonicalDecimalString $top.Value
                if($null -eq $canonical -or ($top.StatusCode -ne '' -and $top.StatusCode -cne '0')){
                    [void]$invalidTopCategories.Add($category)
                    Add-UniqueReason $script:Conflicts ('top-result-invalid:' + $category)
                } else {[void]$topByCategory[$category].Add([pscustomobject]@{Raw=$top.Value;Canonical=$canonical;Name=$top.Name;Pass=$top.PassIndex})}
            } elseif($top.Name -notmatch '^(SpeedWay|SteelNomad|TimeSpy)'){Add-UniqueReason $script:LimitedReasons 'unexpected-top-level-result'}
        } elseif($top.Name -notmatch '^SteelNomadStressTest(?:DX|Overall|Graphics|Stability|BestScore|WorstScore|LoopsDone|Pass)') {
            Add-UniqueReason $script:LimitedReasons 'unexpected-top-level-result'
        }
    }
    $scores=New-Object 'System.Collections.Generic.List[object]'
    if($spec.Mode -ne 'stress-test'){
        $allowedResultTags=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach($metric in @($spec.Metrics)){
            [void]$allowedResultTags.Add($metric.PrimaryTag)
            foreach($tag in @($metric.CheckTags)){[void]$allowedResultTags.Add($tag)}
            $reportedRaw=if($scoreTags.ContainsKey($metric.PrimaryTag)){[string]$scoreTags[$metric.PrimaryTag]}else{$null}
            $reportedCanonical=ConvertTo-CanonicalDecimalString $reportedRaw
            $reportedNumber=ConvertTo-InvariantDecimal $reportedRaw
            $fieldReasons=New-Object 'System.Collections.Generic.List[string]'
            foreach($tag in @($metric.CheckTags)){
                if($scoreTags.ContainsKey($tag)){
                    $checkCanonical=ConvertTo-CanonicalDecimalString ([string]$scoreTags[$tag])
                    if($null -eq $reportedNumber -or $null -eq $checkCanonical -or (ConvertTo-InvariantDecimal $checkCanonical) -ne $reportedNumber){
                        Add-UniqueReason $fieldReasons 'pass-score-conflict'
                    }
                }
            }
            $preciseRaw=$null;$unit='score';$subtestRecord=$null;$componentGate='valid'
            if($metric.Kind -ceq 'component'){
                if($invalidTopCategories.Contains([string]$metric.TopCategory)){Add-UniqueReason $fieldReasons 'top-result-conflict'}
                $tops=$topByCategory[$metric.TopCategory].ToArray()
                if($tops.Count -gt 0){
                    $preciseRaw=$tops[0].Raw
                    $preciseNum=ConvertTo-InvariantDecimal $preciseRaw
                    foreach($top in $tops){
                        if((ConvertTo-InvariantDecimal $top.Raw) -ne $preciseNum){Add-UniqueReason $fieldReasons 'component-precision-conflict'}
                    }
                    if($null -eq $reportedNumber -or $null -eq $preciseNum -or $preciseNum -ne $reportedNumber){Add-UniqueReason $fieldReasons 'result-arielle-score-conflict'}
                } else {$preciseRaw=$reportedRaw}
            } else {
                $assessment=if($categoryAssessment.ContainsKey($metric.Key)){$categoryAssessment[$metric.Key]}else{$null}
                if($null -eq $assessment){
                    $unit=$null
                } elseif($assessment.State -ceq 'valid'){
                    $subtestRecord=$assessment.Record;$preciseRaw=$subtestRecord.Value;$unit=$subtestRecord.Unit
                } elseif($assessment.State -ceq 'conflict'){
                    Add-UniqueReason $fieldReasons 'duplicate-subtest-result';$unit=$null
                } elseif($assessment.State -ceq 'unit-missing' -or $assessment.State -ceq 'unit-invalid'){
                    Add-UniqueReason $fieldReasons 'explicit-unit-missing-or-invalid';$unit=$null
                } elseif($assessment.State -ceq 'status-invalid'){
                    foreach($reason in $assessment.Reasons){Add-UniqueReason $fieldReasons $reason};$unit=$null
                } elseif($assessment.State -ceq 'value-invalid'){
                    Add-UniqueReason $fieldReasons 'invalid-workload-result-number';$unit=$null
                } else {$unit=$null}
                if($null -ne $reportedNumber -and $null -ne $preciseRaw -and $null -ne $unit){
                    $preciseNum=ConvertTo-InvariantDecimal $preciseRaw
                    if($null -eq $preciseNum -or -not (Test-DisplayedDecimalEquivalent -MorePrecise $preciseNum -DisplayedText $reportedRaw)){
                        Add-UniqueReason $fieldReasons 'subtest-display-rounding-conflict'
                    }
                }
            }
            if($metric.Kind -ceq 'component'){
                $dependencyKeys=@()
                if($metric.Key -ceq 'cpu'){$dependencyKeys=@('cpu-subtest')}
                elseif($metric.Key -ceq 'graphics' -or ($metric.Key -ceq 'overall' -and $spec.ExpectedGraphics -eq 1)){$dependencyKeys=@($spec.Metrics|Where-Object{$_.Key -clike 'graphics-*'}|ForEach-Object{$_.Key})}
                else{$dependencyKeys=@('graphics-test-1','graphics-test-2');if($spec.ExpectedCpu){$dependencyKeys+=@('cpu-subtest')}}
                foreach($dependency in $dependencyKeys){
                    $dep=if($categoryAssessment.ContainsKey($dependency)){$categoryAssessment[$dependency]}else{$null}
                    if($null -eq $dep -or $dep.State -cne 'valid'){
                        if($null -ne $dep -and ($dep.State -ceq 'conflict' -or $dep.State -ceq 'unit-invalid' -or $dep.State -ceq 'unit-missing' -or $dep.State -ceq 'value-invalid' -or $dep.State -ceq 'status-invalid')){$componentGate='conflict'}
                        elseif($componentGate -ceq 'valid'){$componentGate='missing'}
                    }
                }
            }
            foreach($reason in $fieldReasons){Add-UniqueReason $script:Conflicts $reason}
            $status='valid'
            if($fieldReasons.Count -gt 0){$status='conflict'}
            elseif($lifecycle -cin @('canceled','failed')){$status=Get-ScoreFieldStatusForRun $lifecycle;Add-UniqueReason $fieldReasons 'run-not-validly-completed'}
            elseif($spec.Mode -ceq 'custom' -and $metric.Key -ceq 'cpu' -and (-not $categoryEvidenceCount.ContainsKey('cpu-subtest') -or [int]$categoryEvidenceCount['cpu-subtest'] -eq 0)){
                $status='not-run';Add-UniqueReason $fieldReasons 'cpu-workload-not-executed'
            }
            elseif($metric.Kind -ceq 'component' -and $componentGate -ceq 'conflict'){$status='conflict';Add-UniqueReason $fieldReasons 'required-workload-conflict'}
            elseif($metric.Kind -ceq 'component' -and $componentGate -ceq 'missing'){
                if($lifecycle -ceq 'conflict'){$status='conflict';Add-UniqueReason $fieldReasons 'required-workload-conflict'}
                elseif($lifecycle -eq 'incomplete'){$status='incomplete-run';Add-UniqueReason $fieldReasons 'required-workload-result-missing'}
                else{$status='conflict';Add-UniqueReason $fieldReasons 'required-workload-conflict'}
            }
            elseif($null -ne $reportedNumber -and $reportedNumber -lt 0){$status='invalid';Add-UniqueReason $fieldReasons 'negative-score'}
            elseif($spec.Mode -ceq 'custom' -and $metric.Key -ceq 'overall'){
                if($reportedNumber -eq 0){$status='not-computed';Add-UniqueReason $fieldReasons 'custom-overall-not-calculated'}
                else{$status='invalid';Add-UniqueReason $fieldReasons 'custom-overall-unexpected-value'}
            } elseif($null -eq $reportedNumber){
                $status='missing';Add-UniqueReason $fieldReasons 'reported-score-missing'
            } elseif($metric.Kind -ceq 'subtest' -and $null -eq $subtestRecord){
                if($lifecycle -ceq 'conflict' -and ($fieldReasons -contains 'duplicate-subtest-result' -or $fieldReasons -contains 'workload-status-nonzero' -or $fieldReasons -contains 'workload-status-missing' -or $fieldReasons -contains 'invalid-workload-result-number' -or $fieldReasons -contains 'explicit-unit-missing-or-invalid')){$status='conflict'}
                else{$status='missing';Add-UniqueReason $fieldReasons 'subtest-result-missing'}
            } elseif($metric.Kind -ceq 'subtest' -and ($null -eq $unit -or $metric.Key -cne 'cpu-subtest' -and $unit -cne 'fps')){
                $status='invalid';Add-UniqueReason $fieldReasons 'explicit-unit-missing-or-invalid'
            }
            $entry=New-ScoreEntry -Metric $metric -ReportedRaw $reportedRaw -PreciseRaw $preciseRaw -Unit $unit -Status $status -Reasons $fieldReasons.ToArray()
            [void]$scores.Add($entry)
        }
        foreach($tag in @($scoreTags.Keys)){
            if(-not $allowedResultTags.Contains($tag)){
                if($knownResultScoreTags.Contains($tag)){Add-UniqueReason $script:Conflicts 'project-score-field-conflict'}
                else{Add-UniqueReason $script:LimitedReasons 'unexpected-result-score-field'}
            }
        }
    }
    $stressOutput=$null;$protocolPassed=$null
    if($spec.Mode -ceq 'stress-test'){
        function Get-StressTag {
            param($Name)
            if($scoreTags.ContainsKey($Name)){
                $text=[string]$scoreTags[$Name]
                if(-not [string]::IsNullOrWhiteSpace($text)){return $text}
            }
            return $null
        }
        $stressDefs=@(
            [pscustomobject]@{Key='stability';Label='Stability';Tag='SteelNomadStressTestDx12Stability';TopPattern='Stability';Unit='percent'},
            [pscustomobject]@{Key='bestScore';Label='Best Score';Tag='SteelNomadStressTestDx12BestScore';TopPattern='BestScore';Unit='score'},
            [pscustomobject]@{Key='worstScore';Label='Worst Score';Tag='SteelNomadStressTestDx12WorstScore';TopPattern='WorstScore';Unit='score'},
            [pscustomobject]@{Key='loopsDone';Label='Loops Done';Tag='SteelNomadStressTestTestLoopsDone';TopPattern='LoopsDone';Unit='count'},
            [pscustomobject]@{Key='passed';Label='Passed';Tag='SteelNomadStressTestDx12Passed';TopPattern='Pass';Unit='pass-flag'}
        )
        $allowedStressTags=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach($def in $stressDefs){[void]$allowedStressTags.Add($def.Tag)}
        foreach($tag in @('SteelNomadStressTestDx12GraphicsScoreForPass','SteelNomadStressTestDx123DMarkScoreForPass','SteelNomadStressTestDx12GraphicsTest')){[void]$allowedStressTags.Add($tag)}
        foreach($tag in @($scoreTags.Keys)){
            if(-not $allowedStressTags.Contains($tag)){
                if($knownResultScoreTags.Contains($tag)){Add-UniqueReason $script:Conflicts 'project-score-field-conflict'}
                else{Add-UniqueReason $script:LimitedReasons 'unexpected-result-score-field'}
            }
        }
        $stressRaw=@{}
        foreach($def in $stressDefs){$stressRaw[$def.Key]=Get-StressTag $def.Tag}
        $loopsNumber=ConvertTo-InvariantDecimal $stressRaw['loopsDone']
        $passNumber=ConvertTo-InvariantDecimal $stressRaw['passed']
        $bestNumber=ConvertTo-InvariantDecimal $stressRaw['bestScore']
        $worstNumber=ConvertTo-InvariantDecimal $stressRaw['worstScore']
        $stabilityNumber=ConvertTo-InvariantDecimal $stressRaw['stability']
        $summaryInvalid=@{}
        if($null -ne $stressRaw['stability'] -and ($null -eq $stabilityNumber -or $stabilityNumber -lt 0 -or $stabilityNumber -gt 100)){$summaryInvalid['stability']='stress-stability-invalid'}
        if($null -ne $stressRaw['bestScore'] -and ($null -eq $bestNumber -or $bestNumber -lt 0)){$summaryInvalid['bestScore']='stress-best-score-invalid'}
        if($null -ne $stressRaw['worstScore'] -and ($null -eq $worstNumber -or $worstNumber -lt 0)){$summaryInvalid['worstScore']='stress-worst-score-invalid'}
        if($null -ne $bestNumber -and $null -ne $worstNumber -and $bestNumber -ge 0 -and $worstNumber -ge 0 -and $bestNumber -lt $worstNumber){
            $summaryInvalid['bestScore']='stress-best-worst-conflict';$summaryInvalid['worstScore']='stress-best-worst-conflict'
        }
        if($null -ne $stressRaw['loopsDone'] -and ($null -eq $loopsNumber -or $loopsNumber -le 0 -or $loopsNumber -ne [Math]::Truncate($loopsNumber))){$summaryInvalid['loopsDone']='stress-loops-done-invalid'}
        if($null -ne $stressRaw['passed'] -and ($null -eq $passNumber -or ($passNumber -ne 0 -and $passNumber -ne 1))){$summaryInvalid['passed']='pass-flag-invalid'}
        $recordedPrimary=@($stressRecords|Where-Object{$_.PrimaryPresent})
        $loopUnitsOk=($stressRecords.Count -gt 0)
        $seenPass=New-Object 'System.Collections.Generic.HashSet[string]'
        foreach($record in $stressRecords.ToArray()){
            if([string]::IsNullOrWhiteSpace([string]$record.StatusCode)){Add-UniqueReason $statusCodes 'stress-loop-status-missing'}
            if($record.ExpectedTypes -cnotcontains [string]$record.ResultType){Add-UniqueReason $script:Conflicts 'workload-identity-result-type-conflict'}
            if($record.UnitState -ceq 'missing'){Add-UniqueReason $script:Conflicts 'stress-loop-unit-missing';$loopUnitsOk=$false}
            elseif($record.UnitState -cne 'valid' -or $record.Unit -cne 'fps'){Add-UniqueReason $script:Conflicts 'stress-loop-unit-invalid';$loopUnitsOk=$false}
            if($record.PrimaryPresent){
                $primaryNumber=ConvertTo-InvariantDecimal $record.Value
                if($null -eq $primaryNumber -or $primaryNumber -lt 0){Add-UniqueReason $script:Conflicts 'invalid-workload-result-number'}
            } else {Add-UniqueReason $statusCodes 'stress-loop-record-incomplete'}
            $idx=[int]0
            if(-not [int]::TryParse([string]$record.PassIndex,[Globalization.NumberStyles]::None,[Globalization.CultureInfo]::InvariantCulture,[ref]$idx) -or $idx -lt 0){
                Add-UniqueReason $script:Conflicts 'stress-loop-identity-invalid'
            } elseif(-not $seenPass.Add([string]$idx)){Add-UniqueReason $script:Conflicts 'stress-loop-identity-duplicate'}
        }
        if($recordedPrimary.Count -lt $stressRecords.Count){Add-UniqueReason $statusCodes 'stress-loop-record-incomplete'}
        if($null -ne $loopsNumber -and $loopsNumber -eq [Math]::Truncate($loopsNumber) -and $loopsNumber -gt 0){
            [int64]$expectedLoops=[int64]$loopsNumber
            if($stressRecords.Count -lt $expectedLoops){Add-UniqueReason $statusCodes 'stress-loop-records-missing'}
            elseif($stressRecords.Count -gt $expectedLoops){Add-UniqueReason $script:Conflicts 'stress-loop-count-conflict';$summaryInvalid['loopsDone']='stress-loop-count-conflict'}
            if($stressRecords.Count -eq $expectedLoops -and $seenPass.Count -eq $expectedLoops){
                for($loopIndex=0;$loopIndex -lt $expectedLoops;$loopIndex++){if(-not $seenPass.Contains([string]$loopIndex)){Add-UniqueReason $statusCodes 'stress-loop-identity-set-incomplete';break}}
            }
        }
        if($stressRecords.Count -eq 0){Add-UniqueReason $statusCodes 'stress-loop-records-missing'}
        $stressFields=New-Object 'System.Collections.Generic.List[object]'
        foreach($def in $stressDefs){
            $reportedRaw=$stressRaw[$def.Key]
            $reportedNumber=ConvertTo-InvariantDecimal $reportedRaw
            $tops=@($arielleData.TopResults|Where-Object{$_.Name -ceq ('SteelNomadStressTest'+$def.TopPattern+'DX') -or $_.Name -ceq ('SteelNomadStressTest'+$def.TopPattern)})
            $preciseRaw=if($tops.Count -gt 0){[string]$tops[0].Value}else{$reportedRaw}
            $reasons=New-Object 'System.Collections.Generic.List[string]'
            if($tops.Count -gt 1){$nums=@($tops|ForEach-Object{ConvertTo-InvariantDecimal $_.Value}|Sort-Object -Unique);if($nums.Count -gt 1){Add-UniqueReason $reasons 'stress-summary-conflict'}}
            if(@($tops|Where-Object{[string]$_.StatusCode -cne '' -and [string]$_.StatusCode -cne '0'}).Count -gt 0){Add-UniqueReason $reasons 'stress-summary-status-invalid'}
            if($null -ne $reportedNumber -and $null -eq $reportedRaw){Add-UniqueReason $reasons 'stress-field-missing'}
            if($null -eq $reportedNumber){Add-UniqueReason $reasons 'stress-field-missing'}
            elseif($null -ne $preciseRaw){
                $pn=ConvertTo-InvariantDecimal $preciseRaw
                if($null -eq $pn -or -not (Test-DisplayedDecimalEquivalent -MorePrecise $pn -DisplayedText $reportedRaw)){Add-UniqueReason $reasons 'stress-display-rounding-conflict'}
            }
            if($summaryInvalid.ContainsKey($def.Key)){Add-UniqueReason $reasons $summaryInvalid[$def.Key]}
            $status='valid'
            if($lifecycle -cin @('canceled','failed')){$status=Get-ScoreFieldStatusForRun $lifecycle;Add-UniqueReason $reasons 'run-not-validly-completed'}
            elseif($reasons -contains 'stress-field-missing' -or $null -eq $reportedNumber){$status='missing'}
            elseif($reasons -contains 'stress-summary-status-invalid'){$status='invalid'}
            elseif($reasons -contains 'stress-summary-conflict' -or $reasons -contains 'stress-display-rounding-conflict' -or $reasons -contains 'stress-best-worst-conflict' -or $reasons -contains 'stress-loop-count-conflict'){$status='conflict'}
            elseif($reasons.Count -gt 0){$status='invalid'}
            foreach($reason in $reasons){if($status -cin @('conflict','invalid')){Add-UniqueReason $script:Conflicts $reason}}
            $entry=New-ScoreEntry -Metric ([pscustomobject]@{Key=$def.Key;Label=$def.Label;Kind='stress-protocol'}) -ReportedRaw $reportedRaw -PreciseRaw $preciseRaw -Unit $def.Unit -Status $status -Reasons $reasons.ToArray()
            [void]$stressFields.Add($entry)
        }
        $summaryMissing=($null -eq $stressRaw['stability'] -or $null -eq $stressRaw['bestScore'] -or $null -eq $stressRaw['worstScore'] -or $null -eq $stressRaw['loopsDone'] -or $null -eq $stressRaw['passed'])
        if($summaryMissing){Add-UniqueReason $statusCodes 'required-stress-result-missing'}
        if($lifecycle -eq 'unknown'){
            if($script:Conflicts.Count -gt 0){$lifecycle='conflict'}
            elseif($unknownWorkloadStatus){$lifecycle='failed';Add-UniqueReason $statusCodes 'workload-status-nonzero'}
            elseif($summaryMissing -or $statusCodes.Contains('stress-loop-status-missing') -or $statusCodes.Contains('stress-loop-records-missing') -or $statusCodes.Contains('stress-loop-record-incomplete') -or $statusCodes.Contains('stress-loop-identity-set-incomplete')){$lifecycle='incomplete'}
            else{$lifecycle='completed'}
        }
        if($script:Conflicts.Count -gt 0 -and $lifecycle -cnotin @('canceled','failed')){$lifecycle='conflict'}
        if($lifecycle -ceq 'completed' -and $script:Conflicts.Count -eq 0 -and -not $summaryMissing){
            if($null -ne $passNumber -and $passNumber -eq 1){$protocolPassed=$true}
            elseif($null -ne $passNumber -and $passNumber -eq 0){$protocolPassed=$false}
        }
        $rateUnit=if($loopUnitsOk -and $stressRecords.Count -gt 0){'fps'}else{$null}
        $stressOutput=[ordered]@{unitOfAnalysis='one-stress-protocol';protocolPassed=$protocolPassed;recordedLoopResults=$recordedPrimary.Count;recordedLoopRateUnit=$rateUnit;fields=@($stressFields.ToArray())}
    }
    if($script:Conflicts.Count -gt 0 -and $lifecycle -cnotin @('canceled','failed')){$lifecycle='conflict'}
    foreach($reason in $script:Conflicts){if($statusCodes -cnotcontains $reason){[void]$statusCodes.Add($reason)}}
    if($statusCodes.Count -eq 0){$statusCodes.Add('completed-with-required-local-evidence')}
    $parserStatus=if($lifecycle -eq 'conflict'){'conflict'}elseif($script:LimitedReasons.Count -gt 0){'limited'}else{'supported'}
    $localStatus=if($lifecycle -eq 'conflict'){'conflict'}elseif($spec.Mode -eq 'standard' -or $spec.Mode -eq 'custom'){
        if($lifecycle -eq 'completed'){'consistent'}elseif($script:LimitedReasons.Count -gt 0){'limited'}else{'consistent-with-noncompleted-run'}
    } else {if($lifecycle -eq 'completed'){'consistent'}elseif($script:LimitedReasons.Count -gt 0){'limited'}else{'consistent-with-noncompleted-run'}}
    $limits=New-Object 'System.Collections.Generic.List[string]'
    foreach($code in @('official-online-validity-unverified','hardware-summary-not-included','embedded-monitoring-not-included','whole-run-duration-not-pure-workload-time')){[void]$limits.Add($code)}
    foreach($code in $script:LimitedReasons){[void]$limits.Add($code)}
    return [ordered]@{
        schemaVersion=$script:SchemaVersion
        parser=[ordered]@{name='pchw-3dmark-result-reader';version=$script:ReaderVersion;status=$parserStatus;capability='core-result-v1';structureVersion='3dmark-result-core-v1';hardwareRequested=$false}
        source=[ordered]@{type='local-3dmark-result';bytes=[int64]$sourceBytes.Length;sha256=$sourceHash;runAlias=$runAlias;runIdentityCrossMemberConsistent=$identityConsistent;membersRead=@('Result.xml','Arielle.xml')}
        test=[ordered]@{projectKey=$spec.Key;projectName=$spec.Name;internalName=$spec.InternalName;version=$spec.Version;applicationVersion=$applicationVersion;mode=$spec.Mode;preset=$settings.Preset;runType=$runType}
        times=[ordered]@{start=$start.Output;finish=$end.Output;duration=[ordered]@{wallClockSeconds=$wallSeconds;scope=$timeScope;workloadSpecificSeconds=$null}}
        settings=$settings.Output
        run=[ordered]@{status=$lifecycle;reasonCodes=@($statusCodes.ToArray());localConsistency=[ordered]@{status=$localStatus;reasonCodes=@(($script:Conflicts.ToArray()+$script:LimitedReasons.ToArray())|Select-Object -Unique)};officialValidity='unverified'}
        scores=@($scores.ToArray())
        stress=$stressOutput
        limitations=@($limits.ToArray())
    }
}

# Discovery is opt-in. Never use a filename or file timestamp as benchmark evidence.
function Assert-ResultDirectory {
    param([string]$Root)
    if ($Root.Length -gt 960 -or $Root -notmatch '\A[A-Za-z]:\\[^\\]' -or
        $Root.Substring(3) -match '[:/*?"<>|\x00-\x1f]' -or
        $Root -match '\\(?:\.{1,2}|[^\\]*[. ])(?:\\|\z)' -or $Root.Contains('\\')) {
        Stop-Safe reject 'directory-syntax'
    }
    $drive=[IO.DriveInfo]::new($Root.Substring(0,3))
    if ($drive.DriveType -ne [IO.DriveType]::Fixed) { Stop-Safe reject 'directory-drive' }
    $psDrive=Get-PSDrive -Name $Root.Substring(0,1) -PSProvider FileSystem -ErrorAction Stop
    if ($psDrive.Root -ne $Root.Substring(0,3)) { Stop-Safe reject 'drive-mapping' }
    $current=$Root.Substring(0,3)
    foreach ($part in $Root.Substring(3).TrimEnd('\').Split('\')) {
        if ($part -match '^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') { Stop-Safe reject 'device' }
        $current=[IO.Path]::Combine($current,$part)
        $attrs=[IO.File]::GetAttributes($current)
        if (-not ([int]$attrs -band 16) -or ([int]$attrs -band $script:SkipAttributes)) { Stop-Safe reject 'directory-unsafe' }
    }
    return $current
}

function Get-ResultCandidate {
    param([IO.FileInfo]$Item)
    $Item.Refresh()
    if (-not $Item.Exists -or ([int]$Item.Attributes -band $script:SkipAttributes) -or
        $Item.Length -le 0 -or $Item.Length -gt $script:MaxInputBytes -or $Item.FullName.Length -gt 1024) {return $null}
    $stamp=$Item.LastWriteTimeUtc
    $key='{0}|{1}|{2}|{3}' -f $Item.FullName,$Item.Length,$stamp.Ticks,$Item.CreationTimeUtc.Ticks
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $id=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::Unicode.GetBytes($key))).Replace('-','').Substring(0,32).ToLowerInvariant() }
    finally { $sha.Dispose() }
    return [pscustomobject]@{id=$id;file=$Item;stamp=$stamp;bytes=$Item.Length}
}

function Get-RunStartUtc {
    param($Time)
    if ($Time.status -cne 'valid') { return $null }
    # Convert the whole second only. Preserve all nine possible fractional digits.
    $parts=[regex]::Match($Time.value,'\A(.{19})(?:\.([0-9]{1,9}))?(Z|[+-][0-9]{2}:[0-9]{2})\z')
    if (-not $parts.Success) { return $null }
    $culture=[Globalization.CultureInfo]::InvariantCulture
    $instant=[datetimeoffset]::Parse(($parts.Groups[1].Value+$parts.Groups[3].Value),$culture)
    return $instant.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ss',$culture)+'.'+$parts.Groups[2].Value.PadRight(9,'0')+'Z'
}

function Invoke-ResultDirectory {
    param([hashtable]$Capture=$null)
    # Device, Temporary, ReparsePoint, Offline, RecallOnOpen, RecallOnDataAccess.
    $script:SkipAttributes=0x441540
    $culture=[Globalization.CultureInfo]::InvariantCulture
    $day=[datetime]::MinValue
    if ($ModifiedDay -and -not [datetime]::TryParseExact($ModifiedDay,'yyyy-MM-dd',$culture,[Globalization.DateTimeStyles]::None,[ref]$day)) {
        Stop-Safe reject 'modified-day'
    }
    if ($Start -cnotmatch '\A[1-9][0-9]{0,3}\z' -or [int]$Start -gt 4096) { Stop-Safe reject 'start' }
    $inspect=$InspectDay -or [bool]$SelectId
    if (($InspectDay -and (-not $ModifiedDay -or $SelectId)) -or ($inspect -and $Start -ne '1')) { Stop-Safe reject 'selection' }
    $requested=@()
    if ($SelectId) {
        if ($SelectId.Length -gt 395 -or $SelectId -cnotmatch '\A[0-9a-f]{32}(?:,[0-9a-f]{32}){0,11}\z') { Stop-Safe reject 'ids' }
        $requested=@($SelectId.Split(',') | Select-Object -Unique)
    }
    if ($Project -and (-not $inspect -or $Project -cnotin @('steel-nomad','steel-nomad-light','steel-nomad-stress-test','speed-way','time-spy','time-spy-extreme','time-spy-custom'))) {
        Stop-Safe reject 'project'
    }
    $root=Assert-ResultDirectory $Directory
    $items=New-Object 'System.Collections.Generic.List[object]'
    $seen=0;$skipped=0;$outside=0
    $sequence=([IO.DirectoryInfo]::new($root)).EnumerateFileSystemInfos()
    $it=([System.Collections.IEnumerable]$sequence).GetEnumerator()
    try {
        while ($it.MoveNext()) {
            $seen++
            if ($seen -gt 4096) { Stop-Safe reject 'directory-too-large' }
            $file=$it.Current
            if ($file -isnot [IO.FileInfo] -or -not $file.Name.EndsWith('.3dmark-result',[StringComparison]::OrdinalIgnoreCase)) {continue}
            $entry=Get-ResultCandidate $file
            if ($null -eq $entry) { $skipped++;continue }
            if ($ModifiedDay -and $entry.stamp.ToLocalTime().Date -ne $day) { $outside++;continue }
            [void]$items.Add($entry)
        }
    } finally { if ($it -is [IDisposable]) { $it.Dispose() } }
    $ordered=@($items.ToArray() | Sort-Object -Property @{Expression='stamp';Descending=$true},'id')
    $next=$null
    if ($SelectId) {
        $chosen=@($ordered | Where-Object { $requested -ccontains $_.id })
        if ($chosen.Count -ne $requested.Count) { Stop-Safe reject 'stale-selection' }
    } elseif ($InspectDay) {
        if ($ordered.Count -gt 12) { Stop-Safe reject 'narrow-selection' }
        $chosen=$ordered
    } else {
        $chosen=@($ordered | Select-Object -Skip ([int]$Start-1) -First 12)
        if (([int]$Start-1+$chosen.Count) -lt $ordered.Count) { $next=[int]$Start+$chosen.Count }
    }
    $rows=New-Object 'System.Collections.Generic.List[object]'
    $unread=0
    foreach ($entry in $chosen) {
        $row=[ordered]@{id=$entry.id;modifiedUtc=$entry.stamp.ToString('o',$culture);bytes=$entry.bytes;state='metadata'}
        if ($inspect) {
            $script:FailureKind='';$script:FailureCode='';$script:CumulativeCoreBytes=0
            $script:Conflicts.Clear();$script:LimitedReasons.Clear()
            $null=Assert-ResultDirectory $root
            $before=Get-ResultCandidate $entry.file
            if ($null -eq $before -or $before.id -cne $entry.id) { Stop-Safe read 'changed' }
            $result=$null
            try { $result=Invoke-Read3DMarkResult -InputPath $entry.file.FullName }
            catch {
                if ($script:FailureKind -cnotin @('reject','read')) { throw }
                $row.state=if ($script:FailureKind -eq 'read') {'unavailable'} else {'rejected'}
                $unread++
            }
            $script:FailureKind='';$script:FailureCode=''
            $after=Get-ResultCandidate $entry.file
            if ($null -eq $after -or $after.id -cne $entry.id) { Stop-Safe read 'changed' }
            if ($null -ne $result) {
                if ($null -ne $Capture) { $Capture[$entry.id]=$result; continue }
                $row.state='read'
                if ($Project -and $result.test.projectKey -cne 'unknown' -and $result.test.projectKey -cne $Project) {
                    $row.state='other-project'
                    [void]$rows.Add($row)
                    continue
                }
                $row['sha256']=$result.source.sha256
                $row['runAlias']=$result.source.runAlias
                $row['parserStatus']=$result.parser.status
                $row['test']=$result.test
                $row['times']=$result.times
                $row['startUtc']=Get-RunStartUtc $result.times.start
                $row['run']=$result.run
                $row['scores']=@($result.scores | Where-Object { $_.kind -ceq 'component' })
                $row['stress']=$result.stress
                $row['limitations']=$result.limitations
            }
        }
        [void]$rows.Add($row)
    }
    return [ordered]@{
        schemaVersion='3dmark-directory-v1.0';readerVersion=$script:ReaderVersion
        mode=$(if ($inspect) {'selected'} else {'metadata'})
        modifiedDayLocal=$(if ($ModifiedDay) {$ModifiedDay} else {$null})
        projectFilter=$(if ($Project) {$Project} else {$null})
        order='file-modified-utc-desc';eligibleInScope=$ordered.Count;outsideDay=$outside
        skipped=$skipped;unreturned=$ordered.Count-$rows.Count;nextStart=$next
        attempted=$(if ($inspect) {$rows.Count} else {0});unread=$unread;items=@($rows.ToArray())
    }
}


# Analysis is explicit. The first source is the baseline, irrespective of file dates.
function Invoke-ScoreAnalysis {
    param([object]$Options)
    $number='\A(?:0|[1-9][0-9]{0,8})(?:\.[0-9]{1,9})?\z'
    $culture=[Globalization.CultureInfo]::InvariantCulture
    $single=$Options.ContainsKey('MinimumScore')
    $retention=$Options.ContainsKey('RetainPercent')
    if ($Analysis -cnotmatch '\A(?:Compare|Goal)\z' -or $ScoreKey -cnotmatch '\A(?:overall|graphics|cpu)\z' -or
        ($Analysis -ceq 'Compare' -and ($single -or $retention)) -or
        ($Analysis -ceq 'Goal' -and $single -eq $retention) -or
        ($single -and ($MinimumScore -cnotmatch $number -or $Options.ContainsKey('SameConditions') -or $Options.ContainsKey('Upscaling'))) -or
        ($retention -and ($RetainPercent -cnotmatch $number -or [decimal]::Parse($RetainPercent,$culture) -gt 100)) -or
        ($Options.ContainsKey('Upscaling') -and $Upscaling -cnotmatch '\A(?:native|quality|balanced|performance)\z')) {
        Stop-Safe reject 'analysis-request'
    }
    $count=if ($single) {1} else {2}
    $records=New-Object 'System.Collections.Generic.List[object]'
    if ($directoryMode) {
        if ($SelectId.Length -gt 65) { Stop-Safe reject 'analysis-selection' }
        $ids=$SelectId.Split(',')
        if (-not $Directory -or -not $SelectId -or $Options.ContainsKey('Path') -or $Options.ContainsKey('AfterPath') -or
            $Options.ContainsKey('InspectDay') -or $Options.ContainsKey('Start') -or $Options.ContainsKey('Project') -or
            ($Options.ContainsKey('ModifiedDay') -and -not $ModifiedDay) -or
            $ids.Length -ne $count -or ($count -eq 2 -and $ids[0] -ceq $ids[1])) {
            Stop-Safe reject 'analysis-selection'
        }
        $captured=@{}
        $null=Invoke-ResultDirectory -Capture $captured
        foreach ($id in $ids) {
            if (-not $captured.ContainsKey($id)) { Stop-Safe read 'selected-input-unavailable' }
            [void]$records.Add($captured[$id])
        }
    } else {
        if (-not $Path -or ($single -and $Options.ContainsKey('AfterPath')) -or (-not $single -and -not $AfterPath)) {
            Stop-Safe reject 'analysis-paths'
        }
        [void]$records.Add((Invoke-Read3DMarkResult -InputPath $Path))
        if (-not $single) {
            $script:FailureKind='';$script:FailureCode='';$script:CumulativeCoreBytes=0
            $script:Conflicts.Clear();$script:LimitedReasons.Clear()
            [void]$records.Add((Invoke-Read3DMarkResult -InputPath $AfterPath))
        }
    }

    $sources=New-Object 'System.Collections.Generic.List[object]'
    $blocked=New-Object 'System.Collections.Generic.List[string]'
    foreach ($rec in $records.ToArray()) {
        $selected=@($rec.scores | Where-Object { $_.key -ceq $ScoreKey -and $_.kind -ceq 'component' })
        $score=$null
        if ($selected.Count -eq 1) { $score=$selected[0] }
        if ($rec.run.status -cne 'completed') { Add-UniqueReason $blocked 'run-not-completed' }
        if ($rec.test.mode -cne 'standard') { Add-UniqueReason $blocked 'standard-project-required' }
        if ($null -eq $score -or $score.status -cne 'valid' -or $score.unit -cne 'score') {
            Add-UniqueReason $blocked 'score-unavailable'
        } elseif ($score.value -cnotmatch $number) { Add-UniqueReason $blocked 'score-outside-contract' }
        if ($rec.parser.status -cne 'supported' -and
            @($rec.run.localConsistency.reasonCodes | Where-Object { $_ -cne 'demo-result-not-interpreted' }).Count -gt 0) {
            Add-UniqueReason $blocked 'limited-source'
        }
        $role=if ($single) {'current'} elseif ($sources.Count -eq 0) {'base'} else {'candidate'}
        [void]$sources.Add([ordered]@{
            role=$role;sha256=$rec.source.sha256;runAlias=$rec.source.runAlias
            test=$rec.test;startUtc=(Get-RunStartUtc $rec.times.start);run=$rec.run
            parserStatus=$rec.parser.status;score=$score;limitations=$rec.limitations
        })
    }
    $a=$records[0]
    if (-not $single) {
        $b=$records[1]
        if (-not $a.source.runAlias -or -not $b.source.runAlias) { Add-UniqueReason $blocked 'identity-unconfirmed' }
        elseif ($a.source.sha256 -ceq $b.source.sha256 -or $a.source.runAlias -ceq $b.source.runAlias) { Add-UniqueReason $blocked 'same-run' }
        if ($a.test.projectKey -cne $b.test.projectKey) { Add-UniqueReason $blocked 'different-project' }
        if (-not $a.test.applicationVersion -or $a.test.applicationVersion -cne $b.test.applicationVersion -or
            $a.test.version -cne $b.test.version) { Add-UniqueReason $blocked 'version-unconfirmed-or-different' }
        if ($a.test.preset -cne $b.test.preset -or $a.test.runType -cne $b.test.runType -or
            ($a.settings | ConvertTo-Json -Compress -Depth 10) -cne ($b.settings | ConvertTo-Json -Compress -Depth 10)) {
            Add-UniqueReason $blocked 'settings-not-identical'
        }
        if (-not $SameConditions -or -not $Upscaling) { Add-UniqueReason $blocked 'conditions-unconfirmed' }
        if ($retention -and $null -ne $sources[0].score -and $sources[0].score.value -ceq '0') {
            Add-UniqueReason $blocked 'zero-retention-base'
        }
    }
    $out=[ordered]@{
        schemaVersion='3dmark-analysis-v1.0';analysis=$Analysis;scoreKey=$ScoreKey
        minimumScore=$(if ($single) {$MinimumScore} else {$null})
        retainPercent=$(if ($retention) {$RetainPercent} else {$null})
        sameConditionsDeclared=[bool]$SameConditions;upscalingDeclared=$(if ($Upscaling) {$Upscaling} else {$null})
        sources=@($sources.ToArray());state='blocked';reasons=@($blocked.ToArray());summary=$null
    }
    if ($blocked.Count -gt 0) { return $out }
    $first=$sources[0].score.value
    $last=$sources[$count-1].score.value
    if ($Analysis -ceq 'Compare') {
        $payload="group,label,upscaling,comparison,run,${ScoreKey}[score]`nA,Base,$Upscaling,base,1,$first`nB,Candidate,$Upscaling,matched,1,$last`n"
        $scriptName='render-run-comparison.ps1'
    } else {
        $before=[ordered]@{status='missing';reason='No baseline requested'}
        $target=$MinimumScore
        $measure='after_value'
        $scope='Current record only'
        if ($retention) {
            $before=[ordered]@{status='valid';value=$first}
            $measure='relative_delta_percent'
            $target=([decimal]::Parse($RetainPercent,$culture)-100).ToString('0.#########',$culture)
            $scope='Declared equal'
        }
        # A single threshold refers only to the current record. No baseline value is supplied.
        $context=[ordered]@{
            device=$scope;workload=$a.test.projectKey;resolution=$scope;quality=$scope
            upscaling=$(if ($single) {$scope} else {$Upscaling});frameGeneration=$scope
            window=$scope;metricDefinition="3DMark $ScoreKey"
        }
        $inputModel=[ordered]@{
            schemaVersion='single-goal-v1';source='3DMark';workload=$a.test.projectKey
            comparison=[ordered]@{state='matched';beforeConditions=$context;afterConditions=$context}
            afterRun=[ordered]@{status='completed'}
            metrics=@([ordered]@{key=$ScoreKey;label=$ScoreKey;unit='score';definition="3DMark $ScoreKey";changeMode='both';before=$before;after=[ordered]@{status='valid';value=$last}})
            goals=@([ordered]@{metric=$ScoreKey;measure=$measure;op='>=';value=$target})
        }
        $payload=$inputModel | ConvertTo-Json -Depth 8 -Compress
        $scriptName='render-single-goal-result.ps1'
    }
    $bytes=[Text.Encoding]::UTF8.GetBytes($payload)
    $summary=& (Join-Path $PSScriptRoot $scriptName) -SummaryOnly -PreparedSummaryBytes $bytes
    if ($single) {
        $summary=[ordered]@{kind='current-score-goal';overall=$summary.overall;goals=$summary.goals;limitations=$summary.limitations}
    }
    $out.summary=$summary
    $out.state='evaluated'
    return $out
}

$analysisMode=@($PSBoundParameters.Keys | Where-Object { $_ -in @('Analysis','ScoreKey','AfterPath','SameConditions','Upscaling','MinimumScore','RetainPercent') }).Count -gt 0
$directoryMode=@($PSBoundParameters.Keys | Where-Object { $_ -in @('Directory','ModifiedDay','Start','SelectId','InspectDay','Project') }).Count -gt 0
try {
    if ($analysisMode) {
        $record=Invoke-ScoreAnalysis -Options $PSBoundParameters
    } elseif ($directoryMode) {
        if ($PSBoundParameters.ContainsKey('Path') -or -not $Directory -or
            ($PSBoundParameters.ContainsKey('SelectId') -and -not $SelectId) -or
            ($PSBoundParameters.ContainsKey('Project') -and -not $Project) -or
            ($PSBoundParameters.ContainsKey('ModifiedDay') -and -not $ModifiedDay)) { Stop-Safe reject 'mixed-request' }
        $record=Invoke-ResultDirectory
    } else {
        $record = Invoke-Read3DMarkResult -InputPath $Path
    }
    $json = $record | ConvertTo-Json -Depth 14 -Compress
    [Console]::Out.Write($json)
    [Console]::Out.Write([Environment]::NewLine)
    exit 0
}
catch {
    if ($analysisMode) {
        if ($script:FailureKind -ceq 'reject') {
            [Console]::Error.WriteLine('3DMark analysis request or source rejected.')
            exit 2
        }
        [Console]::Error.WriteLine('3DMark analysis stopped safely. No result was emitted.')
        exit 1
    }
    if ($directoryMode) {
        if ($script:FailureKind -ceq 'reject') {
            [Console]::Error.WriteLine('3DMark directory request rejected. Check scope, preview again or select up to 12 current IDs.')
            exit 2
        }
        [Console]::Error.WriteLine('3DMark directory read stopped safely. No inventory was emitted.')
        exit 1
    }
    if ($script:FailureKind -ceq 'reject') {
        [Console]::Error.WriteLine('3DMark result input rejected. Check the single local file and its archive safety bounds.')
        exit 2
    }
    if ($script:FailureKind -ceq 'read') {
        [Console]::Error.WriteLine('3DMark result could not be read safely. The source may be changing or unavailable; do not retry automatically.')
        exit 1
    }
    [Console]::Error.WriteLine('3DMark result processing stopped safely. No result was emitted.')
    exit 1
}
