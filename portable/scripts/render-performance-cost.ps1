#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Path,
    [string]$OutputPath,
    [string]$Layout = 'Desktop',
    [switch]$SummaryOnly,
    [switch]$Simulated
)

# performance-cost-v1 is a de-identified, explicitly prepared evidence table.
# It never reads a raw log or invents missing values.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:inv = [Globalization.CultureInfo]::InvariantCulture
$script:coreConditionKeys = @(
    'device', 'workload', 'window', 'resolution', 'quality',
    'upscaling', 'frameGeneration', 'metricDefinition', 'powerDefinition'
)

function Require([bool]$Ok) {
    if (!$Ok) { throw 'Invalid performance-cost input' }
}
function Has-Property($Object, [string]$Name) {
    return ($null -ne $Object -and
        $null -ne $Object.PSObject.Properties[$Name])
}
function Optional($Object, [string]$Name, $Default = $null) {
    if (Has-Property $Object $Name) { return $Object.$Name }
    return $Default
}
function Assert-Text([string]$Value, [int]$Maximum, [switch]$AllowEmpty) {
    Require ($null -ne $Value)
    if (!$AllowEmpty) { Require ($Value.Length -gt 0) }
    Require ($Value.Length -le $Maximum)
    Require ($Value.Trim() -ceq $Value)
    Require ($Value -notmatch '[\x00-\x1f\uD800-\uDFFF\uFFFE\uFFFF]')
}
function Read-LocalBytes([string]$File) {
    $filePath = Assert-LocalReadFilePath -Path $File
    $item = Get-Item -LiteralPath $filePath -Force
    Require (([int]$item.Attributes -band 0x441400) -eq 0)
    $stream = [IO.File]::Open($filePath, 'Open', 'Read', 'Read')
    try {
        Require ($stream.Length -gt 0 -and $stream.Length -le 1048576)
        $buffer = [byte[]]::new([int]$stream.Length)
        $position = 0
        while ($position -lt $buffer.Length) {
            $count = $stream.Read($buffer, $position, $buffer.Length - $position)
            Require ($count -gt 0)
            $position += $count
        }
        Require ($stream.ReadByte() -eq -1)
        return ,$buffer
    }
    finally { $stream.Dispose() }
}
function Parse-JsonBytes([byte[]]$Bytes) {
    $text = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes)
    if ($text[0] -eq [char]0xfeff) { $text = $text.Substring(1) }
    return ($text | ConvertFrom-Json)
}

# All numeric evidence is represented as an exact BigInteger rational. Input
# values have at most nine fractional digits; means and ratios remain rational
# until an explicitly requested display or geometry conversion.
function Get-Abs-Big([Numerics.BigInteger]$Value) {
    if ($Value -lt 0) { return -$Value }
    return $Value
}
function Get-Gcd-Big([Numerics.BigInteger]$A, [Numerics.BigInteger]$B) {
    $left = Get-Abs-Big $A
    $right = Get-Abs-Big $B
    while ($right -ne 0) {
        $remainder = $left % $right
        $left = $right
        $right = $remainder
    }
    return $left
}
function New-Rat([Numerics.BigInteger]$Numerator, [Numerics.BigInteger]$Denominator = 1) {
    Require ($Denominator -ne 0)
    if ($Denominator -lt 0) {
        $Numerator = -$Numerator
        $Denominator = -$Denominator
    }
    if ($Numerator -eq 0) {
        return [pscustomobject]@{ N = [Numerics.BigInteger]0; D = [Numerics.BigInteger]1 }
    }
    $gcd = Get-Gcd-Big $Numerator $Denominator
    return [pscustomobject]@{
        N = [Numerics.BigInteger]($Numerator / $gcd)
        D = [Numerics.BigInteger]($Denominator / $gcd)
    }
}
function Get-Pow10([int]$Exponent) {
    $size = [Numerics.BigInteger]1
    for ($i = 0; $i -lt [math]::Abs($Exponent); $i++) { $size *= 10 }
    if ($Exponent -ge 0) { return $size }
    return [pscustomobject]@{ N = [Numerics.BigInteger]1; D = [Numerics.BigInteger]$size }
}
function Get-Pow10Big([int]$Exponent) {
    $value = [Numerics.BigInteger]1
    for ($i = 0; $i -lt $Exponent; $i++) { $value *= 10 }
    return $value
}
function Get-Pow10Rat([int]$Exponent) {
    if ($Exponent -ge 0) { return (New-Rat (Get-Pow10Big $Exponent) 1) }
    return (New-Rat 1 (Get-Pow10Big (-$Exponent)))
}
function Add-Rat($Left, $Right) {
    return (New-Rat ($Left.N * $Right.D + $Right.N * $Left.D) ($Left.D * $Right.D))
}
function Sub-Rat($Left, $Right) {
    return (New-Rat ($Left.N * $Right.D - $Right.N * $Left.D) ($Left.D * $Right.D))
}
function Mul-Rat($Left, $Right) {
    return (New-Rat ($Left.N * $Right.N) ($Left.D * $Right.D))
}
function Div-Rat($Left, $Right) {
    Require ($Right.N -ne 0)
    return (New-Rat ($Left.N * $Right.D) ($Left.D * $Right.N))
}
function Neg-Rat($Value) { return (New-Rat (-$Value.N) $Value.D) }
function Abs-Rat($Value) { return (New-Rat (Get-Abs-Big $Value.N) $Value.D) }
function Compare-Rat($Left, $Right) {
    return (($Left.N * $Right.D).CompareTo($Right.N * $Left.D))
}
function Test-RatZero($Value) { return ($Value.N -eq 0) }
function Get-Max-Rat($Left, $Right) {
    if ((Compare-Rat $Left $Right) -ge 0) { return $Left }
    return $Right
}
function Get-Min-Rat($Left, $Right) {
    if ((Compare-Rat $Left $Right) -le 0) { return $Left }
    return $Right
}
function Floor-Div-Big([Numerics.BigInteger]$Numerator, [Numerics.BigInteger]$Denominator) {
    Require ($Denominator -gt 0)
    $quotient = $Numerator / $Denominator
    $remainder = $Numerator % $Denominator
    if ($remainder -ne 0 -and $Numerator -lt 0) { $quotient = $quotient - 1 }
    return $quotient
}
function Ceil-Div-Big([Numerics.BigInteger]$Numerator, [Numerics.BigInteger]$Denominator) {
    Require ($Denominator -gt 0)
    $quotient = $Numerator / $Denominator
    $remainder = $Numerator % $Denominator
    if ($remainder -ne 0 -and $Numerator -gt 0) { $quotient = $quotient + 1 }
    return $quotient
}
function Get-Rounded-Big([Numerics.BigInteger]$Numerator, [Numerics.BigInteger]$Denominator) {
    Require ($Denominator -gt 0)
    $negative = ($Numerator -lt 0)
    $absolute = Get-Abs-Big $Numerator
    $quotient = $absolute / $Denominator
    $remainder = $absolute % $Denominator
    $twice = $remainder * 2
    if ($twice -gt $Denominator -or
        ($twice -eq $Denominator -and (($quotient % 2) -ne 0))) {
        $quotient = $quotient + 1
    }
    if ($negative) { return -$quotient }
    return $quotient
}
function Parse-Decimal-Rat($Value) {
    Require ($Value -is [string])
    Require ($Value -cmatch '\A-?(?:0|[1-9][0-9]{0,11})(?:\.[0-9]{1,9})?\z')
    $negative = $Value.StartsWith('-')
    $unsigned = if ($negative) { $Value.Substring(1) } else { $Value }
    $parts = $unsigned.Split('.')
    $scale = if ($parts.Length -eq 2) { $parts[1].Length } else { 0 }
    $digits = $parts[0] + $(if ($parts.Length -eq 2) { $parts[1] } else { '' })
    $numerator = [Numerics.BigInteger]::Parse($digits, $script:inv)
    if ($negative) { $numerator = -$numerator }
    Require ($numerator -ne 0 -or !$negative)
    return (New-Rat $numerator (Get-Pow10Big $scale))
}
function Test-Terminating-Rational($Value) {
    $denominator = $Value.D
    $twos = 0
    $fives = 0
    while (($denominator % 2) -eq 0) {
        $denominator /= 2
        $twos++
    }
    while (($denominator % 5) -eq 0) {
        $denominator /= 5
        $fives++
    }
    if ($denominator -ne 1) { return -1 }
    return [math]::Max($twos, $fives)
}
function Format-RatFixed($Value, [int]$Places) {
    Require ($Places -ge 0 -and $Places -le 40)
    $negative = ($Value.N -lt 0)
    $scaledNumerator = (Get-Abs-Big $Value.N) * (Get-Pow10Big $Places)
    $rounded = Get-Rounded-Big $scaledNumerator $Value.D
    if ($rounded -eq 0) { $negative = $false }
    $digits = $rounded.ToString($script:inv)
    if ($Places -eq 0) {
        if ($negative) { return '-' + $digits }
        return $digits
    }
    if ($digits.Length -le $Places) {
        $digits = ('0' * ($Places + 1 - $digits.Length)) + $digits
    }
    $whole = $digits.Substring(0, $digits.Length - $Places)
    $fraction = $digits.Substring($digits.Length - $Places)
    $result = $whole + '.' + $fraction
    if ($negative) { return '-' + $result }
    return $result
}
function Remove-FractionZeros([string]$Value) {
    if ($Value.Contains('.')) {
        $Value = $Value.TrimEnd('0').TrimEnd('.')
    }
    if ($Value -ceq '-0') { return '0' }
    return $Value
}
function Format-Rat($Value, [int]$FallbackPlaces = 9, [switch]$FixedPlaces) {
    $places = Test-Terminating-Rational $Value
    if ($places -lt 0) {
        $places = $FallbackPlaces
        if (!$FixedPlaces -and !(Test-RatZero $Value)) {
            while ($places -lt 24) {
                $candidate = [decimal]::Parse((Format-RatFixed $Value $places), $script:inv)
                if ($candidate -ne 0) { break }
                $places++
            }
        }
    }
    $text = Format-RatFixed $Value $places
    if ($FixedPlaces) { return $text }
    return (Remove-FractionZeros $text)
}
function Get-Magnitude-Exponent($Value) {
    $absolute = Abs-Rat $Value
    Require (!$absolute.N.IsZero)
    $exponent = $absolute.N.ToString($script:inv).Length -
        $absolute.D.ToString($script:inv).Length
    while ((Compare-Rat $absolute (Get-Pow10Rat $exponent)) -lt 0) { $exponent-- }
    while ((Compare-Rat $absolute (Get-Pow10Rat ($exponent + 1))) -ge 0) { $exponent++ }
    return $exponent
}
function Format-RatScientific($Value, [int]$SignificantDigits) {
    Require (!$Value.N.IsZero)
    $exponent = Get-Magnitude-Exponent $Value
    $shift = $SignificantDigits - 1 - $exponent
    if ($shift -ge 0) {
        $scaled = New-Rat ($Value.N * (Get-Pow10Big $shift)) $Value.D
    }
    else {
        $scaled = New-Rat $Value.N ($Value.D * (Get-Pow10Big (-$shift)))
    }
    $rounded = Get-Rounded-Big $scaled.N $scaled.D
    $limit = Get-Pow10Big $SignificantDigits
    if ($rounded -ge $limit) {
        $rounded = $rounded / 10
        $exponent++
    }
    if ($rounded -lt 0) {
        $sign = '-'
        $rounded = -$rounded
    }
    else { $sign = '' }
    $digits = $rounded.ToString($script:inv)
    if ($digits.Length -lt $SignificantDigits) {
        $digits = ('0' * ($SignificantDigits - $digits.Length)) + $digits
    }
    $fraction = $digits.Substring(1).TrimEnd('0')
    $mantissa = $digits.Substring(0, 1)
    if ($fraction.Length) { $mantissa += '.' + $fraction }
    $exponentSign = if ($exponent -ge 0) { '+' } else { '' }
    return $sign + $mantissa + 'E' + $exponentSign + $exponent.ToString($script:inv)
}
function Format-Exact([decimal]$Unused) { throw 'Not used' }
function Convert-RatToDouble($Value) {
    return ([double]$Value.N / [double]$Value.D)
}

function Parse-Configuration($Object, [int]$Index) {
    Require ($null -ne $Object)
    $id = [string](Optional $Object 'id' '')
    $label = [string](Optional $Object 'label' $id)
    Require ($id -cmatch '\A[A-Za-z0-9\u4e00-\u9fff][A-Za-z0-9\u4e00-\u9fff_.-]{0,31}\z')
    Assert-Text $label 120
    $conditions = Optional $Object 'conditions' $null
    Require ($null -ne $conditions)
    $parsedConditions = [ordered]@{}
    foreach ($key in $script:coreConditionKeys) {
        $value = [string](Optional $conditions $key '')
        Assert-Text $value 160
        $parsedConditions[$key] = $value
    }
    $temperatureDefinition = [string](Optional $Object 'temperatureDefinition' '')
    Assert-Text $temperatureDefinition 160
    return [pscustomobject]@{
        Index = $Index
        Id = $id
        Label = $label
        Conditions = [pscustomobject]$parsedConditions
        TemperatureDefinition = $temperatureDefinition
    }
}
function Parse-Cell($Object, [string]$Name, [string]$Context) {
    Require ($null -ne $Object)
    $state = [string](Optional $Object 'status' '')
    Require ($state -cin @('valid', 'missing', 'invalid'))
    $reason = [string](Optional $Object 'reason' '')
    Assert-Text $reason 240 -AllowEmpty
    $value = Optional $Object 'value' $null
    $raw = $null
    if ($state -ceq 'valid') {
        Require ($null -ne $value)
        $raw = [string]$value
        $parsed = Parse-Decimal-Rat $raw
        return [pscustomobject]@{
            Status = $state; Value = $parsed; Raw = $raw; Reason = $reason
        }
    }
    if ($null -ne $value) {
        $raw = [string]$value
        $parsed = Parse-Decimal-Rat $raw
        # A failed record may retain a reported value; it is never adopted.
        return [pscustomobject]@{
            Status = $state; Value = $parsed; Raw = $raw; Reason = $reason
        }
    }
    return [pscustomobject]@{
        Status = $state; Value = $null; Raw = $null; Reason = $reason
    }
}
function Parse-Record($Object, [int]$Index, $ConfigurationMap, [System.Collections.Generic.List[object]]$Records) {
    Require ($null -ne $Object)
    $id = [string](Optional $Object 'id' "record-$($Index + 1)")
    Assert-Text $id 64
    $configuration = [string](Optional $Object 'configuration' '')
    Require ($ConfigurationMap.ContainsKey($configuration))
    $kind = [string](Optional $Object 'kind' '')
    Require ($kind -cin @('round', 'summary'))
    $state = [string](Optional $Object 'state' '')
    Require ($state -cin @('completed', 'failed', 'invalid', 'missing'))
    $source = [string](Optional $Object 'source' '')
    $window = [string](Optional $Object 'window' '')
    Assert-Text $source 120 -AllowEmpty
    Assert-Text $window 120 -AllowEmpty
    if ($kind -ceq 'summary') {
        Require ($source.Length -gt 0 -and $window.Length -gt 0)
    }
    $reason = [string](Optional $Object 'reason' '')
    Assert-Text $reason 240 -AllowEmpty
    if ($state -cin @('failed', 'invalid', 'missing')) {
        Require ($reason.Length -gt 0)
    }
    $metric = Parse-Cell (Optional $Object 'metric' $null) 'metric' $id
    $power = Parse-Cell (Optional $Object 'power' $null) 'power' $id
    $temperature = Parse-Cell (Optional $Object 'temperature' $null) 'temperature' $id
    foreach ($cell in @($metric, $power, $temperature)) {
        if ($cell.Status -cin @('missing', 'invalid')) {
            Require ($cell.Reason.Length -gt 0)
        }
    }
    $record = [pscustomobject]@{
        Id = $id
        Configuration = $configuration
        Kind = $kind
        State = $state
        Source = $source
        Window = $window
        Reason = $reason
        Metric = $metric
        Power = $power
        Temperature = $temperature
    }
    $Records.Add($record)
}
function Parse-PerformanceInput($Root, [bool]$SimulatedAttestation) {
    Require ($null -ne $Root)
    Require ([string](Optional $Root 'schemaVersion' '') -ceq 'performance-cost-v1')
    $source = [string](Optional $Root 'source' '')
    Assert-Text $source 120
    $declaredSimulated = Optional $Root 'simulated' $false
    Require ($declaredSimulated -is [bool])
    if ($SimulatedAttestation) { Require $declaredSimulated }
    else { Require (!$declaredSimulated) }

    $metricObject = Optional $Root 'metric' $null
    Require ($null -ne $metricObject)
    $metricLabel = [string](Optional $metricObject 'label' '')
    $metricUnit = [string](Optional $metricObject 'unit' '')
    Assert-Text $metricLabel 80
    Assert-Text $metricUnit 24
    $metricRatio = Optional $metricObject 'ratio' $null
    Require ($metricRatio -is [bool])
    $metric = [pscustomobject]@{ Label = $metricLabel; Unit = $metricUnit; Ratio = [bool]$metricRatio }

    $powerObject = Optional $Root 'power' $null
    Require ($null -ne $powerObject)
    $powerLabel = [string](Optional $powerObject 'label' '')
    Assert-Text $powerLabel 80
    Require ([string](Optional $powerObject 'unit' '') -ceq 'W')
    $power = [pscustomobject]@{ Label = $powerLabel; Unit = 'W' }

    $temperatureObject = Optional $Root 'temperature' $null
    Require ($null -ne $temperatureObject)
    $temperatureLabel = [string](Optional $temperatureObject 'label' '')
    Assert-Text $temperatureLabel 80
    Require ([string](Optional $temperatureObject 'unit' '') -ceq '°C')
    $temperature = [pscustomobject]@{ Label = $temperatureLabel; Unit = '°C' }

    $configurationArray = @(Optional $Root 'configurations' @())
    Require ($configurationArray.Count -ge 1 -and $configurationArray.Count -le 200)
    $configurationMap = [hashtable]::new([StringComparer]::Ordinal)
    $configurations = [Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $configurationArray.Count; $i++) {
        $configuration = Parse-Configuration $configurationArray[$i] $i
        Require (!$configurationMap.ContainsKey($configuration.Id))
        $configurationMap[$configuration.Id] = $configuration.Index
        $configurations.Add($configuration)
    }

    $reference = [string](Optional $Root 'reference' '')
    Assert-Text $reference 64
    Require ($reference -ceq 'highest' -or $configurationMap.ContainsKey($reference))
    $focusArray = @(Optional $Root 'focus' @())
    Require ($focusArray.Count -le $configurationArray.Count)
    $focus = [Collections.Generic.List[string]]::new()
    $focusSeen = [hashtable]::new([StringComparer]::Ordinal)
    foreach ($item in $focusArray) {
        $id = [string]$item
        Require ($configurationMap.ContainsKey($id) -and !$focusSeen.ContainsKey($id))
        $focusSeen[$id] = $true
        $focus.Add($id)
    }
    $orderObject = Optional $Root 'order' $null
    $order = [Collections.Generic.List[string]]::new()
    if ($null -ne $orderObject) {
        $orderSeen = [hashtable]::new([StringComparer]::Ordinal)
        foreach ($item in @($orderObject)) {
            $id = [string]$item
            Require ($configurationMap.ContainsKey($id) -and !$orderSeen.ContainsKey($id))
            $orderSeen[$id] = $true
            $order.Add($id)
        }
    }

    $recordMap = [hashtable]::new([StringComparer]::Ordinal)
    $records = [Collections.Generic.List[object]]::new()
    $recordArray = @(Optional $Root 'records' @())
    Require ($recordArray.Count -le 2000)
    for ($i = 0; $i -lt $recordArray.Count; $i++) {
        $before = $records.Count
        Parse-Record $recordArray[$i] $i $configurationMap $records
        $record = $records[$records.Count - 1]
        Require (!$recordMap.ContainsKey($record.Id))
        $recordMap[$record.Id] = $true
    }
    return [pscustomobject]@{
        Source = $source
        Simulated = [bool]$declaredSimulated
        Metric = $metric
        Power = $power
        Temperature = $temperature
        Configurations = $configurations
        ConfigurationMap = $configurationMap
        Records = $records
        ReferenceRequest = $reference
        Focus = $focus
        Order = $order
        OrderProvided = ($null -ne $orderObject)
    }
}

function Get-Mean-Rat($Items, [string]$Property) {
    Require ($Items.Count -gt 0)
    $sum = New-Rat 0 1
    foreach ($item in $Items) {
        $sum = Add-Rat $sum $item.$Property.Value
    }
    return (Div-Rat $sum (New-Rat $Items.Count 1))
}
function Get-Field-Display($Rounds, $Summaries, [string]$Property) {
    # Evidence precedence is unchanged, but each original field is summarized
    # independently for the source table. This value never opens a comparison.
    if ($Rounds.Count -gt 0) {
        $values = [Collections.Generic.List[object]]::new()
        foreach ($record in $Rounds) {
            $cell = $record.$Property
            if ($record.State -ceq 'completed' -and $cell.Status -ceq 'valid') {
                $values.Add($record)
            }
        }
        if ($values.Count -gt 0) {
            return [pscustomobject]@{
                Mean = (Get-Mean-Rat $values $Property)
                Count = $values.Count
                Total = $Rounds.Count
                Kind = 'round'
                Available = $true
            }
        }
        return [pscustomobject]@{
            Mean = $null; Count = 0; Total = $Rounds.Count
            Kind = 'round'; Available = $false
        }
    }
    if ($Summaries.Count -eq 1) {
        $record = $Summaries[0]
        $cell = $record.$Property
        if ($record.State -ceq 'completed' -and $cell.Status -ceq 'valid') {
            return [pscustomobject]@{
                Mean = $cell.Value; Count = 1; Total = 1
                Kind = 'summary'; Available = $true
            }
        }
        return [pscustomobject]@{
            Mean = $null; Count = 0; Total = 1
            Kind = 'summary'; Available = $false
        }
    }
    return [pscustomobject]@{
        Mean = $null; Count = 0; Total = $Summaries.Count
        Kind = 'none'; Available = $false
    }
}
function Get-Evidence($Configuration, [System.Collections.Generic.List[object]]$Records) {
    $owned = @($Records | Where-Object { $_.Configuration -ceq $Configuration.Id })
    $rounds = @($owned | Where-Object { $_.Kind -ceq 'round' })
    $summaries = @($owned | Where-Object { $_.Kind -ceq 'summary' })
    $failed = @($owned | Where-Object { $_.State -ceq 'failed' })
    $paired = [Collections.Generic.List[object]]::new()
    $summaryUsed = $false
    $blocked = ''
    if ($rounds.Count -gt 0) {
        foreach ($record in $rounds) {
            if ($record.State -ceq 'completed' -and
                $record.Metric.Status -ceq 'valid' -and
                $record.Power.Status -ceq 'valid') {
                $paired.Add($record)
            }
        }
        if ($paired.Count -eq 0) { $blocked = '逐轮没有同时有效的主指标与功耗' }
    }
    elseif ($summaries.Count -eq 1) {
        $record = $summaries[0]
        if ($record.State -ceq 'completed' -and
            $record.Metric.Status -ceq 'valid' -and
            $record.Power.Status -ceq 'valid') {
            $paired.Add($record)
            $summaryUsed = $true
        }
        else { $blocked = '摘要未同时提供有效的主指标与功耗' }
    }
    elseif ($summaries.Count -gt 1) {
        $blocked = '存在多条摘要，来源与窗口不能确定唯一共同值'
    }
    else { $blocked = '未提供观测' }

    $metricMean = $null
    $powerMean = $null
    $temperatureMean = $null
    $temperatureUsed = [Collections.Generic.List[object]]::new()
    if ($paired.Count -gt 0) {
        $metricMean = Get-Mean-Rat $paired 'Metric'
        $powerMean = Get-Mean-Rat $paired 'Power'
        foreach ($record in $paired) {
            if ($record.Temperature.Status -ceq 'valid') {
                $temperatureUsed.Add($record)
            }
        }
        if ($temperatureUsed.Count -gt 0) {
            $temperatureMean = Get-Mean-Rat $temperatureUsed 'Temperature'
        }
    }
    $kind = if ($summaryUsed) { 'summary' } elseif ($paired.Count -gt 0) { 'round' } else { 'none' }
    $note = if ($kind -eq 'round') {
        "逐轮 $($paired.Count) 项等权均值"
    }
    elseif ($kind -eq 'summary') {
        $summary = $paired[0]
        "单条摘要（$($summary.Source) / $($summary.Window)）；不是新增复测"
    }
    elseif ($blocked) { $blocked }
    else { '未提供观测' }
    if ($rounds.Count -gt 0 -and $summaries.Count -gt 0 -and $kind -ne 'summary') {
        $note += "；摘要 $($summaries.Count) 条未计入"
    }
    if ($failed.Count -gt 0) { $note += "；失败记录 $($failed.Count) 条" }
    $displayMetric = Get-Field-Display $rounds $summaries 'Metric'
    $displayPower = Get-Field-Display $rounds $summaries 'Power'
    $displayTemperature = Get-Field-Display $rounds $summaries 'Temperature'
    return [pscustomobject]@{
        Records = $owned
        Rounds = $rounds
        Summaries = $summaries
        Paired = $paired
        UsedKind = $kind
        SummaryUsed = $summaryUsed
        MetricMean = $metricMean
        PowerMean = $powerMean
        TemperatureMean = $temperatureMean
        TemperatureCoverage = $temperatureUsed.Count
        DisplayMetric = $displayMetric
        DisplayPower = $displayPower
        DisplayTemperature = $displayTemperature
        PairedCount = $paired.Count
        FailedCount = $failed.Count
        HasPoint = ($paired.Count -gt 0)
        GateOpen = ($paired.Count -gt 0 -and $failed.Count -eq 0)
        Note = $note
    }
}
function Get-Core-Condition-Issues($Points) {
    $issues = [Collections.Generic.List[string]]::new()
    $first = $Points[0].Configuration
    foreach ($key in $script:coreConditionKeys) {
        $value = [string]$first.Conditions.$key
        if ($value -match '\A(?:unknown|未知|待确认)\z') {
            $issues.Add("$key 待确认")
            continue
        }
        foreach ($point in $Points) {
            $other = [string]$point.Configuration.Conditions.$key
            if ($other -match '\A(?:unknown|未知|待确认)\z') {
                $issues.Add("$key 待确认")
                break
            }
            if ($other -cne $value) {
                $issues.Add("$key 不一致")
                break
            }
        }
    }
    return $issues.ToArray()
}
function Test-Temperature-Comparable($Left, $Right) {
    if ($null -eq $Left.Evidence.TemperatureMean -or
        $null -eq $Right.Evidence.TemperatureMean) { return $false }
    $leftDefinition = [string]$Left.Configuration.TemperatureDefinition
    $rightDefinition = [string]$Right.Configuration.TemperatureDefinition
    if ($leftDefinition -cne $rightDefinition) { return $false }
    return ($leftDefinition -notmatch '\A(?:unknown|未知|待确认)\z')
}
function Get-Ratio-Projection($Value) {
    if ($null -eq $Value) { return $null }
    return (Format-Rat $Value 12)
}
function Analyze-Performance($Model) {
    $evidence = @{}
    $evidencePoints = [Collections.Generic.List[object]]::new()
    foreach ($configuration in $Model.Configurations) {
        $value = Get-Evidence $configuration $Model.Records
        $evidence[$configuration.Id] = $value
        $evidencePoints.Add([pscustomobject]@{
            Configuration = $configuration
            Evidence = $value
        })
    }
    $gated = [Collections.Generic.List[object]]::new()
    foreach ($point in $evidencePoints) {
        if ($point.Evidence.GateOpen) { $gated.Add($point) }
    }
    $issues = [Collections.Generic.List[string]]::new()
    $mode = 'records'
    if ($gated.Count -ge 2) {
        $conditionIssues = @(Get-Core-Condition-Issues $gated)
        foreach ($issue in $conditionIssues) { $issues.Add($issue) }
        if ($conditionIssues.Count -eq 0) { $mode = 'compare' }
    }
    else { $issues.Add("仅有 $($gated.Count) 套配置同时具有有效主指标和平均功耗") }

    $highest = [Collections.Generic.List[string]]::new()
    $reference = $null
    $focusEntries = [Collections.Generic.List[object]]::new()
    $adjacent = [Collections.Generic.List[object]]::new()
    if ($mode -eq 'compare') {
        $maximum = $gated[0].Evidence.MetricMean
        foreach ($point in $gated) {
            if ((Compare-Rat $point.Evidence.MetricMean $maximum) -gt 0) {
                $maximum = $point.Evidence.MetricMean
            }
        }
        foreach ($point in $gated) {
            if ((Compare-Rat $point.Evidence.MetricMean $maximum) -eq 0) {
                $highest.Add($point.Configuration.Id)
            }
        }
        if ($Model.ReferenceRequest -ceq 'highest') {
            if ($highest.Count -eq 1) { $reference = $highest[0] }
        }
        else {
            foreach ($point in $gated) {
                if ($point.Configuration.Id -ceq $Model.ReferenceRequest) {
                    $reference = $point.Configuration.Id
                }
            }
        }
        if ($null -ne $reference) {
            $referencePoint = $gated | Where-Object { $_.Configuration.Id -ceq $reference } | Select-Object -First 1
            foreach ($id in $Model.Focus) {
                if ($id -ceq $reference) { continue }
                $candidate = $gated | Where-Object { $_.Configuration.Id -ceq $id } | Select-Object -First 1
                if ($null -eq $candidate) { continue }
                $metricDelta = Sub-Rat $candidate.Evidence.MetricMean $referencePoint.Evidence.MetricMean
                $powerDelta = Sub-Rat $candidate.Evidence.PowerMean $referencePoint.Evidence.PowerMean
                $temperatureDelta = $null
                if (Test-Temperature-Comparable $referencePoint $candidate) {
                    $temperatureDelta = Sub-Rat $candidate.Evidence.TemperatureMean $referencePoint.Evidence.TemperatureMean
                }
                $retention = $null
                if ($Model.Metric.Ratio -and
                    (Compare-Rat $referencePoint.Evidence.MetricMean (New-Rat 0 1)) -gt 0 -and
                    (Compare-Rat $candidate.Evidence.MetricMean (New-Rat 0 1)) -ge 0) {
                    $hundred = New-Rat 100 1
                    $retention = Div-Rat (Mul-Rat $hundred $candidate.Evidence.MetricMean) $referencePoint.Evidence.MetricMean
                }
                $powerSaving = $null
                if ((Compare-Rat $referencePoint.Evidence.PowerMean (New-Rat 0 1)) -gt 0) {
                    $hundred = New-Rat 100 1
                    $powerSaving = Div-Rat (Mul-Rat $hundred (Neg-Rat $powerDelta)) $referencePoint.Evidence.PowerMean
                }
                $focusEntries.Add([pscustomobject]@{
                    Reference = $referencePoint
                    Candidate = $candidate
                    MetricDelta = $metricDelta
                    PowerDelta = $powerDelta
                    TemperatureDelta = $temperatureDelta
                    Retention = $retention
                    PowerSaving = $powerSaving
                })
            }
        }
        if ($Model.OrderProvided -and $Model.Order.Count -ge 2) {
            for ($i = 0; $i -lt $Model.Order.Count - 1; $i++) {
                $fromId = $Model.Order[$i]
                $toId = $Model.Order[$i + 1]
                $from = $gated | Where-Object { $_.Configuration.Id -ceq $fromId } | Select-Object -First 1
                $to = $gated | Where-Object { $_.Configuration.Id -ceq $toId } | Select-Object -First 1
                if ($null -eq $from -or $null -eq $to) {
                    $adjacent.Add([pscustomobject]@{
                        From = $fromId; To = $toId; Valid = $false; Reason = '端点缺少可比的主指标与平均功耗或含失败记录'
                        MetricDelta = $null; PowerDelta = $null; TemperatureDelta = $null
                    })
                    continue
                }
                $temperatureDelta = $null
                if (Test-Temperature-Comparable $from $to) {
                    $temperatureDelta = Sub-Rat $to.Evidence.TemperatureMean $from.Evidence.TemperatureMean
                }
                $adjacent.Add([pscustomobject]@{
                    From = $fromId; To = $toId; Valid = $true; Reason = ''
                    MetricDelta = Sub-Rat $to.Evidence.MetricMean $from.Evidence.MetricMean
                    PowerDelta = Sub-Rat $to.Evidence.PowerMean $from.Evidence.PowerMean
                    TemperatureDelta = $temperatureDelta
                })
            }
        }
    }

    $projection = [ordered]@{ mode = $mode }
    if ($mode -eq 'compare') {
        $pointProjection = [ordered]@{}
        foreach ($point in $gated) {
            $temperatureValue = $null
            if ($null -ne $point.Evidence.TemperatureMean) {
                $temperatureValue = Format-Rat $point.Evidence.TemperatureMean 12
            }
            $pointProjection[$point.Configuration.Id] = @(
                (Format-Rat $point.Evidence.MetricMean 12),
                (Format-Rat $point.Evidence.PowerMean 12),
                $temperatureValue
            )
        }
        $highestProjection = @($highest.ToArray())
        $focusProjection = [ordered]@{}
        foreach ($entry in $focusEntries) {
            $focusProjection[$entry.Candidate.Configuration.Id] = @(
                (Format-Rat $entry.MetricDelta 12),
                (Format-Rat $entry.PowerDelta 12),
                $(if ($null -eq $entry.TemperatureDelta) { $null } else { Format-Rat $entry.TemperatureDelta 12 }),
                $(if ($null -eq $entry.Retention) { $null } else { Remove-FractionZeros (Format-RatFixed $entry.Retention 12) }),
                $(if ($null -eq $entry.PowerSaving) { $null } else { Remove-FractionZeros (Format-RatFixed $entry.PowerSaving 12) })
            )
        }
        $adjacentProjection = [Collections.Generic.List[object]]::new()
        foreach ($entry in $adjacent) {
            if (!$entry.Valid) { continue }
            $adjacentProjection.Add(@(
                $entry.From,
                $entry.To,
                (Format-Rat $entry.MetricDelta 12),
                (Format-Rat $entry.PowerDelta 12),
                $(if ($null -eq $entry.TemperatureDelta) { $null } else { Format-Rat $entry.TemperatureDelta 12 })
            ))
        }
        $projection['points'] = $pointProjection
        $projection['highest'] = $highestProjection
        $projection['reference'] = $reference
        $projection['focus'] = $focusProjection
        $projection['adjacent'] = @($adjacentProjection.ToArray())
    }
    return [pscustomobject]@{
        Mode = $mode
        Evidence = $evidence
        EvidencePoints = $evidencePoints
        GatedPoints = $gated
        Issues = $issues
        Highest = $highest
        Reference = $reference
        FocusEntries = $focusEntries
        Adjacent = $adjacent
        Projection = $projection
    }
}

function Get-SummaryTerminatingText($Value) {
    $places = Test-Terminating-Rational $Value
    Require ($places -ge 0)
    if ($places -eq 0) { return $Value.N.ToString($script:inv) }
    $negative = ($Value.N -lt 0)
    $scaled = (Get-Abs-Big $Value.N) * (Get-Pow10Big $places)
    Require (($scaled % $Value.D) -eq 0)
    $digits = ($scaled / $Value.D).ToString($script:inv)
    $digits = $digits.PadLeft($places + 1, '0')
    $whole = $digits.Substring(0, $digits.Length - $places)
    $fraction = $digits.Substring($digits.Length - $places).TrimEnd('0')
    $text = if ($fraction.Length -gt 0) { $whole + '.' + $fraction } else { $whole }
    if ($negative -and $text -ne '0') { return '-' + $text }
    return $text
}
function Convert-RatTo-SummaryValue($Value) {
    if ($null -eq $Value) { return $null }
    $places = Test-Terminating-Rational $Value
    if ($places -ge 0) { return (Get-SummaryTerminatingText $Value) }
    $approximate = Remove-FractionZeros (Format-RatFixed $Value 12)
    if ($approximate -ceq '0') {
        $approximate = Format-RatScientific $Value 12
    }
    elseif ($approximate -cmatch '\A-?[0-9]+\z') {
        $places = 18
        while ($places -le 36 -and $approximate -cmatch '\A-?[0-9]+\z') {
            $approximate = Remove-FractionZeros (Format-RatFixed $Value $places)
            $places += 6
        }
        if ($approximate -cmatch '\A-?[0-9]+\z') { $approximate = Format-RatScientific $Value 12 }
    }
    return [pscustomobject][ordered]@{
        numerator = $Value.N.ToString($script:inv)
        denominator = $Value.D.ToString($script:inv)
        approximate = $approximate
    }
}
function Add-SummaryCode([Collections.Generic.List[string]]$Codes, [string]$Code) {
    if (!$Codes.Contains($Code)) { $Codes.Add($Code) }
}
function Get-SummaryEvidencePoint($Analysis, [string]$Id) {
    $matches = @($Analysis.EvidencePoints | Where-Object { $_.Configuration.Id -ceq $Id })
    Require ($matches.Count -eq 1)
    return $matches[0]
}
function Get-SummaryIssueProjection($Analysis) {
    $items = [Collections.Generic.List[object]]::new()
    foreach ($issue in @($Analysis.Issues)) {
        if ($issue -cmatch '\A(.+) 不一致\z') {
            $field = [string]$Matches[1]
            Require ($field -cin $script:coreConditionKeys)
            $items.Add([pscustomobject][ordered]@{
                code = 'condition-conflict'; field = $field; count = $null
            })
        }
        elseif ($issue -cmatch '\A(.+) 待确认\z') {
            $field = [string]$Matches[1]
            Require ($field -cin $script:coreConditionKeys)
            $items.Add([pscustomobject][ordered]@{
                code = 'condition-unknown'; field = $field; count = $null
            })
        }
        elseif ($issue -cmatch '\A仅有 ([0-9]+) 套配置同时具有有效主指标和平均功耗\z') {
            $items.Add([pscustomobject][ordered]@{
                code = 'insufficient-joint-point-configurations'
                field = $null
                count = [int]::Parse($Matches[1], $script:inv)
            })
        }
        else { throw 'Unrecognized analysis issue' }
    }
    return @($items.ToArray())
}
function Get-SummaryExclusionCodes($Analysis, $Point) {
    $codes = [Collections.Generic.List[string]]::new()
    $evidence = $Point.Evidence
    if ($evidence.FailedCount -gt 0) { Add-SummaryCode $codes 'failed-record' }
    if ($evidence.PairedCount -eq 0) {
        if ($evidence.Rounds.Count -gt 0) { Add-SummaryCode $codes 'no-valid-paired-round' }
        elseif ($evidence.Summaries.Count -gt 1) { Add-SummaryCode $codes 'ambiguous-summaries' }
        elseif ($evidence.Summaries.Count -eq 1) { Add-SummaryCode $codes 'summary-without-valid-paired-point' }
        else { Add-SummaryCode $codes 'no-observations' }
    }
    if ($Analysis.Mode -cne 'compare') {
        if ($Analysis.GatedPoints.Count -lt 2) { Add-SummaryCode $codes 'insufficient-comparable-configurations' }
        else { Add-SummaryCode $codes 'core-conditions-not-comparable' }
    }
    return @($codes.ToArray())
}
function Get-SummaryTemperatureReason($Left, $Right) {
    if (Test-Temperature-Comparable $Left $Right) { return $null }
    if ($null -eq $Left.Evidence.TemperatureMean -or
        $null -eq $Right.Evidence.TemperatureMean) { return 'temperature-missing' }
    $leftDefinition = [string]$Left.Configuration.TemperatureDefinition
    $rightDefinition = [string]$Right.Configuration.TemperatureDefinition
    if ($leftDefinition -cne $rightDefinition) { return 'temperature-definition-conflict' }
    return 'temperature-definition-unconfirmed'
}
function ConvertTo-SummaryCell($Cell) {
    return [pscustomobject][ordered]@{
        status = [string]$Cell.Status
        value = if ($null -eq $Cell.Raw) { $null } else { [string]$Cell.Raw }
        reasonPresent = ($Cell.Reason.Length -gt 0)
    }
}
function Add-SummaryPrefixedCodes([Collections.Generic.List[string]]$Target, $Source, [string]$Prefix) {
    foreach ($code in @($Source)) { Add-SummaryCode $Target ($Prefix + '-' + $code) }
}
function ConvertTo-PerformanceCostSummary($Model, $Analysis) {
    $configurationItems = [Collections.Generic.List[object]]::new()
    foreach ($configuration in $Model.Configurations) {
        $point = Get-SummaryEvidencePoint $Analysis $configuration.Id
        $evidence = $point.Evidence
        $stateCounts = @{ completed = 0; failed = 0; invalid = 0; missing = 0 }
        foreach ($record in @($evidence.Records)) {
            $stateCounts[[string]$record.State] = [int]$stateCounts[[string]$record.State] + 1
        }
        $pairedIds = [hashtable]::new([StringComparer]::Ordinal)
        foreach ($record in @($evidence.Paired)) { $pairedIds[[string]$record.Id] = $true }
        $recordItems = [Collections.Generic.List[object]]::new()
        foreach ($record in @($evidence.Records)) {
            $independentFields = [Collections.Generic.List[string]]::new()
            $independentCandidate = (($evidence.Rounds.Count -gt 0 -and $record.Kind -ceq 'round') -or
                ($evidence.Rounds.Count -eq 0 -and $evidence.Summaries.Count -eq 1 -and $record.Kind -ceq 'summary'))
            if ($independentCandidate -and $record.State -ceq 'completed') {
                if ($record.Metric.Status -ceq 'valid') { $independentFields.Add('metric') }
                if ($record.Power.Status -ceq 'valid') { $independentFields.Add('power') }
                if ($record.Temperature.Status -ceq 'valid') { $independentFields.Add('temperature') }
            }
            $recordItems.Add([pscustomobject][ordered]@{
                id = [string]$record.Id
                sourceType = [string]$record.Kind
                state = [string]$record.State
                stateReasonPresent = ($record.Reason.Length -gt 0)
                usedInJointPoint = $pairedIds.ContainsKey([string]$record.Id)
                usedInIndependentFields = @($independentFields.ToArray())
                metric = (ConvertTo-SummaryCell $record.Metric)
                power = (ConvertTo-SummaryCell $record.Power)
                temperature = (ConvertTo-SummaryCell $record.Temperature)
            })
        }
        $exclusionCodes = @(Get-SummaryExclusionCodes $Analysis $point)
        $configurationItems.Add([pscustomobject][ordered]@{
            id = [string]$configuration.Id
            label = [string]$configuration.Label
            evidence = [pscustomobject][ordered]@{
                independent = [pscustomobject][ordered]@{
                    metric = [pscustomobject][ordered]@{
                        available = [bool]$evidence.DisplayMetric.Available
                        sourceType = [string]$evidence.DisplayMetric.Kind
                        count = [int]$evidence.DisplayMetric.Count
                        total = [int]$evidence.DisplayMetric.Total
                        value = (Convert-RatTo-SummaryValue $evidence.DisplayMetric.Mean)
                    }
                    power = [pscustomobject][ordered]@{
                        available = [bool]$evidence.DisplayPower.Available
                        sourceType = [string]$evidence.DisplayPower.Kind
                        count = [int]$evidence.DisplayPower.Count
                        total = [int]$evidence.DisplayPower.Total
                        value = (Convert-RatTo-SummaryValue $evidence.DisplayPower.Mean)
                    }
                    temperature = [pscustomobject][ordered]@{
                        available = [bool]$evidence.DisplayTemperature.Available
                        sourceType = [string]$evidence.DisplayTemperature.Kind
                        count = [int]$evidence.DisplayTemperature.Count
                        total = [int]$evidence.DisplayTemperature.Total
                        value = (Convert-RatTo-SummaryValue $evidence.DisplayTemperature.Mean)
                    }
                }
                joint = [pscustomobject][ordered]@{
                    available = [bool]$evidence.HasPoint
                    sourceType = [string]$evidence.UsedKind
                    recordCount = [int]$evidence.PairedCount
                    metricMean = (Convert-RatTo-SummaryValue $evidence.MetricMean)
                    powerMean = (Convert-RatTo-SummaryValue $evidence.PowerMean)
                    temperatureMean = (Convert-RatTo-SummaryValue $evidence.TemperatureMean)
                    temperatureCoverage = [pscustomobject][ordered]@{
                        count = [int]$evidence.TemperatureCoverage
                        total = [int]$evidence.PairedCount
                    }
                }
                recordCounts = [pscustomobject][ordered]@{
                    total = [int]$evidence.Records.Count
                    rounds = [int]$evidence.Rounds.Count
                    summaries = [int]$evidence.Summaries.Count
                    completed = [int]$stateCounts.completed
                    failed = [int]$stateCounts.failed
                    invalid = [int]$stateCounts.invalid
                    missing = [int]$stateCounts.missing
                    unusedSummaries = [int]$evidence.Summaries.Count - $(if ($evidence.SummaryUsed) { 1 } else { 0 })
                }
                comparison = [pscustomobject][ordered]@{
                    eligible = ($Analysis.Mode -ceq 'compare' -and $evidence.GateOpen)
                    exclusionReasonCodes = @($exclusionCodes)
                }
                records = @($recordItems.ToArray())
            }
        })
    }

    $highestIds = @()
    if ($Analysis.Mode -ceq 'compare') { $highestIds = @($Analysis.Highest.ToArray()) }
    $selectionMethod = $null
    $unavailableReferenceReason = $null
    if ($null -ne $Analysis.Reference) {
        $selectionMethod = if ($Model.ReferenceRequest -ceq 'highest') { 'unique-highest' } else { 'explicit-id' }
    }
    elseif ($Model.ReferenceRequest -ceq 'highest') {
        $unavailableReferenceReason = if ($Analysis.Mode -ceq 'compare') { 'highest-tie' } else { 'analysis-records-only' }
    }
    else {
        $requestedPoint = Get-SummaryEvidencePoint $Analysis $Model.ReferenceRequest
        if ($requestedPoint.Evidence.FailedCount -gt 0) { $unavailableReferenceReason = 'explicit-reference-failed' }
        elseif ($requestedPoint.Evidence.PairedCount -eq 0) { $unavailableReferenceReason = 'explicit-reference-no-valid-paired-point' }
        else { $unavailableReferenceReason = 'analysis-records-only' }
    }
    $highestEvaluated = ($Analysis.Mode -ceq 'compare')
    $highestReason = if (!$highestEvaluated) { 'analysis-records-only' }
        elseif ($highestIds.Count -gt 1) { 'highest-tie' }
        else { $null }

    $focusItems = [Collections.Generic.List[object]]::new()
    foreach ($id in $Model.Focus) {
        $configurationMatches = @($Model.Configurations | Where-Object { $_.Id -ceq $id })
        Require ($configurationMatches.Count -eq 1)
        $configuration = $configurationMatches[0]
        if ($null -ne $Analysis.Reference -and $id -ceq $Analysis.Reference) {
            $focusItems.Add([pscustomobject][ordered]@{
                configurationId = [string]$id
                label = [string]$configuration.Label
                status = 'not-compared'
                participated = $false
                reasonCodes = @('candidate-is-reference')
                metricDelta = $null
                retentionPercent = $null
                powerDelta = $null
                powerSavingPercent = $null
                temperatureDelta = $null
                unavailableReasons = [pscustomobject][ordered]@{
                    retentionPercent = 'comparison-unavailable'
                    powerSavingPercent = 'comparison-unavailable'
                    temperatureDelta = 'comparison-unavailable'
                }
            })
            continue
        }
        $candidatePoint = Get-SummaryEvidencePoint $Analysis $id
        $candidateExclusions = @(Get-SummaryExclusionCodes $Analysis $candidatePoint)
        if ($null -eq $Analysis.Reference -or !$candidatePoint.Evidence.GateOpen) {
            $codes = [Collections.Generic.List[string]]::new()
            if ($null -eq $Analysis.Reference) { Add-SummaryCode $codes 'reference-unavailable' }
            foreach ($code in $candidateExclusions) { Add-SummaryCode $codes $code }
            if ($codes.Count -eq 0) { Add-SummaryCode $codes 'candidate-excluded' }
            $focusItems.Add([pscustomobject][ordered]@{
                configurationId = [string]$id
                label = [string]$configuration.Label
                status = 'not-compared'
                participated = $false
                reasonCodes = @($codes.ToArray())
                metricDelta = $null
                retentionPercent = $null
                powerDelta = $null
                powerSavingPercent = $null
                temperatureDelta = $null
                unavailableReasons = [pscustomobject][ordered]@{
                    retentionPercent = 'comparison-unavailable'
                    powerSavingPercent = 'comparison-unavailable'
                    temperatureDelta = 'comparison-unavailable'
                }
            })
            continue
        }
        $focusMatches = @($Analysis.FocusEntries | Where-Object { $_.Candidate.Configuration.Id -ceq $id })
        Require ($focusMatches.Count -eq 1)
        $entry = $focusMatches[0]
        $temperatureReason = Get-SummaryTemperatureReason $entry.Reference $entry.Candidate
        $retentionReason = $null
        if (!$Model.Metric.Ratio) { $retentionReason = 'ratio-disabled' }
        elseif ((Compare-Rat $entry.Reference.Evidence.MetricMean (New-Rat 0 1)) -le 0) { $retentionReason = 'retention-reference-not-positive' }
        elseif ((Compare-Rat $entry.Candidate.Evidence.MetricMean (New-Rat 0 1)) -lt 0) { $retentionReason = 'retention-candidate-negative' }
        $savingReason = if ((Compare-Rat $entry.Reference.Evidence.PowerMean (New-Rat 0 1)) -le 0) { 'power-saving-reference-not-positive' } else { $null }
        $focusItems.Add([pscustomobject][ordered]@{
            configurationId = [string]$id
            label = [string]$configuration.Label
            status = 'compared'
            participated = $true
            reasonCodes = @()
            metricDelta = (Convert-RatTo-SummaryValue $entry.MetricDelta)
            retentionPercent = (Convert-RatTo-SummaryValue $entry.Retention)
            powerDelta = (Convert-RatTo-SummaryValue $entry.PowerDelta)
            powerSavingPercent = (Convert-RatTo-SummaryValue $entry.PowerSaving)
            temperatureDelta = (Convert-RatTo-SummaryValue $entry.TemperatureDelta)
            unavailableReasons = [pscustomobject][ordered]@{
                retentionPercent = $retentionReason
                powerSavingPercent = $savingReason
                temperatureDelta = $temperatureReason
            }
        })
    }

    $adjacentPairs = [Collections.Generic.List[object]]::new()
    if ($Model.OrderProvided -and $Model.Order.Count -ge 2) {
        for ($i = 0; $i -lt $Model.Order.Count - 1; $i++) {
            $fromId = [string]$Model.Order[$i]
            $toId = [string]$Model.Order[$i + 1]
            if ($Analysis.Mode -ceq 'compare') {
                Require ($Analysis.Adjacent.Count -eq $Model.Order.Count - 1)
                $entry = $Analysis.Adjacent[$i]
                Require ($entry.From -ceq $fromId -and $entry.To -ceq $toId)
                if ($entry.Valid) {
                    $fromPoint = Get-SummaryEvidencePoint $Analysis $fromId
                    $toPoint = Get-SummaryEvidencePoint $Analysis $toId
                    $temperatureReason = Get-SummaryTemperatureReason $fromPoint $toPoint
                    $adjacentPairs.Add([pscustomobject][ordered]@{
                        from = $fromId
                        to = $toId
                        valid = $true
                        reasonCodes = @()
                        metricDelta = (Convert-RatTo-SummaryValue $entry.MetricDelta)
                        powerDelta = (Convert-RatTo-SummaryValue $entry.PowerDelta)
                        temperatureDelta = (Convert-RatTo-SummaryValue $entry.TemperatureDelta)
                        unavailableReasons = [pscustomobject][ordered]@{
                            temperatureDelta = $temperatureReason
                        }
                    })
                    continue
                }
                $pairCodes = [Collections.Generic.List[string]]::new()
                $fromCodes = @(Get-SummaryExclusionCodes $Analysis (Get-SummaryEvidencePoint $Analysis $fromId))
                $toCodes = @(Get-SummaryExclusionCodes $Analysis (Get-SummaryEvidencePoint $Analysis $toId))
                Add-SummaryPrefixedCodes $pairCodes $fromCodes 'from'
                Add-SummaryPrefixedCodes $pairCodes $toCodes 'to'
                if ($pairCodes.Count -eq 0) { Add-SummaryCode $pairCodes 'pair-invalid' }
                $adjacentPairs.Add([pscustomobject][ordered]@{
                    from = $fromId
                    to = $toId
                    valid = $false
                    reasonCodes = @($pairCodes.ToArray())
                    metricDelta = $null
                    powerDelta = $null
                    temperatureDelta = $null
                    unavailableReasons = [pscustomobject][ordered]@{
                        temperatureDelta = 'pair-invalid'
                    }
                })
                continue
            }
            $pairCodes = [Collections.Generic.List[string]]::new()
            Add-SummaryCode $pairCodes 'analysis-records-only'
            $fromCodes = @(Get-SummaryExclusionCodes $Analysis (Get-SummaryEvidencePoint $Analysis $fromId))
            $toCodes = @(Get-SummaryExclusionCodes $Analysis (Get-SummaryEvidencePoint $Analysis $toId))
            Add-SummaryPrefixedCodes $pairCodes $fromCodes 'from'
            Add-SummaryPrefixedCodes $pairCodes $toCodes 'to'
            $adjacentPairs.Add([pscustomobject][ordered]@{
                from = $fromId
                to = $toId
                valid = $false
                reasonCodes = @($pairCodes.ToArray())
                metricDelta = $null
                powerDelta = $null
                temperatureDelta = $null
                unavailableReasons = [pscustomobject][ordered]@{
                    temperatureDelta = 'pair-invalid'
                }
            })
        }
    }

    return [pscustomobject][ordered]@{
        summaryVersion = '1.0'
        kind = 'performance-cost-summary'
        inputSchemaVersion = 'performance-cost-v1'
        simulated = [bool]$Model.Simulated
        metric = [pscustomobject][ordered]@{
            label = [string]$Model.Metric.Label
            unit = [string]$Model.Metric.Unit
            ratio = [bool]$Model.Metric.Ratio
        }
        power = [pscustomobject][ordered]@{
            label = [string]$Model.Power.Label
            unit = [string]$Model.Power.Unit
        }
        temperature = [pscustomobject][ordered]@{
            label = [string]$Model.Temperature.Label
            unit = [string]$Model.Temperature.Unit
        }
        analysis = [pscustomobject][ordered]@{
            mode = [string]$Analysis.Mode
            configurationCount = [int]$Model.Configurations.Count
            jointPointConfigurationCount = @($Analysis.EvidencePoints | Where-Object { $_.Evidence.HasPoint }).Count
            comparableConfigurationCount = if ($Analysis.Mode -ceq 'compare') { [int]$Analysis.GatedPoints.Count } else { 0 }
            issues = @(Get-SummaryIssueProjection $Analysis)
        }
        reference = [pscustomobject][ordered]@{
            requested = [string]$Model.ReferenceRequest
            effective = if ($null -eq $Analysis.Reference) { $null } else { [string]$Analysis.Reference }
            selectionMethod = $selectionMethod
            highest = [pscustomobject][ordered]@{
                evaluated = $highestEvaluated
                configurationIds = @($highestIds)
                tied = ($highestEvaluated -and $highestIds.Count -gt 1)
                usedAsReference = ($selectionMethod -ceq 'unique-highest')
                reasonCode = $highestReason
            }
            unavailableReasonCode = $unavailableReferenceReason
        }
        configurations = @($configurationItems.ToArray())
        focus = @($focusItems.ToArray())
        adjacent = [pscustomobject][ordered]@{
            orderProvided = [bool]$Model.OrderProvided
            order = @($Model.Order.ToArray())
            pairs = @($adjacentPairs.ToArray())
        }
        limitations = @(
            'differences-are-observed-values'
            'measurement-error-and-run-variation-not-excluded'
            'does-not-quantify-run-variation'
            'does-not-certify-daily-use-stability'
            'does-not-establish-hardware-capability-limit'
            'does-not-rank-or-recommend-configurations'
            'does-not-set-efficiency-or-value-thresholds'
        )
    }
}

$script:colorBackground = '#10171e'
$script:colorPanel = '#17242e'
$script:colorBorder = '#2b3a47'
$script:colorText = '#f0f5fa'
$script:colorSecondary = '#b4c5d4'
$script:colorImprove = '#59dfc6'
$script:colorCost = '#ffba7c'
$script:colorPoint = '#94bbff'
$script:colorNeutral = '#9aaaba'

function Reset-SvgBody {
    $script:svgBody = [Text.StringBuilder]::new()
    $script:svgBodyLength = 0
}
function Add-Fragment([string]$Part) {
    $script:svgBodyLength += $Part.Length + 1
    Require ($script:svgBodyLength -le 8000000)
    [void]$script:svgBody.AppendLine($Part)
}
function Px([double]$Value) {
    if ($Value -eq 0.0) { return '0' }
    if ($Value -ne 0.0 -and [math]::Abs($Value) -lt 0.000000000001) {
        return $Value.ToString('0.###############E+0', $script:inv)
    }
    return $Value.ToString('0.###############', $script:inv)
}
function Add-SvgText([double]$X, [double]$Y, [string]$Value, [double]$Size,
    [string]$Color, [string]$Anchor = 'start', [int]$Weight = 400, [string]$Extra = '') {
    $safe = [Security.SecurityElement]::Escape($Value)
    Add-Fragment "<text x='$(Px $X)' y='$(Px $Y)' font-size='$(Px $Size)' fill='$Color' text-anchor='$Anchor' font-weight='$Weight'$Extra>$safe</text>"
}
function Add-SvgRect([double]$X, [double]$Y, [double]$Width, [double]$Height, [string]$Fill, [string]$Extra = '') {
    Add-Fragment "<rect x='$(Px $X)' y='$(Px $Y)' width='$(Px $Width)' height='$(Px $Height)' fill='$Fill'$Extra/>"
}
function Add-SvgLine([double]$X1, [double]$Y1, [double]$X2, [double]$Y2,
    [string]$Stroke, [double]$Weight = 1, [string]$Extra = '') {
    Add-Fragment "<line x1='$(Px $X1)' y1='$(Px $Y1)' x2='$(Px $X2)' y2='$(Px $Y2)' stroke='$Stroke' stroke-width='$(Px $Weight)'$Extra/>"
}
function Add-SvgCircle([double]$X, [double]$Y, [double]$Radius, [string]$Fill, [string]$Extra = '') {
    Add-Fragment "<circle cx='$(Px $X)' cy='$(Px $Y)' r='$(Px $Radius)' fill='$Fill'$Extra/>"
}
function Get-Char-Em([char]$Character) {
    $code = [int]$Character
    if ($code -gt 255) { return 1.0 }
    if ($Character -cmatch '[MW@#%&]') { return 0.9 }
    if ($Character -cmatch '[A-Z]') { return 0.68 }
    if ($Character -cmatch '[ilI1.,:;'' !|]') { return 0.34 }
    if ($Character -ceq ' ') { return 0.32 }
    return 0.56
}
function Measure-TextWidth([string]$Value, [double]$Size) {
    $units = 0.0
    foreach ($character in $Value.ToCharArray()) { $units += Get-Char-Em $character }
    return ($units * $Size)
}
function Get-Fit-FontSize([string]$Value, [double]$Maximum, [double]$Available,
    [double]$Minimum = 8) {
    $size = $Maximum
    while ($size -gt $Minimum -and (Measure-TextWidth $Value $size) -gt $Available) {
        $size -= 1
    }
    return $size
}
function Wrap-Text([string]$Value, [double]$Size, [double]$Available) {
    Require ($Available -gt $Size * 2)
    if ($Value.Length -eq 0) { return @('') }
    $lines = [Collections.Generic.List[string]]::new()
    $current = [Text.StringBuilder]::new()
    $currentWidth = 0.0
    $lastBreak = -1
    foreach ($character in $Value.ToCharArray()) {
        $width = (Get-Char-Em $character) * $Size
        if ($current.Length -gt 0 -and $currentWidth + $width -gt $Available) {
            $text = $current.ToString()
            if ($character -ne ' ' -and $lastBreak -gt 0 -and
                $text.Substring(0, $text.Length - 1).LastIndexOf(' ') -ge 0) {
                $break = $text.LastIndexOf(' ',$text.Length - 1)
                $head = $text.Substring(0, $break).TrimEnd()
                $tail = $text.Substring($break + 1).TrimStart()
                if ($head.Length -gt 0) { $lines.Add($head) }
                $current.Clear() | Out-Null
                if ($tail.Length -gt 0) { [void]$current.Append($tail) }
            }
            else {
                $lines.Add($text.TrimEnd())
                $current.Clear() | Out-Null
            }
            $currentWidth = 0.0
            foreach ($kept in $current.ToString().ToCharArray()) {
                $currentWidth += (Get-Char-Em $kept) * $Size
            }
            if ($character -eq ' ' -and $current.Length -eq 0) { $lastBreak = -1; continue }
            $lastBreak = -1
        }
        $previousCount = $current.Length
        [void]$current.Append($character)
        $currentWidth += $width
        if ($character -eq ' ') { $lastBreak = $previousCount }
    }
    if ($current.Length -gt 0) { $lines.Add($current.ToString().TrimEnd()) }
    if ($lines.Count -eq 0) { $lines.Add('') }
    return $lines.ToArray()
}
function Add-Wrapped-Block([double]$X, [double]$Y, [string]$Value, [double]$Size,
    [string]$Color, [double]$Width, [double]$LineHeight, [string]$Anchor = 'start',
    [int]$Weight = 400, [string]$Extra = '') {
    $lines = @(Wrap-Text $Value $Size $Width)
    $lineY = $Y
    foreach ($line in $lines) {
        Add-SvgText $X $lineY $line $Size $Color $Anchor $Weight $Extra
        $lineY += $LineHeight
    }
    return [pscustomobject]@{ Lines = $lines; Height = ($lines.Count * $LineHeight); NextY = $lineY }
}
function Format-Signed-Raw($Value) {
    if ($null -eq $Value) { return '' }
    $raw = Format-Rat $Value 12
    if ((Compare-Rat $Value (New-Rat 0 1)) -gt 0) { return '+' + $raw }
    return $raw
}
function Get-Absolute-Word($Delta, [string]$Positive = '多', [string]$Negative = '少') {
    $comparison = Compare-Rat $Delta (New-Rat 0 1)
    if ($comparison -eq 0) { return '持平' }
    if ($comparison -gt 0) { return $Positive }
    return $Negative
}
function Format-Metric-Amount($Model, $Delta) {
    if ($null -eq $Delta) { return '无法比较' }
    if ((Compare-Rat $Delta (New-Rat 0 1)) -eq 0) { return '持平' }
    $word = Get-Absolute-Word $Delta '多' '少'
    $unit = if ($Model.Metric.Unit -ceq '%') { '个百分点' } else { $Model.Metric.Unit }
    return "$word $(Format-Rat (Abs-Rat $Delta) 12) $unit"
}
function Format-Power-Amount($Model, $Delta) {
    if ($null -eq $Delta) { return '无法比较' }
    if ((Compare-Rat $Delta (New-Rat 0 1)) -eq 0) { return '持平' }
    $word = Get-Absolute-Word $Delta '多' '少'
    return "$word $(Format-Rat (Abs-Rat $Delta) 12) $($Model.Power.Unit)"
}
function Format-Temperature-Amount($Model, $Delta) {
    if ($null -eq $Delta) { return '口径不一致或未提供' }
    if ((Compare-Rat $Delta (New-Rat 0 1)) -eq 0) { return '持平' }
    $word = Get-Absolute-Word $Delta '高' '低'
    return "$word $(Format-Rat (Abs-Rat $Delta) 12) $($Model.Temperature.Unit)"
}
function Format-Percent-Display($Value, [string]$Boundary) {
    Require ($null -ne $Value)
    $absolute = Abs-Rat $Value
    if (Test-RatZero $absolute) { return '0%' }
    $placed = $false
    for ($places = 2; $places -le 18; $places++) {
        $rounded = Format-RatFixed $absolute $places
        $numericRounded = [decimal]::Parse($rounded, $script:inv)
        # A nonzero value may never round to 0%. A value below 100 may never
        # round to 100%, even when 'hundred' is the only named boundary.
        $placed = ($numericRounded -ne 0)
        if ($placed -and ($Boundary -ceq 'hundred' -or
            $Boundary -ceq '100-boundary')) {
            $placed = ($numericRounded -ne 100)
        }
        if ($placed) {
            if ($places -gt 6) {
                if ((Compare-Rat $absolute (New-Rat 1 1)) -ge 0) {
                    return '<100%'
                }
                return '<1E-6%'
            }
            return (Remove-FractionZeros $rounded) + '%'
        }
    }
    return '<1E-18%'
}
function Format-Percent-Rate($Value, [string]$Boundary = '') {
    Require ($null -ne $Value)
    $absolute = Abs-Rat $Value
    if (Test-RatZero $absolute) { return '0%' }
    if ((Compare-Rat $absolute (New-Rat 1000000 1)) -ge 0) {
        return (Format-RatScientific $absolute 6) + '%'
    }
    for ($places = 2; $places -le 18; $places++) {
        $roundedText = Format-RatFixed $absolute $places
        $rounded = [decimal]::Parse($roundedText, $script:inv)
        if ($Boundary -ceq 'zero' -and $rounded -eq 0) { continue }
        if ($Boundary -ceq 'hundred' -and
            $rounded -eq 100) { continue }
        if ($places -gt 6) { return '<1E-6%' }
        return (Remove-FractionZeros $roundedText) + '%'
    }
    return '<1E-18%'
}
function Format-Tick-Rational($Value, $Step) {
    if (Test-RatZero $Value) { return '0' }
    $absolute = Abs-Rat $Value
    if ((Compare-Rat $absolute (New-Rat 1000000 1)) -lt 0 -and
        (Compare-Rat $absolute (New-Rat 1 10000)) -ge 0) {
        $stepExp = Get-Magnitude-Exponent $Step
        $places = [math]::Max(0, -$stepExp + 1)
        return (Remove-FractionZeros (Format-RatFixed $Value $places))
    }
    $valueExp = Get-Magnitude-Exponent $absolute
    $stepExp = Get-Magnitude-Exponent (Abs-Rat $Step)
    $significant = [math]::Min(19, [math]::Max(6, $valueExp - $stepExp + 2))
    return (Format-RatScientific $Value $significant)
}
function Get-Nice-Domain($Values, [int]$MaxTicks) {
    Require ($Values.Count -gt 0 -and $MaxTicks -ge 2)
    $minimum = $Values[0]
    $maximum = $Values[0]
    foreach ($value in $Values) {
        if ((Compare-Rat $value $minimum) -lt 0) { $minimum = $value }
        if ((Compare-Rat $value $maximum) -gt 0) { $maximum = $value }
    }
    $rawLow = $minimum
    $rawHigh = $maximum
    $span = Sub-Rat $rawHigh $rawLow
    if (Test-RatZero $span) {
        $magnitude = Abs-Rat $minimum
        $expansion = Get-Max-Rat (Div-Rat $magnitude (New-Rat 50 1)) (New-Rat 1 1)
        $rawLow = Sub-Rat $minimum $expansion
        $rawHigh = Add-Rat $maximum $expansion
        $span = Sub-Rat $rawHigh $rawLow
    }
    $target = Div-Rat $span (New-Rat ($MaxTicks - 1) 1)
    $targetExp = Get-Magnitude-Exponent $target
    $factorNumerators = @(1, 2, 5, 5, 10)
    $factorDenominators = @(1, 1, 2, 1, 1)
    $chosen = $null
    for ($power = $targetExp - 1; $power -le $targetExp + 3; $power++) {
        $scale = Get-Pow10Rat $power
        for ($i = 0; $i -lt $factorNumerators.Count; $i++) {
            $candidate = Mul-Rat (New-Rat $factorNumerators[$i] $factorDenominators[$i]) $scale
            $lowQuotient = New-Rat ($rawLow.N * $candidate.D) ($rawLow.D * $candidate.N)
            $highQuotient = New-Rat ($rawHigh.N * $candidate.D) ($rawHigh.D * $candidate.N)
            $lowIndex = Floor-Div-Big $lowQuotient.N $lowQuotient.D
            $highIndex = Ceil-Div-Big $highQuotient.N $highQuotient.D
            $count = [int]($highIndex - $lowIndex + 1)
            if ($count -le $MaxTicks -and $count -ge 2) {
                $chosen = [pscustomobject]@{
                    Step = $candidate; LowIndex = $lowIndex; HighIndex = $highIndex
                }
                break
            }
        }
        if ($null -ne $chosen) { break }
    }
    Require ($null -ne $chosen)
    $ticks = [Collections.Generic.List[object]]::new()
    for ($index = $chosen.LowIndex; $index -le $chosen.HighIndex; $index = $index + 1) {
        $ticks.Add((Mul-Rat (New-Rat $index 1) $chosen.Step))
    }
    return [pscustomobject]@{
        Low = (Mul-Rat (New-Rat $chosen.LowIndex 1) $chosen.Step)
        High = (Mul-Rat (New-Rat $chosen.HighIndex 1) $chosen.Step)
        Step = $chosen.Step
        Ticks = $ticks
    }
}
function Map-Rational($Value, $Low, $High, [double]$Start, [double]$End) {
    $ratio = Div-Rat (Sub-Rat $Value $Low) (Sub-Rat $High $Low)
    return ($Start + ((Convert-RatToDouble $ratio) * ($End - $Start)))
}

function Get-Config-PrimaryName($Configuration) {
    if ($Configuration.Id -ceq 'base' -and $Configuration.Label -ceq 'base') {
        return '默认配置'
    }
    if ($Configuration.Label -ceq $Configuration.Id) { return $Configuration.Id }
    return $Configuration.Label
}
function Get-Config-Reference($Configuration) {
    $primary = Get-Config-PrimaryName $Configuration
    if ($primary -ceq $Configuration.Id -or
        ($Configuration.Id -ceq 'base' -and $Configuration.Label -ceq 'base')) {
        return $primary
    }
    return "$primary · $($Configuration.Id)"
}
function Get-Point-DisplayLabel([string]$Id) {
    if ($Id -ceq 'base') { return '默认配置' }
    return $Id
}
function Get-Analysis-Row-Label($Configuration) {
    $full = Get-Config-Reference $Configuration
    if ($full.Length -gt 24) { return Get-Point-DisplayLabel $Configuration.Id }
    return $full
}
function Get-Focus-Descriptor($Model, $Entry) {
    $metricLabel = $Model.Metric.Label
    $metricValue = '比例不适用'
    $metricColor = $script:colorText
    $metricSemantic = '比例不适用'
    $metricAction = ''
    $metricNumber = $metricValue
    if ($null -ne $Entry.Retention) {
        $hundred = New-Rat 100 1
        $comparison = Compare-Rat $Entry.Retention $hundred
        if ($comparison -eq 0) {
            $metricValue = '持平'
            $metricSemantic = '持平'
            $metricNumber = '持平'
        }
        elseif ($comparison -lt 0) {
            $metricLabel += '保留'
            $metricValue = Format-Percent-Display $Entry.Retention 'hundred'
            $metricSemantic = "保留 $metricValue"
            $metricAction = '保留'; $metricNumber = $metricValue
        }
        else {
            $metricLabel += '提高'
            $metricValue = Format-Percent-Rate (Sub-Rat $Entry.Retention $hundred) 'zero'
            $metricSemantic = "提高 $metricValue"
            $metricAction = '提高'; $metricNumber = $metricValue
        }
    }

    $powerLabel = $Model.Power.Label
    $powerValue = '比例不适用'
    $powerColor = $script:colorSecondary
    $powerSemantic = '比例不适用'
    $powerAction = ''
    $powerNumber = $powerValue
    $powerComparison = Compare-Rat $Entry.PowerDelta (New-Rat 0 1)
    if ($null -ne $Entry.PowerSaving) {
        if ($powerComparison -eq 0) {
            $powerLabel += '变化'; $powerValue = '持平'; $powerSemantic = '持平'; $powerNumber = '持平'; $powerColor = $script:colorNeutral
        }
        elseif ($powerComparison -lt 0) {
            $powerLabel += '降低'
            $powerValue = Format-Percent-Rate $Entry.PowerSaving 'zero'
            $powerSemantic = "降低 $powerValue"
            $powerAction = '降低'; $powerNumber = $powerValue
            $powerColor = $script:colorImprove
        }
        else {
            $powerLabel += '增加'
            $powerValue = Format-Percent-Rate $Entry.PowerSaving 'zero'
            $powerSemantic = "增加 $powerValue"
            $powerAction = '增加'; $powerNumber = $powerValue
            $powerColor = $script:colorCost
        }
    }

    $temperatureLabel = $Model.Temperature.Label
    $temperatureValue = '未提供'
    $temperatureColor = $script:colorSecondary
    $temperatureNote = ''
    if ($null -ne $Entry.TemperatureDelta) {
        $temperatureComparison = Compare-Rat $Entry.TemperatureDelta (New-Rat 0 1)
        if ($temperatureComparison -lt 0) {
            $temperatureLabel += '降低'; $temperatureColor = $script:colorImprove
        }
        elseif ($temperatureComparison -gt 0) {
            $temperatureLabel += '升高'; $temperatureColor = $script:colorCost
        }
        else {
            $temperatureLabel += '变化'; $temperatureColor = $script:colorNeutral
        }
        $temperatureValue = (Format-Temperature-Amount $Model $Entry.TemperatureDelta) -replace '^(高|低) ', ''
        if ($temperatureComparison -lt 0) { $temperatureValue = '低 ' + $temperatureValue }
        elseif ($temperatureComparison -gt 0) { $temperatureValue = '高 ' + $temperatureValue }
    }
    elseif ($null -ne $Entry.Reference.Evidence.TemperatureMean -and
        $null -ne $Entry.Candidate.Evidence.TemperatureMean) {
        $temperatureValue = '口径不一致'
    }
    if ($null -ne $Entry.TemperatureDelta -and
        $Entry.Candidate.Evidence.TemperatureCoverage -lt
            $Entry.Candidate.Evidence.PairedCount) {
        $temperatureNote = "覆盖 $($Entry.Candidate.Evidence.TemperatureCoverage)/$($Entry.Candidate.Evidence.PairedCount)"
    }

    return [pscustomobject]@{
        Candidate = $Entry.Candidate.Configuration
        MetricLabel = $metricLabel
        MetricValue = $metricValue
        MetricSemantic = $metricSemantic
        MetricAction = $metricAction
        MetricNumber = $metricNumber
        MetricColor = $metricColor
        MetricSub = (Format-Metric-Amount $Model $Entry.MetricDelta)
        PowerLabel = $powerLabel
        PowerValue = $powerValue
        PowerSemantic = $powerSemantic
        PowerAction = $powerAction
        PowerNumber = $powerNumber
        PowerColor = $powerColor
        PowerSub = (Format-Power-Amount $Model $Entry.PowerDelta)
        TemperatureLabel = $temperatureLabel
        TemperatureValue = $temperatureValue
        TemperatureColor = $temperatureColor
        TemperatureNote = $temperatureNote
    }
}
function Get-Max-Wrapped-Lines([string[]]$Values, [double]$Size, [double]$Width) {
    $maximum = 1
    foreach ($value in $Values) {
        $maximum = [math]::Max($maximum, @(Wrap-Text $value $Size $Width).Count)
    }
    return $maximum
}
function Get-Focus-Sentence($Model, $Entries) {
    if ($Entries.Count -ne 2) { return '' }
    $first = $Entries[0]; $second = $Entries[1]
    $firstName = Get-Config-Reference $first.Candidate.Configuration
    $secondName = Get-Config-Reference $second.Candidate.Configuration
    $metricText = Format-Metric-Amount $Model (Sub-Rat $second.MetricDelta $first.MetricDelta)
    $powerText = Format-Power-Amount $Model (Sub-Rat $second.PowerDelta $first.PowerDelta)
    $sentence = "$secondName 相对 $firstName：$metricText，平均功耗$powerText"
    if ($null -ne $first.TemperatureDelta -and $null -ne $second.TemperatureDelta) {
        $sentence += "，温度$(Format-Temperature-Amount $Model (Sub-Rat $second.TemperatureDelta $first.TemperatureDelta))"
    }
    return $sentence + '。'
}
function Draw-Focus-Comparison($Model, $Analysis, [bool]$Mobile, [double]$Y) {
    if ($Analysis.Mode -ne 'compare' -or $null -eq $Analysis.Reference -or
        $Model.Focus.Count -eq 0) { return $Y }
    $entries = @($Analysis.FocusEntries.ToArray())
    if ($entries.Count -eq 0) { return $Y }
    $margin = if ($Mobile) { 18 } else { 48 }
    $width = if ($Mobile) { 390 } else { 1200 }
    $content = $width - 2 * $margin
    $innerPad = if ($Mobile) { 14 } else { 16 }
    $referencePoint = $Analysis.GatedPoints |
        Where-Object { $_.Configuration.Id -ceq $Analysis.Reference } | Select-Object -First 1
    $referenceName = Get-Config-Reference $referencePoint.Configuration
    $isHighest = $Analysis.Highest.Count -eq 1 -and
        $Analysis.Highest[0] -ceq $Analysis.Reference
    $title = if ($isHighest) { "相对最高值 $referenceName" } else { "与参照 $referenceName 相比" }
    $refValues = "$(Format-Rat $referencePoint.Evidence.MetricMean 12) $($Model.Metric.Unit) / $(Format-Rat $referencePoint.Evidence.PowerMean 12) W"
    if ($null -ne $referencePoint.Evidence.TemperatureMean) {
        $refValues += " / $(Format-Rat $referencePoint.Evidence.TemperatureMean 12) °C"
    }
    $sentence = Get-Focus-Sentence $Model $entries
    $perPage = 2
    $pageCount = [math]::Ceiling($entries.Count / $perPage)

    for ($page = 0; $page -lt $pageCount; $page++) {
        $first = $page * $perPage
        $last = [math]::Min($entries.Count - 1, $first + $perPage - 1)
        $pageEntries = @($entries[$first..$last])
        $descriptors = @($pageEntries | ForEach-Object { Get-Focus-Descriptor $Model $_ })
        $titleSize = if ($Mobile) { 15 } else { 19 }
        $refSize = if ($Mobile) { 11 } else { 15 }
        $innerPad = if ($Mobile) { 14 } else { 18 }
        $innerWidth = $content - 2 * $innerPad
        $titleLines = @(Wrap-Text $title $titleSize $innerWidth)
        $refLines = @(Wrap-Text $refValues $refSize $innerWidth)
        $inlineHeader = ($titleLines.Count -eq 1 -and $refLines.Count -eq 1 -and
            ((Measure-TextWidth $title $titleSize) +
             (Measure-TextWidth $refValues $refSize) + 24) -le $innerWidth)
        $inlineHeight = if ($Mobile) { 44 } else { 56 }
        $titleStep = if ($Mobile) { 20 } else { 28 }
        $refStep = if ($Mobile) { 16 } else { 20 }
        $headerHeight = if ($inlineHeader) { $inlineHeight }
        else { $(if ($Mobile) { 43 } else { 52 }) + $titleLines.Count * $titleStep +
            $refLines.Count * $refStep + 5 }
        $paginationExtra = if ($pageCount -gt 1) { 20 } else { 0 }
        $headerHeight += $paginationExtra
        $headerStartOffset = if ($Mobile) { 29 } else { 36 }
        $sentenceLines = @()
        if ($sentence.Length) {
            $sentenceLines = @(Wrap-Text $sentence $(if ($Mobile) { 11 } else { 14 }) $innerWidth)
        }
        $sentenceHeight = if ($sentenceLines.Count) {
            $(if ($Mobile) { 28 } else { 30 }) + $sentenceLines.Count * $(if ($Mobile) { 17 } else { 19 })
        } else { 8 }

        if (!$Mobile) {
            $gap = 20
            $halfWidth = ($innerWidth - $gap) / 2
            $columnWidth = ($halfWidth - 16) / 3
            $candidateLayouts = [Collections.Generic.List[object]]::new()
            $sharedNameLines = 1
            $sharedLabelLines = 1
            $sharedSubLines = 1
            foreach ($descriptor in $descriptors) {
                # Leave a visible gutter beside the shared center separator even
                # when the conservative width estimate is narrower than the
                # browser's bold fallback font.
                $nameLines = @(Wrap-Text (Get-Config-Reference $descriptor.Candidate) 20 ($halfWidth - 28))
                $labelLines = Get-Max-Wrapped-Lines @($descriptor.MetricLabel,$descriptor.PowerLabel,$descriptor.TemperatureLabel) 14 ($columnWidth - 8)
                $subLines = Get-Max-Wrapped-Lines @($descriptor.MetricSub,$descriptor.PowerSub,$descriptor.TemperatureNote) 13 ($columnWidth - 8)
                $sharedNameLines = [math]::Max($sharedNameLines,$nameLines.Count)
                $sharedLabelLines = [math]::Max($sharedLabelLines,$labelLines)
                $sharedSubLines = [math]::Max($sharedSubLines,$subLines)
                $candidateLayouts.Add([pscustomobject]@{
                    Descriptor = $descriptor; NameLines = $nameLines
                })
            }
            $sharedNameHeight = $sharedNameLines * 27
            $sharedLabelHeight = $sharedLabelLines * 20
            $sharedSubHeight = $sharedSubLines * 18
            $topPad = if ($descriptors.Count -eq 1) { 30 } else { 20 }
            $candidateHeight = $sharedNameHeight + 4 + $sharedLabelHeight + 18 + 22 + $sharedSubHeight
            $panelHeight = $headerHeight + $topPad + $candidateHeight + $sentenceHeight + 8
            Add-SvgRect $margin $Y $content $panelHeight $script:colorPanel " data-section='focus' data-page='$($page + 1)'"
            $cursor = $Y + $headerStartOffset + $paginationExtra
            if ($inlineHeader) {
                Add-SvgText ($margin + $innerPad) $cursor $title $titleSize $script:colorCost 'start' 700
                Add-SvgText ($width - $margin - $innerPad) $cursor $refValues $refSize $script:colorSecondary 'end'
            }
            else {
                foreach ($line in $titleLines) {
                    Add-SvgText ($margin + $innerPad) $cursor $line $titleSize $script:colorCost 'start' 700
                    $cursor += $titleStep
                }
                $cursor -= 2
                foreach ($line in $refLines) {
                    Add-SvgText ($margin + $innerPad) $cursor $line $refSize $script:colorSecondary
                    $cursor += $refStep
                }
            }
            Add-SvgLine ($margin + $innerPad) ($Y + $headerHeight - 8) ($width - $margin - $innerPad) ($Y + $headerHeight - 8) $script:colorBorder
            for ($i = 0; $i -lt $candidateLayouts.Count; $i++) {
                $layout = $candidateLayouts[$i]
                $descriptor = $layout.Descriptor
                $candidateKey = [Security.SecurityElement]::Escape($descriptor.Candidate.Id)
                $cardX = $margin + $innerPad + $i * ($halfWidth + $gap)
                if ($i -gt 0) {
                    Add-SvgLine ($cardX - $gap / 2) ($Y + $headerHeight) ($cardX - $gap / 2) ($Y + $headerHeight + $topPad + $candidateHeight - 8) $script:colorBorder
                }
                $cardY = $Y + $headerHeight + $topPad
                $null = Add-Wrapped-Block $cardX $cardY (Get-Config-Reference $descriptor.Candidate) 20 $script:colorText ($halfWidth - 28) 27 'start' 700 " data-role='focus-name' data-candidate='$candidateKey'"
                $metricX = $cardX
                $powerX = $cardX + $columnWidth + 8
                $tempX = $cardX + 2 * ($columnWidth + 8)
                $labelY = $cardY + $sharedNameHeight + 4
                $null = Add-Wrapped-Block $metricX $labelY $descriptor.MetricLabel 14 $script:colorSecondary ($columnWidth - 8) 20 'start' 400 " data-role='focus-label' data-cell='metric' data-candidate='$candidateKey'"
                $null = Add-Wrapped-Block $powerX $labelY $descriptor.PowerLabel 14 $script:colorSecondary ($columnWidth - 8) 20 'start' 400 " data-role='focus-label' data-cell='power' data-candidate='$candidateKey'"
                $null = Add-Wrapped-Block $tempX $labelY $descriptor.TemperatureLabel 14 $script:colorSecondary ($columnWidth - 8) 20 'start' 400 " data-role='focus-label' data-cell='temperature' data-candidate='$candidateKey'"
                $valueY = $labelY + $sharedLabelHeight + 18
                Add-SvgText $metricX $valueY $descriptor.MetricValue (Get-Fit-FontSize $descriptor.MetricValue 31 ($columnWidth - 8) 10) $descriptor.MetricColor 'start' 700 " data-role='focus-value' data-cell='metric' data-candidate='$candidateKey'"
                Add-SvgText $powerX $valueY $descriptor.PowerValue (Get-Fit-FontSize $descriptor.PowerValue 31 ($columnWidth - 8) 10) $descriptor.PowerColor 'start' 700 " data-role='focus-value' data-cell='power' data-candidate='$candidateKey'"
                Add-SvgText $tempX $valueY $descriptor.TemperatureValue (Get-Fit-FontSize $descriptor.TemperatureValue 25 ($columnWidth - 8) 10) $descriptor.TemperatureColor 'start' 700 " data-role='focus-value' data-cell='temperature' data-candidate='$candidateKey'"
                $subY = $valueY + 22
                $null = Add-Wrapped-Block $metricX $subY $descriptor.MetricSub 13 $script:colorSecondary ($columnWidth - 8) 18 'start' 400 " data-role='focus-sub' data-cell='metric' data-candidate='$candidateKey'"
                $null = Add-Wrapped-Block $powerX $subY $descriptor.PowerSub 13 $script:colorSecondary ($columnWidth - 8) 18 'start' 400 " data-role='focus-sub' data-cell='power' data-candidate='$candidateKey'"
                $null = Add-Wrapped-Block $tempX $subY $descriptor.TemperatureNote 13 $script:colorSecondary ($columnWidth - 8) 18 'start' 400 " data-role='focus-sub' data-cell='temperature' data-candidate='$candidateKey'"
            }
        }
        else {
            $descriptorInfo = [Collections.Generic.List[object]]::new()
            foreach ($descriptor in $descriptors) {
                $nameRef = Get-Config-Reference $descriptor.Candidate
                $shortName = (Measure-TextWidth $nameRef 18) -le 62
                $nameLines = @(Wrap-Text $nameRef 18 $(if ($shortName) { 62 } else { $content - 38 }))
                $labelLines = Get-Max-Wrapped-Lines @($descriptor.MetricLabel,$descriptor.PowerLabel,$descriptor.TemperatureLabel) 12 84
                $subLines = Get-Max-Wrapped-Lines @($descriptor.MetricSub,$descriptor.PowerSub,$descriptor.TemperatureNote) 11 92
                $subLineHeight = if ($subLines -gt 1) { 16 } else { 14 }
                $prospectiveMetric = if ($descriptor.MetricAction.Length -gt 0) {
                    Get-Fit-FontSize $descriptor.MetricNumber 22 (82 - (Measure-TextWidth $descriptor.MetricAction 12)) 10
                } else { 18 }
                $prospectivePower = if ($descriptor.PowerAction.Length -gt 0) {
                    Get-Fit-FontSize $descriptor.PowerNumber 22 (86 - (Measure-TextWidth $descriptor.PowerAction 12)) 10
                } else { 18 }
                $subExtra = if ([math]::Max($prospectiveMetric,$prospectivePower) -ge 22) { 3 } else { 0 }
                $height = if ($shortName) {
                    $labelLines * 22 + 27 + $subLines * $subLineHeight + 10 + $subExtra
                }
                else {
                    $nameLines.Count * 24 + 2 + $labelLines * 22 + 27 + $subLines * $subLineHeight + 10 + $subExtra
                }
                $descriptorInfo.Add([pscustomobject]@{
                    Descriptor = $descriptor; NameRef = $nameRef; Short = $shortName
                    NameLines = $nameLines; Height = $height
                })
            }
            $labelLines = Get-Max-Wrapped-Lines @($descriptors | ForEach-Object { $_.MetricLabel }) 12 88
            if ($descriptors.Count -gt 1) {
                $labelLines = [math]::Max($labelLines,(Get-Max-Wrapped-Lines @($descriptors | ForEach-Object { $_.PowerLabel }) 12 92))
                $labelLines = [math]::Max($labelLines,(Get-Max-Wrapped-Lines @($descriptors | ForEach-Object { $_.TemperatureLabel }) 12 48))
            }
            $sharedHeaderHeight = $labelLines * 22 + 5
            $rowsHeight = ($descriptorInfo | Measure-Object Height -Sum).Sum
            $panelHeight = $headerHeight + $sharedHeaderHeight + $rowsHeight + $sentenceHeight + 12
            Add-SvgRect $margin $Y $content $panelHeight $script:colorPanel " data-section='focus' data-page='$($page + 1)'"
            $cursor = $Y + $headerStartOffset + $paginationExtra
            if ($inlineHeader) {
                Add-SvgText ($margin + 14) $cursor $title $titleSize $script:colorCost 'start' 700
                Add-SvgText ($width - $margin - 14) $cursor $refValues $refSize $script:colorSecondary 'end'
            }
            else {
                foreach ($line in $titleLines) {
                    Add-SvgText ($margin + 14) $cursor $line $titleSize $script:colorCost 'start' 700
                    $cursor += 20
                }
                $cursor -= 4
                foreach ($line in $refLines) {
                    Add-SvgText ($margin + 14) $cursor $line $refSize $script:colorSecondary
                    $cursor += 16
                }
            }
            $metricX = $margin + 84
            $powerX = $margin + 184
            $tempX = $margin + 288
            $labelY = $Y + $headerHeight + 12
            $null = Add-Wrapped-Block $metricX $labelY $Model.Metric.Label 12 $script:colorSecondary 88 22
            $null = Add-Wrapped-Block $powerX $labelY $Model.Power.Label 12 $script:colorSecondary 92 22
            $null = Add-Wrapped-Block $tempX $labelY $Model.Temperature.Label 12 $script:colorSecondary 48 22
            $rowTop = $Y + $headerHeight + $sharedHeaderHeight + 2
            foreach ($info in $descriptorInfo) {
                $descriptor = $info.Descriptor
                $candidateKey = [Security.SecurityElement]::Escape($descriptor.Candidate.Id)
                $numericTop = $rowTop
                $valueY = $numericTop + 39
                if ($info.Short) {
                    $null = Add-Wrapped-Block ($margin + 14) $valueY $info.NameRef 18 $script:colorText 62 22 'start' 700 " data-role='focus-name' data-candidate='$candidateKey'"
                    $numericTop = $rowTop
                }
                else {
                    $nameBlock = Add-Wrapped-Block ($margin + 14) ($rowTop + 16) $info.NameRef 18 $script:colorText ($content - 38) 24 'start' 700 " data-role='focus-name' data-candidate='$candidateKey'"
                    $numericTop = $rowTop + $nameBlock.Height + 2
                    $valueY = $numericTop + 39
                }
                $metricDisplaySize = 18
                if ($descriptor.MetricAction.Length -gt 0) {
                    Add-SvgText $metricX $valueY $descriptor.MetricAction 12 $script:colorSecondary 'start' 700 " data-role='focus-value' data-cell='metric-action' data-candidate='$candidateKey'"
                    $actionWidth = Measure-TextWidth $descriptor.MetricAction 12
                    $metricDisplaySize = Get-Fit-FontSize $descriptor.MetricNumber 22 (82 - $actionWidth) 10
                    if ($metricDisplaySize -ge 22) { $metricDisplaySize = 20 }
                    Add-SvgText ($metricX + $actionWidth + 4) $valueY $descriptor.MetricNumber $metricDisplaySize $descriptor.MetricColor 'start' 700 " data-role='focus-value' data-cell='metric' data-candidate='$candidateKey'"
                }
                else {
                    $metricDisplaySize = Get-Fit-FontSize $descriptor.MetricSemantic 18 96 10
                    Add-SvgText $metricX $valueY $descriptor.MetricSemantic $metricDisplaySize $descriptor.MetricColor 'start' 700 " data-role='focus-value' data-cell='metric' data-candidate='$candidateKey'"
                }
                $powerDisplaySize = 18
                if ($descriptor.PowerAction.Length -gt 0) {
                    Add-SvgText $powerX $valueY $descriptor.PowerAction 12 $script:colorSecondary 'start' 700 " data-role='focus-value' data-cell='power-action' data-candidate='$candidateKey'"
                    $actionWidth = Measure-TextWidth $descriptor.PowerAction 12
                    $powerDisplaySize = Get-Fit-FontSize $descriptor.PowerNumber 22 (86 - $actionWidth) 10
                    if ($powerDisplaySize -ge 22) { $powerDisplaySize = 20 }
                    Add-SvgText ($powerX + $actionWidth + 4) $valueY $descriptor.PowerNumber $powerDisplaySize $descriptor.PowerColor 'start' 700 " data-role='focus-value' data-cell='power' data-candidate='$candidateKey'"
                }
                else {
                    $powerDisplaySize = Get-Fit-FontSize $descriptor.PowerSemantic 18 100 10
                    Add-SvgText $powerX $valueY $descriptor.PowerSemantic $powerDisplaySize $descriptor.PowerColor 'start' 700 " data-role='focus-value' data-cell='power' data-candidate='$candidateKey'"
                }
                Add-SvgText $tempX $valueY $descriptor.TemperatureValue (Get-Fit-FontSize $descriptor.TemperatureValue 18 52 10) $descriptor.TemperatureColor 'start' 700 " data-role='focus-value' data-cell='temperature' data-candidate='$candidateKey'"
                $subY = $valueY + $(if ([math]::Max($metricDisplaySize,$powerDisplaySize) -ge 22) { 20 } else { 17 })
                $renderSubLines = Get-Max-Wrapped-Lines @($descriptor.MetricSub,$descriptor.PowerSub,$descriptor.TemperatureNote) 11 92
                $subRenderLineHeight = if ($renderSubLines -gt 1) { 16 } else { 14 }
                $null = Add-Wrapped-Block $metricX $subY $descriptor.MetricSub 11 $script:colorSecondary 88 $subRenderLineHeight 'start' 400 " data-role='focus-sub' data-cell='metric' data-candidate='$candidateKey'"
                $null = Add-Wrapped-Block $powerX $subY $descriptor.PowerSub 11 $script:colorSecondary 92 $subRenderLineHeight 'start' 400 " data-role='focus-sub' data-cell='power' data-candidate='$candidateKey'"
                $null = Add-Wrapped-Block $tempX $subY $descriptor.TemperatureNote 11 $script:colorSecondary 48 $subRenderLineHeight 'start' 400 " data-role='focus-sub' data-cell='temperature' data-candidate='$candidateKey'"
                $rowTop += $info.Height
            }
        }
        if ($sentenceLines.Count) {
            $lineY = $Y + $panelHeight - $sentenceHeight + 4
            Add-SvgLine ($margin + $innerPad) $lineY ($width - $margin - $innerPad) $lineY $script:colorBorder
            $sentenceTextY = $lineY + 24
            $sentenceSize = if ($Mobile) { 11 } else { 14 }
            $sentenceLineHeight = if ($Mobile) { 17 } else { 19 }
            foreach ($line in $sentenceLines) {
                Add-SvgText ($margin + $innerPad) $sentenceTextY $line $sentenceSize $script:colorText
                $sentenceTextY += $sentenceLineHeight
            }
        }
        if ($pageCount -gt 1) {
            Add-SvgText ($width - $margin - $innerPad) ($Y + 29) "第 $($page + 1)/$pageCount 页" 11 $script:colorSecondary 'end'
        }
        $Y += $panelHeight + 18
    }
    return $Y
}

function Draw-Header($Model, $Analysis, [bool]$Mobile) {
    $width = if ($Mobile) { 390 } else { 1200 }
    $margin = if ($Mobile) { 18 } else { 48 }
    $mark = if ($Model.Simulated) { ' · 模拟数据' } else { '' }
    Add-SvgText $margin 29 'PCHW / 性能与代价' $(if ($Mobile) { 13 } else { 16 }) $script:colorCost 'start' 700
    Add-SvgText ($width - $margin) 29 ($Model.Source + $mark) $(if ($Mobile) { 12 } else { 15 }) $script:colorSecondary 'end'
    Add-SvgText $margin $(if ($Mobile) { 66 } else { 86 }) '性能与代价' $(if ($Mobile) { 26 } else { 36 }) $script:colorText 'start' 700
    $modeText = if ($Analysis.Mode -ceq 'compare') {
        "同一口径  /  $($Analysis.GatedPoints.Count) 套可比配置"
    } else { '原值与证据' }
    if ($Mobile) {
        if ((Measure-TextWidth '性能与代价' 26) +
            (Measure-TextWidth $modeText 12) + 16 -le ($width - 2 * $margin)) {
            Add-SvgText ($width - $margin) 65 $modeText 12 $script:colorSecondary 'end'
            return 94
        }
        $block = Add-Wrapped-Block $margin 94 $modeText 12 $script:colorSecondary ($width - 2 * $margin) 18
        return 102 + $block.Height
    }
    Add-SvgText ($width - $margin) 84 $modeText 15 $script:colorSecondary 'end'
    return 112
}
function Draw-Records-Mode-Notice($Analysis, [bool]$Mobile, [double]$Y) {
    $margin = if ($Mobile) { 18 } else { 48 }
    $width = if ($Mobile) { 390 } else { 1200 }
    $content = $width - 2 * $margin
    $innerPad = if ($Mobile) { 14 } else { 16 }
    $reason = if ($Analysis.Issues.Count) { $Analysis.Issues -join '；' } else { '证据不足' }
    $text = "当前只分列原值：$reason。不计算跨配置比例、排名、邻轮变化或共同散点。"
    $lines = @(Wrap-Text $text $(if ($Mobile) { 13 } else { 15 }) ($content - 2 * $innerPad))
    $lineHeight = if ($Mobile) { 20 } else { 22 }
    $height = 31 + $lines.Count * $lineHeight + 4
    Add-SvgRect $margin $Y $content $height $script:colorPanel " data-container='records-mode-notice'"
    $null = Add-Wrapped-Block ($margin + $innerPad) ($Y + 31) $text 14 $script:colorCost ($content - 2 * $innerPad) $lineHeight
    return $Y + $height + 16
}
function Test-BoxOverlap($A, $B, [double]$Gap = 0) {
    return ($A.X -lt ($B.X + $B.W + $Gap) -and
        ($A.X + $A.W + $Gap) -gt $B.X -and
        $A.Y -lt ($B.Y + $B.H + $Gap) -and
        ($A.Y + $A.H + $Gap) -gt $B.Y)
}
function Test-SegmentBox($X1, [double]$Y1, [double]$X2, [double]$Y2,
    $Box, [double]$Pad = 0) {
    $left = $Box.X - $Pad; $right = $Box.X + $Box.W + $Pad
    $top = $Box.Y - $Pad; $bottom = $Box.Y + $Box.H + $Pad
    $dx = $X2 - $X1; $dy = $Y2 - $Y1
    $t0 = 0.0; $t1 = 1.0
    foreach ($item in @(
        @(-$dx, ($X1 - $left)),
        @($dx, ($right - $X1)),
        @(-$dy, ($Y1 - $top)),
        @($dy, ($bottom - $Y1))
    )) {
        $p = [double]$item[0]; $q = [double]$item[1]
        if ($p -eq 0) {
            if ($q -lt 0) { return $false }
        }
        else {
            $ratio = $q / $p
            if ($p -lt 0) { if ($ratio -gt $t1) { return $false }; if ($ratio -gt $t0) { $t0 = $ratio } }
            else { if ($ratio -lt $t0) { return $false }; if ($ratio -lt $t1) { $t1 = $ratio } }
        }
    }
    return $true
}
function Draw-Scatter-Region($Model, $Analysis, [bool]$Mobile, [double]$X,
    [double]$Y, [double]$RegionWidth) {
    if ($Analysis.Mode -ne 'compare') { return 0 }
    Add-Fragment "<g data-chart-region='scatter' data-section='scatter'>"
    $points = @($Analysis.GatedPoints.ToArray())
    $metricValues = [Collections.Generic.List[object]]::new()
    $powerValues = [Collections.Generic.List[object]]::new()
    foreach ($point in $points) {
        $metricValues.Add($point.Evidence.MetricMean)
        $powerValues.Add($point.Evidence.PowerMean)
    }
    $metricDomain = Get-Nice-Domain $metricValues $(if ($Mobile) { 3 } else { 5 })
    $powerDomain = Get-Nice-Domain $powerValues $(if ($Mobile) { 3 } else { 5 })
    $groups = [Collections.Generic.List[object]]::new()
    $groupMap = [hashtable]::new([StringComparer]::Ordinal)
    foreach ($point in $points) {
        $key = "$($point.Evidence.MetricMean.N)/$($point.Evidence.MetricMean.D)|$($point.Evidence.PowerMean.N)/$($point.Evidence.PowerMean.D)"
        if ($groupMap.ContainsKey($key)) { $groupMap[$key].Points.Add($point) }
        else {
            $group = [pscustomobject]@{
                Key = $key
                Points = [Collections.Generic.List[object]]::new()
                Metric = $point.Evidence.MetricMean
                Power = $point.Evidence.PowerMean
            }
            $group.Points.Add($point); $groupMap[$key] = $group; $groups.Add($group)
        }
    }

    $title = "$($Model.Power.Label)与$($Model.Metric.Label)"
    $caption = "越靠左上：$($Model.Power.Label)更低、$($Model.Metric.Label)更高"
    $titleSize = if ($Mobile) { 18 } else { 21 }
    $titleLine = if ($Mobile) { 24 } else { 25 }
    $titleLines = @(Wrap-Text $title $titleSize $RegionWidth)
    $captionSize = if ($Mobile) { 11 } else { 13 }
    $captionLine = if ($Mobile) { 16 } else { 18 }
    $captionLines = @(Wrap-Text $caption $captionSize $RegionWidth)
    $cursor = $Y + 27
    $titleY = $cursor
    $cursor += $titleLines.Count * $titleLine + 3
    $captionY = $cursor
    $cursor += $captionLines.Count * $captionLine + 8
    $axisSize = if ($Mobile) { 12 } else { 15 }
    $axisLine = if ($Mobile) { 17 } else { 20 }
    $axisLines = @(Wrap-Text $Model.Metric.Label $axisSize ($RegionWidth - 6))
    $axisY = $cursor
    $cursor += $axisLines.Count * $axisLine + 3

    $maxYTickWidth = 0.0
    foreach ($tick in $metricDomain.Ticks) {
        $maxYTickWidth = [math]::Max($maxYTickWidth,(Measure-TextWidth (Format-Tick-Rational $tick $metricDomain.Step) $(if ($Mobile) { 9 } else { 11 })))
    }
    $leftInset = [math]::Max($(if ($Mobile) { 42 } else { 64 }),$maxYTickWidth + 14)
    $plotX = $X + $leftInset
    $plotY = $cursor + 4
    $plotRight = if ($Mobile) { $X + $RegionWidth - 14 } else { $X + $RegionWidth }
    $plotW = $plotRight - $plotX
    $plotH = if ($Mobile) { 205 } else { 220 }
    $plotBottom = $plotY + $plotH
    $dataPad = if ($Mobile) { 13 } else { 16 }
    $dataX0 = $plotX + $dataPad
    $dataX1 = $plotX + $plotW - $dataPad
    $dataTop = $plotY + $dataPad
    $dataBottom = $plotBottom - $dataPad
    $yTickGutter = 7
    foreach ($point in $points) {
        $pointX = Map-Rational $point.Evidence.PowerMean $powerDomain.Low $powerDomain.High $dataX0 $dataX1
        if ($pointX - $dataX0 -lt 18) { $yTickGutter = 20; break }
    }
    $powerAxisSize = if ($Mobile) { 12 } else { 14 }
    $powerAxisLine = if ($Mobile) { 16 } else { 18 }
    $powerAxisLines = @(Wrap-Text "$($Model.Power.Label)（W）" $powerAxisSize $plotW)
    $powerAxisY = $plotBottom + 42
    $cursor = $powerAxisY + $powerAxisLines.Count * $powerAxisLine + 6

    $highestText = if ($Analysis.Highest.Count) { $Analysis.Highest -join ' · ' } else { '无唯一最高' }
    $referenceText = if ($null -eq $Analysis.Reference) { '未设可用参照' } else { $Analysis.Reference }
    $summary = "最高：$highestText；参照：$referenceText。"
    $summarySize = if ($Mobile) { 11 } else { 12 }
    $summaryLine = if ($Mobile) { 16 } else { 17 }
    $omitSummary = ($Analysis.Highest.Count -eq 1 -and
        $Analysis.Reference -ceq $Analysis.Highest[0])
    if ($omitSummary) { $summaryLines = @() }
    else { $summaryLines = @(Wrap-Text $summary $summarySize $RegionWidth) }
    $summaryY = $cursor
    if ($summaryLines.Count -gt 0) { $cursor += $summaryLines.Count * $summaryLine + 5 }
    $dense = ($groups.Count -gt 12)
    $legendHeight = 0
    if ($dense) {
        $legendColumns = if ($Mobile) { 1 } else { 2 }
        $legendCell = ($RegionWidth - 12 * ($legendColumns - 1)) / $legendColumns
        $legendLineRows = 0
        foreach ($group in $groups) {
            $ids = @($group.Points | ForEach-Object { $_.Configuration.Id }) -join ' · '
            $item = "$ids · $(Format-Rat $group.Metric 12) $($Model.Metric.Unit) · $(Format-Rat $group.Power 12) W"
            $legendLineRows = [math]::Max($legendLineRows,@(Wrap-Text $item 10 ($legendCell - 12)).Count)
        }
        $legendColumnsHeight = if ($legendColumns -eq 1) {
            $sum = 0
            foreach ($group in $groups) {
                $ids = @($group.Points | ForEach-Object { $_.Configuration.Id }) -join ' · '
                $item = "$ids · $(Format-Rat $group.Metric 12) $($Model.Metric.Unit) · $(Format-Rat $group.Power 12) W"
                $sum += @(Wrap-Text $item 10 ($legendCell - 12)).Count * 15 + 3
            }
            $sum
        }
        else {
            $rows = [math]::Ceiling($groups.Count / 2)
            $rows * 34
        }
        $legendHeading = "点号 / 配置 / $($Model.Metric.Label) / $($Model.Power.Label)"
        $legendHeadingLines = @(Wrap-Text $legendHeading 11 ($RegionWidth - 4)).Count
        $legendHeight = 6 + $legendHeadingLines * 16 + $legendColumnsHeight
    }
    $totalHeight = $cursor + $legendHeight - $Y

    $lineY = $titleY
    foreach ($line in $titleLines) {
        Add-SvgText $X $lineY $line $titleSize $script:colorText 'start' 700
        $lineY += $titleLine
    }
    $lineY = $captionY
    foreach ($line in $captionLines) {
        Add-SvgText $X $lineY $line $captionSize $script:colorSecondary
        $lineY += $captionLine
    }
    $lineY = $axisY
    foreach ($line in $axisLines) {
        Add-SvgText $X $lineY $line $axisSize $script:colorSecondary
        $lineY += $axisLine
    }
    foreach ($tick in $metricDomain.Ticks) {
        $tickY = Map-Rational $tick $metricDomain.Low $metricDomain.High $dataBottom $dataTop
        Add-SvgLine $dataX0 $tickY $dataX1 $tickY $script:colorBorder 1 " data-grid='horizontal'"
        $label = Format-Tick-Rational $tick $metricDomain.Step
        $tickSize = if ($Mobile) { 9 } else { 11 }
        if ((Measure-TextWidth $label $tickSize) -gt ($dataX0 - $X - 4)) {
            Add-SvgText ($dataX0 + 4) ($tickY + 4) $label $tickSize $script:colorSecondary 'start'
        }
        else {
            Add-SvgText ($dataX0 - $yTickGutter) ($tickY + 4) $label $tickSize $script:colorSecondary 'end'
        }
    }
    $powerTickLabels = @($powerDomain.Ticks | ForEach-Object { Format-Tick-Rational $_ $powerDomain.Step })
    $tickSizeForFit = if ($Mobile) { 9 } else { 11 }
    $powerTickSpacing = if ($powerTickLabels.Count -gt 1) { ($dataX1 - $dataX0) / ($powerTickLabels.Count - 1) } else { $dataX1 - $dataX0 }
    $hideMiddlePowerTicks = ($powerTickLabels.Count -gt 2 -and
        (@($powerTickLabels | Where-Object { (Measure-TextWidth $_ $tickSizeForFit) -gt ($powerTickSpacing - 4) }).Count -gt 0 -or
         @($powerTickLabels | Where-Object { $_.Length -gt 12 }).Count -gt 0))
    for ($tickIndex = 0; $tickIndex -lt $powerDomain.Ticks.Count; $tickIndex++) {
        $tick = $powerDomain.Ticks[$tickIndex]
        $tickX = Map-Rational $tick $powerDomain.Low $powerDomain.High $dataX0 $dataX1
        Add-SvgLine $tickX $dataTop $tickX $dataBottom $script:colorBorder 1 " data-grid='vertical'"
        $label = $powerTickLabels[$tickIndex]
        if ($hideMiddlePowerTicks -and $tickIndex -gt 0 -and
            $tickIndex -lt ($powerDomain.Ticks.Count - 1)) { continue }
        if ($tickIndex -eq 0) {
            Add-SvgText $dataX0 ($plotBottom + 18) $label $(if ($Mobile) { 9 } else { 11 }) $script:colorSecondary 'start'
        }
        elseif ($tickIndex -eq ($powerDomain.Ticks.Count - 1)) {
            Add-SvgText $dataX1 ($plotBottom + 18) $label $(if ($Mobile) { 9 } else { 11 }) $script:colorSecondary 'end'
        }
        else {
            Add-SvgText $tickX ($plotBottom + 18) $label $(if ($Mobile) { 9 } else { 11 }) $script:colorSecondary 'middle'
        }
    }
    Add-SvgLine $dataX0 $dataBottom $dataX1 $dataBottom $script:colorBorder
    Add-SvgLine $dataX0 $dataTop $dataX0 $dataBottom $script:colorBorder
    Add-Fragment "<g data-scatter-scale='true' data-x-low='$(Format-Rat $powerDomain.Low 12)' data-x-high='$(Format-Rat $powerDomain.High 12)' data-y-low='$(Format-Rat $metricDomain.Low 12)' data-y-high='$(Format-Rat $metricDomain.High 12)' data-x0='$(Px $dataX0)' data-x1='$(Px $dataX1)' data-y-top='$(Px $dataTop)' data-y-bottom='$(Px $dataBottom)'></g>"
    $lineY = $powerAxisY
    foreach ($line in $powerAxisLines) {
        Add-SvgText ($plotX + $plotW) $lineY $line $powerAxisSize $script:colorSecondary 'end'
        $lineY += $powerAxisLine
    }

    $positioned = [Collections.Generic.List[object]]::new()
    foreach ($group in $groups) {
        $cx = Map-Rational $group.Power $powerDomain.Low $powerDomain.High $dataX0 $dataX1
        $cy = Map-Rational $group.Metric $metricDomain.Low $metricDomain.High $dataBottom $dataTop
        $ids = @($group.Points | ForEach-Object { $_.Configuration.Id })
        $isHighest = @($ids | Where-Object { $Analysis.Highest.Contains($_) }).Count -gt 0
        $isFocus = @($ids | Where-Object { $script:focusIds.Contains($_) }).Count -gt 0
        $isReference = ($null -ne $Analysis.Reference -and $ids.Contains($Analysis.Reference))
        $positioned.Add([pscustomobject]@{
            Group = $group; X = $cx; Y = $cy; Ids = $ids
            Highest = $isHighest; Focus = $isFocus; Reference = $isReference
        })
    }
    $markerBoxes = [Collections.Generic.List[object]]::new()
    for ($positionIndex = 0; $positionIndex -lt $positioned.Count; $positionIndex++) {
        $position = $positioned[$positionIndex]
        $outerRadius = if ($position.Focus -or $position.Reference) {
            if ($Mobile) { 9.5 } else { 13 }
        }
        elseif ($position.Highest) { if ($Mobile) { 5.5 } else { 7 } }
        else { if ($Mobile) { 4 } else { 5 } }
        $markerBoxes.Add([pscustomobject]@{
            X = $position.X - $outerRadius - 4
            Y = $position.Y - $outerRadius - 4
            W = 2 * ($outerRadius + 4)
            H = 2 * ($outerRadius + 4)
            Owner = $positionIndex
        })
    }
    $labelBoxes = [Collections.Generic.List[object]]::new()
    $placements = @{}
    if (!$dense) {
        for ($positionIndex = 0; $positionIndex -lt $positioned.Count; $positionIndex++) {
            $position = $positioned[$positionIndex]
            $idText = (@($position.Ids | ForEach-Object { Get-Point-DisplayLabel $_ })) -join ' · '
            $labelWidth = if ($Mobile) { 96 } else { 136 }
            $lineHeight = if ($Mobile) { 13 } else { 15 }
            $fontSize = if ($Mobile) { 10 } else { 12 }
            $labelLines = @(Wrap-Text $idText $fontSize $labelWidth)
            $textWidth = 0
            foreach ($line in $labelLines) {
                $textWidth = [math]::Max($textWidth,(Measure-TextWidth $line $fontSize))
            }
            $boxWidth = $textWidth + 8
            $boxHeight = $labelLines.Count * $lineHeight + 8
            $chosen = $null
            $shiftFactors = @(0.0, -0.45, 0.45)
            for ($lane = 0; $lane -lt 32 -and $null -eq $chosen; $lane++) {
                $ring = [math]::Floor(($lane + 2) / 2)
                $distance = 17 + ($ring - 1) * ($lineHeight + 7)
                $above = (($lane % 2) -eq 0)
                foreach ($shiftFactor in $shiftFactors) {
                    $candidateX = $position.X - $boxWidth / 2 + $shiftFactor * $boxWidth
                    $candidateX = [math]::Max($dataX0,[math]::Min($dataX1 - $boxWidth,$candidateX))
                    $candidateY = if ($above) { $position.Y - $distance - $boxHeight }
                        else { $position.Y + $distance }
                    $candidateY = [math]::Max($dataTop,[math]::Min($dataBottom - $boxHeight,$candidateY))
                    $box = [pscustomobject]@{
                        X = $candidateX; Y = $candidateY; W = $boxWidth; H = $boxHeight
                    }
                    $clash = $false
                    foreach ($marker in $markerBoxes) {
                        if (Test-BoxOverlap $box $marker 2) { $clash = $true; break }
                    }
                    if ($clash) { continue }
                    foreach ($other in $labelBoxes) {
                        if (Test-BoxOverlap $box $other 4) { $clash = $true; break }
                    }
                    if ($clash) { continue }
                    $anchorX = [math]::Max($box.X,[math]::Min($box.X + $box.W,$position.X))
                    $anchorY = [math]::Max($box.Y,[math]::Min($box.Y + $box.H,$position.Y))
                    $dx = $anchorX - $position.X; $dy = $anchorY - $position.Y
                    $length = [math]::Sqrt($dx * $dx + $dy * $dy)
                    if ($length -lt 1) { continue }
                    $clearRadius = if ($position.Focus -or $position.Reference) {
                        if ($Mobile) { 11 } else { 14.5 }
                    }
                    elseif ($position.Highest) { if ($Mobile) { 7 } else { 9 } }
                    else { if ($Mobile) { 5.5 } else { 6.5 } }
                    $startX = $position.X + ($dx / $length) * $clearRadius
                    $startY = $position.Y + ($dy / $length) * $clearRadius
                    $blocked = $false
                    foreach ($marker in $markerBoxes) {
                        if ($marker.Owner -ne $positionIndex -and
                            (Test-SegmentBox $startX $startY $anchorX $anchorY $marker 1)) {
                            $blocked = $true; break
                        }
                    }
                    if ($blocked) { continue }
                    foreach ($other in $labelBoxes) {
                        if (Test-SegmentBox $startX $startY $anchorX $anchorY $other 2) {
                            $blocked = $true; break
                        }
                    }
                    if ($blocked) { continue }
                    $chosen = [pscustomobject]@{
                        Box = $box; Lines = $labelLines; FontSize = $fontSize
                        LineHeight = $lineHeight; StartX = $startX; StartY = $startY
                        AnchorX = $anchorX; AnchorY = $anchorY
                    }
                    $labelBoxes.Add($box)
                    break
                }
            }
            if ($null -eq $chosen) {
                $fallbackX = [math]::Max($dataX0,[math]::Min($dataX1 - $boxWidth,$position.X - $boxWidth / 2))
                $fallbackY = if ($position.Y - 24 - $boxHeight -ge $dataTop) {
                    $position.Y - 24 - $boxHeight
                }
                else { [math]::Min($dataBottom - $boxHeight,$position.Y + 24) }
                $box = [pscustomobject]@{ X = $fallbackX; Y = $fallbackY; W = $boxWidth; H = $boxHeight }
                $anchorX = [math]::Max($box.X,[math]::Min($box.X + $box.W,$position.X))
                $anchorY = [math]::Max($box.Y,[math]::Min($box.Y + $box.H,$position.Y))
                $dx = $anchorX - $position.X; $dy = $anchorY - $position.Y
                $length = [math]::Sqrt($dx * $dx + $dy * $dy)
                $clearRadius = if ($position.Focus -or $position.Reference) {
                    if ($Mobile) { 11 } else { 14.5 }
                }
                elseif ($position.Highest) { if ($Mobile) { 7 } else { 9 } }
                else { if ($Mobile) { 5.5 } else { 6.5 } }
                $chosen = [pscustomobject]@{
                    Box = $box; Lines = $labelLines; FontSize = $fontSize
                    LineHeight = $lineHeight
                    StartX = $position.X + ($dx / [math]::Max(1,$length)) * $clearRadius
                    StartY = $position.Y + ($dy / [math]::Max(1,$length)) * $clearRadius
                    AnchorX = $anchorX; AnchorY = $anchorY
                }
                $labelBoxes.Add($box)
            }
            $placements[$positionIndex] = $chosen
        }
    }
    $badge = 0
    for ($positionIndex = 0; $positionIndex -lt $positioned.Count; $positionIndex++) {
        $position = $positioned[$positionIndex]
        $badge++
        # Plot labels stay short and traceable. Legal long display names live
        # in the focus comparison, adjacent rows and source table without
        # consuming the plotting rectangle.
        $machineIds = $position.Ids -join ' · '
        $idText = (@($position.Ids | ForEach-Object { Get-Point-DisplayLabel $_ })) -join ' · '
        $valueText = "$(Format-Rat $position.Group.Metric 12) $($Model.Metric.Unit) · $(Format-Rat $position.Group.Power 12) W"
        $titleText = [Security.SecurityElement]::Escape("$idText · $valueText")
        Add-Fragment "<g data-point-ids='$([Security.SecurityElement]::Escape($machineIds))' data-metric='$(Format-Rat $position.Group.Metric 12)' data-power='$(Format-Rat $position.Group.Power 12)' data-cx='$(Px $position.X)' data-cy='$(Px $position.Y)'>"
        Add-Fragment "<title>$titleText</title>"
        if (!$dense -and $placements.ContainsKey($positionIndex)) {
            $placement = $placements[$positionIndex]
            Add-SvgLine $placement.StartX $placement.StartY $placement.AnchorX $placement.AnchorY $script:colorBorder 1 " data-leader='true' data-owner-index='$positionIndex'"
        }
        if ($position.Focus -or $position.Reference) {
            $ringColor = if ($position.Focus) { $script:colorImprove } else { $script:colorText }
            $ringRadius = if ($Mobile) { 9.5 } else { 13 }
            Add-SvgCircle $position.X $position.Y $ringRadius '#173b3b' " stroke='$ringColor' stroke-width='1.5'"
        }
        if ($position.Highest) {
            $radius = if ($Mobile) { 5.5 } else { 7 }
            $d = "M$(Px $position.X) $(Px ($position.Y - $radius)) l$(Px $radius) $(Px $radius) l$(Px (-$radius)) $(Px $radius) l$(Px (-$radius)) $(Px (-$radius)) Z"
            Add-Fragment "<path d='$d' fill='$($script:colorCost)' data-marker='highest'/>"
        }
        else {
            $radius = if ($Mobile) { 4 } else { 5 }
            $fill = if ($position.Focus -or $position.Reference) { $script:colorImprove } else { $script:colorPoint }
            Add-SvgCircle $position.X $position.Y $radius $fill " data-marker='point'"
        }
        if ($dense) {
            Add-SvgText $position.X ($position.Y + 3.2) ([string]$badge) 9 $script:colorBackground 'middle' 700
        }
        elseif ($placements.ContainsKey($positionIndex)) {
            $placement = $placements[$positionIndex]
            $choice = $placement.Box
            Add-SvgRect $choice.X $choice.Y $choice.W $choice.H $script:colorBackground " data-label-background='true'"
            $labelY = $choice.Y + 4 + $placement.FontSize
            $labelColor = if ($position.Highest) { $script:colorCost } elseif ($position.Focus -or $position.Reference) { $script:colorImprove } else { $script:colorPoint }
            foreach ($line in $placement.Lines) {
                Add-SvgText ($choice.X + $choice.W / 2) $labelY $line $placement.FontSize $labelColor 'middle' 700
                $labelY += $placement.LineHeight
            }
        }
        Add-Fragment '</g>'
    }
    $lineY = $summaryY
    foreach ($line in $summaryLines) {
        Add-SvgText $X $lineY $line $summarySize $script:colorSecondary
        $lineY += $summaryLine
    }
    if ($dense) {
        $legendY = $cursor
        $legendBlock = Add-Wrapped-Block $X $legendY $legendHeading 11 $script:colorText ($RegionWidth - 4) 16 'start' 700
        $legendY += $legendBlock.Height + 2
        $columns = if ($Mobile) { 1 } else { 2 }
        $cell = ($RegionWidth - 12 * ($columns - 1)) / $columns
        for ($g = 0; $g -lt $groups.Count; $g++) {
            $ids = @($groups[$g].Points | ForEach-Object { $_.Configuration.Id }) -join ' · '
            $item = "$($g + 1). $ids · $(Format-Rat $groups[$g].Metric 12) $($Model.Metric.Unit) · $(Format-Rat $groups[$g].Power 12) W"
            if ($columns -eq 1) {
                $block = Add-Wrapped-Block $X $legendY $item 10 $script:colorSecondary $cell 15
                $legendY += $block.Height + 3
            }
            else {
                $column = $g % 2
                $row = [math]::Floor($g / 2)
                $null = Add-Wrapped-Block ($X + $column * ($cell + 12)) ($legendY + $row * 34) $item 10 $script:colorSecondary $cell 15
            }
        }
    }
    Add-Fragment '</g>'
    return $totalHeight
}

function Get-Direction-Title($Model, $Entries, [string]$Property, [string]$Role) {
    $positive = 0; $negative = 0
    foreach ($entry in $Entries) {
        if (!$entry.Valid) { continue }
        $comparison = Compare-Rat $entry.$Property (New-Rat 0 1)
        if ($comparison -gt 0) { $positive++ } elseif ($comparison -lt 0) { $negative++ }
    }
    $label = if ($Role -eq 'power') { $Model.Power.Label } else { $Model.Metric.Label }
    if ($positive -gt 0 -and $negative -eq 0) { return $label + '增加' }
    if ($negative -gt 0 -and $positive -eq 0) { return $label + '减少' }
    if ($positive -eq 0 -and $negative -eq 0) { return $label + '变化（持平）' }
    return $label + '变化'
}
function Format-Adjacent-Delta($Model, $Value, [string]$Role) {
    if ($null -eq $Value) { return '无法比较' }
    $comparison = Compare-Rat $Value (New-Rat 0 1)
    if ($comparison -eq 0) { return '0' }
    $magnitude = Format-Rat (Abs-Rat $Value) 12
    $sign = if ($comparison -gt 0) { '+' } else { '−' }
    $unit = if ($Role -ceq 'metric') {
        if ($Model.Metric.Unit -ceq '%') { '个百分点' } else { $Model.Metric.Unit }
    } elseif ($Role -ceq 'power') { 'W' } else { $Model.Temperature.Unit }
    return "$sign$magnitude $unit"
}
function Get-Delta-Color($Value, [string]$Role) {
    $comparison = Compare-Rat $Value (New-Rat 0 1)
    if ($comparison -eq 0) { return $script:colorNeutral }
    $improves = if ($Role -ceq 'power') { $comparison -lt 0 } else { $comparison -gt 0 }
    if ($improves) { return $script:colorImprove }
    return $script:colorCost
}
function Get-Config-Lookup($Model) {
    $map = [hashtable]::new([StringComparer]::Ordinal)
    foreach ($configuration in $Model.Configurations) { $map[$configuration.Id] = $configuration }
    return $map
}
function Draw-Adjacent-Region($Model, $Analysis, [bool]$Mobile, [double]$X,
    [double]$Y, [double]$RegionWidth) {
    if ($Analysis.Mode -ne 'compare' -or !$Model.OrderProvided -or
        $Model.Order.Count -lt 2) { return 0 }
    $entries = @($Analysis.Adjacent.ToArray())
    if ($entries.Count -eq 0) { return 0 }
    $valid = @($entries | Where-Object { $_.Valid })
    $metricValues = [Collections.Generic.List[object]]::new()
    $powerValues = [Collections.Generic.List[object]]::new()
    $zero = New-Rat 0 1
    $metricValues.Add($zero); $powerValues.Add($zero)
    foreach ($entry in $valid) {
        $metricValues.Add($entry.MetricDelta); $powerValues.Add($entry.PowerDelta)
    }
    $metricDomain = Get-Nice-Domain $metricValues $(if ($Mobile) { 3 } else { 5 })
    $powerDomain = Get-Nice-Domain $powerValues $(if ($Mobile) { 3 } else { 5 })
    $powerTitle = Get-Direction-Title $Model $entries 'PowerDelta' 'power'
    $metricTitle = Get-Direction-Title $Model $entries 'MetricDelta' 'metric'
    $powerTitleColor = if ($powerTitle.EndsWith('增加')) { $script:colorCost } elseif ($powerTitle.EndsWith('减少')) { $script:colorImprove } else { $script:colorText }
    $metricTitleColor = if ($metricTitle.EndsWith('增加')) { $script:colorImprove } elseif ($metricTitle.EndsWith('减少')) { $script:colorCost } else { $script:colorText }
    $lookup = Get-Config-Lookup $Model
    $perPage = if ($Mobile) { 6 } else { 6 }
    $pageCount = [math]::Ceiling($entries.Count / $perPage)
    $nameWidth = if ($Mobile) { 82 } else { 146 }
    $columnWidth = ($RegionWidth - $nameWidth) / 2
    $originalY = $Y

    for ($page = 0; $page -lt $pageCount; $page++) {
        $first = $page * $perPage
        $last = [math]::Min($entries.Count - 1,$first + $perPage - 1)
        $pageEntries = @($entries[$first..$last])
        $title = "逐轮看$($Model.Power.Label)与$($Model.Metric.Label)变化"
        $titleSize = if ($Mobile) { 18 } else { 21 }
        $titleLine = if ($Mobile) { 24 } else { 25 }
        $titleLines = @(Wrap-Text $title $titleSize $RegionWidth)
        $titleHeight = $titleLines.Count * $titleLine + 9
        $columnTitleSize = if ($Mobile) { 12 } else { 14 }
        $columnTitleLine = if ($Mobile) { 16 } else { 18 }
        $powerTitleLines = @(Wrap-Text $powerTitle $columnTitleSize ($columnWidth - 12))
        $metricTitleLines = @(Wrap-Text $metricTitle $columnTitleSize ($columnWidth - 12))
        $columnHeaderHeight = [math]::Max($powerTitleLines.Count,$metricTitleLines.Count) * $columnTitleLine + 8
        $rowInfo = [Collections.Generic.List[object]]::new()
        $rowOrdinal = $first
        foreach ($entry in $pageEntries) {
            $rowOrdinal++
            $from = Get-Analysis-Row-Label $lookup[$entry.From]
            $to = Get-Analysis-Row-Label $lookup[$entry.To]
            $label = "$from → $to"
            $labelLines = @(Wrap-Text $label $(if ($Mobile) { 11 } else { 14 }) ($nameWidth - 14))
            if ($entry.Valid) { $reasonLines = @() }
            else {
                $reasonLines = @(Wrap-Text "在此断开：$($entry.Reason)" $(if ($Mobile) { 10 } else { 12 }) ($RegionWidth - $nameWidth - 10))
            }
            $height = [math]::Max(54,$labelLines.Count * $(if ($Mobile) { 17 } else { 19 }) + 20)
            if ($reasonLines.Count) {
                $height = [math]::Max($height,$reasonLines.Count * 18 + 18)
            }
            $rowInfo.Add([pscustomobject]@{ Entry=$entry; Row=$rowOrdinal; Label=$label; LabelLines=$labelLines; ReasonLines=$reasonLines; Height=$height })
        }
        $rowsHeight = ($rowInfo | Measure-Object Height -Sum).Sum
        $note = "$($Model.Power.Label)与$($Model.Metric.Label)分别按各自刻度比较。"
        $noteSize = if ($Mobile) { 11 } else { 12 }
        $noteLines = @(Wrap-Text $note $noteSize $RegionWidth)
        $noteHeight = $noteLines.Count * 16 + 4
        $pageHeight = $titleHeight + $columnHeaderHeight + $rowsHeight + $noteHeight + 6
        $pageIndicator = $pageCount -gt 1
        Add-Fragment "<g data-chart-region='adjacent' data-section='adjacent' data-page='$($page + 1)'>"

        $lineY = $Y + 26
        foreach ($line in $titleLines) {
            Add-SvgText $X $lineY $line $titleSize $script:colorText 'start' 700
            $lineY += $titleLine
        }
        if ($pageIndicator) {
            Add-SvgText ($X + $RegionWidth) ($Y + 26) "第 $($page + 1)/$pageCount 页" 10 $script:colorSecondary 'end'
        }
        $headersY = $Y + $titleHeight + 12
        $null = Add-Wrapped-Block $X $headersY '相邻配置' $columnTitleSize $script:colorSecondary $nameWidth $columnTitleLine
        $powerStart = $X + $nameWidth
        $metricStart = $powerStart + $columnWidth
        $pLinesY = $headersY
        foreach ($line in $powerTitleLines) {
            Add-SvgText $powerStart $pLinesY $line $columnTitleSize $powerTitleColor 'start' 700
            $pLinesY += $columnTitleLine
        }
        $mLinesY = $headersY
        foreach ($line in $metricTitleLines) {
            Add-SvgText $metricStart $mLinesY $line $columnTitleSize $metricTitleColor 'start' 700
            $mLinesY += $columnTitleLine
        }
        $headerBottom = $Y + $titleHeight + $columnHeaderHeight - 4
        Add-SvgLine $X $headerBottom ($X + $RegionWidth) $headerBottom $script:colorBorder
        $rowsTop = $Y + $titleHeight + $columnHeaderHeight
        $pStart = $powerStart + 8
        $pEnd = $powerStart + $columnWidth - 10
        $mStart = $metricStart + 8
        $mEnd = $metricStart + $columnWidth - 10
        $zeroPower = Map-Rational $zero $powerDomain.Low $powerDomain.High $pStart $pEnd
        $zeroMetric = Map-Rational $zero $metricDomain.Low $metricDomain.High $mStart $mEnd
        $rowTop = $rowsTop
        foreach ($info in $rowInfo) {
            $entry = $info.Entry
            $rowOffset = [math]::Max(0,($info.Height - 54) / 2)
            $labelBlockY = $rowTop + 21 + $rowOffset
            foreach ($line in $info.LabelLines) {
                Add-SvgText $X $labelBlockY $line $(if ($Mobile) { 11 } else { 14 }) $script:colorText 'start' 700 " data-role='adjacent-label' data-row='$($info.Row)'"
                $labelBlockY += $(if ($Mobile) { 17 } else { 19 })
            }
            if (!$entry.Valid) {
                $reasonY = $rowTop + 22 + $rowOffset
                foreach ($line in $info.ReasonLines) {
                    Add-SvgText ($powerStart + 4) $reasonY $line $(if ($Mobile) { 10 } else { 12 }) $script:colorCost 'start' 400 " data-role='adjacent-gap' data-row='$($info.Row)'"
                    $reasonY += 18
                }
            }
            else {
                Add-SvgLine $zeroPower ($rowTop + 4 + $rowOffset) $zeroPower ($rowTop + 19 + $rowOffset) $script:colorNeutral 1 " data-zero-line='power' data-zero-from='$([Security.SecurityElement]::Escape($entry.From))' data-zero-to='$([Security.SecurityElement]::Escape($entry.To))' data-row='$($info.Row)'"
                Add-SvgLine $zeroMetric ($rowTop + 4 + $rowOffset) $zeroMetric ($rowTop + 19 + $rowOffset) $script:colorNeutral 1 " data-zero-line='metric' data-zero-from='$([Security.SecurityElement]::Escape($entry.From))' data-zero-to='$([Security.SecurityElement]::Escape($entry.To))' data-row='$($info.Row)'"
                $barY = $rowTop + 8 + $rowOffset
                if (!(Test-RatZero $entry.PowerDelta)) {
                    $valueX = Map-Rational $entry.PowerDelta $powerDomain.Low $powerDomain.High $pStart $pEnd
                    Add-SvgRect ([math]::Min($zeroPower,$valueX)) $barY ([math]::Abs($valueX - $zeroPower)) 8 (Get-Delta-Color $entry.PowerDelta 'power') " data-adjacent-from='$([Security.SecurityElement]::Escape($entry.From))' data-adjacent-to='$([Security.SecurityElement]::Escape($entry.To))' data-series='power' data-row='$($info.Row)'"
                }
                if (!(Test-RatZero $entry.MetricDelta)) {
                    $valueX = Map-Rational $entry.MetricDelta $metricDomain.Low $metricDomain.High $mStart $mEnd
                    Add-SvgRect ([math]::Min($zeroMetric,$valueX)) $barY ([math]::Abs($valueX - $zeroMetric)) 8 (Get-Delta-Color $entry.MetricDelta 'metric') " data-adjacent-from='$([Security.SecurityElement]::Escape($entry.From))' data-adjacent-to='$([Security.SecurityElement]::Escape($entry.To))' data-series='metric' data-row='$($info.Row)'"
                }
                $powerText = Format-Adjacent-Delta $Model $entry.PowerDelta 'power'
                $metricText = Format-Adjacent-Delta $Model $entry.MetricDelta 'metric'
                Add-SvgText $pStart ($rowTop + 42 + $rowOffset) $powerText (Get-Fit-FontSize $powerText $(if ($Mobile) { 10 } else { 12 }) ($pEnd - $pStart) 8) (Get-Delta-Color $entry.PowerDelta 'power') 'start' 700 " data-role='adjacent-value' data-series='power' data-row='$($info.Row)'"
                Add-SvgText $mStart ($rowTop + 42 + $rowOffset) $metricText (Get-Fit-FontSize $metricText $(if ($Mobile) { 10 } else { 12 }) ($mEnd - $mStart) 8) (Get-Delta-Color $entry.MetricDelta 'metric') 'start' 700 " data-role='adjacent-value' data-series='metric' data-row='$($info.Row)'"
            }
            if ($rowTop -gt $rowsTop) {
                Add-SvgLine $X $rowTop ($X + $RegionWidth) $rowTop $script:colorBorder
            }
            $rowTop += $info.Height
        }
        $noteY = $rowsTop + $rowsHeight + 17
        foreach ($line in $noteLines) {
            Add-SvgText $X $noteY $line $noteSize $script:colorSecondary
            $noteY += 16
        }
        Add-Fragment "<g data-power-domain='$(Format-Rat $powerDomain.Low 12)|$(Format-Rat $powerDomain.High 12)' data-metric-domain='$(Format-Rat $metricDomain.Low 12)|$(Format-Rat $metricDomain.High 12)' data-power-x0='$(Px $pStart)' data-power-x1='$(Px $pEnd)' data-metric-x0='$(Px $mStart)' data-metric-x1='$(Px $mEnd)'></g>"
        Add-Fragment '</g>'
        $Y += $pageHeight
    }
    return $Y - $originalY
}
function Draw-DesktopSharedAnalysis($Model, $Analysis, [double]$Y) {
    $leftX = 48; $leftWidth = 584
    $rightX = 658; $rightWidth = 494
    $title = "$($Model.Power.Label)与$($Model.Metric.Label)"
    $rightTitle = "逐轮看$($Model.Power.Label)与$($Model.Metric.Label)变化"
    $titleSize = 21
    $titleBaseline = $Y + 28
    $leftTitleLines = @(Wrap-Text $title $titleSize $leftWidth)
    $rightTitleLines = @(Wrap-Text $rightTitle $titleSize $rightWidth)
    $extraTitleHeight = ([math]::Max($leftTitleLines.Count,$rightTitleLines.Count) - 1) * 25
    $caption = "越靠左上：$($Model.Power.Label)更低、$($Model.Metric.Label)更高"
    $captionLines = @(Wrap-Text $caption 13 $leftWidth)
    $captionBaseline = $Y + 52 + $extraTitleHeight
    $axisBaseline = $captionBaseline + ($captionLines.Count - 1) * 18 + 24
    $frameTop = $axisBaseline + 18

    $entries = @($Analysis.Adjacent.ToArray())
    $nameWidth = 142
    $lookup = Get-Config-Lookup $Model
    $rowBaseHeights = [Collections.Generic.List[double]]::new()
    foreach ($entry in $entries) {
        $rowLabel = "$(Get-Analysis-Row-Label $lookup[$entry.From]) → $(Get-Analysis-Row-Label $lookup[$entry.To])"
        $rowLabelLines = @(Wrap-Text $rowLabel 14 ($nameWidth - 14))
        $rowNeeded = [math]::Max(52,$rowLabelLines.Count * 20 + 20)
        if (!$entry.Valid) {
            $reasonLines = @(Wrap-Text "在此断开：$($entry.Reason)" 12 ($rightWidth - $nameWidth - 12))
            $rowNeeded = [math]::Max($rowNeeded,$reasonLines.Count * 18 + 24)
        }
        $rowBaseHeights.Add($rowNeeded)
    }
    $baseRowsHeight = ($rowBaseHeights | Measure-Object -Sum).Sum
    $bodyHeight = [math]::Max(250,$baseRowsHeight)
    $frameBottom = $frameTop + $bodyHeight
    Add-Fragment "<g data-chart-region='scatter' data-section='scatter'>"
    Add-Fragment "<g data-chart-region='adjacent' data-section='adjacent'>"

    # Shared title and description grid.
    $lineY = $titleBaseline
    foreach ($line in $leftTitleLines) {
        Add-SvgText $leftX $lineY $line $titleSize $script:colorText 'start' 700 " data-role='analysis-title' data-side='left'"
        $lineY += 25
    }
    $lineY = $titleBaseline
    foreach ($line in $rightTitleLines) {
        Add-SvgText $rightX $lineY $line $titleSize $script:colorText 'start' 700 " data-role='analysis-title' data-side='right'"
        $lineY += 25
    }
    $lineY = $captionBaseline
    foreach ($line in $captionLines) {
        Add-SvgText $leftX $lineY $line 13 $script:colorSecondary
        $lineY += 18
    }
    Add-SvgText $leftX $axisBaseline $Model.Metric.Label 15 $script:colorSecondary 'start' 400 " data-role='scatter-y-title'"

    # Right-side columns use one left edge for heading, bar origin text and values.
    $columnWidth = ($rightWidth - $nameWidth) / 2
    $powerColumnX = $rightX + $nameWidth + 8
    $metricColumnX = $powerColumnX + $columnWidth
    $powerEnd = $powerColumnX + $columnWidth - 12
    $metricEnd = $metricColumnX + $columnWidth - 12
    $powerTitle = Get-Direction-Title $Model $entries 'PowerDelta' 'power'
    $metricTitle = Get-Direction-Title $Model $entries 'MetricDelta' 'metric'
    $powerTitleColor = if ($powerTitle.EndsWith('增加')) { $script:colorCost } elseif ($powerTitle.EndsWith('减少')) { $script:colorImprove } else { $script:colorText }
    $metricTitleColor = if ($metricTitle.EndsWith('增加')) { $script:colorImprove } elseif ($metricTitle.EndsWith('减少')) { $script:colorCost } else { $script:colorText }
    $columnBaseline = $captionBaseline + 8
    Add-SvgText $rightX $columnBaseline '相邻配置' 14 $script:colorSecondary
    Add-SvgText $powerColumnX $columnBaseline $powerTitle 14 $powerTitleColor 'start' 700
    Add-SvgText $metricColumnX $columnBaseline $metricTitle 14 $metricTitleColor 'start' 700

    # Scatter domain and groups. Data coordinates remain exact and are mapped
    # into a padded plotting rectangle inside the shared frame.
    $frameRight = $leftX + $leftWidth
    $metricValues = [Collections.Generic.List[object]]::new()
    $powerValues = [Collections.Generic.List[object]]::new()
    foreach ($point in $Analysis.GatedPoints) {
        $metricValues.Add($point.Evidence.MetricMean); $powerValues.Add($point.Evidence.PowerMean)
    }
    $metricDomain = Get-Nice-Domain $metricValues 5
    $powerDomain = Get-Nice-Domain $powerValues 5
    $maxYTickWidth = 0.0
    foreach ($tick in $metricDomain.Ticks) {
        $maxYTickWidth = [math]::Max($maxYTickWidth,(Measure-TextWidth (Format-Tick-Rational $tick $metricDomain.Step) 11))
    }
    $frameLeft = $leftX + [math]::Max(64,$maxYTickWidth + 14)
    $frameWidth = $frameRight - $frameLeft
    $dataPad = 16
    $dataX0 = $frameLeft + $dataPad; $dataX1 = $frameRight - $dataPad
    $dataTop = $frameTop + $dataPad; $dataBottom = $frameBottom - $dataPad
    Add-SvgRect $frameLeft $frameTop $frameWidth $bodyHeight 'none' " stroke='$($script:colorBorder)' stroke-width='1' data-frame='scatter'"
    $yTickGutter = 7
    foreach ($point in $Analysis.GatedPoints) {
        $pointX = Map-Rational $point.Evidence.PowerMean $powerDomain.Low $powerDomain.High $dataX0 $dataX1
        if ($pointX - $dataX0 -lt 18) { $yTickGutter = 20; break }
    }
    foreach ($tick in $metricDomain.Ticks) {
        $tickY = Map-Rational $tick $metricDomain.Low $metricDomain.High $dataBottom $dataTop
        Add-SvgLine $dataX0 $tickY $dataX1 $tickY $script:colorBorder 1 " data-grid='horizontal'"
        Add-SvgText ($dataX0 - $yTickGutter) ($tickY + 4) (Format-Tick-Rational $tick $metricDomain.Step) 11 $script:colorSecondary 'end'
    }
    $powerTicks = @($powerDomain.Ticks)
    $crowdedPowerEdges = $false
    if ($powerTicks.Count -gt 2) {
        $firstTickHalf = (Measure-TextWidth (Format-Tick-Rational $powerTicks[0] $powerDomain.Step) 11) / 2
        $lastTickHalf = (Measure-TextWidth (Format-Tick-Rational $powerTicks[$powerTicks.Count - 1] $powerDomain.Step) 11) / 2
        $crowdedPowerEdges = ($dataX0 - $firstTickHalf -lt $frameLeft + 2) -or
            ($dataX1 + $lastTickHalf -gt $frameRight - 2)
    }
    for ($tickIndex = 0; $tickIndex -lt $powerTicks.Count; $tickIndex++) {
        $tick = $powerTicks[$tickIndex]
        $tickX = Map-Rational $tick $powerDomain.Low $powerDomain.High $dataX0 $dataX1
        Add-SvgLine $tickX $dataTop $tickX $dataBottom $script:colorBorder 1 " data-grid='vertical'"
        # Preserve both exact range endpoints when long decimal ticks need
        # edge-aware anchors; omit crowded interior captions rather than
        # letting them overlap each other or the adjacent chart.
        if ($crowdedPowerEdges -and $tickIndex -gt 0 -and
            $tickIndex -lt $powerTicks.Count - 1) {
            continue
        }
        $tickText = Format-Tick-Rational $tick $powerDomain.Step
        $tickAnchor = 'middle'
        $tickHalfWidth = (Measure-TextWidth $tickText 11) / 2
        if ($tickX + $tickHalfWidth -gt $frameRight - 2) {
            $tickAnchor = 'end'
        }
        elseif ($tickX - $tickHalfWidth -lt $frameLeft + 2) {
            $tickAnchor = 'start'
        }
        Add-SvgText $tickX ($frameBottom + 18) $tickText 11 $script:colorSecondary $tickAnchor
    }
    Add-Fragment "<g data-scatter-scale='true' data-x-low='$(Format-Rat $powerDomain.Low 12)' data-x-high='$(Format-Rat $powerDomain.High 12)' data-y-low='$(Format-Rat $metricDomain.Low 12)' data-y-high='$(Format-Rat $metricDomain.High 12)' data-x0='$(Px $dataX0)' data-x1='$(Px $dataX1)' data-y-top='$(Px $dataTop)' data-y-bottom='$(Px $dataBottom)'></g>"
    $groups = [Collections.Generic.List[object]]::new()
    $groupMap = [hashtable]::new([StringComparer]::Ordinal)
    foreach ($point in $Analysis.GatedPoints) {
        $key = "$($point.Evidence.MetricMean.N)/$($point.Evidence.MetricMean.D)|$($point.Evidence.PowerMean.N)/$($point.Evidence.PowerMean.D)"
        if ($groupMap.ContainsKey($key)) { $groupMap[$key].Points.Add($point) }
        else {
            $group = [pscustomobject]@{ Points=[Collections.Generic.List[object]]::new(); Metric=$point.Evidence.MetricMean; Power=$point.Evidence.PowerMean }
            $group.Points.Add($point); $groupMap[$key]=$group; $groups.Add($group)
        }
    }
    $positioned = [Collections.Generic.List[object]]::new()
    foreach ($group in $groups) {
        $ids = @($group.Points | ForEach-Object { $_.Configuration.Id })
        $positioned.Add([pscustomobject]@{
            Group=$group; Ids=$ids
            X=(Map-Rational $group.Power $powerDomain.Low $powerDomain.High $dataX0 $dataX1)
            Y=(Map-Rational $group.Metric $metricDomain.Low $metricDomain.High $dataBottom $dataTop)
            Highest=(@($ids | Where-Object { $Analysis.Highest.Contains($_) }).Count -gt 0)
            Focus=(@($ids | Where-Object { $script:focusIds.Contains($_) }).Count -gt 0)
            Reference=($null -ne $Analysis.Reference -and $ids.Contains($Analysis.Reference))
        })
    }
    $markerBoxes = [Collections.Generic.List[object]]::new()
    for ($i=0; $i-lt $positioned.Count; $i++) {
        $p=$positioned[$i]
        $r=if($p.Focus-or$p.Reference){13}elseif($p.Highest){7}else{5}
        $markerBoxes.Add([pscustomobject]@{X=$p.X-$r-4;Y=$p.Y-$r-4;W=2*($r+4);H=2*($r+4);Owner=$i})
    }
    $labelBoxes=[Collections.Generic.List[object]]::new();$placements=@{}
    if ($positioned.Count -le 12) {
        for ($i=0;$i-lt$positioned.Count;$i++) {
            $p=$positioned[$i];$text=(@($p.Ids|ForEach-Object{Get-Point-DisplayLabel $_}))-join' · '
            $lines=@(Wrap-Text $text 12 136);$tw=0;foreach($line in $lines){$tw=[math]::Max($tw,(Measure-TextWidth $line 12))}
            $bw=$tw+8;$bh=$lines.Count*15+8;$chosen=$null
            for($lane=0;$lane-lt32-and$null-eq$chosen;$lane++){
                $ring=[math]::Floor(($lane+2)/2);$distance=17+($ring-1)*22;$above=(($lane%2)-eq0)
                foreach($shift in @(0.0,-0.45,0.45)){
                    $bx=[math]::Max($dataX0,[math]::Min($dataX1-$bw,$p.X-$bw/2+$shift*$bw))
                    $by=if($above){$p.Y-$distance-$bh}else{$p.Y+$distance}
                    $by=[math]::Max($dataTop,[math]::Min($dataBottom-$bh,$by))
                    $b=[pscustomobject]@{X=$bx;Y=$by;W=$bw;H=$bh};$bad=$false
                    foreach($m in $markerBoxes){if(Test-BoxOverlap $b $m 2){$bad=$true;break}}
                    if(!$bad){foreach($o in $labelBoxes){if(Test-BoxOverlap $b $o 4){$bad=$true;break}}}
                    if($bad){continue}
                    $ax=[math]::Max($b.X,[math]::Min($b.X+$b.W,$p.X));$ay=[math]::Max($b.Y,[math]::Min($b.Y+$b.H,$p.Y))
                    $dx=$ax-$p.X;$dy=$ay-$p.Y;$len=[math]::Sqrt($dx*$dx+$dy*$dy);if($len-lt1){continue}
                    $clear=if($p.Focus-or$p.Reference){14.5}elseif($p.Highest){9}else{6.5}
                    $sx=$p.X+$dx/$len*$clear;$sy=$p.Y+$dy/$len*$clear;$blocked=$false
                    foreach($m in $markerBoxes){if($m.Owner-ne$i-and(Test-SegmentBox $sx $sy $ax $ay $m 1)){$blocked=$true;break}}
                    if(!$blocked){foreach($o in $labelBoxes){if(Test-SegmentBox $sx $sy $ax $ay $o 2){$blocked=$true;break}}}
                    if($blocked){continue}
                    $chosen=[pscustomobject]@{Box=$b;Lines=$lines;StartX=$sx;StartY=$sy;AnchorX=$ax;AnchorY=$ay};$labelBoxes.Add($b);break
                }
            }
            if($null-ne$chosen){$placements[$i]=$chosen}
        }
    }
    for($i=0;$i-lt$positioned.Count;$i++){
        $p=$positioned[$i];$machine=$p.Ids-join' · ';$label=(@($p.Ids|ForEach-Object{Get-Point-DisplayLabel $_}))-join' · '
        Add-Fragment "<g data-point-ids='$([Security.SecurityElement]::Escape($machine))' data-metric='$(Format-Rat $p.Group.Metric 12)' data-power='$(Format-Rat $p.Group.Power 12)' data-cx='$(Px $p.X)' data-cy='$(Px $p.Y)'>"
        if($placements.ContainsKey($i)){$q=$placements[$i];Add-SvgLine $q.StartX $q.StartY $q.AnchorX $q.AnchorY $script:colorBorder 1 " data-leader='true'"}
        if($p.Focus-or$p.Reference){$ring=if($p.Focus){$script:colorImprove}else{$script:colorText};Add-SvgCircle $p.X $p.Y 13 '#173b3b' " stroke='$ring' stroke-width='1.5'"}
        if($p.Highest){$d="M$(Px $p.X) $(Px ($p.Y-7)) l7 7 l-7 7 l-7 -7 Z";Add-Fragment "<path d='$d' fill='$($script:colorCost)' data-marker='highest'/>"}
        else{$fill=if($p.Focus-or$p.Reference){$script:colorImprove}else{$script:colorPoint};Add-SvgCircle $p.X $p.Y 5 $fill " data-marker='point'"}
        if($positioned.Count-gt12){Add-SvgText $p.X ($p.Y+3.2) ([string]($i+1)) 9 $script:colorBackground 'middle' 700}
        elseif($placements.ContainsKey($i)){$q=$placements[$i];Add-SvgRect $q.Box.X $q.Box.Y $q.Box.W $q.Box.H $script:colorBackground " data-label-background='true'";$color=if($p.Highest){$script:colorCost}elseif($p.Focus-or$p.Reference){$script:colorImprove}else{$script:colorPoint};$ly=$q.Box.Y+4+12;$ly=18+$q.Box.Y;foreach($line in $q.Lines){Add-SvgText ($q.Box.X+$q.Box.W/2) $ly $line 12 $color 'middle' 700;$ly+=15}}
        Add-Fragment '</g>'
    }
    Add-SvgText $frameRight ($frameBottom + 42) "$($Model.Power.Label)（W）" 14 $script:colorSecondary 'end'

    # Right data grid shares frameTop/frameBottom with the scatter frame.
    $zero=New-Rat 0 1
    $pv=[Collections.Generic.List[object]]::new();$mv=[Collections.Generic.List[object]]::new();$pv.Add($zero);$mv.Add($zero)
    foreach($e in $entries){if($e.Valid){$pv.Add($e.PowerDelta);$mv.Add($e.MetricDelta)}}
    $pd=Get-Nice-Domain $pv 5;$md=Get-Nice-Domain $mv 5
    $zeroP=Map-Rational $zero $pd.Low $pd.High $powerColumnX $powerEnd
    $zeroM=Map-Rational $zero $md.Low $md.High $metricColumnX $metricEnd
    $extraRowHeight = ($bodyHeight - $baseRowsHeight) / [math]::Max(1,$entries.Count)
    Add-SvgLine $rightX $frameTop ($rightX+$rightWidth) $frameTop $script:colorBorder
    $rowTop=$frameTop
    for($ri=0;$ri-lt$entries.Count;$ri++){
        $rowHeight=$rowBaseHeights[$ri]+$extraRowHeight
        $e=$entries[$ri];$row=($ri+1);$center=$rowTop+$rowHeight/2
        $label=(Get-Analysis-Row-Label $lookup[$e.From])+' → '+(Get-Analysis-Row-Label $lookup[$e.To])
        if($ri-gt0){Add-SvgLine $rightX $rowTop ($rightX+$rightWidth) $rowTop $script:colorBorder}
        if(!$e.Valid){Add-SvgText $rightX ($center+5) $label 14 $script:colorText 'start' 700 " data-role='adjacent-label' data-row='$row'";Add-SvgText $powerColumnX ($center+4) "在此断开：$($e.Reason)" 12 $script:colorCost 'start' 400 " data-role='adjacent-gap' data-row='$row'"}
        else{
            Add-SvgText $rightX ($center+5) $label 14 $script:colorText 'start' 700 " data-role='adjacent-label' data-row='$row'"
            $barY=$center-15
            Add-SvgLine $zeroP ($center-18) $zeroP ($center-4) $script:colorNeutral 1 " data-zero-line='power' data-row='$row'"
            Add-SvgLine $zeroM ($center-18) $zeroM ($center-4) $script:colorNeutral 1 " data-zero-line='metric' data-row='$row'"
            if(!(Test-RatZero $e.PowerDelta)){$vx=Map-Rational $e.PowerDelta $pd.Low $pd.High $powerColumnX $powerEnd;Add-SvgRect ([math]::Min($zeroP,$vx)) $barY ([math]::Abs($vx-$zeroP)) 8 (Get-Delta-Color $e.PowerDelta 'power') " data-series='power' data-role='adjacent-bar' data-row='$row'"}
            if(!(Test-RatZero $e.MetricDelta)){$vx=Map-Rational $e.MetricDelta $md.Low $md.High $metricColumnX $metricEnd;Add-SvgRect ([math]::Min($zeroM,$vx)) $barY ([math]::Abs($vx-$zeroM)) 8 (Get-Delta-Color $e.MetricDelta 'metric') " data-series='metric' data-role='adjacent-bar' data-row='$row'"}
            $pt=Format-Adjacent-Delta $Model $e.PowerDelta 'power';$mt=Format-Adjacent-Delta $Model $e.MetricDelta 'metric'
            Add-SvgText $powerColumnX ($center+15) $pt (Get-Fit-FontSize $pt 12 ($powerEnd-$powerColumnX) 8) (Get-Delta-Color $e.PowerDelta 'power') 'start' 700 " data-role='adjacent-value' data-series='power' data-row='$row'"
            Add-SvgText $metricColumnX ($center+15) $mt (Get-Fit-FontSize $mt 12 ($metricEnd-$metricColumnX) 8) (Get-Delta-Color $e.MetricDelta 'metric') 'start' 700 " data-role='adjacent-value' data-series='metric' data-row='$row'"
        }
        $rowTop += $rowHeight
    }
    Add-SvgLine $rightX $frameBottom ($rightX+$rightWidth) $frameBottom $script:colorBorder
    $note="$($Model.Power.Label)与$($Model.Metric.Label)分别按各自刻度比较。"
    Add-SvgText $rightX ($frameBottom+42) $note 12 $script:colorSecondary
    Add-Fragment "<g data-power-domain='$(Format-Rat $pd.Low 12)|$(Format-Rat $pd.High 12)' data-metric-domain='$(Format-Rat $md.Low 12)|$(Format-Rat $md.High 12)' data-power-x0='$(Px $powerColumnX)' data-power-x1='$(Px $powerEnd)' data-metric-x0='$(Px $metricColumnX)' data-metric-x1='$(Px $metricEnd)'></g>"
    Add-Fragment '</g></g>'
    return $frameBottom + 64
}

function Draw-Analysis-Row($Model, $Analysis, [bool]$Mobile, [double]$Y) {
    if ($Analysis.Mode -ne 'compare') { return $Y }
    $hasAdjacent = ($Model.OrderProvided -and $Model.Order.Count -ge 2)
    if ($Mobile) {
        $height = Draw-Scatter-Region $Model $Analysis $true 18 $Y 354
        $Y += $height + 12
        if ($hasAdjacent) {
            $height = Draw-Adjacent-Region $Model $Analysis $true 18 $Y 354
            $Y += $height
        }
        return $Y + 10
    }
    if ($hasAdjacent) {
        if ($Analysis.Adjacent.Count -le 8) {
            return (Draw-DesktopSharedAnalysis $Model $Analysis $Y)
        }
        $leftHeight = Draw-Scatter-Region $Model $Analysis $false 48 $Y 584
        $rightHeight = Draw-Adjacent-Region $Model $Analysis $false 658 $Y 494
        return $Y + [math]::Max($leftHeight,$rightHeight) + 16
    }
    $height = Draw-Scatter-Region $Model $Analysis $false 48 $Y 1104
    return $Y + $height + 16
}
function Get-Record-Table-Values($Model, $Evidence) {
    $metric = if ($Evidence.DisplayMetric.Available) {
        Format-Rat $Evidence.DisplayMetric.Mean 12
    } else { '—' }
    $power = if ($Evidence.DisplayPower.Available) {
        Format-Rat $Evidence.DisplayPower.Mean 12
    } else { '—' }
    $temperature = '—'
    if ($Evidence.DisplayTemperature.Available) {
        $temperature = Format-Rat $Evidence.DisplayTemperature.Mean 12
        if ($Evidence.DisplayTemperature.Kind -ceq 'round' -and
            $Evidence.DisplayTemperature.Count -lt $Evidence.DisplayTemperature.Total) {
            $temperature += "（$($Evidence.DisplayTemperature.Count)/$($Evidence.DisplayTemperature.Total)）"
        }
    }
    return [pscustomobject]@{ Metric=$metric; Power=$power; Temperature=$temperature }
}
function Get-Record-EmphasisColor($Analysis, [string]$Id, [int]$FailedCount) {
    if ($FailedCount -gt 0) { return $script:colorCost }
    if ($Analysis.Highest.Contains($Id)) { return $script:colorCost }
    if ($script:focusIds.Contains($Id) -or $Id -ceq $Analysis.Reference) {
        return $script:colorImprove
    }
    return $script:colorPoint
}
function Draw-Compact-Records($Model, $Analysis, [bool]$Mobile, [double]$Y) {
    $margin = if ($Mobile) { 18 } else { 48 }
    $width = if ($Mobile) { 390 } else { 1200 }
    $content = $width - 2 * $margin
    $titleSize = if ($Mobile) { 18 } else { 21 }
    $tableConfigurations = @($Model.Configurations | Where-Object {
        $value = $Analysis.Evidence[$_.Id]
        $value.DisplayMetric.Available -or $value.DisplayPower.Available -or
            $value.DisplayTemperature.Available
    })
    $count = $tableConfigurations.Count
    if ($count -eq 0) {
        Add-Fragment "<g data-section='records' data-page='1'>"
        Add-SvgText $margin ($Y + 22) '各配置记录' $titleSize $script:colorText 'start' 700
        Add-SvgText $margin ($Y + 48) '没有可展示的有效原值；失败与缺口见下方。' 14 $script:colorSecondary
        Add-Fragment '</g>'
        return $Y + 60
    }
    if (!$Mobile) {
        $labelWidth = 164
        $perPage = 6
        $pageCount = [math]::Ceiling($count / $perPage)
        for ($page = 0; $page -lt $pageCount; $page++) {
            $first = $page * $perPage
            $last = [math]::Min($count - 1,$first + $perPage - 1)
            $pageConfigs = @($tableConfigurations[$first..$last])
            $columnCount = $pageConfigs.Count
            $columnWidth = ($content - $labelWidth) / $columnCount
            $nameSize = if ($columnCount -le 4) { 18 } else { 16 }
            $nameLine = if ($columnCount -le 4) { 24 } else { 22 }
            $nameBlocks = @()
            $nameLines = 1
            foreach ($configuration in $pageConfigs) {
                $block = @(Wrap-Text (Get-Config-Reference $configuration) $nameSize ($columnWidth - 12))
                $nameBlocks += ,$block
                $nameLines = [math]::Max($nameLines,$block.Count)
            }
            $metricLabelLines = @(Wrap-Text $Model.Metric.Label 15 ($labelWidth - 12))
            $combinedLabel = "$($Model.Power.Label) / $($Model.Temperature.Label)"
            $combinedLabelLines = @(Wrap-Text $combinedLabel 15 ($labelWidth - 12))
            $headerHeight = $nameLines * $nameLine + 14
            $metricRowHeight = [math]::Max(40,$metricLabelLines.Count * 20 + 18)
            $combinedRowHeight = [math]::Max(38,$combinedLabelLines.Count * 20 + 12)
            $heading = if ($page -eq 0) { '各配置记录' } else { '各配置记录（续）' }
            Add-Fragment "<g data-section='records' data-page='$($page + 1)'>"
            Add-SvgText $margin ($Y + 22) $heading $titleSize $script:colorText 'start' 700
            if ($pageCount -gt 1) {
                Add-SvgText ($width - $margin) ($Y + 21) "$($page + 1)/$pageCount" 11 $script:colorSecondary 'end'
            }
            $tableTop = $Y + 36
            $tableBottom = $tableTop + $headerHeight + $metricRowHeight + $combinedRowHeight
            Add-SvgLine $margin ($tableTop + $headerHeight) ($width - $margin) ($tableTop + $headerHeight) $script:colorBorder
            foreach ($index in 0..($pageConfigs.Count - 1)) {
                $configuration = $pageConfigs[$index]
                $evidence = $Analysis.Evidence[$configuration.Id]
                Add-Fragment "<g data-configuration='$([Security.SecurityElement]::Escape($configuration.Id))'></g>"
                $color = Get-Record-EmphasisColor $Analysis $configuration.Id $evidence.FailedCount
                $columnX = $margin + $labelWidth + $index * $columnWidth
                $lineY = $tableTop + 22
                foreach ($line in $nameBlocks[$index]) {
                    Add-SvgText $columnX $lineY $line $nameSize $color 'start' 700 " data-role='table-header' data-field='configuration' data-column='$index' data-anchor='start'"
                    $lineY += $nameLine
                }
                $values = Get-Record-Table-Values $Model $evidence
                $valueColor = if ($evidence.FailedCount -gt 0 -or $Analysis.Highest.Contains($configuration.Id)) {
                    $color
                } else { $script:colorText }
                $metricText = if ($values.Metric -ceq '—') { '—' } else { "$($values.Metric) $($Model.Metric.Unit)" }
                $combinedText = if ($values.Power -ceq '—' -and $values.Temperature -ceq '—') { '—' }
                    elseif ($values.Power -ceq '—') { "— / $($values.Temperature) $($Model.Temperature.Unit)" }
                    elseif ($values.Temperature -ceq '—') { "$($values.Power) W / —" }
                    else { "$($values.Power) W / $($values.Temperature) $($Model.Temperature.Unit)" }
                Add-SvgText $columnX ($tableTop + $headerHeight + 30) $metricText (Get-Fit-FontSize $metricText 19 ($columnWidth - 12) 10) $valueColor 'start' 700 " data-role='table-cell' data-field='metric' data-column='$index' data-anchor='start'"
                Add-SvgText $columnX ($tableTop + $headerHeight + $metricRowHeight + 25) $combinedText (Get-Fit-FontSize $combinedText 15 ($columnWidth - 12) 9) $valueColor 'start' 400 " data-role='table-cell' data-field='power-temperature' data-column='$index' data-anchor='start'"
            }
            $labelX = $margin
            $labelY = $tableTop + $headerHeight + 30
            foreach ($line in $metricLabelLines) {
                Add-SvgText $labelX $labelY $line 15 $script:colorSecondary 'start' 400 " data-role='table-row-label' data-field='metric'"
                $labelY += 20
            }
            $labelY = $tableTop + $headerHeight + $metricRowHeight + 25
            foreach ($line in $combinedLabelLines) {
                Add-SvgText $labelX $labelY $line 15 $script:colorSecondary 'start' 400 " data-role='table-row-label' data-field='power-temperature'"
                $labelY += 20
            }
            Add-SvgLine $margin $tableBottom ($width - $margin) $tableBottom $script:colorBorder
            Add-Fragment '</g>'
            $Y = $tableBottom + 14
        }
        return $Y
    }

    $perPage = 12
    $pageCount = [math]::Ceiling($count / $perPage)
    $configRight = 132
    $metricRight = 168
    $powerRight = 286
    $tempRight = 372
    $metricHeader = "$($Model.Metric.Label)（$($Model.Metric.Unit)）"
    $powerHeader = "$($Model.Power.Label)（W）"
    $tempHeader = "$($Model.Temperature.Label)（$($Model.Temperature.Unit)）"
    $metricHeaderLines = @(Wrap-Text $metricHeader 11 82)
    $powerHeaderLines = @(Wrap-Text $powerHeader 11 112)
    $tempHeaderLines = @(Wrap-Text $tempHeader 11 82)
    $headerLines = [math]::Max(1,[math]::Max($metricHeaderLines.Count,[math]::Max($powerHeaderLines.Count,$tempHeaderLines.Count)))
    $headerHeight = $headerLines * 15 + 10
    for ($page = 0; $page -lt $pageCount; $page++) {
        $first = $page * $perPage
        $last = [math]::Min($count - 1,$first + $perPage - 1)
        $pageConfigs = @($tableConfigurations[$first..$last])
        $heading = if ($page -eq 0) { '各配置记录' } else { '各配置记录（续）' }
        Add-Fragment "<g data-section='records' data-page='$($page + 1)'>"
        Add-SvgText $margin ($Y + 22) $heading $titleSize $script:colorText 'start' 700
        if ($pageCount -gt 1) {
            Add-SvgText ($width - $margin) ($Y + 21) "$($page + 1)/$pageCount" 11 $script:colorSecondary 'end'
        }
        $tableTop = $Y + 38
        $headerBaseline = $tableTop + 14
        Add-SvgText $margin $headerBaseline '配置' 12 $script:colorSecondary 'start' 400 " data-role='table-header' data-field='configuration' data-anchor='start'"
        $metricHeaderY = $tableTop + 14
        foreach ($line in $metricHeaderLines) {
            Add-SvgText $metricRight $metricHeaderY $line 11 $script:colorSecondary 'end' 400 " data-role='table-header' data-field='metric' data-anchor='end'"
            $metricHeaderY += 15
        }
        $powerHeaderY = $tableTop + 14
        foreach ($line in $powerHeaderLines) {
            Add-SvgText $powerRight $powerHeaderY $line 11 $script:colorSecondary 'end' 400 " data-role='table-header' data-field='power' data-anchor='end'"
            $powerHeaderY += 15
        }
        $tempHeaderY = $tableTop + 14
        foreach ($line in $tempHeaderLines) {
            Add-SvgText $tempRight $tempHeaderY $line 11 $script:colorSecondary 'end' 400 " data-role='table-header' data-field='temperature' data-anchor='end'"
            $tempHeaderY += 15
        }
        Add-SvgLine $margin ($tableTop + $headerHeight) ($width - $margin) ($tableTop + $headerHeight) $script:colorBorder
        $rowTop = $tableTop + $headerHeight
        $tableRow = 0
        foreach ($configuration in $pageConfigs) {
            $tableRow++
            $evidence = $Analysis.Evidence[$configuration.Id]
            Add-Fragment "<g data-configuration='$([Security.SecurityElement]::Escape($configuration.Id))'></g>"
            $values = Get-Record-Table-Values $Model $evidence
            $nameLines = @(Wrap-Text (Get-Config-Reference $configuration) 13 112)
            $rowHeight = [math]::Max(30,$nameLines.Count * 18 + 10)
            $color = Get-Record-EmphasisColor $Analysis $configuration.Id $evidence.FailedCount
            $rowTextY = $rowTop + 19
            $nameY = $rowTop + 19
            foreach ($line in $nameLines) {
                Add-SvgText $margin $nameY $line 13 $color 'start' 400 " data-role='table-cell' data-field='configuration' data-anchor='start' data-row='$tableRow'"
                $nameY += 18
            }
            $valueColor = if ($evidence.FailedCount -gt 0 -or $Analysis.Highest.Contains($configuration.Id)) { $color } else { $script:colorText }
            Add-SvgText $metricRight $rowTextY $values.Metric (Get-Fit-FontSize $values.Metric 13 82 8) $valueColor 'end' 400 " data-role='table-cell' data-field='metric' data-anchor='end' data-row='$tableRow'"
            Add-SvgText $powerRight $rowTextY $values.Power (Get-Fit-FontSize $values.Power 13 112 8) $valueColor 'end' 400 " data-role='table-cell' data-field='power' data-anchor='end' data-row='$tableRow'"
            Add-SvgText $tempRight $rowTextY $values.Temperature (Get-Fit-FontSize $values.Temperature 13 82 8) $valueColor 'end' 400 " data-role='table-cell' data-field='temperature' data-anchor='end' data-row='$tableRow'"
            $rowTop += $rowHeight
            Add-SvgLine $margin $rowTop ($width - $margin) $rowTop $script:colorBorder
        }
        Add-Fragment '</g>'
        $Y = $rowTop + 14
    }
    return $Y
}

function Get-Raw-CellText($Cell) {
    if ($null -ne $Cell.Raw) { return $Cell.Raw }
    return '缺失'
}
function Get-Raw-RecordText($Record, $Model) {
    return "$($Record.Id)：$($Model.Metric.Label) $(Get-Raw-CellText $Record.Metric)，$($Model.Power.Label) $(Get-Raw-CellText $Record.Power)，$($Model.Temperature.Label) $(Get-Raw-CellText $Record.Temperature)"
}
function Get-Visible-Anomalies($Model, $Analysis) {
    $notes = [Collections.Generic.List[string]]::new()
    $metricMissing = [Collections.Generic.List[string]]::new()
    $metricInvalid = [Collections.Generic.List[string]]::new()
    $powerMissing = [Collections.Generic.List[string]]::new()
    $powerInvalid = [Collections.Generic.List[string]]::new()
    $noUsableTemperatureMissing = [Collections.Generic.List[string]]::new()
    $noUsableTemperatureInvalid = [Collections.Generic.List[string]]::new()
    $noUsableTemperatureMixed = [Collections.Generic.List[string]]::new()
    foreach ($configuration in $Model.Configurations) {
        $evidence = $Analysis.Evidence[$configuration.Id]
        $temperatureMissingCount = 0
        $temperatureInvalidCount = 0
        foreach ($record in $evidence.Records) {
            if ($record.State -ceq 'failed') {
                $reported = [Collections.Generic.List[string]]::new()
                if ($null -ne $record.Metric.Raw) { $reported.Add("$($Model.Metric.Label) $($record.Metric.Raw)") }
                if ($null -ne $record.Power.Raw) { $reported.Add("功耗 $($record.Power.Raw)") }
                if ($null -ne $record.Temperature.Raw) { $reported.Add("温度 $($record.Temperature.Raw)") }
                $detail = if ($reported.Count) { '原报 ' + ($reported -join '，') + '；均不计入。' } else { '' }
                $notes.Add("$(Get-Config-PrimaryName $configuration) 测试失败，未纳入比较。$detail$($record.Reason)")
                continue
            }
            if ($record.State -ceq 'invalid') {
                $notes.Add("$(Get-Config-PrimaryName $configuration) 的无效记录：$($record.Reason)")
                continue
            }
            if ($record.State -eq 'completed') {
                if ($record.Metric.Status -ceq 'missing') { $metricMissing.Add($configuration.Id) }
                elseif ($record.Metric.Status -ceq 'invalid') { $metricInvalid.Add($configuration.Id) }
                if ($record.Power.Status -ceq 'missing') { $powerMissing.Add($configuration.Id) }
                elseif ($record.Power.Status -ceq 'invalid') { $powerInvalid.Add($configuration.Id) }
                if ($record.Temperature.Status -ceq 'missing') { $temperatureMissingCount++ }
                elseif ($record.Temperature.Status -ceq 'invalid') { $temperatureInvalidCount++ }
            }
        }

        $displayTemperature = $evidence.DisplayTemperature
        $comparisonAvailable = ($null -ne $evidence.TemperatureMean)
        $pairedCount = $evidence.PairedCount
        $comparisonCount = $evidence.TemperatureCoverage
        if ($pairedCount -gt 0 -and $comparisonAvailable -and $displayTemperature.Available) {
            $sameRange = ($displayTemperature.Count -eq $comparisonCount -and
                $displayTemperature.Total -eq $pairedCount)
            $sameValue = ((Compare-Rat $displayTemperature.Mean $evidence.TemperatureMean) -eq 0)
            $recordGapDetail = ''
            if ($temperatureMissingCount -gt 0 -or $temperatureInvalidCount -gt 0) {
                $recordGapDetail = " 原值记录中温度缺失 $temperatureMissingCount 条、无效 $temperatureInvalidCount 条，两类分开处理。"
            }
            if (!$sameRange -or !$sameValue) {
                $notes.Add("$(Get-Config-PrimaryName $configuration) 的温度原值取 $($displayTemperature.Count)/$($displayTemperature.Total) 条（均值 $(Format-Rat $displayTemperature.Mean 12) $($Model.Temperature.Unit)）；温差使用同批有效交集 $comparisonCount/$pairedCount 条（均值 $(Format-Rat $evidence.TemperatureMean 12) $($Model.Temperature.Unit)）。两者样本范围不同，均按各自口径显示。$recordGapDetail")
            }
            elseif ($comparisonCount -lt $pairedCount) {
                $notes.Add("$(Get-Config-PrimaryName $configuration) 的温度部分覆盖 $comparisonCount/$pairedCount；已按这些有效配对计算温差。$recordGapDetail")
            }
        }
        elseif ($pairedCount -gt 0 -and !$comparisonAvailable) {
            if ($displayTemperature.Available) {
                $notes.Add("$(Get-Config-PrimaryName $configuration) 的原值表保留温度 $($displayTemperature.Count)/$($displayTemperature.Total) 条（均值 $(Format-Rat $displayTemperature.Mean 12) $($Model.Temperature.Unit)）；同批有效主指标/功耗交集为 $pairedCount 条，其中没有可用温度，因此无法计算温差。")
            }
            elseif ($temperatureInvalidCount -gt 0 -and $temperatureMissingCount -eq 0) {
                $noUsableTemperatureInvalid.Add((Get-Config-PrimaryName $configuration))
            }
            elseif ($temperatureMissingCount -gt 0 -and $temperatureInvalidCount -eq 0) {
                $noUsableTemperatureMissing.Add((Get-Config-PrimaryName $configuration))
            }
            else {
                $noUsableTemperatureMixed.Add((Get-Config-PrimaryName $configuration))
            }
        }
        elseif ($pairedCount -eq 0 -and $displayTemperature.Available -and
            !$evidence.GateOpen) {
            $notes.Add("$(Get-Config-PrimaryName $configuration) 保留了温度原值 $($displayTemperature.Count)/$($displayTemperature.Total) 条，但没有有效比较点，因此不计算温差。")
        }
        if ($evidence.Summaries.Count -gt 1 -and $evidence.Rounds.Count -eq 0) {
            $raw = @($evidence.Summaries | ForEach-Object { Get-Raw-RecordText $_ $Model }) -join '；'
            $notes.Add("$(Get-Config-PrimaryName $configuration) 有 $($evidence.Summaries.Count) 条摘要，来源不能合并：$raw。")
        }
        if ($evidence.Rounds.Count -gt 0 -and $evidence.Summaries.Count -gt 0) {
            $notes.Add("$(Get-Config-PrimaryName $configuration) 有 $($evidence.Summaries.Count) 条摘要未计入；已有逐轮值时不重复计入。")
        }
    }

    if ($Analysis.Mode -eq 'compare' -and $null -ne $Analysis.Reference) {
        $reference = $Analysis.GatedPoints | Where-Object {
            $_.Configuration.Id -ceq $Analysis.Reference
        } | Select-Object -First 1
        foreach ($entry in $Analysis.FocusEntries) {
            if ($null -eq $entry.TemperatureDelta -and
                $null -ne $entry.Reference.Evidence.TemperatureMean -and
                $null -ne $entry.Candidate.Evidence.TemperatureMean -and
                $entry.Reference.Configuration.TemperatureDefinition -cne
                    $entry.Candidate.Configuration.TemperatureDefinition) {
                $notes.Add("$(Get-Config-Reference $entry.Reference.Configuration) 与 $(Get-Config-Reference $entry.Candidate.Configuration) 的温度口径不同；原值分别保留，温差未计算。")
            }
        }
    }

    $unique = { param($Items) @($Items | Select-Object -Unique) -join '、' }
    if ($metricMissing.Count) { $notes.Add("$(& $unique $metricMissing) 的 $($Model.Metric.Label)缺失；表中原样保留其余有效字段。") }
    if ($metricInvalid.Count) { $notes.Add("$(& $unique $metricInvalid) 的 $($Model.Metric.Label)无效；不把缺失当作零。") }
    if ($powerMissing.Count) { $notes.Add("$(& $unique $powerMissing) 的 $($Model.Power.Label)缺失；表中原样保留其余有效字段。") }
    if ($powerInvalid.Count) { $notes.Add("$(& $unique $powerInvalid) 的 $($Model.Power.Label)无效；不把缺失当作零。") }
    if ($noUsableTemperatureMissing.Count) { $notes.Add("$(& $unique $noUsableTemperatureMissing) 的同批有效交集内温度缺失，无法计算温差。") }
    if ($noUsableTemperatureInvalid.Count) { $notes.Add("$(& $unique $noUsableTemperatureInvalid) 的同批有效交集内温度记录无效，无法计算温差。") }
    if ($noUsableTemperatureMixed.Count) { $notes.Add("$(& $unique $noUsableTemperatureMixed) 的同批有效交集内温度缺失与无效并存，无法计算温差。") }
    return $notes.ToArray()
}
function Draw-Anomalies-And-Limits($Model, $Analysis, [bool]$Mobile, [double]$Y) {
    $margin = if ($Mobile) { 18 } else { 48 }
    $width = if ($Mobile) { 390 } else { 1200 }
    $content = $width - 2 * $margin
    $notes = @(Get-Visible-Anomalies $Model $Analysis)
    $cursor = $Y
    Add-Fragment "<g data-area='anomalies'>"
    if ($notes.Count -gt 0) {
        $firstText = "需要留意  • $($notes[0])"
        $block = Add-Wrapped-Block $margin ($cursor + 16) $firstText $(if ($Mobile) { 12 } else { 14 }) $script:colorCost $content $(if ($Mobile) { 17 } else { 19 })
        $cursor += 16 + $block.Height + 2
        for ($noteIndex = 1; $noteIndex -lt $notes.Count; $noteIndex++) {
            $block = Add-Wrapped-Block $margin $cursor "• $($notes[$noteIndex])" $(if ($Mobile) { 12 } else { 14 }) $script:colorCost $content $(if ($Mobile) { 17 } else { 19 })
            $cursor += $block.Height + 2
        }
        $cursor += 4
    }
    $hasRepeated = @($Model.Configurations | Where-Object {
        $Analysis.Evidence[$_.Id].PairedCount -gt 1
    }).Count -gt 0
    $limit = if ($hasRepeated) {
        '当前记录不代表长期稳定性或调校上限；静态图不替代原始数据。'
    }
    else {
        '缺少复测，分差可能处于测试波动内；日用稳定性仍待验证。'
    }
    $block = Add-Wrapped-Block $margin $cursor $limit $(if ($Mobile) { 12 } else { 14 }) $script:colorSecondary $content $(if ($Mobile) { 17 } else { 19 })
    Add-Fragment '</g>'
    return $cursor + $block.Height
}

function Get-Evidence-Metadata($Model, $Analysis) {
    $items = [Collections.Generic.List[object]]::new()
    foreach ($configuration in $Model.Configurations) {
        $evidence = $Analysis.Evidence[$configuration.Id]
        $items.Add([ordered]@{
            id = $configuration.Id
            label = $configuration.Label
            records = $evidence.Records.Count
            rounds = $evidence.Rounds.Count
            summaries = $evidence.Summaries.Count
            pairedRounds = $evidence.Paired.Count
            usedKind = $evidence.UsedKind
            failedRecords = $evidence.FailedCount
            metricDisplay = [ordered]@{
                available = $evidence.DisplayMetric.Available
                count = $evidence.DisplayMetric.Count
                total = $evidence.DisplayMetric.Total
                value = $(if ($evidence.DisplayMetric.Available) { Format-Rat $evidence.DisplayMetric.Mean 12 } else { $null })
            }
            powerDisplay = [ordered]@{
                available = $evidence.DisplayPower.Available
                count = $evidence.DisplayPower.Count
                total = $evidence.DisplayPower.Total
                value = $(if ($evidence.DisplayPower.Available) { Format-Rat $evidence.DisplayPower.Mean 12 } else { $null })
            }
            temperatureDisplay = [ordered]@{
                available = $evidence.DisplayTemperature.Available
                count = $evidence.DisplayTemperature.Count
                total = $evidence.DisplayTemperature.Total
                value = $(if ($evidence.DisplayTemperature.Available) { Format-Rat $evidence.DisplayTemperature.Mean 12 } else { $null })
            }
            temperatureComparison = [ordered]@{
                available = ($null -ne $evidence.TemperatureMean)
                count = $evidence.TemperatureCoverage
                total = $evidence.PairedCount
                value = $(if ($null -ne $evidence.TemperatureMean) { Format-Rat $evidence.TemperatureMean 12 } else { $null })
            }
        })
    }
    $semantics = [Collections.Generic.List[object]]::new()
    foreach ($entry in $Analysis.FocusEntries) {
        $descriptor = Get-Focus-Descriptor $Model $entry
        $semantics.Add([ordered]@{
            id = $entry.Candidate.Configuration.Id
            metric = $descriptor.MetricSemantic
            power = $descriptor.PowerSemantic
            temperature = $descriptor.TemperatureValue
            temperatureComputed = ($null -ne $entry.TemperatureDelta)
        })
    }
    $visibleAnomalies = @(Get-Visible-Anomalies $Model $Analysis)
    $metadata = [ordered]@{
        schema = 'performance-cost-evidence-v1'
        configurations = @($items.ToArray())
        focusSemantics = @($semantics.ToArray())
        visibleAnomalies = $visibleAnomalies
    }
    return (ConvertTo-SvgEmbeddedJson -Value $metadata -Depth 12)
}
function ConvertTo-SvgEmbeddedJson {
    param($Value, [int]$Depth = 12)
    # Windows PowerShell and PowerShell 7 escape XML-sensitive characters
    # differently in ConvertTo-Json. Normalize JSON escapes before SVG XML
    # escaping so identical evidence produces byte-identical SVGs.
    $json = ConvertTo-Json -InputObject $Value -Compress -Depth $Depth
    $json = $json.Replace('&', '\u0026')
    $json = $json.Replace('<', '\u003c')
    $json = $json.Replace('>', '\u003e')
    $json = $json.Replace("'", '\u0027')
    return $json
}

function Draw-Svg($Model, $Analysis, $Digest, [bool]$Mobile) {
    $width = if ($Mobile) { 390 } else { 1200 }
    Reset-SvgBody
    $script:focusIds = @($Model.Focus.ToArray())
    $y = Draw-Header $Model $Analysis $Mobile
    if ($Analysis.Mode -ne 'compare') {
        $y = Draw-Records-Mode-Notice $Analysis $Mobile $y
    }
    else {
        $y = Draw-Focus-Comparison $Model $Analysis $Mobile $y
        $y = Draw-Analysis-Row $Model $Analysis $Mobile $y
    }
    $y = Draw-Compact-Records $Model $Analysis $Mobile $y
    $y = Draw-Anomalies-And-Limits $Model $Analysis $Mobile ($y + $(if ($Mobile) { 4 } else { 8 }))
    $height = [int][math]::Ceiling($y + 24)
    Require ($height -gt 0)
    $normalJson = ConvertTo-SvgEmbeddedJson $Analysis.Projection
    $normalMetadata = [Security.SecurityElement]::Escape($normalJson)
    $evidenceJson = Get-Evidence-Metadata $Model $Analysis
    $evidenceMetadata = [Security.SecurityElement]::Escape($evidenceJson)
    $body = $script:svgBody.ToString()
    $header = @"
<svg xmlns='http://www.w3.org/2000/svg' width='$width' height='$height' viewBox='0 0 $width $height' font-family='Noto Sans CJK SC, Microsoft YaHei, Segoe UI, sans-serif' data-schema='performance-cost-v1' data-mode='$($Analysis.Mode)' data-source-sha256='$Digest' data-layout='$(if ($Mobile) { 'Mobile' } else { 'Desktop' })'>
<title>性能与代价 · $([Security.SecurityElement]::Escape($Model.Source))</title>
<metadata id='pchw-performance-cost-normalization'>$normalMetadata</metadata>
<metadata id='pchw-performance-cost-evidence'>$evidenceMetadata</metadata>
<rect x='0' y='0' width='$width' height='$height' fill='$($script:colorBackground)'/>
"@
    $svg = $header + $body + "</svg>`n"
    $svg = $svg.Replace("`r`n", "`n").Replace("`r", "`n")
    Require ($svg.Length -le 8388608)
    return $svg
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
            $Path.Substring([math]::Min(2,$Path.Length)) -notmatch ':')
        Require ($Path -match '\.json\z')
        Require ($Path -notmatch '[\\/]\.{2}[\\/]' -and $Path -notmatch '\A\.\.[\\/]')
        $target = $null
    }
    else {
        Require ($Layout -cin @('Desktop', 'Mobile') -and (Get-Location).Provider.Name -eq 'FileSystem')
        foreach ($entry in @($Path, $OutputPath)) {
            Require ($entry -notmatch '(?:\A|[\\/])(?:con|prn|aux|nul|com[0-9]|lpt[0-9]) *(?:\.|[\\/]|\z)')
            Require ($entry -notmatch '\A[\\/]{2}|:(?![\\/])|[\x00-\x1f]' -and
                $entry.Substring([math]::Min(2,$entry.Length)) -notmatch ':')
        }
        Require ($Path -match '\.json\z' -and $OutputPath -match '\.svg\z')
        Require ($Path -notmatch '[\\/]\.{2}[\\/]' -and $OutputPath -notmatch '[\\/]\.{2}[\\/]')
        Require ($Path -notmatch '\A\.\.[\\/]' -and $OutputPath -notmatch '\A\.\.[\\/]')
        $target = Resolve-LocalOutputFilePath -Path $OutputPath
    }
    $bytes = Read-LocalBytes $Path
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant()
    }
    finally { $sha.Dispose() }
    $root = Parse-JsonBytes $bytes
    $model = Parse-PerformanceInput $root ([bool]$Simulated)
    $analysis = Analyze-Performance $model
    if ($SummaryOnly) {
        $summary = ConvertTo-PerformanceCostSummary $model $analysis
        $json = $summary | ConvertTo-Json -Compress -Depth 16
        $utf8NoBom = [Text.UTF8Encoding]::new($false)
        [Console]::OutputEncoding = $utf8NoBom
        $OutputEncoding = $utf8NoBom
        [Console]::Out.WriteLine($json)
    }
    else {
        $svg = Draw-Svg $model $analysis $digest ($Layout -ceq 'Mobile')
        $null = [xml]$svg
        [void](Write-LocalOutputFile -Path $target -Content $svg)
    }
}
catch {
    if ($SummaryOnly) {
        [Console]::Error.WriteLine('Performance and cost summary rejected. Check local path and prepared input.')
    }
    else {
        [Console]::Error.WriteLine('Performance and cost rejected. Check local paths, prepared input and layout.')
    }
    exit 2
}
