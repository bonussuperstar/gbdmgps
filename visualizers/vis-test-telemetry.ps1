# ==============================================================================
# visualizers/vis-test-telemetry.ps1
# Visualitzador de TEST / DIAGNÒSTIC per al Named Pipe GbCgbV9Dev_MusicVis
# Mostra trànsit en brut, volcat hexadecimal i tots els camps de telemetria APU
# Codi creat per Gemini
# ==============================================================================

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Core

[System.Windows.Forms.Application]::EnableVisualStyles()

$shared = [hashtable]::Synchronized(@{
    PipeName     = "GbCgbV9Dev_MusicVis"
    SyncLock     = (New-Object object)
    StopFlag     = $false
    Connected    = $false
    Protocol     = "Cap (esperant dades)"
    TotalBytes   = [int64]0
    TotalPackets = [int64]0
    PacketsPerSec= [double]0.0
    LastRawHex   = "(sense dades)"
    Frame        = [uint32]0
    TimestampMs  = [uint32]0
    Nr50         = [byte]0
    Nr51         = [byte]0
    ChMask       = [byte]0
    Ch1Hz        = [double]0.0; Ch1Vol = 0; Ch1Duty = 0
    Ch2Hz        = [double]0.0; Ch2Vol = 0; Ch2Duty = 0
    Ch3Hz        = [double]0.0; Ch3VolShift = 0
    Ch4Hz        = [double]0.0; Ch4Vol = 0; Ch4Div = 0; Ch4Shift = 0; Ch4Width7 = 0
    WaveHex      = "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00"
    Scope1Str    = "-"
    Scope2Str    = "-"
    Scope3Str    = "-"
    Scope4Str    = "-"
    LastError    = ""
})

$rs = [runspacefactory]::CreateRunspace()
$rs.Open()
$rs.SessionStateProxy.SetVariable("shared", $shared)

$psWorker = [powershell]::Create()
$psWorker.Runspace = $rs
[void]$psWorker.AddScript({
    function Format-HexBytes([byte[]]$arr, [int]$offset, [int]$count) {
        if ($null -eq $arr -or $count -le 0) { return "" }
        $max = [Math]::Min($count, $arr.Length - $offset)
        $sb = New-Object System.Text.StringBuilder ($max * 3)
        for ($i = 0; $i -lt $max; $i++) {
            if ($i -gt 0) { [void]$sb.Append(" ") }
            [void]$sb.Append($arr[$offset + $i].ToString("X2"))
        }
        return $sb.ToString()
    }

    function Format-SByteSlice([byte[]]$arr, [int]$offset, [int]$count) {
        $vals = New-Object string[] $count
        for ($i = 0; $i -lt $count; $i++) {
            $b = [int]$arr[$offset + $i]
            $sbv = if ($b -ge 128) { $b - 256 } else { $b }
            $vals[$i] = $sbv.ToString().PadLeft(4)
        }
        return ($vals -join " ")
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $winStartMs = 0L
    $winPkts = 0

    while (-not $shared.StopFlag) {
        $client = $null
        try {
            $client = New-Object System.IO.Pipes.NamedPipeClientStream(
                ".",
                $shared.PipeName,
                [System.IO.Pipes.PipeDirection]::In,
                [System.IO.Pipes.PipeOptions]::Asynchronous
            )
            $client.Connect(600); $shared.Client = $client

            [System.Threading.Monitor]::Enter($shared.SyncLock)
            try {
                $shared.Connected = $true
                $shared.LastError = ""
            }
            finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

            $readBuf = New-Object byte[] 4096
            $accBuf  = New-Object byte[] 16384
            $accLen  = 0

            while (-not $shared.StopFlag -and $client.IsConnected) {
                $avail = $client.Read($readBuf, 0, $readBuf.Length)
                if ($avail -le 0) { break }

                if (($accLen + $avail) -gt $accBuf.Length) { $accLen = 0 }
                [Array]::Copy($readBuf, 0, $accBuf, $accLen, $avail)
                $accLen += $avail

                [System.Threading.Monitor]::Enter($shared.SyncLock)
                try { $shared.TotalBytes += $avail }
                finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

                while ($accLen -ge 4) {
                    if ($accBuf[0] -eq 0x47 -and $accBuf[1] -eq 0x42 -and $accBuf[2] -eq 0x4D -and $accBuf[3] -eq 0x56) {
                        if ($accLen -lt 128) { break }

                        $rawHex64 = Format-HexBytes $accBuf 0 64
                        $frame    = [System.BitConverter]::ToUInt32($accBuf, 8)
                        $tsMs     = [System.BitConverter]::ToUInt32($accBuf, 12)
                        $c1Hz     = [double][System.BitConverter]::ToSingle($accBuf, 16)
                        $c2Hz     = [double][System.BitConverter]::ToSingle($accBuf, 20)
                        $c3Hz     = [double][System.BitConverter]::ToSingle($accBuf, 24)
                        $c4Hz     = [double][System.BitConverter]::ToSingle($accBuf, 28)

                        $c1Vol    = [int]$accBuf[32]; $c1Duty = [int]$accBuf[33]
                        $c2Vol    = [int]$accBuf[34]; $c2Duty = [int]$accBuf[35]
                        $c3Shift  = [int]$accBuf[36]
                        $c4Vol    = [int]$accBuf[37]; $c4Div  = [int]$accBuf[38]
                        $c4Shift  = [int]$accBuf[39]; $c4W7   = [int]$accBuf[40]
                        $chMask   = $accBuf[41]; $nr50 = $accBuf[42]; $nr51 = $accBuf[43]

                        $waveStr  = Format-HexBytes $accBuf 44 16
                        $sc1      = Format-SByteSlice $accBuf 60 16
                        $sc2      = Format-SByteSlice $accBuf 76 16
                        $sc3      = Format-SByteSlice $accBuf 92 16
                        $sc4      = Format-SByteSlice $accBuf 108 16

                        $winPkts++
                        $nowMs = $sw.ElapsedMilliseconds
                        $dt = $nowMs - $winStartMs
                        $pps = $null
                        if ($dt -ge 500) {
                            $pps = [Math]::Round(($winPkts * 1000.0) / $dt, 1)
                            $winPkts = 0
                            $winStartMs = $nowMs
                        }

                        [System.Threading.Monitor]::Enter($shared.SyncLock)
                        try {
                            $shared.Protocol     = "Binari GBMV (128 bytes/paquet)"
                            $shared.TotalPackets++
                            if ($null -ne $pps) { $shared.PacketsPerSec = $pps }
                            $shared.LastRawHex   = $rawHex64
                            $shared.Frame        = $frame
                            $shared.TimestampMs  = $tsMs
                            $shared.Nr50         = $nr50
                            $shared.Nr51         = $nr51
                            $shared.ChMask       = $chMask
                            $shared.Ch1Hz        = $c1Hz; $shared.Ch1Vol = $c1Vol; $shared.Ch1Duty = $c1Duty
                            $shared.Ch2Hz        = $c2Hz; $shared.Ch2Vol = $c2Vol; $shared.Ch2Duty = $c2Duty
                            $shared.Ch3Hz        = $c3Hz; $shared.Ch3VolShift = $c3Shift
                            $shared.Ch4Hz        = $c4Hz; $shared.Ch4Vol = $c4Vol; $shared.Ch4Div = $c4Div; $shared.Ch4Shift = $c4Shift; $shared.Ch4Width7 = $c4W7
                            $shared.WaveHex      = $waveStr
                            $shared.Scope1Str    = $sc1
                            $shared.Scope2Str    = $sc2
                            $shared.Scope3Str    = $sc3
                            $shared.Scope4Str    = $sc4
                        }
                        finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

                        $rem = $accLen - 128
                        if ($rem -gt 0) { [Array]::Copy($accBuf, 128, $accBuf, 0, $rem) }
                        $accLen = $rem
                    }
                    else {
                        $nlIdx = [Array]::IndexOf($accBuf, [byte]10, 0, $accLen)
                        if ($nlIdx -lt 0) {
                            $previewHex = Format-HexBytes $accBuf 0 ([Math]::Min(64, $accLen))
                            [System.Threading.Monitor]::Enter($shared.SyncLock)
                            try {
                                $shared.Protocol   = "Dades en brut sense salt de linia ($accLen bytes acumulats)"
                                $shared.LastRawHex = $previewHex
                            }
                            finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }
                            break
                        }

                        $line = [System.Text.Encoding]::UTF8.GetString($accBuf, 0, $nlIdx).Trim("`r")
                        $consumed = $nlIdx + 1
                        $rem = $accLen - $consumed
                        if ($rem -gt 0) { [Array]::Copy($accBuf, $consumed, $accBuf, 0, $rem) }
                        $accLen = $rem

                        if ($line.Length -gt 0) {
                            $winPkts++
                            $nowMs = $sw.ElapsedMilliseconds
                            $dt = $nowMs - $winStartMs
                            $pps = $null
                            if ($dt -ge 500) {
                                $pps = [Math]::Round(($winPkts * 1000.0) / $dt, 1)
                                $winPkts = 0
                                $winStartMs = $nowMs
                            }
                            try {
                                $obj = $line | ConvertFrom-Json
                                [System.Threading.Monitor]::Enter($shared.SyncLock)
                                try {
                                    $shared.Protocol     = "JSON / Text (delimitats per linia)"
                                    $shared.TotalPackets++
                                    if ($null -ne $pps) { $shared.PacketsPerSec = $pps }
                                    $shared.LastRawHex   = if ($line.Length -gt 120) { $line.Substring(0, 120) + "..." } else { $line }
                                    if ($null -ne $obj.frame) { $shared.Frame = [uint32]$obj.frame }
                                    if ($null -ne $obj.ch1) { $shared.Ch1Hz = [double]$obj.ch1.hz; $shared.Ch1Vol = [int]$obj.ch1.vol }
                                    if ($null -ne $obj.ch2) { $shared.Ch2Hz = [double]$obj.ch2.hz; $shared.Ch2Vol = [int]$obj.ch2.vol }
                                    if ($null -ne $obj.ch3) { $shared.Ch3Hz = [double]$obj.ch3.hz; $shared.Ch3VolShift = [int]$obj.ch3.volShift }
                                    if ($null -ne $obj.ch4) { $shared.Ch4Hz = [double]$obj.ch4.hz; $shared.Ch4Vol = [int]$obj.ch4.vol }
                                    if ($null -ne $obj.wave) { $shared.WaveHex = [string]$obj.wave }
                                }
                                finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }
                            }
                            catch {
                                [System.Threading.Monitor]::Enter($shared.SyncLock)
                                try { $shared.LastError = "Error parsejant JSON: $($_.Exception.Message)" }
                                finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }
                            }
                        }
                    }
                }
            }
        }
        catch {
            [System.Threading.Monitor]::Enter($shared.SyncLock)
            try { $shared.LastError = $_.Exception.Message }
            finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }
        }
        finally {
            [System.Threading.Monitor]::Enter($shared.SyncLock)
            try {
                $shared.Connected = $false
                $shared.PacketsPerSec = 0.0
            }
            finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }
            $shared.Client = $null; if ($null -ne $client) { try { $client.Dispose() } catch {} }
        }
        if (-not $shared.StopFlag) { Start-Sleep -Milliseconds 350 }
    }
})
$asyncWorker = $psWorker.BeginInvoke()

# --- Finestra WinForms de diagnòstic ---
$form = New-Object System.Windows.Forms.Form
$form.Text = "TEST TELEMETRIA APU - Named Pipe GbCgbV9Dev_MusicVis"
$form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
$form.ClientSize = New-Object System.Drawing.Size(820, 560)
$form.StartPosition = "CenterScreen"
$form.BackColor = [System.Drawing.Color]::FromArgb(16, 18, 24)
$form.ForeColor = [System.Drawing.Color]::Gainsboro

$txtOut = New-Object System.Windows.Forms.TextBox
$txtOut.Multiline = $true
$txtOut.ReadOnly = $true
$txtOut.Dock = "Fill"
$txtOut.ScrollBars = "Vertical"
$txtOut.BorderStyle = "None"
$txtOut.BackColor = [System.Drawing.Color]::FromArgb(16, 18, 24)
$txtOut.ForeColor = [System.Drawing.Color]::FromArgb(215, 235, 220)
$txtOut.Font = New-Object System.Drawing.Font("Consolas", 10)
$txtOut.TabStop = $false

$form.Controls.Add($txtOut)

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 60
$timer.Add_Tick({
    if ($txtOut.IsDisposed) { return }

    [System.Threading.Monitor]::Enter($shared.SyncLock)
    try {
        $conn    = $shared.Connected
        $proto   = $shared.Protocol
        $bytes   = $shared.TotalBytes
        $pkts    = $shared.TotalPackets
        $pps     = $shared.PacketsPerSec
        $rawHex  = $shared.LastRawHex
        $frame   = $shared.Frame
        $tsMs    = $shared.TimestampMs
        $nr50    = $shared.Nr50
        $nr51    = $shared.Nr51
        $mask    = $shared.ChMask
        $c1Hz    = $shared.Ch1Hz; $c1Vol = $shared.Ch1Vol; $c1Duty = $shared.Ch1Duty
        $c2Hz    = $shared.Ch2Hz; $c2Vol = $shared.Ch2Vol; $c2Duty = $shared.Ch2Duty
        $c3Hz    = $shared.Ch3Hz; $c3Sh  = $shared.Ch3VolShift
        $c4Hz    = $shared.Ch4Hz; $c4Vol = $shared.Ch4Vol; $c4Div = $shared.Ch4Div; $c4Sh = $shared.Ch4Shift; $c4W7 = $shared.Ch4Width7
        $waveHex = $shared.WaveHex
        $sc1     = $shared.Scope1Str
        $sc2     = $shared.Scope2Str
        $sc3     = $shared.Scope3Str
        $sc4     = $shared.Scope4Str
        $err     = $shared.LastError
    }
    finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

    $connLabel = if ($conn) { "[ OK ] CONNECTAT a \\.\pipe\$($shared.PipeName)" } else { "[ .. ] ESPERANT CONNEXIÓ a \\.\pipe\$($shared.PipeName)" }
    $chFlags = @(
        $(if (($mask -band 1) -ne 0) { "CH1" } else { "---" }),
        $(if (($mask -band 2) -ne 0) { "CH2" } else { "---" }),
        $(if (($mask -band 4) -ne 0) { "CH3" } else { "---" }),
        $(if (($mask -band 8) -ne 0) { "CH4" } else { "---" })
    ) -join " "

    $volL = ($nr50 -shr 4) -band 7
    $volR = $nr50 -band 7

    $report = @"
================================================================================
  DIAGNÒSTIC DE TELEMETRIA APU (GbCgbV9Dev_MusicVis)
================================================================================
  Estat Pipe   : $connLabel
  Protocol     : $proto
  Trànsit      : $bytes bytes rebuts | $pkts paquets | $pps paquets/seg
  Frame / Tick : Frame #$frame | TimestampMs: $tsMs ms
  Error últim  : $(if ($err) { $err } else { "Cap" })

--------------------------------------------------------------------------------
  REGISTRES GLOBALS APU
--------------------------------------------------------------------------------
  NR50 (Master): 0x$($nr50.ToString("X2"))  (Vol L: $volL/7, Vol R: $volR/7)
  NR51 (Pan)   : 0x$($nr51.ToString("X2"))  (Binari: $([Convert]::ToString($nr51, 2).PadLeft(8, '0')))
  ChMask       : 0x$($mask.ToString("X2"))  [$chFlags]

--------------------------------------------------------------------------------
  CANALS D'ÀUDIO (1 - 4)
--------------------------------------------------------------------------------
  CH1 (Pulse+Sw): $([string]::Format("{0,8:F2} Hz", $c1Hz)) | Vol: $($c1Vol.ToString().PadLeft(2))/15 | Duty: $c1Duty
  CH2 (Pulse)   : $([string]::Format("{0,8:F2} Hz", $c2Hz)) | Vol: $($c2Vol.ToString().PadLeft(2))/15 | Duty: $c2Duty
  CH3 (Wave)    : $([string]::Format("{0,8:F2} Hz", $c3Hz)) | VolShift: $c3Sh (0=Mut, 1=100%, 2=50%, 3=25%)
  CH4 (Noise)   : $([string]::Format("{0,8:F2} Hz", $c4Hz)) | Vol: $($c4Vol.ToString().PadLeft(2))/15 | Div:$c4Div Shift:$c4Sh Mode:$(if ($c4W7 -ne 0) { "7-bit" } else { "15-bit" })

--------------------------------------------------------------------------------
  WAVE RAM (0xFF30 - 0xFF3F)
--------------------------------------------------------------------------------
  Hex (16B): $waveHex

--------------------------------------------------------------------------------
  MOSTRES D'OSCIL·LOSCOPI (16 sbytes per canal)
--------------------------------------------------------------------------------
  Scope CH1: $sc1
  Scope CH2: $sc2
  Scope CH3: $sc3
  Scope CH4: $sc4

--------------------------------------------------------------------------------
  VOLCAT EN BRUT (Primers 64 bytes de l'últim paquet)
--------------------------------------------------------------------------------
  $rawHex
================================================================================
"@
    $txtOut.Text = $report
})

$form.Add_Shown({ $timer.Start() })
$form.Add_FormClosing({
    $timer.Stop()
    $shared.StopFlag = $true
    if ($null -ne $shared.Client) { try { $shared.Client.Dispose() } catch {} }
})
$form.Add_FormClosed({
    [System.Environment]::Exit(0)
})
[void]$form.ShowDialog()