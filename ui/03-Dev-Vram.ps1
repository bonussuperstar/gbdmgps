# ==============================================================================
# ui/03-Dev-Vram.ps1 (v9-CGB - GbCgbV9Dev)
# Visor VRAM (Banc 0/1), Tilemaps a color, Capes PPU i Paletes CRAM CGB
# Codi creat per Gemini
# ==============================================================================

function Show-VramViewer {
    if ($null -eq $script:vramForm -or $script:vramForm.IsDisposed) {
        $bgDark = [System.Drawing.Color]::FromArgb(24, 26, 32)
        $monoFont = New-Object System.Drawing.Font("Consolas", 9)

        $vf = New-Object System.Windows.Forms.Form
        $vf.Text = "Dev - Visor VRAM, Tilemaps i Paletes CGB"
        $vf.ClientSize = New-Object System.Drawing.Size(808, 704)
        $vf.FormBorderStyle = "FixedDialog"
        $vf.MaximizeBox = $false
        $vf.StartPosition = "Manual"
        $vf.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Right + 10)), ([Math]::Max(20, $script:form.Top)))
        $vf.BackColor = $bgDark
        $vf.ForeColor = [System.Drawing.Color]::Gainsboro

        # Barra superior: capes PPU i selectors DMG/CGB
        $topPanel = New-Object System.Windows.Forms.Panel
        $topPanel.Location = New-Object System.Drawing.Point(10, 8)
        $topPanel.Size = New-Object System.Drawing.Size(788, 64)
        $topPanel.BackColor = [System.Drawing.Color]::FromArgb(32, 35, 43)

        $lblLayers = New-Object System.Windows.Forms.Label; $lblLayers.Text = "Capes PPU:"; $lblLayers.Location = New-Object System.Drawing.Point(8, 10); $lblLayers.AutoSize = $true
        $chkBg   = New-Object System.Windows.Forms.CheckBox; $chkBg.Text   = "Background";       $chkBg.Location   = New-Object System.Drawing.Point(86, 8);  $chkBg.AutoSize   = $true; $chkBg.Checked   = $script:emu.LayerBg
        $chkWin  = New-Object System.Windows.Forms.CheckBox; $chkWin.Text  = "Window";           $chkWin.Location  = New-Object System.Drawing.Point(180, 8); $chkWin.AutoSize  = $true; $chkWin.Checked  = $script:emu.LayerWin
        $chkObj  = New-Object System.Windows.Forms.CheckBox; $chkObj.Text  = "Sprites (OBJ)";    $chkObj.Location  = New-Object System.Drawing.Point(254, 8); $chkObj.AutoSize  = $true; $chkObj.Checked  = $script:emu.LayerObj
        $chkBgp  = New-Object System.Windows.Forms.CheckBox; $chkBgp.Text  = "Paleta BGP (DMG)"; $chkBgp.Location  = New-Object System.Drawing.Point(368, 8); $chkBgp.AutoSize  = $true; $chkBgp.Checked  = $false
        $chkVp   = New-Object System.Windows.Forms.CheckBox; $chkVp.Text   = "Viewport SCX/SCY"; $chkVp.Location   = New-Object System.Drawing.Point(515, 8); $chkVp.AutoSize   = $true; $chkVp.Checked   = $true
        $chkGrid = New-Object System.Windows.Forms.CheckBox; $chkGrid.Text = "Graella";          $chkGrid.Location = New-Object System.Drawing.Point(665, 8); $chkGrid.AutoSize = $true; $chkGrid.Checked = $true

        $chkBg.Add_Click({ param($s, $e) $script:emu.LayerBg = $s.Checked; Sync-PpuLayerChecks })
        $chkWin.Add_Click({ param($s, $e) $script:emu.LayerWin = $s.Checked; Sync-PpuLayerChecks })
        $chkObj.Add_Click({ param($s, $e) $script:emu.LayerObj = $s.Checked; Sync-PpuLayerChecks })

        $lblMap = New-Object System.Windows.Forms.Label; $lblMap.Text = "Mapa:"; $lblMap.Location = New-Object System.Drawing.Point(8, 37); $lblMap.AutoSize = $true
        $cmbMap = New-Object System.Windows.Forms.ComboBox; $cmbMap.DropDownStyle = "DropDownList"; $cmbMap.Location = New-Object System.Drawing.Point(50, 34); $cmbMap.Size = New-Object System.Drawing.Size(120, 24)
        $cmbMap.Items.AddRange(@("Auto (LCDC)", "Mapa 0x9800", "Mapa 0x9C00")); $cmbMap.SelectedIndex = 0

        $lblAddr = New-Object System.Windows.Forms.Label; $lblAddr.Text = "Tiles:"; $lblAddr.Location = New-Object System.Drawing.Point(178, 37); $lblAddr.AutoSize = $true
        $cmbAddr = New-Object System.Windows.Forms.ComboBox; $cmbAddr.DropDownStyle = "DropDownList"; $cmbAddr.Location = New-Object System.Drawing.Point(220, 34); $cmbAddr.Size = New-Object System.Drawing.Size(136, 24)
        $cmbAddr.Items.AddRange(@("Auto (LCDC b4)", "0x8000 (Unsigned)", "0x8800 (Signed)")); $cmbAddr.SelectedIndex = 0

        $lblBank = New-Object System.Windows.Forms.Label; $lblBank.Text = "Banc VRAM:"; $lblBank.Location = New-Object System.Drawing.Point(364, 37); $lblBank.AutoSize = $true
        $cmbBank = New-Object System.Windows.Forms.ComboBox; $cmbBank.DropDownStyle = "DropDownList"; $cmbBank.Location = New-Object System.Drawing.Point(440, 34); $cmbBank.Size = New-Object System.Drawing.Size(102, 24)
        $cmbBank.Items.AddRange(@("Auto (VBK)", "Banc 0", "Banc 1")); $cmbBank.SelectedIndex = 0

        $lblPal = New-Object System.Windows.Forms.Label; $lblPal.Text = "Pal CGB:"; $lblPal.Location = New-Object System.Drawing.Point(550, 37); $lblPal.AutoSize = $true
        $cmbPal = New-Object System.Windows.Forms.ComboBox; $cmbPal.DropDownStyle = "DropDownList"; $cmbPal.Location = New-Object System.Drawing.Point(612, 34); $cmbPal.Size = New-Object System.Drawing.Size(166, 24)
        $cmbPal.Items.AddRange(@("Neutre / DMG", "BG Pal 0", "BG Pal 1", "BG Pal 2", "BG Pal 3", "BG Pal 4", "BG Pal 5", "BG Pal 6", "BG Pal 7"))
        $cmbPal.SelectedIndex = 0

        $topPanel.Controls.AddRange(@($lblLayers, $chkBg, $chkWin, $chkObj, $chkBgp, $chkVp, $chkGrid, $lblMap, $cmbMap, $lblAddr, $cmbAddr, $lblBank, $cmbBank, $lblPal, $cmbPal))

        # Titols dels panells
        $lblTilesTitle = New-Object System.Windows.Forms.Label; $lblTilesTitle.Text = "VRAM Tiles (0x8000-0x97FF - 384 tiles 2x)"; $lblTilesTitle.Location = New-Object System.Drawing.Point(10, 78); $lblTilesTitle.AutoSize = $true; $lblTilesTitle.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)
        $lblMapTitle   = New-Object System.Windows.Forms.Label; $lblMapTitle.Text   = "Tilemap 256x256 (2x - vermell = pantalla 160x144)"; $lblMapTitle.Location = New-Object System.Drawing.Point(284, 78); $lblMapTitle.AutoSize = $true; $lblMapTitle.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)

        # Canvases C# natius
        $tilesC = New-Object GbCgbV9Dev.VramTilesCanvas; $tilesC.Location = New-Object System.Drawing.Point(10, 98);  $tilesC.ShowGrid = $chkGrid.Checked
        $mapC   = New-Object GbCgbV9Dev.TilemapCanvas;   $mapC.Location   = New-Object System.Drawing.Point(284, 98); $mapC.ShowViewport = $chkVp.Checked; $mapC.ShowGrid = $chkGrid.Checked

        # Panell de les 16 paletes CRAM CGB sota els tiles
        $lblCramTitle = New-Object System.Windows.Forms.Label; $lblCramTitle.Text = "Paletes CGB CRAM (BG 0-7 / OBJ 0-7)"; $lblCramTitle.Location = New-Object System.Drawing.Point(10, 488); $lblCramTitle.AutoSize = $true; $lblCramTitle.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)
        $palC = New-Object GbCgbV9Dev.CgbPaletteCanvas; $palC.Location = New-Object System.Drawing.Point(10, 506)

        # Registres PPU sota el Tilemap (3 linies amples de 512 px)
        $regLbl = New-Object System.Windows.Forms.Label
        $regLbl.Location = New-Object System.Drawing.Point(284, 616)
        $regLbl.Size = New-Object System.Drawing.Size(512, 56)
        $regLbl.Font = $monoFont
        $regLbl.ForeColor = [System.Drawing.Color]::FromArgb(200, 215, 225)
        $regLbl.BackColor = [System.Drawing.Color]::FromArgb(30, 33, 40)
        $regLbl.Padding = New-Object System.Windows.Forms.Padding(6, 4, 6, 4)
        $regLbl.Text = "Registres PPU..."

        # Barra inferior d'inspeccio en passar el ratoli
        $hoverLbl = New-Object System.Windows.Forms.Label
        $hoverLbl.Location = New-Object System.Drawing.Point(10, 678)
        $hoverLbl.Size = New-Object System.Drawing.Size(788, 20)
        $hoverLbl.Font = $monoFont
        $hoverLbl.ForeColor = [System.Drawing.Color]::Cyan
        $hoverLbl.Text = "Passa el ratoli sobre un tile o el tilemap per inspeccionar adreces."

        # Desa referencies a ambit $script: abans de connectar esdeveniments
        $script:vramForm = $vf
        $script:vramTilesCanvas = $tilesC
        $script:tilemapCanvas = $mapC
        $script:vramPalCanvas = $palC
        $script:vramRegLabel = $regLbl
        $script:vramHoverLabel = $hoverLbl
        $script:chkVramBgp = $chkBgp
        $script:cmbMapSel = $cmbMap
        $script:cmbAddrSel = $cmbAddr
        $script:cmbVramBank = $cmbBank
        $script:cmbCgbPal = $cmbPal
        $script:chkDevBg = $chkBg
        $script:chkDevWin = $chkWin
        $script:chkDevObj = $chkObj

        $chkVp.Add_CheckedChanged({
            param($s, $e)
            $script:tilemapCanvas.ShowViewport = $s.Checked
            $script:tilemapCanvas.Invalidate()
        })
        $chkGrid.Add_CheckedChanged({
            param($s, $e)
            $script:vramTilesCanvas.ShowGrid = $s.Checked; $script:vramTilesCanvas.Invalidate()
            $script:tilemapCanvas.ShowGrid = $s.Checked; $script:tilemapCanvas.Invalidate()
        })

        $tilesC.Add_MouseMove({
            param($s, $e)
            $tx = [int]([Math]::Floor($e.X / 16))
            $ty = [int]([Math]::Floor($e.Y / 16))
            if ($tx -ge 0 -and $tx -lt 16 -and $ty -ge 0 -and $ty -lt 24) {
                $s.HoverTileX = $tx; $s.HoverTileY = $ty
                $idx = $ty * 16 + $tx
                $addr = 0x8000 + ($idx * 16)
                $blk = [int]([Math]::Floor($idx / 128))
                $idInBlk = $idx % 128
                $bSel = $script:cmbVramBank.SelectedIndex
                $bShown = if (-not $script:emu.IsCgbMode) { 0 } elseif ($bSel -eq 1) { 0 } elseif ($bSel -eq 2) { 1 } else { $script:emu.GetPpuSnapshot().VramBank }
                $script:vramHoverLabel.Text = ('VRAM B{5} Tile #{0:D3} (Bloc {1} ID=${2:X2})  Adreca=${3:X4}..${4:X4}' -f $idx, $blk, $idInBlk, $addr, ($addr + 15), $bShown)
                $s.Invalidate()
            }
        })
        $tilesC.Add_MouseLeave({ param($s, $e) $s.HoverTileX = -1; $s.HoverTileY = -1; $s.Invalidate() })

        $mapC.Add_MouseMove({
            param($s, $e)
            $tx = [int]([Math]::Floor($e.X / 16))
            $ty = [int]([Math]::Floor($e.Y / 16))
            if ($tx -ge 0 -and $tx -lt 32 -and $ty -ge 0 -and $ty -lt 32) {
                $s.HoverTileX = $tx; $s.HoverTileY = $ty
                $script:vramHoverLabel.Text = $script:emu.GetTilemapHoverInfo($tx, $ty, $script:cmbMapSel.SelectedIndex, $script:cmbAddrSel.SelectedIndex)
                $s.Invalidate()
            }
        })
        $mapC.Add_MouseLeave({ param($s, $e) $s.HoverTileX = -1; $s.HoverTileY = -1; $s.Invalidate() })

        $vf.Controls.AddRange(@($topPanel, $lblTilesTitle, $lblMapTitle, $tilesC, $mapC, $lblCramTitle, $palC, $regLbl, $hoverLbl))
        $vf.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    Sync-PpuLayerChecks
    $script:vramForm.Show()
    $script:vramForm.BringToFront()
}