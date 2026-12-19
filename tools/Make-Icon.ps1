<#
.SYNOPSIS
    Draws Ubuntu Server Wi-Fi USB's icon: a white USB stick under Wi-Fi waves, on a solid rounded tile in the app's colour.

.DESCRIPTION
    Writes assets\Ubuntu-Server-Wi-Fi-USB.ico (16, 20, 24, 32, 40, 48 and 64 pixels as bitmaps, each drawn at its own
    size so small ones stay sharp, and 256 pixels as PNG) and assets\Ubuntu-Server-Wi-Fi-USB.png (256 pixels, for the
    README and About box). The tile fills the whole square, so the taskbar icon is full size and solid. Run it
    again with -Colour when the app's colour changes ($script:AccentColour in src\Ubuntu-Server-Wi-Fi-USB.ps1).

.EXAMPLE
    .\tools\Make-Icon.ps1 -Colour '#C7471A'

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^#[0-9A-Fa-f]{6}$')][string]$Colour = '#C7471A',
    [string]$OutDir = '',   # empty: the repo's assets folder
    [string]$Name = 'Ubuntu-Server-Wi-Fi-USB'
)

$ErrorActionPreference = 'Stop'
if (-not $OutDir) { $OutDir = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'assets' }
Add-Type -AssemblyName System.Drawing

function New-RoundRect([float]$X, [float]$Y, [float]$W, [float]$H, [float]$R) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $d = 2 * $R
    $p.AddArc($X, $Y, $d, $d, 180, 90); $p.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $p.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90); $p.AddArc($X, $Y + $H - $d, $d, $d, 90, 90); $p.CloseFigure()
    return $p
}

function New-IconImage([int]$Size) {
    $bmp = New-Object Drawing.Bitmap $Size, $Size, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
    $g.Clear([Drawing.Color]::Transparent)
    $base = [Drawing.ColorTranslator]::FromHtml($Colour)
    $top = [Drawing.Color]::FromArgb(255, [Math]::Min(255, $base.R + 30), [Math]::Min(255, $base.G + 30), [Math]::Min(255, $base.B + 30))
    # The tile: the whole square, rounded corners (less rounded when tiny, so the corners stay filled).
    $r = if ($Size -le 24) { $Size * 0.16 } else { $Size * 0.2 }
    $tile = New-RoundRect 0 0 $Size $Size $r
    $g.FillPath((New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.RectangleF 0, 0, $Size, $Size), $top, $base, 90.0), $tile)
    $ink = [Drawing.Color]::FromArgb(255, [int]($base.R * 0.6), [int]($base.G * 0.6), [int]($base.B * 0.6))
    $orange = [Drawing.Color]::FromArgb(255, 255, 160, 64)
    # A white USB stick standing up in the lower half: body, then the metal plug on top.
    $bw = $Size * 0.34; $bx = ($Size - $bw) / 2; $by = $Size * 0.56; $bh = $Size * 0.4
    $body = New-RoundRect $bx $by $bw ($bh + $Size * 0.1) ([float][Math]::Max(1.5, $Size * 0.06))
    $g.FillPath([Drawing.Brushes]::White, $body)
    $pw = $bw * 0.62; $px = ($Size - $pw) / 2; $ph = $Size * 0.1
    $plug = New-RoundRect $px ($by - $ph) $pw ($ph + $Size * 0.03) ([float][Math]::Max(1.0, $Size * 0.025))
    $g.FillPath((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(255, 222, 226, 232))), $plug)
    if ($Size -ge 32) {
        $hole = New-Object Drawing.SolidBrush $ink
        $hw = $pw * 0.22; $hh = $ph * 0.38
        $g.FillRectangle($hole, [float]($px + $pw * 0.2), [float]($by - $ph * 0.65), [float]$hw, [float]$hh)
        $g.FillRectangle($hole, [float]($px + $pw * 0.8 - $hw), [float]($by - $ph * 0.65), [float]$hw, [float]$hh)
        # an orange light on the stick
        $led = $Size * 0.075
        $g.FillEllipse((New-Object Drawing.SolidBrush $orange), [float](($Size - $led) / 2), [float]($by + $bh * 0.42), [float]$led, [float]$led)
    }
    # Wi-Fi: a dot and arcs above the plug, in white.
    $cx = $Size / 2; $cy = $by - $ph - $Size * 0.06
    $pen = New-Object Drawing.Pen ([Drawing.Color]::White), ([float][Math]::Max(1.6, $Size * 0.065))
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
    $arcs = if ($Size -lt 24) { @(0.2, 0.34) } else { @(0.14, 0.25, 0.36) }
    foreach ($a in $arcs) {
        $rr = $Size * $a
        $g.DrawArc($pen, [float]($cx - $rr), [float]($cy - $rr), [float](2 * $rr), [float](2 * $rr), 225, 90)
    }
    $dot = [Math]::Max(2.0, $Size * 0.075)
    $g.FillEllipse([Drawing.Brushes]::White, [float]($cx - $dot / 2), [float]($cy - $dot * 0.9), [float]$dot, [float]$dot)
    $g.Dispose()
    return $bmp
}

function Get-DibBytes([Drawing.Bitmap]$Bmp) {
    <# A 32-bit bitmap .ico entry (BITMAPINFOHEADER, bottom-up BGRA rows, then the AND mask). #>
    $s = $Bmp.Width
    $ms = New-Object IO.MemoryStream; $w = New-Object IO.BinaryWriter $ms
    $w.Write([uint32]40); $w.Write([int32]$s); $w.Write([int32]($s * 2)); $w.Write([uint16]1); $w.Write([uint16]32)
    $w.Write([uint32]0); $w.Write([uint32]0); $w.Write([int32]0); $w.Write([int32]0); $w.Write([uint32]0); $w.Write([uint32]0)
    for ($y = $s - 1; $y -ge 0; $y--) { for ($x = 0; $x -lt $s; $x++) { $c = $Bmp.GetPixel($x, $y); $w.Write([byte]$c.B); $w.Write([byte]$c.G); $w.Write([byte]$c.R); $w.Write([byte]$c.A) } }
    $rowBytes = [int]([Math]::Ceiling($s / 32.0) * 4)
    for ($y = $s - 1; $y -ge 0; $y--) {
        $row = New-Object byte[] $rowBytes
        for ($x = 0; $x -lt $s; $x++) { if ($Bmp.GetPixel($x, $y).A -eq 0) { $row[[int][Math]::Floor($x / 8)] = $row[[int][Math]::Floor($x / 8)] -bor (0x80 -shr ($x % 8)) } }
        $w.Write($row)
    }
    $w.Flush()
    return , $ms.ToArray()
}

$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$parts = foreach ($s in $sizes) {
    $img = New-IconImage $s
    if ($s -eq 256) {
        $ms = New-Object IO.MemoryStream
        $img.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
        $img.Save((Join-Path $OutDir "$Name.png"), [Drawing.Imaging.ImageFormat]::Png)
        , $ms.ToArray()
    } else { , (Get-DibBytes $img) }
    $img.Dispose()
}
$out = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter $out
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $s = $sizes[$i]; $len = $parts[$i].Length
    $bw.Write([byte]($s % 256)); $bw.Write([byte]($s % 256)); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$len); $bw.Write([uint32]$offset)
    $offset += $len
}
foreach ($p in $parts) { $bw.Write($p) }
$bw.Flush()
[IO.File]::WriteAllBytes((Join-Path $OutDir "$Name.ico"), $out.ToArray())
Write-Output "$Name.ico ($($sizes -join ', ') px) and $Name.png in $OutDir, colour $Colour"

