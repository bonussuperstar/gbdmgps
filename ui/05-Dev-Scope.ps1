# ==============================================================================
# ui/05-Dev-Scope.ps1 (v9-CGB - GbCgbV9Dev)
# Oscil·loscopi APU de 4 canals en temps real + visor de Wave RAM (0xFF30-0xFF3F)
# Codi creat per Gemini
# ==============================================================================

function Show-ApuScope {
    if ($null -eq $script:scopeForm -or $script:scopeForm.IsDisposed) {
        $af = New-Object System.Windows.Forms.Form
        $af.Text = "Dev - Oscil·loscopi APU (4 Canals + Wave RAM)"
        $af.ClientSize = New-Object System.Drawing.Size(700, 480)
        $af.MinimumSize = New-Object System.Drawing.Size(540, 380)
        $af.StartPosition = "Manual"
        $af.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Left + 80)), ([Math]::Max(20, $script:form.Top + 100)))
        $af.BackColor = [System.Drawing.Color]::FromArgb(18, 20, 24)
        $af.ForeColor = [System.Drawing.Color]::Gainsboro

        $topBar = New-Object System.Windows.Forms.Panel
        $topBar.Dock = "Top"
        $topBar.Height = 34
        $topBar.BackColor = [System.Drawing.Color]::FromArgb(30, 33, 41)

        $c1  = New-Object System.Windows.Forms.CheckBox; $c1.Text  = "CH1 Pulse+Sw";    $c1.Location  = New-Object System.Drawing.Point(10, 7);  $c1.AutoSize  = $true; $c1.Checked  = $script:emu.Audio.EnableCh1
        $c2  = New-Object System.Windows.Forms.CheckBox; $c2.Text  = "CH2 Pulse";       $c2.Location  = New-Object System.Drawing.Point(130, 7); $c2.AutoSize  = $true; $c2.Checked  = $script:emu.Audio.EnableCh2
        $c3  = New-Object System.Windows.Forms.CheckBox; $c3.Text  = "CH3 Wave";        $c3.Location  = New-Object System.Drawing.Point(225, 7); $c3.AutoSize  = $true; $c3.Checked  = $script:emu.Audio.EnableCh3
        $c4  = New-Object System.Windows.Forms.CheckBox; $c4.Text  = "CH4 Noise";       $c4.Location  = New-Object System.Drawing.Point(315, 7); $c4.AutoSize  = $true; $c4.Checked  = $script:emu.Audio.EnableCh4
        $cTr = New-Object System.Windows.Forms.CheckBox; $cTr.Text = "Trigger estable"; $cTr.Location = New-Object System.Drawing.Point(420, 7); $cTr.AutoSize = $true; $cTr.Checked = $true

        $sc = New-Object GbCgbV9Dev.ApuScopeCanvas

        $script:scopeForm = $af
        $script:scopeCanvas = $sc
        $script:chkScopeCh1 = $c1
        $script:chkScopeCh2 = $c2
        $script:chkScopeCh3 = $c3
        $script:chkScopeCh4 = $c4

        $c1.Add_Click({ param($s, $e) $script:emu.Audio.EnableCh1 = $s.Checked; Sync-ApuChannelChecks })
        $c2.Add_Click({ param($s, $e) $script:emu.Audio.EnableCh2 = $s.Checked; Sync-ApuChannelChecks })
        $c3.Add_Click({ param($s, $e) $script:emu.Audio.EnableCh3 = $s.Checked; Sync-ApuChannelChecks })
        $c4.Add_Click({ param($s, $e) $script:emu.Audio.EnableCh4 = $s.Checked; Sync-ApuChannelChecks })
        $cTr.Add_CheckedChanged({ param($s, $e) $script:scopeCanvas.StabilizeTrigger = $s.Checked })

        $topBar.Controls.AddRange(@($c1, $c2, $c3, $c4, $cTr))
        $af.Controls.Add($sc)
        $af.Controls.Add($topBar)
        $af.Add_FormClosing({
            param($s, $e)
            if (-not $script:isShuttingDown) {
                $e.Cancel = $true
                $s.Hide()
                $script:emu.Audio.ScopeCaptureEnabled = $false
            }
        })
    }

    Sync-ApuChannelChecks
    $script:emu.Audio.ScopeCaptureEnabled = $true
    $script:scopeForm.Show()
    $script:scopeForm.BringToFront()
}