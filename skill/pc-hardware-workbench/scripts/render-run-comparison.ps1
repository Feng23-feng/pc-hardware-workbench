#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Path, [string]$OutputPath, [string]$Layout = 'Desktop', [switch]$SummaryOnly,
    [string]$View = 'Full', [string[]]$Configuration = @(), [string[]]$Metric = @(),
    [switch]$AllConfigurations, [switch]$AllMetrics,
    [string]$Catalog, [string]$CatalogStart = '1', [string]$CatalogCount = '',
    [string]$ExpectedEvidenceVersion = '',
    [Parameter(DontShow=$true)][byte[]]$PreparedSummaryBytes
)

# comparison-v1 is a de-identified, explicitly prepared table. Never execute cell text.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture
# SummaryOnly bounds its own object projection instead of using SVG canvas geometry.
$summaryMetricDefinitionLimit = 4096
$summaryComparisonCellLimit = 16384
function Require([bool]$Ok) { if (!$Ok) { throw 'Invalid comparison' } }
function Read-TableBytes([string]$File) {
    $filePath = Assert-LocalReadFilePath -Path $File
    $item = Get-Item -LiteralPath $filePath -Force
    Require (([int]$item.Attributes -band 0x441400) -eq 0)
    $stream = [IO.File]::Open($filePath,'Open','Read','Read')
    try {
        Require ($stream.Length -gt 0 -and $stream.Length -le 1048576)
        $buf = [byte[]]::new([int]$stream.Length)
        $pos = 0
        while ($pos -lt $buf.Length) {
            $n = $stream.Read($buf,$pos,$buf.Length-$pos)
            Require ($n -gt 0)
            $pos += $n
        }
        Require ($stream.ReadByte() -eq -1)
        return ,$buf
    } finally { $stream.Dispose() }
}
function Parse-Table([byte[]]$Bytes, [switch]$SummaryOnly) {
    $text = [Text.UTF8Encoding]::new($false,$true).GetString($Bytes)
    if ($text[0] -eq [char]0xfeff) { $text = $text.Substring(1) }
    $lines = ($text -replace '\r?\n\z','') -split '\r?\n'
    Require ($lines.Count -ge 3)
    $head = $lines[0].Split(',')
    Require ($head.Count -gt 5 -and ($head[0..4] -join ',') -ceq 'group,label,upscaling,comparison,run')
    if (!$SummaryOnly) {
        # Bound the output geometry before allocating per-group statistics.
        $maxColumns = if ($Layout -eq 'Mobile') { 1 } else { 2 }
        $panelRows = [math]::Ceiling(($head.Count-5)/$maxColumns)
        Require ($panelRows * 202 -lt 32760)
    }
    $metrics = [Collections.Generic.List[object]]::new()
    $seen = @{}
    for ($j=5; $j -lt $head.Count; $j++) {
        Require ($head[$j] -cmatch '\A([a-zA-Z0-9\u4e00-\u9fff][a-zA-Z0-9\u4e00-\u9fff %()+_-]{0,31})\[([a-zA-Z0-9°%µ][a-zA-Z0-9°%µ/²._-]{0,11})\]\z')
        $label = $Matches[1]
        $unit = $Matches[2]
        Require (!$seen.ContainsKey($label) -and $label.Trim() -ceq $label)
        if ($SummaryOnly) { Require ($metrics.Count + 1 -le $summaryMetricDefinitionLimit) }
        $seen[$label] = $true
        $metrics.Add([pscustomobject]@{Label=$label;Unit=$unit;Low=[decimal]0;High=[decimal]0})
    }
    $groups = @{}
    $groupList = [Collections.Generic.List[object]]::new()
    $runs = @{}
    $base = $null
    for ($i=1; $i -lt $lines.Count; $i++) {
        $cells = $lines[$i].Split(',')
        Require ($cells.Count -eq $head.Count)
        $id,$label,$mode,$state,$run = $cells[0..4]
        Require ($id -cmatch '\A[A-Z][A-Z0-9]{0,5}\z' -and $run -cmatch '\A[1-9][0-9]{0,8}\z')
        Require ($label -cmatch '\A[A-Za-z0-9\u4e00-\u9fff][a-zA-Z0-9\u4e00-\u9fff ()+_-]{0,47}\z' -and $label.Trim() -ceq $label)
        Require ($mode -cin @('quality','balanced','performance','native','other','unknown'))
        Require ($state -cin @('base','matched','different','unknown','incompatible'))
        Require (!$runs.ContainsKey("$id/$run"))
        $runs["$id/$run"] = $true
        if (!$groups.Contains($id)) {
            if ($SummaryOnly) { Require (($groupList.Count + 1) * $metrics.Count -le $summaryComparisonCellLimit) }
            else { Require ($panelRows * (94 + 54*($groupList.Count+1)) -lt 32760) }
            $stats = [Collections.Generic.List[object]]::new()
            foreach ($metric in $metrics) {
                $stats.Add([pscustomobject]@{N=0;Total=[decimal]0;Min=$null;Max=$null;Mean=$null})
            }
            $groups[$id] = [pscustomobject]@{Id=$id;Label=$label;Mode=$mode;State=$state;Rows=0;Stats=$stats}
            $groupList.Add($groups[$id])
            if ($state -eq 'base') { Require ($null -eq $base); $base = $groups[$id] }
        }
        $g = $groups[$id]
        Require ($g.Label -ceq $label -and $g.Mode -ceq $mode -and $g.State -ceq $state)
        $g.Rows++
        for ($j=0; $j -lt $metrics.Count; $j++) {
            $cell = $cells[$j+5]
            if ($cell -eq '') { continue }
            Require ($cell -cmatch '\A-?(?:0|[1-9][0-9]{0,8})(?:\.[0-9]{1,9})?\z')
            $v = [decimal]::Parse($cell,$inv)
            $stat = $g.Stats[$j]
            if (!$stat.N -or $v -lt $stat.Min) { $stat.Min = $v }
            if (!$stat.N -or $v -gt $stat.Max) { $stat.Max = $v }
            $stat.N++
            $stat.Total += $v
            if ($v -lt $metrics[$j].Low) { $metrics[$j].Low=$v }
            if ($v -gt $metrics[$j].High) { $metrics[$j].High=$v }
        }
    }
    Require ($null -ne $base -and $groupList.Count -ge 2)
    foreach ($g in $groupList.ToArray()) {
        if ($g.State -eq 'matched') {
            Require ($base.Mode -eq $g.Mode -and $g.Mode -notin @('other','unknown'))
        }
        foreach ($stat in $g.Stats) {
            if ($stat.N) { $stat.Mean = $stat.Total / $stat.N }
        }
    }
    return [pscustomobject]@{Groups=@($groupList.ToArray());Base=$base;Metrics=$metrics}
}

function Num([decimal]$Value) { $Value.ToString('0.############################',$inv) }
function Px([double]$Value) { $Value.ToString('0.###',$inv) }
function Display([decimal]$Value) {
    if ($Value -eq 0) { return '0' }
    if ([math]::Abs($Value) -lt 0.001 -or [math]::Abs($Value) -ge 100000) {
        return $Value.ToString('0.##E+0',$inv)
    }
    $Value.ToString('0.###',$inv)
}
function Get-Delta-Result($Group,$Stat,$Ref) {
    $result = [pscustomobject]@{
        Outcome = 'missing'
        AbsoluteDelta = $null
        RelativeChange = $null
        AbsoluteReasonCode = $null
        RelativeReasonCode = $null
    }
    if (!$Stat.N) {
        $result.AbsoluteReasonCode = 'candidate-unavailable'
        $result.RelativeReasonCode = 'candidate-unavailable'
        return $result
    }
    switch ($Group.State) {
        'base' { $result.Outcome = 'base'; $result.AbsoluteReasonCode = 'base-configuration'; $result.RelativeReasonCode = 'base-configuration'; return $result }
        'different' { $result.Outcome = 'different'; $result.AbsoluteReasonCode = 'declared-different'; $result.RelativeReasonCode = 'declared-different'; return $result }
        'unknown' { $result.Outcome = 'unknown'; $result.AbsoluteReasonCode = 'declared-unknown'; $result.RelativeReasonCode = 'declared-unknown'; return $result }
        'incompatible' { $result.Outcome = 'incompatible'; $result.AbsoluteReasonCode = 'declared-incompatible'; $result.RelativeReasonCode = 'declared-incompatible'; return $result }
    }
    if (!$Ref.N) {
        $result.Outcome = 'no-base'
        $result.AbsoluteReasonCode = 'base-unavailable'
        $result.RelativeReasonCode = 'base-unavailable'
        return $result
    }
    $result.Outcome = 'computed'
    $result.AbsoluteDelta = [decimal]$Stat.Mean - [decimal]$Ref.Mean
    if ($Ref.Mean -le 0) { $result.RelativeReasonCode = 'base-mean-nonpositive'; return $result }
    if ($Stat.Min -lt 0 -or $Ref.Min -lt 0) { $result.RelativeReasonCode = 'negative-observation'; return $result }
    $result.RelativeChange = ($Stat.Mean / $Ref.Mean - 1) * 100
    return $result
}
function Delta($Group,$Stat,$Ref) {
    $result = Get-Delta-Result $Group $Stat $Ref
    switch ($result.Outcome) {
        'missing' { return '缺失' }
        'base' { return '基准' }
        'different' { return '单列' }
        'unknown' { return '待确认' }
        'incompatible' { return '不可比' }
        'no-base' { return '无基准' }
    }
    if ($null -eq $result.RelativeChange) { return '—' }
    $change = [decimal]$result.RelativeChange
    if ($change -eq 0) { return '0.0%' }
    if ([math]::Abs($change) -lt 0.05) { return '<0.1%' }
    if ($change -gt 9999) { return '>9999%' }
    ($change.ToString('+0.0;-0.0',$inv) + '%')
}
function ConvertTo-ComparisonSummaryDecimal($Value) {
    if ($null -eq $Value) { return $null }
    $number = [decimal]$Value
    if ($number -eq 0) { return '0' }
    return (Num $number)
}
function ConvertTo-ComparisonSummary($Table) {
    $metricItems = [Collections.Generic.List[object]]::new()
    for ($j = 0; $j -lt $Table.Metrics.Count; $j++) {
        $unit = [string]$Table.Metrics[$j].Unit
        $metricItems.Add([pscustomobject][ordered]@{
            index = $j + 1
            label = [string]$Table.Metrics[$j].Label
            unit = $unit
            absoluteDeltaUnit = if ($unit -ceq '%') { 'percentage-points' } else { $unit }
            absoluteDifferenceSemantics = if ($unit -ceq '%') { 'percentage-points' } else { 'same-unit-difference' }
        })
    }
    $states = [ordered]@{ base = 0; matched = 0; different = 0; unknown = 0; incompatible = 0 }
    $absoluteReasons = [ordered]@{
        'candidate-unavailable' = 0
        'declared-different' = 0
        'declared-unknown' = 0
        'declared-incompatible' = 0
        'base-unavailable' = 0
    }
    $relativeReasons = [ordered]@{
        'candidate-unavailable' = 0
        'declared-different' = 0
        'declared-unknown' = 0
        'declared-incompatible' = 0
        'base-unavailable' = 0
        'base-mean-nonpositive' = 0
        'negative-observation' = 0
    }
    $runRecordCount = 0
    $missingObservationCellCount = 0
    $absoluteChangeAvailableCellCount = 0
    $absoluteChangeUnavailableCellCount = 0
    $relativeChangeAvailableCellCount = 0
    $relativeChangeUnavailableCellCount = 0
    $unavailableMetricCellCount = 0
    $nonBaseComparisonCellCount = 0
    $configurationItems = [Collections.Generic.List[object]]::new()
    for ($groupIndex = 0; $groupIndex -lt $Table.Groups.Count; $groupIndex++) {
        $group = $Table.Groups[$groupIndex]
        $comparisonState = ([string]$group.State).ToLowerInvariant()
        $upscalingMode = ([string]$group.Mode).ToLowerInvariant()
        $states[$comparisonState] = [int]$states[$comparisonState] + 1
        $runRecordCount += [int]$group.Rows
        $isBase = ($group.Id -ceq $Table.Base.Id)
        if (!$isBase) { $nonBaseComparisonCellCount += $Table.Metrics.Count }
        $metricStats = [Collections.Generic.List[object]]::new()
        for ($j = 0; $j -lt $Table.Metrics.Count; $j++) {
            $metric = $Table.Metrics[$j]
            $stat = $group.Stats[$j]
            $available = ($stat.N -gt 0)
            $missing = [int]$group.Rows - [int]$stat.N
            $missingObservationCellCount += $missing
            if (!$available) { $unavailableMetricCellCount++ }
            $change = $null
            if (!$isBase) {
                $delta = Get-Delta-Result $group $stat $Table.Base.Stats[$j]
                $absoluteAvailable = ($null -ne $delta.AbsoluteDelta)
                $relativeAvailable = ($null -ne $delta.RelativeChange)
                if ($absoluteAvailable) { $absoluteChangeAvailableCellCount++ }
                else {
                    $absoluteChangeUnavailableCellCount++
                    $absoluteReasons[$delta.AbsoluteReasonCode] = [int]$absoluteReasons[$delta.AbsoluteReasonCode] + 1
                }
                if ($relativeAvailable) { $relativeChangeAvailableCellCount++ }
                else {
                    $relativeChangeUnavailableCellCount++
                    $relativeReasons[$delta.RelativeReasonCode] = [int]$relativeReasons[$delta.RelativeReasonCode] + 1
                }
                $change = [pscustomobject][ordered]@{
                    referenceGroupId = [string]$Table.Base.Id
                    absoluteAvailable = $absoluteAvailable
                    absoluteDelta = (ConvertTo-ComparisonSummaryDecimal $delta.AbsoluteDelta)
                    absoluteUnavailableReasonCode = $delta.AbsoluteReasonCode
                    relativeAvailable = $relativeAvailable
                    relativeChangePercent = (ConvertTo-ComparisonSummaryDecimal $delta.RelativeChange)
                    relativeUnavailableReasonCode = $delta.RelativeReasonCode
                }
            }
            $metricStats.Add([pscustomobject][ordered]@{
                metricIndex = $j + 1
                validCount = [int]$stat.N
                totalCount = [int]$group.Rows
                missingCount = $missing
                min = (ConvertTo-ComparisonSummaryDecimal $stat.Min)
                mean = (ConvertTo-ComparisonSummaryDecimal $stat.Mean)
                max = (ConvertTo-ComparisonSummaryDecimal $stat.Max)
                availability = if ($available) { 'available' } else { 'unavailable' }
                unavailableReason = if ($available) { $null } else { 'no-valid-observations' }
                change = $change
            })
        }
        $configurationItems.Add([pscustomobject][ordered]@{
            id = [string]$group.Id
            label = [string]$group.Label
            order = $groupIndex + 1
            upscaling = $upscalingMode
            comparison = $comparisonState
            isBase = $isBase
            upscalingModeConsistencyStatus = if ($isBase) { 'reference' } elseif ($comparisonState -ceq 'matched') { 'matches-base-upscaling-mode' } else { 'not-evaluated' }
            runCount = [int]$group.Rows
            metrics = @($metricStats.ToArray())
        })
    }
    $configurationMetricCellCount = $Table.Groups.Count * $Table.Metrics.Count
    return [pscustomobject][ordered]@{
        summaryVersion = '1.0'
        kind = 'run-comparison-summary'
        inputSchemaVersion = 'comparison-v1'
        deltaConvention = [pscustomobject][ordered]@{
            referenceSide = 'base'
            absoluteDelta = 'candidateMean - baseMean'
            relativeChangePercent = '(candidateMean / baseMean - 1) * 100'
            relativeChangeUnit = '%'
            percentMetricAbsoluteDeltaUnit = 'percentage-points'
        }
        metrics = @($metricItems.ToArray())
        analysis = [pscustomobject][ordered]@{
            configurationCount = [int]$Table.Groups.Count
            metricCount = [int]$Table.Metrics.Count
            runRecordCount = [int]$runRecordCount
            baseGroupId = [string]$Table.Base.Id
            declaredStateCounts = [pscustomobject]$states
            comparisonCellUnit = 'configuration-x-metric'
            configurationMetricCellCount = [int]$configurationMetricCellCount
            nonBaseComparisonCellCount = [int]$nonBaseComparisonCellCount
            absoluteChangeAvailableCellCount = [int]$absoluteChangeAvailableCellCount
            absoluteChangeUnavailableCellCount = [int]$absoluteChangeUnavailableCellCount
            relativeChangeAvailableCellCount = [int]$relativeChangeAvailableCellCount
            relativeChangeUnavailableCellCount = [int]$relativeChangeUnavailableCellCount
            unavailableMetricCellCount = [int]$unavailableMetricCellCount
            missingObservationCellCount = [int]$missingObservationCellCount
            absoluteUnavailableReasonCounts = [pscustomobject]$absoluteReasons
            relativeUnavailableReasonCounts = [pscustomobject]$relativeReasons
            metricDefinitionLimit = [int]$summaryMetricDefinitionLimit
            configurationMetricCellLimit = [int]$summaryComparisonCellLimit
        }
        configurations = @($configurationItems.ToArray())
        limitations = @(
            'results-rely-on-input-declarations-and-observations'
            'script-cannot-independently-verify-all-test-conditions'
            'valid-run-counts-may-differ-by-metric'
            'unbalanced-missingness-may-cause-selection-bias'
            'observed-differences-do-not-exclude-measurement-error-or-normal-variation'
            'min-max-describe-existing-records-only'
            'mean-difference-is-not-paired-run-difference'
            'arithmetic-percent-change-does-not-automatically-mean-improvement'
            'metric-direction-not-inferred'
            'no-statistical-significance-certification'
            'does-not-prove-long-term-stability-or-recommend-adoption'
            'decimal-results-are-limited-by-existing-decimal-precision'
        )
    }
}

function Add-Svg([string]$Part) {
    Require ($svg.Length + $Part.Length -le 8388608)
    [void]$svg.AppendLine($Part)
}
function Rect($X,$Y,$W,$H,$Color) {
    Add-Svg "<rect x='$(Px $X)' y='$(Px $Y)' width='$(Px $W)' height='$(Px $H)' fill='$Color'/>"
}
function Label($X,$Y,[string]$Value,$Size,$Color,$Space,[string]$Anchor='start',[int]$Weight=400) {
    $fit = ''
    if ($Value.Length * $Size -gt $Space) {
        $estimate = 0
        foreach ($ch in $Value.ToCharArray()) {
            if ([int]$ch -gt 255) { $estimate += $Size } else { $estimate += $Size * 0.67 }
        }
        if ($estimate -gt $Space) { $fit = " textLength='$Space' lengthAdjust='spacingAndGlyphs'" }
    }
    $safe = [Security.SecurityElement]::Escape($Value)
    Add-Svg "<text x='$(Px $X)' y='$(Px $Y)' font-size='$Size' fill='$Color' font-weight='$Weight' text-anchor='$Anchor'$fit>$safe</text>"
}
# Conservative 13 px advance estimate for the permitted label alphabet.
function Label-Width([string]$Value) {
    $width = 0
    foreach ($ch in $Value.ToCharArray()) {
        if ([int]$ch -gt 127 -or $ch -cmatch '[WMmw]') { $width += 13 }
        elseif ($ch -cmatch '[ ilI1]') { $width += 5 }
        else { $width += 10 }
    }
    return $width
}
function Split-MobileLabel([string]$Value) {
    $total = Label-Width $Value
    if ($total -le 320) { return $Value }
    # At most 48 characters. Two halves of 24 always fit at the worst advance.
    $best = 24
    $score = [int]::MaxValue
    $a = 0
    for ($k=1; $k -lt $Value.Length; $k++) {
        $a += Label-Width ($Value.Substring($k-1,1))
        $b = $total-$a
        if ($a -gt 320 -or $b -gt 320) { continue }
        $cost = [math]::Abs($a-$b)
        if ($Value.Substring($k-1,2) -cmatch '^[A-Za-z0-9]{2}$') { $cost += 1000 }
        if ($cost -lt $score) { $score = $cost; $best = $k }
    }
    $Value.Substring(0,$best).TrimEnd()
    $Value.Substring($best).TrimStart()
}
function Needs-Detail($Stat,$Metric,$PlotWidth) {
    if (!$Stat.N) { return $false }
    if ($Stat.Min -le -100000 -or $Stat.Max -ge 100000) { return $true }
    if ($Stat.Min -eq $Stat.Max) { return $false }
    if ((Display $Stat.Min) -ceq (Display $Stat.Max)) { return $true }
    return (($Stat.Max-$Stat.Min)*$PlotWidth -lt ($Metric.High-$Metric.Low)*[decimal]0.001)
}
function Bar-Segment($From,$To,$Metric,$Start,$End,$Top,$Height,$Color) {
    # Subtract in source units before scaling. Do not subtract rounded coordinates
    # or impose a minimum width. An exact text alternative covers subpixel ranges.
    $span = $Metric.High-$Metric.Low
    $length = $End-$Start
    $w = ([decimal]$To-$From)*$length/$span
    $at = [decimal]$Start + ([decimal]$From-$Metric.Low)*$length/$span
    Require ($w -gt 0)
    Add-Svg "<rect x='$(Num $at)' y='$(Px $Top)' width='$(Num $w)' height='$(Px $Height)' fill='$Color'/>"
}
function Draw-Bar($Stat,$Metric,$Start,$End,$Y,$Height,$Main,$Shade) {
    $span = $Metric.High - $Metric.Low
    if ($span -eq 0) { $span = [decimal]1 }
    $center = [decimal]$Start + ($Stat.Mean-$Metric.Low)*($End-$Start)/$span
    $top = $Y - $Height/2
    if ($Stat.Min -gt 0) { Bar-Segment 0 $Stat.Min $Metric $Start $End $top $Height $Main }
    if ($Stat.Max -lt 0) { Bar-Segment $Stat.Max 0 $Metric $Start $End $top $Height $Main }
    if ($Stat.Max -gt $Stat.Min) { Bar-Segment $Stat.Min $Stat.Max $Metric $Start $End $top $Height $Shade }
    foreach ($direction in -1,1) {
        $a = $Y + $direction*($Height/2+0.5)
        $b = $Y + $direction*($Height/2+5)
        Add-Svg "<line data-mean-tick='1' x1='$(Px $center)' x2='$(Px $center)' y1='$(Px $a)' y2='$(Px $b)' stroke='#f0f5fa' stroke-width='1.6'/>"
    }
}

function Draw-Comparison($Table,$Digest) {
    $mobile = $Layout -eq 'Mobile'
    $width,$margin,$cols,$panel,$barH = 1280,48,2,572,14
    if ($mobile) { $width,$margin,$cols,$panel,$barH = 390,18,1,354,12 }
    $groups = $Table.Groups
    $base = $Table.Base
    $count = $groups.Count
    $rows = [math]::Ceiling($Table.Metrics.Count / $cols)
    $modes = @{native='原生';quality='质量';balanced='平衡';performance='性能';other='其他';unknown='未知'}
    $states = @{base='基准';matched='同条件';different='条件有差异';unknown='证据不足';incompatible='不可直接比较'}
    $palette = @('#5bd4c3','#bd9ff6','#f5b272','#7ebce5')
    $shades = @('#439b92','#8977b5','#b48158','#5b8ba9')
    $white = '#f0f5fa'
    $sub = '#abbcca'
    $copper = '#ffb875'
    $grid = '#2a3946'
    $infoY = if ($mobile) { 121 } else { 143 }
    $rowH = 25
    if ($mobile) {
        foreach ($entry in $groups) {
            if ($entry.Label.Length + $entry.Id.Length -gt 7) { $rowH = 78; break }
        }
    }
    $infoH = 42 + $rowH*$count
    $startY = $infoY + $infoH + 64
    $panelH = 94 + 54*$count
    # Paired desktop panels advance together. Only affected rows expand.
    $plotWidth = if ($mobile) { 164 } else { 279 }
    $tops = @{}
    $extra = @{}
    $detail = @{}
    $footer = $startY
    for ($row=0; $row -lt $rows; $row++) {
        $tallest = 0
        for ($j=$row*$cols; $j -lt ($row+1)*$cols -and $j -lt $Table.Metrics.Count; $j++) {
            $tops[$j] = $footer
            $extra[$j] = 0
            for ($i=0; $i -lt $count; $i++) {
                if (Needs-Detail $groups[$i].Stats[$j] $Table.Metrics[$j] $plotWidth) {
                    $detail["$j/$i"] = $true
                    $extra[$j] += 60
                }
            }
            if ($extra[$j] -gt $tallest) { $tallest = $extra[$j] }
        }
        $footer += $panelH+$tallest
    }
    $height = [int]($footer + 120)
    Require ($height -le 32760)
    $svg = [Text.StringBuilder]::new()
    Add-Svg "<svg xmlns='http://www.w3.org/2000/svg' width='$width' height='$height' viewBox='0 0 $width $height' data-comparison-version='1' data-source-sha256='$Digest' data-base='$($base.Id)' font-family='Microsoft YaHei, Noto Sans CJK SC, sans-serif'>"
    Add-Svg '<title>配置对比</title>'
    Rect 0 0 $width $height '#10171e'
    $edge = $width-$margin
    Label $margin 30 'PCHW   /   COMPARE' 13 $copper 155 start 700
    Label $edge 30 "$count 组  ·  基准 $($base.Id)" 13 $sub 165 end
    Label $margin 74 '配置对比' 29 $white 315 start 700
    Label $margin 103 '仅同条件组显示相对变化，其他组单列。' 14 $sub 351
    Rect $margin $infoY ($edge-$margin) $infoH '#282421'
    Rect $margin $infoY 3 $infoH $copper
    Label ($margin+12) ($infoY+24) '配置与条件' 14 $copper 206 start 700
    Label ($edge-14) ($infoY+24) '超分模式  /  可比性' 13 $copper 144 end
    $colorIndex = 0
    $styles = @{}
    for ($i=0; $i -lt $count; $i++) {
        $g = $groups[$i]
        $main = '#809dc7'
        $shade = '#58718f'
        if ($g.State -ne 'base') {
            $main = $palette[$colorIndex % $palette.Count]
            $shade = $shades[$colorIndex % $shades.Count]
            $colorIndex++
        }
        $styles[$g.Id] = @($main,$shade)
        $yy = $infoY + 50 + $rowH*$i
        $description = "$($g.Id)   $($g.Label)   ·   $($g.Rows) 轮"
        Add-Svg "<g data-group='$($g.Id)' data-status='$($g.State)' data-mode='$($g.Mode)' data-runs='$($g.Rows)'><title>$description</title>"
        if ($rowH -gt 25) {
            Label ($margin+12) $yy "$($g.Id)   ·   $($g.Rows) 轮" 13 $white 173
            $lineY = $yy+20
            foreach ($part in (Split-MobileLabel $g.Label)) {
                Label ($margin+12) $lineY $part 13 $white 328
                $lineY += 20
            }
        } else {
            Label ($margin+12) $yy $description 13 $white ($edge-$margin-173)
        }
        Label ($edge-14) $yy "$($modes[$g.Mode])  /  $($states[$g.State])" 13 $sub 148 end
        Add-Svg '</g>'
    }
    $legend = $startY - 32
    Rect $margin ($legend-6) 31 12 $palette[0]
    Rect ($margin+31) ($legend-6) 34 12 $shades[0]
    Rect ($margin+47) ($legend-11) 1.6 4 $white
    Rect ($margin+47) ($legend+7) 1.6 4 $white
    Label ($margin+77) ($legend+5) '上下短刻度标均值，深色段标最小至最大值' 13 $sub 276
    for ($j=0; $j -lt $Table.Metrics.Count; $j++) {
        $metric = $Table.Metrics[$j]
        $x = $margin + ($j % $cols)*612
        $y = $tops[$j]
        $shift = 0
        $r = $x+$panel
        $start,$end,$avgX = ($x+128),($r-165),($r-90)
        if ($mobile) { $start,$end,$avgX = ($x+73),($r-117),($r-64) }
        $low = $metric.Low
        $high = $metric.High
        $flat = $low -eq $high
        if ($flat) { $high = [decimal]1 }
        $metric.High = $high
        $zero = $start - [double]$low * ($end-$start) / [double]($high-$low)
        Add-Svg "<g data-metric='$($metric.Label)' data-unit='$($metric.Unit)' data-low='$(Num $low)' data-high='$(Num $high)' data-zero='$(Px $zero)'>"
        Rect $x $y $panel 1 $grid
        Label $x ($y+30) "$($metric.Label)  ($($metric.Unit))" 17 $white $panel start 700
        Label $avgX ($y+59) '均值' 12 $sub 55 end
        Label $r ($y+59) "相对 $($base.Id)" 12 $sub 60 end
        for ($k=0; $k -le 3; $k++) {
            $at = $start + ($end-$start)*$k/3
            Rect $at ($y+69) 1 ($count*54+$extra[$j]) $grid
            if (!$flat -or !$k) {
                $tick = $low+($high-$low)*$k/3
                Label $at ($y+59) (Display $tick) 11 $sub 47 middle
            }
        }
        Rect $zero ($y+69) 1 ($count*54+$extra[$j]) '#687c90'
        for ($i=0; $i -lt $count; $i++) {
            $g = $groups[$i]
            $s = $g.Stats[$j]
            $main,$shade = $styles[$g.Id]
            $yy = $y+92+54*$i+$shift
            $n = "$($s.N)/$($g.Rows)"
            $attr = ''
            $avg = '—'
            $range = '无有效值'
            if ($s.N) {
                $attr = " data-min='$(Num $s.Min)' data-max='$(Num $s.Max)' data-mean='$(Num $s.Mean)'"
                $avg = Display $s.Mean
                $range = if ($s.N -eq 1) { '单次' } elseif ($s.Min -eq $s.Max) { '相同' } else { "$(Display $s.Min)–$(Display $s.Max)" }
            }
            if ($detail.ContainsKey("$j/$i") -and $s.Min -ne $s.Max) {
                $range = "$(Num $s.Min)–$(Num $s.Max)"
            }
            Add-Svg "<g data-id='$($g.Id)' data-valid='$($s.N)'$attr><title>$($g.Id) $($g.Label) $n $range</title>"
            if ($g.State -notin @('matched','base')) { Rect $x ($yy-26) $panel 1 '#534535' }
            Label $x ($yy-2) "$($g.Id)  $n" 12 $main ($start-$x-6) start 700
            if ($detail.ContainsKey("$j/$i")) {
                Add-Svg "<g data-detail='precision'>"
                Rect $x ($yy+18) $panel 58 '#10171e'
                Label $x ($yy+33) "最小  $(Num $s.Min)" 13 $sub $panel
                Label $x ($yy+51) "均值  $(Num $s.Mean)" 13 $white $panel
                Label $x ($yy+69) "最大  $(Num $s.Max)" 13 $sub $panel
                Add-Svg '</g>'
                if ($s.Min -ne $s.Max) { $range = '范围见下' }
                $avg = '见下'
                $shift += 60
            }
            Label $x ($yy+15) $range 11 $sub ($start-$x-6)
            if ($s.N) { Draw-Bar $s $metric $start $end $yy $barH $main $shade }
            $color = if ($g.State -eq 'base') { '#becfe1' } else { $white }
            $weight = if ($g.State -eq 'base') { 400 } else { 700 }
            Label $avgX ($yy+5) $avg 14 $color ($avgX-$end-5) end $weight
            $change = Delta $g $s $base.Stats[$j]
            Label $r ($yy+5) $change 13 $color ($r-$avgX-5) end
            Add-Svg '</g>'
        }
        Add-Svg '</g>'
    }
    Rect $margin $footer ($edge-$margin) 1 $grid
    Label $margin ($footer+28) '组号旁为有效轮次 / 总轮次。各指标独立刻度。' 13 $sub 353
    Label $margin ($footer+55) '基准均值为零或涉及负数时，省略变化率。' 13 $sub 353
    Label $margin ($footer+82) '范围仅描述本次波动，无法证明长期稳定。' 13 $sub 353
    Add-Svg '</svg>'
    return $svg.ToString()
}

function Stop-ComparisonQueryRequest {
    throw 'D3_QUERY_REQUEST_INVALID'
}

function New-ComparisonDeltaConvention {
    return [pscustomobject][ordered]@{
        referenceSide = 'base'
        absoluteDelta = 'candidateMean - baseMean'
        relativeChangePercent = '(candidateMean / baseMean - 1) * 100'
        relativeChangeUnit = '%'
        percentMetricAbsoluteDeltaUnit = 'percentage-points'
    }
}

function New-ComparisonLimitations {
    return @(
        'results-rely-on-input-declarations-and-observations'
        'script-cannot-independently-verify-all-test-conditions'
        'valid-run-counts-may-differ-by-metric'
        'unbalanced-missingness-may-cause-selection-bias'
        'observed-differences-do-not-exclude-measurement-error-or-normal-variation'
        'min-max-describe-existing-records-only'
        'mean-difference-is-not-paired-run-difference'
        'arithmetic-percent-change-does-not-automatically-mean-improvement'
        'metric-direction-not-inferred'
        'no-statistical-significance-certification'
        'does-not-prove-long-term-stability-or-recommend-adoption'
        'decimal-results-are-limited-by-existing-decimal-precision'
    )
}

function New-ComparisonOmittedItem([string]$Kind,[int]$Count) {
    return [pscustomobject][ordered]@{
        kind = $Kind
        count = $Count
        status = if ($Count -gt 0) { 'available-not-returned' } else { 'none' }
    }
}

function New-ComparisonEvidenceVersion([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
    return [pscustomobject][ordered]@{
        algorithm = 'sha256'
        canonical = 'raw-input-bytes'
        value = 'sha256:' + $digest
        inputBytes = [int64]$Bytes.Length
    }
}

function Get-ComparisonAnalysisProjection($Table) {
    $states = [ordered]@{ base = 0; matched = 0; different = 0; unknown = 0; incompatible = 0 }
    $absoluteReasons = [ordered]@{
        'candidate-unavailable' = 0
        'declared-different' = 0
        'declared-unknown' = 0
        'declared-incompatible' = 0
        'base-unavailable' = 0
    }
    $relativeReasons = [ordered]@{
        'candidate-unavailable' = 0
        'declared-different' = 0
        'declared-unknown' = 0
        'declared-incompatible' = 0
        'base-unavailable' = 0
        'base-mean-nonpositive' = 0
        'negative-observation' = 0
    }
    $runRecordCount = 0
    $missingObservationCellCount = 0
    $absoluteChangeAvailableCellCount = 0
    $absoluteChangeUnavailableCellCount = 0
    $relativeChangeAvailableCellCount = 0
    $relativeChangeUnavailableCellCount = 0
    $unavailableMetricCellCount = 0
    $nonBaseComparisonCellCount = 0
    foreach ($group in @($Table.Groups)) {
        $comparisonState = ([string]$group.State).ToLowerInvariant()
        $states[$comparisonState] = [int]$states[$comparisonState] + 1
        $runRecordCount += [int]$group.Rows
        $isBase = ($group.Id -ceq $Table.Base.Id)
        if (!$isBase) { $nonBaseComparisonCellCount += $Table.Metrics.Count }
        for ($j = 0; $j -lt $Table.Metrics.Count; $j++) {
            $stat = $group.Stats[$j]
            $available = ($stat.N -gt 0)
            $missingObservationCellCount += ([int]$group.Rows - [int]$stat.N)
            if (!$available) { $unavailableMetricCellCount++ }
            if (!$isBase) {
                $delta = Get-Delta-Result $group $stat $Table.Base.Stats[$j]
                if ($null -ne $delta.AbsoluteDelta) { $absoluteChangeAvailableCellCount++ }
                else {
                    $absoluteChangeUnavailableCellCount++
                    $absoluteReasons[$delta.AbsoluteReasonCode] = [int]$absoluteReasons[$delta.AbsoluteReasonCode] + 1
                }
                if ($null -ne $delta.RelativeChange) { $relativeChangeAvailableCellCount++ }
                else {
                    $relativeChangeUnavailableCellCount++
                    $relativeReasons[$delta.RelativeReasonCode] = [int]$relativeReasons[$delta.RelativeReasonCode] + 1
                }
            }
        }
    }
    return [pscustomobject][ordered]@{
        configurationCount = [int]$Table.Groups.Count
        metricCount = [int]$Table.Metrics.Count
        runRecordCount = [int]$runRecordCount
        baseGroupId = [string]$Table.Base.Id
        declaredStateCounts = [pscustomobject]$states
        comparisonCellUnit = 'configuration-x-metric'
        configurationMetricCellCount = [int]($Table.Groups.Count * $Table.Metrics.Count)
        nonBaseComparisonCellCount = [int]$nonBaseComparisonCellCount
        absoluteChangeAvailableCellCount = [int]$absoluteChangeAvailableCellCount
        absoluteChangeUnavailableCellCount = [int]$absoluteChangeUnavailableCellCount
        relativeChangeAvailableCellCount = [int]$relativeChangeAvailableCellCount
        relativeChangeUnavailableCellCount = [int]$relativeChangeUnavailableCellCount
        unavailableMetricCellCount = [int]$unavailableMetricCellCount
        missingObservationCellCount = [int]$missingObservationCellCount
        absoluteUnavailableReasonCounts = [pscustomobject]$absoluteReasons
        relativeUnavailableReasonCounts = [pscustomobject]$relativeReasons
        metricDefinitionLimit = [int]$summaryMetricDefinitionLimit
        configurationMetricCellLimit = [int]$summaryComparisonCellLimit
    }
}

function Get-ComparisonMetricProjection($Table,[int[]]$MetricIndexes) {
    $items = [Collections.Generic.List[object]]::new()
    foreach ($j in $MetricIndexes) {
        $unit = [string]$Table.Metrics[$j].Unit
        $items.Add([pscustomobject][ordered]@{
            index = $j + 1
            label = [string]$Table.Metrics[$j].Label
            unit = $unit
            absoluteDeltaUnit = if ($unit -ceq '%') { 'percentage-points' } else { $unit }
            absoluteDifferenceSemantics = if ($unit -ceq '%') { 'percentage-points' } else { 'same-unit-difference' }
        }) | Out-Null
    }
    return @($items.ToArray())
}

function Get-ComparisonConfigurationProjection($Table,[int]$GroupIndex,[int[]]$MetricIndexes) {
    $group = $Table.Groups[$GroupIndex]
    $comparisonState = ([string]$group.State).ToLowerInvariant()
    $upscalingMode = ([string]$group.Mode).ToLowerInvariant()
    $isBase = ($group.Id -ceq $Table.Base.Id)
    $metricStats = [Collections.Generic.List[object]]::new()
    foreach ($j in $MetricIndexes) {
        $stat = $group.Stats[$j]
        $available = ($stat.N -gt 0)
        $missing = [int]$group.Rows - [int]$stat.N
        $change = $null
        if (!$isBase) {
            $delta = Get-Delta-Result $group $stat $Table.Base.Stats[$j]
            $absoluteAvailable = ($null -ne $delta.AbsoluteDelta)
            $relativeAvailable = ($null -ne $delta.RelativeChange)
            $change = [pscustomobject][ordered]@{
                referenceGroupId = [string]$Table.Base.Id
                absoluteAvailable = $absoluteAvailable
                absoluteDelta = (ConvertTo-ComparisonSummaryDecimal $delta.AbsoluteDelta)
                absoluteUnavailableReasonCode = $delta.AbsoluteReasonCode
                relativeAvailable = $relativeAvailable
                relativeChangePercent = (ConvertTo-ComparisonSummaryDecimal $delta.RelativeChange)
                relativeUnavailableReasonCode = $delta.RelativeReasonCode
            }
        }
        $metricStats.Add([pscustomobject][ordered]@{
            metricIndex = $j + 1
            validCount = [int]$stat.N
            totalCount = [int]$group.Rows
            missingCount = $missing
            min = (ConvertTo-ComparisonSummaryDecimal $stat.Min)
            mean = (ConvertTo-ComparisonSummaryDecimal $stat.Mean)
            max = (ConvertTo-ComparisonSummaryDecimal $stat.Max)
            availability = if ($available) { 'available' } else { 'unavailable' }
            unavailableReason = if ($available) { $null } else { 'no-valid-observations' }
            change = $change
        }) | Out-Null
    }
    return [pscustomobject][ordered]@{
        id = [string]$group.Id
        label = [string]$group.Label
        order = $GroupIndex + 1
        upscaling = $upscalingMode
        comparison = $comparisonState
        isBase = $isBase
        upscalingModeConsistencyStatus = if ($isBase) { 'reference' } elseif ($comparisonState -ceq 'matched') { 'matches-base-upscaling-mode' } else { 'not-evaluated' }
        runCount = [int]$group.Rows
        metrics = @($metricStats.ToArray())
    }
}

function Get-ComparisonQueryHints($Table) {
    return [pscustomobject][ordered]@{
        configurationCatalog = [pscustomobject][ordered]@{
            view = 'Detail'; catalog = 'Configuration'; rangeParameters = @('CatalogStart','CatalogCount')
        }
        metricCatalog = [pscustomobject][ordered]@{
            view = 'Detail'; catalog = 'Metric'; rangeParameters = @('CatalogStart','CatalogCount')
        }
        statistics = [pscustomobject][ordered]@{
            view = 'Detail'
            selectors = @('Configuration','Metric','AllConfigurations','AllMetrics')
            configurationIndexRange = @(1, [int]$Table.Groups.Count)
            metricIndexRange = @(1, [int]$Table.Metrics.Count)
        }
    }
}

function New-ComparisonOverviewProjection($Table,$EvidenceVersion) {
    $analysis = Get-ComparisonAnalysisProjection $Table
    $n = [int]$Table.Groups.Count
    $m = [int]$Table.Metrics.Count
    return [pscustomobject][ordered]@{
        queryVersion = '1.0'
        kind = 'run-comparison-query'
        view = 'overview'
        evidenceVersion = $EvidenceVersion
        global = [pscustomobject][ordered]@{
            deltaConvention = (New-ComparisonDeltaConvention)
            analysis = $analysis
        }
        coverage = [pscustomobject][ordered]@{
            status = 'overview-complete'
            returned = [pscustomobject][ordered]@{
                globalAnalysis = $true
                configurations = 0
                metricDefinitions = 0
                statistics = 0
            }
            notReturned = @(
                (New-ComparisonOmittedItem 'configuration-statistics' $n)
                (New-ComparisonOmittedItem 'metric-definitions' $m)
                (New-ComparisonOmittedItem 'configuration-metric-statistics' ([int]$analysis.configurationMetricCellCount))
            )
            furtherQueries = (Get-ComparisonQueryHints $Table)
        }
        limitations = @(New-ComparisonLimitations)
    }
}

# In-process bridge: data only. Do not accept paths, query flags or any write option.
if ($PSBoundParameters.ContainsKey('PreparedSummaryBytes')) {
    try {
        Require ($SummaryOnly -and $PSBoundParameters.Count -eq 2)
        Require ($null -ne $PreparedSummaryBytes -and $PreparedSummaryBytes.Length -gt 0 -and $PreparedSummaryBytes.Length -le 8192)
        $prepared = Parse-Table $PreparedSummaryBytes -SummaryOnly
        return (ConvertTo-ComparisonSummary $prepared)
    } catch { throw 'Prepared summary rejected.' }
}

try {
    . (Join-Path $PSScriptRoot 'local-path-safety.ps1')
    $newQueryParameterBound = $false
    foreach ($name in 'Configuration','Metric','AllConfigurations','AllMetrics','Catalog','CatalogStart','CatalogCount','ExpectedEvidenceVersion') {
        if ($PSBoundParameters.ContainsKey($name)) { $newQueryParameterBound = $true }
    }
    if (!$SummaryOnly -and ($PSBoundParameters.ContainsKey('View') -or $newQueryParameterBound)) {
        Stop-ComparisonQueryRequest
    }
    if ($SummaryOnly -and $View -cnotin @('Full','Overview','Detail')) {
        Stop-ComparisonQueryRequest
    }
    if ($SummaryOnly -and $View -ceq 'Full' -and $newQueryParameterBound) {
        Stop-ComparisonQueryRequest
    }
    $newView = ($SummaryOnly -and $View -cne 'Full')
    $expectedVersionBound = $PSBoundParameters.ContainsKey('ExpectedEvidenceVersion')
    $catalogActive = $false
    $catalogStartValue = 1
    $catalogCountValue = 0
    $configurationTokens = [Collections.Generic.List[string]]::new()
    $metricTokens = [Collections.Generic.List[string]]::new()
    if ($newView) {
        if ($expectedVersionBound) {
            if ($ExpectedEvidenceVersion -cnotmatch '\Asha256:[0-9a-f]{64}\z') { Stop-ComparisonQueryRequest }
        }
        $configurationBound = $PSBoundParameters.ContainsKey('Configuration')
        $metricBound = $PSBoundParameters.ContainsKey('Metric')
        $catalogBound = $PSBoundParameters.ContainsKey('Catalog')
        $catalogStartBound = $PSBoundParameters.ContainsKey('CatalogStart')
        $catalogCountBound = $PSBoundParameters.ContainsKey('CatalogCount')
        $configurationCount = @($Configuration).Count
        $metricCount = @($Metric).Count
        if ($configurationBound -and $configurationCount -eq 0) { Stop-ComparisonQueryRequest }
        if ($metricBound -and $metricCount -eq 0) { Stop-ComparisonQueryRequest }
        if ($configurationCount -gt 0) {
            foreach ($rawToken in @($Configuration)) {
                foreach ($part in ([string]$rawToken -split ',')) {
                    $token = ([string]$part).Trim()
                    if ($token.Length -eq 0) { Stop-ComparisonQueryRequest }
                    $configurationTokens.Add($token) | Out-Null
                }
            }
        }
        if ($metricCount -gt 0) {
            foreach ($rawToken in @($Metric)) {
                foreach ($part in ([string]$rawToken -split ',')) {
                    $token = ([string]$part).Trim()
                    if ($token.Length -eq 0) { Stop-ComparisonQueryRequest }
                    $metricTokens.Add($token) | Out-Null
                }
            }
        }
        if ($View -ceq 'Overview') {
            if ($configurationTokens.Count -gt 0 -or $metricTokens.Count -gt 0 -or $AllConfigurations -or $AllMetrics -or
                $catalogBound -or $catalogStartBound -or $catalogCountBound) { Stop-ComparisonQueryRequest }
        }
        else {
            if ($catalogBound) {
                if ($Catalog -cne 'Configuration' -and $Catalog -cne 'Metric') { Stop-ComparisonQueryRequest }
                if ($configurationTokens.Count -gt 0 -or $metricTokens.Count -gt 0 -or $AllConfigurations -or $AllMetrics) { Stop-ComparisonQueryRequest }
                if (!$catalogCountBound) { Stop-ComparisonQueryRequest }
                $startText = ([string]$CatalogStart).Trim()
                $countText = ([string]$CatalogCount).Trim()
                if ($startText -cnotmatch '\A[1-9][0-9]{0,9}\z' -or $countText -cnotmatch '\A[1-9][0-9]{0,9}\z' -or
                    ![int]::TryParse($startText,[Globalization.NumberStyles]::None,$inv,[ref]$catalogStartValue) -or
                    ![int]::TryParse($countText,[Globalization.NumberStyles]::None,$inv,[ref]$catalogCountValue)) { Stop-ComparisonQueryRequest }
                $catalogActive = $true
            }
            else {
                if ($catalogStartBound -or $catalogCountBound) { Stop-ComparisonQueryRequest }
                if ($configurationTokens.Count -eq 0 -and !$AllConfigurations -and $metricTokens.Count -eq 0 -and !$AllMetrics) {
                    Stop-ComparisonQueryRequest
                }
                if ($configurationTokens.Count -gt 0 -and $AllConfigurations) { Stop-ComparisonQueryRequest }
                if ($metricTokens.Count -gt 0 -and $AllMetrics) { Stop-ComparisonQueryRequest }
            }
        }
    }
    if ($SummaryOnly) {
        Require (-not [string]::IsNullOrWhiteSpace($Path))
        Require (!$PSBoundParameters.ContainsKey('OutputPath'))
        Require (!$PSBoundParameters.ContainsKey('Layout'))
        Require ((Get-Location).Provider.Name -eq 'FileSystem')
        Require ($Path -notmatch '(?:\A|[\\/])(?:con|prn|aux|nul|com[0-9]|lpt[0-9]) *(?:\.|[\\/]|\z)')
        Require ($Path -notmatch '\A[\\/]{2}|:(?![\\/])|[\x00-\x1f]' -and $Path.Substring([math]::Min(2,$Path.Length)) -notmatch ':')
        Require ($Path -match '\.csv\z')
        Require ($Path -notmatch '[\\/]\.{2}[\\/]' -and $Path -notmatch '\A\.\.[\\/]')
        $target = $null
    }
    else {
        Require ($Layout -in @('Desktop','Mobile') -and (Get-Location).Provider.Name -eq 'FileSystem')
        foreach ($entry in @($Path,$OutputPath)) {
            Require ($entry -notmatch '(?:\A|[\\/])(?:con|prn|aux|nul|com[0-9]|lpt[0-9]) *(?:\.|[\\/]|\z)')
            Require ($entry -notmatch '\A[\\/]{2}|:(?![\\/])|[\x00-\x1f]' -and $entry.Substring([math]::Min(2,$entry.Length)) -notmatch ':')
        }
        Require ($Path -match '\.csv\z' -and $OutputPath -match '\.svg\z')
        Require ($Path -notmatch '[\\/]\.{2}[\\/]' -and $OutputPath -notmatch '[\\/]\.{2}[\\/]')
        Require ($Path -notmatch '\A\.\.[\\/]' -and $OutputPath -notmatch '\A\.\.[\\/]')
        $target = Resolve-LocalOutputFilePath -Path $OutputPath
    }
    $bytes = Read-TableBytes $Path
    if ($newView) {
        $evidenceVersion = New-ComparisonEvidenceVersion $bytes
        if ($expectedVersionBound -and [string]$ExpectedEvidenceVersion -cne [string]$evidenceVersion.value) {
            throw 'D3_QUERY_VERSION_MISMATCH'
        }
        $table = Parse-Table $bytes -SummaryOnly
        if ($View -ceq 'Overview') {
            $response = New-ComparisonOverviewProjection $table $evidenceVersion
        }
        elseif ($catalogActive) {
            $catalogName = $Catalog.ToLowerInvariant()
            $totalCount = if ($Catalog -ceq 'Configuration') { [int]$table.Groups.Count } else { [int]$table.Metrics.Count }
            $entries = [Collections.Generic.List[object]]::new()
            $returnedStart = $null
            $returnedEnd = $null
            $returnedCount = 0
            if ($catalogStartValue -le $totalCount) {
                $returnedStart = $catalogStartValue
                $remainingFromStart = $totalCount - $catalogStartValue + 1
                $returnedCount = [Math]::Min($catalogCountValue,$remainingFromStart)
                foreach ($offset in 0..($returnedCount - 1)) {
                    $index = $catalogStartValue + $offset
                    if ($Catalog -ceq 'Configuration') {
                        $group = $table.Groups[$index - 1]
                        $entries.Add([pscustomobject][ordered]@{
                            index = $index
                            id = [string]$group.Id
                            label = [string]$group.Label
                            upscaling = ([string]$group.Mode).ToLowerInvariant()
                            comparison = ([string]$group.State).ToLowerInvariant()
                            isBase = ($group.Id -ceq $table.Base.Id)
                            runCount = [int]$group.Rows
                        }) | Out-Null
                    }
                    else {
                        $metricEntry = $table.Metrics[$index - 1]
                        $entries.Add([pscustomobject][ordered]@{
                            index = $index
                            label = [string]$metricEntry.Label
                            unit = [string]$metricEntry.Unit
                        }) | Out-Null
                    }
                }
                $returnedEnd = $returnedStart + $returnedCount - 1
            }
            $hasMore = ($null -ne $returnedEnd -and $returnedEnd -lt $totalCount)
            $nextStart = if ($hasMore) { $returnedEnd + 1 } else { $null }
            $remainingCount = $totalCount - $returnedCount
            $nextQuery = if ($hasMore) {
                [pscustomobject][ordered]@{ view = 'Detail'; catalog = $Catalog; catalogStart = $nextStart; catalogCount = $catalogCountValue }
            } else { $null }
            $response = [pscustomobject][ordered]@{
                queryVersion = '1.0'
                kind = 'run-comparison-query'
                view = 'detail'
                evidenceVersion = $evidenceVersion
                selection = [pscustomobject][ordered]@{
                    kind = 'catalog'
                    catalog = $catalogName
                    range = [pscustomobject][ordered]@{ start = $catalogStartValue; count = $catalogCountValue }
                }
                result = [pscustomobject][ordered]@{
                    catalog = $catalogName
                    entries = @($entries.ToArray())
                }
                coverage = [pscustomobject][ordered]@{
                    status = if ($returnedCount -gt 0) { 'complete-for-range' } else { 'not-found' }
                    totalCount = [int]$totalCount
                    requestedStart = [int]$catalogStartValue
                    requestedCount = [int]$catalogCountValue
                    returnedStart = $returnedStart
                    returnedEnd = $returnedEnd
                    returnedCount = [int]$returnedCount
                    hasMore = [bool]$hasMore
                    nextStart = $nextStart
                    notReturned = @((New-ComparisonOmittedItem ($catalogName + '-catalog-entries') $remainingCount))
                    furtherQueries = [pscustomobject][ordered]@{
                        nextRange = $nextQuery
                        statistics = [pscustomobject][ordered]@{
                            view = 'Detail'; selectors = @('Configuration','Metric','AllConfigurations','AllMetrics')
                        }
                    }
                }
                limitations = @(New-ComparisonLimitations)
            }
        }
        else {
            $analysis = Get-ComparisonAnalysisProjection $table
            $n = [int]$table.Groups.Count
            $m = [int]$table.Metrics.Count
            $configurationMode = if ($AllConfigurations) { 'all' } elseif ($configurationTokens.Count -gt 0) { 'explicit' } else { 'implicit-all' }
            $metricMode = if ($AllMetrics) { 'all' } elseif ($metricTokens.Count -gt 0) { 'explicit' } else { 'implicit-all' }
            $idMap = [hashtable]::new([StringComparer]::Ordinal)
            for ($i = 0; $i -lt $n; $i++) { $idMap[[string]$table.Groups[$i].Id] = $i }
            $selectedConfigurations = [Collections.Generic.HashSet[int]]::new()
            $selectedMetrics = [Collections.Generic.HashSet[int]]::new()
            $seenConfigurationTokens = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            $seenMetricTokens = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            $unresolved = [Collections.Generic.List[object]]::new()
            foreach ($token in $configurationTokens.ToArray()) {
                if (!$seenConfigurationTokens.Add($token)) { Stop-ComparisonQueryRequest }
                if ($token -cmatch '\A[A-Z][A-Z0-9]{0,5}\z') {
                    if ($idMap.ContainsKey($token)) {
                        $index = [int]$idMap[$token]
                        if (!$selectedConfigurations.Add($index)) { Stop-ComparisonQueryRequest }
                    }
                    else {
                        $unresolved.Add([pscustomobject][ordered]@{ kind = 'configuration-id'; value = $token }) | Out-Null
                    }
                }
                elseif ($token -cmatch '\A[1-9][0-9]*\z') {
                    if ($token.Length -gt 18) {
                        $unresolved.Add([pscustomobject][ordered]@{ kind = 'configuration-index'; value = $token }) | Out-Null
                    }
                    else {
                        $requestedIndex = [Numerics.BigInteger]::Parse($token,$inv)
                        if ($requestedIndex -gt [Numerics.BigInteger]$n) {
                            $unresolved.Add([pscustomobject][ordered]@{ kind = 'configuration-index'; value = $token }) | Out-Null
                        }
                        elseif (!$selectedConfigurations.Add([int]$requestedIndex - 1)) { Stop-ComparisonQueryRequest }
                    }
                }
                else { Stop-ComparisonQueryRequest }
            }
            foreach ($token in $metricTokens.ToArray()) {
                if (!$seenMetricTokens.Add($token)) { Stop-ComparisonQueryRequest }
                if ($token -cnotmatch '\A[1-9][0-9]*\z') { Stop-ComparisonQueryRequest }
                if ($token.Length -gt 18) {
                    $unresolved.Add([pscustomobject][ordered]@{ kind = 'metric-index'; value = $token }) | Out-Null
                }
                else {
                    $requestedIndex = [Numerics.BigInteger]::Parse($token,$inv)
                    if ($requestedIndex -gt [Numerics.BigInteger]$m) {
                        $unresolved.Add([pscustomobject][ordered]@{ kind = 'metric-index'; value = $token }) | Out-Null
                    }
                    elseif (!$selectedMetrics.Add([int]$requestedIndex - 1)) { Stop-ComparisonQueryRequest }
                }
            }
            $resolvedConfigurationIndexes = @($selectedConfigurations | Sort-Object | ForEach-Object { [int]$_ + 1 })
            $resolvedMetricIndexes = @($selectedMetrics | Sort-Object | ForEach-Object { [int]$_ + 1 })
            $selection = [pscustomobject][ordered]@{
                kind = 'statistics'
                configurations = [pscustomobject][ordered]@{
                    mode = $configurationMode
                    requested = @($configurationTokens.ToArray())
                    resolvedIndexes = @($resolvedConfigurationIndexes)
                }
                metrics = [pscustomobject][ordered]@{
                    mode = $metricMode
                    requested = @($metricTokens.ToArray())
                    resolvedIndexes = @($resolvedMetricIndexes)
                }
            }
            if ($unresolved.Count -gt 0) {
                $response = [pscustomobject][ordered]@{
                    queryVersion = '1.0'
                    kind = 'run-comparison-query'
                    view = 'detail'
                    evidenceVersion = $evidenceVersion
                    selection = $selection
                    global = [pscustomobject][ordered]@{
                        deltaConvention = (New-ComparisonDeltaConvention)
                        analysis = $analysis
                    }
                    result = $null
                    coverage = [pscustomobject][ordered]@{
                        status = 'not-found'
                        unresolvedSelectors = @($unresolved.ToArray())
                        returned = [pscustomobject][ordered]@{ configurations = 0; metricDefinitions = 0; statistics = 0 }
                        notReturned = @(
                            (New-ComparisonOmittedItem 'configuration-statistics' $n)
                            (New-ComparisonOmittedItem 'metric-definitions' $m)
                            (New-ComparisonOmittedItem 'configuration-metric-statistics' ([int]$analysis.configurationMetricCellCount))
                        )
                        furtherQueries = (Get-ComparisonQueryHints $table)
                    }
                    limitations = @(New-ComparisonLimitations)
                }
            }
            else {
                $configurationIndexes = @(if ($configurationMode -eq 'explicit') {
                    $selectedConfigurations | Sort-Object | ForEach-Object { [int]$_ }
                } else { 0..($n - 1) })
                $metricIndexes = @(if ($metricMode -eq 'explicit') {
                    $selectedMetrics | Sort-Object | ForEach-Object { [int]$_ }
                } else { 0..($m - 1) })
                $metricItems = @(Get-ComparisonMetricProjection $table ([int[]]$metricIndexes))
                $configurationItems = [Collections.Generic.List[object]]::new()
                foreach ($index in $configurationIndexes) {
                    $configurationItems.Add((Get-ComparisonConfigurationProjection $table ([int]$index) ([int[]]$metricIndexes))) | Out-Null
                }
                $returnedConfigurations = $configurationIndexes.Count
                $returnedMetrics = $metricIndexes.Count
                $returnedStatistics = $returnedConfigurations * $returnedMetrics
                $selection.configurations.requested = @($configurationTokens.ToArray())
                $selection.configurations.resolvedIndexes = @($configurationIndexes | ForEach-Object { [int]$_ + 1 })
                $selection.metrics.requested = @($metricTokens.ToArray())
                $selection.metrics.resolvedIndexes = @($metricIndexes | ForEach-Object { [int]$_ + 1 })
                $response = [pscustomobject][ordered]@{
                    queryVersion = '1.0'
                    kind = 'run-comparison-query'
                    view = 'detail'
                    evidenceVersion = $evidenceVersion
                    selection = $selection
                    global = [pscustomobject][ordered]@{
                        deltaConvention = (New-ComparisonDeltaConvention)
                        analysis = $analysis
                    }
                    result = [pscustomobject][ordered]@{
                        metrics = @($metricItems)
                        configurations = @($configurationItems.ToArray())
                    }
                    coverage = [pscustomobject][ordered]@{
                        status = 'complete-for-selection'
                        wholeInputMatrixSelected = [bool]($returnedConfigurations -eq $n -and $returnedMetrics -eq $m)
                        returned = [pscustomobject][ordered]@{
                            configurations = [int]$returnedConfigurations
                            metricDefinitions = [int]$returnedMetrics
                            statistics = [int]$returnedStatistics
                        }
                        notReturned = @(
                            (New-ComparisonOmittedItem 'configuration-statistics' ($n - $returnedConfigurations))
                            (New-ComparisonOmittedItem 'metric-definitions' ($m - $returnedMetrics))
                            (New-ComparisonOmittedItem 'configuration-metric-statistics' ([int]$analysis.configurationMetricCellCount - $returnedStatistics))
                        )
                        furtherQueries = (Get-ComparisonQueryHints $table)
                    }
                    limitations = @(New-ComparisonLimitations)
                }
            }
        }
        $json = $response | ConvertTo-Json -Compress -Depth 16
        $utf8NoBom = [Text.UTF8Encoding]::new($false)
        [Console]::OutputEncoding = $utf8NoBom
        $OutputEncoding = $utf8NoBom
        [Console]::Out.WriteLine($json)
    }
    elseif ($SummaryOnly) {
        $table = Parse-Table $bytes -SummaryOnly
        $summary = ConvertTo-ComparisonSummary $table
        $json = $summary | ConvertTo-Json -Compress -Depth 16
        $utf8NoBom = [Text.UTF8Encoding]::new($false)
        [Console]::OutputEncoding = $utf8NoBom
        $OutputEncoding = $utf8NoBom
        [Console]::Out.WriteLine($json)
    }
    else {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant() }
        finally { $sha.Dispose() }
        $table = Parse-Table $bytes
        $content = Draw-Comparison $table $digest
        $null = [xml]$content
        [void](Write-LocalOutputFile -Path $target -Content $content)
    }
}
catch {
    if ($_.Exception.Message -ceq 'D3_QUERY_REQUEST_INVALID') {
        [Console]::Error.WriteLine('Run comparison query rejected. Check view and selectors.')
        exit 3
    }
    elseif ($_.Exception.Message -ceq 'D3_QUERY_VERSION_MISMATCH') {
        [Console]::Error.WriteLine('Run comparison query rejected. Evidence version does not match the current input.')
        exit 4
    }
    elseif ($SummaryOnly) {
        [Console]::Error.WriteLine('Run comparison summary rejected. Check local path and prepared table.')
    }
    else {
        [Console]::Error.WriteLine('Comparison rejected. Check local paths, table and layout.')
    }
    exit 2
}
