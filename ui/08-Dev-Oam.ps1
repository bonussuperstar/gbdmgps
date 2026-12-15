# ==============================================================================
# ui/08-Dev-Oam.ps1 (v9-CGB - GbCgbV9Dev)
# Inspector OAM (40 Sprites a 4x en color DMG/CGB + taula d'atributs en directe)
# Codi creat per Gemini
# ==============================================================================

function Show-OamInspector {
    if ($null -eq $script:oamForm -or $script:oamForm.IsDisposed) {
        $bgDark = [System.Drawing.Color]::FromArgb(20, 22, 27)
        $boxBg  = [System.Drawing.Color]::FromArgb(14, 16, 20)
        $monoFont = New-Object System.Drawing.Font("Consolas", 9)

        $of = New-Object System.Windows.Forms.Form
        $of.Text = "Dev - Inspector OAM (40 Sprites - 0xFE00-0xFE9F)"
        $of.ClientSize = New-Object System.Drawing.Size(710, 400)
        $of.FormBorderStyle = "FixedDialog"
        $of.MaximizeBox = $false
        $of.StartPosition = "Manual"
        $of.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Right + 10)), ([Math]::Max(20, $script:form.Top + 40)))
        $of.BackColor = $bgDark
        $of.ForeColor = [System.Drawing.Color]::Gainsboro

        $lblGrid = New-Object System.Windows.Forms.Label; $lblGrid.Text = "Miniatures OAM (#00-#39 - 4x)"; $lblGrid.Location = New-Object System.Drawing.Point(10, 8); $lblGrid.AutoSize = $true; $lblGrid.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)
        $lblTbl  = New-Object System.Windows.Forms.Label; $lblTbl.Text  = "Taula d'atributs OAM en directe"; $lblTbl.Location  = New-Object System.Drawing.Point(278, 8); $lblTbl.AutoSize  = $true; $lblTbl.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)

        $oc = New-Object GbCgbV9Dev.OamCanvas
        $oc.Location = New-Object System.Drawing.Point(10, 28)

        $tbl = New-Object System.Windows.Forms.TextBox
        $tbl.Location = New-Object System.Drawing.Point(278, 28); $tbl.Size = New-Object System.Drawing.Size(422, 320)
        $tbl.Multiline = $true; $tbl.ReadOnly = $true; $tbl.WordWrap = $false; $tbl.ScrollBars = "Vertical"
        $tbl.Font = $monoFont; $tbl.BackColor = $boxBg; $tbl.ForeColor = [System.Drawing.Color]::FromArgb(205, 220, 235)

        $btnHexOam = New-Object System.Windows.Forms.Button
        $btnHexOam.Text = "Obrir OAM a Hex"; $btnHexOam.Location = New-Object System.Drawing.Point(10, 356); $btnHexOam.Size = New-Object System.Drawing.Size(130, 26); $btnHexOam.FlatStyle = "Flat"

        $hovLbl = New-Object System.Windows.Forms.Label
        $hovLbl.Location = New-Object System.Drawing.Point(150, 360); $hovLbl.Size = New-Object System.Drawing.Size(550, 20)
        $hovLbl.Font = $monoFont; $hovLbl.ForeColor = [System.Drawing.Color]::Cyan
        $hovLbl.Text = "Passa el ratoli o fes clic sobre un sprite per inspeccionar-lo."

        $script:oamForm = $of; $script:oamCanvas = $oc; $script:oamTableBox = $tbl; $script:oamHoverLbl = $hovLbl

        $oc.Add_MouseMove({
            param($s, $e)
            $c = [int]([Math]::Floor($e.X / 32)); $r = [int]([Math]::Floor($e.Y / 64))
            if ($c -ge 0 -and $c -lt 8 -and $r -ge 0 -and $r -lt 5) {
                $idx = $r * 8 + $c; $s.HoverIndex = $idx
                $script:oamHoverLbl.Text = $script:emu.GetOamSpriteInfo($idx); $s.Invalidate()
            }
        })
        $oc.Add_MouseClick({
            param($s, $e)
            $c = [int]([Math]::Floor($e.X / 32)); $r = [int]([Math]::Floor($e.Y / 64))
            if ($c -ge 0 -and $c -lt 8 -and $r -ge 0 -and $r -lt 5) {
                $s.SelectedIndex = $r * 8 + $c
                $script:oamHoverLbl.Text = $script:emu.GetOamSpriteInfo($s.SelectedIndex); $s.Invalidate()
            }
        })
        $oc.Add_MouseLeave({ param($s, $e) $s.HoverIndex = -1; $s.Invalidate() })

        $btnHexOam.Add_Click({
            Show-HexEditor
            Set-HexBaseAddress ([uint16]0xFE00)
            $script:hexPokeAddrInput.Text = ('{0:X4}' -f (0xFE00 + $script:oamCanvas.SelectedIndex * 4))
        })

        $of.Controls.AddRange(@($lblGrid, $lblTbl, $oc, $tbl, $btnHexOam, $hovLbl))
        $of.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    $script:oamForm.Show()
    $script:oamForm.BringToFront()
}