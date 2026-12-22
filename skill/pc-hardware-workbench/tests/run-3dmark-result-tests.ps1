#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$ReaderPath,
    [string]$PortableReaderPath = "",
    [string]$PowerShell7Path = "",
    [switch]$DiscoveryOnly,
    [switch]$AnalysisOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$reader = (Resolve-Path -LiteralPath $ReaderPath).Path
$scriptsDir = Split-Path -Parent $reader
$skillRoot = Split-Path -Parent $scriptsDir
$suiteRoot = Split-Path -Parent $skillRoot
$candidateRoot = Split-Path -Parent $suiteRoot
if ([string]::IsNullOrWhiteSpace($PortableReaderPath)) {
    $PortableReaderPath = Join-Path $candidateRoot 'portable\scripts\read-3dmark-result.ps1'
}
$portableReader = (Resolve-Path -LiteralPath $PortableReaderPath).Path
$windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf)) {
    $windowsPowerShell = (Get-Command powershell.exe -ErrorAction Stop).Source
}
if ([string]::IsNullOrWhiteSpace($PowerShell7Path)) {
    $pwshCommand = Get-Command pwsh.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $pwshCommand) { throw 'PowerShell 7 is required for the two-engine 3DMark reader suite.' }
    $PowerShell7Path = $pwshCommand.Source
}
. (Join-Path $scriptsDir 'pcwb-process-lifecycle.ps1')

$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('pchw-3dmark-reader-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $tempRoot
$failures = New-Object 'System.Collections.Generic.List[string]'
$assertions = 0
$rejection = '3DMark result input rejected. Check the single local file and its archive safety bounds.'
$readFailure = '3DMark result could not be read safely. The source may be changing or unavailable; do not retry automatically.'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$engines = @(
    [pscustomobject]@{Name='Windows PowerShell 5.1';Path=$windowsPowerShell},
    [pscustomobject]@{Name='PowerShell 7';Path=$PowerShell7Path}
)

function Assert-True {
    param([bool]$Condition,[string]$Message)
    $script:assertions = $script:assertions + 1
    if (-not $Condition) { [void]$script:failures.Add($Message) }
}

function Get-Sha256Hex {
    param([Parameter(Mandatory=$true)][string]$File)
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return [BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($File))).Replace('-','').ToLowerInvariant()}
    finally{$sha.Dispose()}
}

function Invoke-ReaderCase {
    param(
        [Parameter(Mandatory=$true)][string]$Case,
        [Parameter(Mandatory=$true)][string]$Path,
        [Parameter(Mandatory=$true)][int]$ExpectedExit,
        [string]$ExpectedError = '',
        [switch]$ParseJson
    )
    $outputs=@{}
    foreach($engine in $engines) {
        $args=@('-NoProfile','-NonInteractive','-File',$reader,'-Path',$Path)
        $run=Invoke-PcwbManagedProcess -FilePath $engine.Path -Arguments $args -WorkingDirectory $tempRoot -TimeoutMilliseconds 20000 -CleanupTimeoutMilliseconds 10000
        Assert-True (-not $run.TimedOut) "$Case/$($engine.Name) timed out"
        Assert-True ($run.CleanupStatus -eq 'complete') "$Case/$($engine.Name) cleanup was '$($run.CleanupStatus)'"
        Assert-True ($run.ExitCode -eq $ExpectedExit) "$Case/$($engine.Name): exit $($run.ExitCode), expected $ExpectedExit"
        if($ExpectedExit -eq 0) {
            Assert-True ([string]::IsNullOrEmpty($run.Stderr)) "$Case/$($engine.Name): success wrote stderr"
            $text=[string]$run.Stdout
            Assert-True ($text.EndsWith([Environment]::NewLine)) "$Case/$($engine.Name): success output lacks terminal newline"
            $body=$text.TrimEnd([char[]]@([char]13,[char]10))
            Assert-True ($body -notmatch '[\r\n]') "$Case/$($engine.Name): success output was not one compact line"
            if($ParseJson) {
                try {
                    $outputs[$engine.Name]=($text | ConvertFrom-Json)
                    if(-not [string]::IsNullOrWhiteSpace($env:PCHW_TEST_RESULT_DIR)){
                        if(-not (Test-Path -LiteralPath $env:PCHW_TEST_RESULT_DIR)){[void](New-Item -ItemType Directory -Path $env:PCHW_TEST_RESULT_DIR)}
                        $safeName=($Case + '-' + $engine.Name -replace '[^A-Za-z0-9_.-]','_') + '.json'
                        [IO.File]::WriteAllText((Join-Path $env:PCHW_TEST_RESULT_DIR $safeName),$text,$script:utf8)
                    }
                }
                catch { throw "JSON parse failed for $($Case)/$($engine.Name): $($_.Exception.Message); exit=$($run.ExitCode) stdoutLength=$(([string]$run.Stdout).Length) stderr=$(([string]$run.Stderr).Trim())" }
            }
        } else {
            Assert-True ([string]::IsNullOrEmpty($run.Stdout)) "$Case/$($engine.Name): rejection emitted stdout"
            Assert-True (([string]$run.Stderr).Trim() -eq $ExpectedError) "$Case/$($engine.Name): stderr was not the fixed safe diagnostic"
        }
        $outputs[$engine.Name + 'Raw']=$run
    }
    if($ParseJson -and $outputs.ContainsKey('Windows PowerShell 5.1') -and $outputs.ContainsKey('PowerShell 7')) {
        $left=$outputs['Windows PowerShell 5.1'] | ConvertTo-Json -Depth 14 -Compress
        $right=$outputs['PowerShell 7'] | ConvertTo-Json -Depth 14 -Compress
        Assert-True ($left -ceq $right) "$($Case): PS 5.1 and PS 7 JSON structures differ"
        $candidate=$outputs['Windows PowerShell 5.1']
        if($null -eq $candidate){
            $raw=$outputs['Windows PowerShell 5.1Raw']
            throw "Parsed output is null for $($Case): exit=$($raw.ExitCode) stdoutLength=$(([string]$raw.Stdout).Length) stderr=$(([string]$raw.Stderr).Trim())"
        }
        return $outputs['Windows PowerShell 5.1']
    }
    if($ParseJson) {
        $detail=@();foreach($key in $outputs.Keys){if($key -like '*Raw'){$detail+=("$key exit=" + $outputs[$key].ExitCode + " stderr=" + $outputs[$key].Stderr.Trim())}}
        throw "JSON parse unavailable for $($Case): $($detail -join '; ')"
    }
    return $outputs
}

function New-Utf8Zip {
    param([string]$Path,[object[]]$Entries)
    Add-Type -AssemblyName System.IO.Compression
    $stream=[IO.File]::Open($Path,[IO.FileMode]::CreateNew,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try {
        $zip=[System.IO.Compression.ZipArchive]::new($stream,[System.IO.Compression.ZipArchiveMode]::Create,$false)
        try {
            foreach($item in $Entries) {
                $isStored=($null -ne $item.PSObject.Properties['Stored'] -and [bool]$item.Stored)
                $level=if($isStored){[System.IO.Compression.CompressionLevel]::NoCompression}else{[System.IO.Compression.CompressionLevel]::Optimal}
                $entry=$zip.CreateEntry([string]$item.Name,$level)
                $output=$entry.Open()
                try {
                    $bytes=$script:utf8.GetBytes([string]$item.Content)
                    $output.Write($bytes,0,$bytes.Length)
                } finally { $output.Dispose() }
            }
        } finally { $zip.Dispose() }
    } finally { $stream.Dispose() }
}

function Search-Bytes {
    param([byte[]]$Haystack,[byte[]]$Needle)
    if($Needle.Length -eq 0 -or $Haystack.Length -lt $Needle.Length){return -1}
    for($i=0;$i -le $Haystack.Length-$Needle.Length;$i++){
        $ok=$true
        for($j=0;$j -lt $Needle.Length;$j++){if($Haystack[$i+$j] -ne $Needle[$j]){$ok=$false;break}}
        if($ok){return $i}
    }
    return -1
}

function Write-U32 {
    param([byte[]]$Bytes,[int]$Offset,[uint32]$Value)
    $Bytes[$Offset]=[byte]($Value -band 255)
    $Bytes[$Offset+1]=[byte](($Value -shr 8) -band 255)
    $Bytes[$Offset+2]=[byte](($Value -shr 16) -band 255)
    $Bytes[$Offset+3]=[byte](($Value -shr 24) -band 255)
}

function Set-FlagBytes {
    param([byte[]]$Bytes,[int]$Offset)
    $value=[int]$Bytes[$Offset] -bor ([int]$Bytes[$Offset+1] -shl 8) -bor 1
    $Bytes[$Offset]=[byte]($value -band 255)
    $Bytes[$Offset+1]=[byte](($value -shr 8) -band 255)
}

function Get-CentralHeaderOffset {
    param([byte[]]$Bytes,[string]$Name)
    $needle=$script:utf8.GetBytes($Name)
    for($i=0;$i -le $Bytes.Length-46;$i++){
        if($Bytes[$i] -eq 0x50 -and $Bytes[$i+1] -eq 0x4b -and $Bytes[$i+2] -eq 1 -and $Bytes[$i+3] -eq 2){
            $tail=New-Object byte[] ($Bytes.Length-$i-46)
            [Array]::Copy($Bytes,$i+46,$tail,0,$tail.Length)
            if((Search-Bytes $tail $needle) -eq 0){return $i}
        }
    }
    return -1
}

function New-BaseDocuments {
    param(
        [string]$Internal='SteelNomadDX',[string]$Version='1.0',[string]$App='2.32.8919 s64',
        [string]$RunId='11111111-2222-4333-8444-555555555555',[string]$SecondRunId='',[string]$SetName='',
        [string]$Workload='SteelNomadGt1DX',[string]$ResultType='SteelNomadGt1DX',
        [hashtable]$Scores=@{SteelNomadDx123DMarkScore='4418';SteelNomadDx123DMarkScoreForPass='4418';SteelNomadDx12GraphicsScore='4418';SteelNomadDx12GraphicsScoreForPass='4418';SteelNomadDx12GraphicsTest='44.19'},
        [string]$Primary='44.186409',[string]$PrimaryUnit='fps',[string]$PrimaryCode='0',
        [object[]]$Tops=@(),[string]$BenchmarkSettings='',[string]$WorkloadSettings='',[string]$RunError='',
        [string]$ExtraWorkloads='',[string]$ExtraTop='',[switch]$PrimaryMissing
    )
    if([string]::IsNullOrEmpty($SecondRunId)){$SecondRunId=$RunId}
    if([string]::IsNullOrEmpty($SetName)){$SetName=$Workload}
    $info=New-Object System.Text.StringBuilder
    [void]$info.Append('<benchmark><application_info>')
    foreach($pair in @(
        @('application_version',$App),@('application_name','3DMark'),@('install_id','SYNTHETIC-INSTALL-SENSITIVE'),
        @('benchmark_run_id',$RunId),@('upgrade_key','SYNTHETIC-UPGRADE-SENSITIVE'),@('workload_platform','x64'),
        @('platform','windows'),@('benchmark_start_time','2026-12-03T13:29:31.543148200+08:00'),
        @('display_connected_to_gpu','true'),@('benchmark_finish_time','2026-12-03T13:31:09.428281200+08:00')
    )){[void]$info.Append('<info><name>'+$pair[0]+'</name><value>'+$pair[1]+'</value></info>')}
    [void]$info.Append('</application_info><execution_state fsm_state="STARTED"><current_workload_index>0</current_workload_index></execution_state><results>')
    foreach($pair in $Tops){[void]$info.Append('<result pass_index="'+$pair[2]+'"><name>'+$pair[0]+'</name><value>'+$pair[1]+'</value><status code="'+$pair[3]+'"/></result>')}
    [void]$info.Append($ExtraTop)
    [void]$info.Append('</results><sets><set><name>'+$SetName+'</name><workloads><workload><name>'+$Workload+'</name><results>')
    $primaryText=if($PrimaryMissing){''}else{$Primary}
    [void]$info.Append('<result pass_index="0"><primary_result result_type="'+$ResultType+'" unit="'+$PrimaryUnit+'">'+$primaryText+'</primary_result><status code="'+$PrimaryCode+'"/></result>')
    [void]$info.Append('</results><settings>'+$WorkloadSettings+'</settings></workload></workloads></set>'+$ExtraWorkloads+'</sets>')
    [void]$info.Append('<settings>'+$BenchmarkSettings+'</settings><test_info><benchmark_tests><benchmark_test name="'+$Internal+'" test_run_type="EXPLICIT" version="'+$Version+'"/></benchmark_tests><workload_sets><workload_set name="SyntheticSet"/></workload_sets></test_info>')
    if(-not [string]::IsNullOrEmpty($RunError)){[void]$info.Append('<run_errors><run_errors status="'+$RunError+'"/></run_errors>')}
    [void]$info.Append('</benchmark>')
    $result=New-Object System.Text.StringBuilder
    [void]$result.Append('<benchmark><results><result><passIndex>-1</passIndex><benchmarkRunId>'+$RunId+'</benchmarkRunId>')
    foreach($key in $Scores.Keys){[void]$result.Append('<'+$key+'>'+$Scores[$key]+'</'+$key+'>')}
    [void]$result.Append('</result><result><passIndex>0</passIndex><benchmarkRunId>'+$SecondRunId+'</benchmarkRunId>')
    foreach($key in $Scores.Keys){[void]$result.Append('<'+$key+'>'+$Scores[$key]+'</'+$key+'>')}
    [void]$result.Append('</result></results></benchmark>')
    $aOut=$info.ToString();$rOut=$result.ToString()
    return [pscustomobject]@{Arielle=$aOut;Result=$rOut}
}

function Get-StandardEntries {
    param([object]$Docs,[string]$ArielleXml=$null,[string]$ResultXml=$null)
    $entries=@(
        [pscustomobject]@{Name='Arielle.xml';Content=$(if(-not [string]::IsNullOrEmpty($ArielleXml)){$ArielleXml}else{$Docs.Arielle})},
        [pscustomobject]@{Name='Result.xml';Content=$(if(-not [string]::IsNullOrEmpty($ResultXml)){$ResultXml}else{$Docs.Result})}
    )
    return $entries
}

function Find-Score {
    param([object]$Record,[string]$Key)
    return @($Record.scores | Where-Object { $_.key -ceq $Key }) | Select-Object -First 1
}

function Assert-NoSensitiveOutput {
    param([object]$RawOutput,[string]$Case)
    $text=[string]$RawOutput.'PowerShell 7Raw'.Stdout
    foreach($sentinel in @('SYNTHETIC-INSTALL-SENSITIVE','SYNTHETIC-UPGRADE-SENSITIVE','11111111-2222-4333-8444-555555555555','22222222-3333-4444-8555-666666666666')){
        Assert-True ($text.IndexOf($sentinel,[StringComparison]::OrdinalIgnoreCase) -lt 0) "$Case leaked protected identifier"
    }
    Assert-True ($text -notmatch 'install_id|upgrade_key|Serial_Number|System_UUID') "$Case leaked protected field names"
}

try {
    $readerHash=Get-Sha256Hex -File $reader
    $portableHash=Get-Sha256Hex -File $portableReader
    Assert-True ($readerHash -ceq $portableHash) 'Skill and Portable reader copies differ'

    $files=@{}
    $topSn=@(@('SteelNomadOverallScoreDx12ForPass','4418.0','0','0'),@('SteelNomadGraphicsScoreDX12ForPass','4418.0','0','0'),@('SteelNomadGraphicsScoreDx12','4418.0','-1','0'),@('SteelNomadOverallScoreDx12','4418.0','-1','0'))
    $docsSteel=New-BaseDocuments -Tops $topSn -BenchmarkSettings '<setting><name>fullscreen</name><value>true</value></setting><setting><name>loop_count</name><value>-1</value></setting>'
    $files.steel=Join-Path $tempRoot 'steel-nomad.3dmark-result';New-Utf8Zip $files.steel (Get-StandardEntries $docsSteel)

    $scoresLight=@{SteelNomadDx12LightGraphicsScore='18615';SteelNomadDx12Light3DMarkScore='18615';SteelNomadDx12LightGraphicsScoreForPass='18615';SteelNomadDx12Light3DMarkScoreForPass='18615';SteelNomadDX12LightGraphicsTest='137.90'}
    $topLight=@(@('SteelNomadOverallScoreDXLTForPass','18615.0','0','0'),@('SteelNomadGraphicsScoreDXLTForPass','18615.0','0','0'))
    $docsLight=New-BaseDocuments -Internal 'SteelNomadDXLT' -Workload 'SteelNomadGt1DXLT' -ResultType 'SteelNomadGt1DXLT' -Scores $scoresLight -Primary '137.895355' -Tops $topLight
    $files.light=Join-Path $tempRoot 'steel-nomad-light.3dm';New-Utf8Zip $files.light (Get-StandardEntries $docsLight)

    $scoresWay=@{SpeedWayPerformance3DMarkScore='4921';SpeedWayPerformance3DMarkScoreForPass='4921';SpeedWayPerformanceGraphicsScore='4921';SpeedWayPerformanceGraphicsScoreForPass='4921';SpeedWayPerformanceGraphicsTest='49.21'}
    $topWay=@(@('SpeedWayOverallScorePForPass','4921.0','0','0'),@('SpeedWayGraphicsScorePForPass','4921.0','0','0'))
    $docsWay=New-BaseDocuments -Internal 'SpeedWayP' -Version '1.1' -Workload 'SpeedWayGt1P' -ResultType 'SpeedWayGt1P' -Scores $scoresWay -Primary '49.210869' -Tops $topWay
    $files.way=Join-Path $tempRoot 'speed-way.result';New-Utf8Zip $files.way (Get-StandardEntries $docsWay)

    $scoresSpy=@{TimeSpyPerformance3DMarkScore='16911';TimeSpyPerformanceGraphicsScore='17504';TimeSpyPerformanceCPUScore='14190';TimeSpyPerformance3DMarkScoreForPass='16911';TimeSpyPerformanceGraphicsScoreForPass='17504';TimeSpyPerformanceCPUScoreForPass='14190';TimeSpyPerformanceGraphicsTest1='114.33';TimeSpyPerformanceGraphicsTest2='100.17';TimeSpyPerformanceCpuSection2='59.85'}
    $topSpy=@(@('TimeSpyOverallScorePForPass','16911.0','0','0'),@('TimeSpyGraphicsScorePForPass','17504.0','0','0'),@('TimeSpyCpuScorePForPass','14190.0','0','0'))
    $extraWork='<set><name>TimeSpyGt2P</name><workloads><workload><name>TimeSpyGt2P</name><results><result pass_index="0"><primary_result result_type="TimeSpyGt2P" unit="fps">100.170448</primary_result><status code="0"/></result></results><settings/></workload></workloads></set><set><name>TimeSpyCpuP</name><workloads><workload><name>TimeSpyCpuP</name><results><result pass_index="0"><primary_result result_type="TimeSpyCpuSection2P" unit="fps">59.846039</primary_result><status code="0"/></result></results><settings><setting><name>preset</name><value>P</value></setting><setting><name>rendering_resolution</name><value>1920,1080</value></setting></settings></workload></workloads></set>'
    $docsSpy=New-BaseDocuments -Internal 'Time_SpyP' -Version '1.2' -Workload 'TimeSpyGt1P' -ResultType 'TimeSpyGt1P' -Scores $scoresSpy -Primary '114.330116' -Tops $topSpy -ExtraWorkloads $extraWork -WorkloadSettings '<setting><name>preset</name><value>P</value></setting><setting><name>rendering_resolution</name><value>2560,1440</value></setting><setting><name>directx_feature_level</name><value>11_0</value></setting><setting><name>enable_vsync</name><value>false</value></setting>'
    $files.spy=Join-Path $tempRoot 'time-spy.csv';New-Utf8Zip $files.spy (Get-StandardEntries $docsSpy)

    $scoresExtreme=@{TimeSpyExtreme3DMarkScore='8480';TimeSpyExtremeGraphicsScore='8306';TimeSpyExtremeCPUScore='9623';TimeSpyExtreme3DMarkScoreForPass='8480';TimeSpyExtremeGraphicsScoreForPass='8306';TimeSpyExtremeCPUScoreForPass='9623';TimeSpyExtremeGraphicsTest1='52.26';TimeSpyExtremeGraphicsTest2='49.17';TimeSpyExtremeCpuSection0='36.4'}
    $topExtreme=@(@('TimeSpyOverallScoreXForPass','8480.0','0','0'),@('TimeSpyGraphicsScoreXForPass','8306.0','0','0'),@('TimeSpyCpuScoreXForPass','9623.0','0','0'))
    $extraExtreme='<set><name>TimeSpyGt2X</name><workloads><workload><name>TimeSpyGt2X</name><results><result pass_index="0"><primary_result result_type="TimeSpyGt2X" unit="fps">49.170166</primary_result><status code="0"/></result></results><settings/></workload></workloads></set><set><name>TimeSpyCpuX</name><workloads><workload><name>TimeSpyCpuX</name><results><result pass_index="0"><primary_result result_type="TimeSpyCpuSection0X" unit="ms">36.369928</primary_result><status code="0"/></result></results><settings><setting><name>preset</name><value>X</value></setting><setting><name>rendering_resolution</name><value>1920,1080</value></setting></settings></workload></workloads></set>'
    $docsExtreme=New-BaseDocuments -Internal 'Time_SpyX' -Version '1.2' -Workload 'TimeSpyGt1X' -ResultType 'TimeSpyGt1X' -Scores $scoresExtreme -Primary '52.263065' -Tops $topExtreme -ExtraWorkloads $extraExtreme -WorkloadSettings '<setting><name>preset</name><value>X</value></setting><setting><name>rendering_resolution</name><value>3840,2160</value></setting>'
    $files.extreme=Join-Path $tempRoot 'time-spy-extreme.3dmark-result';New-Utf8Zip $files.extreme (Get-StandardEntries $docsExtreme)

    $scoresCustom3=@{TimeSpyCustom3DMarkScore='0';TimeSpyCustomGraphicsScore='26922';TimeSpyCustomCPUScore='16494';TimeSpyCustom3DMarkScoreForPass='0';TimeSpyCustomGraphicsScoreForPass='26922';TimeSpyCustomCPUScoreForPass='16494';TimeSpyCustomGraphicsTest1='179.20';TimeSpyCustomGraphicsTest2='151.57';TimeSpyCustomCpuSection2='55.42'}
    $topCustom3=@(@('TimeSpyOverallScoreCustomForPass','0.0','0','0'),@('TimeSpyGraphicsScoreCustomForPass','26922.0','0','0'),@('TimeSpyCpuScoreCustomForPass','16494.0','0','0'))
    $extraCustom3='<set><name>TimeSpyGt2C</name><workloads><workload><name>TimeSpyGt2C</name><results><result pass_index="0"><primary_result result_type="TimeSpyGt2Custom" unit="fps">151.569778</primary_result><status code="0"/></result></results><settings><setting><name>preset</name><value>C</value></setting></settings></workload></workloads></set><set><name>TimeSpyCpuC</name><workloads><workload><name>TimeSpyCpuC</name><results><result pass_index="0"><primary_result result_type="TimeSpyCpuSection2Custom" unit="fps">55.415039</primary_result><status code="0"/></result></results><settings><setting><name>preset</name><value>C</value></setting></settings></workload></workloads></set>'
    $docsCustom3=New-BaseDocuments -Internal 'Time_SpyC' -Version '1.2' -Workload 'TimeSpyGt1C' -ResultType 'TimeSpyGt1Custom' -Scores $scoresCustom3 -Primary '179.197769' -Tops $topCustom3 -ExtraWorkloads $extraCustom3 -WorkloadSettings '<setting><name>preset</name><value>C</value></setting>' -BenchmarkSettings '<setting><name>rendering_resolution</name><value>1920,1080</value></setting>'
    $files.custom3=Join-Path $tempRoot 'time-spy-custom-old.data';New-Utf8Zip $files.custom3 (Get-StandardEntries $docsCustom3)

    $scoresCustom10=@{TimeSpyCustom3DMarkScore='0';TimeSpyCustomGraphicsScore='19098';TimeSpyCustomCPUScore='0';TimeSpyCustom3DMarkScoreForPass='0';TimeSpyCustomGraphicsScoreForPass='19098';TimeSpyCustomCPUScoreForPass='0';TimeSpyCustomGraphicsTest1='125.49';TimeSpyCustomGraphicsTest2='108.72'}
    $topCustom10=@(@('TimeSpyOverallScoreCustomForPass','0.0','0','0'),@('TimeSpyGraphicsScoreCustomForPass','19098.0','0','0'),@('TimeSpyCpuScoreCustomForPass','0.0','0','0'))
    $extraCustom10='<set><name>TimeSpyGt2C</name><workloads><workload><name>TimeSpyGt2C</name><results><result pass_index="0"><primary_result result_type="TimeSpyGt2Custom" unit="fps">108.721375</primary_result><status code="0"/></result></results><settings><setting><name>preset</name><value>C</value></setting></settings></workload></workloads></set>'
    $docsCustom10=New-BaseDocuments -Internal 'Time_SpyC' -Version '1.2' -Workload 'TimeSpyGt1C' -ResultType 'TimeSpyGt1Custom' -Scores $scoresCustom10 -Primary '125.488937' -Tops $topCustom10 -ExtraWorkloads $extraCustom10 -WorkloadSettings '<setting><name>preset</name><value>C</value></setting>' -BenchmarkSettings '<setting><name>rendering_resolution</name><value>2560,1440</value></setting>'
    $files.custom10=Join-Path $tempRoot 'custom-no-extension';New-Utf8Zip $files.custom10 (Get-StandardEntries $docsCustom10)

    $stressInfo=New-Object System.Text.StringBuilder
    [void]$stressInfo.Append('<benchmark><application_info><info><name>application_version</name><value>2.32.8871 s64</value></info><info><name>application_name</name><value>3DMark</value></info><info><name>benchmark_run_id</name><value>11111111-2222-4333-8444-555555555555</value></info><info><name>benchmark_start_time</name><value>2026-06-09T21:52:47.371548500+08:00</value></info><info><name>benchmark_finish_time</name><value>2026-06-09T22:13:14.719166700+08:00</value></info></application_info><results>')
    foreach($p in @(@('SteelNomadStressTestStabilityDX','97.79107225034514','-1'),@('SteelNomadStressTestBestScoreDX','4346.0','-1'),@('SteelNomadStressTestWorstScoreDX','4250.0','-1'),@('SteelNomadStressTestLoopsDoneDX','20.0','-1'),@('SteelNomadStressTestPassDX','1.0','-1'))){[void]$stressInfo.Append('<result pass_index="'+$p[2]+'"><name>'+$p[0]+'</name><value>'+$p[1]+'</value><status code="0"/></result>')}
    [void]$stressInfo.Append('</results><sets><set><name>SteelNomadGt1LoopDX</name><workloads><workload><name>SteelNomadGt1LoopDX</name><results>')
    for($loop=0;$loop -lt 20;$loop++){[void]$stressInfo.Append('<result pass_index="'+$loop+'"><primary_result result_type="SteelNomadGt1LoopDX" unit="fps">'+([decimal](43.467014-$loop*0.01)).ToString('0.000000',[Globalization.CultureInfo]::InvariantCulture)+'</primary_result><status code="0"/></result>')}
    [void]$stressInfo.Append('</results><settings/></workload></workloads></set></sets><settings><setting><name>is_looping_enabled</name><value>true</value></setting><setting><name>loop_count</name><value>20</value></setting></settings><test_info><benchmark_tests><benchmark_test name="SteelNomadDXST" test_run_type="EXPLICIT" version="1.0"/></benchmark_tests><workload_sets><workload_set name="SteelNomadGt1LoopDX"/></workload_sets></test_info></benchmark>')
    $stressScores=@{SteelNomadStressTestDx12Stability='97.8';SteelNomadStressTestDx12BestScore='4346';SteelNomadStressTestDx12WorstScore='4250';SteelNomadStressTestTestLoopsDone='20';SteelNomadStressTestDx12Passed='1';SteelNomadStressTestDx12GraphicsScoreForPass='4346';SteelNomadStressTestDx123DMarkScoreForPass='4346';SteelNomadStressTestDx12GraphicsTest='43.47'}
    $stressDocs=New-BaseDocuments -Internal 'SteelNomadDXST' -App '2.32.8871 s64' -Scores $stressScores -Tops @() -PrimaryMissing
    $files.stress=Join-Path $tempRoot 'stress.3dmark-result';New-Utf8Zip $files.stress (Get-StandardEntries $stressDocs $stressInfo.ToString() $stressDocs.Result)

    $scoresFail=@{TimeSpyPerformanceCPUScore='0';TimeSpyPerformanceGraphicsScore='0';TimeSpyPerformance3DMarkScore='0';TimeSpyPerformance3DMarkScoreForPass='0';TimeSpyPerformanceCPUScoreForPass='0';TimeSpyPerformanceGraphicsScoreForPass='0'}
    $topFail=@(@('TimeSpyOverallScorePForPass','0.0','0','0'),@('TimeSpyCpuScorePForPass','0.0','0','0'),@('TimeSpyGraphicsScorePForPass','0.0','0','0'))
    $failDocs=New-BaseDocuments -Internal 'Time_SpyP' -Version '1.2' -Workload 'TimeSpyGt1P' -ResultType 'TimeSpyGt1P' -Scores $scoresFail -Primary '' -PrimaryUnit 'fps' -PrimaryCode '1000' -PrimaryMissing -Tops $topFail -RunError 'CANCEL' -WorkloadSettings '<setting><name>preset</name><value>P</value></setting>'
    $files.fail=Join-Path $tempRoot 'failed.3dmark-result';New-Utf8Zip $files.fail (Get-StandardEntries $failDocs)

    $scoresZero=@{SteelNomadDx123DMarkScore='0';SteelNomadDx12GraphicsScore='0';SteelNomadDx123DMarkScoreForPass='0';SteelNomadDx12GraphicsScoreForPass='0';SteelNomadDx12GraphicsTest='0.00'}
    $zeroDocs=New-BaseDocuments -Scores $scoresZero -Primary '0' -Tops @(@('SteelNomadOverallScoreDx12ForPass','0.0','0','0'),@('SteelNomadGraphicsScoreDX12ForPass','0.0','0','0'))
    $files.zero=Join-Path $tempRoot 'measured-zero.3dmark-result';New-Utf8Zip $files.zero (Get-StandardEntries $zeroDocs)

    $scoresPrec=@{SteelNomadDx123DMarkScore='999999';SteelNomadDx12GraphicsScore='888888';SteelNomadDx123DMarkScoreForPass='999999';SteelNomadDx12GraphicsScoreForPass='888888';SteelNomadDx12GraphicsTest='114.12'}
    $precDocs=New-BaseDocuments -Scores $scoresPrec -Primary '114.123456789' -Tops @(@('SteelNomadOverallScoreDx12ForPass','999999.0','0','0'),@('SteelNomadGraphicsScoreDX12ForPass','888888.0','0','0'))
    $files.prec=Join-Path $tempRoot 'high-precision.3dmark-result';New-Utf8Zip $files.prec (Get-StandardEntries $precDocs)

    $unknownDocs=New-BaseDocuments -Internal 'FutureBenchmark' -Version '9.9'
    $files.unknown=Join-Path $tempRoot 'unknown.3dmark-result';New-Utf8Zip $files.unknown (Get-StandardEntries $unknownDocs)
    $unknownVer=New-BaseDocuments -Internal 'SteelNomadDX' -Version '9.9'
    $files.unknownVer=Join-Path $tempRoot 'unknown-version.3dmark-result';New-Utf8Zip $files.unknownVer (Get-StandardEntries $unknownVer)

    $conflictTop=@(@('SteelNomadOverallScoreDx12ForPass','4419.0','0','0'),@('SteelNomadGraphicsScoreDX12ForPass','4418.0','0','0'))
    $conflictDocs=New-BaseDocuments -Tops $conflictTop
    $files.conflict=Join-Path $tempRoot 'score-conflict.3dmark-result';New-Utf8Zip $files.conflict (Get-StandardEntries $conflictDocs)
    $idDocs=New-BaseDocuments -Tops $topSn -SecondRunId '22222222-3333-4444-8555-666666666666'
    $files.idConflict=Join-Path $tempRoot 'identity-conflict.3dmark-result';New-Utf8Zip $files.idConflict (Get-StandardEntries $idDocs)
    $unknownFieldDocs=New-BaseDocuments -Tops $topSn
    $unknownFieldDocs.Result=$unknownFieldDocs.Result.Replace('</result></results></benchmark>','<FutureUnknownMetric>1</FutureUnknownMetric></result></results></benchmark>')
    $files.unknownField=Join-Path $tempRoot 'unknown-field.3dmark-result';New-Utf8Zip $files.unknownField (Get-StandardEntries $unknownFieldDocs)

    $files.invalid=Join-Path $tempRoot 'invalid.3dmark-result';[IO.File]::WriteAllBytes($files.invalid,[byte[]](1,2,3,4,5,6,7,8))
    $files.missing=Join-Path $tempRoot 'missing-core.3dmark-result';New-Utf8Zip $files.missing @([pscustomobject]@{Name='Arielle.xml';Content=$docsSteel.Arielle})
    $files.unexpected=Join-Path $tempRoot 'unexpected.3dmark-result';New-Utf8Zip $files.unexpected @((Get-StandardEntries $docsSteel)+@([pscustomobject]@{Name='extra.bin';Content='x'}))
    $files.duplicate=Join-Path $tempRoot 'duplicate.3dmark-result';New-Utf8Zip $files.duplicate @((Get-StandardEntries $docsSteel)+@([pscustomobject]@{Name='Result.xml';Content=$docsSteel.Result}))
    $files.traversal=Join-Path $tempRoot 'traversal.3dmark-result';New-Utf8Zip $files.traversal @((Get-StandardEntries $docsSteel)+@([pscustomobject]@{Name='../extra';Content='x'}))

    $files.nonRead=Join-Path $tempRoot 'corrupt-unused.3dm';New-Utf8Zip $files.nonRead @(
        [pscustomobject]@{Name='Result.xml';Content=$docsSteel.Result},[pscustomobject]@{Name='Arielle.xml';Content=$docsSteel.Arielle},
        [pscustomobject]@{Name='Monitoring.csv';Content='UNIQUE-UNUSED-PAYLOAD';Stored=$true},[pscustomobject]@{Name='RawMonitoringData.json';Content='{"unused":true}';Stored=$true},
        [pscustomobject]@{Name='SI.xml';Content='<unused/>';Stored=$true},[pscustomobject]@{Name='hash.txt';Content='unused';Stored=$true},[pscustomobject]@{Name='product-info-level.log';Content='unused';Stored=$true}
    )
    $nrBytes=[IO.File]::ReadAllBytes($files.nonRead);$payload=$utf8.GetBytes('UNIQUE-UNUSED-PAYLOAD');$at=Search-Bytes $nrBytes $payload
    if($at -ge 0){$nrBytes[$at]=$nrBytes[$at] -bxor 255;[IO.File]::WriteAllBytes($files.nonRead,$nrBytes)}

    $files.encrypted=Join-Path $tempRoot 'encrypted.3dmark-result';New-Utf8Zip $files.encrypted (Get-StandardEntries $docsSteel);$eb=[IO.File]::ReadAllBytes($files.encrypted)
    for($i=0;$i -le $eb.Length-10;$i++){if($eb[$i] -eq 0x50 -and $eb[$i+1] -eq 0x4b -and $eb[$i+2] -eq 3 -and $eb[$i+3] -eq 4){Set-FlagBytes $eb ($i+6)}elseif($eb[$i] -eq 0x50 -and $eb[$i+1] -eq 0x4b -and $eb[$i+2] -eq 1 -and $eb[$i+3] -eq 2){Set-FlagBytes $eb ($i+8)}}
    [IO.File]::WriteAllBytes($files.encrypted,$eb)

    $files.corrupt=Join-Path $tempRoot 'corrupt-core.3dm';New-Utf8Zip $files.corrupt @([pscustomobject]@{Name='Result.xml';Content='<benchmark><results><result><passIndex>0</passIndex></result></results></benchmark>';Stored=$true},[pscustomobject]@{Name='Arielle.xml';Content=$docsSteel.Arielle;Stored=$true})
    $cb=[IO.File]::ReadAllBytes($files.corrupt);$needle=$utf8.GetBytes('<benchmark><results><result><passIndex>0</passIndex>');$cat=Search-Bytes $cb $needle;if($cat -ge 0){$cb[$cat+10]=$cb[$cat+10] -bxor 255;[IO.File]::WriteAllBytes($files.corrupt,$cb)}

    $files.tooMany=Join-Path $tempRoot 'too-many.3dm';$many=New-Object 'System.Collections.Generic.List[object]';[void]$many.Add([pscustomobject]@{Name='Result.xml';Content=$docsSteel.Result});[void]$many.Add([pscustomobject]@{Name='Arielle.xml';Content=$docsSteel.Arielle})
    for($i=0;$i -lt 15;$i++){[void]$many.Add([pscustomobject]@{Name=('x'+$i+'.bin');Content='x'})}
    New-Utf8Zip $files.tooMany $many.ToArray()
    $files.oversize=Join-Path $tempRoot 'oversize.3dm';$big=New-Object byte[] 4194305;[IO.File]::WriteAllBytes($files.oversize,$big)
    $files.declared=Join-Path $tempRoot 'declared-limit.3dm';New-Utf8Zip $files.declared (Get-StandardEntries $docsSteel);$db=[IO.File]::ReadAllBytes($files.declared)
    foreach($name in @('Result.xml','Arielle.xml')){$pos=Get-CentralHeaderOffset $db $name;if($pos -ge 0){Write-U32 $db ($pos+24) ([uint32]8388609)}}
    [IO.File]::WriteAllBytes($files.declared,$db)
    $files.total=Join-Path $tempRoot 'declared-total.3dm';New-Utf8Zip $files.total (Get-StandardEntries $docsSteel);$tb=[IO.File]::ReadAllBytes($files.total)
    foreach($name in @('Result.xml','Arielle.xml')){$pos=Get-CentralHeaderOffset $tb $name;if($pos -ge 0){Write-U32 $tb ($pos+24) ([uint32]7340032)}}
    [IO.File]::WriteAllBytes($files.total,$tb)

    $files.dtd=Join-Path $tempRoot 'dtd.3dm';$dtdA='<?xml version="1.0"?><!DOCTYPE benchmark [<!ENTITY xxe SYSTEM "file:///synthetic/does-not-exist">]><benchmark><value>&xxe;</value></benchmark>';New-Utf8Zip $files.dtd @([pscustomobject]@{Name='Result.xml';Content=$docsSteel.Result},[pscustomobject]@{Name='Arielle.xml';Content=$dtdA})
    $deepOpen='';$deepClose='';for($i=0;$i -lt 34;$i++){$deepOpen+='<x>';$deepClose+='</x>'};$deepA='<benchmark>'+$deepOpen+$deepClose+'</benchmark>';$files.deep=Join-Path $tempRoot 'deep.3dm';New-Utf8Zip $files.deep @([pscustomobject]@{Name='Result.xml';Content=$docsSteel.Result},[pscustomobject]@{Name='Arielle.xml';Content=$deepA})
    $elements=('<n/>' * 4100);$files.elements=Join-Path $tempRoot 'elements.3dm';New-Utf8Zip $files.elements @([pscustomobject]@{Name='Result.xml';Content=$docsSteel.Result},[pscustomobject]@{Name='Arielle.xml';Content=('<benchmark>'+$elements+'</benchmark>')})
    $files.nonXml=Join-Path $tempRoot 'malformed.3dm';New-Utf8Zip $files.nonXml @([pscustomobject]@{Name='Result.xml';Content=$docsSteel.Result},[pscustomobject]@{Name='Arielle.xml';Content='<benchmark><unterminated>'})

    # R2 privacy sentinels: completed, canceled/failed, conflict and unsupported.
    $privacyA=$docsSpy.Arielle.Replace('2.32.8919 s64','PRIVATE-APP-SENTINEL').Replace('test_run_type="EXPLICIT"','test_run_type="PRIVATE-RUNTYPE-SENTINEL"').Replace('<name>preset</name><value>P</value>','<name>preset</name><value>PRIVATE-PRESET-SENTINEL</value>').Replace('<name>directx_feature_level</name><value>11_0</value>','<name>directx_feature_level</name><value>PRIVATE-DX-SENTINEL</value>')
    $files.privacySuccess=Join-Path $tempRoot 'privacy-success.3dmark-result';New-Utf8Zip $files.privacySuccess (Get-StandardEntries $docsSpy $privacyA $docsSpy.Result)
    $failedPrivacy=$docsSpy.Arielle.Replace('<name>preset</name><value>P</value>','<name>preset</name><value>PRIVATE-PRESET-SENTINEL</value>').Replace('2.32.8919 s64','PRIVATE-APP-SENTINEL').Replace('</benchmark>','<run_errors><run_errors status="FAILED"/></run_errors></benchmark>')
    $files.privacyFailed=Join-Path $tempRoot 'privacy-failed.3dmark-result';New-Utf8Zip $files.privacyFailed (Get-StandardEntries $docsSpy $failedPrivacy $docsSpy.Result)
    $conflictPrivacy=$conflictDocs.Arielle.Replace('2.32.8919 s64','PRIVATE-APP-SENTINEL')
    $files.privacyConflict=Join-Path $tempRoot 'privacy-conflict.3dmark-result';New-Utf8Zip $files.privacyConflict (Get-StandardEntries $conflictDocs $conflictPrivacy $conflictDocs.Result)
    $privateUnknown=New-BaseDocuments -Internal 'PRIVATE-PROJECT-SENTINEL' -Version 'PRIVATE-VERSION-SENTINEL'
    $privateUnknownA=$privateUnknown.Arielle.Replace('2.32.8919 s64','PRIVATE-APP-SENTINEL').Replace('test_run_type="EXPLICIT"','test_run_type="PRIVATE-RUNTYPE-SENTINEL"')
    $files.privacyUnsupported=Join-Path $tempRoot 'privacy-unsupported.3dmark-result';New-Utf8Zip $files.privacyUnsupported (Get-StandardEntries $privateUnknown $privateUnknownA $privateUnknown.Result)

    # R2 stress state counterexamples, derived only from the synthetic stress document.
    $baseStressA=$stressInfo.ToString();$baseStressR=$stressDocs.Result
    $pass0R=$baseStressR.Replace('<SteelNomadStressTestDx12Passed>1</SteelNomadStressTestDx12Passed>','<SteelNomadStressTestDx12Passed>0</SteelNomadStressTestDx12Passed>')
    $pass0A=$baseStressA.Replace('<name>SteelNomadStressTestPassDX</name><value>1.0</value>','<name>SteelNomadStressTestPassDX</name><value>0.0</value>')
    $files.stressPass0=Join-Path $tempRoot 'stress-pass0.3dmark-result';New-Utf8Zip $files.stressPass0 (Get-StandardEntries $stressDocs $pass0A $pass0R)
    $cancelA=$baseStressA.Replace('</benchmark>','<run_errors><run_errors status="CANCEL"/></run_errors></benchmark>')
    $files.stressCancel=Join-Path $tempRoot 'stress-cancel.3dmark-result';New-Utf8Zip $files.stressCancel (Get-StandardEntries $stressDocs $cancelA $baseStressR)
    $failedA=$baseStressA.Replace('</benchmark>','<run_errors><run_errors status="FAILED"/></run_errors></benchmark>')
    $files.stressFailed=Join-Path $tempRoot 'stress-failed.3dmark-result';New-Utf8Zip $files.stressFailed (Get-StandardEntries $stressDocs $failedA $baseStressR)
    $badPassR=$baseStressR.Replace('<SteelNomadStressTestDx12Passed>1</SteelNomadStressTestDx12Passed>','<SteelNomadStressTestDx12Passed>2</SteelNomadStressTestDx12Passed>')
    $badPassA=$baseStressA.Replace('<name>SteelNomadStressTestPassDX</name><value>1.0</value>','<name>SteelNomadStressTestPassDX</name><value>2.0</value>')
    $files.stressBadPass=Join-Path $tempRoot 'stress-bad-pass.3dmark-result';New-Utf8Zip $files.stressBadPass (Get-StandardEntries $stressDocs $badPassA $badPassR)
    $badLoopsR=$baseStressR.Replace('<SteelNomadStressTestTestLoopsDone>20</SteelNomadStressTestTestLoopsDone>','<SteelNomadStressTestTestLoopsDone>-1</SteelNomadStressTestTestLoopsDone>')
    $badLoopsA=$baseStressA.Replace('<name>SteelNomadStressTestLoopsDoneDX</name><value>20.0</value>','<name>SteelNomadStressTestLoopsDoneDX</name><value>-1.0</value>')
    $files.stressBadLoops=Join-Path $tempRoot 'stress-bad-loops.3dmark-result';New-Utf8Zip $files.stressBadLoops (Get-StandardEntries $stressDocs $badLoopsA $badLoopsR)
    $countA=$baseStressA.Replace('<name>SteelNomadStressTestLoopsDoneDX</name><value>20.0</value>','<name>SteelNomadStressTestLoopsDoneDX</name><value>19.0</value>')
    $countR=$baseStressR.Replace('<SteelNomadStressTestTestLoopsDone>20</SteelNomadStressTestTestLoopsDone>','<SteelNomadStressTestTestLoopsDone>19</SteelNomadStressTestTestLoopsDone>')
    $files.stressCount=Join-Path $tempRoot 'stress-count-conflict.3dmark-result';New-Utf8Zip $files.stressCount (Get-StandardEntries $stressDocs $countA $countR)
    $statusA=$baseStressA.Replace('>43.417014</primary_result><status code="0"/>','>43.417014</primary_result><status code="1000"/>')
    $files.stressLoopStatus=Join-Path $tempRoot 'stress-loop-status.3dmark-result';New-Utf8Zip $files.stressLoopStatus (Get-StandardEntries $stressDocs $statusA $baseStressR)
    $dupLoopA=$baseStressA.Replace('<result pass_index="19"><primary_result','<result pass_index="0"><primary_result')
    $files.stressLoopDup=Join-Path $tempRoot 'stress-loop-duplicate.3dmark-result';New-Utf8Zip $files.stressLoopDup (Get-StandardEntries $stressDocs $dupLoopA $baseStressR)
    $unitA=$baseStressA.Replace('unit="fps">43.417014</primary_result>','unit="PRIVATE-UNIT-SENTINEL">43.417014</primary_result>')
    $files.stressLoopUnit=Join-Path $tempRoot 'stress-loop-unit.3dmark-result';New-Utf8Zip $files.stressLoopUnit (Get-StandardEntries $stressDocs $unitA $baseStressR)
    $summaryR=$baseStressR.Replace('<SteelNomadStressTestDx12BestScore>4346</SteelNomadStressTestDx12BestScore>','<SteelNomadStressTestDx12BestScore>4000</SteelNomadStressTestDx12BestScore>')
    $summaryA=$baseStressA.Replace('<name>SteelNomadStressTestBestScoreDX</name><value>4346.0</value>','<name>SteelNomadStressTestBestScoreDX</name><value>4000.0</value>')
    $files.stressSummary=Join-Path $tempRoot 'stress-summary-conflict.3dmark-result';New-Utf8Zip $files.stressSummary (Get-StandardEntries $stressDocs $summaryA $summaryR)
    $missingStatusA=$baseStressA.Replace('>43.417014</primary_result><status code="0"/>','>43.417014</primary_result>')
    $files.stressLoopStatusMissing=Join-Path $tempRoot 'stress-loop-status-missing.3dmark-result';New-Utf8Zip $files.stressLoopStatusMissing (Get-StandardEntries $stressDocs $missingStatusA $baseStressR)
    $blankPassedR=$baseStressR.Replace('<SteelNomadStressTestDx12Passed>1</SteelNomadStressTestDx12Passed>','<SteelNomadStressTestDx12Passed></SteelNomadStressTestDx12Passed>')
    $blankPassedA=$baseStressA.Replace('<name>SteelNomadStressTestPassDX</name><value>1.0</value>','<name>SteelNomadStressTestPassDX</name><value></value>')
    $files.stressBlankPassed=Join-Path $tempRoot 'stress-passed-blank.3dmark-result';New-Utf8Zip $files.stressBlankPassed (Get-StandardEntries $stressDocs $blankPassedA $blankPassedR)
    $hugeLoopsR=$baseStressR.Replace('<SteelNomadStressTestTestLoopsDone>20</SteelNomadStressTestTestLoopsDone>','<SteelNomadStressTestTestLoopsDone>999999999999</SteelNomadStressTestTestLoopsDone>')
    $hugeLoopsA=$baseStressA.Replace('<name>SteelNomadStressTestLoopsDoneDX</name><value>20.0</value>','<name>SteelNomadStressTestLoopsDoneDX</name><value>999999999999.0</value>')
    $files.stressHugeLoops=Join-Path $tempRoot 'stress-loops-large.3dmark-result';New-Utf8Zip $files.stressHugeLoops (Get-StandardEntries $stressDocs $hugeLoopsA $hugeLoopsR)
    $topStatusA=$baseStressA.Replace('<name>SteelNomadStressTestPassDX</name><value>1.0</value><status code="0"/>','<name>SteelNomadStressTestPassDX</name><value>1.0</value><status code="1000"/>')
    $files.stressTopStatus=Join-Path $tempRoot 'stress-top-status.3dmark-result';New-Utf8Zip $files.stressTopStatus (Get-StandardEntries $stressDocs $topStatusA $baseStressR)

    # R2 identity and workload completeness counterexamples.
    $runId='11111111-2222-4333-8444-555555555555';$otherId='22222222-3333-4444-8555-666666666666'
    $lastId=$docsSteel.Result.LastIndexOf($runId);$badIdR=$docsSteel.Result.Substring(0,$lastId)+'not-a-guid'+$docsSteel.Result.Substring($lastId+$runId.Length)
    $files.idInvalid=Join-Path $tempRoot 'identity-invalid-occurrence.3dmark-result';New-Utf8Zip $files.idInvalid (Get-StandardEntries $docsSteel $null $badIdR)
    $duplicateIdA=$docsSteel.Arielle.Replace('</application_info>','<info><name>benchmark_run_id</name><value>'+$otherId+'</value></info></application_info>')
    $files.idDuplicate=Join-Path $tempRoot 'identity-duplicate-arielle.3dmark-result';New-Utf8Zip $files.idDuplicate (Get-StandardEntries $docsSteel $duplicateIdA $docsSteel.Result)
    $noIdR=$docsSteel.Result.Replace('<benchmarkRunId>'+$runId+'</benchmarkRunId>','')
    $files.idIncomplete=Join-Path $tempRoot 'identity-incomplete.3dmark-result';New-Utf8Zip $files.idIncomplete (Get-StandardEntries $docsSteel $null $noIdR)
    $duplicateGt1A=$docsSpy.Arielle.Replace('TimeSpyGt2P','TimeSpyGt1P')
    $files.gt1Duplicate=Join-Path $tempRoot 'gt1-duplicate.3dmark-result';New-Utf8Zip $files.gt1Duplicate (Get-StandardEntries $docsSpy $duplicateGt1A $docsSpy.Result)
    $typeConflictA=$docsSpy.Arielle.Replace('result_type="TimeSpyGt1P"','result_type="TimeSpyGt2P"')
    $files.workTypeConflict=Join-Path $tempRoot 'workload-type-conflict.3dmark-result';New-Utf8Zip $files.workTypeConflict (Get-StandardEntries $docsSpy $typeConflictA $docsSpy.Result)
    $unknownWorkA=$docsSpy.Arielle.Replace('<name>TimeSpyGt2P</name>','<name>PRIVATE-WORKLOAD-SENTINEL</name>')
    $files.unknownWork=Join-Path $tempRoot 'workload-unknown-omitted.3dmark-result';New-Utf8Zip $files.unknownWork (Get-StandardEntries $docsSpy $unknownWorkA $docsSpy.Result)
    $missingCpuA=$docsSpy.Arielle.Replace('TimeSpyCpuP','TimeSpyDemoP').Replace('TimeSpyCpuSection2P','TimeSpyDemoP')
    $files.missingCpu=Join-Path $tempRoot 'workload-cpu-missing.3dmark-result';New-Utf8Zip $files.missingCpu (Get-StandardEntries $docsSpy $missingCpuA $docsSpy.Result)
    $siblingIdR=$docsSpy.Result.Replace('<benchmarkRunId>'+$runId+'</benchmarkRunId>','<benchmarkRunId>'+$runId+'</benchmarkRunId><benchmarkRunId>'+$otherId+'</benchmarkRunId>')
    $files.idSiblingConflict=Join-Path $tempRoot 'identity-sibling-conflict.3dmark-result';New-Utf8Zip $files.idSiblingConflict (Get-StandardEntries $docsSpy $null $siblingIdR)
    $files.onlyAConflict=Join-Path $tempRoot 'id-conflict-only-a.3dmark-result'
    New-Utf8Zip $files.onlyAConflict (Get-StandardEntries $docsSteel $duplicateIdA $noIdR)
    $noIdA=$docsSpy.Arielle.Replace('<info><name>benchmark_run_id</name><value>'+$runId+'</value></info>','')
    Assert-True (-not $noIdA.Contains('benchmark_run_id')) 'Result-only test requires Arielle without identity'
    $files.onlyRConflict=Join-Path $tempRoot 'id-conflict-only-r.3dmark-result'
    New-Utf8Zip $files.onlyRConflict (Get-StandardEntries $docsSpy $noIdA $siblingIdR)
    $bracedId='{'+$runId+'}'
    $bracedIdR=$docsSpy.Result.Replace('<benchmarkRunId>'+$runId+'</benchmarkRunId>','<benchmarkRunId>'+$bracedId+'</benchmarkRunId>')
    $files.idCanonicalForm=Join-Path $tempRoot 'identity-canonical-form.3dmark-result';New-Utf8Zip $files.idCanonicalForm (Get-StandardEntries $docsSpy $null $bracedIdR)
    $lowerPresetA=$docsSpy.Arielle.Replace('<name>preset</name><value>P</value>','<name>preset</name><value>p</value>')
    $files.lowerPreset=Join-Path $tempRoot 'setting-lowercase-preset.3dmark-result';New-Utf8Zip $files.lowerPreset (Get-StandardEntries $docsSpy $lowerPresetA $docsSpy.Result)
    $foreignScoreR=$docsSpy.Result.Replace('</result>','<SteelNomadDx123DMarkScore>4418</SteelNomadDx123DMarkScore></result>')
    $files.foreignScore=Join-Path $tempRoot 'foreign-known-score-label.3dmark-result';New-Utf8Zip $files.foreignScore (Get-StandardEntries $docsSpy $null $foreignScoreR)

    if ($AnalysisOnly -and $DiscoveryOnly) { throw 'Choose one subset.' }
    if (-not $AnalysisOnly) {
    if (-not $DiscoveryOnly) {
    $r=Invoke-ReaderCase 'steel-nomad' $files.steel 0 -ParseJson
    Assert-True ($r.schemaVersion -eq '3dmark-run-summary-v1.0' -and $r.parser.status -eq 'supported') 'steel: schema/parser'
    Assert-True ($r.test.projectKey -eq 'steel-nomad' -and $r.test.mode -eq 'standard' -and $r.test.version -eq '1.0') 'steel: test identity'
    Assert-True ((Find-Score $r 'overall').value -eq '4418' -and (Find-Score $r 'graphics').value -eq '4418') 'steel: scores'
    Assert-True ((Find-Score $r 'graphics-subtest-1').value -eq '44.186409' -and (Find-Score $r 'graphics-subtest-1').unit -eq 'fps') 'steel: precise FPS/unit'
    Assert-True ($r.settings.benchmark.fullscreen -eq $true -and $r.settings.benchmark.loop_count -eq -1) 'steel: explicit settings'
    Assert-True ($r.run.status -eq 'completed' -and $r.run.officialValidity -eq 'unverified') 'steel: run status'
    $steelAlias=$r.source.runAlias
    Assert-True ($r.source.bytes -eq (Get-Item -LiteralPath $files.steel).Length -and $r.source.sha256 -eq (Get-Sha256Hex -File $files.steel)) 'steel: source binding'
    Assert-NoSensitiveOutput (Invoke-ReaderCase 'privacy-steel' $files.steel 0) 'steel'

    $r=Invoke-ReaderCase 'steel-light' $files.light 0 -ParseJson
    Assert-True ($r.test.projectKey -eq 'steel-nomad-light' -and (Find-Score $r 'overall').value -eq '18615' -and (Find-Score $r 'graphics-subtest-1').value -eq '137.895355') 'light: values'
    $r=Invoke-ReaderCase 'speed-way' $files.way 0 -ParseJson
    Assert-True ($r.test.projectKey -eq 'speed-way' -and (Find-Score $r 'overall').value -eq '4921' -and (Find-Score $r 'graphics-subtest-1').value -eq '49.210869') 'speed-way: values'
    $r=Invoke-ReaderCase 'time-spy' $files.spy 0 -ParseJson
    Assert-True ($r.test.projectKey -eq 'time-spy' -and $r.test.preset -eq 'P' -and $r.test.mode -eq 'standard') 'time-spy: identity/preset'
    Assert-True ((Find-Score $r 'overall').value -eq '16911' -and (Find-Score $r 'graphics').value -eq '17504' -and (Find-Score $r 'cpu').value -eq '14190') 'time-spy: independent scores'
    Assert-True ((Find-Score $r 'graphics-test-1').value -eq '114.330116' -and (Find-Score $r 'graphics-test-2').value -eq '100.170448' -and (Find-Score $r 'cpu-subtest').value -eq '59.846039' -and (Find-Score $r 'cpu-subtest').unit -eq 'fps') 'time-spy: subtests'
    Assert-True (@($r.settings.resolutions|Where-Object{$_.scope -eq 'workload' -and $_.workload -eq 'TimeSpyGt1P' -and $_.width -eq 2560 -and $_.height -eq 1440}).Count -eq 1) 'time-spy: workload resolution hierarchy'
    $r=Invoke-ReaderCase 'time-spy-extreme' $files.extreme 0 -ParseJson
    Assert-True ($r.test.projectKey -eq 'time-spy-extreme' -and $r.test.preset -eq 'X' -and (Find-Score $r 'overall').value -eq '8480' -and (Find-Score $r 'graphics').value -eq '8306' -and (Find-Score $r 'cpu').value -eq '9623') 'extreme: identity/scores'
    Assert-True ((Find-Score $r 'cpu-subtest').value -eq '36.369928' -and (Find-Score $r 'cpu-subtest').unit -eq 'ms' -and (Find-Score $r 'graphics-test-2').unit -eq 'fps') 'extreme: explicit fps/ms preserved'

    $r=Invoke-ReaderCase 'custom-old' $files.custom3 0 -ParseJson
    Assert-True ($r.test.mode -eq 'custom' -and $r.test.preset -eq 'C') 'custom3: identity'
    Assert-True ((Find-Score $r 'overall').status -eq 'not-computed' -and $null -eq (Find-Score $r 'overall').value -and (Find-Score $r 'overall').reportedValue -eq '0') 'custom3: overall zero is not computed'
    Assert-True ((Find-Score $r 'graphics').value -eq '26922' -and (Find-Score $r 'cpu').value -eq '16494' -and (Find-Score $r 'cpu-subtest').unit -eq 'fps') 'custom3: independent valid fields'
    Assert-True (@($r.settings.resolutions|Where-Object{$_.scope -eq 'benchmark' -and $_.width -eq 1920 -and $_.height -eq 1080}).Count -eq 1) 'custom3: benchmark resolution level'
    $r=Invoke-ReaderCase 'custom-new' $files.custom10 0 -ParseJson
    Assert-True ((Find-Score $r 'overall').status -eq 'not-computed' -and (Find-Score $r 'cpu').status -eq 'not-run' -and $null -eq (Find-Score $r 'cpu').value -and (Find-Score $r 'cpu').reportedValue -eq '0') 'custom10: omitted overall/cpu'
    Assert-True ((Find-Score $r 'graphics').value -eq '19098' -and (Find-Score $r 'graphics-test-2').value -eq '108.721375' -and $null -eq $r.stress) 'custom10: graphics remains independent'
    Assert-True ((Find-Score $r 'cpu-subtest').status -eq 'missing' -and $null -eq (Find-Score $r 'cpu-subtest').unit) 'custom10: cpu subtest not invented'

    $r=Invoke-ReaderCase 'stress' $files.stress 0 -ParseJson
    Assert-True ($r.test.mode -eq 'stress-test' -and @($r.scores).Count -eq 0 -and $r.stress.unitOfAnalysis -eq 'one-stress-protocol') 'stress: protocol not ordinary scores'
    $sf=$r.stress.fields
    Assert-True (($sf|Where-Object{$_.key -eq 'stability'}).value -eq '97.79107225034514' -and ($sf|Where-Object{$_.key -eq 'stability'}).reportedValue -eq '97.8') 'stress: stability precision'
    Assert-True (($sf|Where-Object{$_.key -eq 'bestScore'}).value -eq '4346' -and ($sf|Where-Object{$_.key -eq 'worstScore'}).value -eq '4250' -and ($sf|Where-Object{$_.key -eq 'loopsDone'}).value -eq '20' -and ($sf|Where-Object{$_.key -eq 'passed'}).value -eq '1') 'stress: core fields'
    Assert-True ($r.stress.protocolPassed -eq $true -and $r.stress.recordedLoopResults -eq 20 -and $r.stress.recordedLoopRateUnit -eq 'fps') 'stress: recorded loops remain one protocol'

    $r=Invoke-ReaderCase 'failed-cancel' $files.fail 0 -ParseJson
    Assert-True ($r.run.status -eq 'canceled' -and ($r.run.reasonCodes -contains 'run-errors-cancel') -and ($r.run.reasonCodes -contains 'workload-status-nonzero')) 'failed: cancel semantics'
    foreach($key in @('overall','graphics','cpu')){$s=Find-Score $r $key;Assert-True ($s.status -eq 'canceled-run' -and $null -eq $s.value -and $s.reportedValue -eq '0') "failed: $key zero not valid"}
    Assert-True (@($r.scores|Where-Object{$_.status -eq 'valid'}).Count -eq 0) 'failed: no valid score'

    $r=Invoke-ReaderCase 'measured-zero' $files.zero 0 -ParseJson
    foreach($key in @('overall','graphics','graphics-subtest-1')){$s=Find-Score $r $key;Assert-True ($s.status -eq 'valid' -and $s.value -eq '0') "measured zero: $key"}
    $r=Invoke-ReaderCase 'high-precision' $files.prec 0 -ParseJson
    Assert-True ((Find-Score $r 'graphics-subtest-1').value -eq '114.123456789' -and (Find-Score $r 'overall').value -eq '999999') 'high precision: no binary float rounding'

    $r=Invoke-ReaderCase 'unknown-project' $files.unknown 0 -ParseJson
    Assert-True ($r.run.status -eq 'unsupported' -and $r.parser.capability -eq 'metadata-only' -and @($r.scores).Count -eq 0 -and $r.test.projectKey -eq 'unknown' -and $null -eq $r.test.runType) 'unknown project: metadata-only and runType withheld'
    $r=Invoke-ReaderCase 'unknown-version' $files.unknownVer 0 -ParseJson
    Assert-True ($r.run.status -eq 'unsupported' -and @($r.scores).Count -eq 0 -and ($r.limitations -contains 'unsupported-test-or-version-not-interpreted')) 'unknown version: no score inference'

    $r=Invoke-ReaderCase 'score-conflict' $files.conflict 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and (Find-Score $r 'overall').status -eq 'conflict' -and $null -eq (Find-Score $r 'overall').value -and (Find-Score $r 'graphics').status -eq 'valid') 'score conflict: controlled and field-independent'
    $r=Invoke-ReaderCase 'identity-conflict' $files.idConflict 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and $r.source.runIdentityCrossMemberConsistent -eq $false -and $null -eq $r.source.runAlias -and ($r.run.reasonCodes -contains 'run-identity-conflict')) 'identity conflict'
    $r=Invoke-ReaderCase 'unknown-field' $files.unknownField 0 -ParseJson
    Assert-True ($r.parser.status -eq 'limited' -and ($r.limitations -contains 'unexpected-result-score-field') -and (Find-Score $r 'graphics').value -eq '4418') 'unknown field: ignored but limited'

    # R2 F2: no private synthetic sentinel may survive any terminal output path.
    foreach($pn in @('privacySuccess','privacyFailed','privacyConflict','privacyUnsupported')){
        $raw=Invoke-ReaderCase ('r2-'+$pn) $files[$pn] 0
        $allOut=([string]$raw.'Windows PowerShell 5.1Raw'.Stdout)+([string]$raw.'PowerShell 7Raw'.Stdout)
        Assert-True ($allOut -notmatch 'PRIVATE-[A-Za-z0-9-]+') "privacy: $pn leaked sentinel"
        $pobj=([string]$raw.'Windows PowerShell 5.1Raw'.Stdout)|ConvertFrom-Json
        if($pn -eq 'privacySuccess'){
            Assert-True ($pobj.run.status -eq 'completed' -and $pobj.parser.status -eq 'limited' -and $null -eq $pobj.test.applicationVersion -and $null -eq $pobj.test.runType) 'privacy success: controlled omission'
            Assert-True (@($pobj.settings.workloads|Where-Object{$_.set -eq 'TimeSpyGt1P' -and $_.workload -eq 'TimeSpyGt1P' -and $_.settings.rendering_resolution.width -eq 2560}).Count -eq 1) 'privacy success: legitimate typed settings retained'
        } elseif($pn -eq 'privacyFailed'){Assert-True ($pobj.run.status -eq 'failed') 'privacy failed: status retained without sentinel'}
        elseif($pn -eq 'privacyConflict'){Assert-True ($pobj.run.status -eq 'conflict') 'privacy conflict: status retained without sentinel'}
        else{Assert-True ($pobj.run.status -eq 'unsupported' -and $null -eq $pobj.test.internalName -and $null -eq $pobj.test.version -and $null -eq $pobj.test.applicationVersion -and $null -eq $pobj.test.runType) 'privacy unsupported: metadata-only output is null/controlled'}
    }

    # R2 F3: execution state and protocol conclusion remain separate.
    $r=Invoke-ReaderCase 'r2-stress-pass0' $files.stressPass0 0 -ParseJson
    Assert-True ($r.run.status -eq 'completed' -and $r.stress.protocolPassed -eq $false -and ($r.stress.fields|Where-Object{$_.key -eq 'passed'}).value -eq '0') 'stress pass0: completed protocol false'
    $r=Invoke-ReaderCase 'r2-stress-cancel' $files.stressCancel 0 -ParseJson
    Assert-True ($r.run.status -eq 'canceled' -and $null -eq $r.stress.protocolPassed -and ($r.stress.fields|Where-Object{$_.key -eq 'passed'}).status -eq 'canceled-run' -and ($r.stress.fields|Where-Object{$_.key -eq 'passed'}).reportedValue -eq '1') 'stress cancel: legacy pass one not adopted'
    $r=Invoke-ReaderCase 'r2-stress-failed' $files.stressFailed 0 -ParseJson
    Assert-True ($r.run.status -eq 'failed' -and $null -eq $r.stress.protocolPassed -and ($r.stress.fields|Where-Object{$_.key -eq 'passed'}).status -eq 'failed-run') 'stress failed: legacy pass one not adopted'
    $r=Invoke-ReaderCase 'r2-stress-badpass' $files.stressBadPass 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and $null -eq $r.stress.protocolPassed -and ($r.stress.fields|Where-Object{$_.key -eq 'passed'}).status -eq 'invalid' -and ($r.stress.fields|Where-Object{$_.key -eq 'passed'}).reportedValue -eq '2') 'stress invalid flag'
    $r=Invoke-ReaderCase 'r2-stress-badloops' $files.stressBadLoops 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and $null -eq $r.stress.protocolPassed -and ($r.stress.fields|Where-Object{$_.key -eq 'loopsDone'}).status -eq 'invalid' -and ($r.stress.fields|Where-Object{$_.key -eq 'loopsDone'}).reportedValue -eq '-1') 'stress invalid loops'
    $r=Invoke-ReaderCase 'r2-stress-count' $files.stressCount 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and $null -eq $r.stress.protocolPassed -and ($r.stress.fields|Where-Object{$_.key -eq 'loopsDone'}).status -eq 'conflict' -and ($r.run.reasonCodes -contains 'stress-loop-count-conflict')) 'stress loop count conflict'
    $r=Invoke-ReaderCase 'r2-stress-loop-status' $files.stressLoopStatus 0 -ParseJson
    Assert-True ($r.run.status -eq 'failed' -and $null -eq $r.stress.protocolPassed -and ($r.run.reasonCodes -contains 'workload-status-nonzero')) 'stress loop failure'
    $r=Invoke-ReaderCase 'r2-stress-loop-duplicate' $files.stressLoopDup 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and $null -eq $r.stress.protocolPassed -and ($r.run.reasonCodes -contains 'stress-loop-identity-duplicate')) 'stress duplicate loop identity'
    $raw=Invoke-ReaderCase 'r2-stress-loop-unit' $files.stressLoopUnit 0
    $allOut=([string]$raw.'Windows PowerShell 5.1Raw'.Stdout)+([string]$raw.'PowerShell 7Raw'.Stdout)
    $uobj=([string]$raw.'Windows PowerShell 5.1Raw'.Stdout)|ConvertFrom-Json
    Assert-True ($allOut -notmatch 'PRIVATE-UNIT-SENTINEL' -and $uobj.run.status -eq 'conflict' -and $null -eq $uobj.stress.protocolPassed -and $null -eq $uobj.stress.recordedLoopRateUnit -and ($uobj.run.reasonCodes -contains 'stress-loop-unit-invalid')) 'stress abnormal unit omitted/null'
    $r=Invoke-ReaderCase 'r2-stress-summary' $files.stressSummary 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and $null -eq $r.stress.protocolPassed -and ($r.stress.fields|Where-Object{$_.key -eq 'bestScore'}).status -eq 'conflict' -and ($r.stress.fields|Where-Object{$_.key -eq 'worstScore'}).status -eq 'conflict') 'stress summary contradiction'
    $r=Invoke-ReaderCase 'r2-stress-loop-status-missing' $files.stressLoopStatusMissing 0 -ParseJson
    Assert-True ($r.run.status -eq 'incomplete' -and $null -eq $r.stress.protocolPassed -and ($r.run.reasonCodes -contains 'stress-loop-status-missing') -and $r.stress.recordedLoopResults -eq 20) 'missing loop status blocks protocol without reinterpreting reported summary'
    $r=Invoke-ReaderCase 'r2-stress-passed-blank' $files.stressBlankPassed 0 -ParseJson
    Assert-True ($r.run.status -eq 'incomplete' -and $null -eq $r.stress.protocolPassed -and ($r.stress.fields|Where-Object{$_.key -eq 'passed'}).status -eq 'missing' -and $null -eq ($r.stress.fields|Where-Object{$_.key -eq 'passed'}).reportedValue) 'blank Passed is missing and never an adopted flag'
    $r=Invoke-ReaderCase 'r2-stress-loops-large' $files.stressHugeLoops 0 -ParseJson
    Assert-True ($r.run.status -eq 'incomplete' -and $null -eq $r.stress.protocolPassed -and ($r.run.reasonCodes -contains 'stress-loop-records-missing') -and ($r.stress.fields|Where-Object{$_.key -eq 'loopsDone'}).reportedValue -eq '999999999999') 'large integral LoopsDone is bounded without internal overflow or protocol adoption'
    $r=Invoke-ReaderCase 'r2-stress-top-status' $files.stressTopStatus 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and $null -eq $r.stress.protocolPassed -and ($r.stress.fields|Where-Object{$_.key -eq 'passed'}).status -eq 'invalid' -and ($r.stress.fields|Where-Object{$_.key -eq 'passed'}).reportedValue -eq '1') 'nonzero Arielle stress summary status blocks adoption'

    # R2 F4: inspect every identity occurrence and verify workload identities.
    $r=Invoke-ReaderCase 'r2-id-invalid' $files.idInvalid 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and $r.source.runIdentityCrossMemberConsistent -eq $false -and $null -eq $r.source.runAlias -and ($r.run.reasonCodes -contains 'run-identity-format-invalid')) 'identity invalid occurrence not filtered'
    $r=Invoke-ReaderCase 'r2-id-duplicate' $files.idDuplicate 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and $r.source.runIdentityCrossMemberConsistent -eq $false -and $null -eq $r.source.runAlias) 'identity duplicate Arielle conflict'
    $r=Invoke-ReaderCase 'r2-id-sibling-conflict' $files.idSiblingConflict 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and $r.source.runIdentityCrossMemberConsistent -eq $false -and $null -eq $r.source.runAlias -and ($r.run.reasonCodes -contains 'run-identity-conflict')) 'second Result identity under one result node is inspected'
    $r=Invoke-ReaderCase 'r2-id-canonical-form' $files.idCanonicalForm 0 -ParseJson
    Assert-True ($r.run.status -eq 'completed' -and $r.source.runIdentityCrossMemberConsistent -eq $true -and $r.source.runAlias -ceq $steelAlias) 'equivalent GUID forms normalize to one canonical identity and alias'
    $r=Invoke-ReaderCase 'r2-id-incomplete' $files.idIncomplete 0 -ParseJson
    Assert-True ($r.run.status -eq 'completed' -and $r.parser.status -eq 'limited' -and $null -eq $r.source.runIdentityCrossMemberConsistent -and $null -eq $r.source.runAlias -and ($r.run.localConsistency.reasonCodes -contains 'run-identity-incomplete')) 'identity missing side is null limited'
    foreach($idCase in @('onlyAConflict','onlyRConflict')){
        $r=Invoke-ReaderCase ('id-'+$idCase) $files[$idCase] 0 -ParseJson
        Assert-True ($r.run.status -eq 'conflict' -and $false -eq $r.source.runIdentityCrossMemberConsistent -and $null -ne $r.source.runIdentityCrossMemberConsistent -and $null -eq $r.source.runAlias -and ($r.run.reasonCodes -contains 'run-identity-conflict') -and ($r.run.localConsistency.reasonCodes -notcontains 'run-identity-incomplete')) ('conflicting identities with missing peer: '+$idCase)
    }
    $r=Invoke-ReaderCase 'r2-gt1-duplicate' $files.gt1Duplicate 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and (Find-Score $r 'graphics-test-1').status -eq 'conflict' -and (Find-Score $r 'graphics-test-2').status -eq 'missing' -and (Find-Score $r 'cpu').status -eq 'valid' -and (Find-Score $r 'overall').status -eq 'conflict') 'workload duplicate preserves independent CPU'
    $r=Invoke-ReaderCase 'r2-work-type' $files.workTypeConflict 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and (Find-Score $r 'graphics-test-1').status -eq 'missing' -and (Find-Score $r 'graphics-test-2').status -eq 'valid' -and (Find-Score $r 'cpu').status -eq 'valid' -and ($r.run.reasonCodes -contains 'workload-identity-result-type-conflict')) 'workload name/result_type conflict'
    $raw=Invoke-ReaderCase 'r2-work-unknown' $files.unknownWork 0
    $allOut=([string]$raw.'Windows PowerShell 5.1Raw'.Stdout)+([string]$raw.'PowerShell 7Raw'.Stdout)
    $uobj=([string]$raw.'Windows PowerShell 5.1Raw'.Stdout)|ConvertFrom-Json
    Assert-True ($allOut -notmatch 'PRIVATE-WORKLOAD-SENTINEL' -and $uobj.run.status -eq 'incomplete' -and (Find-Score $uobj 'graphics-test-1').status -eq 'valid' -and (Find-Score $uobj 'graphics-test-2').status -eq 'missing' -and (Find-Score $uobj 'cpu').status -eq 'valid') 'unknown workload omitted and not counted'
    $r=Invoke-ReaderCase 'r2-cpu-missing' $files.missingCpu 0 -ParseJson
    Assert-True ($r.run.status -eq 'incomplete' -and (Find-Score $r 'graphics').status -eq 'valid' -and (Find-Score $r 'graphics-test-1').status -eq 'valid' -and (Find-Score $r 'graphics-test-2').status -eq 'valid' -and (Find-Score $r 'cpu').status -ne 'valid' -and (Find-Score $r 'overall').status -ne 'valid') 'standard CPU missing blocks CPU/Overall only'
    $r=Invoke-ReaderCase 'r2-setting-strict-case' $files.lowerPreset 0 -ParseJson
    Assert-True ($r.run.status -eq 'completed' -and $r.parser.status -eq 'limited' -and $null -eq $r.test.preset -and ($r.limitations -contains 'setting-value-rejected')) 'lowercase preset is rejected rather than echoed as a non-enum value'
    $r=Invoke-ReaderCase 'r2-foreign-known-score-label' $files.foreignScore 0 -ParseJson
    Assert-True ($r.run.status -eq 'conflict' -and $r.parser.status -eq 'conflict' -and ($r.run.reasonCodes -contains 'project-score-field-conflict') -and (Find-Score $r 'overall').status -eq 'valid' -and (Find-Score $r 'graphics').status -eq 'valid' -and (Find-Score $r 'cpu').status -eq 'valid') 'known scoring label from another project conflicts without erasing independently valid fields'

    $readScope=Invoke-ReaderCase 'unused-members' $files.nonRead 0 -ParseJson
    Assert-True ((@($readScope.source.membersRead) -join '|') -eq 'Result.xml|Arielle.xml' -and $readScope.run.status -eq 'completed') 'default read scope'

    foreach($bad in @('invalid','missing','unexpected','duplicate','traversal','encrypted','corrupt','tooMany','oversize','declared','total','dtd','deep','elements','nonXml')){
        [void](Invoke-ReaderCase ('reject-'+$bad) $files[$bad] 2 -ExpectedError $rejection)
    }
    [void](Invoke-ReaderCase 'reject-missing-path' (Join-Path $tempRoot 'no-such-file.3dmark-result') 2 -ExpectedError $rejection)
    [void](Invoke-ReaderCase 'reject-directory' $tempRoot 2 -ExpectedError $rejection)

    $heldPath=Join-Path $tempRoot 'being-written.3dmark-result'
    [IO.File]::WriteAllBytes($heldPath,$utf8.GetBytes('partial'))
    $writer=[IO.File]::Open($heldPath,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::ReadWrite)
    try { [void](Invoke-ReaderCase 'incomplete-write' $heldPath 1 -ExpectedError $readFailure) }
    finally { $writer.Dispose() }

    $topKeys=@($r.PSObject.Properties.Name)
    Assert-True (($topKeys -join '|') -ceq 'schemaVersion|parser|source|test|times|settings|run|scores|stress|limitations') 'top-level contract key order/whitelist'
    $rawSuccess=(Invoke-ReaderCase 'raw-whitelist' $files.steel 0).'PowerShell 7Raw'.Stdout
    Assert-True ($rawSuccess -notmatch 'C:\\|\\Users\\|file:///|<benchmark|SYNTHETIC-') 'success output leaked path/raw XML/sentinel'

    }

    # Discovery uses only local synthetic inputs. Reuse the bounded Phase 4-A host.
    if ($DiscoveryOnly) {
        $single=Invoke-ReaderCase 'directory-path-smoke' $files.steel 0 -ParseJson
        Assert-True ($single.schemaVersion -ceq '3dmark-run-summary-v1.0' -and (Find-Score $single 'overall').value -eq '4418') 'single-file contract retained'
    }
    function Invoke-DirectoryCase {
        param([string]$Name,[string[]]$Options,[int]$Expected=0)
        $first=$null
        foreach($engine in $engines) {
            $argv=@('-NoProfile','-NonInteractive','-File',$reader,'-Directory',$folder)+$Options
            $proc=Invoke-PcwbManagedProcess -FilePath $engine.Path -Arguments $argv -WorkingDirectory $tempRoot -TimeoutMilliseconds 30000 -CleanupTimeoutMilliseconds 10000
            if($proc.TimedOut -or $proc.CleanupStatus -ne 'complete'){throw "directory/$Name lifecycle failure"}
            Assert-True ($proc.ExitCode -eq $Expected) "directory/$Name exit"
            Assert-True (($proc.Stdout+$proc.Stderr) -notmatch 'PCHW-PRIVATE|SYNTHETIC-|11111111-2222|[A-Za-z]:\\') "directory/$Name privacy"
            if ($Expected -eq 0) {
                Assert-True ([string]::IsNullOrEmpty($proc.Stderr)) "directory/$Name stderr"
                if ($Name -eq 'day') { Assert-True ($proc.Stdout.Contains('"startUtc":"2026-12-03T05:29:31.543148200Z"')) 'embedded UTC precision independent of file date' }
                if ($null -eq $first) { $first=$proc.Stdout }
                else { Assert-True ($first -ceq $proc.Stdout) "directory/$Name engines" }
            } else {
                Assert-True ([string]::IsNullOrEmpty($proc.Stdout) -and $proc.Stderr.Trim() -ceq '3DMark directory request rejected. Check scope, preview again or select up to 12 current IDs.') "directory/$Name rejection"
            }
        }
        if($Expected -eq 0){ return ($first | ConvertFrom-Json) }
    }
    $folder=Join-Path $tempRoot 'PCHW-PRIVATE results'
    $nested=Join-Path $folder 'nested'
    [void][IO.Directory]::CreateDirectory($nested)
    [IO.File]::Copy($files.steel,(Join-Path $nested 'nested.3dmark-result'))
    [IO.File]::Copy($files.steel,(Join-Path $folder 'ignore.3dmark-result.txt'))
    $empty=Invoke-DirectoryCase 'empty' @('-Start','1')
    Assert-True ($empty.eligibleInScope -eq 0 -and $empty.items.Count -eq 0 -and $null -eq $empty.nextStart) 'empty scope'
    $originalFolder=$folder
    $folder=[IO.Path]::Combine($folder,'..')
    Invoke-DirectoryCase 'parent' @('-Start','1') 2
    $folder=$originalFolder
    $when=[datetime]::new(2026,12,6,12,0,0,[DateTimeKind]::Local)
    $readerInputHash=Get-Sha256Hex -File $files.steel
    $sources=@($files.idDuplicate,$files.steel,$files.custom10,$files.fail,$files.stress,$files.zero)
    for($j=0;$j -lt $sources.Count;$j++){
        $dest=Join-Path $folder "PCHW-PRIVATE-$j.3DMARK-RESULT"
        [IO.File]::Copy($sources[$j],$dest)
        [IO.File]::SetLastWriteTime($dest,$when.AddMinutes(-$j))
    }
    $bad=Join-Path $folder 'bad.3dmark-result'
    [IO.File]::WriteAllText($bad,'invalid archive')
    [IO.File]::SetLastWriteTime($bad,$when.AddMinutes(1))
    $old=Join-Path $folder 'older.3dmark-result'
    [IO.File]::Copy($files.steel,$old)
    [IO.File]::SetLastWriteTime($old,$when.AddDays(-1))
    [IO.File]::WriteAllBytes((Join-Path $folder 'empty.3dmark-result'),[byte[]]::new(0))
    $dayArgs=@('-ModifiedDay','2026-12-06')
    $preview=Invoke-DirectoryCase 'preview' $dayArgs
    Assert-True ($preview.attempted -eq 0 -and $preview.items.Count -eq 7 -and $preview.outsideDay -eq 1 -and $preview.skipped -eq 1) 'directory nonrecursive exact extension and local day'
    foreach($item in $preview.items){
        Assert-True ($item.state -eq 'metadata' -and $item.id -cmatch '^[a-f0-9]{32}$' -and ($item.PSObject.Properties.Name -join ',') -ceq 'id,modifiedUtc,bytes,state') 'metadata only'
    }
    $batch=Invoke-DirectoryCase 'day' ($dayArgs+@('-InspectDay'))
    $rows=$batch.items
    Assert-True ($batch.attempted -eq 7 -and $batch.unread -eq 1 -and $rows[0].state -eq 'rejected') 'bad archive isolated'
    Assert-True ($rows[1].run.status -eq 'conflict' -and $rows[2].run.status -eq 'completed' -and $rows[2].parserStatus -eq 'supported') 'conflict state reset'
    Assert-True ($rows[2].sha256 -ceq $readerInputHash -and (Find-Score $rows[2] 'overall').value -eq '4418' -and $rows[2].times.start.status -eq 'valid') 'source binding and embedded date'
    Assert-True ($rows[3].test.mode -eq 'custom' -and $null -eq (Find-Score $rows[3] 'overall').value -and (Find-Score $rows[3] 'graphics').value -eq '19098') 'custom placeholder'
    Assert-True ($rows[4].run.status -eq 'canceled' -and $null -eq (Find-Score $rows[4] 'overall').value) 'canceled record preserved'
    Assert-True ($rows[5].stress.protocolPassed -eq $true -and $rows[5].stress.recordedLoopResults -eq 20 -and $rows[5].scores.Count -eq 0) 'stress protocol'
    Assert-True ((Find-Score $rows[6] 'overall').value -ceq '0') 'real zero'
    $ids=@($preview.items[3].id,$preview.items[2].id,$preview.items[2].id) -join ','
    $picked=Invoke-DirectoryCase 'ids' @('-SelectId',$ids,'-Project','steel-nomad')
    Assert-True ($picked.attempted -eq 2 -and $picked.items[0].state -eq 'read' -and $picked.items[1].state -eq 'other-project' -and $picked.unreturned -eq 6) 'selected IDs, project and order'
    [IO.File]::SetLastWriteTime($bad,$when.AddMinutes(2))
    Invoke-DirectoryCase 'stale' @('-SelectId',($preview.items[0].id+','+$preview.items[2].id)) 2
    Invoke-DirectoryCase 'invalid-project' ($dayArgs+@('-InspectDay','-Project','PRIVATE-UNKNOWN')) 2
    Invoke-DirectoryCase 'mixed' @('-Path',$files.steel) 2
    Invoke-DirectoryCase 'no-day' @('-InspectDay') 2
    Invoke-DirectoryCase 'bad-day' @('-ModifiedDay','2026-02-30') 2
    for($j=0;$j -lt 6;$j++){
        $dest=Join-Path $folder "copy$j.3dmark-result"
        [IO.File]::Copy($files.steel,$dest)
        [IO.File]::SetLastWriteTime($dest,$when)
    }
    Invoke-DirectoryCase 'over-budget' ($dayArgs+@('-InspectDay')) 2
    $page=Invoke-DirectoryCase 'first' $dayArgs
    $tail=Invoke-DirectoryCase 'tail' ($dayArgs+@('-Start','13'))
    Assert-True ($page.nextStart -eq 13 -and $page.items.Count -eq 12 -and $tail.items.Count -eq 1 -and $null -eq $tail.nextStart -and $page.items.id -cnotcontains $tail.items[0].id) 'paging boundary'

    if ($DiscoveryOnly) { Write-Host "Directory subset only" }
    }
    if (-not $DiscoveryOnly) {
        function Invoke-AnalysisCase {
            param([string]$Name,[string[]]$Options,[int]$Expected=0,[string]$ScriptFile=$reader)
            $firstJson=$null
            foreach ($engine in $engines) {
                $cmdArgs=@('-NoProfile','-NonInteractive','-File',$ScriptFile)+$Options
                $proc=Invoke-PcwbManagedProcess -FilePath $engine.Path -Arguments $cmdArgs -WorkingDirectory $tempRoot -TimeoutMilliseconds 30000 -CleanupTimeoutMilliseconds 10000
                if ($proc.TimedOut -or $proc.CleanupStatus -ne 'complete') { throw "analysis/$Name lifecycle" }
                Assert-True ($proc.ExitCode -eq $Expected) "analysis/$Name exit"
                Assert-True (($proc.Stdout+$proc.Stderr) -notmatch 'PCHW-PRIVATE|SYNTHETIC-|11111111-2222|22222222-3333|[A-Za-z]:\\|<benchmark') "analysis/$Name privacy"
                if ($Expected -ne 0) {
                    Assert-True (-not $proc.Stdout -and $proc.Stderr.Trim() -ceq '3DMark analysis request or source rejected.') "analysis/$Name controlled refusal"
                    continue
                }
                Assert-True (-not $proc.Stderr -and $proc.Stdout.Trim() -notmatch '[\r\n]') "analysis/$Name streams"
                $item=$proc.Stdout | ConvertFrom-Json
                $json=$item | ConvertTo-Json -Compress -Depth 20
                if ($null -eq $firstJson) { $firstJson=$json }
                else { Assert-True ($json -ceq $firstJson) "analysis/$Name cross-engine agreement" }
            }
            if ($Expected -eq 0) { return $item }
        }

        $dir=Join-Path $tempRoot 'PCHW-PRIVATE-score'
        [void][IO.Directory]::CreateDirectory($dir)
        $baseFile=Join-Path $dir 'base.3dmark-result'
        $nextFile=Join-Path $dir 'next.3dmark-result'
        [IO.File]::Copy($files.steel,$baseFile)
        $newA=$docsSteel.Arielle.Replace('11111111-2222-4333-8444-555555555555','22222222-3333-4444-8555-666666666666').Replace('4418','4374')
        $newR=$docsSteel.Result.Replace('11111111-2222-4333-8444-555555555555','22222222-3333-4444-8555-666666666666').Replace('4418','4374')
        New-Utf8Zip $nextFile (Get-StandardEntries $docsSteel $newA $newR)
        [IO.File]::SetLastWriteTimeUtc($baseFile,[datetime]::UtcNow.AddDays(-2))
        $beforeFiles=@([IO.Directory]::GetFiles($dir) | Sort-Object | ForEach-Object { Get-Sha256Hex $_ })
        $pair=@('-Path',$baseFile,'-AfterPath',$nextFile)
        $conditions=@('-SameConditions','-Upscaling','native')
        $comparison=@('-Analysis','Compare','-ScoreKey','overall')
        $goal=@('-Analysis','Goal','-ScoreKey','overall')
        $o=Invoke-AnalysisCase 'pair' ($pair+$comparison+$conditions)
        Assert-True ($o.state -ceq 'evaluated' -and $o.sources[0].sha256 -ceq (Get-Sha256Hex $baseFile) -and $o.sources[1].score.value -ceq '4374') 'source order'
        $delta=$o.summary.configurations[1].metrics[0].change
        Assert-True ($delta.absoluteDelta -ceq '-44' -and $delta.relativeChangePercent -like '-0.995*') 'D3 delta'
        $o=Invoke-AnalysisCase 'portable' ($pair+$comparison+$conditions) 0 $portableReader
        Assert-True ($o.summary.configurations[1].metrics[0].change.absoluteDelta -ceq '-44') 'portable D3'
        $o=Invoke-AnalysisCase 'retain' ($pair+$goal+$conditions+@('-RetainPercent','99'))
        Assert-True ($o.summary.overall -ceq 'pass' -and $o.summary.goals[0].target -ceq '-1') 'retention pass'
        $o=Invoke-AnalysisCase 'precise' ($pair+$goal+$conditions+@('-RetainPercent','99.01')) 0 $portableReader
        Assert-True ($o.summary.overall -ceq 'fail' -and $o.summary.goals[0].target -ceq '-0.99') 'portable retention boundary'
        foreach ($key in @('graphics','overall','cpu')) {
            $o=Invoke-AnalysisCase $key @('-Path',$files.spy,'-Analysis','Goal','-ScoreKey',$key,'-MinimumScore','17000')
            $want=@{graphics='17504';overall='16911';cpu='14190'}
            Assert-True ($o.summary.goals[0].actual -ceq $want[$key] -and (($o.summary.overall -ceq 'pass') -eq ($key -ceq 'graphics'))) 'score isolation'
        }
        $floor=$goal+@('-MinimumScore','0')
        $o=Invoke-AnalysisCase 'zero' (@('-Path',$files.zero)+$floor)
        Assert-True ($o.summary.overall -ceq 'pass' -and $o.summary.goals[0].actual -ceq '0') 'real zero'
        foreach ($bad in @('custom10','stress','fail','idDuplicate')) {
            $o=Invoke-AnalysisCase $bad (@('-Path',$files[$bad])+$floor)
            Assert-True ($o.state -ceq 'blocked' -and $null -eq $o.summary -and $o.reasons.Count -gt 0) "blocked $bad"
        }
        $o=Invoke-AnalysisCase 'no-condition' ($pair+$comparison)
        Assert-True ($o.reasons -contains 'conditions-unconfirmed' -and $null -eq $o.summary) 'no assumed conditions'
        $o=Invoke-AnalysisCase 'same-run' (@('-Path',$baseFile,'-AfterPath',$files.zero)+$comparison+$conditions)
        Assert-True ($o.reasons -contains 'same-run' -and $o.reasons -contains 'settings-not-identical' -and $null -eq $o.summary) 'distinct bytes same run'
        $o=Invoke-AnalysisCase 'project' (@('-Path',$files.spy,'-AfterPath',$nextFile)+$comparison+$conditions)
        Assert-True ($o.reasons -contains 'different-project' -and $null -eq $o.summary) 'project mismatch'
        $o=Invoke-AnalysisCase 'zero-base' (@('-Path',$files.zero,'-AfterPath',$nextFile,'-RetainPercent','90')+$goal+$conditions)
        Assert-True ($o.reasons -contains 'zero-retention-base' -and $null -eq $o.summary) 'zero denominator'
        $preview=Invoke-AnalysisCase 'directory' @('-Directory',$dir)
        $ids=$preview.items[1].id+','+$preview.items[0].id
        $orderedRequest=@('-Directory',$dir,'-SelectId',$ids)+$comparison+$conditions
        $o=Invoke-AnalysisCase 'order' $orderedRequest
        Assert-True ($o.summary.configurations[1].metrics[0].change.absoluteDelta -ceq '-44') 'selection order overrides file dates'
        Invoke-AnalysisCase 'threshold' ($pair+$goal+$conditions+@('-RetainPercent','100.01')) 2
        Invoke-AnalysisCase 'ambiguous' ($pair+$comparison+$conditions+@('-MinimumScore','1')) 2
        Invoke-AnalysisCase 'missing-key' ($pair+$conditions+@('-Analysis','Compare')) 2
        $afterFiles=@([IO.Directory]::GetFiles($dir) | Sort-Object | ForEach-Object { Get-Sha256Hex $_ })
        Assert-True (($beforeFiles -join ',') -ceq ($afterFiles -join ',')) 'analysis leaves input files unchanged'
        [IO.File]::SetLastWriteTimeUtc($baseFile,[datetime]::UtcNow.AddDays(-4))
        Invoke-AnalysisCase 'stale' $orderedRequest 2
    }
    Write-Host "3DMark result reader tests: $($script:assertions) assertions"
}
finally {
    if(Test-Path -LiteralPath $tempRoot){Remove-Item -LiteralPath $tempRoot -Recurse -Force}
}

if($script:failures.Count -gt 0){
    Write-Host '3DMark result reader tests: FAIL' -ForegroundColor Red
    foreach($failure in $script:failures){Write-Host "- $failure"}
    exit 1
}
Write-Host '3DMark result reader tests: PASS' -ForegroundColor Green
exit 0
