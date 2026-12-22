#Requires -Version 5.1
[CmdletBinding()]
param([string]$RendererPath = '')
$ErrorActionPreference = 'Stop'
$engine = (Get-Process -Id $PID).Path
if ([string]::IsNullOrWhiteSpace($RendererPath)) {
    $RendererPath = Join-Path $PSScriptRoot '../scripts/render-vf-comparison.ps1'
}
$renderer = (Resolve-Path -LiteralPath $RendererPath).Path
$dir = Join-Path ([IO.Path]::GetTempPath()) ("private sentinel " + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $dir
$src = Join-Path $dir 'hidden input.csv'
$nodes = Join-Path $dir 'hidden nodes.csv'
$dest = Join-Path $dir 'hidden output.svg'
$head = 'profile,window,second,mV,core_MHz,core_C'
$fixture = @(
    $head
    'B,1,0,950,2700,50'
    'B,1,1,975,2900,52'
    'B,1,2,1000,3000,54'
    'B,1,3,1000.0,2970,56'
    'B,1,4,1050,3100,58'
    'B,2,9,950,2700,'
    'B,2,10,975,2900.001,60'
    'B,2,11,1000,2955,62'
) -join "`n"
function Check([bool]$Ok,[string]$Case) { if (!$Ok) { throw "FAIL $Case" } }
function Run-Case([string]$Text,[string[]]$Options,[int]$Code=0) {
    [IO.File]::WriteAllText($src,$Text,[Text.UTF8Encoding]::new($false))
    # Avoid the Windows PowerShell native error wrapper. Compare OS pipe bytes
    # before PowerShell can add a caller position, path or NativeCommandError.
    $arguments = @('-NoProfile','-NonInteractive','-File',$renderer,'-Path',$src,'-OutputPath',$dest) + $Options
    . (Join-Path $PSScriptRoot '..\scripts\pcwb-process-lifecycle.ps1')
    $managed = Invoke-PcwbManagedProcess -FilePath $engine -Arguments $arguments -WorkingDirectory (Get-Location).ProviderPath -TimeoutMilliseconds 60000 -CleanupTimeoutMilliseconds 8000
    Check ($managed.CleanupStatus -ne 'failed') 'cleanup'
    if ($managed.TimedOut) { throw 'V/F test timed out' }
    $stdout = [Text.Encoding]::UTF8.GetBytes(([string]$managed.Stdout))
    $stderr = [Text.Encoding]::UTF8.GetBytes(([string]$managed.Stderr))
    Check ($managed.ExitCode -eq $Code -and $stdout.Length -eq 0) 'exit/stdout'
    if ($Code) {
        $expected = 'V/F rejected. Check local paths, records, workload and layout.' + [Environment]::NewLine
        $bytes = [Text.Encoding]::ASCII.GetBytes($expected)
        Check ([Convert]::ToBase64String($stderr).Equals([Convert]::ToBase64String($bytes))) 'private refusal'
        return
    }
    Check ($stderr.Length -eq 0) 'unexpected diagnostics'
    $body = [IO.File]::ReadAllText($dest)
    Check ($body -notmatch 'sentinel|hidden|[A-Za-z]:\\|NaN|Infinity') 'private SVG'
    Check ($body.Contains((Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash.ToLowerInvariant())) 'source hash'
    return [xml]$body
}
$nl = [Environment]::NewLine
function Get-SummaryTreeSnapshot {
    return @(Get-ChildItem -LiteralPath $dir -Force -Recurse |
        Sort-Object FullName | ForEach-Object {
            $relative = $_.FullName.Substring($dir.Length + 1).Replace('\', '/')
            if ($_.PSIsContainer) { "D|$relative" }
            else { "F|$relative|$($_.Length)|$((Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash.ToLowerInvariant())" }
        })
}
function Invoke-ManagedSummary([string[]]$Arguments,[switch]$Command) {
    $before = Get-SummaryTreeSnapshot
    . (Join-Path $PSScriptRoot '..\scripts\pcwb-process-lifecycle.ps1')
    $prefix = if ($Command) {
        @('-NoProfile','-NonInteractive','-Command')
    } else {
        @('-NoProfile','-NonInteractive','-File',$renderer)
    }
    $managed = Invoke-PcwbManagedProcess -FilePath $engine -Arguments ($prefix+$Arguments) -WorkingDirectory (Get-Location).ProviderPath -TimeoutMilliseconds 120000 -CleanupTimeoutMilliseconds 10000
    $after = Get-SummaryTreeSnapshot
    $raw = [string]$managed.Stdout
    $ends = $raw.EndsWith([string][char]13+[string][char]10) -or
        $raw.EndsWith([string][char]10) -or $raw.EndsWith([string][char]13)
    $text = $raw.TrimEnd([char[]]@(13,10))
    $lines = if ($text.Length) { @([regex]::Split($text,'\r?\n')) } else { @() }
    return [pscustomobject]@{
        Code = [int]$managed.ExitCode
        Stdout = @($lines)
        RawStdout = $text
        EndsWithNewline = $ends
        Stderr = [string]$managed.Stderr
        TimedOut = [bool]$managed.TimedOut
        CleanupStatus = [string]$managed.CleanupStatus
        TreeEqual = (($before -join ([string][char]10)) -ceq ($after -join ([string][char]10)))
    }
}
function Write-SummaryFixture([string]$Name,[string]$Runtime,[AllowNull()][string]$Nodes=$null) {
    $folder = Join-Path $dir 'summary'
    if (!(Test-Path -LiteralPath $folder)) { [void](New-Item -ItemType Directory -Path $folder) }
    $runtimePath = Join-Path $folder ("$Name-runtime.csv")
    [IO.File]::WriteAllText($runtimePath,$Runtime,[Text.UTF8Encoding]::new($false))
    $nodesPath = $null
    if (![string]::IsNullOrEmpty($Nodes)) {
        $nodesPath = Join-Path $folder ("$Name-nodes.csv")
        [IO.File]::WriteAllText($nodesPath,$Nodes,[Text.UTF8Encoding]::new($false))
    }
    return [pscustomobject]@{Path=$runtimePath;NodesPath=$nodesPath}
}
function Test-ExactDecimal([decimal]$Value) {
    if ($Value -eq 0) { return '0' }
    return $Value.ToString('0.############################',[Globalization.CultureInfo]::InvariantCulture)
}
function Assert-DecimalString($Value,[string]$Case) {
    Check ($Value -is [string] -and $Value -cne '-0' -and
        $Value -cmatch '\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?\z') "$Case decimal string '$Value'"
    $parsed = [decimal]0
    Check ([decimal]::TryParse($Value,[Globalization.NumberStyles]::Number,
        [Globalization.CultureInfo]::InvariantCulture,[ref]$parsed)) "$Case decimal parse '$Value'"
}
function Get-SummaryVoltage($Summary,[string]$VoltageMv) {
    $matchesHere = @($Summary.voltages | Where-Object { $_.voltageMv -ceq $VoltageMv })
    Check ($matchesHere.Count -eq 1) "summary voltage $VoltageMv"
    return $matchesHere[0]
}
function Get-SummaryNode($Summary,[string]$VoltageMv) {
    $matchesHere = @($Summary.settings.nodes | Where-Object { $_.voltageMv -ceq $VoltageMv })
    Check ($matchesHere.Count -eq 1) "summary setting node $VoltageMv"
    return $matchesHere[0]
}
function Assert-VfSummaryShape($Summary,[string]$Name,[string]$Raw) {
    Check ($Summary.summaryVersion -ceq '1.0' -and $Summary.kind -ceq 'vf-comparison-summary' -and
        $Summary.inputSchemaVersion -ceq 'vf-v1') "$Name identity"
    Check (($Summary.PSObject.Properties.Name -join ',') -ceq
        'summaryVersion,kind,inputSchemaVersion,declarations,conventions,units,analysis,windows,voltages,focus,settings,distribution,limitations') "$Name top fields"
    $decl = $Summary.declarations
    Check (($decl.PSObject.Properties.Name -join ',') -ceq
        'simulated,matchedWorkloadDeclared,settingsProvided,distributionRequested') "$Name declarations fields"
    Check ($decl.matchedWorkloadDeclared -eq $true) "$Name matched declaration"
    $conv = $Summary.conventions
    Check (($conv.PSObject.Properties.Name -join ',') -ceq
        'sampleShare,medianDelta,observedSettingDeviation' -and
        ($conv.sampleShare.PSObject.Properties.Name -join ',') -ceq
        'formula,unit,isDurationShare' -and
        $conv.sampleShare.formula -ceq 'windowVoltageSampleCount / windows[].sampleCount' -and
        $conv.sampleShare.unit -ceq 'fraction' -and $conv.sampleShare.isDurationShare -eq $false -and
        $conv.medianDelta -ceq 'lateMedianMHz - earlyMedianMHz' -and
        $conv.observedSettingDeviation -ceq 'observedMedianMHz - bSettingMHz') "$Name conventions"
    Check (($Summary.units.PSObject.Properties.Name -join ',') -ceq
        'voltage,coreClock,temperature,observedSettingDeviation' -and
        $Summary.units.voltage -ceq 'mV' -and $Summary.units.coreClock -ceq 'MHz' -and
        $Summary.units.temperature -ceq '°C' -and
        $Summary.units.observedSettingDeviation -ceq 'MHz') "$Name units"
    $a = $Summary.analysis
    Check (($a.PSObject.Properties.Name -join ',') -ceq
        'runtimeProfile,windowCount,sampleCount,distinctRuntimeVoltageCount,commonVoltageCount,earlyOnlyVoltageCount,lateOnlyVoltageCount,settingNodeCount,focusSelection,voltageRowLimit,distributionEntryLimit,distributionEntryCount,distributionCombinationCount') "$Name analysis fields"
    Check ($a.runtimeProfile -ceq 'B' -and $a.windowCount -eq 2 -and
        $a.voltageRowLimit -eq 8192 -and $a.distributionEntryLimit -eq 32768) "$Name analysis constants"
    Check (($a.focusSelection.PSObject.Properties.Name -join ',') -ceq
        'method,tieBreak,voltageIndex,voltageMv,unavailableReason' -and
        $a.focusSelection.method -ceq 'highest-combined-sample-count-among-common-exact-voltage' -and
        $a.focusSelection.tieBreak -ceq 'lower-voltage') "$Name focus selection fields"
    $windows = @($Summary.windows)
    Check ($windows.Count -eq 2) "$Name window count"
    for ($k=0; $k -lt 2; $k++) {
        $w = $windows[$k]
        Check (($w.PSObject.Properties.Name -join ',') -ceq
            'window,role,firstObservedSecond,lastObservedSecond,sampleCount,distinctVoltageCount,temperature') "$Name window $k fields"
        Check ($w.window -eq ($k+1) -and $w.role -ceq @('early','late')[$k] -and
            $w.firstObservedSecond -ge 0 -and $w.lastObservedSecond -le 9999999 -and
            $w.firstObservedSecond -le $w.lastObservedSecond -and $w.sampleCount -gt 0) "$Name window $k values"
        $temp = $w.temperature
        Check (($temp.PSObject.Properties.Name -join ',') -ceq
            'observedCount,missingCount,completeness,meanC,unavailableReason') "$Name window $k temperature fields"
        Check ($temp.observedCount -ge 0 -and $temp.missingCount -ge 0 -and
            ($temp.observedCount+$temp.missingCount) -eq $w.sampleCount) "$Name window $k temperature counts"
        if ($temp.completeness -ceq 'complete') {
            Check ($temp.observedCount -eq $w.sampleCount -and $temp.missingCount -eq 0 -and
                $null -ne $temp.meanC -and $null -eq $temp.unavailableReason) "$Name window $k complete temperature"
            Assert-DecimalString $temp.meanC "$Name window $k mean temperature"
        } elseif ($temp.completeness -ceq 'partial') {
            Check ($temp.observedCount -gt 0 -and $temp.missingCount -gt 0 -and
                $null -eq $temp.meanC -and $temp.unavailableReason -ceq 'incomplete-temperature-series') "$Name window $k partial temperature"
        } elseif ($temp.completeness -ceq 'missing') {
            Check ($temp.observedCount -eq 0 -and $temp.missingCount -eq $w.sampleCount -and
                $null -eq $temp.meanC -and $temp.unavailableReason -ceq 'no-temperature-observations') "$Name window $k missing temperature"
        } else { Check $false "$Name window $k temperature completeness" }
    }
    Check ($windows[0].lastObservedSecond -lt $windows[1].firstObservedSecond) "$Name global time order"
    Check (($windows[0].sampleCount+$windows[1].sampleCount) -eq $a.sampleCount) "$Name total samples"
    $volts = @($Summary.voltages)
    Check ($volts.Count -eq $a.distinctRuntimeVoltageCount -and $volts.Count -gt 0) "$Name voltage count"
    $commonCount = 0
    $earlyOnlyCount = 0
    $lateOnlyCount = 0
    $earlyCountSum = 0
    $lateCountSum = 0
    $earlyVoltageDistinct = 0
    $lateVoltageDistinct = 0
    $bestCombined = 0
    $expectedFocusIndex = $null
    $previousVoltage = $null
    for ($j=0; $j -lt $volts.Count; $j++) {
        $v = $volts[$j]
        Check (($v.PSObject.Properties.Name -join ',') -ceq
            'voltageMv,earlyCount,earlySampleShare,earlyMedianMHz,lateCount,lateSampleShare,lateMedianMHz,common,medianDeltaAvailable,medianDeltaMHz,unavailableReason') "$Name voltage $j fields"
        Assert-DecimalString $v.voltageMv "$Name voltage $j"
        $voltageDecimal = [decimal]::Parse($v.voltageMv,[Globalization.CultureInfo]::InvariantCulture)
        Check ($voltageDecimal -gt 0 -and ($null -eq $previousVoltage -or $voltageDecimal -gt $previousVoltage)) "$Name voltage order"
        $previousVoltage = $voltageDecimal
        Check ($v.earlyCount -ge 0 -and $v.lateCount -ge 0 -and
            ($v.earlyCount+$v.lateCount) -gt 0) "$Name voltage $j counts"
        Assert-DecimalString $v.earlySampleShare "$Name early share $j"
        Assert-DecimalString $v.lateSampleShare "$Name late share $j"
        Check ($v.earlySampleShare -ceq (Test-ExactDecimal ([decimal]$v.earlyCount/[decimal]$windows[0].sampleCount)) -and
            $v.lateSampleShare -ceq (Test-ExactDecimal ([decimal]$v.lateCount/[decimal]$windows[1].sampleCount))) "$Name share denominators $j"
        if ($v.earlyCount -gt 0) {
            $earlyVoltageDistinct++
            Assert-DecimalString $v.earlyMedianMHz "$Name early median $j"
        } else { Check ($null -eq $v.earlyMedianMHz) "$Name missing early median $j" }
        if ($v.lateCount -gt 0) {
            $lateVoltageDistinct++
            Assert-DecimalString $v.lateMedianMHz "$Name late median $j"
        } else { Check ($null -eq $v.lateMedianMHz) "$Name missing late median $j" }
        $expectedCommon = ($v.earlyCount -gt 0 -and $v.lateCount -gt 0)
        Check ($v.common -eq $expectedCommon -and $v.medianDeltaAvailable -eq $expectedCommon) "$Name common state $j"
        if ($expectedCommon) {
            $commonCount++
            Assert-DecimalString $v.medianDeltaMHz "$Name median delta $j"
            $expectedDelta = [decimal]::Parse($v.lateMedianMHz,[Globalization.CultureInfo]::InvariantCulture) -
                [decimal]::Parse($v.earlyMedianMHz,[Globalization.CultureInfo]::InvariantCulture)
            Check ($v.medianDeltaMHz -ceq (Test-ExactDecimal $expectedDelta) -and
                $null -eq $v.unavailableReason) "$Name median delta formula $j"
            $combined = [int]$v.earlyCount+[int]$v.lateCount
            if ($combined -gt $bestCombined) { $bestCombined = $combined; $expectedFocusIndex = $j+1 }
        } elseif ($v.earlyCount -eq 0) {
            $lateOnlyCount++
            Check ($null -eq $v.medianDeltaMHz -and $v.unavailableReason -ceq 'missing-early-observation') "$Name early-only $j"
        } else {
            $earlyOnlyCount++
            Check ($null -eq $v.medianDeltaMHz -and $v.unavailableReason -ceq 'missing-late-observation') "$Name late-only $j"
        }
        $earlyCountSum += [int]$v.earlyCount
        $lateCountSum += [int]$v.lateCount
    }
    Check ($earlyCountSum -eq $windows[0].sampleCount -and $lateCountSum -eq $windows[1].sampleCount) "$Name voltage count sums"
    Check ($windows[0].distinctVoltageCount -eq $earlyVoltageDistinct -and
        $windows[1].distinctVoltageCount -eq $lateVoltageDistinct) "$Name distinct voltage counts"
    Check ($a.commonVoltageCount -eq $commonCount -and $a.earlyOnlyVoltageCount -eq $earlyOnlyCount -and
        $a.lateOnlyVoltageCount -eq $lateOnlyCount) "$Name voltage topology counts"
    if ($null -eq $expectedFocusIndex) {
        Check ($null -eq $Summary.focus -and $null -eq $a.focusSelection.voltageIndex -and
            $null -eq $a.focusSelection.voltageMv -and
            $a.focusSelection.unavailableReason -ceq 'no-common-voltage') "$Name no focus"
    } else {
        $expectedFocus = $volts[$expectedFocusIndex-1]
        Check ($a.focusSelection.voltageIndex -eq $expectedFocusIndex -and
            $a.focusSelection.voltageMv -ceq $expectedFocus.voltageMv -and
            $null -eq $a.focusSelection.unavailableReason -and $null -ne $Summary.focus) "$Name focus selection"
        $f = $Summary.focus
        Check (($f.PSObject.Properties.Name -join ',') -ceq
            'voltageIndex,voltageMv,selectionMethod,tieBreak,combinedSampleCount,earlyCount,earlySampleShare,earlyMedianMHz,lateCount,lateSampleShare,lateMedianMHz,lateMinusEarlyMedianMHz,exactSettingNodeAvailable,settingNodeIndex') "$Name focus fields"
        Check ($f.voltageIndex -eq $expectedFocusIndex -and $f.voltageMv -ceq $expectedFocus.voltageMv -and
            $f.selectionMethod -ceq 'highest-combined-sample-count-among-common-exact-voltage' -and
            $f.tieBreak -ceq 'lower-voltage' -and
            $f.combinedSampleCount -eq ($expectedFocus.earlyCount+$expectedFocus.lateCount) -and
            $f.earlyCount -eq $expectedFocus.earlyCount -and
            $f.earlySampleShare -ceq $expectedFocus.earlySampleShare -and
            $f.earlyMedianMHz -ceq $expectedFocus.earlyMedianMHz -and
            $f.lateCount -eq $expectedFocus.lateCount -and
            $f.lateSampleShare -ceq $expectedFocus.lateSampleShare -and
            $f.lateMedianMHz -ceq $expectedFocus.lateMedianMHz -and
            $f.lateMinusEarlyMedianMHz -ceq $expectedFocus.medianDeltaMHz) "$Name focus values"
    }
    $settings = $Summary.settings
    Check (($settings.PSObject.Properties.Name -join ',') -ceq 'provided,unavailableReason,nodes') "$Name settings fields"
    Check ($settings.provided -eq $decl.settingsProvided) "$Name settings declaration"
    $nodes = @($settings.nodes)
    $matchingFocusNode = $null
    if (!$settings.provided) {
        Check ($settings.unavailableReason -ceq 'nodes-not-provided' -and $nodes.Count -eq 0 -and
            $a.settingNodeCount -eq 0) "$Name absent settings"
    } else {
        Check ($null -eq $settings.unavailableReason -and $nodes.Count -eq $a.settingNodeCount -and
            $nodes.Count -ge 2) "$Name present settings"
        $previousSettingVoltage = $null
        for ($j=0; $j -lt $nodes.Count; $j++) {
            $node = $nodes[$j]
            Check (($node.PSObject.Properties.Name -join ',') -ceq
                'order,voltageMv,aSettingMHz,bSettingMHz,settingDeltaMHz,exactRuntimeVoltage,earlyObservedMedianMHz,lateObservedMedianMHz,earlyObservedMedianMinusBSettingMHz,lateObservedMedianMinusBSettingMHz,unavailableReason') "$Name setting node $j fields"
            Assert-DecimalString $node.voltageMv "$Name setting voltage $j"
            Assert-DecimalString $node.aSettingMHz "$Name setting A $j"
            Assert-DecimalString $node.bSettingMHz "$Name setting B $j"
            Assert-DecimalString $node.settingDeltaMHz "$Name setting delta $j"
            $voltageDec = [decimal]::Parse($node.voltageMv,[Globalization.CultureInfo]::InvariantCulture)
            Check ($node.order -eq ($j+1) -and
                ($null -eq $previousSettingVoltage -or $voltageDec -gt $previousSettingVoltage)) "$Name setting order $j"
            $previousSettingVoltage = $voltageDec
            $aDec = [decimal]::Parse($node.aSettingMHz,[Globalization.CultureInfo]::InvariantCulture)
            $bDec = [decimal]::Parse($node.bSettingMHz,[Globalization.CultureInfo]::InvariantCulture)
            Check ($node.settingDeltaMHz -ceq (Test-ExactDecimal ($bDec-$aDec))) "$Name setting delta formula $j"
            $runtimeRow = @($volts | Where-Object { $_.voltageMv -ceq $node.voltageMv })
            $exactRuntime = $runtimeRow.Count -eq 1
            Check ($node.exactRuntimeVoltage -eq $exactRuntime) "$Name setting exact runtime $j"
            $earlyAvailable = $exactRuntime -and $runtimeRow[0].earlyCount -gt 0
            $lateAvailable = $exactRuntime -and $runtimeRow[0].lateCount -gt 0
            if (!$exactRuntime) {
                Check ($null -eq $node.earlyObservedMedianMHz -and $null -eq $node.lateObservedMedianMHz -and
                    $null -eq $node.earlyObservedMedianMinusBSettingMHz -and
                    $null -eq $node.lateObservedMedianMinusBSettingMHz -and
                    $node.unavailableReason -ceq 'no-exact-runtime-voltage') "$Name setting no runtime $j"
            } else {
                Check ($node.earlyObservedMedianMHz -ceq $(if ($earlyAvailable) { $runtimeRow[0].earlyMedianMHz } else { $null }) -and
                    $node.lateObservedMedianMHz -ceq $(if ($lateAvailable) { $runtimeRow[0].lateMedianMHz } else { $null })) "$Name setting observed median $j"
                if ($earlyAvailable) {
                    $expected = [decimal]::Parse($node.earlyObservedMedianMHz,[Globalization.CultureInfo]::InvariantCulture)-$bDec
                    Check ($node.earlyObservedMedianMinusBSettingMHz -ceq (Test-ExactDecimal $expected)) "$Name early setting deviation $j"
                } else { Check ($null -eq $node.earlyObservedMedianMinusBSettingMHz) "$Name early setting deviation null $j" }
                if ($lateAvailable) {
                    $expected = [decimal]::Parse($node.lateObservedMedianMHz,[Globalization.CultureInfo]::InvariantCulture)-$bDec
                    Check ($node.lateObservedMedianMinusBSettingMHz -ceq (Test-ExactDecimal $expected)) "$Name late setting deviation $j"
                } else { Check ($null -eq $node.lateObservedMedianMinusBSettingMHz) "$Name late setting deviation null $j" }
                $expectedReason = if (!$earlyAvailable) { 'early-observation-unavailable' } elseif (!$lateAvailable) { 'late-observation-unavailable' } else { $null }
                Check ($node.unavailableReason -ceq $expectedReason) "$Name setting unavailable reason $j"
            }
            if ($null -ne $Summary.focus -and $node.voltageMv -ceq $Summary.focus.voltageMv) { $matchingFocusNode = $node }
        }
    }
    if ($null -ne $Summary.focus) {
        Check ($Summary.focus.exactSettingNodeAvailable -eq ($null -ne $matchingFocusNode) -and
            $Summary.focus.settingNodeIndex -eq $(if ($null -ne $matchingFocusNode) { $matchingFocusNode.order } else { $null })) "$Name focus setting match"
    }
    $dist = $Summary.distribution
    if (!$decl.distributionRequested) {
        Check ($null -eq $dist -and $null -eq $a.distributionEntryCount -and
            $null -eq $a.distributionCombinationCount) "$Name distribution absent"
    } else {
        Check ($null -ne $dist -and ($dist.PSObject.Properties.Name -join ',') -ceq
            'sparse,ordering,entryCount,combinationCount,early,late' -and
            $dist.sparse -eq $true -and
            $dist.ordering -ceq 'voltage-ascending-then-core-clock-descending') "$Name distribution fields"
        $allPairs = @{}
        $entryTotal = 0
        foreach ($part in @(@('early',$dist.early,$windows[0].sampleCount,0),@('late',$dist.late,$windows[1].sampleCount,1))) {
            $label,$side,$expectedSamples,$windowIndex = $part
            Check (($side.PSObject.Properties.Name -join ',') -ceq 'sampleCount,entries' -and
                $side.sampleCount -eq $expectedSamples) "$Name distribution $label fields"
            $entries = @($side.entries)
            $entryTotal += $entries.Count
            $sum = 0
            $byVoltage = @{}
            $seenPairs = @{}
            $prevV = $null
            $prevF = $null
            foreach ($entry in $entries) {
                Check (($entry.PSObject.Properties.Name -join ',') -ceq 'voltageMv,coreClockMHz,count') "$Name $label entry fields"
                Assert-DecimalString $entry.voltageMv "$Name $label entry voltage"
                Assert-DecimalString $entry.coreClockMHz "$Name $label entry frequency"
                Check ($entry.count -gt 0) "$Name $label entry count"
                $vDec = [decimal]::Parse($entry.voltageMv,[Globalization.CultureInfo]::InvariantCulture)
                $fDec = [decimal]::Parse($entry.coreClockMHz,[Globalization.CultureInfo]::InvariantCulture)
                $pairKey = "$($entry.voltageMv)|$($entry.coreClockMHz)"
                Check (!$seenPairs.ContainsKey($pairKey)) "$Name $label duplicate pair"
                $seenPairs[$pairKey] = $true
                $allPairs[$pairKey] = $true
                if ($null -ne $prevV) {
                    Check ($vDec -gt $prevV -or ($vDec -eq $prevV -and $fDec -lt $prevF)) "$Name $label distribution ordering"
                }
                $prevV = $vDec
                $prevF = $fDec
                $sum += [int]$entry.count
                if (!$byVoltage.ContainsKey($entry.voltageMv)) { $byVoltage[$entry.voltageMv] = 0 }
                $byVoltage[$entry.voltageMv] += [int]$entry.count
            }
            Check ($sum -eq $expectedSamples) "$Name $label distribution total"
            foreach ($v in $volts) {
                $expectedCount = if ($windowIndex -eq 0) { $v.earlyCount } else { $v.lateCount }
                $actualCount = if ($byVoltage.ContainsKey($v.voltageMv)) { $byVoltage[$v.voltageMv] } else { 0 }
                Check ($actualCount -eq $expectedCount) "$Name $label voltage distribution $($v.voltageMv)"
            }
        }
        Check ($dist.entryCount -eq $entryTotal -and $a.distributionEntryCount -eq $entryTotal -and
            $dist.combinationCount -eq $allPairs.Count -and
            $a.distributionCombinationCount -eq $allPairs.Count) "$Name distribution aggregate counts"
    }
    $expectedLimitations = @(
        'a-and-b-are-supplied-setting-nodes'
        'a-is-not-assumed-to-be-a-vendor-default'
        'both-windows-are-runtime-observations-of-profile-b'
        'matched-workload-is-a-caller-attestation'
        'observed-core-frequency-does-not-reconstruct-complete-vf-settings'
        'sample-share-is-not-duration-share'
        'missing-intervals-have-no-invented-samples'
        'common-focus-is-not-a-recommended-operating-point'
        'small-samples-and-different-sampling-cadence-limit-interpretation'
        'temperature-change-is-context-only'
        'coincident-temperature-and-frequency-change-does-not-prove-causation'
        'vf-observation-cannot-prove-performance-gain-hardware-safety-daily-stability-or-tuning-endpoint'
        'decimal-results-are-limited-by-existing-decimal-precision'
    )
    Check ((@($Summary.limitations) -join ',') -ceq ($expectedLimitations -join ',')) "$Name limitations"
    Check ($Raw.StartsWith('{') -and $Raw.EndsWith('}') -and $Raw -notmatch '[\r\n]') "$Name compact JSON"
    Check ($Raw -notmatch [regex]::Escape($dir) -and
        $Raw -notmatch 'private sentinel|hidden|NaN|Infinity|[A-Za-z]:\\\\' -and
        $Raw -notmatch '"(?:svg|layout|coordinates?|colors?|fonts?|path|runtimeSha256|nodesSha256|source|device)"\s*:') "$Name privacy whitelist"
}
function Invoke-SummaryCase([string]$Runtime,[AllowNull()][string]$Nodes,[string[]]$Extra,[string]$Name,[switch]$ExplicitTrue) {
    $fixture = Write-SummaryFixture $Name $Runtime $Nodes
    if ($ExplicitTrue) {
        $safeRenderer = $renderer.Replace("'", "''")
        $safeInput = $fixture.Path.Replace("'", "''")
        $explicit = [string][char]58 + [string][char]36 + 'true'
        $command = "& '$safeRenderer' -Path '$safeInput' -MatchedWorkload -SummaryOnly$explicit"
        if (![string]::IsNullOrEmpty($fixture.NodesPath)) {
            $safeNodes = $fixture.NodesPath.Replace("'", "''")
            $command += " -NodesPath '$safeNodes'"
        }
        foreach ($extraArg in $Extra) {
            if ($extraArg.StartsWith('-')) { $command += " $extraArg" }
        }
        $run = Invoke-ManagedSummary @($command) -Command
    } else {
        $arguments = @('-Path',$fixture.Path,'-MatchedWorkload','-SummaryOnly')
        if (![string]::IsNullOrEmpty($fixture.NodesPath)) { $arguments += @('-NodesPath',$fixture.NodesPath) }
        $arguments += $Extra
        $run = Invoke-ManagedSummary $arguments
    }
    Check (!$run.TimedOut -and $run.CleanupStatus -ne 'failed') "$Name managed process"
    Check ($run.Code -eq 0 -and $run.Stdout.Count -eq 1 -and !$run.Stderr.Trim() -and
        $run.TreeEqual -and $run.EndsWithNewline) "$Name summary run code=$($run.Code) stdout=$($run.Stdout.Count) stderr=$($run.Stderr.Trim()) tree=$($run.TreeEqual) newline=$($run.EndsWithNewline)"
    $raw = [string]$run.Stdout[0]
    $parsed = $raw | ConvertFrom-Json
    Assert-VfSummaryShape $parsed $Name $raw
    return [pscustomobject]@{
        Input=$fixture.Path;NodesInput=$fixture.NodesPath;Raw=$raw;Json=$parsed
        Bytes=[Text.Encoding]::UTF8.GetByteCount($raw)+[Environment]::NewLine.Length
    }
}
function Assert-SummaryRejected([string[]]$Arguments,[string]$Name,[string]$SecretPattern='private sentinel|hidden|secret123') {
    $run = Invoke-ManagedSummary $Arguments
    Check (!$run.TimedOut -and $run.CleanupStatus -ne 'failed') "$Name managed process"
    Check ($run.Code -eq 2 -and $run.Stdout.Count -eq 0 -and $run.TreeEqual) "$Name summary rejection code=$($run.Code) stdout=$($run.Stdout.Count) tree=$($run.TreeEqual)"
    Check ($run.Stderr.Trim() -ceq 'V/F comparison summary rejected. Check local paths, prepared input and declarations.' -and
        $run.Stderr -notmatch $SecretPattern) "$Name fixed private rejection stderr='$($run.Stderr.Trim())'"
}
function Assert-SummaryRejectedFixture([string]$Runtime,[AllowNull()][string]$Nodes,[string[]]$Extra,[string]$Name) {
    $fixture = Write-SummaryFixture $Name $Runtime $Nodes
    $argsHere = @('-Path',$fixture.Path,'-MatchedWorkload','-SummaryOnly')
    if (![string]::IsNullOrEmpty($fixture.NodesPath)) { $argsHere += @('-NodesPath',$fixture.NodesPath) }
    $argsHere += $Extra
    Assert-SummaryRejected $argsHere $Name
}
function Invoke-VfQuery([string]$Runtime,[AllowNull()][string]$Nodes,[string[]]$Extra,[string]$Name,[int]$ExpectedCode=0,[switch]$LegacyFull) {
    $fixture = Write-SummaryFixture $Name $Runtime $Nodes
    $arguments = @('-Path',$fixture.Path,'-MatchedWorkload','-SummaryOnly') + $Extra
    if (![string]::IsNullOrEmpty($fixture.NodesPath)) { $arguments += @('-NodesPath',$fixture.NodesPath) }
    $run = Invoke-ManagedSummary $arguments
    Check (!$run.TimedOut -and $run.CleanupStatus -ne 'failed') "$Name managed query"
    Check ($run.TreeEqual) "$Name query file side effects"
    if ($ExpectedCode -ne 0) {
        $expected = switch ($ExpectedCode) {
            3 { 'V/F comparison query rejected. Check view and selectors.' }
            4 { 'V/F comparison query rejected. Evidence version does not match the current input.' }
            default { 'V/F comparison summary rejected. Check local paths, prepared input and declarations.' }
        }
        Check ($run.Code -eq $ExpectedCode -and $run.Stdout.Count -eq 0 -and
            $run.Stderr.Trim() -ceq $expected -and $run.Stderr -notmatch 'private sentinel|hidden|secret123|[A-Za-z]:\\') "$Name rejection code=$($run.Code) stderr=$($run.Stderr.Trim())"
        return [pscustomobject]@{ Input=$fixture.Path; NodesInput=$fixture.NodesPath; Raw=$null; Json=$null }
    }
    Check ($run.Code -eq 0 -and $run.Stdout.Count -eq 1 -and !$run.Stderr.Trim() -and $run.EndsWithNewline) "$Name query success code=$($run.Code) stdout=$($run.Stdout.Count) stderr=$($run.Stderr.Trim())"
    $raw=[string]$run.Stdout[0]
    Check ($raw.StartsWith('{') -and $raw.EndsWith('}') -and $raw -notmatch '[\r\n]') "$Name compact JSON"
    Check ($raw -notmatch [regex]::Escape($dir) -and $raw -notmatch 'private sentinel|hidden|NaN|Infinity|[A-Za-z]:\\\\') "$Name query privacy"
    $parsed=$raw | ConvertFrom-Json
    if (!$LegacyFull) {
        Check ($parsed.queryVersion -ceq '1.0' -and $parsed.kind -ceq 'vf-comparison-query' -and
            $parsed.evidenceVersion.algorithm -ceq 'sha256' -and $parsed.evidenceVersion.value -cmatch '\Asha256:[0-9a-f]{64}\z') "$Name query identity"
        Check (($parsed.PSObject.Properties.Name[0..5] -join ',') -ceq 'queryVersion,kind,view,evidenceVersion,declarations,selection' -or
            ($parsed.view -ceq 'overview' -and ($parsed.PSObject.Properties.Name[0..5] -join ',') -ceq 'queryVersion,kind,view,evidenceVersion,declarations,global')) "$Name declaration position"
        Check (($parsed.declarations.PSObject.Properties.Name -join ',') -ceq 'simulated,matchedWorkloadDeclared,settingsProvided,distributionRequested' -and
            $parsed.declarations.simulated -eq [bool]($Extra -contains '-Simulated') -and $parsed.declarations.matchedWorkloadDeclared -eq $true -and
            $parsed.declarations.settingsProvided -eq (-not [string]::IsNullOrEmpty($Nodes)) -and
            $parsed.declarations.distributionRequested -eq [bool]($Extra -contains '-Distribution')) "$Name declarations match caller and input state"
    }
    return [pscustomobject]@{ Input=$fixture.Path; NodesInput=$fixture.NodesPath; Raw=$raw; Json=$parsed }
}
try {
    $config = "mV,A_MHz,B_MHz`n950,2650,2700`n1000,2865,3000"
    [IO.File]::WriteAllText($nodes,$config)
    $base = @('-MatchedWorkload','-Simulated')
    $full = $base+@('-NodesPath',$nodes,'-Distribution')
    foreach ($layout in 'Desktop','Mobile') {
        $doc = Run-Case $fixture ($full+@('-Layout',$layout))
        Check ($doc.OuterXml.Contains((Get-FileHash -LiteralPath $nodes -Algorithm SHA256).Hash.ToLowerInvariant())) 'nodes hash'
        Check ($doc.DocumentElement.InnerText.Contains('低 30 MHz') -and $doc.DocumentElement.InnerText.Contains('温度不完整')) 'delta/temperature'
        Check ($doc.SelectNodes("//*[@data-profile]").Count -eq 2) 'supplied settings'
        foreach ($case in '950=equal','975=close','1000=pair','1050=single') {
            $v,$kind = $case.Split('=')
            Check ($doc.SelectNodes("//*[@data-mv='$v' and @data-pair='$kind']").Count -eq 1) $case
        }
        $pair = $doc.SelectSingleNode("//*[@data-pair='pair']")
        $circle = $pair.SelectSingleNode("*[local-name()='circle']")
        $square = $pair.SelectSingleNode("*[local-name()='rect']")
        $r,$width = if ($layout -eq 'Mobile') { '3.5','6.2' } else { '4','7' }
        Check ($circle.GetAttribute('r') -eq $r -and $square.GetAttribute('width') -eq $width) 'marker sizes'
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $near = $doc.SelectSingleNode("//*[@data-pair='close']/*[local-name()='rect']")
        Check ($near.GetAttribute('fill') -eq 'none') 'unequal close pair stays distinct'
        $equal = $doc.SelectSingleNode("//*[@data-pair='equal']/*[local-name()='rect']")
        Check ($equal.GetAttribute('fill') -ne 'none') 'solid shared mark'
        $chart = $doc.SelectSingleNode("//*[@data-panel='runtime']")
        $origin = [double]::Parse($chart.SelectSingleNode("*[local-name()='line']").GetAttribute('y1'),$inv)
        $actual = [double]::Parse($square.GetAttribute('y'),$inv)+[double]::Parse($width,$inv)/2
        Check ([math]::Abs($actual-($origin+(3160-2955)*170/520)) -lt 0.0001) 'late centre'
        $bar = $doc.SelectSingleNode("//*[@data-window='1' and @data-mv='1000']")
        Check ($bar.GetAttribute('data-median') -eq '2985' -and $bar.InnerText.Contains('40.0%')) 'even median and share'
        $other = $doc.SelectSingleNode("//*[@data-window='2' and @data-mv='1000']/*[local-name()='rect']")
        $expected = if ($layout -eq 'Mobile') { 105 } else { 619*5/6 }
        Check ([math]::Abs([double]::Parse($other.GetAttribute('width'),$inv)-$expected) -lt 0.0001) 'common share scale'
        $none = $doc.SelectSingleNode("//*[@data-window='2' and @data-mv='1050']")
        Check ($none.GetAttribute('data-n') -eq '0' -and $none.GetAttribute('data-median') -eq '—' -and !$none.SelectNodes("*[local-name()='rect']").Count) 'missing'
        Check ($doc.SelectNodes("//*[@data-hits]").Count -eq 8) 'distribution'
        $before = (Get-FileHash -LiteralPath $dest).Hash
        Run-Case $fixture $base 2
        Check ((Get-FileHash -LiteralPath $dest).Hash -eq $before) 'no overwrite'
        Remove-Item -LiteralPath $dest
        $band = "$head`nB,1,0,1000,3000,`nB,2,1,1000,3004,"
        $doc = Run-Case $band ($base+@('-Layout',$layout))
        $mark = $doc.SelectSingleNode("//*[@data-pair='pair']")
        Check ($null -ne $mark) '8.5 pair classification'
        $round = $mark.SelectSingleNode("*[local-name()='circle']")
        $block = $mark.SelectSingleNode("*[local-name()='rect']")
        Check ($round.GetAttribute('r') -eq $r -and $block.GetAttribute('width') -eq $width -and $block.GetAttribute('height') -eq $width -and $block.GetAttribute('fill') -ne 'none') '8.5 ordinary sizes'
        $gap = [double]::Parse($round.GetAttribute('cy'),$inv)-[double]::Parse($block.GetAttribute('y'),$inv)-[double]::Parse($width,$inv)/2
        Check ([math]::Abs($gap-8.5) -lt 0.0001) '8.5 centres'
        Remove-Item -LiteralPath $dest
        $big = "$head`nB,1,0,99999.999,99999.999,`nB,2,1,99999.999,99999.996,"
        $doc = Run-Case $big ($base+@('-Layout',$layout,'-Distribution'))
        $ticks = $doc.SelectNodes("//*[local-name()='text' and .='99994.999']")
        Check ($ticks.Count -eq 2) 'extreme first ticks'
        if ($layout -eq 'Mobile') {
            $units = $doc.SelectNodes("//*[local-name()='text' and .='电压 mV' and @text-anchor='end']")
            Check ($units.Count -eq 2) 'mobile axis units'
            foreach ($j in 0,1) {
                Check (([int]$units[$j].GetAttribute('y')-[int]$ticks[$j].GetAttribute('y')) -ge 20) 'mobile unit clearance'
            }
        }
        Remove-Item -LiteralPath $dest
    }
    $doc = Run-Case "$head`nB,1,0,950,2900,`nB,2,2,1000,2955," $base
    Check (!$doc.SelectNodes("//*[@data-profile or @data-hits]").Count -and $doc.DocumentElement.InnerText.Contains('没有共同电压')) 'no inference'
    Remove-Item -LiteralPath $dest
    $doc = Run-Case "$head`nB,1,0,950,2900,`nB,2,2,950,2900," $base
    Check ($doc.DocumentElement.InnerText.Contains('中位数相同')) 'single voltage'
    Remove-Item -LiteralPath $dest
    foreach ($bad in @('bad',$fixture.Replace('B,1,1','B,1,0'),$fixture.Replace('B,2,9','B,1,3'),
        $fixture.Replace('B,2','A,2'),$fixture.Replace('2970',''),$fixture.Replace('3000','NaN'),
        $fixture.Replace('975','-1'),$fixture.Replace('core_MHz','effective_MHz'),$fixture.Replace('B,2','B,1'))) {
        Run-Case $bad $base 2
        Check (!(Test-Path -LiteralPath $dest)) 'no partial file'
    }
    Run-Case $fixture @('-Simulated') 2
    Run-Case $fixture ($base+@('-Layout','secret123')) 2
    [IO.File]::WriteAllText($nodes,$config.Replace('1000','950'))
    Run-Case $fixture $full 2
    Check (!(Test-Path -LiteralPath $dest)) 'no partial settings'

    # SummaryOnly tests inspect actual stdout JSON, account for exact values and
    # never accept source-text matching in place of behavior.
    $mainRows = [Collections.Generic.List[string]]::new()
    $mainRows.Add($head)
    $sec = 0
    for ($i=0; $i -lt 27; $i++) { $mainRows.Add("B,1,$sec,1000,2970,60"); $sec++ }
    for ($i=0; $i -lt 27; $i++) { $mainRows.Add("B,1,$sec,1000,3000,60"); $sec++ }
    $otherEarlyVolts = @(900,925,950,975,1025,1050,1075,1100)
    $otherEarlyFreqs = @(2600,2620,2640,2660,2680)
    $comboIndex = 0
    foreach ($v in $otherEarlyVolts) {
        foreach ($f in $otherEarlyFreqs) {
            if ($comboIndex -ge 39) { break }
            $copies = if ($comboIndex -lt 9) { 4 } else { 3 }
            for ($c=0; $c -lt $copies; $c++) {
                $mainRows.Add("B,1,$sec,$v,$f,60")
                $sec++
            }
            $comboIndex++
        }
    }
    Check ($sec -eq 180) 'main early sample count'
    $sec = 200
    $lateIndex = 0
    for ($i=0; $i -lt 24; $i++) {
        $mainRows.Add("B,2,$sec,1000,2940,65"); $sec++; $lateIndex++
    }
    for ($i=0; $i -lt 24; $i++) {
        $mainRows.Add("B,2,$sec,1000,2970,65"); $sec++; $lateIndex++
    }
    $otherLateVolts = @(900,925,950,975,1025,1050,1075,1100,1125)
    $otherLateFreqs = @(2720,2740,2760,2780,2800)
    $comboIndex = 0
    foreach ($v in $otherLateVolts) {
        foreach ($f in $otherLateFreqs) {
            if ($comboIndex -ge 41) { break }
            $copies = if ($comboIndex -lt 9) { 4 } else { 3 }
            for ($c=0; $c -lt $copies; $c++) {
                $tempCell = if ($lateIndex -lt 120) { '65' } else { '' }
                $mainRows.Add("B,2,$sec,$v,$f,$tempCell")
                $sec++; $lateIndex++
            }
            $comboIndex++
        }
    }
    Check ($lateIndex -eq 180) 'main late sample count'
    $mainRuntime = $mainRows -join $nl
    $mainNodes = @('mV,A_MHz,B_MHz','950,2650,2700','1000,2865,3000') -join $nl
    $mainSummary = Invoke-SummaryCase $mainRuntime $mainNodes @('-Simulated','-Distribution') 'main-summary'
    $mainJson = $mainSummary.Json
    Check ($mainJson.analysis.sampleCount -eq 360 -and
        $mainJson.windows[0].sampleCount -eq 180 -and $mainJson.windows[1].sampleCount -eq 180 -and
        $mainJson.windows[0].firstObservedSecond -eq 0 -and $mainJson.windows[0].lastObservedSecond -eq 179 -and
        $mainJson.windows[1].firstObservedSecond -eq 200 -and $mainJson.windows[1].lastObservedSecond -eq 379) 'main summary windows'
    Check ($mainJson.windows[0].temperature.completeness -ceq 'complete' -and
        $mainJson.windows[0].temperature.meanC -ceq '60' -and
        $mainJson.windows[1].temperature.completeness -ceq 'partial' -and
        $mainJson.windows[1].temperature.observedCount -eq 120 -and
        $mainJson.windows[1].temperature.missingCount -eq 60 -and
        $null -eq $mainJson.windows[1].temperature.meanC) 'main summary temperatures'
    $mainFocusVoltage = Get-SummaryVoltage $mainJson '1000'
    Check ($mainFocusVoltage.earlyCount -eq 54 -and $mainFocusVoltage.lateCount -eq 48 -and
        $mainFocusVoltage.earlySampleShare -ceq '0.3' -and
        $mainFocusVoltage.lateSampleShare -ceq '0.2666666666666666666666666667' -and
        $mainFocusVoltage.earlyMedianMHz -ceq '2985' -and $mainFocusVoltage.lateMedianMHz -ceq '2955' -and
        $mainFocusVoltage.medianDeltaMHz -ceq '-30') 'main summary focus values'
    Check ($mainJson.focus.voltageMv -ceq '1000' -and $mainJson.focus.combinedSampleCount -eq 102 -and
        $mainJson.focus.exactSettingNodeAvailable -and $mainJson.focus.settingNodeIndex -eq 2) 'main summary focus reference'
    $mainFocusNode = Get-SummaryNode $mainJson '1000'
    Check ($mainFocusNode.aSettingMHz -ceq '2865' -and $mainFocusNode.bSettingMHz -ceq '3000' -and
        $mainFocusNode.settingDeltaMHz -ceq '135' -and
        $mainFocusNode.earlyObservedMedianMHz -ceq '2985' -and
        $mainFocusNode.lateObservedMedianMHz -ceq '2955' -and
        $mainFocusNode.earlyObservedMedianMinusBSettingMHz -ceq '-15' -and
        $mainFocusNode.lateObservedMedianMinusBSettingMHz -ceq '-45') 'main summary setting deviations'
    Check ($mainJson.distribution.entryCount -eq 84 -and
        @($mainJson.distribution.early.entries).Count -eq 41 -and
        @($mainJson.distribution.late.entries).Count -eq 43 -and
        $mainJson.distribution.combinationCount -eq 83 -and
        $mainJson.distribution.early.sampleCount -eq 180 -and
        $mainJson.distribution.late.sampleCount -eq 180) 'main summary distribution counts'
    $mainSvg = Run-Case $mainRuntime ($base+@('-NodesPath',$mainSummary.NodesInput,'-Distribution','-Layout','Desktop'))
    $heatBlocks = @($mainSvg.SelectNodes("//*[@data-hits]"))
    $heatTotal = 0
    foreach ($block in $heatBlocks) { $heatTotal += [int]$block.GetAttribute('data-hits') }
    Check ($heatBlocks.Count -eq 84 -and $heatTotal -eq 360) 'original heatmap blocks and counts'
    Remove-Item -LiteralPath $dest

    $probeSummary = Invoke-SummaryCase $fixture $mainNodes @('-Simulated','-Distribution') 'probe-summary'
    Check ($probeSummary.Json.declarations.simulated -eq $true -and
        $probeSummary.Json.declarations.distributionRequested -eq $true -and
        $probeSummary.Json.distribution.entryCount -eq 8 -and
        $probeSummary.Json.distribution.combinationCount -eq 7) 'probe distribution summary'
    $explicitSummary = Invoke-SummaryCase $fixture $mainNodes @('-Simulated','-Distribution') 'explicit-true' -ExplicitTrue
    Check ($explicitSummary.Raw -ceq $probeSummary.Raw) 'explicit SummaryOnly true equals switch'

    $withoutNodes = Invoke-SummaryCase -Runtime $fixture -Nodes $null -Extra @('-Simulated') -Name 'without-nodes'
    Check ($withoutNodes.Json.declarations.settingsProvided -eq $false -and
        $withoutNodes.Json.settings.provided -eq $false -and
        $withoutNodes.Json.settings.unavailableReason -ceq 'nodes-not-provided' -and
        @($withoutNodes.Json.settings.nodes).Count -eq 0 -and
        $withoutNodes.Json.focus.exactSettingNodeAvailable -eq $false -and
        $null -eq $withoutNodes.Json.focus.settingNodeIndex -and
        $null -eq $withoutNodes.Json.distribution) 'summary without nodes'
    Check ($withoutNodes.Json.windows[0].sampleCount -eq 5 -and
        $withoutNodes.Json.windows[1].sampleCount -eq 3 -and
        (Get-SummaryVoltage $withoutNodes.Json '950').earlySampleShare -ceq '0.2' -and
        (Get-SummaryVoltage $withoutNodes.Json '950').lateSampleShare -ceq '0.3333333333333333333333333333' -and
        (Get-SummaryVoltage $withoutNodes.Json '975').medianDeltaMHz -ceq '0.001' -and
        (Get-SummaryVoltage $withoutNodes.Json '1050').unavailableReason -ceq 'missing-late-observation') 'unequal sample shares and nearby medians'

    $tieRuntime = @(
        $head
        'B,1,0,950,2900,10'
        'B,1,1,950,2910,10'
        'B,1,2,1000,3000,10'
        'B,1,3,1000,3010,10'
        'B,2,4,950,2920,11'
        'B,2,5,950,2930,11'
        'B,2,6,1000,3020,11'
        'B,2,7,1000,3030,11'
    ) -join $nl
    $tieSummary = Invoke-SummaryCase -Runtime $tieRuntime -Nodes $null -Extra @() -Name 'focus-tie'
    Check ($tieSummary.Json.focus.voltageMv -ceq '950' -and
        $tieSummary.Json.focus.combinedSampleCount -eq 4 -and
        $tieSummary.Json.focus.voltageIndex -eq 1) 'focus tie chooses lower voltage'

    $modeRuntime = @(
        $head
        'B,1,0,900,2700,10'
        'B,1,1,900,2700,10'
        'B,1,2,900,2700,10'
        'B,1,3,900,2700,10'
        'B,1,4,900,2700,10'
        'B,1,5,1000,3000,10'
        'B,1,6,1000,3000,10'
        'B,1,7,1000,3000,10'
        'B,2,20,900,2700,11'
        'B,2,21,1000,2940,11'
        'B,2,22,1000,2940,11'
        'B,2,23,1000,2970,11'
        'B,2,24,1000,2970,11'
    ) -join $nl
    $modeSummary = Invoke-SummaryCase -Runtime $modeRuntime -Nodes $null -Extra @() -Name 'focus-not-window-mode'
    Check ((Get-SummaryVoltage $modeSummary.Json '900').earlyCount -eq 5 -and
        (Get-SummaryVoltage $modeSummary.Json '1000').earlyCount -eq 3 -and
        (Get-SummaryVoltage $modeSummary.Json '900').lateCount -eq 1 -and
        (Get-SummaryVoltage $modeSummary.Json '1000').lateCount -eq 4 -and
        $modeSummary.Json.focus.voltageMv -ceq '1000' -and
        $modeSummary.Json.focus.combinedSampleCount -eq 7) 'focus differs from window mode'

    $noCommonRuntime = $head+$nl+'B,1,0,950,2700,10'+$nl+'B,2,1,1000,2950,10'
    $noCommon = Invoke-SummaryCase -Runtime $noCommonRuntime -Nodes $null -Extra @() -Name 'no-common-voltage'
    Check ($null -eq $noCommon.Json.focus -and
        $noCommon.Json.analysis.focusSelection.unavailableReason -ceq 'no-common-voltage' -and
        $noCommon.Json.analysis.commonVoltageCount -eq 0 -and
        $noCommon.Json.analysis.earlyOnlyVoltageCount -eq 1 -and
        $noCommon.Json.analysis.lateOnlyVoltageCount -eq 1 -and
        (Get-SummaryVoltage $noCommon.Json '950').unavailableReason -ceq 'missing-late-observation' -and
        (Get-SummaryVoltage $noCommon.Json '1000').unavailableReason -ceq 'missing-early-observation') 'no common voltage preserves single-sided rows'

    $singleRuntime = $head+$nl+'B,1,0,1000,3000,10'+$nl+'B,2,9999999,1000,3010,20'
    $singleSummary = Invoke-SummaryCase -Runtime $singleRuntime -Nodes $null -Extra @() -Name 'single-sample-windows'
    Check ($singleSummary.Json.windows[0].sampleCount -eq 1 -and
        $singleSummary.Json.windows[1].sampleCount -eq 1 -and
        (Get-SummaryVoltage $singleSummary.Json '1000').earlySampleShare -ceq '1' -and
        (Get-SummaryVoltage $singleSummary.Json '1000').lateSampleShare -ceq '1' -and
        $singleSummary.Json.focus.lateMinusEarlyMedianMHz -ceq '10' -and
        $singleSummary.Json.windows[1].firstObservedSecond -eq 9999999) 'single sample windows and extreme seconds'

    $medianRuntime = @(
        $head
        'B,1,0,1000,3000,10'
        'B,1,1,1000,3010,10'
        'B,1,2,1000,3020,10'
        'B,2,10,1000,2990,11'
        'B,2,11,1000,3000,11'
        'B,2,12,1000,3010,11'
        'B,2,13,1000,3020,11'
    ) -join $nl
    $medianSummary = Invoke-SummaryCase -Runtime $medianRuntime -Nodes $null -Extra @() -Name 'odd-even-medians'
    Check ((Get-SummaryVoltage $medianSummary.Json '1000').earlyMedianMHz -ceq '3010' -and
        (Get-SummaryVoltage $medianSummary.Json '1000').lateMedianMHz -ceq '3005' -and
        (Get-SummaryVoltage $medianSummary.Json '1000').medianDeltaMHz -ceq '-5') 'odd and even medians'

    $decimalRuntime = @(
        $head
        'B,1,0,1000.125,2900.126,-0'
        'B,2,1,1000.125,2900.127,0'
    ) -join $nl
    $decimalNodes = @('mV,A_MHz,B_MHz','1000.125,2865.5,3000.125','1000.126,2866.5,3000.126') -join $nl
    $decimalSummary = Invoke-SummaryCase -Runtime $decimalRuntime -Nodes $decimalNodes -Extra @() -Name 'noninteger-values'
    $decimalRow = Get-SummaryVoltage $decimalSummary.Json '1000.125'
    $decimalNode = Get-SummaryNode $decimalSummary.Json '1000.125'
    Check ($decimalRow.earlyMedianMHz -ceq '2900.126' -and
        $decimalRow.lateMedianMHz -ceq '2900.127' -and
        $decimalRow.medianDeltaMHz -ceq '0.001' -and
        $decimalNode.earlyObservedMedianMinusBSettingMHz -ceq '-99.999' -and
        $decimalNode.lateObservedMedianMinusBSettingMHz -ceq '-99.998' -and
        $decimalSummary.Json.windows[0].temperature.meanC -ceq '0' -and
        $decimalSummary.Json.windows[1].temperature.meanC -ceq '0' -and
        (Get-SummaryNode $decimalSummary.Json '1000.126').unavailableReason -ceq 'no-exact-runtime-voltage') 'noninteger exact values and true zero temperature'

    $tempMixedRuntime = @(
        $head
        'B,1,0,1000,3000,-5.5'
        'B,1,1,1000,3010,0'
        'B,2,2,1000,2990,'
        'B,2,3,1000,3000,10'
    ) -join $nl
    $tempMixed = Invoke-SummaryCase -Runtime $tempMixedRuntime -Nodes $null -Extra @() -Name 'temperature-partial'
    Check ($tempMixed.Json.windows[0].temperature.completeness -ceq 'complete' -and
        $tempMixed.Json.windows[0].temperature.meanC -ceq '-2.75' -and
        $tempMixed.Json.windows[1].temperature.completeness -ceq 'partial' -and
        $tempMixed.Json.windows[1].temperature.observedCount -eq 1 -and
        $tempMixed.Json.windows[1].temperature.missingCount -eq 1 -and
        $null -eq $tempMixed.Json.windows[1].temperature.meanC -and
        $null -ne $tempMixed.Json.focus) 'partial temperature does not close voltage analysis'
    $tempMissingRuntime = @(
        $head
        'B,1,0,1000,3000,'
        'B,1,1,1000,3010,'
        'B,2,2,1000,2990,-0'
        'B,2,3,1000,3000,0.0'
    ) -join $nl
    $tempMissing = Invoke-SummaryCase -Runtime $tempMissingRuntime -Nodes $null -Extra @() -Name 'temperature-missing'
    Check ($tempMissing.Json.windows[0].temperature.completeness -ceq 'missing' -and
        $tempMissing.Json.windows[0].temperature.observedCount -eq 0 -and
        $tempMissing.Json.windows[0].temperature.unavailableReason -ceq 'no-temperature-observations' -and
        $null -eq $tempMissing.Json.windows[0].temperature.meanC -and
        $tempMissing.Json.windows[1].temperature.completeness -ceq 'complete' -and
        $tempMissing.Json.windows[1].temperature.meanC -ceq '0' -and
        $null -ne $tempMissing.Json.focus) 'all missing temperature stays window-local'

    $gapRuntime = @(
        $head
        'B,1,0,1000,3000,10'
        'B,1,9999998,1000,3010,10'
        'B,2,9999999,1000,2990,10'
    ) -join $nl
    $gapSummary = Invoke-SummaryCase -Runtime $gapRuntime -Nodes $null -Extra @() -Name 'non-equidistant-time'
    Check ($gapSummary.Json.windows[0].firstObservedSecond -eq 0 -and
        $gapSummary.Json.windows[0].lastObservedSecond -eq 9999998 -and
        $gapSummary.Json.windows[1].firstObservedSecond -eq 9999999 -and
        $gapSummary.Json.analysis.sampleCount -eq 3) 'non-equidistant observed timestamps'

    $denseRuntime = @(
        $head
        'B,1,0,1000,3000,10'
        'B,1,1,1000,3000,10'
        'B,1,2,1000,2999,10'
        'B,1,3,975,3000,10'
        'B,2,10,1000,3000,11'
        'B,2,11,1000,3000,11'
        'B,2,12,1000,3000,11'
        'B,2,13,1000,2998,11'
        'B,2,14,1050,3000,11'
    ) -join $nl
    $denseNormal = Invoke-SummaryCase -Runtime $denseRuntime -Nodes $null -Extra @() -Name 'dense-normal'
    Check ($denseNormal.Json.declarations.distributionRequested -eq $false -and
        $null -eq $denseNormal.Json.distribution) 'normal summary omits distribution'
    $denseDistribution = Invoke-SummaryCase -Runtime $denseRuntime -Nodes $null -Extra @('-Distribution') -Name 'dense-distribution'
    $denseJson = $denseDistribution.Json
    Check ($denseJson.distribution.entryCount -eq 6 -and
        $denseJson.distribution.combinationCount -eq 5 -and
        @($denseJson.distribution.early.entries).Count -eq 3 -and
        @($denseJson.distribution.late.entries).Count -eq 3 -and
        @($denseJson.distribution.early.entries | Where-Object { $_.voltageMv -eq '1000' -and $_.coreClockMHz -eq '3000' })[0].count -eq 2 -and
        @($denseJson.distribution.late.entries | Where-Object { $_.voltageMv -eq '1000' -and $_.coreClockMHz -eq '3000' })[0].count -eq 3 -and
        @($denseJson.distribution.early.entries | Where-Object { $_.count -eq 1 }).Count -eq 2) 'dense sparse distribution keeps low counts'

    $bigRows = [Collections.Generic.List[string]]::new()
    $bigRows.Add($head)
    for ($i=0; $i -lt 300; $i++) { $bigRows.Add("B,1,$i,$(1000+$i),$(3000+$i),20") }
    for ($i=0; $i -lt 300; $i++) { $bigRows.Add("B,2,$(1000+$i),$(2000+$i),$(3100+$i),21") }
    $bigRuntime = $bigRows -join $nl
    $bigSummary = Invoke-SummaryCase -Runtime $bigRuntime -Nodes $null -Extra @() -Name 'beyond-svg-canvas'
    Check ($bigSummary.Json.analysis.distinctRuntimeVoltageCount -eq 600 -and
        $bigSummary.Json.analysis.sampleCount -eq 600 -and
        $null -eq $bigSummary.Json.focus) 'legal summary skips SVG canvas height'
    Run-Case $bigRuntime $base 2
    Check (!(Test-Path -LiteralPath $dest)) 'default SVG still enforces canvas limit'

    $overVoltageRows = [Collections.Generic.List[string]]::new()
    $overVoltageRows.Add($head)
    for ($i=0; $i -lt 4096; $i++) { $overVoltageRows.Add("B,1,$i,$(1000+$i),3000,") }
    for ($i=0; $i -lt 4097; $i++) { $overVoltageRows.Add("B,2,$(5000+$i),$(6000+$i),3000,") }
    $overVoltageRuntime = $overVoltageRows -join $nl
    Assert-SummaryRejectedFixture $overVoltageRuntime $null @() 'over-voltage-row-limit'

    $foreignNodes = @('mV,A_MHz,B_MHz','950,2650,2700','1000.001,2950,3200') -join $nl
    $foreignSummary = Invoke-SummaryCase -Runtime $fixture -Nodes $foreignNodes -Extra @() -Name 'focus-without-node'
    Check ($foreignSummary.Json.settings.provided -eq $true -and
        $foreignSummary.Json.focus.voltageMv -ceq '1000' -and
        $foreignSummary.Json.focus.exactSettingNodeAvailable -eq $false -and
        $null -eq $foreignSummary.Json.focus.settingNodeIndex -and
        (Get-SummaryNode $foreignSummary.Json '1000.001').exactRuntimeVoltage -eq $false -and
        $null -eq (Get-SummaryNode $foreignSummary.Json '1000.001').earlyObservedMedianMinusBSettingMHz -and
        $null -eq (Get-SummaryNode $foreignSummary.Json '1000.001').lateObservedMedianMinusBSettingMHz -and
        (Get-SummaryNode $foreignSummary.Json '1000.001').unavailableReason -ceq 'no-exact-runtime-voltage') 'focus exists without exact setting node'

    $conflictOutput = Join-Path $dir 'new-output-directory\conflict output.svg'
    Assert-SummaryRejected @('-Path',$probeSummary.Input,'-MatchedWorkload','-SummaryOnly','-OutputPath',$conflictOutput) 'summary-output-conflict'
    Assert-SummaryRejected @('-Path',$probeSummary.Input,'-MatchedWorkload','-SummaryOnly','-Layout','Desktop') 'summary-layout-desktop-conflict'
    Assert-SummaryRejected @('-Path',$probeSummary.Input,'-MatchedWorkload','-SummaryOnly','-Layout','Mobile') 'summary-layout-mobile-conflict'
    Assert-SummaryRejected @('-MatchedWorkload','-SummaryOnly') 'summary-missing-path'
    Assert-SummaryRejected @('-Path',$probeSummary.Input,'-SummaryOnly') 'summary-missing-matched-workload'
    Assert-SummaryRejected @('-Path',$probeSummary.Input,'-MatchedWorkload','-SummaryOnly','-NodesPath',(Join-Path $dir 'nodes.txt')) 'summary-nodes-wrong-extension'
    Check (!(Test-Path -LiteralPath $conflictOutput) -and !(Test-Path -LiteralPath (Split-Path -Parent $conflictOutput))) 'summary conflict creates no directory'

    $wrongExt = Join-Path $dir 'summary.txt'
    [IO.File]::WriteAllText($wrongExt,'not csv',[Text.UTF8Encoding]::new($false))
    Assert-SummaryRejected @('-Path',$wrongExt,'-MatchedWorkload','-SummaryOnly') 'summary-wrong-extension'
    $invalidUtf8 = Join-Path $dir 'summary-invalid-utf8.csv'
    [IO.File]::WriteAllBytes($invalidUtf8,[byte[]](0x42,0x0a,0xff,0xfe))
    Assert-SummaryRejected @('-Path',$invalidUtf8,'-MatchedWorkload','-SummaryOnly') 'summary-invalid-utf8' 'private sentinel|hidden|secret123|\uFFFD'

    $badSummaryRuntimeCases = @(
        $fixture.Replace('B,1,0,950','B,2,0,950')
        $fixture.Replace('B,2,9','B,2,4')
        $fixture.Replace('B,2,10','B,1,7')
        $fixture.Replace('B,1,0,950','A,1,0,950')
        $fixture.Replace('2970','')
        $fixture.Replace('3000','NaN')
        $fixture.Replace('975','-1')
        $fixture.Replace('58','1000')
        $fixture.Replace('core_MHz','effective_MHz')
        $fixture.Replace('B,2,11,1000,2955,62','B,2,11,1000,2955')
    )
    $badRuntimeIndex = 0
    foreach ($badRuntime in $badSummaryRuntimeCases) {
        $badRuntimeIndex++
        Assert-SummaryRejectedFixture $badRuntime $null @() "summary-invalid-runtime-$badRuntimeIndex"
    }
    $badNodesCases = @(
        (@('mV,A_MHz,B_MHz','950,2650,2700','950,2700,2750') -join $nl)
        (@('mV,A_MHz,B_MHz','1000,2865,3000','950,2650,2700') -join $nl)
        (@('mV,A_MHz,B_MHz','950,2650,2700','1000,2865') -join $nl)
        (@('mV,A_MHz,B_MHz','950,2650,2700','1000,2865,0') -join $nl)
        (@('mV,A_MHz,B_MHz','950,2650,2700','1000,NaN,3000') -join $nl)
    )
    $badNodeIndex = 0
    foreach ($badNodes in $badNodesCases) {
        $badNodeIndex++
        Assert-SummaryRejectedFixture $fixture $badNodes @() "summary-invalid-nodes-$badNodeIndex"
    }

    $oversizeRuntime = $head+$nl+'B,1,0,1000,3000,10'+$nl+('x'*1048576)
    $oversizeRuntimeFile = Write-SummaryFixture 'oversize-runtime' $oversizeRuntime $null
    Assert-SummaryRejected @('-Path',$oversizeRuntimeFile.Path,'-MatchedWorkload','-SummaryOnly') 'summary-oversize-runtime'
    $oversizeNodes = 'mV,A_MHz,B_MHz'+$nl+('x'*1048576)
    $oversizeNodesFile = Write-SummaryFixture 'oversize-nodes' $fixture $oversizeNodes
    Assert-SummaryRejected @('-Path',$oversizeNodesFile.Path,'-NodesPath',$oversizeNodesFile.NodesPath,'-MatchedWorkload','-SummaryOnly') 'summary-oversize-nodes'

    $safeRenderer = $renderer.Replace("'","''")
    $safeInput = $probeSummary.Input.Replace("'","''")
    $safeNodes = $probeSummary.NodesInput.Replace("'","''")
    $falseToken = [string][char]58+[string][char]36+'false'
    $falseOutput = Join-Path $dir 'summary-false.svg'
    $safeFalseOutput = $falseOutput.Replace("'","''")
    if (Test-Path -LiteralPath $falseOutput) { Remove-Item -LiteralPath $falseOutput }
    $falseCommand = "& '$safeRenderer' -Path '$safeInput' -NodesPath '$safeNodes' -MatchedWorkload -Simulated -Distribution -Layout Mobile -OutputPath '$safeFalseOutput' -SummaryOnly$falseToken; exit $([char]36)LASTEXITCODE"
    $falseRun = Invoke-ManagedSummary @($falseCommand) -Command
    Check ($falseRun.Code -eq 0 -and $falseRun.Stdout.Count -eq 0 -and !$falseRun.Stderr.Trim() -and
        (Test-Path -LiteralPath $falseOutput)) 'summary explicit false preserves SVG mode'
    $regularSvg = Run-Case $fixture ($base+@('-NodesPath',$probeSummary.NodesInput,'-Distribution','-Layout','Mobile'))
    $regularHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $dest).Hash
    Check ((Get-FileHash -Algorithm SHA256 -LiteralPath $falseOutput).Hash -ceq $regularHash) 'summary false output matches default SVG renderer'
    Remove-Item -LiteralPath $dest
    $falseMissingCommand = "& '$safeRenderer' -Path '$safeInput' -MatchedWorkload -SummaryOnly$falseToken; exit $([char]36)LASTEXITCODE"
    $falseMissing = Invoke-ManagedSummary @($falseMissingCommand) -Command
    Check ($falseMissing.Code -eq 2 -and $falseMissing.Stdout.Count -eq 0 -and $falseMissing.TreeEqual -and
        $falseMissing.Stderr.Trim() -ceq 'V/F rejected. Check local paths, records, workload and layout.') 'summary false preserves default rejection protocol'

    $cnDir = Join-Path $dir '中文 空格 目录'
    [void](New-Item -ItemType Directory -Path $cnDir)
    $cnRuntime = Join-Path $cnDir '运行 记录.csv'
    $cnNodes = Join-Path $cnDir '设定 节点.csv'
    [IO.File]::WriteAllText($cnRuntime,$fixture,[Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($cnNodes,$mainNodes,[Text.UTF8Encoding]::new($false))
    $cnRun = Invoke-ManagedSummary @('-Path',$cnRuntime,'-NodesPath',$cnNodes,'-MatchedWorkload','-Simulated','-Distribution','-SummaryOnly')
    Check ($cnRun.Code -eq 0 -and $cnRun.Stdout.Count -eq 1 -and !$cnRun.Stderr.Trim() -and
        $cnRun.TreeEqual -and $cnRun.EndsWithNewline -and ($cnRun.Stdout[0] -ceq $probeSummary.Raw)) 'Chinese and spaced paths preserve summary'
    $safeCnRenderer = $renderer.Replace("'","''")
    $safeCnRuntime = $cnRuntime.Replace("'","''")
    $safeCnNodes = $cnNodes.Replace("'","''")
    $cultureCommand = "& { [Globalization.CultureInfo]::CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('de-DE'); & '$safeCnRenderer' -Path '$safeCnRuntime' -NodesPath '$safeCnNodes' -MatchedWorkload -Simulated -Distribution -SummaryOnly }; exit $([char]36)LASTEXITCODE"
    $cultureRun = Invoke-ManagedSummary @($cultureCommand) -Command
    Check ($cultureRun.Code -eq 0 -and $cultureRun.Stdout.Count -eq 1 -and !$cultureRun.Stderr.Trim() -and
        $cultureRun.TreeEqual -and $cultureRun.EndsWithNewline -and
        ($cultureRun.Stdout[0] -ceq $probeSummary.Raw)) 'summary decimal output is culture invariant'
    Check ($singleSummary.Json.declarations.simulated -eq $false) 'non-simulated declaration'

    # D4 structured views: explicit Full is byte-identical to the legacy summary.
    $explicitFull = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-Distribution','-View','Full') 'd4-explicit-full' -LegacyFull
    Check ($explicitFull.Raw -ceq $mainSummary.Raw) 'explicit Full byte equality'

    $mainOverview = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-Distribution','-View','Overview') 'd4-main-overview'
    $ov = $mainOverview.Json
    Check (($ov.PSObject.Properties.Name -join ',') -ceq 'queryVersion,kind,view,evidenceVersion,declarations,global,coverage,limitations') 'overview top fields'
    Check ($ov.view -ceq 'overview' -and $ov.declarations.simulated -and $ov.declarations.matchedWorkloadDeclared -and
        $ov.declarations.settingsProvided -and $ov.declarations.distributionRequested) 'overview declarations'
    Check (($ov.global.PSObject.Properties.Name -join ',') -ceq 'conventions,units,analysis,windows,focus') 'overview global fields'
    Check ($ov.global.analysis.sampleCount -eq 360 -and $ov.global.analysis.distinctRuntimeVoltageCount -eq 10) 'overview sample and runtime voltage counts'
    Check ($ov.global.analysis.commonVoltageCount -eq 9 -and $ov.global.analysis.earlyOnlyVoltageCount -eq 0 -and
        $ov.global.analysis.lateOnlyVoltageCount -eq 1 -and $ov.global.analysis.settingNodeCount -eq 2) 'overview global counts'
    Check ($ov.global.analysis.distributionEntryCount -eq 84 -and $ov.global.analysis.distributionCombinationCount -eq 83 -and
        $ov.global.analysis.voltageRowLimit -eq 8192 -and $ov.global.analysis.distributionEntryLimit -eq 32768) 'overview distribution accounting and limits'
    Check ($ov.global.windows[0].sampleCount -eq 180 -and $ov.global.windows[1].sampleCount -eq 180 -and
        $ov.global.windows[0].temperature.completeness -ceq 'complete' -and $ov.global.windows[0].temperature.meanC -ceq '60' -and
        $ov.global.windows[1].temperature.completeness -ceq 'partial' -and $ov.global.windows[1].temperature.observedCount -eq 120 -and
        $ov.global.windows[1].temperature.missingCount -eq 60 -and $null -eq $ov.global.windows[1].temperature.meanC) 'overview windows and temperatures'
    Check ($ov.global.focus.voltageMv -ceq '1000' -and $ov.global.focus.earlyCount -eq 54 -and $ov.global.focus.lateCount -eq 48 -and
        $ov.global.focus.earlySampleShare -ceq '0.3' -and $ov.global.focus.lateSampleShare -ceq '0.2666666666666666666666666667' -and
        $ov.global.focus.earlyMedianMHz -ceq '2985' -and $ov.global.focus.lateMedianMHz -ceq '2955' -and
        $ov.global.focus.lateMinusEarlyMedianMHz -ceq '-30' -and $ov.global.focus.exactSettingNodeAvailable -and $ov.global.focus.settingNodeIndex -eq 2) 'overview global focus'
    Check ($ov.global.focus.exactSettingNode.aSettingMHz -ceq '2865' -and $ov.global.focus.exactSettingNode.bSettingMHz -ceq '3000' -and
        $ov.global.focus.exactSettingNode.settingDeltaMHz -ceq '135' -and $ov.global.focus.exactSettingNode.earlyObservedMedianMinusBSettingMHz -ceq '-15' -and
        $ov.global.focus.exactSettingNode.lateObservedMedianMinusBSettingMHz -ceq '-45') 'overview focus node convention directions'
    Check ($ov.coverage.status -ceq 'overview-complete' -and $ov.coverage.returned.runtimeVoltageDetails -eq 0 -and
        $ov.coverage.returned.settingNodes -eq 0 -and $ov.coverage.returned.distributionGroups -eq 0 -and $ov.coverage.returned.distributionEntries -eq 0 -and
        $ov.coverage.globalDistributionCountComputed -and $ov.coverage.notReturned[2].count -eq 84) 'overview coverage'
    Check (@($ov.limitations).Count -eq 13 -and $ov.limitations[0] -ceq 'a-and-b-are-supplied-setting-nodes') 'query limitations'
    Check (-not ($ov.PSObject.Properties.Name -contains 'voltages') -and -not ($ov.PSObject.Properties.Name -contains 'settings') -and
        -not ($ov.PSObject.Properties.Name -contains 'result') -and -not ($ov.global.PSObject.Properties.Name -contains 'voltages')) 'overview omits full DTOs'

    $allDetail = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-Distribution','-View','Detail','-AllVoltages','-AllSettingNodes') 'd4-all-detail'
    $ad = $allDetail.Json
    Check (($ad.PSObject.Properties.Name -join ',') -ceq 'queryVersion,kind,view,evidenceVersion,declarations,selection,global,result,coverage,limitations') 'detail top fields'
    Check ($ad.evidenceVersion.value -ceq $ov.evidenceVersion.value -and $ad.global.analysis.sampleCount -eq 360 -and
        $ad.global.focus.earlyCount -eq 54 -and $ad.global.focus.lateCount -eq 48) 'range-independent evidence and global invariants'
    Check (@($ad.result.runtimeVoltages).Count -eq @($mainJson.voltages).Count -and @($ad.result.settingNodes).Count -eq 2 -and
        $ad.coverage.wholeInputObjectsSelected -and $ad.coverage.returned.distributionGroups -eq @($mainJson.voltages).Count) 'all objects selected'
    for ($i=0; $i -lt @($mainJson.voltages).Count; $i++) {
        $old = $mainJson.voltages[$i]; $new = $ad.result.runtimeVoltages[$i]
        foreach ($name in 'voltageMv','earlyCount','earlySampleShare','earlyMedianMHz','lateCount','lateSampleShare','lateMedianMHz','common','medianDeltaAvailable','medianDeltaMHz','unavailableReason') {
            Check ([string]$new.$name -ceq [string]$old.$name) "all-detail runtime $i $name"
        }
        $expectedNode=if ($old.voltageMv -ceq '950') { 1 } elseif ($old.voltageMv -ceq '1000') { 2 } else { $null }
        Check ($new.exactSettingNodeIndex -eq $expectedNode) "all-detail runtime $i link"
    }
    for ($i=0; $i -lt 2; $i++) {
        $old=$mainJson.settings.nodes[$i]; $new=$ad.result.settingNodes[$i]
        foreach ($name in 'order','voltageMv','aSettingMHz','bSettingMHz','settingDeltaMHz','exactRuntimeVoltage','earlyObservedMedianMHz','lateObservedMedianMHz','earlyObservedMedianMinusBSettingMHz','lateObservedMedianMinusBSettingMHz','unavailableReason') {
            Check ([string]$new.$name -ceq [string]$old.$name) "all-detail node $i $name"
        }
    }
    Check ((@($ad.result.distribution.early.entries) | ConvertTo-Json -Compress -Depth 8) -ceq (@($mainJson.distribution.early.entries) | ConvertTo-Json -Compress -Depth 8) -and
        (@($ad.result.distribution.late.entries) | ConvertTo-Json -Compress -Depth 8) -ceq (@($mainJson.distribution.late.entries) | ConvertTo-Json -Compress -Depth 8) -and
        $ad.result.distribution.returnedEntryCount -eq 84 -and $ad.result.distribution.returnedCombinationCount -eq 83 -and
        $ad.result.distribution.early.sampleCount -eq 180 -and $ad.result.distribution.late.sampleCount -eq 180) 'all-detail distribution equals Full indexed by voltage/frequency'

    $viewNodes = @('mV,A_MHz,B_MHz','950,2650,2700','1000,2865,3000','1025,2870,3010','1040,2875,3020') -join $nl
    $single = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-Distribution','-View','Detail','-Voltage','1000.0') 'd4-single-exact'
    $sj=$single.Json
    Check ($sj.selection.runtimeVoltages.mode -ceq 'exact' -and $sj.selection.runtimeVoltages.requested[0] -ceq '1000.0' -and
        $sj.selection.settingNodes.mode -ceq 'matched-by-voltage-selection') 'exact selection records requested spelling and exact-node lookup'
    Check (@($sj.result.runtimeVoltages).Count -eq 1 -and $sj.result.runtimeVoltages[0].voltageMv -ceq '1000' -and
        $sj.result.runtimeVoltages[0].exactSettingNodeIndex -eq 2 -and @($sj.result.settingNodes).Count -eq 1 -and
        $sj.result.settingNodes[0].exactRuntimeVoltageIndex -eq 3 -and $sj.result.settingNodes[0].lateObservedMedianMinusBSettingMHz -ceq '-45') 'exact voltage returns linked node without recomputation'
    Check ($sj.result.runtimeVoltages[0].earlyCount -eq 2 -and $sj.result.runtimeVoltages[0].lateCount -eq 1 -and
        $sj.result.runtimeVoltages[0].earlySampleShare -ceq '0.4' -and $sj.result.runtimeVoltages[0].lateSampleShare -ceq '0.3333333333333333333333333333' -and
        $sj.global.analysis.sampleCount -eq 8 -and $sj.global.analysis.distributionEntryCount -eq 8 -and
        $sj.result.distribution.returnedEntryCount -eq 3 -and $sj.result.distribution.returnedCombinationCount -eq 3 -and
        $sj.result.distribution.early.sampleCount -eq 5 -and $sj.result.distribution.late.sampleCount -eq 3) 'single local distribution retains original denominators'
    Check ($sj.coverage.notReturned[2].count -eq 5 -and $sj.coverage.returned.distributionEntries -eq 3 -and $sj.coverage.globalDistributionCountComputed) 'global and local distribution entry counts stay distinct'

    $duplicateNumeric = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-Voltage','1025,1000.0,1000.000') 'd4-duplicate-numeric-voltage' 3
    $multi = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-Voltage','1025,950,1000.0') 'd4-multi-exact'
    $mj=$multi.Json
    Check (($mj.selection.runtimeVoltages.requested -join ',') -ceq '1025,950,1000.0' -and
        (($mj.result.runtimeVoltages | ForEach-Object { $_.voltageMv }) -join ',') -ceq '950,1000' -and
        (($mj.result.settingNodes | ForEach-Object { $_.voltageMv }) -join ',') -ceq '950,1000,1025') 'multi exact preserves request but outputs original order'
    Check ($mj.result.runtimeVoltages[0].exactSettingNodeIndex -eq 1 -and $mj.result.runtimeVoltages[1].exactSettingNodeIndex -eq 2 -and
        $mj.result.settingNodes[2].exactRuntimeVoltage -eq $false -and $mj.result.settingNodes[2].unavailableReason -ceq 'no-exact-runtime-voltage' -and
        $null -eq $mj.result.settingNodes[2].exactRuntimeVoltageIndex) 'setting-only exact voltage remains a real unavailable node'
    Check ($null -eq $mj.result.distribution) 'ordinary detail omits distributions'

    $nodeOnly = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-Distribution','-View','Detail','-SettingNode','4,1') 'd4-setting-nodes-explicit'
    $nj=$nodeOnly.Json
    Check (($nj.selection.settingNodes.requested -join ',') -ceq '4,1' -and (($nj.result.settingNodes | ForEach-Object { $_.order }) -join ',') -ceq '1,4' -and
        (($nj.result.runtimeVoltages | ForEach-Object { $_.voltageMv }) -join ',') -ceq '950') 'setting nodes ordered and linked runtime returned'
    Check ($nj.result.runtimeVoltages[0].earlyCount -eq 15 -and $nj.result.runtimeVoltages[0].lateCount -eq 15 -and
        $nj.result.runtimeVoltages[0].earlySampleShare -ceq '0.0833333333333333333333333333' -and $nj.result.runtimeVoltages[0].lateSampleShare -ceq '0.0833333333333333333333333333' -and
        $nj.result.distribution.returnedEntryCount -eq 10 -and $nj.result.distribution.returnedCombinationCount -eq 10 -and $nj.result.distribution.early.sampleCount -eq 180 -and $nj.result.distribution.late.sampleCount -eq 180) 'setting-selected runtime uses global denominators'
    Check ($nj.result.settingNodes[1].exactRuntimeVoltage -eq $false -and $nj.result.settingNodes[1].earlyObservedMedianMHz -eq $null -and $nj.result.settingNodes[1].unavailableReason -ceq 'no-exact-runtime-voltage') 'unsampled selected setting node preserved'

    $runtimeOnly = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-View','Detail','-Voltage','975') 'd4-runtime-only-exact'
    Check (@($runtimeOnly.Json.result.runtimeVoltages).Count -eq 1 -and $runtimeOnly.Json.result.runtimeVoltages[0].voltageMv -ceq '975' -and
        $null -eq $runtimeOnly.Json.result.runtimeVoltages[0].exactSettingNodeIndex -and @($runtimeOnly.Json.result.settingNodes).Count -eq 0) 'runtime-only voltage stays real without setting node'
    $settingOnly = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-View','Detail','-Voltage','1040') 'd4-setting-only-exact'
    Check (@($settingOnly.Json.result.runtimeVoltages).Count -eq 0 -and @($settingOnly.Json.result.settingNodes).Count -eq 1 -and
        $settingOnly.Json.result.settingNodes[0].order -eq 4 -and $settingOnly.Json.result.settingNodes[0].exactRuntimeVoltage -eq $false -and
        $settingOnly.Json.result.settingNodes[0].unavailableReason -ceq 'no-exact-runtime-voltage') 'setting-only exact voltage returns node and unavailable observation'

    $range = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-Distribution','-View','Detail','-VoltageMin','900','-VoltageMax','925') 'd4-range-distribution'
    $rj=$range.Json
    Check ((($rj.result.runtimeVoltages | ForEach-Object { $_.voltageMv }) -join ',') -ceq '900,925' -and
        (($rj.result.settingNodes | ForEach-Object { $_.voltageMv }) -join ',') -ceq '' -and
        $rj.selection.runtimeVoltages.lowerBoundMv -ceq '900' -and $rj.selection.runtimeVoltages.upperBoundMv -ceq '925' -and $rj.selection.runtimeVoltages.inclusive) 'closed interval returns only actual runtime voltages'
    Check ($rj.result.distribution.returnedEntryCount -eq 20 -and $rj.result.distribution.returnedCombinationCount -eq 20 -and
        $rj.result.distribution.early.sampleCount -eq 180 -and $rj.result.distribution.late.sampleCount -eq 180 -and
        $rj.global.analysis.distributionEntryCount -eq 84 -and $rj.coverage.notReturned[2].count -eq 64) 'range distribution sparse actual entries only'
    $rangeWide = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-Distribution','-View','Detail','-VoltageMin','900','-VoltageMax','1050') 'd4-range-with-unsampled-node'
    $rw=$rangeWide.Json
    Check ((($rw.result.runtimeVoltages | ForEach-Object { $_.voltageMv }) -join ',') -ceq '900,925,950,975,1000,1025,1050' -and
        (($rw.result.settingNodes | ForEach-Object { $_.voltageMv }) -join ',') -ceq '950,1000,1025,1040' -and
        $rw.result.settingNodes[2].exactRuntimeVoltage -and $rw.result.settingNodes[2].earlyObservedMedianMHz -ceq '2640' -and
        $rw.result.settingNodes[2].lateObservedMedianMHz -ceq '2760' -and $rw.result.settingNodes[3].voltageMv -ceq '1040' -and
        $rw.result.settingNodes[3].exactRuntimeVoltage -eq $false -and $rw.result.settingNodes[3].unavailableReason -ceq 'no-exact-runtime-voltage') 'interval spans both sources without inventing points'
    $unsampledRange = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-Distribution','-View','Detail','-VoltageMin','1030','-VoltageMax','1045') 'd4-range-setting-only'
    Check (@($unsampledRange.Json.result.runtimeVoltages).Count -eq 0 -and @($unsampledRange.Json.result.settingNodes).Count -eq 1 -and
        $unsampledRange.Json.result.settingNodes[0].voltageMv -ceq '1040' -and $unsampledRange.Json.result.settingNodes[0].exactRuntimeVoltage -eq $false -and
        $unsampledRange.Json.result.distribution.returnedEntryCount -eq 0 -and $unsampledRange.Json.result.distribution.early.sampleCount -eq 180 -and
        $unsampledRange.Json.global.analysis.distributionEntryCount -eq 84) 'range containing only a setting node keeps unavailable observation and zero local distribution'

    $singleSided = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-View','Detail','-Voltage','1125') 'd4-late-only'
    Check ($singleSided.Json.result.runtimeVoltages[0].earlyCount -eq 0 -and $singleSided.Json.result.runtimeVoltages[0].lateCount -eq 3 -and
        $singleSided.Json.result.runtimeVoltages[0].earlySampleShare -ceq '0' -and $singleSided.Json.result.runtimeVoltages[0].common -eq $false -and
        $singleSided.Json.result.runtimeVoltages[0].unavailableReason -ceq 'missing-early-observation' -and $null -eq $singleSided.Json.result.runtimeVoltages[0].medianDeltaMHz) 'late-only observation keeps true zero count and missing early reason'
    $earlierOnly = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-Voltage','1050') 'd4-early-only'
    Check ($earlierOnly.Json.result.runtimeVoltages[0].earlyCount -eq 1 -and $earlierOnly.Json.result.runtimeVoltages[0].lateCount -eq 0 -and
        $earlierOnly.Json.result.runtimeVoltages[0].lateSampleShare -ceq '0' -and $earlierOnly.Json.result.runtimeVoltages[0].unavailableReason -ceq 'missing-late-observation') 'early-only observation keeps missing late semantics'

    $decimalOver = Invoke-VfQuery $decimalRuntime $decimalNodes @('-Simulated','-View','Detail','-VoltageMin','1000.125','-VoltageMax','1000.125') 'd4-decimal-equal-bounds'
    Check ($decimalOver.Json.result.runtimeVoltages[0].voltageMv -ceq '1000.125' -and @($decimalOver.Json.result.settingNodes).Count -eq 1 -and
        $decimalOver.Json.result.settingNodes[0].voltageMv -ceq '1000.125' -and $decimalOver.Json.result.runtimeVoltages[0].medianDeltaMHz -ceq '0.001' -and
        $decimalOver.Json.global.windows[0].temperature.meanC -ceq '0' -and $decimalOver.Json.global.windows[1].temperature.meanC -ceq '0') 'decimal closed interval includes exact endpoints and true zero temperature'
    $oddEven = Invoke-VfQuery $medianRuntime $null @('-Simulated','-View','Detail','-Voltage','1000') 'd4-odd-even'
    Check ($oddEven.Json.result.runtimeVoltages[0].earlyMedianMHz -ceq '3010' -and $oddEven.Json.result.runtimeVoltages[0].lateMedianMHz -ceq '3005' -and
        $oddEven.Json.result.runtimeVoltages[0].medianDeltaMHz -ceq '-5' -and $oddEven.Json.global.focus.earlyCount -eq 3 -and $oddEven.Json.global.focus.lateCount -eq 4) 'odd and even medians match original core'
    $tempView = Invoke-VfQuery $tempMixedRuntime $null @('-Simulated','-View','Overview') 'd4-temperature-partial-view'
    Check ($tempView.Json.global.windows[0].temperature.meanC -ceq '-2.75' -and $tempView.Json.global.windows[1].temperature.completeness -ceq 'partial' -and
        $tempView.Json.global.windows[1].temperature.observedCount -eq 1 -and $tempView.Json.global.windows[1].temperature.missingCount -eq 1 -and $null -eq $tempView.Json.global.windows[1].temperature.meanC) 'partial temperature remains window-local in new views'
    $tempNone = Invoke-VfQuery $tempMissingRuntime $null @('-Simulated','-View','Detail','-Voltage','1000') 'd4-temperature-missing-view'
    Check ($tempNone.Json.global.windows[0].temperature.completeness -ceq 'missing' -and $tempNone.Json.global.windows[0].temperature.meanC -eq $null -and
        $tempNone.Json.global.windows[1].temperature.completeness -ceq 'complete' -and $tempNone.Json.global.windows[1].temperature.meanC -ceq '0' -and $tempNone.Json.result.runtimeVoltages[0].common) 'missing temperatures do not erase voltage analysis'
    $gapView = Invoke-VfQuery $gapRuntime $null @('-Simulated','-Distribution','-View','Detail','-Voltage','1000') 'd4-gap-view'
    Check ($gapView.Json.global.windows[0].firstObservedSecond -eq 0 -and $gapView.Json.global.windows[0].lastObservedSecond -eq 9999998 -and
        $gapView.Json.global.windows[1].firstObservedSecond -eq 9999999 -and $gapView.Json.global.analysis.sampleCount -eq 3 -and
        $gapView.Json.result.runtimeVoltages[0].earlyCount -eq 2 -and $gapView.Json.result.runtimeVoltages[0].lateCount -eq 1 -and
        $gapView.Json.result.distribution.returnedEntryCount -eq 3) 'gaps retain observed bounds and add no samples'

    $tieView = Invoke-VfQuery $tieRuntime $null @('-Simulated','-View','Detail','-Voltage','1000') 'd4-focus-outside-range-and-tie'
    Check ($tieView.Json.global.focus.voltageMv -ceq '950' -and $tieView.Json.global.focus.combinedSampleCount -eq 4 -and
        $tieView.Json.global.analysis.focusSelection.voltageIndex -eq 1 -and @($tieView.Json.result.runtimeVoltages).Count -eq 1 -and
        $tieView.Json.result.runtimeVoltages[0].voltageMv -ceq '1000') 'local selection never replaces lower-voltage tied global focus'
    $noCommonView = Invoke-VfQuery $noCommonRuntime $null @('-Simulated','-Distribution','-View','Overview') 'd4-no-common-overview'
    Check ($null -eq $noCommonView.Json.global.focus -and $noCommonView.Json.global.analysis.focusSelection.unavailableReason -ceq 'no-common-voltage' -and
        $noCommonView.Json.global.analysis.commonVoltageCount -eq 0 -and $noCommonView.Json.global.analysis.earlyOnlyVoltageCount -eq 1 -and
        $noCommonView.Json.global.analysis.lateOnlyVoltageCount -eq 1 -and $noCommonView.Json.global.analysis.distributionEntryCount -eq 2) 'no common voltage keeps two real single-sided objects'
    $noCommonDetail = Invoke-VfQuery $noCommonRuntime $null @('-Simulated','-Distribution','-View','Detail','-AllVoltages') 'd4-no-common-detail'
    Check (@($noCommonDetail.Json.result.runtimeVoltages).Count -eq 2 -and $noCommonDetail.Json.result.distribution.returnedEntryCount -eq 2 -and
        $noCommonDetail.Json.result.runtimeVoltages[0].unavailableReason -ceq 'missing-late-observation' -and
        $noCommonDetail.Json.result.runtimeVoltages[1].unavailableReason -ceq 'missing-early-observation' -and $noCommonDetail.Json.coverage.wholeInputObjectsSelected) 'no-common detail preserves single-sided rows and distributions'

    $runtimeCatalog = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-View','Detail','-Catalog','RuntimeVoltage','-CatalogStart','2','-CatalogCount','3') 'd4-runtime-catalog'
    $rc=$runtimeCatalog.Json
    Check (($rc.PSObject.Properties.Name -join ',') -ceq 'queryVersion,kind,view,evidenceVersion,declarations,selection,result,coverage,limitations' -and
        $rc.selection.kind -ceq 'catalog' -and $rc.selection.catalog -ceq 'runtimeVoltage' -and $rc.selection.range.start -eq 2 -and $rc.selection.range.count -eq 3) 'runtime catalog shape'
    Check ((($rc.result.entries | ForEach-Object { $_.voltageMv }) -join ',') -ceq '925,950,975' -and
        (($rc.result.entries | ForEach-Object { $_.index }) -join ',') -ceq '2,3,4' -and $rc.result.entries[0].earlyObserved -and $rc.result.entries[0].lateObserved -and $rc.result.entries[0].common) 'runtime catalog original indexes and window presence'
    Check (($rc.result.entries[0].PSObject.Properties.Name -join ',') -ceq 'index,voltageMv,earlyObserved,lateObserved,common,earlyCount,lateCount' -and
        -not ($rc.result.entries[0].PSObject.Properties.Name -contains 'earlyMedianMHz') -and -not ($rc.result.entries[0].PSObject.Properties.Name -contains 'earlySampleShare')) 'runtime catalog is a lightweight projection'
    Check ($rc.coverage.totalCount -eq 10 -and $rc.coverage.returnedStart -eq 2 -and $rc.coverage.returnedEnd -eq 4 -and $rc.coverage.returnedCount -eq 3 -and
        $rc.coverage.hasMore -and $rc.coverage.nextStart -eq 5 -and $rc.coverage.notReturned[0].count -eq 7 -and $rc.coverage.furtherQueries.nextRange.catalogStart -eq 5) 'runtime catalog pagination contract'
    $runtimeCatalog2 = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-View','Detail','-Catalog','RuntimeVoltage','-CatalogStart','9','-CatalogCount','10') 'd4-runtime-catalog-tail'
    Check ((($runtimeCatalog2.Json.result.entries | ForEach-Object { $_.voltageMv }) -join ',') -ceq '1100,1125' -and $runtimeCatalog2.Json.result.entries[1].earlyObserved -eq $false -and
        $runtimeCatalog2.Json.result.entries[1].lateObserved -and -not $runtimeCatalog2.Json.coverage.hasMore -and $null -eq $runtimeCatalog2.Json.coverage.nextStart -and
        $runtimeCatalog2.Json.coverage.notReturned[0].count -eq 8) 'runtime catalog tail is complete and explicit'
    $runtimeCatalogWhole = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-View','Detail','-Catalog','RuntimeVoltage','-CatalogCount','100000') 'd4-runtime-catalog-whole'
    Check (@($runtimeCatalogWhole.Json.result.entries).Count -eq 10 -and -not $runtimeCatalogWhole.Json.coverage.hasMore) 'runtime catalog has no count cap or silent truncation'
    $settingCatalog = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-View','Detail','-Catalog','SettingNode','-CatalogStart','2','-CatalogCount','1') 'd4-setting-catalog'
    $sc=$settingCatalog.Json
    Check (($sc.result.entries[0].PSObject.Properties.Name -join ',') -ceq 'index,voltageMv,aSettingMHz,bSettingMHz,settingDeltaMHz,exactRuntimeVoltage,earlyObserved,lateObserved' -and
        $sc.result.entries[0].index -eq 2 -and $sc.result.entries[0].voltageMv -ceq '1000' -and $sc.result.entries[0].settingDeltaMHz -ceq '135' -and
        $sc.result.entries[0].exactRuntimeVoltage -and $sc.coverage.totalCount -eq 4 -and $sc.coverage.hasMore -and $sc.coverage.nextStart -eq 3) 'setting catalog is ordered and lightweight'
    $catalogPast = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-View','Detail','-Catalog','RuntimeVoltage','-CatalogStart','99','-CatalogCount','5') 'd4-catalog-past-end'
    Check ($catalogPast.Json.coverage.status -ceq 'not-found' -and @($catalogPast.Json.result.entries).Count -eq 0 -and
        $catalogPast.Json.coverage.totalCount -eq 10 -and $catalogPast.Json.coverage.returnedCount -eq 0 -and $null -eq $catalogPast.Json.coverage.returnedStart -and
        $catalogPast.Json.coverage.notReturned[0].count -eq 10) 'catalog past end reports real total without failure'
    $emptyCatalog = Invoke-VfQuery $mainRuntime $null @('-Simulated','-View','Detail','-Catalog','SettingNode','-CatalogCount','4') 'd4-empty-setting-catalog'
    Check ($emptyCatalog.Json.coverage.status -ceq 'not-found' -and $emptyCatalog.Json.coverage.totalCount -eq 0 -and @($emptyCatalog.Json.result.entries).Count -eq 0) 'absent nodes yield empty setting catalog'

    $limitRows=[Collections.Generic.List[string]]::new()
    $limitRows.Add($head)
    $limitSec=0
    $limitRows.Add("B,1,$limitSec,950,3000,20"); $limitSec++
    for ($i=0; $i -lt 32767; $i++) { $limitRows.Add("B,1,$limitSec,1000,$(1000+$i),20"); $limitSec++ }
    $limitRows.Add("B,2,$limitSec,950,2990,21"); $limitSec++
    $limitRows.Add("B,2,$limitSec,1000,40000,21")
    $limitRuntime=$limitRows -join $nl
    Check ([Text.Encoding]::UTF8.GetByteCount($limitRuntime) -lt 1048576) 'distribution boundary fixture stays within original input limit'
    $limitFull = Invoke-VfQuery $limitRuntime $null @('-Simulated','-Distribution','-View','Full') 'd4-global-distribution-over-full-limit' 2
    $limitOverview = Invoke-VfQuery $limitRuntime $null @('-Simulated','-Distribution','-View','Overview') 'd4-global-distribution-overview-count-only'
    Check ($limitOverview.Json.global.analysis.sampleCount -eq 32770 -and $limitOverview.Json.global.analysis.distributionEntryCount -eq 32770 -and
        $limitOverview.Json.global.analysis.distributionCombinationCount -eq 32770 -and $limitOverview.Json.coverage.returned.distributionEntries -eq 0 -and
        $limitOverview.Json.coverage.notReturned[2].count -eq 32770) 'Overview reports a global count above the Full DTO cap without materializing entries'
    $limitSmall = Invoke-VfQuery $limitRuntime $null @('-Simulated','-Distribution','-View','Detail','-Voltage','950') 'd4-local-distribution-under-global-cap'
    Check ($limitSmall.Json.global.analysis.distributionEntryCount -eq 32770 -and $limitSmall.Json.result.distribution.returnedEntryCount -eq 2 -and
        $limitSmall.Json.result.distribution.early.sampleCount -eq 32768 -and $limitSmall.Json.result.distribution.late.sampleCount -eq 2 -and
        $limitSmall.Json.coverage.notReturned[2].count -eq 32768) 'selected local distribution may stay bounded while true global count exceeds Full cap'
    $limitExact = Invoke-VfQuery $limitRuntime $null @('-Simulated','-Distribution','-View','Detail','-Voltage','1000') 'd4-local-distribution-exact-boundary'
    Check ($limitExact.Json.result.distribution.returnedEntryCount -eq 32768 -and $limitExact.Json.result.distribution.returnedCombinationCount -eq 32768 -and
        $limitExact.Json.coverage.returned.distributionEntries -eq 32768 -and $limitExact.Json.coverage.notReturned[2].count -eq 2 -and
        $limitExact.Json.result.distribution.early.sampleCount -eq 32768 -and $limitExact.Json.result.distribution.late.sampleCount -eq 2) 'local distribution accepts exactly 32768 returned entries'
    $limitAll = Invoke-VfQuery $limitRuntime $null @('-Simulated','-Distribution','-View','Detail','-AllVoltages') 'd4-local-distribution-over-limit' 2
    $voltageLimitOverview = Invoke-VfQuery $overVoltageRuntime $null @('-Simulated','-View','Overview') 'd4-runtime-voltage-bound-overview' 2
    $voltageLimitCatalog = Invoke-VfQuery $overVoltageRuntime $null @('-Simulated','-View','Detail','-Catalog','RuntimeVoltage','-CatalogCount','1') 'd4-runtime-voltage-bound-catalog' 2

    $ev1 = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-View','Overview') 'd4-evidence-base'
    $ev2 = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-View','Detail','-Voltage','900') 'd4-evidence-other-query'
    Check ($ev1.Json.evidenceVersion.value -ceq $ev2.Json.evidenceVersion.value -and $ev1.Json.evidenceVersion.inputBytes -eq ([Text.Encoding]::UTF8.GetByteCount($mainRuntime)+[Text.Encoding]::UTF8.GetByteCount($mainNodes)) -and
        $ev1.Json.evidenceVersion.canonical -ceq 'role-tagged-length-prefixed-raw-input-bytes-v1') 'evidence independent of range but covers raw input sizes'
    $evExpected = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-View','Overview','-ExpectedEvidenceVersion',$ev1.Json.evidenceVersion.value) 'd4-evidence-expected-match'
    Check ($evExpected.Json.evidenceVersion.value -ceq $ev1.Json.evidenceVersion.value) 'expected evidence accepts identical inputs'
    $runtimeChanged = Invoke-VfQuery $mainRuntime.Replace('2970','2971') $mainNodes @('-Simulated','-View','Overview') 'd4-evidence-runtime-byte-change'
    Check ($runtimeChanged.Json.evidenceVersion.value -cne $ev1.Json.evidenceVersion.value -and $runtimeChanged.Json.evidenceVersion.inputBytes -eq $ev1.Json.evidenceVersion.inputBytes) 'same-length runtime content change changes evidence'
    $nodeChanged = Invoke-VfQuery $mainRuntime $mainNodes.Replace('2865','2866') @('-Simulated','-View','Overview') 'd4-evidence-node-byte-change'
    Check ($nodeChanged.Json.evidenceVersion.value -cne $ev1.Json.evidenceVersion.value -and $nodeChanged.Json.evidenceVersion.inputBytes -eq $ev1.Json.evidenceVersion.inputBytes) 'same-length setting-node content change changes evidence'
    $noNodesEvidence = Invoke-VfQuery $mainRuntime $null @('-Simulated','-View','Overview') 'd4-evidence-node-removed'
    Check ($noNodesEvidence.Json.evidenceVersion.value -cne $ev1.Json.evidenceVersion.value -and $noNodesEvidence.Json.evidenceVersion.inputBytes -lt $ev1.Json.evidenceVersion.inputBytes) 'removing settings changes evidence and byte accounting'
    $staleEvidence = Invoke-VfQuery $mainRuntime $mainNodes.Replace('2865','2866') @('-Simulated','-View','Overview','-ExpectedEvidenceVersion',$ev1.Json.evidenceVersion.value) 'd4-evidence-stale' 4
    $badExpected = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-View','Overview','-ExpectedEvidenceVersion','sha256:ABC') 'd4-evidence-format-invalid' 3
    $expectedOnFull = Invoke-VfQuery $mainRuntime $mainNodes @('-Simulated','-View','Full','-ExpectedEvidenceVersion',$ev1.Json.evidenceVersion.value) 'd4-evidence-full-invalid' 3

    # F1: caller declarations are present on every successful new response,
    # including not-found, and never change the input-byte evidenceVersion.
    $declFalseNodes = Invoke-VfQuery $mainRuntime $mainNodes @('-View','Detail','-Voltage','1000') 'r11-declarations-false-nodes'
    Check ($declFalseNodes.Json.declarations.simulated -eq $false -and $declFalseNodes.Json.declarations.matchedWorkloadDeclared -eq $true -and
        $declFalseNodes.Json.declarations.settingsProvided -eq $true -and $declFalseNodes.Json.declarations.distributionRequested -eq $false -and
        $declFalseNodes.Json.evidenceVersion.value -ceq $mainOverview.Json.evidenceVersion.value) 'Simulated false and different query/distribution keep caller declarations distinct from identical input evidence'
    $declFalseNoNodesDist = Invoke-VfQuery $mainRuntime $null @('-View','Detail','-Voltage','1000','-Distribution') 'r11-declarations-false-no-nodes-distribution'
    Check ($declFalseNoNodesDist.Json.declarations.simulated -eq $false -and $declFalseNoNodesDist.Json.declarations.settingsProvided -eq $false -and
        $declFalseNoNodesDist.Json.declarations.distributionRequested -eq $true) 'false simulated, absent settings and requested distribution reported literally'
    $declTrueNoNodesNoDist = Invoke-VfQuery $mainRuntime $null @('-Simulated','-View','Detail','-Voltage','1000') 'r11-declarations-true-no-nodes-no-distribution'
    Check ($declTrueNoNodesNoDist.Json.declarations.simulated -eq $true -and $declTrueNoNodesNoDist.Json.declarations.settingsProvided -eq $false -and
        $declTrueNoNodesNoDist.Json.declarations.distributionRequested -eq $false) 'true simulated does not invent settings or distribution requests'
    $declOverviewFalse = Invoke-VfQuery $mainRuntime $null @('-View','Overview') 'r11-declarations-overview-false'
    Check ($declOverviewFalse.Json.declarations.simulated -eq $false -and $declOverviewFalse.Json.declarations.settingsProvided -eq $false -and
        $declOverviewFalse.Json.declarations.distributionRequested -eq $false) 'overview retains false declarations'
    $declCatalogFalse = Invoke-VfQuery $mainRuntime $mainNodes @('-View','Detail','-Catalog','RuntimeVoltage','-CatalogCount','1') 'r11-declarations-catalog-false'
    Check ($declCatalogFalse.Json.declarations.simulated -eq $false -and $declCatalogFalse.Json.declarations.settingsProvided -eq $true) 'catalog reports caller false and actual settings presence'
    $declNotFoundFalse = Invoke-VfQuery $mainRuntime $mainNodes @('-View','Detail','-VoltageMin','1200','-VoltageMax','1300') 'r11-declarations-not-found-false'
    Check ($declNotFoundFalse.Json.coverage.status -ceq 'not-found' -and $declNotFoundFalse.Json.declarations.simulated -eq $false -and
        $declNotFoundFalse.Json.declarations.settingsProvided -eq $true -and $declNotFoundFalse.Json.declarations.distributionRequested -eq $false) 'legal not-found retains declarations'
    $declAbsentNode = Invoke-VfQuery $mainRuntime $null @('-Simulated','-View','Detail','-SettingNode','1') 'r11-declarations-absent-node-not-found'
    Check ($declAbsentNode.Json.coverage.status -ceq 'not-found' -and $declAbsentNode.Json.declarations.settingsProvided -eq $false) 'node-selector not-found reports absent settings truthfully'

    $allV = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-View','Detail','-AllVoltages') 'd4-all-runtime-voltages'
    Check (@($allV.Json.result.runtimeVoltages).Count -eq 10 -and @($allV.Json.result.settingNodes).Count -eq 3 -and
        -not $allV.Json.coverage.wholeInputObjectsSelected -and $allV.Json.coverage.notReturned[1].count -eq 1) 'AllVoltages selects every runtime object plus exact node links only'
    $allN = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-View','Detail','-AllSettingNodes') 'd4-all-setting-nodes'
    Check (@($allN.Json.result.settingNodes).Count -eq 4 -and @($allN.Json.result.runtimeVoltages).Count -eq 3 -and
        -not $allN.Json.coverage.wholeInputObjectsSelected -and $allN.Json.coverage.notReturned[0].count -eq 7) 'AllSettingNodes selects every node plus exact runtime links only'
    $nodeAbsent = Invoke-VfQuery $mainRuntime $null @('-Simulated','-Distribution','-View','Detail','-Voltage','1000') 'd4-detail-without-nodes'
    Check ($null -eq $nodeAbsent.Json.result.runtimeVoltages[0].exactSettingNodeIndex -and @($nodeAbsent.Json.result.settingNodes).Count -eq 0 -and
        -not $nodeAbsent.Json.global.focus.exactSettingNodeAvailable -and $null -eq $nodeAbsent.Json.global.focus.exactSettingNode -and
        $nodeAbsent.Json.global.analysis.settingNodeCount -eq 0 -and $nodeAbsent.Json.result.distribution.returnedEntryCount -eq 4) 'detail works without nodes and keeps focus linkage unavailable'

    $unknownVoltage = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-View','Detail','-Voltage','1010') 'd4-unknown-voltage'
    Check ($unknownVoltage.Json.coverage.status -ceq 'not-found' -and $null -eq $unknownVoltage.Json.result -and
        $unknownVoltage.Json.coverage.unresolvedSelectors[0].kind -ceq 'voltage-mv' -and $unknownVoltage.Json.coverage.unresolvedSelectors[0].value -ceq '1010' -and
        $unknownVoltage.Json.global.analysis.sampleCount -eq 360) 'unknown legal voltage is a successful not-found with global context'
    $mixed = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-View','Detail','-Voltage','1000,1010') 'd4-mixed-known-unknown-voltage'
    Check ($mixed.Json.coverage.status -ceq 'not-found' -and $null -eq $mixed.Json.result -and
        ($mixed.Json.selection.runtimeVoltages.matchedIndexes -join ',') -ceq '5' -and @($mixed.Json.selection.settingNodes.matchedIndexes).Count -eq 1 -and
        $mixed.Json.coverage.returned.runtimeVoltages -eq 0 -and $mixed.Json.coverage.returned.settingNodes -eq 0) 'mixed known and unknown exact selectors never return partial detail'
    $emptyRange = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-Distribution','-View','Detail','-VoltageMin','1200','-VoltageMax','1300') 'd4-empty-range'
    Check ($emptyRange.Json.coverage.status -ceq 'not-found' -and $null -eq $emptyRange.Json.result -and $emptyRange.Json.coverage.emptyReason -ceq 'no-matching-object' -and
        $emptyRange.Json.global.analysis.distributionEntryCount -eq 84) 'range with no objects returns no partial projection but reports global distribution count'
    $unknownNode = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-View','Detail','-SettingNode','99') 'd4-unknown-setting-node'
    Check ($unknownNode.Json.coverage.status -ceq 'not-found' -and $null -eq $unknownNode.Json.result -and
        $unknownNode.Json.coverage.unresolvedSelectors[0].kind -ceq 'setting-node-index' -and $unknownNode.Json.coverage.unresolvedSelectors[0].value -ceq '99') 'unknown setting-node index returns structured not-found'
    $mixedNode = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-View','Detail','-SettingNode','1,99') 'd4-mixed-known-unknown-setting-node'
    Check ($mixedNode.Json.coverage.status -ceq 'not-found' -and $null -eq $mixedNode.Json.result -and
        ($mixedNode.Json.selection.settingNodes.matchedIndexes -join ',') -ceq '1') 'mixed known and unknown setting nodes return no partial detail'
    $absentNode = Invoke-VfQuery $mainRuntime $null @('-Simulated','-View','Detail','-SettingNode','1') 'd4-setting-node-when-nodes-absent'
    Check ($absentNode.Json.coverage.status -ceq 'not-found' -and $null -eq $absentNode.Json.result -and $absentNode.Json.global.analysis.settingNodeCount -eq 0) 'node selector with no node input is structured not-found'
    $hugeNode = Invoke-VfQuery $mainRuntime $viewNodes @('-Simulated','-View','Detail','-SettingNode','999999999999999999999999999999') 'd4-huge-setting-node-index'
    Check ($hugeNode.Json.coverage.status -ceq 'not-found' -and $hugeNode.Json.coverage.unresolvedSelectors[0].value -ceq '999999999999999999999999999999') 'out-of-range integer selector does not overflow'

    $invalidView = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Auto') 'd4-invalid-view-auto' 3
    $invalidCase = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','overview') 'd4-invalid-view-case' 3
    $invalidOverview = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Overview','-Voltage','1000') 'd4-invalid-overview-selector' 3
    $invalidFull = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Full','-Voltage','1000') 'd4-invalid-full-selector' 3
    $invalidNoSelector = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail') 'd4-invalid-detail-no-selector' 3
    $invalidZero = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-Voltage','0') 'd4-invalid-voltage-zero' 3
    $invalidNegative = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-Voltage','-1') 'd4-invalid-voltage-negative' 3
    $invalidLarge = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-Voltage','100000') 'd4-invalid-voltage-range' 3
    $invalidPrecision = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-Voltage','1000.0001') 'd4-invalid-voltage-precision' 3
    $invalidText = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-Voltage','1e3') 'd4-invalid-voltage-text' 3
    $invalidDuplicate = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-Voltage','1000,1000') 'd4-invalid-duplicate-voltage' 3
    $invalidEmptyToken = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-Voltage','1000,,950') 'd4-invalid-empty-voltage-token' 3
    $invalidReversed = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-VoltageMin','1000','-VoltageMax','950') 'd4-invalid-inverted-range' 3
    $invalidHalf = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-VoltageMin','950') 'd4-invalid-half-range' 3
    $invalidRangeMix = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-Voltage','1000','-VoltageMin','950','-VoltageMax','1050') 'd4-invalid-range-list-mix' 3
    $invalidAllMix = Invoke-VfQuery $fixture $mainNodes @('-Simulated','-View','Detail','-AllVoltages','-Voltage','1000') 'd4-invalid-all-list-mix' 3
    $invalidAllNodesMix = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-AllSettingNodes','-SettingNode','1') 'd4-invalid-all-node-mix' 3
    $invalidNodeZero = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-SettingNode','0') 'd4-invalid-node-zero' 3
    $invalidNodeLeading = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-SettingNode','01') 'd4-invalid-node-leading-zero' 3
    $invalidNodeDuplicate = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-SettingNode','1,1') 'd4-invalid-node-duplicate' 3
    $invalidCatalogName = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-Catalog','Voltage','-CatalogCount','1') 'd4-invalid-catalog-name' 3
    $invalidCatalogMissing = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-Catalog','RuntimeVoltage') 'd4-invalid-catalog-count-missing' 3
    $invalidCatalogZero = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-Catalog','RuntimeVoltage','-CatalogCount','0') 'd4-invalid-catalog-count-zero' 3
    $invalidCatalogMix = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-Catalog','RuntimeVoltage','-CatalogCount','1','-Voltage','1000') 'd4-invalid-catalog-selector-mix' 3
    $invalidCatalogDist = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-Catalog','RuntimeVoltage','-CatalogCount','1','-Distribution') 'd4-invalid-catalog-distribution' 3
    $invalidOrphanStart = Invoke-VfQuery $fixture $viewNodes @('-Simulated','-View','Detail','-Voltage','1000','-CatalogStart','2') 'd4-invalid-orphan-catalog-start' 3

    $svgQueryFixture = Write-SummaryFixture 'd4-svg-query-invalid' $fixture $mainNodes
    $svgQueryRun = Invoke-ManagedSummary @('-Path',$svgQueryFixture.Path,'-MatchedWorkload','-View','Overview')
    Check ($svgQueryRun.Code -eq 3 -and $svgQueryRun.Stdout.Count -eq 0 -and $svgQueryRun.TreeEqual -and
        $svgQueryRun.Stderr.Trim() -ceq 'V/F comparison query rejected. Check view and selectors.') 'new view without SummaryOnly is rejected with query protocol and no side effects'

    Write-Output 'PASS V/F comparison'
} finally {
    Remove-Item -LiteralPath $dir -Force -Recurse
}
