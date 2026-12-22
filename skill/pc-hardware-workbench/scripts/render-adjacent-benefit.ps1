#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Path,
    [string]$OutputPath,
    [string]$Layout = 'Desktop',
    [switch]$SummaryOnly,
    [string]$View = 'Full',
    [AllowEmptyCollection()]
    [AllowEmptyString()]
    [string[]]$Pair = @(),
    [string]$ExpectedEvidenceVersion = ''
)

# adjacency-v1 is a de-identified, explicitly prepared table. It never reads a
# raw log, run-summary-v1 file, path or private identifier from its input.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture
$decimalThousandth = [decimal]::Parse('0.001', $inv)
$conditionKeys = @(
    'device', 'workload', 'resolution', 'quality',
    'upscaling', 'frameGeneration', 'window', 'thermal'
)

function Require([bool]$Ok) {
    if (!$Ok) { throw 'Invalid adjacent-benefit input' }
}
function Has-Property($Object, [string]$Name) {
    return ($null -ne $Object -and
        $null -ne $Object.PSObject.Properties[$Name])
}
function Optional($Object, [string]$Name, $Default = $null) {
    if (Has-Property $Object $Name) { return $Object.$Name }
    return $Default
}
function Safe-Text($Value, [int]$Maximum, [switch]$AllowEmpty, [switch]$AllowSlash) {
    Require ($Value -is [string])
    $text = [string]$Value
    if (!$AllowEmpty) { Require ($text.Length -gt 0) }
    Require ($text.Length -le $Maximum)
    Require ($text.Trim() -ceq $text)
    if ($AllowSlash) { Require ($text -notmatch '[\x00-\x1f<>|\\]') }
    else { Require ($text -notmatch '[\x00-\x1f<>|\\/]') }
    return $text
}
function Read-TableBytes([string]$File) {
    $filePath = Assert-LocalReadFilePath -Path $File
    $item = Get-Item -LiteralPath $filePath -Force
    Require (([int]$item.Attributes -band 0x441400) -eq 0)
    $stream = [IO.File]::Open($filePath, 'Open', 'Read', 'Read')
    try {
        Require ($stream.Length -gt 0 -and $stream.Length -le 1048576)
        $buf = [byte[]]::new([int]$stream.Length)
        $pos = 0
        while ($pos -lt $buf.Length) {
            $n = $stream.Read($buf, $pos, $buf.Length - $pos)
            Require ($n -gt 0)
            $pos += $n
        }
        Require ($stream.ReadByte() -eq -1)
        return , $buf
    }
    finally { $stream.Dispose() }
}
function Parse-Json([byte[]]$Bytes) {
    $text = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes)
    if ($text[0] -eq [char]0xfeff) { $text = $text.Substring(1) }
    return ($text | ConvertFrom-Json)
}
function Parse-Decimal([string]$Cell) {
    Require ($Cell -is [string])
    Require ($Cell -cmatch '\A-?(?:0|[1-9][0-9]{0,8})(?:\.[0-9]{1,9})?\z')
    Require ($Cell -cne '-0' -and $Cell -cne '-0.0')
    return [decimal]::Parse($Cell, $inv)
}
function Num([decimal]$Value) {
    return $Value.ToString('0.############################', $inv)
}
function Px([double]$Value) {
    return $Value.ToString('0.###', $inv)
}
function Escape-Text([string]$Value) {
    return [Security.SecurityElement]::Escape($Value)
}
function Is-Unknown([string]$Value) {
    return ($Value -match '\A(?:unknown|待确认|未知)\z')
}
function Conditions-Comparable($A, $B) {
    foreach ($key in $conditionKeys) {
        $left = Safe-Text (Optional $A $key '') 80
        $right = Safe-Text (Optional $B $key '') 80
        Require ($left.Length -gt 0 -and $right.Length -gt 0)
        if ((Is-Unknown $left) -or (Is-Unknown $right) -or ($left -cne $right)) {
            return $false
        }
    }
    return $true
}
function Empty-Stat {
    return [pscustomobject]@{
        Valid = [Collections.Generic.List[object]]::new()
        Rounds = [Collections.Generic.List[object]]::new()
        Summaries = [Collections.Generic.List[object]]::new()
        Total = 0
        RoundRecords = 0
        SummaryRecords = 0
        RawValid = 0
        IgnoredSummaries = 0
        UsedKind = 'none'
        EvidenceNote = ''
        Failed = 0
        Invalid = 0
        Missing = 0
        Mean = $null
        Min = $null
        Max = $null
    }
}
function Get-Stat($Config, [string]$MetricKey) {
    if ($Config.Stats.ContainsKey($MetricKey)) { return $Config.Stats[$MetricKey] }
    return (Empty-Stat)
}
function Add-To-Stat($Stat, $Observation) {
    $Stat.Total++
    if ($Observation.Status -ceq 'valid') {
        $Stat.RawValid++
        if ($Observation.Kind -ceq 'round') {
            $Stat.RoundRecords++
            $Stat.Rounds.Add($Observation)
        }
        else {
            $Stat.SummaryRecords++
            $Stat.Summaries.Add($Observation)
        }
    }
    else {
        if ($Observation.Kind -ceq 'round') { $Stat.RoundRecords++ }
        else { $Stat.SummaryRecords++ }
        if ($Observation.Status -ceq 'failed') { $Stat.Failed++ }
        elseif ($Observation.Status -ceq 'invalid') { $Stat.Invalid++ }
        else { $Stat.Missing++ }
    }
}
function Finish-Stat($Stat) {
    if ($Stat.Rounds.Count -gt 0) {
        foreach ($observation in $Stat.Rounds) { $Stat.Valid.Add($observation) }
        $Stat.IgnoredSummaries = $Stat.Summaries.Count
        $Stat.UsedKind = 'round'
    }
    elseif ($Stat.RoundRecords -gt 0) {
        $Stat.UsedKind = 'round-blocked'
        if ($Stat.Summaries.Count -gt 0) {
            $Stat.IgnoredSummaries = $Stat.Summaries.Count
            $Stat.EvidenceNote = '逐轮无有效值，摘要不回填'
        }
        else { $Stat.EvidenceNote = '逐轮记录无有效值' }
        return
    }
    elseif ($Stat.SummaryRecords -eq 1 -and $Stat.Summaries.Count -eq 1) {
        $Stat.Valid.Add($Stat.Summaries[0])
        $Stat.UsedKind = 'summary'
    }
    elseif ($Stat.SummaryRecords -gt 1) {
        $Stat.UsedKind = 'summary-blocked'
        $Stat.EvidenceNote = '摘要来源不明，不合并'
        return
    }
    else { return }

    $sum = [decimal]0
    $first = $true
    foreach ($item in $Stat.Valid) {
        $sum += [decimal]$item.Value
        if ($first) {
            $Stat.Min = [decimal]$item.Value
            $Stat.Max = [decimal]$item.Value
            $first = $false
        }
        else {
            if ($item.Value -lt $Stat.Min) { $Stat.Min = [decimal]$item.Value }
            if ($item.Value -gt $Stat.Max) { $Stat.Max = [decimal]$item.Value }
        }
    }
    $Stat.Mean = $sum / $Stat.Valid.Count
}
function Count-Text($Stat, [switch]$Compact) {
    if ($Stat.Total -eq 0) {
        if ($Compact) { return '未提供' }
        return '未提供观测'
    }
    if ($Compact) {
        $label = if ($Stat.UsedKind -in @('summary', 'summary-blocked')) { '摘要值' } else { '逐轮' }
        $text = "$label$($Stat.Valid.Count)/$($Stat.Total)"
        $extra = @()
        if ($Stat.UsedKind -ceq 'round-blocked' -and $Stat.IgnoredSummaries) { $extra += '摘要不回填' }
        elseif ($Stat.IgnoredSummaries) { $extra += "摘要未计$($Stat.IgnoredSummaries)" }
        if ($Stat.UsedKind -ceq 'round-blocked' -and !$Stat.IgnoredSummaries) { $extra += '无有效逐轮' }
        if ($Stat.UsedKind -ceq 'summary-blocked') { $extra += '来源不明' }
        if ($Stat.Failed) { $extra += "失败$($Stat.Failed)" }
        if ($Stat.Invalid) { $extra += "无效$($Stat.Invalid)" }
        if ($Stat.Missing) { $extra += "缺值$($Stat.Missing)" }
        if ($extra.Count) { $text += '，' + ($extra -join '，') }
        return $text
    }
    $text = "有效 $($Stat.Valid.Count)/$($Stat.Total)"
    $extra = @()
    if ($Stat.UsedKind -ceq 'summary') { $extra += '摘要主值' }
    if ($Stat.IgnoredSummaries) { $extra += "摘要 $($Stat.IgnoredSummaries) 条未计入" }
    if ($Stat.EvidenceNote) { $extra += $Stat.EvidenceNote }
    if ($Stat.Failed) { $extra += "失败 $($Stat.Failed)" }
    if ($Stat.Invalid) { $extra += "无效 $($Stat.Invalid)" }
    if ($Stat.Missing) { $extra += "缺值 $($Stat.Missing)" }
    if ($extra.Count) { $text += ' · ' + ($extra -join ' · ') }
    return $text
}
function Display-Abs([decimal]$Value) {
    $absolute = [math]::Abs($Value)
    if ($absolute -eq 0) { return '0' }
    if ($absolute -lt $decimalThousandth -or $absolute -ge [decimal]1000000000) {
        return $absolute.ToString('0.####E+0', $inv)
    }
    if ($absolute -ge [decimal]10000) {
        return $absolute.ToString('#,0.###', $inv)
    }
    if ($absolute -ge 1) {
        return $absolute.ToString('0.######', $inv)
    }
    return $absolute.ToString('0.######', $inv)
}
function Signed-Display([decimal]$Value) {
    if ($Value -eq 0) { return '0' }
    $body = Display-Abs $Value
    if ($Value -lt 0) { return [char]0x2212 + $body }
    return '+' + $body
}
function Value-Display([decimal]$Value) {
    if ($Value -lt 0) { return [char]0x2212 + (Display-Abs $Value) }
    return Display-Abs $Value
}
function Direction-Label([decimal]$Value, [string]$Role, [string]$Unit) {
    $signed = Signed-Display $Value
    if ($Value -eq 0) {
        if ($Role -ceq 'cost') { return "不变 $signed $Unit" }
        return "持平 $signed $Unit"
    }
    if ($Role -ceq 'cost') {
        if ($Value -gt 0) { return "增加 $signed $Unit" }
        return "降低 $signed $Unit"
    }
    if ($Value -gt 0) { return "提高 $signed $Unit" }
    return "下降 $signed $Unit"
}
function Get-Nice-Step-Candidates {
    $candidates = [Collections.Generic.List[decimal]]::new()
    $power = [decimal]::Parse('0.000000000001', $inv)
    $multipliers = @(
        [decimal]::Parse('1', $inv),
        [decimal]::Parse('2', $inv),
        [decimal]::Parse('2.5', $inv),
        [decimal]::Parse('3', $inv),
        [decimal]::Parse('5', $inv)
    )
    for ($exponent = -12; $exponent -le 12; $exponent++) {
        foreach ($multiplier in $multipliers) {
            $step = $power * $multiplier
            if (!$candidates.Contains($step)) { $candidates.Add($step) }
        }
        $power *= [decimal]10
    }
    return $candidates.ToArray()
}
function Get-Domain($Values, [int]$PixelWidth, [int]$MinimumSpacing) {
    $items = @($Values)
    if ($items.Count -eq 0) { return $null }
    [decimal]$low = 0
    [decimal]$high = 0
    foreach ($value in $items) {
        if ($value -lt $low) { $low = [decimal]$value }
        if ($value -gt $high) { $high = [decimal]$value }
    }
    if ($low -eq $high) {
        $low = [decimal]-1
        $high = [decimal]1
        return [pscustomobject]@{
            Low = $low
            High = $high
            Zero = [decimal]0
            Step = [decimal]1
            Ticks = @([decimal]-1, [decimal]0, [decimal]1)
        }
    }

    $maximumTicks = [math]::Max(3, [int][math]::Floor($PixelWidth / $MinimumSpacing) + 1)
    foreach ($step in @(Get-Nice-Step-Candidates)) {
        $niceLow = [decimal]::Floor($low / $step) * $step
        $niceHigh = [decimal]::Ceiling($high / $step) * $step
        $tickCountValue = (($niceHigh - $niceLow) / $step) + 1
        if ($tickCountValue -gt $maximumTicks) { continue }
        $tickCount = [int]$tickCountValue
        $ticks = @()
        for ($index = 0; $index -lt $tickCount; $index++) {
            $ticks += $niceLow + $step * $index
        }
        return [pscustomobject]@{
            Low = $niceLow
            High = $niceHigh
            Zero = [decimal]0
            Step = $step
            Ticks = @($ticks)
        }
    }
    throw 'Unable to construct a readable adjacent-benefit domain'
}
function Domain-X([decimal]$Value, $Domain, $Start, $End, [bool]$Reverse = $false) {
    $fraction = ($Value - $Domain.Low) / ($Domain.High - $Domain.Low)
    if ($Reverse) { $fraction = [decimal]1 - $fraction }
    return [decimal]$Start + $fraction * ([decimal]$End - [decimal]$Start)
}
function Parse-Input($Root, [bool]$Mobile, [switch]$SkipDomains) {
    Require ($null -ne $Root)
    Require ((Safe-Text (Optional $Root 'schemaVersion' '') 32) -ceq 'adjacency-v1')
    $source = Safe-Text (Optional $Root 'source' '') 64

    $metricNodes = @(Optional $Root 'metrics' @())
    Require ($metricNodes.Count -ge 1 -and $metricNodes.Count -le 2)
    $metricMap = @{}
    $roleMap = @{}
    $metricList = [Collections.Generic.List[object]]::new()
    foreach ($node in $metricNodes) {
        $key = Safe-Text (Optional $node 'key' '') 32
        Require ($key -cmatch '\A[a-z][a-z0-9_-]{0,31}\z' -and !$metricMap.ContainsKey($key))
        $role = Safe-Text (Optional $node 'role' '') 16
        Require ($role -cin @('cost', 'benefit') -and !$roleMap.ContainsKey($role))
        $label = Safe-Text (Optional $node 'label' '') 32
        Require ($label -cmatch '\A[A-Za-z0-9\u4e00-\u9fff][A-Za-z0-9\u4e00-\u9fff @%()+_.-]{0,31}\z')
        $unit = Safe-Text (Optional $node 'unit' '') 12 -AllowSlash
        Require ($unit -cmatch '\A[A-Za-z0-9°%µ\u5206][A-Za-z0-9°%µ/²._\u5206-]{0,11}\z')
        $definition = Safe-Text (Optional $node 'definition' '') 160
        $metric = [pscustomobject]@{
            Key = $key
            Role = $role
            Label = $label
            Unit = $unit
            Definition = $definition
        }
        $metricMap[$key] = $metric
        $roleMap[$role] = $metric
        $metricList.Add($metric)
    }
    Require ($roleMap.ContainsKey('benefit'))

    $configNodes = @(Optional $Root 'configurations' @())
    Require ($configNodes.Count -ge 1)
    $configList = [Collections.Generic.List[object]]::new()
    $seenOrders = @{}
    foreach ($node in $configNodes) {
        $id = Safe-Text (Optional $node 'id' '') 16
        Require ($id -cmatch '\A[A-Z][A-Z0-9]{0,11}\z')
        $order = [int](Optional $node 'order' 0)
        Require ($order -gt 0 -and !$seenOrders.ContainsKey($order))
        $seenOrders[$order] = $true
        $label = Safe-Text (Optional $node 'label' '') 48
        $status = Safe-Text (Optional $node 'status' '') 16
        Require ($status -cin @('recorded', 'failed', 'invalid'))
        $reasonDefault = if ($status -ceq 'recorded') { '' } else { '' }
        $statusReason = Safe-Text (Optional $node 'reason' $reasonDefault) 160 -AllowEmpty
        if ($status -cne 'recorded') { Require ($statusReason.Length -gt 0) }
        else { Require ($statusReason.Length -eq 0) }

        $comparisonNode = Optional $node 'comparison' $null
        Require ($null -ne $comparisonNode)
        $comparisonState = Safe-Text (Optional $comparisonNode 'state' '') 24
        Require ($comparisonState -cin @('base', 'matched', 'different', 'unknown', 'incompatible'))
        $comparisonReason = Safe-Text (Optional $comparisonNode 'reason' '') 160 -AllowEmpty
        if ($comparisonState -cne 'base' -and $comparisonState -cne 'matched') {
            Require ($comparisonReason.Length -gt 0)
        }

        $conditions = Optional $node 'conditions' $null
        Require ($null -ne $conditions)
        foreach ($conditionKey in $conditionKeys) {
            $conditionValue = Safe-Text (Optional $conditions $conditionKey '') 80
            Require ($conditionValue.Length -gt 0)
        }

        $stats = @{}
        $observationIds = @{}
        $groupKeys = @{}
        $observationNodes = @(Optional $node 'observations' @())
        foreach ($observationNode in $observationNodes) {
            $metricKey = Safe-Text (Optional $observationNode 'metric' '') 32
            Require ($metricMap.ContainsKey($metricKey))
            $observationId = Safe-Text (Optional $observationNode 'id' '') 32
            Require ($observationId -cmatch '\A[A-Za-z0-9][A-Za-z0-9_.-]{0,31}\z')
            $duplicateId = "$metricKey/$observationId"
            Require (!$observationIds.ContainsKey($duplicateId))
            $observationIds[$duplicateId] = $true
            $kind = Safe-Text (Optional $observationNode 'kind' '') 16
            Require ($kind -cin @('round', 'summary'))
            $observationStatus = Safe-Text (Optional $observationNode 'status' '') 16
            Require ($observationStatus -cin @('valid', 'failed', 'invalid', 'missing'))
            $group = Safe-Text (Optional $observationNode 'group' '') 32 -AllowEmpty
            if ($group.Length) {
                Require ($group -cmatch '\A[A-Za-z0-9][A-Za-z0-9_.-]{0,31}\z')
                $duplicateGroup = "$metricKey/$group"
                Require (!$groupKeys.ContainsKey($duplicateGroup))
                $groupKeys[$duplicateGroup] = $true
            }
            $observationReason = Safe-Text (Optional $observationNode 'reason' '') 160 -AllowEmpty
            $observationSource = Safe-Text (Optional $observationNode 'source' '') 64 -AllowEmpty
            $hasValue = Has-Property $observationNode 'value'
            if ($observationStatus -ceq 'valid') {
                Require $hasValue
                $value = Parse-Decimal ([string]$observationNode.value)
                Require ($status -ceq 'recorded')
            }
            else {
                Require (!$hasValue -or $null -eq $observationNode.value -or [string]$observationNode.value -eq '')
                Require ($observationReason.Length -gt 0)
                $value = $null
            }
            $observation = [pscustomobject]@{
                Metric = $metricKey
                Id = $observationId
                Kind = $kind
                Status = $observationStatus
                Value = $value
                Group = $group
                Reason = $observationReason
                Source = $observationSource
            }
            if (!$stats.ContainsKey($metricKey)) { $stats[$metricKey] = Empty-Stat }
            Add-To-Stat $stats[$metricKey] $observation
        }
        foreach ($stat in $stats.Values) { Finish-Stat $stat }
        $configList.Add([pscustomobject]@{
            Id = $id
            Order = $order
            Label = $label
            Status = $status
            StatusReason = $statusReason
            ComparisonState = $comparisonState
            ComparisonReason = $comparisonReason
            Conditions = $conditions
            Stats = $stats
        })
    }

    $configs = @($configList.ToArray() | Sort-Object Order)
    for ($i = 0; $i -lt $configs.Count; $i++) {
        Require ($configs[$i].Order -eq ($i + 1))
        if ($i -eq 0) { Require ($configs[$i].ComparisonState -ceq 'base') }
        else { Require ($configs[$i].ComparisonState -cne 'base') }
    }
    $seenConfigIds = @{}
    foreach ($config in $configs) {
        Require (!$seenConfigIds.ContainsKey($config.Id))
        $seenConfigIds[$config.Id] = $true
    }

    $pairs = [Collections.Generic.List[object]]::new()
    for ($i = 1; $i -lt $configs.Count; $i++) {
        $left = $configs[$i - 1]
        $right = $configs[$i]
        $conditionsComparable = Conditions-Comparable $left.Conditions $right.Conditions
        $comparable = $false
        $pairState = $right.ComparisonState
        $pairReason = $right.ComparisonReason
        if ($left.Status -cne 'recorded' -or $right.Status -cne 'recorded') {
            $pairState = 'blocked'
            $blocked = if ($left.Status -cne 'recorded') { $left } else { $right }
            $blockedText = if ($blocked.Status -ceq 'failed') { '失败' } else { '无效' }
            $pairReason = "$($blocked.Id) $blockedText：$($blocked.StatusReason)；不跨过该记录比较"
        }
        elseif ($right.ComparisonState -ceq 'matched') {
            if ($conditionsComparable) {
                $comparable = $true
                $pairReason = ''
            }
            else {
                $pairState = 'incompatible'
                $pairReason = '关键条件不同或尚未确认'
            }
        }
        elseif ($right.ComparisonState -ceq 'different') { $pairReason = $right.ComparisonReason }
        elseif ($right.ComparisonState -ceq 'unknown') { $pairReason = $right.ComparisonReason }
        else { $pairReason = $right.ComparisonReason }

        $costStatA = Get-Stat $left 'none'
        $costStatB = Get-Stat $right 'none'
        $benefitStatA = Get-Stat $left 'none'
        $benefitStatB = Get-Stat $right 'none'
        $costDelta = $null
        $benefitDelta = $null
        if ($roleMap.ContainsKey('cost')) {
            $costStatA = Get-Stat $left $roleMap.cost.Key
            $costStatB = Get-Stat $right $roleMap.cost.Key
            if ($comparable -and $null -ne $costStatA.Mean -and $null -ne $costStatB.Mean) {
                $costDelta = [decimal]$costStatB.Mean - [decimal]$costStatA.Mean
            }
        }
        $benefitStatA = Get-Stat $left $roleMap.benefit.Key
        $benefitStatB = Get-Stat $right $roleMap.benefit.Key
        if ($comparable -and $null -ne $benefitStatA.Mean -and $null -ne $benefitStatB.Mean) {
            $benefitDelta = [decimal]$benefitStatB.Mean - [decimal]$benefitStatA.Mean
        }

        $pairedDiffs = [Collections.Generic.List[object]]::new()
        if ($comparable -and $null -ne $benefitDelta) {
            $leftGroups = @{}
            foreach ($observation in $benefitStatA.Rounds) {
                if ($observation.Group.Length) { $leftGroups[$observation.Group] = $observation }
            }
            foreach ($observationRight in $benefitStatB.Rounds) {
                if ($observationRight.Group.Length -and $leftGroups.ContainsKey($observationRight.Group)) {
                    $observationLeft = $leftGroups[$observationRight.Group]
                    $pairedDiffs.Add([pscustomobject]@{
                        Group = $observationRight.Group
                        Value = [decimal]$observationRight.Value - [decimal]$observationLeft.Value
                    })
                }
            }
        }
        $up = 0
        $equal = 0
        $down = 0
        $pairedValues = @()
        $pairedSum = [decimal]0
        $pairedMin = $null
        $pairedMax = $null
        foreach ($paired in $pairedDiffs) {
            $pairedDecimal = [decimal]$paired.Value
            $pairedValues += $pairedDecimal
            $pairedSum += $pairedDecimal
            if ($null -eq $pairedMin -or $pairedDecimal -lt $pairedMin) { $pairedMin = $pairedDecimal }
            if ($null -eq $pairedMax -or $pairedDecimal -gt $pairedMax) { $pairedMax = $pairedDecimal }
            if ($paired.Value -gt 0) { $up++ }
            elseif ($paired.Value -lt 0) { $down++ }
            else { $equal++ }
        }
        $matchedCount = $pairedDiffs.Count
        $unmatchedA = if ($null -ne $benefitStatA.Mean) {
            $benefitStatA.Valid.Count - $matchedCount
        } else { 0 }
        $unmatchedB = if ($null -ne $benefitStatB.Mean) {
            $benefitStatB.Valid.Count - $matchedCount
        } else { 0 }
        Require ($unmatchedA -ge 0 -and $unmatchedB -ge 0)
        $pairs.Add([pscustomobject]@{
            From = $left
            To = $right
            State = $pairState
            Reason = $pairReason
            ConditionsComparable = $conditionsComparable
            Comparable = $comparable
            CostStatA = $costStatA
            CostStatB = $costStatB
            BenefitStatA = $benefitStatA
            BenefitStatB = $benefitStatB
            CostDelta = $costDelta
            BenefitDelta = $benefitDelta
            PairedDiffs = @($pairedDiffs.ToArray())
            PairedMin = $pairedMin
            PairedMax = $pairedMax
            Up = $up
            Equal = $equal
            Down = $down
            MatchedCount = $matchedCount
            UnmatchedA = $unmatchedA
            UnmatchedB = $unmatchedB
            PairedMean = if ($pairedValues.Count) { $pairedSum / $pairedValues.Count } else { $null }
        })
    }

    $costDomain = $null
    $benefitDomain = $null
    $pairedDomain = $null
    if (!$SkipDomains) {
        $costValues = @()
        $benefitValues = @()
        $pairedDomainValues = @()
        foreach ($pair in $pairs) {
            if ($null -ne $pair.CostDelta) { $costValues += [decimal]$pair.CostDelta }
            if ($null -ne $pair.BenefitDelta) { $benefitValues += [decimal]$pair.BenefitDelta }
            foreach ($paired in $pair.PairedDiffs) { $pairedDomainValues += [decimal]$paired.Value }
        }
        $panelWidth = if ($Mobile) { 154 } else { 452 }
        $pairedWidth = if ($Mobile) { 354 } else { 452 }
        $panelSpacing = if ($Mobile) { 55 } else { 70 }
        $pairedSpacing = if ($Mobile) { 55 } else { 70 }
        $costDomain = Get-Domain -Values $costValues -PixelWidth $panelWidth -MinimumSpacing $panelSpacing
        $benefitDomain = Get-Domain -Values $benefitValues -PixelWidth $panelWidth -MinimumSpacing $panelSpacing
        $pairedDomain = Get-Domain -Values $pairedDomainValues -PixelWidth $pairedWidth -MinimumSpacing $pairedSpacing
    }
    return [pscustomobject]@{
        Source = $source
        Metrics = $metricMap
        RoleMap = $roleMap
        MetricList = @($metricList.ToArray())
        Configs = @($configs)
        Pairs = @($pairs.ToArray())
        CostDomain = $costDomain
        BenefitDomain = $benefitDomain
        PairedDomain = $pairedDomain
    }
}

function Add-SummaryCode([Collections.Generic.List[string]]$Codes, [string]$Code) {
    if (!$Codes.Contains($Code)) { $Codes.Add($Code) }
}
function ConvertTo-AdjacentSummaryDecimal($Value) {
    if ($null -eq $Value) { return $null }
    $number = [decimal]$Value
    if ($number -eq [decimal]0) { return '0' }
    return (Num $number)
}
function ConvertTo-AdjacentStatSummary($Config, $Metric) {
    $stat = Get-Stat $Config $Metric.Key
    $sourceType = 'none'
    $evidenceState = 'no-valid-value'
    $valueReason = 'no-valid-value'
    if ($stat.UsedKind -ceq 'round') {
        $sourceType = 'round'; $evidenceState = 'round'; $valueReason = $null
    }
    elseif ($stat.UsedKind -ceq 'summary') {
        $sourceType = 'summary'; $evidenceState = 'summary'; $valueReason = $null
    }
    elseif ($stat.UsedKind -ceq 'round-blocked') {
        $evidenceState = 'no-valid-round'; $valueReason = 'no-valid-round'
    }
    elseif ($stat.UsedKind -ceq 'summary-blocked') {
        $evidenceState = 'ambiguous-summaries'; $valueReason = 'ambiguous-summaries'
    }
    elseif ($stat.SummaryRecords -eq 1) {
        $evidenceState = 'summary-unavailable'; $valueReason = 'summary-unavailable'
    }
    elseif ($stat.Total -eq 0) {
        $evidenceState = 'no-observations'; $valueReason = 'no-observations'
    }
    if ($Config.Status -cne 'recorded') { $valueReason = 'configuration-' + [string]$Config.Status }
    $adoptedIds = @()
    if ($sourceType -cne 'none') { $adoptedIds = @($stat.Valid.ToArray() | ForEach-Object { [string]$_.Id }) }
    $adoptedSummaries = if ($sourceType -ceq 'summary') { 1 } else { 0 }
    $adoptedRounds = if ($sourceType -ceq 'round') { [int]$stat.Valid.Count } else { 0 }
    $ignoredSummaries = [math]::Max(0, [int]$stat.Summaries.Count - $adoptedSummaries)
    return [pscustomobject][ordered]@{
        metricKey = [string]$Metric.Key
        role = [string]$Metric.Role
        label = [string]$Metric.Label
        unit = [string]$Metric.Unit
        value = (ConvertTo-AdjacentSummaryDecimal $stat.Mean)
        sourceType = $sourceType
        evidenceState = $evidenceState
        valueReasonCode = $valueReason
        adoptedObservationIds = @($adoptedIds)
        counts = [pscustomobject][ordered]@{
            total = [int]$stat.Total
            roundsTotal = [int]$stat.RoundRecords
            roundsValid = [int]$stat.Rounds.Count
            roundsAdopted = $adoptedRounds
            summariesTotal = [int]$stat.SummaryRecords
            summariesValid = [int]$stat.Summaries.Count
            summariesAdopted = $adoptedSummaries
            summariesIgnored = $ignoredSummaries
            failed = [int]$stat.Failed
            invalid = [int]$stat.Invalid
            missing = [int]$stat.Missing
        }
    }
}
function Get-AdjacentConditionReasonCodes($LeftConditions, $RightConditions) {
    $codes = [Collections.Generic.List[string]]::new()
    foreach ($key in $conditionKeys) {
        $left = [string]$LeftConditions.$key
        $right = [string]$RightConditions.$key
        if ((Is-Unknown $left) -or (Is-Unknown $right)) { Add-SummaryCode $codes 'condition-unknown' }
        elseif ($left -cne $right) { Add-SummaryCode $codes 'condition-conflict' }
    }
    return @($codes.ToArray())
}
function Get-AdjacentPairReasonCodes($Pair) {
    $codes = [Collections.Generic.List[string]]::new()
    if ($Pair.From.Status -cne 'recorded') { Add-SummaryCode $codes ('from-' + [string]$Pair.From.Status) }
    if ($Pair.To.Status -cne 'recorded') { Add-SummaryCode $codes ('to-' + [string]$Pair.To.Status) }
    if ($Pair.From.Status -ceq 'recorded' -and $Pair.To.Status -ceq 'recorded') {
        if ($Pair.To.ComparisonState -ceq 'matched') {
            if (!$Pair.Comparable) {
                foreach ($code in @(Get-AdjacentConditionReasonCodes $Pair.From.Conditions $Pair.To.Conditions)) {
                    Add-SummaryCode $codes $code
                }
                if ($codes.Count -eq 0) { Add-SummaryCode $codes 'conditions-not-comparable' }
            }
        }
        else { Add-SummaryCode $codes ('declared-' + [string]$Pair.To.ComparisonState) }
    }
    return @($codes.ToArray())
}
function ConvertTo-AdjacentDeltaSummary($Pair, [string]$Role, $Metric) {
    if ($null -eq $Metric) {
        return [pscustomobject][ordered]@{
            metricKey = $null; role = $Role; label = $null; unit = $null
            available = $false; value = $null; reasonCode = 'no-cost-metric'
        }
    }
    $statA = if ($Role -ceq 'cost') { $Pair.CostStatA } else { $Pair.BenefitStatA }
    $statB = if ($Role -ceq 'cost') { $Pair.CostStatB } else { $Pair.BenefitStatB }
    $raw = if ($Role -ceq 'cost') { $Pair.CostDelta } else { $Pair.BenefitDelta }
    $available = $false
    $reason = $null
    if (!$Pair.Comparable) { $reason = 'comparison-not-comparable' }
    elseif ($null -eq $statA.Mean -and $null -eq $statB.Mean) { $reason = 'both-endpoints-unavailable' }
    elseif ($null -eq $statA.Mean) { $reason = 'from-unavailable' }
    elseif ($null -eq $statB.Mean) { $reason = 'to-unavailable' }
    elseif ($null -eq $raw) { $reason = 'delta-unavailable' }
    else { $available = $true }
    return [pscustomobject][ordered]@{
        metricKey = [string]$Metric.Key
        role = $Role
        label = [string]$Metric.Label
        unit = [string]$Metric.Unit
        available = $available
        value = if ($available) { ConvertTo-AdjacentSummaryDecimal $raw } else { $null }
        reasonCode = $reason
    }
}
function ConvertTo-AdjacentPairingSummary($Pair, $BenefitMetric, [switch]$NullableWhenNotApplicable) {
    $fromRounds = [int]$Pair.BenefitStatA.Rounds.Count
    $toRounds = [int]$Pair.BenefitStatB.Rounds.Count
    $applicable = [bool]$Pair.Comparable
    $matched = [int]$Pair.MatchedCount
    $unmatchedA = if ($applicable) { $fromRounds - $matched } elseif ($NullableWhenNotApplicable) { $null } else { 0 }
    $unmatchedB = if ($applicable) { $toRounds - $matched } elseif ($NullableWhenNotApplicable) { $null } else { 0 }
    if ($null -ne $unmatchedA) { Require ($unmatchedA -ge 0) }
    if ($null -ne $unmatchedB) { Require ($unmatchedB -ge 0) }
    $hasValidRounds = ($fromRounds -gt 0 -and $toRounds -gt 0)
    if (!$applicable) { $coverage = 'not-applicable' }
    elseif (!$hasValidRounds) { $coverage = 'no-valid-rounds' }
    elseif ($matched -eq 0) { $coverage = 'no-explicit-matches' }
    elseif ($unmatchedA -eq 0 -and $unmatchedB -eq 0 -and $matched -eq $fromRounds -and $matched -eq $toRounds) { $coverage = 'complete-match' }
    else { $coverage = 'partial-match' }
    $volume = if ($matched -eq 0) { 'none' } elseif ($matched -eq 1) { 'single' } else { 'multiple' }
    $differences = [Collections.Generic.List[object]]::new()
    foreach ($difference in @($Pair.PairedDiffs)) {
        $differences.Add([pscustomobject][ordered]@{
            group = [string]$difference.Group
            delta = (ConvertTo-AdjacentSummaryDecimal $difference.Value)
        })
    }
    Require ($differences.Count -eq $matched)
    return [pscustomobject][ordered]@{
        metricKey = [string]$BenefitMetric.Key
        comparisonAvailable = $applicable
        blockedByConfiguration = ($Pair.State -ceq 'blocked')
        fromValidRoundCount = $fromRounds
        toValidRoundCount = $toRounds
        matchedCount = $matched
        unmatchedACount = $unmatchedA
        unmatchedBCount = $unmatchedB
        hasValidRounds = $hasValidRounds
        hasExplicitMatches = ($matched -gt 0)
        allValidRoundsMatched = ($applicable -and $hasValidRounds -and $coverage -ceq 'complete-match')
        matchedVolume = $volume
        coverageStatus = $coverage
        differences = @($differences.ToArray())
        pairedMean = (ConvertTo-AdjacentSummaryDecimal $Pair.PairedMean)
        pairedMin = (ConvertTo-AdjacentSummaryDecimal $Pair.PairedMin)
        pairedMax = (ConvertTo-AdjacentSummaryDecimal $Pair.PairedMax)
        upCount = [int]$Pair.Up
        equalCount = [int]$Pair.Equal
        downCount = [int]$Pair.Down
    }
}
function ConvertTo-AdjacentBenefitSummary($Model) {
    $metricItems = [Collections.Generic.List[object]]::new()
    foreach ($metric in @($Model.MetricList)) {
        $metricItems.Add([pscustomobject][ordered]@{
            key = [string]$metric.Key; role = [string]$metric.Role
            label = [string]$metric.Label; unit = [string]$metric.Unit
        })
    }
    $hasCost = $Model.RoleMap.ContainsKey('cost')
    $configItems = [Collections.Generic.List[object]]::new()
    foreach ($config in @($Model.Configs)) {
        $benefitStat = ConvertTo-AdjacentStatSummary $config $Model.RoleMap.benefit
        $costStat = if ($hasCost) { ConvertTo-AdjacentStatSummary $config $Model.RoleMap.cost } else { $null }
        $configItems.Add([pscustomobject][ordered]@{
            id = [string]$config.Id
            label = [string]$config.Label
            order = [int]$config.Order
            status = [string]$config.Status
            statusReasonPresent = ($config.StatusReason.Length -gt 0)
            declaredComparison = [pscustomobject][ordered]@{
                state = [string]$config.ComparisonState
                reasonPresent = ($config.ComparisonReason.Length -gt 0)
            }
            metrics = [pscustomobject][ordered]@{
                benefit = $benefitStat
                cost = $costStat
            }
        })
    }
    $pairItems = [Collections.Generic.List[object]]::new()
    foreach ($pair in @($Model.Pairs)) {
        $pairItems.Add([pscustomobject][ordered]@{
            from = [string]$pair.From.Id
            to = [string]$pair.To.Id
            declaredComparison = [pscustomobject][ordered]@{
                state = [string]$pair.To.ComparisonState
                reasonPresent = ($pair.To.ComparisonReason.Length -gt 0)
            }
            effectiveState = [string]$pair.State
            conditionsComparable = [bool]$pair.ConditionsComparable
            comparisonEligible = [bool]$pair.Comparable
            reasonCodes = @(Get-AdjacentPairReasonCodes $pair)
            benefitDelta = (ConvertTo-AdjacentDeltaSummary $pair 'benefit' $Model.RoleMap.benefit)
            costDelta = (ConvertTo-AdjacentDeltaSummary $pair 'cost' $(if ($hasCost) { $Model.RoleMap.cost } else { $null }))
            pairing = (ConvertTo-AdjacentPairingSummary $pair $Model.RoleMap.benefit)
        })
    }
    $conditionPairs = @($Model.Pairs | Where-Object { $_.ConditionsComparable }).Count
    $comparablePairs = @($Model.Pairs | Where-Object { $_.Comparable }).Count
    $pairedPairs = @($Model.Pairs | Where-Object { $_.MatchedCount -gt 0 }).Count
    $benefitPairs = @($Model.Pairs | Where-Object { $null -ne $_.BenefitDelta }).Count
    $costPairs = @($Model.Pairs | Where-Object { $null -ne $_.CostDelta }).Count
    return [pscustomobject][ordered]@{
        summaryVersion = '1.0'
        kind = 'adjacent-benefit-summary'
        inputSchemaVersion = 'adjacency-v1'
        deltaConvention = 'to-minus-from'
        hasCost = [bool]$hasCost
        metrics = @($metricItems.ToArray())
        analysis = [pscustomobject][ordered]@{
            configurationCount = [int]$Model.Configs.Count
            adjacentPairCount = [int]$Model.Pairs.Count
            conditionComparablePairCount = [int]$conditionPairs
            comparisonEligiblePairCount = [int]$comparablePairs
            explicitlyPairedPairCount = [int]$pairedPairs
            validBenefitDeltaPairCount = [int]$benefitPairs
            validCostDeltaPairCount = [int]$costPairs
        }
        configurations = @($configItems.ToArray())
        pairs = @($pairItems.ToArray())
        limitations = @(
            'differences-are-observed-values'
            'measurement-error-and-normal-test-variation-not-excluded'
            'single-result-does-not-prove-stable-benefit'
            'pairs-represent-only-explicitly-confirmed-matches'
            'paired-min-max-describe-observed-values-only'
            'zero-difference-means-numeric-equality-only'
            'no-statistical-significance-test'
            'does-not-prove-long-term-stability-or-hardware-capability-limit'
            'does-not-recommend-configuration-or-stopping-threshold'
            'decimal-results-are-limited-by-existing-decimal-precision'
        )
    }
}

function Stop-AdjacentQueryRequest{
throw 'D5_QUERY_REQUEST_INVALID'
}
function Get-AdjacentQueryLimitations{
return @(
'input-declarations-and-observations-are-not-independently-verified'
'source-alias-is-unverified-input-text'
'input-contract-has-no-typed-source-type-or-simulation-declaration'
'differences-use-to-minus-from'
'paired-differences-require-explicit-nonempty-equal-groups'
'full-mean-and-paired-mean-use-different-eligibility-and-denominators'
'missing-failed-invalid-and-incomparable-values-are-not-zero'
'only-present-objective-phenomena-are-emitted'
'objective-phenomena-are-descriptive-not-significance-or-recommendations'
'decimal-results-are-limited-by-existing-decimal-precision'
)
}
function New-AdjacentQueryEvidenceVersion([byte[]]$Bytes,[string]$Digest){
return [pscustomobject][ordered]@{
algorithm='sha256'
canonical='raw-input-bytes'
value='sha256:'+$Digest
inputBytes=[int64]$Bytes.Length
}
}
function New-AdjacentQueryProvenance($Model){
return [pscustomobject][ordered]@{
inputSchemaVersion='adjacency-v1'
sourceAlias=[string]$Model.Source
sourceAliasMeaning='opaque-display-alias'
sourceAliasVerified=$false
sourceType=$null
simulated=$null
originDeclarationStatus='not-provided-by-input-contract'
}
}
function New-AdjacentQueryMetricProjection($Model){
$items=[Collections.Generic.List[object]]::new()
foreach($metric in @($Model.MetricList)){
$items.Add([pscustomobject][ordered]@{
key=[string]$metric.Key
role=[string]$metric.Role
label=[string]$metric.Label
unit=[string]$metric.Unit
})|Out-Null
}
return @($items.ToArray())
}
function New-AdjacentQueryHints{
return [pscustomobject][ordered]@{
overview=[pscustomobject][ordered]@{
view='Overview'
invocation=@('-SummaryOnly','-View','Overview')
}
detail=[pscustomobject][ordered]@{
view='Detail'
parameter='Pair'
acceptedForms=@('1','FROM:TO','FROM:TO,TO:TO_NEXT')
multipleSelectors=$true
resultOrder='original-adjacent-order'
}
expectedVersionParameter='ExpectedEvidenceVersion'
}
}
function Get-AdjacentPhenomenonCodes($Facts,[int]$PairIndex){
$codes=[Collections.Generic.List[string]]::new()
foreach($fact in @($Facts)){
if(@($fact.pairIndexes) -contains $PairIndex -and !$codes.Contains([string]$fact.code)){
$codes.Add([string]$fact.code)|Out-Null
}
}
return @($codes.ToArray())
}
function Get-AdjacentTrendFacts($IndexedPairs,[string]$Mode){
$facts=[Collections.Generic.List[object]]::new()
$active=[Collections.Generic.List[int]]::new()
$byIndex=@{}
foreach($entry in @($IndexedPairs)){$byIndex[[int]$entry.Index]=$entry.Pair}
$flush={
if($active.Count -ge 2){
$indexes=@($active.ToArray())
$selectors=[Collections.Generic.List[string]]::new()
$evidence=[Collections.Generic.List[object]]::new()
foreach($index in $indexes){
$raw=$byIndex[[int]$index]
$selector=[string]$raw.From.Id+':'+[string]$raw.To.Id
$selectors.Add($selector)|Out-Null
if($Mode -ceq 'benefit'){
$evidence.Add([pscustomobject][ordered]@{
pairIndex=[int]$index
selector=$selector
benefitMeanDelta=ConvertTo-AdjacentSummaryDecimal $raw.BenefitDelta
})|Out-Null
}
elseif($Mode -ceq 'cost'){
$evidence.Add([pscustomobject][ordered]@{
pairIndex=[int]$index
selector=$selector
costMeanDelta=ConvertTo-AdjacentSummaryDecimal $raw.CostDelta
})|Out-Null
}
else{
$evidence.Add([pscustomobject][ordered]@{
pairIndex=[int]$index
selector=$selector
benefitMeanDelta=ConvertTo-AdjacentSummaryDecimal $raw.BenefitDelta
costMeanDelta=ConvertTo-AdjacentSummaryDecimal $raw.CostDelta
})|Out-Null
}
}
$fact=if($Mode -ceq 'benefit'){
[pscustomobject][ordered]@{
code='benefit-positive-gain-narrowing'
scope='consecutive-adjacent-pairs'
pairIndexes=@($indexes)
selectors=@($selectors.ToArray())
evidence=@($evidence.ToArray())
mathematicalBasis='positive(d(i)); positive(d(i+1)); d(i+1) is-less-than d(i)'
applicability='full-benefit-mean-delta-available-on-consecutive-original-pairs'
}
}
elseif($Mode -ceq 'cost'){
[pscustomobject][ordered]@{
code='cost-positive-increment-expanding'
scope='consecutive-adjacent-pairs'
pairIndexes=@($indexes)
selectors=@($selectors.ToArray())
evidence=@($evidence.ToArray())
mathematicalBasis='positive(d(i)); positive(d(i+1)); d(i+1) is-greater-than d(i)'
applicability='full-cost-mean-delta-available-on-consecutive-original-pairs'
}
}
else{
[pscustomobject][ordered]@{
code='benefit-narrowing-with-cost-increment-expanding'
scope='consecutive-adjacent-pairs'
pairIndexes=@($indexes)
selectors=@($selectors.ToArray())
evidence=@($evidence.ToArray())
mathematicalBasis='benefit positive and decreasing at next pair; cost positive and increasing at next pair'
applicability='full-benefit-and-full-cost-mean-deltas-available-on-consecutive-original-pairs'
}
}
$facts.Add($fact)|Out-Null
}
$active.Clear()
}
for($position=1;$position -lt @($IndexedPairs).Count;$position++){
$previous=@($IndexedPairs)[$position - 1]
$current=@($IndexedPairs)[$position]
$left=$previous.Pair
$right=$current.Pair
$consecutive=([int]$current.Index -eq([int]$previous.Index+1))
$qualifies=$false
if($consecutive -and $Mode -cin @('benefit','both')){
if($null -ne $left.BenefitDelta -and $null -ne $right.BenefitDelta){
[decimal]$leftBenefit=$left.BenefitDelta
[decimal]$rightBenefit=$right.BenefitDelta
if($leftBenefit -gt 0 -and $rightBenefit -gt 0 -and $rightBenefit -lt $leftBenefit){
$qualifies=$true
}
}
}
if($consecutive -and $Mode -cin @('cost','both')){
$costQualifies=$false
if($null -ne $left.CostDelta -and $null -ne $right.CostDelta){
[decimal]$leftCost=$left.CostDelta
[decimal]$rightCost=$right.CostDelta
if($leftCost -gt 0 -and $rightCost -gt 0 -and $rightCost -gt $leftCost){
$costQualifies=$true
}
}
if($Mode -ceq 'cost'){$qualifies=$costQualifies}
else{$qualifies=($qualifies -and $costQualifies)}
}
if($qualifies){
if($active.Count -eq 0){$active.Add([int]$previous.Index)|Out-Null}
$active.Add([int]$current.Index)|Out-Null
}
else{
& $flush
}
}
& $flush
return @($facts.ToArray())
}
function Get-AdjacentPairFacts($IndexedPairs){
$facts=[Collections.Generic.List[object]]::new()
foreach($entry in @($IndexedPairs)){
$index=[int]$entry.Index
$pair=$entry.Pair
$selector=[string]$pair.From.Id+':'+[string]$pair.To.Id
if($null -ne $pair.BenefitDelta -and $null -ne $pair.PairedMean){
[decimal]$full=$pair.BenefitDelta
[decimal]$paired=$pair.PairedMean
if(($full -gt 0 -and $paired -lt 0) -or($full -lt 0 -and $paired -gt 0)){
$facts.Add([pscustomobject][ordered]@{
code='full-and-paired-benefit-mean-opposite-direction'
scope='adjacent-pair'
pairIndexes=@($index)
selectors=@($selector)
evidence=@([pscustomobject][ordered]@{
pairIndex=$index
selector=$selector
fullBenefitMeanDelta=ConvertTo-AdjacentSummaryDecimal $pair.BenefitDelta
pairedBenefitMean=ConvertTo-AdjacentSummaryDecimal $pair.PairedMean
})
mathematicalBasis='full and paired benefit means are nonzero and have opposite signs'
applicability='both-full-benefit-mean-delta-and-explicit-paired-benefit-mean-are-available-and-nonzero'
})|Out-Null
}
}
if($null -ne $pair.PairedMin -and $null -ne $pair.PairedMax){
[decimal]$pairedMin=$pair.PairedMin
[decimal]$pairedMax=$pair.PairedMax
if($pairedMin -lt 0 -and $pairedMax -gt 0){
$facts.Add([pscustomobject][ordered]@{
code='paired-range-strictly-spans-zero'
scope='adjacent-pair'
pairIndexes=@($index)
selectors=@($selector)
evidence=@([pscustomobject][ordered]@{
pairIndex=$index
selector=$selector
pairedMin=ConvertTo-AdjacentSummaryDecimal $pair.PairedMin
pairedMax=ConvertTo-AdjacentSummaryDecimal $pair.PairedMax
pairedMean=ConvertTo-AdjacentSummaryDecimal $pair.PairedMean
matchedCount=[int]$pair.MatchedCount
})
mathematicalBasis='pairedMin is negative; pairedMax is positive'
applicability='explicit-group-paired-benefit-differences-have-observed-negative-and-positive-values'
})|Out-Null
}
}
if($pair.Equal -gt 0 -and(($pair.Up+$pair.Down) -gt 0)){
$facts.Add([pscustomobject][ordered]@{
code='paired-differences-include-zero-and-nonzero'
scope='adjacent-pair'
pairIndexes=@($index)
selectors=@($selector)
evidence=@([pscustomobject][ordered]@{
pairIndex=$index
selector=$selector
matchedCount=[int]$pair.MatchedCount
upCount=[int]$pair.Up
equalCount=[int]$pair.Equal
downCount=[int]$pair.Down
})
mathematicalBasis='equalCount is positive; at least one of upCount or downCount is positive'
applicability='equalCount-counts-only-observed-explicit-group-deltas-equal-to-numeric-zero'
})|Out-Null
}
if(!$pair.Comparable){
$facts.Add([pscustomobject][ordered]@{
code='adjacent-comparison-interruption'
scope='eligible-consecutive-intervals'
pairIndexes=@($index)
selectors=@($selector)
evidence=@([pscustomobject][ordered]@{
pairIndex=$index
selector=$selector
effectiveState=[string]$pair.State
comparisonEligible=$false
reasonCodes=@(Get-AdjacentPairReasonCodes $pair)
})
mathematicalBasis='comparisonEligible is false'
applicability='explicit-failure-invalidity-incompatibility-or-unmet-comparison-gate'
})|Out-Null
}
}
return @($facts.ToArray())
}
function Get-AdjacentObjectivePhenomena($IndexedPairs){
$facts=[Collections.Generic.List[object]]::new()
foreach($fact in @(Get-AdjacentTrendFacts $IndexedPairs 'benefit')){$facts.Add($fact)|Out-Null}
foreach($fact in @(Get-AdjacentTrendFacts $IndexedPairs 'cost')){$facts.Add($fact)|Out-Null}
foreach($fact in @(Get-AdjacentTrendFacts $IndexedPairs 'both')){$facts.Add($fact)|Out-Null}
foreach($fact in @(Get-AdjacentPairFacts $IndexedPairs)){$facts.Add($fact)|Out-Null}
return @($facts.ToArray())
}
function ConvertTo-AdjacentQueryPair($Pair,[int]$PairIndex,$Model,$Phenomena){
$hasCost=$Model.RoleMap.ContainsKey('cost')
$codes=@(Get-AdjacentPhenomenonCodes $Phenomena $PairIndex)
return [pscustomobject][ordered]@{
pairIndex=$PairIndex
selector=[string]$Pair.From.Id+':'+[string]$Pair.To.Id
from=[string]$Pair.From.Id
to=[string]$Pair.To.Id
declaredComparison=[pscustomobject][ordered]@{
state=[string]$Pair.To.ComparisonState
reasonPresent=($Pair.To.ComparisonReason.Length -gt 0)
}
effectiveState=[string]$Pair.State
conditionsComparable=[bool]$Pair.ConditionsComparable
comparisonEligible=[bool]$Pair.Comparable
reasonCodes=@(Get-AdjacentPairReasonCodes $Pair)
benefitDelta=(ConvertTo-AdjacentDeltaSummary $Pair 'benefit' $Model.RoleMap.benefit)
costDelta=(ConvertTo-AdjacentDeltaSummary $Pair 'cost' $(if($hasCost){$Model.RoleMap.cost} else{$null}))
pairing=(ConvertTo-AdjacentPairingSummary $Pair $Model.RoleMap.benefit -NullableWhenNotApplicable)
phenomenonCodes=@($codes)
}
}
function ConvertTo-AdjacentQueryConfiguration($Config,$Model){
$hasCost=$Model.RoleMap.ContainsKey('cost')
$benefitStat=ConvertTo-AdjacentStatSummary $Config $Model.RoleMap.benefit
$costStat=if($hasCost){ConvertTo-AdjacentStatSummary $Config $Model.RoleMap.cost} else{$null}
return [pscustomobject][ordered]@{
id=[string]$Config.Id
label=[string]$Config.Label
order=[int]$Config.Order
status=[string]$Config.Status
statusReasonPresent=($Config.StatusReason.Length -gt 0)
declaredComparison=[pscustomobject][ordered]@{
state=[string]$Config.ComparisonState
reasonPresent=($Config.ComparisonReason.Length -gt 0)
}
metrics=[pscustomobject][ordered]@{
benefit=$benefitStat
cost=$costStat
}
}
}
function Get-AdjacentQueryAnalysis($Model,$Phenomena){
$hasCost=$Model.RoleMap.ContainsKey('cost')
$configStates=[ordered]@{recorded=0;failed=0;invalid=0}
$observationStates=[ordered]@{total=0;valid=0;failed=0;invalid=0;missing=0}
$evidenceStates=[ordered]@{
round=0
summary=0
'no-valid-round'=0
'ambiguous-summaries'=0
'summary-unavailable'=0
'no-observations'=0
}
foreach($config in @($Model.Configs)){
$configStates[[string]$config.Status]=[int]$configStates[[string]$config.Status]+1
$metrics=@($Model.RoleMap.benefit)
if($hasCost){$metrics+=$Model.RoleMap.cost}
foreach($metric in $metrics){
$stat=Get-Stat $config $metric.Key
$observationStates.total=[int]$observationStates.total+[int]$stat.Total
$observationStates.valid=[int]$observationStates.valid+[int]$stat.RawValid
$observationStates.failed=[int]$observationStates.failed+[int]$stat.Failed
$observationStates.invalid=[int]$observationStates.invalid+[int]$stat.Invalid
$observationStates.missing=[int]$observationStates.missing+[int]$stat.Missing
$stateName=[string](ConvertTo-AdjacentStatSummary $config $metric).evidenceState
$evidenceStates[$stateName]=[int]$evidenceStates[$stateName]+1
}
}
$pairStates=[ordered]@{matched=0;different=0;unknown=0;incompatible=0;blocked=0}
$coverageStates=[ordered]@{
'not-applicable'=0
'no-valid-rounds'=0
'no-explicit-matches'=0
'partial-match'=0
'complete-match'=0
}
foreach($pair in @($Model.Pairs)){
$stateName=[string]$pair.State
$pairStates[$stateName]=[int]$pairStates[$stateName]+1
$pairing=ConvertTo-AdjacentPairingSummary $pair $Model.RoleMap.benefit -NullableWhenNotApplicable
$coverageName=[string]$pairing.coverageStatus
$coverageStates[$coverageName]=[int]$coverageStates[$coverageName]+1
}
$conditionPairs=@($Model.Pairs|Where-Object{$_.ConditionsComparable}).Count
$comparablePairs=@($Model.Pairs|Where-Object{$_.Comparable}).Count
$pairedPairs=@($Model.Pairs|Where-Object{$_.MatchedCount -gt 0}).Count
$benefitPairs=@($Model.Pairs|Where-Object{$null -ne $_.BenefitDelta}).Count
$costPairs=@($Model.Pairs|Where-Object{$null -ne $_.CostDelta}).Count
$pairCount=[int]$Model.Pairs.Count
return [pscustomobject][ordered]@{
configurationCount=[int]$Model.Configs.Count
adjacentPairCount=$pairCount
conditionComparablePairCount=[int]$conditionPairs
comparisonEligiblePairCount=[int]$comparablePairs
explicitlyPairedPairCount=[int]$pairedPairs
validBenefitDeltaPairCount=[int]$benefitPairs
validCostDeltaPairCount=[int]$costPairs
benefitDeltaUnavailablePairCount=[int]($pairCount - $benefitPairs)
costDeltaUnavailablePairCount=[int]($pairCount - $costPairs)
issueCounts=[pscustomobject][ordered]@{
failedConfigurationCount=[int]$configStates.failed
invalidConfigurationCount=[int]$configStates.invalid
failedObservationCount=[int]$observationStates.failed
invalidObservationCount=[int]$observationStates.invalid
missingObservationCount=[int]$observationStates.missing
comparisonNotEligiblePairCount=[int]($pairCount - $comparablePairs)
benefitDeltaUnavailablePairCount=[int]($pairCount - $benefitPairs)
costDeltaUnavailablePairCount=[int]($pairCount - $costPairs)
objectivePhenomenonCount=[int]@($Phenomena).Count
}
configurationStatusCounts=[pscustomobject]$configStates
observationStatusCounts=[pscustomobject]$observationStates
configurationMetricEvidenceStateCounts=[pscustomobject]$evidenceStates
pairEffectiveStateCounts=[pscustomobject]$pairStates
pairingCoverageCounts=[pscustomobject]$coverageStates
}
}
function Get-AdjacentOverviewDelta($Delta){
return [pscustomobject][ordered]@{
available=[bool]$Delta.available
value=$Delta.value
reasonCode=$Delta.reasonCode
}
}
function New-AdjacentOverviewProjection($Model,$EvidenceVersion,$IndexedPairs,$Phenomena){
$allPairs=[Collections.Generic.List[object]]::new()
$pairedDifferenceCount=0
foreach($indexed in @($IndexedPairs)){
$pair=$indexed.Pair
$index=[int]$indexed.Index
$benefit=ConvertTo-AdjacentDeltaSummary $pair 'benefit' $Model.RoleMap.benefit
$hasCost=$Model.RoleMap.ContainsKey('cost')
$cost=ConvertTo-AdjacentDeltaSummary $pair 'cost' $(if($hasCost){$Model.RoleMap.cost} else{$null})
$pairing=ConvertTo-AdjacentPairingSummary $pair $Model.RoleMap.benefit -NullableWhenNotApplicable
$pairedDifferenceCount+=[int]$pair.MatchedCount
$allPairs.Add([pscustomobject][ordered]@{
pairIndex=$index
selector=[string]$pair.From.Id+':'+[string]$pair.To.Id
from=[string]$pair.From.Id
to=[string]$pair.To.Id
effectiveState=[string]$pair.State
conditionsComparable=[bool]$pair.ConditionsComparable
comparisonEligible=[bool]$pair.Comparable
reasonCodes=@(Get-AdjacentPairReasonCodes $pair)
benefitDelta=(Get-AdjacentOverviewDelta $benefit)
costDelta=(Get-AdjacentOverviewDelta $cost)
pairing=[pscustomobject][ordered]@{
comparisonAvailable=[bool]$pairing.comparisonAvailable
matchedCount=[int]$pairing.matchedCount
unmatchedACount=$pairing.unmatchedACount
unmatchedBCount=$pairing.unmatchedBCount
coverageStatus=[string]$pairing.coverageStatus
}
phenomenonCodes=@(Get-AdjacentPhenomenonCodes $Phenomena $index)
})|Out-Null
}
$configOrder=[Collections.Generic.List[object]]::new()
foreach($config in @($Model.Configs)){
$configOrder.Add([pscustomobject][ordered]@{order=[int]$config.Order;id=[string]$config.Id})|Out-Null
}
$analysis=Get-AdjacentQueryAnalysis $Model $Phenomena
$configurationCount=[int]$Model.Configs.Count
$pairCount=[int]$Model.Pairs.Count
return [pscustomobject][ordered]@{
queryVersion='1.0'
kind='adjacent-benefit-query'
view='overview'
evidenceVersion=$EvidenceVersion
provenance=(New-AdjacentQueryProvenance $Model)
deltaConvention='to-minus-from'
metrics=@(New-AdjacentQueryMetricProjection $Model)
configurationOrder=@($configOrder.ToArray())
analysis=$analysis
adjacentPairs=@($allPairs.ToArray())
objectivePhenomena=@($Phenomena)
coverage=[pscustomobject][ordered]@{
status='overview-complete'
wholeInputDirectoryReturned=$true
returned=[pscustomobject][ordered]@{
configurationOrderEntries=$configurationCount
adjacentPairEntries=$pairCount
objectivePhenomena=[int]@($Phenomena).Count
}
notReturned=@(
[pscustomobject][ordered]@{kind='configuration-statistics';count=$configurationCount;status='available-via-detail'}
[pscustomobject][ordered]@{kind='paired-benefit-differences';count=[int]$pairedDifferenceCount;status='available-via-detail'}
[pscustomobject][ordered]@{kind='raw-observations';count=[int]$analysis.observationStatusCounts.total;status='not-returned-in-structured-views'}
[pscustomobject][ordered]@{kind='metric-definitions';count=[int]$Model.MetricList.Count;status='metadata-only-returned'}
)
furtherQueries=(New-AdjacentQueryHints)
}
limitations=@(Get-AdjacentQueryLimitations)
}
}
function New-AdjacentDetailProjection($Model,$EvidenceVersion,$Tokens,$IndexedPairs,$Phenomena,$PairIndexes){
$selectedFacts=[Collections.Generic.List[object]]::new()
foreach($fact in @($Phenomena)){
$fullySelected=$true
foreach($part in @($fact.pairIndexes)){
if($PairIndexes -notcontains [int]$part){$fullySelected=$false}
}
if($fullySelected){$selectedFacts.Add($fact)|Out-Null}
}
$selectedPhenomena=@($selectedFacts.ToArray())
$pairItems=[Collections.Generic.List[object]]::new()
$configIndexes=[Collections.Generic.HashSet[int]]::new()
$pairedDifferenceCount=0
$returnedByIndex=@{}
foreach($index in @($PairIndexes)){
$rawPair=$Model.Pairs[[int]$index - 1]
$returnedByIndex[[int]$index]=$rawPair
$pairItems.Add((ConvertTo-AdjacentQueryPair $rawPair([int]$index) $Model $selectedPhenomena))|Out-Null
$pairedDifferenceCount+=[int]$rawPair.MatchedCount
[void]$configIndexes.Add([int]$rawPair.From.Order - 1)
[void]$configIndexes.Add([int]$rawPair.To.Order - 1)
}
$configItems=[Collections.Generic.List[object]]::new()
foreach($config in @($Model.Configs)){
if($configIndexes.Contains([int]$config.Order - 1)){
$configItems.Add((ConvertTo-AdjacentQueryConfiguration $config $Model))|Out-Null
}
}
$resolved=[Collections.Generic.List[object]]::new()
foreach($index in @($PairIndexes)){
$rawPair=$Model.Pairs[[int]$index - 1]
$selector=[string]$rawPair.From.Id+':'+[string]$rawPair.To.Id
$requestedBy=[Collections.Generic.List[string]]::new()
foreach($token in @($Tokens)){
$matchesPair=$false
if($token -cmatch '\A[1-9][0-9]*\z' -and $token.Length -le 18){
$numeric=0
if([int]::TryParse($token,[Globalization.NumberStyles]::None,$inv,[ref]$numeric) -and $numeric -eq [int]$index){$matchesPair=$true}
}
elseif($token -ceq $selector){$matchesPair=$true}
if($matchesPair){$requestedBy.Add($token)|Out-Null}
}
$resolved.Add([pscustomobject][ordered]@{
pairIndex=[int]$index
selector=$selector
requestedBy=@($requestedBy.ToArray())
})|Out-Null
}
$selection=[pscustomobject][ordered]@{
kind='pairs'
mode='explicit'
requested=@($Tokens)
requestedReferenceCount=[int]@($Tokens).Count
resolved=@($resolved.ToArray())
resolvedPairCount=[int]@($PairIndexes).Count
deduplicatedReferenceCount=[int](@($Tokens).Count - @($PairIndexes).Count)
resultOrder='original-adjacent-order'
}
return [pscustomobject][ordered]@{
queryVersion='1.0'
kind='adjacent-benefit-query'
view='detail'
evidenceVersion=$EvidenceVersion
provenance=(New-AdjacentQueryProvenance $Model)
deltaConvention='to-minus-from'
metrics=@(New-AdjacentQueryMetricProjection $Model)
selection=$selection
result=[pscustomobject][ordered]@{
pairs=@($pairItems.ToArray())
configurations=@($configItems.ToArray())
}
objectivePhenomena=@($selectedPhenomena)
coverage=[pscustomobject][ordered]@{
status='complete-for-selection'
wholeInputPairsSelected=(@($PairIndexes).Count -eq [int]$Model.Pairs.Count)
returned=[pscustomobject][ordered]@{
adjacentPairs=[int]@($PairIndexes).Count
configurations=[int]$configItems.Count
pairedBenefitDifferences=[int]$pairedDifferenceCount
objectivePhenomena=[int]$selectedPhenomena.Count
}
notReturned=@(
[pscustomobject][ordered]@{kind='adjacent-pairs';count=[int]([int]$Model.Pairs.Count - @($PairIndexes).Count);status='available-via-detail'}
[pscustomobject][ordered]@{kind='configurations';count=[int]([int]$Model.Configs.Count - $configItems.Count);status='not-selected'}
)
furtherQueries=(New-AdjacentQueryHints)
}
limitations=@(Get-AdjacentQueryLimitations)
}
}
function New-AdjacentSelectorNotFoundProjection($Model,$EvidenceVersion,$Tokens,$Unresolved,$ResolvedIndexes){
$resolved=[Collections.Generic.List[object]]::new()
foreach($index in @($ResolvedIndexes)){
$rawPair=$Model.Pairs[[int]$index - 1]
$selector=[string]$rawPair.From.Id+':'+[string]$rawPair.To.Id
$by=[Collections.Generic.List[string]]::new()
foreach($token in @($Tokens)){
if($token -ceq $selector){$by.Add($token)|Out-Null}
elseif($token -cmatch '\A[1-9][0-9]*\z' -and $token.Length -le 18){
$numeric=0
if([int]::TryParse($token,[Globalization.NumberStyles]::None,$inv,[ref]$numeric) -and $numeric -eq [int]$index){$by.Add($token)|Out-Null}
}
}
$resolved.Add([pscustomobject][ordered]@{pairIndex=[int]$index;selector=$selector;requestedBy=@($by.ToArray())})|Out-Null
}
return [pscustomobject][ordered]@{
queryVersion='1.0'
kind='adjacent-benefit-query'
view='detail'
evidenceVersion=$EvidenceVersion
provenance=(New-AdjacentQueryProvenance $Model)
deltaConvention='to-minus-from'
metrics=@(New-AdjacentQueryMetricProjection $Model)
selection=[pscustomobject][ordered]@{
kind='pairs'
mode='explicit'
requested=@($Tokens)
requestedReferenceCount=[int]@($Tokens).Count
resolved=@($resolved.ToArray())
resolvedPairCount=[int]@($ResolvedIndexes).Count
unresolved=@($Unresolved)
}
result=$null
objectivePhenomena=@()
coverage=[pscustomobject][ordered]@{
status='not-found'
returned=[pscustomobject][ordered]@{adjacentPairs=0;configurations=0;pairedBenefitDifferences=0;objectivePhenomena=0}
unresolvedSelectors=@($Unresolved)
furtherQueries=(New-AdjacentQueryHints)
}
limitations=@(Get-AdjacentQueryLimitations)
}
}
function Add-Svg([string]$Part) {
    Require ($script:svg.Length + $Part.Length -le 8388608)
    [void]$script:svg.AppendLine($Part)
}
function Coordinate($Value) {
    if ($Value -is [decimal]) { return Num $Value }
    return Px ([double]$Value)
}
function Rect($X, $Y, $W, $H, [string]$Color, [string]$Extra = '') {
    Require ($W -ge 0 -and $H -ge 0)
    Add-Svg "<rect x='$(Coordinate $X)' y='$(Coordinate $Y)' width='$(Coordinate $W)' height='$(Coordinate $H)' fill='$Color'$Extra/>"
}
function Line($X1, $Y1, $X2, $Y2, [string]$Color, $Weight = 1, [string]$Extra = '') {
    Add-Svg "<line x1='$(Coordinate $X1)' y1='$(Coordinate $Y1)' x2='$(Coordinate $X2)' y2='$(Coordinate $Y2)' stroke='$Color' stroke-width='$(Coordinate $Weight)'$Extra/>"
}
function Circle($X, $Y, $Radius, [string]$Fill, [string]$Extra = '') {
    Add-Svg "<circle cx='$(Coordinate $X)' cy='$(Coordinate $Y)' r='$(Coordinate $Radius)' fill='$Fill'$Extra/>"
}
function Text-Length([string]$Value, [double]$Size) {
    $width = 0.0
    foreach ($ch in $Value.ToCharArray()) {
        $code = [int]$ch
        if ($code -gt 255) { $width += $Size }
        elseif ($ch -cmatch '[WMmw]') { $width += $Size * 0.80 }
        elseif ($ch -cmatch '[ ilI1.,:''|]') { $width += $Size * 0.34 }
        else { $width += $Size * 0.61 }
    }
    return $width
}
function Txt([double]$X, [double]$Y, [string]$Value, [double]$Size, [string]$Color,
    [string]$Anchor = 'start', [int]$Weight = 400, [double]$Space = 0) {
    $fit = ''
    if ($Space -gt 0 -and (Text-Length $Value $Size) -gt $Space) {
        $fit = " textLength='$(Px $Space)' lengthAdjust='spacingAndGlyphs'"
    }
    $safe = Escape-Text $Value
    Add-Svg "<text x='$(Px $X)' y='$(Px $Y)' font-size='$(Px $Size)' fill='$Color' text-anchor='$Anchor' font-weight='$Weight'$fit>$safe</text>"
}
function Wrap-Text([string]$Value, [int]$Maximum) {
    $lines = [Collections.Generic.List[string]]::new()
    $rest = $Value
    while ($rest.Length -gt $Maximum) {
        $cut = $Maximum
        $space = $rest.LastIndexOf(' ', [math]::Min($Maximum, $rest.Length - 1))
        if ($space -gt [int]($Maximum * 0.55)) { $cut = $space }
        $lines.Add($rest.Substring(0, $cut).TrimEnd())
        $rest = $rest.Substring($cut).TrimStart()
    }
    if ($rest.Length) { $lines.Add($rest) }
    return $lines.ToArray()
}
function Get-ValueSummary($Pair) {
    $counts = @{}
    $values = @()
    foreach ($paired in $Pair.PairedDiffs) {
        $key = Num ([decimal]$paired.Value)
        if (!$counts.ContainsKey($key)) {
            $counts[$key] = 0
            $values += [decimal]$paired.Value
        }
        $counts[$key]++
    }
    $tokens = @()
    foreach ($value in @($values | Sort-Object)) {
        $key = Num $value
        $countText = if ($counts[$key] -gt 1) { " ×$($counts[$key])" } else { '' }
        $tokens += ((Signed-Display $value) + $countText)
    }
    return $tokens
}
function Wrap-ValueTokens([string[]]$Tokens, [int]$Maximum) {
    if ($Tokens.Count -eq 0) { return @() }
    $lines = @()
    $line = ''
    foreach ($token in $Tokens) {
        $next = if ($line.Length) { "$line · $token" } else { $token }
        if ($line.Length -and $next.Length -gt $Maximum) {
            $lines += $line
            $line = $token
        }
        else { $line = $next }
    }
    if ($line.Length) { $lines += $line }
    return $lines
}
function Prepare-Layout($Model, [bool]$Mobile) {
    foreach ($pair in $Model.Pairs) {
        $tokens = @(Get-ValueSummary $pair)
        $lineWidth = if ($Mobile) { 42 } else { 53 }
        $lines = @(Wrap-ValueTokens $tokens $lineWidth)
        $pair | Add-Member -NotePropertyName ValueTokens -NotePropertyValue $tokens -Force
        $pair | Add-Member -NotePropertyName ValueLines -NotePropertyValue $lines -Force
        if (-not $pair.Comparable -or $null -eq $pair.BenefitDelta) {
            $height = if ($Mobile) { 210 } else { 176 }
        }
        elseif ($pair.MatchedCount -eq 0) {
            $height = if ($Mobile) { 226 } else { 190 }
        }
        else {
            $height = ($(if ($Mobile) { 210 } else { 164 })) + ([math]::Max(1, $lines.Count) * 18)
        }
        $pair | Add-Member -NotePropertyName RowHeight -NotePropertyValue $height -Force
    }
    $perPage = if ($Mobile) { 4 } else { 6 }
    $pages = [Collections.Generic.List[object]]::new()
    for ($offset = 0; $offset -lt [math]::Max(1, $Model.Pairs.Count); $offset += $perPage) {
        $items = if ($Model.Pairs.Count) {
            @($Model.Pairs[$offset..([math]::Min($offset + $perPage - 1, $Model.Pairs.Count - 1))])
        } else { @() }
        $pages.Add([pscustomobject]@{ Index = $pages.Count + 1; Pairs = @($items) })
    }
    $headerShift = if ($Mobile) { Get-Mobile-Header-Shift $Model } else { 0 }
    for ($i = 0; $i -lt $pages.Count; $i++) {
        $page = $pages[$i]
        $start = if ($i -eq 0) { 334 } else { 216 }
        $start += $headerShift
        $cursor = $start
        foreach ($pair in $page.Pairs) { $cursor += $pair.RowHeight }
        if ($page.Pairs.Count -eq 0) { $cursor += 150 }
        $page | Add-Member -NotePropertyName RowStart -NotePropertyValue $start -Force
        $page | Add-Member -NotePropertyName Height -NotePropertyValue ($cursor + 18) -Force
    }
    return $pages.ToArray()
}
function Summary-Text($Model) {
    $pair = $null
    for ($i = $Model.Pairs.Count - 1; $i -ge 0; $i--) {
        if ($Model.Pairs[$i].Comparable -and
            ($null -ne $Model.Pairs[$i].BenefitDelta -or $null -ne $Model.Pairs[$i].CostDelta)) {
            $pair = $Model.Pairs[$i]
            break
        }
    }
    if ($null -eq $pair) {
        return [pscustomobject]@{
            Main = '当前没有可计算的相邻变化'
            Sub = '保留配置顺序与缺口；失败、无效、缺值和不可比记录不会补零或强行比较。'
        }
    }
    $parts = @()
    if ($null -ne $pair.CostDelta -and $Model.RoleMap.ContainsKey('cost')) {
        $parts += Direction-Label $pair.CostDelta 'cost' $Model.RoleMap.cost.Unit
    }
    if ($null -ne $pair.BenefitDelta) {
        $parts += Direction-Label $pair.BenefitDelta 'benefit' $Model.RoleMap.benefit.Unit
    }
    $sub = if ($pair.MatchedCount -gt 0) {
        "主数值优先采用逐轮记录；右侧另列 $($pair.MatchedCount) 组明确配对。"
    } else {
        '主数值优先采用逐轮记录；没有明确的逐轮同组标识时不画复测点。'
    }
    return [pscustomobject]@{
        Main = "$($pair.From.Id) → $($pair.To.Id)：" + ($parts -join '，')
        Sub = $sub
    }
}
function Format-Tick([decimal]$Value, [decimal]$Step, [bool]$Compact = $false) {
    if ($Value -eq 0) { return '0' }
    $absolute = [math]::Abs($Value)
    $body = ''
    if ($absolute -lt $decimalThousandth -or $absolute -ge [decimal]1000000000) {
        $body = $absolute.ToString('0.####E+0', $inv)
    }
    else {
        $stepText = Num ([math]::Abs($Step))
        $decimals = if ($stepText.Contains('.')) { $stepText.Split('.')[1].Length } else { 0 }
        $format = if ($decimals -gt 0) {
            '#,##0.' + ('0' * $decimals)
        }
        else { '#,##0' }
        $body = $absolute.ToString($format, $inv)
    }
    if ($Compact -and (Text-Length $body 9) -gt 38) {
        $body = $absolute.ToString('0.####E+0', $inv)
    }
    if ($Value -lt 0) { return [char]0x2212 + $body }
    return $body
}
function Draw-Axis-Scale($Domain, [double]$Start, [double]$End, [bool]$Reverse,
    [string]$Color, [string]$AxisName, [bool]$Mobile, [double]$LineY) {
    if ($null -eq $Domain) { return }
    $grid = '#2b3a47'
    $white = '#f0f5fa'
    Line $Start $LineY $End $LineY $grid 1
    foreach ($tick in $Domain.Ticks) {
        $x = Domain-X $tick $Domain $Start $End $Reverse
        $isZero = $tick -eq 0
        $tickColor = if ($isZero) { $white } else { $Color }
        $tickWeight = if ($isZero) { 1.6 } else { 1 }
        $tickFontSize = if ($Mobile) { 9 } else { 10 }
        $tickLabel = Format-Tick $tick $Domain.Step $Mobile
        $tickWidth = Text-Length $tickLabel $tickFontSize
        $labelX = $x
        $labelAnchor = 'middle'
        $leftRoom = [decimal]$x - [decimal]$Start
        $rightRoom = [decimal]$End - [decimal]$x
        if ($leftRoom -lt ([decimal]$tickWidth / [decimal]2)) {
            $labelX = [decimal]$Start
            $labelAnchor = 'start'
        }
        elseif ($rightRoom -lt ([decimal]$tickWidth / [decimal]2)) {
            $labelX = [decimal]$End
            $labelAnchor = 'end'
        }
        Add-Svg "<g data-axis-tick='$AxisName' data-tick='$(Num $tick)' data-tick-x='$(Coordinate $x)' data-label-x='$(Coordinate $labelX)' data-label-anchor='$labelAnchor' data-zero-tick='$($isZero.ToString().ToLowerInvariant())'>"
        Line $x $LineY $x ($LineY + 4) $tickColor $tickWeight
        Txt $labelX ($LineY + 15) $tickLabel $tickFontSize $tickColor $labelAnchor 500
        Add-Svg '</g>'
    }
}
function Wrap-By-Width([string]$Value, [double]$Size, [double]$Space) {
    $lines = [Collections.Generic.List[string]]::new()
    $rest = $Value.Trim()
    while ($rest.Length -gt 0) {
        if ((Text-Length $rest $Size) -le $Space) {
            $lines.Add($rest)
            break
        }
        $fit = 0
        for ($length = 1; $length -le $rest.Length; $length++) {
            if ((Text-Length $rest.Substring(0, $length) $Size) -gt $Space) { break }
            $fit = $length
        }
        if ($fit -eq 0) { $fit = 1 }
        $spaceIndex = $rest.LastIndexOf(' ', $fit - 1)
        if ($spaceIndex -gt [int]($fit * 0.55)) { $fit = $spaceIndex }
        $line = $rest.Substring(0, $fit).TrimEnd()
        if ($line.Length) { $lines.Add($line) }
        $rest = $rest.Substring($fit).TrimStart()
    }
    return $lines.ToArray()
}
function Role-Titles($Model) {
    $cost = if ($Model.RoleMap.ContainsKey('cost')) {
        "成本 · $($Model.RoleMap.cost.Label) ($($Model.RoleMap.cost.Unit))"
    }
    else { '成本指标未提供' }
    $benefit = "收益 · $($Model.RoleMap.benefit.Label) ($($Model.RoleMap.benefit.Unit))"
    return [pscustomobject]@{ Cost = $cost; Benefit = $benefit }
}
function Get-Mobile-Header-Shift($Model) {
    $titles = Role-Titles $Model
    $leftLines = @(Wrap-By-Width $titles.Cost 9 147)
    $rightLines = @(Wrap-By-Width $titles.Benefit 9 147)
    return ([math]::Max($leftLines.Count, $rightLines.Count) - 1) * 14
}
function Draw-Axis-Header($Model, [double]$Y, [bool]$Mobile, $Metrics) {
    $margin = if ($Mobile) { 18 } else { 48 }
    $width = if ($Mobile) { 390 } else { 1280 }
    $center = $width / 2
    $sub = '#b4c5d4'
    $grid = '#2b3a47'
    $copper = '#ffba7c'
    $teal = '#59dfc6'
    $rightRoleSpace = ($width - $margin) - ($center + 30)
    $titles = Role-Titles $Model
    $headerShift = if ($Mobile) { Get-Mobile-Header-Shift $Model } else { 0 }
    if ($Mobile) {
        $leftLines = @(Wrap-By-Width $titles.Cost 9 147)
        $rightLines = @(Wrap-By-Width $titles.Benefit 9 147)
        $leftColor = if ($Model.RoleMap.ContainsKey('cost')) { $copper } else { $sub }
        for ($line = 0; $line -lt $leftLines.Count; $line++) {
            Txt $margin (16 + 14 * $line) $leftLines[$line] 9 $leftColor start 700
        }
        for ($line = 0; $line -lt $rightLines.Count; $line++) {
            Txt ($width - $margin) (16 + 14 * $line) $rightLines[$line] 9 $teal 'end' 700
        }
        Txt $center 16 '相邻配置' 9 $sub 'middle' 700
    }
    else {
        $leftColor = if ($Model.RoleMap.ContainsKey('cost')) { $copper } else { $sub }
        Txt $margin 18 $titles.Cost 12 $leftColor start 700 ($center - $margin - 30)
        Txt $center 18 '相邻配置' 12 $sub 'middle' 700
        Txt ($width - $margin) 18 $titles.Benefit 12 $teal 'end' 700 $rightRoleSpace
    }
    Line $margin (29 + $headerShift) ($width - $margin) (29 + $headerShift) $grid
    Rect $margin (38 + $headerShift) 18 6 $copper
    Txt ($margin + 24) (45 + $headerShift) '均值差' 11 $sub start 400 62
    Rect ($margin + 92) (38 + $headerShift) 18 6 $teal
    Txt ($margin + 116) (45 + $headerShift) '均值差' 11 $sub start 400 62
    $pointLegend = if ($Mobile) {
        '配对点：负=铜 / 正=青 / 零=中性'
    }
    else { '配对点：负收益铜色 · 正收益青色 · 持平中性；铜底只标负收益区' }
    Txt ($width - $margin) (45 + $headerShift) $pointLegend 11 $sub 'end' 400 $(if ($Mobile) { 220 } else { 330 })

    $leftStart = $margin
    $leftEnd = if ($Mobile) { 172 } else { 500 }
    $rightStart = if ($Mobile) { 218 } else { 780 }
    $rightEnd = $width - $margin
    $pairedStart = if ($Mobile) { $margin } else { $rightStart }
    $pairedEnd = if ($Mobile) { $width - $margin } else { $rightEnd }
    Draw-Axis-Scale $Model.CostDomain $leftStart $leftEnd $true $copper 'cost' $Mobile (68 + $headerShift)
    Draw-Axis-Scale $Model.BenefitDomain $rightStart $rightEnd $false $teal 'benefit' $Mobile (68 + $headerShift)
    Txt $pairedStart (100 + $headerShift) '同组实测差' 10 $sub start 600
    Draw-Axis-Scale $Model.PairedDomain $pairedStart $pairedEnd $false $teal 'paired' $Mobile (106 + $headerShift)
}
function Draw-Mean-Panel($Model, $Pair, [string]$Role, [double]$Start, [double]$End,
    [double]$RowY, $Domain, $Delta, $StatA, $StatB, [bool]$Comparable, [bool]$Mobile) {
    $metric = $Model.RoleMap[$Role]
    $color = if ($Role -ceq 'cost') { '#ffba7c' } else { '#59dfc6' }
    $sub = '#b4c5d4'
    $white = '#f0f5fa'
    $muted = '#738594'
    $labelY = $RowY + $(if ($Mobile) { 62 } else { 38 })
    $barY = $RowY + $(if ($Mobile) { 79 } else { 55 })
    if ($null -eq $metric) {
        Txt (($Start + $End) / 2) $labelY '未提供该角色指标' 12 $sub 'middle' 400 ($End - $Start)
        return
    }
    if ($Comparable -and $null -ne $Delta) {
        $reverse = $Role -ceq 'cost'
        $zero = Domain-X ([decimal]0) $Domain $Start $End $reverse
        $at = Domain-X ([decimal]$Delta) $Domain $Start $End $reverse
        $zeroTop = if ($Mobile) { $RowY + 67 } else { $RowY + 43 }
        $zeroBottom = if ($Mobile) { $RowY + 103 } else { $RowY + 79 }
        Line $zero $zeroTop $zero $zeroBottom '#607383' 1 " data-zero-for='$Role'"
        if ($Delta -ne 0) {
            $barStart = if ($zero -le $at) { $zero } else { $at }
            $barWidth = if ($zero -le $at) { $at - $zero } else { $zero - $at }
            Rect $barStart $barY $barWidth 11 $color " data-value='$(Num $Delta)'"
        }
        else { Circle $zero ($barY + 5.5) 3.5 '#10171e' " stroke='$color' stroke-width='1.5' data-value='0'" }
        Txt (($Start + $End) / 2) $labelY (Direction-Label $Delta $Role $metric.Unit) 13 $color 'middle' 700 ($End - $Start)
    }
    else {
        $message = if (-not $Comparable) { '不可比，不显示差值' } else { '至少一侧缺少有效值' }
        Txt (($Start + $End) / 2) $labelY $message 12 $muted 'middle' 400 ($End - $Start)
        if ($null -ne $StatA.Mean -or $null -ne $StatB.Mean) {
            $a = if ($null -eq $StatA.Mean) { '缺有效值' } else { Value-Display ([decimal]$StatA.Mean) }
            $b = if ($null -eq $StatB.Mean) { '缺有效值' } else { Value-Display ([decimal]$StatB.Mean) }
            $separateY = if ($Mobile) { $RowY + 130 } else { $RowY + 116 }
            Txt (($Start + $End) / 2) $separateY "$($Pair.From.Id) 均值 $a  /  $($Pair.To.Id) 均值 $b" 11 $sub 'middle' 400 ($End - $Start)
        }
    }
    $countsY = $RowY + $(if ($Mobile) { 108 } else { 88 })
    $countSize = if ($Mobile) { 9 } else { 11 }
    Txt $Start $countsY "$($Pair.From.Id) $(Count-Text $StatA -Compact:$Mobile)" $countSize $sub start 400 (($End - $Start) / 2 - 3)
    Txt $End $countsY "$($Pair.To.Id) $(Count-Text $StatB -Compact:$Mobile)" $countSize $sub 'end' 400 (($End - $Start) / 2 - 3)
}
function Draw-Pair($Model, $Pair, [double]$Y, [bool]$Mobile) {
    $width = if ($Mobile) { 390 } else { 1280 }
    $margin = if ($Mobile) { 18 } else { 48 }
    $center = $width / 2
    $leftStart = $margin
    $leftEnd = if ($Mobile) { 172 } else { 500 }
    $rightStart = if ($Mobile) { 218 } else { 780 }
    $rightEnd = $width - $margin
    $white = '#f0f5fa'
    $sub = '#b4c5d4'
    $grid = '#2b3a47'
    $teal = '#59dfc6'
    $copper = '#ffba7c'
    $neutralPoint = '#b4c5d4'
    $muted = '#738594'
    $difference = if ($null -eq $Pair.BenefitDelta) { '' } else { Num ([decimal]$Pair.BenefitDelta) }
    $costDifference = if ($null -eq $Pair.CostDelta) { '' } else { Num ([decimal]$Pair.CostDelta) }
    $pairedMean = if ($null -eq $Pair.PairedMean) { '' } else { Num ([decimal]$Pair.PairedMean) }
    $pairedMinValue = if ($null -eq $Pair.PairedMin) { '' } else { Num ([decimal]$Pair.PairedMin) }
    $pairedMaxValue = if ($null -eq $Pair.PairedMax) { '' } else { Num ([decimal]$Pair.PairedMax) }
    $reason = Escape-Text $Pair.Reason
    $pairTitle = Escape-Text "$($Pair.From.Id) $($Pair.From.Label) → $($Pair.To.Id) $($Pair.To.Label) $($Pair.Reason)"
    Add-Svg "<g data-pair='1' data-from='$($Pair.From.Id)' data-to='$($Pair.To.Id)' data-state='$($Pair.State)' data-comparable='$($Pair.Comparable.ToString().ToLowerInvariant())' data-cost-diff='$costDifference' data-benefit-diff='$difference' data-matched='$($Pair.MatchedCount)' data-paired-mean='$pairedMean' data-paired-min='$pairedMinValue' data-paired-max='$pairedMaxValue' data-up='$($Pair.Up)' data-equal='$($Pair.Equal)' data-down='$($Pair.Down)' data-unmatched-a='$($Pair.UnmatchedA)' data-unmatched-b='$($Pair.UnmatchedB)'><title>$pairTitle</title>"
    Line $margin $Y ($width - $margin) $Y $grid
    Txt $center ($Y + 25) "$($Pair.From.Id) → $($Pair.To.Id)" 16 $white 'middle' 700
    $configLine = "$($Pair.From.Label) → $($Pair.To.Label)"
    $configSpace = if ($Mobile) { $width - 2 * $margin } else { $rightStart - $leftEnd - 16 }
    if ((Text-Length $configLine 11) -le $configSpace) {
        Txt $center ($Y + 42) $configLine 11 $sub 'middle' 400 $configSpace
    }
    if ($Pair.State -ceq 'blocked') {
        Rect $margin ($Y + 54) ($width - 2 * $margin) 62 '#202a33'
        Rect $margin ($Y + 54) 3 62 $copper
        $lines = @(Wrap-Text $Pair.Reason $(if ($Mobile) { 34 } else { 95 }))
        $lineY = $Y + 77
        foreach ($line in $lines[0..([math]::Min(2, $lines.Count - 1))]) {
            Txt ($margin + 13) $lineY $line 13 '#ffba7c' start 700 ($width - 2 * $margin - 24)
            $lineY += 20
        }
    }
    else {
        Draw-Mean-Panel $Model $Pair 'cost' $leftStart $leftEnd $Y $Model.CostDomain $Pair.CostDelta $Pair.CostStatA $Pair.CostStatB $Pair.Comparable $Mobile
        Draw-Mean-Panel $Model $Pair 'benefit' $rightStart $rightEnd $Y $Model.BenefitDomain $Pair.BenefitDelta $Pair.BenefitStatA $Pair.BenefitStatB $Pair.Comparable $Mobile
        if (-not $Pair.Comparable) {
            $message = "不可比：$($Pair.Reason)"
            $lines = @(Wrap-Text $message $(if ($Mobile) { 42 } else { 82 }))
            $lineY = $Y + $(if ($Mobile) { 154 } else { 144 })
            foreach ($line in $lines) {
                Txt $margin $lineY $line 12 '#d7ad85' start 400 ($width - 2 * $margin)
                $lineY += 17
            }
        }
        elseif ($null -ne $Pair.BenefitDelta) {
            $trackStart = if ($Mobile) { $margin } else { $rightStart }
            $trackEnd = if ($Mobile) { $width - $margin } else { $rightEnd }
            $textY = $Y + $(if ($Mobile) { 130 } else { 106 })
            if ($Pair.MatchedCount -gt 0) {
                $pairedMeanText = (Signed-Display ([decimal]$Pair.PairedMean)) + ' ' + $Model.RoleMap.benefit.Unit
                $summary = "配对 $($Pair.MatchedCount) 组，配对均差 $pairedMeanText；提高 $($Pair.Up) · 持平 $($Pair.Equal) · 下降 $($Pair.Down)"
                if ($Pair.MatchedCount -eq 1) { $summary = '本次变化，波动未知；' + $summary }
                if ($Pair.UnmatchedA -or $Pair.UnmatchedB) {
                    $summary += "；未配对 $($Pair.From.Id) $($Pair.UnmatchedA) / $($Pair.To.Id) $($Pair.UnmatchedB)"
                }
                Txt $trackStart $textY $summary 11 $sub start 400 ($trackEnd - $trackStart)
                $trackY = $Y + $(if ($Mobile) { 146 } else { 119 })
                $trackH = 24
                $zero = Domain-X ([decimal]0) $Model.PairedDomain $trackStart $trackEnd
                Rect $trackStart $trackY ($trackEnd - $trackStart) $trackH '#17232d'
                if ($zero -gt $trackStart) {
                    Rect $trackStart $trackY ($zero - [decimal]$trackStart) $trackH '#332922' " data-negative-benefit-zone='1'"
                }
                Line $zero $trackY $zero ($trackY + $trackH) '#c7d2dc' 1.5 " data-paired-zero='1'"
                if ($Pair.PairedMin -ne $Pair.PairedMax) {
                    $minX = Domain-X ([decimal]$Pair.PairedMin) $Model.PairedDomain $trackStart $trackEnd
                    $maxX = Domain-X ([decimal]$Pair.PairedMax) $Model.PairedDomain $trackStart $trackEnd
                    Line $minX ($trackY + $trackH / 2) $maxX ($trackY + $trackH / 2) '#9faebd' 2.5 " data-range='1'"
                }
                foreach ($paired in $Pair.PairedDiffs) {
                    $pointX = Domain-X ([decimal]$paired.Value) $Model.PairedDomain $trackStart $trackEnd
                    $pairedValue = [decimal]$paired.Value
                    $pointColor = if ($pairedValue -lt 0) { $copper } elseif ($pairedValue -gt 0) { $teal } else { $neutralPoint }
                    $polarity = if ($pairedValue -lt 0) { 'negative' } elseif ($pairedValue -gt 0) { 'positive' } else { 'zero' }
                    Circle $pointX ($trackY + $trackH / 2) 4 $pointColor " data-pair-point='1' data-polarity='$polarity' data-group='$($paired.Group)' data-diff='$(Num $pairedValue)'"
                }
                $valueY = $trackY + $trackH + 20
                foreach ($line in $Pair.ValueLines) {
                    Txt $trackStart $valueY ("实测得分差：" + $line) 11 $teal start 400 ($trackEnd - $trackStart)
                    $valueY += 18
                }
            }
            else {
                Txt $trackStart $textY '无可靠配对：不按行号、先后或相近数值强配，右侧不画复测点。' 11 '#d7ad85' start 400 ($trackEnd - $trackStart)
                $meanA = Value-Display ([decimal]$Pair.BenefitStatA.Mean)
                $meanB = Value-Display ([decimal]$Pair.BenefitStatB.Mean)
                $mainDelta = Direction-Label ([decimal]$Pair.BenefitDelta) 'benefit' $Model.RoleMap.benefit.Unit
                Txt $trackStart ($textY + 20) "全部采用值均值：$($Pair.From.Id) $meanA / $($Pair.To.Id) $meanB；均差 $mainDelta。" 11 $sub start 400 ($trackEnd - $trackStart)
                Txt $trackStart ($textY + 40) "主值数：$($Pair.From.Id) $($Pair.BenefitStatA.Valid.Count) / $($Pair.To.Id) $($Pair.BenefitStatB.Valid.Count)。" 11 $sub start 400 ($trackEnd - $trackStart)
            }
        }
    }
    Add-Svg '</g>'
}
function Draw-Page($Model, $Page, [double]$PageY, [int]$PageCount, [bool]$Mobile, $Metrics, $Hero) {
    $width = if ($Mobile) { 390 } else { 1280 }
    $margin = if ($Mobile) { 18 } else { 48 }
    $copper = '#ffba7c'
    $sub = '#b4c5d4'
    $white = '#f0f5fa'
    $grid = '#2b3a47'
    Add-Svg "<g data-page='$($Page.Index)' transform='translate(0 $PageY)'>"
    Rect 0 0 $width $Page.Height '#10171e'
    Txt $margin 29 'PCHW   /   ADJACENT GAIN' 12 $copper start 700 190
    Txt ($width - $margin) 29 "$($Model.Source) · $($Page.Index)/$PageCount" 11 $sub 'end' 400 160
    if ($Page.Index -eq 1) {
        Txt $margin 68 '相邻配置，这一步换来了什么？' 28 $white start 700 ($width - 2 * $margin)
        Txt $margin 96 '按真实调试顺序比较 B−A；只描述本次记录，不推断长期稳定。' 13 $sub start 400 ($width - 2 * $margin)
        Rect $margin 114 ($width - 2 * $margin) 86 '#19252f'
        Rect $margin 114 3 86 $copper
        Txt ($margin + 14) 143 $Hero.Main 18 $white start 700 ($width - 2 * $margin - 28)
        $subLines = @(Wrap-Text $Hero.Sub $(if ($Mobile) { 42 } else { 105 }))
        Txt ($margin + 14) 169 $subLines[0] 12 $sub start 400 ($width - 2 * $margin - 28)
    }
    else {
        Txt $margin 70 '相邻收益与复测 · 续页' 21 $white start 700 ($width - 2 * $margin)
    }
    $axisY = if ($Page.Index -eq 1) { 230 } else { 112 }
    Add-Svg "<g transform='translate(0 $(Px ($axisY - 24)))'>"
    Draw-Axis-Header $Model 0 $Mobile $Metrics
    Add-Svg '</g>'
    if ($Page.Pairs.Count -eq 0) {
        Rect $margin 285 ($width - 2 * $margin) 84 '#1b252e'
        $only = $Model.Configs[0]
        if ($only.Status -cne 'recorded') {
            $word = if ($only.Status -ceq 'failed') { '失败' } else { '无效' }
            Txt $margin 317 "$($only.Id) $word：$($only.StatusReason)" 15 '#ffba7c' start 700 ($width - 2 * $margin - 24)
            Txt $margin 342 '没有相邻比较；保留状态和原因，不补零，也不连接其他记录。' 12 $sub start 400 ($width - 2 * $margin - 24)
        }
        else {
            Txt $margin 317 '仅有一套记录，无法形成相邻比较。' 15 $white start 700 ($width - 2 * $margin - 24)
            $benefitOnly = Get-Stat $only $Model.RoleMap.benefit.Key
            Txt $margin 342 "现状：$($Model.RoleMap.benefit.Label) $(Count-Text $benefitOnly)。" 12 $sub start 400 ($width - 2 * $margin - 24)
        }
    }
    $y = $Page.RowStart
    foreach ($pair in $Page.Pairs) {
        Draw-Pair $Model $pair $y $Mobile
        $y += $pair.RowHeight
    }
    Add-Svg '</g>'
}
function Draw-Svg($Model, [bool]$Mobile) {
    $pages = @(Prepare-Layout $Model $Mobile)
    $hero = Summary-Text $Model
    $footerHeight = if ($Mobile) { 200 } else { 158 }
    $totalHeight = $footerHeight
    foreach ($page in $pages) { $totalHeight += $page.Height }
    Require ($totalHeight -le 32760)
    $script:svg = [Text.StringBuilder]::new()
    $font = 'Microsoft YaHei, Noto Sans CJK SC, sans-serif'
    $costLow = if ($null -eq $Model.CostDomain) { '' } else { Num ([decimal]$Model.CostDomain.Low) }
    $costHigh = if ($null -eq $Model.CostDomain) { '' } else { Num ([decimal]$Model.CostDomain.High) }
    $benefitLow = if ($null -eq $Model.BenefitDomain) { '' } else { Num ([decimal]$Model.BenefitDomain.Low) }
    $benefitHigh = if ($null -eq $Model.BenefitDomain) { '' } else { Num ([decimal]$Model.BenefitDomain.High) }
    $pairedLow = if ($null -eq $Model.PairedDomain) { '' } else { Num ([decimal]$Model.PairedDomain.Low) }
    $pairedHigh = if ($null -eq $Model.PairedDomain) { '' } else { Num ([decimal]$Model.PairedDomain.High) }
    $costStep = if ($null -eq $Model.CostDomain) { '' } else { Num ([decimal]$Model.CostDomain.Step) }
    $benefitStep = if ($null -eq $Model.BenefitDomain) { '' } else { Num ([decimal]$Model.BenefitDomain.Step) }
    $pairedStep = if ($null -eq $Model.PairedDomain) { '' } else { Num ([decimal]$Model.PairedDomain.Step) }
    $costTicks = if ($null -eq $Model.CostDomain) { '' } else { (@($Model.CostDomain.Ticks | ForEach-Object { Num $_ }) -join ',') }
    $benefitTicks = if ($null -eq $Model.BenefitDomain) { '' } else { (@($Model.BenefitDomain.Ticks | ForEach-Object { Num $_ }) -join ',') }
    $pairedTicks = if ($null -eq $Model.PairedDomain) { '' } else { (@($Model.PairedDomain.Ticks | ForEach-Object { Num $_ }) -join ',') }
    Add-Svg "<svg xmlns='http://www.w3.org/2000/svg' width='$(if ($Mobile) { 390 } else { 1280 })' height='$totalHeight' viewBox='0 0 $(if ($Mobile) { 390 } else { 1280 }) $totalHeight' data-adjacent-version='1' data-render-revision='2' data-source-sha256='$($script:digest)' data-layout='$(if ($Mobile) { 'Mobile' } else { 'Desktop' })' data-page-count='$($pages.Count)' data-cost-low='$costLow' data-cost-high='$costHigh' data-cost-step='$costStep' data-cost-ticks='$costTicks' data-benefit-low='$benefitLow' data-benefit-high='$benefitHigh' data-benefit-step='$benefitStep' data-benefit-ticks='$benefitTicks' data-paired-low='$pairedLow' data-paired-high='$pairedHigh' data-paired-step='$pairedStep' data-paired-ticks='$pairedTicks' font-family='$font'>"
    Add-Svg '<title>相邻收益与复测</title>'
    Add-Svg '<desc>按真实调试顺序比较相邻配置采用的主值，并分别显示逐轮且具有明确同组标识的实测差值。</desc>'
    $pageY = 0
    foreach ($page in $pages) {
        Draw-Page $Model $page $pageY $pages.Count $Mobile $Model.Metrics $hero
        $pageY += $page.Height
    }
    $width = if ($Mobile) { 390 } else { 1280 }
    $margin = if ($Mobile) { 18 } else { 48 }
    $sub = '#b4c5d4'
    $grid = '#2b3a47'
    Rect 0 $pageY $width $footerHeight '#10171e'
    Line $margin $pageY ($width - $margin) $pageY $grid
    $footer = @(
        '成本增加向左、收益增加向右；两侧各有独立单位与动态刻度。',
        '负收益点为铜色，正收益点为青色，持平点为中性；铜色背景只覆盖负收益区。',
        '逐轮数据优先；已有逐轮记录时不回填摘要，摘要不进入独立复测点。',
        '点只表示同组 B−A；零线不代表噪声、显著性、稳定性或值得继续的阈值。',
        '横线只连接实测最小与最大差值，不是置信区间。',
        '失败、无效与缺值不补零、不参与均值；没有明确同组标识时不强制配对。'
    )
    $lineY = $pageY + 27
    foreach ($line in $footer) {
        $wrapped = @(Wrap-Text $line $(if ($Mobile) { 40 } else { 112 }))
        foreach ($part in $wrapped) {
            Txt $margin $lineY $part 11 $sub start 400 ($width - 2 * $margin)
            $lineY += 18
        }
    }
    Add-Svg '</svg>'
    return $script:svg.ToString()
}

try{
.(Join-Path $PSScriptRoot 'local-path-safety.ps1')
$pairBound=$PSBoundParameters.ContainsKey('Pair')
$expectedVersionBound=$PSBoundParameters.ContainsKey('ExpectedEvidenceVersion')
$newQueryParameterBound=$false
foreach($name in @('Pair','ExpectedEvidenceVersion')){
if($PSBoundParameters.ContainsKey($name)){$newQueryParameterBound=$true}
}
if(!$SummaryOnly -and($newQueryParameterBound -or $PSBoundParameters.ContainsKey('View'))){Stop-AdjacentQueryRequest}
if($SummaryOnly -and $View -cnotin @('Full','Overview','Detail')){Stop-AdjacentQueryRequest}
if($SummaryOnly -and $View -ceq 'Full' -and $newQueryParameterBound){Stop-AdjacentQueryRequest}
$newView=($SummaryOnly -and $View -cne 'Full')
$pairTokens=[Collections.Generic.List[string]]::new()
if($newView){
if($PSBoundParameters.ContainsKey('OutputPath') -or $PSBoundParameters.ContainsKey('Layout')){Stop-AdjacentQueryRequest}
if($expectedVersionBound -and $ExpectedEvidenceVersion -cnotmatch '\Asha256:[0-9a-f]{64}\z'){Stop-AdjacentQueryRequest}
if($View -ceq 'Overview' -and $pairBound){Stop-AdjacentQueryRequest}
if($View -ceq 'Detail'){
if(!$pairBound){Stop-AdjacentQueryRequest}
foreach($rawToken in @($Pair)){
if($null -eq $rawToken){Stop-AdjacentQueryRequest}
foreach($part in([string]$rawToken -split ',')){
$token=([string]$part).Trim()
if($token.Length -eq 0){Stop-AdjacentQueryRequest}
$pairTokens.Add($token)|Out-Null
}
}
if($pairTokens.Count -eq 0){Stop-AdjacentQueryRequest}
}
}
if($SummaryOnly){
Require(-not [string]::IsNullOrWhiteSpace($Path))
Require(!$PSBoundParameters.ContainsKey('OutputPath'))
Require(!$PSBoundParameters.ContainsKey('Layout'))
Require((Get-Location).Provider.Name -eq 'FileSystem')
Require($Path -notmatch '(?:\A|[\\/])(?:con|prn|aux|nul|com[0-9]|lpt[0-9]) *(?:\.|[\\/]|\z)')
Require($Path -notmatch '\A[\\/]{2}|:(?![\\/])|[\x00-\x1f]' -and
$Path.Substring([math]::Min(2,$Path.Length)) -notmatch ':')
Require($Path -match '\.json\z')
Require($Path -notmatch '[\\/]\.{2}[\\/]' -and $Path -notmatch '\A\.\.[\\/]')
$target=$null
}
else{
Require($Layout -cin @('Desktop','Mobile') -and(Get-Location).Provider.Name -eq 'FileSystem')
foreach($entry in @($Path,$OutputPath)){
Require($entry -notmatch '(?:\A|[\\/])(?:con|prn|aux|nul|com[0-9]|lpt[0-9]) *(?:\.|[\\/]|\z)')
Require($entry -notmatch '\A[\\/]{2}|:(?![\\/])|[\x00-\x1f]' -and
$entry.Substring([math]::Min(2,$entry.Length)) -notmatch ':')
}
Require($Path -match '\.json\z' -and $OutputPath -match '\.svg\z')
Require($Path -notmatch '[\\/]\.{2}[\\/]' -and $OutputPath -notmatch '[\\/]\.{2}[\\/]')
Require($Path -notmatch '\A\.\.[\\/]' -and $OutputPath -notmatch '\A\.\.[\\/]')
$target=Resolve-LocalOutputFilePath -Path $OutputPath
}
$bytes=Read-TableBytes $Path
$sha=[Security.Cryptography.SHA256]::Create()
try{
$script:digest=[BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant()
}
finally{$sha.Dispose()}
$root=Parse-Json $bytes
if($newView){
$evidenceVersion=New-AdjacentQueryEvidenceVersion $bytes $script:digest
if($expectedVersionBound -and [string]$ExpectedEvidenceVersion -cne [string]$evidenceVersion.value){
throw 'D5_QUERY_VERSION_MISMATCH'
}
$model=Parse-Input $root $false -SkipDomains
$indexedPairs=[Collections.Generic.List[object]]::new()
for($pairPosition=0;$pairPosition -lt $model.Pairs.Count;$pairPosition++){
$indexedPairs.Add([pscustomobject]@{Index=$pairPosition+1;Pair=$model.Pairs[$pairPosition]})|Out-Null
}
$indexedArray=@($indexedPairs.ToArray())
$phenomena=@(Get-AdjacentObjectivePhenomena $indexedArray)
if($View -ceq 'Overview'){
$response=New-AdjacentOverviewProjection $model $evidenceVersion $indexedArray $phenomena
}
else{
$configMap=@{}
for($configPosition=0;$configPosition -lt $model.Configs.Count;$configPosition++){
$configMap[[string]$model.Configs[$configPosition].Id]=$configPosition
}
$pairMap=@{}
for($pairPosition=0;$pairPosition -lt $model.Pairs.Count;$pairPosition++){
$rawPair=$model.Pairs[$pairPosition]
$pairMap[[string]$rawPair.From.Id+':'+[string]$rawPair.To.Id]=$pairPosition+1
}
$resolvedSet=[Collections.Generic.HashSet[int]]::new()
$unresolved=[Collections.Generic.List[object]]::new()
foreach($token in $pairTokens.ToArray()){
if($token -cmatch '\A[1-9][0-9]*\z'){
if($token.Length -gt 18){
$unresolved.Add([pscustomobject][ordered]@{selector=$token;kind='pair-index';status='not-found';reason='out-of-range'})|Out-Null
}
else{
$requestedIndex=0
if(![int]::TryParse($token,[Globalization.NumberStyles]::None,$inv,[ref]$requestedIndex) -or $requestedIndex -gt $model.Pairs.Count){
$unresolved.Add([pscustomobject][ordered]@{selector=$token;kind='pair-index';status='not-found';reason='out-of-range'})|Out-Null
}
else{[void]$resolvedSet.Add([int]$requestedIndex)}
}
}
elseif($token -cmatch '\A([A-Z][A-Z0-9]{0,11}):([A-Z][A-Z0-9]{0,11})\z'){
$fromId=$Matches[1]
$toId=$Matches[2]
$unknownIds=[Collections.Generic.List[string]]::new()
if(!$configMap.ContainsKey($fromId)){$unknownIds.Add($fromId)|Out-Null}
if(!$configMap.ContainsKey($toId) -and -not $unknownIds.Contains($toId)){$unknownIds.Add($toId)|Out-Null}
if($unknownIds.Count -gt 0){
$unresolved.Add([pscustomobject][ordered]@{
selector=$token;kind='pair-id';status='not-found';reason='unknown-configuration';unknownIds=@($unknownIds.ToArray())
})|Out-Null
}
elseif($pairMap.ContainsKey($token)){[void]$resolvedSet.Add([int]$pairMap[$token])}
else{
$reverse=$toId+':'+$fromId
if($pairMap.ContainsKey($reverse)){
$unresolved.Add([pscustomobject][ordered]@{
selector=$token;kind='pair-id';status='direction-reversed';reason='selector-reverses-original-pair-order';allowedSelector=$reverse
})|Out-Null
}
else{
$unresolved.Add([pscustomobject][ordered]@{
selector=$token;kind='pair-id';status='not-adjacent';reason='both-configurations-are-known-but-not-adjacent'
})|Out-Null
}
}
}
else{Stop-AdjacentQueryRequest}
}
[int[]]$pairIndexes=@($resolvedSet|Sort-Object|ForEach-Object{[int]$_})
if($unresolved.Count -gt 0){
$response=New-AdjacentSelectorNotFoundProjection $model $evidenceVersion $pairTokens.ToArray() @($unresolved.ToArray()) $pairIndexes
}
else{
$response=New-AdjacentDetailProjection $model $evidenceVersion $pairTokens.ToArray() $indexedArray $phenomena $pairIndexes
}
}
$json=$response|ConvertTo-Json -Compress -Depth 20
$utf8NoBom=[Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding=$utf8NoBom
$OutputEncoding=$utf8NoBom
[Console]::Out.WriteLine($json)
}
elseif($SummaryOnly){
$model=Parse-Input $root $false -SkipDomains
$summary=ConvertTo-AdjacentBenefitSummary $model
$json=$summary|ConvertTo-Json -Compress -Depth 16
$utf8NoBom=[Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding=$utf8NoBom
$OutputEncoding=$utf8NoBom
[Console]::Out.WriteLine($json)
}
else{
$model=Parse-Input $root($Layout -ceq 'Mobile')
$svgo=Draw-Svg $model($Layout -ceq 'Mobile')
$null=[xml]$svgo
[void](Write-LocalOutputFile -Path $target -Content $svgo)
}
}
catch{
if($_.Exception.Message -ceq 'D5_QUERY_REQUEST_INVALID'){
[Console]::Error.WriteLine('Adjacent benefit query rejected. Check view, selectors and evidence version.')
exit 3
}
elseif($_.Exception.Message -ceq 'D5_QUERY_VERSION_MISMATCH'){
[Console]::Error.WriteLine('Adjacent benefit query rejected. Evidence version does not match the current input.')
exit 4
}
elseif($SummaryOnly){
[Console]::Error.WriteLine('Adjacent benefit summary rejected. Check local path and prepared input.')
}
else{
[Console]::Error.WriteLine('Adjacent benefit rejected. Check local paths, prepared input and layout.')
}
exit 2
}
