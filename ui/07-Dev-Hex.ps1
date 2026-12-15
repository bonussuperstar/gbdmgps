# ==============================================================================
# ui/07-Dev-Hex.ps1 (v9-CGB - GbCgbV9Dev)
# Visor i Editor Hexadecimal de 64 KB (Poke + Watchpoints + simbols .sym)
# Codi creat per Gemini
# ==============================================================================

function Update-HexViewer {
    if ($null -eq $script:hexForm -or $script:hexForm.IsDisposed -or -not $script:hexForm.Visible) { return }
    $script:hexDumpBox.Text = $script:emu.GetHexDump($script:hexBaseAddr, 16)
}

function Set-HexBaseAddress([uint16]$addr) {
    $script:hexBaseAddr = [uint16]($addr -band 0xFFF0)
    if ($null -ne $script:hexAddrInput -and -not $script:hexAddrInput.IsDisposed) {
        $script:hexAddrInput.Text = ('{0:X4}' -f $script:hexBaseAddr)
    }
    Update-HexViewer
}

function Show-HexEditor {
    if ($null -eq $script:hexForm -or $script:hexForm.IsDisposed) {
        $bgDark = [System.Drawing.Color]::FromArgb(20, 22, 27)
        $panelDark = [System.Drawing.Color]::FromArgb(30, 33, 41)
        $boxBg = [System.Drawing.Color]::FromArgb(14, 16, 20)
        $monoFont = New-Object System.Drawing.Font("Consolas", 9.5)

        $hf = New-Object System.Windows.Forms.Form
        $hf.Text = "Dev - Visor i Editor Hexadecimal de Memoria (64 KB)"
        $hf.ClientSize = New-Object System.Drawing.Size(700, 410)
        $hf.FormBorderStyle = "FixedDialog"
        $hf.MaximizeBox = $false
        $hf.StartPosition = "Manual"
        $hf.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Left + 60)), ([Math]::Max(20, $script:form.Top + 120)))
        $hf.BackColor = $bgDark
        $hf.ForeColor = [System.Drawing.Color]::Gainsboro

        # Fila 1: Salts rapids per regio (incloent WRAMX $D000 per a bancs CGB)
        $bar1 = New-Object System.Windows.Forms.Panel; $bar1.Location = New-Object System.Drawing.Point(10, 8); $bar1.Size = New-Object System.Drawing.Size(680, 34); $bar1.BackColor = $panelDark
        $regions = @(
            @{ Name = "ROM0";  Addr = [uint16]0x0000 }, @{ Name = "ROMN";  Addr = [uint16]0x4000 },
            @{ Name = "VRAM";  Addr = [uint16]0x8000 }, @{ Name = "ERAM";  Addr = [uint16]0xA000 },
            @{ Name = "WRAM0"; Addr = [uint16]0xC000 }, @{ Name = "WRAMX"; Addr = [uint16]0xD000 },
            @{ Name = "OAM";   Addr = [uint16]0xFE00 }, @{ Name = "I/O";   Addr = [uint16]0xFF00 },
            @{ Name = "HRAM";  Addr = [uint16]0xFF80 }
        )
        $x = 6
        foreach ($r in $regions) {
            $b = New-Object System.Windows.Forms.Button
            $b.Text = $r.Name; $b.Tag = $r.Addr
            $b.Location = New-Object System.Drawing.Point($x, 5); $b.Size = New-Object System.Drawing.Size(70, 24); $b.FlatStyle = "Flat"
            $b.Add_Click({ param($s, $e) Set-HexBaseAddress ([uint16]$s.Tag) })
            $bar1.Controls.Add($b)
            $x += 74
        }

        # Fila 2: Adreca/Simbol i paginacio
        $bar2 = New-Object System.Windows.Forms.Panel; $bar2.Location = New-Object System.Drawing.Point(10, 46); $bar2.Size = New-Object System.Drawing.Size(680, 34); $bar2.BackColor = $panelDark
        $lblAddr = New-Object System.Windows.Forms.Label; $lblAddr.Text = "Adreca/Sym:"; $lblAddr.Location = New-Object System.Drawing.Point(8, 9); $lblAddr.AutoSize = $true
        $txtAddr = New-Object System.Windows.Forms.TextBox; $txtAddr.Location = New-Object System.Drawing.Point(92, 6); $txtAddr.Size = New-Object System.Drawing.Size(96, 22); $txtAddr.Font = $monoFont; $txtAddr.Text = "C000"; $txtAddr.BackColor = $boxBg; $txtAddr.ForeColor = [System.Drawing.Color]::White
        $btnGo   = New-Object System.Windows.Forms.Button; $btnGo.Text   = "Anar";   $btnGo.Location   = New-Object System.Drawing.Point(194, 5); $btnGo.Size   = New-Object System.Drawing.Size(56, 24); $btnGo.FlatStyle   = "Flat"
        $btnPrev = New-Object System.Windows.Forms.Button; $btnPrev.Text = "-256 B"; $btnPrev.Location = New-Object System.Drawing.Point(258, 5); $btnPrev.Size = New-Object System.Drawing.Size(66, 24); $btnPrev.FlatStyle = "Flat"
        $btnNext = New-Object System.Windows.Forms.Button; $btnNext.Text = "+256 B"; $btnNext.Location = New-Object System.Drawing.Point(330, 5); $btnNext.Size = New-Object System.Drawing.Size(66, 24); $btnNext.FlatStyle = "Flat"
        $chkAuto = New-Object System.Windows.Forms.CheckBox; $chkAuto.Text = "Auto-refresc (20 Hz)"; $chkAuto.Location = New-Object System.Drawing.Point(412, 8); $chkAuto.AutoSize = $true; $chkAuto.Checked = $true
        $bar2.Controls.AddRange(@($lblAddr, $txtAddr, $btnGo, $btnPrev, $btnNext, $chkAuto))

        # Bolcat Hexadecimal
        $dumpBox = New-Object System.Windows.Forms.TextBox
        $dumpBox.Location = New-Object System.Drawing.Point(10, 86); $dumpBox.Size = New-Object System.Drawing.Size(680, 266)
        $dumpBox.Multiline = $true; $dumpBox.ReadOnly = $true; $dumpBox.WordWrap = $false
        $dumpBox.Font = $monoFont; $dumpBox.BackColor = $boxBg; $dumpBox.ForeColor = [System.Drawing.Color]::FromArgb(205, 220, 235)

        # Fila 3: Poke + Watchpoint
        $bar3 = New-Object System.Windows.Forms.Panel; $bar3.Location = New-Object System.Drawing.Point(10, 358); $bar3.Size = New-Object System.Drawing.Size(680, 42); $bar3.BackColor = $panelDark
        $lblPA = New-Object System.Windows.Forms.Label; $lblPA.Text = "Poke ($/Sym):"; $lblPA.Location = New-Object System.Drawing.Point(8, 12); $lblPA.AutoSize = $true
        $txtPA = New-Object System.Windows.Forms.TextBox; $txtPA.Location = New-Object System.Drawing.Point(102, 9); $txtPA.Size = New-Object System.Drawing.Size(76, 22); $txtPA.Font = $monoFont; $txtPA.Text = "C000"; $txtPA.BackColor = $boxBg; $txtPA.ForeColor = [System.Drawing.Color]::White
        $lblPV = New-Object System.Windows.Forms.Label; $lblPV.Text = "Val ($):"; $lblPV.Location = New-Object System.Drawing.Point(184, 12); $lblPV.AutoSize = $true
        $txtPV = New-Object System.Windows.Forms.TextBox; $txtPV.Location = New-Object System.Drawing.Point(242, 9); $txtPV.Size = New-Object System.Drawing.Size(42, 22); $txtPV.Font = $monoFont; $txtPV.Text = "00"; $txtPV.BackColor = $boxBg; $txtPV.ForeColor = [System.Drawing.Color]::White
        $btnPoke = New-Object System.Windows.Forms.Button; $btnPoke.Text = "Escriure (Poke)"; $btnPoke.Location = New-Object System.Drawing.Point(292, 8); $btnPoke.Size = New-Object System.Drawing.Size(112, 25); $btnPoke.FlatStyle = "Flat"
        $btnWp   = New-Object System.Windows.Forms.Button; $btnWp.Text   = "+Watchpoint";     $btnWp.Location   = New-Object System.Drawing.Point(410, 8); $btnWp.Size   = New-Object System.Drawing.Size(96, 25);  $btnWp.FlatStyle   = "Flat"
        $lblSt   = New-Object System.Windows.Forms.Label;  $lblSt.Text   = "";                $lblSt.Location   = New-Object System.Drawing.Point(514, 12); $lblSt.Size  = New-Object System.Drawing.Size(160, 18); $lblSt.ForeColor = [System.Drawing.Color]::Cyan
        $bar3.Controls.AddRange(@($lblPA, $txtPA, $lblPV, $txtPV, $btnPoke, $btnWp, $lblSt))

        $script:hexForm = $hf; $script:hexDumpBox = $dumpBox; $script:hexAddrInput = $txtAddr
        $script:hexPokeAddrInput = $txtPA; $script:hexPokeValInput = $txtPV; $script:chkHexAuto = $chkAuto; $script:hexStatusLbl = $lblSt

        $btnGo.Add_Click({ [uint16]$a = 0; if (Parse-HexUInt16 $script:hexAddrInput.Text ([ref]$a)) { Set-HexBaseAddress $a } })
        $btnPrev.Add_Click({ Set-HexBaseAddress ([uint16][Math]::Max(0, ([int]$script:hexBaseAddr) - 256)) })
        $btnNext.Add_Click({ Set-HexBaseAddress ([uint16][Math]::Min(0xFF00, ([int]$script:hexBaseAddr) + 256)) })
        $btnPoke.Add_Click({
            [uint16]$a = 0; [byte]$v = 0
            if (-not (Parse-HexUInt16 $script:hexPokeAddrInput.Text ([ref]$a)) -or -not (Parse-HexByte $script:hexPokeValInput.Text ([ref]$v))) {
                $script:hexStatusLbl.Text = "Hex/Sym no valid"; return
            }
            if ($script:emu.PokeByte($a, $v)) { $script:hexStatusLbl.Text = ('OK: ${0:X4} = ${1:X2}' -f $a, $v); Update-HexViewer }
            else { $script:hexStatusLbl.Text = "Adreca nomes lectura" }
        })
        $btnWp.Add_Click({
            [uint16]$a = 0
            if (Parse-HexUInt16 $script:hexPokeAddrInput.Text ([ref]$a)) {
                $script:emu.AddWatchpoint($a); Refresh-BreakpointList; $script:hexStatusLbl.Text = ('WP afegit: ${0:X4}' -f $a)
            }
        })

        $hf.Controls.AddRange(@($bar1, $bar2, $dumpBox, $bar3))
        $hf.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    $script:hexForm.Show()
    $script:hexForm.BringToFront()
    Update-HexViewer
}