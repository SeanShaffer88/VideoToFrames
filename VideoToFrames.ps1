#requires -Version 5.1
[CmdletBinding()]
param(
  [Parameter(Position=0)][string]$Video,
  [ValidateSet('png','jpg')][string]$Format='png',
  [string]$FFmpegPath,
  [switch]$Json,
  [switch]$Help
)
$ErrorActionPreference='Stop'
if($Help) {
  'Usage: .\VideoToFrames.ps1 -Video <file> [-Format png|jpg] [-FFmpegPath <ffmpeg.exe>] [-Json]'
  exit 0
}
$stage=$null; $source=$null; $log=$null
function Emit-Result($result) {
  if($Json) { $result | ConvertTo-Json -Compress }
  elseif($result.ok) { Write-Output "Saved $($result.frames) $($result.format.ToUpperInvariant()) frames to: $($result.folder)" }
  else { [Console]::Error.WriteLine($result.error); if($result.partialFolder){[Console]::Error.WriteLine("Incomplete run: $($result.partialFolder)")} }
}
function Find-FFmpeg {
  if($FFmpegPath) {
    $exe=Get-Item -LiteralPath $FFmpegPath
    if($exe.PSIsContainer -or $exe.Extension -ine '.exe'){throw 'Choose the local ffmpeg.exe file.'}
    return $exe.FullName
  }
  $exe=Get-Command ffmpeg.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if($exe) {return $exe.Source}
  foreach($candidate in @((Join-Path $PSScriptRoot 'ffmpeg.exe'),(Join-Path $env:SystemDrive 'FFmpeg\bin\ffmpeg.exe'))) {
    if(Test-Path -LiteralPath $candidate -PathType Leaf){return $candidate}
  }
  throw 'FFmpeg was not found. Install FFmpeg, add it to PATH, or pass -FFmpegPath.'
}
try {
  if(-not $Video) {
    if($Json){throw '-Video is required in JSON mode.'}
    Add-Type -AssemblyName System.Windows.Forms
    $dialog=New-Object System.Windows.Forms.OpenFileDialog
    try {
      $dialog.Title='VideoToFrames: Choose a video'
      $dialog.Filter='Video files|*.mp4;*.mov;*.mkv;*.avi;*.webm;*.m4v;*.wmv;*.mpg;*.mpeg;*.m2ts;*.mts;*.ts|All files|*.*'
      if($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK){exit 0}
      $Video=$dialog.FileName
    } finally {$dialog.Dispose()}
  }
  $file=Get-Item -LiteralPath $Video
  if($file.PSIsContainer -or $file.PSProvider.Name -ne 'FileSystem'){throw 'Choose a local video file, not a folder.'}
  $source=$file.FullName
  if($source.StartsWith('\\')){throw 'Copy the video to a local drive first.'}
  $ffmpeg=Find-FFmpeg
  $parent=$file.DirectoryName
  $stem=$file.BaseName+'_frames'
  $stage=Join-Path $parent ('.VideoToFrames-partial-'+[Guid]::NewGuid().ToString('N'))
  [void][IO.Directory]::CreateDirectory($stage)
  $process=New-Object Diagnostics.Process
  $p=$process.StartInfo
  $p.FileName=$ffmpeg
  $p.WorkingDirectory=$stage
  $p.UseShellExecute=$false
  $p.RedirectStandardError=$true
  $p.CreateNoWindow=$true
  $flags=if($Format -eq 'jpg'){'-q:v 2'}else{'-compression_level 3'}
  # Windows filenames cannot contain a double quote. The output pattern is constant and relative to the private staging folder.
  $p.Arguments='-hide_banner -nostdin -loglevel error -xerror -abort_on empty_output -n -protocol_whitelist file -i "'+$source+'" -map 0:V:0 -fps_mode passthrough '+$flags+' -start_number 1 frame_%09d.'+$Format
  if(-not $Json){Write-Host "Extracting $($file.Name). Longer clips may take a while."}
  try {
    [void]$process.Start()
    $log=$process.StandardError.ReadToEnd()
    $process.WaitForExit()
    if($process.ExitCode -ne 0){throw ('FFmpeg could not extract the video. '+$log.Trim())}
  } finally {$process.Dispose()}
  [long]$count=0
  foreach($frame in [IO.Directory]::EnumerateFiles($stage, 'frame_*.'+$Format)){ $count++ }
  if($count -eq 0){throw 'No video frames were found.'}
  $suffix=1
  while($true) {
    $name=if($suffix -eq 1){$stem}else{"$stem-$suffix"}
    $folder=Join-Path $parent $name
    if(-not ([IO.Directory]::Exists($folder) -or [IO.File]::Exists($folder))) {
      try { [IO.Directory]::Move($stage,$folder); $stage=$null; break }
      catch [IO.IOException] {
        if(-not ([IO.Directory]::Exists($folder) -or [IO.File]::Exists($folder))){throw}
      }
    }
    $suffix++
  }
  Emit-Result ([ordered]@{ok=$true; video=$source; folder=$folder; frames=$count; format=$Format})
  exit 0
} catch {
  if($stage -and [IO.Directory]::Exists($stage)) {
    try { [IO.Directory]::Delete($stage,$false); $stage=$null } catch { }
  }
  Emit-Result ([ordered]@{ok=$false; video=$source; error=$_.Exception.Message; partialFolder=$stage})
  exit 1
}
