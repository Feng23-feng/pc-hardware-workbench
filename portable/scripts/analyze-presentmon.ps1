[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$InputPath,

    [string]$ProcessName,

    [ValidateSet("Json", "Markdown")]
    [string]$Format = "Json",

    [double]$SpikeMultiplier = 2.0,

    [string]$OutputPath,

    [ValidateRange(1, 2147483647)]
    [int]$ProcessId,
    [ValidatePattern('(?i)\A0x[0-9a-f]{1,16}\z')]
    [string]$SwapChainAddress,
    [double]$CountAboveMs,
    [switch]$CompactJson,
    [switch]$SummaryOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $scriptRoot "local-path-safety.ps1")

function Stop-WithInputError {
    param([Parameter(Mandatory = $true)][string]$Message)
    [Console]::Error.WriteLine($Message)
    exit 2
}

function ConvertFrom-InvariantNumber {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) {
        return $null
    }
    $number = 0.0
    if ([double]::TryParse(
        ([string]$Value).Trim(),
        [Globalization.NumberStyles]::Float,
        [Globalization.CultureInfo]::InvariantCulture,
        [ref]$number
    )) {
        return $number
    }
    return $null
}

function Find-Column {
    param(
        [Parameter(Mandatory = $true)][string[]]$Headers,
        [Parameter(Mandatory = $true)][string[]]$Aliases
    )
    foreach ($alias in $Aliases) {
        foreach ($header in $Headers) {
            if ($header -ieq $alias) {
                return $header
            }
        }
    }
    return $null
}

function Get-RowValue {
    param(
        [Parameter(Mandatory = $true)]$Row,
        [AllowNull()][string]$Column
    )
    if ([string]::IsNullOrWhiteSpace($Column)) {
        return $null
    }
    $property = $Row.PSObject.Properties[$Column]
    if ($null -eq $property) {
        return $null
    }
    return $property.Value
}

function Get-Percentile {
    param(
        [Parameter(Mandatory = $true)][double[]]$SortedValues,
        [Parameter(Mandatory = $true)][double]$Percentile
    )
    if ($SortedValues.Count -eq 0) {
        return $null
    }
    $index = [math]::Ceiling($SortedValues.Count * $Percentile) - 1
    $index = [math]::Max(0, [math]::Min($SortedValues.Count - 1, $index))
    return $SortedValues[$index]
}

function Get-SlowPercentLowFps {
    param(
        [Parameter(Mandatory = $true)][double[]]$FrameTimes,
        [Parameter(Mandatory = $true)][double]$Fraction
    )
    if ($FrameTimes.Count -eq 0) {
        return $null
    }
    $sorted = @($FrameTimes | Sort-Object -Descending)
    $count = [math]::Max(1, [math]::Ceiling($sorted.Count * $Fraction))
    $slow = @($sorted | Select-Object -First $count)
    $mean = ($slow | Measure-Object -Average).Average
    if ($mean -le 0) {
        return $null
    }
    return 1000.0 / $mean
}

function Test-UsableFrameTimeValue {
    param([AllowNull()][object]$Value)

    return (
        $null -ne $Value -and
        [double]$Value -gt 0 -and
        [double]$Value -le 600000
    )
}

function Get-FrameTimeMetrics {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$FrameTimes,
        [Parameter(Mandatory = $true)][double]$SpikeMultiplier
    )

    $values = @(
        $FrameTimes |
            Where-Object { Test-UsableFrameTimeValue $_ } |
            ForEach-Object { [double]$_ }
    )
    if ($values.Count -eq 0) {
        return [pscustomobject][ordered]@{
            available = $false
            sampleCount = 0
            averageFps = $null
            averageFrameTimeMs = $null
            medianFrameTimeMs = $null
            p95FrameTimeMs = $null
            p99FrameTimeMs = $null
            maximumFrameTimeMs = $null
            onePercentLowFps = $null
            pointOnePercentLowFps = $null
            spikeThresholdMs = $null
            spikeFrameCount = 0
            spikeClusterCount = 0
        }
    }

    $sorted = @($values | Sort-Object)
    $average = ($values | Measure-Object -Average).Average
    $median = Get-Percentile -SortedValues $sorted -Percentile 0.5
    $spikeThreshold = [double]$median * $SpikeMultiplier
    $spikeFrameCount = 0
    $spikeClusterCount = 0
    $inSpikeCluster = $false
    foreach ($value in $values) {
        if ($value -gt $spikeThreshold) {
            $spikeFrameCount++
            if (-not $inSpikeCluster) {
                $spikeClusterCount++
                $inSpikeCluster = $true
            }
        }
        else {
            $inSpikeCluster = $false
        }
    }

    return [pscustomobject][ordered]@{
        available = $true
        sampleCount = $values.Count
        averageFps = if ($average -gt 0) { 1000.0 / $average } else { $null }
        averageFrameTimeMs = $average
        medianFrameTimeMs = $median
        p95FrameTimeMs = Get-Percentile -SortedValues $sorted -Percentile 0.95
        p99FrameTimeMs = Get-Percentile -SortedValues $sorted -Percentile 0.99
        maximumFrameTimeMs = $sorted[$sorted.Count - 1]
        onePercentLowFps = Get-SlowPercentLowFps -FrameTimes $values -Fraction 0.01
        pointOnePercentLowFps = Get-SlowPercentLowFps -FrameTimes $values -Fraction 0.001
        spikeThresholdMs = $spikeThreshold
        spikeFrameCount = $spikeFrameCount
        spikeClusterCount = $spikeClusterCount
    }
}

if ($SummaryOnly -and $Format -ne 'Json') {
    Stop-WithInputError '-SummaryOnly requires -Format Json.'
}
if ($CompactJson -and $Format -ne 'Json') {
    Stop-WithInputError '-CompactJson requires -Format Json.'
}
if ($SpikeMultiplier -lt 1.1) {
    Stop-WithInputError "SpikeMultiplier must be at least 1.1."
}
try {
    $resolvedInput = Assert-LocalReadFilePath -Path $InputPath
    if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
        $resolvedOutput = Resolve-LocalOutputFilePath -Path $OutputPath
    }
}
catch {
    Stop-WithInputError $_.Exception.Message
}

$lines = @([IO.File]::ReadAllLines($resolvedInput, [Text.Encoding]::UTF8))
if ($lines.Count -lt 2) {
    Stop-WithInputError "PresentMon CSV contains no data rows."
}
$headerIndex = -1
for ($index = 0; $index -lt [math]::Min(30, $lines.Count); $index++) {
    if ($lines[$index] -match '(?i)(Application|ProcessName|Process).*?(msBetweenPresents|FrameTime|msBetweenDisplayChange)') {
        $headerIndex = $index
        break
    }
}
if ($headerIndex -lt 0) {
    Stop-WithInputError "Could not identify a PresentMon header row with application and frame-time columns."
}
$csvText = ($lines[$headerIndex..($lines.Count - 1)] -join "`r`n")
try {
    $rows = @($csvText | ConvertFrom-Csv)
}
catch {
    Stop-WithInputError "PresentMon CSV parsing failed: $($_.Exception.Message)"
}
if ($rows.Count -eq 0) {
    Stop-WithInputError "PresentMon CSV contains no parsed rows."
}

$headers = @($rows[0].PSObject.Properties.Name)
$applicationColumn = Find-Column $headers @("Application", "ProcessName", "Process")
$processIdColumn = Find-Column $headers @("ProcessID", "PID")
$presentFrameTimeColumn = Find-Column $headers @(
    "msBetweenPresents", "MsBetweenPresents", "FrameTime", "FrameTimeMs"
)
$displayChangeFrameTimeColumn = Find-Column $headers @(
    "msBetweenDisplayChange", "MsBetweenDisplayChange"
)
$frameTimeColumn = if (-not [string]::IsNullOrWhiteSpace($presentFrameTimeColumn)) {
    $presentFrameTimeColumn
}
else {
    $displayChangeFrameTimeColumn
}
$timeColumn = Find-Column $headers @(
    "TimeInSeconds", "TimeInMs", "CPUStartTime", "CPUStartTimeInMs"
)
$presentModeColumn = Find-Column $headers @("PresentMode", "PresentModeName")
$syncIntervalColumn = Find-Column $headers @("SyncInterval", "SyncIntervalInSeconds")
$droppedColumn = Find-Column $headers @("Dropped", "WasDropped")
$displayLatencyColumn = Find-Column $headers @("msUntilDisplayed", "MsUntilDisplayed")
$swapChainColumn = Find-Column $headers @("SwapChainAddress", "SwapchainAddress")
if ([string]::IsNullOrWhiteSpace($frameTimeColumn)) {
    Stop-WithInputError "PresentMon CSV has no recognized frame-time column."
}

$filterPid = $PSBoundParameters.ContainsKey('ProcessId')
$filterChain = $PSBoundParameters.ContainsKey('SwapChainAddress')
$countAbove = $PSBoundParameters.ContainsKey('CountAboveMs')
if (($filterPid -or $filterChain -or $countAbove) -and $Format -ne 'Json') {
    Stop-WithInputError 'Exact selection and threshold counts require -Format Json.'
}
if ($countAbove -and ($CountAboveMs -lt 0 -or [double]::IsNaN($CountAboveMs) -or [double]::IsInfinity($CountAboveMs))) {
    Stop-WithInputError 'CountAboveMs must be finite and nonnegative.'
}
if (($filterPid -and !$processIdColumn) -or ($filterChain -and !$swapChainColumn) -or
    (($filterPid -or $filterChain) -and (!$applicationColumn -or [string]::IsNullOrWhiteSpace($ProcessName)))) {
    Stop-WithInputError 'Exact selection requires ProcessName and the requested identifier columns.'
}
function ConvertTo-ChainKey([string]$Address) {
    $hex = $Address.Trim()
    if ($hex -notmatch '\A0x[0-9a-fA-F]{1,16}\z') { return $null }
    return '0x' + $hex.Substring(2).PadLeft(16, '0').ToUpperInvariant()
}
if ($filterChain) { $targetChain = ConvertTo-ChainKey $SwapChainAddress }
$excludedIdentifiers = 0
$invalidFilterPids = 0
$warnings = New-Object System.Collections.Generic.List[string]
$parsedFrames = New-Object System.Collections.Generic.List[object]
$invalidRows = 0
$invalidPresentRows = 0
$invalidDisplayChangeRows = 0
$rowIndex = 0
foreach ($row in $rows) {
    $rowIndex++
    $application = if ($applicationColumn) { ([string](Get-RowValue $row $applicationColumn)).Trim() } else { "" }
    if (-not [string]::IsNullOrWhiteSpace($ProcessName) -and
        $application -ine $ProcessName.Trim()) {
        continue
    }
    if ($filterPid) {
        $pidText = ([string](Get-RowValue $row $processIdColumn)).Trim()
        $candidateId = 0
        if ($pidText -notmatch '^[0-9]+$' -or ![int]::TryParse($pidText, [ref]$candidateId) -or $candidateId -lt 1) {
            $invalidFilterPids++
            $excludedIdentifiers++
            continue
        }
        if ($candidateId -ne $ProcessId) {
            $excludedIdentifiers++
            continue
        }
    }
    if ($filterChain) {
        $chain = ConvertTo-ChainKey ([string](Get-RowValue $row $swapChainColumn))
        if (!$chain -or $chain -ne $targetChain) {
            $excludedIdentifiers++
            continue
        }
    }
    $presentFrameTimeMs = if ($presentFrameTimeColumn) {
        ConvertFrom-InvariantNumber (Get-RowValue $row $presentFrameTimeColumn)
    }
    else {
        $null
    }
    $displayChangeFrameTimeMs = if ($displayChangeFrameTimeColumn) {
        ConvertFrom-InvariantNumber (Get-RowValue $row $displayChangeFrameTimeColumn)
    }
    else {
        $null
    }
    $presentValid = Test-UsableFrameTimeValue $presentFrameTimeMs
    $displayChangeValid = Test-UsableFrameTimeValue $displayChangeFrameTimeMs
    $frameTimeMs = if ($frameTimeColumn -ieq $presentFrameTimeColumn) {
        $presentFrameTimeMs
    }
    else {
        $displayChangeFrameTimeMs
    }
    $primaryValid = Test-UsableFrameTimeValue $frameTimeMs
    if ($presentFrameTimeColumn -and -not $presentValid) {
        $invalidPresentRows++
    }
    if ($displayChangeFrameTimeColumn -and -not $displayChangeValid) {
        $invalidDisplayChangeRows++
    }
    if (-not $primaryValid) {
        $invalidRows++
    }
    if (-not $presentValid -and -not $displayChangeValid) {
        continue
    }
    $parsedPid = $null
    if ($processIdColumn) {
        $pidValue = ConvertFrom-InvariantNumber (Get-RowValue $row $processIdColumn)
        if ($null -ne $pidValue) {
            $parsedPid = [int]$pidValue
        }
    }
    $timeMs = $null
    if ($timeColumn) {
        $timeMs = ConvertFrom-InvariantNumber (Get-RowValue $row $timeColumn)
        if ($null -ne $timeMs -and $timeColumn -ieq "TimeInSeconds") {
            $timeMs = $timeMs * 1000.0
        }
    }
    $dropped = $false
    $droppedText = $null
    if ($droppedColumn) {
        $droppedText = [string](Get-RowValue $row $droppedColumn)
        if (-not [string]::IsNullOrWhiteSpace($droppedText)) {
            $dropped = $droppedText -match '^(?i:true|1|yes)$'
        }
    }
    $displayLatencyRaw = if ($displayLatencyColumn) {
        [string](Get-RowValue $row $displayLatencyColumn)
    }
    else {
        $null
    }
    $displayLatencyMs = ConvertFrom-InvariantNumber $displayLatencyRaw
    $parsedFrames.Add([pscustomobject][ordered]@{
        Index = $rowIndex
        Application = $application
        ProcessID = $parsedPid
        SwapChainAddress = if ($filterChain) { $targetChain } elseif ($swapChainColumn) {
            ([string](Get-RowValue $row $swapChainColumn)).Trim()
        }
        else {
            $null
        }
        TimeMs = $timeMs
        FrameTimeMs = $frameTimeMs
        PresentFrameTimeMs = $presentFrameTimeMs
        DisplayChangeFrameTimeMs = $displayChangeFrameTimeMs
        PresentMode = if ($presentModeColumn) { [string](Get-RowValue $row $presentModeColumn) } else { $null }
        SyncInterval = ConvertFrom-InvariantNumber (Get-RowValue $row $syncIntervalColumn)
        DisplayLatencyRaw = $displayLatencyRaw
        DisplayLatencyMs = $displayLatencyMs
        DroppedRaw = $droppedText
        Dropped = $dropped
    }) | Out-Null
}

$frames = @($parsedFrames | Where-Object { Test-UsableFrameTimeValue $_.FrameTimeMs })
if ($frames.Count -eq 0) {
    if (-not [string]::IsNullOrWhiteSpace($ProcessName)) {
        Stop-WithInputError "No valid PresentMon frames matched process '$ProcessName'."
    }
    Stop-WithInputError "No valid frame-time rows were found."
}
if ($frames.Count -lt 2) {
    Stop-WithInputError "At least two valid frames are required for frame-time analysis."
}

$sawDroppedValue = $false
$droppedFrames = 0
if ($droppedColumn) {
    foreach ($frame in $frames) {
        if (-not [string]::IsNullOrWhiteSpace([string]$frame.DroppedRaw)) {
            $sawDroppedValue = $true
            if ($frame.Dropped) {
                $droppedFrames++
            }
        }
    }
}

$scopeFrames = $parsedFrames.ToArray()
$applications = @(
    $scopeFrames |
        ForEach-Object { $_.Application } |
        Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        Sort-Object -Unique
)
$processIds = @(
    $scopeFrames |
        ForEach-Object { $_.ProcessID } |
        Where-Object { $null -ne $_ } |
        Sort-Object -Unique
)
$swapChainAddresses = @(
    $scopeFrames |
        ForEach-Object { $_.SwapChainAddress } |
        Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { ([string]$_).Trim() } |
        Sort-Object -Unique
)

$timeValues = @($frames | ForEach-Object { $_.TimeMs } | Where-Object { $null -ne $_ })
if ($timeValues.Count -ne $frames.Count) {
    $warnings.Add("Some rows are missing a usable capture timestamp; ordering uses row order and cumulative frame time where needed.") | Out-Null
}
$cursorMs = 0.0
foreach ($frame in $frames) {
    if ($null -eq $frame.TimeMs) {
        $frame.TimeMs = $cursorMs
    }
    $cursorMs = [double]$frame.TimeMs + [double]$frame.FrameTimeMs
}
$orderedFrames = @($frames | Sort-Object TimeMs, Index)
$firstTime = [double]$orderedFrames[0].TimeMs
$lastTime = [double]$orderedFrames[$orderedFrames.Count - 1].TimeMs
$elapsedMs = $lastTime - $firstTime
if ($elapsedMs -le 0) {
    $elapsedMs = ($frames | Measure-Object FrameTimeMs -Sum).Sum
    $warnings.Add("Capture timestamps do not span a positive duration; duration was reconstructed from frame intervals.") | Out-Null
}
$frameTimes = @($frames | ForEach-Object { [double]$_.FrameTimeMs })
$sortedFrameTimes = @($frameTimes | Sort-Object)
$averageFrameTime = ($frameTimes | Measure-Object -Average).Average
$averageFps = if ($averageFrameTime -gt 0) { 1000.0 / $averageFrameTime } else { $null }
$onePercentLowFps = Get-SlowPercentLowFps -FrameTimes $frameTimes -Fraction 0.01
$pointOnePercentLowFps = Get-SlowPercentLowFps -FrameTimes $frameTimes -Fraction 0.001
$presentFrameTimes = @(
    $parsedFrames |
        ForEach-Object { $_.PresentFrameTimeMs } |
        Where-Object { Test-UsableFrameTimeValue $_ } |
        ForEach-Object { [double]$_ }
)
$displayChangeFrameTimes = @(
    $parsedFrames |
        ForEach-Object { $_.DisplayChangeFrameTimeMs } |
        Where-Object { Test-UsableFrameTimeValue $_ } |
        ForEach-Object { [double]$_ }
)
$presentMetrics = Get-FrameTimeMetrics `
    -FrameTimes $presentFrameTimes `
    -SpikeMultiplier $SpikeMultiplier
$displayChangeMetrics = Get-FrameTimeMetrics `
    -FrameTimes $displayChangeFrameTimes `
    -SpikeMultiplier $SpikeMultiplier
$frameTimeBasis = if ($frameTimeColumn -ieq "msBetweenDisplayChange") {
    "display-change"
}
else {
    "present"
}
$selectedMetrics = if ($frameTimeBasis -eq "display-change") {
    $displayChangeMetrics
}
else {
    $presentMetrics
}
$median = $selectedMetrics.medianFrameTimeMs
$p95 = $selectedMetrics.p95FrameTimeMs
$p99 = $selectedMetrics.p99FrameTimeMs
$maximum = $selectedMetrics.maximumFrameTimeMs
$spikeThresholdMs = $selectedMetrics.spikeThresholdMs

$displayLatencyValues = New-Object System.Collections.Generic.List[double]
$displayLatencyMissingCount = 0
$displayLatencyInvalidCount = 0
$displayLatencyDroppedSampleCount = 0
if ($displayLatencyColumn) {
    foreach ($frame in $frames) {
        $rawLatency = [string]$frame.DisplayLatencyRaw
        if ([string]::IsNullOrWhiteSpace($rawLatency)) {
            $displayLatencyMissingCount++
            continue
        }
        $latency = $frame.DisplayLatencyMs
        if ($null -eq $latency -or [double]$latency -lt 0 -or [double]$latency -gt 600000) {
            $displayLatencyInvalidCount++
            continue
        }
        $displayLatencyValues.Add([double]$latency) | Out-Null
        if ($frame.Dropped) {
            $displayLatencyDroppedSampleCount++
        }
    }
}
$displayLatencySampleCount = $displayLatencyValues.Count
$averageDisplayLatencyMs = if ($displayLatencySampleCount -gt 0) {
    ($displayLatencyValues | Measure-Object -Average).Average
}
else {
    $null
}
$p95DisplayLatencyMs = if ($displayLatencySampleCount -gt 0) {
    $sortedDisplayLatencies = @($displayLatencyValues | Sort-Object)
    Get-Percentile -SortedValues $sortedDisplayLatencies -Percentile 0.95
}
else {
    $null
}
$processIdSummaries = @(
    $scopeFrames |
        Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.Application) } |
        Group-Object Application |
        ForEach-Object {
            [pscustomobject][ordered]@{
                application = $_.Name
                processIds = @(
                    $_.Group |
                        ForEach-Object { $_.ProcessID } |
                        Where-Object { $null -ne $_ } |
                        Sort-Object -Unique
                )
            }
        }
)
$processIdAmbiguities = @(
    $processIdSummaries |
        Where-Object { @($_.processIds).Count -gt 1 }
)
$presentationStreams = if ($swapChainColumn) {
    @(
        $scopeFrames |
            Group-Object {
                '{0}|{1}|{2}' -f $_.Application, $_.ProcessID, $_.SwapChainAddress
            } |
            ForEach-Object {
                $sample = $_.Group[0]
                [pscustomobject][ordered]@{
                    application = $sample.Application
                    processId = $sample.ProcessID
                    swapChainAddress = $sample.SwapChainAddress
                    rowCount = $_.Count
                }
            }
    )
}
else {
    @()
}
$swapChainAmbiguities = @(
    $presentationStreams |
        Where-Object {
            $_.processId -ne $null -and
            -not [string]::IsNullOrWhiteSpace([string]$_.swapChainAddress)
        } |
        Group-Object {
            '{0}|{1}' -f $_.application, $_.processId
        } |
        Where-Object { $_.Count -gt 1 } |
        ForEach-Object {
            $sample = $_.Group[0]
            [pscustomobject][ordered]@{
                application = $sample.application
                processId = $sample.processId
                swapChainAddresses = @(
                    $_.Group |
                        ForEach-Object { $_.swapChainAddress } |
                        Sort-Object -Unique
                )
            }
        }
)
$presentModes = @(
    $frames |
        ForEach-Object { $_.PresentMode } |
        Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { ([string]$_).Trim() } |
        Sort-Object -Unique
)
$syncIntervals = @(
    $frames |
        ForEach-Object { $_.SyncInterval } |
        Where-Object { $null -ne $_ } |
        ForEach-Object { [double]$_ } |
        Sort-Object -Unique
)

if ($applications.Count -gt 1 -and [string]::IsNullOrWhiteSpace($ProcessName)) {
    $warnings.Add("The capture contains multiple applications; compare only frames from the intended process.") | Out-Null
}
if ($processIdAmbiguities.Count -gt 0) {
    $warnings.Add("The capture contains the same application name under multiple process IDs; a process-name-only view can mix separate presentation streams.") | Out-Null
}
if ($swapChainAmbiguities.Count -gt 0) {
    $warnings.Add("At least one process ID contains multiple SwapChainAddress values; the aggregate can mix multiple presentation streams from the same process.") | Out-Null
}
if ($invalidRows -gt 0) {
    $warnings.Add("$invalidRows row(s) were excluded from the selected primary frame-time basis; another recognized basis may still include some of those rows.") | Out-Null
}
if (
    $presentFrameTimeColumn -and
    $displayChangeFrameTimeColumn -and
    $presentMetrics.sampleCount -ne $displayChangeMetrics.sampleCount
) {
    $warnings.Add("Present and display-change frame-time bases have different valid sample counts; compare their metrics as separate series, not row-for-row.") | Out-Null
}
if ($frameTimeBasis -eq "display-change") {
    $warnings.Add("Frame-time metrics use display-change cadence; they describe displayed cadence, not render completion rate or frame-generation mode.") | Out-Null
}

$spikes = New-Object System.Collections.Generic.List[object]
$spikeClusters = New-Object System.Collections.Generic.List[object]
$clusterStart = $null
$clusterFrames = 0
$clusterMaxFrameTime = 0.0
$clusterStartTime = $null
$clusterEndTime = $null
for ($index = 0; $index -lt $orderedFrames.Count; $index++) {
    $frame = $orderedFrames[$index]
    $isSpike = [double]$frame.FrameTimeMs -gt $spikeThresholdMs
    if ($isSpike) {
        $spike = [pscustomobject][ordered]@{
            index = $index + 1
            timeMs = [double]$frame.TimeMs - $firstTime
            frameTimeMs = [double]$frame.FrameTimeMs
            multipleOfMedian = [double]$frame.FrameTimeMs / [double]$median
            application = $frame.Application
            processId = $frame.ProcessID
            swapChainAddress = $frame.SwapChainAddress
        }
        $spikes.Add($spike) | Out-Null
        if ($null -eq $clusterStart) {
            $clusterStart = $index
            $clusterFrames = 0
            $clusterMaxFrameTime = 0.0
            $clusterStartTime = [double]$frame.TimeMs - $firstTime
        }
        $clusterFrames++
        $clusterMaxFrameTime = [math]::Max($clusterMaxFrameTime, [double]$frame.FrameTimeMs)
        $clusterEndTime = [double]$frame.TimeMs - $firstTime
    }
    elseif ($null -ne $clusterStart) {
        $spikeClusters.Add([pscustomobject][ordered]@{
            startFrame = $clusterStart + 1
            frameCount = $clusterFrames
            startMs = $clusterStartTime
            endMs = $clusterEndTime
            maxFrameTimeMs = $clusterMaxFrameTime
        }) | Out-Null
        $clusterStart = $null
    }
}
if ($null -ne $clusterStart) {
    $spikeClusters.Add([pscustomobject][ordered]@{
        startFrame = $clusterStart + 1
        frameCount = $clusterFrames
        startMs = $clusterStartTime
        endMs = $clusterEndTime
        maxFrameTimeMs = $clusterMaxFrameTime
    }) | Out-Null
}

$topSpikes = @($spikes | Sort-Object frameTimeMs -Descending | Select-Object -First 10)
$status = if ($warnings.Count -gt 0) { "review" } else { "ready-for-review" }
$sha256 = (Get-FileHash -LiteralPath $resolvedInput -Algorithm SHA256).Hash
$result = [pscustomobject][ordered]@{
    schemaVersion = 1
    source = [ordered]@{
        type = "PresentMon CSV"
        fileName = [IO.Path]::GetFileName($resolvedInput)
        sha256 = $sha256
        analyzedAt = [datetimeoffset]::Now.ToString("o")
        rowCount = $rows.Count
        validFrameCount = $frames.Count
        invalidRowCount = $invalidRows
        validFrameCountsByBasis = [ordered]@{
            present = $presentMetrics.sampleCount
            displayChange = $displayChangeMetrics.sampleCount
        }
        invalidRowsByBasis = [ordered]@{
            present = if ($presentFrameTimeColumn) { $invalidPresentRows } else { $null }
            displayChange = if ($displayChangeFrameTimeColumn) { $invalidDisplayChangeRows } else { $null }
        }
    }
    columns = [ordered]@{
        application = $applicationColumn
        processId = $processIdColumn
        frameTime = $frameTimeColumn
        presentFrameTime = $presentFrameTimeColumn
        displayChangeFrameTime = $displayChangeFrameTimeColumn
        time = $timeColumn
        presentMode = $presentModeColumn
        syncInterval = $syncIntervalColumn
        dropped = $droppedColumn
        displayLatency = $displayLatencyColumn
        swapChainAddress = $swapChainColumn
    }
    scope = [ordered]@{
        processFilter = if ([string]::IsNullOrWhiteSpace($ProcessName)) { $null } else { $ProcessName.Trim() }
        applications = $applications
        processIds = $processIds
        processIdSummaries = $processIdSummaries
        processIdAmbiguities = $processIdAmbiguities
        swapChainAddressAvailable = -not [string]::IsNullOrWhiteSpace($swapChainColumn)
        swapChainAddressObserved = $swapChainAddresses.Count -gt 0
        swapChainAddresses = $swapChainAddresses
        presentationStreams = $presentationStreams
        swapChainAmbiguities = $swapChainAmbiguities
        durationSeconds = $elapsedMs / 1000.0
    }
    analysis = [ordered]@{
        status = $status
        frameTimeBasis = $frameTimeBasis
        averageFpsFormula = "1000 / mean(selected frame time)"
        frameTimeBases = [ordered]@{
            present = $presentMetrics
            displayChange = $displayChangeMetrics
        }
        presentModes = $presentModes
        syncIntervals = $syncIntervals
        averageFps = $averageFps
        averageFrameTimeMs = $averageFrameTime
        medianFrameTimeMs = $median
        p95FrameTimeMs = $p95
        p99FrameTimeMs = $p99
        maximumFrameTimeMs = $maximum
        onePercentLowFps = $onePercentLowFps
        pointOnePercentLowFps = $pointOnePercentLowFps
        spikeThresholdMs = $spikeThresholdMs
        spikeMultiplier = $SpikeMultiplier
        spikeFrameCount = $spikes.Count
        spikeClusterCount = $spikeClusters.Count
        droppedFrameCount = if ($sawDroppedValue) { $droppedFrames } else { $null }
        displayLatencySampleCount = $displayLatencySampleCount
        displayLatencyMissingCount = if ($displayLatencyColumn) { $displayLatencyMissingCount } else { $null }
        displayLatencyInvalidCount = if ($displayLatencyColumn) { $displayLatencyInvalidCount } else { $null }
        displayLatencyDroppedSampleCount = if ($displayLatencyColumn -and $droppedColumn) {
            $displayLatencyDroppedSampleCount
        }
        else {
            $null
        }
        averageDisplayLatencyMs = $averageDisplayLatencyMs
        p95DisplayLatencyMs = $p95DisplayLatencyMs
    }
    topSpikes = $topSpikes
    spikeClusters = $spikeClusters.ToArray()
    warnings = $warnings.ToArray()
    boundaries = @(
        "PresentMon frame time is not a hardware diagnosis.",
        "A single spike does not identify a failed component or driver.",
        "Long-term stability requires repeatable workloads and comparable runs.",
        "Average FPS is 1000 divided by the mean of the selected frame-time column; it is not the mean of per-frame instantaneous FPS values.",
        "Display-change cadence is not the same as render rate or frame-generation mode.",
        "msUntilDisplayed is a field-specific display-latency observation, not click-to-photon latency.",
        "Dropped is reported separately and does not implicitly filter selected frame-time or display-latency values.",
        "Display-latency statistics use numeric, non-negative, plausible msUntilDisplayed values from selected valid frames; missing and invalid values are counted separately, and Dropped is not used as an implicit exclusion filter.",
        "Multiple process IDs or SwapChainAddress values can represent separate presentation streams; name-only aggregation is not a single game-window summary."
    )
}

if ($filterPid -or $filterChain) {
    $result.scope['identifierFilter'] = [ordered]@{
        processId = if ($filterPid) { $ProcessId } else { $null }
        swapChain = if ($filterChain) { $targetChain } else { $null }
        excludedRowsWithinProcessName = $excludedIdentifiers
        invalidPidRows = if ($filterPid) { $invalidFilterPids } else { $null }
    }
}
if ($countAbove) {
    $hits = 0
    foreach ($ms in $frameTimes) { if ($ms -gt $CountAboveMs) { $hits++ } }
    $result.analysis['strictlyAbove'] = [ordered]@{ thresholdMs = $CountAboveMs; count = $hits }
}

# Project only after filtering, optional counts and warnings are final.
# A summary is not a full schemaVersion=1 record with empty spike arrays.
if ($SummaryOnly) {
    $result = [pscustomobject][ordered]@{
        summaryVersion = 1
        source = $result.source
        columns = $result.columns
        scope = $result.scope
        analysis = $result.analysis
        warnings = $result.warnings
        boundaries = $result.boundaries
    }
}

$output = if ($Format -eq "Markdown") {
    $markdown = New-Object System.Collections.Generic.List[string]
    $markdown.Add("# PresentMon frame-time report") | Out-Null
    $markdown.Add("") | Out-Null
    $markdown.Add("## Scope") | Out-Null
    $markdown.Add("") | Out-Null
    $markdown.Add("- File: ``$([IO.Path]::GetFileName($resolvedInput))``") | Out-Null
    $markdown.Add("- SHA-256: ``$sha256``") | Out-Null
    $markdown.Add("- Process filter: $(if ($ProcessName) { $ProcessName } else { 'none' })") | Out-Null
    $markdown.Add("- Applications: $($applications -join ', ')") | Out-Null
    $markdown.Add("- Process IDs: $(if ($processIds.Count -gt 0) { $processIds -join ', ' } else { 'unavailable' })") | Out-Null
    $markdown.Add("- SwapChainAddress: $(if ($swapChainColumn) { 'available' } else { 'unavailable' })") | Out-Null
    $markdown.Add("- Duration: $([math]::Round($elapsedMs / 1000.0, 3)) s") | Out-Null
    $markdown.Add("- Frame-time basis: $frameTimeBasis") | Out-Null
    $markdown.Add("- Present modes: $(if ($presentModes.Count -gt 0) { $presentModes -join ', ' } else { 'unavailable' })") | Out-Null
    $markdown.Add("- Sync intervals: $(if ($syncIntervals.Count -gt 0) { $syncIntervals -join ', ' } else { 'unavailable' })") | Out-Null
    $markdown.Add("- Status: $status") | Out-Null
    $markdown.Add("") | Out-Null
    $markdown.Add("## Frame metrics") | Out-Null
    $markdown.Add("") | Out-Null
    $markdown.Add("| Metric | Value |") | Out-Null
    $markdown.Add("|---|---:|") | Out-Null
    $markdown.Add("| Frames | $($frames.Count) |") | Out-Null
    $markdown.Add("| Average FPS | $([math]::Round($averageFps, 2)) |") | Out-Null
    $markdown.Add("| Median frame time | $([math]::Round($median, 3)) ms |") | Out-Null
    $markdown.Add("| P95 frame time | $([math]::Round($p95, 3)) ms |") | Out-Null
    $markdown.Add("| P99 frame time | $([math]::Round($p99, 3)) ms |") | Out-Null
    $markdown.Add("| Maximum frame time | $([math]::Round($maximum, 3)) ms |") | Out-Null
    $markdown.Add("| 1% low | $([math]::Round($onePercentLowFps, 2)) FPS |") | Out-Null
    $markdown.Add("| 0.1% low | $([math]::Round($pointOnePercentLowFps, 2)) FPS |") | Out-Null
    $markdown.Add('| Average FPS formula | `1000 / mean(selected frame time)` |') | Out-Null
    $markdown.Add("| Dropped frames | $(if ($null -ne $result.analysis.droppedFrameCount) { $result.analysis.droppedFrameCount } else { 'unavailable' }) |") | Out-Null
    if ($displayLatencySampleCount -gt 0) {
        $markdown.Add("| Display latency samples | $displayLatencySampleCount |") | Out-Null
        $markdown.Add("| Average display latency | $([math]::Round($averageDisplayLatencyMs, 3)) ms |") | Out-Null
        $markdown.Add("| P95 display latency | $([math]::Round($p95DisplayLatencyMs, 3)) ms |") | Out-Null
    }
    else {
        $markdown.Add("| Display latency | unavailable in this capture |") | Out-Null
    }
    if ($displayLatencyColumn) {
        $markdown.Add("| Display latency missing | $($result.analysis.displayLatencyMissingCount) |") | Out-Null
        $markdown.Add("| Display latency invalid | $($result.analysis.displayLatencyInvalidCount) |") | Out-Null
        $markdown.Add("| Display latency samples marked Dropped | $(if ($null -ne $result.analysis.displayLatencyDroppedSampleCount) { $result.analysis.displayLatencyDroppedSampleCount } else { 'unavailable' }) |") | Out-Null
    }
    $markdown.Add("| Spike threshold | $([math]::Round($spikeThresholdMs, 3)) ms |") | Out-Null
    $markdown.Add("| Spike frames | $($spikes.Count) |") | Out-Null
    $markdown.Add("| Spike clusters | $($spikeClusters.Count) |") | Out-Null
    $markdown.Add("") | Out-Null
    if ($presentMetrics.available -or $displayChangeMetrics.available) {
        $markdown.Add("## Frame-time basis comparison") | Out-Null
        $markdown.Add("") | Out-Null
        $markdown.Add("| Basis | Selected | Frames | Average FPS | 1% low | P95 frame time | Spike frames | Clusters |") | Out-Null
        $markdown.Add("|---|---:|---:|---:|---:|---:|---:|---:|") | Out-Null
        if ($presentMetrics.available) {
            $markdown.Add("| present | $(if ($frameTimeBasis -eq 'present') { 'yes' } else { 'no' }) | $($presentMetrics.sampleCount) | $([math]::Round($presentMetrics.averageFps, 2)) | $([math]::Round($presentMetrics.onePercentLowFps, 2)) FPS | $([math]::Round($presentMetrics.p95FrameTimeMs, 3)) ms | $($presentMetrics.spikeFrameCount) | $($presentMetrics.spikeClusterCount) |") | Out-Null
        }
        if ($displayChangeMetrics.available) {
            $markdown.Add("| display-change | $(if ($frameTimeBasis -eq 'display-change') { 'yes' } else { 'no' }) | $($displayChangeMetrics.sampleCount) | $([math]::Round($displayChangeMetrics.averageFps, 2)) | $([math]::Round($displayChangeMetrics.onePercentLowFps, 2)) FPS | $([math]::Round($displayChangeMetrics.p95FrameTimeMs, 3)) ms | $($displayChangeMetrics.spikeFrameCount) | $($displayChangeMetrics.spikeClusterCount) |") | Out-Null
        }
        $markdown.Add("") | Out-Null
    }
    $markdown.Add("## Warnings") | Out-Null
    $markdown.Add("") | Out-Null
    if ($warnings.Count -eq 0) {
        $markdown.Add("No parsing or scope warning was detected. This is not a stability claim.") | Out-Null
    }
    else {
        foreach ($warning in $warnings) {
            $markdown.Add("- $warning") | Out-Null
        }
    }
    $markdown.Add("") | Out-Null
    $markdown.Add("## Boundaries") | Out-Null
    $markdown.Add("") | Out-Null
    foreach ($boundary in $result.boundaries) {
        $markdown.Add("- $boundary") | Out-Null
    }
    $markdown -join "`r`n"
}
else {
    $result | ConvertTo-Json -Depth 10 -Compress:$CompactJson
}

if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
    Write-LocalOutputFile -Path $resolvedOutput -Content $output | Out-Null
}
else {
    Write-Output $output
}
