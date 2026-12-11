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
  elseif($result.ok) {
    Write-Output "Saved $($result.frames) $($result.format.ToUpperInvariant()) frames to: $($result.folder)"
    Write-Output "Contact sheet: $($result.contactSheet)"
  }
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
function New-ContactSheet([string]$directory,[string]$frameFormat,[long]$frameCount) {
  # Keep one decoded frame in memory. Bound the output even for long videos.
  $maxSide=8192
  $columns=[int][Math]::Ceiling([Math]::Sqrt($frameCount))
  $rows=[int][Math]::Ceiling($frameCount / $columns)
  if($columns -gt $maxSide -or $rows -gt $maxSide){throw 'There are too many frames for one contact sheet.'}
  $slotWidth=[int][Math]::Floor($maxSide / $columns)
  $slotHeight=[int][Math]::Floor($maxSide / $rows)
  $gap=if([Math]::Min($slotWidth,$slotHeight) -ge 16){2}else{0}
  $widthLimit=[Math]::Min(320,$slotWidth-$gap)
  $heightLimit=[Math]::Min(240,$slotHeight-$gap)

  Add-Type -AssemblyName System.Drawing
  $first=[Drawing.Image]::FromFile((Join-Path $directory ('frame_000000001.'+$frameFormat)))
  try {
    $scale=[Math]::Min(1.0,[Math]::Min($widthLimit / $first.Width,$heightLimit / $first.Height))
    $width=[int][Math]::Max(1,[Math]::Floor($first.Width * $scale))
    $height=[int][Math]::Max(1,[Math]::Floor($first.Height * $scale))
  } finally {$first.Dispose()}

  $sheet=New-Object Drawing.Bitmap ($columns*$width+($columns-1)*$gap),($rows*$height+($rows-1)*$gap)
  try {
    $graphics=[Drawing.Graphics]::FromImage($sheet)
    try {
      $graphics.Clear([Drawing.Color]::FromArgb(24,24,24))
      $graphics.InterpolationMode=[Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
      for([long]$index=0;$index -lt $frameCount;$index++) {
        $framePath=Join-Path $directory ('frame_{0:D9}.{1}' -f ($index+1),$frameFormat)
        $frame=[Drawing.Image]::FromFile($framePath)
        try {
          $scale=[Math]::Min(1.0,[Math]::Min($width / $frame.Width,$height / $frame.Height))
          $w=[int][Math]::Max(1,[Math]::Floor($frame.Width * $scale))
          $h=[int][Math]::Max(1,[Math]::Floor($frame.Height * $scale))
          $x=[int](($index % $columns)*($width+$gap)+[Math]::Floor(($width-$w)/2))
          $y=[int]([Math]::Floor($index / $columns)*($height+$gap)+[Math]::Floor(($height-$h)/2))
          if($w -eq $frame.Width -and $h -eq $frame.Height){
            $graphics.DrawImageUnscaled($frame,$x,$y)
          } else {
            $box=New-Object Drawing.Rectangle $x,$y,$w,$h
            $graphics.DrawImage($frame,$box,0,0,$frame.Width,$frame.Height,[Drawing.GraphicsUnit]::Pixel)
          }
        } finally {$frame.Dispose()}
      }
    } finally {$graphics.Dispose()}
    $sheet.Save((Join-Path $directory 'contact-sheet.png'),[Drawing.Imaging.ImageFormat]::Png)
  } finally {$sheet.Dispose()}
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
  if(-not $Json){Write-Host 'Making the contact sheet.'}
  try { New-ContactSheet $stage $Format $count }
  catch { throw "The frames were extracted, but the contact sheet could not be saved. $($_.Exception.Message)" }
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
  Emit-Result ([ordered]@{ok=$true; video=$source; folder=$folder; frames=$count; format=$Format; contactSheet=(Join-Path $folder 'contact-sheet.png')})
  exit 0
} catch {
  if($stage -and [IO.Directory]::Exists($stage)) {
    try { [IO.Directory]::Delete($stage,$false); $stage=$null } catch { }
  }
  Emit-Result ([ordered]@{ok=$false; video=$source; error=$_.Exception.Message; partialFolder=$stage})
  exit 1
}
