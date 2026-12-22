[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$InputPath,

    [Parameter(Mandatory = $true, Position = 1)]
    [string]$OutputPath
)

$ErrorActionPreference = "Stop"
$invariant = [System.Globalization.CultureInfo]::InvariantCulture
$pathSafetyHelper = Join-Path $PSScriptRoot "local-path-safety.ps1"
if (-not (Test-Path -LiteralPath $pathSafetyHelper -PathType Leaf)) {
    throw "Local path safety helper is missing: $pathSafetyHelper"
}
. $pathSafetyHelper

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

function ConvertTo-CleanText {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) {
        return ""
    }
    return (([string]$Value -replace "[\p{Cc}\p{Cf}]", " ") -replace "\s+", " ").Trim()
}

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

function Get-RequiredText {
    param(
        [AllowNull()][object]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        [int]$MaximumLength = 500
    )
    $value = ConvertTo-CleanText (Get-PropertyValue -Object $Object -Name $Name -Default "")
    if ([string]::IsNullOrWhiteSpace($value)) {
        throw "Conclusion input is missing required text '$Name'."
    }
    if ($value.Length -gt $MaximumLength) {
        throw "Conclusion text '$Name' exceeds $MaximumLength characters."
    }
    return $value
}

function Get-Array {
    param(
        [AllowNull()][object]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        [int]$Maximum = 12
    )
    $value = Get-PropertyValue -Object $Object -Name $Name -Default @()
    if ($null -eq $value) {
        return @()
    }
    $items = @($value)
    if ($items.Count -gt $Maximum) {
        throw "Conclusion array '$Name' exceeds the supported maximum of $Maximum."
    }
    return $items
}

function Get-ToneColor {
    param([string]$Tone)
    switch ($Tone.ToLowerInvariant()) {
        "positive" { return "#78d5a3" }
        "negative" { return "#ef7c84" }
        "warning" { return "#e8b269" }
        "caution" { return "#e8b269" }
        "neutral" { return "#8da8ff" }
        default { return "#8da8ff" }
    }
}

function ConvertTo-FiniteNumber {
    param(
        [AllowNull()][object]$Value,
        [Parameter(Mandatory = $true)][string]$Description
    )
    $parsed = 0.0
    if (
        $null -eq $Value -or
        -not [double]::TryParse(
            [string]$Value,
            [System.Globalization.NumberStyles]::Float,
            $invariant,
            [ref]$parsed
        ) -or
        [double]::IsNaN($parsed) -or
        [double]::IsInfinity($parsed)
    ) {
        throw "$Description must be a finite number."
    }
    return [double]$parsed
}

function ConvertTo-UnitKey {
    param([AllowNull()][object]$Unit)
    $key = (ConvertTo-CleanText $Unit).ToLowerInvariant()
    $key = $key -replace "\s+", ""
    $key = $key -replace [char]0x00B0, "deg"
    $key = $key -replace [char]0x2103, "degc"
    if ($key -match '^(?:degc|c|celsius)$') {
        return "degc"
    }
    return $key
}

function Test-CelsiusMetric {
    param([string]$Unit, [string]$Label)
    if ((ConvertTo-UnitKey $Unit) -eq "degc") {
        return $true
    }
    return (
        $Label -match (
            '(?i)(?:' + [char]0x00B0 + '\s*c|celsius|' + [char]0x2103 +
            '|temperature|\btemp\b|\u6e29\u5ea6|\u7ed3\u6e29|\u6444\u6c0f)'
        )
    )
}

function Test-PercentageUnit {
    param([AllowNull()][object]$Unit)
    $key = (ConvertTo-CleanText $Unit).ToLowerInvariant()
    return $key -in @("%", "percent", "percentage")
}

function Get-CanonicalUnitKey {
    param([string]$Unit)
    $key = ConvertTo-UnitKey $Unit
    if ([string]::IsNullOrWhiteSpace($key)) {
        return (ConvertTo-CleanText $Unit).ToLowerInvariant()
    }
    return $key
}

function Get-TemperatureUnitFromLabel {
    param([string]$Label, [string]$Unit)
    $cleanUnit = ConvertTo-CleanText $Unit
    if (-not [string]::IsNullOrWhiteSpace($cleanUnit)) {
        return $cleanUnit
    }
    if ($Label.Contains(([string][char]0x2103))) {
        return [string][char]0x2103
    }
    return ([string][char]0x00B0) + "C"
}

function Get-SignedNumber {
    param(
        [double]$Value,
        [int]$Decimals
    )
    if ([Math]::Abs($Value) -lt [Math]::Pow(10, -$Decimals) / 2) {
        $Value = 0.0
    }
    $format = if ($Decimals -gt 0) {
        "0." + ("0" * $Decimals)
    }
    else {
        "0"
    }
    $text = $Value.ToString($format, $invariant)
    $minus = [string][char]0x2212
    $plus = [string][char]0x002B
    if ($Value -lt 0) {
        return $minus + $text.Substring(1)
    }
    if ($Value -gt 0) {
        return $plus + $text
    }
    return $text
}

function Format-AbsoluteNumber {
    param([double]$Value)
    if ([Math]::Abs($Value) -lt 0.0005) {
        $Value = 0.0
    }
    return $Value.ToString("0.###", $invariant)
}

function Format-ChangeText {
    param(
        [string]$Kind,
        [double]$Value,
        [string]$Unit
    )
    switch ($Kind) {
        "relative" { return (Get-SignedNumber -Value $Value -Decimals 2) + "%" }
        "percentage-point" { return (Get-SignedNumber -Value $Value -Decimals 2) + " pp" }
        "absolute" {
            $number = Get-SignedNumber -Value $Value -Decimals 3
            if ($number.Contains(".")) {
                $number = $number.TrimEnd("0").TrimEnd(".")
            }
            if (-not $number.Contains(".")) {
                $number += ".0"
            }
            return "$number $Unit"
        }
        default { return "" }
    }
}

function Get-TextUnits {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) {
        return 0.0
    }
    $units = 0.0
    $enumerator = [System.Globalization.StringInfo]::GetTextElementEnumerator($Text)
    while ($enumerator.MoveNext()) {
        $element = [string]$enumerator.GetTextElement()
        $codePoint = [char]::ConvertToUtf32($element, 0)
        if (
            ($codePoint -ge 0x1100 -and $codePoint -le 0x115F) -or
            ($codePoint -ge 0x2E80 -and $codePoint -le 0xA4CF) -or
            ($codePoint -ge 0xAC00 -and $codePoint -le 0xD7A3) -or
            ($codePoint -ge 0xF900 -and $codePoint -le 0xFAFF) -or
            ($codePoint -ge 0xFE10 -and $codePoint -le 0xFE6F) -or
            ($codePoint -ge 0xFF00 -and $codePoint -le 0xFF60) -or
            ($codePoint -ge 0x1F300)
        ) {
            $units += 1.0
        }
        elseif ($element -eq " ") {
            $units += 0.32
        }
        elseif ($element -match '^[ilI1.,:;''!|]$') {
            $units += 0.3
        }
        elseif ($element -match '^[MW@#%&]$') {
            $units += 0.82
        }
        else {
            $units += 0.62
        }
    }
    return $units
}

function Test-WideTextElement {
    param([string]$Element)
    $codePoint = [char]::ConvertToUtf32($Element, 0)
    return (
        ($codePoint -ge 0x1100 -and $codePoint -le 0x115F) -or
        ($codePoint -ge 0x2E80 -and $codePoint -le 0xA4CF) -or
        ($codePoint -ge 0xAC00 -and $codePoint -le 0xD7A3) -or
        ($codePoint -ge 0xF900 -and $codePoint -le 0xFAFF) -or
        ($codePoint -ge 0xFE10 -and $codePoint -le 0xFE6F) -or
        ($codePoint -ge 0xFF00 -and $codePoint -le 0xFF60) -or
        ($codePoint -ge 0x1F300)
    )
}

function Get-WrappedLines {
    param(
        [AllowNull()][string]$Text,
        [double]$FontSize,
        [double]$MaximumWidth
    )
    $clean = ConvertTo-CleanText $Text
    if ([string]::IsNullOrEmpty($clean)) {
        return @()
    }

    # Keep Latin words together. CJK text has no spaces, so each wide text
    # element is its own break opportunity. A token wider than the whole line
    # still falls back to element-level splitting so no content is clipped.
    $tokens = New-Object System.Collections.Generic.List[object]
    $word = ""
    $pendingSpace = $false
    $tokenEnumerator = [System.Globalization.StringInfo]::GetTextElementEnumerator($clean)
    while ($tokenEnumerator.MoveNext()) {
        $element = [string]$tokenEnumerator.GetTextElement()
        if ($element -match '^\s+$') {
            if ($word.Length -gt 0) {
                $tokens.Add([pscustomobject]@{
                    Text = $word
                    SpaceBefore = $pendingSpace
                }) | Out-Null
                $word = ""
                $pendingSpace = $false
            }
            $pendingSpace = $tokens.Count -gt 0
        }
        elseif (Test-WideTextElement $element) {
            if ($word.Length -gt 0) {
                $tokens.Add([pscustomobject]@{
                    Text = $word
                    SpaceBefore = $pendingSpace
                }) | Out-Null
                $word = ""
                $pendingSpace = $false
            }
            $tokens.Add([pscustomobject]@{
                Text = $element
                SpaceBefore = $pendingSpace
            }) | Out-Null
            $pendingSpace = $false
        }
        else {
            $word += $element
        }
    }
    if ($word.Length -gt 0) {
        $tokens.Add([pscustomobject]@{
            Text = $word
            SpaceBefore = $pendingSpace
        }) | Out-Null
    }
    $mergedTokens = New-Object System.Collections.Generic.List[object]
    foreach ($token in $tokens) {
        if (
            $mergedTokens.Count -gt 0 -and
            $token.SpaceBefore -and
            $mergedTokens[$mergedTokens.Count - 1].Text -match '[0-9]$' -and
            $token.Text -match '^(?:%|pp|\u00B0[CF]|\u2103|[A-Za-z\u00B5\u03BC]+(?:/[A-Za-z]+)?)$'
        ) {
            $mergedTokens[$mergedTokens.Count - 1].Text += " " + $token.Text
        }
        else {
            $mergedTokens.Add($token) | Out-Null
        }
    }
    $tokens = $mergedTokens

    $lines = New-Object System.Collections.Generic.List[string]
    $line = ""
    foreach ($token in $tokens) {
        $tokenText = [string]$token.Text
        $separator = if ($line.Length -gt 0 -and $token.SpaceBefore) { " " } else { "" }
        $candidate = $line + $separator + $tokenText
        if ((Get-TextUnits $candidate) * $FontSize -le $MaximumWidth) {
            $line = $candidate
        }
        elseif ((Get-TextUnits $tokenText) * $FontSize -le $MaximumWidth) {
            if ($line.Length -gt 0) {
                $lines.Add($line) | Out-Null
            }
            $line = $tokenText
        }
        else {
            if ($line.Length -gt 0) {
                $lines.Add($line) | Out-Null
                $line = ""
            }
            $tokenEnumerator = [System.Globalization.StringInfo]::GetTextElementEnumerator($tokenText)
            while ($tokenEnumerator.MoveNext()) {
                $element = [string]$tokenEnumerator.GetTextElement()
                $candidate = $line + $element
                if (
                    $line.Length -gt 0 -and
                    (Get-TextUnits $candidate) * $FontSize -gt $MaximumWidth
                ) {
                    $lines.Add($line) | Out-Null
                    $line = $element
                }
                else {
                    $line = $candidate
                }
            }
        }
    }
    if ($line.Length -gt 0) {
        $lines.Add($line) | Out-Null
    }
    return [string[]]$lines.ToArray()
}

function Add-SvgTextLines {
    param(
        [Parameter(Mandatory = $true)][System.Text.StringBuilder]$Builder,
        [string[]]$Lines,
        [double]$X,
        [double]$FirstY,
        [double]$LineHeight,
        [double]$FontSize,
        [string]$Fill,
        [string]$Weight = "",
        [string]$Anchor = "start",
        [string]$Role = "",
        [string]$Index = "",
        [string]$ChangeState = ""
    )
    $y = $FirstY
    foreach ($line in @($Lines)) {
        $anchorMarkup = if ($Anchor -ne "start") {
            " text-anchor=`"$Anchor`""
        }
        else {
            ""
        }
        $weightMarkup = if (-not [string]::IsNullOrWhiteSpace($Weight)) {
            " font-weight=`"$Weight`""
        }
        else {
            ""
        }
        $roleMarkup = if (-not [string]::IsNullOrWhiteSpace($Role)) {
            " data-role=`"$Role`""
        }
        else {
            ""
        }
        $indexMarkup = if (-not [string]::IsNullOrWhiteSpace($Index)) {
            " data-index=`"$Index`""
        }
        else {
            ""
        }
        $stateMarkup = if (-not [string]::IsNullOrWhiteSpace($ChangeState)) {
            " data-change-state=`"$ChangeState`""
        }
        else {
            ""
        }
        [void]$Builder.AppendLine(
            "    <text$roleMarkup$indexMarkup$stateMarkup x=`"$($X.ToString('0.###', $invariant))`" y=`"$($y.ToString('0.###', $invariant))`"$anchorMarkup font-size=`"$FontSize`"$weightMarkup fill=`"$Fill`">$(ConvertTo-SvgText $line)</text>"
        )
        $y += $LineHeight
    }
}

function Add-SvgRect {
    param(
        [Parameter(Mandatory = $true)][System.Text.StringBuilder]$Builder,
        [double]$X,
        [double]$Y,
        [double]$Width,
        [double]$Height,
        [double]$Radius,
        [string]$Fill,
        [string]$Stroke = "",
        [string]$Opacity = "",
        [string]$Role = "",
        [string]$Index = "",
        [string]$ScaleGroup = ""
    )
    $strokeMarkup = if (-not [string]::IsNullOrWhiteSpace($Stroke)) {
        " stroke=`"$Stroke`""
    }
    else {
        ""
    }
    $opacityMarkup = if (-not [string]::IsNullOrWhiteSpace($Opacity)) {
        " opacity=`"$Opacity`""
    }
    else {
        ""
    }
    $roleMarkup = if (-not [string]::IsNullOrWhiteSpace($Role)) {
        " data-role=`"$Role`""
    }
    else {
        ""
    }
    $indexMarkup = if (-not [string]::IsNullOrWhiteSpace($Index)) {
        " data-index=`"$Index`""
    }
    else {
        ""
    }
    $groupMarkup = if (-not [string]::IsNullOrWhiteSpace($ScaleGroup)) {
        " data-scale-group=`"$(ConvertTo-SvgText $ScaleGroup)`""
    }
    else {
        ""
    }
    [void]$Builder.AppendLine(
        "    <rect$roleMarkup$indexMarkup$groupMarkup x=`"$($X.ToString('0.###', $invariant))`" y=`"$($Y.ToString('0.###', $invariant))`" width=`"$($Width.ToString('0.###', $invariant))`" height=`"$($Height.ToString('0.###', $invariant))`" rx=`"$($Radius.ToString('0.###', $invariant))`" fill=`"$Fill`"$strokeMarkup$opacityMarkup/>"
    )
}

try {
    $resolvedInput = Assert-LocalReadFilePath -Path $InputPath
    $resolvedOutput = Resolve-LocalOutputFilePath -Path $OutputPath
}
catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 2
}

if ([IO.Path]::GetExtension($resolvedOutput) -ne ".svg") {
    [Console]::Error.WriteLine("Only SVG output is supported.")
    exit 2
}

try {
    $document = Get-Content -Raw -LiteralPath $resolvedInput -Encoding UTF8 | ConvertFrom-Json
}
catch {
    [Console]::Error.WriteLine("Conclusion JSON is invalid: $($_.Exception.Message)")
    exit 2
}

try {
    $schemaVersion = [string](Get-PropertyValue -Object $document -Name "SchemaVersion" -Default "")
    if ($schemaVersion -notin @("1.0", "1.1")) {
        throw "SchemaVersion must be '1.0' (legacy compatibility) or '1.1'."
    }
    $title = Get-RequiredText -Object $document -Name "Title" -MaximumLength 140
    $subtitle = ConvertTo-CleanText (Get-PropertyValue -Object $document -Name "Subtitle" -Default "")
    if ($subtitle.Length -gt 500) {
        throw "Conclusion text 'Subtitle' exceeds 500 characters."
    }
    $verdict = Get-PropertyValue -Object $document -Name "Verdict"
    if ($null -eq $verdict) {
        throw "Verdict is required."
    }
    $verdictLabel = Get-RequiredText -Object $verdict -Name "Label" -MaximumLength 100
    $verdictTone = [string](Get-PropertyValue -Object $verdict -Name "Tone" -Default "neutral")
    $verdictColor = Get-ToneColor -Tone $verdictTone

    $contextItems = @(Get-Array -Object $document -Name "Context" -Maximum 6)
    $metricItems = @(Get-Array -Object $document -Name "Metrics" -Maximum 8)
    $telemetryItems = @(Get-Array -Object $document -Name "Telemetry" -Maximum 6)
    $decisionItems = @(Get-Array -Object $document -Name "Decisions" -Maximum 3)
    $limitationItems = @(Get-Array -Object $document -Name "Limitations" -Maximum 6)
    $sourceItems = @(Get-Array -Object $document -Name "Sources" -Maximum 6)
    if ($metricItems.Count -eq 0) {
        throw "At least one metric is required."
    }
    if ($decisionItems.Count -eq 0) {
        throw "At least one decision is required."
    }
    if ($schemaVersion -eq "1.0" -and $decisionItems.Count -gt 3) {
        throw "Legacy conclusion input supports at most three decisions."
    }

    $contextModels = @()
    foreach ($item in $contextItems) {
        $contextModels += [pscustomobject]@{
            Label = Get-RequiredText -Object $item -Name "Label" -MaximumLength 60
            Value = Get-RequiredText -Object $item -Name "Value" -MaximumLength 160
        }
    }

    $metricModels = @()
    for ($metricIndex = 0; $metricIndex -lt $metricItems.Count; $metricIndex++) {
        $metric = $metricItems[$metricIndex]
        $label = Get-RequiredText -Object $metric -Name "Label" -MaximumLength 100
        $unit = ConvertTo-CleanText (Get-PropertyValue -Object $metric -Name "Unit" -Default "")
        $tone = [string](Get-PropertyValue -Object $metric -Name "Tone" -Default "neutral")
        $valueText = ConvertTo-CleanText (Get-PropertyValue -Object $metric -Name "Value" -Default "")
        $baselineRaw = Get-PropertyValue -Object $metric -Name "Baseline" -Default $null
        $candidateRaw = Get-PropertyValue -Object $metric -Name "Candidate" -Default $null
        $baseline = if ($null -ne $baselineRaw) {
            ConvertTo-FiniteNumber $baselineRaw "Metric '$label' Baseline"
        }
        else {
            $null
        }
        $candidate = if ($null -ne $candidateRaw) {
            ConvertTo-FiniteNumber $candidateRaw "Metric '$label' Candidate"
        }
        else {
            $null
        }
        $isCelsius = Test-CelsiusMetric -Unit $unit -Label $label
        $changeState = "none"
        $changeKind = ""
        $changeValue = $null
        $changeReason = ""

        if ($schemaVersion -eq "1.0") {
            $legacyDeltaRaw = Get-PropertyValue -Object $metric -Name "DeltaPercent" -Default $null
            $legacyDelta = if ($null -ne $legacyDeltaRaw) {
                ConvertTo-FiniteNumber $legacyDeltaRaw "Metric '$label' DeltaPercent"
            }
            else {
                $null
            }
            if ($isCelsius) {
                if ($null -ne $baseline -and $null -ne $candidate) {
                    $changeState = "available"
                    $changeKind = "absolute"
                    $changeValue = $candidate - $baseline
                }
                elseif ($null -ne $legacyDelta) {
                    throw "Legacy temperature metric '$label' cannot be rendered as a relative percentage without Baseline and Candidate values; use SchemaVersion '1.1' with an absolute Change."
                }
            }
            elseif ($null -ne $legacyDelta) {
                if ($null -ne $baseline -and $baseline -eq 0) {
                    throw "Legacy metric '$label' cannot use DeltaPercent when Baseline is zero; relative change is undefined."
                }
                $changeState = "available"
                $changeKind = "relative"
                $changeValue = $legacyDelta
            }
            elseif (
                $null -ne $baseline -and
                $null -ne $candidate -and
                $baseline -ne 0
            ) {
                $changeState = "available"
                $changeKind = "relative"
                $changeValue = (($candidate / $baseline) - 1) * 100
            }
        }
        else {
            if ($null -ne (Get-PropertyValue -Object $metric -Name "DeltaPercent" -Default $null)) {
                throw "Metric '$label' uses legacy DeltaPercent in SchemaVersion '1.1'; use Change with an explicit Kind."
            }
            $change = Get-PropertyValue -Object $metric -Name "Change" -Default $null
            if ($null -ne $change) {
                $changeKind = (ConvertTo-CleanText (Get-PropertyValue -Object $change -Name "Kind" -Default "")).ToLowerInvariant()
                if ($changeKind -notin @("absolute", "relative", "percentage-point", "none", "unavailable")) {
                    throw "Metric '$label' Change.Kind must be 'absolute', 'relative', 'percentage-point', 'none', or 'unavailable'."
                }
                $declaredValue = Get-PropertyValue -Object $change -Name "Value" -Default $null
                if ($changeKind -eq "none") {
                    if ($null -ne $declaredValue) {
                        throw "Metric '$label' Change.Kind 'none' cannot include Value."
                    }
                }
                elseif ($changeKind -eq "unavailable") {
                    if ($null -ne $declaredValue) {
                        throw "Metric '$label' Change.Kind 'unavailable' cannot include Value."
                    }
                    $changeReason = Get-RequiredText -Object $change -Name "Reason" -MaximumLength 200
                    $changeState = "unavailable"
                }
                else {
                    $changeState = "available"
                    $changeValue = ConvertTo-FiniteNumber `
                        $declaredValue `
                        "Metric '$label' Change.Value"
                    if ($isCelsius -and $changeKind -ne "absolute") {
                        throw "Celsius temperature metric '$label' must use Change.Kind 'absolute'."
                    }
                    if ($changeKind -eq "absolute") {
                        if ([string]::IsNullOrWhiteSpace($unit)) {
                            throw "Metric '$label' requires Unit for an absolute Change."
                        }
                        if (Test-PercentageUnit $unit) {
                            throw "Metric '$label' measures percentages; an absolute percentage change must use Change.Kind 'percentage-point'."
                        }
                    }
                    if (
                        $changeKind -eq "percentage-point" -and
                        -not (Test-PercentageUnit $unit)
                    ) {
                        throw "Metric '$label' uses Change.Kind 'percentage-point' but its Unit is not a percentage."
                    }
                    if (
                        $changeKind -eq "relative" -and
                        $null -ne $baseline -and
                        $baseline -eq 0
                    ) {
                        throw "Metric '$label' has an undefined relative change because Baseline is zero."
                    }
                    if ($null -ne $baseline -and $null -ne $candidate) {
                        $computed = switch ($changeKind) {
                            "absolute" { $candidate - $baseline }
                            "percentage-point" { $candidate - $baseline }
                            "relative" { (($candidate / $baseline) - 1) * 100 }
                        }
                        $tolerance = [Math]::Max(0.005, [Math]::Abs($computed) * 0.0005)
                        if ([Math]::Abs($computed - $changeValue) -gt $tolerance) {
                            throw (
                                "Metric '$label' Change.Value $changeValue is inconsistent with " +
                                "Baseline/Candidate for Kind '$changeKind' (expected $computed)."
                            )
                        }
                    }
                }
            }
        }

        if ($changeState -eq "available" -and $isCelsius -and $changeKind -eq "absolute") {
            $unit = Get-TemperatureUnitFromLabel -Label $label -Unit $unit
        }
        $changeText = if ($changeState -eq "available") {
            Format-ChangeText -Kind $changeKind -Value $changeValue -Unit $unit
        }
        elseif ($changeState -eq "unavailable") {
            "change unavailable: $changeReason"
        }
        else {
            ""
        }
        $scaleGroup = if ($changeState -eq "available") {
            if ($changeKind -eq "absolute") {
                "absolute:" + (Get-CanonicalUnitKey $unit)
            }
            else {
                $changeKind
            }
        }
        else {
            ""
        }
        $metricModels += [pscustomobject]@{
            Label = $label
            Unit = $unit
            Tone = $tone
            Color = Get-ToneColor -Tone $tone
            ValueText = $valueText
            Baseline = $baseline
            Candidate = $candidate
            ChangeState = $changeState
            ChangeKind = $changeKind
            ChangeValue = $changeValue
            ChangeText = $changeText
            ScaleGroup = $scaleGroup
            Index = $metricIndex
        }
    }

    $telemetryModels = @()
    foreach ($item in $telemetryItems) {
        $tone = [string](Get-PropertyValue -Object $item -Name "Tone" -Default "neutral")
        $telemetryModels += [pscustomobject]@{
            Label = Get-RequiredText -Object $item -Name "Label" -MaximumLength 100
            Value = Get-RequiredText -Object $item -Name "Value" -MaximumLength 100
            Detail = ConvertTo-CleanText (Get-PropertyValue -Object $item -Name "Detail" -Default "")
            Color = Get-ToneColor -Tone $tone
        }
    }

    $decisionModels = @()
    foreach ($item in $decisionItems) {
        $tone = [string](Get-PropertyValue -Object $item -Name "Tone" -Default "neutral")
        $decisionModels += [pscustomobject]@{
            Title = Get-RequiredText -Object $item -Name "Title" -MaximumLength 120
            Text = Get-RequiredText -Object $item -Name "Text" -MaximumLength 700
            Color = Get-ToneColor -Tone $tone
        }
    }

    $limitationTexts = @()
    foreach ($item in $limitationItems) {
        $limitationTexts += Get-RequiredText -Object ([pscustomobject]@{ Value = $item }) -Name "Value" -MaximumLength 500
    }
    $sourceTexts = @()
    foreach ($item in $sourceItems) {
        $sourceTexts += Get-RequiredText -Object ([pscustomobject]@{ Value = $item }) -Name "Value" -MaximumLength 500
    }
    $safetyNotice = ConvertTo-CleanText (Get-PropertyValue -Object $document -Name "SafetyNotice" -Default "")
    if ($safetyNotice.Length -gt 1000) {
        throw "Conclusion text 'SafetyNotice' exceeds 1000 characters."
    }
}
catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 2
}

$body = New-Object System.Text.StringBuilder
[void]$body.AppendLine('  <g font-family="Segoe UI, Microsoft YaHei, sans-serif" fill="#edf3f6">')

# Header: keep the verdict separate from the title so neither can overlap it.
$titleLines = @(Get-WrappedLines $title 32 1030)
Add-SvgTextLines -Builder $body -Lines $titleLines `
    -X 60 -FirstY 68 -LineHeight 39 -FontSize 32 -Fill "#edf3f6" -Weight "600" -Role "title"
$headerBottom = 68 + (($titleLines.Count - 1) * 39) + 10
$subtitleY = 68 + ($titleLines.Count * 39)
if (-not [string]::IsNullOrWhiteSpace($subtitle)) {
    $subtitleLines = @(Get-WrappedLines $subtitle 14 1030)
    Add-SvgTextLines -Builder $body -Lines $subtitleLines `
        -X 60 -FirstY $subtitleY -LineHeight 20 -FontSize 14 -Fill "#8b98a4" -Role "subtitle"
    $headerBottom = [Math]::Max(
        $headerBottom,
        $subtitleY + (($subtitleLines.Count - 1) * 20) + 8
    )
}
$verdictLines = @(Get-WrappedLines $verdictLabel 23 366)
$verdictBottom = 99 + (($verdictLines.Count - 1) * 30) + 10
$verdictHeight = [Math]::Max(96, $verdictBottom + 20 - 36)
Add-SvgRect -Builder $body -X 1130 -Y 36 -Width 410 -Height $verdictHeight `
    -Radius 12 -Fill $verdictColor -Stroke $verdictColor -Opacity "0.10"
[void]$body.AppendLine(
    '    <text x="1152" y="66" font-size="12" fill="#8b98a4">VERDICT</text>'
)
Add-SvgTextLines -Builder $body -Lines $verdictLines -X 1152 -FirstY 99 `
    -LineHeight 30 -FontSize 23 -Fill $verdictColor -Weight "600"
$headerBottom = [Math]::Max($headerBottom, 36 + $verdictHeight)

# Context grid: at most three columns, with rows growing to the longest value.
$contextBottom = $headerBottom
if ($contextModels.Count -gt 0) {
    $contextTop = $headerBottom + 24
    $contextColumnWidth = 1480 / 3
    $contextRowTop = $contextTop
    for ($rowStart = 0; $rowStart -lt $contextModels.Count; $rowStart += 3) {
        $rowBottom = $contextRowTop + 30
        for ($column = 0; $column -lt 3; $column++) {
            $contextIndex = $rowStart + $column
            if ($contextIndex -ge $contextModels.Count) {
                break
            }
            $context = $contextModels[$contextIndex]
            $contextX = 60 + ($column * $contextColumnWidth)
            [void]$body.AppendLine(
                "    <text x=`"$($contextX.ToString('0.###', $invariant))`" y=`"$($contextRowTop + 12)`" font-size=`"10`" fill=`"#64727f`">$(ConvertTo-SvgText $context.Label)</text>"
            )
            $valueLines = @(Get-WrappedLines $context.Value 13 ($contextColumnWidth - 26))
            Add-SvgTextLines -Builder $body -Lines $valueLines `
                -X $contextX -FirstY ($contextRowTop + 31) -LineHeight 19 `
                -FontSize 13 -Fill "#edf3f6"
            $rowBottom = [Math]::Max(
                $rowBottom,
                $contextRowTop + 31 + (($valueLines.Count - 1) * 19) + 8
            )
        }
        $contextRowTop = $rowBottom + 14
    }
    $contextBottom = $contextRowTop - 14
}
$mainTop = $contextBottom + 30

# Normalize bars independently inside each (semantic kind, unit) group.
$scaleMaximums = @{}
foreach ($metric in $metricModels) {
    if ($null -eq $metric.ChangeValue) {
        continue
    }
    $absoluteChange = [Math]::Abs([double]$metric.ChangeValue)
    if (-not $scaleMaximums.ContainsKey($metric.ScaleGroup)) {
        $scaleMaximums[$metric.ScaleGroup] = $absoluteChange
    }
    else {
        $scaleMaximums[$metric.ScaleGroup] = [Math]::Max(
            [double]$scaleMaximums[$metric.ScaleGroup],
            $absoluteChange
        )
    }
}

# Performance rows and telemetry cards are measured before either panel is drawn.
$performanceLeft = 88.0
$performanceRight = 952.0
$performanceWidth = $performanceRight - $performanceLeft
$changeColumnWidth = 190.0
$changeColumnGap = 12.0
$barTrackWidth = $performanceWidth - $changeColumnWidth - $changeColumnGap
$barTrackLeft = $performanceLeft
$barCenterX = $barTrackLeft + ($barTrackWidth / 2)
$barMaximumWidth = 280.0
$changeColumnLeft = $performanceRight - $changeColumnWidth

$performanceRowLayouts = @()
$performanceCursor = $mainTop + 72
foreach ($metric in $metricModels) {
    $labelLines = @(Get-WrappedLines $metric.Label 14 $performanceWidth)
    $detailText = ""
    if ($null -ne $metric.Baseline -and $null -ne $metric.Candidate) {
        $baselineText = ([double]$metric.Baseline).ToString("0.##", $invariant)
        $candidateText = ([double]$metric.Candidate).ToString("0.##", $invariant)
        $arrow = [string][char]0x2192
        $detailText = "baseline $baselineText ${arrow} candidate $candidateText"
    }
    elseif (-not [string]::IsNullOrWhiteSpace($metric.ValueText)) {
        $detailText = (($metric.ValueText + " " + $metric.Unit).Trim())
    }
    $detailLines = @(Get-WrappedLines $detailText 10 $performanceWidth)
    $changeLines = @()
    if (-not [string]::IsNullOrWhiteSpace($metric.ChangeText)) {
        $changeLines = @(Get-WrappedLines $metric.ChangeText 14 $changeColumnWidth)
    }
    $rowStart = $performanceCursor
    $labelY = $performanceCursor
    $performanceCursor += $labelLines.Count * 19
    $detailY = $performanceCursor
    if ($detailLines.Count -gt 0) {
        $performanceCursor += $detailLines.Count * 15 + 5
    }
    $changeY = $performanceCursor
    if ($changeLines.Count -gt 0) {
        $performanceCursor += $changeLines.Count * 19
    }
    else {
        $performanceCursor += 4
    }
    $separatorY = $performanceCursor + 8
    $rowBottom = [Math]::Max($separatorY + 8, $changeY + (($changeLines.Count - 1) * 19) + 8)
    $performanceRowLayouts += [pscustomobject]@{
        Metric = $metric
        RowStart = $rowStart
        LabelLines = $labelLines
        LabelY = $labelY
        DetailLines = $detailLines
        DetailY = $detailY
        ChangeLines = $changeLines
        ChangeY = $changeY
        SeparatorY = $separatorY
        RowBottom = $rowBottom
    }
    $performanceCursor = $separatorY + 26
}
$performanceHeight = if ($performanceRowLayouts.Count -gt 0) {
    $performanceRowLayouts[$performanceRowLayouts.Count - 1].RowBottom + 24 - $mainTop
}
else {
    360
}

$telemetryCardLayouts = @()
$telemetryCursor = $mainTop + 68
$telemetryInnerWidth = 438.0
foreach ($item in $telemetryModels) {
    $labelLines = @(Get-WrappedLines $item.Label 10 $telemetryInnerWidth)
    $valueLines = @(Get-WrappedLines $item.Value 19 $telemetryInnerWidth)
    $detailLines = @(Get-WrappedLines $item.Detail 10 $telemetryInnerWidth)
    $cardTop = $telemetryCursor
    $labelY = $cardTop + 19
    $valueY = $labelY + ($labelLines.Count * 14) + 7
    $detailY = $valueY + ($valueLines.Count * 25) + 3
    $cardBottom = if ($detailLines.Count -gt 0) {
        $detailY + (($detailLines.Count - 1) * 14) + 8
    }
    else {
        $valueY + (($valueLines.Count - 1) * 25) + 10
    }
    $cardHeight = [Math]::Max(66, $cardBottom - $cardTop + 8)
    $telemetryCardLayouts += [pscustomobject]@{
        Item = $item
        Top = $cardTop
        Height = $cardHeight
        LabelLines = $labelLines
        LabelY = $labelY
        ValueLines = $valueLines
        ValueY = $valueY
        DetailLines = $detailLines
        DetailY = $detailY
    }
    $telemetryCursor = $cardTop + $cardHeight + 12
}
$telemetryHeight = if ($telemetryCardLayouts.Count -gt 0) {
    $telemetryCardLayouts[$telemetryCardLayouts.Count - 1].Top +
        $telemetryCardLayouts[$telemetryCardLayouts.Count - 1].Height + 24 - $mainTop
}
else {
    360
}
$mainHeight = [Math]::Max(360, [Math]::Max($performanceHeight, $telemetryHeight))
$mainBottom = $mainTop + $mainHeight

Add-SvgRect -Builder $body -X 60 -Y $mainTop -Width 920 -Height $mainHeight `
    -Radius 14 -Fill "url(#panel)" -Stroke "#26323c"
Add-SvgRect -Builder $body -X 1010 -Y $mainTop -Width 530 -Height $mainHeight `
    -Radius 14 -Fill "url(#panel)" -Stroke "#26323c"
[void]$body.AppendLine(
    "    <text x=`"88`" y=`"$($mainTop + 36)`" font-size=`"20`" font-weight=`"600`">Performance evidence</text>"
)
[void]$body.AppendLine(
    "    <text x=`"952`" y=`"$($mainTop + 35)`" text-anchor=`"end`" font-size=`"10`" fill=`"#64727f`">bar scales are independent by change kind and unit</text>"
)
[void]$body.AppendLine(
    "    <text x=`"1038`" y=`"$($mainTop + 36)`" font-size=`"20`" font-weight=`"600`">Telemetry evidence</text>"
)

foreach ($layout in $performanceRowLayouts) {
    $metric = $layout.Metric
    Add-SvgTextLines -Builder $body -Lines $layout.LabelLines -X $performanceLeft `
        -FirstY $layout.LabelY -LineHeight 19 -FontSize 14 -Fill "#edf3f6" `
        -Weight "600" -Role "metric-label" -Index ([string]$metric.Index)
    if ($layout.DetailLines.Count -gt 0) {
        Add-SvgTextLines -Builder $body -Lines $layout.DetailLines -X $performanceLeft `
            -FirstY $layout.DetailY -LineHeight 15 -FontSize 10 -Fill "#8b98a4" `
            -Role "metric-detail" -Index ([string]$metric.Index)
    }
    if ($layout.ChangeLines.Count -gt 0) {
        if ($metric.ChangeState -eq "available") {
            $groupMaximum = [double]$scaleMaximums[$metric.ScaleGroup]
            $barWidth = if ($groupMaximum -gt 0) {
                [Math]::Abs([double]$metric.ChangeValue) / $groupMaximum * $barMaximumWidth
            }
            else {
                0.0
            }
            $barX = if ([double]$metric.ChangeValue -ge 0) {
                $barCenterX
            }
            else {
                $barCenterX - $barWidth
            }
            $barY = $layout.ChangeY - 12
            [void]$body.AppendLine(
                "    <line data-role=`"bar-track`" data-index=`"$($metric.Index)`" x1=`"$($barTrackLeft.ToString('0.###', $invariant))`" y1=`"$(($barY + 6).ToString('0.###', $invariant))`" x2=`"$(($barTrackLeft + $barTrackWidth).ToString('0.###', $invariant))`" y2=`"$(($barY + 6).ToString('0.###', $invariant))`" stroke=`"#26323c`" opacity=`"0.55`"/>"
            )
            Add-SvgRect -Builder $body -X $barX -Y $barY -Width $barWidth -Height 12 `
                -Radius 6 -Fill $metric.Color -Role "change-bar" -Index ([string]$metric.Index) `
                -ScaleGroup $metric.ScaleGroup
        }
        $changeFill = if ($metric.ChangeState -eq "available") {
            $metric.Color
        }
        else {
            "#8b98a4"
        }
        $changeWeight = if ($metric.ChangeState -eq "available") { "600" } else { "" }
        Add-SvgTextLines -Builder $body -Lines $layout.ChangeLines `
            -X $performanceRight -FirstY $layout.ChangeY -LineHeight 19 -FontSize 14 `
            -Fill $changeFill -Weight $changeWeight -Anchor "end" -Role "metric-change" `
            -Index ([string]$metric.Index) -ChangeState $metric.ChangeState
    }
    [void]$body.AppendLine(
        "    <line x1=`"$(($performanceLeft).ToString('0.###', $invariant))`" y1=`"$($layout.SeparatorY.ToString('0.###', $invariant))`" x2=`"$(($performanceRight).ToString('0.###', $invariant))`" y2=`"$($layout.SeparatorY.ToString('0.###', $invariant))`" stroke=`"#26323c`" opacity=`"0.7`"/>"
    )
}

foreach ($layout in $telemetryCardLayouts) {
    Add-SvgRect -Builder $body -X 1038 -Y $layout.Top -Width 474 -Height $layout.Height `
        -Radius 10 -Fill "#0d141b" -Stroke "#26323c"
    Add-SvgTextLines -Builder $body -Lines $layout.LabelLines -X 1056 -FirstY $layout.LabelY `
        -LineHeight 14 -FontSize 10 -Fill "#8b98a4"
    Add-SvgTextLines -Builder $body -Lines $layout.ValueLines -X 1056 -FirstY $layout.ValueY `
        -LineHeight 25 -FontSize 19 -Fill $layout.Item.Color -Weight "600"
    if ($layout.DetailLines.Count -gt 0) {
        Add-SvgTextLines -Builder $body -Lines $layout.DetailLines -X 1056 `
            -FirstY $layout.DetailY -LineHeight 14 -FontSize 10 -Fill "#64727f"
    }
}

# Decision cards use equal columns and grow to the longest wrapped card.
$decisionTop = $mainBottom + 32
$decisionGap = 20.0
$decisionWidth = (1420 - (($decisionModels.Count - 1) * $decisionGap)) / $decisionModels.Count
$decisionLayouts = @()
$decisionCardHeight = 0.0
for ($index = 0; $index -lt $decisionModels.Count; $index++) {
    $decision = $decisionModels[$index]
    $titleLines = @(Get-WrappedLines $decision.Title 16 ($decisionWidth - 40))
    $textLines = @(Get-WrappedLines $decision.Text 12 ($decisionWidth - 40))
    $titleY = $decisionTop + 68 + 32
    $textY = $titleY + ($titleLines.Count * 23) + 10
    $bottom = $textY + (($textLines.Count - 1) * 20) + 24
    $decisionCardHeight = [Math]::Max($decisionCardHeight, $bottom - ($decisionTop + 68))
    $decisionLayouts += [pscustomobject]@{
        Decision = $decision
        X = 88 + ($index * ($decisionWidth + $decisionGap))
        TitleLines = $titleLines
        TitleY = $titleY
        TextLines = $textLines
        TextY = $textY
    }
}
$decisionCardHeight = [Math]::Max(120, $decisionCardHeight)
$decisionHeight = 68 + $decisionCardHeight + 24
$decisionBottom = $decisionTop + $decisionHeight
Add-SvgRect -Builder $body -X 60 -Y $decisionTop -Width 1480 -Height $decisionHeight `
    -Radius 14 -Fill "url(#panel)" -Stroke "#26323c"
[void]$body.AppendLine(
    "    <text x=`"88`" y=`"$($decisionTop + 40)`" font-size=`"22`" font-weight=`"600`">Decision</text>"
)
foreach ($layout in $decisionLayouts) {
    $decision = $layout.Decision
    Add-SvgRect -Builder $body -X $layout.X -Y ($decisionTop + 68) `
        -Width $decisionWidth -Height $decisionCardHeight -Radius 10 `
        -Fill $decision.Color -Stroke $decision.Color -Opacity "0.07"
    Add-SvgTextLines -Builder $body -Lines $layout.TitleLines -X ($layout.X + 20) `
        -FirstY $layout.TitleY -LineHeight 23 -FontSize 16 -Fill $decision.Color -Weight "600"
    Add-SvgTextLines -Builder $body -Lines $layout.TextLines -X ($layout.X + 20) `
        -FirstY $layout.TextY -LineHeight 20 -FontSize 12 -Fill "#8b98a4"
}

# Footer is laid out in document order, so sources and safety text cannot share a baseline.
$footerTop = $decisionBottom + 28
$footerBottom = $footerTop
if ($limitationTexts.Count -gt 0) {
    [void]$body.AppendLine(
        "    <text x=`"60`" y=`"$footerTop`" font-size=`"14`" font-weight=`"600`" fill=`"#e8b269`">Limitations</text>"
    )
    $footerCursor = $footerTop + 25
    for ($limitationIndex = 0; $limitationIndex -lt $limitationTexts.Count; $limitationIndex++) {
        $limitation = $limitationTexts[$limitationIndex]
        $lines = @(Get-WrappedLines ("- " + $limitation) 11 1480)
        Add-SvgTextLines -Builder $body -Lines $lines -X 60 -FirstY $footerCursor `
            -LineHeight 17 -FontSize 11 -Fill "#8b98a4" -Role "limitation" `
            -Index ([string]$limitationIndex)
        $footerCursor += ($lines.Count * 17) + 3
        $footerBottom = [Math]::Max($footerBottom, $footerCursor)
    }
    $footerTop = $footerCursor + 18
}
if ($sourceTexts.Count -gt 0) {
    [void]$body.AppendLine(
        "    <text x=`"60`" y=`"$footerTop`" font-size=`"12`" font-weight=`"600`" fill=`"#8b98a4`">Sources</text>"
    )
    $sourceText = $sourceTexts -join " | "
    $sourceLines = @(Get-WrappedLines $sourceText 11 1480)
    $sourceY = $footerTop + 23
    Add-SvgTextLines -Builder $body -Lines $sourceLines -X 60 -FirstY $sourceY `
        -LineHeight 17 -FontSize 11 -Fill "#64727f" -Role "source"
    $footerBottom = [Math]::Max(
        $footerBottom,
        $sourceY + (($sourceLines.Count - 1) * 17) + 8
    )
    $footerTop = $sourceY + (($sourceLines.Count - 1) * 17) + 8 + 24
}
if (-not [string]::IsNullOrWhiteSpace($safetyNotice)) {
    $footerTop = [Math]::Max($footerTop, $footerBottom + 24)
    $safetyLines = @(Get-WrappedLines $safetyNotice 13 1480)
    Add-SvgTextLines -Builder $body -Lines $safetyLines -X 60 -FirstY $footerTop `
        -LineHeight 21 -FontSize 13 -Fill "#e8b269" -Weight "600" -Role "safety"
    $footerBottom = [Math]::Max(
        $footerBottom,
        $footerTop + (($safetyLines.Count - 1) * 21) + 10
    )
}
[void]$body.AppendLine('  </g>')

$width = 1600
$height = [int][Math]::Ceiling($footerBottom + 42)
$svg = New-Object System.Text.StringBuilder
[void]$svg.AppendLine('<?xml version="1.0" encoding="UTF-8"?>')
[void]$svg.AppendLine(
    "<svg xmlns=`"http://www.w3.org/2000/svg`" width=`"$width`" height=`"$height`" viewBox=`"0 0 $width $height`" role=`"img`" aria-labelledby=`"conclusion-title conclusion-desc`" data-schema-version=`"$schemaVersion`">"
)
[void]$svg.AppendLine("  <title id=`"conclusion-title`">$(ConvertTo-SvgText $title)</title>")
[void]$svg.AppendLine('  <desc id="conclusion-desc">Hardware tuning conclusion summary with performance metrics, supporting observations, decisions, limitations, sources, and any safety notice.</desc>')
[void]$svg.AppendLine('  <defs>')
[void]$svg.AppendLine('    <linearGradient id="page" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#080b10"/><stop offset="1" stop-color="#0d1319"/></linearGradient>')
[void]$svg.AppendLine('    <linearGradient id="panel" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#111820"/><stop offset="1" stop-color="#0b1016"/></linearGradient>')
[void]$svg.AppendLine('  </defs>')
[void]$svg.AppendLine("  <rect width=`"$width`" height=`"$height`" fill=`"url(#page)`"/>")
[void]$svg.Append($body.ToString())
[void]$svg.AppendLine('</svg>')

$writtenPath = Write-LocalOutputFile -Path $resolvedOutput -Content $svg.ToString()
Write-Output $writtenPath
