# ==============================================================================
# ui/01-Config.ps1 (v9-CGB - GbCgbV9Dev)
# Inicialitzacio del nucli, paletes DMG, estat global i persistencia JSON
# Codi creat per Gemini
# ==============================================================================

# --- Inicialitzacio DPI i rellotge ---
try { [GbCgbV9Dev.NativeMethods]::SetProcessDPIAware() | Out-Null } catch {}
[System.Windows.Forms.Application]::EnableVisualStyles()
[GbCgbV9Dev.NativeMethods]::timeBeginPeriod(1) | Out-Null

$script:configPath = Join-Path $script:appDir "GameBoyDMG_config.json"

# --- Paletes DMG (RGB 24-bit positius) ---
$script:palettes = @(
    @{ Name = "DMG Verd Classic"; Colors = @(0xE0F8D0, 0x88C070, 0x346856, 0x081820) },
    @{ Name = "Game Boy Pocket";  Colors = @(0xE0E0E0, 0xA8A8A8, 0x545454, 0x101010) },
    @{ Name = "LCD BGB";          Colors = @(0x9BBC0F, 0x8BAC0F, 0x306230, 0x0F380F) },
    @{ Name = "Blanc i Negre";    Colors = @(0xFFFFFF, 0xAAAAAA, 0x555555, 0x000000) }
)

# --- Instancies del nucli C# ---
$script:audio   = New-Object GbCgbV9Dev.WaveOutPlayer
$script:gamepad = New-Object GbCgbV9Dev.XInputReader
$script:emu     = New-Object GbCgbV9Dev.Emulator($script:audio)
$script:canvas  = New-Object GbCgbV9Dev.GbCanvas
$script:runner  = New-Object GbCgbV9Dev.EmulatorRunner($script:emu, $script:canvas, $script:audio, $script:gamepad)

# --- Estat general ---
$script:currentRomPath = ""
$script:stateSlot = 1
$script:paletteIndex = 0
$script:recentRoms = @()
$script:mRecent = $null
$script:baseStatusText = "Arrossega una ROM .gb/.gbc/.zip o ves a Arxiu -> Obrir ROM"
$script:toastUntil = [DateTime]::MinValue
$script:isShuttingDown = $false
$script:lastHandledBreakReason = ""
$script:lastSgbBorderVisible = $false

# --- Referencies a les 7 finestres Dev ---
$script:vramForm = $null
$script:vramTilesCanvas = $null
$script:tilemapCanvas = $null
$script:vramPalCanvas = $null
$script:vramRegLabel = $null
$script:vramHoverLabel = $null
$script:chkVramBgp = $null
$script:cmbMapSel = $null
$script:cmbAddrSel = $null
$script:cmbVramBank = $null
$script:cmbCgbPal = $null
$script:chkDevBg = $null
$script:chkDevWin = $null
$script:chkDevObj = $null

$script:serialForm = $null
$script:serialBox = $null
$script:serialInfoLabel = $null
$script:chkSerialHex = $null
$script:chkSerialAutoScroll = $null
$script:lastSerialBytes = -1
$script:lastSerialHexMode = $false

$script:scopeForm = $null
$script:scopeCanvas = $null
$script:chkScopeCh1 = $null
$script:chkScopeCh2 = $null
$script:chkScopeCh3 = $null
$script:chkScopeCh4 = $null

$script:cpuForm = $null
$script:cpuDisasmBox = $null
$script:cpuRegsBox = $null
$script:cpuStackBox = $null
$script:cpuBpList = $null
$script:cpuAddrInput = $null
$script:cpuDisasmAddrInput = $null
$script:chkCpuFollowPc = $null
$script:cpuBreakLbl = $null
$script:btnCpuRunPause = $null
$script:btnCpuTrace = $null
$script:cpuDisasmBase = [uint16]0x0100

$script:hexForm = $null
$script:hexDumpBox = $null
$script:hexAddrInput = $null
$script:hexPokeAddrInput = $null
$script:hexPokeValInput = $null
$script:chkHexAuto = $null
$script:hexStatusLbl = $null
$script:hexBaseAddr = [uint16]0xC000

$script:oamForm = $null
$script:oamCanvas = $null
$script:oamTableBox = $null
$script:oamHoverLbl = $null

$script:cheatForm = $null
$script:cheatValInput = $null
$script:chkCheatHex = $null
$script:chkCheatEram = $null
$script:cheatResList = $null
$script:cheatCountLbl = $null
$script:cheatFreezeAddr = $null
$script:cheatFreezeVal = $null
$script:cheatFreezeName = $null
$script:cheatActiveList = $null

function Save-UserConfig {
    try {
        $cfg = [ordered]@{
            PaletteIndex       = $script:paletteIndex
            Volume             = [Math]::Round([double]$script:emu.Audio.UserVolume, 2)
            Muted              = [bool]$script:emu.Audio.Muted
            FrameBlend         = [bool]$script:runner.FrameBlend
            IntegerScale       = [bool]$script:canvas.IntegerScale
            VSync              = [bool]$script:runner.VSync
            SwapAB             = [bool]$script:gamepad.SwapAB
            CgbColorCorrection = [bool]$script:emu.CgbColorCorrection
            PreferDmgForHybrid = [bool]$script:emu.PreferDmgForHybrid
            ShowSgbBorder      = [bool]$script:emu.ShowSgbBorder
            UseSgbPalettes     = [bool]$script:emu.UseSgbPalettes
            RecentRoms         = @($script:recentRoms)
        }
        $json = $cfg | ConvertTo-Json -Depth 3
        [System.IO.File]::WriteAllText($script:configPath, $json, [System.Text.Encoding]::UTF8)
    }
    catch {}
}

function Load-UserConfig {
    if (-not (Test-Path -LiteralPath $script:configPath)) { return }
    try {
        $raw = [System.IO.File]::ReadAllText($script:configPath, [System.Text.Encoding]::UTF8)
        $cfg = $raw | ConvertFrom-Json
        if ($null -eq $cfg) { return }

        if ($null -ne $cfg.PaletteIndex) {
            $idx = [int]$cfg.PaletteIndex
            if ($idx -ge 0 -and $idx -lt $script:palettes.Count) { $script:paletteIndex = $idx }
        }
        if ($null -ne $cfg.Volume) {
            $v = [Math]::Max(0.0, [Math]::Min(1.0, [double]$cfg.Volume))
            $script:emu.Audio.UserVolume = [float]$v
        }
        if ($null -ne $cfg.Muted)              { $script:emu.Audio.Muted        = [bool]$cfg.Muted }
        if ($null -ne $cfg.FrameBlend)         { $script:runner.FrameBlend      = [bool]$cfg.FrameBlend }
        if ($null -ne $cfg.IntegerScale)       { $script:canvas.IntegerScale    = [bool]$cfg.IntegerScale }
        if ($null -ne $cfg.VSync)              { $script:runner.VSync           = [bool]$cfg.VSync }
        if ($null -ne $cfg.SwapAB)             { $script:gamepad.SwapAB         = [bool]$cfg.SwapAB }
        if ($null -ne $cfg.CgbColorCorrection) { $script:emu.SetCgbColorCorrection([bool]$cfg.CgbColorCorrection) }
        if ($null -ne $cfg.PreferDmgForHybrid) { $script:emu.PreferDmgForHybrid = [bool]$cfg.PreferDmgForHybrid }
        if ($null -ne $cfg.ShowSgbBorder)      { $script:emu.ShowSgbBorder      = [bool]$cfg.ShowSgbBorder }
        if ($null -ne $cfg.UseSgbPalettes)     { $script:emu.UseSgbPalettes     = [bool]$cfg.UseSgbPalettes }

        if ($null -ne $cfg.RecentRoms) {
            $list = New-Object System.Collections.Generic.List[string]
            foreach ($r in @($cfg.RecentRoms)) {
                if ($list.Count -ge 4) { break }
                $s = [string]$r
                if (-not [string]::IsNullOrWhiteSpace($s)) {
                    $dup = $false
                    foreach ($ex in $list) {
                        if ($ex.Equals($s, [System.StringComparison]::OrdinalIgnoreCase)) { $dup = $true; break }
                    }
                    if (-not $dup) { $list.Add($s) }
                }
            }
            $script:recentRoms = @($list.ToArray())
        }
    }
    catch {}
}