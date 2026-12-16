# ==============================================================================
# New-GbcIcon.ps1
# Genera una icona .ico Win32 DIB multi-resolució (16, 32, 48, 256 px) estil GBC
# ==============================================================================

param(
    [string]$OutputPath = "gbc.ico"
)

Add-Type -AssemblyName System.Drawing

function New-RoundedRectPath([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = [Math]::Max(1.0, $r * 2.0)
    if ($d -gt $w) { $d = $w }
    if ($d -gt $h) { $d = $h }
    $path.AddArc($x, $y, $d, $d, 180, 90)
    $path.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $path.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $path.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    return $path
}

function New-GbcDibBytes([int]$size) {
    $bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)

    $s = [float]$size

    # 1. Carcassa exterior Game Boy Color (Turquesa)
    $bodyPath  = New-RoundedRectPath ($s * 0.16) ($s * 0.04) ($s * 0.68) ($s * 0.92) ($s * 0.09)
    $bodyBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 0, 158, 173))
    $bodyPen   = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(255, 0, 112, 125), [Math]::Max(1.0, $s * 0.02))
    $g.FillPath($bodyBrush, $bodyPath)
    $g.DrawPath($bodyPen, $bodyPath)

    # 2. Marc fosc de la pantalla
    $bezPath  = New-RoundedRectPath ($s * 0.22) ($s * 0.10) ($s * 0.56) ($s * 0.41) ($s * 0.045)
    $bezBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 30, 34, 42))
    $g.FillPath($bezBrush, $bezPath)

    # 3. LED vermell d'encesa
    $ledBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 255, 59, 48))
    $ledD = [Math]::Max(1.5, $s * 0.036)
    $g.FillEllipse($ledBrush, [float]($s * 0.242), [float]($s * 0.23), [float]$ledD, [float]$ledD)

    # 4. Pantalla LCD interior + detall gràfic
    $lcdX = $s * 0.30; $lcdY = $s * 0.14; $lcdW = $s * 0.42; $lcdH = $s * 0.32
    $lcdBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 164, 214, 72))
    $lcdDark  = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 48, 98, 48))
    $g.FillRectangle($lcdBrush, $lcdX, $lcdY, $lcdW, $lcdH)
    $g.FillRectangle($lcdDark, [float]($lcdX + $lcdW * 0.14), [float]($lcdY + $lcdH * 0.56), [float]($lcdW * 0.72), [float]($lcdH * 0.22))

    # 5. Creueta direccional (D-Pad)
    $dpadBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 36, 40, 48))
    $armT = $s * 0.068; $armL = $s * 0.205
    $cx = $s * 0.335; $cy = $s * 0.675
    $g.FillRectangle($dpadBrush, [float]($cx - $armL / 2), [float]($cy - $armT / 2), [float]$armL, [float]$armT)
    $g.FillRectangle($dpadBrush, [float]($cx - $armT / 2), [float]($cy - $armL / 2), [float]$armT, [float]$armL)

    # 6. Botons B i A
    $btnBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 200, 40, 90))
    $btnD = $s * 0.102
    $g.FillEllipse($btnBrush, [float]($s * 0.545), [float]($s * 0.655), [float]$btnD, [float]$btnD)
    $g.FillEllipse($btnBrush, [float]($s * 0.665), [float]($s * 0.590), [float]$btnD, [float]$btnD)

    # 7. Botons Select / Start
    $pillW = $s * 0.085; $pillH = [Math]::Max(1.5, $s * 0.026)
    $g.FillRectangle($dpadBrush, [float]($s * 0.39), [float]($s * 0.845), [float]$pillW, [float]$pillH)
    $g.FillRectangle($dpadBrush, [float]($s * 0.51), [float]($s * 0.845), [float]$pillW, [float]$pillH)

    $g.Flush()

    # Extreu els píxels BGRA i construeix la màscara XOR + AND (ordre bottom-up Win32)
    $rect = New-Object System.Drawing.Rectangle(0, 0, $size, $size)
    $bmpData = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $stride = $bmpData.Stride
    $rawBytes = New-Object byte[] ($stride * $size)
    [System.Runtime.InteropServices.Marshal]::Copy($bmpData.Scan0, $rawBytes, 0, $rawBytes.Length)
    $bmp.UnlockBits($bmpData)

    $rowBytes  = $size * 4
    $xorBytes  = New-Object byte[] ($rowBytes * $size)
    $andStride = [int]([Math]::Ceiling($size / 32.0)) * 4
    $andBytes  = New-Object byte[] ($andStride * $size)

    for ($dstY = 0; $dstY -lt $size; $dstY++) {
        $srcY = $size - 1 - $dstY
        [System.Buffer]::BlockCopy($rawBytes, $srcY * $stride, $xorBytes, $dstY * $rowBytes, $rowBytes)

        $andRowOffset = $dstY * $andStride
        for ($x = 0; $x -lt $size; $x++) {
            $alpha = $rawBytes[($srcY * $stride) + ($x * 4) + 3]
            if ($alpha -lt 128) {
                $byteIdx = $andRowOffset + ($x -shr 3)
                $andBytes[$byteIdx] = $andBytes[$byteIdx] -bor (0x80 -shr ($x -band 7))
            }
        }
    }

    $ms = New-Object System.IO.MemoryStream
    $bw = New-Object System.IO.BinaryWriter($ms)
    try {
        # BITMAPINFOHEADER (40 bytes)
        $bw.Write([uint32]40)                                         # biSize
        $bw.Write([int32]$size)                                       # biWidth
        $bw.Write([int32]($size * 2))                                 # biHeight (XOR + AND)
        $bw.Write([uint16]1)                                          # biPlanes
        $bw.Write([uint16]32)                                         # biBitCount
        $bw.Write([uint32]0)                                          # biCompression (BI_RGB)
        $bw.Write([uint32]($xorBytes.Length + $andBytes.Length))      # biSizeImage
        $bw.Write([int32]0)                                           # biXPelsPerMeter
        $bw.Write([int32]0)                                           # biYPelsPerMeter
        $bw.Write([uint32]0)                                          # biClrUsed
        $bw.Write([uint32]0)                                          # biClrImportant
        $bw.Write($xorBytes)
        $bw.Write($andBytes)
        $bw.Flush()
        return $ms.ToArray()
    }
    finally {
        $bw.Dispose(); $ms.Dispose()
        $dpadBrush.Dispose(); $btnBrush.Dispose(); $lcdDark.Dispose(); $lcdBrush.Dispose()
        $ledBrush.Dispose(); $bezBrush.Dispose(); $bezPath.Dispose()
        $bodyPen.Dispose(); $bodyBrush.Dispose(); $bodyPath.Dispose()
        $g.Dispose(); $bmp.Dispose()
    }
}

$sizes = @(16, 32, 48, 256)
$dibBlobs = @()
foreach ($sz in $sizes) {
    $dibBlobs += , (New-GbcDibBytes $sz)
}

$fs = [System.IO.File]::Open($OutputPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
$bw = New-Object System.IO.BinaryWriter($fs)
try {
    $bw.Write([uint16]0)
    $bw.Write([uint16]1)
    $bw.Write([uint16]$sizes.Count)

    $offset = 6 + (16 * $sizes.Count)
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $sz = $sizes[$i]
        $dimByte = if ($sz -ge 256) { [byte]0 } else { [byte]$sz }
        $blob = $dibBlobs[$i]

        $bw.Write($dimByte)
        $bw.Write($dimByte)
        $bw.Write([byte]0)
        $bw.Write([byte]0)
        $bw.Write([uint16]1)
        $bw.Write([uint16]32)
        $bw.Write([uint32]$blob.Length)
        $bw.Write([uint32]$offset)
        $offset += $blob.Length
    }

    foreach ($blob in $dibBlobs) {
        $bw.Write($blob)
    }
}
finally {
    $bw.Dispose()
    $fs.Dispose()
}

Write-Host "[OK] Icona Win32 DIB generada a: $((Resolve-Path $OutputPath).Path)" -ForegroundColor Green