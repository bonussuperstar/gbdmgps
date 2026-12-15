# ==============================================================================
# ui/09-Dev-Cheats.ps1 (v9-CGB - GbCgbV9Dev)
# Cercador iteratiu de RAM, congelacio de valors (Freeze) i fitxers .cht
# Codi creat per Gemini
# ==============================================================================

function Refresh-CheatUi {
    if ($null -eq $script:cheatForm -or $script:cheatForm.IsDisposed) { return }
    $cnt = $script:emu.GetRamSearchCount()
    $script:cheatCountLbl.Text = "Resultats: $cnt (max 150)"

    $script:cheatResList.BeginUpdate()
    $script:cheatResList.Items.Clear()
    foreach ($line in $script:emu.GetRamSearchResults(150)) { [void]$script:cheatResList.Items.Add($line) }
    $script:cheatResList.EndUpdate()

    $script:cheatActiveList.BeginUpdate()
    $script:cheatActiveList.Items.Clear()
    foreach ($line in $script:emu.GetCheatsDisplay()) { [void]$script:cheatActiveList.Items.Add($line) }
    $script:cheatActiveList.EndUpdate()
}

function Show-CheatSearcher {
    if ($null -eq $script:cheatForm -or $script:cheatForm.IsDisposed) {
        $bgDark = [System.Drawing.Color]::FromArgb(20, 22, 27)
        $panelDark = [System.Drawing.Color]::FromArgb(30, 33, 41)
        $boxBg = [System.Drawing.Color]::FromArgb(14, 16, 20)
        $monoFont = New-Object System.Drawing.Font("Consolas", 9)

        $chf = New-Object System.Windows.Forms.Form
        $chf.Text = "Dev - Cercador de RAM i Cheats (Congelar Valors)"
        $chf.ClientSize = New-Object System.Drawing.Size(760, 490)
        $chf.FormBorderStyle = "FixedDialog"
        $chf.MaximizeBox = $false
        $chf.StartPosition = "Manual"
        $chf.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Left + 40)), ([Math]::Max(20, $script:form.Top + 80)))
        $chf.BackColor = $bgDark
        $chf.ForeColor = [System.Drawing.Color]::Gainsboro

        $topP = New-Object System.Windows.Forms.Panel; $topP.Location = New-Object System.Drawing.Point(10, 8); $topP.Size = New-Object System.Drawing.Size(740, 72); $topP.BackColor = $panelDark
        $lblV = New-Object System.Windows.Forms.Label; $lblV.Text = "Valor:"; $lblV.Location = New-Object System.Drawing.Point(8, 11); $lblV.AutoSize = $true
        $txtV = New-Object System.Windows.Forms.TextBox; $txtV.Location = New-Object System.Drawing.Point(54, 8); $txtV.Size = New-Object System.Drawing.Size(60, 22); $txtV.Font = $monoFont; $txtV.Text = "3"; $txtV.BackColor = $boxBg; $txtV.ForeColor = [System.Drawing.Color]::White
        $chkH = New-Object System.Windows.Forms.CheckBox; $chkH.Text = "Hex"; $chkH.Location = New-Object System.Drawing.Point(122, 10); $chkH.AutoSize = $true
        $chkE = New-Object System.Windows.Forms.CheckBox; $chkE.Text = "Incloure ERAM"; $chkE.Location = New-Object System.Drawing.Point(176, 10); $chkE.AutoSize = $true

        $btnNewVal = New-Object System.Windows.Forms.Button; $btnNewVal.Text = "Nou (Exacte)";     $btnNewVal.Location = New-Object System.Drawing.Point(296, 7); $btnNewVal.Size = New-Object System.Drawing.Size(100, 25); $btnNewVal.FlatStyle = "Flat"
        $btnNewUnk = New-Object System.Windows.Forms.Button; $btnNewUnk.Text = "Nou (Desconegut)"; $btnNewUnk.Location = New-Object System.Drawing.Point(402, 7); $btnNewUnk.Size = New-Object System.Drawing.Size(124, 25); $btnNewUnk.FlatStyle = "Flat"
        $lblCnt    = New-Object System.Windows.Forms.Label;  $lblCnt.Text    = "Resultats: 0";     $lblCnt.Location    = New-Object System.Drawing.Point(536, 12); $lblCnt.AutoSize = $true; $lblCnt.ForeColor = [System.Drawing.Color]::Cyan

        $btnFltEq  = New-Object System.Windows.Forms.Button; $btnFltEq.Text  = "Filtrar Exacte"; $btnFltEq.Location  = New-Object System.Drawing.Point(8, 40);   $btnFltEq.Size  = New-Object System.Drawing.Size(112, 25); $btnFltEq.FlatStyle  = "Flat"
        $btnFltChg = New-Object System.Windows.Forms.Button; $btnFltChg.Text = "Ha canviat";     $btnFltChg.Location = New-Object System.Drawing.Point(126, 40); $btnFltChg.Size = New-Object System.Drawing.Size(96, 25);  $btnFltChg.FlatStyle = "Flat"
        $btnFltSam = New-Object System.Windows.Forms.Button; $btnFltSam.Text = "Sense canvis";   $btnFltSam.Location = New-Object System.Drawing.Point(228, 40); $btnFltSam.Size = New-Object System.Drawing.Size(102, 25); $btnFltSam.FlatStyle = "Flat"
        $btnFltInc = New-Object System.Windows.Forms.Button; $btnFltInc.Text = "Ha augmentat";   $btnFltInc.Location = New-Object System.Drawing.Point(336, 40); $btnFltInc.Size = New-Object System.Drawing.Size(106, 25); $btnFltInc.FlatStyle = "Flat"
        $btnFltDec = New-Object System.Windows.Forms.Button; $btnFltDec.Text = "Ha disminuit";   $btnFltDec.Location = New-Object System.Drawing.Point(448, 40); $btnFltDec.Size = New-Object System.Drawing.Size(106, 25); $btnFltDec.FlatStyle = "Flat"
        $btnRefr   = New-Object System.Windows.Forms.Button; $btnRefr.Text   = "Refrescar";      $btnRefr.Location   = New-Object System.Drawing.Point(640, 40); $btnRefr.Size   = New-Object System.Drawing.Size(92, 25);  $btnRefr.FlatStyle   = "Flat"
        $topP.Controls.AddRange(@($lblV, $txtV, $chkH, $chkE, $btnNewVal, $btnNewUnk, $lblCnt, $btnFltEq, $btnFltChg, $btnFltSam, $btnFltInc, $btnFltDec, $btnRefr))

        $lblRes = New-Object System.Windows.Forms.Label; $lblRes.Text = "Adreces trobades (doble clic -> carregar a Cheat)"; $lblRes.Location = New-Object System.Drawing.Point(10, 88); $lblRes.AutoSize = $true; $lblRes.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)
        $resList = New-Object System.Windows.Forms.ListBox; $resList.Location = New-Object System.Drawing.Point(10, 108); $resList.Size = New-Object System.Drawing.Size(390, 332); $resList.Font = $monoFont; $resList.BackColor = $boxBg; $resList.ForeColor = [System.Drawing.Color]::FromArgb(205, 220, 235)
        $btnResWp  = New-Object System.Windows.Forms.Button; $btnResWp.Text  = "+Watchpoint"; $btnResWp.Location  = New-Object System.Drawing.Point(10, 448);  $btnResWp.Size  = New-Object System.Drawing.Size(104, 26); $btnResWp.FlatStyle  = "Flat"
        $btnResHex = New-Object System.Windows.Forms.Button; $btnResHex.Text = "Veure a Hex"; $btnResHex.Location = New-Object System.Drawing.Point(120, 448); $btnResHex.Size = New-Object System.Drawing.Size(100, 26); $btnResHex.FlatStyle = "Flat"

        $lblCht = New-Object System.Windows.Forms.Label; $lblCht.Text = "Cheats actius (congelats cada fotograma)"; $lblCht.Location = New-Object System.Drawing.Point(412, 88); $lblCht.AutoSize = $true; $lblCht.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)
        $txtFA = New-Object System.Windows.Forms.TextBox; $txtFA.Location = New-Object System.Drawing.Point(412, 108); $txtFA.Size = New-Object System.Drawing.Size(64, 22);  $txtFA.Font = $monoFont; $txtFA.Text = "C000"; $txtFA.BackColor = $boxBg; $txtFA.ForeColor = [System.Drawing.Color]::White
        $txtFV = New-Object System.Windows.Forms.TextBox; $txtFV.Location = New-Object System.Drawing.Point(482, 108); $txtFV.Size = New-Object System.Drawing.Size(42, 22);  $txtFV.Font = $monoFont; $txtFV.Text = "09";   $txtFV.BackColor = $boxBg; $txtFV.ForeColor = [System.Drawing.Color]::White
        $txtFN = New-Object System.Windows.Forms.TextBox; $txtFN.Location = New-Object System.Drawing.Point(530, 108); $txtFN.Size = New-Object System.Drawing.Size(128, 22); $txtFN.Font = $monoFont; $txtFN.Text = "Vides"; $txtFN.BackColor = $boxBg; $txtFN.ForeColor = [System.Drawing.Color]::White
        $btnAddC = New-Object System.Windows.Forms.Button; $btnAddC.Text = "Congelar"; $btnAddC.Location = New-Object System.Drawing.Point(664, 107); $btnAddC.Size = New-Object System.Drawing.Size(86, 24); $btnAddC.FlatStyle = "Flat"

        $actList = New-Object System.Windows.Forms.ListBox; $actList.Location = New-Object System.Drawing.Point(412, 138); $actList.Size = New-Object System.Drawing.Size(338, 302); $actList.Font = $monoFont; $actList.BackColor = $boxBg; $actList.ForeColor = [System.Drawing.Color]::Khaki
        $btnTogC = New-Object System.Windows.Forms.Button; $btnTogC.Text = "ON/OFF";        $btnTogC.Location = New-Object System.Drawing.Point(412, 448); $btnTogC.Size = New-Object System.Drawing.Size(68, 26); $btnTogC.FlatStyle = "Flat"
        $btnDelC = New-Object System.Windows.Forms.Button; $btnDelC.Text = "Treure";        $btnDelC.Location = New-Object System.Drawing.Point(484, 448); $btnDelC.Size = New-Object System.Drawing.Size(66, 26); $btnDelC.FlatStyle = "Flat"
        $btnSavC = New-Object System.Windows.Forms.Button; $btnSavC.Text = "Desar .cht";    $btnSavC.Location = New-Object System.Drawing.Point(564, 448); $btnSavC.Size = New-Object System.Drawing.Size(88, 26); $btnSavC.FlatStyle = "Flat"
        $btnLodC = New-Object System.Windows.Forms.Button; $btnLodC.Text = "Carregar .cht"; $btnLodC.Location = New-Object System.Drawing.Point(656, 448); $btnLodC.Size = New-Object System.Drawing.Size(94, 26); $btnLodC.FlatStyle = "Flat"

        $script:cheatForm = $chf; $script:cheatValInput = $txtV; $script:chkCheatHex = $chkH; $script:chkCheatEram = $chkE
        $script:cheatResList = $resList; $script:cheatCountLbl = $lblCnt
        $script:cheatFreezeAddr = $txtFA; $script:cheatFreezeVal = $txtFV; $script:cheatFreezeName = $txtFN; $script:cheatActiveList = $actList

        $btnNewVal.Add_Click({
            [byte]$v = 0
            if (Parse-SearchByte $script:cheatValInput.Text $script:chkCheatHex.Checked ([ref]$v)) {
                [void]$script:emu.RamSearchNew($script:chkCheatEram.Checked, $true, $v); Refresh-CheatUi
            }
        })
        $btnNewUnk.Add_Click({ [void]$script:emu.RamSearchNew($script:chkCheatEram.Checked, $false, [byte]0); Refresh-CheatUi })
        $btnFltEq.Add_Click({
            [byte]$v = 0
            if (Parse-SearchByte $script:cheatValInput.Text $script:chkCheatHex.Checked ([ref]$v)) {
                [void]$script:emu.RamSearchFilter(0, $v); Refresh-CheatUi
            }
        })
        $btnFltChg.Add_Click({ [void]$script:emu.RamSearchFilter(1, [byte]0); Refresh-CheatUi })
        $btnFltSam.Add_Click({ [void]$script:emu.RamSearchFilter(2, [byte]0); Refresh-CheatUi })
        $btnFltInc.Add_Click({ [void]$script:emu.RamSearchFilter(3, [byte]0); Refresh-CheatUi })
        $btnFltDec.Add_Click({ [void]$script:emu.RamSearchFilter(4, [byte]0); Refresh-CheatUi })
        $btnRefr.Add_Click({ Refresh-CheatUi })

        $resList.Add_DoubleClick({
            $sel = $script:cheatResList.SelectedItem
            if ($null -ne $sel) {
                $addrStr = ([string]$sel).Substring(1, 4)
                $script:cheatFreezeAddr.Text = $addrStr
                [uint16]$a = 0
                if (Parse-HexUInt16 $addrStr ([ref]$a)) { $script:cheatFreezeVal.Text = ('{0:X2}' -f $script:emu.PeekByte($a)) }
            }
        })
        $btnResWp.Add_Click({
            $sel = $script:cheatResList.SelectedItem
            if ($null -ne $sel) {
                [uint16]$a = 0
                if (Parse-HexUInt16 (([string]$sel).Substring(1, 4)) ([ref]$a)) {
                    $script:emu.AddWatchpoint($a); Refresh-BreakpointList
                    Show-StatusToast ('Watchpoint afegit: ${0:X4}' -f $a) 2
                }
            }
        })
        $btnResHex.Add_Click({
            $sel = $script:cheatResList.SelectedItem
            if ($null -ne $sel) {
                [uint16]$a = 0
                if (Parse-HexUInt16 (([string]$sel).Substring(1, 4)) ([ref]$a)) {
                    Show-HexEditor; Set-HexBaseAddress $a; $script:hexPokeAddrInput.Text = ('{0:X4}' -f $a)
                }
            }
        })

        $btnAddC.Add_Click({
            [uint16]$a = 0; [byte]$v = 0
            if ((Parse-HexUInt16 $script:cheatFreezeAddr.Text ([ref]$a)) -and (Parse-HexByte $script:cheatFreezeVal.Text ([ref]$v))) {
                $script:emu.AddCheat($a, $v, $script:cheatFreezeName.Text); Refresh-CheatUi
            }
        })
        $btnTogC.Add_Click({ if ($script:cheatActiveList.SelectedIndex -ge 0) { $script:emu.ToggleCheat($script:cheatActiveList.SelectedIndex); Refresh-CheatUi } })
        $btnDelC.Add_Click({ if ($script:cheatActiveList.SelectedIndex -ge 0) { $script:emu.RemoveCheat($script:cheatActiveList.SelectedIndex); Refresh-CheatUi } })
        $btnSavC.Add_Click({
            if (-not $script:currentRomPath) { return }
            $p = [System.IO.Path]::ChangeExtension($script:currentRomPath, ".cht")
            [System.IO.File]::WriteAllLines($p, $script:emu.ExportCheatsLines(), [System.Text.Encoding]::UTF8)
            Show-StatusToast "Cheats desats (.cht)" 2
        })
        $btnLodC.Add_Click({
            if (-not $script:currentRomPath) { return }
            $p = [System.IO.Path]::ChangeExtension($script:currentRomPath, ".cht")
            if (Test-Path -LiteralPath $p) {
                $script:emu.ImportCheatsLines([System.IO.File]::ReadAllLines($p, [System.Text.Encoding]::UTF8))
                Refresh-CheatUi; Show-StatusToast "Cheats carregats (.cht)" 2
            }
            else { Show-StatusToast "No existeix cap fitxer .cht per a aquesta ROM" 2 }
        })

        $chf.Controls.AddRange(@($topP, $lblRes, $resList, $btnResWp, $btnResHex, $lblCht, $txtFA, $txtFV, $txtFN, $btnAddC, $actList, $btnTogC, $btnDelC, $btnSavC, $btnLodC))
        $chf.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    Refresh-CheatUi
    $script:cheatForm.Show()
    $script:cheatForm.BringToFront()
}