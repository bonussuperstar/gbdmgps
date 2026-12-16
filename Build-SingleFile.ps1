# ==============================================================================
# Build-SingleFile.ps1
# Empaqueta GameBoyCGB_Dev (core\*.cs + ui\*.ps1) en un únic script i compila .exe
# ==============================================================================

param(
    [switch]$SkipExe
)

$ErrorActionPreference = "Stop"
$rootDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$distDir = Join-Path $rootDir "dist"
New-Item -ItemType Directory -Force -Path $distDir | Out-Null

$outPs1 = Join-Path $distDir "GameBoyCGB_Dev_Single.ps1"
$outExe = Join-Path $distDir "GameBoyCGB_Dev.exe"

# 1. Recull tot el codi C# de core\*.cs
$csFiles = Get-ChildItem -Path (Join-Path $rootDir "core") -Filter "*.cs" | Sort-Object Name
if ($csFiles.Count -eq 0) {
    throw "No s'han trobat fitxers .cs dins de core\"
}

$csMerged = New-Object System.Text.StringBuilder
foreach ($f in $csFiles) {
    [void]$csMerged.AppendLine("// --- $($f.Name) ---")
    [void]$csMerged.AppendLine([System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8))
    [void]$csMerged.AppendLine()
}

# 2. Recull els mòduls UI en ordre numèric (01-Config.ps1, 02-RomAndSaves.ps1, ..., 10-MainForm.ps1)
$uiFiles = Get-ChildItem -Path (Join-Path $rootDir "ui") -Filter "*.ps1" | Sort-Object Name
$uiMerged = New-Object System.Text.StringBuilder
foreach ($f in $uiFiles) {
    [void]$uiMerged.AppendLine("# --- ui\$($f.Name) ---")
    [void]$uiMerged.AppendLine([System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8))
    [void]$uiMerged.AppendLine()
}

# 3. Llegeix el punt d'entrada i substitueix les càrregues externes de core\ i ui\
$mainPath = Join-Path $rootDir "GameBoyCGB_Dev.ps1"
$mainText = [System.IO.File]::ReadAllText($mainPath, [System.Text.Encoding]::UTF8)

# Elimina línies que carreguen fitxers de core\ o ui\ dinàmicament
$mainLines = $mainText -split "\r?\n" | Where-Object {
    $_ -notmatch '(\\core\\|/core/|\\ui\\|/ui/|Get-ChildItem.*core|Get-ChildItem.*ui|Add-Type\s+-TypeDefinition\s+\$cs)'
}
$cleanMain = ($mainLines -join "`r`n")

# Assegura compatibilitat de rutes externes (com visualizers\) dins d'un .exe PS2EXE
$cleanMain = $cleanMain.Replace(
    '$PSScriptRoot',
    '([System.AppDomain]::CurrentDomain.BaseDirectory.TrimEnd("\"))'
)

# 4. Construeix el fitxer únic
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("# ==============================================================================")
[void]$sb.AppendLine("# GameBoyCGB_Dev_Single.ps1 - Generat automàticament per Build-SingleFile.ps1")
[void]$sb.AppendLine("# ==============================================================================")
[void]$sb.AppendLine("Add-Type -AssemblyName System.Windows.Forms")
[void]$sb.AppendLine("Add-Type -AssemblyName System.Drawing")
[void]$sb.AppendLine("Add-Type -AssemblyName System.Core")
[void]$sb.AppendLine("Add-Type -AssemblyName System.IO.Compression.FileSystem")
[void]$sb.AppendLine()
[void]$sb.AppendLine('$script:mergedCSharpCore = @''')
[void]$sb.AppendLine($csMerged.ToString())
[void]$sb.AppendLine('''@')
[void]$sb.AppendLine('Add-Type -TypeDefinition $script:mergedCSharpCore -Language CSharp -ReferencedAssemblies @("System.dll", "System.Core.dll", "System.Drawing.dll", "System.Windows.Forms.dll")')
[void]$sb.AppendLine()
[void]$sb.AppendLine($uiMerged.ToString())
[void]$sb.AppendLine("# --- GameBoyCGB_Dev.ps1 ---")
[void]$sb.AppendLine($cleanMain)

[System.IO.File]::WriteAllText($outPs1, $sb.ToString(), (New-Object System.Text.UTF8Encoding $false))
Write-Host "[OK] Script únic generat a: $outPs1" -ForegroundColor Green

# 5. Compila a .exe amb PS2EXE si està disponible
if (-not $SkipExe) {
    if (Get-Command Invoke-ps2exe -ErrorAction SilentlyContinue) {
        Invoke-ps2exe -inputFile $outPs1 -outputFile $outExe -noConsole -STA -DPIAware -title "GbCgbV9Dev" -version "9.0.0.0"
        Write-Host "[OK] Executable generat a: $outExe" -ForegroundColor Cyan
    }
    else {
        Write-Host "[AVÍS] El mòdul 'ps2exe' no està instal·lat. Executa: Install-Module ps2exe -Scope CurrentUser" -ForegroundColor Yellow
    }
}