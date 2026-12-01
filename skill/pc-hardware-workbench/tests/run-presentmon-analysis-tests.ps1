[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$AnalyzerPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$failures = New-Object System.Collections.Generic.List[string]

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        $failures.Add($Message) | Out-Null
    }
}

$analyzer = (Resolve-Path -LiteralPath $AnalyzerPath).Path
$testRoot = Join-Path ([IO.Path]::GetTempPath()) "pcwb-presentmon-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
try {
    $csvPath = Join-Path $testRoot "capture.csv"
    @(
        "Application,ProcessID,PresentMode,SyncInterval,TimeInSeconds,msBetweenPresents,msUntilDisplayed,Dropped",
        "game.exe,1234,Hardware: Independent Flip,1,0.000,10.0,15.0,false",
        "game.exe,1234,Hardware: Independent Flip,1,0.010,10.0,15.0,false",
        "game.exe,1234,Hardware: Independent Flip,1,0.020,10.0,15.0,false",
        "game.exe,1234,Hardware: Independent Flip,1,0.030,10.0,15.0,false",
        "game.exe,1234,Hardware: Independent Flip,1,0.040,10.0,15.0,false",
        "game.exe,1234,Hardware: Independent Flip,1,0.050,100.0,15.0,false",
        "game.exe,1234,Hardware: Independent Flip,1,0.150,10.0,15.0,false",
        "game.exe,1234,Hardware: Independent Flip,1,0.160,10.0,15.0,false",
        "game.exe,1234,Hardware: Independent Flip,1,0.170,10.0,15.0,false",
        "game.exe,1234,Hardware: Independent Flip,1,0.180,10.0,15.0,false"
    ) | Set-Content -LiteralPath $csvPath -Encoding UTF8

    $jsonPath = Join-Path $testRoot "report.json"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $analyzer `
        -InputPath $csvPath `
        -ProcessName "game.exe" `
        -Format Json `
        -OutputPath $jsonPath
    Assert-True ($LASTEXITCODE -eq 0) "PresentMon JSON analysis failed."
    $report = Get-Content -Raw -LiteralPath $jsonPath -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($report.source.validFrameCount -eq 10) "Wrong valid frame count."
    Assert-True ($report.analysis.averageFrameTimeMs -eq 19) "Wrong average frame time."
    Assert-True ($report.analysis.medianFrameTimeMs -eq 10) "Wrong median frame time."
    Assert-True ([math]::Abs($report.analysis.onePercentLowFps - 10) -lt 0.001) "Wrong 1% low FPS."
    Assert-True ($report.analysis.spikeFrameCount -eq 1) "Wrong spike frame count."
    Assert-True ($report.analysis.spikeClusterCount -eq 1) "Wrong spike cluster count."
    Assert-True ($report.analysis.frameTimeBasis -eq "present") "Presented frame time was labeled with the wrong basis."
    Assert-True ($report.analysis.displayLatencySampleCount -eq 10) "Display-latency sample count is wrong."
    Assert-True ($report.analysis.averageDisplayLatencyMs -eq 15) "Average display latency is wrong."
    Assert-True ($report.analysis.p95DisplayLatencyMs -eq 15) "P95 display latency is wrong."
    Assert-True (
        @($report.analysis.presentModes) -contains "Hardware: Independent Flip"
    ) "PresentMode was not preserved in the JSON analysis."
    Assert-True (@($report.analysis.syncIntervals) -contains 1) "SyncInterval was not preserved in the JSON analysis."
    Assert-True ($report.scope.applications[0] -eq "game.exe") "Process filter lost the application."
    Assert-True ($report.source.sha256.Length -eq 64) "Source hash is missing."

    $markdownPath = Join-Path $testRoot "report.md"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $analyzer `
        -InputPath $csvPath `
        -Format Markdown `
        -OutputPath $markdownPath
    Assert-True ($LASTEXITCODE -eq 0) "PresentMon Markdown analysis failed."
    $markdown = Get-Content -Raw -LiteralPath $markdownPath -Encoding UTF8
    Assert-True ($markdown -match "PresentMon frame-time report") "Markdown report heading is missing."
    Assert-True ($markdown -match "1% low") "Markdown report has no 1% low."
    Assert-True ($markdown -match "Average display latency") "Markdown report has no display-latency summary."
    Assert-True ($markdown -match "not a stability claim") "Markdown report overstates stability."

    $displayChangeCsvPath = Join-Path $testRoot "display-change.csv"
    @(
        "Application,ProcessID,TimeInSeconds,msBetweenDisplayChange,msUntilDisplayed",
        "game.exe,1234,0.000,16.7,22.0",
        "game.exe,1234,0.017,16.7,24.0",
        "game.exe,1234,0.034,16.7,26.0",
        "game.exe,1234,0.050,16.7,28.0"
    ) | Set-Content -LiteralPath $displayChangeCsvPath -Encoding UTF8
    $displayChangeJsonPath = Join-Path $testRoot "display-change.json"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $analyzer `
        -InputPath $displayChangeCsvPath `
        -Format Json `
        -OutputPath $displayChangeJsonPath
    Assert-True ($LASTEXITCODE -eq 0) "Display-change PresentMon analysis failed."
    $displayChangeReport = Get-Content -Raw -LiteralPath $displayChangeJsonPath -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($displayChangeReport.analysis.frameTimeBasis -eq "display-change") "Display-change frame time was not identified."
    Assert-True ($displayChangeReport.analysis.averageDisplayLatencyMs -eq 25) "Display-change latency average is wrong."
    Assert-True (@($displayChangeReport.analysis.presentModes).Count -eq 0) "Missing PresentMode was reported as available."
    Assert-True (@($displayChangeReport.analysis.syncIntervals).Count -eq 0) "Missing SyncInterval was reported as available."
    Assert-True (
        @($displayChangeReport.warnings | Where-Object { $_ -match "display-change cadence" }).Count -gt 0
    ) "Display-change cadence warning is missing."

    $dualCsvPath = Join-Path $testRoot "dual-basis.csv"
    @(
        "Application,ProcessID,SwapChainAddress,TimeInSeconds,msBetweenPresents,msBetweenDisplayChange,msUntilDisplayed,Dropped",
        "game.exe,1234,0xA,0.000,10.0,16.0,20.0,false",
        "game.exe,1234,0xA,0.010,10.0,16.0,20.0,false",
        "game.exe,1234,0xA,0.020,10.0,16.0,20.0,false",
        "game.exe,1234,0xB,0.030,30.0,48.0,20.0,false",
        "game.exe,1234,0xB,0.040,,16.0,20.0,true"
    ) | Set-Content -LiteralPath $dualCsvPath -Encoding UTF8
    $dualJsonPath = Join-Path $testRoot "dual-basis.json"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $analyzer `
        -InputPath $dualCsvPath `
        -Format Json `
        -OutputPath $dualJsonPath
    Assert-True ($LASTEXITCODE -eq 0) "Dual-basis PresentMon analysis failed."
    $dualReport = Get-Content -Raw -LiteralPath $dualJsonPath -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($dualReport.analysis.frameTimeBasis -eq "present") "Dual-basis analysis changed the primary frame-time basis."
    Assert-True ($dualReport.source.validFrameCount -eq 4) "Dual-basis primary frame count is wrong."
    Assert-True ($dualReport.source.validFrameCountsByBasis.present -eq 4) "Present-basis sample count is wrong."
    Assert-True ($dualReport.source.validFrameCountsByBasis.displayChange -eq 5) "Display-change sample count is wrong."
    Assert-True ($dualReport.source.invalidRowsByBasis.present -eq 1) "Present-basis invalid row count is wrong."
    Assert-True ($dualReport.source.invalidRowsByBasis.displayChange -eq 0) "Display-change-basis invalid row count is wrong."
    Assert-True ($dualReport.analysis.droppedFrameCount -eq 0) "Alternate-basis-only dropped row leaked into the selected-basis dropped count."
    Assert-True ($dualReport.analysis.frameTimeBases.present.averageFrameTimeMs -eq 15) "Present-basis average frame time is wrong."
    Assert-True ($dualReport.analysis.frameTimeBases.displayChange.averageFrameTimeMs -eq 22.4) "Display-change average frame time is wrong."
    Assert-True ([math]::Abs($dualReport.analysis.frameTimeBases.present.averageFps - 66.6666667) -lt 0.001) "Present-basis average FPS is wrong."
    Assert-True ([math]::Abs($dualReport.analysis.frameTimeBases.displayChange.averageFps - 44.6428571) -lt 0.001) "Display-change average FPS is wrong."
    Assert-True ($dualReport.scope.swapChainAddressAvailable) "SwapChainAddress availability was not recorded."
    Assert-True ($dualReport.scope.swapChainAddressObserved) "Present SwapChainAddress values were not recorded."
    Assert-True (@($dualReport.scope.swapChainAddresses).Count -eq 2) "Distinct SwapChainAddress values are wrong."
    Assert-True (@($dualReport.scope.swapChainAmbiguities).Count -eq 1) "Multiple SwapChainAddress values for one PID were not identified."
    Assert-True (
        @($dualReport.warnings | Where-Object { $_ -match "different valid sample counts" }).Count -gt 0
    ) "Differing dual-basis sample counts were not warned."
    $dualMarkdownPath = Join-Path $testRoot "dual-basis.md"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $analyzer `
        -InputPath $dualCsvPath `
        -Format Markdown `
        -OutputPath $dualMarkdownPath
    Assert-True ($LASTEXITCODE -eq 0) "Dual-basis Markdown analysis failed."
    $dualMarkdown = Get-Content -Raw -LiteralPath $dualMarkdownPath -Encoding UTF8
    Assert-True ($dualMarkdown -match "Frame-time basis comparison") "Dual-basis Markdown comparison is missing."
    Assert-True ($dualMarkdown -match "display-change") "Dual-basis Markdown omits display-change metrics."

    $scopeCsvPath = Join-Path $testRoot "scope-ambiguity.csv"
    @(
        "Application,ProcessID,SwapChainAddress,TimeInSeconds,msBetweenPresents",
        "game.exe,1234,0xA,0.000,10.0",
        "game.exe,1234,0xA,0.010,10.0",
        "game.exe,5678,0xA,0.020,10.0",
        "game.exe,5678,0xB,0.030,10.0"
    ) | Set-Content -LiteralPath $scopeCsvPath -Encoding UTF8
    $scopeJsonPath = Join-Path $testRoot "scope-ambiguity.json"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $analyzer `
        -InputPath $scopeCsvPath `
        -ProcessName "game.exe" `
        -Format Json `
        -OutputPath $scopeJsonPath
    Assert-True ($LASTEXITCODE -eq 0) "PresentMon scope-ambiguity analysis failed."
    $scopeReport = Get-Content -Raw -LiteralPath $scopeJsonPath -Encoding UTF8 | ConvertFrom-Json
    Assert-True (@($scopeReport.scope.processIds).Count -eq 2) "Multiple process IDs were not retained in scope."
    Assert-True (@($scopeReport.scope.processIdAmbiguities).Count -eq 1) "Same-application multiple PIDs were not identified."
    Assert-True (@($scopeReport.scope.swapChainAmbiguities).Count -eq 1) "Same-PID multiple SwapChainAddress values were not identified."
    Assert-True (
        @($scopeReport.warnings | Where-Object { $_ -match "multiple process IDs" }).Count -gt 0
    ) "Multiple PID warning is missing."
    Assert-True (
        @($scopeReport.warnings | Where-Object { $_ -match "multiple SwapChainAddress" }).Count -gt 0
    ) "Multiple SwapChainAddress warning is missing."

    $latencyCsvPath = Join-Path $testRoot "latency-filter.csv"
    @(
        "Application,ProcessID,TimeInSeconds,msBetweenPresents,msUntilDisplayed,Dropped",
        "game.exe,1234,0.000,10.0,,false",
        "game.exe,1234,0.010,10.0,-1,false",
        "game.exe,1234,0.020,10.0,20.0,true",
        "game.exe,1234,0.030,10.0,30.0,false",
        "game.exe,1234,0.040,0,40.0,false"
    ) | Set-Content -LiteralPath $latencyCsvPath -Encoding UTF8
    $latencyJsonPath = Join-Path $testRoot "latency-filter.json"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $analyzer `
        -InputPath $latencyCsvPath `
        -Format Json `
        -OutputPath $latencyJsonPath
    Assert-True ($LASTEXITCODE -eq 0) "PresentMon latency-filter analysis failed."
    $latencyReport = Get-Content -Raw -LiteralPath $latencyJsonPath -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($latencyReport.analysis.displayLatencySampleCount -eq 2) "Display-latency valid sample count is wrong."
    Assert-True ($latencyReport.analysis.displayLatencyMissingCount -eq 1) "Missing display-latency sample count is wrong."
    Assert-True ($latencyReport.analysis.displayLatencyInvalidCount -eq 1) "Invalid display-latency sample count is wrong."
    Assert-True ($latencyReport.analysis.displayLatencyDroppedSampleCount -eq 1) "Dropped display-latency sample count is wrong."
    Assert-True ($latencyReport.analysis.averageDisplayLatencyMs -eq 25) "Filtered average display latency is wrong."
    Assert-True ($latencyReport.analysis.p95DisplayLatencyMs -eq 30) "Filtered P95 display latency is wrong."
    Assert-True ($latencyReport.analysis.droppedFrameCount -eq 1) "Dropped frame count changed."
    Assert-True ($latencyReport.source.invalidRowCount -eq 1) "Invalid primary frame-time row count is wrong."

    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        & powershell -NoProfile -ExecutionPolicy Bypass -File $analyzer `
            -InputPath $csvPath `
            -Format Json `
            -OutputPath $jsonPath *> $null
        $overwriteExit = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorAction
    }
    Assert-True ($overwriteExit -eq 2) "PresentMon analyzer should refuse to overwrite output."

    $badCsvPath = Join-Path $testRoot "bad.csv"
    @("Application,ProcessID,TimeInSeconds", "game.exe,1234,0.0") |
        Set-Content -LiteralPath $badCsvPath -Encoding UTF8
    try {
        $ErrorActionPreference = "Continue"
        & powershell -NoProfile -ExecutionPolicy Bypass -File $analyzer `
            -InputPath $badCsvPath `
            -Format Json *> $null
        $badExit = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorAction
    }
    Assert-True ($badExit -eq 2) "PresentMon analyzer should reject a missing frame-time column."
}
finally {
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}

if ($failures.Count -gt 0) {
    Write-Host "PresentMon analysis tests: FAIL" -ForegroundColor Red
    foreach ($failure in $failures) {
        Write-Host "- $failure" -ForegroundColor Red
    }
    exit 1
}
Write-Host "PresentMon analysis tests: PASS"
