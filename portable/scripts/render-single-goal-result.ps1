#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Path,
    [string]$OutputPath,
    [string]$Layout = 'Desktop',
    [switch]$SummaryOnly,
    [Parameter(DontShow=$true)][byte[]]$PreparedSummaryBytes
)

# single-goal-v1 is a de-identified, explicitly prepared result table. Narrative
# fields are presentation only; every status and comparison is recomputed here.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture
$conditionKeys = @(
    'device', 'workload', 'resolution', 'quality',
    'upscaling', 'frameGeneration', 'window', 'metricDefinition'
)

function Require([bool]$Ok) { if (!$Ok) { throw 'Invalid single-goal input' } }
function Has-Property($Object, [string]$Name) {
    return ($null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name])
}
function Optional($Object, [string]$Name, $Default = $null) {
    if (Has-Property $Object $Name) { return $Object.$Name }
    return $Default
}
function Safe-Text($Value, [int]$Maximum, [switch]$AllowEmpty, [switch]$AllowAmpersand) {
    Require ($Value -is [string])
    $text = [string]$Value
    if (!$AllowEmpty) { Require ($text.Length -gt 0) }
    Require ($text.Length -le $Maximum -and $text.Trim() -ceq $text)
    $unsafe = if ($AllowAmpersand) { '[\x00-\x1f<>|\\/]' } else { '[\x00-\x1f<>|\\/&]' }
    Require ($text -notmatch $unsafe)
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
function Display-Abs([decimal]$Value) {
    $absolute = [math]::Abs($Value)
    if ($absolute -eq 0) { return '0' }
    if ($absolute -lt [decimal]::Parse('0.001', $inv) -or
        $absolute -ge [decimal]1000000000) {
        return $absolute.ToString('0.#########E+0', $inv)
    }
    if ($absolute -ge [decimal]10000) {
        return $absolute.ToString('#,0.#########', $inv)
    }
    return $absolute.ToString('0.#########', $inv)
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
function Is-Unknown([string]$Value) {
    return ($Value -match '\A(?:unknown|待确认|未知)\z')
}
function Conditions-Comparable($A, $B) {
    foreach ($key in $conditionKeys) {
        $left = Safe-Text (Optional $A $key '') 100
        $right = Safe-Text (Optional $B $key '') 100
        Require ($left.Length -gt 0 -and $right.Length -gt 0)
        if ((Is-Unknown $left) -or (Is-Unknown $right) -or ($left -cne $right)) {
            return $false
        }
    }
    return $true
}
function Parse-Cell($Node, [string]$Side) {
    Require ($null -ne $Node)
    $status = Safe-Text (Optional $Node 'status' '') 16
    Require ($status -cin @('valid', 'missing', 'invalid'))
    $reason = Safe-Text (Optional $Node 'reason' '') 120 -AllowEmpty
    if ($status -ceq 'valid') {
        Require (Has-Property $Node 'value')
        $value = Parse-Decimal ([string]$Node.value)
        Require ($reason.Length -eq 0)
    }
    else {
        Require (!(Has-Property $Node 'value') -or $null -eq $Node.value -or [string]$Node.value -eq '')
        $value = $null
    }
    return [pscustomobject]@{ Side = $Side; Status = $status; Value = $value; Reason = $reason }
}
function Goal-Symbol([string]$Op) {
    switch ($Op) {
        '<' { return '＜' }
        '<=' { return '≤' }
        '>' { return '＞' }
        '>=' { return '≥' }
    }
}
function Default-Goal-Label($Goal, $Metric) {
    $value = [decimal]$Goal.Target
    switch ($Goal.Measure) {
        'delta' {
            return "变化 $(Goal-Symbol $Goal.Op) $(Signed-Display $value) $($Metric.Unit)"
        }
        'after_value' {
            return "调整后 $(Goal-Symbol $Goal.Op) $(Value-Display $value) $($Metric.Unit)"
        }
        'relative_delta_percent' {
            if ($value -le 0) {
                $inverse = switch ($Goal.Op) {
                    '>' { '＜' }
                    '>=' { '≤' }
                    '<' { '＞' }
                    '<=' { '≥' }
                }
                return "降幅 $inverse $(Display-Abs $value)%"
            }
            return "涨幅 $(Goal-Symbol $Goal.Op) $value%"
        }
        default {
            return "百分点变化 $(Goal-Symbol $Goal.Op) $(Signed-Display $value) pp"
        }
    }
}
function Compare-Goal([decimal]$Actual, [string]$Op, [decimal]$Target) {
    switch ($Op) {
        '<' { return $Actual -lt $Target }
        '<=' { return $Actual -le $Target }
        '>' { return $Actual -gt $Target }
        '>=' { return $Actual -ge $Target }
    }
    return $false
}
function Measure-Value($Row, [string]$Measure) {
    if ($null -eq $Row.After.Value) { return $null }
    if ($Measure -ceq 'after_value') { return [decimal]$Row.After.Value }
    if ($null -eq $Row.Before.Value) { return $null }
    if ($Measure -ceq 'delta' -or $Measure -ceq 'percentage_point_delta') {
        return [decimal]$Row.After.Value - [decimal]$Row.Before.Value
    }
    if ([decimal]$Row.Before.Value -le 0) { return $null }
    return (([decimal]$Row.After.Value - [decimal]$Row.Before.Value) /
        [decimal]$Row.Before.Value) * [decimal]100
}
function Cell-Display($Cell, [string]$Unit) {
    if ($Cell.Status -ceq 'missing') { return '缺失' }
    if ($Cell.Status -ceq 'invalid') { return '无效' }
    return (Value-Display ([decimal]$Cell.Value)) + ' ' + $Unit
}
function Get-Change-Values([decimal]$Before, [decimal]$After) {
    $delta = $After - $Before
    $relative = $null
    if ($Before -gt 0) {
        $relative = (($delta / $Before) * [decimal]100)
    }
    return [pscustomobject]@{ Delta = $delta; Relative = $relative }
}
function Change-Display($Row, [string]$Unit, [string]$Mode) {
    if ($null -eq $Row.Before.Value -or $null -eq $Row.After.Value) { return @('—') }
    $changeValues = Get-Change-Values ([decimal]$Row.Before.Value) ([decimal]$Row.After.Value)
    $delta = [decimal]$changeValues.Delta
    if ($Mode -ceq 'percentage_point') { return @((Signed-Display $delta) + ' pp') }
    $absolute = (Signed-Display $delta) + ' ' + $Unit
    if ($Mode -ceq 'absolute') { return @($absolute) }
    $relative = if ($null -ne $changeValues.Relative) {
        (Signed-Display ([decimal]$changeValues.Relative)) + '%'
    }
    else { '相对变化待确认' }
    if ($Mode -ceq 'relative_percent') {
        if ($null -ne $changeValues.Relative) { return @($relative) }
        return @($absolute)
    }
    return @($absolute, $relative)
}
function Parse-Input($Root) {
    Require ($null -ne $Root)
    Require ((Safe-Text (Optional $Root 'schemaVersion' '') 32) -ceq 'single-goal-v1')
    $source = Safe-Text (Optional $Root 'source' '') 64
    $workload = Safe-Text (Optional $Root 'workload' '') 64
    $beforeLabel = Safe-Text (Optional $Root 'beforeLabel' '调整前') 32
    $afterLabel = Safe-Text (Optional $Root 'afterLabel' '调整后') 32

    $afterRunNode = Optional $Root 'afterRun' $null
    Require ($null -ne $afterRunNode)
    $afterRunStatus = Safe-Text (Optional $afterRunNode 'status' '') 20
    Require ($afterRunStatus -cin @('completed', 'interrupted'))
    $afterRunReason = Safe-Text (Optional $afterRunNode 'reason' '') 160 -AllowEmpty
    if ($afterRunStatus -ceq 'interrupted') { Require ($afterRunReason.Length -gt 0) }
    else { Require ($afterRunReason.Length -eq 0) }

    $comparisonNode = Optional $Root 'comparison' $null
    Require ($null -ne $comparisonNode)
    $comparisonState = Safe-Text (Optional $comparisonNode 'state' '') 20
    Require ($comparisonState -cin @('matched', 'different', 'unknown', 'incompatible'))
    $declaredComparisonState = $comparisonState
    $comparisonReason = Safe-Text (Optional $comparisonNode 'reason' '') 160 -AllowEmpty
    $beforeConditions = Optional $comparisonNode 'beforeConditions' $null
    $afterConditions = Optional $comparisonNode 'afterConditions' $null
    Require ($null -ne $beforeConditions -and $null -ne $afterConditions)
    foreach ($key in $conditionKeys) {
        Require ((Safe-Text (Optional $beforeConditions $key '') 100).Length -gt 0)
        Require ((Safe-Text (Optional $afterConditions $key '') 100).Length -gt 0)
    }
    if ($comparisonState -ceq 'matched') {
        if (!(Conditions-Comparable $beforeConditions $afterConditions)) {
            $comparisonState = 'incompatible'
            $comparisonReason = '声明为同条件，但必要条件不同或尚未确认'
        }
    }
    else { Require ($comparisonReason.Length -gt 0) }

    $metricNodes = @(Optional $Root 'metrics' @())
    Require ($metricNodes.Count -ge 1)
    $metricMap = [ordered]@{}
    $metrics = [Collections.Generic.List[object]]::new()
    foreach ($node in $metricNodes) {
        $key = Safe-Text (Optional $node 'key' '') 32
        Require ($key -cmatch '\A[a-z][a-z0-9_-]{0,31}\z' -and !$metricMap.Contains($key))
        $label = Safe-Text (Optional $node 'label' '') 80 -AllowAmpersand
        $unit = Safe-Text (Optional $node 'unit' '') 12 -AllowEmpty
        Require ($unit -cmatch '\A[A-Za-z0-9°%µ\u5206][A-Za-z0-9°%µ/²._\u5206-]{0,11}\z')
        $definition = Safe-Text (Optional $node 'definition' '') 160
        $changeMode = Safe-Text (Optional $node 'changeMode' 'absolute') 24
        Require ($changeMode -cin @('absolute', 'relative_percent', 'percentage_point', 'both'))
        if ($changeMode -ceq 'percentage_point') { Require ($unit -ceq '%') }
        $before = Parse-Cell (Optional $node 'before' $null) 'before'
        $after = Parse-Cell (Optional $node 'after' $null) 'after'
        if ($afterRunStatus -ceq 'interrupted') { Require ($after.Status -cne 'valid') }
        $metric = [pscustomobject]@{
            Key = $key
            Label = $label
            Unit = $unit
            Definition = $definition
            ChangeMode = $changeMode
            Before = $before
            After = $after
            Goals = @()
        }
        $metricMap[$key] = $metric
        $metrics.Add($metric)
    }

    $goals = [Collections.Generic.List[object]]::new()
    $goalNodes = @(Optional $Root 'goals' @())
    $goalIndex = 0
    foreach ($node in $goalNodes) {
        $goalIndex++
        $metricKey = Safe-Text (Optional $node 'metric' '') 32
        Require ($metricMap.Contains($metricKey))
        $measure = Safe-Text (Optional $node 'measure' '') 32
        Require ($measure -cin @('delta', 'after_value', 'relative_delta_percent', 'percentage_point_delta'))
        if ($measure -ceq 'percentage_point_delta') { Require ($metricMap[$metricKey].Unit -ceq '%') }
        $op = Optional $node 'op' ''
        Require ($op -is [string])
        Require ($op -cin @('<', '<=', '>', '>='))
        $targetCell = Optional $node 'value' $null
        Require ($targetCell -is [string])
        $target = Parse-Decimal ([string]$targetCell)
        $label = Safe-Text (Optional $node 'label' '') 80 -AllowEmpty -AllowAmpersand
        if ([string]::IsNullOrEmpty($label)) {
            $label = Default-Goal-Label ([pscustomobject]@{ Measure = $measure; Op = $op; Target = $target }) $metricMap[$metricKey]
        }
        $goal = [pscustomobject]@{
            Id = "g$goalIndex"
            Metric = $metricKey
            Measure = $measure
            Op = $op
            Target = $target
            Label = $label
        }
        $goals.Add($goal)
        $metricMap[$metricKey].Goals = @($metricMap[$metricKey].Goals) + @($goal)
    }

    $presentationNode = Optional $Root 'presentation' $null
    $presentationTitle = Safe-Text (Optional $presentationNode 'title' '') 100 -AllowEmpty -AllowAmpersand
    $presentationLead = Safe-Text (Optional $presentationNode 'lead' '') 180 -AllowEmpty -AllowAmpersand
    $presentationForOverall = Safe-Text (Optional $presentationNode 'forOverall' '') 20 -AllowEmpty
    if ($presentationForOverall.Length) {
        Require ($presentationForOverall -cin @('pass', 'fail', 'unknown', 'observe', 'incompatible', 'interrupted'))
    }
    $nextStepNode = Optional $presentationNode 'nextStep' $null
    $presentationNextStep = $null
    if ($null -ne $nextStepNode) {
        $body = Safe-Text (Optional $nextStepNode 'body' '') 180 -AllowAmpersand
        $heading = Safe-Text (Optional $nextStepNode 'heading' '下一步') 24 -AllowAmpersand
        $note = Safe-Text (Optional $nextStepNode 'note' '') 180 -AllowEmpty -AllowAmpersand
        $presentationNextStep = [pscustomobject]@{ Heading = $heading; Body = $body; Note = $note }
    }

    $comparable = $comparisonState -ceq 'matched'
    $goalResults = @()
    foreach ($goal in $goals) {
        $metric = $metricMap[$goal.Metric]
        $actual = $null
        $resultStatus = 'unknown'
        if ($afterRunStatus -ceq 'interrupted') { $resultStatus = 'interrupted' }
        elseif (-not $comparable) {
            $resultStatus = if ($comparisonState -ceq 'unknown') { 'unknown' } else { 'incompatible' }
        }
        else {
            $actual = Measure-Value $metric $goal.Measure
            if ($null -eq $actual) { $resultStatus = 'unknown' }
            elseif (Compare-Goal ([decimal]$actual) $goal.Op ([decimal]$goal.Target)) {
                $resultStatus = 'pass'
            }
            else { $resultStatus = 'fail' }
        }
        $goalResults += [pscustomobject]@{
            Goal = $goal
            Id = $goal.Id
            MetricKey = $goal.Metric
            Measure = $goal.Measure
            Op = $goal.Op
            Target = $goal.Target
            Label = $goal.Label
            Metric = $metric
            Actual = $actual
            Status = $resultStatus
        }
        $metric | Add-Member -NotePropertyName LastGoalStatus -NotePropertyValue $resultStatus -Force
    }

    foreach ($metric in $metrics) {
        $metricResults = @($goalResults | Where-Object { $_.MetricKey -ceq $metric.Key })
        $metric | Add-Member -NotePropertyName GoalResults -NotePropertyValue $metricResults -Force
        $metric | Add-Member -NotePropertyName BeforeDisplay -NotePropertyValue (Cell-Display $metric.Before $metric.Unit) -Force
        $metric | Add-Member -NotePropertyName AfterDisplay -NotePropertyValue $(if ($afterRunStatus -ceq 'interrupted') { '—' } else { Cell-Display $metric.After $metric.Unit }) -Force
        $changes = if ($afterRunStatus -ceq 'interrupted' -or -not $comparable) { @('—') }
            else { @(Change-Display $metric $metric.Unit $metric.ChangeMode) }
        $metric | Add-Member -NotePropertyName ChangeLines -NotePropertyValue @($changes) -Force
        $metric | Add-Member -NotePropertyName GoalsDisplay -NotePropertyValue ((@($metricResults | ForEach-Object { $_.Label })) -join '；') -Force

        $status = if ($afterRunStatus -ceq 'interrupted') { 'interrupted' }
            elseif (-not $comparable) { if ($comparisonState -ceq 'unknown') { 'unknown' } else { 'incompatible' } }
            elseif ($goals.Count -eq 0) { 'observed' }
            elseif ($metricResults.Count -eq 0) { 'reference' }
            elseif (@($metricResults | Where-Object { $_.Status -ceq 'fail' }).Count -gt 0) { 'fail' }
            elseif (@($metricResults | Where-Object { $_.Status -ceq 'unknown' }).Count -gt 0) { 'unknown' }
            else { 'pass' }
        $metric | Add-Member -NotePropertyName RowStatus -NotePropertyValue $status -Force
        $statusLabels = @($metricResults | ForEach-Object {
            $resultItem = $_
            switch ($resultItem.Status) {
                'pass' { '达到' }
                'unknown' { '待确认' }
                'incompatible' { '不可比' }
                'interrupted' { '中断' }
                default {
                    if ($resultItem.Measure -ceq 'relative_delta_percent' -and
                        [decimal]$resultItem.Target -le 0 -and $resultItem.Op -in @('>', '>=')) { '超出上限' }
                    else { '未达到' }
                }
            }
        })
        $resultDisplay = if ($status -ceq 'reference') { '参考' }
            elseif ($status -ceq 'observed') { '' }
            elseif ($status -ceq 'interrupted') { '中断' }
            elseif ($status -ceq 'incompatible') { '不可比' }
            elseif ($status -ceq 'unknown' -and $statusLabels.Count -eq 0) { '待确认' }
            else { $statusLabels -join ' · ' }
        $metric | Add-Member -NotePropertyName ResultDisplay -NotePropertyValue $resultDisplay -Force
    }

    $overall = if ($afterRunStatus -ceq 'interrupted') { 'interrupted' }
        elseif (-not $comparable) { if ($comparisonState -ceq 'unknown') { 'unknown' } else { 'incompatible' } }
        elseif ($goals.Count -eq 0) { 'observe' }
        elseif (@($goalResults | Where-Object { $_.Status -ceq 'fail' }).Count -gt 0) { 'fail' }
        elseif (@($goalResults | Where-Object { $_.Status -ceq 'unknown' }).Count -gt 0) { 'unknown' }
        else { 'pass' }

    $title = switch ($overall) {
        'pass' { if ($goals.Count -eq 1) { '本轮必要目标已达到' } else { '本轮必要目标均已达到' } }
        'fail' { '本轮未达到全部必要目标' }
        'unknown' { '本轮证据不足，不能确认达标' }
        'observe' { '未设定目标，本轮只看实测变化' }
        'incompatible' { '两轮条件不可直接比较' }
        'interrupted' { '调整后测试中断，无法判断达标' }
    }
    $computedLead = switch ($overall) {
        'pass' { '必要目标均已满足；结论仅针对本轮记录。' }
        'fail' { '至少一个必要目标未满足；其余项目已分别标明。' }
        'unknown' { '仍有必要目标缺少可判断的数据或口径。' }
        'observe' { '未设定目标，本轮只看实测变化。' }
        'incompatible' { "保留两轮原值，不计算跨轮差值：$comparisonReason" }
        'interrupted' { "调整后记录没有形成完整结果：$afterRunReason" }
    }
    $narrativeBound = $presentationForOverall.Length -gt 0 -and $presentationForOverall -ceq $overall
    $descriptiveOnly = $presentationForOverall.Length -eq 0 -and
        $presentationLead.Length -gt 0 -and
        [string]::IsNullOrEmpty($presentationTitle) -and $null -eq $presentationNextStep
    $acceptLead = $narrativeBound -or $descriptiveOnly
    $lead = if ($acceptLead -and $presentationLead.Length) { $presentationLead } else { $computedLead }
    $nextStep = if ($narrativeBound) { $presentationNextStep } else { $null }
    $narrativeState = if ($narrativeBound) { 'accepted-bound' }
        elseif ($descriptiveOnly) { 'accepted-description' }
        elseif ($presentationLead.Length -or $presentationTitle.Length -or $null -ne $presentationNextStep) { 'ignored-unbound' }
        else { 'computed-only' }
    return [pscustomobject]@{
        SchemaVersion = [string](Optional $Root 'schemaVersion' '')
        Source = $source
        Workload = $workload
        BeforeLabel = $beforeLabel
        AfterLabel = $afterLabel
        Metrics = @($metrics.ToArray())
        Goals = @($goals.ToArray())
        GoalResults = @($goalResults)
        Overall = $overall
        Title = $title
        Lead = $lead
        NextStep = $nextStep
        NarrativeState = $narrativeState
        DeclaredComparisonState = $declaredComparisonState
        ComparisonState = $comparisonState
        ComparisonReason = $comparisonReason
        AfterRunStatus = $afterRunStatus
        AfterRunReason = $afterRunReason
    }
}

function New-SummaryCell($Cell) {
    return [pscustomobject][ordered]@{
        status = [string]$Cell.Status
        value = if ($null -eq $Cell.Value) { $null } else { Num ([decimal]$Cell.Value) }
        reason = if ($Cell.Reason.Length) { [string]$Cell.Reason } else { $null }
    }
}
function New-SummaryChange($Metric, [string]$Kind, $ChangeValues, [string]$CellReasonCode,
    [string]$AfterRunStatus, [string]$ComparisonState) {
    $requested = switch ($Kind) {
        'absolute' {
            $Metric.ChangeMode -cin @('absolute', 'both') -or
                ($Metric.ChangeMode -ceq 'relative_percent' -and $Metric.Before.Status -ceq 'valid' -and
                    [decimal]$Metric.Before.Value -le 0)
        }
        'relativePercent' { $Metric.ChangeMode -cin @('relative_percent', 'both') }
        'percentagePoint' { $Metric.ChangeMode -ceq 'percentage_point' }
    }
    $entry = [ordered]@{ status = 'not-requested'; value = $null }
    if ($Kind -ceq 'absolute') { $entry.unit = [string]$Metric.Unit }
    if (!$requested) { return [pscustomobject]$entry }
    if ($AfterRunStatus -ceq 'interrupted') {
        $entry.status = 'unavailable'; $entry.reasonCode = 'after-run-interrupted'
        return [pscustomobject]$entry
    }
    if ($ComparisonState -cne 'matched') {
        $entry.status = 'unavailable'; $entry.reasonCode = "comparison-$ComparisonState"
        return [pscustomobject]$entry
    }
    if ($CellReasonCode.Length) {
        $entry.status = 'unavailable'; $entry.reasonCode = $CellReasonCode
        return [pscustomobject]$entry
    }
    if ($Kind -ceq 'relativePercent' -and [decimal]$Metric.Before.Value -le 0) {
        $entry.status = 'unavailable'; $entry.reasonCode = 'nonpositive-base'
        return [pscustomobject]$entry
    }
    $entry.status = 'available'
    $entry.value = switch ($Kind) {
        'absolute' { Num ([decimal]$ChangeValues.Delta) }
        'relativePercent' { Num ([decimal]$ChangeValues.Relative) }
        'percentagePoint' { Num ([decimal]$ChangeValues.Delta) }
    }
    return [pscustomobject]$entry
}
function ConvertTo-SingleGoalSummary($Model) {
    $metricItems = [Collections.Generic.List[object]]::new()
    foreach ($metric in $Model.Metrics) {
        $cellIssues = @()
        if ($metric.Before.Status -cne 'valid') { $cellIssues += "before-$($metric.Before.Status)" }
        if ($metric.After.Status -cne 'valid') { $cellIssues += "after-$($metric.After.Status)" }
        $cellReasonCode = $cellIssues -join '+'
        $changeValues = $null
        if (!$cellReasonCode.Length -and $Model.AfterRunStatus -ceq 'completed' -and
            $Model.ComparisonState -ceq 'matched') {
            $changeValues = Get-Change-Values ([decimal]$metric.Before.Value) ([decimal]$metric.After.Value)
        }
        $changeItems = [pscustomobject][ordered]@{
            absolute = (New-SummaryChange $metric 'absolute' $changeValues $cellReasonCode $Model.AfterRunStatus $Model.ComparisonState)
            relativePercent = (New-SummaryChange $metric 'relativePercent' $changeValues $cellReasonCode $Model.AfterRunStatus $Model.ComparisonState)
            percentagePoint = (New-SummaryChange $metric 'percentagePoint' $changeValues $cellReasonCode $Model.AfterRunStatus $Model.ComparisonState)
        }
        $metricItems.Add([pscustomobject][ordered]@{
            key = [string]$metric.Key
            label = [string]$metric.Label
            unit = [string]$metric.Unit
            definition = [string]$metric.Definition
            changeMode = [string]$metric.ChangeMode
            before = (New-SummaryCell $metric.Before)
            after = (New-SummaryCell $metric.After)
            changes = $changeItems
            rowStatus = [string]$metric.RowStatus
        })
    }
    $goalItems = [Collections.Generic.List[object]]::new()
    foreach ($goal in $Model.GoalResults) {
        $goalItems.Add([pscustomobject][ordered]@{
            id = [string]$goal.Id
            metric = [string]$goal.MetricKey
            measure = [string]$goal.Measure
            op = [string]$goal.Op
            target = Num ([decimal]$goal.Target)
            actual = if ($null -eq $goal.Actual) { $null } else { Num ([decimal]$goal.Actual) }
            status = [string]$goal.Status
        })
    }
    $comparisonReasonCode = if ($Model.ComparisonState -ceq 'matched') { $null }
        elseif ($Model.DeclaredComparisonState -ceq 'matched' -and $Model.ComparisonState -ceq 'incompatible') { 'matched-declaration-conflict' }
        else { "declared-$($Model.ComparisonState)" }
    $afterRunReasonCode = if ($Model.AfterRunStatus -ceq 'interrupted') { 'after-run-interrupted' } else { $null }
    return [pscustomobject][ordered]@{
        summaryVersion = '1.0'
        kind = 'single-goal-summary'
        inputSchemaVersion = [string]$Model.SchemaVersion
        overall = [string]$Model.Overall
        afterRun = [pscustomobject][ordered]@{
            status = [string]$Model.AfterRunStatus
            reasonCode = $afterRunReasonCode
            reason = if ($Model.AfterRunReason.Length) { [string]$Model.AfterRunReason } else { $null }
        }
        comparison = [pscustomobject][ordered]@{
            declaredState = [string]$Model.DeclaredComparisonState
            effectiveState = [string]$Model.ComparisonState
            reasonCode = $comparisonReasonCode
            reason = if ($Model.ComparisonReason.Length) { [string]$Model.ComparisonReason } else { $null }
        }
        metrics = @($metricItems.ToArray())
        goals = @($goalItems.ToArray())
        limitations = @(
            'single-round-only'
            'does-not-prove-long-term-stability'
            'does-not-decide-hardware-safety-or-recommend-configuration'
            'does-not-infer-subjective-satisfaction'
        )
    }
}

function Add-Svg([string]$Part) {
    Require ($script:svg.Length + $Part.Length -le 8388608)
    [void]$script:svg.AppendLine($Part)
}
function Rect($X, $Y, $W, $H, [string]$Color, [string]$Extra = '') {
    Require ($W -ge 0 -and $H -ge 0)
    Add-Svg "<rect x='$(Px ([double]$X))' y='$(Px ([double]$Y))' width='$(Px ([double]$W))' height='$(Px ([double]$H))' fill='$Color'$Extra/>"
}
function Line($X1, $Y1, $X2, $Y2, [string]$Color, [double]$Weight = 1, [string]$Extra = '') {
    Add-Svg "<line x1='$(Px ([double]$X1))' y1='$(Px ([double]$Y1))' x2='$(Px ([double]$X2))' y2='$(Px ([double]$Y2))' stroke='$Color' stroke-width='$(Px $Weight)'$Extra/>"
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
    [string]$Anchor = 'start', [int]$Weight = 400, [double]$Space = 0, [string]$Extra = '') {
    $fit = ''
    if ($Space -gt 0 -and (Text-Length $Value $Size) -gt $Space) {
        $fit = " textLength='$(Px $Space)' lengthAdjust='spacingAndGlyphs'"
    }
    Add-Svg "<text x='$(Px $X)' y='$(Px $Y)' font-size='$(Px $Size)' fill='$Color' text-anchor='$Anchor' font-weight='$Weight'$fit$Extra>$(Escape-Text $Value)</text>"
}
function Wrap-By-Width([string]$Value, [double]$Size, [double]$Space) {
    $lines = [Collections.Generic.List[string]]::new()
    $rest = $Value.Trim()
    while ($rest.Length -gt 0) {
        if ((Text-Length $rest $Size) -le $Space) { $lines.Add($rest); break }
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
function Get-Hero-Layout($Model, [bool]$Mobile) {
    if ($Mobile) {
        $titleLines = @(Wrap-By-Width $Model.Title 23 342)
        $leadLines = @(Wrap-By-Width $Model.Lead 12 342)
        $titleBase = 65
        $titleStep = 28
        $leadStart = $titleBase + ($titleLines.Count - 1) * $titleStep + 24
        $leadStep = 16
        $leadLast = $leadStart + ($leadLines.Count - 1) * $leadStep
        $headerY = [math]::Max(132, $leadLast + 20)
        return [pscustomobject]@{
            TitleLines = $titleLines; LeadLines = $leadLines; TitleBase = $titleBase;
            TitleStep = $titleStep; LeadStart = $leadStart; LeadStep = $leadStep;
            HeaderY = $headerY; RowStart = $headerY + 14;
            AccentY = 46; AccentHeight = ($leadLast + 12) - 46
        }
    }
    $titleLines = @(Wrap-By-Width $Model.Title 30 1140)
    $leadLines = @(Wrap-By-Width $Model.Lead 14 1140)
    $titleBase = 75
    $titleStep = 37
    $leadStart = $titleBase + ($titleLines.Count - 1) * $titleStep + 28
    $leadStep = 21
    $leadLast = $leadStart + ($leadLines.Count - 1) * $leadStep
    $headerY = [math]::Max(158, $leadLast + 24)
    return [pscustomobject]@{
        TitleLines = $titleLines; LeadLines = $leadLines; TitleBase = $titleBase;
        TitleStep = $titleStep; LeadStart = $leadStart; LeadStep = $leadStep;
        HeaderY = $headerY; RowStart = $headerY + 16;
        AccentY = 48; AccentHeight = ($leadLast + 12) - 48
    }
}
function Status-Color([string]$Status) {
    switch ($Status) {
        'pass' { return '#59dfc6' }
        'fail' { return '#ffba7c' }
        'interrupted' { return '#ffba7c' }
        'unknown' { return '#8fb7d9' }
        'reference' { return '#aebdca' }
        default { return '#aebdca' }
    }
}
function Overall-Accent([string]$Status) {
    switch ($Status) {
        'pass' { return '#59dfc6' }
        'fail' { return '#ffba7c' }
        'interrupted' { return '#ffba7c' }
        default { return '#8fb7d9' }
    }
}
function Fit-Font-Size([string]$Value, [double]$Maximum, [double]$Space, [double]$Minimum = 7.5) {
    $size = $Maximum
    while ($size -gt $Minimum -and (Text-Length $Value $size) -gt $Space) { $size -= 0.5 }
    return $size
}
function Txt-Fitted([double]$X, [double]$Y, [string]$Value, [double]$Maximum, [string]$Color,
    [string]$Anchor, [int]$Weight, [double]$Space) {
    $size = Fit-Font-Size $Value $Maximum $Space
    Txt $X $Y $Value $size $Color $Anchor $Weight $Space
}
function Prepare-Row($Metric, [bool]$Mobile, [bool]$HasGoals) {
    if ($Mobile) {
        $metricWidth = 108
        $beforeWidth = 62
        $afterWidth = 62
        $changeWidth = 84
        $metricLines = @(Wrap-By-Width $Metric.Label 13 $metricWidth)
        $beforeLines = @($Metric.BeforeDisplay)
        $afterLines = @($Metric.AfterDisplay)
        $changeLines = @($Metric.ChangeLines)
        $topLines = [math]::Max([math]::Max($metricLines.Count, $beforeLines.Count),
            [math]::Max($afterLines.Count, $changeLines.Count))
        $goalLines = @()
        $resultLines = @()
        if ($HasGoals) {
            if ($Metric.GoalsDisplay.Length) { $goalLines = @(Wrap-By-Width $Metric.GoalsDisplay 11 224) }
            if ($Metric.ResultDisplay.Length) { $resultLines = @(Wrap-By-Width $Metric.ResultDisplay 12 104) }
        }
        $metricLines = @($metricLines); $beforeLines = @($beforeLines); $afterLines = @($afterLines)
        $changeLines = @($changeLines); $goalLines = @($goalLines); $resultLines = @($resultLines)
        $subLines = [math]::Max(1, [math]::Max($goalLines.Count, $resultLines.Count))
        $height = [math]::Max(48, $topLines * 17 + 18) + $(if ($HasGoals) { $subLines * 16 + 5 } else { 0 })
        return [pscustomobject]@{
            MetricLines = $metricLines; BeforeLines = $beforeLines; AfterLines = $afterLines;
            ChangeLines = $changeLines; GoalLines = $goalLines; ResultLines = $resultLines;
            Height = [int]$height
        }
    }
    if ($HasGoals) {
        $metricLines = @(Wrap-By-Width $Metric.Label 14 300)
        $beforeLines = @(Wrap-By-Width $Metric.BeforeDisplay 14 126)
        $afterLines = @(Wrap-By-Width $Metric.AfterDisplay 14 126)
        $changeLines = @()
        foreach ($line in $Metric.ChangeLines) { $changeLines += @(Wrap-By-Width $line 14 156) }
        $goalLines = if ($Metric.GoalsDisplay.Length) { @(Wrap-By-Width $Metric.GoalsDisplay 13 208) } else { @() }
        $resultLines = if ($Metric.ResultDisplay.Length) { @(Wrap-By-Width $Metric.ResultDisplay 13 180) } else { @() }
    }
    else {
        $metricLines = @(Wrap-By-Width $Metric.Label 15 410)
        $beforeLines = @(Wrap-By-Width $Metric.BeforeDisplay 15 210)
        $afterLines = @(Wrap-By-Width $Metric.AfterDisplay 15 210)
        $changeLines = @()
        foreach ($line in $Metric.ChangeLines) { $changeLines += @(Wrap-By-Width $line 15 274) }
        $goalLines = @(); $resultLines = @()
    }
    $metricLines = @($metricLines); $beforeLines = @($beforeLines); $afterLines = @($afterLines)
    $changeLines = @($changeLines); $goalLines = @($goalLines); $resultLines = @($resultLines)
    $maxLines = [math]::Max([math]::Max($metricLines.Count, $beforeLines.Count),
        [math]::Max($changeLines.Count, [math]::Max($afterLines.Count, [math]::Max($goalLines.Count, $resultLines.Count))))
    return [pscustomobject]@{
        MetricLines = $metricLines; BeforeLines = $beforeLines; AfterLines = $afterLines;
        ChangeLines = $changeLines; GoalLines = $goalLines; ResultLines = $resultLines;
        Height = [math]::Max(48, $maxLines * 19 + 22)
    }
}
function Prepare-Layout($Model, [bool]$Mobile) {
    $hasGoals = $Model.Goals.Count -gt 0
    foreach ($metric in $Model.Metrics) {
        $metric | Add-Member -NotePropertyName Layout -NotePropertyValue (Prepare-Row $metric $Mobile $hasGoals) -Force
    }
    $perPage = if ($Mobile) { 4 } else { 6 }
    $pages = [Collections.Generic.List[object]]::new()
    for ($offset = 0; $offset -lt $Model.Metrics.Count; $offset += $perPage) {
        $items = @($Model.Metrics[$offset..([math]::Min($offset + $perPage - 1, $Model.Metrics.Count - 1))])
        $pages.Add([pscustomobject]@{ Pairs = @($items) })
    }
    $hero = Get-Hero-Layout $Model $Mobile
    for ($i = 0; $i -lt $pages.Count; $i++) {
        $page = $pages[$i]
        $start = if ($i -eq 0) { $hero.RowStart } else { if ($Mobile) { 112 } else { 116 } }
        $height = $start + 16
        foreach ($metric in $page.Pairs) { $height += $metric.Layout.Height }
        $page | Add-Member -NotePropertyName Index -NotePropertyValue ($i + 1)
        $page | Add-Member -NotePropertyName RowStart -NotePropertyValue $start
        $page | Add-Member -NotePropertyName Height -NotePropertyValue $height
    }
    return $pages.ToArray()
}
function Draw-Table-Header($Model, $Y, [bool]$Mobile) {
    $margin = if ($Mobile) { 18 } else { 48 }
    $sub = '#9fb1c1'
    $grid = '#2b3a47'
    if ($Mobile) {
        Txt $margin $Y '指标' 11 $sub
        Txt (134 + 31) $Y $Model.BeforeLabel 11 $sub 'middle'
        Txt (204 + 31) $Y $Model.AfterLabel 11 $sub 'middle'
        Txt (274 + 42) $Y '变化' 11 $sub 'middle'
    }
    elseif ($Model.Goals.Count -gt 0) {
        Txt 48 $Y '指标' 13 $sub
        Txt 448 $Y $Model.BeforeLabel 13 $sub 'middle'
        Txt 578 $Y $Model.AfterLabel 13 $sub 'middle'
        Txt 733 $Y '变化' 13 $sub 'middle'
        Txt 925 $Y '本次目标' 13 $sub 'middle'
        Txt 1138 $Y '结果' 13 $sub 'middle'
    }
    else {
        Txt 48 $Y '指标' 14 $sub
        Txt 593 $Y $Model.BeforeLabel 14 $sub 'middle'
        Txt 823 $Y $Model.AfterLabel 14 $sub 'middle'
        Txt 1085 $Y '变化' 14 $sub 'middle'
    }
    $edge = if ($Mobile) { 390 } else { 1280 }
    $edge -= $margin
    Line $margin ($Y + 11) $edge ($Y + 11) $grid
}
function Draw-Row($Model, $Metric, [double]$Y, [bool]$Mobile) {
    $hasGoals = $Model.Goals.Count -gt 0
    $layout = $Metric.Layout
    $beforeColor = '#aebdca'
    $afterColor = '#f0f5fa'
    $changeColor = '#d5dfe8'
    $sub = '#9fb1c1'
    $grid = '#263541'
    $statusColor = Status-Color $Metric.RowStatus
    $goalStatuses = (@($Metric.GoalResults | ForEach-Object { $_.Status }) -join ',')
    $beforeRaw = if ($Metric.Before.Status -ceq 'valid') { Num ([decimal]$Metric.Before.Value) } else { '' }
    $afterRaw = if ($Metric.After.Status -ceq 'valid' -and $Model.Overall -ne 'interrupted') { Num ([decimal]$Metric.After.Value) } else { '' }
    $changeRaw = if ($layout.ChangeLines.Count -gt 0 -and $layout.ChangeLines[0] -cne '—') { $layout.ChangeLines[0] } else { '' }
    Add-Svg "<g data-row='1' data-metric='$($Metric.Key)' data-row-status='$($Metric.RowStatus)' data-before='$beforeRaw' data-after='$afterRaw' data-change='$(Escape-Text $changeRaw)' data-goal-statuses='$goalStatuses'>"
    if ($Mobile) {
        $metricX = 18; $beforeX = 165; $afterX = 235; $changeX = 316
        $lineY = $Y + 24
        for ($i=0; $i -lt $layout.MetricLines.Count; $i++) { Txt $metricX ($lineY + 17*$i) $layout.MetricLines[$i] 13 $afterColor start 700 108 }
        for ($i=0; $i -lt $layout.BeforeLines.Count; $i++) { Txt-Fitted $beforeX ($lineY + 17*$i) $layout.BeforeLines[$i] 13 $beforeColor 'middle' 400 62 }
        for ($i=0; $i -lt $layout.AfterLines.Count; $i++) { Txt-Fitted $afterX ($lineY + 17*$i) $layout.AfterLines[$i] 13 $afterColor 'middle' 700 62 }
        for ($i=0; $i -lt $layout.ChangeLines.Count; $i++) { Txt-Fitted $changeX ($lineY + 17*$i) $layout.ChangeLines[$i] 13 $changeColor 'middle' 700 84 }
        if ($hasGoals) {
            $goalY = $lineY + [math]::Max(1, [math]::Max($layout.MetricLines.Count, [math]::Max($layout.BeforeLines.Count, [math]::Max($layout.AfterLines.Count, $layout.ChangeLines.Count)))) * 17 + 3
            for ($i=0; $i -lt $layout.GoalLines.Count; $i++) { Txt 18 ($goalY + 16*$i) $layout.GoalLines[$i] 11 $sub start 400 224 }
            for ($i=0; $i -lt $layout.ResultLines.Count; $i++) { Txt 372 ($goalY + 16*$i) $layout.ResultLines[$i] 12 $statusColor 'end' 700 104 }
        }
    }
    elseif ($hasGoals) {
        $lineY = $Y + 24
        for ($i=0; $i -lt $layout.MetricLines.Count; $i++) { Txt 48 ($lineY + 19*$i) $layout.MetricLines[$i] 14 $afterColor start 700 300 }
        for ($i=0; $i -lt $layout.BeforeLines.Count; $i++) { Txt 448 ($lineY + 19*$i) $layout.BeforeLines[$i] 14 $beforeColor 'middle' 400 126 }
        for ($i=0; $i -lt $layout.AfterLines.Count; $i++) { Txt 578 ($lineY + 19*$i) $layout.AfterLines[$i] 14 $afterColor 'middle' 700 126 }
        for ($i=0; $i -lt $layout.ChangeLines.Count; $i++) { Txt 733 ($lineY + 19*$i) $layout.ChangeLines[$i] 14 $changeColor 'middle' 700 156 }
        for ($i=0; $i -lt $layout.GoalLines.Count; $i++) { Txt 818 ($lineY + 19*$i) $layout.GoalLines[$i] 13 $sub start 400 208 }
        for ($i=0; $i -lt $layout.ResultLines.Count; $i++) { Txt 1232 ($lineY + 19*$i) $layout.ResultLines[$i] 13 $statusColor 'end' 700 180 }
    }
    else {
        $lineY = $Y + 27
        for ($i=0; $i -lt $layout.MetricLines.Count; $i++) { Txt 48 ($lineY + 19*$i) $layout.MetricLines[$i] 15 $afterColor start 400 410 }
        for ($i=0; $i -lt $layout.BeforeLines.Count; $i++) { Txt 593 ($lineY + 19*$i) $layout.BeforeLines[$i] 15 $beforeColor 'middle' 400 210 }
        for ($i=0; $i -lt $layout.AfterLines.Count; $i++) { Txt 823 ($lineY + 19*$i) $layout.AfterLines[$i] 15 $afterColor 'middle' 700 210 }
        for ($i=0; $i -lt $layout.ChangeLines.Count; $i++) { Txt 1085 ($lineY + 19*$i) $layout.ChangeLines[$i] 15 $changeColor 'middle' 700 274 }
    }
    for ($goalIndex = 0; $goalIndex -lt $Metric.GoalResults.Count; $goalIndex++) {
        $goalResult = $Metric.GoalResults[$goalIndex]
        $actual = if ($null -eq $goalResult.Actual) { '' } else { Num ([decimal]$goalResult.Actual) }
        Add-Svg "<g data-goal-result='1' data-goal='$($goalResult.Id)' data-metric='$($Metric.Key)' data-measure='$($goalResult.Measure)' data-op='$(Escape-Text $goalResult.Op)' data-target='$(Num ([decimal]$goalResult.Target))' data-actual='$actual' data-status='$($goalResult.Status)'/>"
    }
    $rowMargin = if ($Mobile) { 18 } else { 48 }
    $rowEdge = if ($Mobile) { 390 } else { 1280 }
    $rowEdge -= $rowMargin
    Line $rowMargin ($Y + $layout.Height) $rowEdge ($Y + $layout.Height) $grid
    Add-Svg '</g>'
}
function Next-Step-Height($NextStep, [bool]$Mobile) {
    if ($null -eq $NextStep) { return 0 }
    $body = @(Wrap-By-Width $NextStep.Body 16 $(if ($Mobile) { 312 } else { 1090 }))
    $note = @(if ($NextStep.Note.Length) { Wrap-By-Width $NextStep.Note 12 $(if ($Mobile) { 312 } else { 1090 }) })
    return 42 + $body.Count * 21 + $(if ($note.Count) { 8 + $note.Count * 16 } else { 0 }) + 16
}
function Draw-Next-Step($NextStep, [double]$Y, [bool]$Mobile) {
    if ($null -eq $NextStep) { return }
    $margin = if ($Mobile) { 18 } else { 48 }
    $width = if ($Mobile) { 390 } else { 1280 }
    $height = Next-Step-Height $NextStep $Mobile
    Rect $margin $Y ($width - 2 * $margin) $height '#17232d' " data-next-step='1'"
    Txt ($margin + 18) ($Y + 23) $NextStep.Heading 12 '#8fb7d9' start 700
    $bodyLines = @(Wrap-By-Width $NextStep.Body 16 ($width - 2 * $margin - 36))
    $lineY = $Y + 48
    foreach ($line in $bodyLines) { Txt ($margin + 18) $lineY $line 16 '#f0f5fa' start 700; $lineY += 21 }
    if ($NextStep.Note.Length) {
        $lineY += 3
        foreach ($line in @(Wrap-By-Width $NextStep.Note 12 ($width - 2 * $margin - 36))) {
            Txt ($margin + 18) $lineY $line 12 '#9fb1c1' start 400; $lineY += 16
        }
    }
}
function Draw-Page($Model, $Page, [double]$PageY, [int]$PageCount, [bool]$Mobile, [bool]$LastPage) {
    $width = if ($Mobile) { 390 } else { 1280 }
    $margin = if ($Mobile) { 18 } else { 48 }
    $accent = Overall-Accent $Model.Overall
    $white = '#f0f5fa'; $sub = '#9fb1c1'; $grid = '#263541'
    $hero = Get-Hero-Layout $Model $Mobile
    $nextHeight = if ($LastPage) { Next-Step-Height $Model.NextStep $Mobile } else { 0 }
    $pageHeight = $Page.Height + $(if ($nextHeight) { $nextHeight + 16 } else { 0 })
    Add-Svg "<g data-page='$($Page.Index)' transform='translate(0 $PageY)'>"
    Rect 0 0 $width $pageHeight '#10171e'
    if ($Page.Index -eq 1) {
        if ($Mobile) {
            Txt 18 26 'PCHW   /   单轮目标' 11 '#ffba7c' start 700
            Txt 372 26 "$($Model.Source) · $($Model.Workload)" 10 $sub 'end' 400 170
            Rect 18 $hero.AccentY 3 ([math]::Max(58, $hero.AccentHeight)) $accent
            for ($lineIndex = 0; $lineIndex -lt $hero.TitleLines.Count; $lineIndex++) {
                Txt 30 ($hero.TitleBase + $hero.TitleStep * $lineIndex) $hero.TitleLines[$lineIndex] 23 $white start 700 342
            }
            for ($lineIndex = 0; $lineIndex -lt $hero.LeadLines.Count; $lineIndex++) {
                Txt 30 ($hero.LeadStart + $hero.LeadStep * $lineIndex) $hero.LeadLines[$lineIndex] 12 $sub start 400 342
            }
            Draw-Table-Header $Model $hero.HeaderY $true
        }
        else {
            Txt 48 29 'PCHW   /   单轮目标' 12 '#ffba7c' start 700
            Txt 1232 29 "$($Model.Source) · $($Model.Workload)" 11 $sub 'end' 400 360
            Rect 48 $hero.AccentY 3 ([math]::Max(58, $hero.AccentHeight)) $accent
            for ($lineIndex = 0; $lineIndex -lt $hero.TitleLines.Count; $lineIndex++) {
                Txt 64 ($hero.TitleBase + $hero.TitleStep * $lineIndex) $hero.TitleLines[$lineIndex] 30 $white start 700 1140
            }
            for ($lineIndex = 0; $lineIndex -lt $hero.LeadLines.Count; $lineIndex++) {
                Txt 64 ($hero.LeadStart + $hero.LeadStep * $lineIndex) $hero.LeadLines[$lineIndex] 14 $sub start 400 1140
            }
            Draw-Table-Header $Model $hero.HeaderY $false
        }
    }
    else {
        Txt $margin 29 'PCHW   /   单轮目标' 11 '#ffba7c' start 700
        Txt ($width - $margin) 29 "$($Model.Source) · $($Model.Workload)" 10 $sub 'end' 400 220
        Txt $margin 61 '单轮目标达成 · 续页' $(if ($Mobile) { 21 } else { 24 }) $white start 700
        Draw-Table-Header $Model $(if ($Mobile) { 100 } else { 100 }) $Mobile
    }
    $y = $Page.RowStart
    foreach ($metric in $Page.Pairs) {
        Draw-Row $Model $metric $y $Mobile
        $y += $metric.Layout.Height
    }
    if ($LastPage -and $null -ne $Model.NextStep) {
        Draw-Next-Step $Model.NextStep ($Page.Height + 8) $Mobile
    }
    Add-Svg '</g>'
}
function Draw-Svg($Model, [bool]$Mobile) {
    $pages = @(Prepare-Layout $Model $Mobile)
    $footerHeight = if ($Mobile) { 86 } else { 72 }
    $totalHeight = $footerHeight
    for ($i=0; $i -lt $pages.Count; $i++) {
        $last = $i -eq ($pages.Count - 1)
        $totalHeight += $pages[$i].Height
        if ($last -and $null -ne $Model.NextStep) { $totalHeight += (Next-Step-Height $Model.NextStep $Mobile) + 16 }
    }
    Require ($totalHeight -le 32760)
    $script:svg = [Text.StringBuilder]::new()
    $font = 'Microsoft YaHei, Noto Sans CJK SC, sans-serif'
    Add-Svg "<svg xmlns='http://www.w3.org/2000/svg' width='$(if ($Mobile) { 390 } else { 1280 })' height='$totalHeight' viewBox='0 0 $(if ($Mobile) { 390 } else { 1280 }) $totalHeight' data-single-goal-version='1' data-render-revision='2' data-source-sha256='$($script:digest)' data-layout='$(if ($Mobile) { 'Mobile' } else { 'Desktop' })' data-overall='$($Model.Overall)' data-computed-overall='$($Model.Overall)' data-core-title='$(Escape-Text $Model.Title)' data-narrative-state='$($Model.NarrativeState)' data-goal-count='$($Model.Goals.Count)' data-page-count='$($pages.Count)' font-family='$font'>"
    Add-Svg '<title>单轮目标达成</title>'
    Add-Svg '<desc>按十进制原值判断用户目标，并分别显示调整前后数值、变化、目标和结果。</desc>'
    $pageY = 0
    for ($i=0; $i -lt $pages.Count; $i++) {
        $last = $i -eq ($pages.Count - 1)
        Draw-Page $Model $pages[$i] $pageY $pages.Count $Mobile $last
        $pageY += $pages[$i].Height
        if ($last -and $null -ne $Model.NextStep) { $pageY += (Next-Step-Height $Model.NextStep $Mobile) + 16 }
    }
    $width = if ($Mobile) { 390 } else { 1280 }; $margin = if ($Mobile) { 18 } else { 48 }
    Rect 0 $pageY $width $footerHeight '#10171e'
    Line $margin $pageY ($width - $margin) $pageY '#263541'
    $notes = @(
        '颜色跟随目标判断：青=达到，铜=未达到或中断，蓝灰=未知或参考。',
        '差值按 B−A 计算；先以未舍入十进制值判断，再格式化显示。',
        '本轮短测或达标不能证明长期稳定，也不能替代写入前的安全确认。'
    )
    $noteY = $pageY + 22
    foreach ($note in $notes) {
        foreach ($line in @(Wrap-By-Width $note 10 $(if ($Mobile) { 354 } else { 1184 }))) {
            Txt $margin $noteY $line 10 '#738594' start 400; $noteY += 15
        }
    }
    Add-Svg '</svg>'
    return $script:svg.ToString()
}

# In-process bridge: data only. Do not accept paths, query flags or any write option.
if ($PSBoundParameters.ContainsKey('PreparedSummaryBytes')) {
    try {
        Require ($SummaryOnly -and $PSBoundParameters.Count -eq 2)
        Require ($null -ne $PreparedSummaryBytes -and $PreparedSummaryBytes.Length -gt 0 -and $PreparedSummaryBytes.Length -le 8192)
        $prepared = Parse-Input (Parse-Json $PreparedSummaryBytes)
        return (ConvertTo-SingleGoalSummary $prepared)
    } catch { throw 'Prepared summary rejected.' }
}

try {
    . (Join-Path $PSScriptRoot 'local-path-safety.ps1')
    if ($SummaryOnly) {
        Require (-not [string]::IsNullOrWhiteSpace($Path))
        Require (!$PSBoundParameters.ContainsKey('OutputPath'))
        Require (!$PSBoundParameters.ContainsKey('Layout'))
        Require ((Get-Location).Provider.Name -eq 'FileSystem')
        Require ($Path -notmatch '(?:\A|[\\/])(?:con|prn|aux|nul|com[0-9]|lpt[0-9]) *(?:\.|[\\/]|\z)')
        Require ($Path -notmatch '\A[\\/]{2}|:(?![\\/])|[\x00-\x1f]' -and
            $Path.Substring([math]::Min(2, $Path.Length)) -notmatch ':')
        Require ($Path -match '\.json\z')
        Require ($Path -notmatch '[\\/]\.{2}[\\/]' -and $Path -notmatch '\A\.\.[\\/]')
        $target = $null
    }
    else {
        Require ($Layout -cin @('Desktop', 'Mobile') -and (Get-Location).Provider.Name -eq 'FileSystem')
        foreach ($entry in @($Path, $OutputPath)) {
            Require ($entry -notmatch '(?:\A|[\\/])(?:con|prn|aux|nul|com[0-9]|lpt[0-9]) *(?:\.|[\\/]|\z)')
            Require ($entry -notmatch '\A[\\/]{2}|:(?![\\/])|[\x00-\x1f]' -and
                $entry.Substring([math]::Min(2, $entry.Length)) -notmatch ':')
        }
        Require ($Path -match '\.json\z' -and $OutputPath -match '\.svg\z')
        Require ($Path -notmatch '[\\/]\.{2}[\\/]' -and $OutputPath -notmatch '[\\/]\.{2}[\\/]')
        $target = Resolve-LocalOutputFilePath -Path $OutputPath
    }
    $bytes = Read-TableBytes $Path
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $script:digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
    $root = Parse-Json $bytes
    $model = Parse-Input $root
    if ($SummaryOnly) {
        $summary = ConvertTo-SingleGoalSummary $model
        $json = $summary | ConvertTo-Json -Compress -Depth 8
        $utf8NoBom = [Text.UTF8Encoding]::new($false)
        [Console]::OutputEncoding = $utf8NoBom
        $OutputEncoding = $utf8NoBom
        [Console]::Out.WriteLine($json)
    }
    else {
        $svgo = Draw-Svg $model ($Layout -ceq 'Mobile')
        $null = [xml]$svgo
        [void](Write-LocalOutputFile -Path $target -Content $svgo)
    }
}
catch {
    if ($SummaryOnly) {
        [Console]::Error.WriteLine('Single-goal summary rejected. Check local path and prepared input.')
    }
    else {
        [Console]::Error.WriteLine('Single-goal result rejected. Check local paths, prepared input and layout.')
    }
    exit 2
}
