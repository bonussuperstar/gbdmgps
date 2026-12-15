# ==============================================================================
# Build-SingleFile.ps1
# Empaqueta core/*.cs i ui/*.ps1 en un sol fitxer autonom (compatible amb ps2exe)
# Codi creat per Gemini
# ==============================================================================

param(
    [string]$OutputPath = ""
)

$rootDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$coreDir = Join-Path $rootDir "core"
$uiDir   = Join-Path $rootDir "ui"

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $distDir = Join-Path $rootDir "dist"
    if (-not (Test-Path -LiteralPath $distDir)) { New-Item -ItemType Directory -Path $distDir | Out-Null }
    $OutputPath = Join-Path $distDir "GameBoyCGB_Dev_Standalone.ps1"
}

$csFiles = Get-ChildItem -Path $coreDir -Filter "*.cs" | Sort-Object Name
$uiFiles = Get-ChildItem -Path $uiDir -Filter "*.ps1" | Sort-Object Name

$usings = New-Object System.Collections.Generic.HashSet[string]
$csBodies = New-Object System.Text.StringBuilder

foreach ($f in $csFiles) {
    $lines = [System.IO.File]::ReadAllLines($f.FullName, [System.Text.Encoding]::UTF8)
    [void]$csBodies.AppendLine("// --- Fitxer: $($f.Name) ---")
    foreach ($line in $lines) {
        if ($line -match '^\s*using\s+[A-Za-z0-9_.]+\s*;\s*$') {
            [void]$usings.Add($line.Trim())
        }
        else {
            [void]$csBodies.AppendLine($line)
        }
    }
    [void]$csBodies.AppendLine()
}

$sortedUsings = ($usings | Sort-Object) -join "`r`n"

$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("# ==============================================================================")
[void]$sb.AppendLine("# GameBoyCGB_Dev_Standalone.ps1 (v9-CGB - GbCgbV9Dev)")
[void]$sb.AppendLine("# Generat automaticament per Build-SingleFile.ps1 - Codi creat per Gemini")
[void]$sb.AppendLine("# ==============================================================================")
[void]$sb.AppendLine("")
[void]$sb.AppendLine('param([string]$RomPath = "")')
[void]$sb.AppendLine("")
[void]$sb.AppendLine("Add-Type -AssemblyName System.Windows.Forms")
[void]$sb.AppendLine("Add-Type -AssemblyName System.Drawing")
[void]$sb.AppendLine("")
[void]$sb.AppendLine('$script:appDir = if ($PSScriptRoot) { $PSScriptRoot } else { [System.AppDomain]::CurrentDomain.BaseDirectory }')
[void]$sb.AppendLine('$script:initialRomPath = $RomPath')
[void]$sb.AppendLine("")
[void]$sb.AppendLine("if (-not ([System.Management.Automation.PSTypeName]'GbCgbV9Dev.Emulator').Type) {")
[void]$sb.AppendLine('    $refAssemblies = @(')
[void]$sb.AppendLine('        [System.Windows.Forms.Panel].Assembly.Location')
[void]$sb.AppendLine('        [System.Windows.Forms.IWin32Window].Assembly.Location')
[void]$sb.AppendLine('        [System.ComponentModel.Component].Assembly.Location')
[void]$sb.AppendLine('        [System.Drawing.Bitmap].Assembly.Location')
[void]$sb.AppendLine('        [System.Drawing.Color].Assembly.Location')
[void]$sb.AppendLine('        [System.Drawing.Rectangle].Assembly.Location')
[void]$sb.AppendLine('        [System.Drawing.Font].Assembly.Location')
[void]$sb.AppendLine('        [System.Drawing.Pen].Assembly.Location')
[void]$sb.AppendLine('    ) | Where-Object { $_ } | Select-Object -Unique')
[void]$sb.AppendLine("")
[void]$sb.AppendLine('    $csharpCode = @''')
[void]$sb.AppendLine($sortedUsings)
[void]$sb.AppendLine("")
[void]$sb.Append($csBodies.ToString())
[void]$sb.AppendLine("'@")
[void]$sb.AppendLine('    try { Add-Type -TypeDefinition $csharpCode -Language CSharp -ReferencedAssemblies $refAssemblies -ErrorAction Stop }')
[void]$sb.AppendLine('    catch { [System.Windows.Forms.MessageBox]::Show("Error compilant el nucli C#:`n$($_.Exception.Message)", "Error", "OK", "Error") | Out-Null; return }')
[void]$sb.AppendLine("}")
[void]$sb.AppendLine("")

foreach ($u in $uiFiles) {
    [void]$sb.AppendLine("# --- Modul UI: $($u.Name) ---")
    [void]$sb.AppendLine([System.IO.File]::ReadAllText($u.FullName, [System.Text.Encoding]::UTF8))
    [void]$sb.AppendLine("")
}

$utf8Bom = New-Object System.Text.UTF8Encoding($true)
[System.IO.File]::WriteAllText($OutputPath, $sb.ToString(), $utf8Bom)
Write-Host "Generat correctament: $OutputPath" -ForegroundColor Green