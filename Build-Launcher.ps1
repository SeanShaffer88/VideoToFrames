#requires -Version 5.1
param([string]$PortableIconsDirectory, [ValidatePattern('^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$')] [string]$Version)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$compiler = @('Framework64','Framework') | ForEach-Object {
  Join-Path $env:WINDIR "Microsoft.NET\$_\v4.0.30319\csc.exe"
} | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
if (-not $compiler) { throw 'The .NET Framework C# compiler was not found.' }
$out = Join-Path $PSScriptRoot 'dist'
[void][IO.Directory]::CreateDirectory($out)
if (-not $Version) {
  $match = Select-String -LiteralPath (Join-Path $PSScriptRoot 'CHANGELOG.md') -Pattern '^## (0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)\s*$' | Select-Object -First 1
  if (-not $match) { throw 'A stable version heading is required in CHANGELOG.md.' }
  $Version = $match.Line.Substring(3).Trim()
}
$versionSource = Join-Path $out 'AssemblyVersion.g.cs'
@"
using System.Reflection;
[assembly: AssemblyProduct("VideoToFrames")]
[assembly: AssemblyVersion("$Version.0")]
[assembly: AssemblyFileVersion("$Version.0")]
[assembly: AssemblyInformationalVersion("$Version")]
"@ | Set-Content -LiteralPath $versionSource -Encoding ASCII
$icon = Join-Path $out 'VideoToFrames.ico'

# Indigo tile, film perforations, and two offset cyan frames.
$sizes = @(16, 32, 48, 256)
$renderSizes = $sizes
if ($PortableIconsDirectory) {
  [void][IO.Directory]::CreateDirectory($PortableIconsDirectory)
  $renderSizes += 128
}
$images = foreach ($size in $renderSizes) {
  $bmp = New-Object Drawing.Bitmap $size,$size
  $g = [Drawing.Graphics]::FromImage($bmp)
  $stream = New-Object IO.MemoryStream
  $dark = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(27,34,76))
  $cyan = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(82,225,213))
  $mint = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(196,255,245))
  try {
    $g.Clear([Drawing.Color]::Transparent)
    $g.SmoothingMode = 'AntiAlias'
    $scale = [single]($size / 64.0)
    $g.ScaleTransform($scale,$scale)
    $g.FillEllipse($dark,1,1,62,62)
    $g.FillRectangle($cyan,13,16,32,25)
    $g.FillRectangle($dark,17,21,24,15)
    $g.FillRectangle($mint,17,17,5,3)
    $g.FillRectangle($mint,25,17,5,3)
    $g.FillRectangle($mint,33,17,5,3)
    $g.FillRectangle($dark,26,27,27,23)
    $g.FillRectangle($mint,28,29,22,18)
    $g.FillRectangle($dark,31,32,16,12)
    if ($PortableIconsDirectory -and $size -in @(16, 32, 128)) {
      $bmp.Save((Join-Path $PortableIconsDirectory "appicon_$size.png"), [Drawing.Imaging.ImageFormat]::Png)
    }
    if ($size -in $sizes) {
      $bmp.Save($stream,[Drawing.Imaging.ImageFormat]::Png)
      ,($stream.ToArray())
    }
  } finally {
    $mint.Dispose(); $cyan.Dispose(); $dark.Dispose(); $stream.Dispose(); $g.Dispose(); $bmp.Dispose()
  }
}
$stream = [IO.File]::Create($icon)
$writer = New-Object IO.BinaryWriter $stream
try {
  $writer.Write([uint16]0); $writer.Write([uint16]1); $writer.Write([uint16]$sizes.Count)
  $offset = 6 + (16 * $sizes.Count)
  for ($i=0; $i -lt $sizes.Count; $i++) {
    $dim = [byte]($sizes[$i] % 256)
    $writer.Write($dim); $writer.Write($dim); $writer.Write([byte]0); $writer.Write([byte]0)
    $writer.Write([uint16]1); $writer.Write([uint16]32)
    $writer.Write([uint32]$images[$i].Length); $writer.Write([uint32]$offset)
    $offset += $images[$i].Length
  }
  foreach ($bytes in $images) { $writer.Write([byte[]]$bytes) }
} finally { $writer.Dispose() }
$exe = Join-Path $out 'VideoToFrames.exe'
& $compiler /nologo /target:winexe /platform:anycpu /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Web.Extensions.dll "/win32icon:$icon" "/out:$exe" (Join-Path $PSScriptRoot 'Launcher.cs') (Join-Path $PSScriptRoot 'MediaWorker.cs') $versionSource
if ($LASTEXITCODE -ne 0) { throw "Launcher build failed ($LASTEXITCODE)." }
Write-Output $exe
