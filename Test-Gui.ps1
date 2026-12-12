#requires -Version 5.1
param([string]$FFmpegPath, [string]$Screenshot)
$ErrorActionPreference = 'Stop'
if (-not $FFmpegPath) {
  $FFmpegPath = (Get-Command ffmpeg.exe -CommandType Application | Select-Object -First 1).Source
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('vtf-gui-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$beforePath = $env:PATH
try {
  $env:PATH = (Split-Path -Parent $FFmpegPath) + ';' + $env:PATH
  $mkv = Join-Path $root ("Irregular & [" + [char]0x6D77 + "].mkv")
  $gif = Join-Path $root 'Looping.gif'
  $long = Join-Path $root 'Sparse Long Clip.mkv'
  & $FFmpegPath -nostdin -loglevel error -f lavfi -i 'testsrc=size=64x48:rate=10:duration=1' -vf 'select=lt(mod(n\,5)\,2)+eq(mod(n\,5)\,4)' -fps_mode passthrough -c:v ffv1 $mkv
  if ($LASTEXITCODE -ne 0) { throw 'Cannot create VFR fixture.' }
  & $FFmpegPath -nostdin -loglevel error -f lavfi -i 'testsrc=size=32x32:rate=6:duration=1' -loop 0 $gif
  if ($LASTEXITCODE -ne 0) { throw 'Cannot create animated GIF fixture.' }
  & $FFmpegPath -nostdin -loglevel error -f lavfi -i 'color=c=blue:s=32x32:r=1/70' -frames:v 6 -c:v ffv1 $long
  if ($LASTEXITCODE -ne 0) { throw 'Cannot create long fixture.' }
  $sourceHash = (Get-FileHash -LiteralPath $mkv).Hash
  $compiler = @('Framework64','Framework') | ForEach-Object {
    Join-Path $env:WINDIR "Microsoft.NET\$_\v4.0.30319\csc.exe"
  } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
  $test = Join-Path $root 'Gui-Test.exe'
  & $compiler /nologo /target:exe /main:GuiTest /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Web.Extensions.dll "/out:$test" (Join-Path $PSScriptRoot 'Launcher.cs') (Join-Path $PSScriptRoot 'MediaWorker.cs') (Join-Path $PSScriptRoot 'Gui-Test.cs')
  if ($LASTEXITCODE -ne 0) { throw 'Could not build the GUI tests.' }
  if (-not $Screenshot) { $Screenshot = 'none' }
  & $test $PSScriptRoot $mkv $gif $long $Screenshot
  if ($LASTEXITCODE -ne 0) { throw 'A GUI test failed.' }
  $batch = Join-Path $root 'batch.json'
  [IO.File]::WriteAllText($batch, (ConvertTo-Json -InputObject @($mkv,$gif)))
  $ps = New-Object Diagnostics.ProcessStartInfo
  $ps.FileName = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $ps.CreateNoWindow = $true
  $ps.UseShellExecute = $false
  $ps.RedirectStandardOutput = $true
  $ps.RedirectStandardError = $true
  $ps.StandardOutputEncoding = [Text.Encoding]::UTF8
  $base = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}\VideoToFrames.ps1" -BatchList "{1}" -SampleSeconds 1 -TimestampSheet -ProgressEvents -Json' -f $PSScriptRoot,$batch
  foreach ($preflight in @($true,$false)) {
    $ps.Arguments = if ($preflight) { $base + ' -Preflight -CountFrames' } else { $base }
    $child = [Diagnostics.Process]::Start($ps)
    try {
      $stdout = $child.StandardOutput.ReadToEndAsync()
      $stderr = $child.StandardError.ReadToEndAsync()
      if (-not $child.WaitForExit(30000)) { $child.Kill(); throw 'Batch verification timed out.' }
      $result = $stdout.GetAwaiter().GetResult() | ConvertFrom-Json
      $events = $stderr.GetAwaiter().GetResult()
      if ($child.ExitCode -ne 0 -or -not $result.ok -or $result.total -ne 2) { throw "Batch process failed: $events" }
      if ($preflight) {
        if (@($result.results | Where-Object {$_.estimate.frames -eq 1 -and $_.estimate.frameCountExact}).Count -ne 2) {
          throw 'Batch preflight count is incorrect.'
        }
        Write-Output 'PASS: Batch CLI pre-count returns exact sample totals.'
      } else {
        if (@($result.results | Where-Object {$_.frames -eq 1 -and (Test-Path -LiteralPath $_.contactSheet -PathType Leaf)}).Count -ne 2 -or
            $events -notmatch 'VTF 1 frames 1' -or $events -notmatch 'VTF 2 sheet 1') {
          throw 'Batch progress or timestamped output did not match.'
        }
        Write-Output 'PASS: Batch CLI emits numbered progress on stderr and keeps JSON and timestamped output intact.'
      }
    } finally { $child.Dispose() }
  }
  $bad = Join-Path $root 'invalid.mp4'
  [IO.File]::WriteAllText($bad, 'Not a video.')
  $ps.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}\VideoToFrames.ps1" -Video "{1}" -RecycleSource -Json' -f $PSScriptRoot,$bad
  $child = [Diagnostics.Process]::Start($ps)
  try {
    $stdout = $child.StandardOutput.ReadToEndAsync()
    $stderr = $child.StandardError.ReadToEndAsync()
    if (-not $child.WaitForExit(30000)) { $child.Kill(); throw 'Recycle safety test timed out.' }
    $result = $stdout.GetAwaiter().GetResult() | ConvertFrom-Json
    if ($child.ExitCode -ne 1 -or $result.ok -or $result.sourceRecycled -ne $false -or
        -not (Test-Path -LiteralPath $bad -PathType Leaf)) { throw 'Failed extraction did not keep the source.' }
  } finally { $child.Dispose() }
  Write-Output 'PASS: Failed extraction leaves the original file alone with RecycleSource selected.'
  if (-not ('VideoToFrames.SourceRecycler' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'RecycleSource.cs')
  }
  $unchanged = $false
  try { [VideoToFrames.SourceRecycler]::Recycle($bad, ('0'*64)) }
  catch { $unchanged = $_.Exception.GetBaseException().Message -like '*changed after extraction*' }
  if (-not $unchanged -or -not (Test-Path -LiteralPath $bad -PathType Leaf)) {
    throw 'A source with a mismatching hash was not safely refused.'
  }
  Write-Output 'PASS: A changed source is refused before any move to the Recycle Bin.'
  if ((Get-FileHash -LiteralPath $mkv).Hash -ne $sourceHash) { throw 'The fixture changed.' }
  Write-Output 'PASS: Source video stayed unchanged.'
} finally {
  $env:PATH = $beforePath
  if (Test-Path -LiteralPath $root) {
    $resolved=(Resolve-Path -LiteralPath $root).ProviderPath
    $expected=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
    if ((Split-Path -Parent $resolved) -ieq $expected -and
        (Split-Path -Leaf $resolved) -match '^vtf-gui-[0-9a-f]{32}$') {
      Remove-Item -LiteralPath $resolved -Recurse -Force
    }
  }
}
