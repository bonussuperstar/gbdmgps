# ==============================================================================
# visualizers/vis-pianoroll-wave.ps1
# Visualitzador musical extern per a GbCgbV9Dev (Named Pipe: GbCgbV9Dev_MusicVis)
# Colors oscil·loscopi: CH1 Verd, CH2 Blau, CH3 Groc, CH4 Morat + Wave RAM
# Codi creat per Gemini
# ==============================================================================

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Core

[System.Windows.Forms.Application]::EnableVisualStyles()

$shared = [hashtable]::Synchronized(@{
    PipeName    = "GbCgbV9Dev_MusicVis"
    MidiMin     = 24   # C1 (24..35 reservat per a percussio CH4)
    MidiMax     = 108  # C8 (85 semitons totals)
    HistoryCols = 150
    SyncLock    = (New-Object object)
    StopFlag    = $false
    Client      = $null
    StatusText  = "Esperant connexio a \\.\pipe\GbCgbV9Dev_MusicVis..."
    Connected   = $false
    FrameNum    = [uint32]0
    ChMask      = 0
    Ch1Hz       = [double]0.0
    Ch2Hz       = [double]0.0
    Ch3Hz       = [double]0.0
    Ch4Hz       = [double]0.0
    Ch1Vol      = 0
    Ch2Vol      = 0
    Ch3VolShift = 0
    Ch4Vol      = 0
    Ch4Shift    = 0
    WaveSamples = (New-Object byte[] 32)
    WaveHex     = "00000000000000000000000000000000"
    RollHistory = (New-Object System.Collections.Generic.List[int[]])
})

for ($i = 0; $i -lt $shared.HistoryCols; $i++) {
    [void]$shared.RollHistory.Add(@(-1, -1, -1, -1))
}

$script:noteNames = @("C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B")

function Convert-HzToMidi([double]$hz) {
    if ($hz -lt 20.0 -or $hz -gt 16000.0) { return -1 }
    $midi = [int][Math]::Round(69.0 + 12.0 * ([Math]::Log($hz / 440.0) / [Math]::Log(2.0)))
    if ($midi -lt 36 -or $midi -gt $shared.MidiMax) { return -1 }
    return $midi
}

function Format-MidiNote([int]$midi) {
    if ($midi -lt 0) { return "---" }
    $name = $script:noteNames[$midi % 12]
    $oct  = [int][Math]::Floor($midi / 12) - 1
    return "$name$oct"
}

# --- Runspace en segon pla per llegir el Named Pipe sense bloquejar la UI ---
$rs = [runspacefactory]::CreateRunspace()
$rs.Open()
$rs.SessionStateProxy.SetVariable("shared", $shared)

$psWorker = [powershell]::Create()
$psWorker.Runspace = $rs
[void]$psWorker.AddScript({
    function Convert-HzToMidiWorker([double]$hz) {
        if ($hz -lt 20.0 -or $hz -gt 16000.0) { return -1 }
        $m = [int][Math]::Round(69.0 + 12.0 * ([Math]::Log($hz / 440.0) / [Math]::Log(2.0)))
        if ($m -lt 36 -or $m -gt $shared.MidiMax) { return -1 }
        return $m
    }

    function Convert-NoiseToRowWorker([double]$hz, [int]$vol, [int]$shift, [int]$chMask) {
        if ($vol -le 0) { return -1 }
        if ($chMask -ne 0 -and (($chMask -band 8) -eq 0)) { return -1 }
        if ($hz -gt 0.0) {
            $norm = ([Math]::Log([Math]::Max(60.0, [Math]::Min(16000.0, $hz)) / 60.0) / [Math]::Log(16000.0 / 60.0))
            $offset = [int][Math]::Round($norm * 11.0)
            return (24 + [Math]::Max(0, [Math]::Min(11, $offset)))
        }
        $invShift = [Math]::Max(0, [Math]::Min(11, 13 - $shift))
        return (24 + $invShift)
    }

    function Push-SnapshotWorker([uint32]$frame, [int]$chMask, [double]$c1Hz, [int]$c1Vol, [double]$c2Hz, [int]$c2Vol, [double]$c3Hz, [int]$c3Shift, [double]$c4Hz, [int]$c4Vol, [int]$c4Shift, [byte[]]$wave16) {
        $ch1On = ($c1Vol -gt 0) -and (($chMask -eq 0) -or (($chMask -band 1) -ne 0))
        $ch2On = ($c2Vol -gt 0) -and (($chMask -eq 0) -or (($chMask -band 2) -ne 0))
        $ch3On = ($c3Shift -gt 0) -and (($chMask -eq 0) -or (($chMask -band 4) -ne 0))

        $m1 = if ($ch1On) { Convert-HzToMidiWorker $c1Hz } else { -1 }
        $m2 = if ($ch2On) { Convert-HzToMidiWorker $c2Hz } else { -1 }
        $m3 = if ($ch3On) { Convert-HzToMidiWorker $c3Hz } else { -1 }
        $m4 = Convert-NoiseToRowWorker $c4Hz $c4Vol $c4Shift $chMask

        [System.Threading.Monitor]::Enter($shared.SyncLock)
        try {
            $shared.Connected   = $true
            $shared.FrameNum    = $frame
            $shared.ChMask      = $chMask
            $shared.Ch1Hz       = $c1Hz
            $shared.Ch2Hz       = $c2Hz
            $shared.Ch3Hz       = $c3Hz
            $shared.Ch4Hz       = $c4Hz
            $shared.Ch1Vol      = if ($ch1On) { $c1Vol } else { 0 }
            $shared.Ch2Vol      = if ($ch2On) { $c2Vol } else { 0 }
            $shared.Ch3VolShift = if ($ch3On) { $c3Shift } else { 0 }
            $shared.Ch4Vol      = if ($m4 -ge 0) { $c4Vol } else { 0 }
            $shared.Ch4Shift    = $c4Shift

            if ($null -ne $wave16) {
                $hexSb = New-Object System.Text.StringBuilder 32
                for ($i = 0; $i -lt 16; $i++) {
                    $b = if ($i -lt $wave16.Length) { $wave16[$i] } else { [byte]0 }
                    $shared.WaveSamples[$i * 2]     = [byte](($b -shr 4) -band 0x0F)
                    $shared.WaveSamples[$i * 2 + 1] = [byte]($b -band 0x0F)
                    [void]$hexSb.Append($b.ToString("X2"))
                }
                $shared.WaveHex = $hexSb.ToString()
            }

            if ($shared.RollHistory.Count -ge $shared.HistoryCols) {
                $shared.RollHistory.RemoveAt(0)
            }
            [void]$shared.RollHistory.Add(@($m1, $m2, $m3, $m4))
            $shared.StatusText = "Connectat a \\.\pipe\$($shared.PipeName) | Frame #$frame"
        }
        finally {
            [System.Threading.Monitor]::Exit($shared.SyncLock)
        }
    }

    while (-not $shared.StopFlag) {
        $client = $null
        try {
            $client = New-Object System.IO.Pipes.NamedPipeClientStream(
                ".",
                $shared.PipeName,
                [System.IO.Pipes.PipeDirection]::In,
                [System.IO.Pipes.PipeOptions]::Asynchronous
            )
            $client.Connect(600)
            $shared.Client = $client

            [System.Threading.Monitor]::Enter($shared.SyncLock)
            try {
                $shared.Connected  = $true
                $shared.StatusText = "Connectat a \\.\pipe\$($shared.PipeName)"
            }
            finally {
                [System.Threading.Monitor]::Exit($shared.SyncLock)
            }

            $readBuf = New-Object byte[] 4096
            $accBuf  = New-Object byte[] 16384
            $accLen  = 0

            while (-not $shared.StopFlag -and $client.IsConnected) {
                $avail = $client.Read($readBuf, 0, $readBuf.Length)
                if ($avail -le 0) { break }

                if (($accLen + $avail) -gt $accBuf.Length) {
                    $accLen = 0
                }
                [Array]::Copy($readBuf, 0, $accBuf, $accLen, $avail)
                $accLen += $avail

                while ($accLen -ge 4) {
                    if ($accBuf[0] -eq 0x47 -and $accBuf[1] -eq 0x42 -and $accBuf[2] -eq 0x4D -and $accBuf[3] -eq 0x56) {
                        if ($accLen -lt 128) { break }

                        # Offsets exactes de EncodeBinary (core/ApuMusicPipe.cs)
                        $frame   = [System.BitConverter]::ToUInt32($accBuf, 8)
                        $chMask  = [int]$accBuf[18]
                        $c1Hz    = [double][System.BitConverter]::ToSingle($accBuf, 20)
                        $c2Hz    = [double][System.BitConverter]::ToSingle($accBuf, 24)
                        $c3Hz    = [double][System.BitConverter]::ToSingle($accBuf, 28)
                        $c4Hz    = [double][System.BitConverter]::ToSingle($accBuf, 32)
                        $c1Vol   = [int]$accBuf[36]
                        $c2Vol   = [int]$accBuf[38]
                        $c3Shift = [int]$accBuf[40]
                        $c4Vol   = [int]$accBuf[41]
                        $c4Shift = [int]$accBuf[43]

                        $wave16 = New-Object byte[] 16
                        [Array]::Copy($accBuf, 48, $wave16, 0, 16)
                        Push-SnapshotWorker $frame $chMask $c1Hz $c1Vol $c2Hz $c2Vol $c3Hz $c3Shift $c4Hz $c4Vol $c4Shift $wave16

                        $rem = $accLen - 128
                        if ($rem -gt 0) { [Array]::Copy($accBuf, 128, $accBuf, 0, $rem) }
                        $accLen = $rem
                    }
                    else {
                        $nlIdx = [Array]::IndexOf($accBuf, [byte]10, 0, $accLen)
                        if ($nlIdx -lt 0) { break }

                        $line = [System.Text.Encoding]::UTF8.GetString($accBuf, 0, $nlIdx).Trim("`r")
                        $consumed = $nlIdx + 1
                        $rem = $accLen - $consumed
                        if ($rem -gt 0) { [Array]::Copy($accBuf, $consumed, $accBuf, 0, $rem) }
                        $accLen = $rem

                        if ($line.Length -gt 0) {
                            try {
                                $obj = $line | ConvertFrom-Json
                                if ($null -ne $obj -and $obj.magic -eq "GBMV") {
                                    $wb = New-Object byte[] 16
                                    $wh = [string]$obj.wave
                                    if ($wh.Length -ge 32) {
                                        for ($k = 0; $k -lt 16; $k++) { $wb[$k] = [Convert]::ToByte($wh.Substring($k * 2, 2), 16) }
                                    }
                                    $jm = if ($null -ne $obj.chMask) { [int]$obj.chMask } else { 0 }
                                    Push-SnapshotWorker ([uint32]$obj.frame) $jm ([double]$obj.ch1.hz) ([int]$obj.ch1.vol) ([double]$obj.ch2.hz) ([int]$obj.ch2.vol) ([double]$obj.ch3.hz) ([int]$obj.ch3.volShift) ([double]$obj.ch4.hz) ([int]$obj.ch4.vol) 6 $wb
                                }
                            }
                            catch {}
                        }
                    }
                }
            }
        }
        catch {}
        finally {
            [System.Threading.Monitor]::Enter($shared.SyncLock)
            try {
                $shared.Connected = $false
                if (-not $shared.StopFlag) {
                    $shared.StatusText = "Esperant connexio a \\.\pipe\$($shared.PipeName)..."
                }
            }
            finally {
                [System.Threading.Monitor]::Exit($shared.SyncLock)
            }
            $shared.Client = $null
            if ($null -ne $client) { try { $client.Dispose() } catch {} }
        }
        if (-not $shared.StopFlag) { Start-Sleep -Milliseconds 350 }
    }
})
$asyncWorker = $psWorker.BeginInvoke()

# --- Finestra WinForms del visualitzador ---
$form = New-Object System.Windows.Forms.Form
$form.Text = "Visualitzador Musical Extern - Piano Roll 4 Canals i Wave RAM (GBMV)"
$form.ClientSize = New-Object System.Drawing.Size(900, 580)
$form.MinimumSize = New-Object System.Drawing.Size(660, 440)
$form.StartPosition = "CenterScreen"
$form.BackColor = [System.Drawing.Color]::FromArgb(14, 16, 22)
$form.ForeColor = [System.Drawing.Color]::Gainsboro

$canvas = New-Object System.Windows.Forms.Panel
$canvas.Dock = "Fill"
$canvas.BackColor = [System.Drawing.Color]::FromArgb(14, 16, 22)

$piDoubleBuf = $canvas.GetType().GetProperty("DoubleBuffered", [System.Reflection.BindingFlags]$([System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic))
if ($null -ne $piDoubleBuf) { $piDoubleBuf.SetValue($canvas, $true, $null) }

$canvas.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::FromArgb(14, 16, 22))

    $w = $s.ClientSize.Width
    $h = $s.ClientSize.Height
    if ($w -lt 100 -or $h -lt 100) { return }

    $cols = $shared.HistoryCols
    $histCopy = New-Object int[][] $cols
    $waveCopy = New-Object byte[] 32

    [System.Threading.Monitor]::Enter($shared.SyncLock)
    try {
        $isConn = $shared.Connected
        $stTxt  = $shared.StatusText
        $v1     = $shared.Ch1Vol
        $v2     = $shared.Ch2Vol
        $v3     = $shared.Ch3VolShift
        $v4     = $shared.Ch4Vol
        $n1     = if ($v1 -gt 0) { Format-MidiNote (Convert-HzToMidi $shared.Ch1Hz) } else { "---" }
        $n2     = if ($v2 -gt 0) { Format-MidiNote (Convert-HzToMidi $shared.Ch2Hz) } else { "---" }
        $n3     = if ($v3 -gt 0) { Format-MidiNote (Convert-HzToMidi $shared.Ch3Hz) } else { "---" }
        $wHex   = $shared.WaveHex
        [Array]::Copy($shared.WaveSamples, $waveCopy, 32)
        for ($i = 0; $i -lt $cols; $i++) {
            $srcRow = $shared.RollHistory[$i]
            $histCopy[$i] = @($srcRow[0], $srcRow[1], $srcRow[2], $srcRow[3])
        }
    }
    finally {
        [System.Threading.Monitor]::Exit($shared.SyncLock)
    }

    $fontTitle = New-Object System.Drawing.Font("Consolas", 10, [System.Drawing.FontStyle]::Bold)
    $fontSmall = New-Object System.Drawing.Font("Consolas", 8.5)

    $pillColor = if ($isConn) { [System.Drawing.Color]::FromArgb(64, 196, 120) } else { [System.Drawing.Color]::FromArgb(220, 140, 50) }
    $pillBrush = New-Object System.Drawing.SolidBrush($pillColor)
    $g.FillEllipse($pillBrush, 14, 14, 12, 12)
    $g.DrawString($stTxt, $fontTitle, [System.Drawing.Brushes]::Gainsboro, 34, 10)

    # Colors de l'oscil·loscopi: 1. Verd, 2. Blau, 3. Groc, 4. Morat
    $bCh1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(240, 80, 220, 120))   # 1. Verd
    $bCh2 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(240, 80, 185, 255))   # 2. Blau
    $bCh3 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(245, 245, 210, 65))   # 3. Groc
    $bCh4 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(240, 185, 110, 255))  # 4. Morat

    $g.FillRectangle($bCh1, 14, 34, 10, 10)
    $g.DrawString("CH1: $n1 (V:$v1)", $fontSmall, $bCh1, 28, 32)
    $g.FillRectangle($bCh2, 175, 34, 10, 10)
    $g.DrawString("CH2: $n2 (V:$v2)", $fontSmall, $bCh2, 189, 32)
    $g.FillRectangle($bCh3, 336, 34, 10, 10)
    $g.DrawString("CH3: $n3 (S:$v3)", $fontSmall, $bCh3, 350, 32)
    $g.FillRectangle($bCh4, 497, 34, 10, 10)
    $g.DrawString("CH4 Noise (V:$v4)", $fontSmall, $bCh4, 511, 32)

    $rollTop    = 56
    $rollHeight = [Math]::Max(150, [int](($h - 72) * 0.64))
    $rollLeft   = 46
    $rollWidth  = [Math]::Max(120, $w - $rollLeft - 16)

    $panelBgBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(20, 23, 31))
    $panelPen     = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(45, 50, 64), 1)
    $g.FillRectangle($panelBgBrush, $rollLeft, $rollTop, $rollWidth, $rollHeight)
    $g.DrawRectangle($panelPen, $rollLeft, $rollTop, $rollWidth, $rollHeight)

    $midiSpan = $shared.MidiMax - $shared.MidiMin + 1
    $rowH     = $rollHeight / [double]$midiSpan
    $colW     = $rollWidth / [double]$cols

    $gridPen  = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(32, 36, 48), 1)
    $noisePen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(95, 65, 130), 1)

    for ($m = $shared.MidiMin; $m -le $shared.MidiMax; $m++) {
        $rel = $m - $shared.MidiMin
        $yPos = [float]($rollTop + $rollHeight - (($rel + 1) * $rowH))
        if ($m -eq 36) {
            $g.DrawLine($noisePen, $rollLeft, ($yPos + [float]$rowH), ($rollLeft + $rollWidth), ($yPos + [float]$rowH))
            $g.DrawString("C2", $fontSmall, [System.Drawing.Brushes]::DimGray, 8, ($yPos - 2))
        }
        elseif ($m -eq 24) {
            $g.DrawString("CH4", $fontSmall, $bCh4, 6, ($yPos - 4))
        }
        elseif (($m % 12) -eq 0) {
            $g.DrawLine($gridPen, $rollLeft, $yPos, ($rollLeft + $rollWidth), $yPos)
            $oct = [int][Math]::Floor($m / 12) - 1
            $g.DrawString("C$oct", $fontSmall, [System.Drawing.Brushes]::DimGray, 8, ($yPos - 2))
        }
    }

    $brushes = @($bCh1, $bCh2, $bCh3, $bCh4)
    $cellW = [Math]::Max(2.0, [float]($colW + 0.6))
    $baseCellH = [Math]::Max(3.0, [float]($rowH + 0.6))

    for ($c = 0; $c -lt $cols; $c++) {
        $xPos = [float]($rollLeft + $c * $colW)
        $notes = $histCopy[$c]

        for ($chIdx = 0; $chIdx -lt 4; $chIdx++) {
            $midiVal = $notes[$chIdx]
            if ($midiVal -lt $shared.MidiMin -or $midiVal -gt $shared.MidiMax) { continue }

            $sharedCount = 0
            $slotIndex = 0
            for ($other = 0; $other -lt 4; $other++) {
                if ($notes[$other] -eq $midiVal) {
                    if ($other -lt $chIdx) { $slotIndex++ }
                    $sharedCount++
                }
            }

            $rel = $midiVal - $shared.MidiMin
            $yBase = [float]($rollTop + $rollHeight - (($rel + 1) * $rowH))
            $subH = [Math]::Max(2.0, [float]($baseCellH / $sharedCount))
            $yDraw = [float]($yBase + ($slotIndex * $subH))

            $g.FillRectangle($brushes[$chIdx], $xPos, $yDraw, $cellW, $subH)
        }
    }

    $waveTop    = $rollTop + $rollHeight + 28
    $waveHeight = [Math]::Max(70, $h - $waveTop - 16)
    $waveLeft   = 46
    $waveWidth  = $rollWidth

    $g.DrawString("Wave RAM (0xFF30-0xFF3F - 32 mostres 4-bit): $wHex", $fontSmall, [System.Drawing.Brushes]::LightGreen, $waveLeft, ($waveTop - 20))
    $g.FillRectangle($panelBgBrush, $waveLeft, $waveTop, $waveWidth, $waveHeight)
    $g.DrawRectangle($panelPen, $waveLeft, $waveTop, $waveWidth, $waveHeight)

    $barSlotW  = $waveWidth / 32.0
    $barPad    = [Math]::Max(1.0, $barSlotW * 0.18)
    $barW      = [Math]::Max(2.0, $barSlotW - $barPad * 2)
    $waveBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(220, 96, 210, 175))

    for ($i = 0; $i -lt 32; $i++) {
        $amp   = [Math]::Max(0, [Math]::Min(15, [int]$waveCopy[$i]))
        $bh    = [float](($amp / 15.0) * ($waveHeight - 8))
        $bx    = [float]($waveLeft + $i * $barSlotW + $barPad)
        $by    = [float]($waveTop + $waveHeight - 4 - $bh)
        $g.FillRectangle($waveBrush, $bx, $by, $barW, [Math]::Max(2.0, $bh))
    }

    $fontTitle.Dispose(); $fontSmall.Dispose(); $pillBrush.Dispose()
    $panelBgBrush.Dispose(); $panelPen.Dispose(); $gridPen.Dispose(); $noisePen.Dispose()
    $bCh1.Dispose(); $bCh2.Dispose(); $bCh3.Dispose(); $bCh4.Dispose(); $waveBrush.Dispose()
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 33
$timer.Add_Tick({ if (-not $canvas.IsDisposed) { $canvas.Invalidate() } })

$form.Add_Shown({ $timer.Start() })
$form.Add_FormClosing({
    $timer.Stop()
    $shared.StopFlag = $true
    if ($null -ne $shared.Client) { try { $shared.Client.Dispose() } catch {} }
})
$form.Add_FormClosed({
    [System.Environment]::Exit(0)
})

$form.Controls.Add($canvas)
[void]$form.ShowDialog()