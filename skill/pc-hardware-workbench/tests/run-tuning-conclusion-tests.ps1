[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$RendererPath
)

$ErrorActionPreference = "Stop"
$failures = New-Object System.Collections.Generic.List[string]

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        $failures.Add($Message)
    }
}

function Invoke-ConclusionRenderer {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][object]$Document
    )
    $inputPath = Join-Path $tempRoot "$Name.json"
    $outputPath = Join-Path $tempRoot "$Name.svg"
    $Document |
        ConvertTo-Json -Depth 12 |
        Set-Content -LiteralPath $inputPath -Encoding UTF8
    & $resolvedRenderer -InputPath $inputPath -OutputPath $outputPath | Out-Null
    $svgText = Get-Content -Raw -LiteralPath $outputPath -Encoding UTF8
    return [pscustomobject]@{
        Path = $outputPath
        Svg = $svgText
        Xml = [xml]$svgText
    }
}

function Get-RoleNodes {
    param(
        [Parameter(Mandatory = $true)][xml]$Svg,
        [Parameter(Mandatory = $true)][string]$Role
    )
    return @(
        $Svg.SelectNodes(
            "//*[local-name()='text' and @data-role='$Role']"
        )
    )
}

function Get-BarNodes {
    param([Parameter(Mandatory = $true)][xml]$Svg)
    return @(
        $Svg.SelectNodes(
            "//*[local-name()='rect' and @data-role='change-bar']"
        )
    )
}

function Get-CompactContent {
    param([AllowNull()][object]$Value)
    return (([string]$Value -replace '\s+', ''))
}

function Invoke-ConclusionRejection {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][object]$Document
    )
    $inputPath = Join-Path $tempRoot "$Name.json"
    $outputPath = Join-Path $tempRoot "$Name.svg"
    $Document |
        ConvertTo-Json -Depth 12 |
        Set-Content -LiteralPath $inputPath -Encoding UTF8
    try {
        $ErrorActionPreference = "Continue"
        $message = (
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedRenderer `
                -InputPath $inputPath `
                -OutputPath $outputPath 2>&1 | Out-String
        )
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = "Stop"
    }
    return [pscustomobject]@{
        ExitCode = $exitCode
        Message = $message
        OutputCreated = Test-Path -LiteralPath $outputPath -PathType Leaf
    }
}

function New-SingleMetricConclusion {
    param(
        [Parameter(Mandatory = $true)][string]$SchemaVersion,
        [Parameter(Mandatory = $true)][object]$Metric
    )
    return @{
        SchemaVersion = $SchemaVersion
        Title = "Change contract boundary"
        Verdict = @{ Label = "Review"; Tone = "neutral" }
        Metrics = @($Metric)
        Decisions = @(
            @{ Title = "Review"; Text = "Inspect the declared change semantics."; Tone = "neutral" }
        )
    }
}

$resolvedRenderer = (Resolve-Path -LiteralPath $RendererPath).Path
$powershell = (Get-Command powershell.exe -ErrorAction Stop).Source
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) "pcwb-conclusion-$([guid]::NewGuid().ToString('N'))"

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $inputPath = Join-Path $tempRoot "conclusion.json"
    @{
        SchemaVersion = "1.0"
        Title = "GPU conclusion <script>alert(1)</script>"
        Subtitle = "Baseline and candidate"
        Verdict = @{ Label = "Benchmark-only"; Tone = "negative" }
        Context = @(
            @{ Label = "Device"; Value = "Fixture laptop" },
            @{ Label = "Workload"; Value = "Fixed benchmark" }
        )
        Metrics = @(
            @{
                Label = "Speed Way"
                Baseline = 100
                Candidate = 102
                DeltaPercent = 2
                Tone = "positive"
            },
            @{
                Label = "Time Spy CPU"
                Baseline = 100
                Candidate = 80
                DeltaPercent = -20
                Tone = "negative"
            }
        )
        Telemetry = @(
            @{
                Label = "Thermal-limit samples"
                Value = "0"
                Detail = "Observed in selected window"
                Tone = "positive"
            }
        )
        Decisions = @(
            @{ Title = "GPU"; Text = "Repeatable small gain"; Tone = "positive" },
            @{ Title = "System"; Text = "CPU regression prevents a clean comparison"; Tone = "negative" },
            @{ Title = "Rollback"; Text = "Return to the known-good profile"; Tone = "warning" }
        )
        Limitations = @("Short screening only", "Saved curve table unavailable")
        Sources = @("fixture.csv", "result.xml")
        SafetyNotice = "Reference only; put safety first."
    } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $inputPath -Encoding UTF8

    $outputPath = Join-Path $tempRoot "conclusion.svg"
    $writtenPath = & $resolvedRenderer -InputPath $inputPath -OutputPath $outputPath
    Assert-True ($writtenPath -eq $outputPath) "Conclusion renderer did not return the output path."
    Assert-True (Test-Path -LiteralPath $outputPath -PathType Leaf) "Conclusion SVG was not created."
    $svg = Get-Content -Raw -LiteralPath $outputPath -Encoding UTF8
    Assert-True ($svg.StartsWith('<?xml version="1.0" encoding="UTF-8"?>')) "SVG XML declaration is missing."
    try {
        [xml]$parsed = $svg
        $xmlValid = $true
    }
    catch {
        $xmlValid = $false
    }
    Assert-True $xmlValid "Conclusion SVG is not valid XML."
    Assert-True (-not ($svg -match "<script>alert\(1\)</script>")) "Conclusion text was not escaped."
    Assert-True ($svg.Contains("&lt;script&gt;alert(1)&lt;/script&gt;")) "Escaped conclusion title is missing."
    Assert-True ($svg.Contains("Performance evidence")) "Performance section is missing."
    Assert-True ($svg.Contains("Telemetry evidence")) "Telemetry section is missing."
    Assert-True ($svg.Contains("Rollback")) "Decision section is incomplete."
    Assert-True (
        -not ($svg -match 'y="0"[^>]*>Repeatable')
    ) "Decision text was rendered outside its card."
    Assert-True ($svg.Contains("Short screening only")) "Limitations are missing."
    Assert-True ($svg.Contains("Reference only; put safety first.")) "Safety notice is missing."
    Assert-True (-not ($svg -match "NaN|Infinity")) "Conclusion SVG contains a non-finite value."

    $existingHash = (Get-FileHash -LiteralPath $outputPath -Algorithm SHA256).Hash
    try {
        $ErrorActionPreference = "Continue"
        & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedRenderer `
            -InputPath $inputPath `
            -OutputPath $outputPath 2>&1 | Out-Null
        $existingExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = "Stop"
    }
    Assert-True ($existingExitCode -eq 2) "Conclusion renderer accepted an existing output."
    Assert-True (
        (Get-FileHash -LiteralPath $outputPath -Algorithm SHA256).Hash -eq $existingHash
    ) "Conclusion renderer modified an existing output."

    $invalidPath = Join-Path $tempRoot "invalid.json"
    @{ SchemaVersion = "2.0" } |
        ConvertTo-Json |
        Set-Content -LiteralPath $invalidPath -Encoding UTF8
    try {
        $ErrorActionPreference = "Continue"
        & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedRenderer `
            -InputPath $invalidPath `
            -OutputPath (Join-Path $tempRoot "invalid.svg") 2>&1 | Out-Null
        $invalidExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = "Stop"
    }
    Assert-True ($invalidExitCode -eq 2) "Conclusion renderer accepted an invalid schema version."

    $legacyTemperature = @{
        SchemaVersion = "1.0"
        Title = "Legacy temperature contract"
        Verdict = @{ Label = "Review"; Tone = "neutral" }
        Metrics = @(
            @{
                Label = "Mean FPS"
                Baseline = 100
                Candidate = 106
                DeltaPercent = 6
                Tone = "positive"
            },
            @{
                Label = "GPU temperature (°C)"
                Baseline = 77.583
                Candidate = 73.601
                Tone = "neutral"
            }
        )
        Decisions = @(
            @{ Title = "Review"; Text = "Inspect the evidence."; Tone = "neutral" }
        )
    }
    $legacyResult = Invoke-ConclusionRenderer -Name "legacy-temperature" -Document $legacyTemperature
    $legacyChanges = Get-RoleNodes -Svg $legacyResult.Xml -Role "metric-change"
    $legacyByIndex = @{}
    foreach ($node in $legacyChanges) {
        $index = [int]$node.GetAttribute("data-index")
        if (-not $legacyByIndex.ContainsKey($index)) {
            $legacyByIndex[$index] = @()
        }
        $legacyByIndex[$index] += [string]$node.InnerText
    }
    Assert-True (
        (($legacyByIndex[0] -join " ") -eq "+6.00%")
    ) "Legacy 1.0 relative changes no longer retain their explicit percentage."
    Assert-True (
        (($legacyByIndex[1] -join " ") -eq (([string][char]0x2212) + "3.982 °C"))
    ) "Legacy 1.0 Celsius changes were not rendered as an absolute temperature difference."
    Assert-True (
        -not (($legacyByIndex[1] -join " ").Contains("%"))
    ) "Legacy 1.0 Celsius change was rendered as a relative percentage."

    $metricDefinitions = @(
        @{
            Label = "Temperature absolute change — 温度绝对变化"
            Unit = "°C"
            Baseline = 80
            Candidate = 70
            Change = @{ Kind = "absolute"; Value = -10 }
            Tone = "positive"
        },
        @{
            Label = "Temperature smaller change"
            Unit = "°C"
            Baseline = 71
            Candidate = 70
            Change = @{ Kind = "absolute"; Value = -1 }
            Tone = "neutral"
        },
        @{
            Label = "Frame rate relative change"
            Baseline = 100
            Candidate = 110
            Change = @{ Kind = "relative"; Value = 10 }
            Tone = "positive"
        },
        @{
            Label = "Voltage relative change"
            Baseline = 100
            Candidate = 102
            Change = @{ Kind = "relative"; Value = 2 }
            Tone = "neutral"
        },
        @{
            Label = "Stable samples percentage points"
            Unit = "%"
            Baseline = 45
            Candidate = 48
            Change = @{ Kind = "percentage-point"; Value = 3 }
            Tone = "positive"
        },
        @{
            Label = "Power absolute change"
            Unit = "W"
            Baseline = 100
            Candidate = 95
            Change = @{ Kind = "absolute"; Value = -5 }
            Tone = "neutral"
        },
        @{
            Label = "Clock absolute change"
            Unit = "MHz"
            Baseline = 2000
            Candidate = 2050
            Change = @{ Kind = "absolute"; Value = 50 }
            Tone = "positive"
        },
        @{
            Label = "Frame time relative change"
            Baseline = 100
            Candidate = 95.5
            Change = @{ Kind = "relative"; Value = -4.5 }
            Tone = "positive"
        }
    )

    $longTelemetry = @()
    for ($index = 0; $index -lt 6; $index++) {
        $longTelemetry += @{
            Label = "Telemetry observation $index — 用于验证中英文长标签可以完整换行而不裁切"
            Value = "Synthetic value $index with a deliberately long bilingual reading — 合成读数 $index 保持完整"
            Detail = (("This supporting detail remains visible after wrapping so no evidence disappears. " * 2) + "DETAIL-$index-尾部")
            Tone = if ($index % 2 -eq 0) { "neutral" } else { "warning" }
        }
    }
    $longDecisions = @()
    for ($index = 0; $index -lt 3; $index++) {
        $longDecisions += @{
            Title = "Decision $index — 保留完整条件与恢复路径"
            Text = (("This is a long decision paragraph that must remain readable when it wraps across several lines. " * 4) + "DECISION-$index-中文尾部")
            Tone = if ($index -eq 0) { "positive" } elseif ($index -eq 1) { "neutral" } else { "warning" }
        }
    }
    $longLimitations = @()
    for ($index = 0; $index -lt 6; $index++) {
        $longLimitations += (("Limitation $index — 这是一条较长的限制说明，必须完整保留到最后一个标识。 " * 2) + "LIMIT-$index-终点")
    }
    $longSources = @()
    for ($index = 0; $index -lt 6; $index++) {
        $longSources += ("source-$index-很长的合成来源名称-" + ("segment-" * 8) + "SOURCE-$index-END")
    }
    $maximalDocument = @{
        SchemaVersion = "1.1"
        Title = "Long bilingual conclusion title — 用于检查标题与裁决区域不会相互覆盖并完整保留尾部"
        Subtitle = (("Long subtitle explaining the synthetic scope and evidence boundary. " * 4) + "SUBTITLE-中文尾部")
        Verdict = @{ Label = "Evidence for review only — 仍需外部交叉审核"; Tone = "warning" }
        Context = @(
            for ($index = 0; $index -lt 6; $index++) {
                @{
                    Label = "Context fixture $index — 长标签"
                    Value = (("Synthetic context value $index remains complete. " * 2) + "CONTEXT-$index-中文尾部")
                }
            }
        )
        Metrics = $metricDefinitions
        Telemetry = $longTelemetry
        Decisions = $longDecisions
        Limitations = $longLimitations
        Sources = $longSources
    }
    $noSafetyResult = Invoke-ConclusionRenderer -Name "maximal-no-safety" -Document $maximalDocument
    $noSafetyXml = $noSafetyResult.Xml
    $noSafetyHeight = [double]$noSafetyXml.svg.height
    $titleNodes = Get-RoleNodes -Svg $noSafetyXml -Role "title"
    $subtitleNodes = Get-RoleNodes -Svg $noSafetyXml -Role "subtitle"
    $lastTitleY = [double](
        ($titleNodes | ForEach-Object { [double]$_.GetAttribute("y") } |
            Measure-Object -Maximum).Maximum
    )
    $firstSubtitleY = [double](
        ($subtitleNodes | ForEach-Object { [double]$_.GetAttribute("y") } |
            Measure-Object -Minimum).Minimum
    )
    Assert-True (
        $firstSubtitleY - $lastTitleY -gt 24
    ) "A wrapped title collides with the subtitle."
    Assert-True (
        @($titleNodes | Where-Object { $_.InnerText -in @("e", "exampl") }).Count -eq 0
    ) "English title words were split at an arbitrary character."
    $noSafetySourceNodes = Get-RoleNodes -Svg $noSafetyXml -Role "source"
    $noSafetyLimitNodes = Get-RoleNodes -Svg $noSafetyXml -Role "limitation"
    $noSafetySourceContent = Get-CompactContent (($noSafetySourceNodes | ForEach-Object InnerText) -join " ")
    $noSafetyLimitContent = Get-CompactContent (($noSafetyLimitNodes | ForEach-Object InnerText) -join " ")
    Assert-True (
        $noSafetySourceContent -eq (Get-CompactContent ($longSources -join " | "))
    ) "Long sources were clipped, reordered, or changed when no safety notice was present."
    Assert-True (
        $noSafetyLimitContent -eq (Get-CompactContent (($longLimitations | ForEach-Object { "- $_" }) -join " "))
    ) "Long limitations were clipped, reordered, or changed."
    $noSafetyContent = Get-CompactContent (($noSafetyXml.SelectNodes("//*[local-name()='text']") |
        ForEach-Object InnerText) -join " ")
    Assert-True (
        $noSafetyContent.Contains((Get-CompactContent "SUBTITLE-中文尾部"))
    ) "Long subtitle content did not survive wrapping."
    for ($index = 0; $index -lt 6; $index++) {
        Assert-True (
            $noSafetyContent.Contains((Get-CompactContent "DETAIL-$index-尾部"))
        ) "Long telemetry detail $index was clipped."
        Assert-True (
            $noSafetyContent.Contains((Get-CompactContent "SOURCE-$index-END"))
        ) "Long source $index was clipped."
        Assert-True (
            $noSafetyContent.Contains((Get-CompactContent "LIMIT-$index-终点"))
        ) "Long limitation $index was clipped."
    }
    for ($index = 0; $index -lt 3; $index++) {
        Assert-True (
            $noSafetyContent.Contains((Get-CompactContent "DECISION-$index-中文尾部"))
        ) "Long decision $index was clipped."
    }
    Assert-True (
        $noSafetyHeight -gt ([double](
            ($noSafetySourceNodes | ForEach-Object { [double]$_.GetAttribute("y") } |
                Measure-Object -Maximum).Maximum
        ))
    ) "Dynamic SVG height did not include the final source line."
    Assert-True (
        (Get-RoleNodes -Svg $noSafetyXml -Role "safety").Count -eq 0
    ) "An absent safety notice produced empty safety text."

    $maximalDocument["SafetyNotice"] = (
        ("参数仅供参考，请以安全为第一要务。" * 6) +
        ("For reference only - put safety first. This long safety notice remains complete after wrapping. " * 4) +
        "SAFETY-END-安全提示终点"
    )
    $safetyResult = Invoke-ConclusionRenderer -Name "maximal-with-safety" -Document $maximalDocument
    $safetyXml = $safetyResult.Xml
    $sourceNodes = Get-RoleNodes -Svg $safetyXml -Role "source"
    $safetyNodes = Get-RoleNodes -Svg $safetyXml -Role "safety"
    $lastSourceY = [double](
        ($sourceNodes | ForEach-Object { [double]$_.GetAttribute("y") } |
            Measure-Object -Maximum).Maximum
    )
    $firstSafetyY = [double](
        ($safetyNodes | ForEach-Object { [double]$_.GetAttribute("y") } |
            Measure-Object -Minimum).Minimum
    )
    Assert-True ($lastSourceY + 20 -lt $firstSafetyY) "Sources and safety notice still overlap or share a baseline."
    Assert-True (
        (Get-CompactContent (($safetyNodes | ForEach-Object InnerText) -join " ")) -eq
            (Get-CompactContent $maximalDocument["SafetyNotice"])
    ) "Long bilingual safety notice was clipped or changed."
    Assert-True (
        [double]$safetyXml.svg.height -gt $noSafetyHeight
    ) "Adding a long safety notice did not increase the layout height."
    Assert-True (
        (Get-RoleNodes -Svg $safetyXml -Role "source").Count -gt 0
    ) "Sources disappeared when the safety notice was present."

    $changes = Get-RoleNodes -Svg $safetyXml -Role "metric-change"
    $changeByIndex = @{}
    foreach ($node in $changes) {
        $index = [int]$node.GetAttribute("data-index")
        if (-not $changeByIndex.ContainsKey($index)) {
            $changeByIndex[$index] = @()
        }
        $changeByIndex[$index] += [string]$node.InnerText
    }
    $minus = [string][char]0x2212
    $expectedChanges = @(
        ("$minus" + "10.0 °C"),
        ("$minus" + "1.0 °C"),
        "+10.00%",
        "+2.00%",
        "+3.00 pp",
        ("$minus" + "5.0 W"),
        "+50.0 MHz",
        ("$minus" + "4.50%")
    )
    for ($index = 0; $index -lt $expectedChanges.Count; $index++) {
        Assert-True (
            (($changeByIndex[$index] -join " ") -eq $expectedChanges[$index])
        ) "Metric $index used the wrong absolute, relative, or percentage-point display."
    }

    $bars = @($safetyXml.SelectNodes("//*[local-name()='rect' and @data-role='change-bar']"))
    $barByIndex = @{}
    foreach ($bar in $bars) {
        $index = [int]$bar.GetAttribute("data-index")
        $barByIndex[$index] = $bar
        $barRight = [double]$bar.GetAttribute("x") + [double]$bar.GetAttribute("width")
        Assert-True ($barRight -le 700.001) "A positive change bar entered the reserved value column."
    }
    foreach ($node in $changes) {
        Assert-True (
            $node.GetAttribute("text-anchor") -eq "end" -and
            [double]$node.GetAttribute("x") -eq 952
        ) "A change value was not kept inside the right-aligned reserved column."
    }
    $expectedWidths = @(280.0, 28.0, 280.0, 56.0, 280.0, 280.0, 280.0, 126.0)
    for ($index = 0; $index -lt $expectedWidths.Count; $index++) {
        Assert-True (
            [Math]::Abs([double]$barByIndex[$index].GetAttribute("width") - $expectedWidths[$index]) -lt 0.01
        ) "Metric $index did not use an independent scale for its change kind and unit."
    }
    Assert-True (
        $barByIndex[4].GetAttribute("data-scale-group") -eq "percentage-point" -and
        $barByIndex[0].GetAttribute("data-scale-group") -eq "absolute:degc" -and
        $barByIndex[2].GetAttribute("data-scale-group") -eq "relative"
    ) "Change bars were not grouped by semantic kind and unit."

    $relativeTemperature = @{
        SchemaVersion = "1.1"
        Title = "Invalid temperature semantics"
        Verdict = @{ Label = "Rejected"; Tone = "negative" }
        Metrics = @(
            @{
                Label = "GPU temperature"
                Unit = "°C"
                Baseline = 80
                Candidate = 70
                Change = @{ Kind = "relative"; Value = -12.5 }
                Tone = "neutral"
            }
        )
        Decisions = @(
            @{ Title = "Reject"; Text = "Do not compare Celsius by ratio."; Tone = "negative" }
        )
    }
    $relativeTemperaturePath = Join-Path $tempRoot "relative-temperature.json"
    $relativeTemperatureSvg = Join-Path $tempRoot "relative-temperature.svg"
    $relativeTemperature |
        ConvertTo-Json -Depth 12 |
        Set-Content -LiteralPath $relativeTemperaturePath -Encoding UTF8
    try {
        $ErrorActionPreference = "Continue"
        $relativeTemperatureMessage = (
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $resolvedRenderer `
                -InputPath $relativeTemperaturePath `
                -OutputPath $relativeTemperatureSvg 2>&1 | Out-String
        )
        $relativeTemperatureExit = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = "Stop"
    }
    Assert-True (
        $relativeTemperatureExit -eq 2 -and
        $relativeTemperatureMessage -match "must use Change.Kind 'absolute'"
    ) "Schema 1.1 accepted a relative Celsius change."

    $zeroRelativeDocument = New-SingleMetricConclusion -SchemaVersion "1.1" -Metric @{
        Label = "Synthetic score"
        Baseline = 0
        Candidate = 25
        Change = @{ Kind = "relative"; Value = 123.45 }
        Tone = "positive"
    }
    $zeroRelative = Invoke-ConclusionRejection -Name "zero-relative-v11" -Document $zeroRelativeDocument
    Assert-True (
        $zeroRelative.ExitCode -eq 2 -and
        -not $zeroRelative.OutputCreated -and
        $zeroRelative.Message -match "undefined relative change because Baseline is zero"
    ) "Schema 1.1 accepted an arbitrary relative percentage against a zero baseline."

    $zeroLegacyDocument = New-SingleMetricConclusion -SchemaVersion "1.0" -Metric @{
        Label = "Synthetic score"
        Baseline = 0
        Candidate = 25
        DeltaPercent = 99
        Tone = "positive"
    }
    $zeroLegacy = Invoke-ConclusionRejection -Name "zero-relative-v10" -Document $zeroLegacyDocument
    Assert-True (
        $zeroLegacy.ExitCode -eq 2 -and
        -not $zeroLegacy.OutputCreated -and
        $zeroLegacy.Message -match "Legacy metric.*Baseline is zero"
    ) "Schema 1.0 accepted DeltaPercent against an explicitly zero baseline."

    $zeroLegacyImplicit = Invoke-ConclusionRenderer -Name "zero-baseline-values-only-v10" -Document (
        New-SingleMetricConclusion -SchemaVersion "1.0" -Metric @{
            Label = "Synthetic score"
            Baseline = 0
            Candidate = 25
            Tone = "neutral"
        }
    )
    Assert-True (
        @(Get-BarNodes $zeroLegacyImplicit.Xml).Count -eq 0 -and
        @(Get-RoleNodes -Svg $zeroLegacyImplicit.Xml -Role "metric-change").Count -eq 0 -and
        (Get-CompactContent (($zeroLegacyImplicit.Xml.SelectNodes("//*[local-name()='text']") |
            ForEach-Object InnerText) -join " ")).Contains("baseline0→candidate25")
    ) "Legacy zero-baseline values were not preserved as raw-only evidence."

    $declaredStates = Invoke-ConclusionRenderer -Name "declared-change-states" -Document @{
        SchemaVersion = "1.1"
        Title = "Explicit change states"
        Verdict = @{ Label = "Review"; Tone = "neutral" }
        Metrics = @(
            @{
                Label = "Clock values only"
                Unit = "MHz"
                Baseline = 1800
                Candidate = 1900
                Change = @{ Kind = "none" }
                Tone = "neutral"
            },
            @{
                Label = "Omitted Change remains raw-only"
                Unit = "W"
                Baseline = 100
                Candidate = 90
                Tone = "neutral"
            },
            @{
                Label = "Zero-baseline relative change unavailable"
                Baseline = 0
                Candidate = 25
                Change = @{
                    Kind = "unavailable"
                    Reason = "Baseline is zero; relative change is undefined."
                }
                Tone = "neutral"
            }
        )
        Decisions = @(
            @{ Title = "Review"; Text = "Keep unavailable changes unquantified."; Tone = "neutral" }
        )
    }
    $declaredChanges = Get-RoleNodes -Svg $declaredStates.Xml -Role "metric-change"
    $unavailableNodes = @(
        $declaredChanges |
            Where-Object { $_.GetAttribute("data-index") -eq "2" }
    )
    Assert-True (
        @(Get-BarNodes $declaredStates.Xml).Count -eq 0
    ) "Raw-only or unavailable metrics received a change bar."
    Assert-True (
        @($declaredChanges | Where-Object { $_.GetAttribute("data-index") -ne "2" }).Count -eq 0
    ) "Raw-only metrics received a synthetic change value."
    Assert-True (
        $unavailableNodes.Count -gt 0 -and
        @($unavailableNodes | Where-Object {
            $_.GetAttribute("data-change-state") -ne "unavailable"
        }).Count -eq 0 -and
        (Get-CompactContent (($unavailableNodes | ForEach-Object InnerText) -join " ")).Contains("changeunavailable")
    ) "An explicit unavailable change was dropped or rendered as a numeric change."

    $relativePercentDocument = New-SingleMetricConclusion -SchemaVersion "1.1" -Metric @{
        Label = "Utilization relative change"
        Unit = "%"
        Baseline = 50
        Candidate = 55
        Change = @{ Kind = "relative"; Value = 10 }
        Tone = "positive"
    }
    $relativePercent = Invoke-ConclusionRenderer -Name "relative-percent-unit" -Document $relativePercentDocument
    $relativePercentChanges = @(Get-RoleNodes -Svg $relativePercent.Xml -Role "metric-change")
    Assert-True (
        $relativePercentChanges.Count -eq 1 -and
        (Get-CompactContent (($relativePercentChanges | ForEach-Object InnerText) -join " ")) -eq "+10.00%" -and
        @(Get-BarNodes $relativePercent.Xml).Count -eq 1
    ) "A relative change of a percentage-valued metric was rejected or confused with percentage points."

    $invalidUnitCases = @(
        @{
            Name = "absolute-percent-unit"
            Message = "must use Change.Kind 'percentage-point'"
            Metric = @{
                Label = "Utilization"
                Unit = "%"
                Baseline = 40
                Candidate = 45
                Change = @{ Kind = "absolute"; Value = 5 }
                Tone = "neutral"
            }
        },
        @{
            Name = "percentage-point-power"
            Message = "Unit is not a percentage"
            Metric = @{
                Label = "Power"
                Unit = "W"
                Baseline = 100
                Candidate = 105
                Change = @{ Kind = "percentage-point"; Value = 5 }
                Tone = "neutral"
            }
        },
        @{
            Name = "percentage-point-without-unit"
            Message = "Unit is not a percentage"
            Metric = @{
                Label = "Dimensionless score"
                Baseline = 40
                Candidate = 45
                Change = @{ Kind = "percentage-point"; Value = 5 }
                Tone = "neutral"
            }
        },
        @{
            Name = "absolute-without-unit"
            Message = "requires Unit for an absolute Change"
            Metric = @{
                Label = "Clock"
                Baseline = 1800
                Candidate = 1900
                Change = @{ Kind = "absolute"; Value = 100 }
                Tone = "neutral"
            }
        }
    )
    foreach ($case in $invalidUnitCases) {
        $rejection = Invoke-ConclusionRejection -Name $case.Name -Document (
            New-SingleMetricConclusion -SchemaVersion "1.1" -Metric $case.Metric
        )
        $normalizedMessage = ([string]$rejection.Message -replace "\s+", "")
        Assert-True (
            $rejection.ExitCode -eq 2 -and
            -not $rejection.OutputCreated -and
            $normalizedMessage.Contains(([string]$case.Message -replace "\s+", ""))
        ) "Invalid change kind/unit case '$($case.Name)' was accepted."
    }

    $noneWithValue = Invoke-ConclusionRejection -Name "none-with-value" -Document (
        New-SingleMetricConclusion -SchemaVersion "1.1" -Metric @{
            Label = "Clock values only"
            Unit = "MHz"
            Change = @{ Kind = "none"; Value = 10 }
            Tone = "neutral"
        }
    )
    Assert-True (
        $noneWithValue.ExitCode -eq 2 -and
        $noneWithValue.Message -match "cannot include Value"
    ) "A raw-only metric accepted a numeric Change.Value."

    $unavailableWithValue = Invoke-ConclusionRejection -Name "unavailable-with-value" -Document (
        New-SingleMetricConclusion -SchemaVersion "1.1" -Metric @{
            Label = "Zero-baseline score"
            Baseline = 0
            Candidate = 25
            Change = @{ Kind = "unavailable"; Value = 12; Reason = "Undefined relative change." }
            Tone = "neutral"
        }
    )
    Assert-True (
        $unavailableWithValue.ExitCode -eq 2 -and
        $unavailableWithValue.Message -match "cannot include Value"
    ) "An unavailable change accepted a numeric Change.Value."

    if ($failures.Count -gt 0) {
        Write-Host "Tuning conclusion regression: FAIL" -ForegroundColor Red
        foreach ($failure in $failures) {
            Write-Host "- $failure" -ForegroundColor Red
        }
        exit 1
    }
    Write-Host "Tuning conclusion regression: PASS" -ForegroundColor Green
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
