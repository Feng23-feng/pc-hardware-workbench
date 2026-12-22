#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Path, [string]$OutputPath, [string]$NodesPath,
    [string]$Layout = 'Desktop', [switch]$MatchedWorkload,
    [switch]$Simulated, [switch]$Distribution, [switch]$SummaryOnly,
    [string]$View = 'Full', [string[]]$Voltage = @(), [string[]]$SettingNode = @(),
    [string]$VoltageMin = '', [string]$VoltageMax = '',
    [switch]$AllVoltages, [switch]$AllSettingNodes,
    [string]$Catalog = '', [string]$CatalogStart = '1', [string]$CatalogCount = '',
    [string]$ExpectedEvidenceVersion = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture
$summaryVoltageRowLimit = 8192
$summaryDistributionEntryLimit = 32768
function Require([bool]$Ok) { if (!$Ok) { throw 'Invalid V/F input' } }
function Read-TableBytes([string]$File) {
    $filePath = Assert-LocalReadFilePath -Path $File
    $item = Get-Item -LiteralPath $filePath -Force
    Require (([int]$item.Attributes -band 0x441400) -eq 0)
    $stream = [IO.File]::Open($filePath,'Open','Read','Read')
    try {
        Require ($stream.Length -gt 0 -and $stream.Length -le 1048576)
        $buf = [byte[]]::new([int]$stream.Length)
        $pos = 0
        while ($pos -lt $buf.Length) {
            $n = $stream.Read($buf,$pos,$buf.Length-$pos)
            Require ($n -gt 0)
            $pos += $n
        }
        Require ($stream.ReadByte() -eq -1)
        return ,$buf
    } finally { $stream.Dispose() }
}
function Read-Prepared([string]$File,[string]$Header) {
    $bytes = Read-TableBytes $File
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
    $text = [Text.UTF8Encoding]::new($false,$true).GetString($bytes)
    if ($text[0] -eq [char]0xfeff) { $text = $text.Substring(1) }
    $rows = ($text -replace '\r?\n\z','') -split '\r?\n'
    Require ($rows.Count -ge 3 -and $rows[0].Equals($Header))
    return @{Hash=$hash;Rows=$rows;Bytes=$bytes}
}
function Value([string]$Cell) {
    Require ($Cell -cmatch '\A[0-9]{1,5}(?:\.[0-9]{1,3})?\z')
    $n = [decimal]::Parse($Cell,$inv)
    Require ($n -gt 0)
    return $n
}
function Num([decimal]$N) { $N.ToString('0.####',$inv) }
function Win-Time([int]$Second) {
    return ('{0:00}:{1:00}' -f [math]::Floor($Second/60),($Second%60))
}
function Get-Median($Values) {
    $Values.Sort()
    $mid = [int][math]::Floor($Values.Count/2)
    if ($Values.Count % 2) { return $Values[$mid] }
    return ($Values[$mid-1]+$Values[$mid])/2
}
function New-Window {
    return @{Start=-1;Last=-1;Total=0;Temperature=[decimal]0;Observed=0;ByVoltage=@{}}
}
function Measure-Records($Source) {
    # Keep timestamps absolute across the two windows. Missing pairs are never zero samples.
    $parts = @((New-Window),(New-Window))
    $last = -1
    $previous = 0
    $counts = @{}
    $freq = @{}
    for ($i=1;$i -lt $Source.Rows.Count;$i++) {
        $cells = $Source.Rows[$i].Split(',')
        Require ($cells.Count -eq 6 -and $cells[0].Equals('B') -and $cells[1] -cmatch '\A[12]\z')
        Require ($cells[2] -cmatch '\A[0-9]{1,7}\z')
        $sec = [int]$cells[2]
        $k = [int]$cells[1]-1
        $w = $parts[$k]
        Require ($k -ge $previous -and $sec -gt $last)
        $previous = $k
        $last = $sec
        if ($w.Start -lt 0) { $w.Start = $sec }
        $w.Last = $sec
        if ($cells[5] -ne '') {
            Require ($cells[5] -cmatch '\A-?[0-9]{1,3}(?:\.[0-9]{1,3})?\z')
            $w.Temperature += [decimal]::Parse($cells[5],$inv)
            $w.Observed++
        }
        $v = Value $cells[3]
        $f = Value $cells[4]
        if (!$w.ByVoltage.ContainsKey($v)) {
            $w.ByVoltage[$v] = [Collections.Generic.List[decimal]]::new()
        }
        $w.ByVoltage[$v].Add($f)
        $w.Total++
        $freq[$f] = 1
        $counts[$v]++
    }
    Require ($parts[0].Total -gt 0 -and $parts[1].Total -gt 0)
    $volts = @($counts.Keys | Sort-Object)
    $focus = $null
    $best = 0
    foreach ($v in $volts) {
        if ($parts[0].ByVoltage.ContainsKey($v) -and $parts[1].ByVoltage.ContainsKey($v) -and $counts[$v] -gt $best) {
            $focus = $v
            $best = $counts[$v]
        }
    }
    foreach ($w in $parts) {
        $w.Median = @{}
        $w.MaxCount = 0
        foreach ($v in $w.ByVoltage.Keys) {
            $w.Median[$v] = Get-Median $w.ByVoltage[$v]
            $w.MaxCount = [math]::Max($w.MaxCount,$w.ByVoltage[$v].Count)
        }
    }
    return @{Parts=$parts;Volts=$volts;Focus=$focus;Frequencies=@($freq.Keys | Sort-Object)}
}
function Get-Settings($Source) {
    $prev = 0
    for ($i=1;$i -lt $Source.Rows.Count;$i++) {
        $c = $Source.Rows[$i].Split(',')
        Require ($c.Count -eq 3)
        $v = Value $c[0]
        Require ($v -gt $prev)
        $prev = $v
        @{Voltage=$v;A=(Value $c[1]);B=(Value $c[2])}
    }
}
function Exact([decimal]$N) {
    if ($N -eq 0) { return '0' }
    return $N.ToString('0.############################',$inv)
}
function Get-Window-Voltage-View($Window,[decimal]$Voltage) {
    $count = 0
    $median = $null
    if ($Window.ByVoltage.ContainsKey($Voltage)) {
        $count = $Window.ByVoltage[$Voltage].Count
        $median = $Window.Median[$Voltage]
    }
    $share = [decimal]$count/[decimal]$Window.Total
    return @{Count=$count;Share=$share;Median=$median}
}
function Get-Window-Temperature($Window) {
    $missing = [int]$Window.Total-[int]$Window.Observed
    if ($missing -eq 0) {
        return @{Observed=$Window.Observed;Missing=0;Completeness='complete';
            Mean=($Window.Temperature/[decimal]$Window.Total);UnavailableReason=$null}
    }
    if ($Window.Observed -eq 0) {
        return @{Observed=0;Missing=$missing;Completeness='missing';
            Mean=$null;UnavailableReason='no-temperature-observations'}
    }
    return @{Observed=$Window.Observed;Missing=$missing;Completeness='partial';
        Mean=$null;UnavailableReason='incomplete-temperature-series'}
}
function Find-Setting($Settings,[decimal]$Voltage) {
    for ($i=0; $i -lt $Settings.Count; $i++) {
        if ($Settings[$i].Voltage -eq $Voltage) {
            return @{Index=$i+1;Row=$Settings[$i]}
        }
    }
    return $null
}
function Get-Focus-Analysis($Model,$Settings) {
    $focus = $Model.Focus
    if ($null -eq $focus) {
        return @{Available=$false;Voltage=$null;Early=$null;Late=$null;Delta=$null;SettingMatch=$null}
    }
    $early = Get-Window-Voltage-View $Model.Parts[0] $focus
    $late = Get-Window-Voltage-View $Model.Parts[1] $focus
    return @{
        Available=$true;Voltage=$focus;Early=$early;Late=$late;
        Delta=($late.Median-$early.Median);SettingMatch=(Find-Setting $Settings $focus)
    }
}
function Get-Distribution-Data($Model,[int]$EntryLimit=0) {
    $groups = [Collections.Generic.List[object]]::new()
    $entries = 0
    $combinations = 0
    foreach ($v in $Model.Volts) {
        $hist = @{}
        foreach ($k in 0,1) {
            if (!$Model.Parts[$k].ByVoltage.ContainsKey($v)) { continue }
            foreach ($f in $Model.Parts[$k].ByVoltage[$v]) {
                if (!$hist.ContainsKey($f)) { $hist[$f] = @(0,0) }
                $hist[$f][$k]++
            }
        }
        $cells = [Collections.Generic.List[object]]::new()
        foreach ($f in @($hist.Keys | Sort-Object -Descending)) {
            $earlyCount = [int]$hist[$f][0]
            $lateCount = [int]$hist[$f][1]
            $added = 0
            if ($earlyCount -gt 0) { $added++ }
            if ($lateCount -gt 0) { $added++ }
            if ($EntryLimit -gt 0) { Require (($entries+$added) -le $EntryLimit) }
            $entries += $added
            $combinations++
            $cells.Add([pscustomobject]@{Frequency=$f;EarlyCount=$earlyCount;LateCount=$lateCount})
        }
        $groups.Add([pscustomobject]@{Voltage=$v;Cells=@($cells.ToArray())})
    }
    return @{Groups=@($groups.ToArray());EntryCount=$entries;CombinationCount=$combinations}
}

# SVG geometry is independent of the host's decimal separator.
function Put([string]$S) { [void]$svg.AppendLine($S) }
function Box($X,$Y,$Width,$Height,$Color) {
    Put "<rect x='$(Num $X)' y='$(Num $Y)' width='$(Num $Width)' height='$(Num $Height)' fill='$Color'/>"
}
function Line($X,$Y,$X2,$Y2,$Color,$Weight=1,$Extra='') {
    Put "<line x1='$(Num $X)' y1='$(Num $Y)' x2='$(Num $X2)' y2='$(Num $Y2)' stroke='$Color' stroke-width='$Weight' $Extra/>"
}
function Dot($X,$Y,$Radius,$Color) {
    Put "<circle cx='$(Num $X)' cy='$(Num $Y)' r='$(Num $Radius)' fill='$Color'/>"
}
function Txt($X,$Y,$Message,$Size=14,$Color=$fg,$Anchor='start',$Bold=400) {
    $safe = [Security.SecurityElement]::Escape([string]$Message)
    Put "<text x='$(Num $X)' y='$(Num $Y)' font-size='$Size' fill='$Color' text-anchor='$Anchor' font-weight='$Bold'>$safe</text>"
}
function XPos($V) { return $left+($V-$xmin)*($right-$left)/($xmax-$xmin) }
function YPos($F) { return $top+($hi-$F)*$plotHeight/($hi-$lo) }
function Draw-Pair($V,$A,$B) {
    $x = XPos $V
    $r = if ($mobile) { 3.5 } else { 4 }
    $side = if ($mobile) { 6.2 } else { 7 }
    if ($null -ne $A) { $y1 = YPos $A }
    if ($null -ne $B) { $y2 = YPos $B }
    $kind = 'single'
    if ($null -ne $A -and $null -ne $B) {
        $dist = [math]::Abs($y1-$y2)
        $kind = if ($A -eq $B) { 'equal' } elseif ($dist -lt 7) { 'close' } else { 'pair' }
        if ($kind -eq 'close') { $r = 2.8 }
    }
    Put "<g data-mv='$(Num $V)' data-pair='$kind'>"
    if ($kind -eq 'equal') {
        Dot $x $y1 5 $blue
        Box ($x-2.5) ($y1-2.5) 5 5 $purple
    } else {
        if ($kind -ne 'single') { Line $x $y1 $x $y2 '#8799ab' 2 }
        if ($null -ne $A) { Dot $x $y1 $r $blue }
        if ($null -ne $B) {
            if ($kind -eq 'close') {
                # Hollow square keeps the other centre visible at subpixel separation.
                Put "<rect x='$(Num ($x-4))' y='$(Num ($y2-4))' width='8' height='8' fill='none' stroke='$purple' stroke-width='1.6'/>"
            } else { Box ($x-$side/2) ($y2-$side/2) $side $side $purple }
        }
    }
    Put '</g>'
}

function Draw-XAxis {
    $ticks = if ($mobile) { 3 } else { 6 }
    for ($i=0;$i -le $ticks;$i++) {
        $tick = $xmin+($xmax-$xmin)*$i/$ticks
        $px = XPos $tick
        Line $px $top $px ($top+$plotHeight) $grid
        Txt $px ($top+$plotHeight+21) ($tick.ToString('0.###',$inv)) 11 $sub middle
    }
    if ($mobile) {
        Txt $right ($top+$plotHeight+43) '电压 mV' 11 $sub end
    } else {
        Txt $margin ($top+$plotHeight+21) 'mV' 11 $sub
    }
}

function Draw-Panel($Y,$Mode) {
    $top = $Y+60
    $plotHeight = 170
    $isSetting = $Mode -eq 'settings'
    if ($isSetting) {
        $values = @(foreach ($row in $settings) { $row.A; $row.B })
        $heading = '设定曲线'
        $labels = @('A 基准','B 调整')
    } else {
        $values = @($early.Median.Values)+@($late.Median.Values)
        $heading = 'B 运行中位数'
        $labels = @('前段','后段')
    }
    $sorted = @($values | Sort-Object)
    $pad = [math]::Max([decimal]30,($sorted[-1]-$sorted[0])/8)
    $lo = [math]::Max(0.0,[math]::Floor(($sorted[0]-$pad)/20)*20)
    $hi = [math]::Ceiling(($sorted[-1]+$pad)/20)*20
    Put "<g data-panel='$Mode' data-min='$(Num $lo)' data-max='$(Num $hi)'>"
    Txt $margin $Y $heading $section $fg start 700
    for ($k=0;$k -lt 2;$k++) {
        $lx = $right-150+$k*82
        if ($k -eq 0) { Dot $lx ($Y-5) 4 $blue }
        elseif ($isSetting) { Dot $lx ($Y-5) 4 $teal }
        else { Box ($lx-3.5) ($Y-8.5) 7 7 $purple }
        Txt ($lx+10) $Y $labels[$k] 12 $sub
    }
    Txt $margin ($top-15) 'MHz' 11 $sub
    foreach ($i in 0..4) {
        $f = $hi-($hi-$lo)*$i/4
        $py = YPos $f
        Line $left $py $right $py $grid
        Txt ($left-7) ($py+4) (Num $f) 11 $sub end
    }
    Draw-XAxis
    if ($null -ne $focus) {
        $px = XPos $focus
        Line $px ($top-6) $px ($top+$plotHeight) $copper 1 "stroke-dasharray='4 4'"
        $tx = [math]::Max([double]($left+30),[math]::Min([double]($right-30),[double]$px))
        Txt $tx ($top-14) "$(Num $focus) mV" 12 $copper middle 700
    }
    $note = '两段没有共同电压'
    $summary = '—'
    if ($isSetting) {
        foreach ($key in 'A','B') {
            $color = if ($key -eq 'A') { $blue } else { $teal }
            $dash = if ($key -eq 'A') { "stroke-dasharray='5 4'" } else { '' }
            $points = foreach ($row in $settings) { "$(Num (XPos $row.Voltage)),$(Num (YPos $row[$key]))" }
            Put "<polyline data-profile='$key' points='$($points -join ' ')' fill='none' stroke='$color' stroke-width='2' $dash/>"
            foreach ($row in $settings) { Dot (XPos $row.Voltage) (YPos $row[$key]) 2.7 $color }
        }
        $note = '仅连接给定节点'
        $summary = '无对应设定节点'
        if ($null -ne $focus) {
            $matchedSetting = Find-Setting $settings $focus
            if ($null -ne $matchedSetting) {
                $row = $matchedSetting.Row
                $note = "$(Num $focus) mV 设定"
                $summary = "$(Num $row.A) → $(Num $row.B) MHz"
            }
        }
    } else {
        foreach ($v in $model.Volts) { Draw-Pair $v $early.Median[$v] $late.Median[$v] }
        if ($null -ne $focus) {
            $note = "$(Num $focus) mV 中位数"
            $summary = "$(Num $early.Median[$focus]) → $(Num $late.Median[$focus]) MHz"
        }
    }
    if ($mobile) {
        Txt $margin ($Y+279) $note 12 $sub
        Txt $edge ($Y+302) $summary 15 $fg end 700
    } else {
        Line 906 $top 906 ($top+$plotHeight) $grid
        Txt 929 ($top+41) $note 15 $copper start 700
        $displaySize = if ($summary.Length -gt 23) { 15 } else { 18 }
        Txt 929 ($top+85) $summary $displaySize $fg start 700
        $hint = if ($isSetting) { '设定值不代表实际运行频率。' } else { '单个标记表示仅一段有记录。' }
        Txt 929 ($top+127) $hint 14 $sub
    }
    Put '</g>'
}
function Draw-Shares($Y) {
    $pitch = 54
    $start = if ($mobile) { 96 } else { 196 }
    $length = if ($mobile) { 126 } else { 619 }
    $percentX = $start+$length+65
    $maxShare = [math]::Max($early.MaxCount/[decimal]$early.Total,$late.MaxCount/[decimal]$late.Total)
    Txt $margin $Y '常用电压分布' $section $fg start 700
    $modes = foreach ($part in $model.Parts) {
        $modesHere = @($model.Volts | Where-Object { $part.ByVoltage.ContainsKey($_) -and $part.ByVoltage[$_].Count -eq $part.MaxCount })
        if ($modesHere.Count -eq 1) { "$(Num $modesHere[0]) mV" } else { "$($modesHere.Count) 个并列" }
    }
    Txt $margin ($Y+32) "最常见   前段 $($modes[0])   /   后段 $($modes[1])" 13 $copper start 700
    foreach ($k in 0,1) {
        $x = $margin+175*$k
        Box $x ($Y+49) 13 7 $colors[$k]
        $label = @('上 前段','下 后段')[$k]
        Txt ($x+19) ($Y+58) "$label · $($model.Parts[$k].Total) 次" 13 $sub
    }
    Txt $margin ($Y+90) '电压 mV' 12 $sub
    Txt $start ($Y+90) '采样占比' 12 $sub
    if (!$mobile) { Txt 1010 ($Y+90) '采样次数' 14 $sub end }
    Txt $edge ($Y+90) '中位数 MHz' 12 $sub end
    $cy = $Y+131
    foreach ($v in $model.Volts) {
        if ($focus -eq $v) {
            Box ($margin-7) ($cy-27) ($edge-$margin+14) 54 '#292521'
            Box ($margin-7) ($cy-27) 3 54 $copper
        }
        Line $margin ($cy-27) $edge ($cy-27) $grid
        Txt $margin ($cy+5) (Num $v) 13 $fg start 700
        foreach ($k in 0,1) {
            $w = $model.Parts[$k]
            $view = Get-Window-Voltage-View $w $v
            $n = $view.Count
            $med = if ($n) { Num $view.Median } else { '—' }
            $fraction = $view.Share
            $pct = ($fraction*100).ToString('0.0',$inv)+'%'
            if ($n -and $pct -eq '0.0%') { $pct = '<0.1%' }
            if ($n -lt $w.Total -and $pct -eq '100.0%') { $pct = '>99.9%' }
            $py = if ($mobile) { $cy-10+20*$k } else { $cy-13+26*$k }
            Put "<g data-mv='$(Num $v)' data-window='$($k+1)' data-n='$n' data-total='$($w.Total)' data-median='$med'><title>$n / $($w.Total)</title>"
            if ($n) { Box $start ($py-4) ($fraction*$length/$maxShare) 8 $colors[$k] }
            Txt $percentX ($py+5) $pct $body $colors[$k] end
            if (!$mobile) { Txt 1010 ($py+5) $n $body $sub end }
            Txt $edge ($py+5) $med $body $fg end
            Put '</g>'
        }
        $cy += $pitch
    }
}
function Get-Shade($N) {
    if ($N -gt 10) { return '1' }
    if ($N -gt 5) { return '0.73' }
    if ($N -gt 2) { return '0.5' }
    return '0.28'
}
function Draw-Heat($Y) {
    Txt $margin $Y '专业视图 · 频率分布' $section $fg start 700
    Txt $margin ($Y+30) '左侧蓝色为前段，右侧紫色为后段。越亮次数越多。' 12 $sub
    $unique = $model.Frequencies
    $lo = [math]::Max([decimal]0,($unique[0]-15))
    $hi = $unique[-1]+15
    $top = $Y+75
    $plotHeight = 218
    $bw = if ($mobile) { 9.0 } else { 23.0 }
    $bh = 9.0
    $last = $null
    foreach ($v in $model.Volts) {
        if ($null -ne $last) { $bw = [math]::Min([double]$bw,[double](((XPos $v)-(XPos $last))*0.4)) }
        $last = $v
    }
    for ($j=1;$j -lt $unique.Count;$j++) {
        $bh = [math]::Min([double]$bh,[double](0.87*($unique[$j]-$unique[$j-1])*$plotHeight/($hi-$lo)))
    }
    Txt $margin ($top-13) 'MHz' 11 $sub
    foreach ($j in 0..4) {
        $f = $lo+($hi-$lo)*$j/4
        $py = YPos $f
        Line $left $py $right $py $grid
        Txt ($left-5) ($py+4) ($f.ToString('0.##',$inv)) 10 $sub end
    }
    Draw-XAxis
    if (!$mobile) {
        Txt 929 ($top+40) '每个色块对应一个频率。' 15 $sub
        Txt 929 ($top+72) '完整次数见下表。' 15 $sub
    }
    $fine = $bw -lt 1 -or $bh -lt 1
    if ($fine) { Txt $margin ($top+49+$plotHeight) '部分色块不足一个像素，请以下方次数为准。' 12 $copper }
    return @{Top=$top;Lo=$lo;Hi=$hi;Height=$plotHeight;Width=$bw;Cell=$bh}
}
function Draw-Distribution($Y) {
    $heat = Draw-Heat $Y
    $Y += 330
    Txt $margin ($Y+56) '亮度分档   1–2 / 3–5 / 6–10 / 11 次及以上' 13 $sub
    $x1 = if ($mobile) { 218 } else { 607 }
    $x2 = if ($mobile) { 307 } else { 926 }
    $xf = if ($mobile) { 108 } else { 280 }
    Txt $margin ($Y+88) '电压 mV' 12 $sub
    Txt $xf ($Y+88) '频率 MHz' 12 $sub
    Txt $x1 ($Y+88) '前段' 13 $blue
    Txt $x2 ($Y+88) '后段' 13 $purple
    $cy = $Y+118
    $distributionData = Get-Distribution-Data $model
    foreach ($group in $distributionData.Groups) {
        $v = $group.Voltage
        Line $margin ($cy-19) $edge ($cy-19) $grid
        Txt $margin $cy (Num $v) $body $copper
        foreach ($cell in $group.Cells) {
            Require ($cy -lt 32600)
            $f = $cell.Frequency
            Txt $xf $cy (Num $f) $body
            foreach ($k in 0,1) {
                $n = if ($k -eq 0) { $cell.EarlyCount } else { $cell.LateCount }
                $x = @($x1,$x2)[$k]
                if ($n) {
                    $opacity = Get-Shade $n
                    $cx = (XPos $v)+($k-0.5)*$heat.Width*1.05
                    $cyHeat = $heat.Top+($heat.Hi-$f)*$heat.Height/($heat.Hi-$heat.Lo)
                    $hw = $heat.Width.ToString('0.#############',$inv)
                    $hh = $heat.Cell.ToString('0.#############',$inv)
                    Put "<rect data-hits='$n' data-mhz='$(Num $f)' data-voltage='$(Num $v)' data-stage='$($k+1)' x='$(Num ($cx-$heat.Width/2))' y='$(Num ($cyHeat-$heat.Cell/2))' width='$hw' height='$hh' fill='$($colors[$k])' opacity='$opacity'/>"
                    Put "<g opacity='$opacity'>"
                    Box $x ($cy-10) 14 10 $colors[$k]
                    Put '</g>'
                }
                Txt ($x+20) $cy $n $body $sub
            }
            $cy += 25
        }
        $cy += 6
    }
    return $cy
}
function Draw-Vf($Model,$Settings,$RuntimeHash,$NodesHash) {
    $svg = [Text.StringBuilder]::new()
    $blue = '#8fbaff'
    $purple = '#c9a4ff'
    $colors = @($blue,$purple)
    $fg = '#eff4f9'
    $teal = '#58dfc4'
    $copper = '#ffbd84'
    $sub = '#b5c5d3'
    $grid = '#2b3945'
    $mobile = $Layout -eq 'Mobile'
    if ($mobile) {
        $width=390; $margin=18; $left=63; $right=351; $section=18; $body=12; $advance=350
    } else {
        $width=1240; $margin=48; $left=112; $right=877; $section=23; $body=16; $advance=302
    }
    $edge = $width-$margin
    $early,$late = $Model.Parts
    $focus = $Model.Focus
    $all = @($Model.Volts)+@(foreach ($row in $Settings) { $row.Voltage })
    $sorted = @($all | Sort-Object)
    $xmin = [decimal]$sorted[0]
    $xmax = [decimal]$sorted[-1]
    if ($xmax-$xmin -lt 10) { $xmin=[math]::Max([decimal]0,($xmin-5)); $xmax+=5 }
    $badge = if ($Simulated) { '模拟数据' } else { '用户记录' }
    Txt $margin 32 'PCHW  /  V–F' 14 $copper start 700
    Txt $edge 32 "配置 B · $badge" 14 $sub end
    Txt $margin 76 'GPU 电压与核心频率' 25 $fg start 700
    foreach ($k in 0,1) {
        $w = $Model.Parts[$k]
        $label = @('前段','后段')[$k]
        $temperature = Get-Window-Temperature $w
        $temp = if ($temperature.Completeness -eq 'complete') { '均温 '+$temperature.Mean.ToString('0.0',$inv)+' °C' } else { '温度不完整' }
        Txt $margin (105+23*$k) "$label  $(Win-Time $w.Start)–$(Win-Time $w.Last) · $($w.Total) 次 · $temp" 12 $sub
    }
    Box $margin 149 ($edge-$margin) 79 '#292521'
    Box $margin 149 3 79 $copper
    $title = '两段没有共同电压'
    $message = '仅列各段数据，不推算频率差。'
    $focusAnalysis = Get-Focus-Analysis $Model $Settings
    if ($focusAnalysis.Available) {
        $delta = $focusAnalysis.Delta
        $title = "$(Num $focus) mV · 核心频率中位数"
        $message = if ($delta -eq 0) { '前后段中位数相同' } elseif ($delta -gt 0) {
            "后段比前段高 $(Num $delta) MHz"
        } else { "后段比前段低 $(Num (-$delta)) MHz" }
    }
    Txt ($margin+14) 177 $title 14 $copper start 700
    Txt ($margin+14) 210 $message 19 $fg start 700
    if (!$mobile -and $focusAnalysis.Available) {
        Txt ($edge-20) 198 "前段 $(Num $focusAnalysis.Early.Median) MHz → 后段 $(Num $focusAnalysis.Late.Median) MHz" 20 $fg end 700
    }
    $y = 271
    if ($Settings.Count) {
        Draw-Panel $y 'settings'
        $y += $advance
        Line $margin ($y-31) $edge ($y-31) $grid
    }
    Draw-Panel $y 'runtime'
    $y += $advance
    Line $margin ($y-31) $edge ($y-31) $grid
    if ($svg.ToString().Contains("data-pair='equal'") -or $svg.ToString().Contains("data-pair='close'")) {
        Txt $margin $y '同心实心标记表示相同，空心方块表示两值极近。' 12 $sub
    } else {
        Txt $margin $y '同一电压下的连线表示两段中位数之差。' 12 $sub
    }
    $y += 46
    Require ($y+152+54*$Model.Volts.Count -lt 32500)
    Draw-Shares $y
    $y += 145+54*$Model.Volts.Count
    if ($Distribution) { $y = Draw-Distribution $y }
    Line $margin $y $edge $y $grid
    Txt $margin ($y+27) '各段独立计算采样占比。横条同尺度，空值标为 —。' 12 $sub
    Txt $margin ($y+52) '重点电压取两段都有记录且合计次数最多的电压。' 12 $sub
    Txt $margin ($y+77) '频率变化无法单独证明原因、性能收益或稳定性。' 12 $copper
    $h = $y+104
    Require ($h -lt 32760)
    $header = "<svg xmlns='http://www.w3.org/2000/svg' width='$width' height='$h' viewBox='0 0 $width $h' font-family='Noto Sans CJK SC,Microsoft YaHei,sans-serif' data-vf='1' data-runtime-sha256='$RuntimeHash' data-nodes-sha256='$NodesHash'><title>GPU V/F · $badge</title><rect width='$width' height='$h' fill='#10171e'/>"
    return $header+$svg.ToString()+'</svg>'
}

function ConvertTo-VfSummary($Model,$Settings,[bool]$NodesProvided) {
    Require ($Model.Volts.Count -le $summaryVoltageRowLimit)
    $early = $Model.Parts[0]
    $late = $Model.Parts[1]
    $earlyViews = [Collections.Generic.List[object]]::new()
    $lateViews = [Collections.Generic.List[object]]::new()
    foreach ($v in $Model.Volts) {
        $earlyViews.Add((Get-Window-Voltage-View $early $v))
        $lateViews.Add((Get-Window-Voltage-View $late $v))
    }
    $windowItems = [Collections.Generic.List[object]]::new()
    for ($k=0; $k -lt 2; $k++) {
        $w = $Model.Parts[$k]
        $temperature = Get-Window-Temperature $w
        $windowItems.Add([pscustomobject][ordered]@{
            window = $k+1
            role = @('early','late')[$k]
            firstObservedSecond = [int]$w.Start
            lastObservedSecond = [int]$w.Last
            sampleCount = [int]$w.Total
            distinctVoltageCount = [int]$w.ByVoltage.Count
            temperature = [pscustomobject][ordered]@{
                observedCount = [int]$temperature.Observed
                missingCount = [int]$temperature.Missing
                completeness = [string]$temperature.Completeness
                meanC = if ($null -ne $temperature.Mean) { Exact $temperature.Mean } else { $null }
                unavailableReason = $temperature.UnavailableReason
            }
        })
    }
    $commonCount = 0
    $earlyOnlyCount = 0
    $lateOnlyCount = 0
    $voltageItems = [Collections.Generic.List[object]]::new()
    for ($j=0; $j -lt $Model.Volts.Count; $j++) {
        $v = $Model.Volts[$j]
        $e = $earlyViews[$j]
        $l = $lateViews[$j]
        $common = ($e.Count -gt 0 -and $l.Count -gt 0)
        if ($common) { $commonCount++ }
        elseif ($e.Count -gt 0) { $earlyOnlyCount++ }
        else { $lateOnlyCount++ }
        $reason = $null
        if (!$common) {
            $reason = if ($e.Count -eq 0) { 'missing-early-observation' } else { 'missing-late-observation' }
        }
        $voltageItems.Add([pscustomobject][ordered]@{
            voltageMv = (Exact $v)
            earlyCount = [int]$e.Count
            earlySampleShare = (Exact $e.Share)
            earlyMedianMHz = if ($e.Count -gt 0) { Exact $e.Median } else { $null }
            lateCount = [int]$l.Count
            lateSampleShare = (Exact $l.Share)
            lateMedianMHz = if ($l.Count -gt 0) { Exact $l.Median } else { $null }
            common = $common
            medianDeltaAvailable = $common
            medianDeltaMHz = if ($common) { Exact ($l.Median-$e.Median) } else { $null }
            unavailableReason = $reason
        })
    }
    $focusAnalysis = Get-Focus-Analysis $Model $Settings
    $focusIndex = $null
    $focusItem = $null
    if ($focusAnalysis.Available) {
        for ($j=0; $j -lt $Model.Volts.Count; $j++) {
            if ($Model.Volts[$j] -eq $focusAnalysis.Voltage) { $focusIndex = $j+1; break }
        }
        Require ($null -ne $focusIndex)
        $settingMatch = $focusAnalysis.SettingMatch
        $focusItem = [pscustomobject][ordered]@{
            voltageIndex = [int]$focusIndex
            voltageMv = (Exact $focusAnalysis.Voltage)
            selectionMethod = 'highest-combined-sample-count-among-common-exact-voltage'
            tieBreak = 'lower-voltage'
            combinedSampleCount = [int]$focusAnalysis.Early.Count + [int]$focusAnalysis.Late.Count
            earlyCount = [int]$focusAnalysis.Early.Count
            earlySampleShare = (Exact $focusAnalysis.Early.Share)
            earlyMedianMHz = (Exact $focusAnalysis.Early.Median)
            lateCount = [int]$focusAnalysis.Late.Count
            lateSampleShare = (Exact $focusAnalysis.Late.Share)
            lateMedianMHz = (Exact $focusAnalysis.Late.Median)
            lateMinusEarlyMedianMHz = (Exact $focusAnalysis.Delta)
            exactSettingNodeAvailable = ($null -ne $settingMatch)
            settingNodeIndex = if ($null -ne $settingMatch) { [int]$settingMatch.Index } else { $null }
        }
    }
    $settingItems = [Collections.Generic.List[object]]::new()
    if ($NodesProvided) {
        for ($j=0; $j -lt $Settings.Count; $j++) {
            $row = $Settings[$j]
            $e = Get-Window-Voltage-View $early $row.Voltage
            $l = Get-Window-Voltage-View $late $row.Voltage
            $earlyAvailable = $e.Count -gt 0
            $lateAvailable = $l.Count -gt 0
            $exactRuntime = $earlyAvailable -or $lateAvailable
            $reason = $null
            if (!$exactRuntime) { $reason = 'no-exact-runtime-voltage' }
            elseif (!$earlyAvailable) { $reason = 'early-observation-unavailable' }
            elseif (!$lateAvailable) { $reason = 'late-observation-unavailable' }
            $settingItems.Add([pscustomobject][ordered]@{
                order = $j+1
                voltageMv = (Exact $row.Voltage)
                aSettingMHz = (Exact $row.A)
                bSettingMHz = (Exact $row.B)
                settingDeltaMHz = (Exact ($row.B-$row.A))
                exactRuntimeVoltage = $exactRuntime
                earlyObservedMedianMHz = if ($earlyAvailable) { Exact $e.Median } else { $null }
                lateObservedMedianMHz = if ($lateAvailable) { Exact $l.Median } else { $null }
                earlyObservedMedianMinusBSettingMHz = if ($earlyAvailable) { Exact ($e.Median-$row.B) } else { $null }
                lateObservedMedianMinusBSettingMHz = if ($lateAvailable) { Exact ($l.Median-$row.B) } else { $null }
                unavailableReason = $reason
            })
        }
    }
    $distributionProjection = $null
    $distributionEntryCount = $null
    $distributionCombinationCount = $null
    if ($Distribution) {
        $distributionData = Get-Distribution-Data $Model $summaryDistributionEntryLimit
        $earlyEntries = [Collections.Generic.List[object]]::new()
        $lateEntries = [Collections.Generic.List[object]]::new()
        foreach ($group in $distributionData.Groups) {
            foreach ($cell in $group.Cells) {
                if ($cell.EarlyCount -gt 0) {
                    $earlyEntries.Add([pscustomobject][ordered]@{
                        voltageMv = (Exact $group.Voltage)
                        coreClockMHz = (Exact $cell.Frequency)
                        count = [int]$cell.EarlyCount
                    })
                }
                if ($cell.LateCount -gt 0) {
                    $lateEntries.Add([pscustomobject][ordered]@{
                        voltageMv = (Exact $group.Voltage)
                        coreClockMHz = (Exact $cell.Frequency)
                        count = [int]$cell.LateCount
                    })
                }
            }
        }
        $distributionEntryCount = $earlyEntries.Count+$lateEntries.Count
        Require ($distributionEntryCount -eq $distributionData.EntryCount)
        $distributionCombinationCount = [int]$distributionData.CombinationCount
        $distributionProjection = [pscustomobject][ordered]@{
            sparse = $true
            ordering = 'voltage-ascending-then-core-clock-descending'
            entryCount = [int]$distributionEntryCount
            combinationCount = [int]$distributionCombinationCount
            early = [pscustomobject][ordered]@{
                sampleCount = [int]$early.Total
                entries = @($earlyEntries.ToArray())
            }
            late = [pscustomobject][ordered]@{
                sampleCount = [int]$late.Total
                entries = @($lateEntries.ToArray())
            }
        }
    }
    $settingNodeCount = if ($NodesProvided) { $Settings.Count } else { 0 }
    return [pscustomobject][ordered]@{
        summaryVersion = '1.0'
        kind = 'vf-comparison-summary'
        inputSchemaVersion = 'vf-v1'
        declarations = [pscustomobject][ordered]@{
            simulated = [bool]$Simulated
            matchedWorkloadDeclared = [bool]$MatchedWorkload.IsPresent
            settingsProvided = $NodesProvided
            distributionRequested = [bool]$Distribution
        }
        conventions = [pscustomobject][ordered]@{
            sampleShare = [pscustomobject][ordered]@{
                formula = 'windowVoltageSampleCount / windows[].sampleCount'
                unit = 'fraction'
                isDurationShare = $false
            }
            medianDelta = 'lateMedianMHz - earlyMedianMHz'
            observedSettingDeviation = 'observedMedianMHz - bSettingMHz'
        }
        units = [pscustomobject][ordered]@{
            voltage = 'mV'
            coreClock = 'MHz'
            temperature = '°C'
            observedSettingDeviation = 'MHz'
        }
        analysis = [pscustomobject][ordered]@{
            runtimeProfile = 'B'
            windowCount = 2
            sampleCount = [int]$early.Total+[int]$late.Total
            distinctRuntimeVoltageCount = [int]$Model.Volts.Count
            commonVoltageCount = [int]$commonCount
            earlyOnlyVoltageCount = [int]$earlyOnlyCount
            lateOnlyVoltageCount = [int]$lateOnlyCount
            settingNodeCount = [int]$settingNodeCount
            focusSelection = [pscustomobject][ordered]@{
                method = 'highest-combined-sample-count-among-common-exact-voltage'
                tieBreak = 'lower-voltage'
                voltageIndex = if ($null -ne $focusItem) { [int]$focusIndex } else { $null }
                voltageMv = if ($null -ne $focusItem) { [string]$focusItem.voltageMv } else { $null }
                unavailableReason = if ($null -ne $focusItem) { $null } else { 'no-common-voltage' }
            }
            voltageRowLimit = [int]$summaryVoltageRowLimit
            distributionEntryLimit = [int]$summaryDistributionEntryLimit
            distributionEntryCount = if ($null -ne $distributionEntryCount) { [int]$distributionEntryCount } else { $null }
            distributionCombinationCount = if ($null -ne $distributionCombinationCount) { [int]$distributionCombinationCount } else { $null }
        }
        windows = @($windowItems.ToArray())
        voltages = @($voltageItems.ToArray())
        focus = $focusItem
        settings = [pscustomobject][ordered]@{
            provided = $NodesProvided
            unavailableReason = if ($NodesProvided) { $null } else { 'nodes-not-provided' }
            nodes = @($settingItems.ToArray())
        }
        distribution = $distributionProjection
        limitations = @(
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
    }
}

function Stop-VfQueryRequest { throw 'D4_QUERY_REQUEST_INVALID' }

function ConvertTo-VfQueryVoltage([string]$Token) {
    $text = ([string]$Token).Trim()
    if ($text -cnotmatch '\A[0-9]{1,5}(?:\.[0-9]{1,3})?\z') { Stop-VfQueryRequest }
    try { $number = [decimal]::Parse($text,$inv) }
    catch { Stop-VfQueryRequest }
    if ($number -le 0) { Stop-VfQueryRequest }
    return $number
}

function New-VfEvidenceVersion($RuntimeSource,$NodesSource) {
    $stream = [IO.MemoryStream]::new()
    try {
        $ascii = [Text.Encoding]::ASCII
        $domain = $ascii.GetBytes("pchw-d4-vf-evidence-v1`n")
        $stream.Write($domain,0,$domain.Length)
        $role = $ascii.GetBytes("runtime`0")
        $stream.Write($role,0,$role.Length)
        $length = $ascii.GetBytes(([string]$RuntimeSource.Bytes.Length)+"`n")
        $stream.Write($length,0,$length.Length)
        $stream.Write($RuntimeSource.Bytes,0,$RuntimeSource.Bytes.Length)
        if ($null -eq $NodesSource) {
            $missing = $ascii.GetBytes("settings`0missing`n")
            $stream.Write($missing,0,$missing.Length)
            $totalBytes = [int64]$RuntimeSource.Bytes.Length
        }
        else {
            $present = $ascii.GetBytes("settings`0present`n")
            $stream.Write($present,0,$present.Length)
            $length = $ascii.GetBytes(([string]$NodesSource.Bytes.Length)+"`n")
            $stream.Write($length,0,$length.Length)
            $stream.Write($NodesSource.Bytes,0,$NodesSource.Bytes.Length)
            $totalBytes = [int64]$RuntimeSource.Bytes.Length + [int64]$NodesSource.Bytes.Length
        }
        $payload = $stream.ToArray()
    } finally { $stream.Dispose() }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = [BitConverter]::ToString($sha.ComputeHash($payload)).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
    return [pscustomobject][ordered]@{
        algorithm = 'sha256'
        canonical = 'role-tagged-length-prefixed-raw-input-bytes-v1'
        value = 'sha256:' + $digest
        inputBytes = [int64]$totalBytes
    }
}

function New-VfQueryConventions {
    return [pscustomobject][ordered]@{
        sampleShare = [pscustomobject][ordered]@{
            formula = 'windowVoltageSampleCount / windows[].sampleCount'
            unit = 'fraction'
            isDurationShare = $false
        }
        medianDelta = 'lateMedianMHz - earlyMedianMHz'
        observedSettingDeviation = 'observedMedianMHz - bSettingMHz'
    }
}

function New-VfQueryUnits {
    return [pscustomobject][ordered]@{
        voltage = 'mV'
        coreClock = 'MHz'
        temperature = '°C'
        observedSettingDeviation = 'MHz'
    }
}

function New-VfQueryLimitations {
    return @(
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
}

function New-VfQueryDeclarations([bool]$SimulatedDeclared,[bool]$MatchedWorkloadDeclared,[bool]$SettingsProvided,[bool]$DistributionRequested) {
    return [pscustomobject][ordered]@{
        simulated = $SimulatedDeclared
        matchedWorkloadDeclared = $MatchedWorkloadDeclared
        settingsProvided = $SettingsProvided
        distributionRequested = $DistributionRequested
    }
}

function New-VfOmittedItem([string]$Kind,$Count,[string]$Status) {
    return [pscustomobject][ordered]@{ kind=$Kind; count=$Count; status=$Status }
}

function Get-VfOmittedStatus([int]$Count) {
    if ($Count -gt 0) { return 'available-not-returned' }
    return 'none'
}

function Get-VfWindowProjection($Window,[int]$Index) {
    $temperature = Get-Window-Temperature $Window
    return [pscustomobject][ordered]@{
        window = $Index+1
        role = @('early','late')[$Index]
        firstObservedSecond = [int]$Window.Start
        lastObservedSecond = [int]$Window.Last
        sampleCount = [int]$Window.Total
        distinctVoltageCount = [int]$Window.ByVoltage.Count
        temperature = [pscustomobject][ordered]@{
            observedCount = [int]$temperature.Observed
            missingCount = [int]$temperature.Missing
            completeness = [string]$temperature.Completeness
            meanC = if ($null -ne $temperature.Mean) { Exact $temperature.Mean } else { $null }
            unavailableReason = $temperature.UnavailableReason
        }
    }
}

function Get-VfSettingProjection($Model,$Row,[int]$Index) {
    $early = $Model.Parts[0]
    $late = $Model.Parts[1]
    $e = Get-Window-Voltage-View $early $Row.Voltage
    $l = Get-Window-Voltage-View $late $Row.Voltage
    $earlyAvailable = $e.Count -gt 0
    $lateAvailable = $l.Count -gt 0
    $exactRuntime = $earlyAvailable -or $lateAvailable
    $reason = $null
    if (!$exactRuntime) { $reason = 'no-exact-runtime-voltage' }
    elseif (!$earlyAvailable) { $reason = 'early-observation-unavailable' }
    elseif (!$lateAvailable) { $reason = 'late-observation-unavailable' }
    return [pscustomobject][ordered]@{
        order = $Index+1
        voltageMv = (Exact $Row.Voltage)
        aSettingMHz = (Exact $Row.A)
        bSettingMHz = (Exact $Row.B)
        settingDeltaMHz = (Exact ($Row.B-$Row.A))
        exactRuntimeVoltage = $exactRuntime
        earlyObservedMedianMHz = if ($earlyAvailable) { Exact $e.Median } else { $null }
        lateObservedMedianMHz = if ($lateAvailable) { Exact $l.Median } else { $null }
        earlyObservedMedianMinusBSettingMHz = if ($earlyAvailable) { Exact ($e.Median-$Row.B) } else { $null }
        lateObservedMedianMinusBSettingMHz = if ($lateAvailable) { Exact ($l.Median-$Row.B) } else { $null }
        unavailableReason = $reason
    }
}

function Get-VfFocusProjection($Model,$Settings) {
    $focusAnalysis = Get-Focus-Analysis $Model $Settings
    if (!$focusAnalysis.Available) { return @{ Index=$null; Item=$null } }
    $focusIndex = $null
    for ($j=0; $j -lt $Model.Volts.Count; $j++) {
        if ($Model.Volts[$j] -eq $focusAnalysis.Voltage) { $focusIndex=$j+1; break }
    }
    Require ($null -ne $focusIndex)
    $settingMatch = $focusAnalysis.SettingMatch
    $settingProjection = $null
    if ($null -ne $settingMatch) { $settingProjection = Get-VfSettingProjection $Model $settingMatch.Row ([int]$settingMatch.Index-1) }
    $item = [pscustomobject][ordered]@{
        voltageIndex = [int]$focusIndex
        voltageMv = (Exact $focusAnalysis.Voltage)
        selectionMethod = 'highest-combined-sample-count-among-common-exact-voltage'
        tieBreak = 'lower-voltage'
        combinedSampleCount = [int]$focusAnalysis.Early.Count + [int]$focusAnalysis.Late.Count
        earlyCount = [int]$focusAnalysis.Early.Count
        earlySampleShare = (Exact $focusAnalysis.Early.Share)
        earlyMedianMHz = (Exact $focusAnalysis.Early.Median)
        lateCount = [int]$focusAnalysis.Late.Count
        lateSampleShare = (Exact $focusAnalysis.Late.Share)
        lateMedianMHz = (Exact $focusAnalysis.Late.Median)
        lateMinusEarlyMedianMHz = (Exact $focusAnalysis.Delta)
        exactSettingNodeAvailable = ($null -ne $settingMatch)
        settingNodeIndex = if ($null -ne $settingMatch) { [int]$settingMatch.Index } else { $null }
        exactSettingNode = $settingProjection
    }
    return @{ Index=$focusIndex; Item=$item }
}

function Measure-VfDistributionCounts($Model) {
    $entries = 0
    $combinations = 0
    foreach ($v in $Model.Volts) {
        $hist = @{}
        foreach ($k in 0,1) {
            if (!$Model.Parts[$k].ByVoltage.ContainsKey($v)) { continue }
            foreach ($f in $Model.Parts[$k].ByVoltage[$v]) {
                if (!$hist.ContainsKey($f)) { $hist[$f] = @(0,0) }
                $hist[$f][$k]++
            }
        }
        foreach ($f in $hist.Keys) {
            $combinations++
            if ($hist[$f][0] -gt 0) { $entries++ }
            if ($hist[$f][1] -gt 0) { $entries++ }
        }
    }
    return @{ Entries=$entries; Combinations=$combinations }
}

function New-VfGlobalProjection($Model,$Settings,[bool]$NodesProvided,[bool]$DistributionRequested) {
    Require ($Model.Volts.Count -le $summaryVoltageRowLimit)
    $early = $Model.Parts[0]
    $late = $Model.Parts[1]
    $commonCount = 0
    $earlyOnlyCount = 0
    $lateOnlyCount = 0
    foreach ($v in $Model.Volts) {
        $hasEarly = $early.ByVoltage.ContainsKey($v)
        $hasLate = $late.ByVoltage.ContainsKey($v)
        if ($hasEarly -and $hasLate) { $commonCount++ }
        elseif ($hasEarly) { $earlyOnlyCount++ }
        elseif ($hasLate) { $lateOnlyCount++ }
    }
    $distributionCounts = $null
    if ($DistributionRequested) { $distributionCounts = Measure-VfDistributionCounts $Model }
    $windows = [Collections.Generic.List[object]]::new()
    for ($k=0; $k -lt 2; $k++) { $windows.Add((Get-VfWindowProjection $Model.Parts[$k] $k)) | Out-Null }
    $focusProjection = Get-VfFocusProjection $Model $Settings
    $focusItem = $focusProjection.Item
    $focusIndex = $focusProjection.Index
    $settingNodeCount = if ($NodesProvided) { $Settings.Count } else { 0 }
    return [pscustomobject][ordered]@{
        conventions = (New-VfQueryConventions)
        units = (New-VfQueryUnits)
        analysis = [pscustomobject][ordered]@{
            runtimeProfile = 'B'
            windowCount = 2
            sampleCount = [int]$early.Total+[int]$late.Total
            distinctRuntimeVoltageCount = [int]$Model.Volts.Count
            commonVoltageCount = [int]$commonCount
            earlyOnlyVoltageCount = [int]$earlyOnlyCount
            lateOnlyVoltageCount = [int]$lateOnlyCount
            settingNodeCount = [int]$settingNodeCount
            focusSelection = [pscustomobject][ordered]@{
                method = 'highest-combined-sample-count-among-common-exact-voltage'
                tieBreak = 'lower-voltage'
                voltageIndex = if ($null -ne $focusItem) { [int]$focusIndex } else { $null }
                voltageMv = if ($null -ne $focusItem) { [string]$focusItem.voltageMv } else { $null }
                unavailableReason = if ($null -ne $focusItem) { $null } else { 'no-common-voltage' }
            }
            voltageRowLimit = [int]$summaryVoltageRowLimit
            distributionEntryLimit = [int]$summaryDistributionEntryLimit
            distributionEntryCount = if ($null -ne $distributionCounts) { [int]$distributionCounts.Entries } else { $null }
            distributionCombinationCount = if ($null -ne $distributionCounts) { [int]$distributionCounts.Combinations } else { $null }
        }
        windows = @($windows.ToArray())
        focus = $focusItem
    }
}

function Get-VfDistributionProjection($Model,[int[]]$RuntimeIndexes,[int]$EntryLimit) {
    $groups = [Collections.Generic.List[object]]::new()
    $entries = 0
    $combinations = 0
    foreach ($index in $RuntimeIndexes) {
        $v = $Model.Volts[$index]
        $hist = @{}
        foreach ($k in 0,1) {
            if (!$Model.Parts[$k].ByVoltage.ContainsKey($v)) { continue }
            foreach ($f in $Model.Parts[$k].ByVoltage[$v]) {
                if (!$hist.ContainsKey($f)) { $hist[$f] = @(0,0) }
                $hist[$f][$k]++
            }
        }
        $cells = [Collections.Generic.List[object]]::new()
        foreach ($f in @($hist.Keys | Sort-Object -Descending)) {
            $earlyCount = [int]$hist[$f][0]
            $lateCount = [int]$hist[$f][1]
            $added = 0
            if ($earlyCount -gt 0) { $added++ }
            if ($lateCount -gt 0) { $added++ }
            Require (($entries+$added) -le $EntryLimit)
            $entries += $added
            $combinations++
            $cells.Add([pscustomobject][ordered]@{ Frequency=$f; EarlyCount=$earlyCount; LateCount=$lateCount }) | Out-Null
        }
        $groups.Add(@{ Voltage=$v; Cells=@($cells.ToArray()) }) | Out-Null
    }
    $earlyEntries = [Collections.Generic.List[object]]::new()
    $lateEntries = [Collections.Generic.List[object]]::new()
    foreach ($group in $groups) {
        foreach ($cell in $group.Cells) {
            if ($cell.EarlyCount -gt 0) {
                $earlyEntries.Add([pscustomobject][ordered]@{ voltageMv=(Exact $group.Voltage); coreClockMHz=(Exact $cell.Frequency); count=[int]$cell.EarlyCount }) | Out-Null
            }
            if ($cell.LateCount -gt 0) {
                $lateEntries.Add([pscustomobject][ordered]@{ voltageMv=(Exact $group.Voltage); coreClockMHz=(Exact $cell.Frequency); count=[int]$cell.LateCount }) | Out-Null
            }
        }
    }
    Require (($earlyEntries.Count+$lateEntries.Count) -eq $entries)
    return [pscustomobject][ordered]@{
        sparse = $true
        ordering = 'voltage-ascending-then-core-clock-descending'
        scope = 'selected-runtime-voltages-only'
        selectedRuntimeVoltageCount = [int]$RuntimeIndexes.Count
        returnedEntryCount = [int]$entries
        returnedCombinationCount = [int]$combinations
        early = [pscustomobject][ordered]@{
            sampleCount = [int]$Model.Parts[0].Total
            entries = @($earlyEntries.ToArray())
        }
        late = [pscustomobject][ordered]@{
            sampleCount = [int]$Model.Parts[1].Total
            entries = @($lateEntries.ToArray())
        }
    }
}

function Get-VfQueryHints($Model,$Settings,[bool]$NodesProvided) {
    $settingCount = if ($NodesProvided) { $Settings.Count } else { 0 }
    return [pscustomobject][ordered]@{
        runtimeVoltageCatalog = [pscustomobject][ordered]@{
            view='Detail'; catalog='RuntimeVoltage'; rangeParameters=@('CatalogStart','CatalogCount')
        }
        settingNodeCatalog = [pscustomobject][ordered]@{
            view='Detail'; catalog='SettingNode'; rangeParameters=@('CatalogStart','CatalogCount')
        }
        runtimeVoltages = [pscustomobject][ordered]@{
            view='Detail'; selectors=@('Voltage','VoltageMin','VoltageMax','AllVoltages')
            indexRange=if ($Model.Volts.Count -gt 0) { @(1,[int]$Model.Volts.Count) } else { $null }
        }
        settingNodes = [pscustomobject][ordered]@{
            view='Detail'; selectors=@('SettingNode','AllSettingNodes')
            indexRange=if ($settingCount -gt 0) { @(1,[int]$settingCount) } else { $null }
        }
    }
}

try {
    . (Join-Path $PSScriptRoot 'local-path-safety.ps1')
    $selectorNames = @('Voltage','SettingNode','VoltageMin','VoltageMax','AllVoltages','AllSettingNodes',
        'Catalog','CatalogStart','CatalogCount','ExpectedEvidenceVersion')
    $newQueryParameterBound = $false
    foreach ($name in $selectorNames) { if ($PSBoundParameters.ContainsKey($name)) { $newQueryParameterBound=$true } }
    if (!$SummaryOnly -and ($PSBoundParameters.ContainsKey('View') -or $newQueryParameterBound)) { Stop-VfQueryRequest }
    if ($SummaryOnly -and $View -cnotin @('Full','Overview','Detail')) { Stop-VfQueryRequest }
    if ($SummaryOnly -and $View -ceq 'Full' -and $newQueryParameterBound) { Stop-VfQueryRequest }
    $newView = ($SummaryOnly -and $View -cne 'Full')
    $expectedVersionBound = $PSBoundParameters.ContainsKey('ExpectedEvidenceVersion')
    $catalogActive = $false
    $rangeActive = $false
    $catalogStartValue = 1
    $catalogCountValue = 0
    $voltageTokens = [Collections.Generic.List[string]]::new()
    $settingNodeTokens = [Collections.Generic.List[string]]::new()
    $queryVoltages = [Collections.Generic.List[object]]::new()
    $voltageMinValue = [decimal]0
    $voltageMaxValue = [decimal]0
    if ($newView) {
        if ($expectedVersionBound -and $ExpectedEvidenceVersion -cnotmatch '\Asha256:[0-9a-f]{64}\z') { Stop-VfQueryRequest }
        $voltageBound = $PSBoundParameters.ContainsKey('Voltage')
        $settingNodeBound = $PSBoundParameters.ContainsKey('SettingNode')
        $voltageMinBound = $PSBoundParameters.ContainsKey('VoltageMin')
        $voltageMaxBound = $PSBoundParameters.ContainsKey('VoltageMax')
        $catalogBound = $PSBoundParameters.ContainsKey('Catalog')
        $catalogStartBound = $PSBoundParameters.ContainsKey('CatalogStart')
        $catalogCountBound = $PSBoundParameters.ContainsKey('CatalogCount')
        if ($voltageBound -and @($Voltage).Count -eq 0) { Stop-VfQueryRequest }
        if ($settingNodeBound -and @($SettingNode).Count -eq 0) { Stop-VfQueryRequest }
        if ($voltageBound) {
            foreach ($rawToken in @($Voltage)) {
                foreach ($part in ([string]$rawToken -split ',')) {
                    $token = ([string]$part).Trim()
                    if ($token.Length -eq 0) { Stop-VfQueryRequest }
                    $voltageTokens.Add($token) | Out-Null
                }
            }
        }
        if ($settingNodeBound) {
            foreach ($rawToken in @($SettingNode)) {
                foreach ($part in ([string]$rawToken -split ',')) {
                    $token = ([string]$part).Trim()
                    if ($token.Length -eq 0) { Stop-VfQueryRequest }
                    $settingNodeTokens.Add($token) | Out-Null
                }
            }
        }
        if ($View -ceq 'Overview') {
            if ($voltageTokens.Count -gt 0 -or $settingNodeTokens.Count -gt 0 -or $voltageMinBound -or $voltageMaxBound -or
                $AllVoltages -or $AllSettingNodes -or $catalogBound -or $catalogStartBound -or $catalogCountBound) { Stop-VfQueryRequest }
        }
        elseif ($catalogBound) {
            if (($Catalog -cne 'RuntimeVoltage' -and $Catalog -cne 'SettingNode') -or $Distribution -or
                $voltageTokens.Count -gt 0 -or $settingNodeTokens.Count -gt 0 -or $voltageMinBound -or $voltageMaxBound -or
                $AllVoltages -or $AllSettingNodes -or !$catalogCountBound) { Stop-VfQueryRequest }
            $startText = ([string]$CatalogStart).Trim()
            $countText = ([string]$CatalogCount).Trim()
            if ($startText -cnotmatch '\A[1-9][0-9]{0,9}\z' -or $countText -cnotmatch '\A[1-9][0-9]{0,9}\z' -or
                ![int]::TryParse($startText,[Globalization.NumberStyles]::None,$inv,[ref]$catalogStartValue) -or
                ![int]::TryParse($countText,[Globalization.NumberStyles]::None,$inv,[ref]$catalogCountValue)) { Stop-VfQueryRequest }
            $catalogActive = $true
        }
        else {
            if ($catalogStartBound -or $catalogCountBound) { Stop-VfQueryRequest }
            if ($voltageMinBound -ne $voltageMaxBound) { Stop-VfQueryRequest }
            if ($voltageMinBound) {
                $rangeActive = $true
                $voltageMinValue = ConvertTo-VfQueryVoltage ([string]$VoltageMin)
                $voltageMaxValue = ConvertTo-VfQueryVoltage ([string]$VoltageMax)
                if ($voltageMinValue -gt $voltageMaxValue -or $voltageTokens.Count -gt 0 -or $AllVoltages) { Stop-VfQueryRequest }
            }
            if (($voltageTokens.Count -gt 0 -and $AllVoltages) -or ($settingNodeTokens.Count -gt 0 -and $AllSettingNodes)) { Stop-VfQueryRequest }
            if ($voltageTokens.Count -eq 0 -and !$rangeActive -and !$AllVoltages -and $settingNodeTokens.Count -eq 0 -and !$AllSettingNodes) {
                Stop-VfQueryRequest
            }
            $seenVoltageValues = [Collections.Generic.HashSet[decimal]]::new()
            foreach ($token in $voltageTokens.ToArray()) {
                $parsedVoltage = ConvertTo-VfQueryVoltage $token
                if (!$seenVoltageValues.Add($parsedVoltage)) { Stop-VfQueryRequest }
                $queryVoltages.Add(@{ Raw=$token; Voltage=$parsedVoltage }) | Out-Null
            }
            $seenNodeTokens = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach ($token in $settingNodeTokens.ToArray()) {
                if ($token -cnotmatch '\A[1-9][0-9]*\z' -or !$seenNodeTokens.Add($token)) { Stop-VfQueryRequest }
            }
        }
    }
    if ($SummaryOnly) {
        Require ($MatchedWorkload.IsPresent -and !$PSBoundParameters.ContainsKey('OutputPath') -and
            !$PSBoundParameters.ContainsKey('Layout') -and (Get-Location).Provider.Name -eq 'FileSystem')
        Require (-not [string]::IsNullOrWhiteSpace($Path))
        $files = @($Path)
        if ($PSBoundParameters.ContainsKey('NodesPath')) {
            Require (-not [string]::IsNullOrWhiteSpace($NodesPath) -and $NodesPath -match '\.csv\z')
            $files += $NodesPath
        }
        foreach ($entry in $files) {
            Require ($entry -notmatch '(?:\A|[\\/])(?:con|prn|aux|nul|com[0-9]|lpt[0-9]) *(?:\.|[\\/]|\z)')
            Require ($entry -notmatch '\A[\\/]{2}|:(?![\\/])|[\x00-\x1f]|(?:\A|[\\/])\.\.[\\/]' -and $entry.Substring([math]::Min(2,$entry.Length)) -notmatch ':')
        }
        Require ($Path -match '\.csv\z')
        $target = $null
    } else {
        Require ($MatchedWorkload.IsPresent -and $Layout -in @('Desktop','Mobile') -and (Get-Location).Provider.Name -eq 'FileSystem')
        $files = @($Path,$OutputPath)
        if ($PSBoundParameters.ContainsKey('NodesPath')) {
            Require ($NodesPath -match '\.csv\z')
            $files += $NodesPath
        }
        foreach ($entry in $files) {
            Require ($entry -notmatch '(?:\A|[\\/])(?:con|prn|aux|nul|com[0-9]|lpt[0-9]) *(?:\.|[\\/]|\z)')
            Require ($entry -notmatch '\A[\\/]{2}|:(?![\\/])|[\x00-\x1f]|(?:\A|[\\/])\.\.[\\/]' -and $entry.Substring([math]::Min(2,$entry.Length)) -notmatch ':')
        }
        Require ($Path -match '\.csv\z' -and $OutputPath -match '\.svg\z')
        $target = Resolve-LocalOutputFilePath -Path $OutputPath
    }
    $source = Read-Prepared $Path 'profile,window,second,mV,core_MHz,core_C'
    $nodesProvided = $PSBoundParameters.ContainsKey('NodesPath')
    $nodes = $null
    if ($newView -and $nodesProvided) { $nodes = Read-Prepared $NodesPath 'mV,A_MHz,B_MHz' }
    if ($newView) {
        $evidenceVersion = New-VfEvidenceVersion $source $nodes
        if ($expectedVersionBound -and [string]$ExpectedEvidenceVersion -cne [string]$evidenceVersion.value) {
            throw 'D4_QUERY_VERSION_MISMATCH'
        }
    }
    $model = Measure-Records $source
    $settings = @()
    $nodesHash = ''
    if ($nodesProvided -and ($newView -or $NodesPath)) {
        if (!$newView) { $nodes = Read-Prepared $NodesPath 'mV,A_MHz,B_MHz' }
        $settings = @(Get-Settings $nodes)
        $nodesHash = $nodes.Hash
    }
    if ($newView) {
        $global = New-VfGlobalProjection $model $settings ([bool]$nodesProvided) ([bool]$Distribution)
        $queryHints = Get-VfQueryHints $model $settings ([bool]$nodesProvided)
        $globalEntryCount = $global.analysis.distributionEntryCount
        $declarations = New-VfQueryDeclarations ([bool]$Simulated) ([bool]$MatchedWorkload.IsPresent) ([bool]$nodesProvided) ([bool]$Distribution)
        if ($View -ceq 'Overview') {
            $n = [int]$model.Volts.Count
            $m = if ($nodesProvided) { [int]$settings.Count } else { 0 }
            $distributionOmitted = if ($Distribution) {
                New-VfOmittedItem 'distribution-entries' ([int]$globalEntryCount) (Get-VfOmittedStatus ([int]$globalEntryCount))
            } else { New-VfOmittedItem 'distribution-entries' $null 'not-requested' }
            $response = [pscustomobject][ordered]@{
                queryVersion = '1.0'
                kind = 'vf-comparison-query'
                view = 'overview'
                evidenceVersion = $evidenceVersion
                declarations = $declarations
                global = $global
                coverage = [pscustomobject][ordered]@{
                    status = 'overview-complete'
                    returned = [pscustomobject][ordered]@{ globalOverview=$true; runtimeVoltageDetails=0; settingNodes=0; distributionGroups=0; distributionEntries=0 }
                    notReturned = @(
                        (New-VfOmittedItem 'runtime-voltage-details' $n (Get-VfOmittedStatus $n))
                        (New-VfOmittedItem 'setting-nodes' $m (Get-VfOmittedStatus $m))
                        ($distributionOmitted)
                    )
                    globalDistributionCountComputed = [bool]$Distribution
                    furtherQueries = $queryHints
                }
                limitations = @(New-VfQueryLimitations)
            }
        }
        elseif ($catalogActive) {
            $catalogName = if ($Catalog -ceq 'RuntimeVoltage') { 'runtimeVoltage' } else { 'settingNode' }
            $totalCount = if ($Catalog -ceq 'RuntimeVoltage') { [int]$model.Volts.Count } else { [int]$settings.Count }
            $entries = [Collections.Generic.List[object]]::new()
            $returnedStart = $null
            $returnedEnd = $null
            $returnedCount = 0
            if ($catalogStartValue -le $totalCount) {
                $returnedStart = $catalogStartValue
                $returnedCount = [math]::Min($catalogCountValue,($totalCount-$catalogStartValue+1))
                foreach ($offset in 0..($returnedCount-1)) {
                    $index = $catalogStartValue+$offset
                    if ($Catalog -ceq 'RuntimeVoltage') {
                        $v = $model.Volts[$index-1]
                        $earlyObserved = $model.Parts[0].ByVoltage.ContainsKey($v)
                        $lateObserved = $model.Parts[1].ByVoltage.ContainsKey($v)
                        $entries.Add([pscustomobject][ordered]@{
                            index=$index; voltageMv=(Exact $v); earlyObserved=$earlyObserved; lateObserved=$lateObserved; common=($earlyObserved -and $lateObserved)
                            earlyCount=if ($earlyObserved) { [int]$model.Parts[0].ByVoltage[$v].Count } else { 0 }
                            lateCount=if ($lateObserved) { [int]$model.Parts[1].ByVoltage[$v].Count } else { 0 }
                        }) | Out-Null
                    }
                    else {
                        $row = $settings[$index-1]
                        $earlyObserved = $model.Parts[0].ByVoltage.ContainsKey($row.Voltage)
                        $lateObserved = $model.Parts[1].ByVoltage.ContainsKey($row.Voltage)
                        $entries.Add([pscustomobject][ordered]@{
                            index=$index; voltageMv=(Exact $row.Voltage); aSettingMHz=(Exact $row.A); bSettingMHz=(Exact $row.B)
                            settingDeltaMHz=(Exact ($row.B-$row.A)); exactRuntimeVoltage=($earlyObserved -or $lateObserved)
                            earlyObserved=$earlyObserved; lateObserved=$lateObserved
                        }) | Out-Null
                    }
                }
                $returnedEnd = $returnedStart+$returnedCount-1
            }
            $hasMore = ($null -ne $returnedEnd -and $returnedEnd -lt $totalCount)
            $nextStart = if ($hasMore) { $returnedEnd+1 } else { $null }
            $remainingCount = $totalCount-$returnedCount
            $nextQuery = if ($hasMore) { [pscustomobject][ordered]@{ view='Detail'; catalog=$Catalog; catalogStart=$nextStart; catalogCount=$catalogCountValue } } else { $null }
            $response = [pscustomobject][ordered]@{
                queryVersion='1.0'; kind='vf-comparison-query'; view='detail'; evidenceVersion=$evidenceVersion; declarations=$declarations
                selection=[pscustomobject][ordered]@{
                    kind='catalog'; catalog=$catalogName
                    range=[pscustomobject][ordered]@{ start=$catalogStartValue; count=$catalogCountValue }
                }
                result=[pscustomobject][ordered]@{ catalog=$catalogName; entries=@($entries.ToArray()) }
                coverage=[pscustomobject][ordered]@{
                    status=if ($returnedCount -gt 0) { 'complete-for-range' } else { 'not-found' }
                    totalCount=[int]$totalCount; requestedStart=[int]$catalogStartValue; requestedCount=[int]$catalogCountValue
                    returnedStart=$returnedStart; returnedEnd=$returnedEnd; returnedCount=[int]$returnedCount; hasMore=[bool]$hasMore; nextStart=$nextStart
                    notReturned=@((New-VfOmittedItem ($catalogName+'CatalogEntries') $remainingCount (Get-VfOmittedStatus $remainingCount)))
                    furtherQueries=[pscustomobject][ordered]@{ nextRange=$nextQuery; objectQueries=$queryHints }
                }
                limitations=@(New-VfQueryLimitations)
            }
        }
        else {
            $runtimeIndexByVoltage = @{}
            $nodeIndexByVoltage = @{}
            for ($i=0; $i -lt $model.Volts.Count; $i++) { $runtimeIndexByVoltage[$model.Volts[$i]]=$i }
            if ($nodesProvided) { for ($i=0; $i -lt $settings.Count; $i++) { $nodeIndexByVoltage[$settings[$i].Voltage]=$i } }
            $directRuntime = [Collections.Generic.HashSet[int]]::new()
            $directNodes = [Collections.Generic.HashSet[int]]::new()
            $unresolved = [Collections.Generic.List[object]]::new()
            $voltageMode = 'none'
            $settingNodeMode = 'none'
            if ($rangeActive) {
                $voltageMode = 'range'
                for ($i=0; $i -lt $model.Volts.Count; $i++) { $v=$model.Volts[$i]; if ($v -ge $voltageMinValue -and $v -le $voltageMaxValue) { [void]$directRuntime.Add($i) } }
                if ($nodesProvided) { for ($i=0; $i -lt $settings.Count; $i++) { $v=$settings[$i].Voltage; if ($v -ge $voltageMinValue -and $v -le $voltageMaxValue) { [void]$directNodes.Add($i) } } }
            }
            elseif ($queryVoltages.Count -gt 0) {
                $voltageMode = 'exact'
                foreach ($item in $queryVoltages) {
                    $v=$item.Voltage; $found=$false
                    if ($runtimeIndexByVoltage.ContainsKey($v)) { [void]$directRuntime.Add([int]$runtimeIndexByVoltage[$v]); $found=$true }
                    if ($nodeIndexByVoltage.ContainsKey($v)) { [void]$directNodes.Add([int]$nodeIndexByVoltage[$v]); $found=$true }
                    if (!$found) { $unresolved.Add([pscustomobject][ordered]@{ kind='voltage-mv'; value=(Exact $v) }) | Out-Null }
                }
            }
            elseif ($AllVoltages) {
                $voltageMode = 'all'
                for ($i=0; $i -lt $model.Volts.Count; $i++) { [void]$directRuntime.Add($i) }
            }
            if ($settingNodeTokens.Count -gt 0) {
                $settingNodeMode = 'explicit'
                $settingNodeCountNow = if ($nodesProvided) { [int]$settings.Count } else { 0 }
                foreach ($token in $settingNodeTokens.ToArray()) {
                    if ($token.Length -gt 18) { $unresolved.Add([pscustomobject][ordered]@{ kind='setting-node-index'; value=$token }) | Out-Null; continue }
                    $requestedIndex=[Numerics.BigInteger]::Parse($token,$inv)
                    if ($requestedIndex -gt [Numerics.BigInteger]$settingNodeCountNow) { $unresolved.Add([pscustomobject][ordered]@{ kind='setting-node-index'; value=$token }) | Out-Null }
                    else { [void]$directNodes.Add([int]$requestedIndex-1) }
                }
            }
            elseif ($AllSettingNodes) {
                $settingNodeMode = 'all'
                if ($nodesProvided) { for ($i=0; $i -lt $settings.Count; $i++) { [void]$directNodes.Add($i) } }
            }
            if ($settingNodeMode -ceq 'none' -and ($rangeActive -or $queryVoltages.Count -gt 0)) { $settingNodeMode = 'matched-by-voltage-selection' }
            $selection = [pscustomobject][ordered]@{
                kind='objects'
                runtimeVoltages=[pscustomobject][ordered]@{
                    mode=$voltageMode; requested=@($voltageTokens.ToArray())
                    lowerBoundMv=if ($rangeActive) { Exact $voltageMinValue } else { $null }
                    upperBoundMv=if ($rangeActive) { Exact $voltageMaxValue } else { $null }
                    inclusive=if ($rangeActive) { $true } else { $null }
                    matchedIndexes=@($directRuntime | Sort-Object | ForEach-Object { [int]$_+1 })
                }
                settingNodes=[pscustomobject][ordered]@{
                    mode=$settingNodeMode; requested=@($settingNodeTokens.ToArray())
                    matchedIndexes=@($directNodes | Sort-Object | ForEach-Object { [int]$_+1 })
                }
                distributionRequested=[bool]$Distribution
            }
            $status='complete-for-selection'; $emptyReason=$null
            if ($unresolved.Count -gt 0) { $status='not-found'; $emptyReason='unresolved-selectors' }
            $finalRuntime=[Collections.Generic.HashSet[int]]::new()
            $finalNodes=[Collections.Generic.HashSet[int]]::new()
            if ($unresolved.Count -eq 0) {
                foreach ($i in $directRuntime) { [void]$finalRuntime.Add([int]$i) }
                foreach ($i in $directNodes) { [void]$finalNodes.Add([int]$i) }
                foreach ($i in $directRuntime) { $v=$model.Volts[[int]$i]; if ($nodeIndexByVoltage.ContainsKey($v)) { [void]$finalNodes.Add([int]$nodeIndexByVoltage[$v]) } }
                foreach ($i in $directNodes) { $v=$settings[[int]$i].Voltage; if ($runtimeIndexByVoltage.ContainsKey($v)) { [void]$finalRuntime.Add([int]$runtimeIndexByVoltage[$v]) } }
                if ($finalRuntime.Count -eq 0 -and $finalNodes.Count -eq 0) { $status='not-found'; $emptyReason='no-matching-object' }
            }
            if ($unresolved.Count -gt 0 -or ($finalRuntime.Count -eq 0 -and $finalNodes.Count -eq 0)) {
                $n=[int]$model.Volts.Count; $m=if ($nodesProvided) { [int]$settings.Count } else { 0 }
                $notFoundDistributionOmitted = if ($Distribution) {
                    New-VfOmittedItem 'distribution-entries' ([int]$globalEntryCount) (Get-VfOmittedStatus ([int]$globalEntryCount))
                } else { New-VfOmittedItem 'distribution-entries' $null 'not-requested' }
                $response=[pscustomobject][ordered]@{
                    queryVersion='1.0'; kind='vf-comparison-query'; view='detail'; evidenceVersion=$evidenceVersion; declarations=$declarations; selection=$selection; global=$global; result=$null
                    coverage=[pscustomobject][ordered]@{
                        status='not-found'; unresolvedSelectors=@($unresolved.ToArray()); emptyReason=$emptyReason
                        returned=[pscustomobject][ordered]@{ runtimeVoltages=0; settingNodes=0; distributionGroups=0; distributionEntries=0 }
                        notReturned=@(
                            (New-VfOmittedItem 'runtime-voltage-details' $n (Get-VfOmittedStatus $n))
                            (New-VfOmittedItem 'setting-nodes' $m (Get-VfOmittedStatus $m))
                            ($notFoundDistributionOmitted)
                        )
                        globalDistributionCountComputed=[bool]$Distribution; furtherQueries=$queryHints
                    }
                    limitations=@(New-VfQueryLimitations)
                }
            }
            else {
                $runtimeIndexes=@($finalRuntime | Sort-Object | ForEach-Object { [int]$_ })
                $nodeIndexes=@($finalNodes | Sort-Object | ForEach-Object { [int]$_ })
                $runtimeItems=[Collections.Generic.List[object]]::new()
                foreach ($i in $runtimeIndexes) {
                    $v=$model.Volts[[int]$i]; $e=Get-Window-Voltage-View $model.Parts[0] $v; $l=Get-Window-Voltage-View $model.Parts[1] $v
                    $common=($e.Count -gt 0 -and $l.Count -gt 0); $reason=$null
                    if (!$common) { $reason=if ($e.Count -eq 0) { 'missing-early-observation' } else { 'missing-late-observation' } }
                    $runtimeItems.Add([pscustomobject][ordered]@{
                        voltageMv=(Exact $v); earlyCount=[int]$e.Count; earlySampleShare=(Exact $e.Share)
                        earlyMedianMHz=if ($e.Count -gt 0) { Exact $e.Median } else { $null }
                        lateCount=[int]$l.Count; lateSampleShare=(Exact $l.Share)
                        lateMedianMHz=if ($l.Count -gt 0) { Exact $l.Median } else { $null }
                        common=$common; medianDeltaAvailable=$common
                        medianDeltaMHz=if ($common) { Exact ($l.Median-$e.Median) } else { $null }
                        unavailableReason=$reason
                        exactSettingNodeIndex=if ($nodeIndexByVoltage.ContainsKey($v)) { [int]$nodeIndexByVoltage[$v]+1 } else { $null }
                    }) | Out-Null
                }
                $nodeItems=[Collections.Generic.List[object]]::new()
                foreach ($i in $nodeIndexes) {
                    $item=Get-VfSettingProjection $model $settings[[int]$i] ([int]$i)
                    $v=$settings[[int]$i].Voltage
                    $linkedRuntimeIndex=$null
                    if ($runtimeIndexByVoltage.ContainsKey($v)) { $linkedRuntimeIndex=[int]$runtimeIndexByVoltage[$v]+1 }
                    $item | Add-Member -NotePropertyName exactRuntimeVoltageIndex -NotePropertyValue $linkedRuntimeIndex
                    $nodeItems.Add($item) | Out-Null
                }
                $distributionProjection=$null; $localEntries=0; $localGroups=0
                if ($Distribution) {
                    $distributionProjection=Get-VfDistributionProjection $model ([int[]]$runtimeIndexes) $summaryDistributionEntryLimit
                    $localEntries=[int]$distributionProjection.returnedEntryCount; $localGroups=[int]$runtimeIndexes.Count
                }
                $n=[int]$model.Volts.Count; $m=if ($nodesProvided) { [int]$settings.Count } else { 0 }
                $omittedDistribution=if ($Distribution) {
                    $omitted=[int]$globalEntryCount-$localEntries
                    New-VfOmittedItem 'distribution-entries' $omitted (Get-VfOmittedStatus $omitted)
                } else { New-VfOmittedItem 'distribution-entries' $null 'not-requested' }
                $response=[pscustomobject][ordered]@{
                    queryVersion='1.0'; kind='vf-comparison-query'; view='detail'; evidenceVersion=$evidenceVersion; declarations=$declarations; selection=$selection; global=$global
                    result=[pscustomobject][ordered]@{ runtimeVoltages=@($runtimeItems.ToArray()); settingNodes=@($nodeItems.ToArray()); distribution=$distributionProjection }
                    coverage=[pscustomobject][ordered]@{
                        status='complete-for-selection'; emptyReason=$null
                        wholeInputObjectsSelected=[bool]($runtimeIndexes.Count -eq $n -and $nodeIndexes.Count -eq $m)
                        returned=[pscustomobject][ordered]@{ runtimeVoltages=[int]$runtimeIndexes.Count; settingNodes=[int]$nodeIndexes.Count; distributionGroups=[int]$localGroups; distributionEntries=[int]$localEntries }
                        notReturned=@(
                            (New-VfOmittedItem 'runtime-voltage-details' ($n-$runtimeIndexes.Count) (Get-VfOmittedStatus ($n-$runtimeIndexes.Count)))
                            (New-VfOmittedItem 'setting-nodes' ($m-$nodeIndexes.Count) (Get-VfOmittedStatus ($m-$nodeIndexes.Count)))
                            ($omittedDistribution)
                        )
                        globalDistributionCountComputed=[bool]$Distribution
                        furtherQueries=$queryHints
                    }
                    limitations=@(New-VfQueryLimitations)
                }
            }
        }
        $json=$response | ConvertTo-Json -Compress -Depth 16
        $utf8NoBom=[Text.UTF8Encoding]::new($false)
        [Console]::OutputEncoding=$utf8NoBom
        $OutputEncoding=$utf8NoBom
        [Console]::Out.WriteLine($json)
    }
    elseif ($SummaryOnly) {
        $summary = ConvertTo-VfSummary $model $settings $nodesProvided
        $json = $summary | ConvertTo-Json -Compress -Depth 16
        $utf8NoBom = [Text.UTF8Encoding]::new($false)
        [Console]::OutputEncoding = $utf8NoBom
        $OutputEncoding = $utf8NoBom
        [Console]::Out.WriteLine($json)
    } else {
        $content = Draw-Vf $model $settings $source.Hash $nodesHash
        $null = [xml]$content
        [void](Write-LocalOutputFile -Path $target -Content $content)
    }
} catch {
    if ($_.Exception.Message -ceq 'D4_QUERY_REQUEST_INVALID') {
        [Console]::Error.WriteLine('V/F comparison query rejected. Check view and selectors.')
        exit 3
    }
    elseif ($_.Exception.Message -ceq 'D4_QUERY_VERSION_MISMATCH') {
        [Console]::Error.WriteLine('V/F comparison query rejected. Evidence version does not match the current input.')
        exit 4
    }
    elseif ($SummaryOnly) {
        [Console]::Error.WriteLine('V/F comparison summary rejected. Check local paths, prepared input and declarations.')
    } else {
        [Console]::Error.WriteLine('V/F rejected. Check local paths, records, workload and layout.')
    }
    exit 2
}
