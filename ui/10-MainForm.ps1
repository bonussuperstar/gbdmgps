# ==============================================================================
# ui/10-MainForm.ps1 (v9-DMG/SGB/CGB - GbCgbV9Dev)
# Finestra principal, menus, llençador de visualitzadors, teclat, timers i cicle
# Codi creat per Gemini
# ==============================================================================

Load-UserConfig

if ($null -eq $script:launchedVisualizers) {
    $script:launchedVisualizers = New-Object System.Collections.Generic.List[System.Diagnostics.Process]
}

$script:form = New-Object System.Windows.Forms.Form
$script:form.Text = "Game Boy DMG/SGB/CGB [Dev v9] - PowerShell"
$script:form.MinimumSize = New-Object System.Drawing.Size(340, 360)
$script:form.StartPosition = "CenterScreen"
$script:form.BackColor = [System.Drawing.Color]::Black
$script:form.KeyPreview = $true
$script:form.AllowDrop = $true

# --- Menu Principal ---
$script:menuStrip = New-Object System.Windows.Forms.MenuStrip

$mFile = New-Object System.Windows.Forms.ToolStripMenuItem("&Arxiu")
$miOpen = New-Object System.Windows.Forms.ToolStripMenuItem("&Obrir ROM (.gb/.gbc/.zip)...")
$miOpen.ShortcutKeys = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::O
$script:mRecent = New-Object System.Windows.Forms.ToolStripMenuItem("ROMs &recents")
$miSaveState = New-Object System.Windows.Forms.ToolStripMenuItem("Desar Save State (F9)")
$miLoadState = New-Object System.Windows.Forms.ToolStripMenuItem("Carregar Save State (F10)")
$mSlot = New-Object System.Windows.Forms.ToolStripMenuItem("Ranura Save State (1-5)")
$script:slotItems = @()
for ($s = 1; $s -le 5; $s++) {
    $si = New-Object System.Windows.Forms.ToolStripMenuItem("Slot $s")
    $si.Tag = $s; $si.Checked = ($s -eq 1)
    $si.Add_Click({ param($sender, $e) Select-StateSlot $sender.Tag })
    $mSlot.DropDownItems.Add($si) | Out-Null
    $script:slotItems += $si
}
$miReset = New-Object System.Windows.Forms.ToolStripMenuItem("&Reiniciar (R)")
$miPause = New-Object System.Windows.Forms.ToolStripMenuItem("&Pausa (P)")
$miExit  = New-Object System.Windows.Forms.ToolStripMenuItem("&Sortir")
$mFile.DropDownItems.AddRange(@(
    $miOpen, $script:mRecent, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miSaveState, $miLoadState, $mSlot, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miReset, $miPause, (New-Object System.Windows.Forms.ToolStripSeparator), $miExit
))
Update-RecentRomsMenu

$mVideo = New-Object System.Windows.Forms.ToolStripMenuItem("&Video")
$script:miBlend     = New-Object System.Windows.Forms.ToolStripMenuItem("LCD Ghosting / Anti-parpelleig (F5)");   $script:miBlend.Checked     = $script:runner.FrameBlend
$script:miIntScale  = New-Object System.Windows.Forms.ToolStripMenuItem("Escalat enter exacte 1x/2x/3x/4x (F6)"); $script:miIntScale.Checked  = $script:canvas.IntegerScale
$script:miVSync     = New-Object System.Windows.Forms.ToolStripMenuItem("VSync amb DWM (F7)");                    $script:miVSync.Checked     = $script:runner.VSync
$script:miSgbBorder = New-Object System.Windows.Forms.ToolStripMenuItem("Marcs Super Game Boy (256x224)");        $script:miSgbBorder.Checked = $script:emu.ShowSgbBorder
$mVideo.DropDownItems.AddRange(@(
    $script:miBlend, $script:miIntScale, $script:miVSync,
    (New-Object System.Windows.Forms.ToolStripSeparator),
    $script:miSgbBorder
))

$mAudio = New-Object System.Windows.Forms.ToolStripMenuItem("A&udio")
$script:miMute = New-Object System.Windows.Forms.ToolStripMenuItem("Silenciar (M)"); $script:miMute.Checked = $script:emu.Audio.Muted
$miVolUp   = New-Object System.Windows.Forms.ToolStripMenuItem("Pujar volum (+)")
$miVolDown = New-Object System.Windows.Forms.ToolStripMenuItem("Baixar volum (-)")
$script:miCh1 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 1: Pulse + Sweep"); $script:miCh1.Checked = $true
$script:miCh2 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 2: Pulse");         $script:miCh2.Checked = $true
$script:miCh3 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 3: Wave");          $script:miCh3.Checked = $true
$script:miCh4 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 4: Noise");         $script:miCh4.Checked = $true
$miTestTone  = New-Object System.Windows.Forms.ToolStripMenuItem("Provar so (to 440 Hz)")
$miAudioDiag = New-Object System.Windows.Forms.ToolStripMenuItem("Diagnostic d'audio...")
$mAudio.DropDownItems.AddRange(@(
    $script:miMute, $miVolUp, $miVolDown, (New-Object System.Windows.Forms.ToolStripSeparator),
    $script:miCh1, $script:miCh2, $script:miCh3, $script:miCh4, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miTestTone, $miAudioDiag
))

$mPal = New-Object System.Windows.Forms.ToolStripMenuItem("&Paleta i Modes")
$script:paletteItems = @()
for ($i = 0; $i -lt $script:palettes.Count; $i++) {
    $item = New-Object System.Windows.Forms.ToolStripMenuItem("$($script:palettes[$i].Name) (F$($i+1))")
    $item.Tag = $i; $item.Checked = ($i -eq $script:paletteIndex)
    $item.Add_Click({ param($s, $e) Set-GbPalette $s.Tag $true })
    $mPal.DropDownItems.Add($item) | Out-Null
    $script:paletteItems += $item
}
$script:miCgbColor = New-Object System.Windows.Forms.ToolStripMenuItem("Correccio de color LCD (CGB / SGB)");              $script:miCgbColor.Checked = $script:emu.CgbColorCorrection
$script:miSgbPal   = New-Object System.Windows.Forms.ToolStripMenuItem("Paletes de color Super Game Boy (SGB)");           $script:miSgbPal.Checked   = $script:emu.UseSgbPalettes
$script:miForceDmg = New-Object System.Windows.Forms.ToolStripMenuItem("Forcar mode DMG/SGB en cartutxos hibrids (0x80)"); $script:miForceDmg.Checked = $script:emu.PreferDmgForHybrid
$mPal.DropDownItems.AddRange(@(
    (New-Object System.Windows.Forms.ToolStripSeparator),
    $script:miCgbColor, $script:miSgbPal, $script:miForceDmg
))

# --- Llençador de visualitzadors externs via Named Pipe ---
function Start-ExternalVisualizer([string]$scriptPath) {
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        Show-StatusToast "No s'ha trobat el visualitzador: $scriptPath" 3
        return
    }
    try {
        if ($null -ne $script:runner.MusicPipe -and -not $script:runner.MusicPipe.IsRunning) {
            $script:runner.MusicPipe.Start()
        }
        $hostExe = if ($PSVersionTable.PSEdition -eq "Core") { "pwsh.exe" } else { "powershell.exe" }
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $hostExe
        $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`""
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $false

        $proc = [System.Diagnostics.Process]::Start($psi)
        if ($null -ne $proc) {
            [void]$script:launchedVisualizers.Add($proc)
            Show-StatusToast "Visualitzador engegat: $([System.IO.Path]::GetFileName($scriptPath))" 2
        }
    }
    catch {
        Show-StatusToast "Error engegant visualitzador: $($_.Exception.Message)" 3
    }
}

function Populate-VisualizersMenu([System.Windows.Forms.ToolStripMenuItem]$menu) {
    $menu.DropDownItems.Clear()

    $miPipeToggle = New-Object System.Windows.Forms.ToolStripMenuItem("Named Pipe MusicVis actiu")
    $miPipeToggle.Checked = ($null -ne $script:runner.MusicPipe -and $script:runner.MusicPipe.IsRunning)
    $miPipeToggle.Add_Click({
        param($s, $e)
        if ($null -eq $script:runner.MusicPipe) { return }
        if ($script:runner.MusicPipe.IsRunning) {
            $script:runner.MusicPipe.Stop()
            $s.Checked = $false
            Show-StatusToast "Named Pipe MusicVis aturat" 2
        }
        else {
            $script:runner.MusicPipe.Start()
            $s.Checked = $true
            Show-StatusToast "Named Pipe MusicVis actiu" 2
        }
    })
    [void]$menu.DropDownItems.Add($miPipeToggle)
    [void]$menu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))

    $visDir = Join-Path $script:appDir "visualizers"
    if (-not (Test-Path -LiteralPath $visDir)) {
        $none = New-Object System.Windows.Forms.ToolStripMenuItem("(Carpeta visualizers no trobada)")
        $none.Enabled = $false
        [void]$menu.DropDownItems.Add($none)
        return
    }

    $scripts = @(Get-ChildItem -LiteralPath $visDir -Filter "*.ps1" -File | Sort-Object Name)
    if ($scripts.Count -eq 0) {
        $empty = New-Object System.Windows.Forms.ToolStripMenuItem("(Cap visualitzador .ps1 a visualizers/)")
        $empty.Enabled = $false
        [void]$menu.DropDownItems.Add($empty)
        return
    }

    foreach ($sc in $scripts) {
        $label = ([System.IO.Path]::GetFileNameWithoutExtension($sc.Name)).Replace('&', '&&')
        $item = New-Object System.Windows.Forms.ToolStripMenuItem("Llancar: $label")
        $item.Tag = $sc.FullName
        $item.Add_Click({
            param($s, $e)
            Start-ExternalVisualizer ([string]$s.Tag)
        })
        [void]$menu.DropDownItems.Add($item)
    }
}

$mDev = New-Object System.Windows.Forms.ToolStripMenuItem("&Dev")
$miDevVram   = New-Object System.Windows.Forms.ToolStripMenuItem("Visor VRAM, Tilemaps i CRAM CGB");     $miDevVram.ShortcutKeys   = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D1
$miDevSerial = New-Object System.Windows.Forms.ToolStripMenuItem("Consola Port Serie (0xFF01/02)");      $miDevSerial.ShortcutKeys = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D2
$miDevScope  = New-Object System.Windows.Forms.ToolStripMenuItem("Oscil·loscopi APU (4 Canals)");        $miDevScope.ShortcutKeys  = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D3
$miDevCpu    = New-Object System.Windows.Forms.ToolStripMenuItem("Depurador CPU SM83 (Desassemblador)"); $miDevCpu.ShortcutKeys    = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D4
$miDevHex    = New-Object System.Windows.Forms.ToolStripMenuItem("Visor / Editor Hexadecimal (64 KB)");  $miDevHex.ShortcutKeys    = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D5
$miDevOam    = New-Object System.Windows.Forms.ToolStripMenuItem("Inspector OAM (40 Sprites)");          $miDevOam.ShortcutKeys    = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D6
$miDevCheat  = New-Object System.Windows.Forms.ToolStripMenuItem("Cercador RAM i Cheats");               $miDevCheat.ShortcutKeys  = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D7
$miDevSym    = New-Object System.Windows.Forms.ToolStripMenuItem("Carregar simbols (.sym)...")
$script:miDevTrace = New-Object System.Windows.Forms.ToolStripMenuItem("Trace Logger CPU a fitxer...")
$miDevSgbDiag = New-Object System.Windows.Forms.ToolStripMenuItem("Diagnostic Super Game Boy (Paquets)...")
$mVisLauncher = New-Object System.Windows.Forms.ToolStripMenuItem("&Visualitzadors musicals")
Populate-VisualizersMenu $mVisLauncher
$mVisLauncher.Add_DropDownOpening({
    param($s, $e)
    Populate-VisualizersMenu $s
})

$script:miLayerBg  = New-Object System.Windows.Forms.ToolStripMenuItem("Capa PPU: Background");          $script:miLayerBg.Checked  = $true
$script:miLayerWin = New-Object System.Windows.Forms.ToolStripMenuItem("Capa PPU: Window");              $script:miLayerWin.Checked = $true
$script:miLayerObj = New-Object System.Windows.Forms.ToolStripMenuItem("Capa PPU: Sprites (OBJ)");       $script:miLayerObj.Checked = $true
$miDevAll = New-Object System.Windows.Forms.ToolStripMenuItem("Obrir totes les eines Dev")
$mDev.DropDownItems.AddRange(@(
    $miDevVram, $miDevSerial, $miDevScope, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miDevCpu, $miDevHex, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miDevOam, $miDevCheat, $miDevSym, $script:miDevTrace, $miDevSgbDiag, $mVisLauncher,
    (New-Object System.Windows.Forms.ToolStripSeparator),
    $script:miLayerBg, $script:miLayerWin, $script:miLayerObj, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miDevAll
))

$mCtrl = New-Object System.Windows.Forms.ToolStripMenuItem("&Controls")
$miSwapAB = New-Object System.Windows.Forms.ToolStripMenuItem("Comandament estil Nintendo (B=A, A=B)"); $miSwapAB.Checked = $script:gamepad.SwapAB
$miHelp = New-Object System.Windows.Forms.ToolStripMenuItem("Veure controls i dreceres...")
$mCtrl.DropDownItems.AddRange(@($miSwapAB, (New-Object System.Windows.Forms.ToolStripSeparator), $miHelp))

$miSwapAB.Add_Click({ param($s, $e) $script:gamepad.SwapAB = -not $script:gamepad.SwapAB; $s.Checked = $script:gamepad.SwapAB; Save-UserConfig })
$miHelp.Add_Click({
    $msg = @"
Teclat i XInput:
  Creueta (D-Pad) : Fletxes / WASD / D-Pad / Stick esquerre
  Boto A / B      : Z, J  /  X, K  (XInput: A,Y / B,X)
  Start / Select  : Enter / Shift o Backspace (XInput: Start / Back)
  Turbo (x3)      : Espai / Gatell dret (RT) o RB
  Pausa / Reset   : P / R  |  Save States: F9 / F10 (Ranures 1-5)

Game Boy Color i Super Game Boy (v9):
  - Autodeteccio DMG / SGB (0x0146) / CGB (0x0143) + MBC3 RTC (48 B)
  - Marcs Super Game Boy (256x224) al menu Video
  - Paletes DMG/SGB, correccio LCD i mode DMG/SGB forcat al menu Paleta i Modes

Eines Dev:
  Ctrl+1 : Visor VRAM (Banc 0/1), Tilemaps a color i 16 paletes CRAM
  Ctrl+2 : Consola Port Serie (0xFF01/02)
  Ctrl+3 : Oscil·loscopi APU (4 Canals + Wave RAM)
  Ctrl+4 : Depurador CPU SM83 (F5 Run, F11 Step, F8 Over, F7 Frame, Trace, .sym)
  Ctrl+5 : Visor / Editor Hexadecimal (64 KB + Poke + Watchpoints)
  Ctrl+6 : Inspector OAM (40 Sprites 4x a color)
  Ctrl+7 : Cercador de RAM (8 bancs WRAM CGB) i Cheats (.cht)

Video i Audio (desat a GameBoyDMG_config.json):
  F1-F4 Paletes DMG | F5 LCD | F6 Enter | F7 VSync | M Silenci | +/- Volum
"@
    [System.Windows.Forms.MessageBox]::Show($msg, "Controls Game Boy DMG/SGB/CGB [Dev v9]", "OK", "Information") | Out-Null
})

$script:menuStrip.Items.AddRange(@($mFile, $mVideo, $mAudio, $mPal, $mDev, $mCtrl))
$script:form.MainMenuStrip = $script:menuStrip

# --- Barra d'estat (tema fosc) ---
$script:statusStrip = New-Object System.Windows.Forms.StatusStrip
$script:statusStrip.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
$script:statusStrip.ForeColor = [System.Drawing.Color]::Gainsboro
$script:statusStrip.SizingGrip = $false

$script:statusLabel = New-Object System.Windows.Forms.ToolStripStatusLabel($script:baseStatusText)
$script:statusLabel.Spring = $true; $script:statusLabel.TextAlign = "MiddleLeft"; $script:statusLabel.ForeColor = [System.Drawing.Color]::Gainsboro

$script:fpsLabel = New-Object System.Windows.Forms.ToolStripStatusLabel("0 FPS")
$script:fpsLabel.ForeColor = [System.Drawing.Color]::White

$script:statusStrip.Items.AddRange(@($script:statusLabel, $script:fpsLabel))

$script:form.Controls.Add($script:canvas)
$script:form.Controls.Add($script:statusStrip)
$script:form.Controls.Add($script:menuStrip)

Set-GbPalette $script:paletteIndex $false

# --- Ajust automatic de mida quan entra/surt un marc Super Game Boy ---
function Update-SgbWindowLayout([bool]$sgbVisible) {
    $script:lastSgbBorderVisible = $sgbVisible
    $script:runner.ForceRepaint()
    if ($script:form.WindowState -ne [System.Windows.Forms.FormWindowState]::Normal) { return }

    $chromeH = $script:menuStrip.Height + $script:statusStrip.Height
    $wa = [System.Windows.Forms.Screen]::FromControl($script:form).WorkingArea
    $frameW = $script:form.Width - $script:form.ClientSize.Width
    $frameH = $script:form.Height - $script:form.ClientSize.Height
    $maxW = [Math]::Max(320, $wa.Width - $frameW - 16)
    $maxH = [Math]::Max(288, $wa.Height - $frameH - $chromeH - 16)

    if ($sgbVisible) {
        $s = [Math]::Max(1, [Math]::Min(3, [Math]::Min([int][Math]::Floor($maxW / 256), [int][Math]::Floor($maxH / 224))))
        $script:form.ClientSize = New-Object System.Drawing.Size((256 * $s), (224 * $s + $chromeH))
    }
    else {
        $s = [Math]::Max(1, [Math]::Min(4, [Math]::Min([int][Math]::Floor($maxW / 160), [int][Math]::Floor($maxH / 144))))
        $script:form.ClientSize = New-Object System.Drawing.Size((160 * $s), (144 * $s + $chromeH))
    }
}

# --- Funcions de commutacio (amb persistencia JSON) ---
function Toggle-Blend    { $script:runner.FrameBlend   = -not $script:runner.FrameBlend;   $script:miBlend.Checked    = $script:runner.FrameBlend;   $script:runner.ForceRepaint(); Save-UserConfig }
function Toggle-IntScale { $script:canvas.IntegerScale = -not $script:canvas.IntegerScale; $script:miIntScale.Checked = $script:canvas.IntegerScale; $script:canvas.Invalidate();   Save-UserConfig }
function Toggle-VSync    { $script:runner.VSync        = -not $script:runner.VSync;        $script:miVSync.Checked    = $script:runner.VSync;        Save-UserConfig }
function Toggle-Mute     { $script:emu.Audio.Muted     = -not $script:emu.Audio.Muted;     $script:miMute.Checked     = $script:emu.Audio.Muted;     Save-UserConfig }
function Adjust-Volume([float]$delta) {
    $v = [Math]::Max(0.0, [Math]::Min(1.0, [Math]::Round($script:emu.Audio.UserVolume + $delta, 2)))
    $script:emu.Audio.UserVolume = [float]$v
    if ($v -gt 0 -and $script:emu.Audio.Muted) { $script:emu.Audio.Muted = $false; $script:miMute.Checked = $false }
    Save-UserConfig
}

$script:miBlend.Add_Click({ Toggle-Blend })
$script:miIntScale.Add_Click({ Toggle-IntScale })
$script:miVSync.Add_Click({ Toggle-VSync })
$script:miSgbBorder.Add_Click({
    $next = -not $script:emu.ShowSgbBorder
    $script:emu.ShowSgbBorder = $next
    $script:miSgbBorder.Checked = $next
    Update-SgbWindowLayout $script:emu.IsSgbBorderVisible
    Save-UserConfig
})

$script:miCgbColor.Add_Click({
    $next = -not $script:emu.CgbColorCorrection
    $script:emu.SetCgbColorCorrection($next)
    $script:miCgbColor.Checked = $next
    $script:runner.ForceRepaint()
    Save-UserConfig
})
$script:miSgbPal.Add_Click({
    $next = -not $script:emu.UseSgbPalettes
    $script:emu.UseSgbPalettes = $next
    $script:miSgbPal.Checked = $next
    $script:runner.ForceRepaint()
    Save-UserConfig
})
$script:miForceDmg.Add_Click({
    $next = -not $script:emu.PreferDmgForHybrid
    $script:emu.PreferDmgForHybrid = $next
    $script:miForceDmg.Checked = $next
    Save-UserConfig
    if ($script:emu.RomLoaded -and $script:emu.CartSupportsCgb) {
        Show-StatusToast "Prem R (Reiniciar) per aplicar el canvi DMG/SGB <-> CGB" 3
    }
})

$script:miMute.Add_Click({ Toggle-Mute })
$miVolUp.Add_Click({ Adjust-Volume 0.1 })
$miVolDown.Add_Click({ Adjust-Volume -0.1 })
$script:miCh1.Add_Click({ $script:emu.Audio.EnableCh1 = -not $script:emu.Audio.EnableCh1; Sync-ApuChannelChecks })
$script:miCh2.Add_Click({ $script:emu.Audio.EnableCh2 = -not $script:emu.Audio.EnableCh2; Sync-ApuChannelChecks })
$script:miCh3.Add_Click({ $script:emu.Audio.EnableCh3 = -not $script:emu.Audio.EnableCh3; Sync-ApuChannelChecks })
$script:miCh4.Add_Click({ $script:emu.Audio.EnableCh4 = -not $script:emu.Audio.EnableCh4; Sync-ApuChannelChecks })
$miTestTone.Add_Click({ $script:audio.PlayTestTone() })
$miAudioDiag.Add_Click({ [System.Windows.Forms.MessageBox]::Show($script:emu.Audio.GetDiagnosticText(), "Diagnostic d'audio", "OK", "Information") | Out-Null })

$miDevVram.Add_Click({ Show-VramViewer })
$miDevSerial.Add_Click({ Show-SerialConsole })
$miDevScope.Add_Click({ Show-ApuScope })
$miDevCpu.Add_Click({ Show-CpuDebugger })
$miDevHex.Add_Click({ Show-HexEditor })
$miDevOam.Add_Click({ Show-OamInspector })
$miDevCheat.Add_Click({ Show-CheatSearcher })
$miDevSym.Add_Click({ Load-SymFileDialog })
$script:miDevTrace.Add_Click({ Toggle-CpuTraceLogger })
$miDevSgbDiag.Add_Click({
    [System.Windows.Forms.MessageBox]::Show($script:emu.GetSgbDiagnosticText(), "Diagnostic Super Game Boy", "OK", "Information") | Out-Null
})
$script:miLayerBg.Add_Click({ $script:emu.LayerBg = -not $script:emu.LayerBg; Sync-PpuLayerChecks })
$script:miLayerWin.Add_Click({ $script:emu.LayerWin = -not $script:emu.LayerWin; Sync-PpuLayerChecks })
$script:miLayerObj.Add_Click({ $script:emu.LayerObj = -not $script:emu.LayerObj; Sync-PpuLayerChecks })
$miDevAll.Add_Click({ Show-VramViewer; Show-SerialConsole; Show-ApuScope; Show-CpuDebugger; Show-HexEditor; Show-OamInspector; Show-CheatSearcher })

$miOpen.Add_Click({
    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    $ofd.Filter = "Game Boy / Color ROMs (*.gb;*.gbc;*.sgb;*.zip)|*.gb;*.gbc;*.sgb;*.zip|Tots els fitxers (*.*)|*.*"
    if ($ofd.ShowDialog() -eq "OK") { Load-GbRom $ofd.FileName }
})
$miSaveState.Add_Click({ Save-CurrentState })
$miLoadState.Add_Click({ Load-CurrentState })
$miReset.Add_Click({ if ($script:emu.RomLoaded) { $script:emu.Reset(); Update-WindowTitleAndStatus; Update-CpuDebuggerView; Update-HexViewer } })
$miPause.Add_Click({ Toggle-PauseExecution })
$miExit.Add_Click({ $script:form.Close() })

$script:form.Add_DragEnter({
    param($s, $e)
    if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy }
})
$script:form.Add_DragDrop({
    param($s, $e)
    $files = $e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
    if ($files.Length -gt 0) { Load-GbRom $files[0] }
})

$script:keyMap = @{
    [System.Windows.Forms.Keys]::Right = 0; [System.Windows.Forms.Keys]::D = 0
    [System.Windows.Forms.Keys]::Left  = 1; [System.Windows.Forms.Keys]::A = 1
    [System.Windows.Forms.Keys]::Up    = 2; [System.Windows.Forms.Keys]::W = 2
    [System.Windows.Forms.Keys]::Down  = 3; [System.Windows.Forms.Keys]::S = 3
    [System.Windows.Forms.Keys]::Z     = 4; [System.Windows.Forms.Keys]::J = 4
    [System.Windows.Forms.Keys]::X     = 5; [System.Windows.Forms.Keys]::K = 5
    [System.Windows.Forms.Keys]::Back  = 6; [System.Windows.Forms.Keys]::ShiftKey = 6
    [System.Windows.Forms.Keys]::Return = 7
}

$script:form.Add_KeyDown({
    param($s, $e)
    if ($e.Control) { return }
    if ($script:keyMap.ContainsKey($e.KeyCode)) {
        $script:emu.SetKey($script:keyMap[$e.KeyCode], $true)
        $e.SuppressKeyPress = $true
        return
    }
    switch ($e.KeyCode) {
        ([System.Windows.Forms.Keys]::Space)    { $script:runner.KeyboardTurbo = $true; $e.SuppressKeyPress = $true }
        ([System.Windows.Forms.Keys]::P)        { Toggle-PauseExecution }
        ([System.Windows.Forms.Keys]::R)        { if ($script:emu.RomLoaded) { $script:emu.Reset(); Update-WindowTitleAndStatus; Update-CpuDebuggerView; Update-HexViewer } }
        ([System.Windows.Forms.Keys]::M)        { Toggle-Mute }
        ([System.Windows.Forms.Keys]::Add)      { Adjust-Volume 0.1 }
        ([System.Windows.Forms.Keys]::Oemplus)  { Adjust-Volume 0.1 }
        ([System.Windows.Forms.Keys]::Subtract) { Adjust-Volume -0.1 }
        ([System.Windows.Forms.Keys]::OemMinus) { Adjust-Volume -0.1 }
        ([System.Windows.Forms.Keys]::F1)       { Set-GbPalette 0 $true }
        ([System.Windows.Forms.Keys]::F2)       { Set-GbPalette 1 $true }
        ([System.Windows.Forms.Keys]::F3)       { Set-GbPalette 2 $true }
        ([System.Windows.Forms.Keys]::F4)       { Set-GbPalette 3 $true }
        ([System.Windows.Forms.Keys]::F5)       { Toggle-Blend }
        ([System.Windows.Forms.Keys]::F6)       { Toggle-IntScale }
        ([System.Windows.Forms.Keys]::F7)       { Toggle-VSync }
        ([System.Windows.Forms.Keys]::F9)       { Save-CurrentState; $e.Handled = $true; $e.SuppressKeyPress = $true }
        ([System.Windows.Forms.Keys]::F10)      { Load-CurrentState; $e.Handled = $true; $e.SuppressKeyPress = $true }
        ([System.Windows.Forms.Keys]::D1)       { Select-StateSlot 1 }
        ([System.Windows.Forms.Keys]::D2)       { Select-StateSlot 2 }
        ([System.Windows.Forms.Keys]::D3)       { Select-StateSlot 3 }
        ([System.Windows.Forms.Keys]::D4)       { Select-StateSlot 4 }
        ([System.Windows.Forms.Keys]::D5)       { Select-StateSlot 5 }
    }
})

$script:form.Add_KeyUp({
    param($s, $e)
    if ($script:keyMap.ContainsKey($e.KeyCode)) {
        $script:emu.SetKey($script:keyMap[$e.KeyCode], $false)
        $e.SuppressKeyPress = $true
        return
    }
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Space) {
        $script:runner.KeyboardTurbo = $false
        $e.SuppressKeyPress = $true
    }
})

# --- Timer de refresc d'eines Dev (~20 Hz nomes quan les finestres son visibles) ---
$script:devTimer = New-Object System.Windows.Forms.Timer
$script:devTimer.Interval = 50
$script:devTimer.Add_Tick({
    if ($script:emu.BreakTriggered -and $script:emu.LastBreakReason -ne $script:lastHandledBreakReason) {
        $script:lastHandledBreakReason = $script:emu.LastBreakReason
        Show-StatusToast $script:emu.LastBreakReason 4
        if ($null -eq $script:cpuForm -or $script:cpuForm.IsDisposed -or -not $script:cpuForm.Visible) { Show-CpuDebugger }
        else { Update-CpuDebuggerView; $script:cpuForm.BringToFront() }
        Update-HexViewer
    }

    if ($null -ne $script:vramForm -and -not $script:vramForm.IsDisposed -and $script:vramForm.Visible) {
        $ppu = $script:emu.GetPpuSnapshot()
        $bSel = $script:cmbVramBank.SelectedIndex
        $bankToShow = if ($bSel -eq 1) { 0 } elseif ($bSel -eq 2) { 1 } else { $ppu.VramBank }
        $cgbPalIdx = $script:cmbCgbPal.SelectedIndex - 1

        $script:emu.RenderVramTiles($script:vramTilesCanvas.Pixels, $script:chkVramBgp.Checked, $bankToShow, $cgbPalIdx)
        $script:vramTilesCanvas.Invalidate()

        [byte]$oScx = 0; [byte]$oScy = 0; [uint16]$oMapBase = 0
        $script:emu.RenderTilemap($script:tilemapCanvas.Pixels, $script:cmbMapSel.SelectedIndex, $script:cmbAddrSel.SelectedIndex, [ref]$oScx, [ref]$oScy, [ref]$oMapBase)
        $script:tilemapCanvas.Scx = $oScx; $script:tilemapCanvas.Scy = $oScy; $script:tilemapCanvas.Invalidate()

        $script:vramPalCanvas.UpdateFromEmulator($script:emu)

        $hwStr   = if ($ppu.CgbMode) { "CGB" } elseif ($script:emu.IsSgbMode) { "SGB" } else { "DMG" }
        $lcdOn   = if (($ppu.Lcdc -band 0x80) -ne 0) { "ON" } else { "OFF" }
        $sprH    = if (($ppu.Lcdc -band 0x04) -ne 0) { "8x16" } else { "8x8" }
        $hdmaStr = if ($ppu.HdmaActive) { "ON" } else { "off" }
        $script:vramRegLabel.Text = (
            "HW:{0} LCDC:${1:X2}({2} {3}) STAT:${4:X2} VBK:{5} HDMA:{6}`r`n" +
            "SCX:${7:X2}({7,3}) SCY:${8:X2}({8,3}) LY:${9:X2}({9,3}) LYC:${10:X2} WX:${11:X2} WY:${12:X2}`r`n" +
            "BGP:${13:X2} OBP0:${14:X2} OBP1:${15:X2}  Mapa actiu:${16:X4}"
        ) -f $hwStr, $ppu.Lcdc, $lcdOn, $sprH, $ppu.Stat, $ppu.VramBank, $hdmaStr, $ppu.Scx, $ppu.Scy, $ppu.Ly, $ppu.Lyc, $ppu.Wx, $ppu.Wy, $ppu.Bgp, $ppu.Obp0, $ppu.Obp1, $oMapBase
    }

    if ($null -ne $script:serialForm -and -not $script:serialForm.IsDisposed -and $script:serialForm.Visible) {
        $total = $script:emu.GetSerialTotalBytes()
        $hexMode = $script:chkSerialHex.Checked
        if ($total -ne $script:lastSerialBytes -or $hexMode -ne $script:lastSerialHexMode) {
            [byte]$oSb = 0; [byte]$oSc = 0
            $txt = $script:emu.GetSerialOutput($hexMode, [ref]$oSb, [ref]$oSc)
            $script:serialBox.Text = $txt
            if ($script:chkSerialAutoScroll.Checked -and $txt.Length -gt 0) {
                $script:serialBox.SelectionStart = $txt.Length; $script:serialBox.ScrollToCaret()
            }
            $script:serialInfoLabel.Text = ("{0} bytes | SB:${1:X2} SC:${2:X2}" -f $total, $oSb, $oSc)
            $script:lastSerialBytes = $total; $script:lastSerialHexMode = $hexMode
        }
    }

    if ($null -ne $script:scopeForm -and -not $script:scopeForm.IsDisposed -and $script:scopeForm.Visible) {
        $script:scopeCanvas.UpdateFromApu($script:emu.Audio)
    }

    if ($null -ne $script:oamForm -and -not $script:oamForm.IsDisposed -and $script:oamForm.Visible) {
        $script:emu.RenderOamSheet($script:oamCanvas.Pixels)
        $script:oamCanvas.Invalidate()
        $script:oamTableBox.Text = $script:emu.GetOamTableText()
    }

    if ($null -ne $script:cpuForm -and -not $script:cpuForm.IsDisposed -and $script:cpuForm.Visible -and -not $script:runner.Paused) {
        Update-CpuDebuggerView
    }

    if ($null -ne $script:hexForm -and -not $script:hexForm.IsDisposed -and $script:hexForm.Visible -and $script:chkHexAuto.Checked) {
        Update-HexViewer
    }
})

# --- Timer lleuger per barra d'estat, auto-desat .sav i canvi de marc SGB ---
$script:uiTimer = New-Object System.Windows.Forms.Timer
$script:uiTimer.Interval = 500
$script:uiTimer.Add_Tick({
    Save-BatteryRam $true

    $sgbVis = $script:emu.IsSgbBorderVisible
    if ($sgbVis -ne $script:lastSgbBorderVisible) {
        Update-SgbWindowLayout $sgbVis
    }

    if ($script:toastUntil -ne [DateTime]::MinValue -and [DateTime]::Now -ge $script:toastUntil) {
        $script:toastUntil = [DateTime]::MinValue
        $script:statusLabel.Text = $script:baseStatusText
    }

    $spd = if ($script:emu.IsDoubleSpeed) { " [2x]" } else { "" }
    $tag = if ($script:emu.BreakTriggered) { " [BREAK]" } elseif ($script:runner.Paused) { " [PAUSA]" } elseif ($script:runner.ActiveTurbo) { " [TURBO]" } else { "" }
    $trc = if ($script:emu.IsTracing) { " [TRACE]" } else { "" }
    $volPct = [int][Math]::Round($script:emu.Audio.UserVolume * 100)
    $pk = $script:audio.RecentPeak
    $script:audio.RecentPeak = 0

    if (-not $script:audio.IsAvailable) { $volStr = "AudioErr(O:$($script:audio.OpenError) P:$($script:audio.PrepareError))" }
    elseif ($script:audio.WriteError -ne 0) { $volStr = "WriteErr:$($script:audio.WriteError)" }
    elseif ($script:emu.Audio.Muted) { $volStr = "MUTE" }
    else { $sig = if ($pk -gt 50) { " [SO]" } else { "" }; $volStr = "Vol $volPct%$sig" }

    $padStr = if ($script:gamepad.Connected) { "  |  Pad$($script:gamepad.ConnectedIndex + 1)" } else { "" }
    $script:fpsLabel.Text = "$($script:runner.CurrentFps) FPS$spd$tag$trc  |  S$($script:stateSlot)  |  $volStr$padStr"
})

$script:form.Add_Shown({
    Update-SgbWindowLayout $false
    if ($script:initialRomPath) { Load-GbRom $script:initialRomPath }
    $script:runner.Start()
    $script:uiTimer.Start()
    $script:devTimer.Start()
})

$script:form.Add_FormClosing({
    $script:isShuttingDown = $true
    $script:devTimer.Stop()
    $script:uiTimer.Stop()
    $script:runner.Stop()
    $script:emu.StopTrace()
    if ($null -ne $script:runner.MusicPipe) { $script:runner.MusicPipe.Dispose() }
    Save-BatteryRam $false
    Save-UserConfig

    foreach ($p in $script:launchedVisualizers) {
        try {
            if ($null -ne $p -and -not $p.HasExited) { $p.CloseMainWindow() | Out-Null }
        }
        catch {}
    }

    foreach ($w in @($script:vramForm, $script:serialForm, $script:scopeForm, $script:cpuForm, $script:hexForm, $script:oamForm, $script:cheatForm)) {
        if ($null -ne $w -and -not $w.IsDisposed) { $w.Close(); $w.Dispose() }
    }
})

$script:form.Add_FormClosed({
    if ($null -ne $script:runner) { $script:runner.Dispose() }
    $script:audio.Dispose()
    $script:canvas.Dispose()
    [GbCgbV9Dev.NativeMethods]::timeEndPeriod(1) | Out-Null
})

[void]$script:form.ShowDialog()