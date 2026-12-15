# ==============================================================================
# ui/04-Dev-Serial.ps1 (v9-CGB - GbCgbV9Dev)
# Consola del Port Serie (0xFF01 SB / 0xFF02 SC) per a tests Blargg i homebrew
# Codi creat per Gemini
# ==============================================================================

function Show-SerialConsole {
    if ($null -eq $script:serialForm -or $script:serialForm.IsDisposed) {
        $sf = New-Object System.Windows.Forms.Form
        $sf.Text = "Dev - Consola Port Serie (0xFF01 SB / 0xFF02 SC)"
        $sf.ClientSize = New-Object System.Drawing.Size(540, 380)
        $sf.MinimumSize = New-Object System.Drawing.Size(420, 240)
        $sf.StartPosition = "Manual"
        $sf.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Left + 40)), ([Math]::Max(20, $script:form.Top + 60)))
        $sf.BackColor = [System.Drawing.Color]::FromArgb(20, 22, 27)
        $sf.ForeColor = [System.Drawing.Color]::Gainsboro

        $topBar = New-Object System.Windows.Forms.Panel
        $topBar.Dock = "Top"
        $topBar.Height = 36
        $topBar.BackColor = [System.Drawing.Color]::FromArgb(32, 35, 43)

        $chkHex   = New-Object System.Windows.Forms.CheckBox; $chkHex.Text   = "Mode HEX";    $chkHex.Location   = New-Object System.Drawing.Point(10, 8);  $chkHex.AutoSize   = $true
        $chkAuto  = New-Object System.Windows.Forms.CheckBox; $chkAuto.Text  = "Auto-scroll"; $chkAuto.Location  = New-Object System.Drawing.Point(105, 8); $chkAuto.AutoSize  = $true; $chkAuto.Checked = $true
        $btnCopy  = New-Object System.Windows.Forms.Button;   $btnCopy.Text  = "Copiar";      $btnCopy.Location  = New-Object System.Drawing.Point(210, 5); $btnCopy.Size      = New-Object System.Drawing.Size(70, 25); $btnCopy.FlatStyle  = "Flat"
        $btnClear = New-Object System.Windows.Forms.Button;   $btnClear.Text = "Netejar";     $btnClear.Location = New-Object System.Drawing.Point(288, 5); $btnClear.Size     = New-Object System.Drawing.Size(72, 25); $btnClear.FlatStyle = "Flat"
        $lblInfo  = New-Object System.Windows.Forms.Label;    $lblInfo.Text  = "0 bytes";     $lblInfo.Location  = New-Object System.Drawing.Point(372, 10); $lblInfo.AutoSize = $true; $lblInfo.ForeColor = [System.Drawing.Color]::FromArgb(150, 165, 180)
        $topBar.Controls.AddRange(@($chkHex, $chkAuto, $btnCopy, $btnClear, $lblInfo))

        $tb = New-Object System.Windows.Forms.TextBox
        $tb.Dock = "Fill"
        $tb.Multiline = $true
        $tb.ReadOnly = $true
        $tb.ScrollBars = "Both"
        $tb.WordWrap = $false
        $tb.Font = New-Object System.Drawing.Font("Consolas", 10)
        $tb.BackColor = [System.Drawing.Color]::FromArgb(14, 16, 20)
        $tb.ForeColor = [System.Drawing.Color]::FromArgb(136, 224, 128)
        $tb.BorderStyle = "None"

        $script:serialForm = $sf
        $script:serialBox = $tb
        $script:serialInfoLabel = $lblInfo
        $script:chkSerialHex = $chkHex
        $script:chkSerialAutoScroll = $chkAuto

        $btnCopy.Add_Click({
            if ($script:serialBox.Text.Length -gt 0) {
                [System.Windows.Forms.Clipboard]::SetText($script:serialBox.Text)
            }
        })
        $btnClear.Add_Click({
            $script:emu.ClearSerialLog()
            $script:lastSerialBytes = -1
            $script:serialBox.Text = ""
        })
        $chkHex.Add_CheckedChanged({ $script:lastSerialBytes = -1 })

        $sf.Controls.Add($tb)
        $sf.Controls.Add($topBar)
        $sf.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    $script:lastSerialBytes = -1
    $script:serialForm.Show()
    $script:serialForm.BringToFront()
}