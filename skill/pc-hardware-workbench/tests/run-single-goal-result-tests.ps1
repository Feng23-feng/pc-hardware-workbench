#Requires -Version 5.1
[CmdletBinding()]
param([string]$RendererPath = '')

$ErrorActionPreference = 'Stop'
$engine = (Get-Process -Id $PID).Path
if ([string]::IsNullOrWhiteSpace($RendererPath)) {
    $RendererPath = Join-Path $PSScriptRoot '../scripts/render-single-goal-result.ps1'
}
$renderer = (Resolve-Path -LiteralPath $RendererPath).Path
$dir = Join-Path ([IO.Path]::GetTempPath()) ("private sentinel " + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $dir
$inv = [Globalization.CultureInfo]::InvariantCulture

function Check([bool]$Ok, [string]$Case) {
    if (!$Ok) { throw "FAIL $Case" }
}
function Conditions([string]$Quality = '高') {
    return [ordered]@{
        device = '模拟设备'
        workload = '同负载'
        resolution = '2560x1440'
        quality = $Quality
        upscaling = 'Off'
        frameGeneration = 'Off'
        window = '60s'
        metricDefinition = '同一模拟指标口径'
    }
}
function Valid-Cell([string]$Value) {
    return [ordered]@{ status = 'valid'; value = $Value }
}
function Empty-Cell([string]$Status = 'missing', [string]$Reason = '') {
    return [ordered]@{ status = $Status; value = $null; reason = $Reason }
}
function Metric([string]$Key, [string]$Label, [string]$Unit, $Before, $After, [string]$Mode = 'absolute') {
    return [ordered]@{
        key = $Key; label = $Label; unit = $Unit
        definition = '同一模拟指标口径'; changeMode = $Mode
        before = $Before; after = $After
    }
}
function Goal([string]$Metric, [string]$Measure, [string]$Op, [string]$Value, [string]$Label = '') {
    $goal = [ordered]@{ metric = $Metric; measure = $Measure; op = $Op; value = $Value }
    if ($Label.Length) { $goal.label = $Label }
    return $goal
}
function Document([object[]]$Metrics, [object[]]$Goals, [string]$Title = '测试结论', [string]$Lead = '测试说明') {
    return [ordered]@{
        schemaVersion = 'single-goal-v1'
        source = '隔离测试夹具'
        workload = '同负载各测一次'
        beforeLabel = '调整前'
        afterLabel = '调整后'
        comparison = [ordered]@{
            state = 'matched'; reason = ''
            beforeConditions = Conditions
            afterConditions = Conditions
        }
        afterRun = [ordered]@{ status = 'completed'; reason = '' }
        metrics = @($Metrics)
        goals = @($Goals)
        presentation = [ordered]@{ forOverall = 'pass'; title = $Title; lead = $Lead }
    }
}
function Example-Doc([string]$Id) {
    $tempBefore = Valid-Cell '72'
    $powerBefore = Valid-Cell '520'
    $scoreBefore = Valid-Cell '15000'
    $tempAfter = Valid-Cell '66'
    $powerAfter = Valid-Cell '465'
    switch ($Id) {
        'pass' { $scoreAfter = Valid-Cell '14880' }
        'miss' { $scoreAfter = Valid-Cell '14790' }
        'missing' { $scoreAfter = Empty-Cell }
        'observe' { $scoreAfter = Valid-Cell '14880' }
        'conflict' { $scoreAfter = Valid-Cell '14880' }
        default {
            $tempAfter = Empty-Cell; $scoreAfter = Empty-Cell; $powerAfter = Empty-Cell
        }
    }
    $doc = Document @(
        (Metric 'temp' 'GPU 平均温度' '°C' $tempBefore $tempAfter),
        (Metric 'score' '测试得分' '分' $scoreBefore $scoreAfter 'relative_percent'),
        (Metric 'power' 'GPU 平均功耗' 'W' $powerBefore $powerAfter)
    ) @()
    if ($Id -ne 'observe') {
        $doc.goals = @(
            (Goal 'temp' 'delta' '<=' '-5' '至少降 5 °C'),
            (Goal 'score' 'relative_delta_percent' '>=' '-1' '降幅 ≤ 1%')
        )
    }
    if ($Id -eq 'conflict') {
        $doc.comparison.state = 'different'
        $doc.comparison.reason = '调整前高画质，调整后中画质'
        $doc.comparison.afterConditions = Conditions '中'
    }
    if ($Id -eq 'failed') {
        $doc.afterRun.status = 'interrupted'
        $doc.afterRun.reason = '模拟测试中断'
    }
    if ($Id -eq 'observe') {
        $doc.presentation.title = ''
        $doc.presentation.lead = ''
    }
    $doc.presentation.forOverall = switch ($Id) {
        'pass' { 'pass' }
        'miss' { 'fail' }
        'missing' { 'unknown' }
        'observe' { 'observe' }
        'conflict' { 'incompatible' }
        default { 'interrupted' }
    }
    return $doc
}
function Invoke-Render([string]$InputPath, [string]$OutputPath, [string]$LayoutName) {
    $err = Join-Path $dir ('stderr-' + [guid]::NewGuid().ToString('N') + '.txt')
    $old = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $stdout = @(& $engine -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $renderer -Path $InputPath -OutputPath $OutputPath -Layout $LayoutName 2> $err)
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $old }
    $stderr = [IO.File]::ReadAllText($err)
    Remove-Item -LiteralPath $err -Force
    return [pscustomobject]@{ Code = $code; Stdout = @($stdout); Stderr = $stderr }
}
function Invoke-Doc($DocumentValue, [string]$Name, [string]$LayoutName = 'Desktop', [int]$Expected = 0) {
    $inputPath = Join-Path $dir ("$Name.json")
    $outputPath = Join-Path $dir ("$Name.svg")
    [IO.File]::WriteAllText($inputPath, ($DocumentValue | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
    $run = Invoke-Render $inputPath $outputPath $LayoutName
    Check ($run.Code -eq $Expected -and $run.Stdout.Count -eq 0) "$Name exit/stdout code=$($run.Code) stderr=$($run.Stderr.Trim())"
    if ($Expected) {
        Check ($run.Stderr -match 'Single-goal result rejected' -and
            $run.Stderr -notmatch 'private sentinel|secret123') "$Name private refusal"
        Check (!(Test-Path -LiteralPath $outputPath)) "$Name partial output"
        return $null
    }
    Check (!$run.Stderr.Trim()) "$Name diagnostics"
    $xml = [xml][IO.File]::ReadAllText($outputPath)
    $bytes = [IO.File]::ReadAllBytes($inputPath)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
    Check ($xml.DocumentElement.GetAttribute('data-source-sha256') -eq $digest) "$Name source hash"
    Assert-Svg-Text-Contract $xml $Name $LayoutName
    foreach ($node in $xml.SelectNodes('//*')) {
        Check ($node.LocalName.ToLowerInvariant() -notin @('script','style','image','foreignobject','a','animate','set','usemap')) "$Name active element"
        foreach ($attribute in $node.Attributes) {
            $attrName = $attribute.LocalName.ToLowerInvariant()
            Check (!$attrName.StartsWith('on') -and $attrName -notin @('href','src','xlink:href')) "$Name active attribute"
        }
    }
    return [pscustomobject]@{ Xml = $xml; Input = $inputPath; Output = $outputPath }
}
function Row($Xml, [string]$MetricKey) {
    return $Xml.SelectSingleNode("//*[@data-row='1'][@data-metric='$MetricKey']")
}
function Visible-Text($Xml) {
    return (($Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | ')
}

function Estimated-Text-Width([string]$Value, [double]$Size) {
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
function Assert-Svg-Text-Contract($Xml, [string]$Name, [string]$LayoutName) {
    $textNodes = @($Xml.SelectNodes("//*[local-name()='text']"))
    foreach ($node in $textNodes) {
        $anchor = $node.GetAttribute('text-anchor')
        $weight = $node.GetAttribute('font-weight')
        Check ($anchor -cin @('start', 'middle', 'end') -and $weight -cin @('400', '700')) "$Name text '$($node.InnerText)' has invalid anchor/weight"
        foreach ($attributeName in @('x', 'y', 'font-size', 'textLength')) {
            $raw = $node.GetAttribute($attributeName)
            if ($raw.Length) {
                $number = 0.0
                Check ([double]::TryParse($raw, [Globalization.NumberStyles]::Float, $inv, [ref]$number) -and
                    ![double]::IsNaN($number) -and ![double]::IsInfinity($number)) "$Name finite $attributeName"
            }
        }
    }
    Check ($Xml.SelectNodes("//*[@text-anchor='400' or @font-weight='224']").Count -eq 0) "$Name malformed text parameters"
    foreach ($row in @($Xml.SelectNodes("//*[local-name()='g' and @data-row='1']"))) {
        foreach ($attributeName in @('data-before', 'data-after')) {
            $raw = $row.GetAttribute($attributeName)
            if ($raw.Length) {
                $number = 0.0
                Check ([double]::TryParse($raw, [Globalization.NumberStyles]::Float, $inv, [ref]$number) -and
                    ![double]::IsNaN($number) -and ![double]::IsInfinity($number)) "$Name finite $attributeName"
            }
        }
    }
    if ($LayoutName -ne 'Mobile') { return }
    foreach ($row in @($Xml.SelectNodes("//*[local-name()='g' and @data-row='1']"))) {
        if ($row.SelectNodes("./*[@data-goal-result='1']").Count -eq 0) { continue }
        $goalNodes = @($row.SelectNodes("./*[local-name()='text' and @x='18' and @font-size='11']"))
        Check ($goalNodes.Count -ge 1) "$Name mobile goal constraint missing"
        foreach ($node in $goalNodes) {
            $anchor = $node.GetAttribute('text-anchor')
            $weight = $node.GetAttribute('font-weight')
            Check ($anchor -ceq 'start' -and $weight -ceq '400') "$Name mobile goal constraint anchor=$anchor weight=$weight text='$($node.InnerText)'"
            $declaredLength = $node.GetAttribute('textLength')
            if ($declaredLength.Length) {
                $parsedLength = 0.0
                Check ([double]::TryParse($declaredLength, [Globalization.NumberStyles]::Float, $inv, [ref]$parsedLength) -and
                    $parsedLength -gt 0 -and $parsedLength -le 224.0001 -and
                    $node.GetAttribute('lengthAdjust') -ceq 'spacingAndGlyphs') "$Name mobile goal textLength"
            }
        }
    }
}
function Assert-Txt-Parameter-Alignment([string]$RendererFile) {
    $tokens = $null; $parseErrors = $null
    $syntax = [Management.Automation.Language.Parser]::ParseFile($RendererFile, [ref]$tokens, [ref]$parseErrors)
    Check (@($parseErrors).Count -eq 0) 'renderer parses for parameter audit'
    $calls = @($syntax.FindAll({ param($node)
        $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Txt'
    }, $true))
    Check ($calls.Count -gt 0) 'Txt calls found'
    $mobileGoalCalls = @()
    foreach ($call in $calls) {
        $elements = @($call.CommandElements)
        if ($elements.Count -ge 7) {
            $anchorText = $elements[6].Extent.Text
            if ($anchorText -cne '$Anchor') {
                $anchorValue = $anchorText
                if (($anchorValue.StartsWith("'") -and $anchorValue.EndsWith("'")) -or
                    ($anchorValue.StartsWith('"') -and $anchorValue.EndsWith('"'))) {
                    $anchorValue = $anchorValue.Substring(1, $anchorValue.Length - 2)
                }
                Check ($anchorValue -cin @('start', 'middle', 'end')) "Txt anchor argument at line $($call.Extent.StartLineNumber)"
            }
        }
        if ($elements.Count -ge 8) {
            $weightText = $elements[7].Extent.Text
            if ($weightText -cne '$Weight') {
                $parsedWeight = 0
                Check ([int]::TryParse($weightText, [ref]$parsedWeight) -and $parsedWeight -in @(400, 700)) "Txt weight argument at line $($call.Extent.StartLineNumber)"
            }
        }
        if ($elements.Count -ge 5 -and $elements[3].Extent.Text -match 'GoalLines' -and $elements[4].Extent.Text -eq '11') {
            $mobileGoalCalls += @(,$elements)
        }
    }
    Check ($mobileGoalCalls.Count -eq 1) 'one mobile goal constraint Txt call'
    $goal = $mobileGoalCalls[0]
    Check ($goal.Count -eq 9 -and $goal[6].Extent.Text -cin @('start', "'start'", '"start"') -and
        $goal[7].Extent.Text -eq '400' -and $goal[8].Extent.Text -eq '224') 'mobile goal Txt arguments are start 400 224'
}

function Get-TempTreeSnapshot {
    return @(Get-ChildItem -LiteralPath $dir -Force -Recurse | ForEach-Object { $_.FullName } | Sort-Object)
}
function ConvertTo-NativeArgument([string]$Value) {
    if ($Value -notmatch '[\s"]') { return $Value }
    return '"' + ($Value -replace '"', '\"') + '"'
}
function Invoke-RendererArguments([string[]]$Arguments) {
    $beforeTree = Get-TempTreeSnapshot
    $startInfo = New-Object Diagnostics.ProcessStartInfo
    $startInfo.FileName = $engine
    $allArguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $renderer) + $Arguments
    $startInfo.Arguments = (@($allArguments | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' ')
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $utf8 = [Text.UTF8Encoding]::new($false)
    $startInfo.StandardOutputEncoding = $utf8
    $startInfo.StandardErrorEncoding = $utf8
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $startInfo
    [void]$process.Start()
    $stdoutText = $process.StandardOutput.ReadToEnd()
    $stderrText = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    $code = $process.ExitCode
    $process.Dispose()
    $stdoutText = $stdoutText.TrimEnd("`r", "`n")
    $stdout = if ($stdoutText.Length) { @($stdoutText -split "`r?`n") } else { @() }
    $afterTree = Get-TempTreeSnapshot
    return [pscustomobject]@{
        Code = $code; Stdout = @($stdout); Stderr = $stderrText
        TreeEqual = (($beforeTree -join "`n") -ceq ($afterTree -join "`n"))
    }
}
function Invoke-RendererCommand([string]$CommandText) {
    $beforeTree = Get-TempTreeSnapshot
    $startInfo = New-Object Diagnostics.ProcessStartInfo
    $startInfo.FileName = $engine
    $allArguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', $CommandText)
    $startInfo.Arguments = (@($allArguments | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' ')
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $utf8 = [Text.UTF8Encoding]::new($false)
    $startInfo.StandardOutputEncoding = $utf8
    $startInfo.StandardErrorEncoding = $utf8
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $startInfo
    [void]$process.Start()
    $stdoutText = $process.StandardOutput.ReadToEnd()
    $stderrText = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    $code = $process.ExitCode
    $process.Dispose()
    $stdoutText = $stdoutText.TrimEnd("`r", "`n")
    $stdout = if ($stdoutText.Length) { @($stdoutText -split "`r?`n") } else { @() }
    $afterTree = Get-TempTreeSnapshot
    return [pscustomobject]@{
        Code = $code; Stdout = @($stdout); Stderr = $stderrText
        TreeEqual = (($beforeTree -join "`n") -ceq ($afterTree -join "`n"))
    }
}
function Write-SummaryInput($DocumentValue, [string]$Name) {
    $inputPath = Join-Path $dir ("$Name.json")
    [IO.File]::WriteAllText($inputPath, ($DocumentValue | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
    return $inputPath
}
function Assert-SummaryBase($Summary, [string]$Name) {
    Check ($Summary.summaryVersion -ceq '1.0' -and $Summary.kind -ceq 'single-goal-summary' -and
        $Summary.inputSchemaVersion -ceq 'single-goal-v1') "$Name summary identity"
    Check (($Summary.PSObject.Properties.Name -join ',') -ceq
        'summaryVersion,kind,inputSchemaVersion,overall,afterRun,comparison,metrics,goals,limitations') "$Name summary top fields"
    Check (($Summary.afterRun.PSObject.Properties.Name -join ',') -ceq 'status,reasonCode,reason' -and
        ($Summary.comparison.PSObject.Properties.Name -join ',') -ceq 'declaredState,effectiveState,reasonCode,reason') "$Name reason fields"
    Check ($Summary.limitations.Count -eq 4 -and
        $Summary.limitations -contains 'single-round-only' -and
        $Summary.limitations -contains 'does-not-prove-long-term-stability') "$Name limitations"
}
function Invoke-Summary($DocumentValue, [string]$Name, [switch]$ExplicitTrue) {
    $inputPath = Write-SummaryInput $DocumentValue $Name
    if ($ExplicitTrue) {
        $safeRenderer = $renderer.Replace("'", "''"); $safeInput = $inputPath.Replace("'", "''")
        $run = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeInput' -SummaryOnly:`$true"
    }
    else { $run = Invoke-RendererArguments @('-Path', $inputPath, '-SummaryOnly') }
    Check ($run.Code -eq 0 -and $run.Stdout.Count -eq 1 -and !$run.Stderr.Trim() -and $run.TreeEqual) "$Name summary run code=$($run.Code) stdout=$($run.Stdout.Count) stderr=$($run.Stderr.Trim())"
    $raw = [string]$run.Stdout[0]
    Check ($raw.StartsWith('{') -and $raw.EndsWith('}') -and $raw -notmatch "[`r`n]") "$Name compact single JSON"
    $parsed = $raw | ConvertFrom-Json
    Assert-SummaryBase $parsed $Name
    return [pscustomobject]@{ Input = $inputPath; Raw = $raw; Json = $parsed; Bytes = [Text.Encoding]::UTF8.GetByteCount($raw) + [Environment]::NewLine.Length }
}
function Assert-SummaryRejected([string]$InputPath, [string[]]$Arguments, [string]$Name, [string]$SecretPattern = 'private sentinel|secret123') {
    $run = Invoke-RendererArguments $Arguments
    Check ($run.Code -eq 2 -and $run.Stdout.Count -eq 0 -and $run.TreeEqual) "$Name summary rejection code=$($run.Code) stdout=$($run.Stdout.Count) tree=$($run.TreeEqual)"
    Check ($run.Stderr.Trim() -ceq 'Single-goal summary rejected. Check local path and prepared input.' -and
        $run.Stderr -notmatch $SecretPattern) "$Name fixed private rejection stderr='$($run.Stderr.Trim())'"
}
function Invoke-CulturedSummary([string]$InputPath, [string]$CultureName) {
    $safeRenderer = $renderer.Replace("'", "''")
    $safeInput = $InputPath.Replace("'", "''")
    $commandText = "& { [Globalization.CultureInfo]::CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('$CultureName'); & '$safeRenderer' -Path '$safeInput' -SummaryOnly }"
    return Invoke-RendererCommand $commandText
}
function Summary-Metric($Summary, [string]$Key) {
    return @($Summary.metrics | Where-Object { $_.key -ceq $Key })[0]
}
function Summary-Goal($Summary, [string]$Id) {
    return @($Summary.goals | Where-Object { $_.id -ceq $Id })[0]
}
function Assert-SummarySvgAgreement($Summary, $Xml, [string]$Name) {
    $root = $Xml.DocumentElement
    Check ($Summary.overall -ceq $root.GetAttribute('data-overall') -and
        [int]$root.GetAttribute('data-goal-count') -eq $Summary.goals.Count) "$Name overall/goal count"
    $rows = @($Xml.SelectNodes("//*[local-name()='g' and @data-row='1']"))
    Check ($rows.Count -eq $Summary.metrics.Count) "$Name metric count"
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $metric = $Summary.metrics[$i]; $row = $rows[$i]
        $expectedBefore = if ($null -eq $metric.before.value) { '' } else { [string]$metric.before.value }
        $expectedAfter = if ($null -eq $metric.after.value) { '' } else { [string]$metric.after.value }
        Check ($row.GetAttribute('data-metric') -ceq $metric.key -and
            $row.GetAttribute('data-row-status') -ceq $metric.rowStatus -and
            $row.GetAttribute('data-before') -ceq $expectedBefore -and
            $row.GetAttribute('data-after') -ceq $expectedAfter) "$Name row agreement $($metric.key)"
    }
    $svgGoals = @($Xml.SelectNodes("//*[@data-goal-result='1']"))
    Check ($svgGoals.Count -eq $Summary.goals.Count) "$Name goal count detail"
    foreach ($goal in $Summary.goals) {
        $node = @($svgGoals | Where-Object { $_.GetAttribute('data-goal') -ceq $goal.id })[0]
        $expectedActual = if ($null -eq $goal.actual) { '' } else { [string]$goal.actual }
        Check ($null -ne $node -and
            $node.GetAttribute('data-metric') -ceq $goal.metric -and
            $node.GetAttribute('data-measure') -ceq $goal.measure -and
            $node.GetAttribute('data-op') -ceq $goal.op -and
            $node.GetAttribute('data-target') -ceq [string]$goal.target -and
            $node.GetAttribute('data-actual') -ceq $expectedActual -and
            $node.GetAttribute('data-status') -ceq $goal.status) "$Name goal agreement $($goal.id)"
    }
}

try {
    foreach ($layoutName in 'Desktop', 'Mobile') {
        $cases = @(
            @{ Id='pass'; Overall='pass'; Temp='pass'; Score='pass'; Power='reference' },
            @{ Id='miss'; Overall='fail'; Temp='pass'; Score='fail'; Power='reference' },
            @{ Id='missing'; Overall='unknown'; Temp='pass'; Score='unknown'; Power='reference' },
            @{ Id='observe'; Overall='observe'; Temp='observed'; Score='observed'; Power='observed' },
            @{ Id='conflict'; Overall='incompatible'; Temp='incompatible'; Score='incompatible'; Power='incompatible' },
            @{ Id='failed'; Overall='interrupted'; Temp='interrupted'; Score='interrupted'; Power='interrupted' }
        )
        foreach ($case in $cases) {
            $result = Invoke-Doc (Example-Doc $case.Id) ("$($case.Id)-$layoutName") $layoutName
            $doc = $result.Xml
            Check ($doc.DocumentElement.GetAttribute('data-overall') -eq $case.Overall) "$layoutName $($case.Id) overall"
            Check ((Row $doc 'temp').GetAttribute('data-row-status') -eq $case.Temp) "$layoutName $($case.Id) temp"
            Check ((Row $doc 'score').GetAttribute('data-row-status') -eq $case.Score) "$layoutName $($case.Id) score"
            Check ((Row $doc 'power').GetAttribute('data-row-status') -eq $case.Power) "$layoutName $($case.Id) power"
            $text = Visible-Text $doc
            Check ($text -notmatch 'private sentinel|[A-Za-z]:\\') "$layoutName $($case.Id) private path"
            if ($case.Id -eq 'pass') {
                $before = $doc.SelectSingleNode("//*[@data-metric='temp']/*[local-name()='text' and text()='72 °C']")
                $after = $doc.SelectSingleNode("//*[@data-metric='temp']/*[local-name()='text' and text()='66 °C']")
                Check ($before.GetAttribute('font-weight') -eq '400' -and $before.GetAttribute('fill') -eq '#aebdca' -and
                    $after.GetAttribute('font-weight') -eq '700' -and $after.GetAttribute('fill') -eq '#f0f5fa') "$layoutName before/after emphasis"
                $passGoal = (Row $doc 'score').SelectSingleNode("*[@data-goal-result='1']")
                Check ($passGoal.GetAttribute('data-status') -eq 'pass' -and $passGoal.GetAttribute('data-actual') -eq '-0.8') "$layoutName exact percent"
            }
            if ($case.Id -eq 'observe') {
                Check ($doc.DocumentElement.GetAttribute('data-goal-count') -eq '0') "$layoutName no-goal count"
                Check ($text.Contains('未设定目标，本轮只看实测变化') -and !$text.Contains('未设目标') -and
                    !$text.Contains('仅记录') -and $doc.SelectNodes("//*[@data-next-step='1']").Count -eq 0) "$layoutName unified no-goal note and optional suggestion omitted: $text"
            }
            if ($case.Id -eq 'conflict') {
                Check ((Row $doc 'temp').GetAttribute('data-change') -eq '' -and
                    (Row $doc 'score').GetAttribute('data-change') -eq '') "$layoutName conflict has no change"
            }
            if ($case.Id -eq 'failed') {
                Check ((Row $doc 'temp').GetAttribute('data-before') -eq '72' -and
                    (Row $doc 'temp').GetAttribute('data-after') -eq '' -and
                    (Row $doc 'score').GetAttribute('data-change') -eq '') "$layoutName interrupted has no borrowed value"
            }
        }
    }

    $baseMetrics = @(
        (Metric 'temp' 'GPU 平均温度' '°C' (Valid-Cell '72') (Valid-Cell '67')),
        (Metric 'score' '测试得分' '分' (Valid-Cell '15000') (Valid-Cell '14850') 'relative_percent'),
        (Metric 'power' 'GPU 平均功耗' 'W' (Valid-Cell '520') (Valid-Cell '465'))
    )
    $baseGoals = @(
        (Goal 'temp' 'delta' '<=' '-5' '至少降 5 °C'),
        (Goal 'score' 'relative_delta_percent' '>=' '-1' '降幅 ≤ 1%')
    )
    $boundary = Invoke-Doc (Document $baseMetrics $baseGoals) 'exact-pass-boundary'
    Check ($boundary.Xml.DocumentElement.GetAttribute('data-overall') -eq 'pass' -and
        (Row $boundary.Xml 'score').SelectSingleNode("*[@data-goal-result='1']").GetAttribute('data-actual') -eq '-1') 'exact -1 percent passes inclusive target'

    $strictGoals = @(
        (Goal 'temp' 'delta' '<=' '-5' '至少降 5 °C'),
        (Goal 'score' 'relative_delta_percent' '>' '-1' '降幅严格小于 1%')
    )
    $strict = Invoke-Doc (Document $baseMetrics $strictGoals) 'strict-boundary'
    Check ((Row $strict.Xml 'score').GetAttribute('data-row-status') -eq 'fail') 'strict inequality rejects exact -1 percent'

    $missMetrics = @(
        (Metric 'temp' 'GPU 平均温度' '°C' (Valid-Cell '72') (Valid-Cell '66')),
        (Metric 'score' '测试得分' '分' (Valid-Cell '15000') (Valid-Cell '14849') 'relative_percent'),
        (Metric 'power' 'GPU 平均功耗' 'W' (Valid-Cell '520') (Valid-Cell '465'))
    )
    $roundedTrap = Invoke-Doc (Document $missMetrics $baseGoals) 'rounded-first-trap'
    $trapActual = (Row $roundedTrap.Xml 'score').SelectSingleNode("*[@data-goal-result='1']").GetAttribute('data-actual')
    Check ((Row $roundedTrap.Xml 'score').GetAttribute('data-row-status') -eq 'fail' -and [decimal]::Parse($trapActual, $inv) -lt -1) 'judge before display rounding'

    $raiseMetrics = @(
        $baseMetrics[0],
        (Metric 'score' '测试得分' '分' (Valid-Cell '15000') (Valid-Cell '15030') 'relative_percent'),
        $baseMetrics[2]
    )
    $raise = Invoke-Doc (Document $raiseMetrics $baseGoals) 'small-rise-within-limit'
    Check ((Row $raise.Xml 'score').GetAttribute('data-row-status') -eq 'pass') 'score increase can satisfy a decrease-limit goal'

    $missingTempMetrics = @(
        (Metric 'temp' 'GPU 平均温度' '°C' (Valid-Cell '72') (Valid-Cell '68')),
        (Metric 'score' '测试得分' '分' (Valid-Cell '15000') (Empty-Cell) 'relative_percent'),
        $baseMetrics[2]
    )
    $missingTwo = Invoke-Doc (Document $missingTempMetrics $baseGoals) 'missing-two-goals'
    Check ((Row $missingTwo.Xml 'temp').GetAttribute('data-row-status') -eq 'fail' -and
        (Row $missingTwo.Xml 'score').GetAttribute('data-row-status') -eq 'unknown') 'known fail and unknown goal remain separate'

    $powerMissingMetrics = @(
        $baseMetrics[0], $baseMetrics[1],
        (Metric 'power' 'GPU 平均功耗' 'W' (Valid-Cell '520') (Empty-Cell))
    )
    $powerMissing = Invoke-Doc (Document $powerMissingMetrics $baseGoals) 'reference-missing'
    Check ($powerMissing.Xml.DocumentElement.GetAttribute('data-overall') -eq 'pass' -and
        (Row $powerMissing.Xml 'power').GetAttribute('data-row-status') -eq 'reference') 'missing reference does not affect goals'

    $zeroBaseMetrics = @(
        $baseMetrics[0],
        (Metric 'score' '测试得分' '分' (Valid-Cell '0') (Valid-Cell '15000') 'relative_percent'),
        $baseMetrics[2]
    )
    $zeroBase = Invoke-Doc (Document $zeroBaseMetrics @($baseGoals[0], (Goal 'score' 'relative_delta_percent' '>=' '-1'))) 'zero-base-relative'
    $zeroBaseGoal = (Row $zeroBase.Xml 'score').SelectSingleNode("*[@data-goal-result='1']")
    Check ($zeroBaseGoal.GetAttribute('data-status') -eq 'unknown' -and $zeroBaseGoal.GetAttribute('data-actual') -eq '' -and
        (Row $zeroBase.Xml 'score').GetAttribute('data-change') -notmatch '%') 'zero base uses absolute change and relative goal stays unknown'

    $negativeBaseMetrics = @(
        $baseMetrics[0],
        (Metric 'score' '测试得分' '分' (Valid-Cell '-100') (Valid-Cell '-50') 'relative_percent'),
        $baseMetrics[2]
    )
    $negativeBase = Invoke-Doc (Document $negativeBaseMetrics @($baseGoals[0], (Goal 'score' 'relative_delta_percent' '>=' '-1'))) 'negative-base-relative'
    Check ((Row $negativeBase.Xml 'score').SelectSingleNode("*[@data-goal-result='1']").GetAttribute('data-status') -eq 'unknown' -and
        (Row $negativeBase.Xml 'score').GetAttribute('data-change') -notmatch '%') 'negative base keeps relative goal unknown'

    $validZeroMetrics = @(
        $baseMetrics[0],
        (Metric 'score' '测试得分' '分' (Valid-Cell '15000') (Valid-Cell '0') 'relative_percent'),
        $baseMetrics[2]
    )
    $validZero = Invoke-Doc (Document $validZeroMetrics $baseGoals) 'valid-zero-after'
    Check ((Row $validZero.Xml 'score').GetAttribute('data-after') -eq '0' -and
        (Row $validZero.Xml 'score').GetAttribute('data-change') -match '100%') 'valid zero remains measured and yields -100 percent'

    $afterGoal66 = @((Goal 'temp' 'after_value' '<=' '66' '调整后 ≤ 66 °C'))
    $temp66 = Metric 'temp' 'GPU 平均温度' '°C' (Valid-Cell '72') (Valid-Cell '66')
    $value66 = Invoke-Doc (Document @($temp66) $afterGoal66) 'after-value-inclusive'
    $strict66 = Invoke-Doc (Document @($temp66) @((Goal 'temp' 'after_value' '<' '66' '调整后 ＜ 66 °C'))) 'after-value-strict'
    Check ($value66.Xml.DocumentElement.GetAttribute('data-overall') -eq 'pass' -and
        $strict66.Xml.DocumentElement.GetAttribute('data-overall') -eq 'fail') "after-value inclusive and strict operators: $($value66.Xml.DocumentElement.GetAttribute('data-overall'))/$($strict66.Xml.DocumentElement.GetAttribute('data-overall'))"

    $percentMetric = Metric 'rate' '渲染占比' '%' (Valid-Cell '50') (Valid-Cell '53') 'percentage_point'
    $percentResult = Invoke-Doc (Document @($percentMetric) @((Goal 'rate' 'percentage_point_delta' '>=' '2' '提高至少 2 个百分点'))) 'percentage-points'
    Check ((Row $percentResult.Xml 'rate').GetAttribute('data-change') -eq '+3 pp' -and
        (Row $percentResult.Xml 'rate').GetAttribute('data-row-status') -eq 'pass') 'percentage values compare in percentage points'

    $multiGoal = Invoke-Doc (Document @($temp66) @($baseGoals[0], (Goal 'temp' 'after_value' '<=' '66' '调整后 ≤ 66 °C'))) 'multiple-goals-one-metric'
    Check ((Row $multiGoal.Xml 'temp').SelectNodes("*[@data-goal-result='1']").Count -eq 2 -and
        (Row $multiGoal.Xml 'temp').GetAttribute('data-row-status') -eq 'pass') 'dynamic multiple goals on one metric'

    $microMetric = Metric 'small' '微小读数' 'V' (Valid-Cell '0.000001010') (Valid-Cell '0.000001011')
    $micro = Invoke-Doc (Document @($microMetric) @((Goal 'small' 'delta' '>=' '0.000000001' '至少增加 1E-9 V'))) 'micro-difference'
    Check ((Row $micro.Xml 'small').GetAttribute('data-before') -eq '0.00000101' -and
        (Row $micro.Xml 'small').GetAttribute('data-after') -eq '0.000001011' -and
        (Row $micro.Xml 'small').GetAttribute('data-change') -match 'E-9') 'micro nonzero difference remains visible and exact in data'

    $unknownDoc = Document @($baseMetrics[0]) @($baseGoals[0])
    $unknownDoc.comparison.state = 'unknown'
    $unknownDoc.comparison.reason = '窗口尚未确认'
    $unknownResult = Invoke-Doc $unknownDoc 'unknown-comparison'
    Check ($unknownResult.Xml.DocumentElement.GetAttribute('data-overall') -eq 'unknown' -and
        (Row $unknownResult.Xml 'temp').GetAttribute('data-change') -eq '') 'unknown comparison stays unknown'

    $mismatchDoc = Document @($baseMetrics[0]) @($baseGoals[0])
    $mismatchDoc.comparison.afterConditions = Conditions '中'
    $mismatchResult = Invoke-Doc $mismatchDoc 'matched-declaration-mismatch'
    Check ($mismatchResult.Xml.DocumentElement.GetAttribute('data-overall') -eq 'incompatible' -and
        (Row $mismatchResult.Xml 'temp').GetAttribute('data-row-status') -eq 'incompatible') 'matched declaration with conflicting conditions is incompatible'

    $manyMetrics = @()
    for ($i = 1; $i -le 11; $i++) {
        $label = "Long metric $i 很长的动态指标名称用于跨页与换行检查 ABCDEFGHIJKLMNOPQRSTUVWXYZ $i"
        $manyMetrics += Metric "m$i" $label 'u.per.m' (Valid-Cell ([string](100 + $i))) (Valid-Cell ([string](99 + $i)))
    }
    $manyDoc = Document $manyMetrics @((Goal 'm1' 'delta' '<=' '-0.5' '至少下降 0.5 unit')) '跨页与长标签'
    $manyDoc.presentation.lead = '这是一段较长的结果说明，用于验证动态行数、跨页、中英文混排以及没有建议区时的紧凑高度。'
    $manyDesktop = Invoke-Doc $manyDoc 'many-desktop' 'Desktop'
    $manyMobile = Invoke-Doc $manyDoc 'many-mobile' 'Mobile'
    Check ((@($manyDesktop.Xml.SelectNodes("//*[@data-row='1']")).Count -eq 11 -and
        [int]$manyDesktop.Xml.DocumentElement.GetAttribute('data-page-count') -gt 1) -and
        (@($manyMobile.Xml.SelectNodes("//*[@data-row='1']")).Count -eq 11 -and
        [int]$manyMobile.Xml.DocumentElement.GetAttribute('data-page-count') -gt 1)) 'dynamic rows paginate without loss'

    $afterOnly = Document @(
        (Metric 'temp' 'GPU 平均温度' '°C' (Empty-Cell) (Valid-Cell '66'))
    ) @((Goal 'temp' 'after_value' '<=' '66' '调整后 ≤ 66 °C'))
    $afterOnly.presentation.forOverall = 'pass'
    $afterOnlyResult = Invoke-Doc $afterOnly 'after-value-without-before'
    Check ($afterOnlyResult.Xml.DocumentElement.GetAttribute('data-overall') -eq 'pass' -and
        (Row $afterOnlyResult.Xml 'temp').GetAttribute('data-row-status') -eq 'pass' -and
        (Row $afterOnlyResult.Xml 'temp').GetAttribute('data-before') -eq '' -and
        (Row $afterOnlyResult.Xml 'temp').GetAttribute('data-after') -eq '66') 'after_value goal does not require before value'

    foreach ($relativeCase in @(
        @{ Name='relative-zero'; Before='0'; After='12'; Expected='+12 分' },
        @{ Name='relative-negative'; Before='-20'; After='-12'; Expected='+8 分' }
    )) {
        $relativeDoc = Document @(
            (Metric 'score' '测试得分' '分' (Valid-Cell $relativeCase.Before) (Valid-Cell $relativeCase.After) 'relative_percent')
        ) @((Goal 'score' 'relative_delta_percent' '>=' '-1' '降幅 ≤ 1%'))
        $relativeResult = Invoke-Doc $relativeDoc $relativeCase.Name
        Check ((Row $relativeResult.Xml 'score').GetAttribute('data-change') -eq $relativeCase.Expected -and
            (Row $relativeResult.Xml 'score').GetAttribute('data-row-status') -eq 'unknown' -and
            (Row $relativeResult.Xml 'score').SelectSingleNode("*[@data-goal-result='1']").GetAttribute('data-status') -eq 'unknown') "$($relativeCase.Name) keeps absolute change and unknown relative goal"
    }

    $roundingMetric = Metric 'temp' 'GPU 平均温度' '°C' (Valid-Cell '72') (Valid-Cell '66.0000001')
    $rounding = Invoke-Doc (Document @($roundingMetric) @((Goal 'temp' 'after_value' '<=' '66' '调整后 ≤ 66 °C'))) 'critical-visible-precision'
    $roundingText = Visible-Text $rounding.Xml
    Check ($rounding.Xml.DocumentElement.GetAttribute('data-overall') -eq 'fail' -and
        $roundingText.Contains('66.0000001 °C')) 'critical value raises visible precision to explain failure'

    $badPercentageMetric = Metric 'power' '平均功耗' 'W' (Valid-Cell '520') (Valid-Cell '465') 'percentage_point'
    $null = Invoke-Doc (Document @($badPercentageMetric) @()) 'percentage-point-wrong-unit' 'Desktop' 2

    $percentMetric = Metric 'rate' '利用率' '%' (Valid-Cell '60') (Valid-Cell '65') 'percentage_point'
    $percentDoc = Document @($percentMetric) @((Goal 'rate' 'percentage_point_delta' '>=' '5' '至少提高 5 个百分点'))
    $percentDoc.presentation.forOverall = 'pass'
    $percentResult = Invoke-Doc $percentDoc 'nonpercent-metric'
    Check ((Row $percentResult.Xml 'rate').GetAttribute('data-change') -eq '+5 pp' -and
        (Row $percentResult.Xml 'rate').GetAttribute('data-row-status') -eq 'pass') 'percentage metric uses pp and deterministic result'

    $stale = Example-Doc 'pass'
    $stale.metrics[1].after.value = '14790'
    $stale.presentation.title = '两项目标都达到了'
    $stale.presentation.lead = '得分下降 0.8%，在 1% 以内。'
    $stale.presentation.nextStep = [ordered]@{ heading = '下一步'; body = '可以先停在这一轮。'; note = '旧建议' }
    $staleResult = Invoke-Doc $stale 'stale-agent-title'
    $staleText = Visible-Text $staleResult.Xml
    Check ($staleResult.Xml.DocumentElement.GetAttribute('data-overall') -eq 'fail' -and
        $staleResult.Xml.DocumentElement.GetAttribute('data-core-title') -eq '本轮未达到全部必要目标' -and
        $staleResult.Xml.DocumentElement.GetAttribute('data-narrative-state') -eq 'ignored-unbound' -and
        !$staleText.Contains('两项目标都达到了') -and !$staleText.Contains('可以先停在这一轮') -and
        $staleResult.Xml.SelectNodes("//*[@data-next-step='1']").Count -eq 0) 'stale narrative cannot override deterministic verdict'

    $bindingCases = @(
        @{ Name='bound-pass-actual-fail'; Base='pass'; Mutate='pass-to-fail'; Expected='ignored-unbound' },
        @{ Name='bound-fail-actual-pass'; Base='miss'; Mutate='fail-to-pass'; Expected='ignored-unbound' },
        @{ Name='bound-unknown-actual-pass'; Base='missing'; Mutate='unknown-to-pass'; Expected='ignored-unbound' },
        @{ Name='bound-incompatible-actual-fail'; Base='conflict'; Mutate='incompatible-to-fail'; Expected='ignored-unbound' },
        @{ Name='bound-interrupted-actual-unknown'; Base='failed'; Mutate='interrupted-to-unknown'; Expected='ignored-unbound' },
        @{ Name='bound-observe-actual-pass'; Base='observe'; Mutate='observe-to-pass'; Expected='ignored-unbound' }
    )
    foreach ($binding in $bindingCases) {
        $bindingDoc = Example-Doc $binding.Base
        $bindingDoc.presentation.Remove('title')
        $bindingDoc.presentation.Remove('nextStep')
        $bindingDoc.presentation.lead = "不应显示-$($binding.Name)"
        switch ($binding.Mutate) {
            'pass-to-fail' { $bindingDoc.metrics[1].after.value = '14790' }
            'fail-to-pass' { $bindingDoc.metrics[1].after.value = '14880' }
            'unknown-to-pass' { $bindingDoc.metrics[1].after = Valid-Cell '14880' }
            'incompatible-to-fail' { $bindingDoc.presentation.forOverall = 'fail' }
            'interrupted-to-unknown' { $bindingDoc.presentation.forOverall = 'unknown' }
            'observe-to-pass' { $bindingDoc.presentation.forOverall = 'pass' }
        }
        $bindingResult = Invoke-Doc $bindingDoc $binding.Name
        $bindingText = Visible-Text $bindingResult.Xml
        Check ($bindingResult.Xml.DocumentElement.GetAttribute('data-narrative-state') -eq $binding.Expected -and
            !$bindingText.Contains("不应显示-$($binding.Name)")) "$($binding.Name) explicit conflict rejects lead"
    }

    $unboundDescription = Example-Doc 'pass'
    $unboundDescription.presentation.Remove('title')
    $unboundDescription.presentation.Remove('nextStep')
    $unboundDescription.presentation.Remove('forOverall')
    $unboundDescription.presentation.lead = '未绑定纯描述应保留'
    $unboundResult = Invoke-Doc $unboundDescription 'unbound-description'
    Check ($unboundResult.Xml.DocumentElement.GetAttribute('data-narrative-state') -eq 'accepted-description' -and
        (Visible-Text $unboundResult.Xml).Contains('未绑定纯描述应保留')) 'unbound pure description remains accepted'

    $boundDescription = Example-Doc 'pass'
    $boundDescription.presentation.Remove('title')
    $boundDescription.presentation.Remove('nextStep')
    $boundDescription.presentation.forOverall = 'pass'
    $boundDescription.presentation.lead = '正确绑定说明应保留'
    $boundResult = Invoke-Doc $boundDescription 'bound-description'
    Check ($boundResult.Xml.DocumentElement.GetAttribute('data-narrative-state') -eq 'accepted-bound' -and
        (Visible-Text $boundResult.Xml).Contains('正确绑定说明应保留')) 'correctly bound description remains accepted'

    $longLead = Example-Doc 'pass'
    $longLead.presentation.Remove('nextStep')
    $longLead.presentation.Remove('title')
    $longLead.presentation.Remove('forOverall')
    $longLead.presentation.lead = ('同一负载下核对功耗温度与得分变化' * 8)
    $longLeadMobile = Invoke-Doc $longLead 'long-lead-mobile' 'Mobile'
    $headerNode = $longLeadMobile.Xml.SelectSingleNode("//*[local-name()='text' and text()='指标']")
    $firstRowNode = (Row $longLeadMobile.Xml 'temp').SelectSingleNode("*[local-name()='text']")
    Check ($longLeadMobile.Xml.DocumentElement.GetAttribute('data-narrative-state') -eq 'accepted-description' -and
        [double]::Parse($headerNode.y, $inv) -gt 150 -and
        [double]::Parse($firstRowNode.y, $inv) -gt [double]::Parse($headerNode.y, $inv)) 'long mobile lead moves table header and rows together'

    $longGoalLabel = '调整后平均温度须 ≤ 66.0000001 摄氏度 & 同时确认功耗不超过 224.000 瓦特且长时间运行保持稳定'
    $mobileLongGoal = Example-Doc 'pass'
    $mobileLongGoal.metrics[0].after = Valid-Cell '66.0000001'
    $mobileLongGoal.goals[0] = Goal 'temp' 'after_value' '<=' '66.0000001' $longGoalLabel
    $mobileLongGoalResult = Invoke-Doc $mobileLongGoal 'mobile-long-critical-goal' 'Mobile'
    $longGoalNodes = @((Row $mobileLongGoalResult.Xml 'temp').SelectNodes("./*[local-name()='text' and @x='18' and @font-size='11']"))
    Check ($longGoalNodes.Count -ge 2) 'long mobile goal text wraps'
    foreach ($goalTextNode in $longGoalNodes) {
        Check ((Estimated-Text-Width $goalTextNode.InnerText 11) -le 224.0001) 'long mobile goal fits 224 px budget'
    }
    $visibleGoal = ((($longGoalNodes | ForEach-Object { $_.InnerText }) -join '') -replace '\s', '')
    Check ($visibleGoal -ceq ($longGoalLabel -replace '\s', '')) 'long mobile goal text complete'

    $roundingMobileDoc = Document @($roundingMetric) @((Goal 'temp' 'after_value' '<=' '66' '调整后 ≤ 66 °C'))
    $roundingMobile = Invoke-Doc $roundingMobileDoc 'critical-visible-precision-mobile' 'Mobile'
    $roundingMobileText = Visible-Text $roundingMobile.Xml
    Check ($roundingMobile.Xml.DocumentElement.GetAttribute('data-overall') -eq 'fail' -and
        $roundingMobileText.Contains('66.0000001 °C') -and $roundingMobileText.Contains('调整后 ≤ 66 °C') -and
        $roundingMobileText -notmatch '(?i)\b(?:NaN|Infinity)\b|∞') 'mobile critical decimal remains complete and finite'

    $suggested = Example-Doc 'pass'
    $suggested.presentation.nextStep = [ordered]@{ heading = '下一步'; body = '由 Agent 根据用户意图填入。'; note = '渲染器不生成建议。' }
    $suggestionResult = Invoke-Doc $suggested 'optional-suggestion-present'
    $suggested.presentation.Remove('nextStep')
    $noSuggestionResult = Invoke-Doc $suggested 'optional-suggestion-absent'
    Check ($suggestionResult.Xml.SelectNodes("//*[@data-next-step='1']").Count -eq 1 -and
        $noSuggestionResult.Xml.SelectNodes("//*[@data-next-step='1']").Count -eq 0) 'Agent suggestion is optional presentation only'

    $escapedMetric = Metric 'escaped' '温度 & 功耗' 'W' (Valid-Cell '10') (Valid-Cell '9')
    $escaped = Invoke-Doc (Document @($escapedMetric) @((Goal 'escaped' 'delta' '<=' '-1' '至少降 1 W'))) 'xml-escape'
    Check ((Visible-Text $escaped.Xml).Contains('温度 & 功耗')) 'XML special characters remain text'

    $active = Example-Doc 'pass'
    $active.presentation.title = '<script>alert(1)</script>'
    $null = Invoke-Doc $active 'active-content' 'Desktop' 2
    $private = Example-Doc 'pass'
    $private.presentation.title = 'C:\private sentinel'
    $null = Invoke-Doc $private 'private-path' 'Desktop' 2
    $badInterrupted = Example-Doc 'pass'
    $badInterrupted.afterRun.status = 'interrupted'
    $badInterrupted.afterRun.reason = '中断但仍带有效值'
    $null = Invoke-Doc $badInterrupted 'interrupted-valid-after' 'Desktop' 2
    $badOp = Example-Doc 'pass'
    $badOp.goals[0].op = '=='
    $null = Invoke-Doc $badOp 'unsupported-operator' 'Desktop' 2

    $overwrite = Invoke-Doc (Example-Doc 'pass') 'overwrite'
    $beforeHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $overwrite.Output).Hash
    $again = Invoke-Render $overwrite.Input $overwrite.Output 'Desktop'
    Check ($again.Code -eq 2 -and (Get-FileHash -Algorithm SHA256 -LiteralPath $overwrite.Output).Hash -eq $beforeHash) 'no overwrite'

    $largeInput = Join-Path $dir 'large.json'
    $largeOutput = Join-Path $dir 'large.svg'
    [IO.File]::WriteAllText($largeInput, (' ' * 1048577), [Text.UTF8Encoding]::new($false))
    $large = Invoke-Render $largeInput $largeOutput 'Desktop'
    Check ($large.Code -eq 2 -and !(Test-Path -LiteralPath $largeOutput)) 'input size bound'

    $summaryPass = Invoke-Summary (Example-Doc 'pass') 'summary-pass'
    Check ($summaryPass.Bytes -lt 10240) 'summary typical output stays compact'
    $passSummaryDesktop = Invoke-Doc (Example-Doc 'pass') 'summary-pass-desktop' 'Desktop'
    $passSummaryMobile = Invoke-Doc (Example-Doc 'pass') 'summary-pass-mobile' 'Mobile'
    Assert-SummarySvgAgreement $summaryPass.Json $passSummaryDesktop.Xml 'summary-pass-desktop'
    Assert-SummarySvgAgreement $summaryPass.Json $passSummaryMobile.Xml 'summary-pass-mobile'
    Check ($summaryPass.Json.overall -ceq 'pass' -and
        $summaryPass.Json.afterRun.status -ceq 'completed' -and $null -eq $summaryPass.Json.afterRun.reasonCode -and
        $summaryPass.Json.comparison.declaredState -ceq 'matched' -and
        $summaryPass.Json.comparison.effectiveState -ceq 'matched' -and
        $null -eq $summaryPass.Json.comparison.reasonCode) 'summary pass top state'
    $summaryTemp = Summary-Metric $summaryPass.Json 'temp'
    $summaryScore = Summary-Metric $summaryPass.Json 'score'
    $summaryPower = Summary-Metric $summaryPass.Json 'power'
    Check (($summaryTemp.PSObject.Properties.Name -join ',') -ceq
        'key,label,unit,definition,changeMode,before,after,changes,rowStatus' -and
        ($summaryTemp.changes.PSObject.Properties.Name -join ',') -ceq 'absolute,relativePercent,percentagePoint' -and
        ($summaryTemp.before.PSObject.Properties.Name -join ',') -ceq 'status,value,reason') 'summary metric/cell/changes shape'
    Check ($summaryTemp.label -ceq 'GPU 平均温度' -and $summaryTemp.unit -ceq '°C' -and
        $summaryTemp.definition -ceq '同一模拟指标口径' -and $summaryTemp.changeMode -ceq 'absolute' -and
        $summaryTemp.before.status -ceq 'valid' -and $summaryTemp.before.value -ceq '72' -and
        $summaryTemp.after.status -ceq 'valid' -and $summaryTemp.after.value -ceq '66' -and
        $summaryTemp.changes.absolute.status -ceq 'available' -and $summaryTemp.changes.absolute.value -ceq '-6' -and
        $summaryTemp.changes.absolute.unit -ceq '°C' -and
        $summaryTemp.changes.relativePercent.status -ceq 'not-requested' -and $null -eq $summaryTemp.changes.relativePercent.value -and
        $summaryTemp.changes.percentagePoint.status -ceq 'not-requested' -and $summaryTemp.rowStatus -ceq 'pass') 'summary absolute metric exact values'
    Check ($summaryScore.before.value -ceq '15000' -and $summaryScore.after.value -ceq '14880' -and
        $summaryScore.changes.absolute.status -ceq 'not-requested' -and $null -eq $summaryScore.changes.absolute.value -and
        $summaryScore.changes.absolute.unit -ceq '分' -and
        $summaryScore.changes.relativePercent.status -ceq 'available' -and $summaryScore.changes.relativePercent.value -ceq '-0.8' -and
        $summaryPower.changes.absolute.value -ceq '-55' -and $summaryPower.rowStatus -ceq 'reference') 'summary relative and reference metrics'
    Check ($summaryPass.Json.goals.Count -eq 2 -and
        ($summaryPass.Json.goals[0].PSObject.Properties.Name -join ',') -ceq 'id,metric,measure,op,target,actual,status' -and
        $summaryPass.Json.goals[0].id -ceq 'g1' -and $summaryPass.Json.goals[0].metric -ceq 'temp' -and
        $summaryPass.Json.goals[0].measure -ceq 'delta' -and $summaryPass.Json.goals[0].op -ceq '<=' -and
        $summaryPass.Json.goals[0].target -ceq '-5' -and $summaryPass.Json.goals[0].actual -ceq '-6' -and
        $summaryPass.Json.goals[0].status -ceq 'pass' -and
        $summaryPass.Json.goals[1].actual -ceq '-0.8' -and $summaryPass.Json.goals[1].status -ceq 'pass') 'summary goals preserve order and Decimal actuals'

    foreach ($summaryCase in @(
        @{ Id='miss'; Overall='fail'; Score='fail' },
        @{ Id='missing'; Overall='unknown'; Score='unknown' },
        @{ Id='observe'; Overall='observe'; Score='observed' },
        @{ Id='conflict'; Overall='incompatible'; Score='incompatible' },
        @{ Id='failed'; Overall='interrupted'; Score='interrupted' }
    )) {
        $caseSummary = Invoke-Summary (Example-Doc $summaryCase.Id) ("summary-$($summaryCase.Id)")
        $caseSvg = Invoke-Doc (Example-Doc $summaryCase.Id) ("summary-svg-$($summaryCase.Id)") 'Desktop'
        Assert-SummarySvgAgreement $caseSummary.Json $caseSvg.Xml "summary-$($summaryCase.Id)"
        Check ($caseSummary.Json.overall -ceq $summaryCase.Overall -and
            (Summary-Metric $caseSummary.Json 'score').rowStatus -ceq $summaryCase.Score) "summary $($summaryCase.Id) states"
        switch ($summaryCase.Id) {
            'missing' {
                $metric = Summary-Metric $caseSummary.Json 'score'
                Check ($metric.after.status -ceq 'missing' -and $null -eq $metric.after.value -and
                    $metric.changes.absolute.status -ceq 'not-requested' -and $null -eq $metric.changes.absolute.value -and
                    $metric.changes.relativePercent.status -ceq 'unavailable' -and
                    $metric.changes.relativePercent.reasonCode -ceq 'after-missing' -and
                    (Summary-Metric $caseSummary.Json 'temp').rowStatus -ceq 'pass') 'summary missing limits only dependent metric'
            }
            'observe' {
                Check ($caseSummary.Json.goals.Count -eq 0 -and @($caseSummary.Json.metrics | Where-Object { $_.rowStatus -ceq 'observed' }).Count -eq 3) 'summary no goals remains objective observation'
            }
            'conflict' {
                Check ($caseSummary.Json.comparison.declaredState -ceq 'different' -and
                    $caseSummary.Json.comparison.effectiveState -ceq 'different' -and
                    $caseSummary.Json.comparison.reasonCode -ceq 'declared-different' -and
                    $caseSummary.Json.comparison.reason -ceq '调整前高画质，调整后中画质' -and
                    (Summary-Metric $caseSummary.Json 'temp').changes.absolute.reasonCode -ceq 'comparison-different' -and
                    @($caseSummary.Json.goals | Where-Object { $_.status -ceq 'incompatible' -and $null -eq $_.actual }).Count -eq 2) 'summary explicit condition conflict'
            }
            'failed' {
                $metric = Summary-Metric $caseSummary.Json 'temp'; $goal = Summary-Goal $caseSummary.Json 'g1'
                Check ($caseSummary.Json.afterRun.status -ceq 'interrupted' -and
                    $caseSummary.Json.afterRun.reasonCode -ceq 'after-run-interrupted' -and
                    $caseSummary.Json.afterRun.reason -ceq '模拟测试中断' -and
                    $metric.before.status -ceq 'valid' -and $metric.before.value -ceq '72' -and
                    $metric.changes.absolute.status -ceq 'unavailable' -and
                    $metric.changes.absolute.reasonCode -ceq 'after-run-interrupted' -and
                    $null -eq $goal.actual -and $goal.status -ceq 'interrupted') 'summary interrupted preserves before and suppresses change'
            }
        }
    }

    $summaryConflictDoc = Example-Doc 'pass'
    $summaryConflictDoc.comparison.afterConditions = Conditions '中'
    $summaryConflict = Invoke-Summary $summaryConflictDoc 'summary-matched-declaration-conflict'
    $summaryConflictSvg = Invoke-Doc $summaryConflictDoc 'summary-matched-conflict-svg' 'Mobile'
    Assert-SummarySvgAgreement $summaryConflict.Json $summaryConflictSvg.Xml 'summary-matched-conflict'
    Check ($summaryConflict.Json.overall -ceq 'incompatible' -and
        $summaryConflict.Json.comparison.declaredState -ceq 'matched' -and
        $summaryConflict.Json.comparison.effectiveState -ceq 'incompatible' -and
        $summaryConflict.Json.comparison.reasonCode -ceq 'matched-declaration-conflict' -and
        $summaryConflict.Json.comparison.reason.Length -gt 0 -and
        (Summary-Metric $summaryConflict.Json 'temp').changes.absolute.reasonCode -ceq 'comparison-incompatible' -and
        @($summaryConflict.Json.goals | Where-Object { $_.status -ceq 'incompatible' }).Count -eq 2) 'summary uses effective matched conflict state'

    $operatorMetric = Metric 'temp' 'GPU 平均温度' '°C' (Valid-Cell '72') (Valid-Cell '66')
    $operatorDoc = Document @($operatorMetric) @(
        (Goal 'temp' 'after_value' '<' '66'),
        (Goal 'temp' 'after_value' '<=' '66'),
        (Goal 'temp' 'after_value' '>' '66'),
        (Goal 'temp' 'after_value' '>=' '66')
    )
    $operatorSummary = Invoke-Summary $operatorDoc 'summary-operators-multi-goals'
    $operatorSvg = Invoke-Doc $operatorDoc 'summary-operators-svg' 'Desktop'
    Assert-SummarySvgAgreement $operatorSummary.Json $operatorSvg.Xml 'summary-operators'
    $operatorStatuses = @($operatorSummary.Json.goals | ForEach-Object { $_.status }) -join ','
    $operatorOps = @($operatorSummary.Json.goals | ForEach-Object { $_.op }) -join ','
    Check ($operatorSummary.Json.goals.Count -eq 4 -and $operatorOps -ceq '<,<=,>,>=' -and
        $operatorStatuses -ceq 'fail,pass,fail,pass' -and
        @($operatorSummary.Json.goals | Where-Object { $_.metric -ceq 'temp' -and $_.actual -ceq '66' }).Count -eq 4 -and
        $operatorSummary.Json.overall -ceq 'fail') 'summary keeps all same-metric goals and strict operators'

    $afterOnlySummaryDoc = Document @(
        (Metric 'temp' 'GPU 平均温度' '°C' (Empty-Cell) (Valid-Cell '66'))
    ) @((Goal 'temp' 'after_value' '<=' '66'))
    $afterOnlySummaryDoc.presentation.forOverall = 'pass'
    $afterOnlySummary = Invoke-Summary $afterOnlySummaryDoc 'summary-after-only'
    $afterOnlySummarySvg = Invoke-Doc $afterOnlySummaryDoc 'summary-after-only-svg' 'Desktop'
    $afterOnlyMetric = Summary-Metric $afterOnlySummary.Json 'temp'
    Assert-SummarySvgAgreement $afterOnlySummary.Json $afterOnlySummarySvg.Xml 'summary-after-only'
    Check ($afterOnlyMetric.before.status -ceq 'missing' -and $null -eq $afterOnlyMetric.before.value -and
        $afterOnlyMetric.after.status -ceq 'valid' -and $afterOnlyMetric.after.value -ceq '66' -and
        $afterOnlyMetric.changes.absolute.status -ceq 'unavailable' -and $afterOnlyMetric.changes.absolute.reasonCode -ceq 'before-missing' -and
        $afterOnlyMetric.rowStatus -ceq 'pass' -and $afterOnlySummary.Json.goals[0].actual -ceq '66' -and
        $afterOnlySummary.Json.overall -ceq 'pass') 'summary after_value works with missing before'

    foreach ($relativeSummaryCase in @(
        @{ Name='summary-relative-zero'; Before='0'; After='12'; Delta='12' },
        @{ Name='summary-relative-negative'; Before='-20'; After='-12'; Delta='8' }
    )) {
        $relativeSummaryDoc = Document @(
            (Metric 'score' '测试得分' '分' (Valid-Cell $relativeSummaryCase.Before) (Valid-Cell $relativeSummaryCase.After) 'relative_percent')
        ) @((Goal 'score' 'relative_delta_percent' '>=' '-1'))
        $relativeSummary = Invoke-Summary $relativeSummaryDoc $relativeSummaryCase.Name
        $relativeSummaryMetric = Summary-Metric $relativeSummary.Json 'score'
        Check ($relativeSummaryMetric.changes.absolute.status -ceq 'available' -and
            $relativeSummaryMetric.changes.absolute.value -ceq $relativeSummaryCase.Delta -and
            $relativeSummaryMetric.changes.relativePercent.status -ceq 'unavailable' -and
            $null -eq $relativeSummaryMetric.changes.relativePercent.value -and
            $relativeSummaryMetric.changes.relativePercent.reasonCode -ceq 'nonpositive-base' -and
            $null -eq $relativeSummary.Json.goals[0].actual -and $relativeSummary.Json.goals[0].status -ceq 'unknown' -and
            $relativeSummary.Json.overall -ceq 'unknown') "$($relativeSummaryCase.Name) suppresses fake relative rate"
    }

    $realZeroDoc = Document @(
        (Metric 'score' '测试得分' '分' (Valid-Cell '15000') (Valid-Cell '0.000') 'relative_percent')
    ) @((Goal 'score' 'relative_delta_percent' '>=' '-1'))
    $realZeroSummary = Invoke-Summary $realZeroDoc 'summary-real-zero'
    $realZeroMetric = Summary-Metric $realZeroSummary.Json 'score'
    $realZeroSvg = Invoke-Doc $realZeroDoc 'summary-real-zero-svg' 'Desktop'
    Assert-SummarySvgAgreement $realZeroSummary.Json $realZeroSvg.Xml 'summary-real-zero'
    Check ($realZeroMetric.after.status -ceq 'valid' -and $realZeroMetric.after.value -ceq '0' -and
        $realZeroMetric.changes.absolute.status -ceq 'not-requested' -and $null -eq $realZeroMetric.changes.absolute.value -and
        $realZeroMetric.changes.relativePercent.value -ceq '-100' -and
        $realZeroSummary.Json.goals[0].actual -ceq '-100' -and $realZeroSummary.Json.goals[0].status -ceq 'fail' -and
        $realZeroSummary.Json.overall -ceq 'fail') 'summary preserves measured zero'

    $bothDoc = Document @(
        (Metric 'score' '测试得分' '分' (Valid-Cell '15000') (Valid-Cell '14880') 'both')
    ) @()
    $bothDoc.presentation.forOverall = 'observe'
    $bothSummary = Invoke-Summary $bothDoc 'summary-both-change'
    $bothMetric = Summary-Metric $bothSummary.Json 'score'
    Check ($bothMetric.changes.absolute.value -ceq '-120' -and
        $bothMetric.changes.relativePercent.value -ceq '-0.8' -and
        $bothMetric.changes.percentagePoint.status -ceq 'not-requested' -and $bothSummary.Json.overall -ceq 'observe') 'summary both change mode'

    $ppSummaryDoc = Document @(
        (Metric 'rate' '利用率' '%' (Valid-Cell '60') (Valid-Cell '65') 'percentage_point')
    ) @((Goal 'rate' 'percentage_point_delta' '>=' '5'))
    $ppSummaryDoc.presentation.forOverall = 'pass'
    $ppSummary = Invoke-Summary $ppSummaryDoc 'summary-percentage-point'
    $ppSummarySvg = Invoke-Doc $ppSummaryDoc 'summary-percentage-point-svg' 'Desktop'
    Assert-SummarySvgAgreement $ppSummary.Json $ppSummarySvg.Xml 'summary-percentage-point'
    $ppMetric = Summary-Metric $ppSummary.Json 'rate'
    Check ($ppMetric.changes.absolute.status -ceq 'not-requested' -and
        $ppMetric.changes.relativePercent.status -ceq 'not-requested' -and
        $ppMetric.changes.percentagePoint.status -ceq 'available' -and $ppMetric.changes.percentagePoint.value -ceq '5' -and
        $ppSummary.Json.goals[0].actual -ceq '5' -and $ppSummary.Json.goals[0].status -ceq 'pass' -and
        $ppSummary.Json.overall -ceq 'pass') 'summary percentage-point metric'

    $precisionSummaryDoc = Example-Doc 'miss'
    $precisionSummaryDoc.metrics[1].after.value = '14849'
    $precisionSummary = Invoke-Summary $precisionSummaryDoc 'summary-relative-precision'
    $precisionMetric = Summary-Metric $precisionSummary.Json 'score'
    $precisionSvg = Invoke-Doc $precisionSummaryDoc 'summary-relative-precision-svg' 'Desktop'
    Assert-SummarySvgAgreement $precisionSummary.Json $precisionSvg.Xml 'summary-relative-precision'
    $expectedPreciseRelative = ((([decimal]'14849' - [decimal]'15000') / [decimal]'15000') * [decimal]100).ToString('0.############################', $inv)
    $precisionText = Visible-Text $precisionSvg.Xml
    Check ($expectedPreciseRelative.Length -gt 12 -and
        $precisionMetric.changes.relativePercent.value -ceq $expectedPreciseRelative -and
        $precisionSummary.Json.goals[1].actual -ceq $expectedPreciseRelative -and
        $precisionText.Contains('−1.006666667%') -and $precisionText -notmatch [regex]::Escape($expectedPreciseRelative + '%')) 'summary keeps exact Decimal while SVG display rounds'

    $specialLabel = '温度 & 功耗 模拟值'
    $specialDefinition = '同一设备 固定负载（中文 空格 特殊字符）'
    $specialMetric = Metric 'special' $specialLabel '°C' (Valid-Cell '72.0000001') (Valid-Cell '66.0000001')
    $specialMetric.definition = $specialDefinition
    $specialSummaryDoc = Document @($specialMetric) @((Goal 'special' 'after_value' '<=' '66.0000001' '中文 空格 & 目标'))
    $specialSummaryDoc.presentation = [ordered]@{
        forOverall = 'pass'; title = 'AGENT_TITLE_SENTINEL_7f3a'
        lead = 'AGENT_LEAD_SENTINEL_7f3a'
        nextStep = [ordered]@{ heading = 'AGENT_NEXT_SENTINEL_7f3a'; body = 'AGENT_BODY_SENTINEL_7f3a'; note = 'AGENT_NOTE_SENTINEL_7f3a' }
    }
    $specialSummary = Invoke-Summary $specialSummaryDoc 'summary-chinese-special-decimal'
    $specialMetricSummary = Summary-Metric $specialSummary.Json 'special'
    Check ($specialMetricSummary.label -ceq $specialLabel -and $specialMetricSummary.definition -ceq $specialDefinition -and
        $specialMetricSummary.changes.absolute.value -ceq '-6' -and
        $specialMetricSummary.after.value -ceq '66.0000001' -and
        $specialSummary.Json.goals[0].target -ceq '66.0000001' -and $specialSummary.Json.goals[0].actual -ceq '66.0000001' -and
        $specialSummary.Json.goals[0].status -ceq 'pass') 'summary Chinese spaces special chars critical decimals'
    Check ($specialSummary.Raw -notmatch 'AGENT_(?:TITLE|LEAD|NEXT|BODY|NOTE)_SENTINEL_7f3a' -and
        $specialSummary.Raw -notmatch '"presentation"|"nextStep"|"lead"|"title"|"source"|"workload"|"svg"') 'summary excludes Agent presentation and raw private context'

    $boundPresentation = Example-Doc 'miss'
    $boundPresentation.presentation = [ordered]@{
        forOverall = 'fail'; title = 'BOUND_TITLE_SENTINEL_5d2b'; lead = 'BOUND_LEAD_SENTINEL_5d2b'
        nextStep = [ordered]@{ heading = 'BOUND_NEXT_SENTINEL_5d2b'; body = 'BOUND_BODY_SENTINEL_5d2b' }
    }
    $unboundPresentation = Example-Doc 'miss'
    $unboundPresentation.presentation = [ordered]@{
        forOverall = 'pass'; title = 'STALE_TITLE_SENTINEL_5d2b'; lead = 'STALE_LEAD_SENTINEL_5d2b'
        nextStep = [ordered]@{ heading = 'STALE_NEXT_SENTINEL_5d2b'; body = 'STALE_BODY_SENTINEL_5d2b' }
    }
    $boundSummary = Invoke-Summary $boundPresentation 'summary-presentation-bound'
    $unboundSummary = Invoke-Summary $unboundPresentation 'summary-presentation-stale'
    Check ($boundSummary.Raw -ceq $unboundSummary.Raw -and $boundSummary.Json.overall -ceq 'fail' -and
        $unboundSummary.Raw -notmatch '(?:BOUND|STALE)_(?:TITLE|LEAD|NEXT|BODY)_SENTINEL_5d2b') 'summary invariant to bound and unbound presentation'

    $culturedSummary = Invoke-CulturedSummary $summaryPass.Input 'de-DE'
    Check ($culturedSummary.Code -eq 0 -and $culturedSummary.Stdout.Count -eq 1 -and !$culturedSummary.Stderr.Trim() -and
        [string]$culturedSummary.Stdout[0] -ceq $summaryPass.Raw) 'summary invariant under de-DE culture'

    $manySummary = Invoke-Summary $manyDoc 'summary-many-dynamic'
    Check ($manySummary.Bytes -lt 16384 -and $manySummary.Json.metrics.Count -eq 11 -and
        $manySummary.Json.goals.Count -eq 1 -and $manySummary.Json.goals[0].metric -ceq 'm1') 'summary preserves dynamic metrics without loss'

    $wrongExtPath = Join-Path $dir 'secret123-private-sentinel.txt'
    [IO.File]::WriteAllText($wrongExtPath, (Example-Doc 'pass' | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
    Assert-SummaryRejected $wrongExtPath @('-Path', $wrongExtPath, '-SummaryOnly') 'summary-wrong-extension'
    $outputConflict = Join-Path $dir 'secret123-conflict.svg'
    Assert-SummaryRejected $summaryPass.Input @('-Path', $summaryPass.Input, '-OutputPath', $outputConflict, '-SummaryOnly') 'summary-output-conflict'
    Assert-SummaryRejected $summaryPass.Input @('-Path', $summaryPass.Input, '-Layout', 'Desktop', '-SummaryOnly') 'summary-layout-conflict'
    Assert-SummaryRejected '' @('-SummaryOnly') 'summary-missing-path'
    $badPpDoc = Document @((Metric 'power' '平均功耗' 'W' (Valid-Cell '520') (Valid-Cell '465') 'percentage_point')) @()
    $badPpPath = Write-SummaryInput $badPpDoc 'summary-bad-percentage-unit'
    Assert-SummaryRejected $badPpPath @('-Path', $badPpPath, '-SummaryOnly') 'summary-bad-percentage-unit'
    $invalidJsonPath = Join-Path $dir 'secret123-invalid.json'
    [IO.File]::WriteAllText($invalidJsonPath, '{', [Text.UTF8Encoding]::new($false))
    Assert-SummaryRejected $invalidJsonPath @('-Path', $invalidJsonPath, '-SummaryOnly') 'summary-invalid-json'
    $privateSummaryDoc = Example-Doc 'pass'; $privateSummaryDoc.presentation.title = 'C:\private sentinel\secret123'
    $privateSummaryPath = Write-SummaryInput $privateSummaryDoc 'summary-private-content'
    Assert-SummaryRejected $privateSummaryPath @('-Path', $privateSummaryPath, '-SummaryOnly') 'summary-private-content'
    $activeSummaryDoc = Example-Doc 'pass'; $activeSummaryDoc.presentation.title = '<script>alert(1)</script>'
    $activeSummaryPath = Write-SummaryInput $activeSummaryDoc 'summary-active-content'
    Assert-SummaryRejected $activeSummaryPath @('-Path', $activeSummaryPath, '-SummaryOnly') 'summary-active-content' 'private sentinel|secret123'
    Assert-SummaryRejected $largeInput @('-Path', $largeInput, '-SummaryOnly') 'summary-oversize-input' 'private sentinel|secret123'

    $explicitSummary = Invoke-Summary (Example-Doc 'pass') 'summary-explicit-true' -ExplicitTrue
    Check ($explicitSummary.Raw -ceq $summaryPass.Raw) 'explicit SummaryOnly true behaves the same'
    $falseSummaryOutput = Join-Path $dir 'summary-false.svg'
    $safeRenderer = $renderer.Replace("'", "''"); $safeInput = $summaryPass.Input.Replace("'", "''"); $safeFalseOutput = $falseSummaryOutput.Replace("'", "''")
    $falseSummary = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeInput' -OutputPath '$safeFalseOutput' -Layout Mobile -SummaryOnly:`$false"
    Check ($falseSummary.Code -eq 0 -and $falseSummary.Stdout.Count -eq 0 -and !$falseSummary.Stderr.Trim() -and
        (Test-Path -LiteralPath $falseSummaryOutput -PathType Leaf) -and
        [IO.File]::ReadAllBytes($falseSummaryOutput).Length -eq [IO.File]::ReadAllBytes($passSummaryMobile.Output).Length -and
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($falseSummaryOutput)) -ceq
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($passSummaryMobile.Output))) 'SummaryOnly false preserves default render'
    $defaultMissingOutput = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeInput' -SummaryOnly:`$false"
    Check ($defaultMissingOutput.Code -ne 0 -and $defaultMissingOutput.Stdout.Count -eq 0 -and
        $defaultMissingOutput.Stderr.Trim() -ceq 'Single-goal result rejected. Check local paths, prepared input and layout.') 'SummaryOnly false preserves default rejection protocol'

    Assert-Txt-Parameter-Alignment $renderer

    Write-Host 'PASS single-goal result'
}
finally {
    Remove-Item -LiteralPath $dir -Recurse -Force
}
