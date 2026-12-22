[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$AnalyzerPath,

    [Parameter(Mandatory = $true)]
    [string]$RendererPath
)

$ErrorActionPreference = "Stop"
$failures = New-Object System.Collections.Generic.List[string]

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )

    if (-not $Condition) {
        $failures.Add($Message)
    }
}

$resolvedAnalyzer = (Resolve-Path -LiteralPath $AnalyzerPath).Path
$resolvedRenderer = (Resolve-Path -LiteralPath $RendererPath).Path
$resolvedGanttRenderer = (
    Resolve-Path -LiteralPath (
        Join-Path (Split-Path -Parent $resolvedRenderer) "render-gantt-chart.ps1"
    )
).Path
$powershell = (Get-Command powershell.exe -ErrorAction Stop).Source
$previousErrorPreference = $ErrorActionPreference
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) "pcwb-chart-$([guid]::NewGuid().ToString('N'))"

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding($false)

    $tokens = $null
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile(
        $resolvedRenderer,
        [ref]$tokens,
        [ref]$parseErrors
    ) | Out-Null
    Assert-True ($parseErrors.Count -eq 0) "Chart renderer syntax errors: $($parseErrors -join '; ')"
    $ganttTokens = $null
    $ganttParseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile(
        $resolvedGanttRenderer,
        [ref]$ganttTokens,
        [ref]$ganttParseErrors
    ) | Out-Null
    Assert-True ($ganttParseErrors.Count -eq 0) "Gantt renderer syntax errors: $($ganttParseErrors -join '; ')"

    $telemetryPath = Join-Path $tempRoot "telemetry.csv"
    $telemetryContent = @'
"Date","Time","GPU Temperature [C]","GPU Power [W]","FPS"
"2026-11-03","12:00:00","55","120","70"
"2026-11-03","12:00:01","58","140","72"
"2026-11-03","12:00:02","61","155","71"
"2026-11-03","12:00:03","66","170","68"
"2026-11-03","12:00:04","63","160","69"
'@
    [IO.File]::WriteAllText($telemetryPath, $telemetryContent, $utf8)

    $chartData = & $resolvedAnalyzer -Path $telemetryPath -Format ChartData -MaxChartPoints 100 | ConvertFrom-Json
    Assert-True ($chartData.ChartDataVersion -eq "1.0") "Chart data version is missing."
    Assert-True ($chartData.AnalyzerVersion -eq "1.3.0") "Analyzer version was not updated for chart data."
    Assert-True ($chartData.TimeBased -eq $true) "Timestamped input was not exposed as a time-based chart."
    Assert-True ($chartData.XAxisLabel -eq "seconds") "Timestamped chart x-axis label is wrong."
    Assert-True ($chartData.Sampling.Consistency -eq "stable") "Stable chart sampling was not reported as stable."
    Assert-True ($chartData.Sampling.IntervalSecondsMedian -eq 1) "Chart sampling median is wrong."
    Assert-True (@($chartData.Series).Count -ge 3) "Expected at least three chartable series."

    $temperatureSeries = @($chartData.Series | Where-Object { $_.Metric -eq "GPU temperature (C)" }) | Select-Object -First 1
    $powerSeries = @($chartData.Series | Where-Object { $_.Metric -eq "GPU power (W)" }) | Select-Object -First 1
    $fpsSeries = @($chartData.Series | Where-Object { $_.Metric -eq "FPS" }) | Select-Object -First 1
    Assert-True ($null -ne $temperatureSeries -and $temperatureSeries.Unit -eq "C") "Temperature chart unit is missing."
    Assert-True ($null -ne $powerSeries -and $powerSeries.Unit -eq "W") "Power chart unit is missing."
    Assert-True ($null -ne $fpsSeries -and $fpsSeries.Unit -eq "FPS") "FPS chart unit is missing."
    Assert-True (@($temperatureSeries.Points).Count -eq 5) "Temperature chart should contain five points."

    $svgPath = Join-Path $tempRoot "overview.svg"
    $renderedPath = (& $resolvedRenderer -Path $telemetryPath -OutputPath $svgPath | Select-Object -Last 1)
    $svg = Get-Content -Raw -LiteralPath $svgPath
    Assert-True ($renderedPath -eq $svgPath) "Renderer did not report the created SVG path."
    Assert-True ($svg.StartsWith('<?xml version="1.0" encoding="UTF-8"?>')) "SVG XML declaration is missing."
    Assert-True ($svg.Contains("<svg ")) "SVG root element is missing."
    Assert-True ($svg.Contains("Telemetry overview")) "Default chart title is missing."
    Assert-True ($svg.Contains("GPU temperature (C)")) "Temperature panel is missing."
    Assert-True ($svg.Contains("GPU power (W)")) "Power panel is missing."
    Assert-True ($svg.Contains(">FPS<")) "FPS panel is missing."
    Assert-True ($svg.Contains("<polyline")) "Rendered chart contains no line series."
    Assert-True (
        $svg.Contains('data-panel-stat="summary" x="1110"') -and
        $svg.Contains('data-panel-stat="samples" x="1110"')
    ) "Panel statistics are not inset from the right edge."
    Assert-True (-not ($svg -match "NaN|Infinity")) "Rendered SVG contains a non-finite value."
    Assert-True (-not ($svg -match ">\-\d+(?:\.\d+)?</text>")) "A non-negative telemetry series received a negative axis label."

    $clockVoltagePath = Join-Path $tempRoot "clock-voltage.csv"
    [IO.File]::WriteAllText($clockVoltagePath, @'
"Date","Time","GPU Effective Clock [MHz]","GPU Core Clock [MHz]","GPU Core Voltage [V]","GPU Temperature [C]","GPU Power [W]"
"2026-11-03","12:00:00","2400","2420","0.820","55","120"
"2026-11-03","12:00:01","2470","2480","0.835","58","130"
"2026-11-03","12:00:02","2500","2510","0.845","61","140"
"2026-11-03","12:00:03","2510","2520","0.845","63","145"
"2026-11-03","12:00:04","1500","1510","0.650","40","10"
'@, $utf8)
    $clockVoltageSvgPath = Join-Path $tempRoot "clock-voltage.svg"
    $renderedClockVoltagePath = (
        & $resolvedRenderer `
            -Path $clockVoltagePath `
            -OutputPath $clockVoltageSvgPath `
            -ClockVoltageTimeline |
            Select-Object -Last 1
    )
    $clockVoltageSvg = Get-Content -Raw -LiteralPath $clockVoltageSvgPath -Encoding UTF8
    Assert-True (
        $renderedClockVoltagePath -eq $clockVoltageSvgPath
    ) "Clock/voltage timeline renderer did not report the created SVG path."
    Assert-True (
        $clockVoltageSvg.Contains('data-chart-mode="clock-voltage-time"')
    ) "Clock/voltage timeline mode marker is missing."
    Assert-True (
        $clockVoltageSvg.Contains("GPU effective clock (MHz)")
    ) "Clock/voltage timeline did not prefer the effective clock series."
    Assert-True (
        -not $clockVoltageSvg.Contains(">GPU core clock (MHz)<")
    ) "Clock/voltage timeline should not also plot the fallback core clock when effective clock exists."
    Assert-True (
        $clockVoltageSvg.Contains("GPU core voltage (V)")
    ) "Clock/voltage timeline is missing the GPU core voltage series."
    Assert-True (
        $clockVoltageSvg.Contains("x-axis: time (seconds)")
    ) "Clock/voltage timeline did not use time as its x-axis."
    Assert-True (
        $clockVoltageSvg.Contains("Frequency (MHz)") -and
        $clockVoltageSvg.Contains("Core voltage (V)")
    ) "Clock/voltage timeline is missing one of its aligned y-axis labels."
    Assert-True (
        $clockVoltageSvg.Contains(
            "cannot reconstruct the configured voltage-point table"
        )
    ) "Clock/voltage timeline overstates what runtime telemetry can reconstruct."
    Assert-True (
        ([regex]::Matches($clockVoltageSvg, "<polyline")).Count -eq 2
    ) "Clock/voltage timeline did not render one frequency line and one voltage line."
    Assert-True (
        $clockVoltageSvg.Contains('data-series="gpu-clock"') -and
        $clockVoltageSvg.Contains('data-plot-lane="clock"')
    ) "Clock/voltage timeline is missing the frequency lane."
    Assert-True (
        $clockVoltageSvg.Contains('data-series="gpu-voltage"') -and
        $clockVoltageSvg.Contains('data-plot-lane="voltage"')
    ) "Clock/voltage timeline is missing the separate voltage lane."
    foreach ($extremeKey in @(
        "gpu-clock-max",
        "gpu-clock-min",
        "gpu-voltage-max",
        "gpu-voltage-min"
    )) {
        Assert-True (
            $clockVoltageSvg.Contains(('data-extreme="{0}"' -f $extremeKey))
        ) "Clock/voltage timeline is missing numeric extreme '$extremeKey'."
    }
    Assert-True (
        $clockVoltageSvg.Contains('data-extreme-label="gpu-clock-readout"') -and
        $clockVoltageSvg.Contains('data-extreme-label="gpu-voltage-readout"')
    ) "Clock/voltage timeline is missing its extrema readout outside the plot."
    Assert-True (
        $clockVoltageSvg.Contains("有效段最高 2510.0 MHz") -and
        $clockVoltageSvg.Contains("有效段最低 2400.0 MHz") -and
        $clockVoltageSvg.Contains("有效段最高 0.845 V") -and
        $clockVoltageSvg.Contains("有效段最低 0.820 V")
    ) "Clock/voltage extreme labels do not contain the expected values and units."
    Assert-True (
        -not ($clockVoltageSvg -match "NaN|Infinity")
    ) "Clock/voltage timeline contains a non-finite value."

    $coreClockPath = Join-Path $tempRoot "core-clock.csv"
    [IO.File]::WriteAllText($coreClockPath, @'
"Date","Time","GPU Core Clock [MHz]","GPU Core Voltage [V]"
"2026-11-03","12:00:00","2420","0.820"
"2026-11-03","12:00:01","2480","0.835"
'@, $utf8)
    $coreClockSvgPath = Join-Path $tempRoot "core-clock.svg"
    & $resolvedRenderer `
        -Path $coreClockPath `
        -OutputPath $coreClockSvgPath `
        -ClockVoltageTimeline | Out-Null
    $coreClockSvg = Get-Content -Raw -LiteralPath $coreClockSvgPath
    Assert-True (
        $coreClockSvg.Contains("GPU core clock (MHz)")
    ) "Clock/voltage timeline did not fall back to the core clock series."

    $missingVoltagePath = Join-Path $tempRoot "missing-voltage.csv"
    [IO.File]::WriteAllText($missingVoltagePath, @'
"Date","Time","GPU Effective Clock [MHz]"
"2026-11-03","12:00:00","2400"
"2026-11-03","12:00:01","2470"
'@, $utf8)
    $missingVoltageSvgPath = Join-Path $tempRoot "missing-voltage.svg"
    try {
        $ErrorActionPreference = "Continue"
        $missingVoltageMessage = (
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedRenderer `
                -Path $missingVoltagePath `
                -OutputPath $missingVoltageSvgPath `
                -ClockVoltageTimeline 2>&1 | Out-String
        )
    }
    finally {
        $ErrorActionPreference = $previousErrorPreference
    }
    $missingVoltageExitCode = $LASTEXITCODE
    Assert-True (
        $missingVoltageExitCode -eq 2 -and
        $missingVoltageMessage -match "requires both" -and
        -not (Test-Path -LiteralPath $missingVoltageSvgPath)
    ) "Clock/voltage timeline did not fail closed when voltage was unavailable."

    $clockVoltageRowPath = Join-Path $tempRoot "clock-voltage-rows.csv"
    [IO.File]::WriteAllText($clockVoltageRowPath, @'
"GPU Effective Clock [MHz]","GPU Core Voltage [V]"
"2400","0.820"
"2470","0.835"
'@, $utf8)
    $clockVoltageRowSvgPath = Join-Path $tempRoot "clock-voltage-rows.svg"
    try {
        $ErrorActionPreference = "Continue"
        $clockVoltageRowMessage = (
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedRenderer `
                -Path $clockVoltageRowPath `
                -OutputPath $clockVoltageRowSvgPath `
                -ClockVoltageTimeline 2>&1 | Out-String
        )
    }
    finally {
        $ErrorActionPreference = $previousErrorPreference
    }
    $clockVoltageRowExitCode = $LASTEXITCODE
    Assert-True (
        $clockVoltageRowExitCode -eq 2 -and
        $clockVoltageRowMessage -match "timestamped telemetry" -and
        -not (Test-Path -LiteralPath $clockVoltageRowSvgPath)
    ) "Clock/voltage timeline accepted row-index data as a time axis."

    $existingHash = (Get-FileHash -LiteralPath $svgPath -Algorithm SHA256).Hash
    try {
        $ErrorActionPreference = "Continue"
        $existingMessage = (
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedRenderer `
                -Path $telemetryPath -OutputPath $svgPath 2>&1 | Out-String
        )
    }
    finally {
        $ErrorActionPreference = $previousErrorPreference
    }
    $existingExitCode = $LASTEXITCODE
    $existingBlocked = (
        $existingExitCode -eq 2 -and
        $existingMessage -match "already exists" -and
        (Get-FileHash -LiteralPath $svgPath -Algorithm SHA256).Hash -eq $existingHash
    )
    Assert-True $existingBlocked "Renderer overwrote or did not reject an existing output file."

    $rowBasedPath = Join-Path $tempRoot "row-based.csv"
    [IO.File]::WriteAllText($rowBasedPath, @'
"GPU Temperature [C]","GPU Power [W]"
"50","100"
"51","110"
"52","120"
'@, $utf8)
    $rowBasedData = & $resolvedAnalyzer -Path $rowBasedPath -Format ChartData | ConvertFrom-Json
    Assert-True ($rowBasedData.TimeBased -eq $false) "CSV without timestamps should use a row-based x-axis."
    Assert-True ($rowBasedData.XAxisLabel -eq "samples") "Row-based chart x-axis label is wrong."
    $rowTemperature = @($rowBasedData.Series | Where-Object { $_.Metric -eq "GPU temperature (C)" }) | Select-Object -First 1
    Assert-True (
        $null -ne $rowTemperature -and
        @($rowTemperature.Points)[0].T -eq 1 -and
        @($rowTemperature.Points)[2].T -eq 3
    ) "Row-based points do not use one-based sample positions."

    $downsamplePath = Join-Path $tempRoot "downsample.csv"
    $builder = New-Object System.Text.StringBuilder
    [void]$builder.AppendLine('"GPU Temperature [C]","GPU Power [W]"')
    for ($index = 0; $index -lt 300; $index++) {
        $temperature = 50 + (($index * 7) % 25)
        $power = 100 + (($index * 11) % 80)
        [void]$builder.AppendLine("`"$temperature`",`"$power`"")
    }
    [IO.File]::WriteAllText($downsamplePath, $builder.ToString(), $utf8)
    $downsampled = & $resolvedAnalyzer -Path $downsamplePath -Format ChartData -MaxChartPoints 31 | ConvertFrom-Json
    $downsampledSeries = @($downsampled.Series)
    Assert-True (
        @($downsampledSeries | Where-Object { $_.Downsampled -eq $true }).Count -ge 1
    ) "Large chart data was not downsampled."
    Assert-True (
        @($downsampledSeries | Where-Object { @($_.Points).Count -gt 31 }).Count -eq 0
    ) "Downsampled series exceeded MaxChartPoints."

    $stableLargePath = Join-Path $tempRoot "stable-large.csv"
    $stableBuilder = New-Object System.Text.StringBuilder
    [void]$stableBuilder.AppendLine('"Date","Time","GPU Temperature [C]"')
    $startTime = [datetime]::ParseExact(
        "2026-11-03 12:00:00",
        "yyyy-MM-dd HH:mm:ss",
        [System.Globalization.CultureInfo]::InvariantCulture
    )
    for ($index = 0; $index -lt 120; $index++) {
        $sampleTime = $startTime.AddSeconds($index)
        [void]$stableBuilder.AppendLine(
            '"' + $sampleTime.ToString("yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture) +
            '","' + $sampleTime.ToString("HH:mm:ss", [System.Globalization.CultureInfo]::InvariantCulture) +
            '","' + (55 + ($index % 5)) + '"'
        )
    }
    [IO.File]::WriteAllText($stableLargePath, $stableBuilder.ToString(), $utf8)
    $stableLarge = & $resolvedAnalyzer -Path $stableLargePath -Format ChartData -MaxChartPoints 31 | ConvertFrom-Json
    $stableLargeSeries = @($stableLarge.Series | Where-Object { $_.Metric -eq "GPU temperature (C)" }) | Select-Object -First 1
    Assert-True ($stableLargeSeries.Downsampled -eq $true) "Stable sampling fixture was not downsampled."
    Assert-True ($stableLarge.Sampling.Consistency -eq "stable") "Downsampling falsely changed a stable sampling interval."
    Assert-True ($stableLarge.Sampling.IntervalSecondsMedian -eq 1) "Downsampled chart lost the original sampling median."

    $gapPath = Join-Path $tempRoot "downsample-gap.csv"
    $gapBuilder = New-Object System.Text.StringBuilder
    [void]$gapBuilder.AppendLine('"GPU Temperature [C]","GPU Power [W]"')
    for ($index = 0; $index -lt 300; $index++) {
        $temperature = if ($index -ge 140 -and $index -le 160) { "" } else { 55 + ($index % 5) }
        $power = 100 + ($index % 20)
        [void]$gapBuilder.AppendLine("`"$temperature`",`"$power`"")
    }
    [IO.File]::WriteAllText($gapPath, $gapBuilder.ToString(), $utf8)
    $gapData = & $resolvedAnalyzer -Path $gapPath -Format ChartData -MaxChartPoints 31 | ConvertFrom-Json
    $gapTemperature = @($gapData.Series | Where-Object { $_.Metric -eq "GPU temperature (C)" }) | Select-Object -First 1
    $gapPoints = @($gapTemperature.Points)
    Assert-True ($gapPoints.Count -le 31) "Gap-preserving downsample exceeded MaxChartPoints."
    Assert-True (
        @($gapPoints | Where-Object { $null -eq $_.V }).Count -ge 1
    ) "Downsampling removed the missing-value gap."
    $gapSvgPath = Join-Path $tempRoot "downsample-gap.svg"
    & $resolvedRenderer -Path $gapPath -OutputPath $gapSvgPath -MaxSeries 1 -MaxPoints 31 -IncludeColumn "GPU Temperature" | Out-Null
    $gapSvg = Get-Content -Raw -LiteralPath $gapSvgPath
    Assert-True (
        ([regex]::Matches($gapSvg, "<polyline")).Count -ge 2
    ) "Rendered chart connected across the missing-value gap."

    $explicitPath = Join-Path $tempRoot "explicit.csv"
    [IO.File]::WriteAllText($explicitPath, @'
"GPU Temperature [C]","GPU Power [W]","FPS","VRM Hotspot [C]"
"60","120","70","64"
"61","125","71","65"
"62","130","69","66"
'@, $utf8)
    $explicitSvgPath = Join-Path $tempRoot "explicit.svg"
    & $resolvedRenderer -Path $explicitPath -OutputPath $explicitSvgPath -MaxSeries 3 -IncludeColumn "VRM" | Out-Null
    $explicitSvg = Get-Content -Raw -LiteralPath $explicitSvgPath
    Assert-True ($explicitSvg.Contains("VRM Hotspot [C]")) "Explicit IncludeColumn series was pushed out by default series."

    $completePath = Join-Path $tempRoot "complete-overview.csv"
    [IO.File]::WriteAllText($completePath, @'
"FPS","Frame Time Presented (avg) [ms]","GPU Effective Clock [MHz]","GPU Core Clock [MHz]","GPU Core Voltage [V]","GPU Memory Clock [MHz]","GPU Power [W]","GPU Temperature [C]","GPU Hot Spot [C]","CPU Package [C]","CPU Package Power [W]"
"75","13.3","2500","2510","0.845","1875","145","62","70","66","48"
"76","13.1","2510","2520","0.845","1875","150","63","71","67","50"
'@, $utf8)
    $completeSvgPath = Join-Path $tempRoot "complete-overview.svg"
    & $resolvedRenderer -Path $completePath -OutputPath $completeSvgPath -MaxSeries 11 | Out-Null
    $completeSvg = Get-Content -Raw -LiteralPath $completeSvgPath
    foreach ($metricHeading in @(
        ">FPS<",
        "Frame time (ms)",
        "GPU effective clock (MHz)",
        "GPU core clock (MHz)",
        "GPU core voltage (V)",
        "GPU memory clock (MHz)",
        "GPU power (W)",
        "GPU temperature (C)",
        "GPU hotspot (C)",
        "CPU package temperature (C)",
        "CPU package power (W)"
    )) {
        Assert-True (
            $completeSvg.Contains($metricHeading)
        ) "Complete overview omitted metric panel '$metricHeading'."
    }

    $warningPath = Join-Path $tempRoot "warning.csv"
    [IO.File]::WriteAllText($warningPath, @'
"GPU Temperature [C]","Mystery"
"60","1"
"61","2"
"62","3"
'@, $utf8)
    $warningSvgPath = Join-Path $tempRoot "warning.svg"
    & $resolvedRenderer -Path $warningPath -OutputPath $warningSvgPath -MaxSeries 1 | Out-Null
    $warningSvg = Get-Content -Raw -LiteralPath $warningSvgPath
    Assert-True ($warningSvg.Contains("First warning:")) "Rendered chart omitted the first analyzer warning."

    $maliciousPath = Join-Path $tempRoot "malicious.csv"
    [IO.File]::WriteAllText($maliciousPath, @'
"GPU Temperature [C] <script>alert(1)</script>","GPU Power [W]"
"60","120"
"61","125"
'@, $utf8)
    $maliciousSvgPath = Join-Path $tempRoot "malicious.svg"
    & $resolvedRenderer -Path $maliciousPath -OutputPath $maliciousSvgPath -MaxSeries 1 | Out-Null
    $maliciousSvg = Get-Content -Raw -LiteralPath $maliciousSvgPath
    Assert-True (-not ($maliciousSvg -match "<script>alert\(1\)</script>")) "Source column markup was not escaped in SVG output."
    Assert-True ($maliciousSvg.Contains("&lt;script&gt;alert(1)&lt;/script&gt;")) "Escaped source column text is missing from SVG output."

    function Assert-TrendGap($Node, [double]$AxisLeft, [double]$PlotWidth, [double]$Duration, [double]$StartSec, [double]$EndSec, [string]$CaseName) {
        $culture = [Globalization.CultureInfo]::InvariantCulture
        $x = [double]::Parse($Node.GetAttribute('x'), $culture)
        $w = [double]::Parse($Node.GetAttribute('width'), $culture)
        $x0 = $AxisLeft + $PlotWidth * $StartSec / $Duration
        $x1 = $AxisLeft + $PlotWidth * $EndSec / $Duration
        Assert-True ([math]::Abs($x - $x0) -lt 0.01) "$CaseName gap left"
        Assert-True ([math]::Abs($x + $w - $x1) -lt 0.01) "$CaseName gap right"
        Assert-True ($w -gt 0 -and [math]::Abs($w - ($x1 - $x0)) -lt 0.01) "$CaseName gap width"
    }
    $unevenInput = Join-Path $tempRoot 'trend-uneven.csv'
    [IO.File]::WriteAllText($unevenInput, @'
Date,Time,GPU Power [W]
2026-11-03,12:00:00,
2026-11-03,12:00:02,100
2026-11-03,12:00:03,110
2026-11-03,12:00:05,
2026-11-03,12:00:09,130
2026-11-03,12:00:12,140
2026-11-03,12:00:16,
2026-11-03,12:00:20,
'@, $utf8)
    # Independent fixture: two gaps, two tied maxima, a scene split at t=4.
    $trendInput = Join-Path $tempRoot 'trend.csv'
    [IO.File]::WriteAllText($trendInput, @'
Date,Time,GPU Power [W]
2026-11-03,12:00:00,100
2026-11-03,12:00:01,100
2026-11-03,12:00:02,
2026-11-03,12:00:03,
2026-11-03,12:00:04,200
2026-11-03,12:00:05,200
2026-11-03,12:00:06,
2026-11-03,12:00:07,140
'@, $utf8)
    foreach ($layout in 'Desktop','Mobile') {
        $trendPath = Join-Path $tempRoot "$layout.svg"
        & $resolvedRenderer -Path $trendInput -OutputPath $trendPath -TrendMetric 'GPU power (W)' -TrendLayout $layout -SceneStartsSeconds '4' -Title '<test&>' | Out-Null
        [xml]$trendXml = Get-Content -LiteralPath $trendPath -Raw -Encoding UTF8
        $rootNode = $trendXml.DocumentElement
        $expectedWidth = if ($layout -eq 'Mobile') { '390' } else { '1200' }
        Assert-True ($rootNode.GetAttribute('width') -eq $expectedWidth) 'Trend width'
        Assert-True ($rootNode.GetAttribute('data-source-sha256') -ieq (Get-FileHash -LiteralPath $trendInput -Algorithm SHA256).Hash) 'Trend source binding'
        Assert-True ($rootNode.SelectSingleNode("*[local-name()='title']").InnerText -eq '<test&>') 'Trend escaped title'
        Assert-True ($rootNode.SelectNodes("//*[@data-gap='true']").Count -eq 2) 'Trend gap runs'
        $axisLeft = if ($layout -eq 'Mobile') { 70 } else { 102 }
        $plotWidth = if ($layout -eq 'Mobile') { 288 } else { 1042 }
        $bands = $rootNode.SelectNodes("//*[@data-gap='true']")
        Assert-TrendGap $bands[0] $axisLeft $plotWidth 7 1 4 "$layout pair"
        Assert-TrendGap $bands[1] $axisLeft $plotWidth 7 5 7 "$layout single"
        $edges = $rootNode.SelectNodes("//*[@data-gap-edge='true']")
        Assert-True ($edges.Count -eq 4) "$layout valid gap endpoints including singleton"
        Assert-True ($rootNode.SelectNodes("//*[@data-transition='true']").Count -eq 0) "$layout no transition across nulls"
        for ($g=0; $g -lt 2; $g++) {
            $ci = [Globalization.CultureInfo]::InvariantCulture
            $bx = [double]::Parse($bands[$g].GetAttribute('x'),$ci)
            $bw = [double]::Parse($bands[$g].GetAttribute('width'),$ci)
            $lx = [double]::Parse($edges[2*$g].GetAttribute('cx'),$ci)
            $rx = [double]::Parse($edges[2*$g+1].GetAttribute('cx'),$ci)
            Assert-True ([math]::Abs($lx-$bx) -lt 0.0001 -and [math]::Abs($rx-$bx-$bw) -lt 0.0001) "$layout gap touches both markers"
        }
        $unevenPath = Join-Path $tempRoot "uneven-$layout.svg"
        & $resolvedRenderer -Path $unevenInput -OutputPath $unevenPath -SceneStartsSeconds '3,5' -TrendMetric 'GPU power (W)' -TrendLayout $layout | Out-Null
        [xml]$unevenXml = Get-Content -LiteralPath $unevenPath -Raw -Encoding UTF8
        $edgeBands = $unevenXml.SelectNodes("//*[@data-gap='true']")
        $links = $unevenXml.SelectNodes("//*[@data-transition='true']")
        Assert-True ($links.Count -eq 1) "$layout connect only consecutive valid scene samples"
        $linkX1 = [double]::Parse($links[0].GetAttribute('x1'),$ci)
        $linkX2 = [double]::Parse($links[0].GetAttribute('x2'),$ci)
        Assert-True ([math]::Abs($linkX1 - $axisLeft - $plotWidth*2/20) -lt 0.01 -and [math]::Abs($linkX2 - $axisLeft - $plotWidth*3/20) -lt 0.01) "$layout link has real endpoints"
        Assert-True ($edgeBands.Count -eq 3) "$layout uneven gap count"
        Assert-TrendGap $edgeBands[0] $axisLeft $plotWidth 20 0 2 "$layout clipped start"
        Assert-TrendGap $edgeBands[1] $axisLeft $plotWidth 20 3 9 "$layout uneven single"
        Assert-TrendGap $edgeBands[2] $axisLeft $plotWidth 20 12 20 "$layout clipped end"
        Assert-True ($rootNode.SelectNodes("//*[local-name()='polyline']").Count -eq 2) 'Trend separated lines'
        Assert-True ($rootNode.InnerText.Contains('5 / 8') -and $rootNode.InnerText.Contains('180 W') -and $rootNode.InnerText.Contains('+80.0%')) 'Trend valid denominators'
        Assert-True ($rootNode.InnerText.Contains('00:02–00:03') -and $rootNode.InnerText.Contains('00:04') -and $rootNode.InnerText.Contains('共 2 点')) 'Trend times and tied peaks'
    }
    $oneTrend = Join-Path $tempRoot 'one-trend.svg'
    & $resolvedRenderer -Path $trendInput -OutputPath $oneTrend -TrendMetric 'GPU power (W)' | Out-Null
    $oneText = Get-Content -Raw -LiteralPath $oneTrend -Encoding UTF8
    Assert-True (!$oneText.Contains('场景乙') -and !$oneText.Contains('切换')) 'No inferred scene'
    $threeTrend = Join-Path $tempRoot 'three-trend.svg'
    & $resolvedRenderer -Path $trendInput -OutputPath $threeTrend -TrendMetric 'GPU power (W)' -SceneStartsSeconds '2,4' | Out-Null
    $threeText = Get-Content -Raw -LiteralPath $threeTrend -Encoding UTF8
    Assert-True ($threeText.Contains('场景丙') -and $threeText.Contains('无有效读数')) 'No fabricated mean for an empty scene'
    foreach ($badCut in '0','4,3','4,4','8','NaN','1,2,3,3.1,3.2','1,,2') {
        $badOut = Join-Path $tempRoot 'bad-trend.svg'
        $failed = $false; $LASTEXITCODE = 0
        try {
            & $resolvedRenderer -Path $trendInput -OutputPath $badOut -TrendMetric 'GPU power (W)' -SceneStartsSeconds $badCut | Out-Null
        } catch { $failed = $true }
        Assert-True (($failed -or $LASTEXITCODE -eq 2) -and !(Test-Path -LiteralPath $badOut)) "Invalid switch accepted: $badCut"
    }

    # Four tracks share one time scale but never share validity masks.
    $multiInput = Join-Path $tempRoot 'multi-gpu.csv'
    [IO.File]::WriteAllText($multiInput, @'
Date,Time,GPU Core Clock [MHz],GPU Core Voltage [V],GPU Power [W],GPU Temperature [C]
2026-11-03,12:00:00,2010,0.9,120,
2026-11-03,12:00:01,2040,0.9,130,50
2026-11-03,12:00:02,2070,0.9,,50
2026-11-03,12:00:04,2100,0.9,,50
2026-11-03,12:00:06,2115,0.9,150,50
2026-11-03,12:00:08,2100,0.9,150,50
2026-11-03,12:00:10,2115,0.9,120,
'@, $utf8)
    $multiHash = (Get-FileHash -LiteralPath $multiInput -Algorithm SHA256).Hash
    foreach ($layout in 'Desktop','Mobile') {
        $multiOut = Join-Path $tempRoot "multi-$layout.svg"
        & $resolvedRenderer -Path $multiInput -OutputPath $multiOut -GpuMultiTrack -TrendLayout $layout -SceneStartsSeconds '4' -Title '<GPU & test>' | Out-Null
        [xml]$multiXml = Get-Content -Raw -LiteralPath $multiOut -Encoding UTF8
        $root = $multiXml.DocumentElement
        Assert-True ($root.GetAttribute('data-source-sha256') -ieq $multiHash) 'GPU tracks source hash'
        Assert-True ($root.SelectSingleNode("*[local-name()='title']").InnerText -eq '<GPU & test>') 'GPU tracks title'
        $groups = $root.SelectNodes("//*[@data-track]")
        Assert-True ($groups.Count -eq 4) 'GPU track count'
        $leftPx = if ($layout -eq 'Mobile') { 56 } else { 302 }
        $plotPx = if ($layout -eq 'Mobile') { 314 } else { 914 }
        $ci = [Globalization.CultureInfo]::InvariantCulture
        foreach ($g in $groups) {
            $idx = [array]::IndexOf([string[]]@('Clock','Voltage','Power','Temperature'),$g.GetAttribute('data-track'))
            Assert-True ($idx -ge 0) 'GPU track key'
            $guides = $g.SelectNodes("*[@data-peak-guide]")
            $cuts = $g.SelectNodes("*[@data-switch]")
            Assert-True ($guides.Count -eq 1 -and $cuts.Count -eq 1) 'GPU track guides'
            $peakPx = [double]::Parse($guides[0].GetAttribute('x1'),$ci)
            $cutPx = [double]::Parse($cuts[0].GetAttribute('x1'),$ci)
            Assert-True ([math]::Abs($peakPx-$leftPx-$plotPx*0.6) -lt 0.001) 'First tied peak time'
            Assert-True ([math]::Abs($cutPx-$leftPx-$plotPx*0.4) -lt 0.001) 'Switch inside power gap'
            $expected = @('7','7','5','5')[$idx]
            Assert-True ($g.GetAttribute('data-samples') -eq $expected) 'GPU track validity mask'
            $gaps = $g.SelectNodes("*[@data-gap]")
            Assert-True ($gaps.Count -eq @(0,0,1,2)[$idx]) 'GPU track gap count'
            if ($idx -eq 2) {
                Assert-TrendGap $gaps[0] $leftPx $plotPx 10 1 6 'Power'
                Assert-True ($g.SelectNodes("*[local-name()='polyline']").Count -eq 2) 'No power bridge'
                Assert-True ($g.SelectNodes("*[@data-mark='peak']").Count -eq 1) 'Power peak on gap boundary'
            } elseif ($idx -eq 3) {
                Assert-TrendGap $gaps[0] $leftPx $plotPx 10 0 1 'Temperature start'
                Assert-TrendGap $gaps[1] $leftPx $plotPx 10 8 10 'Temperature end'
            } else {
                $continuous = $g.SelectSingleNode("*[local-name()='polyline']")
                Assert-True ($continuous.GetAttribute('points').Split(' ').Count -eq 7) 'Valid track continuous across switch'
            }
        }
        Assert-True ($root.SelectNodes("//*[@data-mark='peak']").Count -eq 1) 'No secondary peak dots'
        Assert-True ($root.InnerText.Contains('00:02–00:04') -and $root.InnerText.Contains('并列峰值 2')) 'Missing times and peak ties'
    }
    $mergedOut = Join-Path $tempRoot 'multi-merged.svg'
    & $resolvedRenderer -Path $multiInput -OutputPath $mergedOut -GpuMultiTrack -SceneStartsSeconds '6' -PeakTrack Clock | Out-Null
    [xml]$mergedXml = Get-Content -Raw -LiteralPath $mergedOut -Encoding UTF8
    Assert-True ($mergedXml.SelectNodes("//*[@data-peak-guide]").Count -eq 0 -and $mergedXml.SelectNodes("//*[@data-switch]").Count -eq 4) 'Same-time guides merged'
    Assert-True ($mergedXml.SelectNodes("//*[@data-track='Clock']/*[@data-mark='peak']").Count -eq 1) 'Clock focus'
    $plainOut = Join-Path $tempRoot 'multi-plain.svg'
    & $resolvedRenderer -Path $multiInput -OutputPath $plainOut -GpuMultiTrack -PeakTrack None | Out-Null
    [xml]$plainXml = Get-Content -Raw -LiteralPath $plainOut -Encoding UTF8
    Assert-True ($plainXml.SelectNodes("//*[@data-peak-guide or @data-switch or @data-mark='peak']").Count -eq 0) 'No inferred scene or peak'
    foreach ($opts in @(
        @{ PeakTrack='Power' },
        @{ GpuMultiTrack=$true; TrendMetric='GPU power (W)' },
        @{ GpuMultiTrack=$true; MaxSeries=4 },
        @{ GpuMultiTrack=$true; ClockVoltageTimeline=$true },
        @{ GpuMultiTrack=$true; SceneStartsSeconds='4,4' },
        @{ GpuMultiTrack=$true; SceneStartsSeconds='2.1,3.0' },
        @{ GpuMultiTrack=$true; InputFormat='ChartData' }
    )) {
        $badOut = Join-Path $tempRoot 'bad-multi.svg'
        $failed = $false; $LASTEXITCODE = 0
        try { & $resolvedRenderer -Path $multiInput -OutputPath $badOut @opts | Out-Null } catch { $failed = $true }
        Assert-True (($failed -or $LASTEXITCODE -eq 2) -and !(Test-Path -LiteralPath $badOut)) 'GPU tracks invalid selector or scene'
    }
    $missingOut = Join-Path $tempRoot 'missing-track.svg'
    $failed = $false; $LASTEXITCODE = 0
    try { & $resolvedRenderer -Path $trendInput -OutputPath $missingOut -GpuMultiTrack | Out-Null } catch { $failed = $true }
    Assert-True (($failed -or $LASTEXITCODE -eq 2) -and !(Test-Path -LiteralPath $missingOut)) 'Missing GPU tracks must fail closed'

    # More switches than the old palette, including singleton and null-only scenes.
    $manyInput = Join-Path $tempRoot 'many-tracks.csv'
    $manyRows = @('Date,Time,GPU Core Clock [MHz],GPU Core Voltage [V],GPU Power [W],GPU Temperature [C]')
    for ($q=0; $q -le 120; $q++) {
        $sec = ([datetime]'2026-11-03T12:00:00').AddSeconds($q).ToString('HH:mm:ss',[cultureinfo]::InvariantCulture)
        $watts = if ($q -eq 6) { '' } elseif ($q -eq 83) { '377' } else { '200' }
        $manyRows += "2026-11-03,$sec,2200,0.93,$watts,60"
    }
    [IO.File]::WriteAllLines($manyInput,[string[]]$manyRows,$utf8)
    foreach ($layout in 'Desktop','Mobile') {
        foreach ($mode in 'one','gpu') {
            $selector = if ($mode -eq 'one') { @{TrendMetric='GPU power (W)'} } else { @{GpuMultiTrack=$true} }
            foreach ($list in @('1,2,3,4,5,6,7,83',((1..120) -join ','))) {
                $cutList = $list.Split(',')
                $n = $cutList.Count + 1
                $out = Join-Path $tempRoot "many-$layout-$mode-$n.svg"
                & $resolvedRenderer -Path $manyInput -OutputPath $out -TrendLayout $layout -SceneStartsSeconds $list @selector | Out-Null
                [xml]$manyXml = Get-Content -LiteralPath $out -Raw -Encoding UTF8
                $bands = $manyXml.SelectNodes("//*[@data-scene]")
                Assert-True ($bands.Count -eq $n) 'Lost scene in compact mode'
                $rowSum = 0
                for ($q=0; $q -lt $bands.Count; $q++) {
                    $begin = if ($q) { $cutList[$q-1] } else { '0' }
                    $finish = if ($q -lt $cutList.Count) { $cutList[$q] } else { '120' }
                    $node = $bands[$q]
                    Assert-True ($node.GetAttribute('data-start') -eq $begin -and $node.GetAttribute('data-end') -eq $finish -and [int]$node.GetAttribute('data-scene') -eq ($q+1)) 'Incorrect scene identity or boundary'
                    $rowSum += [int]$node.GetAttribute('data-rows')
                }
                Assert-True ($rowSum -eq 121 -and $bands[0].GetAttribute('fill') -eq $bands[4].GetAttribute('fill')) 'Scene coverage or palette cycle'
                if ($mode -eq 'one') {
                    Assert-True ($bands[6].GetAttribute('data-valid') -eq '0' -and $bands[6].GetAttribute('data-mean') -eq '') 'Fabricated mean for null-only scene'
                } else {
                    Assert-True ($manyXml.SelectNodes("//*[@data-peak-guide]").Count -eq 0 -and $manyXml.SelectNodes("//*[@data-mark='peak']").Count -eq 1) 'Dense peak and switch must coincide'
                    Assert-True ($manyXml.SelectNodes("//*[@data-gap]").Count -eq 1) 'Unexpected gap propagation'
                }
            }
        }
    }

    # Inspect the child process streams, without PowerShell formatting the native error.
    $engine = (Get-Process -Id $PID).Path
    . (Join-Path $PSScriptRoot '..\scripts\pcwb-process-lifecycle.ps1')
    $privateInput = Join-Path $tempRoot 'privacy-sentinel-input.csv'
    $privateOutput = Join-Path $tempRoot 'privacy-sentinel-output.svg'
    [IO.File]::WriteAllText($privateInput,'only-a-header',$utf8)
    foreach ($case in 'existing','missing','short','order','layout','metrics','invalid-json') {
        $src = $multiInput
        $extraArgs = @('-GpuMultiTrack','-HideFileName')
        switch ($case) {
            'existing' { [IO.File]::WriteAllText($privateOutput,'KEEP',$utf8) }
            'missing' { $src = Join-Path $tempRoot 'privacy-sentinel-missing.csv' }
            'short' { $src = $privateInput }
            'order' { $extraArgs += @('-SceneStartsSeconds','6,3') }
            'layout' { $extraArgs += @('-TrendLayout','privacy-sentinel-invalid') }
            'metrics' { $src = $trendInput }
            'invalid-json' { $src = $privateInput; $extraArgs = @('-InputFormat','ChartData') }
        }
        $managed = Invoke-PcwbManagedProcess -FilePath $engine -Arguments (@('-NoProfile','-NonInteractive','-File',$resolvedRenderer,'-Path',$src,'-OutputPath',$privateOutput) + $extraArgs) -TimeoutMilliseconds 30000 -CleanupTimeoutMilliseconds 8000
        Assert-True ($managed.CleanupStatus -ne 'failed' -and !$managed.TimedOut) "Chart rejection lifecycle $case"
        $err = [string]$managed.Stderr
        $std = [string]$managed.Stdout
        Assert-True ($managed.ExitCode -eq 2 -and $err.Trim().Length -gt 0 -and $std.Trim().Length -eq 0) "Chart rejection protocol $case"
        Assert-True ($err -notmatch 'privacy-sentinel|pcwb-chart-|[A-Za-z]:[\\/]|\.ps1|\.csv|\.svg|\\\\' -and !$err.Contains($tempRoot)) "Chart rejection exposed path $case"
        if ($case -eq 'existing') {
            Assert-True ([IO.File]::ReadAllText($privateOutput) -eq 'KEEP' -and $err.Contains('already exists')) 'Existing output changed'
            [IO.File]::Delete($privateOutput)
        } else {
            Assert-True (!(Test-Path -LiteralPath $privateOutput)) "Unexpected rejected output $case"
        }
    }

    $ganttPlanPath = Join-Path $tempRoot "gantt-plan.json"
    @{
        title = "GPU stability validation"
        timeUnit = "min"
        tasks = @(
            @{
                label = "Known-good baseline"
                start = 0
                duration = 20
                track = "Baseline"
                status = "planned"
            },
            @{
                label = "Candidate +50 MHz"
                start = 20
                duration = 30
                track = "Candidate"
                status = "active"
                note = "Fixed workload"
            },
            @{
                label = "Reboot and soak"
                start = 50
                duration = 120
                track = "Validation"
                status = "planned"
            }
        )
    } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $ganttPlanPath -Encoding UTF8
    $ganttSvgPath = Join-Path $tempRoot "gantt.svg"
    $renderedGanttPath = (& $resolvedGanttRenderer -InputPath $ganttPlanPath -OutputPath $ganttSvgPath | Select-Object -Last 1)
    $ganttSvg = Get-Content -Raw -LiteralPath $ganttSvgPath -Encoding UTF8
    Assert-True ($renderedGanttPath -eq $ganttSvgPath) "Gantt renderer did not report the created SVG path."
    Assert-True ($ganttSvg.StartsWith('<?xml version="1.0" encoding="UTF-8"?>')) "Gantt SVG XML declaration is missing."
    Assert-True ($ganttSvg.Contains("<svg ")) "Gantt SVG root element is missing."
    Assert-True ($ganttSvg.Contains("Known-good baseline")) "Gantt baseline task is missing."
    Assert-True ($ganttSvg.Contains("Candidate +50 MHz")) "Gantt candidate task is missing."
    Assert-True ($ganttSvg.Contains("Planning view")) "Gantt planning label is missing."
    Assert-True ($ganttSvg.Contains("not a hardware measurement")) "Gantt evidence boundary is missing."
    Assert-True ($ganttSvg.Contains("Durations remain assumptions")) "Gantt execution limitation is missing."
    Assert-True (-not ($ganttSvg -match "NaN|Infinity")) "Gantt SVG contains a non-finite value."

    $plannedTaskMarkup = @(
        $ganttSvg -split "`r?`n" |
            Where-Object { $_ -match '<g><title>.*state: planned' } |
            Select-Object -First 1
    )
    Assert-True ($plannedTaskMarkup.Count -eq 1) "Planned task accessibility status is missing."
    Assert-True ($plannedTaskMarkup[0] -match 'fill="#64717d"') "Planned task lost its default color."
    Assert-True (-not ($plannedTaskMarkup[0] -match 'fill="#4f6f96"')) "Planned task incorrectly uses the done color."

    $statusVariants = @(
        @{ Name = "done"; Input = "done"; Expected = "done"; Color = "#4f6f96" },
        @{ Name = "pass"; Input = "pass"; Expected = "pass"; Color = "#3f7b58" },
        @{ Name = "complete"; Input = "complete"; Expected = "done"; Color = "#4f6f96" },
        @{ Name = "completed"; Input = "completed"; Expected = "done"; Color = "#4f6f96" },
        @{ Name = "finished"; Input = "finished"; Expected = "done"; Color = "#4f6f96" },
        @{ Name = "uppercase-done"; Input = "DONE"; Expected = "done"; Color = "#4f6f96" }
    )
    $statusHashes = @{}
    foreach ($variant in $statusVariants) {
        $statusPlanPath = Join-Path $tempRoot ("status-{0}.json" -f $variant.Name)
        $statusSvgPath = Join-Path $tempRoot ("status-{0}.svg" -f $variant.Name)
        @{
            title = "Status fixture"
            timeUnit = "min"
            tasks = @(
                @{
                    label = "Run"
                    start = 0
                    duration = 10
                    status = $variant.Input
                }
            )
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $statusPlanPath -Encoding UTF8
        & $resolvedGanttRenderer -InputPath $statusPlanPath -OutputPath $statusSvgPath | Out-Null
        $statusSvg = Get-Content -Raw -LiteralPath $statusSvgPath -Encoding UTF8
        $statusHashes[$variant.Name] = (Get-FileHash -LiteralPath $statusSvgPath -Algorithm SHA256).Hash
        Assert-True (
            $statusSvg -match (
                '<g><title>[^<]*state: {0}[^<]*</title><rect [^>]*fill="{1}"' -f
                [regex]::Escape($variant.Expected),
                [regex]::Escape($variant.Color)
            )
        ) "Gantt status '$($variant.Input)' did not render with canonical state '$($variant.Expected)' and color '$($variant.Color)'."
    }
    Assert-True ($statusHashes["done"] -ne $statusHashes["pass"]) "Gantt done and pass output are identical."
    foreach ($aliasName in @("complete", "completed", "finished", "uppercase-done")) {
        Assert-True (
            $statusHashes[$aliasName] -eq $statusHashes["done"]
        ) "Gantt alias '$aliasName' did not normalize to done."
    }

    $invalidStatusPlanPath = Join-Path $tempRoot "invalid-status.json"
    @{
        title = "Invalid status"
        tasks = @(@{
            label = "Invalid"
            start = 0
            duration = 10
            status = "unknown-state"
        })
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $invalidStatusPlanPath -Encoding UTF8
    try {
        $ErrorActionPreference = "Continue"
        $invalidStatusMessage = (
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedGanttRenderer `
                -InputPath $invalidStatusPlanPath `
                -OutputPath (Join-Path $tempRoot "invalid-status.svg") 2>&1 | Out-String
        )
    }
    finally {
        $ErrorActionPreference = $previousErrorPreference
    }
    $invalidStatusExitCode = $LASTEXITCODE
    Assert-True ($invalidStatusExitCode -eq 2) "Gantt renderer accepted an unsupported status."

    $ganttHash = (Get-FileHash -LiteralPath $ganttSvgPath -Algorithm SHA256).Hash
    try {
        $ErrorActionPreference = "Continue"
        $ganttExistingMessage = (
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedGanttRenderer `
                -InputPath $ganttPlanPath -OutputPath $ganttSvgPath 2>&1 | Out-String
        )
    }
    finally {
        $ErrorActionPreference = $previousErrorPreference
    }
    $ganttExistingExitCode = $LASTEXITCODE
    Assert-True (
        $ganttExistingExitCode -eq 2 -and
        $ganttExistingMessage -match "already exists" -and
        (Get-FileHash -LiteralPath $ganttSvgPath -Algorithm SHA256).Hash -eq $ganttHash
    ) "Gantt renderer overwrote or did not reject an existing output file."

    $invalidGanttPath = Join-Path $tempRoot "invalid-gantt.json"
    @{ title = "Invalid plan"; tasks = @() } |
        ConvertTo-Json -Depth 4 |
        Set-Content -LiteralPath $invalidGanttPath -Encoding UTF8
    try {
        $ErrorActionPreference = "Continue"
        & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedGanttRenderer `
            -InputPath $invalidGanttPath `
            -OutputPath (Join-Path $tempRoot "invalid-gantt.svg") *> $null
        $invalidGanttExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorPreference
    }
    Assert-True ($invalidGanttExitCode -eq 2) "Gantt renderer accepted a plan with no tasks."

    $missingStartPath = Join-Path $tempRoot "missing-gantt-start.json"
    @{
        title = "Invalid plan"
        tasks = @(@{
            label = "Missing start"
            duration = 10
        })
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $missingStartPath -Encoding UTF8
    try {
        $ErrorActionPreference = "Continue"
        & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedGanttRenderer `
            -InputPath $missingStartPath `
            -OutputPath (Join-Path $tempRoot "missing-gantt-start.svg") *> $null
        $missingStartExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorPreference
    }
    Assert-True ($missingStartExitCode -eq 2) "Gantt renderer accepted a task without a start value."

    $maliciousGanttPath = Join-Path $tempRoot "malicious-gantt.json"
    @{
        title = "Plan <script>alert(1)</script>"
        tasks = @(@{
            label = "Baseline <script>alert(2)</script>"
            start = 0
            duration = 20
        })
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $maliciousGanttPath -Encoding UTF8
    $maliciousGanttSvgPath = Join-Path $tempRoot "malicious-gantt.svg"
    & $resolvedGanttRenderer -InputPath $maliciousGanttPath -OutputPath $maliciousGanttSvgPath | Out-Null
    $maliciousGanttSvg = Get-Content -Raw -LiteralPath $maliciousGanttSvgPath -Encoding UTF8
    Assert-True (-not ($maliciousGanttSvg -match "<script>alert\(")) "Gantt task text was not escaped in SVG output."
    Assert-True ($maliciousGanttSvg.Contains("&lt;script&gt;alert(1)&lt;/script&gt;")) "Escaped Gantt title is missing from SVG output."
    Assert-True ($maliciousGanttSvg.Contains("&lt;script&gt;alert(2)&lt;/script&gt;")) "Escaped Gantt task label is missing from SVG output."

    if ($failures.Count -gt 0) {
        Write-Host "Telemetry chart regression: FAIL" -ForegroundColor Red
        foreach ($failure in $failures) {
            Write-Host "- $failure" -ForegroundColor Red
        }
        exit 1
    }

    Write-Host "Telemetry chart regression: PASS" -ForegroundColor Green
}
finally {
    $resolvedTemp = [IO.Path]::GetFullPath($tempRoot)
    $tempBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if (
        (Test-Path -LiteralPath $resolvedTemp) -and
        $resolvedTemp.StartsWith($tempBase, [StringComparison]::OrdinalIgnoreCase)
    ) {
        Remove-Item -LiteralPath $resolvedTemp -Recurse -Force
    }
}
