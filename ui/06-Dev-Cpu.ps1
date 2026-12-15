# ==============================================================================
# ui/06-Dev-Cpu.ps1 (v9-CGB - GbCgbV9Dev)
# Depurador CPU SM83: Desassemblador + .sym, Step, BP/WP O(1), Trace i estat CGB
# Codi creat per Gemini
# ==============================================================================

function Refresh-BreakpointList {
    if ($null -eq $script:cpuBpList -or $script:cpuBpList.IsDisposed) { return }
    $script:cpuBpList.BeginUpdate()
    $script:cpuBpList.Items.Clear()
    foreach ($a in $script:emu.GetBreakpoints()) { [void]$script:cpuBpList.Items.Add(('BP ${0:X4}' -f $a)) }
    foreach ($a in $script:emu.GetWatchpoints()) { [void]$script:cpuBpList.Items.Add(('WP ${0:X4}' -f $a)) }
    $script:cpuBpList.EndUpdate()
}

function Update-CpuDebuggerView {
    if ($null -eq $script:cpuForm -or $script:cpuForm.IsDisposed -or -not $script:cpuForm.Visible) { return }
    $s = $script:emu.GetCpuSnapshot()

    $fz = if (($s.F -band 0x80) -ne 0) { "Z" } else { "-" }
    $fn = if (($s.F -band 0x40) -ne 0) { "N" } else { "-" }
    $fh = if (($s.F -band 0x20) -ne 0) { "H" } else { "-" }
    $fc = if (($s.F -band 0x10) -ne 0) { "C" } else { "-" }
    $imeStr = if ($s.Ime) { "ON" } else { "OFF" }
    $hltStr = if ($s.Halted) { "YES" } else { "no" }
    $modeStr = if ($s.CgbMode) { if ($s.DoubleSpeed) { "CGB 2x" } else { "CGB 1x" } } else { "DMG 1x" }

    $script:cpuRegsBox.Text = (
        "AF: `${0:X2}{1:X2}   BC: `${2:X2}{3:X2}`r`n" +
        "DE: `${4:X2}{5:X2}   HL: `${6:X2}{7:X2}`r`n" +
        "SP: `${8:X4}   PC: `${9:X4}`r`n" +
        "Flags: [{10}{11}{12}{13}]  IME:{14}  HALT:{15}`r`n" +
        "IE:`${16:X2} IF:`${17:X2}  LY:{18,3} Mode:{19}`r`n" +
        "ROM:{20,3} ERAM:{21,2} VBK:{24} SVBK:{25}`r`n" +
        "HW: {26}   Sym:{23}`r`n" +
        "Cicles: {22}"
    ) -f $s.A, $s.F, $s.B, $s.C, $s.D, $s.E, $s.H, $s.L, $s.SP, $s.PC, $fz, $fn, $fh, $fc, $imeStr, $hltStr, $s.Ie, $s.IfReg, $s.Ly, $s.PpuMode, $s.RomBank, $s.RamBank, $s.TotalCycles, $script:emu.SymbolCount, $s.VramBank, $s.WramBank, $modeStr

    $script:cpuStackBox.Text = $script:emu.GetStackPreview(7)

    if ($script:chkCpuFollowPc.Checked) {
        $script:cpuDisasmBase = $s.PC
        $script:cpuDisasmAddrInput.Text = ('{0:X4}' -f $s.PC)
    }
    $script:cpuDisasmBox.Text = $script:emu.DisassembleRange($script:cpuDisasmBase, 36)

    $script:btnCpuRunPause.Text = if ($script:runner.Paused) { "Run (F5)" } else { "Pausa (F5)" }
    if ($null -ne $script:btnCpuTrace) {
        $script:btnCpuTrace.Text = if ($script:emu.IsTracing) { "Trace ON" } else { "Trace OFF" }
    }

    if ($script:emu.LastBreakReason) {
        $script:cpuBreakLbl.Text = $script:emu.LastBreakReason
        $script:cpuBreakLbl.ForeColor = [System.Drawing.Color]::FromArgb(255, 110, 110)
    }
    elseif ($script:runner.Paused) {
        $script:cpuBreakLbl.Text = "Estat: PAUSAT"
        $script:cpuBreakLbl.ForeColor = [System.Drawing.Color]::Khaki
    }
    else {
        $script:cpuBreakLbl.Text = "Estat: EN EXECUCIO"
        $script:cpuBreakLbl.ForeColor = [System.Drawing.Color]::FromArgb(136, 224, 128)
    }
}

function Invoke-CpuStepInto {
    if (-not $script:emu.RomLoaded) { return }
    $script:runner.Paused = $true
    $script:emu.StepInstruction()
    $script:runner.ForceRepaint()
    Update-CpuDebuggerView
    Update-HexViewer
}

function Invoke-CpuStepOver {
    if (-not $script:emu.RomLoaded) { return }
    $script:runner.Paused = $true
    if ($script:emu.PrepareStepOver()) {
        $script:lastHandledBreakReason = ""
        $script:runner.Paused = $false
    }
    else {
        $script:runner.ForceRepaint()
    }
    Update-CpuDebuggerView
    Update-HexViewer
}

function Invoke-CpuStepScanline {
    if (-not $script:emu.RomLoaded) { return }
    $script:runner.Paused = $true
    $script:emu.StepScanline()
    $script:runner.ForceRepaint()
    Update-CpuDebuggerView
    Update-HexViewer
}

function Invoke-CpuStepFrame {
    if (-not $script:emu.RomLoaded) { return }
    $script:runner.Paused = $true
    $script:emu.StepSingleFrame()
    $script:runner.ForceRepaint()
    Update-CpuDebuggerView
    Update-HexViewer
}

function Load-SymFileDialog {
    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    $ofd.Filter = "Fitxers de simbols (*.sym)|*.sym|Tots els fitxers (*.*)|*.*"
    if ($ofd.ShowDialog() -eq "OK") {
        try {
            $cnt = $script:emu.LoadSymText([System.IO.File]::ReadAllText($ofd.FileName, [System.Text.Encoding]::UTF8))
            Show-StatusToast "Simbols carregats: $cnt" 3
            Update-CpuDebuggerView
            Refresh-CheatUi
        }
        catch {
            Show-StatusToast "Error carregant .sym: $($_.Exception.Message)" 3
        }
    }
}

function Toggle-CpuTraceLogger {
    if ($script:emu.IsTracing) {
        $lines = $script:emu.TraceLinesWritten
        $script:emu.StopTrace()
        if ($null -ne $script:miDevTrace)  { $script:miDevTrace.Checked = $false }
        if ($null -ne $script:btnCpuTrace) { $script:btnCpuTrace.Text = "Trace OFF" }
        Show-StatusToast "Trace aturat ($lines instruccions desades)" 3
        return
    }

    $sfd = New-Object System.Windows.Forms.SaveFileDialog
    $sfd.Filter = "CPU Trace Log (*.trace;*.log)|*.trace;*.log"
    $sfd.FileName = if ($script:currentRomPath) { [System.IO.Path]::GetFileNameWithoutExtension($script:currentRomPath) + ".trace" } else { "cpu.trace" }
    if ($sfd.ShowDialog() -eq "OK") {
        try {
            $script:emu.StartTrace($sfd.FileName)
            if ($null -ne $script:miDevTrace)  { $script:miDevTrace.Checked = $true }
            if ($null -ne $script:btnCpuTrace) { $script:btnCpuTrace.Text = "Trace ON" }
            Show-StatusToast "Trace Logger actiu -> $([System.IO.Path]::GetFileName($sfd.FileName))" 3
        }
        catch {
            Show-StatusToast "Error iniciant Trace: $($_.Exception.Message)" 3
        }
    }
}

function Show-CpuDebugger {
    if ($null -eq $script:cpuForm -or $script:cpuForm.IsDisposed) {
        $bgDark = [System.Drawing.Color]::FromArgb(20, 22, 27)
        $panelDark = [System.Drawing.Color]::FromArgb(30, 33, 41)
        $boxBg = [System.Drawing.Color]::FromArgb(14, 16, 20)
        $monoFont = New-Object System.Drawing.Font("Consolas", 9.5)

        $cf = New-Object System.Windows.Forms.Form
        $cf.Text = "Dev - Depurador CPU Sharp SM83 (DMG/CGB)"
        $cf.ClientSize = New-Object System.Drawing.Size(780, 680)
        $cf.MinimumSize = New-Object System.Drawing.Size(796, 718)
        $cf.KeyPreview = $true
        $cf.StartPosition = "Manual"
        $cf.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Right + 10)), ([Math]::Max(20, $script:form.Top)))
        $cf.BackColor = $bgDark
        $cf.ForeColor = [System.Drawing.Color]::Gainsboro

        # Barra superior d'execucio + Trace Logger
        $topBar = New-Object System.Windows.Forms.Panel
        $topBar.Location = New-Object System.Drawing.Point(10, 8)
        $topBar.Size = New-Object System.Drawing.Size(760, 38)
        $topBar.BackColor = $panelDark
        $topBar.Anchor = "Top, Left, Right"

        $btnRun   = New-Object System.Windows.Forms.Button; $btnRun.Text   = "Pausa (F5)"; $btnRun.Location   = New-Object System.Drawing.Point(8, 6);   $btnRun.Size   = New-Object System.Drawing.Size(92, 26); $btnRun.FlatStyle   = "Flat"
        $btnInto  = New-Object System.Windows.Forms.Button; $btnInto.Text  = "Step (F11)"; $btnInto.Location  = New-Object System.Drawing.Point(106, 6); $btnInto.Size  = New-Object System.Drawing.Size(86, 26); $btnInto.FlatStyle  = "Flat"
        $btnOver  = New-Object System.Windows.Forms.Button; $btnOver.Text  = "Over (F8)";  $btnOver.Location  = New-Object System.Drawing.Point(198, 6); $btnOver.Size  = New-Object System.Drawing.Size(82, 26); $btnOver.FlatStyle  = "Flat"
        $btnLine  = New-Object System.Windows.Forms.Button; $btnLine.Text  = "Scanline";   $btnLine.Location  = New-Object System.Drawing.Point(286, 6); $btnLine.Size  = New-Object System.Drawing.Size(76, 26); $btnLine.FlatStyle  = "Flat"
        $btnFrm   = New-Object System.Windows.Forms.Button; $btnFrm.Text   = "Frame (F7)"; $btnFrm.Location   = New-Object System.Drawing.Point(368, 6); $btnFrm.Size   = New-Object System.Drawing.Size(88, 26); $btnFrm.FlatStyle   = "Flat"
        $btnTrace = New-Object System.Windows.Forms.Button; $btnTrace.Text = if ($script:emu.IsTracing) { "Trace ON" } else { "Trace OFF" }; $btnTrace.Location = New-Object System.Drawing.Point(462, 6); $btnTrace.Size = New-Object System.Drawing.Size(88, 26); $btnTrace.FlatStyle = "Flat"
        $lblBrk   = New-Object System.Windows.Forms.Label;  $lblBrk.Text   = "Estat: ..."; $lblBrk.Location   = New-Object System.Drawing.Point(558, 11); $lblBrk.Size  = New-Object System.Drawing.Size(196, 18); $lblBrk.Font = New-Object System.Drawing.Font("Consolas", 8.5, [System.Drawing.FontStyle]::Bold); $lblBrk.Anchor = "Top, Left, Right"
        $topBar.Controls.AddRange(@($btnRun, $btnInto, $btnOver, $btnLine, $btnFrm, $btnTrace, $lblBrk))

        # Panell esquerre: Desassemblador
        $lblDis = New-Object System.Windows.Forms.Label; $lblDis.Text = "Desassemblador (>: PC  *: Breakpoint  ; .sym)"; $lblDis.Location = New-Object System.Drawing.Point(10, 54); $lblDis.AutoSize = $true; $lblDis.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)
        $chkFollow = New-Object System.Windows.Forms.CheckBox; $chkFollow.Text = "Seguir PC"; $chkFollow.Location = New-Object System.Drawing.Point(335, 52); $chkFollow.AutoSize = $true; $chkFollow.Checked = $true; $chkFollow.Anchor = "Top, Right"

        $txtDisAddr = New-Object System.Windows.Forms.TextBox; $txtDisAddr.Location = New-Object System.Drawing.Point(10, 76); $txtDisAddr.Size = New-Object System.Drawing.Size(110, 24); $txtDisAddr.Font = $monoFont; $txtDisAddr.Text = "0100"; $txtDisAddr.BackColor = $boxBg; $txtDisAddr.ForeColor = [System.Drawing.Color]::White
        $btnGoDis = New-Object System.Windows.Forms.Button; $btnGoDis.Text = "Anar"; $btnGoDis.Location = New-Object System.Drawing.Point(126, 75); $btnGoDis.Size = New-Object System.Drawing.Size(56, 26); $btnGoDis.FlatStyle = "Flat"
        $btnGoPc  = New-Object System.Windows.Forms.Button; $btnGoPc.Text  = "PC";   $btnGoPc.Location  = New-Object System.Drawing.Point(188, 75); $btnGoPc.Size  = New-Object System.Drawing.Size(44, 26); $btnGoPc.FlatStyle  = "Flat"
        $btnSym   = New-Object System.Windows.Forms.Button; $btnSym.Text   = ".sym"; $btnSym.Location   = New-Object System.Drawing.Point(238, 75); $btnSym.Size   = New-Object System.Drawing.Size(54, 26); $btnSym.FlatStyle   = "Flat"

        $disBox = New-Object System.Windows.Forms.TextBox
        $disBox.Location = New-Object System.Drawing.Point(10, 108)
        $disBox.Size = New-Object System.Drawing.Size(420, 560)
        $disBox.Anchor = "Top, Bottom, Left, Right"
        $disBox.Multiline = $true; $disBox.ReadOnly = $true; $disBox.WordWrap = $false; $disBox.ScrollBars = "Vertical"
        $disBox.Font = $monoFont; $disBox.BackColor = $boxBg; $disBox.ForeColor = [System.Drawing.Color]::FromArgb(215, 225, 235)

        # Panell dret: Registres + Pila + Breakpoints/Watchpoints
        $lblRegs = New-Object System.Windows.Forms.Label; $lblRegs.Text = "Registres, Flags i Bancs CGB"; $lblRegs.Location = New-Object System.Drawing.Point(442, 54); $lblRegs.AutoSize = $true; $lblRegs.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112); $lblRegs.Anchor = "Top, Right"
        $regsBox = New-Object System.Windows.Forms.TextBox
        $regsBox.Location = New-Object System.Drawing.Point(442, 76); $regsBox.Size = New-Object System.Drawing.Size(328, 190); $regsBox.Anchor = "Top, Right"
        $regsBox.Multiline = $true; $regsBox.ReadOnly = $true; $regsBox.WordWrap = $false
        $regsBox.Font = $monoFont; $regsBox.BackColor = $boxBg; $regsBox.ForeColor = [System.Drawing.Color]::FromArgb(136, 224, 128)

        $lblStack = New-Object System.Windows.Forms.Label; $lblStack.Text = "Pila (SP)"; $lblStack.Location = New-Object System.Drawing.Point(442, 272); $lblStack.AutoSize = $true; $lblStack.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112); $lblStack.Anchor = "Top, Right"
        $stackBox = New-Object System.Windows.Forms.TextBox
        $stackBox.Location = New-Object System.Drawing.Point(442, 294); $stackBox.Size = New-Object System.Drawing.Size(328, 148); $stackBox.Anchor = "Top, Right"
        $stackBox.Multiline = $true; $stackBox.ReadOnly = $true; $stackBox.WordWrap = $false
        $stackBox.Font = $monoFont; $stackBox.BackColor = $boxBg; $stackBox.ForeColor = [System.Drawing.Color]::FromArgb(180, 210, 240)

        $lblBp = New-Object System.Windows.Forms.Label; $lblBp.Text = "Breakpoints (PC) i Watchpoints (Write)"; $lblBp.Location = New-Object System.Drawing.Point(442, 450); $lblBp.AutoSize = $true; $lblBp.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112); $lblBp.Anchor = "Top, Right"
        $txtBpAddr = New-Object System.Windows.Forms.TextBox; $txtBpAddr.Location = New-Object System.Drawing.Point(442, 472); $txtBpAddr.Size = New-Object System.Drawing.Size(68, 24); $txtBpAddr.Font = $monoFont; $txtBpAddr.Text = "0100"; $txtBpAddr.BackColor = $boxBg; $txtBpAddr.ForeColor = [System.Drawing.Color]::White; $txtBpAddr.Anchor = "Top, Right"
        $btnAddBp  = New-Object System.Windows.Forms.Button;  $btnAddBp.Text  = "+BP";     $btnAddBp.Location  = New-Object System.Drawing.Point(516, 471); $btnAddBp.Size  = New-Object System.Drawing.Size(48, 26); $btnAddBp.FlatStyle  = "Flat"; $btnAddBp.Anchor  = "Top, Right"
        $btnAddWp  = New-Object System.Windows.Forms.Button;  $btnAddWp.Text  = "+WP";     $btnAddWp.Location  = New-Object System.Drawing.Point(568, 471); $btnAddWp.Size  = New-Object System.Drawing.Size(48, 26); $btnAddWp.FlatStyle  = "Flat"; $btnAddWp.Anchor  = "Top, Right"
        $btnDelBp  = New-Object System.Windows.Forms.Button;  $btnDelBp.Text  = "Treure";  $btnDelBp.Location  = New-Object System.Drawing.Point(622, 471); $btnDelBp.Size  = New-Object System.Drawing.Size(68, 26); $btnDelBp.FlatStyle  = "Flat"; $btnDelBp.Anchor  = "Top, Right"
        $btnClrBp  = New-Object System.Windows.Forms.Button;  $btnClrBp.Text  = "Netejar"; $btnClrBp.Location  = New-Object System.Drawing.Point(694, 471); $btnClrBp.Size  = New-Object System.Drawing.Size(76, 26); $btnClrBp.FlatStyle  = "Flat"; $btnClrBp.Anchor  = "Top, Right"

        $bpList = New-Object System.Windows.Forms.ListBox
        $bpList.Location = New-Object System.Drawing.Point(442, 502); $bpList.Size = New-Object System.Drawing.Size(328, 166); $bpList.Anchor = "Top, Bottom, Right"
        $bpList.Font = $monoFont; $bpList.BackColor = $boxBg; $bpList.ForeColor = [System.Drawing.Color]::Khaki

        $script:cpuForm = $cf; $script:cpuDisasmBox = $disBox; $script:cpuRegsBox = $regsBox; $script:cpuStackBox = $stackBox
        $script:cpuBpList = $bpList; $script:cpuAddrInput = $txtBpAddr; $script:cpuDisasmAddrInput = $txtDisAddr
        $script:chkCpuFollowPc = $chkFollow; $script:cpuBreakLbl = $lblBrk; $script:btnCpuRunPause = $btnRun; $script:btnCpuTrace = $btnTrace

        $btnRun.Add_Click({ Toggle-PauseExecution })
        $btnInto.Add_Click({ Invoke-CpuStepInto })
        $btnOver.Add_Click({ Invoke-CpuStepOver })
        $btnLine.Add_Click({ Invoke-CpuStepScanline })
        $btnFrm.Add_Click({ Invoke-CpuStepFrame })
        $btnTrace.Add_Click({ Toggle-CpuTraceLogger })
        $btnSym.Add_Click({ Load-SymFileDialog })

        $btnGoDis.Add_Click({
            [uint16]$a = 0
            if (Parse-HexUInt16 $script:cpuDisasmAddrInput.Text ([ref]$a)) {
                $script:chkCpuFollowPc.Checked = $false
                $script:cpuDisasmBase = $a
                Update-CpuDebuggerView
            }
        })
        $btnGoPc.Add_Click({ $script:chkCpuFollowPc.Checked = $true; Update-CpuDebuggerView })

        $btnAddBp.Add_Click({
            [uint16]$a = 0
            if (Parse-HexUInt16 $script:cpuAddrInput.Text ([ref]$a)) { $script:emu.AddBreakpoint($a); Refresh-BreakpointList; Update-CpuDebuggerView }
        })
        $btnAddWp.Add_Click({
            [uint16]$a = 0
            if (Parse-HexUInt16 $script:cpuAddrInput.Text ([ref]$a)) { $script:emu.AddWatchpoint($a); Refresh-BreakpointList }
        })
        $btnDelBp.Add_Click({
            $sel = $script:cpuBpList.SelectedItem
            if ($null -ne $sel) {
                $str = [string]$sel; [uint16]$a = 0
                if (Parse-HexUInt16 ($str.Substring(3)) ([ref]$a)) {
                    if ($str.StartsWith("BP")) { $script:emu.RemoveBreakpoint($a) }
                    elseif ($str.StartsWith("WP")) { $script:emu.RemoveWatchpoint($a) }
                    Refresh-BreakpointList; Update-CpuDebuggerView
                }
            }
        })
        $btnClrBp.Add_Click({ $script:emu.ClearBreakpoints(); $script:emu.ClearWatchpoints(); Refresh-BreakpointList; Update-CpuDebuggerView })

        $cf.Add_KeyDown({
            param($s, $e)
            switch ($e.KeyCode) {
                ([System.Windows.Forms.Keys]::F5)  { Toggle-PauseExecution; $e.Handled = $true }
                ([System.Windows.Forms.Keys]::F7)  { Invoke-CpuStepFrame;   $e.Handled = $true }
                ([System.Windows.Forms.Keys]::F8)  { Invoke-CpuStepOver;    $e.Handled = $true }
                ([System.Windows.Forms.Keys]::F11) { Invoke-CpuStepInto;    $e.Handled = $true }
            }
        })

        $cf.Controls.AddRange(@($topBar, $lblDis, $chkFollow, $txtDisAddr, $btnGoDis, $btnGoPc, $btnSym, $disBox, $lblRegs, $regsBox, $lblStack, $stackBox, $lblBp, $txtBpAddr, $btnAddBp, $btnAddWp, $btnDelBp, $btnClrBp, $bpList))
        $cf.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    Refresh-BreakpointList
    $script:cpuForm.Show()
    $script:cpuForm.BringToFront()
    Update-CpuDebuggerView
}