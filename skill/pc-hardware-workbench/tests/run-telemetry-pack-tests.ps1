[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$PackRendererPath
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

$resolvedPackRenderer = (Resolve-Path -LiteralPath $PackRendererPath).Path
$resolvedAnalyzer = Join-Path (Split-Path -Parent $resolvedPackRenderer) "analyze-telemetry.ps1"
$powershell = (Get-Command powershell.exe -ErrorAction Stop).Source
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) "pcwb-pack-$([guid]::NewGuid().ToString('N'))"

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding($false)

    $csvPath = Join-Path $tempRoot "full.csv"
    [IO.File]::WriteAllText($csvPath, @'
"Date","Time","FPS","Frame Time Presented (avg) [ms]","GPU Effective Clock [MHz]","GPU Core Voltage [V]","GPU Memory Clock [MHz]","GPU Power [W]","GPU Temperature [C]","GPU Hot Spot [C]","GPU Memory Junction [C]","CPU Package [C]","CPU Package Power [W]"
"2026-11-03","12:00:00","60","16.7","2200","0.780","1750","110","55","63","58","58","35"
"2026-11-03","12:00:01","72","13.9","2450","0.835","1750","145","61","69","65","65","48"
"2026-11-03","12:00:02","75","13.3","2510","0.845","1750","152","64","72","68","67","52"
"2026-11-03","12:00:03","73","13.7","2490","0.840","1750","148","63","71","67","66","50"
'@, $utf8)

    $outputRoot = Join-Path $tempRoot "first-pass"
    $manifestPath = & $resolvedPackRenderer `
        -Path $csvPath `
        -OutputDirectory $outputRoot `
        -Preset FirstPass
    Assert-True (
        -not [string]::IsNullOrWhiteSpace([string]$manifestPath) -and
        (Test-Path -LiteralPath $manifestPath -PathType Leaf)
    ) "FirstPass did not create a manifest."
    $manifest = Get-Content -Raw -LiteralPath $manifestPath -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($manifest.SchemaVersion -eq "1.0") "Pack manifest schema version is missing."
    Assert-True ($manifest.Preset -eq "FirstPass") "Pack preset is wrong."
    Assert-True ($manifest.Status -eq "complete") "Complete fixture produced a partial pack."
    Assert-True (
        [string]$manifest.SourceSha256 -ieq
        (Get-FileHash -LiteralPath $csvPath -Algorithm SHA256).Hash
    ) "Pack manifest source hash is wrong."
    Assert-True (@($manifest.Charts).Count -eq 4) "FirstPass should produce four charts."
    $chartIds = @($manifest.Charts | ForEach-Object Id)
    foreach ($requiredId in @(
        "telemetry-overview",
        "gpu-vf-timeline",
        "gpu-power-thermal",
        "laptop-shared-budget"
    )) {
        Assert-True ($chartIds -contains $requiredId) "FirstPass omitted chart '$requiredId'."
    }
    foreach ($chart in @($manifest.Charts)) {
        $chartPath = Join-Path $outputRoot $chart.RelativePath
        Assert-True (Test-Path -LiteralPath $chartPath -PathType Leaf) "Pack chart is missing: $($chart.RelativePath)"
        if (Test-Path -LiteralPath $chartPath -PathType Leaf) {
            $svg = Get-Content -Raw -LiteralPath $chartPath -Encoding UTF8
            Assert-True ($svg.Contains("<svg ")) "Pack chart is not SVG: $($chart.RelativePath)"
            Assert-True (-not ($svg -match "NaN|Infinity")) "Pack chart contains a non-finite value: $($chart.RelativePath)"
        }
    }
    $overviewSvg = Get-Content -Raw -LiteralPath (
        Join-Path $outputRoot "01-telemetry-overview.svg"
    ) -Encoding UTF8
    $coreClockIndex = $overviewSvg.IndexOf("GPU effective clock (MHz)")
    $memoryClockIndex = $overviewSvg.IndexOf("GPU memory clock (MHz)")
    Assert-True (
        $coreClockIndex -ge 0 -and
        $memoryClockIndex -gt $coreClockIndex
    ) "Memory clock does not follow the GPU core clock in the overview."
    Assert-True (
        $overviewSvg.Contains('data-series-kind="memory-clock"')
    ) "Memory clock series is not highlighted distinctly."
    Assert-True (
        $overviewSvg.Contains('data-series-halo="memory-clock"')
    ) "Memory clock series lacks a visible emphasis halo."
    Assert-True (
        $overviewSvg.Contains('filterUnits="userSpaceOnUse"')
    ) "Flat series can be clipped by a zero-height object-bounding filter region."
    Assert-True (
        ([regex]::Matches($overviewSvg, 'data-series-marker="memory-clock"')).Count -ge 5
    ) "Flat memory clock series lacks visible highlight markers."
    Assert-True (
        @(Get-ChildItem -LiteralPath $outputRoot -File -Filter '*chart-data*').Count -eq 0
    ) "Pack left a temporary ChartData file in its output directory."

    $chartDataPath = Join-Path $tempRoot "windowed-chart-data.json"
    $chartDataText = (& $resolvedAnalyzer `
        -Path $csvPath `
        -Format ChartData `
        -WarmupSeconds 1 | Out-String).Trim()
    [IO.File]::WriteAllText($chartDataPath, ($chartDataText + "`r`n"), $utf8)

    $windowedDefaultOutput = Join-Path $tempRoot "windowed-default"
    $windowedDefaultManifestPath = & $resolvedPackRenderer `
        -Path $csvPath `
        -OutputDirectory $windowedDefaultOutput `
        -Preset FirstPass `
        -WarmupSeconds 1
    $windowedDefaultManifest = Get-Content -Raw -LiteralPath $windowedDefaultManifestPath -Encoding UTF8 | ConvertFrom-Json

    $windowedChartDataOutput = Join-Path $tempRoot "windowed-chart-data"
    $windowedChartDataManifestPath = & $resolvedPackRenderer `
        -Path $csvPath `
        -OutputDirectory $windowedChartDataOutput `
        -Preset FirstPass `
        -ChartDataPath $chartDataPath
    $windowedChartDataManifest = Get-Content -Raw -LiteralPath $windowedChartDataManifestPath -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($windowedDefaultManifest.Window -eq $windowedChartDataManifest.Window) "Pack manifest window changed between CSV and ChartData input paths."
    foreach ($chart in @($windowedChartDataManifest.Charts)) {
        $defaultChartPath = Join-Path $windowedDefaultOutput $chart.RelativePath
        $chartDataChartPath = Join-Path $windowedChartDataOutput $chart.RelativePath
        Assert-True (
            (Get-FileHash -LiteralPath $defaultChartPath -Algorithm SHA256).Hash -eq
            (Get-FileHash -LiteralPath $chartDataChartPath -Algorithm SHA256).Hash
        ) "Renderer reparsed the CSV instead of using analyzer-owned ChartData: $($chart.RelativePath)"
    }

    $differentCsvPath = Join-Path $tempRoot "different.csv"
    [IO.File]::WriteAllText($differentCsvPath, @'
"Date","Time","FPS","GPU Core Voltage [V]","GPU Effective Clock [MHz]","GPU Power [W]","GPU Temperature [C]"
"2026-11-04","12:00:00","50","0.700","1800","90","50"
"2026-11-04","12:00:01","51","0.705","1810","92","51"
'@, $utf8)
    $mismatchOutput = Join-Path $tempRoot "mismatched-chart-data"
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $mismatchCapture = & $powershell `
            -NoProfile `
            -ExecutionPolicy Bypass `
            -File $resolvedPackRenderer `
            -Path $differentCsvPath `
            -OutputDirectory $mismatchOutput `
            -Preset FirstPass `
            -ChartDataPath $chartDataPath 2>&1
        $mismatchExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    Assert-True ($mismatchExitCode -ne 0) "Pack accepted ChartData generated from a different CSV."
    Assert-True ((($mismatchCapture | ForEach-Object { [string]$_ }) -join " ") -match "source|SHA-256|hash|mismatch") "Cross-file ChartData rejection is unclear."

    $windowConflictOutput = Join-Path $tempRoot "chart-data-with-window"
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $windowConflictCapture = & $powershell `
            -NoProfile `
            -ExecutionPolicy Bypass `
            -File $resolvedPackRenderer `
            -Path $csvPath `
            -OutputDirectory $windowConflictOutput `
            -Preset FirstPass `
            -ChartDataPath $chartDataPath `
            -WarmupSeconds 1 2>&1
        $windowConflictExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    Assert-True ($windowConflictExitCode -ne 0) "Pack accepted ChartDataPath together with a new analysis window."
    Assert-True ((($windowConflictCapture | ForEach-Object { [string]$_ }) -join " ") -match "window|WarmupSeconds|DurationSeconds") "ChartData/window conflict rejection is unclear."

    $gpuOutput = Join-Path $tempRoot "gpu-tuning"
    $gpuManifestPath = & $resolvedPackRenderer `
        -Path $csvPath `
        -OutputDirectory $gpuOutput `
        -Preset GpuTuning
    $gpuManifest = Get-Content -Raw -LiteralPath $gpuManifestPath -Encoding UTF8 | ConvertFrom-Json
    Assert-True (@($gpuManifest.Charts).Count -eq 5) "GpuTuning should keep memory in the overview and add frame-delivery evidence."
    Assert-True (
        @($gpuManifest.Charts | ForEach-Object Id) -contains "gpu-frame-delivery"
    ) "GpuTuning omitted frame-delivery evidence."
    Assert-True (
        @($gpuManifest.Charts | ForEach-Object Id) -notcontains "gpu-memory-timeline"
    ) "GpuTuning should not split memory into a separate default chart."

    # Compare coordinates to a complete control, independent of plot margins.
    $powerOnly = Join-Path $tempRoot "power-only.csv"
    $control = Join-Path $tempRoot "control.csv"
    $header = 'Date,Time,GPU Power [W]'
    $controlRows = @($header)
    $powerRows = @($header)
    foreach ($i in 0..6) {
        $prefix = "2026-11-03,12:00:0$i,"
        $value = 240 + $i
        $controlRows += "$prefix$value"
        if ($i -in 0,3,6) { $powerRows += $prefix }
        else { $powerRows += "$prefix$value" }
    }
    [IO.File]::WriteAllLines($control, [string[]]$controlRows, $utf8)
    [IO.File]::WriteAllLines($powerOnly, [string[]]$powerRows, $utf8)
    $singleRenderer = Join-Path (Split-Path -Parent $resolvedPackRenderer) 'render-telemetry-chart.ps1'
    $controlSvg = Join-Path $tempRoot 'control.svg'
    & $singleRenderer -Path $control -OutputPath $controlSvg -MaxSeries 1 | Out-Null
    [xml]$controlXml = Get-Content -LiteralPath $controlSvg -Raw -Encoding UTF8
    $controlLine = $controlXml.SelectSingleNode("//*[local-name()='polyline']")
    $controlPoints = $controlLine.GetAttribute('points') -split '\s+'
    Assert-True ($controlPoints.Count -eq 7) "Incomplete control timeline."
    foreach ($mode in 'FirstPass','GpuTuning') {
        $powerOut = Join-Path $tempRoot "power-$mode"
        $powerManifest = & $resolvedPackRenderer -Path $powerOnly -OutputDirectory $powerOut -Preset $mode
        $pm = Get-Content -LiteralPath $powerManifest -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-True ($pm.Status -eq 'partial' -and $pm.AnalyzedRows -eq 7) "$mode power-only window or status."
        Assert-True ($pm.SourceSha256 -ieq (Get-FileHash -LiteralPath $powerOnly -Algorithm SHA256).Hash) "$mode source hash."
        Assert-True (@($pm.Skipped | ForEach-Object Id) -contains 'gpu-vf-timeline') "$mode missing V/F skip."
        Assert-True (@($pm.Charts | ForEach-Object Id) -notcontains 'gpu-vf-timeline') "$mode invented V/F."
        $overview = @($pm.Charts | Where-Object { $_.Id -eq 'telemetry-overview' })
        Assert-True ($overview.Count -eq 1) "$mode overview missing."
        $svgFile = Join-Path $powerOut $overview[0].RelativePath
        $rawSvg = Get-Content -LiteralPath $svgFile -Raw -Encoding UTF8
        Assert-True ($rawSvg.Contains('GPU power (W)') -and $rawSvg.Contains('4 samples')) "$mode metric or valid count."
        [xml]$doc = $rawSvg
        $parts = $doc.SelectNodes("//*[local-name()='polyline']")
        Assert-True ($parts.Count -eq 2) "$mode bridged an internal gap."
        foreach ($j in 0,1) {
            $xy = $parts[$j].GetAttribute('points') -split '\s+'
            Assert-True ($xy.Count -eq 2) "$mode invented readings."
            foreach ($k in 0,1) {
                $expected = ($controlPoints[1 + 3 * $j + $k] -split ',')[0]
                Assert-True ((($xy[$k] -split ',')[0]) -eq $expected) "$mode shifted a sample across a gap."
            }
        }
    }

    $cpuOnlyPath = Join-Path $tempRoot "cpu-only.csv"
    [IO.File]::WriteAllText($cpuOnlyPath, @'
"Date","Time","CPU Package [C]","CPU Package Power [W]"
"2026-11-03","12:00:00","55","35"
"2026-11-03","12:00:01","63","48"
'@, $utf8)
    $cpuOutput = Join-Path $tempRoot "cpu-partial"
    $cpuManifestPath = & $resolvedPackRenderer `
        -Path $cpuOnlyPath `
        -OutputDirectory $cpuOutput `
        -Preset CpuTuning
    $cpuManifest = Get-Content -Raw -LiteralPath $cpuManifestPath -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($cpuManifest.Status -eq "partial") "Optional missing charts did not produce a partial pack."
    Assert-True (
        @($cpuManifest.Skipped | ForEach-Object Id) -contains "gpu-vf-timeline"
    ) "Missing V/F data was not recorded as a skip."
    Assert-True (
        @($cpuManifest.Skipped | ForEach-Object Id) -contains "laptop-shared-budget"
    ) "Missing shared-budget data was not recorded as a skip."
    Assert-True (
        @($cpuManifest.Skipped | ForEach-Object Id) -contains "cpu-gaming-latency"
    ) "Missing gaming data was not recorded as a skip."

    $existingOutput = Join-Path $tempRoot "existing"
    New-Item -ItemType Directory -Path $existingOutput -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $existingOutput "keep.txt"), "keep", $utf8)
    try {
        $ErrorActionPreference = "Continue"
        & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedPackRenderer `
            -Path $csvPath `
            -OutputDirectory $existingOutput `
            -Preset FirstPass 2>&1 | Out-Null
        $existingExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = "Stop"
    }
    Assert-True ($existingExitCode -eq 1) "Pack renderer accepted a non-empty output directory."
    Assert-True (
        (Get-Content -Raw -LiteralPath (Join-Path $existingOutput "keep.txt")) -eq "keep"
    ) "Pack renderer modified a non-empty output directory."

    if ($failures.Count -gt 0) {
        Write-Host "Telemetry pack regression: FAIL" -ForegroundColor Red
        foreach ($failure in $failures) {
            Write-Host "- $failure" -ForegroundColor Red
        }
        exit 1
    }
    Write-Host "Telemetry pack regression: PASS" -ForegroundColor Green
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
