#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory = $true)][string]$RendererPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$renderer = (Resolve-Path -LiteralPath $RendererPath).Path
$engine = (Get-Process -Id $PID).Path
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) "pchw-performance-cost-$PID"
if (Test-Path -LiteralPath $tempRoot) { throw 'Test temporary directory already exists.' }
New-Item -ItemType Directory -Path $tempRoot | Out-Null
$script:sequence = 0
$inv = [Globalization.CultureInfo]::InvariantCulture

function Check([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw "performance-cost test failed: $Message" }
}
function Quote-Argument([string]$Value) {
    return '"' + $Value.Replace('"', '\"') + '"'
}
function Invoke-Renderer([string]$InputPath, [string]$OutputPath,
    [string]$Layout = 'Desktop', [bool]$Simulated = $true) {
    . (Join-Path $PSScriptRoot '..\scripts\pcwb-process-lifecycle.ps1')
    $arguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$renderer,'-Path',$InputPath,'-OutputPath',$OutputPath,'-Layout',$Layout)
    if ($Simulated) { $arguments += '-Simulated' }
    $managed = Invoke-PcwbManagedProcess -FilePath $engine -Arguments $arguments -TimeoutMilliseconds 30000 -CleanupTimeoutMilliseconds 8000
    if ($managed.CleanupStatus -eq 'failed') { throw "Performance-cost cleanup failed: $($managed.CleanupError)" }
    if ($managed.TimedOut) { throw 'Performance-cost render timed out.' }
    return [pscustomobject]@{ Code = $managed.ExitCode; Stdout = $managed.Stdout; Stderr = $managed.Stderr }
}
function Next-Path([string]$Extension) {
    $script:sequence++
    return (Join-Path $tempRoot ("case-{0:D3}.{1}" -f $script:sequence, $Extension))
}
function Write-Document($Document, [string]$Path) {
    $json = $Document | ConvertTo-Json -Depth 20
    [IO.File]::WriteAllText($Path, $json, [Text.UTF8Encoding]::new($false))
}
function Valid([string]$Value) {
    return [ordered]@{ status = 'valid'; value = $Value }
}
function Missing([string]$Reason = '未提供') {
    return [ordered]@{ status = 'missing'; reason = $Reason }
}
function Invalid([string]$Reason = '值无效') {
    return [ordered]@{ status = 'invalid'; reason = $Reason }
}
function Conditions([string]$Quality = '高', [string]$Workload = '固定负载') {
    return [ordered]@{
        device = '同一设备'
        workload = $Workload
        window = '同一统计窗口'
        resolution = '2560x1440'
        quality = $Quality
        upscaling = '关闭'
        frameGeneration = '关闭'
        metricDefinition = '同口径平均主指标'
        powerDefinition = '同窗口平均功耗'
    }
}
function Configuration([string]$Id, [string]$Label = $Id,
    [string]$TemperatureDefinition = '同口径核心温度',
    [string]$Quality = '高', [string]$Workload = '固定负载') {
    return [ordered]@{
        id = $Id
        label = $Label
        conditions = (Conditions $Quality $Workload)
        temperatureDefinition = $TemperatureDefinition
    }
}
function Record([string]$Id, [string]$Configuration, [string]$Kind,
    [string]$State, $Metric, $Power, $Temperature,
    [string]$Source = '', [string]$Window = '', [string]$Reason = '') {
    return [ordered]@{
        id = $Id
        configuration = $Configuration
        kind = $Kind
        state = $State
        source = $Source
        window = $Window
        reason = $Reason
        metric = $Metric
        power = $Power
        temperature = $Temperature
    }
}
function Summary([string]$Id, [string]$Configuration, $Metric, $Power, $Temperature,
    [string]$Source = '汇总A', [string]$Window = '同一窗口') {
    return (Record $Id $Configuration 'summary' 'completed' $Metric $Power $Temperature $Source $Window '')
}
function Round([string]$Id, [string]$Configuration, $Metric, $Power, $Temperature,
    [string]$Source = '', [string]$Window = '') {
    return (Record $Id $Configuration 'round' 'completed' $Metric $Power $Temperature $Source $Window '')
}
function Document($Configurations, $Records, [string]$Reference = 'highest',
    $Focus = @(), $Order = $null, [string]$MetricLabel = '测试得分',
    [string]$MetricUnit = '分', [bool]$Ratio = $true, [string]$Source = '测试来源') {
    return [ordered]@{
        schemaVersion = 'performance-cost-v1'
        source = $Source
        simulated = $true
        metric = [ordered]@{ label = $MetricLabel; unit = $MetricUnit; ratio = $Ratio }
        power = [ordered]@{ label = '平均功耗'; unit = 'W' }
        temperature = [ordered]@{ label = '温度'; unit = '°C' }
        configurations = @($Configurations)
        records = @($Records)
        reference = $Reference
        focus = @($Focus)
        order = $Order
    }
}
function Render($Document, [string]$Layout = 'Desktop') {
    $inputPath = Next-Path 'json'
    $outputPath = Next-Path 'svg'
    Write-Document $Document $inputPath
    $result = Invoke-Renderer $inputPath $outputPath $Layout $true
    Check ($result.Code -eq 0) "renderer exit $($result.Code) for $inputPath -> $outputPath ($Layout): $($result.Stderr)"
    Check ([string]::IsNullOrEmpty($result.Stderr)) 'success wrote stderr'
    Check (Test-Path -LiteralPath $outputPath -PathType Leaf) 'success wrote no SVG'
    return [pscustomobject]@{ Input = $inputPath; Output = $outputPath; Result = $result }
}
function Get-Svg([string]$Path) {
    return [xml]([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8))
}
function Get-Production($Svg) {
    $node = $Svg.DocumentElement.SelectSingleNode("./*[local-name()='metadata' and @id='pchw-performance-cost-normalization']")
    Check ($null -ne $node -and $node.InnerText.Length -gt 0) 'normalization metadata missing'
    return ($node.InnerText | ConvertFrom-Json)
}
function Get-EvidenceMetadata($Svg) {
    $node = $Svg.DocumentElement.SelectSingleNode("./*[local-name()='metadata' and @id='pchw-performance-cost-evidence']")
    Check ($null -ne $node -and $node.InnerText.Length -gt 0) 'evidence metadata missing'
    return ($node.InnerText | ConvertFrom-Json)
}
function Property($Object, [string]$Name) {
    Check ($null -ne $Object.PSObject.Properties[$Name]) "missing property $Name"
    return $Object.$Name
}
function Assert-Static([xml]$Svg, [int]$ExpectedWidth) {
    $root = $Svg.DocumentElement
    Check ($root.GetAttribute('data-schema') -ceq 'performance-cost-v1') 'schema binding'
    Check ([int]$root.GetAttribute('width') -eq $ExpectedWidth) 'layout width'
    Check ([int]$root.GetAttribute('height') -gt 0) 'height'
    $raw = $Svg.OuterXml
    Check ($raw -notmatch '<script|<foreignObject|<image|(?:href|src)=') 'active or external SVG content'
    Check ($root.GetAttribute('data-source-sha256') -cmatch '\A[0-9a-f]{64}\z') 'source digest'
}
function Plain-Number([string]$Value, [decimal]$Expected, [decimal]$Tolerance = 0) {
    $actual = [decimal]::Parse($Value, [Globalization.CultureInfo]::InvariantCulture)
    Check ([math]::Abs($actual - $Expected) -le $Tolerance) "$Value was not $Expected"
}
function Get-VisibleTexts([xml]$Svg) {
    return @($Svg.SelectNodes("//*[local-name()='text']") | ForEach-Object InnerText)
}
function Get-MobileTableRow([xml]$Svg, [string]$Id) {
    $texts = @(Get-VisibleTexts $Svg)
    $heading = [array]::IndexOf($texts, '各配置记录')
    if ($heading -lt 0) { throw "records heading missing" }
    for ($index = $heading + 1; $index -lt $texts.Count - 3; $index++) {
        if ($texts[$index] -ceq $Id) {
            return @($texts[$index + 1], $texts[$index + 2], $texts[$index + 3])
        }
    }
    throw "table row missing: $Id"
}
function Get-AdjacentRowForPair([xml]$Svg, [string]$From, [string]$To) {
    $label = "$From → $To"
    $node = @($Svg.SelectNodes("//*[@data-role='adjacent-label']") |
        Where-Object { $_.InnerText -ceq $label }) | Select-Object -First 1
    Check ($null -ne $node) "adjacent row missing: $label"
    return $node.GetAttribute('data-row')
}

function Get-TempTreeSnapshot {
    return @(Get-ChildItem -LiteralPath $tempRoot -Force -Recurse | ForEach-Object { $_.FullName } | Sort-Object)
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
    $inputPath = Join-Path $tempRoot ("$Name.json")
    Write-Document $DocumentValue $inputPath
    return $inputPath
}
function Assert-SummaryShape($Summary, [string]$Name) {
    Check ($Summary.summaryVersion -ceq '1.0' -and $Summary.kind -ceq 'performance-cost-summary' -and
        $Summary.inputSchemaVersion -ceq 'performance-cost-v1' -and $Summary.simulated -eq $true) "$Name summary identity"
    Check (($Summary.PSObject.Properties.Name -join ',') -ceq
        'summaryVersion,kind,inputSchemaVersion,simulated,metric,power,temperature,analysis,reference,configurations,focus,adjacent,limitations') "$Name summary top fields"
    Check (($Summary.metric.PSObject.Properties.Name -join ',') -ceq 'label,unit,ratio' -and
        ($Summary.power.PSObject.Properties.Name -join ',') -ceq 'label,unit' -and
        ($Summary.temperature.PSObject.Properties.Name -join ',') -ceq 'label,unit') "$Name model fields"
    Check (($Summary.analysis.PSObject.Properties.Name -join ',') -ceq
        'mode,configurationCount,jointPointConfigurationCount,comparableConfigurationCount,issues') "$Name analysis fields"
    Check (($Summary.reference.PSObject.Properties.Name -join ',') -ceq
        'requested,effective,selectionMethod,highest,unavailableReasonCode' -and
        ($Summary.reference.highest.PSObject.Properties.Name -join ',') -ceq
        'evaluated,configurationIds,tied,usedAsReference,reasonCode') "$Name reference fields"
    Check (($Summary.adjacent.PSObject.Properties.Name -join ',') -ceq 'orderProvided,order,pairs') "$Name adjacent fields"
    $expectedLimitations = @(
        'differences-are-observed-values'
        'measurement-error-and-run-variation-not-excluded'
        'does-not-quantify-run-variation'
        'does-not-certify-daily-use-stability'
        'does-not-establish-hardware-capability-limit'
        'does-not-rank-or-recommend-configurations'
        'does-not-set-efficiency-or-value-thresholds'
    )
    Check (($Summary.limitations -join ',') -ceq ($expectedLimitations -join ',') -and
        $Summary.limitations -notcontains 'differences-are-observed-not-measurement-error') "$Name limitations"
    foreach ($configuration in @($Summary.configurations)) {
        Check (($configuration.PSObject.Properties.Name -join ',') -ceq 'id,label,evidence') "$Name configuration fields"
        Check (($configuration.evidence.PSObject.Properties.Name -join ',') -ceq
            'independent,joint,recordCounts,comparison,records') "$Name evidence fields"
        Check (($configuration.evidence.independent.PSObject.Properties.Name -join ',') -ceq 'metric,power,temperature' -and
            ($configuration.evidence.joint.PSObject.Properties.Name -join ',') -ceq
            'available,sourceType,recordCount,metricMean,powerMean,temperatureMean,temperatureCoverage' -and
            ($configuration.evidence.comparison.PSObject.Properties.Name -join ',') -ceq
            'eligible,exclusionReasonCodes') "$Name configuration evidence fields"
        foreach ($record in @($configuration.evidence.records)) {
            Check (($record.PSObject.Properties.Name -join ',') -ceq
                'id,sourceType,state,stateReasonPresent,usedInJointPoint,usedInIndependentFields,metric,power,temperature') "$Name record fields"
        }
    }
    $jointAvailableCount = @($Summary.configurations | Where-Object { $_.evidence.joint.available -eq $true }).Count
    $comparisonEligibleCount = @($Summary.configurations | Where-Object { $_.evidence.comparison.eligible -eq $true }).Count
    Check ($Summary.analysis.jointPointConfigurationCount -eq $jointAvailableCount) "$Name jointPointConfigurationCount matches joint.available evidence"
    Check ($Summary.analysis.comparableConfigurationCount -eq $comparisonEligibleCount) "$Name comparableConfigurationCount matches comparison.eligible evidence"
    if ($Summary.analysis.mode -cne 'compare') {
        Check ($Summary.analysis.comparableConfigurationCount -eq 0) "$Name records-only comparableConfigurationCount is zero"
    }
    foreach ($focus in @($Summary.focus)) {
        Check (($focus.PSObject.Properties.Name -join ',') -ceq
            'configurationId,label,status,participated,reasonCodes,metricDelta,retentionPercent,powerDelta,powerSavingPercent,temperatureDelta,unavailableReasons') "$Name focus fields"
    }
}
function Invoke-Summary($DocumentValue, [string]$Name, [switch]$ExplicitTrue) {
    $inputPath = Write-SummaryInput $DocumentValue $Name
    if ($ExplicitTrue) {
        $safeRenderer = $renderer.Replace("'", "''"); $safeInput = $inputPath.Replace("'", "''")
        $explicit = [string][char]58 + [string][char]36 + 'true'
        $run = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeInput' -SummaryOnly$explicit -Simulated"
    }
    else {
        $run = Invoke-RendererArguments @('-Path', $inputPath, '-SummaryOnly', '-Simulated')
    }
    Check ($run.Code -eq 0 -and $run.Stdout.Count -eq 1 -and !$run.Stderr.Trim() -and $run.TreeEqual) "$Name summary run code=$($run.Code) stdout=$($run.Stdout.Count) stderr=$($run.Stderr.Trim())"
    $raw = [string]$run.Stdout[0]
    Check ($raw.StartsWith('{') -and $raw.EndsWith('}') -and $raw -notmatch '[\r\n]') "$Name compact single JSON"
    $parsed = $raw | ConvertFrom-Json
    Assert-SummaryShape $parsed $Name
    Check ($raw -notmatch [regex]::Escape($tempRoot) -and
        $raw -notmatch '"(?:layout|svg|presentation|coordinates|colors?)"\s*:' -and
        $raw -notmatch '"(?:source|window|reason)"\s*:') "$Name summary privacy whitelist"
    return [pscustomobject]@{
        Input = $inputPath; Raw = $raw; Json = $parsed
        Bytes = [Text.Encoding]::UTF8.GetByteCount($raw) + [Environment]::NewLine.Length
    }
}
function Assert-SummaryRejected([string]$InputPath, [string[]]$Arguments, [string]$Name,
    [string]$SecretPattern = 'private sentinel|secret123') {
    $run = Invoke-RendererArguments $Arguments
    Check ($run.Code -eq 2 -and $run.Stdout.Count -eq 0 -and $run.TreeEqual) "$Name summary rejection code=$($run.Code) stdout=$($run.Stdout.Count) tree=$($run.TreeEqual)"
    Check ($run.Stderr.Trim() -ceq 'Performance and cost summary rejected. Check local path and prepared input.' -and
        $run.Stderr -notmatch $SecretPattern) "$Name fixed private rejection stderr='$($run.Stderr.Trim())'"
}
function Summary-Config($Summary, [string]$Id) {
    $matches = @($Summary.configurations | Where-Object { $_.id -ceq $Id })
    Check ($matches.Count -eq 1) "summary configuration $Id"
    return $matches[0]
}
function Summary-Focus($Summary, [string]$Id) {
    $matches = @($Summary.focus | Where-Object { $_.configurationId -ceq $Id })
    Check ($matches.Count -eq 1) "summary focus $Id"
    return $matches[0]
}
function Get-SummaryDisplayNumber($Value) {
    if ($null -eq $Value) { return $null }
    if ($Value -is [string]) { return [string]$Value }
    return [string]$Value.approximate
}
function Assert-SummaryDisplayEqual($Value, $Expected, [string]$Name) {
    if ($null -eq $Expected) { Check ($null -eq $Value) $Name; return }
    $actualText = Get-SummaryDisplayNumber $Value
    if ($null -eq $actualText) { throw "$Name expected $Expected but summary was null" }
    $actual = [decimal]::Parse($actualText, [Globalization.NumberStyles]::Float, $inv)
    $wanted = [decimal]::Parse([string]$Expected, [Globalization.NumberStyles]::Float, $inv)
    Check ([math]::Abs($actual - $wanted) -le 0.000000000001) "$Name actual=$actualText expected=$Expected"
}
function Assert-SummarySvgAgreement($Summary, [xml]$Svg, [string]$Name) {
    $production = Get-Production $Svg
    Check ($Summary.analysis.mode -ceq $production.mode) "$Name mode agreement"
    if ($Summary.analysis.mode -ceq 'compare') {
        $eligible = @($Summary.configurations | Where-Object { $_.evidence.joint.available })
        Check ($eligible.Count -eq @($production.points.PSObject.Properties).Count) "$Name point count"
        foreach ($configuration in $eligible) {
            $point = $production.points.PSObject.Properties[$configuration.id].Value
            Assert-SummaryDisplayEqual $configuration.evidence.joint.metricMean $point[0] "$Name $($configuration.id) metric"
            Assert-SummaryDisplayEqual $configuration.evidence.joint.powerMean $point[1] "$Name $($configuration.id) power"
            Assert-SummaryDisplayEqual $configuration.evidence.joint.temperatureMean $point[2] "$Name $($configuration.id) temperature"
        }
        $compared = @($Summary.focus | Where-Object { $_.status -ceq 'compared' })
        Check ($compared.Count -eq @($production.focus.PSObject.Properties).Count) "$Name focus count"
        foreach ($focus in $compared) {
            $row = $production.focus.PSObject.Properties[$focus.configurationId].Value
            Assert-SummaryDisplayEqual $focus.metricDelta $row[0] "$Name $($focus.configurationId) metric delta"
            Assert-SummaryDisplayEqual $focus.powerDelta $row[1] "$Name $($focus.configurationId) power delta"
            Assert-SummaryDisplayEqual $focus.temperatureDelta $row[2] "$Name $($focus.configurationId) temperature delta"
            Assert-SummaryDisplayEqual $focus.retentionPercent $row[3] "$Name $($focus.configurationId) retention"
            Assert-SummaryDisplayEqual $focus.powerSavingPercent $row[4] "$Name $($focus.configurationId) saving"
        }
        $validPairs = @($Summary.adjacent.pairs | Where-Object { $_.valid })
        $svgPairs = if ($production.PSObject.Properties['adjacent']) { @($production.adjacent) } else { @() }
        Check ($validPairs.Count -eq $svgPairs.Count) "$Name adjacent count"
        for ($i = 0; $i -lt $validPairs.Count; $i++) {
            Check ($validPairs[$i].from -ceq $svgPairs[$i][0] -and $validPairs[$i].to -ceq $svgPairs[$i][1]) "$Name adjacent endpoints $i"
            Assert-SummaryDisplayEqual $validPairs[$i].metricDelta $svgPairs[$i][2] "$Name adjacent metric $i"
            Assert-SummaryDisplayEqual $validPairs[$i].powerDelta $svgPairs[$i][3] "$Name adjacent power $i"
            Assert-SummaryDisplayEqual $validPairs[$i].temperatureDelta $svgPairs[$i][4] "$Name adjacent temperature $i"
        }
    }
    else {
        Check ($null -eq $production.PSObject.Properties['points'] -and
            $null -eq $production.PSObject.Properties['focus'] -and
            $null -eq $production.PSObject.Properties['adjacent']) "$Name records-mode projection"
    }
}
function Get-TestAbsBig([Numerics.BigInteger]$Value) {
    if ($Value -lt 0) { return -$Value }
    return $Value
}
function Get-TestGcd([Numerics.BigInteger]$Left, [Numerics.BigInteger]$Right) {
    $a = Get-TestAbsBig $Left; $b = Get-TestAbsBig $Right
    while ($b -ne 0) { $r = $a % $b; $a = $b; $b = $r }
    return $a
}
function New-TestRat([Numerics.BigInteger]$Numerator, [Numerics.BigInteger]$Denominator = 1) {
    Check ($Denominator -ne 0) 'test rational zero denominator'
    if ($Denominator -lt 0) { $Numerator = -$Numerator; $Denominator = -$Denominator }
    if ($Numerator -eq 0) { return [pscustomobject]@{ N = [Numerics.BigInteger]0; D = [Numerics.BigInteger]1 } }
    $gcd = Get-TestGcd $Numerator $Denominator
    return [pscustomobject]@{ N = [Numerics.BigInteger]($Numerator / $gcd); D = [Numerics.BigInteger]($Denominator / $gcd) }
}
function Parse-TestRat([string]$Value) {
    Check ($Value -cmatch '\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?\z') "test decimal $Value"
    $negative = $Value.StartsWith('-')
    $unsigned = if ($negative) { $Value.Substring(1) } else { $Value }
    $parts = $unsigned.Split('.')
    $scale = if ($parts.Length -eq 2) { $parts[1].Length } else { 0 }
    $digits = $parts[0] + $(if ($parts.Length -eq 2) { $parts[1] } else { '' })
    $numerator = [Numerics.BigInteger]::Parse($digits, $inv)
    if ($negative) { $numerator = -$numerator }
    return (New-TestRat $numerator ([Numerics.BigInteger]::Pow(10, $scale)))
}
function Add-TestRat($Left, $Right) {
    return (New-TestRat ($Left.N * $Right.D + $Right.N * $Left.D) ($Left.D * $Right.D))
}
function Sub-TestRat($Left, $Right) {
    return (New-TestRat ($Left.N * $Right.D - $Right.N * $Left.D) ($Left.D * $Right.D))
}
function Mul-TestRat($Left, $Right) {
    return (New-TestRat ($Left.N * $Right.N) ($Left.D * $Right.D))
}
function Div-TestRat($Left, $Right) {
    Check ($Right.N -ne 0) 'test rational division by zero'
    return (New-TestRat ($Left.N * $Right.D) ($Left.D * $Right.N))
}
function Assert-TestRatValue($Actual, $Expected, [string]$Name) {
    $denominator = $Expected.D
    $twos = 0; $fives = 0
    while (($denominator % 2) -eq 0) { $denominator /= 2; $twos++ }
    while (($denominator % 5) -eq 0) { $denominator /= 5; $fives++ }
    $terminating = ($denominator -eq 1)
    if ($terminating) {
        Check ($Actual -is [string]) "$Name terminating rational must be an exact string"
        $parsed = Parse-TestRat ([string]$Actual)
        Check ($parsed.N -eq $Expected.N -and $parsed.D -eq $Expected.D) "$Name exact terminal $Actual expected $($Expected.N)/$($Expected.D)"
        return
    }
    Check ($null -ne $Actual -and $Actual -isnot [string] -and
        ($Actual.PSObject.Properties.Name -join ',') -ceq 'numerator,denominator,approximate') "$Name rational shape"
    $actualFraction = New-TestRat ([Numerics.BigInteger]::Parse([string]$Actual.numerator, $inv)) ([Numerics.BigInteger]::Parse([string]$Actual.denominator, $inv))
    Check ($actualFraction.N -eq $Expected.N -and $actualFraction.D -eq $Expected.D) "$Name exact fraction $($Actual.numerator)/$($Actual.denominator) expected $($Expected.N)/$($Expected.D)"
    Check ([string]$Actual.approximate -cmatch '\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:E[+-]?[0-9]+)?\z') "$Name approximate format"
    Check ([string]$Actual.approximate -cne '0') "$Name nonzero approximate"
}
function Assert-SummaryFocusedRationals($Summary, $DocumentValue, [string]$Name) {
    $recordsByConfig = @{}
    foreach ($record in @($DocumentValue.records)) {
        if (!$recordsByConfig.ContainsKey($record.configuration)) { $recordsByConfig[$record.configuration] = [Collections.Generic.List[object]]::new() }
        $recordsByConfig[$record.configuration].Add($record)
    }
    $evidence = @{}
    foreach ($configuration in @($DocumentValue.configurations)) {
        $owned = @($recordsByConfig[$configuration.id])
        $rounds = @($owned | Where-Object { $_.kind -ceq 'round' })
        $summaries = @($owned | Where-Object { $_.kind -ceq 'summary' })
        $failed = @($owned | Where-Object { $_.state -ceq 'failed' }).Count
        $paired = [Collections.Generic.List[object]]::new()
        if ($rounds.Count -gt 0) {
            foreach ($record in $rounds) {
                if ($record.state -ceq 'completed' -and $record.metric.status -ceq 'valid' -and $record.power.status -ceq 'valid') { $paired.Add($record) }
            }
        }
        elseif ($summaries.Count -eq 1 -and $summaries[0].state -ceq 'completed' -and
            $summaries[0].metric.status -ceq 'valid' -and $summaries[0].power.status -ceq 'valid') {
            $paired.Add($summaries[0])
        }
        $metricSum = New-TestRat 0; $powerSum = New-TestRat 0; $tempSum = New-TestRat 0; $tempCount = 0
        foreach ($record in $paired) {
            $metricSum = Add-TestRat $metricSum (Parse-TestRat $record.metric.value)
            $powerSum = Add-TestRat $powerSum (Parse-TestRat $record.power.value)
            if ($record.temperature.status -ceq 'valid') {
                $tempSum = Add-TestRat $tempSum (Parse-TestRat $record.temperature.value); $tempCount++
            }
        }
        $metricMean = if ($paired.Count) { Div-TestRat $metricSum (New-TestRat $paired.Count) } else { $null }
        $powerMean = if ($paired.Count) { Div-TestRat $powerSum (New-TestRat $paired.Count) } else { $null }
        $tempMean = if ($tempCount) { Div-TestRat $tempSum (New-TestRat $tempCount) } else { $null }
        $evidence[$configuration.id] = [pscustomobject]@{
            Failed = $failed; Paired = @($paired.ToArray()); Metric = $metricMean; Power = $powerMean; Temperature = $tempMean
            Gate = ($paired.Count -gt 0 -and $failed -eq 0); TempCount = $tempCount
        }
    }
    foreach ($focus in @($DocumentValue.focus)) {
        $result = Summary-Focus $Summary $focus
        $ref = if ($null -ne $Summary.reference.effective) { $evidence[$Summary.reference.effective] } else { $null }
        $candidate = $evidence[$focus]
        if ($result.status -ceq 'compared') {
            $metricDelta = Sub-TestRat $candidate.Metric $ref.Metric
            $powerDelta = Sub-TestRat $candidate.Power $ref.Power
            Assert-TestRatValue $result.metricDelta $metricDelta "$Name $focus metric delta"
            Assert-TestRatValue $result.powerDelta $powerDelta "$Name $focus power delta"
            if ($DocumentValue.metric.ratio -and $ref.Metric.N -gt 0 -and $candidate.Metric.N -ge 0) {
                $expectedRetention = Div-TestRat (Mul-TestRat (New-TestRat 100) $candidate.Metric) $ref.Metric
                Assert-TestRatValue $result.retentionPercent $expectedRetention "$Name $focus retention"
            }
            else { Check ($null -eq $result.retentionPercent) "$Name $focus retention unavailable" }
            if ($ref.Power.N -gt 0) {
                $expectedSaving = Div-TestRat (Mul-TestRat (New-TestRat 100) (New-TestRat (-($powerDelta.N)) $powerDelta.D)) $ref.Power
                Assert-TestRatValue $result.powerSavingPercent $expectedSaving "$Name $focus saving"
            }
            else { Check ($null -eq $result.powerSavingPercent) "$Name $focus saving unavailable" }
            $focusConfiguration = @($DocumentValue.configurations | Where-Object { $_.id -ceq $focus })[0]
            $referenceConfiguration = @($DocumentValue.configurations | Where-Object { $_.id -ceq $Summary.reference.effective })[0]
            $sameDefinition = ([string]$focusConfiguration.temperatureDefinition -ceq [string]$referenceConfiguration.temperatureDefinition)
            if ($null -ne $candidate.Temperature -and $null -ne $ref.Temperature -and $sameDefinition -and
                [string]$referenceConfiguration.temperatureDefinition -notmatch '\A(?:unknown|未知|待确认)\z') {
                Assert-TestRatValue $result.temperatureDelta (Sub-TestRat $candidate.Temperature $ref.Temperature) "$Name $focus temperature delta"
            }
            else { Check ($null -eq $result.temperatureDelta) "$Name $focus temperature delta unavailable" }
        }
    }
}
try {
    # A compact compare view exercises per-configuration reference, focus deltas,
    # retention, power saving, temperature and adjacent inverse directions.
    $basicConfigurations = @(
        (Configuration 'A'), (Configuration 'B'), (Configuration 'C'), (Configuration 'D')
    )
    $basicRecords = @(
        (Summary 'a' 'A' (Valid '100') (Valid '100') (Valid '60') '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '90') (Valid '120') (Valid '64') '来源B' '窗口B'),
        (Summary 'c' 'C' (Valid '110') (Valid '90') (Missing) '来源C' '窗口C'),
        (Summary 'd' 'D' (Valid '100') (Valid '100') (Valid '60') '来源D' '窗口D')
    )
    $basic = Document $basicConfigurations $basicRecords 'A' @('B', 'C', 'D') @('A', 'D', 'B', 'C')
    $rendered = Render $basic
    $svg = Get-Svg $rendered.Output
    Assert-Static $svg 1200
    $data = Get-Production $svg
    Check ($data.mode -ceq 'compare') 'basic compare mode'
    Check ((Property $data.points 'A')[0] -ceq '100' -and (Property $data.points 'C')[1] -ceq '90') 'basic points'
    Check ((Property $data.focus 'B')[0] -ceq '-10') 'metric delta sign'
    Check ((Property $data.focus 'B')[1] -ceq '20') 'power delta sign'
    Check ((Property $data.focus 'B')[2] -ceq '4') 'temperature delta'
    Check ((Property $data.focus 'B')[3] -ceq '90') 'retention'
    Check ((Property $data.focus 'B')[4] -ceq '-20') 'negative saving is an increase'
    Check ((Property $data.focus 'C')[4] -ceq '10') 'power saving'
    Check ($null -eq (Property $data.focus 'C')[2]) 'missing temperature is null'
    Check ($data.adjacent.Count -eq 3) 'adjacent count'
    $texts = @($svg.SelectNodes("//*[local-name()='text']") | ForEach-Object InnerText)
    Check (($texts -join ' ') -match '平均功耗变化' -and ($texts -join ' ') -match '测试得分变化') 'mixed-direction titles stay neutral'
    Check (($texts -join ' ') -match '功耗降低') 'power decrease wording'
    Check (($texts -join ' ') -match '少 10 W' -and ($texts -join ' ') -match '多 20 W') 'direction words'
    Check (@($svg.SelectNodes("//*[@data-configuration='D']")).Count -eq 1) 'unselected record retained'
    $zeroRow = Get-AdjacentRowForPair $svg 'A' 'D'
    Check (@($svg.SelectNodes("//*[@data-role='adjacent-bar' and @data-row='$zeroRow']")).Count -eq 0) 'zero deltas emit no adjacent bars'
    $powerZeroLines = @($svg.SelectNodes("//*[@data-zero-line='power']"))
    $metricZeroLines = @($svg.SelectNodes("//*[@data-zero-line='metric']"))
    Check ($powerZeroLines.Count -gt 0 -and $powerZeroLines.Count -eq $metricZeroLines.Count) 'each valid adjacent row has real zero guides'
    Check (@($powerZeroLines | Where-Object { $_.GetAttribute('x1') -cne $_.GetAttribute('x2') -or $_.GetAttribute('y1') -ceq $_.GetAttribute('y2') }).Count -eq 0) 'power zero guides are vertical local segments'
    Check ($null -ne $svg.SelectSingleNode("//*[@data-frame='scatter']") -and
        @($svg.SelectNodes("//*[@data-role='analysis-title' and @data-side]")).Count -ge 2) 'desktop shared chart grid markers'

    $mobile = Render $basic 'Mobile'
    $mobileSvg = Get-Svg $mobile.Output
    Assert-Static $mobileSvg 390
    Check ((Get-Production $mobileSvg).mode -ceq 'compare') 'mobile compare'
    Check ($mobileSvg.DocumentElement.GetAttribute('data-layout') -ceq 'Mobile') 'mobile binding'

    # V4 information density and responsive order: desktop keeps the two focus
    # candidates and the two charts side by side; normal complete evidence is
    # not repeated beneath every configuration.
    $focusRect = $svg.SelectSingleNode("//*[@data-section='focus']")
    $focusB = @($svg.SelectNodes("//*[local-name()='text']") | Where-Object {
        $_.InnerText -ceq 'B' -and [double]$_.y -gt [double]$focusRect.y -and
        [double]$_.y -lt ([double]$focusRect.y + [double]$focusRect.height)
    }) | Select-Object -First 1
    $focusC = @($svg.SelectNodes("//*[local-name()='text']") | Where-Object {
        $_.InnerText -ceq 'C' -and [double]$_.y -gt [double]$focusRect.y -and
        [double]$_.y -lt ([double]$focusRect.y + [double]$focusRect.height)
    }) | Select-Object -First 1
    Check ($null -ne $focusB -and $null -ne $focusC -and
        [math]::Abs([double]$focusC.x - [double]$focusB.x) -gt 500) 'desktop focus candidates are side by side'
    $scatterScale = $svg.SelectSingleNode("//*[@data-scatter-scale='true']")
    $adjacentScale = $svg.SelectSingleNode("//*[@data-power-domain]")
    $adjacentStart = [double]$adjacentScale.GetAttribute('data-power-x0')
    Check ([double]$scatterScale.GetAttribute('data-x1') -lt $adjacentStart -and
        $adjacentStart -gt 650) 'desktop scatter and adjacent panels are side by side'
    $visibleBasic = (Get-VisibleTexts $svg) -join ' | '
    Check ($visibleBasic -notmatch '覆盖 1/1' -and
        $visibleBasic -notmatch '单条摘要；不是新增复测') 'normal evidence notes are not repeated'
    Check ($visibleBasic -notmatch '主指标' -and
        $visibleBasic -notmatch '(?<![A-Za-z0-9])([A-D])（\1）') 'visible wording uses real labels without duplicate IDs'

    # R3 percentage meaning stays explicit when directions differ in one
    # comparison. The structured semantics and candidate-local visible words
    # must agree on both layouts; colour alone is never the explanation.
    $directionDoc = Document @((Configuration 'A'), (Configuration 'B'), (Configuration 'C')) @(
        (Summary 'a' 'A' (Valid '100') (Valid '100') (Valid '60') '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '105') (Valid '95') (Valid '61') '来源B' '窗口B'),
        (Summary 'c' 'C' (Valid '98') (Valid '110') (Valid '62') '来源C' '窗口C')
    ) 'A' @('B', 'C') @('A', 'B', 'C')
    foreach ($layout in 'Desktop', 'Mobile') {
        $directionSvg = Get-Svg (Render $directionDoc $layout).Output
        $directionEvidence = Get-EvidenceMetadata $directionSvg
        $semantics = @{}
        foreach ($entry in $directionEvidence.focusSemantics) { $semantics[$entry.id] = $entry }
        Check ($semantics['B'].metric -ceq '提高 5%' -and $semantics['B'].power -ceq '降低 5%') 'mixed direction B semantics'
        Check ($semantics['C'].metric -ceq '保留 98%' -and $semantics['C'].power -ceq '增加 10%') 'mixed direction C semantics'
        foreach ($candidate in 'B', 'C') {
            $candidateText = @($directionSvg.SelectNodes("//*[@data-candidate='$candidate']") |
                Where-Object { $_.GetAttribute('data-role') -cin @('focus-label', 'focus-value') } |
                ForEach-Object InnerText) -join ''
            foreach ($word in @('提高', '降低', '保留', '增加')) {
                if (($candidate -ceq 'B' -and $word -cin @('提高', '降低')) -or
                    ($candidate -ceq 'C' -and $word -cin @('保留', '增加'))) {
                    Check ($candidateText -match [regex]::Escape($word)) "$layout candidate $candidate states $word"
                }
            }
        }
    }

    # An unambiguous base/base pair is presented as 默认配置.
    $defaultDoc = Document @((Configuration 'base' 'base'), (Configuration 'B')) @(
        (Summary 'a' 'base' (Valid '100') (Valid '120') (Valid '60') '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '110') (Valid '110') (Valid '61') '来源B' '窗口B')
    ) 'B' @('base')
    $defaultText = (Get-VisibleTexts (Get-Svg (Render $defaultDoc).Output)) -join ' | '
    Check ($defaultText -match '默认配置' -and $defaultText -notmatch 'base（base）') 'default configuration wording'

    # R2 blocker 1: original fields remain visible independently when the
    # paired comparison point cannot be formed. A missing power must not erase
    # a measured score, power or temperature.
    $independentDoc = Document @(
        (Configuration 'A'), (Configuration 'B'),
        (Configuration 'C'), (Configuration 'D')
    ) @(
        (Summary 'a' 'A' (Valid '200') (Missing) (Valid '55') '来源A' '窗口A'),
        (Summary 'b' 'B' (Missing) (Valid '80') (Valid '56') '来源B' '窗口B'),
        (Summary 'c' 'C' (Valid '100') (Valid '55') (Valid '57') '来源C' '窗口C'),
        (Summary 'd' 'D' (Valid '99') (Valid '51') (Valid '58') '来源D' '窗口D')
    ) 'C' @('D') @('A', 'B', 'C', 'D')
    $independentData = Get-Production (Get-Svg (Render $independentDoc 'Mobile').Output)
    $independentSvg = Get-Svg (Render $independentDoc 'Mobile').Output
    Check ($null -eq $independentData.points.PSObject.Properties['A']) 'missing power cannot open a comparison point'
    Check ((Get-MobileTableRow $independentSvg 'A')[0] -ceq '200' -and
        (Get-MobileTableRow $independentSvg 'A')[1] -ceq '—' -and
        (Get-MobileTableRow $independentSvg 'A')[2] -ceq '55') 'measured score and temperature survive missing power'
    Check ((Get-MobileTableRow $independentSvg 'B')[0] -ceq '—' -and
        (Get-MobileTableRow $independentSvg 'B')[1] -ceq '80' -and
        (Get-MobileTableRow $independentSvg 'B')[2] -ceq '56') 'measured power and temperature survive missing metric'
    $independentVisible = (Get-VisibleTexts $independentSvg) -join ' | '
    Check ($independentVisible -match '原样保留其余有效字段' -and
        $independentVisible -match '平均功耗缺失' -and
        $independentVisible -match '测试得分缺失') 'independent field gaps remain visible'

    $missingReferenceDoc = Document @(
        (Configuration 'A'), (Configuration 'B'), (Configuration 'C')
    ) @(
        (Summary 'a' 'A' (Valid '120') (Missing) (Valid '60') '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '110') (Valid '40') (Valid '61') '来源B' '窗口B'),
        (Summary 'c' 'C' (Valid '100') (Valid '35') (Valid '62') '来源C' '窗口C')
    ) 'A' @()
    $missingReferenceSvg = Get-Svg (Render $missingReferenceDoc 'Mobile').Output
    $missingReferenceData = Get-Production $missingReferenceSvg
    Check ($null -eq $missingReferenceData.reference -and
        $null -eq $missingReferenceData.points.PSObject.Properties['A']) 'missing explicit reference does not fall back'
    Check ((Get-MobileTableRow $missingReferenceSvg 'A')[0] -ceq '120' -and
        (Get-MobileTableRow $missingReferenceSvg 'A')[1] -ceq '—' -and
        (Get-MobileTableRow $missingReferenceSvg 'A')[2] -ceq '60') 'explicit-reference score remains visible without power'

    # R2 blocker 2: 1/100000 retention is exactly 0.001%, not rounded to zero.
    $tinyRatioDoc = Document @((Configuration 'A'), (Configuration 'B')) @(
        (Summary 'a' 'A' (Valid '100000') (Valid '100') (Valid '60') '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '1') (Valid '99') (Valid '61') '来源B' '窗口B')
    ) 'A' @('B') @('A', 'B')
    $tinyRatioSvg = Get-Svg (Render $tinyRatioDoc 'Mobile').Output
    $tinyRatioData = Get-Production $tinyRatioSvg
    $tinyRatioText = @(Get-VisibleTexts $tinyRatioSvg)
    Check ((Property $tinyRatioData.focus 'B')[3] -ceq '0.001') 'tiny retention exact projection'
    Check ($tinyRatioText -contains '0.001%' -and $tinyRatioText -notcontains '0%') 'tiny nonzero retention is visible and not zero'
    Check ((Property $data.focus 'D')[3] -ceq '100' -and $visibleBasic -match '持平') 'true equality keeps its comparison meaning'

    # R2 blocker 3: legal 120-character Chinese, English and mixed names must
    # appear in the focus comparison, adjacent rows and compact source table.
    $longChinese = -join (1..30 | ForEach-Object { '配置名称' })
    $longEnglishSource = -join (1..6 | ForEach-Object { 'LongEnglishConfigurationName_' })
    $longEnglish = $longEnglishSource.Substring(0, 120)
    $longMixedSource = -join (1..12 | ForEach-Object { '混合Mix_配置09-' })
    $longMixed = $longMixedSource.Substring(0, 120)
    Check ($longChinese.Length -eq 120 -and $longEnglish.Length -eq 120 -and
        $longMixed.Length -eq 120) 'long-name fixture lengths'
    $longDoc = Document @(
        (Configuration 'A' $longChinese),
        (Configuration 'B' $longEnglish),
        (Configuration 'C' $longMixed)
    ) @(
        (Summary 'a' 'A' (Valid '100') (Valid '100') (Valid '60') '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '110') (Valid '90') (Valid '65') '来源B' '窗口B'),
        (Summary 'c' 'C' (Valid '105') (Valid '95') (Valid '62') '来源C' '窗口C')
    ) 'A' @('B', 'C') @('A', 'B', 'C')
    foreach ($layout in 'Desktop', 'Mobile') {
        $longSvg = Get-Svg (Render $longDoc $layout).Output
        Assert-Static $longSvg $(if ($layout -ceq 'Mobile') { 390 } else { 1200 })
        $longJoined = (Get-VisibleTexts $longSvg) -join ''
        Check ($longJoined.Contains($longChinese) -and $longJoined.Contains($longEnglish) -and
            $longJoined.Contains($longMixed)) "$layout long labels remain complete"
        Check ($longSvg.OuterXml -notmatch 'textLength=') "$layout long labels are not compressed"
        Check ([int]$longSvg.DocumentElement.height -gt $(if ($layout -ceq 'Mobile') { 1700 } else { 1200 })) "$layout long labels grow dynamically"
    }

    # Two valid rounds supply both means from the same intersection. Summary is
    # ignored, partial temperature coverage stays visible, and a cross-round
    # stitch cannot create a point for C.
    $roundConfigurations = @(
        (Configuration 'A'), (Configuration 'B'), (Configuration 'C'), (Configuration 'D')
    )
    $roundRecords = @(
        (Round 'a1' 'A' (Valid '100') (Valid '200') (Valid '60')),
        (Round 'a2' 'A' (Valid '120') (Valid '220') (Missing)),
        (Summary 'as' 'A' (Valid '999') (Valid '999') (Valid '999')),
        (Round 'b1' 'B' (Valid '110') (Valid '190') (Valid '61')),
        (Round 'b2' 'B' (Valid '130') (Valid '210') (Missing)),
        (Round 'c1' 'C' (Valid '90') (Missing) (Missing)),
        (Round 'c2' 'C' (Missing) (Valid '180') (Missing)),
        (Summary 'cs' 'C' (Valid '999') (Valid '999') (Valid '999') '汇总C' '窗口C'),
        (Summary 'd' 'D' (Valid '105') (Valid '185') (Missing) '汇总D' '窗口D')
    )
    $rounds = Document $roundConfigurations $roundRecords 'A' @('B', 'C', 'D')
    $roundSvg = Get-Svg (Render $rounds).Output
    $roundData = Get-Production $roundSvg
    Check ($roundData.mode -ceq 'compare') 'round compare'
    Check ((Property $roundData.points 'A')[0] -ceq '110' -and (Property $roundData.points 'A')[1] -ceq '210') 'same-round mean A'
    Check ((Property $roundData.points 'B')[0] -ceq '120' -and (Property $roundData.points 'B')[1] -ceq '200') 'same-round mean B'
    Check ((Property $roundData.points 'A')[2] -ceq '60') 'partial temperature mean A'
    Check ((Property $roundData.points 'B')[2] -ceq '61') 'partial temperature mean B'
    Check ($null -eq $roundData.points.PSObject.Properties['C']) 'no cross-round stitch or summary fallback'
    Check ((Property $roundData.points 'D')[0] -ceq '105') 'single summary point'
    Check ((Property $roundData.focus 'B')[0] -ceq '10' -and (Property $roundData.focus 'B')[1] -ceq '-10') 'round deltas'
    Check ((Property $roundData.focus 'B')[2] -ceq '1') 'partial temperature difference'
    Check ($null -eq (Property $roundData.focus 'D')[2]) 'summary without temperature'
    Check ($roundSvg.OuterXml -match '有 1 条摘要未计入') 'ignored summary disclosed'
    $roundEvidence = Get-EvidenceMetadata $roundSvg
    $roundATechnical = @($roundEvidence.configurations | Where-Object id -ceq 'A')[0]
    $roundBTechnical = @($roundEvidence.configurations | Where-Object id -ceq 'B')[0]
    Check ($roundATechnical.temperatureComparison.available -and
        $roundATechnical.temperatureComparison.count -eq 1 -and
        $roundATechnical.temperatureComparison.total -eq 2 -and
        $roundBTechnical.temperatureComparison.count -eq 1) 'partial temperature comparison evidence'
    $roundVisible = (Get-VisibleTexts $roundSvg) -join ''
    Check ($roundVisible -match '部分覆盖 1/2' -and
        $roundVisible -match '已按这些有效配对计算温差' -and
        $roundVisible -match '温度缺失 1 条、无效 0 条') 'partial temperature is computed and disclosed'
    $roundPartialNotes = @($roundEvidence.visibleAnomalies | Where-Object { $_ -cmatch '^[AB] 的温度部分覆盖' })
    Check ($roundPartialNotes.Count -eq 2 -and
        @($roundPartialNotes | Where-Object { $_ -match '部分覆盖 1/2' -and $_ -match '计算温差' }).Count -eq 2 -and
        @($roundPartialNotes | Where-Object { $_ -match '完全缺失|无法计算温差' }).Count -eq 0) ("computed partial temperature is not called missing: " + ($roundPartialNotes -join ' || '))
    Check (@($roundSvg.SelectNodes("//*[@data-section='adjacent']")).Count -eq 0) 'unknown order omits adjacent section'

    # A failed record excludes the whole configuration even when it has high
    # values and valid rounds. Two remaining points still compare neutrally.
    $failureConfigurations = @(
        (Configuration 'F'), (Configuration 'B'), (Configuration 'C')
    )
    $failed = Record 'f1' 'F' 'round' 'failed' (Valid '99999') (Valid '1') (Valid '10') '' '' '测试失败'
    $failureRecords = @(
        $failed,
        (Round 'f2' 'F' (Valid '100') (Valid '200') (Valid '50')),
        (Summary 'fs' 'F' (Valid '99999') (Valid '1') (Valid '10') '汇总F' '窗口F'),
        (Summary 'b' 'B' (Valid '100') (Valid '200') (Valid '50') '来源B' '窗口B'),
        (Summary 'c' 'C' (Valid '110') (Valid '210') (Valid '51') '来源C' '窗口C')
    )
    $failure = Document $failureConfigurations $failureRecords 'F' @('F')
    $failureSvg = Get-Svg (Render $failure).Output
    $failureData = Get-Production $failureSvg
    Check ($null -eq $failureData.points.PSObject.Properties['F']) 'failed configuration excluded'
    Check ((Property $failureData.points 'C')[0] -ceq '110') 'failed false maximum ignored'
    Check ($failureData.highest.Count -eq 1 -and $failureData.highest[0] -ceq 'C') 'highest after failure gate'
    Check (@($failureData.focus.PSObject.Properties).Count -eq 0) 'failed explicit reference does not fall back'
    $failureEvidence = Get-EvidenceMetadata $failureSvg
    $failedTechnical = @($failureEvidence.configurations | Where-Object id -ceq 'F')[0]
    $failureVisible = ((Get-VisibleTexts $failureSvg) -join ' ') -replace '\s+', ' '
    Check ($failedTechnical.failedRecords -eq 1 -and
        $failureVisible -match '原报 测试得分 99999' -and
        $failureVisible -match '均不计入' -and
        $failureVisible -match '测试失败') 'failed raw value retained as excluded evidence'

    # One valid point and incompatible conditions stay out of cross-config
    # calculations. Explicit zeros remain measured values.
    $one = Document @((Configuration 'A')) @(
        (Summary 'a' 'A' (Valid '0') (Valid '0') (Valid '0') '来源A' '窗口A')
    ) 'A'
    $oneSvg = Get-Svg (Render $one).Output
    $oneData = Get-Production $oneSvg
    Check ($oneData.mode -ceq 'records') 'one point is records mode'
    Check (@($oneSvg.SelectNodes("//*[local-name()='g' and @data-point-ids]")).Count -eq 0) 'records mode has no scatter point'
    Check ($oneSvg.OuterXml -match '0 W' -and $oneSvg.OuterXml -match '0 °C') 'valid zero retained'

    $different = @((Configuration 'A'), (Configuration 'B' 'B' '同口径核心温度' '中'))
    $differentDoc = Document $different @(
        (Summary 'a' 'A' (Valid '100') (Valid '200') (Valid '50') '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '110') (Valid '190') (Valid '51') '来源B' '窗口B')
    ) 'A' @('B')
    $differentSvg = Get-Svg (Render $differentDoc).Output
    Check ((Get-Production $differentSvg).mode -ceq 'records') 'quality conflict records mode'
    Check ($differentSvg.OuterXml -match 'quality 不一致') 'condition conflict disclosed'
    Check ($differentSvg.OuterXml -notmatch 'data-section=''scatter''') 'records mode omits scatter'

    $unknown = @((Configuration 'A'), (Configuration 'B' 'B' '同口径核心温度' '高' '待确认'))
    $unknownDoc = Document $unknown @(
        (Summary 'a' 'A' (Valid '100') (Valid '200') (Valid '50') '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '110') (Valid '190') (Valid '51') '来源B' '窗口B')
    ) 'A' @('B')
    $unknownSvg = Get-Svg (Render $unknownDoc).Output
    Check ((Get-Production $unknownSvg).mode -ceq 'records') 'unknown condition records mode'
    Check ($unknownSvg.OuterXml -match 'workload 待确认') 'unknown condition disclosed'

    # Temperature definition mismatch closes only its delta.
    $temperature = @(
        (Configuration 'A' 'A' '核心温度'),
        (Configuration 'B' 'B' '板卡表面温度')
    )
    $temperatureDoc = Document $temperature @(
        (Summary 'a' 'A' (Valid '100') (Valid '200') (Valid '50') '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '110') (Valid '190') (Valid '51') '来源B' '窗口B')
    ) 'A' @('B')
    $temperatureSvg = Get-Svg (Render $temperatureDoc).Output
    $temperatureData = Get-Production $temperatureSvg
    $temperatureEvidence = Get-EvidenceMetadata $temperatureSvg
    Check ($temperatureData.mode -ceq 'compare') 'temperature mismatch leaves core compare open'
    Check ((Property $temperatureData.focus 'B')[0] -ceq '10' -and (Property $temperatureData.focus 'B')[1] -ceq '-10') 'core deltas survive temperature mismatch'
    Check ($null -eq (Property $temperatureData.focus 'B')[2]) 'temperature definition mismatch suppresses only delta'
    Check ($temperatureEvidence.focusSemantics[0].temperature -ceq '口径不一致' -and
        -not $temperatureEvidence.focusSemantics[0].temperatureComputed) 'temperature conflict semantics'
    $temperatureVisible = (Get-VisibleTexts $temperatureSvg) -join ' '
    Check ($temperatureVisible -match '口径不同' -and
        $temperatureVisible -match '原值分别保留' -and
        $temperatureVisible -match '温差未计算' -and
        $temperatureVisible -match '50 °C' -and
        $temperatureVisible -match '51 °C') 'conflicting temperature keeps both original values'

    # Independent display statistics may differ from the valid paired
    # intersection used for delta. The visible copy must explain that range
    # difference and distinguish missing from invalid temperature records.
    $rangeDoc = Document @((Configuration 'A'), (Configuration 'B')) @(
        (Round 'a1' 'A' (Valid '100') (Valid '200') (Valid '60')),
        (Round 'a2' 'A' (Valid '120') (Missing) (Valid '70')),
        (Round 'b1' 'B' (Valid '110') (Valid '210') (Valid '61')),
        (Round 'b2' 'B' (Valid '130') (Valid '220') (Invalid))
    ) 'A' @('B') @('A', 'B')
    $rangeSvg = Get-Svg (Render $rangeDoc).Output
    $rangeEvidence = Get-EvidenceMetadata $rangeSvg
    $rangeA = @($rangeEvidence.configurations | Where-Object id -ceq 'A')[0]
    $rangeB = @($rangeEvidence.configurations | Where-Object id -ceq 'B')[0]
    Check ($rangeA.temperatureDisplay.count -eq 2 -and $rangeA.temperatureDisplay.value -ceq '65' -and
        $rangeA.temperatureComparison.count -eq 1 -and $rangeA.temperatureComparison.value -ceq '60' -and
        $rangeB.temperatureComparison.count -eq 1 -and $rangeB.temperatureComparison.total -eq 2) 'temperature display/comparison ranges remain distinct'
    $rangeVisible = (Get-VisibleTexts $rangeSvg) -join ''
    Check ($rangeVisible -match '原值取 2/2' -and
        $rangeVisible -match '有效交集 1/1' -and
        $rangeVisible -match '样本范围不同' -and
        $rangeVisible -match '部分覆盖 1/2' -and
        $rangeVisible -match '温度缺失 0 条、无效 1 条' -and
        $rangeVisible -notmatch '温度完全缺失|无法计算温差') 'temperature range differences are explicit'

    # Ties retain every maximum and choose no implicit reference.
    $tieDoc = Document @((Configuration 'A'), (Configuration 'B'), (Configuration 'C')) @(
        (Summary 'a' 'A' (Valid '100') (Valid '200') (Valid '50') '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '100') (Valid '180') (Valid '49') '来源B' '窗口B'),
        (Summary 'c' 'C' (Valid '90') (Valid '170') (Valid '48') '来源C' '窗口C')
    )
    $tieData = Get-Production (Get-Svg (Render $tieDoc).Output)
    Check ($tieData.highest.Count -eq 2 -and $tieData.highest[0] -ceq 'A' -and $tieData.highest[1] -ceq 'B') 'all tied maxima retained'
    Check ($null -eq $tieData.reference) 'no implicit tie breaker'

    # A 20-focus-item view and long labels never trim items.
    $manyConfigurations = [Collections.Generic.List[object]]::new()
    $manyRecords = [Collections.Generic.List[object]]::new()
    $manyFocus = [Collections.Generic.List[string]]::new()
    for ($i = 1; $i -le 25; $i++) {
        $id = "配置-$i"
        $label = "第${i}套 长中文标签 with a deliberately long English configuration label"
        $manyConfigurations.Add((Configuration $id $label))
        $manyRecords.Add((Summary "s$i" $id (Valid ([string](10000 + $i))) (Valid ([string](100 + $i))) (Valid '60') "来源$i" "窗口$i"))
        if ($i -le 20) { $manyFocus.Add($id) }
    }
    $manyDoc = Document $manyConfigurations $manyRecords 'highest' $manyFocus $null
    $manySvg = Get-Svg (Render $manyDoc 'Mobile').Output
    $manyData = Get-Production $manySvg
    Check (@($manyData.points.PSObject.Properties).Count -eq 25) 'all 25 points retained'
    Check (@($manyData.focus.PSObject.Properties).Count -eq 20) 'all 20 focus entries retained'
    Check ($manyData.adjacent.Count -eq 0) 'unknown order omits all adjacent rows'
    $pageIndicators = @($manySvg.SelectNodes("//*[@data-section='focus']/@data-page")).Count
    Check ($pageIndicators -eq 10) '20 focus entries paginate in ten two-entry Mobile pages'
    Check ($manySvg.OuterXml -match '配置-20' -and $manySvg.OuterXml -notmatch 'NaN|Infinity') 'dense Mobile content'

    # XML-looking display text is escaped, never interpreted. An explicit
    # unfamiliar unit remains a literal unit; it is not inferred.
    $xmlDoc = Document @((Configuration 'A'), (Configuration 'B')) @(
        (Summary 'a' 'A' (Valid '1') (Valid '2') (Valid '3') '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '2') (Valid '1') (Valid '3') '来源B' '窗口B')
    ) 'A' @('B') $null '</text><script>alert(1)</script> & 1% Low' '次/秒' $false '[来源</title>]'
    $xmlSvg = Get-Svg (Render $xmlDoc).Output
    Check (@($xmlSvg.SelectNodes("//*[local-name()='script']")).Count -eq 0) 'malicious XML not interpreted'
    Check ($xmlSvg.OuterXml -match '次/秒' -and $xmlSvg.OuterXml -match '&lt;/text&gt;') 'dynamic unit and escaped text'

    # Decimal precision prevents a near-copy from becoming a rounded 100% or
    # zero change. A false ratio remains unavailable without losing delta.
    $precisionDoc = Document @((Configuration 'A'), (Configuration 'B')) @(
        (Summary 'a' 'A' (Valid '10000') (Valid '100') (Missing) '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '9999.5') (Valid '99.995') (Missing) '来源B' '窗口B')
    ) 'A' @('B')
    $precisionSvg = Get-Svg (Render $precisionDoc).Output
    $precisionText = (@($precisionSvg.SelectNodes("//*[local-name()='text']") | ForEach-Object InnerText) -join ' | ')
    Check ($precisionText -match '99\.995%' -and $precisionText -match '0\.005%') 'near-copy precision'
    Check ($precisionText -notmatch '(?<![0-9])100%' -or $precisionText -match '99\.995%') 'near-copy not displayed as 100'
    $falseRatio = Document @((Configuration 'A'), (Configuration 'B')) @(
        (Summary 'a' 'A' (Valid '60') (Valid '120') (Missing) '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '68') (Valid '139') (Missing) '来源B' '窗口B')
    ) 'A' @('B') $null '利用率' '%' $false
    $falseRatioSvg = Get-Svg (Render $falseRatio).Output
    $falseRatioText = (@($falseRatioSvg.SelectNodes("//*[local-name()='text']") | ForEach-Object InnerText) -join ' | ')
    Check ($falseRatioText -match '8 个百分点' -and $falseRatioText -match '比例不适用') 'percentage-point difference without ratio'

    # Multiple summaries are ambiguous; summaries cannot backfill blocked rounds.
    $ambiguousDoc = Document @((Configuration 'A'), (Configuration 'B')) @(
        (Summary 'a1' 'A' (Valid '100') (Valid '200') (Valid '50') '来源A1' '窗口A1'),
        (Summary 'a2' 'A' (Valid '101') (Valid '201') (Valid '51') '来源A2' '窗口A2'),
        (Summary 'b' 'B' (Valid '110') (Valid '190') (Valid '49') '来源B' '窗口B')
    ) 'A' @('B')
    $ambiguousData = Get-Production (Get-Svg (Render $ambiguousDoc).Output)
    Check ($ambiguousData.mode -ceq 'records') 'multiple summaries stay blocked'
    Check ($null -eq $ambiguousData.PSObject.Properties['points']) 'records projection has only mode'

    # SummaryOnly projects the same exact analysis without drawing or writing.
    $basic.focus = @('B', 'C', 'D', 'A')
    $basicSummary = Invoke-Summary $basic 'summary-basic'
    Check ($basicSummary.Bytes -lt 12288) 'basic summary stays compact'
    Check ($basicSummary.Json.analysis.mode -ceq 'compare' -and
        $basicSummary.Json.analysis.configurationCount -eq 4 -and
        $basicSummary.Json.analysis.jointPointConfigurationCount -eq 4 -and
        $basicSummary.Json.analysis.comparableConfigurationCount -eq 4 -and
        $basicSummary.Json.analysis.issues.Count -eq 0) 'summary basic analysis counts'
    Check ($basicSummary.Json.metric.label -ceq '测试得分' -and $basicSummary.Json.metric.unit -ceq '分' -and
        $basicSummary.Json.metric.ratio -eq $true -and
        $basicSummary.Json.power.label -ceq '平均功耗' -and $basicSummary.Json.power.unit -ceq 'W' -and
        $basicSummary.Json.temperature.label -ceq '温度' -and
        $basicSummary.Json.temperature.unit -ceq '°C') 'summary model metadata'
    Check ((@($basicSummary.Json.configurations | ForEach-Object id) -join ',') -ceq 'A,B,C,D') 'summary configuration order'
    Check ($basicSummary.Json.reference.requested -ceq 'A' -and
        $basicSummary.Json.reference.effective -ceq 'A' -and
        $basicSummary.Json.reference.selectionMethod -ceq 'explicit-id' -and
        $basicSummary.Json.reference.highest.configurationIds -ceq 'C' -and
        $basicSummary.Json.reference.highest.usedAsReference -eq $false -and
        $null -eq $basicSummary.Json.reference.highest.reasonCode -and
        $null -eq $basicSummary.Json.reference.unavailableReasonCode) 'summary manual non-highest reference'
    $summaryBasicA = Summary-Config $basicSummary.Json 'A'
    $summaryBasicB = Summary-Config $basicSummary.Json 'B'
    Check ($summaryBasicA.evidence.independent.metric.value -ceq '100' -and
        $summaryBasicA.evidence.joint.powerMean -ceq '100' -and
        $summaryBasicA.evidence.joint.sourceType -ceq 'summary' -and
        $summaryBasicA.evidence.recordCounts.summaries -eq 1 -and
        $summaryBasicA.evidence.comparison.eligible -eq $true -and
        $summaryBasicA.evidence.records[0].usedInJointPoint -eq $true -and
        (@($summaryBasicA.evidence.records[0].usedInIndependentFields) -join ',') -ceq 'metric,power,temperature') 'summary configuration evidence distinction'
    $basicFocusB = Summary-Focus $basicSummary.Json 'B'
    $basicFocusC = Summary-Focus $basicSummary.Json 'C'
    $basicFocusA = Summary-Focus $basicSummary.Json 'A'
    Check ((@($basicSummary.Json.focus | ForEach-Object configurationId) -join ',') -ceq 'B,C,D,A') 'summary focus order including reference'
    Check ($basicFocusB.metricDelta -ceq '-10' -and $basicFocusB.powerDelta -ceq '20' -and
        $basicFocusB.temperatureDelta -ceq '4' -and $basicFocusB.retentionPercent -ceq '90' -and
        $basicFocusB.powerSavingPercent -ceq '-20') 'summary focus exact basic values'
    Check ($null -eq $basicFocusC.temperatureDelta -and
        $basicFocusC.unavailableReasons.temperatureDelta -ceq 'temperature-missing') 'summary suppresses only missing temperature'
    Check ($basicFocusA.status -ceq 'not-compared' -and $basicFocusA.participated -eq $false -and
        (@($basicFocusA.reasonCodes) -join ',') -ceq 'candidate-is-reference') 'summary focus reference not compared'
    Check ($basicSummary.Json.adjacent.orderProvided -eq $true -and
        (@($basicSummary.Json.adjacent.order) -join ',') -ceq 'A,D,B,C' -and
        $basicSummary.Json.adjacent.pairs.Count -eq 3 -and
        $basicSummary.Json.adjacent.pairs[0].metricDelta -ceq '0' -and
        $basicSummary.Json.adjacent.pairs[1].temperatureDelta -ceq '4' -and
        $null -eq $basicSummary.Json.adjacent.pairs[2].temperatureDelta -and
        $basicSummary.Json.adjacent.pairs[2].unavailableReasons.temperatureDelta -ceq 'temperature-missing') 'summary adjacent order and changes'
    Assert-SummaryFocusedRationals $basicSummary.Json $basic 'summary-basic-recalc'
    Assert-SummarySvgAgreement $basicSummary.Json $svg 'summary-basic-desktop'
    Assert-SummarySvgAgreement $basicSummary.Json $mobileSvg 'summary-basic-mobile'

    $tieSummary = Invoke-Summary $tieDoc 'summary-highest-tie'
    Check ($tieSummary.Json.reference.requested -ceq 'highest' -and
        $null -eq $tieSummary.Json.reference.effective -and
        $null -eq $tieSummary.Json.reference.selectionMethod -and
        $tieSummary.Json.reference.highest.evaluated -eq $true -and
        (@($tieSummary.Json.reference.highest.configurationIds) -join ',') -ceq 'A,B' -and
        $tieSummary.Json.reference.highest.tied -eq $true -and
        $tieSummary.Json.reference.highest.usedAsReference -eq $false -and
        $tieSummary.Json.reference.highest.reasonCode -ceq 'highest-tie' -and
        $tieSummary.Json.reference.unavailableReasonCode -ceq 'highest-tie') 'summary tied highest does not pick first'
    Check ($tieSummary.Json.focus.Count -eq 0 -and @($tieSummary.Json.configurations).Count -eq 3) 'summary empty focus invents no candidate'

    $failureAdjacent = Document $failureConfigurations $failureRecords 'F' @('F') @('B', 'F', 'C')
    $failureSummary = Invoke-Summary $failureAdjacent 'summary-failed-reference-and-adjacent'
    Check ($failureSummary.Json.analysis.mode -ceq 'compare' -and
        $failureSummary.Json.analysis.configurationCount -eq 3 -and
        $failureSummary.Json.analysis.jointPointConfigurationCount -eq 3 -and
        $failureSummary.Json.analysis.comparableConfigurationCount -eq 2 -and
        $failureSummary.Json.reference.requested -ceq 'F' -and
        $null -eq $failureSummary.Json.reference.effective -and
        $failureSummary.Json.reference.unavailableReasonCode -ceq 'explicit-reference-failed' -and
        (@($failureSummary.Json.reference.highest.configurationIds) -join ',') -ceq 'C' -and
        $failureSummary.Json.reference.highest.usedAsReference -eq $false) 'summary failed explicit reference never falls back'
    $summaryFailedConfig = Summary-Config $failureSummary.Json 'F'
    $summaryFailedRecord = @($summaryFailedConfig.evidence.records | Where-Object id -ceq 'f1')[0]
    Check ($summaryFailedConfig.evidence.joint.available -eq $true -and
        $summaryFailedConfig.evidence.joint.metricMean -ceq '100' -and
        $summaryFailedConfig.evidence.recordCounts.failed -eq 1 -and
        ($summaryFailedConfig.evidence.comparison.exclusionReasonCodes -join ',') -ceq 'failed-record' -and
        $summaryFailedConfig.evidence.comparison.eligible -eq $false) 'summary failed configuration keeps evidence but stays gated out'
    Check ($summaryFailedRecord.state -ceq 'failed' -and
        $summaryFailedRecord.stateReasonPresent -eq $true -and
        $summaryFailedRecord.usedInJointPoint -eq $false -and
        $summaryFailedRecord.metric.status -ceq 'valid' -and
        $summaryFailedRecord.metric.value -ceq '99999') 'summary failed record preserves audit values without raw reason'
    $failureFocus = Summary-Focus $failureSummary.Json 'F'
    Check ($failureFocus.status -ceq 'not-compared' -and $failureFocus.participated -eq $false -and
        ($failureFocus.reasonCodes -contains 'reference-unavailable') -and
        ($failureFocus.reasonCodes -contains 'failed-record') -and
        $null -eq $failureFocus.metricDelta) 'summary failed focus remains unpaired'
    Check ($failureSummary.Json.adjacent.pairs.Count -eq 2 -and
        $failureSummary.Json.adjacent.pairs[0].valid -eq $false -and
        ($failureSummary.Json.adjacent.pairs[0].reasonCodes -contains 'to-failed-record') -and
        $failureSummary.Json.adjacent.pairs[1].valid -eq $false -and
        ($failureSummary.Json.adjacent.pairs[1].reasonCodes -contains 'from-failed-record')) 'summary adjacent never bridges failed configuration'

    $oneSummary = Invoke-Summary $one 'summary-one-zero'
    $summaryOneConfig = Summary-Config $oneSummary.Json 'A'
    Check ($oneSummary.Json.analysis.mode -ceq 'records' -and
        $oneSummary.Json.analysis.jointPointConfigurationCount -eq 1 -and
        $oneSummary.Json.analysis.comparableConfigurationCount -eq 0 -and
        $oneSummary.Json.analysis.issues[0].code -ceq 'insufficient-joint-point-configurations' -and
        $oneSummary.Json.analysis.issues[0].count -eq 1 -and
        $null -eq $oneSummary.Json.reference.effective -and
        $oneSummary.Json.reference.highest.evaluated -eq $false -and
        $oneSummary.Json.reference.unavailableReasonCode -ceq 'analysis-records-only') 'summary one configuration stays records-only'
    Check ($summaryOneConfig.evidence.independent.metric.available -eq $true -and
        $summaryOneConfig.evidence.independent.metric.value -ceq '0' -and
        $summaryOneConfig.evidence.joint.powerMean -ceq '0' -and
        $summaryOneConfig.evidence.joint.temperatureMean -ceq '0' -and
        ($summaryOneConfig.evidence.comparison.exclusionReasonCodes -join ',') -ceq 'insufficient-comparable-configurations') 'summary keeps measured zero distinct from null'

    $ambiguousSummary = Invoke-Summary $ambiguousDoc 'summary-ambiguous-summaries'
    $ambiguousA = Summary-Config $ambiguousSummary.Json 'A'
    Check ($ambiguousSummary.Json.analysis.mode -ceq 'records' -and
        $ambiguousA.evidence.joint.available -eq $false -and
        $ambiguousA.evidence.recordCounts.summaries -eq 2 -and
        $ambiguousA.evidence.recordCounts.unusedSummaries -eq 2 -and
        ($ambiguousA.evidence.comparison.exclusionReasonCodes -contains 'ambiguous-summaries') -and
        @($ambiguousA.evidence.records | Where-Object { $_.usedInJointPoint -or @($_.usedInIndependentFields).Count -gt 0 }).Count -eq 0) 'summary multiple summaries remain ambiguous'

    $roundSummary = Invoke-Summary $rounds 'summary-round-precedence'
    $summaryRoundA = Summary-Config $roundSummary.Json 'A'
    $summaryRoundC = Summary-Config $roundSummary.Json 'C'
    $summaryRoundD = Summary-Config $roundSummary.Json 'D'
    Check ($summaryRoundA.evidence.joint.sourceType -ceq 'round' -and
        $summaryRoundA.evidence.joint.recordCount -eq 2 -and
        $summaryRoundA.evidence.joint.metricMean -ceq '110' -and
        $summaryRoundA.evidence.joint.powerMean -ceq '210' -and
        $summaryRoundA.evidence.joint.temperatureMean -ceq '60' -and
        $summaryRoundA.evidence.joint.temperatureCoverage.count -eq 1 -and
        $summaryRoundA.evidence.joint.temperatureCoverage.total -eq 2 -and
        $summaryRoundA.evidence.recordCounts.unusedSummaries -eq 1) 'summary same-round mean and partial temperature coverage'
    $ignoredRoundSummary = @($summaryRoundA.evidence.records | Where-Object id -ceq 'as')[0]
    Check ($ignoredRoundSummary.sourceType -ceq 'summary' -and
        $ignoredRoundSummary.usedInJointPoint -eq $false -and
        @($ignoredRoundSummary.usedInIndependentFields).Count -eq 0 -and
        $ignoredRoundSummary.metric.value -ceq '999') 'summary ignored summary retains typed evidence only'
    Check ($summaryRoundC.evidence.joint.available -eq $false -and
        $summaryRoundC.evidence.independent.metric.count -eq 1 -and
        $summaryRoundC.evidence.independent.power.count -eq 1 -and
        $summaryRoundC.evidence.independent.temperature.count -eq 0 -and
        ($summaryRoundC.evidence.comparison.exclusionReasonCodes -contains 'no-valid-paired-round')) 'summary never stitches rounds or backfills from summary'
    Check ($summaryRoundD.evidence.joint.sourceType -ceq 'summary' -and
        $summaryRoundD.evidence.joint.recordCount -eq 1 -and
        $null -eq $summaryRoundD.evidence.joint.temperatureMean) 'summary single source point remains explicit'
    Check ((Summary-Focus $roundSummary.Json 'B').temperatureDelta -ceq '1' -and
        (Summary-Focus $roundSummary.Json 'C').status -ceq 'not-compared' -and
        $roundSummary.Json.adjacent.orderProvided -eq $false -and
        $roundSummary.Json.adjacent.pairs.Count -eq 0) 'summary unknown order stays absent and disjoint focus unpaired'
    Assert-SummaryFocusedRationals $roundSummary.Json $rounds 'summary-round-recalc'

    $independentSummary = Invoke-Summary $independentDoc 'summary-independent-fields'
    $summaryIndependentA = Summary-Config $independentSummary.Json 'A'
    $summaryIndependentB = Summary-Config $independentSummary.Json 'B'
    Check ($summaryIndependentA.evidence.independent.metric.value -ceq '200' -and
        $summaryIndependentA.evidence.independent.power.available -eq $false -and
        $null -eq $summaryIndependentA.evidence.independent.power.value -and
        $summaryIndependentA.evidence.independent.temperature.value -ceq '55' -and
        ($summaryIndependentA.evidence.records[0].usedInIndependentFields -join ',') -ceq 'metric,temperature' -and
        $summaryIndependentA.evidence.recordCounts.completed -eq 1) 'summary preserves independent fields around missing power'
    Check ($summaryIndependentB.evidence.independent.metric.available -eq $false -and
        $summaryIndependentB.evidence.independent.power.value -ceq '80' -and
        $summaryIndependentB.evidence.independent.temperature.value -ceq '56' -and
        ($summaryIndependentB.evidence.records[0].usedInIndependentFields -join ',') -ceq 'power,temperature') 'summary preserves independent fields around missing metric'

    $temperatureSummary = Invoke-Summary $temperatureDoc 'summary-temperature-conflict'
    $temperatureFocus = Summary-Focus $temperatureSummary.Json 'B'
    Check ($temperatureSummary.Json.analysis.mode -ceq 'compare' -and
        $temperatureFocus.metricDelta -ceq '10' -and $temperatureFocus.powerDelta -ceq '-10' -and
        $null -eq $temperatureFocus.temperatureDelta -and
        $temperatureFocus.unavailableReasons.temperatureDelta -ceq 'temperature-definition-conflict' -and
        (Summary-Config $temperatureSummary.Json 'A').evidence.joint.temperatureMean -ceq '50' -and
        (Summary-Config $temperatureSummary.Json 'B').evidence.joint.temperatureMean -ceq '51') 'summary temperature conflict only suppresses temperature delta'

    $differentDoc.order = @('A', 'B')
    $differentSummary = Invoke-Summary $differentDoc 'summary-condition-conflict'
    Check ($differentSummary.Json.analysis.mode -ceq 'records' -and
        $differentSummary.Json.analysis.issues.Count -eq 1 -and
        $differentSummary.Json.analysis.issues[0].code -ceq 'condition-conflict' -and
        $differentSummary.Json.analysis.issues[0].field -ceq 'quality' -and
        $null -eq $differentSummary.Json.reference.effective -and
        $differentSummary.Json.adjacent.orderProvided -eq $true -and
        $differentSummary.Json.adjacent.pairs.Count -eq 1 -and
        $differentSummary.Json.adjacent.pairs[0].valid -eq $false -and
        ($differentSummary.Json.adjacent.pairs[0].reasonCodes -contains 'analysis-records-only') -and
        ($differentSummary.Json.adjacent.pairs[0].reasonCodes -contains 'from-core-conditions-not-comparable')) 'summary condition conflict stays records-only'
    $unknownSummary = Invoke-Summary $unknownDoc 'summary-condition-unknown'
    Check ($unknownSummary.Json.analysis.mode -ceq 'records' -and
        $unknownSummary.Json.analysis.issues[0].code -ceq 'condition-unknown' -and
        $unknownSummary.Json.analysis.issues[0].field -ceq 'workload' -and
        (Summary-Focus $unknownSummary.Json 'B').status -ceq 'not-compared' -and
        ((Summary-Focus $unknownSummary.Json 'B').reasonCodes -contains 'core-conditions-not-comparable')) 'summary unknown condition stays records-only'

    $falseRatioSummary = Invoke-Summary $falseRatio 'summary-ratio-false'
    $falseRatioFocus = Summary-Focus $falseRatioSummary.Json 'B'
    Check ($falseRatioSummary.Json.metric.ratio -eq $false -and
        $falseRatioFocus.metricDelta -ceq '8' -and $falseRatioFocus.powerDelta -ceq '19' -and
        $null -eq $falseRatioFocus.retentionPercent -and
        $falseRatioFocus.unavailableReasons.retentionPercent -ceq 'ratio-disabled' -and
        $null -ne $falseRatioFocus.powerSavingPercent) 'summary ratio false keeps deltas and suppresses retention'
    Assert-SummaryFocusedRationals $falseRatioSummary.Json $falseRatio 'summary-false-ratio-recalc'

    $zeroBase = Document @((Configuration 'A'), (Configuration 'B')) @(
        (Summary 'a' 'A' (Valid '0') (Valid '0') (Missing) '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '10') (Valid '5') (Missing) '来源B' '窗口B')
    ) 'A' @('B')
    $zeroBaseSummary = Invoke-Summary $zeroBase 'summary-zero-denominators'
    $zeroBaseFocus = Summary-Focus $zeroBaseSummary.Json 'B'
    Check ($zeroBaseFocus.metricDelta -ceq '10' -and $zeroBaseFocus.powerDelta -ceq '5' -and
        $null -eq $zeroBaseFocus.retentionPercent -and
        $zeroBaseFocus.unavailableReasons.retentionPercent -ceq 'retention-reference-not-positive' -and
        $null -eq $zeroBaseFocus.powerSavingPercent -and
        $zeroBaseFocus.unavailableReasons.powerSavingPercent -ceq 'power-saving-reference-not-positive') 'summary zero denominators do not become percentages'
    Assert-SummaryFocusedRationals $zeroBaseSummary.Json $zeroBase 'summary-zero-base-recalc'

    $negativeCandidate = Document @((Configuration 'A'), (Configuration 'B')) @(
        (Summary 'a' 'A' (Valid '10') (Valid '10') (Missing) '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '-5') (Valid '8') (Missing) '来源B' '窗口B')
    ) 'A' @('B')
    $negativeSummary = Invoke-Summary $negativeCandidate 'summary-negative-candidate'
    $negativeFocus = Summary-Focus $negativeSummary.Json 'B'
    Check ($negativeFocus.metricDelta -ceq '-15' -and $negativeFocus.powerDelta -ceq '-2' -and
        $null -eq $negativeFocus.retentionPercent -and
        $negativeFocus.unavailableReasons.retentionPercent -ceq 'retention-candidate-negative' -and
        $negativeFocus.powerSavingPercent -ceq '20') 'summary negative candidate keeps signed deltas'

    $cyclicRecords = @(
        (Round 'a1' 'A' (Valid '299') (Valid '29') (Valid '60')),
        (Round 'a2' 'A' (Valid '300') (Valid '30') (Valid '62')),
        (Round 'a3' 'A' (Valid '301') (Valid '31') (Missing)),
        (Summary 'as' 'A' (Valid '999') (Valid '999') (Valid '999') '汇总A' '窗口A'),
        (Round 'b1' 'B' (Valid '99') (Valid '19') (Valid '64')),
        (Round 'b2' 'B' (Valid '100') (Valid '20') (Valid '65')),
        (Round 'b3' 'B' (Valid '101') (Valid '21') (Valid '66')),
        (Round 'c1' 'C' (Valid '1') (Valid '10') (Missing)),
        (Round 'c2' 'C' (Valid '2') (Valid '10') (Missing)),
        (Round 'c3' 'C' (Valid '2') (Valid '10') (Missing))
    )
    $cyclicDoc = Document @((Configuration 'A'), (Configuration 'B'), (Configuration 'C')) $cyclicRecords 'A' @('B') @('A', 'B', 'C')
    $cyclicSummary = Invoke-Summary $cyclicDoc 'summary-cyclic-rational'
    $cyclicFocus = Summary-Focus $cyclicSummary.Json 'B'
    $cyclicC = Summary-Config $cyclicSummary.Json 'C'
    Check ($cyclicFocus.metricDelta -ceq '-200' -and $cyclicFocus.powerDelta -ceq '-10' -and
        $cyclicFocus.temperatureDelta -ceq '4' -and
        $cyclicFocus.retentionPercent.numerator -ceq '100' -and $cyclicFocus.retentionPercent.denominator -ceq '3' -and
        $cyclicFocus.powerSavingPercent.numerator -ceq '100' -and $cyclicFocus.powerSavingPercent.denominator -ceq '3' -and
        $cyclicC.evidence.joint.metricMean.numerator -ceq '5' -and $cyclicC.evidence.joint.metricMean.denominator -ceq '3' -and
        (Summary-Config $cyclicSummary.Json 'A').evidence.joint.temperatureCoverage.count -eq 2 -and
        (Summary-Config $cyclicSummary.Json 'A').evidence.joint.temperatureCoverage.total -eq 3 -and
        $cyclicSummary.Json.adjacent.pairs[1].metricDelta.numerator -ceq '-295' -and
        $cyclicSummary.Json.adjacent.pairs[1].metricDelta.denominator -ceq '3') 'summary repeating rationals use exact fractions'
    Assert-SummaryFocusedRationals $cyclicSummary.Json $cyclicDoc 'summary-cyclic-recalc'

    $precisionSummary = Invoke-Summary $precisionDoc 'summary-critical-decimals'
    $precisionFocusSummary = Summary-Focus $precisionSummary.Json 'B'
    Check ($precisionFocusSummary.metricDelta -ceq '-0.5' -and
        $precisionFocusSummary.retentionPercent -ceq '99.995' -and
        $precisionFocusSummary.powerDelta -ceq '-0.005' -and
        $precisionFocusSummary.powerSavingPercent -ceq '0.005') 'summary critical decimals stay exact strings'
    Assert-SummaryFocusedRationals $precisionSummary.Json $precisionDoc 'summary-precision-recalc'

    $extremeDoc = Document @((Configuration 'A'), (Configuration 'B')) @(
        (Summary 'a' 'A' (Valid '999999999999.999999999') (Valid '999999999999.999999999') (Missing) '来源A' '窗口A'),
        (Summary 'b' 'B' (Valid '0.000000001') (Valid '0.000000001') (Missing) '来源B' '窗口B')
    ) 'A' @('B')
    $extremeSummary = Invoke-Summary $extremeDoc 'summary-extreme-rational'
    $extremeFocus = Summary-Focus $extremeSummary.Json 'B'
    Check ($extremeFocus.metricDelta -is [string] -and
        $extremeFocus.retentionPercent -isnot [string] -and
        $extremeFocus.powerSavingPercent -isnot [string] -and
        $extremeFocus.retentionPercent.approximate -cne '0' -and
        $extremeFocus.powerSavingPercent.approximate -cne '100') 'summary extremes retain exact fractions and honest approximations'
    Assert-SummaryRejected $extremeSummary.Input @('-Path', $extremeSummary.Input, '-SummaryOnly') 'summary-simulation-mismatch' 'private sentinel|secret123'
    Assert-SummaryFocusedRationals $extremeSummary.Json $extremeDoc 'summary-extreme-recalc'

    $privateXmlDoc = $xmlDoc
    $privateXmlDoc.source = 'private sentinel'
    $privateXmlDoc.configurations[0].label = '中文配置 <&>'
    $privateXmlDoc.configurations[0].conditions.device = 'private sentinel'
    $privateXmlDoc.records[0].reason = 'secret123'
    $privateXmlDoc.records[0].window = 'secret123'
    $specialSummary = Invoke-Summary $privateXmlDoc 'summary-special-private' -ExplicitTrue
    Check ($specialSummary.Json.metric.label -ceq '</text><script>alert(1)</script> & 1% Low' -and
        $specialSummary.Json.metric.unit -ceq '次/秒' -and
        $specialSummary.Json.configurations[0].label -ceq '中文配置 <&>' -and
        $specialSummary.Raw -notmatch 'private sentinel|secret123|\[来源' -and
        $specialSummary.Raw -cmatch '<script>|\\u003cscript\\u003e') 'summary special characters are JSON-safe and privacy filtered'

    $invalidSummaryJson = Next-Path 'json'
    [IO.File]::WriteAllText($invalidSummaryJson, '{"source":"private sentinel",', [Text.UTF8Encoding]::new($false))
    $oversizeSummaryJson = Next-Path 'json'
    [IO.File]::WriteAllText($oversizeSummaryJson, ('{"private sentinel":"secret123"}' + ('x' * 1048576)), [Text.UTF8Encoding]::new($false))
    $wrongExtSummary = Next-Path 'txt'
    [IO.File]::WriteAllText($wrongExtSummary, '{}', [Text.UTF8Encoding]::new($false))
    Assert-SummaryRejected $wrongExtSummary @('-Path', $wrongExtSummary, '-SummaryOnly') 'summary-wrong-extension'
    Assert-SummaryRejected $specialSummary.Input @('-Path', $specialSummary.Input, '-OutputPath', (Next-Path 'svg'), '-SummaryOnly') 'summary-output-conflict'
    Assert-SummaryRejected $specialSummary.Input @('-Path', $specialSummary.Input, '-Layout', 'Desktop', '-SummaryOnly') 'summary-default-layout-conflict'
    Assert-SummaryRejected '' @('-SummaryOnly') 'summary-missing-path'
    Assert-SummaryRejected $invalidSummaryJson @('-Path', $invalidSummaryJson, '-SummaryOnly', '-Simulated') 'summary-invalid-json'
    Assert-SummaryRejected $oversizeSummaryJson @('-Path', $oversizeSummaryJson, '-SummaryOnly', '-Simulated') 'summary-oversize-input'

    $summaryFalseOutput = Join-Path $tempRoot 'summary-false.svg'
    $safeRenderer = $renderer.Replace("'", "''"); $safeSpecialInput = $specialSummary.Input.Replace("'", "''"); $safeFalseOutput = $summaryFalseOutput.Replace("'", "''")
    $falseSwitchToken = [string][char]58 + [string][char]36 + 'false'
    $falseSummaryRun = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeSpecialInput' -OutputPath '$safeFalseOutput' -Layout Mobile -SummaryOnly$falseSwitchToken -Simulated"
    Check ($falseSummaryRun.Code -eq 0 -and $falseSummaryRun.Stdout.Count -eq 0 -and !$falseSummaryRun.Stderr.Trim() -and
        (Test-Path -LiteralPath $summaryFalseOutput -PathType Leaf)) 'summary explicit false preserves SVG mode'
    $expectedFalseSvg = Join-Path $tempRoot 'summary-false-expected.svg'
    $regularRun = Invoke-Renderer $specialSummary.Input $expectedFalseSvg 'Mobile' $true
    Check ($regularRun.Code -eq 0 -and
        (Get-FileHash -LiteralPath $summaryFalseOutput).Hash -ceq (Get-FileHash -LiteralPath $expectedFalseSvg).Hash) 'summary false output matches default renderer'
    $falseMissingRun = Invoke-RendererCommand "& '$safeRenderer' -Path '$safeSpecialInput' -SummaryOnly$falseSwitchToken -Simulated"
    Check ($falseMissingRun.Code -ne 0 -and $falseMissingRun.Stdout.Count -eq 0 -and
        $falseMissingRun.Stderr.Trim() -ceq 'Performance and cost rejected. Check local paths, prepared input and layout.') 'summary false keeps SVG rejection protocol'

    # Duplicate IDs/reference/order/focus and a missing explicit reference reject
    # without creating a partial SVG.
    $duplicateConfigurations = @((Configuration 'A'), (Configuration 'A'), (Configuration 'B'))
    $rejectDocs = @(
        (Document $duplicateConfigurations @((Summary 'a' 'A' (Valid '1') (Valid '1') (Missing) 's' 'w')) ),
        (Document @((Configuration 'A')) @((Summary 'a' 'A' (Valid '1') (Valid '1') (Missing) 's' 'w')) 'absent'),
        (Document @((Configuration 'A'), (Configuration 'B')) @((Summary 'a' 'A' (Valid '1') (Valid '1') (Missing) 's' 'w')) 'A' @() @('A','A')),
        (Document @((Configuration 'A'), (Configuration 'B')) @((Summary 'a' 'A' (Valid '1') (Valid '1') (Missing) 's' 'w')) 'A' @('B','B'))
    )
    foreach ($rejectDoc in $rejectDocs) {
        $inputPath = Next-Path 'json'; $outputPath = Next-Path 'svg'
        Write-Document $rejectDoc $inputPath
        $result = Invoke-Renderer $inputPath $outputPath 'Desktop' $true
        Check ($result.Code -eq 2 -and !(Test-Path -LiteralPath $outputPath)) 'invalid mapping rejected without partial SVG'
        Check ($result.Stderr.Trim() -ceq 'Performance and cost rejected. Check local paths, prepared input and layout.') 'fixed rejection message'
        Check ([string]::IsNullOrEmpty($result.Stdout)) 'rejection stdout'
        Check ($result.Stderr -notmatch [regex]::Escape($tempRoot)) 'rejection leaked a path'
    }

    # Malformed numbers and an unknown/missing numeric unit fail before output.
    $badNumeric = Document @((Configuration 'A')) @(
        (Summary 'a' 'A' (Valid '1e3') (Valid '10') (Missing) '来源A' '窗口A')
    ) 'A'
    $badInput = Next-Path 'json'; $badOutput = Next-Path 'svg'
    Write-Document $badNumeric $badInput
    $badResult = Invoke-Renderer $badInput $badOutput 'Desktop' $true
    Check ($badResult.Code -eq 2 -and !(Test-Path -LiteralPath $badOutput)) 'invalid numeric rejected'
    $unknownNumericDoc = Document @((Configuration 'A')) @(
        (Summary 'a' 'A' (Valid '1') (Valid '10') (Missing) '来源A' '窗口A')
    ) 'A' @() $null '得分' ''
    $unknownInput = Next-Path 'json'; $unknownOutput = Next-Path 'svg'
    Write-Document $unknownNumericDoc $unknownInput
    $unknownResult = Invoke-Renderer $unknownInput $unknownOutput 'Desktop' $true
    Check ($unknownResult.Code -eq 2 -and !(Test-Path -LiteralPath $unknownOutput)) 'unknown metric unit rejected rather than inferred'

    # Existing output is not overwritten; deterministic replay is byte-equal;
    # failure leaves no sibling residue.
    $stableOne = Render $basic
    $stableTwo = Render $basic
    Check ((Get-FileHash -LiteralPath $stableOne.Output).Hash -ceq (Get-FileHash -LiteralPath $stableTwo.Output).Hash) 'deterministic replay'
    $beforeHash = (Get-FileHash -LiteralPath $stableOne.Output).Hash
    $overwrite = Invoke-Renderer $stableOne.Input $stableOne.Output 'Desktop' $true
    Check ($overwrite.Code -eq 2 -and (Get-FileHash -LiteralPath $stableOne.Output).Hash -ceq $beforeHash) 'no overwrite'
    $beforeFiles = @(Get-ChildItem -LiteralPath $tempRoot -File).Count
    $failPath = Next-Path 'svg'
    $failureResult = Invoke-Renderer $badInput $failPath 'Desktop' $true
    Check ($failureResult.Code -eq 2 -and !(Test-Path -LiteralPath $failPath)) 'failure no partial'
    Check (@(Get-ChildItem -LiteralPath $tempRoot -File).Count -eq $beforeFiles) 'failure no residue'

    # Local path checks: UNC is rejected before use, and a local junction in the
    # input chain is detected. Cleanup removes only the junction link.
    $uncInput = '\\127.0.0.1\never-access\input.json'
    $uncResult = Invoke-Renderer $uncInput (Next-Path 'svg') 'Desktop' $true
    Check ($uncResult.Code -eq 2) 'UNC input rejected'
    $junction = Join-Path $tempRoot 'junction'
    $junctionTarget = Join-Path $tempRoot 'real-input'
    New-Item -ItemType Directory -Path $junctionTarget | Out-Null
    $realInput = Join-Path $junctionTarget 'input.json'
    Write-Document $basic $realInput
    $junctionCreated = $false
    try {
        New-Item -ItemType Junction -Path $junction -Target $junctionTarget -ErrorAction Stop | Out-Null
        $junctionCreated = $true
    }
    catch {
        if ($junctionCreated) { throw }
        Write-Host 'SKIP junction creation is not permitted in this session.'
    }
    if ($junctionCreated) {
        try {
            $junctionResult = Invoke-Renderer (Join-Path $junction 'input.json') (Next-Path 'svg') 'Desktop' $true
            Check ($junctionResult.Code -eq 2) 'junction input rejected'
        }
        finally { [IO.Directory]::Delete($junction, $false) }
    }

    # Source binding and XML/static guarantees.
    $two = Render $basic
    $expectedDigest = (Get-FileHash -Algorithm SHA256 -LiteralPath $two.Input).Hash.ToLowerInvariant()
    Check ((Get-Svg $two.Output).DocumentElement.GetAttribute('data-source-sha256') -ceq $expectedDigest) 'input SHA-256 binding'
    Assert-Static (Get-Svg $two.Output) 1200

    Write-Host 'PASS performance-cost'
}
finally {
    if (Test-Path -LiteralPath $tempRoot) {
        if ($env:PCHW_KEEP_TEST_ARTIFACTS -eq '1') {
            Write-Host "Kept performance-cost test artifacts at $tempRoot"
        }
        else { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
    }
}
