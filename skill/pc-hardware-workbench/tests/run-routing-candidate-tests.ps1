#Requires -Version 7.0
# Run in a disposable writable test environment. No hardware access or network.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$bin = Join-Path (Split-Path $PSScriptRoot -Parent) 'scripts'
$dir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $dir
function Check-RoutingCase($ok,[string]$label) {
    if (!$ok) { throw "FAIL $label" }
}
function Invoke-RouteProbe([string]$scriptName,[string[]]$argv,[int]$expected=0) {
    $text = & pwsh -NoProfile -NonInteractive -File (Join-Path $bin $scriptName) @argv 2>$null
    Check-RoutingCase ($LASTEXITCODE -eq $expected) "$scriptName exit $LASTEXITCODE expected $expected"
    if ($expected -eq 0) { return ($text -join [Environment]::NewLine | ConvertFrom-Json) }
    Check-RoutingCase (!$text) 'rejected input should not emit results'
}
function Check-CompactResult([string]$scriptName,[string[]]$argv) {
    $file = Join-Path $bin $scriptName
    $plain = @(& pwsh -NoProfile -NonInteractive -File $file @argv)
    Check-RoutingCase ($LASTEXITCODE -eq 0 -and $plain.Count -gt 1) "$scriptName pretty JSON"
    $small = @(& pwsh -NoProfile -NonInteractive -File $file @argv -CompactJson)
    Check-RoutingCase ($LASTEXITCODE -eq 0 -and $small.Count -eq 1) "$scriptName compact JSON"
    $a = ($plain -join "`n") | ConvertFrom-Json
    $b = $small[0] | ConvertFrom-Json
    if ($scriptName -eq 'analyze-presentmon.ps1') {
        Check-RoutingCase ($a.source.analyzedAt -and $b.source.analyzedAt) 'both analysis times'
        $b.source.analyzedAt = $a.source.analyzedAt
    }
    Check-RoutingCase (($a | ConvertTo-Json -Depth 30 -Compress) -ceq
        ($b | ConvertTo-Json -Depth 30 -Compress)) "$scriptName full result parity"
    Check-RoutingCase ($small[0].Length -lt ($plain -join "`n").Length) "$scriptName smaller output"
}
Push-Location $dir
try {
    $schema = 'run,profile,scene,resolution,upscaling,frame_generation,seconds,avg_fps,avg_board_power_W'
    $one = '1,A,PrivateScene,2560x1440,Quality,Off,90,100,325'
    $two = '2,B,PrivateScene,2560x1440,Balanced,Off,90,106,290'
    $reader = 'read-run-summary.ps1'
    $good = @($schema,$one,$two)
    $good | Set-Content private.csv -Encoding utf8BOM
    $result = Invoke-RouteProbe $reader @('-FileName','private.csv')
    Check-RoutingCase ($result.SchemaVersion -ceq 'run-summary-v1' -and $result.ReaderVersion -ceq '1.0.0') 'reader contract'
    @('profile,fps,power_w','low,98,200') | Set-Content ordinary.csv
    Invoke-RouteProbe $reader @('-FileName','ordinary.csv') 2
    @('avg_fps,seconds,profile,scene,run,resolution,upscaling,frame_generation,avg_board_power_W',
      '121.5,60,Stock,Field,7,1920x1080,Native,Off,186.5') | Set-Content reordered.csv
    $alt = Invoke-RouteProbe $reader @('-FileName','reordered.csv')
    Check-RoutingCase ($alt.Rows[0].avg_fps -eq 121.5 -and $alt.Rows[0].group -eq 1 -and $null -eq $alt.Rows[0].profileAB) 'alternate order, redacted profile'
    Check-RoutingCase ($result.SourceSha256 -eq (Get-FileHash private.csv).Hash -and $result.SourceBytes -eq (Get-Item private.csv).Length) 'source'
    Check-RoutingCase ($result.Rows.Count -eq 2 -and $result.Rows[1].upscaling -eq 'Balanced' -and ($result | ConvertTo-Json -Depth 6) -notmatch 'PrivateScene|private.csv') 'redaction'
    foreach ($bad in @($one.Replace('325',''),$one.Replace('325','=10'),$one.Replace('PrivateScene','[link]'),$one.Replace('A,',"A`t,"))) {
        @($schema,$bad) | Set-Content bad.csv
        Invoke-RouteProbe $reader @('-FileName','bad.csv') 2
    }
    @($schema,$one,$one) | Set-Content bad.csv
    Invoke-RouteProbe $reader @('-FileName','bad.csv') 2
    ('a' * 65537) | Set-Content bad.csv
    Invoke-RouteProbe $reader @('-FileName','bad.csv') 2
    $many = foreach ($i in 1..201) { "$i,A,Scene,2560x1440,Quality,Off,90,100,325" }
    (@($schema) + $many) | Set-Content bad.csv
    Invoke-RouteProbe $reader @('-FileName','bad.csv') 2
    [IO.File]::WriteAllBytes((Join-Path $dir 'bad.csv'),[byte[]](0xc3,0x28))
    Invoke-RouteProbe $reader @('-FileName','bad.csv') 2
    Invoke-RouteProbe $reader @('-FileName','../private.csv') 2
    if ($IsWindows) {
        $policy = & pwsh -NoProfile -NonInteractive -ExecutionPolicy Restricted -Command Get-ExecutionPolicy
        if ($policy -eq 'Restricted') {
            $out = & pwsh -NoProfile -NonInteractive -ExecutionPolicy Restricted -File (Join-Path $bin $reader) -FileName private.csv 2>$null
            Check-RoutingCase ($LASTEXITCODE -ne 0 -and !$out) 'restricted policy'
        } else { Write-Warning 'SKIP Restricted probe overridden by host policy' }
    }
    $linked = $false
    try {
        $null = New-Item -ItemType SymbolicLink -Path link.csv -Target (Join-Path $dir 'private.csv')
        $linked = $true
    } catch { Write-Warning 'SKIP symlink creation unavailable' }
    if ($linked) { Invoke-RouteProbe $reader @('-FileName','link.csv') 2 }

    @('Date,Time,GPU Power [W]','2026-01-01,00:00:00,490','2026-01-01,00:00:01,400',
      '2026-01-01,00:00:02,401','2026-01-01,00:00:03,','2026-01-01,00:00:04,6000',
      '2026-01-01,00:00:05,399') | Set-Content samples.csv
    Invoke-RouteProbe $reader @('-FileName','samples.csv') 2
    $opts = @('-Path','samples.csv','-Format','Json','-WarmupRows','1','-ThresholdMetric','GPU power (W)','-ThresholdValue','400','-ThresholdOperator')
    foreach ($op in 'gt','ge','lt','le') {
        $a = Invoke-RouteProbe 'analyze-telemetry.ps1' ($opts + $op)
        Check-RoutingCase ($a.AnalyzerVersion -eq '1.3.0') 'telemetry contract'
        $m = $a.Metrics | Where-Object Metric -eq 'GPU power (W)'
        $expect = if ($op -in 'gt','lt') { 1 } else { 2 }
        Check-RoutingCase ($m.Samples -eq 3 -and $m.Mean -eq 400 -and $m.Threshold.Count -eq $expect) "same sample set $op"
    }
    Check-CompactResult 'analyze-telemetry.ps1' ($opts + @('gt','-HideFileName','-IncludeChartData'))
    Invoke-RouteProbe 'analyze-telemetry.ps1' @('-Path','samples.csv','-Format','Markdown','-CompactJson') 2
    Invoke-RouteProbe 'analyze-telemetry.ps1' @('-Path','samples.csv','-Format','ChartData','-CompactJson') 2
    Invoke-RouteProbe 'analyze-telemetry.ps1' @('-Path','samples.csv','-ThresholdValue','400') 2
    @('Application,ProcessID,SwapChainAddress,TimeInSeconds,msBetweenPresents',
      'Game.exe,004,0x00a,0.01,20','game.exe,4,0xA,0.02,22','game.exe,4,0xA,0.03,0',
      'game.exe,5,0xA,0.04,90','game.exe,4,0xB,0.05,90','other.exe,4,0xA,0.06,90') | Set-Content trace.csv
    $pm = @('-InputPath','trace.csv','-ProcessName','GAME.EXE','-ProcessId','4','-CountAboveMs','20','-SwapChainAddress')
    $r = Invoke-RouteProbe 'analyze-presentmon.ps1' ($pm+'0xA')
    Check-RoutingCase ($r.analysis.averageFrameTimeMs -eq 21 -and $r.analysis.strictlyAbove.count -eq 1 -and $r.scope.identifierFilter.excludedRowsWithinProcessName -eq 2) 'exact stream'
    Check-CompactResult 'analyze-presentmon.ps1' ($pm + '0xA')
    $pmScript = 'analyze-presentmon.ps1'
    Invoke-RouteProbe $pmScript @('-InputPath','trace.csv','-Format','Markdown','-SummaryOnly') 2
    Invoke-RouteProbe $pmScript ($pm + @('0xF','-SummaryOnly')) 2
    $summaryArgs = $pm + @('0xA','-SummaryOnly')
    Check-CompactResult $pmScript $summaryArgs
    $targetSummary = Invoke-RouteProbe $pmScript $summaryArgs
    Check-RoutingCase ($targetSummary.analysis.strictlyAbove.count -eq 1 -and
        $targetSummary.scope.identifierFilter.excludedRowsWithinProcessName -eq 2 -and
        $targetSummary.analysis.averageFrameTimeMs -eq 21) 'summary exact stream and threshold'

    $many = @('Application,ProcessID,SwapChainAddress,TimeInSeconds,msBetweenPresents')
    foreach ($i in 1..240) {
        $interval = if ($i % 4 -eq 0) { 80 } else { 10 }
        $id = if ($i -gt 120) { 6 } else { 4 }
        $many += "Game.exe,$id,0xA,$i,$interval"
    }
    $many | Set-Content many.csv
    $allArgs = @('-InputPath','many.csv','-Format','Json','-CompactJson','-CountAboveMs','25')
    $full = Invoke-RouteProbe $pmScript $allArgs
    $brief = Invoke-RouteProbe $pmScript ($allArgs + '-SummaryOnly')
    Check-RoutingCase ($full.schemaVersion -eq 1 -and $full.spikeClusters.Count -gt 1 -and
        $full.topSpikes.Count -gt 0 -and $full.warnings.Count -gt 0) 'full spike and scope evidence'
    Check-RoutingCase ($brief.summaryVersion -eq 1 -and $brief.analysis.strictlyAbove.count -eq 60 -and
        $brief.source.validFrameCount -eq 240 -and $brief.scope.processIds.Count -eq 2) 'unfiltered summary'
    foreach ($field in 'topSpikes','spikeClusters','schemaVersion') {
        Check-RoutingCase ($brief.PSObject.Properties.Name -notcontains $field) "summary omits $field"
    }
    $brief.source.analyzedAt = $full.source.analyzedAt
    foreach ($field in 'source','columns','scope','analysis','warnings','boundaries') {
        Check-RoutingCase ((ConvertTo-Json -InputObject $full.$field -Depth 30 -Compress) -ceq
            (ConvertTo-Json -InputObject $brief.$field -Depth 30 -Compress)) "summary parity $field"
    }
    Check-RoutingCase (($brief | ConvertTo-Json -Compress -Depth 30).Length -lt
        ($full | ConvertTo-Json -Compress -Depth 30).Length) 'smaller spike-heavy summary'
    $null = & pwsh -NoProfile -NonInteractive -File (Join-Path $bin $pmScript) @allArgs -SummaryOnly -OutputPath brief.json
    Check-RoutingCase ($LASTEXITCODE -eq 0) 'summary file write'
    $saved = Get-Content brief.json -Raw | ConvertFrom-Json
    Check-RoutingCase ($saved.summaryVersion -eq 1 -and $saved.analysis.strictlyAbove.count -eq 60 -and
        $saved.PSObject.Properties.Name -notcontains 'spikeClusters') 'summary file projection'
    Invoke-RouteProbe 'analyze-presentmon.ps1' @('-InputPath','trace.csv','-Format','Markdown','-CompactJson') 2
    Invoke-RouteProbe 'analyze-presentmon.ps1' ($pm + @('0xF','-CompactJson')) 2
    Invoke-RouteProbe 'analyze-presentmon.ps1' ($pm+'0xF') 2
    @('game.exe,0,0xA,0.07,150','game.exe,,0xA,0.08,150','game.exe,4.1,0xA,0.09,150',
      'game.exe,2147483648,0xA,0.10,150') | Add-Content trace.csv
    $checked = Invoke-RouteProbe 'analyze-presentmon.ps1' ($pm+'0xA')
    $filter = $checked.scope.identifierFilter
    Check-RoutingCase ($filter.invalidPidRows -eq 4 -and $filter.excludedRowsWithinProcessName -eq 6 -and $checked.analysis.averageFrameTimeMs -eq 21) 'invalid PID subset'
    $zero = & pwsh -NoProfile -NonInteractive -File (Join-Path $bin 'analyze-presentmon.ps1') -InputPath trace.csv -ProcessName game.exe -ProcessId 0 2>$null
    Check-RoutingCase ($LASTEXITCODE -ne 0 -and !$zero) 'reject zero PID'
    @('Application,msBetweenPresents','Game.exe,20','Game.exe,21') | Set-Content trace.csv
    Invoke-RouteProbe 'analyze-presentmon.ps1' ($pm+'0xA') 2
} finally {
    Pop-Location
    Remove-Item -LiteralPath $dir -Recurse -Force
}

$root = Split-Path $PSScriptRoot -Parent
$entry = Get-Content (Join-Path $root 'SKILL.md') -Raw
Check-RoutingCase ($entry.Contains('read-run-summary.ps1') -and !$entry.Contains('Assert-LocalReadFilePath')) 'standalone entry'
Check-RoutingCase ($entry.Contains('tuning and stability gates') -and $entry.Contains('never a raw reader')) 'summary scope'
Check-RoutingCase ($entry.Contains('references/integration/presentmon-frame-time.md') -and
    $entry.Contains('references/integration/telemetry-analysis.md')) 'direct and mixed log routes'
$surfaceLines = Get-Content -LiteralPath (Join-Path $root 'references/integration/workbench-surface.md') -Encoding UTF8
$routes = @($surfaceLines | Where-Object { $_ -match '^\s*\|\s*Telemetry\s*\|' })
Check-RoutingCase ($routes.Count -eq 1) 'one surface telemetry route'
$use = ($routes[0] -split '\|')[3]
Check-RoutingCase ($use -match 'PresentMon.*frame-time.*\(presentmon-frame-time\.md\).*multiple streams' -and
    $use -match 'HWiNFO.*mixed sources.*unknown formats.*\(telemetry-analysis\.md\)' -and
    $use -notmatch 'Analyze with the telemetry route when needed') 'surface separates multiple streams from mixed sources'
foreach ($name in 'pcwb-cli','telemetry-analysis','telemetry-normalization','chart-delivery','presentmon-frame-time') {
    $doc = Get-Content (Join-Path $root "references/integration/$name.md") -Raw
    Check-RoutingCase ($doc.Contains('Get-ExecutionPolicy') -and $doc.Contains('Restricted') -and $doc -notmatch 'ExecutionPolicy Bypass') "host policy $name"
}
Write-Host 'PASS routing candidate'
