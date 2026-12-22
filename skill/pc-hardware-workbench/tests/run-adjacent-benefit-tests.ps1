#Requires -Version 5.1
[CmdletBinding()]
param([string]$RendererPath = '')

$ErrorActionPreference = 'Stop'
$engine = (Get-Process -Id $PID).Path
if ([string]::IsNullOrWhiteSpace($RendererPath)) {
    $RendererPath = Join-Path $PSScriptRoot '../scripts/render-adjacent-benefit.ps1'
}
$renderer = (Resolve-Path -LiteralPath $RendererPath).Path
$dir = Join-Path ([IO.Path]::GetTempPath()) ("private sentinel " + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $dir
$inv = [Globalization.CultureInfo]::InvariantCulture

function Check([bool]$Ok, [string]$Case) {
    if (!$Ok) { throw "FAIL $Case" }
}
function Conditions {
    return [ordered]@{
        device = '模拟设备'
        workload = '模拟固定负载'
        resolution = '2560x1440'
        quality = '统一画质'
        upscaling = 'Off'
        frameGeneration = 'Off'
        window = '60s'
        thermal = '统一散热条件'
    }
}
function Metric-Definitions {
    return @(
        [ordered]@{ key = 'power'; role = 'cost'; label = '平均功耗'; unit = 'W'; definition = '同一窗口内的配置平均功耗' },
        [ordered]@{ key = 'score'; role = 'benefit'; label = '得分'; unit = '分'; definition = '同一模拟测试得分；每轮等权' }
    )
}
function Score([string]$Value, [string]$Group = '', [string]$Status = 'valid', [string]$Reason = '') {
    $item = [ordered]@{
        metric = 'score'
        id = "r$([guid]::NewGuid().ToString('N').Substring(0,10))"
        kind = 'round'
        status = $Status
        group = $Group
        reason = $Reason
        source = '测试夹具'
    }
    if ($Status -ceq 'valid') { $item.value = $Value }
    return $item
}
function Score-Summary([string]$Value, [string]$Group = '', [string]$Status = 'valid', [string]$Reason = '') {
    $item = Score $Value $Group $Status $Reason
    $item.kind = 'summary'
    $item.source = '外部摘要'
    return $item
}
function New-Config {
    param(
        [string]$Id,
        [int]$Order,
        [AllowNull()][string]$Power,
        [object[]]$Scores = @(),
        [string]$ComparisonState = 'matched',
        [string]$ComparisonReason = '',
        [string]$Status = 'recorded',
        [string]$Reason = '',
        $ConfigConditions = $null
    )
    $observations = @()
    if ($Status -ceq 'recorded') {
        if (![string]::IsNullOrEmpty($Power)) {
            $observations += [ordered]@{
                metric = 'power'; id = 'power-mean'; kind = 'summary'; status = 'valid';
                value = $Power; group = ''; reason = ''; source = '配置摘要'
            }
        }
        foreach ($score in @($Scores)) { $observations += $score }
    }
    if ($null -eq $ConfigConditions) { $ConfigConditions = Conditions }
    return [ordered]@{
        id = $Id
        label = "模拟配置 $Id"
        order = $Order
        status = $Status
        reason = $Reason
        comparison = [ordered]@{
            state = if ($Order -eq 1) { 'base' } else { $ComparisonState }
            reason = $ComparisonReason
        }
        conditions = $ConfigConditions
        observations = $observations
    }
}
function New-Doc([object[]]$Configs) {
    return [ordered]@{
        schemaVersion = 'adjacency-v1'
        source = '隔离测试夹具'
        metrics = Metric-Definitions
        configurations = @($Configs)
    }
}
function Pair-Doc([object[]]$Before, [object[]]$After) {
    $beforeScores = @($Before | ForEach-Object { Score ([string]$_.value) ([string]$_.group) })
    $afterScores = @($After | ForEach-Object { Score ([string]$_.value) ([string]$_.group) })
    $left = New-Config -Id R4 -Order 1 -Power $null -Scores $beforeScores
    $right = New-Config -Id R5 -Order 2 -Power $null -Scores $afterScores
    return New-Doc @($left, $right)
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
function Invoke-Doc($Document, [string]$Name, [string]$LayoutName = 'Desktop', [int]$Expected = 0) {
    $inputPath = Join-Path $dir ("$Name.json")
    $outputPath = Join-Path $dir ("$Name.svg")
    $json = $Document | ConvertTo-Json -Depth 20
    [IO.File]::WriteAllText($inputPath, $json, [Text.UTF8Encoding]::new($false))
    $run = Invoke-Render $inputPath $outputPath $LayoutName
    Check ($run.Code -eq $Expected -and $run.Stdout.Count -eq 0) "$Name exit/stdout code=$($run.Code) stderr=$($run.Stderr.Trim())"
    if ($Expected) {
        Check ($run.Stderr -match 'Adjacent benefit rejected' -and
            $run.Stderr -notmatch 'private sentinel|secret123') "$Name private refusal"
        Check (!(Test-Path -LiteralPath $outputPath)) "$Name partial output"
        return $null
    }
    Check (!$run.Stderr.Trim()) "$Name diagnostics"
    $bytes = [IO.File]::ReadAllBytes($inputPath)
    $xml = [xml][IO.File]::ReadAllText($outputPath)
    Check ($xml.DocumentElement.GetAttribute('data-source-sha256') -eq
        ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-', '').ToLowerInvariant())) "$Name source hash"
    return [pscustomobject]@{ Xml = $xml; Input = $inputPath; Output = $outputPath }
}
function Pair($Xml) { return $Xml.SelectSingleNode("//*[@data-pair='1']") }
function Check-Nice-Step([string]$Text) {
    $value = [decimal]::Parse($Text, $inv)
    if ($value -le 0) { return $false }
    while ($value -lt 1) { $value *= [decimal]10 }
    while ($value -ge 10) { $value /= [decimal]10 }
    return $value -in @([decimal]1, [decimal]2, [decimal]2.5, [decimal]3, [decimal]5)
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
    $stdoutText = $stdoutText.TrimEnd([char[]]@(13, 10))
    $stdout = if ($stdoutText.Length) { @([regex]::Split($stdoutText, '\r?\n')) } else { @() }
    $afterTree = Get-TempTreeSnapshot
    return [pscustomobject]@{
        Code = $code; Stdout = @($stdout); Stderr = $stderrText
        TreeEqual = (($beforeTree -join ([string][char]10)) -ceq ($afterTree -join ([string][char]10)))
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
    $stdoutText = $stdoutText.TrimEnd([char[]]@(13, 10))
    $stdout = if ($stdoutText.Length) { @([regex]::Split($stdoutText, '\r?\n')) } else { @() }
    $afterTree = Get-TempTreeSnapshot
    return [pscustomobject]@{
        Code = $code; Stdout = @($stdout); Stderr = $stderrText
        TreeEqual = (($beforeTree -join ([string][char]10)) -ceq ($afterTree -join ([string][char]10)))
    }
}
function Write-SummaryInput($DocumentValue, [string]$Name) {
    $inputPath = Join-Path $dir ("$Name.json")
    [IO.File]::WriteAllText($inputPath, ($DocumentValue | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
    return $inputPath
}
function Assert-SummaryShape($Summary, [string]$Name) {
    Check ($Summary.summaryVersion -ceq '1.0' -and $Summary.kind -ceq 'adjacent-benefit-summary' -and
        $Summary.inputSchemaVersion -ceq 'adjacency-v1' -and $Summary.deltaConvention -ceq 'to-minus-from') "$Name identity"
    Check (($Summary.PSObject.Properties.Name -join ',') -ceq
        'summaryVersion,kind,inputSchemaVersion,deltaConvention,hasCost,metrics,analysis,configurations,pairs,limitations') "$Name top fields"
    Check (($Summary.analysis.PSObject.Properties.Name -join ',') -ceq
        'configurationCount,adjacentPairCount,conditionComparablePairCount,comparisonEligiblePairCount,explicitlyPairedPairCount,validBenefitDeltaPairCount,validCostDeltaPairCount') "$Name analysis fields"
    Check ($Summary.metrics.Count -in 1,2 -and @($Summary.metrics | Where-Object role -ceq 'benefit').Count -eq 1 -and
        $Summary.hasCost -eq (@($Summary.metrics | Where-Object role -ceq 'cost').Count -eq 1)) "$Name model metrics"
    foreach ($metric in @($Summary.metrics)) {
        Check (($metric.PSObject.Properties.Name -join ',') -ceq 'key,role,label,unit') "$Name metric fields"
    }
    $expectedLimitations = @(
        'differences-are-observed-values'
        'measurement-error-and-normal-test-variation-not-excluded'
        'single-result-does-not-prove-stable-benefit'
        'pairs-represent-only-explicitly-confirmed-matches'
        'paired-min-max-describe-observed-values-only'
        'zero-difference-means-numeric-equality-only'
        'no-statistical-significance-test'
        'does-not-prove-long-term-stability-or-hardware-capability-limit'
        'does-not-recommend-configuration-or-stopping-threshold'
        'decimal-results-are-limited-by-existing-decimal-precision'
    )
    Check (($Summary.limitations -join ',') -ceq ($expectedLimitations -join ',') -and
        $Summary.limitations -notcontains 'differences-are-observed-not-measurement-error') "$Name limitations"
    Check ($Summary.analysis.configurationCount -eq $Summary.configurations.Count -and
        $Summary.analysis.adjacentPairCount -eq $Summary.pairs.Count -and
        $Summary.pairs.Count -eq [math]::Max(0, $Summary.configurations.Count - 1)) "$Name topology counts"
    for ($i = 0; $i -lt $Summary.configurations.Count; $i++) {
        $configuration = $Summary.configurations[$i]
        Check (($configuration.PSObject.Properties.Name -join ',') -ceq
            'id,label,order,status,statusReasonPresent,declaredComparison,metrics') "$Name configuration fields"
        Check ($configuration.order -eq ($i + 1) -and $configuration.status -in @('recorded','failed','invalid') -and
            ($configuration.declaredComparison.PSObject.Properties.Name -join ',') -ceq 'state,reasonPresent') "$Name configuration order/state"
        Check (($configuration.metrics.PSObject.Properties.Name -join ',') -ceq 'benefit,cost') "$Name configuration roles"
        if ($Summary.hasCost) { Check ($null -ne $configuration.metrics.cost) "$Name cost stat exists" }
        else { Check ($null -eq $configuration.metrics.cost) "$Name cost stat absent" }
        foreach ($stat in @($configuration.metrics.benefit, $configuration.metrics.cost)) {
            if ($null -eq $stat) { continue }
            Check (($stat.PSObject.Properties.Name -join ',') -ceq
                'metricKey,role,label,unit,value,sourceType,evidenceState,valueReasonCode,adoptedObservationIds,counts') "$Name stat fields"
            Check ($stat.sourceType -in @('round','summary','none')) "$Name stat source"
            Check (($stat.counts.PSObject.Properties.Name -join ',') -ceq
                'total,roundsTotal,roundsValid,roundsAdopted,summariesTotal,summariesValid,summariesAdopted,summariesIgnored,failed,invalid,missing') "$Name stat counts fields"
            Check ($stat.counts.total -eq ($stat.counts.roundsTotal + $stat.counts.summariesTotal) -and
                $stat.counts.roundsValid -le $stat.counts.roundsTotal -and
                $stat.counts.summariesValid -le $stat.counts.summariesTotal -and
                $stat.counts.summariesIgnored -eq ($stat.counts.summariesValid - $stat.counts.summariesAdopted)) "$Name stat count identities"
            if ($stat.sourceType -ceq 'none') {
                Check ($null -eq $stat.value -and $stat.adoptedObservationIds.Count -eq 0 -and
                    $stat.counts.roundsAdopted -eq 0 -and $stat.counts.summariesAdopted -eq 0) "$Name unavailable stat has no adopted value"
            }
            else {
                Check ($null -ne $stat.value -and $stat.adoptedObservationIds.Count -eq $(if ($stat.sourceType -ceq 'summary') { 1 } else { $stat.counts.roundsValid }) -and
                    $stat.counts.roundsAdopted -eq $(if ($stat.sourceType -ceq 'round') { $stat.counts.roundsValid } else { 0 }) -and
                    $stat.counts.summariesAdopted -eq $(if ($stat.sourceType -ceq 'summary') { 1 } else { 0 })) "$Name adopted stat identity"
            }
        }
    }
    $conditionCount = 0; $eligibleCount = 0; $pairedCount = 0; $benefitCount = 0; $costCount = 0
    foreach ($pair in @($Summary.pairs)) {
        Check (($pair.PSObject.Properties.Name -join ',') -ceq
            'from,to,declaredComparison,effectiveState,conditionsComparable,comparisonEligible,reasonCodes,benefitDelta,costDelta,pairing') "$Name pair fields"
        Check ($pair.declaredComparison.state -in @('matched','different','unknown','incompatible') -and
            ($pair.effectiveState -in @('matched','different','unknown','incompatible','blocked'))) "$Name pair states"
        if ($pair.conditionsComparable) { $conditionCount++ }
        if ($pair.comparisonEligible) { $eligibleCount++ }
        if ($pair.comparisonEligible) { Check ($pair.conditionsComparable -and $pair.effectiveState -ceq 'matched' -and $pair.reasonCodes.Count -eq 0) "$Name eligible pair gate" }
        Check (($pair.benefitDelta.PSObject.Properties.Name -join ',') -ceq 'metricKey,role,label,unit,available,value,reasonCode' -and
            ($pair.costDelta.PSObject.Properties.Name -join ',') -ceq 'metricKey,role,label,unit,available,value,reasonCode') "$Name delta fields"
        foreach ($delta in @($pair.benefitDelta, $pair.costDelta)) {
            if ($delta.available) { Check ($null -ne $delta.value -and $null -eq $delta.reasonCode) "$Name available delta value" }
            else { Check ($null -eq $delta.value -and $delta.reasonCode.Length -gt 0) "$Name unavailable delta has null value and reason" }
        }
        if ($pair.benefitDelta.available) { $benefitCount++ }
        if ($pair.costDelta.available) { $costCount++ }
        $pairing = $pair.pairing
        Check (($pairing.PSObject.Properties.Name -join ',') -ceq
            'metricKey,comparisonAvailable,blockedByConfiguration,fromValidRoundCount,toValidRoundCount,matchedCount,unmatchedACount,unmatchedBCount,hasValidRounds,hasExplicitMatches,allValidRoundsMatched,matchedVolume,coverageStatus,differences,pairedMean,pairedMin,pairedMax,upCount,equalCount,downCount') "$Name pairing fields"
        Check ($pairing.metricKey -ceq $pair.benefitDelta.metricKey -and
            $pairing.comparisonAvailable -eq $pair.comparisonEligible -and
            $pairing.hasValidRounds -eq ($pairing.fromValidRoundCount -gt 0 -and $pairing.toValidRoundCount -gt 0) -and
            $pairing.hasExplicitMatches -eq ($pairing.matchedCount -gt 0) -and
            $pairing.matchedCount -eq $pairing.differences.Count -and
            ($pairing.upCount + $pairing.equalCount + $pairing.downCount) -eq $pairing.matchedCount) "$Name pairing identities"
        if ($pairing.matchedCount -gt 0) { $pairedCount++ }
        if ($pairing.comparisonAvailable) {
            Check (($pairing.matchedCount + $pairing.unmatchedACount) -eq $pairing.fromValidRoundCount -and
                ($pairing.matchedCount + $pairing.unmatchedBCount) -eq $pairing.toValidRoundCount -and
                $pairing.unmatchedACount -ge 0 -and $pairing.unmatchedBCount -ge 0) "$Name pairing denominators"
        }
        else {
            Check ($pairing.matchedCount -eq 0 -and $pairing.unmatchedACount -eq 0 -and $pairing.unmatchedBCount -eq 0 -and
                $pairing.differences.Count -eq 0 -and $pairing.coverageStatus -ceq 'not-applicable' -and
                $pairing.matchedVolume -ceq 'none') "$Name non-applicable pairing"
        }
        if ($pairing.matchedCount -eq 0) {
            Check ($null -eq $pairing.pairedMean -and $null -eq $pairing.pairedMin -and $null -eq $pairing.pairedMax -and
                $pairing.matchedVolume -ceq 'none') "$Name no-pair statistics are null"
        }
        else {
            Check ($null -ne $pairing.pairedMean -and $null -ne $pairing.pairedMin -and $null -ne $pairing.pairedMax -and
                $pairing.matchedVolume -ceq $(if ($pairing.matchedCount -eq 1) { 'single' } else { 'multiple' }) -and
                [decimal]::Parse($pairing.pairedMin, $inv) -le [decimal]::Parse($pairing.pairedMean, $inv) -and
                [decimal]::Parse($pairing.pairedMean, $inv) -le [decimal]::Parse($pairing.pairedMax, $inv)) "$Name paired statistics"
        }
        Check ($pairing.allValidRoundsMatched -eq ($pairing.comparisonAvailable -and $pairing.coverageStatus -ceq 'complete-match')) "$Name complete pairing flag"
    }
    Check ($Summary.analysis.conditionComparablePairCount -eq $conditionCount -and
        $Summary.analysis.comparisonEligiblePairCount -eq $eligibleCount -and
        $Summary.analysis.explicitlyPairedPairCount -eq $pairedCount -and
        $Summary.analysis.validBenefitDeltaPairCount -eq $benefitCount -and
        $Summary.analysis.validCostDeltaPairCount -eq $costCount) "$Name top counts"
}
function Invoke-Summary($DocumentValue, [string]$Name, [switch]$ExplicitTrue) {
    $inputPath = Write-SummaryInput $DocumentValue $Name
    if ($ExplicitTrue) {
        $safeRenderer = $renderer.Replace("'", "''"); $safeInput = $inputPath.Replace("'", "''")
        $explicit = [string][char]58 + [string][char]36 + 'true'
        $run = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeInput' -SummaryOnly$explicit"
    }
    else { $run = Invoke-RendererArguments @('-Path', $inputPath, '-SummaryOnly') }
    Check ($run.Code -eq 0 -and $run.Stdout.Count -eq 1 -and !$run.Stderr.Trim() -and $run.TreeEqual) "$Name summary run code=$($run.Code) stdout=$($run.Stdout.Count) stderr=$($run.Stderr.Trim()) tree=$($run.TreeEqual)"
    $raw = [string]$run.Stdout[0]
    Check ($raw.StartsWith('{') -and $raw.EndsWith('}') -and $raw -notmatch '[\r\n]') "$Name compact single JSON"
    $parsed = $raw | ConvertFrom-Json
    Assert-SummaryShape $parsed $Name
    Check ($raw -notmatch [regex]::Escape($dir) -and
        $raw -notmatch '"(?:layout|svg|coordinates|colors?|source|reason)"\s*:') "$Name summary privacy whitelist"
    return [pscustomobject]@{ Input = $inputPath; Raw = $raw; Json = $parsed; Bytes = [Text.Encoding]::UTF8.GetByteCount($raw) + [Environment]::NewLine.Length }
}
function Assert-SummaryRejected([string]$InputPath, [string[]]$Arguments, [string]$Name,
    [string]$SecretPattern = 'private sentinel|secret123') {
    $run = Invoke-RendererArguments $Arguments
    Check ($run.Code -eq 2 -and $run.Stdout.Count -eq 0 -and $run.TreeEqual) "$Name summary rejection code=$($run.Code) stdout=$($run.Stdout.Count) tree=$($run.TreeEqual)"
    Check ($run.Stderr.Trim() -ceq 'Adjacent benefit summary rejected. Check local path and prepared input.' -and
        $run.Stderr -notmatch $SecretPattern) "$Name fixed private rejection stderr='$($run.Stderr.Trim())'"
}
function Summary-Config($Summary, [string]$Id) {
    $matches = @($Summary.configurations | Where-Object { $_.id -ceq $Id })
    Check ($matches.Count -eq 1) "summary configuration $Id"
    return $matches[0]
}
function Summary-Pair($Summary, [string]$From, [string]$To) {
    $matches = @($Summary.pairs | Where-Object { $_.from -ceq $From -and $_.to -ceq $To })
    Check ($matches.Count -eq 1) "summary pair $From-$To"
    return $matches[0]
}

function Invoke-StructuredView([string]$InputPath, [string[]]$Arguments, [string]$Name) {
    $run = Invoke-RendererArguments (@('-Path', $InputPath) + $Arguments)
    Check ($run.Code -eq 0 -and $run.Stdout.Count -eq 1 -and !$run.Stderr.Trim() -and $run.TreeEqual) "$Name structured view code=$($run.Code) stdout=$($run.Stdout.Count) stderr=$($run.Stderr.Trim()) tree=$($run.TreeEqual)"
    $raw = [string]$run.Stdout[0]
    Check ($raw.StartsWith('{') -and $raw.EndsWith('}') -and $raw -notmatch '[\r\n]') "$Name compact single JSON"
    return [pscustomobject]@{
        Input = $InputPath; Raw = $raw; Json = ($raw | ConvertFrom-Json)
        Bytes = [Text.Encoding]::UTF8.GetByteCount($raw) + [Environment]::NewLine.Length
    }
}
function Assert-QueryRejected([string]$InputPath, [string[]]$Arguments, [int]$ExpectedCode, [string]$ExpectedMessage, [string]$Name) {
    $run = Invoke-RendererArguments (@('-Path', $InputPath) + $Arguments)
    Check ($run.Code -eq $ExpectedCode -and $run.Stdout.Count -eq 0 -and $run.TreeEqual) "$Name query rejection code=$($run.Code) expected=$ExpectedCode stdout=$($run.Stdout.Count) tree=$($run.TreeEqual)"
    Check ($run.Stderr.Trim() -ceq $ExpectedMessage -and $run.Stderr -notmatch 'private sentinel|secret123|[A-Za-z]:') "$Name fixed safe query diagnostic=$($run.Stderr.Trim())"
}
function View-Pair($View,$PairIndex) {
    $matches = @($View.result.pairs | Where-Object { $_.pairIndex -eq $PairIndex })
    Check ($matches.Count -eq 1) "structured detail pair $PairIndex"
    return $matches[0]
}

try {
    $r4Values = @('15810', '15820', '15800')
    $r5Values = @('15870', '15770', '15880')
    $groups = @('block_1', 'block_2', 'block_3')
    $simConfigs = @(
        New-Config R1 1 '480' @((Score '15250' 'block_1'), (Score '15340' 'block_2'), (Score '15310' 'block_3'))
        New-Config R2 2 '495' @((Score '15520' 'block_1'), (Score '15590' 'block_2'), (Score '15540' 'block_3'))
        New-Config R3 3 '515' @((Score '15720' 'block_1'), (Score '15750' 'block_2'), (Score '15780' 'block_3'))
        New-Config R4 4 '540' @((Score '15810' 'block_1'), (Score '15820' 'block_2'), (Score '15800' 'block_3'))
        New-Config R5 5 '575' @((Score '15870' 'block_1'), (Score '15770' 'block_2'), (Score '15880' 'block_3'))
        New-Config R6 6 $null @() -Status failed -Reason '模拟运行失败，原因尚未核实'
    )
    $simulation = New-Doc $simConfigs
    $layoutSteps = @{}

    foreach ($layoutName in 'Desktop', 'Mobile') {
        $case = Invoke-Doc $simulation ("simulation-$layoutName") $layoutName
        $doc = $case.Xml
        $rows = @($doc.SelectNodes("//*[@data-pair='1']"))
        Check ($rows.Count -eq 5) "$layoutName pair count"
        Check ([int]$doc.DocumentElement.GetAttribute('data-page-count') -eq $(if ($layoutName -eq 'Mobile') { 2 } else { 1 })) "$layoutName pages"
        $cost = @('15', '20', '25', '35')
        $gain = @('250', '200', '60', '30')
        for ($i = 0; $i -lt 4; $i++) {
            Check ($rows[$i].GetAttribute('data-cost-diff') -eq $cost[$i] -and
                $rows[$i].GetAttribute('data-benefit-diff') -eq $gain[$i] -and
                $rows[$i].GetAttribute('data-matched') -eq '3') "$layoutName row $i statistics"
        }
        Check ($rows[3].GetAttribute('data-up') -eq '2' -and $rows[3].GetAttribute('data-down') -eq '1' -and
            $rows[3].GetAttribute('data-equal') -eq '0' -and $rows[3].GetAttribute('data-paired-mean') -eq '30') "$layoutName direction counts"
        Check ($rows[4].GetAttribute('data-state') -eq 'blocked' -and $rows[4].GetAttribute('data-comparable') -eq 'false' -and
            $rows[4].GetAttribute('data-cost-diff') -eq '' -and $rows[4].GetAttribute('data-benefit-diff') -eq '' -and
            $rows[4].SelectNodes(".//*[@data-pair-point='1']").Count -eq 0) "$layoutName failure boundary"
        Check ($doc.SelectNodes("//*[@data-pair-point='1']").Count -eq 12) "$layoutName all paired points"
        Check (@($doc.SelectNodes("//*[@data-pair-point='1']") | Where-Object { $_.GetAttribute('data-polarity') -eq 'positive' -and $_.GetAttribute('fill') -ne '#59dfc6' }).Count -eq 0) "$layoutName positive points cyan"
        Check ([decimal]::Parse($doc.DocumentElement.GetAttribute('data-paired-low'), $inv) -lt 0 -and
            [decimal]::Parse($doc.DocumentElement.GetAttribute('data-paired-high'), $inv) -gt 0) "$layoutName zero-inclusive domain"
        Check ($doc.DocumentElement.GetAttribute('data-render-revision') -eq '2') "$layoutName R2 renderer"
        $layoutSteps[$layoutName] = @{
            cost = $doc.DocumentElement.GetAttribute('data-cost-step')
            benefit = $doc.DocumentElement.GetAttribute('data-benefit-step')
            paired = $doc.DocumentElement.GetAttribute('data-paired-step')
        }
        foreach ($axisName in 'cost', 'benefit', 'paired') {
            Check (Check-Nice-Step $doc.DocumentElement.GetAttribute("data-$axisName-step")) "$layoutName $axisName nice step"
            $ticks = $doc.SelectNodes("//*[@data-axis-tick='$axisName']")
            Check ($ticks.Count -ge 3 -and @($ticks | Where-Object { $_.GetAttribute('data-zero-tick') -eq 'true' }).Count -ge 1) "$layoutName $axisName numeric ticks with zero"
            $tickValues = @($ticks | ForEach-Object { [decimal]::Parse($_.GetAttribute('data-tick'), $inv) })
            Check (($tickValues | Sort-Object -Unique).Count -ge 3) "$layoutName $axisName tick values"
        }
        $firstCost = $doc.SelectSingleNode("//*[@data-pair='1'][@data-from='R1']/*[@data-value='15']")
        $costZero = $doc.SelectSingleNode("//*[@data-pair='1'][@data-from='R1']//*[@data-zero-for='cost']")
        $firstBenefit = $doc.SelectSingleNode("//*[@data-pair='1'][@data-from='R1']/*[@data-value='250']")
        $benefitZero = $doc.SelectSingleNode("//*[@data-pair='1'][@data-from='R1']//*[@data-zero-for='benefit']")
        Check ([decimal]::Parse($firstCost.x, $inv) -lt [decimal]::Parse($costZero.x1, $inv) -and
            [decimal]::Parse($firstBenefit.x, $inv) -ge [decimal]::Parse($benefitZero.x1, $inv)) "$layoutName mirrored positive directions"
        Check ($doc.SelectNodes("//*[local-name()='rect' and @fill='#332922' and not(@data-negative-benefit-zone='1')]").Count -eq 0) "$layoutName copper background only negative zone"
        if ($layoutName -eq 'Mobile') {
            $fittedTicks = @($doc.SelectNodes("//*[@data-axis-tick]/*[local-name()='text' and @textLength]"))
            Check ($fittedTicks.Count -eq 0) 'mobile numeric tick labels fit without collision compression'
            $compactCounts = @($doc.SelectNodes("//*[local-name()='text']") | Where-Object { $_.InnerText -match '\AR[1-4] (逐轮|摘要值)' })
            Check ($compactCounts.Count -gt 0 -and @($compactCounts | Where-Object { $_.HasAttribute('textLength') }).Count -eq 0) 'mobile compact sample counts fit without collision compression'
            $compactText = ($doc.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
            Check (($compactText -notmatch '主\d+/\d+|·摘')) 'mobile evidence labels use natural Chinese instead of cryptic abbreviations'
            Check (-not (Check-Nice-Step '1.5')) 'non-nice tick spacing mutation is rejected'
            [xml]$directionMutation = $doc.OuterXml
            $mutatedCost = $directionMutation.SelectSingleNode("//*[@data-pair='1'][@data-from='R1']/*[@data-value='15']")
            $mutatedZero = $directionMutation.SelectSingleNode("//*[@data-pair='1'][@data-from='R1']//*[@data-zero-for='cost']")
            $mutatedCost.SetAttribute('x', $mutatedZero.GetAttribute('x1'))
            $mutatedStillMirrored = [decimal]::Parse($mutatedCost.x, $inv) -lt [decimal]::Parse($mutatedZero.x1, $inv)
            Check (-not $mutatedStillMirrored) 'cost direction mutation is detected'
        }

        foreach ($node in $doc.SelectNodes('//*')) {
            Check ($node.LocalName.ToLowerInvariant() -notin @('script','style','image','foreignobject','a','animate','set','usemap')) "$layoutName active element"
            foreach ($attribute in $node.Attributes) {
                $name = $attribute.LocalName.ToLowerInvariant()
                Check (!$name.StartsWith('on') -and $name -notin @('href','src','xlink:href')) "$layoutName active attribute"
            }
        }
        $text = ($doc.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
        Check ($text -notmatch '建议继续|默认最佳|本轮达标|胜率|95%|三次均提高') "$layoutName no invented verdict"
        Check ($text -notmatch 'private sentinel|[A-Za-z]:\\') "$layoutName no private path"
    }
    Check ($layoutSteps.Desktop.cost -ne $layoutSteps.Mobile.cost) 'available width changes the readable tick interval'

    $prefixCases = @(
        @{ Name='one'; Before=@('15810'); After=@('15870'); BeforeGroup=@('g1'); AfterGroup=@('g1'); Diff='60'; Matched='1'; Mean='60'; Points='1'; Range='0'; Up='1'; Equal='0'; Down='0'; UA='0'; UB='0' },
        @{ Name='two'; Before=@('15810','15820'); After=@('15870','15770'); BeforeGroup=@('g1','g2'); AfterGroup=@('g1','g2'); Diff='5'; Matched='2'; Mean='5'; Points='2'; Range='1'; Up='1'; Equal='0'; Down='1'; UA='0'; UB='0' },
        @{ Name='three'; Before=$r4Values; After=$r5Values; BeforeGroup=$groups; AfterGroup=$groups; Diff='30'; Matched='3'; Mean='30'; Points='3'; Range='1'; Up='2'; Equal='0'; Down='1'; UA='0'; UB='0' },
        @{ Name='no-pair'; Before=@('15810','15820'); After=@('15870','15770','15880'); BeforeGroup=@(); AfterGroup=@(); Diff='25'; Matched='0'; Mean=''; Points='0'; Range='0'; Up='0'; Equal='0'; Down='0'; UA='2'; UB='3' },
        @{ Name='partial'; Before=@('15810','15820'); After=@('15870','15770','15880'); BeforeGroup=@('g1','g2'); AfterGroup=@('g1','g2','g3'); Diff='25'; Matched='2'; Mean='5'; Points='2'; Range='1'; Up='1'; Equal='0'; Down='1'; UA='0'; UB='1' }
    )
    foreach ($spec in $prefixCases) {
        $before = @()
        for ($i = 0; $i -lt $spec.Before.Count; $i++) {
            $g = if ($i -lt $spec.BeforeGroup.Count) { $spec.BeforeGroup[$i] } else { '' }
            $before += [ordered]@{ value = $spec.Before[$i]; group = $g }
        }
        $after = @()
        for ($i = 0; $i -lt $spec.After.Count; $i++) {
            $g = if ($i -lt $spec.AfterGroup.Count) { $spec.AfterGroup[$i] } else { '' }
            $after += [ordered]@{ value = $spec.After[$i]; group = $g }
        }
        $result = Invoke-Doc (Pair-Doc $before $after) $spec.Name
        $row = Pair $result.Xml
        Check ($row.GetAttribute('data-benefit-diff') -eq $spec.Diff -and
            $row.GetAttribute('data-matched') -eq $spec.Matched -and
            $row.GetAttribute('data-paired-mean') -eq $spec.Mean -and
            $row.SelectNodes(".//*[@data-pair-point='1']").Count -eq [int]$spec.Points -and
            $row.SelectNodes(".//*[@data-range='1']").Count -eq [int]$spec.Range -and
            $row.GetAttribute('data-up') -eq $spec.Up -and
            $row.GetAttribute('data-equal') -eq $spec.Equal -and
            $row.GetAttribute('data-down') -eq $spec.Down -and
            $row.GetAttribute('data-unmatched-a') -eq $spec.UA -and
            $row.GetAttribute('data-unmatched-b') -eq $spec.UB) $spec.Name
        if ($spec.Name -eq 'one') {
            $oneText = ($result.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
            Check ($oneText.Contains('波动未知')) 'one pair explicitly leaves variation unknown'
        }
        if ($spec.Name -eq 'no-pair') {
            $noneText = ($result.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
            Check ($noneText.Contains('全部采用值均值') -and $noneText.Contains('主值数')) 'no-pair lane shows means and counts'
        }
        if ($spec.Name -eq 'partial') {
            $partialText = ($result.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
            Check ($partialText.Contains('配对均差 +5 分') -and $partialText.Contains('未配对 R4 0 / R5 1')) 'partial pairing keeps separate denominators and paired mean'
        }
    }

    $benefitOnly = Pair-Doc @([ordered]@{value='1000';group='g1'}) @([ordered]@{value='1060';group='g1'})
    $benefitOnly.metrics = @($benefitOnly.metrics[1])
    $oneMetric = Invoke-Doc $benefitOnly 'benefit-only'
    $oneMetricRow = Pair $oneMetric.Xml
    Check ($oneMetricRow.GetAttribute('data-benefit-diff') -eq '60' -and
        $oneMetricRow.GetAttribute('data-cost-diff') -eq '') 'one common benefit metric is sufficient'

    $negativeNoPair = Invoke-Doc (Pair-Doc @(
        [ordered]@{value='-200';group=''}, [ordered]@{value='-100';group=''}
    ) @(
        [ordered]@{value='-120';group=''}, [ordered]@{value='-60';group=''}
    )) 'negative-no-pair'
    $negativeNoPairText = ($negativeNoPair.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($negativeNoPairText.Contains('R4 −150 / R5 −90')) 'negative no-pair means keep their minus signs'

    $zeroBefore = @([ordered]@{value='100';group='g1'},[ordered]@{value='100';group='g2'},[ordered]@{value='100';group='g3'})
    $negativeAfter = @([ordered]@{value='95';group='g1'},[ordered]@{value='100';group='g2'},[ordered]@{value='100';group='g3'})
    $negative = Invoke-Doc (Pair-Doc $zeroBefore $negativeAfter) 'negative-and-zero'
    $row = Pair $negative.Xml
    Check ($row.GetAttribute('data-down') -eq '1' -and $row.GetAttribute('data-equal') -eq '2' -and
        $row.SelectNodes(".//*[@data-pair-point='1' and @data-diff='0']").Count -eq 2) 'negative and co-located zero'
    $zero = $negative.Xml.SelectSingleNode("//*[@data-paired-zero='1']")
    $negativePoint = $negative.Xml.SelectSingleNode("//*[@data-pair-point='1' and @data-diff='-5']")
    Check ([double]::Parse($negativePoint.cx, $inv) -lt [double]::Parse($zero.x1, $inv)) 'negative point left of zero'
    Check ($negativePoint.GetAttribute('fill') -eq '#ffba7c') 'negative benefit point copper'
    $neutralPoint = $negative.Xml.SelectSingleNode("//*[@data-pair-point='1' and @data-diff='0']")
    Check ($neutralPoint.GetAttribute('fill') -eq '#b4c5d4') 'zero benefit point neutral'
    $negativeZone = $negative.Xml.SelectSingleNode("//*[@data-negative-benefit-zone='1']")
    Check ($null -ne $negativeZone -and $negativeZone.GetAttribute('fill') -eq '#332922') 'negative benefit background copper'
    [xml]$colorMutation = $negative.Xml.OuterXml
    $mutatedNegativePoint = $colorMutation.SelectSingleNode("//*[@data-pair-point='1' and @data-diff='-5']")
    $mutatedNegativePoint.SetAttribute('fill', '#59dfc6')
    Check ($mutatedNegativePoint.GetAttribute('fill') -ne '#ffba7c') 'negative point color mutation is detected'
    $text = ($negative.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($text.Contains('下降') -and $text.Contains('持平')) 'negative direction words'
    foreach ($axisSpec in @(@{ Axis='cost'; Descending=$true }, @{ Axis='benefit'; Descending=$false })) {
        $tickRows = @($negative.Xml.SelectNodes("//*[@data-axis-tick='$($axisSpec.Axis)']") | ForEach-Object {
            [pscustomobject]@{
                Value = [decimal]::Parse($_.GetAttribute('data-tick'), $inv)
                X = [decimal]::Parse($_.SelectSingleNode("*[local-name()='line']").x1, $inv)
            }
        } | Sort-Object Value)
        for ($tickIndex = 1; $tickIndex -lt $tickRows.Count; $tickIndex++) {
            $ordered = if ($axisSpec.Descending) { $tickRows[$tickIndex - 1].X -gt $tickRows[$tickIndex].X } else { $tickRows[$tickIndex - 1].X -lt $tickRows[$tickIndex].X }
            Check $ordered "numeric ticks follow mirrored $($axisSpec.Axis) axis"
        }
    }

    $allZeroBefore = @([ordered]@{value='100';group='g1'},[ordered]@{value='100';group='g2'},[ordered]@{value='100';group='g3'})
    $allZeroAfter = @([ordered]@{value='100';group='g1'},[ordered]@{value='100';group='g2'},[ordered]@{value='100';group='g3'})
    $allZero = Invoke-Doc (Pair-Doc $allZeroBefore $allZeroAfter) 'all-zero'
    Check ($allZero.Xml.DocumentElement.GetAttribute('data-paired-low') -eq '-1' -and
        $allZero.Xml.DocumentElement.GetAttribute('data-paired-high') -eq '1') 'all-zero finite domain'
    $zeroX = [double]::Parse($allZero.Xml.SelectSingleNode("//*[@data-paired-zero='1']").x1, $inv)
    foreach ($point in $allZero.Xml.SelectNodes("//*[@data-pair-point='1']")) {
        Check ([math]::Abs([double]::Parse($point.cx, $inv) - $zeroX) -lt 0.001) 'all-zero point at zero'
    }

    $tiny = Invoke-Doc (Pair-Doc @([ordered]@{value='1.000001';group='g1'}) @([ordered]@{value='1.000002';group='g1'})) 'tiny'
    $tinyRow = Pair $tiny.Xml
    $tinyRect = $tiny.Xml.SelectSingleNode("//*[@data-pair='1']/*[@data-value='0.000001']")
    Check ($tinyRow.GetAttribute('data-benefit-diff') -eq '0.000001' -and $null -ne $tinyRect -and
        [double]::Parse($tinyRect.width, $inv) -gt 0) 'tiny difference keeps proportional width'

    $extremeMicro = New-Doc @(
        New-Config A 1 $null @(Score '0' 'g1')
        New-Config B 2 $null @(Score '999999999' 'g1')
        New-Config C 3 $null @(Score '999999999.000000001' 'g1')
    )
    $extremeMicro.metrics = @($extremeMicro.metrics[1])
    $extremeMicroResult = Invoke-Doc $extremeMicro 'extreme-micro' 'Desktop'
    $extremePair = $extremeMicroResult.Xml.SelectSingleNode("//*[@data-pair='1'][@data-from='B'][@data-to='C']")
    $microBar = $extremePair.SelectSingleNode("*[@data-value='0.000000001']")
    $microWidth = [decimal]::Parse($microBar.width, $inv)
    $microLow = [decimal]::Parse($extremeMicroResult.Xml.DocumentElement.GetAttribute('data-benefit-low'), $inv)
    $microHigh = [decimal]::Parse($extremeMicroResult.Xml.DocumentElement.GetAttribute('data-benefit-high'), $inv)
    $expectedMicroWidth = ([decimal]1 / ([decimal]1000000000)) / ($microHigh - $microLow) * [decimal]452
    Check ($extremePair.GetAttribute('data-benefit-diff') -eq '0.000000001' -and
        $microBar.width -ne '0' -and $microWidth -gt 0 -and $microWidth -lt [decimal]0.001 -and
        [math]::Abs($microWidth - $expectedMicroWidth) -lt [decimal]0.000000000000000001) 'microscopic nonzero bar keeps its exact proportional width'
    $microPoint = $extremePair.SelectSingleNode(".//*[@data-pair-point='1' and @data-diff='0.000000001']")
    $microZero = $extremePair.SelectSingleNode(".//*[@data-paired-zero='1']")
    Check ($microPoint.cx -ne $microZero.x1) 'microscopic nonzero point coordinates remain distinct from zero'
    $extremeText = ($extremeMicroResult.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($extremeText.Contains('1E+9')) 'extreme tick labels use compact scientific notation'

    $cost = Invoke-Doc (New-Doc @(
        New-Config L 1 '100' @(Score '1000' 'g1') -ComparisonState base
        New-Config H 2 '90' @(Score '995' 'g1')
    )) 'negative-cost'
    $costRow = Pair $cost.Xml
    Check ($costRow.GetAttribute('data-cost-diff') -eq '-10' -and $costRow.GetAttribute('data-benefit-diff') -eq '-5') 'negative cost and benefit'
    $negativeCostBar = $cost.Xml.SelectSingleNode("//*[@data-pair='1']/*[@data-value='-10']")
    $negativeCostZero = $cost.Xml.SelectSingleNode("//*[@data-pair='1']//*[@data-zero-for='cost']")
    $negativeBenefitBar = $cost.Xml.SelectSingleNode("//*[@data-pair='1']/*[@data-value='-5']")
    $negativeBenefitZero = $cost.Xml.SelectSingleNode("//*[@data-pair='1']//*[@data-zero-for='benefit']")
    Check ([decimal]::Parse($negativeCostBar.x, $inv) -ge [decimal]::Parse($negativeCostZero.x1, $inv) -and
        [decimal]::Parse($negativeBenefitBar.x, $inv) -lt [decimal]::Parse($negativeBenefitZero.x1, $inv)) 'negative changes use mirrored directions'
    $costText = ($cost.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($costText.Contains('降低') -and $costText.Contains('下降')) 'cost decrease and benefit decrease words'

    $changed = Conditions
    $changed.workload = '另一个负载'
    $incompatible = New-Doc @(
        New-Config A 1 '100' @(Score '1000' 'g1')
        New-Config B 2 '90' @(Score '1100' 'g1') -ConfigConditions $changed
    )
    $bad = Invoke-Doc $incompatible 'condition-conflict'
    $badRow = Pair $bad.Xml
    Check ($badRow.GetAttribute('data-state') -eq 'incompatible' -and $badRow.GetAttribute('data-comparable') -eq 'false' -and
        $badRow.GetAttribute('data-benefit-diff') -eq '' -and $badRow.SelectNodes(".//*[@data-pair-point]").Count -eq 0) 'condition conflict no delta'
    $badText = ($bad.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($badText.Contains('不可比') -and $badText.Contains('均值')) 'condition conflict separate values'

    $negativeIncompatible = New-Doc @(
        New-Config A 1 '-10' @(Score '-1000' 'g1')
        New-Config B 2 '-20' @(Score '-500' 'g1') -ConfigConditions $changed
    )
    $negativeIncompatibleResult = Invoke-Doc $negativeIncompatible 'negative-incompatible'
    $negativeIncompatibleText = ($negativeIncompatibleResult.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($negativeIncompatibleText.Contains('A 均值 −10  /  B 均值 −20') -and
        $negativeIncompatibleText.Contains('A 均值 −1000  /  B 均值 −500')) 'negative incomparable means keep their minus signs'

    $different = New-Doc @(
        New-Config A 1 '100' @(Score '1000' 'g1')
        New-Config B 2 '90' @(Score '1100' 'g1') -ComparisonState different -ComparisonReason '同时改变设置'
    )
    $differentResult = Invoke-Doc $different 'declared-different'
    Check ((Pair $differentResult.Xml).GetAttribute('data-comparable') -eq 'false') 'declared difference no comparison'

    $missingScore = Score '' 'g1' 'missing' '未记录本轮'
    $missingDoc = New-Doc @(
        New-Config A 1 '100' @(Score '1000' 'g1')
        New-Config B 2 '90' @($missingScore)
    )
    $missing = Invoke-Doc $missingDoc 'missing-value'
    $missingRow = Pair $missing.Xml
    $missingText = ($missing.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($missingRow.GetAttribute('data-benefit-diff') -eq '' -and $missingRow.GetAttribute('data-cost-diff') -eq '-10' -and
        $missingText.Contains('缺值 1')) 'missing remains missing; other metric independent'

    $mixedDoc = New-Doc @(
        New-Config A 1 '100' @(
            (Score '1000' 'g1'),
            (Score '' 'g2' 'failed' '本轮运行失败'),
            (Score '' 'g3' 'invalid' '本轮无效'),
            (Score '' 'g4' 'missing' '本轮缺值')
        )
        New-Config B 2 '90' @(Score '1100' 'g1')
    )
    $mixed = Invoke-Doc $mixedDoc 'mixed-statuses'
    $mixedRow = Pair $mixed.Xml
    $mixedText = ($mixed.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($mixedRow.GetAttribute('data-benefit-diff') -eq '100' -and
        $mixedRow.GetAttribute('data-matched') -eq '1' -and
        $mixedRow.SelectNodes(".//*[@data-pair-point='1']").Count -eq 1 -and
        $mixedText.Contains('有效 1/4') -and $mixedText.Contains('失败 1') -and
        $mixedText.Contains('无效 1') -and $mixedText.Contains('缺值 1')) 'failed, invalid and missing stay separate and unweighted'

    $roundAndSummary = New-Doc @(
        New-Config A 1 $null @(
            (Score '1000' 'g1'),
            (Score '1100' 'g2'),
            (Score-Summary '9999' 's1')
        )
        New-Config B 2 $null @(
            (Score '1200' 'g1'),
            (Score '1200' 'g2'),
            (Score-Summary '1' 's2')
        )
    )
    $mixedEvidence = Invoke-Doc $roundAndSummary 'round-summary-mix'
    $mixedEvidenceRow = Pair $mixedEvidence.Xml
    $mixedEvidenceText = ($mixedEvidence.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($mixedEvidenceRow.GetAttribute('data-benefit-diff') -eq '150' -and
        $mixedEvidenceRow.GetAttribute('data-matched') -eq '2' -and
        $mixedEvidenceRow.SelectNodes(".//*[@data-pair-point='1']").Count -eq 2 -and
        $mixedEvidenceText.Contains('摘要 1 条未计入')) 'round observations override summaries and summaries are not paired'
    $mixedEvidenceMobile = Invoke-Doc $roundAndSummary 'round-summary-mix-mobile' 'Mobile'
    $mixedEvidenceMobileText = ($mixedEvidenceMobile.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($mixedEvidenceMobileText.Contains('逐轮2/3，摘要未计1')) 'mobile mixed evidence uses natural Chinese wording'

    $summaryOnly = New-Doc @(
        New-Config A 1 $null @(Score-Summary '1000' 'g1')
        New-Config B 2 $null @(Score-Summary '1060' 'g1')
    )
    $summaryOnlyResult = Invoke-Doc $summaryOnly 'summary-only'
    $summaryOnlyRow = Pair $summaryOnlyResult.Xml
    $summaryOnlyText = ($summaryOnlyResult.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($summaryOnlyRow.GetAttribute('data-benefit-diff') -eq '60' -and
        $summaryOnlyRow.GetAttribute('data-matched') -eq '0' -and
        $summaryOnlyRow.SelectNodes(".//*[@data-pair-point='1']").Count -eq 0 -and
        $summaryOnlyText.Contains('摘要主值')) 'one summary per side may set main value but never creates a retest point'
    $summaryOnlyMobile = Invoke-Doc $summaryOnly 'summary-only-mobile' 'Mobile'
    $summaryOnlyMobileText = ($summaryOnlyMobile.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($summaryOnlyMobileText.Contains('摘要值1/1') -and $summaryOnlyMobileText -notmatch '主\d+/\d+|·摘') 'mobile summary evidence uses natural Chinese wording'

    $summaryWithFailedRound = New-Doc @(
        New-Config A 1 $null @(
            (Score-Summary '1000' 's1'),
            (Score '' 'g1' 'failed' '逐轮失败')
        )
        New-Config B 2 $null @(Score-Summary '1060' 's2')
    )
    $blockedSummary = Invoke-Doc $summaryWithFailedRound 'summary-failed-round'
    $blockedSummaryRow = Pair $blockedSummary.Xml
    $blockedSummaryText = ($blockedSummary.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($blockedSummaryRow.GetAttribute('data-benefit-diff') -eq '' -and
        $blockedSummaryRow.GetAttribute('data-matched') -eq '0' -and
        $blockedSummaryText.Contains('摘要不回填') -and
        $blockedSummaryText.Contains('摘要 1 条未计入')) 'failed round evidence prevents summary fallback'
    $blockedSummaryMobile = Invoke-Doc $summaryWithFailedRound 'summary-failed-round-mobile' 'Mobile'
    $blockedSummaryMobileText = ($blockedSummaryMobile.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($blockedSummaryMobileText.Contains('逐轮0/2，摘要不回填，失败1')) 'mobile failed-round evidence keeps summary and round roles distinct'

    $ambiguousSummary = New-Doc @(
        New-Config A 1 $null @((Score-Summary '1000' 's1'), (Score-Summary '2000' 's2'))
        New-Config B 2 $null @(Score-Summary '1500' 's3')
    )
    $ambiguousResult = Invoke-Doc $ambiguousSummary 'ambiguous-summary'
    $ambiguousRow = Pair $ambiguousResult.Xml
    $ambiguousText = ($ambiguousResult.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($ambiguousRow.GetAttribute('data-benefit-diff') -eq '' -and
        $ambiguousRow.SelectNodes(".//*[@data-pair-point='1']").Count -eq 0 -and
        $ambiguousText.Contains('摘要来源不明')) 'multiple unexplained summaries stay conservative'

    $longDoc = Pair-Doc @([ordered]@{value='1';group='g1'}) @([ordered]@{value='1';group='g1'})
    $longLabel = 'LongEnglishProfileNameWithoutSpaces0123456789ABC'
    $longDoc.configurations[0].label = $longLabel
    $longDoc.configurations[1].label = $longLabel
    $long = Invoke-Doc $longDoc 'long-label' 'Mobile'
    $longTitle = $long.Xml.SelectSingleNode("//*[@data-pair='1']/*[local-name()='title']").InnerText
    $longVisible = @($long.Xml.SelectNodes("//*[local-name()='text']") | Where-Object { $_.InnerText -eq "$longLabel → $longLabel" })
    Check ($longTitle.Contains($longLabel) -and $longVisible.Count -eq 0) 'long mobile label stays in accessible title instead of being compressed into the plot'

    $longMetrics = @(
        [ordered]@{ key = 'power'; role = 'cost'; label = '整机持续平均功耗稳态变化综合读数测试项'; unit = 'mWpercm2s2'; definition = '同一窗口内的综合成本读数' },
        [ordered]@{ key = 'score'; role = 'benefit'; label = '同负载图形性能综合得分变化观察读数项'; unit = 'pt.per.run'; definition = '同一负载下的综合收益读数' }
    )
    $extremeSignedDoc = New-Doc @(
        New-Config A 1 '0' @(Score '0' 'g1')
        New-Config B 2 '999999999' @(Score '999999999' 'g1')
        New-Config C 3 '1' @(Score '1' 'g1')
    )
    $extremeSignedDoc.metrics = $longMetrics
    $extremeSigned = Invoke-Doc $extremeSignedDoc 'mobile-extreme-signed-long' 'Mobile'
    $extremeSignedText = ($extremeSigned.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($extremeSignedText.Contains('−1E+9') -and $extremeSignedText.Contains('1E+9')) 'mobile extreme signed ticks use compact scientific notation'
    foreach ($roleTextStart in '成本 ·', '收益 ·') {
        $roleTitle = $extremeSigned.Xml.SelectNodes("//*[local-name()='text']") | Where-Object { $_.InnerText.StartsWith($roleTextStart) } | Select-Object -First 1
        Check ($null -ne $roleTitle -and !$roleTitle.HasAttribute('textLength')) 'long mobile metric title wraps naturally inside its role box'
    }
    $axisGeometry = @(
        @{ Name='cost'; Start=18; End=172; Reverse=$true; LowAt='End'; HighAt='Start' },
        @{ Name='benefit'; Start=218; End=372; Reverse=$false; LowAt='Start'; HighAt='End' },
        @{ Name='paired'; Start=18; End=372; Reverse=$false; LowAt='Start'; HighAt='End' }
    )
    foreach ($axisInfo in $axisGeometry) {
        $lowValue = [decimal]::Parse($extremeSigned.Xml.DocumentElement.GetAttribute("data-$($axisInfo.Name)-low"), $inv)
        $highValue = [decimal]::Parse($extremeSigned.Xml.DocumentElement.GetAttribute("data-$($axisInfo.Name)-high"), $inv)
        $ticks = @($extremeSigned.Xml.SelectNodes("//*[@data-axis-tick='$($axisInfo.Name)']"))
        foreach ($tickNode in $ticks) {
            $tickValue = [decimal]::Parse($tickNode.GetAttribute('data-tick'), $inv)
            $fraction = if ($axisInfo.Reverse) { ($highValue - $tickValue) / ($highValue - $lowValue) } else { ($tickValue - $lowValue) / ($highValue - $lowValue) }
            $expectedX = [decimal]$axisInfo.Start + $fraction * ([decimal]$axisInfo.End - [decimal]$axisInfo.Start)
            $tickLine = $tickNode.SelectSingleNode("*[local-name()='line']")
            $tickText = $tickNode.SelectSingleNode("*[local-name()='text']")
            Check ([math]::Abs([decimal]::Parse($tickLine.x1, $inv) - $expectedX) -lt [decimal]0.000000000000000001) "mobile $($axisInfo.Name) tick line coordinates stay data-driven"
            if ($tickText.InnerText -ne '0') {
                Check ($tickText.InnerText.Contains('E') -and !$tickText.HasAttribute('textLength')) "mobile $($axisInfo.Name) long tick text stays compact and fits"
            }
        }
        $lowTick = $ticks | Where-Object { [decimal]::Parse($_.GetAttribute('data-tick'), $inv) -eq $lowValue } | Select-Object -First 1
        $highTick = $ticks | Where-Object { [decimal]::Parse($_.GetAttribute('data-tick'), $inv) -eq $highValue } | Select-Object -First 1
        Check ($lowTick.GetAttribute('data-label-anchor') -eq $(if ($axisInfo.LowAt -eq 'Start') { 'start' } else { 'end' })) "mobile $($axisInfo.Name) low endpoint anchors inward"
        Check ($highTick.GetAttribute('data-label-anchor') -eq $(if ($axisInfo.HighAt -eq 'Start') { 'start' } else { 'end' })) "mobile $($axisInfo.Name) high endpoint anchors inward"
    }

    $tinyLongDoc = New-Doc @(
        New-Config A 1 '1.000000000' @(Score '1.000000000' 'g1')
        New-Config B 2 '1.000000001' @(Score '1.000000001' 'g1')
        New-Config C 3 '1.000000002' @(Score '1.000000002' 'g1')
    )
    $tinyLongDoc.metrics = $longMetrics
    $tinyLong = Invoke-Doc $tinyLongDoc 'mobile-tiny-long' 'Mobile'
    $tinyLongText = ($tinyLong.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($tinyLongText -match '1E-9|[12]E-10' -and
        @($tinyLong.Xml.SelectNodes("//*[@data-axis-tick]/*[local-name()='text' and @textLength]")).Count -eq 0) 'mobile tiny ticks use compact notation without label compression'
    $tinyLongBar = $tinyLong.Xml.SelectSingleNode("//*[@data-pair='1'][@data-from='A'][@data-to='B']/*[@data-value='0.000000001']")
    Check ($null -ne $tinyLongBar -and [decimal]::Parse($tinyLongBar.width, $inv) -gt 0) 'mobile tiny bars retain R2 nonzero precision'

    $manyConfigs = @()
    for ($c = 1; $c -le 8; $c++) {
        $scores = @()
        for ($r = 1; $r -le 6; $r++) {
            $scores += Score ([string](10000 + 10 * $c + $r)) "g$r"
        }
        $manyConfigs += New-Config ("C$c") $c ([string](100 + $c)) $scores
    }
    foreach ($manyLayout in 'Desktop', 'Mobile') {
        $many = Invoke-Doc (New-Doc $manyConfigs) "many-$manyLayout" $manyLayout
        Check (@($many.Xml.SelectNodes("//*[@data-pair='1']")).Count -eq 7 -and
            $many.Xml.SelectNodes("//*[@data-pair-point='1']").Count -eq 42 -and
            [int]$many.Xml.DocumentElement.GetAttribute('data-page-count') -gt 1) "$manyLayout more than five configurations and six observations"
        foreach ($axisName in 'cost', 'benefit', 'paired') {
            $expectedTicks = $many.Xml.DocumentElement.GetAttribute("data-$axisName-ticks")
            $pageSignatures = @($many.Xml.SelectNodes("//*[@data-page]") | ForEach-Object {
                $pageNode = $_
                (@($pageNode.SelectNodes(".//*[@data-axis-tick='$axisName']") | ForEach-Object { $_.GetAttribute('data-tick') }) -join ',')
            })
            Check ($pageSignatures.Count -gt 1 -and @($pageSignatures | Where-Object { $_ -cne $expectedTicks }).Count -eq 0) "$manyLayout $axisName pages share exact ticks"
        }
    }

    $singleFailed = Invoke-Doc (New-Doc @(New-Config X 1 $null @() -Status failed -Reason '唯一记录失败' -ComparisonState base)) 'single-failed'
    $singleText = ($singleFailed.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($singleFailed.Xml.SelectNodes("//*[@data-pair='1']").Count -eq 0 -and $singleText.Contains('唯一记录失败')) 'single failed record remains visible'

    $singleMissing = Invoke-Doc (New-Doc @(New-Config X 1 $null @(Score '' '' 'missing' '没有有效轮次') -ComparisonState base)) 'single-missing'
    $singleMissingText = ($singleMissing.Xml.SelectNodes("//*[local-name()='text']") | ForEach-Object { $_.InnerText }) -join ' | '
    Check ($singleMissingText.Contains('有效 0/1')) 'single incomplete record shows gap'

    # SummaryOnly projects the completed statistics and explicit pair differences
    # before domain construction, layout, or SVG drawing.
    $mainSummary = Invoke-Summary $simulation 'summary-main'
    Check ($mainSummary.Bytes -lt 16384) 'main summary remains compact'
    Check ($mainSummary.Json.hasCost -eq $true -and
        ($mainSummary.Json.metrics | ForEach-Object { "$($_.key):$($_.role)" }) -join ',' -ceq 'power:cost,score:benefit') 'summary metric order and roles'
    Check ($mainSummary.Json.analysis.configurationCount -eq 6 -and
        $mainSummary.Json.analysis.adjacentPairCount -eq 5 -and
        $mainSummary.Json.analysis.conditionComparablePairCount -eq 5 -and
        $mainSummary.Json.analysis.comparisonEligiblePairCount -eq 4 -and
        $mainSummary.Json.analysis.explicitlyPairedPairCount -eq 4 -and
        $mainSummary.Json.analysis.validBenefitDeltaPairCount -eq 4 -and
        $mainSummary.Json.analysis.validCostDeltaPairCount -eq 4) 'summary main top counts'
    $mainR1 = Summary-Config $mainSummary.Json 'R1'
    Check ($mainR1.metrics.benefit.value -ceq '15300' -and $mainR1.metrics.benefit.sourceType -ceq 'round' -and
        $mainR1.metrics.benefit.counts.roundsValid -eq 3 -and $mainR1.metrics.benefit.counts.roundsTotal -eq 3 -and
        $mainR1.metrics.cost.value -ceq '480' -and $mainR1.metrics.cost.sourceType -ceq 'summary' -and
        $mainR1.metrics.cost.counts.summariesAdopted -eq 1) 'summary main independent stats'
    $mainR4R5 = Summary-Pair $mainSummary.Json 'R4' 'R5'
    Check ($mainR4R5.benefitDelta.value -ceq '30' -and $mainR4R5.costDelta.value -ceq '35' -and
        $mainR4R5.pairing.fromValidRoundCount -eq 3 -and $mainR4R5.pairing.toValidRoundCount -eq 3 -and
        $mainR4R5.pairing.matchedCount -eq 3 -and $mainR4R5.pairing.unmatchedACount -eq 0 -and
        $mainR4R5.pairing.unmatchedBCount -eq 0 -and $mainR4R5.pairing.matchedVolume -ceq 'multiple' -and
        $mainR4R5.pairing.coverageStatus -ceq 'complete-match' -and $mainR4R5.pairing.pairedMean -ceq '30' -and
        $mainR4R5.pairing.pairedMin -ceq '-50' -and $mainR4R5.pairing.pairedMax -ceq '80' -and
        $mainR4R5.pairing.upCount -eq 2 -and $mainR4R5.pairing.equalCount -eq 0 -and
        $mainR4R5.pairing.downCount -eq 1 -and
        (($mainR4R5.pairing.differences | ForEach-Object { "$($_.group)=$($_.delta)" }) -join ',') -ceq 'block_1=60,block_2=-50,block_3=80') 'summary main explicit pairing'
    $mainR5R6 = Summary-Pair $mainSummary.Json 'R5' 'R6'
    Check ($mainR5R6.conditionsComparable -eq $true -and $mainR5R6.comparisonEligible -eq $false -and
        $mainR5R6.effectiveState -ceq 'blocked' -and ($mainR5R6.reasonCodes -join ',') -ceq 'to-failed' -and
        $null -eq $mainR5R6.benefitDelta.value -and $mainR5R6.benefitDelta.reasonCode -ceq 'comparison-not-comparable' -and
        $mainR5R6.pairing.blockedByConfiguration -eq $true -and $mainR5R6.pairing.coverageStatus -ceq 'not-applicable' -and
        $null -eq $mainR5R6.pairing.pairedMean) 'summary failed segment remains blocked'

    $benefitOnlySummary = Invoke-Summary $benefitOnly 'summary-benefit-only'
    $benefitOnlyR4R5 = Summary-Pair $benefitOnlySummary.Json 'R4' 'R5'
    Check ($benefitOnlySummary.Json.hasCost -eq $false -and $benefitOnlySummary.Json.metrics.Count -eq 1 -and
        $benefitOnlySummary.Json.metrics[0].role -ceq 'benefit' -and
        $null -eq (Summary-Config $benefitOnlySummary.Json 'R4').metrics.cost -and
        $benefitOnlySummary.Json.analysis.validBenefitDeltaPairCount -eq 1 -and
        $benefitOnlySummary.Json.analysis.validCostDeltaPairCount -eq 0 -and
        $benefitOnlyR4R5.benefitDelta.value -ceq '60' -and
        $benefitOnlyR4R5.costDelta.reasonCode -ceq 'no-cost-metric' -and
        $benefitOnlyR4R5.pairing.matchedCount -eq 1 -and $benefitOnlyR4R5.pairing.matchedVolume -ceq 'single' -and
        $benefitOnlyR4R5.pairing.coverageStatus -ceq 'complete-match' -and
        $benefitOnlyR4R5.pairing.pairedMean -ceq '60' -and $benefitOnlyR4R5.pairing.pairedMin -ceq '60' -and
        $benefitOnlyR4R5.pairing.pairedMax -ceq '60') 'summary benefit-only single match'

    $partialDoc = Pair-Doc @([ordered]@{value='15810';group='g1'},[ordered]@{value='15820';group='g2'}) @(
        [ordered]@{value='15870';group='g1'},[ordered]@{value='15770';group='g2'},[ordered]@{value='15880';group='g3'})
    $partialSummary = Invoke-Summary $partialDoc 'summary-partial-pairing'
    $partialPair = Summary-Pair $partialSummary.Json 'R4' 'R5'
    Check ($partialPair.benefitDelta.value -ceq '25' -and $partialPair.pairing.pairedMean -ceq '5' -and
        $partialPair.pairing.pairedMin -ceq '-50' -and $partialPair.pairing.pairedMax -ceq '60' -and
        $partialPair.pairing.fromValidRoundCount -eq 2 -and $partialPair.pairing.toValidRoundCount -eq 3 -and
        $partialPair.pairing.matchedCount -eq 2 -and $partialPair.pairing.unmatchedACount -eq 0 -and
        $partialPair.pairing.unmatchedBCount -eq 1 -and $partialPair.pairing.matchedVolume -ceq 'multiple' -and
        $partialPair.pairing.coverageStatus -ceq 'partial-match' -and
        (($partialPair.pairing.differences | ForEach-Object { "$($_.group)=$($_.delta)" }) -join ',') -ceq 'g1=60,g2=-50' -and
        $partialPair.pairing.upCount -eq 1 -and $partialPair.pairing.downCount -eq 1) 'summary partial pairing keeps full and paired means separate'

    $noGroupEqualCounts = Pair-Doc @([ordered]@{value='1000';group=''},[ordered]@{value='1020';group=''}) @(
        [ordered]@{value='1100';group=''},[ordered]@{value='1100';group=''})
    $noGroupSummary = Invoke-Summary $noGroupEqualCounts 'summary-equal-count-no-group'
    $noGroupPair = Summary-Pair $noGroupSummary.Json 'R4' 'R5'
    Check ($noGroupPair.benefitDelta.value -ceq '90' -and $noGroupPair.pairing.fromValidRoundCount -eq 2 -and
        $noGroupPair.pairing.toValidRoundCount -eq 2 -and $noGroupPair.pairing.matchedCount -eq 0 -and
        $noGroupPair.pairing.unmatchedACount -eq 2 -and $noGroupPair.pairing.unmatchedBCount -eq 2 -and
        $noGroupPair.pairing.coverageStatus -ceq 'no-explicit-matches' -and
        $noGroupPair.pairing.matchedVolume -ceq 'none' -and $null -eq $noGroupPair.pairing.pairedMean -and
        $null -eq $noGroupPair.pairing.pairedMin -and $null -eq $noGroupPair.pairing.pairedMax) 'summary equal counts without groups never pair by position'

    $reorderedGroups = Pair-Doc @([ordered]@{value='1000';group='g1'},[ordered]@{value='1020';group='g2'}) @(
        [ordered]@{value='1080';group='g2'},[ordered]@{value='1100';group='g1'})
    $reorderedSummary = Invoke-Summary $reorderedGroups 'summary-reordered-groups'
    $reorderedPair = Summary-Pair $reorderedSummary.Json 'R4' 'R5'
    Check ($reorderedPair.benefitDelta.value -ceq '80' -and $reorderedPair.pairing.matchedCount -eq 2 -and
        $reorderedPair.pairing.pairedMean -ceq '80' -and $reorderedPair.pairing.pairedMin -ceq '60' -and
        $reorderedPair.pairing.pairedMax -ceq '100' -and
        (($reorderedPair.pairing.differences | ForEach-Object { "$($_.group)=$($_.delta)" }) -join ',') -ceq 'g2=60,g1=100') 'summary pairs explicit groups independent of array order'

    $duplicateDeltaDoc = Pair-Doc @([ordered]@{value='100';group='g1'},[ordered]@{value='100';group='g2'},[ordered]@{value='100';group='g3'}) @(
        [ordered]@{value='90';group='g1'},[ordered]@{value='90';group='g2'},[ordered]@{value='90';group='g3'})
    $duplicateDeltaSummary = Invoke-Summary $duplicateDeltaDoc 'summary-duplicate-deltas-all-down'
    $duplicateDeltaPair = Summary-Pair $duplicateDeltaSummary.Json 'R4' 'R5'
    Check ($duplicateDeltaPair.benefitDelta.value -ceq '-10' -and $duplicateDeltaPair.pairing.matchedCount -eq 3 -and
        $duplicateDeltaPair.pairing.differences.Count -eq 3 -and
        @($duplicateDeltaPair.pairing.differences | Where-Object delta -ceq '-10').Count -eq 3 -and
        (($duplicateDeltaPair.pairing.differences | ForEach-Object group) -join ',') -ceq 'g1,g2,g3' -and
        $duplicateDeltaPair.pairing.pairedMean -ceq '-10' -and
        $duplicateDeltaPair.pairing.pairedMin -ceq '-10' -and $duplicateDeltaPair.pairing.pairedMax -ceq '-10' -and
        $duplicateDeltaPair.pairing.upCount -eq 0 -and $duplicateDeltaPair.pairing.equalCount -eq 0 -and
        $duplicateDeltaPair.pairing.downCount -eq 3) 'summary keeps repeated paired differences and all-down counts'

    $crossZeroDoc = Pair-Doc $zeroBefore $negativeAfter
    $crossZeroSummary = Invoke-Summary $crossZeroDoc 'summary-cross-zero'
    $crossZeroPair = Summary-Pair $crossZeroSummary.Json 'R4' 'R5'
    Check ($crossZeroPair.benefitDelta.value -ceq '-1.66666666666666666666666667' -and
        $crossZeroPair.pairing.pairedMean -ceq '-1.6666666666666666666666666667' -and
        $crossZeroPair.pairing.pairedMin -ceq '-5' -and $crossZeroPair.pairing.pairedMax -ceq '0' -and
        $crossZeroPair.pairing.equalCount -eq 2 -and $crossZeroPair.pairing.downCount -eq 1 -and
        @($crossZeroPair.pairing.differences | Where-Object delta -ceq '0').Count -eq 2) 'summary preserves negative, cross-zero and real equal deltas'

    $allZeroDoc = Pair-Doc $allZeroBefore $allZeroAfter
    $allZeroSummary = Invoke-Summary $allZeroDoc 'summary-all-zero'
    $allZeroPair = Summary-Pair $allZeroSummary.Json 'R4' 'R5'
    Check ($allZeroPair.benefitDelta.value -ceq '0' -and $allZeroPair.costDelta.available -eq $false -and
        $allZeroPair.costDelta.reasonCode -ceq 'both-endpoints-unavailable' -and
        $allZeroPair.pairing.pairedMean -ceq '0' -and $allZeroPair.pairing.pairedMin -ceq '0' -and
        $allZeroPair.pairing.pairedMax -ceq '0' -and $allZeroPair.pairing.equalCount -eq 3 -and
        @($allZeroPair.pairing.differences | Where-Object delta -ceq '0').Count -eq 3) 'summary preserves measured zero equality'

    $microDoc = Pair-Doc @([ordered]@{value='1.000001';group='g1'}) @([ordered]@{value='1.000002';group='g1'})
    $microSummary = Invoke-Summary $microDoc 'summary-micro-precision'
    $microPair = Summary-Pair $microSummary.Json 'R4' 'R5'
    Check ($microPair.benefitDelta.value -ceq '0.000001' -and $microPair.pairing.pairedMean -ceq '0.000001' -and
        $microPair.pairing.differences[0].delta -ceq '0.000001') 'summary keeps microscopic nonzero decimal'
    $extremeSummary = Invoke-Summary $extremeMicro 'summary-extreme-micro'
    Check ((Summary-Pair $extremeSummary.Json 'B' 'C').benefitDelta.value -ceq '0.000000001' -and
        (Summary-Pair $extremeSummary.Json 'A' 'B').benefitDelta.value -ceq '999999999') 'summary keeps extreme decimal magnitudes'

    $roundSummary = Invoke-Summary $roundAndSummary 'summary-round-precedence'
    $roundA = Summary-Config $roundSummary.Json 'A'
    $roundPair = Summary-Pair $roundSummary.Json 'A' 'B'
    Check ($roundA.metrics.benefit.value -ceq '1050' -and $roundA.metrics.benefit.sourceType -ceq 'round' -and
        $roundA.metrics.benefit.counts.roundsValid -eq 2 -and $roundA.metrics.benefit.counts.summariesTotal -eq 1 -and
        $roundA.metrics.benefit.counts.summariesValid -eq 1 -and $roundA.metrics.benefit.counts.summariesAdopted -eq 0 -and
        $roundA.metrics.benefit.counts.summariesIgnored -eq 1 -and
        $roundPair.benefitDelta.value -ceq '150' -and $roundPair.pairing.matchedCount -eq 2 -and
        (($roundPair.pairing.differences | ForEach-Object { "$($_.group)=$($_.delta)" }) -join ',') -ceq 'g1=200,g2=100') 'summary rounds override summaries and summaries never pair'

    $summaryOnlyProjection = Invoke-Summary $summaryOnly 'summary-summary-only-evidence'
    $summaryA = Summary-Config $summaryOnlyProjection.Json 'A'
    $summaryProjectionPair = Summary-Pair $summaryOnlyProjection.Json 'A' 'B'
    Check ($summaryA.metrics.benefit.value -ceq '1000' -and $summaryA.metrics.benefit.sourceType -ceq 'summary' -and
        $summaryA.metrics.benefit.counts.roundsValid -eq 0 -and $summaryA.metrics.benefit.counts.summariesAdopted -eq 1 -and
        $summaryProjectionPair.benefitDelta.value -ceq '60' -and $summaryProjectionPair.pairing.fromValidRoundCount -eq 0 -and
        $summaryProjectionPair.pairing.toValidRoundCount -eq 0 -and $summaryProjectionPair.pairing.matchedCount -eq 0 -and
        $summaryProjectionPair.pairing.coverageStatus -ceq 'no-valid-rounds' -and
        $null -eq $summaryProjectionPair.pairing.pairedMean) 'summary source never invents retest rounds or pairs'

    $blockedFallback = Invoke-Summary $summaryWithFailedRound 'summary-failed-round-no-backfill'
    $blockedA = Summary-Config $blockedFallback.Json 'A'
    $blockedPair = Summary-Pair $blockedFallback.Json 'A' 'B'
    Check ($null -eq $blockedA.metrics.benefit.value -and $blockedA.metrics.benefit.sourceType -ceq 'none' -and
        $blockedA.metrics.benefit.evidenceState -ceq 'no-valid-round' -and
        $blockedA.metrics.benefit.valueReasonCode -ceq 'no-valid-round' -and
        $blockedA.metrics.benefit.counts.roundsTotal -eq 1 -and $blockedA.metrics.benefit.counts.roundsValid -eq 0 -and
        $blockedA.metrics.benefit.counts.summariesTotal -eq 1 -and $blockedA.metrics.benefit.counts.summariesValid -eq 1 -and
        $blockedA.metrics.benefit.counts.summariesAdopted -eq 0 -and $blockedA.metrics.benefit.counts.summariesIgnored -eq 1 -and
        $null -eq $blockedPair.benefitDelta.value -and $blockedPair.benefitDelta.reasonCode -ceq 'from-unavailable' -and
        $blockedPair.pairing.matchedCount -eq 0) 'summary failed rounds never use summary fallback'

    $ambiguousSummaryResult = Invoke-Summary $ambiguousSummary 'summary-ambiguous-multi'
    $ambiguousA = Summary-Config $ambiguousSummaryResult.Json 'A'
    $ambiguousProjectionPair = Summary-Pair $ambiguousSummaryResult.Json 'A' 'B'
    Check ($null -eq $ambiguousA.metrics.benefit.value -and $ambiguousA.metrics.benefit.evidenceState -ceq 'ambiguous-summaries' -and
        $ambiguousA.metrics.benefit.valueReasonCode -ceq 'ambiguous-summaries' -and
        $ambiguousA.metrics.benefit.counts.summariesTotal -eq 2 -and
        $ambiguousA.metrics.benefit.counts.summariesIgnored -eq 2 -and
        $null -eq $ambiguousProjectionPair.benefitDelta.value -and
        $ambiguousProjectionPair.benefitDelta.reasonCode -ceq 'from-unavailable') 'summary multiple summaries remain ambiguous'

    $missingSummaryResult = Invoke-Summary $missingDoc 'summary-missing-independent'
    $missingProjectionPair = Summary-Pair $missingSummaryResult.Json 'A' 'B'
    $missingB = Summary-Config $missingSummaryResult.Json 'B'
    Check ($null -eq $missingB.metrics.benefit.value -and $missingB.metrics.benefit.counts.roundsTotal -eq 1 -and
        $missingB.metrics.benefit.counts.roundsValid -eq 0 -and $missingB.metrics.benefit.counts.missing -eq 1 -and
        $null -eq $missingProjectionPair.benefitDelta.value -and $missingProjectionPair.benefitDelta.reasonCode -ceq 'to-unavailable' -and
        $missingProjectionPair.costDelta.value -ceq '-10' -and $missingProjectionPair.costDelta.available -eq $true) 'summary missing benefit leaves valid cost comparison intact'

    $costMissingDoc = Pair-Doc @([ordered]@{value='1000';group='g1'}) @([ordered]@{value='1060';group='g1'})
    $costMissingSummary = Invoke-Summary $costMissingDoc 'summary-cost-missing'
    $costMissingPair = Summary-Pair $costMissingSummary.Json 'R4' 'R5'
    $costMissingA = Summary-Config $costMissingSummary.Json 'R4'
    Check ($costMissingA.metrics.cost.value -eq $null -and $costMissingA.metrics.cost.sourceType -ceq 'none' -and
        $costMissingA.metrics.cost.valueReasonCode -ceq 'no-observations' -and
        $costMissingPair.benefitDelta.value -ceq '60' -and $costMissingPair.costDelta.available -eq $false -and
        $costMissingPair.costDelta.reasonCode -ceq 'both-endpoints-unavailable' -and
        $costMissingSummary.Json.analysis.validBenefitDeltaPairCount -eq 1 -and
        $costMissingSummary.Json.analysis.validCostDeltaPairCount -eq 0) 'summary missing cost keeps valid benefit difference'

    $summaryInvalidDoc = New-Doc @(
        New-Config A 1 '100' @(Score-Summary '' 's1' 'invalid' '摘要无效')
        New-Config B 2 '90' @(Score '1000' 'g1')
    )
    $summaryInvalidResult = Invoke-Summary $summaryInvalidDoc 'summary-single-invalid-unavailable'
    $summaryInvalidA = Summary-Config $summaryInvalidResult.Json 'A'
    Check ($null -eq $summaryInvalidA.metrics.benefit.value -and
        $summaryInvalidA.metrics.benefit.evidenceState -ceq 'summary-unavailable' -and
        $summaryInvalidA.metrics.benefit.valueReasonCode -ceq 'summary-unavailable' -and
        $summaryInvalidA.metrics.benefit.counts.summariesTotal -eq 1 -and
        $summaryInvalidA.metrics.benefit.counts.invalid -eq 1) 'summary single unusable summary has explicit reason'

    $mixedSummary = Invoke-Summary $mixedDoc 'summary-mixed-status-counts'
    $mixedA = Summary-Config $mixedSummary.Json 'A'
    $mixedPair = Summary-Pair $mixedSummary.Json 'A' 'B'
    Check ($mixedA.metrics.benefit.value -ceq '1000' -and
        $mixedA.metrics.benefit.counts.roundsTotal -eq 4 -and $mixedA.metrics.benefit.counts.roundsValid -eq 1 -and
        $mixedA.metrics.benefit.counts.failed -eq 1 -and $mixedA.metrics.benefit.counts.invalid -eq 1 -and
        $mixedA.metrics.benefit.counts.missing -eq 1 -and $mixedPair.benefitDelta.value -ceq '100' -and
        $mixedPair.pairing.matchedCount -eq 1 -and $mixedPair.pairing.unmatchedACount -eq 0 -and
        $mixedPair.pairing.unmatchedBCount -eq 0) 'summary keeps failed invalid and missing counts unweighted'

    $conditionConflict = Invoke-Summary $incompatible 'summary-condition-conflict'
    $conflictPair = Summary-Pair $conditionConflict.Json 'A' 'B'
    Check ($conditionConflict.Json.analysis.conditionComparablePairCount -eq 0 -and
        $conditionConflict.Json.analysis.comparisonEligiblePairCount -eq 0 -and
        $conflictPair.conditionsComparable -eq $false -and $conflictPair.comparisonEligible -eq $false -and
        $conflictPair.effectiveState -ceq 'incompatible' -and ($conflictPair.reasonCodes -join ',') -ceq 'condition-conflict' -and
        $null -eq $conflictPair.benefitDelta.value -and $conflictPair.benefitDelta.reasonCode -ceq 'comparison-not-comparable' -and
        (Summary-Config $conditionConflict.Json 'A').metrics.benefit.value -ceq '1000' -and
        (Summary-Config $conditionConflict.Json 'B').metrics.cost.value -ceq '90') 'summary condition conflict keeps stats but closes comparison'

    $unknownConditions = Conditions
    $unknownConditions.quality = '待确认'
    $unknownDoc = New-Doc @(
        New-Config A 1 '100' @(Score '1000' 'g1')
        New-Config B 2 '90' @(Score '1100' 'g1') -ConfigConditions $unknownConditions
    )
    $unknownSummary = Invoke-Summary $unknownDoc 'summary-condition-unknown'
    $unknownPair = Summary-Pair $unknownSummary.Json 'A' 'B'
    Check ($unknownPair.declaredComparison.state -ceq 'matched' -and $unknownPair.conditionsComparable -eq $false -and
        $unknownPair.comparisonEligible -eq $false -and $unknownPair.effectiveState -ceq 'incompatible' -and
        ($unknownPair.reasonCodes -join ',') -ceq 'condition-unknown' -and $unknownPair.pairing.coverageStatus -ceq 'not-applicable') 'summary unknown condition never bypasses matched declaration'

    $differentSummary = Invoke-Summary $different 'summary-declared-different'
    $differentPair = Summary-Pair $differentSummary.Json 'A' 'B'
    Check ($differentPair.conditionsComparable -eq $true -and $differentPair.comparisonEligible -eq $false -and
        $differentPair.effectiveState -ceq 'different' -and ($differentPair.reasonCodes -join ',') -ceq 'declared-different' -and
        $null -eq $differentPair.benefitDelta.value) 'summary declared different keeps independent condition gate'

    $declaredUnknownDoc = New-Doc @(
        New-Config A 1 '100' @(Score '1000' 'g1')
        New-Config B 2 '90' @(Score '1100' 'g1') -ComparisonState unknown -ComparisonReason '未记录关系'
    )
    $declaredUnknown = Invoke-Summary $declaredUnknownDoc 'summary-declared-unknown'
    Check ((Summary-Pair $declaredUnknown.Json 'A' 'B').reasonCodes -join ',' -ceq 'declared-unknown') 'summary declared unknown reason code'
    $declaredIncompatibleDoc = New-Doc @(
        New-Config A 1 '100' @(Score '1000' 'g1')
        New-Config B 2 '90' @(Score '1100' 'g1') -ComparisonState incompatible -ComparisonReason '配置口径不兼容'
    )
    $declaredIncompatible = Invoke-Summary $declaredIncompatibleDoc 'summary-declared-incompatible'
    Check ((Summary-Pair $declaredIncompatible.Json 'A' 'B').reasonCodes -join ',' -ceq 'declared-incompatible') 'summary declared incompatible reason code'

    $blockedMiddleDoc = New-Doc @(
        New-Config A 1 '100' @(Score '1000' 'g1')
        New-Config B 2 '90' @(Score '1100' 'g1') -Status failed -Reason '中间配置失败'
        New-Config C 3 '80' @(Score '1200' 'g1')
        New-Config D 4 '70' @(Score '1300' 'g1') -Status invalid -Reason '中间配置无效'
        New-Config E 5 '60' @(Score '1400' 'g1')
    )
    $blockedMiddle = Invoke-Summary $blockedMiddleDoc 'summary-middle-failed-invalid'
    Check ($blockedMiddle.Json.configurations.Count -eq 5 -and $blockedMiddle.Json.pairs.Count -eq 4 -and
        @($blockedMiddle.Json.pairs | Where-Object { $_.from -ceq 'A' -and $_.to -ceq 'C' }).Count -eq 0 -and
        @($blockedMiddle.Json.pairs | Where-Object { $_.from -ceq 'C' -and $_.to -ceq 'E' }).Count -eq 0 -and
        (Summary-Pair $blockedMiddle.Json 'A' 'B').reasonCodes -join ',' -ceq 'to-failed' -and
        (Summary-Pair $blockedMiddle.Json 'B' 'C').reasonCodes -join ',' -ceq 'from-failed' -and
        (Summary-Pair $blockedMiddle.Json 'C' 'D').reasonCodes -join ',' -ceq 'to-invalid' -and
        (Summary-Pair $blockedMiddle.Json 'D' 'E').reasonCodes -join ',' -ceq 'from-invalid' -and
        @($blockedMiddle.Json.pairs | Where-Object { $_.benefitDelta.available }).Count -eq 0) 'summary failure and invalid configurations block only adjacent segments'

    $singleSummary = Invoke-Summary (New-Doc @(New-Config A 1 '100' @(Score '1000' 'g1'))) 'summary-single-record'
    Check ($singleSummary.Json.analysis.configurationCount -eq 1 -and $singleSummary.Json.analysis.adjacentPairCount -eq 0 -and
        $singleSummary.Json.pairs.Count -eq 0 -and
        (Summary-Config $singleSummary.Json 'A').metrics.benefit.value -ceq '1000' -and
        (Summary-Config $singleSummary.Json 'A').metrics.cost.value -ceq '100') 'summary single config retains stats with no invented pair'
    $singleFailedDoc = New-Doc @(New-Config X 1 $null @() -Status failed -Reason '唯一记录失败' -ComparisonState base)
    $singleFailedSummary = Invoke-Summary $singleFailedDoc 'summary-single-failed'
    Check ($singleFailedSummary.Json.pairs.Count -eq 0 -and
        (Summary-Config $singleFailedSummary.Json 'X').status -ceq 'failed' -and
        (Summary-Config $singleFailedSummary.Json 'X').metrics.benefit.valueReasonCode -ceq 'configuration-failed') 'summary single failure stays explicit'

    $manySummary = Invoke-Summary (New-Doc $manyConfigs) 'summary-many-dense'
    Check ($manySummary.Json.configurations.Count -eq 8 -and $manySummary.Json.pairs.Count -eq 7 -and
        $manySummary.Json.analysis.configurationCount -eq 8 -and $manySummary.Json.analysis.adjacentPairCount -eq 7 -and
        $manySummary.Json.analysis.conditionComparablePairCount -eq 7 -and
        $manySummary.Json.analysis.comparisonEligiblePairCount -eq 7 -and
        $manySummary.Json.analysis.explicitlyPairedPairCount -eq 7 -and
        @($manySummary.Json.pairs | Where-Object { $_.pairing.matchedCount -eq 6 -and $_.pairing.differences.Count -eq 6 }).Count -eq 7) 'summary dense configs retain every pair and retest point'

    $specialDoc = New-Doc @(
        New-Config A 1 '100' @(Score '1000' 'g1')
        New-Config B 2 '90' @(Score '1100' 'g1') -ComparisonState different -ComparisonReason 'secret123'
    )
    $specialDoc.source = 'private sentinel'
    $specialDoc.configurations[0].label = '中文配置 A&B @100% (测试)'
    $specialDoc.configurations[0].observations[1].source = 'secret123'
    $specialDoc.configurations[0].conditions.device = 'private sentinel'
    $specialSummary = Invoke-Summary $specialDoc 'summary-special-private' -ExplicitTrue
    Check ($specialSummary.Json.configurations[0].label -ceq '中文配置 A&B @100% (测试)' -and
        $specialSummary.Raw -notmatch 'private sentinel|secret123|隔离测试夹具' -and
        $specialSummary.Raw -notmatch '定义|同一窗口内的配置平均功耗') 'summary special text is JSON-safe and privacy filtered'

    $safeRenderer = $renderer.Replace("'", "''")
    $safeInput = $partialSummary.Input.Replace("'", "''")
    $cultureRun = Invoke-RendererCommand "& { [Globalization.CultureInfo]::CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('de-DE'); & '$safeRenderer' -Path '$safeInput' -SummaryOnly }"
    Check ($cultureRun.Code -eq 0 -and $cultureRun.Stdout.Count -eq 1 -and !$cultureRun.Stderr.Trim() -and
        ([string]$cultureRun.Stdout[0]) -ceq $partialSummary.Raw) 'summary decimal strings are culture invariant'

    $explicitFalseOutput = Join-Path $dir 'summary-false.svg'
    $safeOutput = $explicitFalseOutput.Replace("'", "''")
    $falseToken = [string][char]58 + [string][char]36 + 'false'
    $falseRun = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeInput' -OutputPath '$safeOutput' -Layout Mobile -SummaryOnly$falseToken"
    Check ($falseRun.Code -eq 0 -and $falseRun.Stdout.Count -eq 0 -and !$falseRun.Stderr.Trim() -and
        (Test-Path -LiteralPath $explicitFalseOutput -PathType Leaf)) 'summary explicit false preserves SVG mode'
    $expectedFalseOutput = Join-Path $dir 'summary-false-expected.svg'
    $regularRun = Invoke-Render $partialSummary.Input $expectedFalseOutput 'Mobile'
    Check ($regularRun.Code -eq 0 -and
        (Get-FileHash -LiteralPath $explicitFalseOutput).Hash -ceq (Get-FileHash -LiteralPath $expectedFalseOutput).Hash) 'summary false output matches default SVG renderer'

    $wrongExtension = Join-Path $dir 'summary.txt'
    [IO.File]::WriteAllText($wrongExtension, '{}', [Text.UTF8Encoding]::new($false))
    $invalidJson = Join-Path $dir 'summary-invalid.json'
    [IO.File]::WriteAllText($invalidJson, '{"source":"private sentinel",', [Text.UTF8Encoding]::new($false))
    $oversizeJson = Join-Path $dir 'summary-oversize.json'
    [IO.File]::WriteAllText($oversizeJson, ('{"private sentinel":"secret123"}' + ('x' * 1048576)), [Text.UTF8Encoding]::new($false))
    Assert-SummaryRejected $wrongExtension @('-Path', $wrongExtension, '-SummaryOnly') 'summary-wrong-extension'
    Assert-SummaryRejected $partialSummary.Input @('-Path', $partialSummary.Input, '-OutputPath', (Join-Path $dir 'conflict.svg'), '-SummaryOnly') 'summary-output-conflict'
    Assert-SummaryRejected $partialSummary.Input @('-Path', $partialSummary.Input, '-Layout', 'Desktop', '-SummaryOnly') 'summary-default-layout-conflict'
    Assert-SummaryRejected '' @('-SummaryOnly') 'summary-missing-path'
    Assert-SummaryRejected $invalidJson @('-Path', $invalidJson, '-SummaryOnly') 'summary-invalid-json'
    Assert-SummaryRejected $oversizeJson @('-Path', $oversizeJson, '-SummaryOnly') 'summary-oversize-input'
    $privatePathDoc = New-Doc @(
        New-Config A 1 '100' @(Score '1000' 'g1')
        New-Config B 2 '90' @(Score '1100' 'g1')
    )
    $privatePathDoc.configurations[0].id = 'C:private sentinel'
    $privatePathInput = Write-SummaryInput $privatePathDoc 'summary-private-path'
    Assert-SummaryRejected $privatePathInput @('-Path', $privatePathInput, '-SummaryOnly') 'summary-private-path'
    $duplicateGroupDoc = New-Doc @(
        New-Config A 1 '100' @((Score '1000' 'g1'),(Score '1001' 'g1'))
        New-Config B 2 '90' @(Score '1100' 'g1')
    )
    $duplicateGroupInput = Write-SummaryInput $duplicateGroupDoc 'summary-duplicate-group'
    Assert-SummaryRejected $duplicateGroupInput @('-Path', $duplicateGroupInput, '-SummaryOnly') 'summary-duplicate-group'
    $failedZeroDoc = New-Doc @(
        New-Config A 1 '100' @(Score '1000' 'g1')
        New-Config B 2 '0' @(Score '0' 'g1')
    )
    $failedZeroDoc.configurations[1].status = 'failed'
    $failedZeroDoc.configurations[1].reason = '失败不能写入零值'
    $failedZeroInput = Write-SummaryInput $failedZeroDoc 'summary-failed-zero'
    Assert-SummaryRejected $failedZeroInput @('-Path', $failedZeroInput, '-SummaryOnly') 'summary-failed-zero'
    $falseMissing = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeInput' -SummaryOnly$falseToken"
    Check ($falseMissing.Code -ne 0 -and $falseMissing.Stdout.Count -eq 0 -and
        $falseMissing.Stderr.Trim() -ceq 'Adjacent benefit rejected. Check local paths, prepared input and layout.') 'summary false keeps original rejection protocol'

    $active = New-Doc @(
        New-Config '<script>' 1 '100' @()
        New-Config B 2 '90' @()
    )
    $null = Invoke-Doc $active 'active-content' 'Desktop' 2

    $private = New-Doc @(
        New-Config 'C:\private sentinel' 1 '100' @()
        New-Config B 2 '90' @()
    )
    $null = Invoke-Doc $private 'private-path' 'Desktop' 2

    $duplicate = New-Doc @(
        New-Config A 1 '100' @((Score '1000' 'g1'), (Score '1001' 'g1'))
        New-Config B 2 '90' @((Score '1100' 'g1'), (Score '1101' 'g1'))
    )
    $null = Invoke-Doc $duplicate 'duplicate-group' 'Desktop' 2

    $failedZero = New-Config B 2 '0' @(Score '0' 'g1')
    $failedZero.status = 'failed'
    $failedZero.reason = '失败不能写入零值'
    $null = Invoke-Doc (New-Doc @((New-Config A 1 '100' @(Score '1000' 'g1')), $failedZero)) 'failed-zero' 'Desktop' 2

    $overwrite = Invoke-Doc $simulation 'overwrite'
    $beforeHash = (Get-FileHash -LiteralPath $overwrite.Output -Algorithm SHA256).Hash
    $again = Invoke-Render $overwrite.Input $overwrite.Output 'Desktop'
    Check ($again.Code -eq 2 -and $again.Stderr -match 'Adjacent benefit rejected' -and
        (Get-FileHash -LiteralPath $overwrite.Output -Algorithm SHA256).Hash -eq $beforeHash) 'no overwrite'

    $largeInput = Join-Path $dir 'large.json'
    $largeOutput = Join-Path $dir 'large.svg'
    [IO.File]::WriteAllText($largeInput, (' ' * 1048577), [Text.UTF8Encoding]::new($false))
    $large = Invoke-Render $largeInput $largeOutput 'Desktop'
    Check ($large.Code -eq 2 -and !(Test-Path -LiteralPath $largeOutput)) 'input size bound'

    $badLayout = Invoke-Render $overwrite.Input (Join-Path $dir 'bad-layout.svg') 'secret123'
    Check ($badLayout.Code -eq 2 -and $badLayout.Stderr -notmatch 'secret123') 'invalid layout refusal'

# D5-03 R1 structured views: project the already-computed adjacent model.
    $queryInvalid = 'Adjacent benefit query rejected. Check view, selectors and evidence version.'
    $versionMismatch = 'Adjacent benefit query rejected. Evidence version does not match the current input.'
    $viewInput = $mainSummary.Input
    $expectedDigest = (Get-FileHash -LiteralPath $viewInput -Algorithm SHA256).Hash.ToLowerInvariant()
    $expectedVersion = 'sha256:' + $expectedDigest
    $overview = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Overview') 'view-main-overview'
    $ov = $overview.Json
    Check (($ov.PSObject.Properties.Name -join ',') -ceq
        'queryVersion,kind,view,evidenceVersion,provenance,deltaConvention,metrics,configurationOrder,analysis,adjacentPairs,objectivePhenomena,coverage,limitations') 'overview top fields'
    Check ($ov.queryVersion -ceq '1.0' -and $ov.kind -ceq 'adjacent-benefit-query' -and $ov.view -ceq 'overview' -and
        $ov.deltaConvention -ceq 'to-minus-from') 'overview identity'
    Check ($ov.evidenceVersion.algorithm -ceq 'sha256' -and $ov.evidenceVersion.canonical -ceq 'raw-input-bytes' -and
        $ov.evidenceVersion.value -ceq $expectedVersion -and $ov.evidenceVersion.inputBytes -eq (Get-Item -LiteralPath $viewInput).Length) 'overview raw-byte evidence version'
    Check ($ov.provenance.inputSchemaVersion -ceq 'adjacency-v1' -and $ov.provenance.sourceAlias -ceq [string]$simulation.source -and
        $ov.provenance.sourceAliasMeaning -ceq 'opaque-display-alias' -and $ov.provenance.sourceAliasVerified -eq $false -and
        $null -eq $ov.provenance.sourceType -and $null -eq $ov.provenance.simulated -and
        $ov.provenance.originDeclarationStatus -ceq 'not-provided-by-input-contract') 'overview provenance does not infer data origin'
    Check (($ov.metrics | ForEach-Object { "$($_.key):$($_.role):$($_.label):$($_.unit)" }) -join '|' -ceq
        'power:cost:平均功耗:W|score:benefit:得分:分') 'overview metric roles units names'
    Check ((@($ov.configurationOrder | ForEach-Object { "$($_.order)=$($_.id)" }) -join ',') -ceq
        '1=R1,2=R2,3=R3,4=R4,5=R5,6=R6') 'overview original configuration order'
    foreach ($name in @('configurationCount','adjacentPairCount','conditionComparablePairCount','comparisonEligiblePairCount',
        'explicitlyPairedPairCount','validBenefitDeltaPairCount','validCostDeltaPairCount')) {
        Check ([int]$ov.analysis.$name -eq [int]$mainSummary.Json.analysis.$name) "overview analysis $name agrees with v1 Full"
    }
    Check ($ov.analysis.configurationStatusCounts.recorded -eq 5 -and $ov.analysis.configurationStatusCounts.failed -eq 1 -and
        $ov.analysis.configurationStatusCounts.invalid -eq 0 -and
        $ov.analysis.observationStatusCounts.total -eq 20 -and $ov.analysis.observationStatusCounts.valid -eq 20 -and
        $ov.analysis.observationStatusCounts.failed -eq 0 -and $ov.analysis.observationStatusCounts.invalid -eq 0 -and
        $ov.analysis.observationStatusCounts.missing -eq 0 -and
        $ov.analysis.configurationMetricEvidenceStateCounts.round -eq 5 -and
        $ov.analysis.configurationMetricEvidenceStateCounts.summary -eq 5 -and
        $ov.analysis.configurationMetricEvidenceStateCounts.'no-observations' -eq 2) 'overview observation and evidence counts'
    Check ($ov.analysis.issueCounts.failedConfigurationCount -eq 1 -and
        $ov.analysis.issueCounts.comparisonNotEligiblePairCount -eq 1 -and
        $ov.analysis.issueCounts.benefitDeltaUnavailablePairCount -eq 1 -and
        $ov.analysis.issueCounts.costDeltaUnavailablePairCount -eq 1 -and
        $ov.analysis.issueCounts.objectivePhenomenonCount -eq 5 -and
        $ov.analysis.pairEffectiveStateCounts.matched -eq 4 -and $ov.analysis.pairEffectiveStateCounts.blocked -eq 1 -and
        $ov.analysis.pairingCoverageCounts.'complete-match' -eq 4 -and $ov.analysis.pairingCoverageCounts.'not-applicable' -eq 1) 'overview issue summary'
    Check ($ov.adjacentPairs.Count -eq 5) 'overview complete pair directory'
    Check ((@($ov.adjacentPairs | ForEach-Object { "$($_.pairIndex):$($_.selector)" }) -join ',') -ceq
        '1:R1:R2,2:R2:R3,3:R3:R4,4:R4:R5,5:R5:R6') 'overview stable pair selectors and original order'
    $ov45 = @($ov.adjacentPairs | Where-Object { $_.pairIndex -eq 4 })[0]
    $ov56 = @($ov.adjacentPairs | Where-Object { $_.pairIndex -eq 5 })[0]
    Check ($ov45.from -ceq 'R4' -and $ov45.to -ceq 'R5' -and $ov45.effectiveState -ceq 'matched' -and
        $ov45.comparisonEligible -eq $true -and $ov45.benefitDelta.available -eq $true -and $ov45.benefitDelta.value -ceq '30' -and
        $null -eq $ov45.benefitDelta.reasonCode -and $ov45.costDelta.value -ceq '35' -and
        $ov45.pairing.comparisonAvailable -eq $true -and $ov45.pairing.matchedCount -eq 3 -and
        $ov45.pairing.unmatchedACount -eq 0 -and $ov45.pairing.unmatchedBCount -eq 0 -and
        $ov45.pairing.coverageStatus -ceq 'complete-match') 'overview compact valid pair'
    Check ($ov56.effectiveState -ceq 'blocked' -and $ov56.comparisonEligible -eq $false -and
        (($ov56.reasonCodes -join ',') -ceq 'to-failed') -and $ov56.benefitDelta.available -eq $false -and
        $null -eq $ov56.benefitDelta.value -and $ov56.benefitDelta.reasonCode -ceq 'comparison-not-comparable' -and
        $ov56.pairing.comparisonAvailable -eq $false -and $null -eq $ov56.pairing.unmatchedACount -and
        $null -eq $ov56.pairing.unmatchedBCount -and $ov56.pairing.coverageStatus -ceq 'not-applicable') 'overview non-applicable unmatched is null'
    $old56 = Summary-Pair $mainSummary.Json 'R5' 'R6'
    Check ($old56.pairing.unmatchedACount -eq 0 -and $old56.pairing.unmatchedBCount -eq 0 -and
        $old56.pairing.fromValidRoundCount -eq 3 -and $old56.pairing.toValidRoundCount -eq 0 -and
        $old56.pairing.coverageStatus -ceq 'not-applicable') 'v1 Full retains legacy numeric unmatched contract'
    Check ((@($ov.objectivePhenomena | ForEach-Object code) -join ',') -ceq
        'benefit-positive-gain-narrowing,cost-positive-increment-expanding,benefit-narrowing-with-cost-increment-expanding,paired-range-strictly-spans-zero,adjacent-comparison-interruption') 'overview objective phenomena stable codes and order'
    $benefitTrend = @($ov.objectivePhenomena | Where-Object code -ceq 'benefit-positive-gain-narrowing')[0]
    $costTrend = @($ov.objectivePhenomena | Where-Object code -ceq 'cost-positive-increment-expanding')[0]
    $bothTrend = @($ov.objectivePhenomena | Where-Object code -ceq 'benefit-narrowing-with-cost-increment-expanding')[0]
    Check ((@($benefitTrend.pairIndexes) -join ',') -ceq '1,2,3,4' -and
        (@($benefitTrend.evidence | ForEach-Object benefitMeanDelta) -join ',') -ceq '250,200,60,30' -and
        (@($benefitTrend.selectors) -join ',') -ceq 'R1:R2,R2:R3,R3:R4,R4:R5' -and
        (@($costTrend.evidence | ForEach-Object costMeanDelta) -join ',') -ceq '15,20,25,35' -and
        (@($bothTrend.evidence | ForEach-Object { "$($_.benefitMeanDelta)/$($_.costMeanDelta)" }) -join ',') -ceq '250/15,200/20,60/25,30/35' -and
        $benefitTrend.mathematicalBasis.Length -gt 0 -and $benefitTrend.applicability.Length -gt 0) 'objective trend evidence and strict mathematical directions'
    $spanFact = @($ov.objectivePhenomena | Where-Object code -ceq 'paired-range-strictly-spans-zero')[0]
    $stopFact = @($ov.objectivePhenomena | Where-Object code -ceq 'adjacent-comparison-interruption')[0]
    Check ((@($spanFact.pairIndexes) -join ',') -ceq '4' -and $spanFact.evidence[0].pairedMin -ceq '-50' -and
        $spanFact.evidence[0].pairedMax -ceq '80' -and $spanFact.evidence[0].pairedMean -ceq '30' -and
        $stopFact.pairIndexes[0] -eq 5 -and $stopFact.evidence[0].comparisonEligible -eq $false -and
        (($stopFact.evidence[0].reasonCodes -join ',') -ceq 'to-failed')) 'objective span and interruption facts'
    Check ($ov.coverage.status -ceq 'overview-complete' -and $ov.coverage.wholeInputDirectoryReturned -eq $true -and
        $ov.coverage.returned.configurationOrderEntries -eq 6 -and $ov.coverage.returned.adjacentPairEntries -eq 5 -and
        $ov.coverage.returned.objectivePhenomena -eq 5 -and
        $ov.coverage.notReturned[0].kind -ceq 'configuration-statistics' -and
        $ov.coverage.furtherQueries.detail.parameter -ceq 'Pair') 'overview complete coverage and query hints'
    Check ($ov.limitations -contains 'missing-failed-invalid-and-incomparable-values-are-not-zero' -and
        $ov.limitations -contains 'objective-phenomena-are-descriptive-not-significance-or-recommendations') 'overview machine-readable limits'
    Check ($overview.Bytes -lt $mainSummary.Bytes -and $overview.Bytes -lt 16384) 'overview is lighter than v1 Full'
    Check ($overview.Raw -notmatch '模拟配置 R|private sentinel|secret123|"adoptedObservationIds"|"matchedVolume"|"declaredComparison"|"statusReasonPresent"') 'overview omits verbose configuration and full paired-difference bodies'

    $detail = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Detail','-Pair','R4:R5','-ExpectedEvidenceVersion',$expectedVersion) 'view-detail-single'
    $dt = $detail.Json
    Check (($dt.PSObject.Properties.Name -join ',') -ceq
        'queryVersion,kind,view,evidenceVersion,provenance,deltaConvention,metrics,selection,result,objectivePhenomena,coverage,limitations') 'detail top fields'
    Check ($dt.view -ceq 'detail' -and $dt.kind -ceq 'adjacent-benefit-query' -and
        $dt.evidenceVersion.value -ceq $ov.evidenceVersion.value -and $dt.evidenceVersion.inputBytes -eq $ov.evidenceVersion.inputBytes) 'evidence version stable across selection scopes'
    Check ($dt.selection.kind -ceq 'pairs' -and $dt.selection.mode -ceq 'explicit' -and
        (($dt.selection.requested -join ',') -ceq 'R4:R5') -and $dt.selection.requestedReferenceCount -eq 1 -and
        $dt.selection.resolvedPairCount -eq 1 -and $dt.selection.deduplicatedReferenceCount -eq 0 -and
        $dt.selection.resolved[0].pairIndex -eq 4 -and $dt.selection.resolved[0].selector -ceq 'R4:R5' -and
        ($dt.selection.resolved[0].requestedBy -join ',') -ceq 'R4:R5') 'detail single selector resolution'
    $d45 = View-Pair $dt 4
    $old45 = Summary-Pair $mainSummary.Json 'R4' 'R5'
    Check ($d45.selector -ceq 'R4:R5' -and $d45.from -ceq 'R4' -and $d45.to -ceq 'R5' -and
        $d45.effectiveState -ceq $old45.effectiveState -and $d45.conditionsComparable -eq $old45.conditionsComparable -and
        $d45.comparisonEligible -eq $old45.comparisonEligible -and (($d45.reasonCodes -join ',') -ceq ($old45.reasonCodes -join ',')) -and
        $d45.declaredComparison.state -ceq $old45.declaredComparison.state -and $d45.declaredComparison.reasonPresent -eq $old45.declaredComparison.reasonPresent) 'detail pair state matches v1 Full'
    Check (($d45.benefitDelta | ConvertTo-Json -Compress -Depth 8) -ceq ($old45.benefitDelta | ConvertTo-Json -Compress -Depth 8) -and
        ($d45.costDelta | ConvertTo-Json -Compress -Depth 8) -ceq ($old45.costDelta | ConvertTo-Json -Compress -Depth 8)) 'detail full means and deltas match v1 Full'
    Check (($d45.pairing | ConvertTo-Json -Compress -Depth 8) -ceq ($old45.pairing | ConvertTo-Json -Compress -Depth 8) -and
        $d45.pairing.matchedCount -eq 3 -and $d45.pairing.differences.Count -eq 3 -and
        (@($d45.pairing.differences | ForEach-Object { "$($_.group)=$($_.delta)" }) -join ',') -ceq 'block_1=60,block_2=-50,block_3=80' -and
        $d45.pairing.pairedMean -ceq '30' -and $d45.pairing.pairedMin -ceq '-50' -and $d45.pairing.pairedMax -ceq '80' -and
        $d45.pairing.upCount -eq 2 -and $d45.pairing.equalCount -eq 0 -and $d45.pairing.downCount -eq 1) 'detail returns every explicit difference and paired statistics'
    $newEndpoints = $dt.result.configurations | ConvertTo-Json -Compress -Depth 20
    $oldEndpoints = @($mainSummary.Json.configurations | Where-Object { $_.id -ceq 'R4' -or $_.id -ceq 'R5' }) | ConvertTo-Json -Compress -Depth 20
    Check (($dt.result.configurations.id -join ',') -ceq 'R4,R5' -and $newEndpoints -ceq $oldEndpoints) 'detail endpoint evidence equals v1 Full for selected endpoints only'
    Check ((@($dt.objectivePhenomena | ForEach-Object code) -join ',') -ceq 'paired-range-strictly-spans-zero' -and
        (@($d45.phenomenonCodes) -join ',') -ceq 'paired-range-strictly-spans-zero' -and
        $dt.coverage.status -ceq 'complete-for-selection' -and $dt.coverage.wholeInputPairsSelected -eq $false -and
        $dt.coverage.returned.adjacentPairs -eq 1 -and $dt.coverage.returned.configurations -eq 2 -and
        $dt.coverage.returned.pairedBenefitDifferences -eq 3 -and
        @($dt.coverage.notReturned | Where-Object kind -ceq 'adjacent-pairs')[0].count -eq 4 -and
        @($dt.coverage.notReturned | Where-Object kind -ceq 'configurations')[0].count -eq 4) 'detail local phenomena and coverage'
    Check ($detail.Bytes -lt $mainSummary.Bytes -and $detail.Raw -notmatch '模拟配置 R1|模拟配置 R2|模拟配置 R3|模拟配置 R6') 'detail does not leak unrelated endpoint details'

    $multiTokens = 'R4:R5,R2:R3,2,R2:R3,R3:R4,3'
    $multi = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Detail','-Pair',$multiTokens) 'view-detail-multi-shared'
    $mt = $multi.Json
    Check (($mt.result.pairs.pairIndex -join ',') -ceq '2,3,4' -and $mt.result.pairs.Count -eq 3 -and
        $mt.selection.requestedReferenceCount -eq 6 -and $mt.selection.resolvedPairCount -eq 3 -and
        $mt.selection.deduplicatedReferenceCount -eq 3 -and
        ($mt.selection.resolved[0].requestedBy -join ',') -ceq 'R2:R3,2,R2:R3' -and
        ($mt.selection.resolved[1].requestedBy -join ',') -ceq 'R3:R4,3' -and
        ($mt.selection.resolved[2].requestedBy -join ',') -ceq 'R4:R5') 'multi selector stable original order, aliases and duplicates'
    Check (($mt.result.configurations.id -join ',') -ceq 'R2,R3,R4,R5' -and
        $mt.result.configurations.Count -eq 4 -and
        (@($mt.result.configurations | Where-Object id -ceq 'R3').Count) -eq 1 -and
        $mt.coverage.returned.configurations -eq 4 -and $mt.coverage.returned.pairedBenefitDifferences -eq 9) 'shared endpoint is returned once and paired differences are complete'
    foreach ($pairIndex in @(2,3,4)) {
        $fromId = @('R1','R2','R3','R4','R5')[$pairIndex - 1]
        $toId = @('R2','R3','R4','R5','R6')[$pairIndex - 1]
        $projected = View-Pair $mt $pairIndex
        $historical = Summary-Pair $mainSummary.Json $fromId $toId
        Check (($projected.pairing | ConvertTo-Json -Compress -Depth 8) -ceq ($historical.pairing | ConvertTo-Json -Compress -Depth 8) -and
            ($projected.benefitDelta | ConvertTo-Json -Compress -Depth 8) -ceq ($historical.benefitDelta | ConvertTo-Json -Compress -Depth 8)) "detail multi pair $pairIndex matches v1 Full"
    }
    Check ((@($mt.objectivePhenomena | ForEach-Object code) -join ',') -ceq 'paired-range-strictly-spans-zero' -and
        $mt.objectivePhenomena[0].pairIndexes[0] -eq 4 -and $mt.coverage.wholeInputPairsSelected -eq $false) 'detail phenomena require full selected evidence'

    $singleOrdinal = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Detail','-Pair','4') 'view-detail-ordinal'
    Check ($singleOrdinal.Json.selection.resolved[0].pairIndex -eq 4 -and $singleOrdinal.Json.selection.resolved[0].selector -ceq 'R4:R5' -and
        (($singleOrdinal.Json.result.pairs[0] | ConvertTo-Json -Compress -Depth 20) -ceq ($d45 | ConvertTo-Json -Compress -Depth 20))) 'ordinal and stable ID resolve the same underlying pair details'

    $partialDetail = Invoke-StructuredView $partialSummary.Input @('-SummaryOnly','-View','Detail','-Pair','1') 'view-detail-partial'
    $pView = View-Pair $partialDetail.Json 1
    $pOld = $partialSummary.Json.pairs[0]
    Check ($pView.benefitDelta.value -ceq '25' -and $pView.pairing.pairedMean -ceq '5' -and
        $pView.pairing.differences.Count -eq 2 -and (($pView.pairing.differences | ForEach-Object delta) -join ',') -ceq '60,-50' -and
        $pView.pairing.pairedMin -ceq '-50' -and $pView.pairing.pairedMax -ceq '60' -and
        $pView.pairing.matchedCount -eq 2 -and $pView.pairing.unmatchedACount -eq 0 -and $pView.pairing.unmatchedBCount -eq 1 -and
        $null -ne $pView.pairing.unmatchedACount -and $partialDetail.Raw -match '"unmatchedACount":0' -and
        ($pView.pairing | ConvertTo-Json -Compress -Depth 8) -ceq ($pOld.pairing | ConvertTo-Json -Compress -Depth 8)) 'detail keeps full mean +25 separate from paired mean +5 and numeric true-zero unmatched count'

    $blockedDetail = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Detail','-Pair','R5:R6') 'view-detail-incomparable'
    $bd = $blockedDetail.Json
    $bView = View-Pair $bd 5
    Check ($bd.coverage.status -ceq 'complete-for-selection' -and $bView.effectiveState -ceq 'blocked' -and
        $bView.comparisonEligible -eq $false -and (($bView.reasonCodes -join ',') -ceq 'to-failed') -and
        $bView.benefitDelta.available -eq $false -and $null -eq $bView.benefitDelta.value -and
        $bView.pairing.comparisonAvailable -eq $false -and $null -eq $bView.pairing.unmatchedACount -and
        $null -eq $bView.pairing.unmatchedBCount -and $bView.pairing.fromValidRoundCount -eq 3 -and
        $bView.pairing.toValidRoundCount -eq 0 -and $bView.pairing.matchedCount -eq 0 -and
        $bView.pairing.coverageStatus -ceq 'not-applicable' -and $bView.pairing.differences.Count -eq 0 -and
        $null -eq $bView.pairing.pairedMean -and ($bd.result.configurations.id -join ',') -ceq 'R5,R6') 'legal but non-comparable adjacent pair returns real blocked state, endpoint evidence and null unmatched counts'

    $unknown = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Detail','-Pair','ZZZZ:R1') 'view-detail-unknown-id'
    Check ($unknown.Json.coverage.status -ceq 'not-found' -and $null -eq $unknown.Json.result -and
        @($unknown.Json.objectivePhenomena).Count -eq 0 -and $unknown.Json.selection.unresolved.Count -eq 1 -and
        $unknown.Json.selection.unresolved[0].kind -ceq 'pair-id' -and $unknown.Json.selection.unresolved[0].status -ceq 'not-found' -and
        $unknown.Json.selection.unresolved[0].reason -ceq 'unknown-configuration' -and
        ($unknown.Json.selection.unresolved[0].unknownIds -join ',') -ceq 'ZZZZ' -and $unknown.Json.selection.resolvedPairCount -eq 0) 'unknown stable ID is controlled not-found'
    Check ($unknown.Raw -notmatch '模拟配置 R|benefitMeanDelta|pairedMean') 'unknown object response leaks no configuration or pair details'
    $outOfRange = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Detail','-Pair','999999999999999999999999999999') 'view-detail-out-of-range'
    Check ($outOfRange.Json.coverage.status -ceq 'not-found' -and $null -eq $outOfRange.Json.result -and
        $outOfRange.Json.selection.unresolved[0].kind -ceq 'pair-index' -and $outOfRange.Json.selection.unresolved[0].status -ceq 'not-found' -and
        $outOfRange.Json.selection.unresolved[0].reason -ceq 'out-of-range') 'out-of-range ordinal is structured not-found'
    $nonAdjacent = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Detail','-Pair','R2:R4') 'view-detail-non-adjacent'
    Check ($nonAdjacent.Json.coverage.status -ceq 'not-found' -and $null -eq $nonAdjacent.Json.result -and
        $nonAdjacent.Json.selection.unresolved[0].status -ceq 'not-adjacent' -and
        $nonAdjacent.Json.selection.unresolved[0].reason -ceq 'both-configurations-are-known-but-not-adjacent') 'known non-adjacent configurations are not aliased to another pair'
    $reverse = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Detail','-Pair','R2:R1') 'view-detail-reverse'
    Check ($reverse.Json.coverage.status -ceq 'not-found' -and $null -eq $reverse.Json.result -and
        $reverse.Json.selection.unresolved[0].status -ceq 'direction-reversed' -and
        $reverse.Json.selection.unresolved[0].allowedSelector -ceq 'R1:R2') 'reversed direction is distinguished and never silently reversed'
    $mixed = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Detail','-Pair','R1:R2,ZZZZ:R1') 'view-detail-mixed-unknown'
    Check ($mixed.Json.coverage.status -ceq 'not-found' -and $null -eq $mixed.Json.result -and
        $mixed.Json.selection.resolvedPairCount -eq 1 -and $mixed.Json.selection.resolved[0].selector -ceq 'R1:R2' -and
        $mixed.Json.selection.unresolved.Count -eq 1 -and @($mixed.Json.objectivePhenomena).Count -eq 0 -and
        $mixed.Raw -notmatch '模拟配置 R|benefitMeanDelta|pairedMean|"pairing"') 'mixed known and unknown request fails closed without partial details'

    Assert-QueryRejected $viewInput @('-SummaryOnly','-View','Detail') 3 $queryInvalid 'view-detail-empty-selection'
    foreach ($badToken in @('0','01','R1-R2','r1:R2','R1:R2:R3','R1:r2','secret123:@',' ','R1:R2,','R1:R2,,R3:R4')) {
        Assert-QueryRejected $viewInput @('-SummaryOnly','-View','Detail','-Pair',$badToken) 3 $queryInvalid "view-detail-bad-format-$badToken"
    }
    Assert-QueryRejected $viewInput @('-SummaryOnly','-View','Overview','-Pair','1') 3 $queryInvalid 'view-overview-selector-conflict'
    Assert-QueryRejected $viewInput @('-SummaryOnly','-View','Full','-Pair','1') 3 $queryInvalid 'view-full-selector-conflict'
    Assert-QueryRejected $viewInput @('-SummaryOnly','-View','Compact') 3 $queryInvalid 'view-unknown-name'
    Assert-QueryRejected $viewInput @('-View','Overview') 3 $queryInvalid 'view-without-summary-only'
    Assert-QueryRejected $viewInput @('-SummaryOnly','-View','Detail','-Pair','1','-OutputPath',(Join-Path $dir 'view-conflict.svg')) 3 $queryInvalid 'view-detail-output-conflict'
    Assert-QueryRejected $viewInput @('-SummaryOnly','-View','Overview','-Layout','Desktop') 3 $queryInvalid 'view-overview-layout-conflict'
    Assert-QueryRejected $viewInput @('-SummaryOnly','-View','Overview','-ExpectedEvidenceVersion','sha256:abc') 3 $queryInvalid 'view-malformed-expected-version'
    Assert-QueryRejected $viewInput @('-SummaryOnly','-View','Full','-ExpectedEvidenceVersion',$expectedVersion) 3 $queryInvalid 'view-full-expected-version-conflict'
    Assert-QueryRejected $viewInput @('-ExpectedEvidenceVersion',$expectedVersion) 3 $queryInvalid 'expected-version-with-svg-mode'
    Assert-QueryRejected $viewInput @('-SummaryOnly','-View','Overview','-ExpectedEvidenceVersion',('sha256:' + ('0' * 64))) 4 $versionMismatch 'view-stale-expected-version'
    Check (!(Test-Path -LiteralPath (Join-Path $dir 'view-conflict.svg'))) 'rejected query writes no SVG'

    $emptyRun = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeInput' -SummaryOnly -View Detail -Pair @(); exit `$LASTEXITCODE"
    Check ($emptyRun.Code -eq 3 -and $emptyRun.Stdout.Count -eq 0 -and $emptyRun.TreeEqual -and $emptyRun.Stderr.Trim() -ceq $queryInvalid) 'bound empty Pair collection is a fixed query rejection'
    Assert-QueryRejected $viewInput @('-SummaryOnly','-View','Detail','-Pair','-1') 3 $queryInvalid 'view-detail-negative-ordinal'

    $detailChecked = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Detail','-Pair','R4:R5','-ExpectedEvidenceVersion',$expectedVersion) 'view-detail-matching-version'
    $overviewChecked = Invoke-StructuredView $viewInput @('-SummaryOnly','-View','Overview','-ExpectedEvidenceVersion',$expectedVersion) 'view-overview-matching-version'
    Check ($detailChecked.Raw -ceq $detail.Raw -and $overviewChecked.Raw -ceq $overview.Raw) 'matching ExpectedEvidenceVersion preserves exact output bytes'
    $originalBytes = [IO.File]::ReadAllBytes($viewInput)
    $changedText = [Text.Encoding]::UTF8.GetString($originalBytes).Replace('模拟配置 R1','模拟配置 R9')
    $changedPath = Join-Path $dir 'view-same-length-change.json'
    [IO.File]::WriteAllText($changedPath,$changedText,[Text.UTF8Encoding]::new($false))
    Check ((Get-Item -LiteralPath $changedPath).Length -eq $originalBytes.Length -and $changedText -cne [Text.Encoding]::UTF8.GetString($originalBytes)) 'same-length evidence mutation fixture'
    Assert-QueryRejected $changedPath @('-SummaryOnly','-View','Overview','-ExpectedEvidenceVersion',$expectedVersion) 4 $versionMismatch 'view-same-length-change-detected'
    $changedOverview = Invoke-StructuredView $changedPath @('-SummaryOnly','-View','Overview') 'view-changed-version'
    Check ($changedOverview.Json.evidenceVersion.inputBytes -eq $overview.Json.evidenceVersion.inputBytes -and
        $changedOverview.Json.evidenceVersion.value -cne $overview.Json.evidenceVersion.value) 'evidence version detects equal-length content changes'

    $oppositeDoc = New-Doc @(
        New-Config A 1 '50' @((Score '100' 'g1'),(Score '1000' 'g2'))
        New-Config B 2 '50' @(Score '120' 'g1')
    )
    $oppositeView = Invoke-StructuredView (Write-SummaryInput $oppositeDoc 'view-opposite-input') @('-SummaryOnly','-View','Detail','-Pair','1') 'view-phenomenon-opposite'
    $oppositePair = View-Pair $oppositeView.Json 1
    Check ($oppositePair.benefitDelta.value -ceq '-430' -and $oppositePair.pairing.pairedMean -ceq '20' -and
        (($oppositeView.Json.objectivePhenomena | ForEach-Object code) -join ',') -ceq 'full-and-paired-benefit-mean-opposite-direction' -and
        $oppositeView.Json.objectivePhenomena[0].evidence[0].fullBenefitMeanDelta -ceq '-430' -and
        $oppositeView.Json.objectivePhenomena[0].evidence[0].pairedBenefitMean -ceq '20') 'objective opposite full-mean and explicit paired-mean directions'

    $zeroMixDoc = New-Doc @(
        New-Config A 1 '10' @((Score '100' 'g1'),(Score '100' 'g2'))
        New-Config B 2 '10' @((Score '100' 'g1'),(Score '120' 'g2'))
    )
    $zeroMix = Invoke-StructuredView (Write-SummaryInput $zeroMixDoc 'view-zero-mix-input') @('-SummaryOnly','-View','Detail','-Pair','1') 'view-phenomenon-zero-mix'
    $zeroMixPair = View-Pair $zeroMix.Json 1
    Check ($zeroMixPair.pairing.pairedMin -ceq '0' -and $zeroMixPair.pairing.pairedMax -ceq '20' -and
        $zeroMixPair.pairing.pairedMean -ceq '10' -and $zeroMixPair.pairing.equalCount -eq 1 -and $zeroMixPair.pairing.upCount -eq 1 -and
        (($zeroMix.Json.objectivePhenomena | ForEach-Object code) -join ',') -ceq 'paired-differences-include-zero-and-nonzero') 'touch-zero is not strict cross-zero; real zero mixed with nonzero is distinct'
    $touchZero = Invoke-StructuredView $crossZeroSummary.Input @('-SummaryOnly','-View','Detail','-Pair','1') 'view-phenomenon-touch-zero'
    Check ($touchZero.Json.result.pairs[0].pairing.pairedMin -ceq '-5' -and $touchZero.Json.result.pairs[0].pairing.pairedMax -ceq '0' -and
        (($touchZero.Json.objectivePhenomena | ForEach-Object code) -join ',') -ceq 'paired-differences-include-zero-and-nonzero') 'negative-to-zero range is not strict cross-zero'
    $allZeroView = Invoke-StructuredView $allZeroSummary.Input @('-SummaryOnly','-View','Detail','-Pair','1') 'view-phenomenon-all-zero'
    Check ($allZeroView.Json.result.pairs[0].pairing.pairedMean -ceq '0' -and $allZeroView.Json.result.pairs[0].pairing.equalCount -eq 3 -and
        @($allZeroView.Json.objectivePhenomena).Count -eq 0) 'all real zero differences are neither missing nor zero-plus-nonzero'
    $noRoundView = Invoke-StructuredView $summaryOnlyProjection.Input @('-SummaryOnly','-View','Detail','-Pair','1') 'view-phenomenon-no-rounds'
    Check ($noRoundView.Json.result.pairs[0].pairing.coverageStatus -ceq 'no-valid-rounds' -and
        $noRoundView.Json.result.pairs[0].pairing.matchedCount -eq 0 -and $null -eq $noRoundView.Json.result.pairs[0].pairing.pairedMin -and
        $noRoundView.Json.result.pairs[0].pairing.unmatchedACount -eq 0 -and @($noRoundView.Json.objectivePhenomena).Count -eq 0) 'summary-only evidence is never a paired difference or real zero'
    $noGroupView = Invoke-StructuredView $noGroupSummary.Input @('-SummaryOnly','-View','Detail','-Pair','1') 'view-phenomenon-no-groups'
    Check ($noGroupView.Json.result.pairs[0].pairing.coverageStatus -ceq 'no-explicit-matches' -and
        $noGroupView.Json.result.pairs[0].pairing.matchedCount -eq 0 -and
        $null -eq $noGroupView.Json.result.pairs[0].pairing.pairedMean -and
        $noGroupView.Json.result.pairs[0].pairing.unmatchedACount -eq $noGroupView.Json.result.pairs[0].pairing.fromValidRoundCount -and
        @($noGroupView.Json.objectivePhenomena).Count -eq 0) 'equal round counts without explicit groups never create pairs or phenomena'

    $equalTrendDoc = New-Doc @(
        New-Config A 1 '10' @(Score '100' 'g1')
        New-Config B 2 '15' @(Score '110' 'g1')
        New-Config C 3 '20' @(Score '120' 'g1')
    )
    $equalTrend = Invoke-StructuredView (Write-SummaryInput $equalTrendDoc 'view-equal-trend-input') @('-SummaryOnly','-View','Detail','-Pair','1,2') 'view-phenomenon-equal-values'
    Check ($equalTrend.Json.result.pairs[0].benefitDelta.value -ceq '10' -and $equalTrend.Json.result.pairs[1].benefitDelta.value -ceq '10' -and
        $equalTrend.Json.result.pairs[0].costDelta.value -ceq '5' -and $equalTrend.Json.result.pairs[1].costDelta.value -ceq '5' -and
        @($equalTrend.Json.objectivePhenomena).Count -eq 0) 'equal positive changes never become strict narrowing or expansion'

    $missingTrendDoc = New-Doc @(
        New-Config A 1 '10' @(Score '100' 'g1')
        New-Config B 2 '30' @(Score '200' 'g1')
        New-Config C 3 $null @(Score '280' 'g1')
        New-Config D 4 '40' @(Score '340' 'g1')
    )
    $missingTrend = Invoke-StructuredView (Write-SummaryInput $missingTrendDoc 'view-missing-trend-input') @('-SummaryOnly','-View','Detail','-Pair','1,2,3') 'view-phenomenon-missing-break'
    Check ($missingTrend.Json.result.pairs[0].costDelta.available -eq $true -and $missingTrend.Json.result.pairs[1].costDelta.available -eq $false -and
        $missingTrend.Json.result.pairs[2].costDelta.available -eq $false -and
        (($missingTrend.Json.objectivePhenomena | ForEach-Object code) -join ',') -ceq 'benefit-positive-gain-narrowing' -and $missingTrend.Json.objectivePhenomena[0].evidence.Count -eq 3) 'missing cost breaks cost and joint trends while observed benefit trend uses only available full means'

    $interruptedOverview = Invoke-StructuredView $conditionConflict.Input @('-SummaryOnly','-View','Overview') 'view-phenomenon-incomparable'
    Check ((@($interruptedOverview.Json.objectivePhenomena | ForEach-Object code) -join ',') -ceq 'adjacent-comparison-interruption' -and
        $interruptedOverview.Json.objectivePhenomena[0].evidence[0].effectiveState -ceq 'incompatible' -and
        $interruptedOverview.Json.analysis.pairEffectiveStateCounts.incompatible -eq 1 -and
        $interruptedOverview.Json.result -eq $null) 'incomparable adjacent pair is reported as an interruption, never as a trend or difference'

    Write-Host 'PASS adjacent benefit'
}
finally {
    Remove-Item -LiteralPath $dir -Recurse -Force
}
