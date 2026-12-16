# ==============================================================================
# ui/02-RomAndSaves.ps1 (v9-CGB - GbCgbV9Dev)
# Carrega de ROMs (.gb/.gbc), recents, bateria (.sav + RTC 48B), Save States i Hex
# Codi creat per Gemini
# ==============================================================================

function Show-StatusToast([string]$text, [int]$seconds = 2) {
    if ($null -ne $script:statusLabel) { $script:statusLabel.Text = $text }
    $script:toastUntil = [DateTime]::Now.AddSeconds($seconds)
}

function Set-GbPalette([int]$index, [bool]$persist = $true) {
    if ($index -lt 0 -or $index -ge $script:palettes.Count) { return }
    $script:paletteIndex = $index
    $p = $script:palettes[$index].Colors
    $script:emu.SetPalette([int]$p[0], [int]$p[1], [int]$p[2], [int]$p[3])
    if ($null -ne $script:paletteItems) {
        for ($i = 0; $i -lt $script:paletteItems.Count; $i++) {
            $script:paletteItems[$i].Checked = ($i -eq $index)
        }
    }
    $script:runner.ForceRepaint()
    if ($persist) { Save-UserConfig }
}

function Parse-HexUInt16([string]$text, [ref]$result) {
    [uint16]$v = 0
    $ok = $script:emu.TryResolveAddress($text, [ref]$v)
    if ($ok) { $result.Value = $v }
    return $ok
}

function Parse-HexByte([string]$text, [ref]$result) {
    if ([string]::IsNullOrWhiteSpace($text)) { return $false }
    $clean = $text.Trim()
    if ($clean.StartsWith("0x", [System.StringComparison]::OrdinalIgnoreCase)) { $clean = $clean.Substring(2) }
    elseif ($clean.StartsWith("$")) { $clean = $clean.Substring(1) }
    [byte]$v = 0
    $ok = [byte]::TryParse($clean, [System.Globalization.NumberStyles]::HexNumber, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v)
    if ($ok) { $result.Value = $v }
    return $ok
}

function Parse-SearchByte([string]$txt, [bool]$isHex, [ref]$valOut) {
    if ([string]::IsNullOrWhiteSpace($txt)) { return $false }
    [byte]$b = 0
    if ($isHex) {
        if (Parse-HexByte $txt ([ref]$b)) { $valOut.Value = $b; return $true }
        return $false
    }
    if ([byte]::TryParse($txt.Trim(), [ref]$b)) { $valOut.Value = $b; return $true }
    return $false
}

function Save-BatteryRam([bool]$onlyIfDirty = $false) {
    if (-not $script:currentRomPath -or (-not $script:emu.HasBattery -and -not $script:emu.HasRtc)) { return }
    $data = $script:emu.GetBatterySaveBytes($onlyIfDirty, 1500)
    if ($null -ne $data) {
        $savPath = [System.IO.Path]::ChangeExtension($script:currentRomPath, ".sav")
        try {
            [System.IO.File]::WriteAllBytes($savPath, $data)
            if ($onlyIfDirty) {
                $msg = if ($script:emu.HasRtc) { "Partida + RTC desats (.sav)" } else { "Partida desada (.sav)" }
                Show-StatusToast $msg 2
            }
        }
        catch {}
    }
}

function Get-StatePath([int]$slot) {
    if (-not $script:currentRomPath) { return "" }
    return [System.IO.Path]::ChangeExtension($script:currentRomPath, ".st$slot")
}

function Save-CurrentState {
    if (-not $script:emu.RomLoaded -or -not $script:currentRomPath) { return }
    try {
        $bytes = $script:emu.SaveState()
        $path = Get-StatePath $script:stateSlot
        [System.IO.File]::WriteAllBytes($path, $bytes)
        Show-StatusToast "Save State desat al Slot $($script:stateSlot)" 2
    }
    catch {
        Show-StatusToast "Error desant Save State: $($_.Exception.Message)" 3
    }
}

function Load-CurrentState {
    if (-not $script:emu.RomLoaded -or -not $script:currentRomPath) { return }
    $path = Get-StatePath $script:stateSlot
    if (-not (Test-Path -LiteralPath $path)) {
        Show-StatusToast "No hi ha cap Save State al Slot $($script:stateSlot)" 2
        return
    }
    try {
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $script:emu.LoadState($bytes)
        $script:runner.ForceRepaint()
        Update-WindowTitleAndStatus
        Update-CpuDebuggerView
        Update-HexViewer
        Show-StatusToast "Save State carregat del Slot $($script:stateSlot)" 2
    }
    catch {
        Show-StatusToast "Error carregant Slot $($script:stateSlot): $($_.Exception.Message)" 3
    }
}

function Select-StateSlot([int]$slot) {
    $script:stateSlot = $slot
    for ($i = 0; $i -lt $script:slotItems.Count; $i++) {
        $script:slotItems[$i].Checked = (($i + 1) -eq $slot)
    }
    $path = Get-StatePath $slot
    $exists = if ($path -and (Test-Path -LiteralPath $path)) { "ocupat" } else { "buit" }
    Show-StatusToast "Slot de Save State: $slot ($exists)" 2
}

function Toggle-PauseExecution {
    if ($script:runner.Paused) {
        $script:emu.ClearBreakForResume()
        $script:lastHandledBreakReason = ""
        $script:runner.Paused = $false
    }
    else {
        $script:runner.Paused = $true
    }
    Update-CpuDebuggerView
}

function Update-WindowTitleAndStatus {
    if (-not $script:emu.RomLoaded) { return }
    $modeTag = if ($script:emu.IsCgbMode) { "CGB" } elseif ($script:emu.IsSgbMode) { "SGB" } else { "DMG" }
    $script:form.Text = "Game Boy $modeTag [Dev v9] - $($script:emu.RomTitle)"
    $script:baseStatusText = "$($script:emu.RomTitle) [$modeTag | $($script:emu.MbcName)]"
    if ($script:toastUntil -eq [DateTime]::MinValue) {
        $script:statusLabel.Text = $script:baseStatusText
    }
}

function Update-RecentRomsMenu {
    if ($null -eq $script:mRecent -or $script:mRecent.IsDisposed) { return }
    $script:mRecent.DropDownItems.Clear()

    if ($null -eq $script:recentRoms -or $script:recentRoms.Count -eq 0) {
        $empty = New-Object System.Windows.Forms.ToolStripMenuItem("(Cap ROM recent)")
        $empty.Enabled = $false
        [void]$script:mRecent.DropDownItems.Add($empty)
        return
    }

    for ($i = 0; $i -lt $script:recentRoms.Count; $i++) {
        $rPath = $script:recentRoms[$i]
        $fileName = ([System.IO.Path]::GetFileName($rPath)).Replace('&', '&&')
        $mi = New-Object System.Windows.Forms.ToolStripMenuItem("&$($i + 1). $fileName")
        $mi.Tag = $rPath
        $mi.ToolTipText = $rPath
        $mi.Add_Click({
            param($s, $e)
            $target = [string]$s.Tag
            if (Test-Path -LiteralPath $target) {
                Load-GbRom $target
            }
            else {
                $script:recentRoms = @($script:recentRoms | Where-Object { -not $_.Equals($target, [System.StringComparison]::OrdinalIgnoreCase) })
                Update-RecentRomsMenu
                Save-UserConfig
                Show-StatusToast "ROM no trobada (eliminada de recents)" 3
            }
        })
        [void]$script:mRecent.DropDownItems.Add($mi)
    }

    [void]$script:mRecent.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $miClear = New-Object System.Windows.Forms.ToolStripMenuItem("Netejar historial")
    $miClear.Add_Click({
        $script:recentRoms = @()
        Update-RecentRomsMenu
        Save-UserConfig
        Show-StatusToast "Historial de ROMs recents netejat" 2
    })
    [void]$script:mRecent.DropDownItems.Add($miClear)
}

function Add-RecentRom([string]$path) {
    if ([string]::IsNullOrWhiteSpace($path)) { return }
    $full = [System.IO.Path]::GetFullPath($path)
    $list = New-Object System.Collections.Generic.List[string]
    $list.Add($full)
    foreach ($item in $script:recentRoms) {
        if ($list.Count -ge 4) { break }
        if (-not [string]::IsNullOrWhiteSpace($item) -and -not $item.Equals($full, [System.StringComparison]::OrdinalIgnoreCase)) {
            $list.Add($item)
        }
    }
    $script:recentRoms = @($list.ToArray())
    Update-RecentRomsMenu
    Save-UserConfig
}

Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-RomBytes([string]$filePath) {
    if ([System.IO.Path]::GetExtension($filePath).ToLowerInvariant() -ne ".zip") {
        return [System.IO.File]::ReadAllBytes($filePath)
    }

    $zip = [System.IO.Compression.ZipFile]::OpenRead($filePath)
    try {
        $entry = $zip.Entries | Where-Object {
            $_.Length -gt 0 -and
            @(".gb", ".gbc", ".sgb") -contains ([System.IO.Path]::GetExtension($_.Name).ToLowerInvariant())
        } | Select-Object -First 1

        if ($null -eq $entry) {
            throw "El fitxer ZIP no conté cap ROM (.gb, .gbc o .sgb)."
        }

        $inStream = $entry.Open()
        $ms = New-Object System.IO.MemoryStream ([int]$entry.Length)
        try {
            $inStream.CopyTo($ms)
            return $ms.ToArray()
        }
        finally {
            $ms.Dispose()
            $inStream.Dispose()
        }
    }
    finally {
        $zip.Dispose()
    }
}
function Load-GbRom([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return }
    Save-BatteryRam $false
    try {
        $bytes = Get-RomBytes $path
        $script:emu.LoadRom($bytes)
        $script:currentRomPath = $path
        Add-RecentRom $path

        $script:lastSerialBytes = -1
        $script:lastHandledBreakReason = ""
        $extraMsg = ""

        $savPath = [System.IO.Path]::ChangeExtension($path, ".sav")
        if (($script:emu.HasBattery -or $script:emu.HasRtc) -and (Test-Path -LiteralPath $savPath)) {
            $rtcLoaded = $script:emu.LoadBatterySaveBytes([System.IO.File]::ReadAllBytes($savPath))
            $extraMsg += if ($rtcLoaded) { " (.sav+RTC)" } else { " (.sav)" }
        }

        $symPath = [System.IO.Path]::ChangeExtension($path, ".sym")
        if (Test-Path -LiteralPath $symPath) {
            try {
                $symCnt = $script:emu.LoadSymText([System.IO.File]::ReadAllText($symPath, [System.Text.Encoding]::UTF8))
                if ($symCnt -gt 0) { $extraMsg += " (.sym: $symCnt)" }
            }
            catch {}
        }

        $script:runner.Paused = $false
        Update-WindowTitleAndStatus
        if ($extraMsg) { Show-StatusToast "$($script:baseStatusText)$extraMsg" 3 }
        else { $script:statusLabel.Text = $script:baseStatusText }

        Update-CpuDebuggerView
        Update-HexViewer
        Refresh-CheatUi
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Error carregant la ROM:`n$($_.Exception.Message)", "Error", "OK", "Error") | Out-Null
    }
}

function Sync-PpuLayerChecks {
    if ($null -ne $script:miLayerBg)  { $script:miLayerBg.Checked  = $script:emu.LayerBg }
    if ($null -ne $script:miLayerWin) { $script:miLayerWin.Checked = $script:emu.LayerWin }
    if ($null -ne $script:miLayerObj) { $script:miLayerObj.Checked = $script:emu.LayerObj }
    if ($null -ne $script:chkDevBg)   { $script:chkDevBg.Checked   = $script:emu.LayerBg }
    if ($null -ne $script:chkDevWin)  { $script:chkDevWin.Checked  = $script:emu.LayerWin }
    if ($null -ne $script:chkDevObj)  { $script:chkDevObj.Checked  = $script:emu.LayerObj }
}

function Sync-ApuChannelChecks {
    if ($null -ne $script:miCh1)       { $script:miCh1.Checked       = $script:emu.Audio.EnableCh1 }
    if ($null -ne $script:miCh2)       { $script:miCh2.Checked       = $script:emu.Audio.EnableCh2 }
    if ($null -ne $script:miCh3)       { $script:miCh3.Checked       = $script:emu.Audio.EnableCh3 }
    if ($null -ne $script:miCh4)       { $script:miCh4.Checked       = $script:emu.Audio.EnableCh4 }
    if ($null -ne $script:chkScopeCh1) { $script:chkScopeCh1.Checked = $script:emu.Audio.EnableCh1 }
    if ($null -ne $script:chkScopeCh2) { $script:chkScopeCh2.Checked = $script:emu.Audio.EnableCh2 }
    if ($null -ne $script:chkScopeCh3) { $script:chkScopeCh3.Checked = $script:emu.Audio.EnableCh3 }
    if ($null -ne $script:chkScopeCh4) { $script:chkScopeCh4.Checked = $script:emu.Audio.EnableCh4 }
}