#Requires -Version 5.1
[CmdletBinding()]
param([string]$RendererPath = '')
$ErrorActionPreference = 'Stop'
$engine = (Get-Process -Id $PID).Path
if ([string]::IsNullOrWhiteSpace($RendererPath)) {
    $RendererPath = Join-Path $PSScriptRoot '../scripts/render-run-comparison.ps1'
}
$renderer = (Resolve-Path -LiteralPath $RendererPath).Path
$dir = Join-Path ([IO.Path]::GetTempPath()) ("private sentinel " + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $dir
$inv = [Globalization.CultureInfo]::InvariantCulture
$src = Join-Path $dir 'hidden input.csv'
$dest = Join-Path $dir 'hidden output.svg'
$err = Join-Path $dir 'stderr.txt'
$header = 'group,label,upscaling,comparison,run,帧率[FPS],偏差[W],空值[V]'
$fixture = @(
    $header
    'B,降压,quality,matched,1,100,-4,'
    'C,超频,balanced,different,1,200,3,'
    'A,默认,quality,base,1,80,0,'
    'B,降压,quality,matched,2,120,2,'
    'A,默认,quality,base,2,80,,'
    'B,降压,quality,matched,3,,2,'
    'D,未知,unknown,unknown,1,60,-2,'
    'E,其他,native,incompatible,1,80,0,'
    'F,更长的配置名称用于验证移动端布局和循环配色,quality,matched,1,80,0,'
) -join [Environment]::NewLine
function Check([bool]$Ok,[string]$Case) { if (!$Ok) { throw "FAIL $Case" } }
function Run-Case([string]$Text,[string]$Layout,[int]$Code) {
    [IO.File]::WriteAllText($src,$Text,[Text.UTF8Encoding]::new($false))
    $old = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $out = @(& $engine -NoProfile -NonInteractive -File $renderer -Path $src -OutputPath $dest -Layout $Layout 2> $err)
        $rc = $LASTEXITCODE
    } finally { $ErrorActionPreference = $old }
    Check ($rc -eq $Code -and !$out.Count) 'exit/stdout'
    $message = [IO.File]::ReadAllText($err)
    if ($Code) {
        Check ($message -match 'Comparison rejected' -and $message -notmatch 'private sentinel|hidden input|hidden output|secret123') 'private refusal'
        return
    }
    Check (!$message.Trim()) 'unexpected diagnostics'
    $body = [IO.File]::ReadAllText($dest)
    Check ($body -notmatch 'private sentinel|hidden input|hidden output|[A-Za-z]:\\') 'private SVG'
    Check ($body.Contains((Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash.ToLowerInvariant())) 'source hash'
    return [xml]$body
}
function Get-TempTreeSnapshot {
    return @(Get-ChildItem -LiteralPath $dir -Force -Recurse |
        Sort-Object FullName | ForEach-Object {
            $relative = $_.FullName.Substring($dir.Length + 1).Replace('\', '/')
            if ($_.PSIsContainer) { "D|$relative" }
            else { "F|$relative|$($_.Length)|$((Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash.ToLowerInvariant())" }
        })
}
function ConvertTo-NativeArgument([string]$Value) {
    if ($Value.Length -eq 0) { return '""' }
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
    $rawStdout = $process.StandardOutput.ReadToEnd()
    $stderrText = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    $code = $process.ExitCode
    $process.Dispose()
    $endsWithNewline = $rawStdout.EndsWith([string][char]13 + [string][char]10) -or
        $rawStdout.EndsWith([string][char]10) -or $rawStdout.EndsWith([string][char]13)
    $stdoutText = $rawStdout.TrimEnd([char[]]@(13, 10))
    $stdout = if ($stdoutText.Length) { @([regex]::Split($stdoutText, '\r?\n')) } else { @() }
    $afterTree = Get-TempTreeSnapshot
    return [pscustomobject]@{
        Code = $code
        Stdout = @($stdout)
        Stderr = $stderrText
        StdoutEndsWithNewline = $endsWithNewline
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
    $rawStdout = $process.StandardOutput.ReadToEnd()
    $stderrText = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    $code = $process.ExitCode
    $process.Dispose()
    $endsWithNewline = $rawStdout.EndsWith([string][char]13 + [string][char]10) -or
        $rawStdout.EndsWith([string][char]10) -or $rawStdout.EndsWith([string][char]13)
    $stdoutText = $rawStdout.TrimEnd([char[]]@(13, 10))
    $stdout = if ($stdoutText.Length) { @([regex]::Split($stdoutText, '\r?\n')) } else { @() }
    $afterTree = Get-TempTreeSnapshot
    return [pscustomobject]@{
        Code = $code
        Stdout = @($stdout)
        Stderr = $stderrText
        StdoutEndsWithNewline = $endsWithNewline
        TreeEqual = (($beforeTree -join ([string][char]10)) -ceq ($afterTree -join ([string][char]10)))
    }
}
function Write-SummaryFixture([string]$Name, [string]$Text) {
    $inputPath = Join-Path $dir ("$Name.csv")
    [IO.File]::WriteAllText($inputPath, $Text, [Text.UTF8Encoding]::new($false))
    return $inputPath
}
function Get-SummaryConfig($Summary, [string]$Id) {
    $matches = @($Summary.configurations | Where-Object { $_.id -ceq $Id })
    Check ($matches.Count -eq 1) "summary configuration $Id"
    return $matches[0]
}
function Get-SummaryStat($Summary, [string]$Id, [int]$MetricIndex) {
    $configuration = Get-SummaryConfig $Summary $Id
    $matches = @($configuration.metrics | Where-Object { $_.metricIndex -eq $MetricIndex })
    Check ($matches.Count -eq 1) "summary statistic $Id/$MetricIndex"
    return $matches[0]
}
function Assert-DecimalString($Value, [string]$Case) {
    Check ($Value -is [string] -and $Value -cne '-0' -and
        $Value -cmatch '\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?\z') "$Case decimal string '$Value'"
    $parsed = [decimal]0
    Check ([decimal]::TryParse($Value,[Globalization.NumberStyles]::Number,$inv,[ref]$parsed)) "$Case decimal parse '$Value'"
}
function Assert-SummaryShape($Summary, [string]$Name, [string]$Raw) {
    Check ($Summary.summaryVersion -ceq '1.0' -and $Summary.kind -ceq 'run-comparison-summary' -and
        $Summary.inputSchemaVersion -ceq 'comparison-v1') "$Name identity"
    Check (($Summary.PSObject.Properties.Name -join ',') -ceq
        'summaryVersion,kind,inputSchemaVersion,deltaConvention,metrics,analysis,configurations,limitations') "$Name top fields"
    Check (($Summary.deltaConvention.PSObject.Properties.Name -join ',') -ceq
        'referenceSide,absoluteDelta,relativeChangePercent,relativeChangeUnit,percentMetricAbsoluteDeltaUnit' -and
        $Summary.deltaConvention.referenceSide -ceq 'base' -and
        $Summary.deltaConvention.absoluteDelta -ceq 'candidateMean - baseMean' -and
        $Summary.deltaConvention.relativeChangePercent -ceq '(candidateMean / baseMean - 1) * 100' -and
        $Summary.deltaConvention.relativeChangeUnit -ceq '%' -and
        $Summary.deltaConvention.percentMetricAbsoluteDeltaUnit -ceq 'percentage-points') "$Name delta convention"
    $expectedLimitations = @(
        'results-rely-on-input-declarations-and-observations'
        'script-cannot-independently-verify-all-test-conditions'
        'valid-run-counts-may-differ-by-metric'
        'unbalanced-missingness-may-cause-selection-bias'
        'observed-differences-do-not-exclude-measurement-error-or-normal-variation'
        'min-max-describe-existing-records-only'
        'mean-difference-is-not-paired-run-difference'
        'arithmetic-percent-change-does-not-automatically-mean-improvement'
        'metric-direction-not-inferred'
        'no-statistical-significance-certification'
        'does-not-prove-long-term-stability-or-recommend-adoption'
        'decimal-results-are-limited-by-existing-decimal-precision'
    )
    Check ((@($Summary.limitations) -join ',') -ceq ($expectedLimitations -join ',')) "$Name limitations"
    $metricItems = @($Summary.metrics)
    $analysis = $Summary.analysis
    Check (($analysis.PSObject.Properties.Name -join ',') -ceq
        'configurationCount,metricCount,runRecordCount,baseGroupId,declaredStateCounts,comparisonCellUnit,configurationMetricCellCount,nonBaseComparisonCellCount,absoluteChangeAvailableCellCount,absoluteChangeUnavailableCellCount,relativeChangeAvailableCellCount,relativeChangeUnavailableCellCount,unavailableMetricCellCount,missingObservationCellCount,absoluteUnavailableReasonCounts,relativeUnavailableReasonCounts,metricDefinitionLimit,configurationMetricCellLimit') "$Name analysis fields"
    Check ($analysis.metricDefinitionLimit -eq 4096 -and $analysis.configurationMetricCellLimit -eq 16384 -and
        $analysis.comparisonCellUnit -ceq 'configuration-x-metric') "$Name resource limits"
    $configs = @($Summary.configurations)
    Check ($configs.Count -eq $analysis.configurationCount -and $metricItems.Count -eq $analysis.metricCount -and
        $configs.Count -ge 2 -and $metricItems.Count -ge 1 -and
        $analysis.configurationMetricCellCount -eq ($configs.Count * $metricItems.Count) -and
        $analysis.nonBaseComparisonCellCount -eq (($configs.Count - 1) * $metricItems.Count)) "$Name topology counts"
    $metricLabels = @{}
    for ($j = 0; $j -lt $metricItems.Count; $j++) {
        $metric = $metricItems[$j]
        Check (($metric.PSObject.Properties.Name -join ',') -ceq
            'index,label,unit,absoluteDeltaUnit,absoluteDifferenceSemantics') "$Name metric fields"
        Check ($metric.index -eq ($j + 1) -and !$metricLabels.ContainsKey($metric.label)) "$Name metric order"
        $metricLabels[$metric.label] = $true
        $expectedAbsoluteUnit = if ($metric.unit -ceq '%') { 'percentage-points' } else { $metric.unit }
        $expectedSemantics = if ($metric.unit -ceq '%') { 'percentage-points' } else { 'same-unit-difference' }
        Check ($metric.absoluteDeltaUnit -ceq $expectedAbsoluteUnit -and
            $metric.absoluteDifferenceSemantics -ceq $expectedSemantics) "$Name metric unit semantics"
    }
    $stateKeys = @('base','matched','different','unknown','incompatible')
    Check (($analysis.declaredStateCounts.PSObject.Properties.Name -join ',') -ceq ($stateKeys -join ',')) "$Name state count fields"
    $absoluteReasonKeys = @('candidate-unavailable','declared-different','declared-unknown','declared-incompatible','base-unavailable')
    $relativeReasonKeys = @('candidate-unavailable','declared-different','declared-unknown','declared-incompatible','base-unavailable','base-mean-nonpositive','negative-observation')
    Check (($analysis.absoluteUnavailableReasonCounts.PSObject.Properties.Name -join ',') -ceq ($absoluteReasonKeys -join ',') -and
        ($analysis.relativeUnavailableReasonCounts.PSObject.Properties.Name -join ',') -ceq ($relativeReasonKeys -join ',')) "$Name reason count fields"
    $stateCounts = @{base=0;matched=0;different=0;unknown=0;incompatible=0}
    $ids = @{}
    $baseConfigs = @($configs | Where-Object { $_.isBase })
    Check ($baseConfigs.Count -eq 1 -and $analysis.baseGroupId -ceq $baseConfigs[0].id) "$Name unique base"
    $computedRunCount = 0
    $unavailableMetricCount = 0
    $missingObservationCount = 0
    $absoluteAvailable = 0
    $absoluteUnavailable = 0
    $relativeAvailable = 0
    $relativeUnavailable = 0
    for ($i = 0; $i -lt $configs.Count; $i++) {
        $configuration = $configs[$i]
        Check (($configuration.PSObject.Properties.Name -join ',') -ceq
            'id,label,order,upscaling,comparison,isBase,upscalingModeConsistencyStatus,runCount,metrics') "$Name configuration fields"
        Check ($configuration.order -eq ($i + 1) -and !$ids.ContainsKey($configuration.id)) "$Name configuration order/id"
        $ids[$configuration.id] = $true
        Check ($configuration.comparison -in $stateKeys -and $configuration.upscaling -in @('quality','balanced','performance','native','other','unknown')) "$Name normalized metadata"
        $stateCounts[$configuration.comparison]++
        $computedRunCount += [int]$configuration.runCount
        $expectedModeStatus = if ($configuration.isBase) { 'reference' } elseif ($configuration.comparison -ceq 'matched') { 'matches-base-upscaling-mode' } else { 'not-evaluated' }
        Check ($configuration.upscalingModeConsistencyStatus -ceq $expectedModeStatus) "$Name mode consistency status"
        $stats = @($configuration.metrics)
        Check ($stats.Count -eq $metricItems.Count) "$Name metric statistic count"
        for ($j = 0; $j -lt $stats.Count; $j++) {
            $stat = $stats[$j]
            Check (($stat.PSObject.Properties.Name -join ',') -ceq
                'metricIndex,validCount,totalCount,missingCount,min,mean,max,availability,unavailableReason,change') "$Name statistic fields"
            Check ($stat.metricIndex -eq ($j + 1) -and $stat.totalCount -eq $configuration.runCount -and
                $stat.validCount -ge 0 -and $stat.missingCount -ge 0 -and
                ($stat.validCount + $stat.missingCount) -eq $stat.totalCount) "$Name statistic counts"
            $missingObservationCount += [int]$stat.missingCount
            if ($stat.availability -ceq 'available') {
                Check ($stat.validCount -gt 0 -and $null -eq $stat.unavailableReason) "$Name available statistic state"
                Assert-DecimalString $stat.min "$Name min"
                Assert-DecimalString $stat.mean "$Name mean"
                Assert-DecimalString $stat.max "$Name max"
                Check ([decimal]::Parse($stat.min,$inv) -le [decimal]::Parse($stat.mean,$inv) -and
                    [decimal]::Parse($stat.mean,$inv) -le [decimal]::Parse($stat.max,$inv)) "$Name ordered statistic"
            }
            elseif ($stat.availability -ceq 'unavailable') {
                Check ($stat.validCount -eq 0 -and $stat.unavailableReason -ceq 'no-valid-observations' -and
                    $null -eq $stat.min -and $null -eq $stat.mean -and $null -eq $stat.max) "$Name unavailable statistic"
                $unavailableMetricCount++
            }
            else { Check $false "$Name statistic availability" }
            if ($configuration.isBase) {
                Check ($null -eq $stat.change) "$Name base has no change object"
                continue
            }
            $change = $stat.change
            Check (($change.PSObject.Properties.Name -join ',') -ceq
                'referenceGroupId,absoluteAvailable,absoluteDelta,absoluteUnavailableReasonCode,relativeAvailable,relativeChangePercent,relativeUnavailableReasonCode' -and
                $change.referenceGroupId -ceq $analysis.baseGroupId) "$Name change fields"
            if ($change.absoluteAvailable) {
                Assert-DecimalString $change.absoluteDelta "$Name absolute delta"
                Check ($null -eq $change.absoluteUnavailableReasonCode) "$Name available absolute reason"
                $absoluteAvailable++
            }
            else {
                Check ($null -eq $change.absoluteDelta -and
                    $change.absoluteUnavailableReasonCode -in $absoluteReasonKeys) "$Name unavailable absolute"
                $absoluteUnavailable++
            }
            if ($change.relativeAvailable) {
                Assert-DecimalString $change.relativeChangePercent "$Name relative change"
                Check ($change.absoluteAvailable -and $null -eq $change.relativeUnavailableReasonCode) "$Name available relative reason"
                $relativeAvailable++
            }
            else {
                Check ($null -eq $change.relativeChangePercent -and
                    $change.relativeUnavailableReasonCode -in $relativeReasonKeys) "$Name unavailable relative"
                $relativeUnavailable++
            }
        }
    }
    Check ($computedRunCount -eq $analysis.runRecordCount -and
        $unavailableMetricCount -eq $analysis.unavailableMetricCellCount -and
        $missingObservationCount -eq $analysis.missingObservationCellCount) "$Name aggregate identities"
    Check ($absoluteAvailable -eq $analysis.absoluteChangeAvailableCellCount -and
        $absoluteUnavailable -eq $analysis.absoluteChangeUnavailableCellCount -and
        $relativeAvailable -eq $analysis.relativeChangeAvailableCellCount -and
        $relativeUnavailable -eq $analysis.relativeChangeUnavailableCellCount -and
        ($absoluteAvailable + $absoluteUnavailable) -eq $analysis.nonBaseComparisonCellCount -and
        ($relativeAvailable + $relativeUnavailable) -eq $analysis.nonBaseComparisonCellCount) "$Name change counts"
    foreach ($key in $stateKeys) { Check ($stateCounts[$key] -eq $analysis.declaredStateCounts.$key) "$Name state count $key" }
    $absoluteReasonSum = 0
    foreach ($property in $analysis.absoluteUnavailableReasonCounts.PSObject.Properties) { $absoluteReasonSum += [int]$property.Value }
    $relativeReasonSum = 0
    foreach ($property in $analysis.relativeUnavailableReasonCounts.PSObject.Properties) { $relativeReasonSum += [int]$property.Value }
    Check ($absoluteReasonSum -eq $absoluteUnavailable -and $relativeReasonSum -eq $relativeUnavailable) "$Name reason count sums"
    Check ($Raw.StartsWith('{') -and $Raw.EndsWith('}') -and $Raw -notmatch '[\r\n]') "$Name compact JSON"
    Check ($Raw -notmatch [regex]::Escape($dir) -and $Raw -notmatch 'private sentinel|secret123|NaN|Infinity' -and
        $Raw -notmatch '"(?:svg|layout|coordinates?|colors?|fonts?|source|reason|definition|path)"\s*:') "$Name privacy whitelist"
}
function Invoke-Summary([string]$Text, [string]$Name, [switch]$ExplicitTrue) {
    $inputPath = Write-SummaryFixture $Name $Text
    if ($ExplicitTrue) {
        $safeRenderer = $renderer.Replace("'", "''")
        $safeInput = $inputPath.Replace("'", "''")
        $explicit = [string][char]58 + [string][char]36 + 'true'
        $run = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeInput' -SummaryOnly$explicit"
    }
    else { $run = Invoke-RendererArguments @('-Path', $inputPath, '-SummaryOnly') }
    Check ($run.Code -eq 0 -and $run.Stdout.Count -eq 1 -and !$run.Stderr.Trim() -and
        $run.TreeEqual -and $run.StdoutEndsWithNewline) "$Name summary run code=$($run.Code) stdout=$($run.Stdout.Count) stderr=$($run.Stderr.Trim()) tree=$($run.TreeEqual) newline=$($run.StdoutEndsWithNewline)"
    $raw = [string]$run.Stdout[0]
    $parsed = $raw | ConvertFrom-Json
    Assert-SummaryShape $parsed $Name $raw
    return [pscustomobject]@{
        Input = $inputPath
        Raw = $raw
        Json = $parsed
        Bytes = [Text.Encoding]::UTF8.GetByteCount($raw) + [Environment]::NewLine.Length
    }
}
function Assert-SummaryRejected([string]$InputPath, [string[]]$Arguments, [string]$Name,
    [string]$SecretPattern = 'private sentinel|secret123') {
    $run = Invoke-RendererArguments $Arguments
    Check ($run.Code -eq 2 -and $run.Stdout.Count -eq 0 -and $run.TreeEqual) "$Name summary rejection code=$($run.Code) stdout=$($run.Stdout.Count) tree=$($run.TreeEqual)"
    Check ($run.Stderr.Trim() -ceq 'Run comparison summary rejected. Check local path and prepared table.' -and
        $run.Stderr -notmatch $SecretPattern) "$Name fixed private rejection stderr='$($run.Stderr.Trim())'"
}
function Invoke-ComparisonQuery([string]$InputPath, [string[]]$Arguments, [string]$Name) {
    $run = Invoke-RendererArguments (@('-Path', $InputPath, '-SummaryOnly') + $Arguments)
    Check ($run.Code -eq 0 -and $run.Stdout.Count -eq 1 -and !$run.Stderr.Trim() -and
        $run.TreeEqual -and $run.StdoutEndsWithNewline) "$Name query success code=$($run.Code) stdout=$($run.Stdout.Count) stderr='$($run.Stderr.Trim())' tree=$($run.TreeEqual) newline=$($run.StdoutEndsWithNewline)"
    $raw = [string]$run.Stdout[0]
    Check ($raw.StartsWith('{') -and $raw.EndsWith('}') -and $raw -notmatch '[\r\n]') "$Name compact stdout"
    Check ($raw -notmatch [regex]::Escape($dir) -and $raw -notmatch 'hidden input|secret123|hidden output|[A-Za-z]:\\') "$Name private stdout"
    $parsed = $raw | ConvertFrom-Json
    Check ($parsed.queryVersion -ceq '1.0' -and $parsed.kind -ceq 'run-comparison-query') "$Name query identity"
    Check ($parsed.evidenceVersion.algorithm -ceq 'sha256' -and $parsed.evidenceVersion.canonical -ceq 'raw-input-bytes') "$Name evidence identity"
    $actualHash = (Get-FileHash -LiteralPath $InputPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Check ($parsed.evidenceVersion.value -ceq ('sha256:' + $actualHash) -and
        $parsed.evidenceVersion.inputBytes -eq (Get-Item -LiteralPath $InputPath).Length) "$Name evidence binding"
    $expectedLimitations = @(
        'results-rely-on-input-declarations-and-observations'
        'script-cannot-independently-verify-all-test-conditions'
        'valid-run-counts-may-differ-by-metric'
        'unbalanced-missingness-may-cause-selection-bias'
        'observed-differences-do-not-exclude-measurement-error-or-normal-variation'
        'min-max-describe-existing-records-only'
        'mean-difference-is-not-paired-run-difference'
        'arithmetic-percent-change-does-not-automatically-mean-improvement'
        'metric-direction-not-inferred'
        'no-statistical-significance-certification'
        'does-not-prove-long-term-stability-or-recommend-adoption'
        'decimal-results-are-limited-by-existing-decimal-precision'
    )
    Check ((@($parsed.limitations) -join ',') -ceq ($expectedLimitations -join ',')) "$Name limitations"
    return [pscustomobject]@{ Input = $InputPath; Raw = $raw; Json = $parsed; Run = $run }
}
function Assert-QueryRejected([string]$InputPath, [string[]]$Arguments, [string]$Name, [int]$Code, [string]$Message) {
    $run = Invoke-RendererArguments (@('-Path', $InputPath, '-SummaryOnly') + $Arguments)
    Check ($run.Code -eq $Code -and $run.Stdout.Count -eq 0 -and $run.TreeEqual) "$Name rejection code=$($run.Code) stdout=$($run.Stdout.Count) tree=$($run.TreeEqual)"
    Check ($run.Stderr.Trim() -ceq $Message -and $run.Stderr -notmatch [regex]::Escape($dir) -and
        $run.Stderr -notmatch 'private sentinel|secret123|hidden input|hidden output|[A-Za-z]:\\') "$Name fixed private rejection stderr='$($run.Stderr.Trim())'"
}
function Assert-QueryGlobalEqualsFull($Query, $Full, [string]$Name) {
    $queryDelta = $Query.global.deltaConvention | ConvertTo-Json -Compress -Depth 8
    $fullDelta = $Full.deltaConvention | ConvertTo-Json -Compress -Depth 8
    $queryAnalysis = $Query.global.analysis | ConvertTo-Json -Compress -Depth 8
    $fullAnalysis = $Full.analysis | ConvertTo-Json -Compress -Depth 8
    Check ($queryDelta -ceq $fullDelta -and $queryAnalysis -ceq $fullAnalysis -and
        (@($Query.global.deltaConvention.PSObject.Properties.Name) -join ',') -ceq (@($Full.deltaConvention.PSObject.Properties.Name) -join ',')) "$Name global equals full"
}
function Get-JsonObject([object]$Value) { return (ConvertTo-Json -InputObject $Value -Compress -Depth 16) }
try {
    foreach ($layout in 'Desktop','Mobile') {
        $doc = Run-Case $fixture $layout 0
        $nodes = $doc.SelectNodes("//*[@data-metric]")
        Check ($nodes.Count -eq 3 -and $doc.DocumentElement.GetAttribute('data-base') -eq 'A') 'metrics/base'
        $b = $nodes[0].SelectSingleNode("*[@data-id='B']")
        Check ($b.GetAttribute('data-valid') -eq '2' -and $b.GetAttribute('data-mean') -eq '110' -and
               $b.GetAttribute('data-min') -eq '100' -and $b.GetAttribute('data-max') -eq '120' -and
               $b.InnerText.Contains('+37.5%')) 'range, missing, unrounded denominator'
        $bars = $b.SelectNodes("*[local-name()='rect']")
        $ticks = $b.SelectNodes("*[@data-mean-tick]")
        Check ($bars.Count -eq 2 -and $ticks.Count -eq 2) 'layers'
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $top = [double]::Parse($bars[1].GetAttribute('y'),$inv)
        $bottom = $top + [double]::Parse($bars[1].GetAttribute('height'),$inv)
        $expected = if ($layout -eq 'Desktop') { 176 + 279*0.55 } else { 91 + 164*0.55 }
        foreach ($tick in $ticks) {
            $tx = [double]::Parse($tick.GetAttribute('x1'),$inv)
            Check ([math]::Abs($tx-$expected) -lt 0.001 -and $tick.GetAttribute('x1') -eq $tick.GetAttribute('x2')) 'mean location'
            foreach ($key in 'y1','y2') {
                $ty = [double]::Parse($tick.GetAttribute($key),$inv)
                Check ($ty -lt $top -or $ty -gt $bottom) 'tick covers data'
            }
        }
        Check ($nodes[0].SelectSingleNode("*[@data-id='C']").InnerText.Contains('单列')) 'different'
        Check ($nodes[0].SelectSingleNode("*[@data-id='D']").InnerText.Contains('待确认')) 'unknown'
        Check ($nodes[0].SelectSingleNode("*[@data-id='E']").InnerText.Contains('不可比')) 'incompatible'
        Check (!$nodes[1].InnerText.Contains('%') -and $nodes[1].GetAttribute('data-low') -eq '-4') 'signed and zero'
        Check ($nodes[2].SelectNodes(".//*[@data-mean or @data-mean-tick]").Count -eq 0) 'empty'
        Check ($nodes[0].SelectSingleNode("*[@data-id='A']").InnerText.Contains('相同')) 'constant'
        Check ($nodes[0].SelectSingleNode("*[@data-id='F']").InnerText.Contains('单次')) 'one run'
        $span = [double]::Parse($bars[1].GetAttribute('width'),$inv)
        $expectedSpan = if ($layout -eq 'Desktop') { 27.9 } else { 16.4 }
        Check ([math]::Abs($span-$expectedSpan) -lt 0.001) 'range width'
        $other = $nodes[0].SelectSingleNode("*[@data-id='F']/*[local-name()='rect']")
        Check ($other.GetAttribute('fill') -eq $bars[0].GetAttribute('fill')) 'palette cycle'
        $before = (Get-FileHash $dest).Hash
        Run-Case $fixture $layout 2
        Check ((Get-FileHash $dest).Hash -eq $before) 'overwrite'
        Remove-Item -LiteralPath $dest
    }
    $precision = @(
        'group,label,upscaling,comparison,run,极大[FPS],相邻值[W]'
        'A,默认,native,base,1,999999999.999999997,1.00001'
        'A,默认,native,base,2,999999999.999999999,1.00002'
        'B,Extreme undervolt profile,native,matched,1,999999998.5,0'
        'B,Extreme undervolt profile,native,matched,2,999999999.5,1'
        'C,Long English profile for mobile wrapping ABC,native,matched,1,999999900,1'
    ) -join [Environment]::NewLine
    foreach ($layout in 'Desktop','Mobile') {
        $doc = Run-Case $precision $layout 0
        $p = $doc.SelectSingleNode("//*[@data-metric='极大']")
        foreach ($id in 'A','B') {
            $row = $p.SelectSingleNode("*[@data-id='$id']")
            $numbers = @($row.SelectNodes("*[@data-detail='precision']/*[local-name()='text']") | ForEach-Object { $_.InnerText })
            $expected = if ($id -eq 'A') { '最小  999999999.999999997|均值  999999999.999999998|最大  999999999.999999999' }
                        else { '最小  999999998.5|均值  999999999|最大  999999999.5' }
            Check (($numbers -join '|') -ceq $expected) 'visible endpoints and mean'
            $bar = $row.SelectSingleNode("*[local-name()='rect'][last()]")
            $w = [decimal]::Parse($bar.GetAttribute('width'),$inv)
            $px = if ($layout -eq 'Desktop') { 279 } else { 164 }
            $diff = if ($id -eq 'A') { [decimal]::Parse('0.000000002',$inv) } else { [decimal]1 }
            Check ($w -gt 0 -and $w -eq ($diff*$px/[decimal]::Parse('999999999.999999999',$inv))) 'positive proportional range'
        }
        Check ($null -ne $doc.SelectSingleNode("//*[@data-metric='相邻值']/*[@data-id='A']/*[@data-detail]")) 'nearby values'
        if ($layout -eq 'Mobile') {
            $parts = @($doc.SelectNodes("//*[@data-group='B']/*[local-name()='text']") | ForEach-Object { $_.InnerText })
            Check ($parts -ccontains 'Extreme undervolt profile') 'do not orphan final letter'
            $parts = @($doc.SelectNodes("//*[@data-group='C']/*[local-name()='text']") | ForEach-Object { $_.InnerText })
            Check ($parts.Count -eq 4 -and ($parts[1]+' '+$parts[2]) -ceq 'Long English profile for mobile wrapping ABC') 'word boundary'
        }
        Remove-Item -LiteralPath $dest
    }
    $tiny = "group,label,upscaling,comparison,run,读数[W]" + [Environment]::NewLine +
        "A,原始,native,base,1,0" + [Environment]::NewLine + "B,调整,native,matched,1,10"
    $zero = Run-Case $tiny 'Desktop' 0
    Check ($zero.SelectSingleNode("//*[@data-id='B']").InnerText.Contains('—')) 'zero denominator'
    Remove-Item -LiteralPath $dest
    Run-Case $fixture 'secret123' 2
    Check (!(Test-Path -LiteralPath $dest)) 'invalid layout'
    foreach ($bad in @(
        $fixture.Replace('quality,matched','native,matched')
        $fixture.Replace('quality,base','quality,unknown')
        $fixture.Replace('2,120','1,120')
        $fixture.Replace('100,-4','=secret123,-4')
        $fixture.Replace('100,-4','NaN,-4')
        $fixture.Replace('空值[V]','帧率[W]')
        $fixture.Replace('降压','<secret123>')
    )) {
        Run-Case $bad 'Mobile' 2
        Check (!(Test-Path -LiteralPath $dest)) 'partial output'
    }

    # SummaryOnly uses the existing parsed table, Decimal statistics and change
    # gates. These assertions inspect real stdout JSON, never renderer source.
    $nl = [Environment]::NewLine
    $two = @(
        'group,label,upscaling,comparison,run,得分[pts]'
        'A,基准,quality,base,1,100'
        'B,候选,quality,matched,1,150'
    ) -join $nl
    $twoSummary = Invoke-Summary $two 'summary-two' -ExplicitTrue
    Check ($twoSummary.Json.analysis.configurationCount -eq 2 -and
        $twoSummary.Json.analysis.metricCount -eq 1 -and
        $twoSummary.Json.analysis.runRecordCount -eq 2 -and
        $twoSummary.Json.analysis.baseGroupId -ceq 'A') 'summary two topology'
    $twoBase = Get-SummaryStat $twoSummary.Json 'A' 1
    $twoCandidate = Get-SummaryStat $twoSummary.Json 'B' 1
    Check ($twoBase.min -ceq '100' -and $twoBase.mean -ceq '100' -and $twoBase.max -ceq '100' -and
        $null -eq $twoBase.change -and
        $twoCandidate.change.absoluteAvailable -and $twoCandidate.change.absoluteDelta -ceq '50' -and
        $twoCandidate.change.relativeAvailable -and $twoCandidate.change.relativeChangePercent -ceq '50') 'summary two values'
    $twoImplicit = Invoke-Summary $two 'summary-two-implicit'
    Check ($twoImplicit.Raw -ceq $twoSummary.Raw) 'summary explicit true equals switch'

    $multi = @(
        'group,label,upscaling,comparison,run,帧率[FPS],功耗[W],占比[%],偶发[V]'
        'B,降压,quality,matched,1,220,40,55,1'
        'C,跨条件,balanced,different,1,300,100,60,2'
        'A,默认,quality,base,1,100,50,50,'
        'B,降压,quality,matched,2,240,,55,3'
        'A,默认,quality,base,2,110,60,50,'
        'A,默认,quality,base,3,120,,50,'
    ) -join $nl
    $multiSummary = Invoke-Summary $multi 'summary-multi'
    $multiJson = $multiSummary.Json
    Check ((@($multiJson.configurations | ForEach-Object { $_.id }) -join ',') -ceq 'B,C,A' -and
        $multiJson.analysis.baseGroupId -ceq 'A' -and
        $multiJson.analysis.metricCount -eq 4 -and $multiJson.analysis.runRecordCount -eq 6) 'summary multi order/topology'
    Check ((@($multiJson.configurations | ForEach-Object { $_.runCount }) -join ',') -ceq '2,1,3') 'summary unequal run counts'
    $multiA1 = Get-SummaryStat $multiJson 'A' 1
    $multiA2 = Get-SummaryStat $multiJson 'A' 2
    $multiA4 = Get-SummaryStat $multiJson 'A' 4
    Check ($multiA1.validCount -eq 3 -and $multiA1.min -ceq '100' -and $multiA1.mean -ceq '110' -and $multiA1.max -ceq '120' -and
        $multiA2.validCount -eq 2 -and $multiA2.totalCount -eq 3 -and $multiA2.missingCount -eq 1 -and
        $multiA2.mean -ceq '55' -and
        $multiA4.validCount -eq 0 -and $multiA4.missingCount -eq 3 -and
        $multiA4.availability -ceq 'unavailable' -and $multiA4.unavailableReason -ceq 'no-valid-observations') 'summary per-metric denominators'
    $multiB1 = Get-SummaryStat $multiJson 'B' 1
    $multiB4 = Get-SummaryStat $multiJson 'B' 4
    Check ($multiB1.change.absoluteDelta -ceq '120' -and
        $multiB1.change.relativeUnavailableReasonCode -eq $null -and
        $multiB1.change.relativeChangePercent -ceq '109.09090909090909090909090909' -and
        $multiB4.change.absoluteAvailable -eq $false -and $multiB4.change.relativeAvailable -eq $false -and
        $multiB4.change.absoluteUnavailableReasonCode -ceq 'base-unavailable' -and
        $multiB4.change.relativeUnavailableReasonCode -ceq 'base-unavailable') 'summary matched changes and unavailable base'
    $multiB3 = Get-SummaryStat $multiJson 'B' 3
    Check ($multiB3.change.absoluteDelta -ceq '5' -and $multiB3.change.relativeChangePercent -ceq '10' -and
        $multiJson.metrics[2].absoluteDeltaUnit -ceq 'percentage-points' -and
        $multiJson.metrics[2].absoluteDifferenceSemantics -ceq 'percentage-points') 'summary percentage points'
    $multiC2 = Get-SummaryStat $multiJson 'C' 2
    Check ($multiC2.mean -ceq '100' -and !$multiC2.change.absoluteAvailable -and !$multiC2.change.relativeAvailable -and
        $multiC2.change.absoluteUnavailableReasonCode -ceq 'declared-different' -and
        $multiC2.change.relativeUnavailableReasonCode -ceq 'declared-different') 'summary different keeps own stats'
    Check ($multiJson.analysis.declaredStateCounts.base -eq 1 -and
        $multiJson.analysis.declaredStateCounts.matched -eq 1 -and
        $multiJson.analysis.declaredStateCounts.different -eq 1 -and
        $multiJson.analysis.unavailableMetricCellCount -eq 1 -and
        $multiJson.analysis.missingObservationCellCount -eq 5) 'summary multi aggregate counts'

    $baseA = @(
        'group,label,upscaling,comparison,run,得分[pts]'
        'A,配置A,quality,base,1,100'
        'B,配置B,quality,matched,1,120'
        'C,配置C,quality,matched,1,140'
    ) -join $nl
    $baseB = @(
        'group,label,upscaling,comparison,run,得分[pts]'
        'A,配置A,quality,matched,1,100'
        'B,配置B,quality,base,1,120'
        'C,配置C,quality,matched,1,140'
    ) -join $nl
    $byA = Invoke-Summary $baseA 'summary-base-a'
    $byB = Invoke-Summary $baseB 'summary-base-b'
    Check ($byA.Json.analysis.baseGroupId -ceq 'A' -and $byB.Json.analysis.baseGroupId -ceq 'B') 'summary replaceable base'
    Check ((Get-SummaryStat $byA.Json 'B' 1).change.absoluteDelta -ceq '20' -and
        (Get-SummaryStat $byA.Json 'B' 1).change.relativeChangePercent -ceq '20' -and
        (Get-SummaryStat $byA.Json 'C' 1).change.absoluteDelta -ceq '40' -and
        (Get-SummaryStat $byB.Json 'A' 1).change.absoluteDelta -ceq '-20' -and
        (Get-SummaryStat $byB.Json 'A' 1).change.relativeChangePercent -ceq '-16.66666666666666666666666667' -and
        (Get-SummaryStat $byB.Json 'C' 1).change.absoluteDelta -ceq '20' -and
        (Get-SummaryStat $byB.Json 'C' 1).change.relativeChangePercent -ceq '16.66666666666666666666666667' -and
        $null -eq (Get-SummaryStat $byB.Json 'B' 1).change) 'summary benchmark change direction'

    $shape = @(
        'group,label,upscaling,comparison,run,一号[W],常量[W],整列缺失[V]'
        'A,基准,native,base,1,10,5,50'
        'A,基准,native,base,2,10,5,50'
        'A,基准,native,base,3,10,5,50'
        'B,单轮,native,matched,1,10,7,55'
        'C,常量,native,matched,1,10,5,55'
        'C,常量,native,matched,2,10,5,55'
        'D,候选全缺,native,matched,1,,5,55'
        'D,候选全缺,native,matched,2,,5,55'
    ) -join $nl
    $shapeSummary = Invoke-Summary $shape 'summary-single-constant-missing'
    $shapeA1 = Get-SummaryStat $shapeSummary.Json 'A' 1
    $shapeB2 = Get-SummaryStat $shapeSummary.Json 'B' 2
    $shapeC2 = Get-SummaryStat $shapeSummary.Json 'C' 2
    $shapeD1 = Get-SummaryStat $shapeSummary.Json 'D' 1
    Check ($shapeA1.min -ceq '10' -and $shapeA1.mean -ceq '10' -and $shapeA1.max -ceq '10' -and
        $shapeB2.validCount -eq 1 -and $shapeB2.min -ceq '7' -and $shapeB2.mean -ceq '7' -and $shapeB2.max -ceq '7' -and
        $shapeC2.validCount -eq 2 -and $shapeC2.min -ceq '5' -and $shapeC2.mean -ceq '5' -and $shapeC2.max -ceq '5' -and
        $shapeD1.validCount -eq 0 -and $shapeD1.missingCount -eq 2 -and $shapeD1.mean -eq $null -and
        $shapeD1.change.absoluteUnavailableReasonCode -ceq 'candidate-unavailable') 'summary single constant and all missing'
    $zeroDelta = Get-SummaryStat $shapeSummary.Json 'B' 1
    Check ($zeroDelta.change.absoluteDelta -ceq '0' -and
        $zeroDelta.change.relativeChangePercent -ceq '0') 'summary exact zero strings'

    $baseMissing = @(
        'group,label,upscaling,comparison,run,主指标[W],基准缺失[V]'
        'A,基准,native,base,1,10,'
        'A,基准,native,base,2,20,'
        'B,候选,native,matched,1,15,3'
    ) -join $nl
    $baseMissingSummary = Invoke-Summary $baseMissing 'summary-base-metric-missing'
    $bmA2 = Get-SummaryStat $baseMissingSummary.Json 'A' 2
    $bmB2 = Get-SummaryStat $baseMissingSummary.Json 'B' 2
    Check ($bmA2.availability -ceq 'unavailable' -and $bmA2.validCount -eq 0 -and
        $bmB2.availability -ceq 'available' -and $bmB2.mean -ceq '3' -and
        !$bmB2.change.absoluteAvailable -and $bmB2.change.absoluteDelta -eq $null -and
        !$bmB2.change.relativeAvailable -and $bmB2.change.relativeChangePercent -eq $null -and
        $bmB2.change.absoluteUnavailableReasonCode -ceq 'base-unavailable' -and
        $bmB2.change.relativeUnavailableReasonCode -ceq 'base-unavailable') 'summary missing base value is null not zero'

    $gates = @(
        'group,label,upscaling,comparison,run,零基[W],负基[W],候负[W],跨零[W],均值正内负[W],基内负[W]'
        'A,基准,native,base,1,0,-10,10,-10,10,-5'
        'A,基准,native,base,2,0,-10,10,-10,20,25'
        'B,候选,native,matched,1,10,-5,-5,20,-5,5'
        'B,候选,native,matched,2,10,-5,-5,20,25,15'
    ) -join $nl
    $gateSummary = Invoke-Summary $gates 'summary-change-gates'
    $expectedAbsolute = @('10','5','-15','30','-5','0')
    $expectedReasons = @('base-mean-nonpositive','base-mean-nonpositive','negative-observation','base-mean-nonpositive','negative-observation','negative-observation')
    for ($j = 1; $j -le 6; $j++) {
        $stat = Get-SummaryStat $gateSummary.Json 'B' $j
        Check ($stat.change.absoluteAvailable -and $stat.change.absoluteDelta -ceq $expectedAbsolute[$j-1] -and
            !$stat.change.relativeAvailable -and $stat.change.relativeChangePercent -eq $null -and
            $stat.change.relativeUnavailableReasonCode -ceq $expectedReasons[$j-1]) "summary change gate metric $j"
    }
    Check ($gateSummary.Json.analysis.relativeChangeAvailableCellCount -eq 0 -and
        $gateSummary.Json.analysis.absoluteChangeAvailableCellCount -eq 6 -and
        $gateSummary.Json.analysis.relativeUnavailableReasonCounts.'base-mean-nonpositive' -eq 3 -and
        $gateSummary.Json.analysis.relativeUnavailableReasonCounts.'negative-observation' -eq 3) 'summary gate aggregate counts'

    $fine = @(
        'group,label,upscaling,comparison,run,微增[%],微减[%],巨增[W],占比[%],温度[°C],能效[FPS/W]'
        'A,基准,native,base,1,1,1,0.000000001,50,60,30'
        'B,候选,native,matched,1,1.000000001,0.999999999,0.001,55,64,33'
    ) -join $nl
    $fineSummary = Invoke-Summary $fine 'summary-small-large-units'
    $fineTinyUp = Get-SummaryStat $fineSummary.Json 'B' 1
    $fineTinyDown = Get-SummaryStat $fineSummary.Json 'B' 2
    $fineLarge = Get-SummaryStat $fineSummary.Json 'B' 3
    $finePercent = Get-SummaryStat $fineSummary.Json 'B' 4
    $fineTemperature = Get-SummaryStat $fineSummary.Json 'B' 5
    $fineEfficiency = Get-SummaryStat $fineSummary.Json 'B' 6
    Check ($fineTinyUp.change.absoluteDelta -ceq '0.000000001' -and
        $fineTinyUp.change.relativeChangePercent -ceq '0.0000001' -and
        $fineTinyDown.change.absoluteDelta -ceq '-0.000000001' -and
        $fineTinyDown.change.relativeChangePercent -ceq '-0.0000001' -and
        $fineLarge.change.absoluteDelta -ceq '0.000999999' -and
        $fineLarge.change.relativeChangePercent -ceq '99999900') 'summary keeps tiny direction and exact large change'
    Check ($finePercent.change.absoluteDelta -ceq '5' -and
        $finePercent.change.relativeChangePercent -ceq '10' -and
        $fineSummary.Json.metrics[3].unit -ceq '%' -and
        $fineSummary.Json.metrics[3].absoluteDeltaUnit -ceq 'percentage-points' -and
        $fineTemperature.change.absoluteDelta -ceq '4' -and
        $fineSummary.Json.metrics[4].unit -ceq '°C' -and
        $fineSummary.Json.metrics[4].absoluteDeltaUnit -ceq '°C' -and
        $fineEfficiency.change.absoluteDelta -ceq '3' -and
        $fineSummary.Json.metrics[5].unit -ceq 'FPS/W' -and
        $fineSummary.Json.metrics[5].absoluteDeltaUnit -ceq 'FPS/W') 'summary percent points and dynamic units'
    $fineSvg = Run-Case $fine 'Desktop' 0
    $fineUpNode = $fineSvg.SelectSingleNode("//*[@data-metric='微增']/*[@data-id='B']")
    $fineDownNode = $fineSvg.SelectSingleNode("//*[@data-metric='微减']/*[@data-id='B']")
    $fineLargeNode = $fineSvg.SelectSingleNode("//*[@data-metric='巨增']/*[@data-id='B']")
    Check ($fineUpNode.InnerText.Contains('<0.1%') -and $fineDownNode.InnerText.Contains('<0.1%') -and
        $fineLargeNode.InnerText.Contains('>9999%')) 'summary is not reconstructed from rounded SVG labels'
    Remove-Item -LiteralPath $dest

    $states = @(
        'group,label,upscaling,comparison,run,得分[pts]'
        'A,基准,native,base,1,100'
        'B,同条件,native,matched,1,120'
        'C,条件不同,quality,different,1,130'
        'D,条件未知,quality,unknown,1,140'
        'E,不可比,quality,incompatible,1,150'
        'F,缺失差异,quality,different,1,'
    ) -join $nl
    $stateSummary = Invoke-Summary $states 'summary-declared-states'
    Check ($stateSummary.Json.analysis.declaredStateCounts.base -eq 1 -and
        $stateSummary.Json.analysis.declaredStateCounts.matched -eq 1 -and
        $stateSummary.Json.analysis.declaredStateCounts.different -eq 2 -and
        $stateSummary.Json.analysis.declaredStateCounts.unknown -eq 1 -and
        $stateSummary.Json.analysis.declaredStateCounts.incompatible -eq 1) 'summary declared state counts'
    $expectedDeclared = @{B='declared-different';C='' }
    foreach ($item in @(
        @('B', $null, '120'),
        @('C', 'declared-different', '130'),
        @('D', 'declared-unknown', '140'),
        @('E', 'declared-incompatible', '150')
    )) {
        $stat = Get-SummaryStat $stateSummary.Json $item[0] 1
        if ($item[0] -ceq 'B') {
            Check ($stat.change.absoluteAvailable -and $stat.change.absoluteDelta -ceq '20') 'summary matched state computes'
        }
        else {
            Check (!$stat.change.absoluteAvailable -and !$stat.change.relativeAvailable -and
                $stat.change.absoluteUnavailableReasonCode -ceq $item[1] -and
                $stat.change.relativeUnavailableReasonCode -ceq $item[1] -and
                $stat.mean -ceq $item[2]) "summary declared state $($item[0])"
        }
    }
    $stateMissing = Get-SummaryStat $stateSummary.Json 'F' 1
    Check (!$stateMissing.change.absoluteAvailable -and
        $stateMissing.change.absoluteUnavailableReasonCode -ceq 'candidate-unavailable' -and
        $stateMissing.change.relativeUnavailableReasonCode -ceq 'candidate-unavailable') 'summary missing candidate preserves old reason priority'

    $precisionSummary = Invoke-Summary $precision 'summary-precision'
    $precisionA = Get-SummaryStat $precisionSummary.Json 'A' 1
    $precisionB = Get-SummaryStat $precisionSummary.Json 'B' 1
    Check ($precisionA.min -ceq '999999999.999999997' -and
        $precisionA.mean -ceq '999999999.999999998' -and
        $precisionA.max -ceq '999999999.999999999' -and
        $precisionB.min -ceq '999999998.5' -and
        $precisionB.mean -ceq '999999999' -and
        $precisionB.max -ceq '999999999.5' -and
        $precisionB.change.absoluteDelta -ceq '-0.999999998') 'summary keeps stored decimal extremes'
    Assert-DecimalString $precisionB.change.relativeChangePercent 'summary precision relative'
    Check ([decimal]::Parse($precisionB.change.relativeChangePercent,$inv) -lt 0) 'summary precision retains sign'

    $longLabel = '中文配置名称包含括号加号下划线与连字符ABC_+()-测试'
    $longMetric = '中文性能与能效综合指标名称测试值'
    Check ($longLabel.Length -le 48 -and $longMetric.Length -le 32) 'long fixture limits'
    $special = @(
        "group,label,upscaling,comparison,run,$longMetric[FPS/W],延迟[µs],温度[°C]"
        "A,$longLabel,native,base,1,30,250,65"
        'B,普通配置,native,matched,1,33,240,64'
    ) -join $nl
    $specialSummary = Invoke-Summary $special 'summary-chinese-special-units'
    Check ($specialSummary.Json.metrics[0].label -ceq $longMetric -and
        $specialSummary.Json.metrics[0].unit -ceq 'FPS/W' -and
        $specialSummary.Json.metrics[1].unit -ceq 'µs' -and
        $specialSummary.Json.metrics[2].unit -ceq '°C' -and
        $specialSummary.Json.configurations[0].label -ceq $longLabel) 'summary preserves Chinese labels and special units'

    $caseZero = @(
        'group,label,upscaling,comparison,run,零值[W]'
        'A,基准,quality,base,1,-0'
        'B,候选,quality,matched,1,0.000'
    ) -join $nl
    $caseZeroSummary = Invoke-Summary $caseZero 'summary-canonical-zero'
    $caseZeroB = Get-SummaryStat $caseZeroSummary.Json 'B' 1
    Check ($caseZeroSummary.Json.configurations[0].upscaling -ceq 'quality' -and
        $caseZeroSummary.Json.configurations[0].comparison -ceq 'base' -and
        $caseZeroB.min -ceq '0' -and $caseZeroB.mean -ceq '0' -and $caseZeroB.max -ceq '0' -and
        $caseZeroB.change.absoluteAvailable -and $caseZeroB.change.absoluteDelta -ceq '0' -and
        !$caseZeroB.change.relativeAvailable -and $caseZeroB.change.relativeChangePercent -eq $null -and
        $caseZeroB.change.relativeUnavailableReasonCode -ceq 'base-mean-nonpositive') 'summary canonicalizes negative zero and rejects zero denominator'

    $wideHeader = @('group,label,upscaling,comparison,run') +
        @(1..163 | ForEach-Object { "指标$($_)[W]" })
    $wideBaseValues = @(1..163 | ForEach-Object { '1' })
    $wideCandidateValues = @(1..163 | ForEach-Object { '2' })
    $wide = @(
        ($wideHeader -join ',')
        ((@('A','基准','native','base','1') + $wideBaseValues) -join ',')
        ((@('B','候选','native','matched','1') + $wideCandidateValues) -join ',')
    ) -join $nl
    $wideSummary = Invoke-Summary $wide 'summary-wide-skips-mobile-geometry'
    Check ($wideSummary.Json.analysis.metricCount -eq 163 -and
        $wideSummary.Json.analysis.configurationMetricCellCount -eq 326) 'summary bypasses mobile panel geometry'
    $wideSvg = Invoke-RendererArguments @(
        '-Path', $wideSummary.Input,
        '-OutputPath', (Join-Path $dir 'wide-mobile.svg'),
        '-Layout', 'Mobile'
    )
    Check ($wideSvg.Code -eq 2 -and $wideSvg.Stdout.Count -eq 0 -and $wideSvg.TreeEqual -and
        $wideSvg.Stderr.Trim() -ceq 'Comparison rejected. Check local paths, table and layout.') 'default SVG keeps mobile geometry rejection'

    $manyRows = @('group,label,upscaling,comparison,run,读数[W]')
    for ($g = 1; $g -le 605; $g++) {
        $id = 'G' + $g.ToString('00000')
        $label = '配置-' + $g.ToString('000')
        $state = if ($g -eq 1) { 'base' } else { 'matched' }
        $value = if ($g -eq 1) { '1' } else { '2' }
        $manyRows += "$id,$label,native,$state,1,$value"
    }
    $manySummary = Invoke-Summary ($manyRows -join $nl) 'summary-many-groups-skips-desktop-geometry'
    Check ($manySummary.Json.analysis.configurationCount -eq 605 -and
        $manySummary.Json.configurations[604].id -ceq 'G00605' -and
        $manySummary.Json.analysis.configurationMetricCellCount -eq 605) 'summary bypasses desktop group-height geometry'
    $manySvg = Invoke-RendererArguments @(
        '-Path', $manySummary.Input,
        '-OutputPath', (Join-Path $dir 'many-desktop.svg'),
        '-Layout', 'Desktop'
    )
    Check ($manySvg.Code -eq 2 -and $manySvg.Stdout.Count -eq 0 -and $manySvg.TreeEqual -and
        $manySvg.Stderr.Trim() -ceq 'Comparison rejected. Check local paths, table and layout.') 'default SVG keeps desktop group-height rejection'

    $overMetricHeader = @('group,label,upscaling,comparison,run') +
        @(1..4097 | ForEach-Object { "M$($_)[W]" })
    $overMetricBase = @('A','基准','native','base','1') + @(1..4097 | ForEach-Object { '1' })
    $overMetricCandidate = @('B','候选','native','matched','1') + @(1..4097 | ForEach-Object { '2' })
    $overMetricText = @(
        ($overMetricHeader -join ',')
        ($overMetricBase -join ',')
        ($overMetricCandidate -join ',')
    ) -join $nl
    $overMetricInput = Write-SummaryFixture 'summary-over-metric-limit' $overMetricText
    Assert-SummaryRejected $overMetricInput @('-Path', $overMetricInput, '-SummaryOnly') 'summary-over-metric-limit'

    $cellHeader = @('group,label,upscaling,comparison,run') +
        @(1..4096 | ForEach-Object { "C$($_)[W]" })
    $cellTextRows = @($cellHeader -join ',')
    foreach ($id in 'A','B','C','D','E') {
        $meta = if ($id -ceq 'A') { @($id,'基准','native','base','1') }
            else { @($id,"配置$id",'native','matched','1') }
        $cellTextRows += ((@($meta) + @(1..4096 | ForEach-Object { '' })) -join ',')
    }
    $cellInput = Write-SummaryFixture 'summary-over-cell-limit' ($cellTextRows -join $nl)
    Assert-SummaryRejected $cellInput @('-Path', $cellInput, '-SummaryOnly') 'summary-over-cell-limit'

    $oversizePath = Write-SummaryFixture 'summary-oversize' (
        "group,label,upscaling,comparison,run,读数[W]$nl" +
        'A,基准,native,base,1,1' + $nl + ('x' * 1048577)
    )
    Assert-SummaryRejected $oversizePath @('-Path', $oversizePath, '-SummaryOnly') 'summary-oversize-input'

    $safeRenderer = $renderer.Replace("'", "''")
    $safeInput = $twoSummary.Input.Replace("'", "''")
    $cultureRun = Invoke-RendererCommand "& { [Globalization.CultureInfo]::CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('de-DE'); & '$safeRenderer' -Path '$safeInput' -SummaryOnly }"
    Check ($cultureRun.Code -eq 0 -and $cultureRun.Stdout.Count -eq 1 -and !$cultureRun.Stderr.Trim() -and
        $cultureRun.TreeEqual -and $cultureRun.StdoutEndsWithNewline -and
        ([string]$cultureRun.Stdout[0]) -ceq $twoSummary.Raw) 'summary decimal output is culture invariant'

    $falseToken = [string][char]58 + [string][char]36 + 'false'
    $falseOutput = Join-Path $dir 'summary-false.svg'
    $safeFalseOutput = $falseOutput.Replace("'", "''")
    $falseRun = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeInput' -OutputPath '$safeFalseOutput' -Layout Mobile -SummaryOnly$falseToken"
    Check ($falseRun.Code -eq 0 -and $falseRun.Stdout.Count -eq 0 -and !$falseRun.Stderr.Trim() -and
        (Test-Path -LiteralPath $falseOutput -PathType Leaf)) 'summary explicit false preserves SVG mode'
    $regularSvg = Run-Case $two 'Mobile' 0
    $regularHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $dest).Hash
    Check ((Get-FileHash -Algorithm SHA256 -LiteralPath $falseOutput).Hash -ceq $regularHash) 'summary false output matches default SVG renderer'
    Remove-Item -LiteralPath $dest
    $falseMissing = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeInput' -SummaryOnly$falseToken"
    Check ($falseMissing.Code -ne 0 -and $falseMissing.Stdout.Count -eq 0 -and $falseMissing.TreeEqual -and
        $falseMissing.Stderr.Trim() -ceq 'Comparison rejected. Check local paths, table and layout.') 'summary false preserves default rejection protocol'

    Assert-SummaryRejected $twoSummary.Input @('-Path', $twoSummary.Input, '-OutputPath', (Join-Path $dir 'conflict.svg'), '-SummaryOnly') 'summary-output-conflict'
    Assert-SummaryRejected $twoSummary.Input @('-Path', $twoSummary.Input, '-Layout', 'Desktop', '-SummaryOnly') 'summary-default-layout-conflict'
    Assert-SummaryRejected $twoSummary.Input @('-Path', $twoSummary.Input, '-Layout', 'Mobile', '-SummaryOnly') 'summary-mobile-layout-conflict'
    Assert-SummaryRejected '' @('-SummaryOnly') 'summary-missing-path'
    $wrongExtension = Join-Path $dir 'summary.txt'
    [IO.File]::WriteAllText($wrongExtension, '{}', [Text.UTF8Encoding]::new($false))
    Assert-SummaryRejected $wrongExtension @('-Path', $wrongExtension, '-SummaryOnly') 'summary-wrong-extension'
    $newDirectoryOutput = Join-Path $dir 'new-output-directory\conflict.svg'
    Assert-SummaryRejected $twoSummary.Input @('-Path', $twoSummary.Input, '-OutputPath', $newDirectoryOutput, '-SummaryOnly') 'summary-no-output-directory'

    $matchedConflict = Write-SummaryFixture 'summary-matched-conflict' $two.Replace('quality,matched','native,matched')
    Assert-SummaryRejected $matchedConflict @('-Path', $matchedConflict, '-SummaryOnly') 'summary-matched-mode-conflict'
    $missingBase = Write-SummaryFixture 'summary-missing-base' $two.Replace('quality,base','quality,unknown')
    Assert-SummaryRejected $missingBase @('-Path', $missingBase, '-SummaryOnly') 'summary-missing-base'
    $multipleBase = @(
        'group,label,upscaling,comparison,run,得分[pts]'
        'A,基准一,quality,base,1,100'
        'B,基准二,quality,base,1,120'
    ) -join $nl
    $multipleBaseInput = Write-SummaryFixture 'summary-multiple-base' $multipleBase
    Assert-SummaryRejected $multipleBaseInput @('-Path', $multipleBaseInput, '-SummaryOnly') 'summary-multiple-base'
    $duplicateRun = @(
        'group,label,upscaling,comparison,run,得分[pts]'
        'A,基准,native,base,1,100'
        'A,基准,native,base,1,101'
        'B,候选,native,matched,1,120'
    ) -join $nl
    $duplicateRunInput = Write-SummaryFixture 'summary-duplicate-run' $duplicateRun
    Assert-SummaryRejected $duplicateRunInput @('-Path', $duplicateRunInput, '-SummaryOnly') 'summary-duplicate-run'
    $duplicateGroup = @(
        'group,label,upscaling,comparison,run,得分[pts]'
        'A,基准,native,base,1,100'
        'A,基准改名,native,base,2,101'
        'B,候选,native,matched,1,120'
    ) -join $nl
    $duplicateGroupInput = Write-SummaryFixture 'summary-duplicate-group-metadata' $duplicateGroup
    Assert-SummaryRejected $duplicateGroupInput @('-Path', $duplicateGroupInput, '-SummaryOnly') 'summary-duplicate-group-metadata'
    $duplicateMetric = @(
        'group,label,upscaling,comparison,run,得分[pts],得分[W]'
        'A,基准,quality,base,1,100,101'
        'B,候选,quality,matched,1,150,151'
    ) -join $nl
    $invalidSummaryInputs = @(
        $duplicateMetric,
        ($two + $nl + 'B,候选,quality,matched,2'),
        $two.Replace('150','NaN'),
        $two.Replace('150','1e2'),
        $two.Replace('150','0150'),
        $two.Replace('得分[pts]','得分[pts],读数[V]'),
        $two.Replace('候选','<secret123>'),
        $two.Replace('候选','C:\private sentinel')
    )
    $invalidIndex = 0
    foreach ($invalid in $invalidSummaryInputs) {
        $invalidIndex++
        $invalidInput = Write-SummaryFixture "summary-invalid-$invalidIndex" $invalid
        Assert-SummaryRejected $invalidInput @('-Path', $invalidInput, '-SummaryOnly') "summary-invalid-$invalidIndex"
    }
    $invalidUtf8 = Join-Path $dir 'summary-invalid-utf8.csv'
    [IO.File]::WriteAllBytes($invalidUtf8, [byte[]](0x67,0x72,0x6f,0x75,0x70,0x0a,0xff,0xfe))
    Assert-SummaryRejected $invalidUtf8 @('-Path', $invalidUtf8, '-SummaryOnly') 'summary-invalid-utf8' 'private sentinel|secret123|\uFFFD'
    Check (!(Test-Path -LiteralPath $newDirectoryOutput) -and !(Test-Path -LiteralPath (Split-Path -Parent $newDirectoryOutput))) 'summary rejection creates no directory'

    # Phase 4-C1d-1: native Overview, catalog and combined Detail projections.
    $queryRejected = 'Run comparison query rejected. Check view and selectors.'
    $versionRejected = 'Run comparison query rejected. Evidence version does not match the current input.'
    $overview = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Overview') 'view-overview'
    Assert-QueryGlobalEqualsFull $overview.Json $multiSummary.Json 'view-overview'
    Check ((@($overview.Json.PSObject.Properties.Name) -join ',') -ceq
        'queryVersion,kind,view,evidenceVersion,global,coverage,limitations') 'view-overview top fields'
    Check (!$overview.Json.PSObject.Properties['result'] -and $overview.Json.coverage.status -ceq 'overview-complete' -and
        $overview.Json.coverage.returned.globalAnalysis -eq $true -and
        $overview.Json.coverage.returned.configurations -eq 0 -and
        $overview.Json.coverage.returned.metricDefinitions -eq 0 -and
        $overview.Json.coverage.returned.statistics -eq 0) 'view-overview return scope'
    Check ((@($overview.Json.coverage.notReturned | ForEach-Object { "$($_.kind):$($_.count):$($_.status)" }) -join '|') -ceq
        'configuration-statistics:3:available-not-returned|metric-definitions:4:available-not-returned|configuration-metric-statistics:12:available-not-returned') 'view-overview omissions'
    Check ($overview.Json.coverage.furtherQueries.configurationCatalog.catalog -ceq 'Configuration' -and
        $overview.Json.coverage.furtherQueries.metricCatalog.catalog -ceq 'Metric' -and
        (@($overview.Json.coverage.furtherQueries.statistics.configurationIndexRange) -join ',') -ceq '1,3' -and
        (@($overview.Json.coverage.furtherQueries.statistics.metricIndexRange) -join ',') -ceq '1,4') 'view-overview query hints'
    Check ($overview.Raw -notmatch '"label"\s*:' -and $overview.Raw -notmatch '"availability"\s*:' -and
        $overview.Raw -notmatch '"mean"\s*:') 'view-overview omits statistics DTOs'

    $explicitFullRun = Invoke-RendererArguments @('-Path', $multiSummary.Input, '-SummaryOnly', '-View', 'Full')
    Check ($explicitFullRun.Code -eq 0 -and $explicitFullRun.Stdout.Count -eq 1 -and !$explicitFullRun.Stderr.Trim() -and
        $explicitFullRun.TreeEqual -and $explicitFullRun.StdoutEndsWithNewline -and
        ([string]$explicitFullRun.Stdout[0]) -ceq $multiSummary.Raw) 'view explicit Full equals legacy SummaryOnly bytes'

    $detailB = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Configuration', 'B') 'view-detail-config-B'
    Assert-QueryGlobalEqualsFull $detailB.Json $multiSummary.Json 'view-detail-config-B'
    $detailBConfigs = @($detailB.Json.result.configurations)
    Check ($detailBConfigs.Count -eq 1 -and @($detailB.Json.result.metrics).Count -eq 4 -and
        (Get-JsonObject $detailBConfigs[0]) -ceq (Get-JsonObject (Get-SummaryConfig $multiSummary.Json 'B')) -and
        $detailB.Json.selection.configurations.mode -ceq 'explicit' -and
        $detailB.Json.selection.metrics.mode -ceq 'implicit-all' -and
        (@($detailB.Json.selection.configurations.resolvedIndexes) -join ',') -ceq '1' -and
        (@($detailB.Json.selection.metrics.resolvedIndexes) -join ',') -ceq '1,2,3,4' -and
        $detailB.Json.coverage.wholeInputMatrixSelected -eq $false -and
        $detailB.Json.coverage.returned.configurations -eq 1 -and
        $detailB.Json.coverage.returned.statistics -eq 4) 'view detail one configuration'
    Check ((@($detailB.Json.coverage.notReturned | ForEach-Object { "$($_.kind):$($_.count):$($_.status)" }) -join '|') -ceq
        'configuration-statistics:2:available-not-returned|metric-definitions:0:none|configuration-metric-statistics:8:available-not-returned') 'view detail one omissions'
    Check ($detailB.Raw -notmatch '"id":"C"' -and $detailB.Raw -notmatch '"id":"A"') 'view detail omits unselected configurations'

    $detailIndex = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Configuration', '3') 'view-detail-index-three'
    Check ((@($detailIndex.Json.result.configurations)[0].id) -ceq 'A' -and
        (Get-JsonObject (@($detailIndex.Json.result.configurations)[0])) -ceq (Get-JsonObject (Get-SummaryConfig $multiSummary.Json 'A'))) 'view detail configuration index'

    $detailTwo = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Configuration', 'C,B') 'view-detail-two-configs'
    $detailTwoConfigs = @($detailTwo.Json.result.configurations)
    Check (((($detailTwoConfigs | ForEach-Object { $_.id }) -join ',') -ceq 'B,C') -and
        (@($detailTwo.Json.selection.configurations.requested) -join ',') -ceq 'C,B' -and
        (@($detailTwo.Json.selection.configurations.resolvedIndexes) -join ',') -ceq '1,2' -and
        (Get-JsonObject $detailTwoConfigs[0]) -ceq (Get-JsonObject (Get-SummaryConfig $multiSummary.Json 'B')) -and
        (Get-JsonObject $detailTwoConfigs[1]) -ceq (Get-JsonObject (Get-SummaryConfig $multiSummary.Json 'C')) -and
        @($detailTwo.json.result.metrics).Count -eq 4) 'view detail multiple configurations retain input order'

    $detailMetric = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Metric', '2') 'view-detail-metric-two'
    $detailMetricConfigs = @($detailMetric.Json.result.configurations)
    Check ($detailMetric.Json.selection.configurations.mode -ceq 'implicit-all' -and
        $detailMetric.Json.selection.metrics.mode -ceq 'explicit' -and
        $detailMetricConfigs.Count -eq 3 -and @($detailMetric.Json.result.metrics).Count -eq 1 -and
        $detailMetric.Json.result.metrics[0].index -eq 2 -and $detailMetric.Json.result.metrics[0].unit -ceq 'W' -and
        (Get-JsonObject $detailMetric.Json.result.metrics[0]) -ceq (Get-JsonObject $multiSummary.Json.metrics[1])) 'view detail one metric definition'
    foreach ($configuration in $detailMetricConfigs) {
        $stats = @($configuration.metrics)
        Check ($stats.Count -eq 1 -and $stats[0].metricIndex -eq 2 -and
            (Get-JsonObject $stats[0]) -ceq (Get-JsonObject (Get-SummaryStat $multiSummary.Json $configuration.id 2))) "view detail one metric $($configuration.id)"
    }
    Check ($detailMetric.Raw -notmatch '"label":"帧率"' -and $detailMetric.Raw -notmatch '"label":"占比"') 'view detail omits unselected metric definitions'

    $detailMetrics = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Metric', '3,1') 'view-detail-metrics-three-one'
    Check ((@($detailMetrics.Json.result.metrics | ForEach-Object { $_.index }) -join ',') -ceq '1,3' -and
        (@($detailMetrics.Json.selection.metrics.requested) -join ',') -ceq '3,1') 'view detail multiple metrics retain input order'
    foreach ($configuration in @($detailMetrics.Json.result.configurations)) {
        Check ((@($configuration.metrics | ForEach-Object { $_.metricIndex }) -join ',') -ceq '1,3') "view detail multiple metrics $($configuration.id)"
    }

    $detailCombined = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Configuration', 'C,A', '-Metric', '4,2') 'view-detail-combined'
    $combinedConfigs = @($detailCombined.Json.result.configurations)
    Check (($combinedConfigs | ForEach-Object { $_.id }) -join ',' -ceq 'C,A' -and
        (@($detailCombined.Json.result.metrics | ForEach-Object { $_.index }) -join ',') -ceq '2,4' -and
        $detailCombined.Json.coverage.returned.configurations -eq 2 -and
        $detailCombined.Json.coverage.returned.metricDefinitions -eq 2 -and
        $detailCombined.Json.coverage.returned.statistics -eq 4 -and
        $detailCombined.Json.coverage.wholeInputMatrixSelected -eq $false) 'view detail combined selection counts'
    foreach ($configuration in $combinedConfigs) {
        Check ((@($configuration.metrics | ForEach-Object { $_.metricIndex }) -join ',') -ceq '2,4') "view detail combined metrics $($configuration.id)"
        foreach ($stat in @($configuration.metrics)) {
            Check ((Get-JsonObject $stat) -ceq (Get-JsonObject (Get-SummaryStat $multiSummary.Json $configuration.id $stat.metricIndex))) "view detail combined cell $($configuration.id)/$($stat.metricIndex)"
        }
    }
    Check ($detailCombined.Raw -notmatch '"id":"B"' -and $detailCombined.Raw -notmatch '"label":"帧率"') 'view detail combined omits unselected objects'

    $detailAll = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-AllConfigurations', '-AllMetrics') 'view-detail-all'
    Check ($detailAll.Json.selection.configurations.mode -ceq 'all' -and $detailAll.Json.selection.metrics.mode -ceq 'all' -and
        $detailAll.Json.coverage.wholeInputMatrixSelected -eq $true -and
        (Get-JsonObject @($detailAll.Json.result.metrics)) -ceq (Get-JsonObject @($multiSummary.Json.metrics)) -and
        (Get-JsonObject @($detailAll.Json.result.configurations)) -ceq (Get-JsonObject @($multiSummary.Json.configurations)) -and
        (@($detailAll.Json.coverage.notReturned | ForEach-Object { $_.status }) -join ',') -ceq 'none,none,none') 'view detail explicit all equals full objects'

    $detailMixed = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Configuration', 'B,3') 'view-detail-mixed-id-index'
    Check ((@($detailMixed.Json.result.configurations | ForEach-Object { $_.id }) -join ',') -ceq 'B,A' -and
        (@($detailMixed.Json.selection.configurations.resolvedIndexes) -join ',') -ceq '1,3') 'view detail mixed stable id and index'

    $detailBaseOmitted = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Configuration', 'C', '-Metric', '1') 'view-detail-base-omitted'
    $baseOmittedStat = @($detailBaseOmitted.Json.result.configurations)[0].metrics[0]
    Check ($detailBaseOmitted.Json.global.analysis.baseGroupId -ceq 'A' -and
        @($detailBaseOmitted.Json.result.configurations | Where-Object { $_.id -ceq 'A' }).Count -eq 0 -and
        $baseOmittedStat.change.referenceGroupId -ceq 'A' -and
        $baseOmittedStat.change.absoluteUnavailableReasonCode -ceq 'declared-different' -and
        $baseOmittedStat.change.relativeUnavailableReasonCode -ceq 'declared-different' -and
        $detailBaseOmitted.Raw -notmatch '"id":"A"') 'view detail does not redefine or leak omitted base'

    $missingDetail = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Configuration', 'A', '-Metric', '4') 'view-detail-unavailable-stat'
    $missingStat = @($missingDetail.Json.result.configurations)[0].metrics[0]
    Check ($missingStat.availability -ceq 'unavailable' -and $missingStat.unavailableReason -ceq 'no-valid-observations' -and
        $missingStat.validCount -eq 0 -and $missingStat.missingCount -eq 3 -and $null -eq $missingStat.mean -and
        $null -eq $missingStat.change -and
        $missingDetail.Json.global.analysis.unavailableMetricCellCount -eq $multiSummary.Json.analysis.unavailableMetricCellCount) 'view detail preserves unavailable data and global fact'

    $edge = @(
        'group,label,upscaling,comparison,run,差值[W],负基[W],百分比[%],极差[W],缺项[V]'
        'A,基准,quality,base,1,0,-5,50,0.000000001,'
        'A,基准,quality,base,2,0,-5,50,0.000000001,'
        'B,候选,quality,matched,1,0,0,50,0.000000003,'
        'B,候选,quality,matched,2,0,0,55,0.000000004,'
        'C,负值,quality,matched,1,-1,0,45,-0.000000001,'
    ) -join $nl
    $edgeFull = Invoke-Summary $edge 'view-edge-full'
    $edgeDetail = Invoke-ComparisonQuery $edgeFull.Input @('-View', 'Detail', '-AllConfigurations', '-AllMetrics') 'view-edge-detail'
    Check ((Get-JsonObject $edgeDetail.Json.result) -ceq (Get-JsonObject ([pscustomobject][ordered]@{ metrics = @($edgeFull.Json.metrics); configurations = @($edgeFull.Json.configurations) }))) 'view edge detail equals full objects'
    $edgeB = Get-SummaryConfig $edgeDetail.Json.result 'B'
    $edgeC = Get-SummaryConfig $edgeDetail.Json.result 'C'
    $edgeBMetric1 = @($edgeB.metrics | Where-Object { $_.metricIndex -eq 1 })[0]
    $edgeBMetric2 = @($edgeB.metrics | Where-Object { $_.metricIndex -eq 2 })[0]
    $edgeBMetric3 = @($edgeB.metrics | Where-Object { $_.metricIndex -eq 3 })[0]
    $edgeBMetric4 = @($edgeB.metrics | Where-Object { $_.metricIndex -eq 4 })[0]
    $edgeBMetric5 = @($edgeB.metrics | Where-Object { $_.metricIndex -eq 5 })[0]
    $edgeCMetric4 = @($edgeC.metrics | Where-Object { $_.metricIndex -eq 4 })[0]
    Check ($edgeBMetric1.min -ceq '0' -and $edgeBMetric1.mean -ceq '0' -and $edgeBMetric1.max -ceq '0' -and
        $edgeBMetric1.change.absoluteAvailable -eq $true -and $edgeBMetric1.change.absoluteDelta -ceq '0' -and
        $edgeBMetric1.change.relativeAvailable -eq $false -and $edgeBMetric1.change.relativeUnavailableReasonCode -ceq 'base-mean-nonpositive') 'view edge keeps real zero distinct'
    Check ($edgeBMetric2.change.absoluteAvailable -eq $true -and $edgeBMetric2.change.absoluteDelta -ceq '5' -and
        $edgeBMetric2.change.relativeAvailable -eq $false -and $edgeBMetric2.change.relativeUnavailableReasonCode -ceq 'base-mean-nonpositive') 'view edge blocks relative change on negative base'
    Check ($edgeDetail.Json.result.metrics[2].absoluteDeltaUnit -ceq 'percentage-points' -and
        $edgeBMetric3.change.absoluteDelta -ceq '2.5' -and $edgeBMetric3.change.relativeChangePercent -ceq '5') 'view edge preserves percentage points'
    Assert-DecimalString $edgeBMetric4.change.absoluteDelta 'view edge tiny difference'
    Check ($edgeBMetric4.change.absoluteDelta -ceq '0.0000000025' -and $edgeBMetric4.change.relativeChangePercent -ceq '250') 'view edge keeps tiny difference precision'
    Check ($edgeCMetric4.change.relativeAvailable -eq $false -and $edgeCMetric4.change.relativeUnavailableReasonCode -ceq 'negative-observation') 'view edge preserves negative observation gate'
    Check ($edgeBMetric5.availability -ceq 'unavailable' -and $null -eq $edgeBMetric5.min -and $null -eq $edgeBMetric5.mean -and
        $edgeBMetric5.missingCount -eq 2 -and $edgeBMetric5.change.absoluteAvailable -eq $false -and
        $edgeBMetric5.change.absoluteUnavailableReasonCode -ceq 'candidate-unavailable' -and $edgeBMetric5.change.absoluteDelta -eq $null) 'view edge never changes missing to zero'

    $catalogText = @(
        'group,label,upscaling,comparison,run,收益[FPS],温度[°C]'
        'Z,同名,quality,base,1,10,60'
        'Y,同名,quality,matched,1,12,61'
        'X,其他,native,different,1,8,65'
        'W,空值,quality,matched,1,,'
    ) -join $nl
    $catalogFull = Invoke-Summary $catalogText 'view-catalog-full'
    $catalogPage1 = Invoke-ComparisonQuery $catalogFull.Input @('-View', 'Detail', '-Catalog', 'Configuration', '-CatalogStart', '1', '-CatalogCount', '2') 'view-catalog-config-page1'
    $page1Entries = @($catalogPage1.Json.result.entries)
    Check ($page1Entries.Count -eq 2 -and ($page1Entries | ForEach-Object { $_.id }) -join ',' -ceq 'Z,Y' -and
        ($page1Entries | ForEach-Object { $_.label }) -join ',' -ceq '同名,同名' -and
        $page1Entries[0].label -ceq $page1Entries[1].label -and $page1Entries[0].id -cne $page1Entries[1].id) 'view catalog distinguishes same display labels by stable id'
    Check ($catalogPage1.Json.coverage.status -ceq 'complete-for-range' -and $catalogPage1.Json.coverage.totalCount -eq 4 -and
        $catalogPage1.Json.coverage.returnedStart -eq 1 -and $catalogPage1.Json.coverage.returnedEnd -eq 2 -and
        $catalogPage1.Json.coverage.returnedCount -eq 2 -and $catalogPage1.Json.coverage.hasMore -eq $true -and
        $catalogPage1.Json.coverage.nextStart -eq 3 -and
        $catalogPage1.Json.coverage.furtherQueries.nextRange.catalogStart -eq 3 -and
        $catalogPage1.Json.coverage.furtherQueries.nextRange.catalogCount -eq 2 -and
        !$catalogPage1.Json.PSObject.Properties['global'] -and $catalogPage1.Raw -notmatch '"statistics"\s*:\s*\[') 'view catalog range and continuation metadata'
    $catalogPage2 = Invoke-ComparisonQuery $catalogFull.Input @('-View', 'Detail', '-Catalog', 'Configuration', '-CatalogStart', '3', '-CatalogCount', '2') 'view-catalog-config-page2'
    $page2Entries = @($catalogPage2.Json.result.entries)
    Check ($page2Entries.Count -eq 2 -and ($page2Entries | ForEach-Object { $_.id }) -join ',' -ceq 'X,W' -and
        (($page1Entries + $page2Entries | ForEach-Object { $_.id }) -join ',') -ceq 'Z,Y,X,W' -and
        $catalogPage2.Json.coverage.hasMore -eq $false -and $null -eq $catalogPage2.Json.coverage.nextStart) 'view catalog pages cover every object exactly once'
    for ($ci = 0; $ci -lt 4; $ci++) {
        $sourceConfig = @($catalogFull.Json.configurations)[$ci]
        $catalogEntry = @($page1Entries + $page2Entries)[$ci]
        Check ($catalogEntry.index -eq ($ci + 1) -and $catalogEntry.id -ceq $sourceConfig.id -and $catalogEntry.label -ceq $sourceConfig.label -and
            $catalogEntry.upscaling -ceq $sourceConfig.upscaling -and $catalogEntry.comparison -ceq $sourceConfig.comparison -and
            $catalogEntry.isBase -eq $sourceConfig.isBase -and $catalogEntry.runCount -eq $sourceConfig.runCount) "view catalog config $ci matches parsed object"
    }
    $metricCatalog = Invoke-ComparisonQuery $catalogFull.Input @('-View', 'Detail', '-Catalog', 'Metric', '-CatalogStart', '2', '-CatalogCount', '1') 'view-catalog-metric-range'
    Check (@($metricCatalog.Json.result.entries).Count -eq 1 -and $metricCatalog.Json.result.entries[0].index -eq 2 -and
        $metricCatalog.Json.result.entries[0].label -ceq $catalogFull.Json.metrics[1].label -and
        $metricCatalog.Json.result.entries[0].unit -ceq $catalogFull.Json.metrics[1].unit -and
        $metricCatalog.Json.coverage.totalCount -eq 2 -and $metricCatalog.Json.coverage.hasMore -eq $false) 'view catalog metric matches parsed definitions'
    $catalogPastEnd = Invoke-ComparisonQuery $catalogFull.Input @('-View', 'Detail', '-Catalog', 'Configuration', '-CatalogStart', '99', '-CatalogCount', '1') 'view-catalog-past-end'
    Check ($catalogPastEnd.Json.coverage.status -ceq 'not-found' -and $catalogPastEnd.Json.coverage.returnedCount -eq 0 -and
        @($catalogPastEnd.Json.result.entries).Count -eq 0 -and $catalogPastEnd.Json.coverage.totalCount -eq 4 -and
        $catalogPastEnd.Json.coverage.hasMore -eq $false -and $null -eq $catalogPastEnd.Json.coverage.nextStart -and
        $catalogPastEnd.Json.coverage.notReturned[0].status -ceq 'available-not-returned') 'view catalog past end is a legal empty range'

    $unknownId = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Configuration', 'Q') 'view-not-found-id'
    Check ($null -eq $unknownId.Json.result -and $unknownId.Json.coverage.status -ceq 'not-found' -and
        $unknownId.Json.coverage.unresolvedSelectors.Count -eq 1 -and
        $unknownId.Json.coverage.unresolvedSelectors[0].kind -ceq 'configuration-id' -and
        $unknownId.Json.coverage.unresolvedSelectors[0].value -ceq 'Q' -and
        $unknownId.Json.coverage.returned.statistics -eq 0) 'view unknown id is structured not-found'
    Assert-QueryGlobalEqualsFull $unknownId.Json $multiSummary.Json 'view-not-found-id'
    Check ($unknownId.Raw -notmatch '"label"\s*:' -and $unknownId.Raw -notmatch '"availability"\s*:') 'view not-found leaks no detail object'
    $unknownIndex = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Configuration', '999') 'view-not-found-index'
    Check ($unknownIndex.Json.coverage.status -ceq 'not-found' -and $unknownIndex.Json.coverage.unresolvedSelectors[0].kind -ceq 'configuration-index' -and
        $unknownIndex.Json.coverage.unresolvedSelectors[0].value -ceq '999') 'view out-of-range index is structured not-found'
    $unknownMetric = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Metric', '999') 'view-not-found-metric'
    Check ($unknownMetric.Json.coverage.status -ceq 'not-found' -and $unknownMetric.Json.coverage.unresolvedSelectors[0].kind -ceq 'metric-index' -and
        $null -eq $unknownMetric.Json.result) 'view out-of-range metric is structured not-found'
    $mixedMissing = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Detail', '-Configuration', 'B,Q') 'view-not-found-mixed'
    Check ($mixedMissing.Json.coverage.status -ceq 'not-found' -and $null -eq $mixedMissing.Json.result -and
        (@($mixedMissing.Json.selection.configurations.resolvedIndexes) -join ',') -ceq '1' -and
        $mixedMissing.Raw -notmatch '"label"\s*:') 'view mixed known and unknown returns no partial detail'

    $invalidQueries = @(
        @('-View', 'Auto'),
        @('-View', 'overview'),
        @('-View', 'Detail'),
        @('-View', 'Detail', '-Configuration', ''),
        @('-View', 'Detail', '-Configuration', '0'),
        @('-View', 'Detail', '-Configuration', '01'),
        @('-View', 'Detail', '-Configuration', 'b'),
        @('-View', 'Detail', '-Configuration', '同名'),
        @('-View', 'Detail', '-Configuration', 'B,B'),
        @('-View', 'Detail', '-Configuration', 'A,3'),
        @('-View', 'Detail', '-Configuration', 'B', '-AllConfigurations'),
        @('-View', 'Detail', '-Metric', ''),
        @('-View', 'Detail', '-Metric', '0'),
        @('-View', 'Detail', '-Metric', 'A'),
        @('-View', 'Detail', '-Metric', '1,1'),
        @('-View', 'Detail', '-Metric', '1', '-AllMetrics'),
        @('-View', 'Detail', '-Catalog', 'configuration', '-CatalogCount', '1'),
        @('-View', 'Detail', '-Catalog', 'Configuration'),
        @('-View', 'Detail', '-Catalog', 'Configuration', '-CatalogCount', '0'),
        @('-View', 'Detail', '-Catalog', 'Configuration', '-CatalogStart', '0', '-CatalogCount', '1'),
        @('-View', 'Detail', '-Catalog', 'Configuration', '-CatalogCount', '1', '-Configuration', 'B'),
        @('-View', 'Detail', '-CatalogStart', '1', '-AllConfigurations'),
        @('-View', 'Detail', '-CatalogCount', '1', '-AllMetrics'),
        @('-View', 'Overview', '-Configuration', 'B'),
        @('-View', 'Overview', '-Catalog', 'Metric', '-CatalogCount', '1'),
        @('-View', 'Full', '-Configuration', 'B'),
        @('-View', 'Overview', '-ExpectedEvidenceVersion', 'sha256:ABC')
    )
    $invalidQueryIndex = 0
    foreach ($invalidQuery in $invalidQueries) {
        $invalidQueryIndex++
        Assert-QueryRejected $multiSummary.Input ([string[]]$invalidQuery) "view-invalid-query-$invalidQueryIndex" 3 $queryRejected
    }
    $noSummaryQuery = Invoke-RendererArguments @('-Path', $multiSummary.Input, '-View', 'Overview')
    Check ($noSummaryQuery.Code -eq 3 -and $noSummaryQuery.Stdout.Count -eq 0 -and $noSummaryQuery.TreeEqual -and
        $noSummaryQuery.Stderr.Trim() -ceq $queryRejected) 'view new mode requires SummaryOnly'
    Assert-SummaryRejected $matchedConflict @('-Path', $matchedConflict, '-SummaryOnly', '-View', 'Overview') 'view-invalid-data-remains-summary-rejection'

    $versionInput = Write-SummaryFixture 'view-version-input' $two
    $versionOverview1 = Invoke-ComparisonQuery $versionInput @('-View', 'Overview') 'view-version-first'
    $version1 = [string]$versionOverview1.Json.evidenceVersion.value
    $versionMatched = Invoke-ComparisonQuery $versionInput @('-View', 'Detail', '-Configuration', 'B', '-ExpectedEvidenceVersion', $version1) 'view-version-expected-match'
    Check ($versionMatched.Json.evidenceVersion.value -ceq $version1 -and
        @($versionMatched.Json.result.configurations)[0].id -ceq 'B') 'view expected version permits matching follow-up'
    $versionCatalog = Invoke-ComparisonQuery $versionInput @('-View', 'Detail', '-Catalog', 'Metric', '-CatalogCount', '1', '-ExpectedEvidenceVersion', $version1) 'view-version-catalog-match'
    Check ($versionCatalog.Json.evidenceVersion.value -ceq $version1) 'view catalog carries matching evidence version'
    $versionText2 = $two.Replace('150', '151')
    Check ($versionText2.Length -eq $two.Length) 'view version fixture same length change'
    [IO.File]::WriteAllText($versionInput, $versionText2, [Text.UTF8Encoding]::new($false))
    Assert-QueryRejected $versionInput @('-View', 'Detail', '-Configuration', 'B', '-ExpectedEvidenceVersion', $version1) 'view-version-stale' 4 $versionRejected
    $versionOverview2 = Invoke-ComparisonQuery $versionInput @('-View', 'Overview') 'view-version-second'
    Check ($versionOverview2.Json.evidenceVersion.value -cne $version1 -and
        $versionOverview2.Json.evidenceVersion.value -cmatch '\Asha256:[0-9a-f]{64}\z') 'view version changes with same-length raw input change'

    $privacyOverview = Invoke-ComparisonQuery $multiSummary.Input @('-View', 'Overview') 'view-privacy-overview'
    Check ($privacyOverview.Raw -notmatch 'hidden input|hidden output|private sentinel|secret123|[A-Za-z]:\\|\\\\') 'view privacy whitelist raw'

    Write-Host 'PASS run comparison'
} finally { Remove-Item -LiteralPath $dir -Recurse -Force }
