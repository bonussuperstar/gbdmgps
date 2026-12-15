# ==============================================================================
# GameBoyCGB_Dev.ps1 (v9-CGB - GbCgbV9Dev)
# Carregador modular: compila core/*.cs i carrega ui/*.ps1 per dot-sourcing
# Codi creat per Gemini
# ==============================================================================

param(
    [string]$RomPath = ""
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:appDir = if ($PSScriptRoot) { $PSScriptRoot } else { [System.AppDomain]::CurrentDomain.BaseDirectory }
$script:initialRomPath = $RomPath

$coreDir = Join-Path $script:appDir "core"
$uiDir   = Join-Path $script:appDir "ui"

if (-not (Test-Path -LiteralPath $coreDir) -or -not (Test-Path -LiteralPath $uiDir)) {
    [System.Windows.Forms.MessageBox]::Show(
        "No s'han trobat les carpetes 'core' i 'ui' a:`n$($script:appDir)",
        "Error d'estructura", "OK", "Error"
    ) | Out-Null
    return
}

# 1. Compilar tots els fitxers C# de core/ en un sol assemblat en memoria
if (-not ([System.Management.Automation.PSTypeName]'GbCgbV9Dev.Emulator').Type) {
    $refAssemblies = @(
        [System.Windows.Forms.Panel].Assembly.Location
        [System.Windows.Forms.IWin32Window].Assembly.Location
        [System.ComponentModel.Component].Assembly.Location
        [System.Drawing.Bitmap].Assembly.Location
        [System.Drawing.Color].Assembly.Location
        [System.Drawing.Rectangle].Assembly.Location
        [System.Drawing.Font].Assembly.Location
        [System.Drawing.Pen].Assembly.Location
    ) | Where-Object { $_ } | Select-Object -Unique

    $csFiles = @(
        Get-ChildItem -Path $coreDir -Filter "*.cs" |
        Sort-Object Name |
        Select-Object -ExpandProperty FullName
    )

    if ($csFiles.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("No hi ha fitxers .cs dins de core/.", "Error", "OK", "Error") | Out-Null
        return
    }

    try {
        Add-Type -Path $csFiles -ReferencedAssemblies $refAssemblies -ErrorAction Stop
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            "Error compilant el nucli C#:`n$($_.Exception.Message)",
            "Error de compilacio", "OK", "Error"
        ) | Out-Null
        return
    }
}

# 2. Carregar tots els moduls PowerShell dins del mateix ambit ($script:)
$uiFiles = Get-ChildItem -Path $uiDir -Filter "*.ps1" | Sort-Object Name
foreach ($file in $uiFiles) {
    . $file.FullName
}