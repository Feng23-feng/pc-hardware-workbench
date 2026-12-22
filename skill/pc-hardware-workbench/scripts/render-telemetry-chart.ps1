[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Path,

    [Parameter(Mandatory = $true, Position = 1)]
    [string]$OutputPath,

    [ValidateRange(0.0, [double]::MaxValue)]
    [double]$WarmupSeconds = 0,

    [ValidateRange(0.0, [double]::MaxValue)]
    [double]$DurationSeconds = 0,

    [ValidateRange(0, [int]::MaxValue)]
    [int]$WarmupRows = 0,

    [ValidateRange(0, [int]::MaxValue)]
    [int]$MaxRows = 0,

    [ValidateSet(",", ";", "`t")]
    [string]$Delimiter = ",",

    [string[]]$IncludeColumn = @(),

    [ValidateSet("Auto", "Csv", "NormalizedJson", "ChartData")]
    [string]$InputFormat = "Auto",

    [switch]$HideFileName,

    [ValidateRange(1, 4096)]
    [int]$MaxInputMegabytes = 512,

    [ValidateRange(1, 32)]
    [int]$MaxSeries = 3,

    [switch]$ClockVoltageTimeline,

    [ValidateRange(20, 5000)]
    [int]$MaxPoints = 480,

    [string]$Title = "Telemetry overview",

    [string]$TrendMetric,
    [string]$TrendLayout = "Desktop",
    [string]$SceneStartsSeconds,
    [switch]$GpuMultiTrack,
    [string]$PeakTrack = 'Power'
)

$ErrorActionPreference = "Stop"
$chartStage = 'initialization'
try {
if ($TrendLayout -notin @('Desktop','Mobile') -or $PeakTrack -notin @('Clock','Voltage','Power','Temperature','None')) {
    throw 'Invalid layout or focus.'
}
foreach ($optionName in 'TrendMetric','SceneStartsSeconds') {
    if ($PSBoundParameters.ContainsKey($optionName) -and [string]::IsNullOrWhiteSpace($PSBoundParameters[$optionName])) {
        throw 'Empty chart option.'
    }
}
$invariant = [System.Globalization.CultureInfo]::InvariantCulture
$chartTitle = if (
    $ClockVoltageTimeline -and
    -not $PSBoundParameters.ContainsKey("Title")
) {
    "GPU frequency and voltage timeline"
}
else {
    $Title
}
$pathSafetyHelper = Join-Path $PSScriptRoot "local-path-safety.ps1"
if (-not (Test-Path -LiteralPath $pathSafetyHelper -PathType Leaf)) {
    throw "Local path safety helper is missing: $pathSafetyHelper"
}
. $pathSafetyHelper

function Get-PropertyValue {
    param(
        [AllowNull()][object]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowNull()][object]$Default = $null
    )
    if ($null -eq $Object -or $null -eq $Object.PSObject.Properties[$Name]) {
        return $Default
    }
    return $Object.$Name
}

function Stop-WithNormalizedInputError {
    param([Parameter(Mandatory = $true)][string]$Message)
    [Console]::Error.WriteLine($Message)
    exit 2
}

function ConvertTo-SvgText {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) {
        return ""
    }
    $text = [string]$Value
    $text = $text -replace "[\p{Cc}\p{Cf}]", " "
    $text = $text -replace "[\u2028\u2029]", " "
    return [System.Security.SecurityElement]::Escape($text)
}

function Format-SvgNumber {
    param([double]$Value)
    return $Value.ToString("0.###", $invariant)
}

function Format-SvgFixedNumber {
    param(
        [double]$Value,
        [ValidateRange(0, 6)][int]$Decimals
    )
    return $Value.ToString("F$Decimals", $invariant)
}

function Get-SeriesColor {
    param([string]$Metric)
    if ($Metric -match "(?i)FPS|frame") {
        return "#78d5a3"
    }
    if ($Metric -match "(?i)temperature|hotspot|junction|温度|热点|结温") {
        return "#e8b269"
    }
    if ($Metric -match "(?i)power|watt|功耗|功率") {
        return "#66c8d8"
    }
    if ($Metric -match "(?i)voltage|电压") {
        return "#e39468"
    }
    if ($Metric -match "(?i)memory clock|显存频率") {
        return "#d9a0c0"
    }
    if ($Metric -match "(?i)clock|frequency|频率") {
        return "#8da8ff"
    }
    if ($Metric -match "(?i)fan|风扇") {
        return "#b7c0c8"
    }
    return "#9fb5c2"
}

function Select-ChartSeries {
    param(
        [object[]]$Series,
        [int]$Maximum,
        [string[]]$ExplicitPatterns = @()
    )

    $preferred = @(
        "FPS",
        "GPU temperature (C)",
        "GPU power (W)",
        "CPU package temperature (C)",
        "CPU Tctl/Tdie temperature (C)",
        "CPU die average temperature (C)",
        "CPU package power (W)",
        "GPU hotspot (C)",
        "GPU memory junction (C)",
        "Frame time (ms)",
        "GPU effective clock (MHz)",
        "GPU core clock (MHz)",
        "GPU memory clock (MHz)",
        "GPU core voltage (V)",
        "GPU fan (RPM)",
        "GPU fan (%)"
    )

    $selected = New-Object System.Collections.Generic.List[object]
    $seen = New-Object System.Collections.Generic.HashSet[string]
    foreach ($pattern in $ExplicitPatterns) {
        if ($selected.Count -ge $Maximum) {
            break
        }
        if ([string]::IsNullOrWhiteSpace($pattern)) {
            continue
        }
        foreach ($candidate in @($Series | Where-Object {
            $_.SourceColumn -match $pattern -or $_.Metric -match $pattern
        })) {
            if ($selected.Count -ge $Maximum) {
                break
            }
            $key = ([string]$candidate.Metric) + [char]0x1F + ([string]$candidate.SourceColumn)
            if ($seen.Add($key)) {
                $selected.Add($candidate) | Out-Null
            }
        }
    }
    foreach ($metricName in $preferred) {
        if ($selected.Count -ge $Maximum) {
            break
        }
        $candidate = @($Series | Where-Object { $_.Metric -eq $metricName }) | Select-Object -First 1
        if ($null -eq $candidate) {
            continue
        }
        $key = ([string]$candidate.Metric) + [char]0x1F + ([string]$candidate.SourceColumn)
        if ($seen.Add($key)) {
            $selected.Add($candidate) | Out-Null
        }
    }
    foreach ($candidate in $Series) {
        if ($selected.Count -ge $Maximum) {
            break
        }
        $key = ([string]$candidate.Metric) + [char]0x1F + ([string]$candidate.SourceColumn)
        if ($seen.Add($key)) {
            $selected.Add($candidate) | Out-Null
        }
    }
    return [object[]]$selected.ToArray()
}

function New-PolylinePoints {
    param([object[]]$Coordinates)
    return ($Coordinates | ForEach-Object {
        "{0},{1}" -f (Format-SvgNumber $_.X), (Format-SvgNumber $_.Y)
    }) -join " "
}

function Find-FirstChartSeries {
    param(
        [object[]]$Series,
        [string[]]$MetricNames
    )
    foreach ($metricName in $MetricNames) {
        $candidate = @($Series | Where-Object {
            $_.Metric -eq $metricName -and
            @($_.Points | Where-Object {
                $null -ne $_.T -and $null -ne $_.V
            }).Count -gt 0
        }) | Select-Object -First 1
        if ($null -ne $candidate) {
            return $candidate
        }
    }
    return $null
}

function Get-PaddedValueDomain {
    param([double[]]$Values)
    $minimum = ($Values | Measure-Object -Minimum).Minimum
    $maximum = ($Values | Measure-Object -Maximum).Maximum
    if ($maximum -le $minimum) {
        $padding = [Math]::Max(1, [Math]::Abs($maximum) * 0.03)
    }
    else {
        $padding = ($maximum - $minimum) * 0.08
    }
    $paddedMinimum = $minimum - $padding
    if ($minimum -ge 0 -and $paddedMinimum -lt 0) {
        $paddedMinimum = 0
    }
    return [pscustomobject]@{
        Minimum = [double]$paddedMinimum
        Maximum = [double]($maximum + $padding)
    }
}

function Get-PlotSegments {
    param(
        [object[]]$Points,
        [double]$XMinimum,
        [double]$XMaximum,
        [double]$YMinimum,
        [double]$YMaximum,
        [double]$PlotLeft,
        [double]$PlotTop,
        [double]$PlotWidth,
        [double]$PlotHeight
    )
    $xRange = $XMaximum - $XMinimum
    $yRange = $YMaximum - $YMinimum
    $segments = New-Object System.Collections.Generic.List[object]
    $currentSegment = New-Object System.Collections.Generic.List[object]
    foreach ($point in $Points) {
        if ($null -eq $point.T -or $null -eq $point.V) {
            if ($currentSegment.Count -gt 0) {
                $segments.Add([pscustomobject]@{
                    Coordinates = [object[]]$currentSegment.ToArray()
                }) | Out-Null
                $currentSegment.Clear()
            }
            continue
        }
        $x = $PlotLeft + (([double]$point.T - $XMinimum) / $xRange) * $PlotWidth
        $y = $PlotTop + $PlotHeight -
            (([double]$point.V - $YMinimum) / $yRange) * $PlotHeight
        $currentSegment.Add([pscustomobject]@{ X = $x; Y = $y }) | Out-Null
    }
    if ($currentSegment.Count -gt 0) {
        $segments.Add([pscustomobject]@{
            Coordinates = [object[]]$currentSegment.ToArray()
        }) | Out-Null
    }
    return [object[]]$segments.ToArray()
}

function New-ClockVoltageTimelineSvg {
    param(
        [Parameter(Mandatory = $true)][object]$ChartData,
        [Parameter(Mandatory = $true)][object]$ClockSeries,
        [Parameter(Mandatory = $true)][object]$VoltageSeries,
        [Parameter(Mandatory = $true)][string]$TitleText
    )

    $width = 1200
    $height = 900
    $left = 112
    $right = 72
    $contentInset = 22
    $plotWidth = $width - $left - $right
    $panelTop = 164
    $panelHeight = 650
    $clockPlotTop = 224
    $clockPlotHeight = 205
    $voltagePlotTop = 500
    $voltagePlotHeight = 205
    $plotBottom = $voltagePlotTop + $voltagePlotHeight

    $clockPoints = @($ClockSeries.Points)
    $voltagePoints = @($VoltageSeries.Points)
    $validClockPoints = @($clockPoints | Where-Object {
        $null -ne $_.T -and $null -ne $_.V
    })
    $validVoltagePoints = @($voltagePoints | Where-Object {
        $null -ne $_.T -and $null -ne $_.V
    })
    if ($validClockPoints.Count -eq 0 -or $validVoltagePoints.Count -eq 0) {
        throw "Clock and voltage timeline requires usable points for both series."
    }
    $powerSeries = Find-FirstChartSeries `
        -Series @($ChartData.Series) `
        -MetricNames @("GPU power (W)")
    $activeTimes = New-Object System.Collections.Generic.HashSet[double]
    if ($null -ne $powerSeries) {
        foreach ($powerPoint in @($powerSeries.Points)) {
            if ($null -ne $powerPoint.T -and
                $null -ne $powerPoint.V -and
                [double]$powerPoint.V -gt 80) {
                $activeTimes.Add([double]$powerPoint.T) | Out-Null
            }
        }
    }
    else {
        foreach ($clockPoint in $validClockPoints) {
            if ([double]$clockPoint.V -gt 2000) {
                $activeTimes.Add([double]$clockPoint.T) | Out-Null
            }
        }
    }
    $activeClockPoints = @($validClockPoints | Where-Object {
        $activeTimes.Contains([double]$_.T) -and [double]$_.V -gt 2000
    })
    $activeVoltagePoints = @($validVoltagePoints | Where-Object {
        $activeTimes.Contains([double]$_.T)
    })
    if ($activeClockPoints.Count -eq 0) {
        $activeClockPoints = $validClockPoints
    }
    if ($activeVoltagePoints.Count -eq 0) {
        $activeVoltagePoints = $validVoltagePoints
    }

    $allTimes = @(
        $validClockPoints | ForEach-Object { [double]$_.T }
        $validVoltagePoints | ForEach-Object { [double]$_.T }
    )
    $xMinimum = ($allTimes | Measure-Object -Minimum).Minimum
    $xMaximum = ($allTimes | Measure-Object -Maximum).Maximum
    if ($xMaximum -le $xMinimum) {
        $xMaximum = $xMinimum + 1
    }

    $clockDomain = Get-PaddedValueDomain -Values @(
        $validClockPoints | ForEach-Object { [double]$_.V }
    )
    $voltageDomain = Get-PaddedValueDomain -Values @(
        $validVoltagePoints | ForEach-Object { [double]$_.V }
    )
    if ($clockDomain.Maximum -le $clockDomain.Minimum) {
        $clockDomain.Maximum = $clockDomain.Minimum + 1
    }
    if ($voltageDomain.Maximum -le $voltageDomain.Minimum) {
        $voltageDomain.Maximum = $voltageDomain.Minimum + 0.001
    }

    $clockColor = Get-SeriesColor -Metric ([string]$ClockSeries.Metric)
    $voltageColor = Get-SeriesColor -Metric ([string]$VoltageSeries.Metric)
    $xAxisLabel = [string](Get-PropertyValue `
        -Object $ChartData `
        -Name "XAxisLabel" `
        -Default "seconds")
    $clockSegments = Get-PlotSegments `
        -Points $clockPoints `
        -XMinimum $xMinimum `
        -XMaximum $xMaximum `
        -YMinimum $clockDomain.Minimum `
        -YMaximum $clockDomain.Maximum `
        -PlotLeft $left `
        -PlotTop $clockPlotTop `
        -PlotWidth $plotWidth `
        -PlotHeight $clockPlotHeight
    $voltageSegments = Get-PlotSegments `
        -Points $voltagePoints `
        -XMinimum $xMinimum `
        -XMaximum $xMaximum `
        -YMinimum $voltageDomain.Minimum `
        -YMaximum $voltageDomain.Maximum `
        -PlotLeft $left `
        -PlotTop $voltagePlotTop `
        -PlotWidth $plotWidth `
        -PlotHeight $voltagePlotHeight

    $svg = New-Object System.Text.StringBuilder
    [void]$svg.AppendLine('<?xml version="1.0" encoding="UTF-8"?>')
    [void]$svg.AppendLine(
        "<svg xmlns=`"http://www.w3.org/2000/svg`" width=`"$width`" height=`"$height`" viewBox=`"0 0 $width $height`" role=`"img`" aria-labelledby=`"chart-title chart-desc`" data-chart-mode=`"clock-voltage-time`">"
    )
    [void]$svg.AppendLine("  <title id=`"chart-title`">$(ConvertTo-SvgText $TitleText)</title>")
    [void]$svg.AppendLine(
        '  <desc id="chart-desc">Two aligned time-series lanes share one time axis: GPU effective or core frequency above and GPU core voltage below. This is runtime telemetry, not the configured voltage-point table, and it does not prove hardware stability.</desc>'
    )
    [void]$svg.AppendLine('  <defs>')
    [void]$svg.AppendLine(
        '    <linearGradient id="page" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#080b10"/><stop offset="1" stop-color="#0d1319"/></linearGradient>'
    )
    [void]$svg.AppendLine(
        '    <linearGradient id="panel" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#111820"/><stop offset="1" stop-color="#0b1016"/></linearGradient>'
    )
    [void]$svg.AppendLine(
        '    <filter id="glow" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="2.2" result="blur"/><feMerge><feMergeNode in="blur"/><feMergeNode in="SourceGraphic"/></feMerge></filter>'
    )
    [void]$svg.AppendLine('  </defs>')
    [void]$svg.AppendLine("  <rect width=`"$width`" height=`"$height`" fill=`"url(#page)`"/>")
    [void]$svg.AppendLine('  <g font-family="Segoe UI, Microsoft YaHei, sans-serif" fill="#edf3f6">')
    [void]$svg.AppendLine(
        "    <text x=`"$left`" y=`"58`" font-size=`"28`" font-weight=`"600`" letter-spacing=`"-0.5`">$(ConvertTo-SvgText $TitleText)</text>"
    )
    [void]$svg.AppendLine(
        "    <text x=`"$left`" y=`"86`" font-size=`"13`" fill=`"#8b98a4`">$(ConvertTo-SvgText $ChartData.FileName)  /  $(ConvertTo-SvgText $ChartData.Window)</text>"
    )
    [void]$svg.AppendLine(
        "    <text x=`"$left`" y=`"108`" font-size=`"11`" fill=`"#64727f`">$(ConvertTo-SvgText $ChartData.AnalyzedRows) analyzed rows  /  x-axis: time ($(ConvertTo-SvgText $xAxisLabel))</text>"
    )
    [void]$svg.AppendLine(
        "    <rect x=`"$left`" y=`"$panelTop`" width=`"$plotWidth`" height=`"$panelHeight`" rx=`"10`" fill=`"url(#panel)`" stroke=`"#26313b`"/>"
    )

    [void]$svg.AppendLine(
        "    <line x1=`"$($left + 22)`" y1=`"$($panelTop + 27)`" x2=`"$($left + 52)`" y2=`"$($panelTop + 27)`" stroke=`"$clockColor`" stroke-width=`"2.4`" stroke-linecap=`"round`"/>"
    )
    [void]$svg.AppendLine(
        "    <circle cx=`"$($left + 37)`" cy=`"$($panelTop + 27)`" r=`"3.2`" fill=`"$clockColor`"/>"
    )
    [void]$svg.AppendLine(
        "    <text x=`"$($left + 62)`" y=`"$($panelTop + 31)`" font-size=`"12`" font-weight=`"600`">$(ConvertTo-SvgText $ClockSeries.Metric)</text>"
    )
    [void]$svg.AppendLine(
        "    <line x1=`"$($left + 350)`" y1=`"$($panelTop + 27)`" x2=`"$($left + 380)`" y2=`"$($panelTop + 27)`" stroke=`"$voltageColor`" stroke-width=`"2.4`" stroke-linecap=`"round`"/>"
    )
    [void]$svg.AppendLine(
        "    <circle cx=`"$($left + 365)`" cy=`"$($panelTop + 27)`" r=`"3.2`" fill=`"$voltageColor`"/>"
    )
    [void]$svg.AppendLine(
        "    <text x=`"$($left + 390)`" y=`"$($panelTop + 31)`" font-size=`"12`" font-weight=`"600`">$(ConvertTo-SvgText $VoltageSeries.Metric)</text>"
    )
    [void]$svg.AppendLine(
        "    <text x=`"$($left + $contentInset)`" y=`"$(($clockPlotTop - 14).ToString('0.###', $invariant))`" font-size=`"11`" font-weight=`"600`" fill=`"$clockColor`">Frequency (MHz)</text>"
    )
    [void]$svg.AppendLine(
        "    <text x=`"$($left + $contentInset)`" y=`"$(($voltagePlotTop - 14).ToString('0.###', $invariant))`" font-size=`"11`" font-weight=`"600`" fill=`"$voltageColor`">Core voltage (V)</text>"
    )

    for ($gridIndex = 0; $gridIndex -le 4; $gridIndex++) {
        $ratio = $gridIndex / 4
        $gridY = $clockPlotTop + ($clockPlotHeight * $ratio)
        $gridOpacity = if ($gridIndex -eq 4) { "0.7" } else { "0.36" }
        [void]$svg.AppendLine(
            "    <line x1=`"$left`" y1=`"$($gridY.ToString('0.###', $invariant))`" x2=`"$($width - $right)`" y2=`"$($gridY.ToString('0.###', $invariant))`" stroke=`"#26313b`" stroke-width=`"1`" opacity=`"$gridOpacity`"/>"
        )
        $clockValue = $clockDomain.Maximum -
            (($clockDomain.Maximum - $clockDomain.Minimum) * $ratio)
        $clockTick = ConvertTo-SvgText (
            Format-SvgFixedNumber -Value $clockValue -Decimals 0
        )
        [void]$svg.AppendLine(
            "    <text x=`"$($left - 12)`" y=`"$(($gridY + 4).ToString('0.###', $invariant))`" text-anchor=`"end`" font-size=`"10`" fill=`"$clockColor`">$clockTick</text>"
        )
    }
    for ($gridIndex = 0; $gridIndex -le 4; $gridIndex++) {
        $ratio = $gridIndex / 4
        $gridY = $voltagePlotTop + ($voltagePlotHeight * $ratio)
        $gridOpacity = if ($gridIndex -eq 4) { "0.7" } else { "0.36" }
        [void]$svg.AppendLine(
            "    <line x1=`"$left`" y1=`"$($gridY.ToString('0.###', $invariant))`" x2=`"$($width - $right)`" y2=`"$($gridY.ToString('0.###', $invariant))`" stroke=`"#26313b`" stroke-width=`"1`" opacity=`"$gridOpacity`"/>"
        )
        $voltageValue = $voltageDomain.Maximum -
            (($voltageDomain.Maximum - $voltageDomain.Minimum) * $ratio)
        $voltageTick = ConvertTo-SvgText (
            Format-SvgFixedNumber -Value $voltageValue -Decimals 3
        )
        [void]$svg.AppendLine(
            "    <text x=`"$($left - 12)`" y=`"$(($gridY + 4).ToString('0.###', $invariant))`" text-anchor=`"end`" font-size=`"10`" fill=`"$voltageColor`">$voltageTick</text>"
        )
    }

    for ($tickIndex = 0; $tickIndex -le 4; $tickIndex++) {
        $ratio = $tickIndex / 4
        $tickX = $left + ($plotWidth * $ratio)
        $tickValue = $xMinimum + (($xMaximum - $xMinimum) * $ratio)
        $tickText = ConvertTo-SvgText (
            Format-SvgFixedNumber -Value $tickValue -Decimals 1
        )
        [void]$svg.AppendLine(
            "    <line x1=`"$($tickX.ToString('0.###', $invariant))`" y1=`"$clockPlotTop`" x2=`"$($tickX.ToString('0.###', $invariant))`" y2=`"$plotBottom`" stroke=`"#26313b`" stroke-width=`"1`" opacity=`"0.16`"/>"
        )
        [void]$svg.AppendLine(
            "    <text x=`"$($tickX.ToString('0.###', $invariant))`" y=`"$($plotBottom + 20)`" text-anchor=`"middle`" font-size=`"10`" fill=`"#64727f`">$tickText s</text>"
        )
    }

    foreach ($segment in $clockSegments) {
        $coordinates = @($segment.Coordinates)
        if ($coordinates.Count -eq 0) {
            continue
        }
        if ($coordinates.Count -eq 1) {
            [void]$svg.AppendLine(
                "    <circle cx=`"$($coordinates[0].X.ToString('0.###', $invariant))`" cy=`"$($coordinates[0].Y.ToString('0.###', $invariant))`" r=`"2.5`" fill=`"$clockColor`"/>"
            )
            continue
        }
        $pointsText = New-PolylinePoints -Coordinates $coordinates
        [void]$svg.AppendLine(
            "    <polyline data-series=`"gpu-clock`" data-plot-lane=`"clock`" points=`"$pointsText`" fill=`"none`" stroke=`"$clockColor`" stroke-width=`"2.4`" stroke-linecap=`"round`" stroke-linejoin=`"round`" filter=`"url(#glow)`"/>"
        )
    }
    foreach ($segment in $voltageSegments) {
        $coordinates = @($segment.Coordinates)
        if ($coordinates.Count -eq 0) {
            continue
        }
        if ($coordinates.Count -eq 1) {
            [void]$svg.AppendLine(
                "    <circle cx=`"$($coordinates[0].X.ToString('0.###', $invariant))`" cy=`"$($coordinates[0].Y.ToString('0.###', $invariant))`" r=`"2.5`" fill=`"$voltageColor`"/>"
            )
            continue
        }
        $pointsText = New-PolylinePoints -Coordinates $coordinates
        [void]$svg.AppendLine(
            "    <polyline data-series=`"gpu-voltage`" data-plot-lane=`"voltage`" points=`"$pointsText`" fill=`"none`" stroke=`"$voltageColor`" stroke-width=`"2.4`" stroke-linecap=`"round`" stroke-linejoin=`"round`" filter=`"url(#glow)`"/>"
        )
    }

    $extremeAnnotations = @(
        [pscustomobject]@{
            Key = "gpu-clock-max"
            Label = "有效段最高"
            Mode = "max"
            Lane = "clock"
            Unit = "MHz"
            Decimals = 1
            Color = $clockColor
            Points = $activeClockPoints
        },
        [pscustomobject]@{
            Key = "gpu-clock-min"
            Label = "有效段最低"
            Mode = "min"
            Lane = "clock"
            Unit = "MHz"
            Decimals = 1
            Color = $clockColor
            Points = $activeClockPoints
        },
        [pscustomobject]@{
            Key = "gpu-voltage-max"
            Label = "有效段最高"
            Mode = "max"
            Lane = "voltage"
            Unit = "V"
            Decimals = 3
            Color = $voltageColor
            Points = $activeVoltagePoints
        },
        [pscustomobject]@{
            Key = "gpu-voltage-min"
            Label = "有效段最低"
            Mode = "min"
            Lane = "voltage"
            Unit = "V"
            Decimals = 3
            Color = $voltageColor
            Points = $activeVoltagePoints
        }
    )
    $extremeReadouts = New-Object System.Collections.Generic.List[object]
    foreach ($annotation in $extremeAnnotations) {
        $targetPoint = if ($annotation.Mode -eq "max") {
            @($annotation.Points | Sort-Object { [double]$_.V } -Descending) |
                Select-Object -First 1
        }
        else {
            @($annotation.Points | Sort-Object { [double]$_.V }) |
                Select-Object -First 1
        }
        if ($null -eq $targetPoint) {
            continue
        }
        $pointX = $left +
            (([double]$targetPoint.T - $xMinimum) / ($xMaximum - $xMinimum)) *
            $plotWidth
        if ($annotation.Lane -eq "clock") {
            $pointY = $clockPlotTop + $clockPlotHeight -
                (([double]$targetPoint.V - $clockDomain.Minimum) /
                    ($clockDomain.Maximum - $clockDomain.Minimum)) *
                $clockPlotHeight
            $laneTop = $clockPlotTop
            $laneBottom = $clockPlotTop + $clockPlotHeight
        }
        else {
            $pointY = $voltagePlotTop + $voltagePlotHeight -
                (([double]$targetPoint.V - $voltageDomain.Minimum) /
                    ($voltageDomain.Maximum - $voltageDomain.Minimum)) *
                $voltagePlotHeight
            $laneTop = $voltagePlotTop
            $laneBottom = $voltagePlotTop + $voltagePlotHeight
        }
        $valueText = Format-SvgFixedNumber `
            -Value ([double]$targetPoint.V) `
            -Decimals $annotation.Decimals
        $timeText = Format-SvgFixedNumber `
            -Value ([double]$targetPoint.T) `
            -Decimals 1
        $extremeReadouts.Add([pscustomobject]@{
            Key = $annotation.Key
            Lane = $annotation.Lane
            Label = $annotation.Label
            ValueText = $valueText
            Unit = $annotation.Unit
            TimeText = $timeText
            Color = $annotation.Color
        }) | Out-Null
        [void]$svg.AppendLine(
            "    <circle data-extreme=`"$($annotation.Key)`" cx=`"$($pointX.ToString('0.###', $invariant))`" cy=`"$($pointY.ToString('0.###', $invariant))`" r=`"4`" fill=`"$($annotation.Color)`" stroke=`"#0b1016`" stroke-width=`"2`"/>"
        )
    }

    $clockReadouts = @($extremeReadouts | Where-Object { $_.Lane -eq "clock" })
    $voltageReadouts = @($extremeReadouts | Where-Object { $_.Lane -eq "voltage" })
    function Format-ExtremeReadout {
        param([object[]]$Readouts)
        return ($Readouts | ForEach-Object {
            "$($_.Label) $($_.ValueText) $($_.Unit) @ $($_.TimeText) s"
        }) -join "  ·  "
    }
    $clockReadoutText = Format-ExtremeReadout -Readouts $clockReadouts
    $voltageReadoutText = Format-ExtremeReadout -Readouts $voltageReadouts
    [void]$svg.AppendLine(
        "    <circle cx=`"$($left + 22)`" cy=`"738`" r=`"3`" fill=`"$clockColor`"/>"
    )
    [void]$svg.AppendLine(
        "    <text data-extreme-label=`"gpu-clock-readout`" x=`"$($left + 34)`" y=`"742`" font-size=`"10`" fill=`"#8b98a4`">$(ConvertTo-SvgText $clockReadoutText)</text>"
    )
    [void]$svg.AppendLine(
        "    <circle cx=`"$($left + 22)`" cy=`"760`" r=`"3`" fill=`"$voltageColor`"/>"
    )
    [void]$svg.AppendLine(
        "    <text data-extreme-label=`"gpu-voltage-readout`" x=`"$($left + 34)`" y=`"764`" font-size=`"10`" fill=`"#8b98a4`">$(ConvertTo-SvgText $voltageReadoutText)</text>"
    )

    $clockSource = ConvertTo-SvgText $ClockSeries.SourceColumn
    $voltageSource = ConvertTo-SvgText $VoltageSeries.SourceColumn
    [void]$svg.AppendLine(
        "    <text x=`"$($left + $contentInset)`" y=`"790`" font-size=`"10`" fill=`"#73818d`">Clock source: $clockSource  /  Voltage source: $voltageSource</text>"
    )
    $warningCount = @($ChartData.Warnings).Count
    $firstWarning = if ($warningCount -gt 0) {
        (([string]$ChartData.Warnings[0]) -replace "\s+", " ").Trim()
    }
    else {
        ""
    }
    if ($firstWarning.Length -gt 150) {
        $firstWarning = $firstWarning.Substring(0, 147) + "..."
    }
    $warningSummary = if ([string]::IsNullOrWhiteSpace($firstWarning)) {
        ""
    }
    else {
        "  First warning: $firstWarning"
    }
    $footerText = "Runtime telemetry only; it cannot reconstruct the configured voltage-point table.  Warnings: $warningCount$warningSummary"
    [void]$svg.AppendLine(
        "    <text x=`"$left`" y=`"$($height - 38)`" font-size=`"10`" fill=`"#64727f`">$(ConvertTo-SvgText $footerText)</text>"
    )
    [void]$svg.AppendLine('  </g>')
    [void]$svg.AppendLine('</svg>')
    return $svg.ToString()
}

function Get-TelemetryScenePlan {
    param([double[]]$Times, [string]$Cuts)
    # Half-open ranges, except the last which includes the last sample.
    # Advance a single cursor. A row with a null metric still counts as a row.
    $cursor = 0
    $start = $Times[0]
    $last = $Times[-1]
    $id = 1
    if ($Cuts.Length) {
        foreach ($token in $Cuts.Split(',')) {
            if ($token -notmatch '\A[0-9]+(?:\.[0-9]{1,3})?\z') { throw 'Invalid scene time.' }
            $cut = [double]::Parse($token,$invariant)
            if ($cut -le $start -or $cut -gt $last) { throw 'Invalid scene order or window.' }
            $first = $cursor
            while ($cursor -lt $Times.Count -and $Times[$cursor] -lt $cut) { $cursor++ }
            if ($first -eq $cursor) { throw 'Empty scene.' }
            [pscustomobject]@{ Id=$id; Start=$start; End=$cut; First=$first; Limit=$cursor }
            $id++
            $start = $cut
        }
    }
    [pscustomobject]@{ Id=$id; Start=$start; End=$last; First=$cursor; Limit=$Times.Count }
}

function New-TrendSvg {
    param($Data, $Series, [string]$Cuts, [bool]$Phone, [string]$Heading)

    $pts = @($Series.Points)
    if (!$Data.TimeBased -or $Series.Downsampled -or $pts.Count -ne $Data.AnalyzedRows -or $pts.Count -lt 2) {
        throw "Trend requires at least two timestamped rows without downsampling. Narrow the window or increase MaxPoints."
    }
    $prev = $null
    foreach ($pt in $pts) {
        if ($null -eq $pt.T -or ($null -ne $prev -and $pt.T -le $prev)) {
            throw "Trend requires increasing, complete timestamps."
        }
        $prev = $pt.T
    }
    $t0 = [double]$pts[0].T
    $t1 = [double]$pts[-1].T
    $plan = @(Get-TelemetryScenePlan -Times $pts.T -Cuts $Cuts)
    $starts = @($plan.Start)
    $n = $plan.Count
    $compactScenes = $n -gt 4
    if ($t0 -lt 0) { throw "Trend needs nonnegative capture offsets." }
    $valid = @($pts | Where-Object { $null -ne $_.V })
    if (!$valid.Count -or $valid.Count -ne $Series.Samples) { throw "Trend sample count mismatch." }
    $peak = ($valid | Measure-Object V -Maximum).Maximum
    $highs = @($valid | Where-Object { $_.V -eq $peak })
    if ([math]::Abs([double]$Series.Max - [double]$peak) -gt 0.000001) {
        throw "Trend maximum differs from analyzer statistics."
    }
    $lo = [double]$Series.Min
    $hi = [double]$Series.Max
    $pad = if ($hi -gt $lo) { ($hi - $lo) * 0.12 } else { [math]::Max(0.1,[math]::Abs($lo)*0.05) }
    $lo -= $pad
    $hi += $pad
    $w = if ($Phone) { 390 } else { 1200 }
    $left = if ($Phone) { 70 } else { 102 }
    $right = if ($Phone) { 358 } else { 1144 }
    $margin = if ($Phone) { 18 } else { 46 }
    $cols = if ($Phone) { [math]::Min(2,$n) } else { $n }
    if ($compactScenes) { $cols = $n }
    $top = if ($Phone) { 306 + 66 * ([math]::Ceiling($n / $cols)-1) } else { 274 }
    $bottom = if ($Phone) { $top + 208 } else { $top + 260 }
    $colors = @('#6edbd5','#99baff','#c9b4ff','#e1bc88')
    $letters = @('甲','乙','丙','丁')
    $ink = '#f2f5f7'
    $muted = '#b0c0cf'
    $accent = '#ffb680'
    $grid = '#32414f'
    $small = if ($Phone) { 12 } else { 15 }
    $body = if ($Phone) { 14 } else { 17 }
    $large = if ($Phone) { 18 } else { 25 }
    $unit = [string]$Series.Unit
    $buf = New-Object System.Text.StringBuilder
    function TX([double]$time) { return [math]::Round($left + ($time-$t0)*($right-$left)/($t1-$t0),2) }
    function TY([double]$value) { return [math]::Round($bottom - ($value-$lo)*($bottom-$top)/($hi-$lo),2) }
    function Stamp([double]$time) {
        $ms = [long][math]::Round($time*1000)
        $sec = [math]::Floor(($ms % 60000)/1000)
        $label = '{0:00}:{1:00}' -f [math]::Floor($ms/60000),$sec
        if ($ms % 1000) { $label += ('.{0:000}' -f ($ms % 1000)) }
        return $label
    }
    function Num([double]$val) {
        if ([math]::Abs($val) -ge 100000 -or ($val -ne 0 -and [math]::Abs($val) -lt 0.01)) {
            return $val.ToString('0.##E+0',$invariant)
        }
        return $val.ToString('0.###',$invariant)
    }
    function Label($x,$y,$value,$size,$color,$anchor='start',$weight=400,$limit=0) {
        $safe = ConvertTo-SvgText $value
        $fit = ''
        if ($limit -gt 0 -and ([string]$value -replace '[^\x00-\x7F]','xx').Length * $size * 0.56 -gt $limit) {
            $fit = " textLength='$limit' lengthAdjust='spacingAndGlyphs'"
        }
        [void]$buf.AppendLine("<text x='$x' y='$y' fill='$color' font-size='$size' text-anchor='$anchor' font-weight='$weight'$fit>$safe</text>")
    }
    function Rule($x,$y,$x2,$y2,$color,$dash='none') {
        [void]$buf.AppendLine("<line x1='$x' y1='$y' x2='$x2' y2='$y2' stroke='$color' stroke-dasharray='$dash'/>")
    }
    function Dot($x,$y,$color,$radius) {
        [void]$buf.AppendLine("<circle cx='$x' cy='$y' r='$radius' fill='$color'/>")
    }
    function Draw-Run($xy,$color,$edgeMarked) {
        if ($xy.Count -eq 1) {
            $pair = $xy[0].Split(',')
            if (!$edgeMarked) { Dot $pair[0] $pair[1] $color 2.5 }
        } elseif ($xy.Count -gt 1) {
            [void]$buf.AppendLine("<polyline points='$($xy -join ' ')' fill='none' stroke='$color' stroke-width='2' stroke-linejoin='round'/>")
        }
        $xy.Clear()
    }
    $headingText = if (![string]::IsNullOrWhiteSpace($Heading)) { $Heading } else { [string]$Series.Metric }
    if ($headingText.Length -gt 64) { throw "Use a shorter trend title (64 characters maximum)." }
    $metric = [string]$Series.Metric
    if ($metric.Length -gt 64 -or $unit.Length -gt 12) { throw "Trend label too long for this layout." }
    $info = "$metric  /  $(Stamp $t0) - $(Stamp $t1)"
    Label $margin 34 'PCHW  /  TREND' $body $accent start 700
    if ($Phone) {
        Label $margin 74 $headingText 24 $ink start 700 350
        Label $margin 101 $info $small $muted start 400 350
    } else {
        Label $margin 89 $headingText 34 $ink start 700 530
        Label $margin 127 $info $body $muted start 400 530
    }
    $names = @('有效样本','全程均值','采样峰值')
    $values = @("$($valid.Count) / $($pts.Count)","$(Num $Series.Mean) $unit","$(Num $Series.Max) $unit")
    $statWidth = if ($Phone) { 109 } else { 160 }
    for ($j=0; $j -lt 3; $j++) {
        $x = if ($Phone) { 18+120*$j } else { 630+178*$j }
        $y = if ($Phone) { 134 } else { 70 }
        $valueColor = if ($j -eq 2) { $accent } else { $ink }
        Label $x $y $names[$j] $small $muted
        Label $x ($y+$large+10) $values[$j] $large $valueColor start 700 $statWidth
    }
    $bar = if ($Phone) { 180 } else { 154 }
    Rule $margin $bar ($w-$margin) $bar $grid
    $events = New-Object System.Collections.Generic.List[object]
    $notes = New-Object System.Collections.Generic.List[string]
    $means = @()
    if ($compactScenes) {
        Label $margin ($bar+23) "$n 个场景 · 编号按时间排序" $body $ink start 600
        $notes.Add("密集标注已简化，分段详情保存在原图中。")
    }
    for ($j=0; $j -lt $n; $j++) {
        $start = $starts[$j]
        $end = if ($j+1 -lt $n) { $starts[$j+1] } else { $t1 }
        $firstRow = $plan[$j].First
        $lastRow = $plan[$j].Limit - 1
        $part = @($pts[$firstRow..$lastRow])
        $good = @($part | Where-Object { $null -ne $_.V })
        $mean = if ($good.Count) { ($good | Measure-Object V -Average).Average } else { $null }
        if (!$compactScenes) { $means += ,$mean }
        $color = $colors[$j % $colors.Count]
        $sx = TX $start
        $sw = [math]::Round((TX $end)-$sx,2)
        if ($compactScenes) {
            $id = $j+1
            $meanAttr = if ($null -eq $mean) { '' } else { ([double]$mean).ToString('G15',$invariant) }
            $num = $id.ToString('00',$invariant)
            $tip = "场景 $num · $(Stamp $start) · $($good.Count)/$($part.Count)"
            if ($null -ne $mean) { $tip += " · $(Num $mean) $(ConvertTo-SvgText $unit)" } else { $tip += ' · 无有效读数' }
            [void]$buf.AppendLine("<rect data-scene='$id' data-start='$start' data-end='$end' data-rows='$($part.Count)' data-valid='$($good.Count)' data-mean='$meanAttr' x='$sx' y='$($bar+33)' width='$sw' height='21' fill='$color' fill-opacity='0.24'><title>$tip</title></rect>")
            if ($sw -ge (10*$num.Length+6)) { Label ($sx+$sw/2) ($bar+49) $num $small $ink middle 600 }
            if ($j -gt 0 -and $sw -ge 88) {
                $events.Add([pscustomobject]@{ X=$sx; Text="$(Stamp $start) 切换"; Color=$accent; Kind='switch' })
            }
            continue
        }
        [void]$buf.AppendLine("<rect x='$sx' y='$top' width='$sw' height='$($bottom-$top)' fill='$color' opacity='0.045'/>")
        $name = if ($n -eq 1) { '全段' } else { "场景$($letters[$j])" }
        $readout = if ($null -eq $mean) { '无有效读数' } else { "均值 $(Num $mean) $unit" }
        $cx = [math]::Round($margin+($j%$cols+0.5)*($w-2*$margin)/$cols)
        $cy = $bar+24+66*[math]::Floor($j/$cols)
        $cap = [int](($w-2*$margin)/$cols)-10
        Label $cx $cy "$name   $($good.Count)/$($part.Count) 点" $body $color middle 600 $cap
        Label $cx ($cy+26) $readout $large $ink middle 600 $cap
        if ($j) {
            $events.Add([pscustomobject]@{ X=$sx; Text="$(Stamp $start) 切换"; Color=$accent; Kind='switch' })
        }
    }
    Label ($left-8) ($top-12) $unit $small $muted end
    for ($j=0; $j -le 4; $j++) {
        $y = $top+($bottom-$top)*$j/4
        Rule $left $y $right $y $grid
        Label ($left-8) ($y+4) (Num ($hi-($hi-$lo)*$j/4)) $small $muted end 400 ($left-12)
    }
    $gaps = 0
    for ($i=0; $i -lt $pts.Count; $i++) {
        if ($null -ne $pts[$i].V) { continue }
        $first = $i
        while ($i+1 -lt $pts.Count -and $null -eq $pts[$i+1].V) { $i++ }
        # Use the same projected coordinates as the actual line ends.
        # Hatching signals broken continuity, not measured outage duration.
        $startIndex = [math]::Max(0,($first - 1))
        $gx = TX $pts[$startIndex].T
        $endIndex = [math]::Min(($pts.Count - 1),($i + 1))
        $endX = TX $pts[$endIndex].T
        $span = [math]::Round(($endX - $gx),2)
        [void]$buf.AppendLine("<rect data-gap='true' x='$gx' y='$top' width='$span' height='$($bottom-$top)' fill='url(#gap)'/>")
        $labelX = TX (([double]$pts[$first].T + [double]$pts[$i].T) / 2.0)
        $when = Stamp $pts[$first].T
        if ($i -gt $first) { $when += "–$(Stamp $pts[$i].T)" }
        $events.Add([pscustomobject]@{ X=$labelX; Text=$when; Color=$muted; Kind='gap' })
        $gaps++
    }
    # Keep the switch visible even when it occurs inside a gap.
    $lastRuleX = -100
    for ($k=1; $k -lt $n; $k++) {
        $switchX = TX $starts[$k]
        if ($compactScenes) {
            if ($switchX-$lastRuleX -ge 16) {
                [void]$buf.AppendLine("<line x1='$switchX' y1='$top' x2='$switchX' y2='$bottom' stroke='$accent' stroke-opacity='0.38' stroke-dasharray='4 5'/>")
                $lastRuleX = $switchX
            }
            continue
        }
        Rule $switchX $top $switchX $bottom $accent '5 5'
    }
    $edgeMarked = $false
    $xy = New-Object System.Collections.Generic.List[string]
    $j=0
    for ($i=0; $i -lt $pts.Count; $i++) {
        $pt = $pts[$i]
        if ($j+1 -lt $n -and $pt.T -ge $starts[$j+1]) {
            Draw-Run $xy $colors[$j % $colors.Count] $edgeMarked
            $j++
            # A change of scene alone does not break the measured sequence.
            $prior = $pts[$i - 1]
            if ($null -ne $prior.V -and $null -ne $pt.V) {
                [void]$buf.AppendLine("<line data-transition='true' x1='$(TX $prior.T)' y1='$(TY $prior.V)' x2='$(TX $pt.T)' y2='$(TY $pt.V)' stroke='$muted' stroke-width='2'/>")
            }
        }
        if ($null -eq $pt.V) { Draw-Run $xy $colors[$j % $colors.Count] $edgeMarked; continue }
        $px = TX $pt.T
        $py = TY $pt.V
        $xy.Add("$px,$py")
        $edgeMarked = (($i -gt 0 -and $null -eq $pts[$i - 1].V) -or
            ($i+1 -lt $pts.Count -and $null -eq $pts[$i + 1].V))
        if ($edgeMarked) {
            [void]$buf.AppendLine("<circle data-gap-edge='true' stroke='#10171e' stroke-width='1.25' paint-order='stroke' cx='$px' cy='$py' r='2.5' fill='$($colors[$j % $colors.Count])'/>")
        }
    }
    Draw-Run $xy $colors[$j % $colors.Count] $edgeMarked
    $peakX = TX $highs[0].T
    Dot $peakX (TY $peak) $accent 4
    $peakTime = Stamp $highs[0].T
    $events.Add([pscustomobject]@{ X=$peakX; Text="$peakTime 峰值"; Color=$accent; Kind='peak' })
    $next = $left
    $omitted = 0
    foreach ($eventItem in @($events | Sort-Object X)) {
        $length = [math]::Ceiling(($eventItem.Text -replace '[^\x00-\x7F]','xx').Length*$small*0.61)
        $x = [math]::Max([double]$left,[math]::Min($right-$length,$eventItem.X-$length/2))
        if ($x -lt $next -and $eventItem.Kind -eq 'switch') { $x=$next }
        if ($x -ge $next -and $x+$length -le $right -and [math]::Abs($x+$length/2-$eventItem.X) -le $length) {
            Label $x ($top-12) $eventItem.Text $small $eventItem.Color start 500 $length
            $next=$x+$length+10
        } elseif ($eventItem.Kind -ne 'peak') {
            if ($notes.Count -ge 4) { $omitted++; continue }
            $kindLabel = if ($eventItem.Kind -eq 'switch') { '事件' } else { '数据缺失' }
            $notes.Add("$kindLabel  $($eventItem.Text)")
        }
    }
    $ticks = if ($Phone) { 4 } else { 8 }
    $ticks = [math]::Min([double]$ticks,[math]::Max(1.0,[math]::Round(($t1-$t0)*1000)))
    for ($i=0; $i -le $ticks; $i++) {
        $at = $t0+($t1-$t0)*$i/$ticks
        if ($i -gt 0 -and $i -lt $ticks -and ($t1-$t0) -ge 2*$ticks) { $at = [math]::Round($at) }
        if ($i -gt 0 -and $i -lt $ticks -and ($t1-$t0) -ge 10*$ticks) {
            $step = [math]::Round(($t1-$t0)/$ticks)
            $at = $t0 + $i*$step
        }
        Label (TX $at) ($bottom+22) (Stamp $at) $small $muted middle 400 $(if ($Phone) { 60 } else { 116 })
    }
    $ly=$bottom+49
    if ($gaps) {
        [void]$buf.AppendLine("<rect x='$left' y='$($ly-11)' width='18' height='11' fill='url(#gap)'/>")
        Label ($left+24) $ly '数据缺失' $small $muted
    }
    Dot ($left+99) ($ly-5) $accent 3
    Label ($left+109) $ly '采样峰值' $small $muted
    Label $right $ly '相对时间 (分:秒)' $small $muted end
    Rule $margin ($ly+18) ($w-$margin) ($ly+18) $grid
    $desc = "首次峰值 $peakTime  ·  共 $($highs.Count) 点  ·  数据缺失 $gaps 处"
    if ($n -eq 2 -and $null -ne $means[0] -and $null -ne $means[1]) {
        $diff = $means[1]-$means[0]
        $summary = "场景乙均值 − 场景甲均值  $(Num $diff) $unit"
        if ($means[0] -gt 0) { $summary += "  ($((100*$diff/$means[0]).ToString('+0.0;-0.0;0.0',$invariant))%)" }
    } else { $summary = "有效读数均值  $(Num $Series.Mean) $unit" }
    $lines = @($summary,$desc) + $notes.ToArray()
    if ($omitted -gt 0) { $lines += '事件栏空间有限，完整范围请查源记录。' }
    $lines += "仅供观察，不能证明稳定性。分析警告 $(@($Data.Warnings).Count) 条"
    if (@($Data.Warnings).Count) { $lines += '请核对原分析报告中的警告后再解释结果。' }
    $fy=$ly+50
    foreach ($row in $lines) {
        Label $margin $fy $row $body $ink start 500 ($w-2*$margin)
        $fy+=27
    }
    $h=$fy+4
    $safeTitle=ConvertTo-SvgText $headingText
    $safeDesc=ConvertTo-SvgText "$info / $desc"
    if ($Data.SourceSha256 -notmatch '\A[0-9a-f]{64}\z') { throw "Missing source hash." }
    return @"
<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="$w" height="$h" viewBox="0 0 $w $h" role="img" data-layout="trend" data-source-sha256="$($Data.SourceSha256)">
<title>$safeTitle</title><desc>$safeDesc</desc>
<defs><pattern id="gap" width="6" height="6" patternUnits="userSpaceOnUse"><rect width="6" height="6" fill="#28333d"/><path d="M0 6L6 0" stroke="#6b7988"/></pattern></defs>
<rect width="$w" height="$h" fill="#10161d"/><g font-family="Segoe UI,Microsoft YaHei,sans-serif">
$buf
</g></svg>
"@
}

function New-GpuMultiTrackSvg {
    param($Data, [string]$Cuts, [bool]$Phone, [string]$Heading, [string]$Focus)

    # All output colors are local to this view. Track identity survives scene changes.
    $palette = @{
        Canvas='#10161d'; Ink='#f2f5f9'; Muted='#acbdcc'; Grid='#2a3845'
        Accent='#ffb175'; Guide='#ffd0a1'; Hatch='#748496'; Gap='#25323f'
        Series=@('#62dfcd','#ad9bff','#88baff','#f0ce7d')
        Band=@('#22333b','#2a2c40','#303041','#36302b')
        Plot=@('#152129','#191e2c','#201e2c','#231f1d')
    }
    $keys = @('Clock','Voltage','Power','Temperature')
    $names = @('核心频率','核心电压','GPU 功耗','GPU 温度')
    $metrics = @('GPU core clock (MHz)','GPU core voltage (V)','GPU power (W)','GPU temperature (C)')
    $units = @('MHz','V','W','C')
    $display = @('MHz','V','W','°C')
    $steps = @(1.0,0.001,0.1,0.1)
    $formats = @('0','0.000','0.0','0.0')
    $focusIndex = -1
    $rows = [int]$Data.AnalyzedRows
    if (!$Data.TimeBased -or $rows -lt 2 -or $Data.SourceSha256 -notmatch '\A[0-9a-f]{64}\z') {
        throw 'GPU tracks require a timestamped CSV window with a source hash and at least two rows.'
    }
    $tracks = @()
    $times = [double[]]::new($rows)
    for ($k=0; $k -lt 4; $k++) {
        if ($Focus -eq $keys[$k]) { $focusIndex = $k }
        $found = @($Data.Series | Where-Object { $_.Metric -eq $metrics[$k] })
        if ($found.Count -ne 1 -or $found[0].Unit -cne $units[$k]) {
            throw "Need exactly one matched series with the expected unit for $($metrics[$k])."
        }
        $track = $found[0]
        if ($track.Downsampled -or $track.Points.Count -ne $rows) {
            throw 'GPU tracks require complete rows. Narrow the window or increase MaxPoints.'
        }
        $count = 0
        for ($i=0; $i -lt $rows; $i++) {
            $point = $track.Points[$i]
            $time = [double]$point.T
            if ($null -eq $point.T -or $time -lt 0 -or [double]::IsNaN($time) -or [double]::IsInfinity($time) -or
                ($i -gt 0 -and $time -le $times[$i-1]) -or ($k -gt 0 -and $time -ne $times[$i])) {
                throw 'GPU tracks require identical, strictly increasing timestamps.'
            }
            $times[$i] = $time
            if ($null -ne $point.V) {
                if ([double]::IsNaN($point.V) -or [double]::IsInfinity($point.V)) { throw 'Non-finite chart value.' }
                $count++
            }
        }
        if (!$count -or $count -ne $track.Samples) { throw 'GPU track sample count mismatch.' }
        $tracks += $track
    }
    $t0 = $times[0]
    $t1 = $times[-1]
    $plan = @(Get-TelemetryScenePlan -Times $times -Cuts $Cuts)
    $starts = @($plan.Start)
    $compactScenes = $plan.Count -gt 4
    $w = 1260; $margin = 42; $left = 302; $right = 1216; $top0 = 212; $stepY = 148; $plotH = 123
    $small = 14; $body = 16; $stroke = 2.2; $ticks = 8
    if ($Phone) {
        $w = 390; $margin = 18; $left = 56; $right = 370; $top0 = 221; $stepY = 182; $plotH = 108
        $small = 11; $body = 13; $stroke = 1.7; $ticks = 4
    }
    if (!$Heading.Trim()) { $Heading = 'GPU 多指标趋势' }
    $titleLimit = if ($Phone) { 26 } else { 44 }
    if (($Heading -replace '[^\x00-\x7F]','xx').Length -gt $titleLimit) { throw 'Shorten the GPU chart title for this layout.' }
    $buf = New-Object System.Text.StringBuilder
    $notes = New-Object System.Collections.Generic.List[string]
    $ink = $palette.Ink; $muted = $palette.Muted; $accent = $palette.Accent
    function MTX([double]$v) { return [math]::Round($left + ($v-$t0)*($right-$left)/($t1-$t0),3) }
    function MTY([double]$v) { return [math]::Round($bottom - ($v-$lo)*$plotH/($hi-$lo),3) }
    function MTStamp([double]$v) {
        $ms = [long][math]::Round($v*1000)
        $s = '{0:00}:{1:00}' -f [math]::Floor($ms/60000),[math]::Floor(($ms%60000)/1000)
        if ($ms%1000) { $s += ('.{0:000}' -f ($ms%1000)) }
        return $s
    }
    function MTText($x,$y,$text,$size,$color,$anchor='start',$weight=400) {
        $safe = ConvertTo-SvgText $text
        [void]$buf.AppendLine("<text x='$x' y='$y' fill='$color' font-size='$size' text-anchor='$anchor' font-weight='$weight'>$safe</text>")
    }
    function MTBox($x,$y,$width,$height,$color) {
        [void]$buf.AppendLine("<rect x='$x' y='$y' width='$width' height='$height' fill='$color'/>")
    }
    function MTRule($x,$y,$xx,$yy,$color,$dash='none') {
        [void]$buf.AppendLine("<line x1='$x' y1='$y' x2='$xx' y2='$yy' stroke='$color' stroke-dasharray='$dash'/>")
    }
    function MTDot($x,$y,$color,$radius,$kind) {
        [void]$buf.AppendLine("<circle data-mark='$kind' cx='$x' cy='$y' r='$radius' fill='$color' stroke='$($palette.Canvas)' stroke-width='1'/>")
    }
    $xs = @($times | ForEach-Object { MTX $_ })
    $events = @()
    $peakIndex = -1; $ties = 0; $peak = 0.0
    if ($focusIndex -ge 0) {
        for ($i=0; $i -lt $rows; $i++) {
            $v = $tracks[$focusIndex].Points[$i].V
            if ($null -eq $v) { continue }
            if ($peakIndex -lt 0 -or $v -gt $peak) { $peakIndex=$i; $peak=$v; $ties=1 }
            elseif ($v -eq $peak) { $ties++ }
        }
        $peakX = $xs[$peakIndex]
        $peakLabel = "$($names[$focusIndex])峰值"
        $peakText = "$(MTStamp $times[$peakIndex]) $peakLabel"
        if ($ties -gt 1) { $notes.Add("并列峰值 $ties 个，标记首次出现。") }
    }
    $spanText = "$(MTStamp $t0) – $(MTStamp $t1)   ·   $rows 个时刻"
    MTText $margin 31 'PCHW   /   MULTI-TRACK' $small $accent start 700
    MTText ($w-$margin) 31 'GPU   /   遥测' $small $muted end
    if ($Phone) {
        MTText $margin 64 $Heading 24 $ink start 700
        MTText $margin 90 $spanText $body $muted
    } else {
        MTText $margin 85 $Heading 34 $ink start 700
        MTText $right 83 $spanText $body $muted end
        MTText $margin 149 '指标   /   有效样本均值' $body $muted
    }
    MTRule $margin 106 ($w-$margin) 106 $palette.Grid
    $bandY = if ($Phone) { 116 } else { 128 }
    $letters = @('甲','乙','丙','丁')
    $merged = $false
    $scenes = New-Object System.Collections.Generic.List[object]
    $lastRuleX = -100
    if ($compactScenes) { $notes.Add("$($plan.Count) 个场景 · 密集时简化标注。") }
    for ($j=0; $j -lt $plan.Count; $j++) {
        $a = $plan[$j].Start
        $b = $plan[$j].End
        $sx = MTX $a
        $sw = [math]::Round((MTX $b)-$sx,3)
        $id = $j+1
        $ci = $j % $palette.Band.Count
        $onPeak = $peakIndex -ge 0 -and $a -eq $times[$peakIndex]
        $showRule = $j -gt 0 -and (!$compactScenes -or $onPeak -or ($sx-$lastRuleX -ge 16 -and ($peakIndex -lt 0 -or [math]::Abs($sx-$peakX) -ge 6)))
        if ($showRule) { $lastRuleX = $sx }
        $scenes.Add([pscustomobject]@{ X=$sx; Width=$sw; Show=$showRule; OnPeak=$onPeak })
        $num = $id.ToString('00',$invariant)
        $sceneName = if ($plan.Count -eq 1) { '全段' } elseif ($compactScenes) { "场景 $num" } else { "场景$($letters[$j])" }
        $rowCount = $plan[$j].Limit - $plan[$j].First
        [void]$buf.AppendLine("<rect data-scene='$id' data-start='$a' data-end='$b' data-rows='$rowCount' x='$sx' y='$bandY' width='$sw' height='30' fill='$($palette.Band[$ci])'><title>$sceneName · $(MTStamp $a) – $(MTStamp $b)</title></rect>")
        if ($sw -ge (14*$sceneName.Length+8)) { MTText ($sx+$sw/2) ($bandY+20) $sceneName $body $ink middle 700 }
        elseif ($compactScenes -and $sw -ge (10*$num.Length+6)) { MTText ($sx+$sw/2) ($bandY+20) $num $small $ink middle 600 }
        elseif (!$compactScenes) { $notes.Add("$sceneName 起点 $(MTStamp $a)") }
        if ($showRule -and (!$compactScenes -or $onPeak -or $sw -ge 88)) {
            $ev = "$(MTStamp $a) 切换"
            if ($peakIndex -ge 0 -and $a -eq $times[$peakIndex]) {
                $merged = $true
                $ev += " · $peakLabel"
            }
            $events += [pscustomobject]@{ X=$sx; Text=$ev }
        }
    }
    if ($peakIndex -ge 0 -and !$merged) { $events += [pscustomobject]@{ X=$peakX; Text=$peakText } }
    $next = $margin
    foreach ($ev in @($events | Sort-Object X)) {
        $half = [math]::Ceiling(($ev.Text -replace '[^\x00-\x7F]','xx').Length*$small*0.33)
        $center = [math]::Max([double]($margin+$half),[math]::Min([double]($w-$margin-$half),[double]$ev.X))
        if ($center-$half -ge $next) {
            MTText $center ($bandY+52) $ev.Text $small $accent middle 500
            $next=$center+$half+6
        } elseif (!$compactScenes -or $ev.Text.Contains('峰值')) { $notes.Add($ev.Text) }
    }
    $ticks = [int][math]::Min([double]$ticks,[math]::Max(1.0,[math]::Round(($t1-$t0)*1000)))
    # Fractional labels need more room at the two inward-facing axis ends.
    $labelChars = 0
    for ($j=0; $j -le $ticks; $j++) {
        $tickText = MTStamp ($t0+($t1-$t0)*$j/$ticks)
        $labelChars = [math]::Max($labelChars,$tickText.Length)
    }
    if (($right-$left)/$ticks -lt ($labelChars*$small*1.05+8)) {
        $ticks = [math]::Max(1,[int][math]::Floor($ticks/2))
    }
    $hasGap = $false
    for ($k=0; $k -lt 4; $k++) {
        $track = $tracks[$k]; $pts = $track.Points; $color = $palette.Series[$k]
        $top = $top0+$k*$stepY; $bottom = $top+$plotH
        $low = [double]$track.Min; $high = [double]$track.Max
        $pad = [math]::Max([double]$steps[$k],($high-$low)*0.12)
        $quantum = [math]::Pow(10.0,[math]::Floor([math]::Log10($pad)))
        $lo = [math]::Floor(($low-$pad)/$quantum)*$quantum
        $hi = [math]::Ceiling(($high+$pad)/$quantum)*$quantum
        if ($low -ge 0) { $lo = [math]::Max(0.0,$lo) }
        $mean = "$(([double]$track.Mean).ToString($formats[$k],$invariant)) $($display[$k])"
        [void]$buf.AppendLine("<g data-track='$($keys[$k])' data-samples='$($track.Samples)' data-unit='$($units[$k])'>")
        if ($Phone) {
            MTBox $margin ($top-32) 3 15 $color
            MTText ($margin+10) ($top-19) $names[$k] 15 $color start 700
            MTText $right ($top-19) "均值 $mean" 14 $ink end 600
        } else {
            MTBox $margin ($top+12) 4 19 $color
            MTText ($margin+13) ($top+28) $names[$k] 18 $color start 700
            MTText $margin ($top+71) $mean 26 $ink start 700
            MTText $margin ($top+100) "$($track.Samples) / $rows 个有效点" $small $muted
        }
        for ($j=0; $j -lt $scenes.Count; $j++) { MTBox $scenes[$j].X $top $scenes[$j].Width $plotH $palette.Plot[$j % $palette.Plot.Count] }
        foreach ($v in @($lo,(($lo+$hi)/2),$hi)) {
            $y = MTY $v
            MTRule $left $y $right $y $palette.Grid
            MTText ($left-8) ($y+4) ($v.ToString('0.####',$invariant)) $small $muted end
        }
        for ($j=0; $j -le $ticks; $j++) {
            $at = $t0+($t1-$t0)*$j/$ticks
            $tickX = MTX $at
            MTRule $tickX $top $tickX $bottom $palette.Grid '2 4'
            if ($k -eq 3) {
                $anchor = if ($j -eq $ticks) { 'end' } elseif (!$j) { 'start' } else { 'middle' }
                MTText $tickX ($bottom+24) (MTStamp $at) $small $muted $anchor
            }
        }
        $gapCount = 0; $gapNotes = 0; $freeX = $left
        for ($i=0; $i -lt $rows; $i++) {
            if ($null -ne $pts[$i].V) { continue }
            $first = $i
            while ($i+1 -lt $rows -and $null -eq $pts[$i+1].V) { $i++ }
            $li = [math]::Max(0,($first-1))
            $gx = $xs[$li]
            $ri = [math]::Min(($rows-1),($i+1))
            $endX = $xs[$ri]
            $span = [math]::Round(($endX-$gx),3)
            $hasGap = $true; $gapCount++
            [void]$buf.AppendLine("<rect data-gap='true' x='$gx' y='$top' width='$span' height='$plotH' fill='url(#gap)'/>")
            $when = MTStamp $times[$first]
            if ($first -ne $i) { $when += "–$(MTStamp $times[$i])" }
            $mid = ($xs[$first]+$xs[$i])/2
            $half = [math]::Ceiling($when.Length*$small*0.34)
            if ($k -gt 0 -and $mid-$half -ge $freeX -and $mid+$half -le $right) {
                $labelY = if ($Phone) { $top-45 } else { $top-7 }
                MTText $mid $labelY $when $small $muted middle
                $freeX = $mid+$half+6
            } elseif ($gapNotes -lt 2) {
                $notes.Add("$($names[$k]) 缺失 $when")
                $gapNotes++
            } elseif ($gapNotes -eq 2) {
                $notes.Add("$($names[$k]) 更多缺口见原记录。")
                $gapNotes++
            }
        }
        if ($gapCount) { $notes.Add("$($names[$k])  ·  $($track.Samples) / $rows 有效点  ·  $gapCount 处缺口") }
        for ($j=1; $j -lt $scenes.Count; $j++) {
            if (!$scenes[$j].Show) { continue }
            $sx = $scenes[$j].X
            $opacity = if ($compactScenes -and !$scenes[$j].OnPeak) { '0.38' } else { '1' }
            [void]$buf.AppendLine("<line stroke-opacity='$opacity' data-switch='true' x1='$sx' y1='$top' x2='$sx' y2='$bottom' stroke='$accent' stroke-dasharray='4 4'/>")
        }
        if ($peakIndex -ge 0 -and !$merged) {
            [void]$buf.AppendLine("<line data-peak-guide='true' x1='$peakX' y1='$top' x2='$peakX' y2='$bottom' stroke='$($palette.Guide)' stroke-opacity='0.4' stroke-width='1.6' stroke-linecap='round' stroke-dasharray='0.35 4.65'/>")
        }
        # A scene boundary leaves consecutive valid values connected. Nulls always split runs.
        $run = New-Object System.Collections.Generic.List[string]
        for ($i=0; $i -lt $rows; $i++) {
            if ($null -eq $pts[$i].V) { continue }
            $px = $xs[$i]; $py = MTY $pts[$i].V
            $run.Add("$px,$py")
            $before = $i -gt 0 -and $null -eq $pts[$i-1].V
            $after = $i+1 -lt $rows -and $null -eq $pts[$i+1].V
            if ($before -or $after) { MTDot $px $py $color 2.7 'edge' }
            if ($after -or $i -eq ($rows-1)) {
                if ($run.Count -gt 1) {
                    [void]$buf.AppendLine("<polyline points='$($run -join ' ')' fill='none' stroke='$color' stroke-width='$stroke' stroke-linejoin='round'/>")
                }
                $run.Clear()
            }
        }
        if ($focusIndex -eq $k) {
            $py = MTY $peak
            MTDot $peakX $py $accent 4.3 'peak'
            $valueText = "$($peak.ToString('0.###',$invariant)) $($display[$k])"
            $offset = [math]::Ceiling($valueText.Length*$body*0.72)+12
            if ($peakX+$offset -le $right) { MTText ($peakX+9) ($py+5) $valueText $body $accent start 700 }
            else { MTText ($peakX-9) ($py+5) $valueText $body $accent end 700 }
        }
        [void]$buf.AppendLine('</g>')
    }
    $ly = $bottom+58
    $legendX = $margin
    if ($hasGap) {
        MTBox $margin ($ly-11) 18 11 'url(#gap)'
        MTText ($margin+24) $ly '数据缺失' $small $muted
        $legendX += 96
    }
    if ($peakIndex -ge 0) {
        MTDot $legendX ($ly-5) $accent 3.5 'legend'
        MTText ($legendX+10) $ly $peakLabel $small $muted
    }
    MTText $right $ly '相对时间 (分:秒)' $small $muted end
    MTRule $margin ($ly+17) ($w-$margin) ($ly+17) $palette.Grid
    $fy = $ly+44
    if (!$hasGap) { $notes.Add("四项均有 $rows 个有效读数。") }
    $notes.Add("仅供观察，不能证明稳定性。分析警告 $(@($Data.Warnings).Count) 条")
    if (@($Data.Warnings).Count) { $notes.Add('请核对原分析报告中的警告后再解释结果。') }
    foreach ($note in $notes) {
        MTText $margin $fy $note $body $ink
        $fy += 25
    }
    $h = $fy+5
    $safe = ConvertTo-SvgText $Heading
    return @"
<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="$w" height="$h" viewBox="0 0 $w $h" role="img" data-layout="gpu-multi" data-source-sha256="$($Data.SourceSha256)">
<title>$safe</title><desc>$spanText / $Focus</desc>
<defs><pattern id="gap" width="6" height="6" patternUnits="userSpaceOnUse"><rect width="6" height="6" fill="$($palette.Gap)"/><path d="M0 6L6 0" stroke="$($palette.Hatch)"/></pattern></defs>
<rect width="$w" height="$h" fill="$($palette.Canvas)"/><g font-family="Segoe UI,Microsoft YaHei,sans-serif">
$buf
</g></svg>
"@
}

try {
    $resolvedInput = Assert-LocalReadFilePath -Path $Path
    $resolvedOutput = Resolve-LocalOutputFilePath -Path $OutputPath
}
catch {
    if ($_.Exception.Message -like 'OutputPath already exists*') {
        [Console]::Error.WriteLine('OutputPath already exists and will not be overwritten.')
    } else {
        [Console]::Error.WriteLine('Chart path rejected. Use a local input and a new local output.')
    }
    exit 2
}

if ([System.IO.Path]::GetExtension($resolvedOutput) -notmatch '^\.svg$') {
    [Console]::Error.WriteLine("Only SVG output is supported in this first chart renderer.")
    exit 2
}

$resolvedInputFormat = if ($InputFormat -eq "Auto") {
    if ([System.IO.Path]::GetExtension($resolvedInput) -ieq ".json") {
        "NormalizedJson"
    }
    else {
        "Csv"
    }
}
else {
    $InputFormat
}

$chartStage = 'selection'
$trendRequested = $PSBoundParameters.ContainsKey('TrendMetric')
if (!$GpuMultiTrack -and $PSBoundParameters.ContainsKey('PeakTrack')) {
    throw "PeakTrack requires GpuMultiTrack."
}
if ($GpuMultiTrack -and ($trendRequested -or $resolvedInputFormat -ne 'Csv' -or $ClockVoltageTimeline -or $IncludeColumn.Count -or $PSBoundParameters.ContainsKey('MaxSeries'))) {
    throw "Use GpuMultiTrack with a timestamped CSV and no alternate selectors."
}
if (!$GpuMultiTrack -and !$trendRequested -and ($PSBoundParameters.ContainsKey('TrendLayout') -or $PSBoundParameters.ContainsKey('SceneStartsSeconds'))) {
    throw "TrendLayout and SceneStartsSeconds require TrendMetric or GpuMultiTrack."
}
if ($trendRequested -and ($resolvedInputFormat -ne 'Csv' -or $ClockVoltageTimeline -or $IncludeColumn.Count -or $PSBoundParameters.ContainsKey('MaxSeries'))) {
    throw "Use TrendMetric with a timestamped CSV and no alternate selectors."
}

if ($resolvedInputFormat -eq "Csv") {
    $analyzerPath = Join-Path $PSScriptRoot "analyze-telemetry.ps1"
    if (-not (Test-Path -LiteralPath $analyzerPath -PathType Leaf)) {
        throw "Telemetry analyzer is missing: $analyzerPath"
    }

    $analyzerParameters = @{
        Path = $resolvedInput
        Format = "ChartData"
        Delimiter = $Delimiter
        MaxInputMegabytes = $MaxInputMegabytes
        MaxChartPoints = $MaxPoints
    }
    if ($WarmupSeconds -gt 0) {
        $analyzerParameters.WarmupSeconds = $WarmupSeconds
    }
    if ($DurationSeconds -gt 0) {
        $analyzerParameters.DurationSeconds = $DurationSeconds
    }
    if ($WarmupRows -gt 0) {
        $analyzerParameters.WarmupRows = $WarmupRows
    }
    if ($MaxRows -gt 0) {
        $analyzerParameters.MaxRows = $MaxRows
    }
    if ($IncludeColumn.Count -gt 0) {
        $analyzerParameters.IncludeColumn = $IncludeColumn
    }
    if ($HideFileName) {
        $analyzerParameters.HideFileName = $true
    }

    $chartStage = 'analysis'
    $chartJson = & $analyzerPath @analyzerParameters -Verbose:$false -Debug:$false | Out-String
    if ([string]::IsNullOrWhiteSpace($chartJson)) {
        throw "Telemetry analyzer returned no chart data."
    }
    try {
        $chartData = $chartJson | ConvertFrom-Json
    }
    catch {
        throw "Telemetry analyzer returned invalid chart data: $($_.Exception.Message)"
    }
}
elseif ($resolvedInputFormat -eq "ChartData") {
    foreach ($name in @(
        "WarmupSeconds", "DurationSeconds", "WarmupRows", "MaxRows",
        "Delimiter", "MaxInputMegabytes", "MaxPoints"
    )) {
        if ($PSBoundParameters.ContainsKey($name)) {
            [Console]::Error.WriteLine(
                "ChartData is already windowed and downsampled; do not combine it with -$name."
            )
            exit 2
        }
    }
    try {
        $chartData = Get-Content -Raw -LiteralPath $resolvedInput -Encoding UTF8 |
            ConvertFrom-Json
    }
    catch {
        Stop-WithNormalizedInputError "ChartData JSON is invalid."
    }
    if ([string]$chartData.ChartDataVersion -ne "1.0") {
        Stop-WithNormalizedInputError "ChartDataVersion must be '1.0'."
    }
    if (
        $null -eq $chartData.PSObject.Properties["Series"] -or
        $chartData.Series -isnot [System.Array] -or
        @($chartData.Series).Count -eq 0
    ) {
        Stop-WithNormalizedInputError "ChartData.Series must be a non-empty array."
    }
    if (
        $null -eq $chartData.PSObject.Properties["Warnings"] -or
        $chartData.Warnings -isnot [System.Array]
    ) {
        Stop-WithNormalizedInputError "ChartData.Warnings must be an array."
    }
    if ($HideFileName) {
        $chartData.FileName = "[hidden]"
    }
}
else {
    foreach ($name in @(
        "WarmupSeconds", "DurationSeconds", "WarmupRows", "MaxRows",
        "Delimiter", "MaxInputMegabytes", "MaxPoints"
    )) {
        if ($PSBoundParameters.ContainsKey($name)) {
            [Console]::Error.WriteLine(
                "Normalized JSON is already windowed and downsampled; do not combine it with -$name."
            )
            exit 2
        }
    }

    try {
        $normalized = Get-Content -Raw -LiteralPath $resolvedInput -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        Stop-WithNormalizedInputError "Normalized telemetry JSON is invalid."
    }
    foreach ($requiredName in @(
        "NormalizedTelemetryVersion", "AdapterVersion", "Source", "Sampling",
        "DataQuality", "Sensors", "ChartData", "Warnings"
    )) {
        if ($null -eq $normalized.PSObject.Properties[$requiredName]) {
            Stop-WithNormalizedInputError "Normalized telemetry document is missing required section '$requiredName'."
        }
    }
    if ([string]$normalized.NormalizedTelemetryVersion -ne "1.0") {
        Stop-WithNormalizedInputError "NormalizedTelemetryVersion must be '1.0'."
    }
    if ([string]$normalized.AdapterVersion -ne "1.0.0") {
        Stop-WithNormalizedInputError "AdapterVersion must be '1.0.0'."
    }

    $source = $normalized.PSObject.Properties["Source"].Value
    if ($null -eq $source -or $source -is [string] -or $source -is [System.Array]) {
        Stop-WithNormalizedInputError "Normalized telemetry Source must be an object."
    }
    foreach ($sourceName in @("Tool", "Version", "InputKind", "InputFileName", "InputSha256", "MixedSources")) {
        if ($null -eq $source.PSObject.Properties[$sourceName]) {
            Stop-WithNormalizedInputError "Normalized telemetry Source is missing '$sourceName'."
        }
    }
    if ([string]::IsNullOrWhiteSpace([string]$source.Tool) -or
        [string]::IsNullOrWhiteSpace([string]$source.Version)) {
        Stop-WithNormalizedInputError "Normalized telemetry Source.Tool and Source.Version are required."
    }
    if ([string]$source.InputKind -notin @("csv", "sensor-snapshot")) {
        Stop-WithNormalizedInputError "Normalized telemetry Source.InputKind is invalid."
    }
    if ([string]$source.InputSha256 -notmatch '^[0-9a-fA-F]{64}$') {
        Stop-WithNormalizedInputError "Normalized telemetry Source.InputSha256 must be a SHA-256 hash."
    }

    $sampling = $normalized.PSObject.Properties["Sampling"].Value
    if ($null -eq $sampling -or $sampling -is [string] -or $sampling -is [System.Array]) {
        Stop-WithNormalizedInputError "Normalized telemetry Sampling must be an object."
    }
    if ([string]$sampling.Consistency -notin @("stable", "variable", "unknown")) {
        Stop-WithNormalizedInputError "Normalized telemetry Sampling.Consistency is invalid."
    }

    $sensorsProperty = $normalized.PSObject.Properties["Sensors"]
    if ($sensorsProperty.Value -isnot [System.Array] -or @($sensorsProperty.Value).Count -eq 0) {
        Stop-WithNormalizedInputError "Normalized telemetry Sensors must be a non-empty array."
    }
    foreach ($sensor in @($sensorsProperty.Value)) {
        foreach ($sensorName in @("Name", "Category", "Unit", "Header")) {
            if ($null -eq $sensor.PSObject.Properties[$sensorName] -or
                [string]::IsNullOrWhiteSpace([string]$sensor.$sensorName)) {
                Stop-WithNormalizedInputError "Normalized telemetry sensor is missing '$sensorName'."
            }
        }
    }

    $quality = $normalized.PSObject.Properties["DataQuality"].Value
    if ($null -eq $quality -or $quality -is [string] -or $quality -is [System.Array]) {
        Stop-WithNormalizedInputError "Normalized telemetry DataQuality must be an object."
    }
    if ([string]$quality.Status -notin @("complete", "partial", "warnings")) {
        Stop-WithNormalizedInputError "Normalized telemetry DataQuality.Status is invalid."
    }
    foreach ($qualityName in @("SeriesCount", "MissingValueCount", "Window")) {
        if ($null -eq $quality.PSObject.Properties[$qualityName]) {
            Stop-WithNormalizedInputError "Normalized telemetry DataQuality is missing '$qualityName'."
        }
    }

    $warningsProperty = $normalized.PSObject.Properties["Warnings"]
    if ($warningsProperty.Value -isnot [System.Array]) {
        Stop-WithNormalizedInputError "Normalized telemetry Warnings must be an array."
    }

    $chartData = $normalized.PSObject.Properties["ChartData"].Value
    if ($null -eq $chartData -or $chartData -is [string] -or $chartData -is [System.Array]) {
        Stop-WithNormalizedInputError "Normalized telemetry ChartData must be an object."
    }
    if ([string]$chartData.ChartDataVersion -ne "1.0") {
        Stop-WithNormalizedInputError "Normalized telemetry ChartDataVersion must be '1.0'."
    }
    $chartSeriesProperty = $chartData.PSObject.Properties["Series"]
    if ($null -eq $chartSeriesProperty -or
        $chartSeriesProperty.Value -isnot [System.Array] -or
        @($chartSeriesProperty.Value).Count -eq 0) {
        Stop-WithNormalizedInputError "Normalized telemetry ChartData.Series must be a non-empty array."
    }
    if ($null -eq $chartData.PSObject.Properties["Warnings"] -or
        $chartData.Warnings -isnot [System.Array]) {
        Stop-WithNormalizedInputError "Normalized telemetry ChartData.Warnings must be an array."
    }
    $mergedWarnings = New-Object System.Collections.Generic.List[string]
    $warningSeen = New-Object System.Collections.Generic.HashSet[string]
    foreach ($warningValue in @(@($chartData.Warnings) + @($warningsProperty.Value))) {
        $warningText = ([string]$warningValue) -replace "[\p{Cc}\p{Cf}]", " "
        $warningText = $warningText.Trim()
        if (-not [string]::IsNullOrWhiteSpace($warningText) -and $warningSeen.Add($warningText)) {
            $mergedWarnings.Add($warningText) | Out-Null
        }
    }
    $chartData.Warnings = @($mergedWarnings.ToArray())
    if ($HideFileName) {
        $chartData.FileName = "[hidden]"
    }
}

$chartStage = 'rendering'
$availableSeries = @($chartData.Series)
if ($availableSeries.Count -eq 0) {
    throw "No recognized numeric telemetry series can be charted. Use -IncludeColumn when the column role is clear."
}

if ($GpuMultiTrack) {
    $heading = if ($PSBoundParameters.ContainsKey('Title')) { $Title } else { '' }
    $multiSvg = New-GpuMultiTrackSvg -Data $chartData -Cuts $SceneStartsSeconds -Phone ($TrendLayout -eq 'Mobile') -Heading $heading -Focus $PeakTrack
    Write-Output (Write-LocalOutputFile -Path $resolvedOutput -Content $multiSvg)
    return
}

if ($trendRequested) {
    $matched = @($availableSeries | Where-Object { $_.Metric -eq $TrendMetric })
    if ($matched.Count -ne 1) { throw "TrendMetric must match one exact analyzer metric." }
    $heading = if ($PSBoundParameters.ContainsKey('Title')) { $Title } else { '' }
    $trendSvg = New-TrendSvg -Data $chartData -Series $matched[0] -Cuts $SceneStartsSeconds -Phone ($TrendLayout -eq 'Mobile') -Heading $heading
    Write-Output (Write-LocalOutputFile -Path $resolvedOutput -Content $trendSvg)
    return
}

if ($ClockVoltageTimeline) {
    if ([bool](Get-PropertyValue -Object $chartData -Name "TimeBased" -Default $false) -ne $true) {
        [Console]::Error.WriteLine(
            "-ClockVoltageTimeline requires timestamped telemetry so the x-axis is time."
        )
        exit 2
    }
    $clockSeries = Find-FirstChartSeries `
        -Series $availableSeries `
        -MetricNames @(
            "GPU effective clock (MHz)",
            "GPU core clock (MHz)"
        )
    $voltageSeries = Find-FirstChartSeries `
        -Series $availableSeries `
        -MetricNames @("GPU core voltage (V)")
    if ($null -eq $clockSeries -or $null -eq $voltageSeries) {
        [Console]::Error.WriteLine(
            "-ClockVoltageTimeline requires both a GPU effective/core clock series and a GPU core voltage series."
        )
        exit 2
    }

    $timelineSvg = New-ClockVoltageTimelineSvg `
        -ChartData $chartData `
        -ClockSeries $clockSeries `
        -VoltageSeries $voltageSeries `
        -TitleText $chartTitle
    $writtenPath = Write-LocalOutputFile `
        -Path $resolvedOutput `
        -Content $timelineSvg
    Write-Output $writtenPath
    exit 0
}

$selectedSeries = @(Select-ChartSeries -Series $availableSeries -Maximum $MaxSeries -ExplicitPatterns $IncludeColumn)
if ($selectedSeries.Count -eq 0) {
    throw "No telemetry series with usable points can be charted."
}

$width = 1200
$left = 104
$right = 72
$top = 154
$panelHeight = 228
$plotHeight = 146
$plotWidth = $width - $left - $right
$height = $top + ($selectedSeries.Count * $panelHeight) + 92
$svg = New-Object System.Text.StringBuilder

[void]$svg.AppendLine('<?xml version="1.0" encoding="UTF-8"?>')
[void]$svg.AppendLine("<svg xmlns=`"http://www.w3.org/2000/svg`" width=`"$width`" height=`"$height`" viewBox=`"0 0 $width $height`" role=`"img`" aria-labelledby=`"chart-title chart-desc`">")
[void]$svg.AppendLine("  <title id=`"chart-title`">$(ConvertTo-SvgText $chartTitle)</title>")
[void]$svg.AppendLine("  <desc id=`"chart-desc`">Telemetry time-series chart. Evidence view only; it does not prove hardware stability.</desc>")
[void]$svg.AppendLine('  <defs>')
[void]$svg.AppendLine('    <linearGradient id="page" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#080b10"/><stop offset="1" stop-color="#0d1319"/></linearGradient>')
[void]$svg.AppendLine('    <linearGradient id="panel" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#111820"/><stop offset="1" stop-color="#0b1016"/></linearGradient>')
    [void]$svg.AppendLine("    <filter id=`"glow`" filterUnits=`"userSpaceOnUse`" x=`"0`" y=`"0`" width=`"$width`" height=`"$height`"><feGaussianBlur stdDeviation=`"2.5`" result=`"blur`"/><feMerge><feMergeNode in=`"blur`"/><feMergeNode in=`"SourceGraphic`"/></feMerge></filter>")
[void]$svg.AppendLine('  </defs>')
[void]$svg.AppendLine("  <rect width=`"$width`" height=`"$height`" fill=`"url(#page)`"/>")
[void]$svg.AppendLine('  <g font-family="Segoe UI, Microsoft YaHei, sans-serif" fill="#edf3f6">')
[void]$svg.AppendLine("    <text x=`"$left`" y=`"60`" font-size=`"28`" font-weight=`"600`" letter-spacing=`"-0.5`">$(ConvertTo-SvgText $chartTitle)</text>")
[void]$svg.AppendLine("    <text x=`"$left`" y=`"88`" font-size=`"13`" fill=`"#8b98a4`">$(ConvertTo-SvgText $chartData.FileName)  /  $(ConvertTo-SvgText $chartData.Window)</text>")
[void]$svg.AppendLine("    <text x=`"$left`" y=`"110`" font-size=`"11`" fill=`"#64727f`">$(ConvertTo-SvgText $chartData.AnalyzedRows) analyzed rows  /  x-axis: $(ConvertTo-SvgText $chartData.XAxisLabel)</text>")

$panelIndex = 0
foreach ($seriesItem in $selectedSeries) {
    $panelTop = $top + ($panelIndex * $panelHeight)
    $plotTop = $panelTop + 52
    $plotBottom = $plotTop + $plotHeight
    $points = @($seriesItem.Points)
    $validPoints = @($points | Where-Object { $null -ne $_.V -and $null -ne $_.T })
    if ($validPoints.Count -eq 0) {
        $panelIndex++
        continue
    }

    # Rows with a known time but no reading still delimit the input window.
    $xValues = @($points | Where-Object { $null -ne $_.T } | ForEach-Object { [double]$_.T })
    $yValues = @($validPoints | ForEach-Object { [double]$_.V })
    $xMinimum = ($xValues | Measure-Object -Minimum).Minimum
    $xMaximum = ($xValues | Measure-Object -Maximum).Maximum
    $yMinimum = ($yValues | Measure-Object -Minimum).Minimum
    $yMaximum = ($yValues | Measure-Object -Maximum).Maximum
    if ($xMaximum -le $xMinimum) {
        $xMaximum = $xMinimum + 1
    }
    $rawYRange = $yMaximum - $yMinimum
    $yPad = if ($rawYRange -gt 0) { $rawYRange * .08 } else { [Math]::Max(1, [Math]::Abs($yMaximum) * .05) }
    $plotYMinimum = $yMinimum - $yPad
    if ($yMinimum -ge 0 -and $plotYMinimum -lt 0) {
        $plotYMinimum = 0
    }
    $plotYMaximum = $yMaximum + $yPad
    $plotYRange = $plotYMaximum - $plotYMinimum
    if ($plotYRange -le 0) {
        $plotYRange = 1
    }
    $color = Get-SeriesColor -Metric ([string]$seriesItem.Metric)
    $isMemoryClock = [string]$seriesItem.Metric -eq "GPU memory clock (MHz)"
    $seriesStrokeWidth = if ($isMemoryClock) { "3.2" } else { "2" }
    $areaOpacity = if ($isMemoryClock) { "0.035" } else { "0.08" }
    $unit = ConvertTo-SvgText $seriesItem.Unit
    $metricText = ConvertTo-SvgText $seriesItem.Metric
    $sourceText = ConvertTo-SvgText $seriesItem.SourceColumn
    $minimumText = Format-SvgNumber ([double]$seriesItem.Min)
    $meanText = Format-SvgNumber ([double]$seriesItem.Mean)
    $maximumText = Format-SvgNumber ([double]$seriesItem.Max)

    [void]$svg.AppendLine("    <rect x=`"$left`" y=`"$panelTop`" width=`"$plotWidth`" height=`"$($panelHeight - 18)`" rx=`"10`" fill=`"url(#panel)`" stroke=`"#26313b`"/>")
    [void]$svg.AppendLine("    <text x=`"$($left + 22)`" y=`"$($panelTop + 28)`" font-size=`"15`" font-weight=`"600`">$metricText</text>")
    [void]$svg.AppendLine("    <text x=`"$($left + 22)`" y=`"$($panelTop + 44)`" font-size=`"10`" fill=`"#73818d`">$sourceText</text>")
    [void]$svg.AppendLine("    <text data-panel-stat=`"summary`" x=`"$($width - $right - 18)`" y=`"$($panelTop + 27)`" text-anchor=`"end`" font-size=`"10`" fill=`"#8c9aa6`">min $minimumText  ·  mean $meanText  ·  max $maximumText  $unit</text>")

    for ($gridIndex = 0; $gridIndex -le 4; $gridIndex++) {
        $gridY = $plotTop + ($plotHeight * $gridIndex / 4)
        $gridOpacity = if ($gridIndex -eq 0) { "0.7" } else { "0.36" }
        [void]$svg.AppendLine("    <line x1=`"$left`" y1=`"$($gridY.ToString('0.###', $invariant))`" x2=`"$($width - $right)`" y2=`"$($gridY.ToString('0.###', $invariant))`" stroke=`"#26313b`" stroke-width=`"1`" opacity=`"$gridOpacity`"/>")
    }
    $minimumYText = ConvertTo-SvgText (Format-SvgNumber $plotYMinimum)
    $maximumYText = ConvertTo-SvgText (Format-SvgNumber $plotYMaximum)
    [void]$svg.AppendLine("    <text x=`"$($left - 10)`" y=`"$($plotTop + 4)`" text-anchor=`"end`" font-size=`"9`" fill=`"#64727f`">$maximumYText</text>")
    [void]$svg.AppendLine("    <text x=`"$($left - 10)`" y=`"$plotBottom`" text-anchor=`"end`" font-size=`"9`" fill=`"#64727f`">$minimumYText</text>")

    $segments = New-Object System.Collections.Generic.List[object]
    $currentSegment = New-Object System.Collections.Generic.List[object]
    foreach ($point in $points) {
        if ($null -eq $point.V -or $null -eq $point.T) {
            if ($currentSegment.Count -gt 0) {
                $segments.Add([object[]]$currentSegment.ToArray()) | Out-Null
                $currentSegment.Clear()
            }
            continue
        }

        $x = $left + (([double]$point.T - $xMinimum) / ($xMaximum - $xMinimum)) * $plotWidth
        $y = $plotBottom - (([double]$point.V - $plotYMinimum) / $plotYRange) * $plotHeight
        $currentSegment.Add([pscustomobject]@{ X = $x; Y = $y }) | Out-Null
    }
    if ($currentSegment.Count -gt 0) {
        $segments.Add([object[]]$currentSegment.ToArray()) | Out-Null
    }

    foreach ($segment in $segments) {
        if ($segment.Count -lt 2) {
            [void]$svg.AppendLine("    <circle cx=`"$($segment[0].X.ToString('0.###', $invariant))`" cy=`"$($segment[0].Y.ToString('0.###', $invariant))`" r=`"2.5`" fill=`"$color`"/>")
            continue
        }
        $polylinePoints = New-PolylinePoints -Coordinates $segment
        $areaPoints = "$($segment[0].X.ToString('0.###', $invariant)),$($plotBottom.ToString('0.###', $invariant)) $polylinePoints $($segment[$segment.Count - 1].X.ToString('0.###', $invariant)),$($plotBottom.ToString('0.###', $invariant))"
        [void]$svg.AppendLine("    <polygon points=`"$areaPoints`" fill=`"$color`" opacity=`"$areaOpacity`"/>")
        $seriesKind = if ($isMemoryClock) { " data-series-kind=`"memory-clock`"" } else { "" }
        if ($isMemoryClock) {
            [void]$svg.AppendLine("    <polyline data-series-halo=`"memory-clock`" points=`"$polylinePoints`" fill=`"none`" stroke=`"$color`" stroke-width=`"7`" stroke-linecap=`"round`" stroke-linejoin=`"round`" opacity=`"0.12`" filter=`"url(#glow)`"/>")
        }
        [void]$svg.AppendLine("    <polyline$seriesKind points=`"$polylinePoints`" fill=`"none`" stroke=`"$color`" stroke-width=`"$seriesStrokeWidth`" stroke-linecap=`"round`" stroke-linejoin=`"round`" filter=`"url(#glow)`"/>")
        if ($isMemoryClock) {
            $markerStep = [Math]::Max(1, [Math]::Floor($segment.Count / 7))
            for ($markerIndex = 0; $markerIndex -lt $segment.Count; $markerIndex += $markerStep) {
                $marker = $segment[$markerIndex]
                [void]$svg.AppendLine("    <circle data-series-marker=`"memory-clock`" cx=`"$($marker.X.ToString('0.###', $invariant))`" cy=`"$($marker.Y.ToString('0.###', $invariant))`" r=`"3`" fill=`"$color`" stroke=`"#0b1016`" stroke-width=`"1.2`"/>")
            }
            $lastMarker = $segment[$segment.Count - 1]
            [void]$svg.AppendLine("    <circle data-series-marker=`"memory-clock`" cx=`"$($lastMarker.X.ToString('0.###', $invariant))`" cy=`"$($lastMarker.Y.ToString('0.###', $invariant))`" r=`"3`" fill=`"$color`" stroke=`"#0b1016`" stroke-width=`"1.2`"/>")
        }
    }

    $lastValid = $validPoints[$validPoints.Count - 1]
    $lastX = $left + (([double]$lastValid.T - $xMinimum) / ($xMaximum - $xMinimum)) * $plotWidth
    $lastY = $plotBottom - (([double]$lastValid.V - $plotYMinimum) / $plotYRange) * $plotHeight
    [void]$svg.AppendLine("    <circle cx=`"$($lastX.ToString('0.###', $invariant))`" cy=`"$($lastY.ToString('0.###', $invariant))`" r=`"3.2`" fill=`"$color`"/>")

    $xStartText = ConvertTo-SvgText (Format-SvgNumber $xMinimum)
    $xEndText = ConvertTo-SvgText (Format-SvgNumber $xMaximum)
    [void]$svg.AppendLine("    <text x=`"$left`" y=`"$($plotBottom + 18)`" font-size=`"9`" fill=`"#64727f`">$xStartText</text>")
    [void]$svg.AppendLine("    <text x=`"$($width - $right)`" y=`"$($plotBottom + 18)`" text-anchor=`"end`" font-size=`"9`" fill=`"#64727f`">$xEndText</text>")
    [void]$svg.AppendLine("    <text data-panel-stat=`"samples`" x=`"$($width - $right - 18)`" y=`"$($panelTop + 43)`" text-anchor=`"end`" font-size=`"9`" fill=`"#64727f`">$($seriesItem.Samples) samples$(if ($seriesItem.Downsampled) { ' · downsampled' } else { '' })</text>")
    $panelIndex++
}

$footerY = $height - 36
$warningCount = @($chartData.Warnings).Count
$firstWarning = if ($warningCount -gt 0) {
    $warningText = ([string]$chartData.Warnings[0]) -replace "\s+", " "
    $warningText.Trim()
}
else {
    ""
}
if ($firstWarning.Length -gt 150) {
    $firstWarning = $firstWarning.Substring(0, 147) + "..."
}
$warningSummary = if ([string]::IsNullOrWhiteSpace($firstWarning)) {
    ""
}
else {
    "  First warning: $firstWarning"
}
$footerText = "Evidence view only - it does not prove stability.  Warnings: $warningCount$warningSummary"
[void]$svg.AppendLine("    <text x=`"$left`" y=`"$footerY`" font-size=`"10`" fill=`"#64727f`">$(ConvertTo-SvgText $footerText)</text>")
[void]$svg.AppendLine('  </g>')
[void]$svg.AppendLine('</svg>')

$writtenPath = Write-LocalOutputFile -Path $resolvedOutput -Content $svg.ToString()
Write-Output $writtenPath
}
catch {
    # Do not expose the ErrorRecord, path, arguments or script position.
    [Console]::Error.WriteLine("Chart rejected ($chartStage). Check input, options and a new writable output.")
    exit 2
}
