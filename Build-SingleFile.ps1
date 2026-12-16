# ==============================================================================
# Build-SingleFile.ps1
# Empaqueta GameBoyCGB_Dev (core\*.cs + ui\*.ps1) en un únic script i compila .exe
# ==============================================================================

param(
    [switch]$SkipExe,
    [string]$IconFile = "gbc.ico"
)

$ErrorActionPreference = "Stop"
$rootDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$distDir = Join-Path $rootDir "dist"
New-Item -ItemType Directory -Force -Path $distDir | Out-Null

$outPs1  = Join-Path $distDir "GameBoyCGB_Dev_Single.ps1"
$outExe  = Join-Path $distDir "GameBoyCGB_Dev.exe"
$rootExe = Join-Path $rootDir "GameBoyCGB_Dev.exe"

# 0. Resol o genera la icona .ico
$resolvedIcon = if ([System.IO.Path]::IsPathRooted($IconFile)) { $IconFile } else { Join-Path $rootDir $IconFile }
if (-not (Test-Path -LiteralPath $resolvedIcon)) {
    $genIcon = Join-Path $rootDir "New-GbcIcon.ps1"
    if (Test-Path -LiteralPath $genIcon) {
        & $genIcon -OutputPath $resolvedIcon
    }
}

# 1. Recull tot el codi C# de core\*.cs agrupant tots els 'using' a la capçalera
$csFiles = Get-ChildItem -Path (Join-Path $rootDir "core") -Filter "*.cs" | Sort-Object Name
if ($csFiles.Count -eq 0) {
    throw "No s'han trobat fitxers .cs dins de core\"
}

$usingSet  = New-Object System.Collections.Generic.HashSet[string]
$usingList = New-Object System.Collections.Generic.List[string]
$csBodies  = New-Object System.Text.StringBuilder

foreach ($f in $csFiles) {
    [void]$csBodies.AppendLine("// --- $($f.Name) ---")
    $lines = [System.IO.File]::ReadAllLines($f.FullName, [System.Text.Encoding]::UTF8)
    foreach ($line in $lines) {
        if ($line -match '^\s*using\s+(?:static\s+)?[A-Za-z0-9_.]+(?:\s*=\s*[A-Za-z0-9_.<>]+)?\s*;\s*$') {
            $cleanUsing = $line.Trim()
            if ($usingSet.Add($cleanUsing)) {
                [void]$usingList.Add($cleanUsing)
            }
        }
        else {
            [void]$csBodies.AppendLine($line)
        }
    }
    [void]$csBodies.AppendLine()
}

$csMerged = New-Object System.Text.StringBuilder
foreach ($u in $usingList) {
    [void]$csMerged.AppendLine($u)
}
[void]$csMerged.AppendLine()
[void]$csMerged.Append($csBodies.ToString())

# 2. Recull els mòduls UI en ordre numèric
$uiFiles = Get-ChildItem -Path (Join-Path $rootDir "ui") -Filter "*.ps1" | Sort-Object Name
$uiMerged = New-Object System.Text.StringBuilder
foreach ($f in $uiFiles) {
    [void]$uiMerged.AppendLine("# --- ui\$($f.Name) ---")
    [void]$uiMerged.AppendLine([System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8))
    [void]$uiMerged.AppendLine()
}

# 3. Llegeix GameBoyCGB_Dev.ps1 i elimina el bloc param(...) superior
$mainPath = Join-Path $rootDir "GameBoyCGB_Dev.ps1"
$mainText = [System.IO.File]::ReadAllText($mainPath, [System.Text.Encoding]::UTF8)

$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($mainText, [ref]$tokens, [ref]$parseErrors)

if ($null -ne $ast.ParamBlock) {
    $start = $ast.ParamBlock.Extent.StartOffset
    $end   = $ast.ParamBlock.Extent.EndOffset
    $mainText = $mainText.Remove($start, $end - $start)
}

$mainLines = $mainText -split "\r?\n" | Where-Object {
    $_ -notmatch '(\\core\\|/core/|\\ui\\|/ui/|Get-ChildItem.*core|Get-ChildItem.*ui|Add-Type\s+-TypeDefinition\s+\$cs)'
}
$cleanMain = ($mainLines -join "`r`n")

$uiFinal = $uiMerged.ToString().
    Replace('$PSScriptRoot', '$script:appDir').
    Replace('$PSCommandPath', '$script:appExePath').
    Replace('$MyInvocation.MyCommand.Path', '$script:appExePath')

$cleanMain = $cleanMain.
    Replace('$PSScriptRoot', '$script:appDir').
    Replace('$PSCommandPath', '$script:appExePath').
    Replace('$MyInvocation.MyCommand.Path', '$script:appExePath')

# Assigna la icona incrustada de l'EXE a la finestra principal abans de ShowDialog()
$iconHook = @(
    'if ($null -ne $script:form -and $script:appExePath.EndsWith(".exe", [System.StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $script:appExePath)) {'
    '    try { $script:form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon($script:appExePath) } catch {}'
    '}'
) -join "`r`n"
$cleanMain = [regex]::Replace($cleanMain, '(?m)^(\s*(?:\[void\])?\$script:form\.ShowDialog\(\))', "$iconHook`r`n`$1")

# 4. Construeix el fitxer únic
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("# ==============================================================================")
[void]$sb.AppendLine("# GameBoyCGB_Dev_Single.ps1 - Generat automàticament per Build-SingleFile.ps1")
[void]$sb.AppendLine("# ==============================================================================")
[void]$sb.AppendLine('$RomPath = if ($args.Count -gt 0) { [string]$args[0] } else { "" }')
[void]$sb.AppendLine('$script:appExePath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName')
[void]$sb.AppendLine('$script:appDir = [System.AppDomain]::CurrentDomain.BaseDirectory.TrimEnd("\")')
[void]$sb.AppendLine('$script:initialRomPath = $RomPath')
[void]$sb.AppendLine()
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
[void]$sb.AppendLine($uiFinal)
[void]$sb.AppendLine("# --- GameBoyCGB_Dev.ps1 ---")
[void]$sb.AppendLine($cleanMain)

[System.IO.File]::WriteAllText($outPs1, $sb.ToString(), (New-Object System.Text.UTF8Encoding $false))
Write-Host "[OK] Script únic generat a: $outPs1" -ForegroundColor Green

# 5. Compila a .exe amb PS2EXE i icona
if (-not $SkipExe) {
    Import-Module ps2exe -ErrorAction SilentlyContinue
    if (-not (Get-Command Invoke-ps2exe -ErrorAction SilentlyContinue)) {
        throw "No s'ha trobat 'Invoke-ps2exe'. Instal·la el mòdul amb: Install-Module ps2exe -Scope CurrentUser -Force"
    }

    $ps2exeParams = @{
        inputFile  = $outPs1
        outputFile = $outExe
        noConsole  = $true
        STA        = $true
        DPIAware   = $true
        title      = "GbCgbV9Dev"
        version    = "9.0.0.0"
    }
    if (Test-Path -LiteralPath $resolvedIcon) {
        $ps2exeParams["iconFile"] = $resolvedIcon
        Write-Host "[INFO] Aplicant icona: $resolvedIcon" -ForegroundColor DarkCyan
    }

    Invoke-ps2exe @ps2exeParams
    Copy-Item -LiteralPath $outExe -Destination $rootExe -Force
    Write-Host "[OK] Executable generat a: $outExe" -ForegroundColor Cyan
    Write-Host "[OK] Còpia actualitzada a l'arrel: $rootExe" -ForegroundColor Cyan
}