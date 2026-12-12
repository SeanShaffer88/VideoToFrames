#requires -Version 5.1
[CmdletBinding()]
param(
  [Parameter(Position=0)][string]$Video,
  [string]$BatchList,
  [ValidateSet('png','jpg')][string]$Format='png',
  [string]$FFmpegPath,
  [switch]$Json,
  [switch]$WarnLarge,
  [switch]$SkipLargeWarnings,
  [switch]$Preflight,
  [switch]$CountFrames,
  [ValidateRange(1,3600)][int]$SampleSeconds,
  [switch]$TimestampSheet,
  [switch]$RecycleSource,
  [switch]$ProgressEvents,
  [switch]$Resume,
  [switch]$Help
)
$ErrorActionPreference='Stop'
$cancelSignal=$null
if($ProgressEvents -or $CountFrames){[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)}
function Test-Cancelled {
  if($cancelSignal -and $cancelSignal.WaitOne(0)){throw 'Processing stopped. Run the same file again to continue any saved frames.'}
}
function Write-ProgressEvent([string]$Phase,[long]$Frames) {
  if($ProgressEvents){
    $number=$Frames.ToString([Globalization.CultureInfo]::InvariantCulture)
    if($BatchList){[Console]::Error.WriteLine(('VTF {0} {1} {2}' -f $activeJob,$Phase,$number))}
    else {[Console]::Error.WriteLine(('VTF {0} {1}' -f $Phase,$number))}
  }
}
if($Help) {
  'Usage: .\VideoToFrames.ps1 [-Video <file> | -BatchList <videos.json>] [-Format png|jpg] [-FFmpegPath <ffmpeg.exe>] [-Json]'
  'Use -WarnLarge for warnings in a command. Use -Preflight to check a job without saving frames.'
  'Use -Resume with -Video or -BatchList to reuse verified frames or a verified completed result.'
  'Add -CountFrames to -Preflight to decode and count all selected frames without saving images.'
  'Use -SampleSeconds to save one frame per interval. Use -TimestampSheet to label the contact sheet.'
  'Use -RecycleSource with -Video or -BatchList to send the source to the Windows Recycle Bin only after success.'
  'With no input arguments, select one or more videos. Use -SkipLargeWarnings to skip the picker warning.'
  exit 0
}
function Write-Result($result) {
  if(-not $result.ok) {
    [Console]::Error.WriteLine($result.error)
    if($result.partialFolder){[Console]::Error.WriteLine("Incomplete run: $($result.partialFolder)")}
  } elseif($result.Contains('frames')) {
    Write-Output "Saved $($result.frames) $($result.format.ToUpperInvariant()) frames to: $($result.folder)"
    Write-Output "Contact sheet: $($result.contactSheet)"
    if($result.sourceRecycled){Write-Output 'Source moved to the Recycle Bin.'}
    if($result.sourceRecycleError){[Console]::Error.WriteLine("Source was not recycled: $($result.sourceRecycleError)")}
  } elseif($Preflight) {
    Write-Output "Checked: $($result.video)"
  }
}
function Find-FFmpeg {
  if($FFmpegPath) {
    $exe=Get-Item -LiteralPath $FFmpegPath
    if($exe.PSIsContainer -or $exe.Extension -ine '.exe'){throw 'Choose the local ffmpeg.exe file.'}
    return $exe.FullName
  }
  # A PortableApps user's own tool folder remains an override.
  $appParent=Split-Path -Parent $PSScriptRoot
  $toolDirs=@(Join-Path $PSScriptRoot 'tools\ffmpeg')
  if((Split-Path -Leaf $appParent) -ieq 'App'){
    $toolDirs=@((Join-Path (Split-Path -Parent $appParent) 'Data\FFmpeg\bin'))+$toolDirs
  }
  foreach($dir in $toolDirs){
    $encoder=Join-Path $dir 'ffmpeg.exe'
    $probe=Join-Path $dir 'ffprobe.exe'
    if((Test-Path -LiteralPath $encoder -PathType Leaf) -and (Test-Path -LiteralPath $probe -PathType Leaf)){
      return $encoder
    }
  }
  $exe=Get-Command ffmpeg.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if($exe) {return $exe.Source}
  foreach($candidate in @((Join-Path $PSScriptRoot 'ffmpeg.exe'),(Join-Path $env:SystemDrive 'FFmpeg\bin\ffmpeg.exe'))) {
    if(Test-Path -LiteralPath $candidate -PathType Leaf){return $candidate}
  }
  throw 'FFmpeg was not found. Put ffmpeg.exe and ffprobe.exe in tools\ffmpeg, add FFmpeg to PATH, or pass -FFmpegPath.'
}
function Get-FFmpegFingerprint([string]$Executable,$Leases) {
  $lease=[IO.File]::Open($Executable,'Open','Read','Read')
  $Leases.Add($lease)
  $exeHash=Get-HexDigest $lease
  $dir=Split-Path -Parent $Executable
  $components=@(Get-ChildItem -LiteralPath $dir -File -Filter '*.dll' | Where-Object {
    $_.Name -match '^(avcodec|avdevice|avfilter|avformat|avutil|postproc|swresample|swscale)-[0-9]+\.dll$'
  } | Sort-Object -Property Name)
  # Static builds keep their existing checkpoint identity.
  if(-not $components.Count){return $exeHash}
  $parts=@($exeHash)+@(foreach($component in $components){
    $componentLease=[IO.File]::Open($component.FullName,'Open','Read','Read')
    $Leases.Add($componentLease)
    $component.Name.ToLowerInvariant()+':'+(Get-HexDigest $componentLease)
  })
  $binding=[IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes(($parts -join [char]10)))
  try { Get-HexDigest $binding } finally { $binding.Dispose() }
}
function Get-ContactSheetLayout([long]$frameCount,[int]$frameWidth,[int]$frameHeight,[bool]$Labels=$false) {
  $maxSide=8192
  $columns=[int][Math]::Ceiling([Math]::Sqrt($frameCount))
  $rows=[int][Math]::Ceiling($frameCount / $columns)
  if($columns -gt $maxSide -or $rows -gt $maxSide){throw 'There are too many frames for one contact sheet.'}
  $slotWidth=[int][Math]::Floor($maxSide / $columns)
  $slotHeight=[int][Math]::Floor($maxSide / $rows)
  $gap=if([Math]::Min($slotWidth,$slotHeight) -ge 16){2}else{0}
  $labelHeight=if($Labels){18}else{0}
  if($Labels -and ($slotWidth -lt (104+$gap) -or $slotHeight -lt ($labelHeight+4+$gap))){
    throw 'There are too many frames for readable timestamps. Save fewer frames or turn timestamps off.'
  }
  $widthLimit=[Math]::Min(320,$slotWidth-$gap)
  $heightLimit=[Math]::Min(240,$slotHeight-$gap-$labelHeight)
  $scale=[Math]::Min(1.0,[Math]::Min($widthLimit / $frameWidth,$heightLimit / $frameHeight))
  $width=[int][Math]::Max(1,[Math]::Floor($frameWidth * $scale))
  $height=[int][Math]::Max(1,[Math]::Floor($frameHeight * $scale))
  if($Labels){$width=[Math]::Max(104,$width)}
  return @{columns=$columns; rows=$rows; tileWidth=$width; tileHeight=$height; labelHeight=$labelHeight; gap=$gap
    width=$columns*$width+($columns-1)*$gap; height=$rows*($height+$labelHeight)+($rows-1)*$gap}
}

function New-ContactSheet([string]$directory,[string]$frameFormat,[long]$frameCount,[string]$sheetPath,[string]$TimelinePath) {
  # Keep one decoded frame in memory. Bound the output even for long videos.
  Add-Type -AssemblyName System.Drawing
  $first=[Drawing.Image]::FromFile((Join-Path $directory ('frame_000000001.'+$frameFormat)))
  try {
    $layout=Get-ContactSheetLayout $frameCount $first.Width $first.Height ([bool]$TimelinePath)
  } finally {$first.Dispose()}
  $columns=$layout.columns; $width=$layout.tileWidth; $height=$layout.tileHeight; $gap=$layout.gap

  $sheet=New-Object Drawing.Bitmap $layout.width,$layout.height
  $timeline=$null; $font=$null
  try {
    if($TimelinePath){
      $timeline=[IO.File]::OpenText($TimelinePath)
      $font=[Drawing.Font]::new([Drawing.FontFamily]::GenericMonospace,11,[Drawing.FontStyle]::Regular,[Drawing.GraphicsUnit]::Pixel)
    }
    $graphics=[Drawing.Graphics]::FromImage($sheet)
    try {
      $graphics.Clear([Drawing.Color]::FromArgb(24,24,24))
      $graphics.InterpolationMode=[Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
      for([long]$index=0;$index -lt $frameCount;$index++) {
        Test-Cancelled
        $framePath=Join-Path $directory ('frame_{0:D9}.{1}' -f ($index+1),$frameFormat)
        $frame=[Drawing.Image]::FromFile($framePath)
        try {
          $scale=[Math]::Min(1.0,[Math]::Min($width / $frame.Width,$height / $frame.Height))
          $w=[int][Math]::Max(1,[Math]::Floor($frame.Width * $scale))
          $h=[int][Math]::Max(1,[Math]::Floor($frame.Height * $scale))
          $x=[int](($index % $columns)*($width+$gap)+[Math]::Floor(($width-$w)/2))
          $y=[int]([Math]::Floor($index / $columns)*($height+$layout.labelHeight+$gap)+[Math]::Floor(($height-$h)/2))
          if($w -eq $frame.Width -and $h -eq $frame.Height){
            $graphics.DrawImageUnscaled($frame,$x,$y)
          } else {
            $box=New-Object Drawing.Rectangle $x,$y,$w,$h
            $graphics.DrawImage($frame,$box,0,0,$frame.Width,$frame.Height,[Drawing.GraphicsUnit]::Pixel)
          }
        } finally {$frame.Dispose()}
        if($timeline) {
          $label=$timeline.ReadLine()
          if($null -eq $label){throw 'Could not match each timestamp to a saved frame.'}
          $labelX=[int](($index % $columns)*($width+$gap)+3)
          $labelY=[int]([Math]::Floor($index / $columns)*($height+$layout.labelHeight+$gap)+$height+2)
          $graphics.DrawString($label,$font,[Drawing.Brushes]::White,[single]$labelX,[single]$labelY)
        }
      }
      if($timeline -and $null -ne $timeline.ReadLine()){throw 'Could not match each timestamp to a saved frame.'}
    } finally {$graphics.Dispose()}
    $sheet.Save($sheetPath,[Drawing.Imaging.ImageFormat]::Png)
  } finally {
    if($timeline){$timeline.Dispose()}
    if($font){$font.Dispose()}
    $sheet.Dispose()
  }
}
function Get-VideoFile([string]$path) {
  $file=Get-Item -LiteralPath $path
  if($file.PSIsContainer -or $file.PSProvider.Name -ne 'FileSystem'){throw 'Choose a local video file, not a folder.'}
  if($file.FullName.StartsWith('\\')){throw 'Copy the video to a local drive first.'}
  return $file
}

function Find-FFprobe([string]$ffmpeg) {
  $sibling=Join-Path (Split-Path -Parent $ffmpeg) 'ffprobe.exe'
  if(Test-Path -LiteralPath $sibling -PathType Leaf){return $sibling}
  $tool=Get-Command ffprobe.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if($tool){return $tool.Source}
}

function Read-VideoMetadata([string]$ffprobe,[string]$source) {
  if(-not $ffprobe){return}
  $process=New-Object Diagnostics.Process
  try {
    $p=$process.StartInfo
    $p.FileName=$ffprobe
    $p.UseShellExecute=$false
    $p.RedirectStandardOutput=$true
    $p.RedirectStandardError=$true
    $p.CreateNoWindow=$true
    # Match the video stream FFmpeg extracts. Do not count or decode frames in this check.
    $p.Arguments='-v error -select_streams V:0 -show_entries stream=width,height,avg_frame_rate,nb_frames,duration:stream_side_data=rotation:stream_tags=rotate:format=duration -of json -protocol_whitelist file -i "'+$source+'"'
    [void]$process.Start()
    $output=$process.StandardOutput.ReadToEndAsync()
    $errors=$process.StandardError.ReadToEndAsync()
    if(-not $process.WaitForExit(5000)){
      try {$process.Kill()} catch [InvalidOperationException] {}
      return
    }
    if($process.ExitCode -eq 0 -and $output.Wait(250)){
      return ($output.Result | ConvertFrom-Json)
    }
  } catch {
    # A failed probe is not proof that extraction will fail.
    return
  } finally {$process.Dispose()}
}

function Get-PositiveNumber($value) {
  [double]$number=0
  if([double]::TryParse([string]$value,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$number) -and
    $number -gt 0 -and -not [double]::IsInfinity($number)){return $number}
  return $null
}

function Get-SampleFilter {
  if(!$SampleSeconds){return}
  # Save the first real frame in each interval measured from the start.
  # Subtract timestamps before flooring to avoid accumulating drift after a late frame.
  $seconds=$SampleSeconds.ToString([Globalization.CultureInfo]::InvariantCulture)
  return "select=isnan(prev_selected_t)+if(isnan(t)\,0\,gt(floor((t-start_t)/$seconds+0.000000001)\,floor((prev_selected_t-start_t)/$seconds+0.000000001)))"
}

function Get-DecodedFrameCount([string]$ffmpeg,[string]$source) {
  Test-Cancelled
  # Match the stream and frame pacing used for extraction, including GIF and VFR.
  $lock=[IO.File]::Open($source,'Open','Read','Read')
  $process=New-Object Diagnostics.Process
  try {
    $p=$process.StartInfo
    $p.FileName=$ffmpeg
    $p.UseShellExecute=$false
    $p.CreateNoWindow=$true
    $p.RedirectStandardOutput=$true
    $p.RedirectStandardError=$true
    $filters=@(Get-SampleFilter)
    $vf=if($filters.Count){' -vf "'+($filters -join ',')+'"'}else{''}
    $inputOptions=if($filters.Count){' -reinit_filter 0'}else{''}
    $p.Arguments='-hide_banner -nostdin -loglevel error -xerror -abort_on empty_output -protocol_whitelist file'+$inputOptions+' -i "'+$source+'" -map 0:V:0'+$vf+' -fps_mode passthrough -nostats -stats_period 2 -progress pipe:1 -f null NUL'
    [void]$process.Start()
    $output=$process.StandardOutput.ReadToEndAsync()
    $errors=$process.StandardError.ReadToEndAsync()
    while(-not $process.WaitForExit(150)){Test-Cancelled}
    Test-Cancelled
    if($process.ExitCode -ne 0){throw ('Could not count video frames. '+$errors.Result.Trim())}
    $frames=[regex]::Matches($output.Result,'(?m)^frame= *([0-9]+)\r?$')
    if(!$frames.Count -or $output.Result -notmatch '(?m)^progress=end\r?$'){throw 'The frame count did not complete.'}
    $total=[long]$frames[$frames.Count-1].Groups[1].Value
    if($total -le 0){throw 'No video frames were found.'}
    return $total
  } finally {
    try { if(-not $process.HasExited){$process.Kill();$process.WaitForExit()} } catch [InvalidOperationException] {}
    $process.Dispose()
    $lock.Dispose()
  }
}

function Write-TimelineLabels([string]$Trace,[string]$Destination,[long]$Expected) {
  $reader=[IO.File]::OpenText($Trace)
  $writer=$null
  try {
    $writer=[IO.File]::CreateText($Destination)
    [long]$n=0
    $scale=$null
    while($null -ne ($line=$reader.ReadLine())){
      if($line -notmatch 'Parsed_showinfo_'){continue}
      if($line -match 'config in time_base:\s*([0-9]+)/([1-9][0-9]*)'){
        $scale=[decimal]$Matches[1] / [decimal]$Matches[2]
        continue
      }
      if($line -notmatch '\bn:\s*([0-9]+)\s+pts:\s*(\S+)\s+pts_time:'){continue}
      if(($n % 128) -eq 0){Test-Cancelled}
      if([long]$Matches[1] -ne $n){throw 'FFmpeg did not return timestamps in frame order.'}
      [long]$ticks=0
      $label='Time unknown'
      if($scale -and [long]::TryParse($Matches[2],[ref]$ticks) -and $ticks -ne [long]::MinValue){
        $seconds=$ticks*$scale
        if([Math]::Abs($seconds) -lt 360000000){
          $time=[TimeSpan]::FromTicks([long][Math]::Round([Math]::Abs($seconds)*[TimeSpan]::TicksPerSecond))
          $hours=[long][Math]::Floor($time.TotalHours)
          $label=('{0}{1:00}:{2:00}:{3:00}.{4:000}' -f $(if($seconds -lt 0){'-'}else{''}),$hours,$time.Minutes,$time.Seconds,$time.Milliseconds)
        }
      }
      $writer.WriteLine($label)
      $n++
    }
    if($n -ne $Expected){throw 'Could not match each timestamp to a saved frame.'}
  } finally {
    if($writer){$writer.Dispose()}
    $reader.Dispose()
    [IO.File]::Delete($Trace)
  }
}

function Get-Preflight($file,[string]$ffprobe,[long]$exactFrames=0) {
  $metadata=Read-VideoMetadata $ffprobe $file.FullName
  $stream=$metadata.streams | Select-Object -First 1
  $duration=Get-PositiveNumber $stream.duration
  if($stream -and -not $duration){$duration=Get-PositiveNumber $metadata.format.duration}
  $frames=Get-PositiveNumber $stream.nb_frames
  if(-not $frames -and $duration -and $stream.avg_frame_rate -match '^([0-9]+)/([1-9][0-9]*)$'){
    $fps=(Get-PositiveNumber $Matches[1]) / (Get-PositiveNumber $Matches[2])
    $frames=Get-PositiveNumber ([Math]::Ceiling($fps * $duration))
  }
  $sourceFrames=$frames
  if($SampleSeconds){$frames=if($duration){[Math]::Ceiling($duration/$SampleSeconds)}else{$null}}
  if($exactFrames -gt 0){$frames=$exactFrames}
  $width=Get-PositiveNumber $stream.width
  $height=Get-PositiveNumber $stream.height
  $rotation=$stream.side_data_list | Where-Object {$null -ne $_.rotation} | Select-Object -First 1
  [double]$angle=0
  $angleText=if($rotation){$rotation.rotation}else{$stream.tags.rotate}
  if([double]::TryParse([string]$angleText,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$angle) -and
    ([Math]::Abs($angle) % 180) -eq 90){$width,$height=$height,$width}
  $estimate=[ordered]@{sourceBytes=$file.Length; metadataAvailable=($null -ne $stream); durationSeconds=$duration; frames=$frames; contactSheet=$null}
  if($exactFrames -gt 0){$estimate.frameCountExact=$true}
  $warnings=@()
  if($file.Length -ge 1GB -or $duration -ge 300 -or $frames -ge 6000 -or ($sourceFrames * $width * $height) -ge 10000000000){
    $warnings+=[ordered]@{code='long_extraction'; message='Frame extraction may take a while and use more disk space.'}
  }
  if($frames -and $width -and $height) {
    if($frames -gt (8192L * 8192L)){
      $warnings+=[ordered]@{code='large_contact_sheet'; message='The estimated frame count is too high for one contact sheet.'}
    } else {
      $layout=$null
    try {$layout=Get-ContactSheetLayout $frames $width $height ([bool]$TimestampSheet)}
    catch {$warnings+=[ordered]@{code='large_contact_sheet';message=$_.Exception.Message}}
    if($layout){
      $estimate.contactSheet=[ordered]@{width=$layout.width; height=$layout.height}
      if(($layout.width * $layout.height) -ge 20000000) {
        $warnings+=[ordered]@{code='large_contact_sheet'; message="The contact sheet is estimated at $($layout.width) x $($layout.height) pixels. The PNG file size can vary."}
      }
    }
    }
  }
  return [ordered]@{estimate=$estimate; warnings=$warnings}
}


function Get-FrameName([long]$number,[string]$frameFormat) {
  return ('frame_{0:D9}.{1}' -f $number,$frameFormat)
}

function Get-HexDigest([IO.Stream]$stream) {
  $sha=[Security.Cryptography.SHA256]::Create()
  try { return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','') }
  finally { $sha.Dispose() }
}

function Test-PlainPath([string]$path,[bool]$directory=$false) {
  try {
    $attrs=[IO.File]::GetAttributes($path)
    return (-not ($attrs -band [IO.FileAttributes]::ReparsePoint) -and
      [bool]($attrs -band [IO.FileAttributes]::Directory) -eq $directory)
  } catch { return $false }
}

function Get-CheckedHash([string]$path) {
  if(-not (Test-PlainPath $path)){throw 'A required file is missing or is a link.'}
  $stream=[IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
  try { return (Get-HexDigest $stream) } finally { $stream.Dispose() }
}

function Write-HiddenText([string]$path,[string]$value,[bool]$append=$false) {
  $mode=if($append){[IO.FileMode]::Append}else{[IO.FileMode]::CreateNew}
  $writer=[IO.File]::Open($path,$mode,[IO.FileAccess]::Write,[IO.FileShare]::Read)
  try {
    $data=[Text.UTF8Encoding]::new($false).GetBytes($value)
    $writer.Write($data,0,$data.Length)
    $writer.Flush($true)
  } finally { $writer.Dispose() }
  if(-not $append){[IO.File]::SetAttributes($path,[IO.FileAttributes]::Hidden)}
}

function Get-ResumeState([string]$directory,$identity,[bool]$finished=$false) {
  if(-not (Test-PlainPath $directory $true)){return $null}
  try {
    $binding=Join-Path $directory '.VideoToFrames-source.json'
    $journal=Join-Path $directory '.VideoToFrames-frames.sha256'
    $sheetDigest=Join-Path $directory '.VideoToFrames-sheet.sha256'
    $sheet=Join-Path $directory 'contact-sheet.png'
    if(-not ((Test-PlainPath $binding) -and (Test-PlainPath $journal))){return $null}
    if([IO.FileInfo]::new($binding).Length -gt 8192){return $null}
    $old=[IO.File]::ReadAllText($binding) | ConvertFrom-Json
    if($old.recipe -ne $identity.recipe -or $old.sourcePathSha256 -cne $identity.sourcePathSha256 -or $old.sourceSha256 -cne $identity.sourceSha256 -or
      $old.format -ine $identity.format -or $old.ffmpegSha256 -cne $identity.ffmpegSha256 -or [int]$old.sampleSeconds -ne [int]$identity.sampleSeconds -or [bool]$old.timestampSheet -ne [bool]$identity.timestampSheet){return $null}
    [long]$count=0
    $reader=[IO.BinaryReader]::new([IO.File]::OpenRead($journal))
    try {
      while($true) {
        $record=$reader.ReadBytes(65)
        if($record.Length -ne 65 -or $record[64] -ne 10){break}
        $line=[Text.Encoding]::ASCII.GetString($record,0,64)
        if($line -cnotmatch '^[0-9A-F]{64}$'){break}
        $frame=Join-Path $directory (Get-FrameName ($count+1) $identity.format)
        if(-not (Test-PlainPath $frame) -or (Get-CheckedHash $frame) -cne $line){break}
        $count++
      }
    } finally { $reader.Dispose() }
    # Do not overwrite or skip any image that cannot be verified.
    [long]$found=0
    foreach($frame in [IO.Directory]::EnumerateFiles($directory,'frame_*.'+$identity.format)){$found++}
    if($found -ne $count){return $null}
    $sheetHash=$null
    if([IO.File]::Exists($sheet) -or [IO.Directory]::Exists($sheet)){
      if(-not (Test-PlainPath $sheetDigest) -or [IO.FileInfo]::new($sheetDigest).Length -ne 64){return $null}
      $sheetHash=[IO.File]::ReadAllText($sheetDigest)
      if((Get-CheckedHash $sheet) -cne $sheetHash){return $null}
    }
    if($finished -and (-not $sheetHash -or $count -eq 0 -or [IO.FileInfo]::new($journal).Length -ne (65*$count))){
      return $null
    }
    return @{count=$count; sheetHash=$sheetHash}
  } catch {return $null}
}

function Open-StageLock([string]$directory) {
  $path=Join-Path $directory '.VideoToFrames-lock'
  if([IO.File]::Exists($path) -and -not (Test-PlainPath $path)){throw 'The checkpoint lock is a link.'}
  return [IO.File]::Open($path,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
}

function Save-FrameProgress([string]$scratch,[string]$ready,[string]$frameFormat,[long]$count) {
  $moves=New-Object 'Collections.Generic.List[object]'
  $lines=New-Object Text.StringBuilder
  while($moves.Count -lt 128) {
    $name=Get-FrameName ($count+$moves.Count+1) $frameFormat
    $from=Join-Path $scratch $name
    if(-not [IO.File]::Exists($from)){break}
    [void]$lines.Append((Get-CheckedHash $from)).Append([char]10)
    $moves.Add(@{from=$from; to=(Join-Path $ready $name)})
  }
  if($moves.Count -gt 0) {
    # FFmpeg publishes complete frames in scratch. Flush their checksums first, then move them into the verified prefix.
    Write-HiddenText (Join-Path $ready '.VideoToFrames-frames.sha256') $lines.ToString() $true
    foreach($move in $moves){[IO.File]::Move($move.from,$move.to)}
  }
  return ($count+$moves.Count)
}

function New-ExtractionResult([string]$source,[string]$folder,[long]$count,[string]$status,[long]$reused,[string]$sourceHash) {
  $result=[ordered]@{ok=$true; video=$source; folder=$folder; frames=$count; format=$Format; contactSheet=(Join-Path $folder 'contact-sheet.png')}
  if($Resume){$result.resume=[ordered]@{status=$status; reusedFrames=$reused}}
  if($RecycleSource){$result._sourceHash=$sourceHash}
  return $result
}

function Invoke-Extraction($file,[string]$ffmpeg,[string]$ffmpegHash,[bool]$resumePartial) {
  $source=$file.FullName
  $stage=$null; $lease=$null; $sourceStream=$null; $scratch=$null; $ready=$null; $verified=$null
  $reused=0L; $count=0L; $folder=$null; $timeline=$null
  try {
    Test-Cancelled
    $parent=$file.DirectoryName
    $stem=$file.BaseName+'_frames'
    # Prevent edits and replacements between the source hash and FFmpeg's read.
    $sourceStream=[IO.File]::Open($source,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    $pathStream=[IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($source))
    try { $pathHash=Get-HexDigest $pathStream } finally { $pathStream.Dispose() }
    $identity=[ordered]@{recipe=1; sourcePathSha256=$pathHash; format=$Format; sourceSha256=(Get-HexDigest $sourceStream); ffmpegSha256=$ffmpegHash}
    if($SampleSeconds){$identity.sampleSeconds=$SampleSeconds}
    if($TimestampSheet){$identity.timestampSheet=$true}
    if($resumePartial) {
      $candidates=Get-ChildItem -LiteralPath $parent -Directory -Force | Sort-Object @{Expression='LastWriteTimeUtc';Descending=$true},FullName
      foreach($candidate in $candidates) {
        if($candidate.Name -notmatch '^\.VideoToFrames-partial-[0-9a-f]{32}$' -or -not (Test-PlainPath $candidate.FullName $true)){continue}
        $candidateReady=Join-Path $candidate.FullName 'ready'
        if(-not [IO.File]::Exists((Join-Path $candidateReady '.VideoToFrames-source.json'))){continue}
        try { $candidateLock=Open-StageLock $candidate.FullName } catch { continue }
        $verified=Get-ResumeState $candidateReady $identity
        if($verified -and $verified.count -gt 0){
          $stage=$candidate.FullName; $ready=$candidateReady; $lease=$candidateLock
          $count=$reused=$verified.count
          Write-ProgressEvent 'frames' $count
          # A power loss can leave a journal entry for an image that was not moved. Drop only the uncommitted tail.
          $progress=[IO.File]::OpenWrite((Join-Path $ready '.VideoToFrames-frames.sha256'))
          try { $progress.SetLength(65*$count); $progress.Flush($true) } finally {$progress.Dispose()}
          break
        }
        $candidateLock.Dispose()
      }
      if(-not $stage -and $Resume) {
        $pattern='^'+[regex]::Escape($stem)+'(?:-[0-9]+)?$'
        foreach($candidate in $candidates) {
          if($candidate.Name -notmatch $pattern){continue}
          $verified=Get-ResumeState $candidate.FullName $identity $true
          if($verified) {
            if(-not $Json){Write-Host "Already saved and verified: $($file.Name)."}
            Write-ProgressEvent 'frames' $verified.count
            return (New-ExtractionResult $source $candidate.FullName $verified.count 'completed' $verified.count $identity.sourceSha256)
          }
        }
      }
    }
    if(-not $stage) {
      $stage=Join-Path $parent ('.VideoToFrames-partial-'+[Guid]::NewGuid().ToString('N'))
      $ready=Join-Path $stage 'ready'
      [void][IO.Directory]::CreateDirectory($ready)
      $lease=Open-StageLock $stage
      Write-HiddenText (Join-Path $ready '.VideoToFrames-source.json') ($identity | ConvertTo-Json -Compress)
      Write-HiddenText (Join-Path $ready '.VideoToFrames-frames.sha256') ''
    }
    # Each process writes to its own scratch folder. An old FFmpeg process cannot write into a resumed run.
    $scratch=Join-Path $stage ('attempt-'+[Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($scratch)
    if(-not $Json){
      if($reused){Write-Host "Resuming $($file.Name) after $reused verified frames."}
      else {Write-Host "Extracting $($file.Name)."}
    }
    if(-not $verified.sheetHash -or -not $reused){
      $process=New-Object Diagnostics.Process
      $p=$process.StartInfo
      $p.FileName=$ffmpeg
      $p.WorkingDirectory=$scratch
      $p.UseShellExecute=$false
      $p.RedirectStandardError=$true
      $p.CreateNoWindow=$true
      $flags=if($Format -eq 'jpg'){'-q:v 2'}else{'-compression_level 3'}
      # Decode from the start. Frame numbers (not time offsets) keep variable-rate video and GIF frames in order.
      $filters=@(Get-SampleFilter)
      $level='error'; $trace=$null; $drain=$null; $log=$null
      if($TimestampSheet){
        # Capture selected-frame times in the extraction pass, before the
        # resume filter skips frames that were already saved.
        $filters+='showinfo=checksum=0'
        $level='info'
        $timeline=Join-Path $scratch 'timestamps.txt'
      }
      if($count){$filters+='select=gte(n\,'+$count+')'}
      $skip=if($filters.Count){' -vf "'+($filters -join ',')+'"'}else{''}
      $inputOptions=if($filters.Count){' -reinit_filter 0'}else{''}
      $requireFrames=if($count){''}else{' -abort_on empty_output'}
      $p.Arguments='-hide_banner -nostdin -loglevel '+$level+' -xerror'+$requireFrames+' -n -protocol_whitelist file'+$inputOptions+' -i "'+$source+'" -map 0:V:0'+$skip+' -fps_mode passthrough '+$flags+' -atomic_writing 1 -start_number '+($count+1)+' frame_%09d.'+$Format
      try {
        if($timeline){$trace=[IO.File]::Create($timeline+'.trace')}
        [void]$process.Start()
        if($trace){$drain=$process.StandardError.BaseStream.CopyToAsync($trace)}
        else {$log=$process.StandardError.ReadToEndAsync()}
        do {
          $finished=$process.WaitForExit(150)
          Test-Cancelled
          do {
            $before=$count
            $count=Save-FrameProgress $scratch $ready $Format $count
            if($ProgressEvents -and $count -gt $before){Write-ProgressEvent 'frames' $count}
          } while(($count-$before) -eq 128)
        } while(-not $finished)
        if($process.ExitCode -ne 0){
          $detail=if($log){$log.Result.Trim()}else{'Extraction with timestamps did not finish.'}
          throw ('FFmpeg could not extract the video. '+$detail)
        }
      } finally {
        try { if(-not $process.HasExited){$process.Kill();$process.WaitForExit()} } catch [InvalidOperationException] {}
        try {if($drain){[void]$drain.GetAwaiter().GetResult()}}
        finally {
          if($trace){$trace.Dispose()}
          $process.Dispose()
        }
      }
    }
    if($count -eq 0){throw 'No video frames were found.'}
    $sheet=Join-Path $ready 'contact-sheet.png'
    if(-not $verified.sheetHash -or -not $reused) {
      Write-ProgressEvent 'sheet' $count
      if(-not $Json){Write-Host 'Making the contact sheet.'}
      try {
        $temporarySheet=Join-Path $scratch 'contact-sheet.png'
        $sheetDigest=Join-Path $ready '.VideoToFrames-sheet.sha256'
        if($timeline){Write-TimelineLabels ($timeline+'.trace') $timeline $count}
        New-ContactSheet $ready $Format $count $temporarySheet $timeline
        if([IO.File]::Exists($sheetDigest)){
          # A previous process wrote the checksum but did not publish the sheet.
          if(-not (Test-PlainPath $sheetDigest) -or [IO.File]::Exists($sheet)){throw 'The saved contact sheet is not verified.'}
          [IO.File]::Delete($sheetDigest)
        }
        Write-HiddenText $sheetDigest (Get-CheckedHash $temporarySheet)
        [IO.File]::Move($temporarySheet,$sheet)
      } catch { throw "The frames were extracted, but the contact sheet could not be saved. $($_.Exception.Message)" }
    }
    Test-Cancelled
    $suffix=1
    while($true) {
      $name=if($suffix -eq 1){$stem}else{"$stem-$suffix"}
      $candidate=Join-Path $parent $name
      if(-not ([IO.Directory]::Exists($candidate) -or [IO.File]::Exists($candidate))) {
        try { [IO.Directory]::Move($ready,$candidate); $folder=$candidate; break }
        catch [IO.IOException] {
          if(-not ([IO.Directory]::Exists($candidate) -or [IO.File]::Exists($candidate))){throw}
        }
      }
      $suffix++
    }
    $status=if($reused){'continued'}else{'new'}
    return (New-ExtractionResult $source $folder $count $status $reused $identity.sourceSha256)
  } catch {
    $message=$_.Exception.Message
    if($stage -and $count -eq 0 -and $ready -and [IO.Directory]::Exists($ready) -and -not @(Get-ChildItem -LiteralPath $ready -Force -Filter 'frame_*').Count) {
      # Empty failures keep their existing contract. Only remove our own, known metadata files.
      foreach($name in @('.VideoToFrames-source.json','.VideoToFrames-frames.sha256')){
        try { [IO.File]::Delete((Join-Path $ready $name)) } catch {}
      }
      try { [IO.Directory]::Delete($ready,$false) } catch {}
    }
    $partial=if($stage -and [IO.Directory]::Exists($ready)){$stage}else{$null}
    $result=[ordered]@{ok=$false; video=$source; error=$message; partialFolder=$partial}
    if($Resume){$result.resume=[ordered]@{status='failed'; reusedFrames=$reused}}
    return $result
  } finally {
    if($sourceStream){$sourceStream.Dispose()}
    if($lease){$lease.Dispose()}
    if($timeline){
      try {[IO.File]::Delete($timeline); [IO.File]::Delete($timeline+'.trace')} catch {}
    }
    if($scratch){try { [IO.Directory]::Delete($scratch,$false) } catch {}}
    if($stage -and ($folder -or -not [IO.Directory]::Exists($ready))){
      try { [IO.File]::Delete((Join-Path $stage '.VideoToFrames-lock')); [IO.Directory]::Delete($stage,$false) } catch {}
    }
  }
}


$ffmpegLease=$null
try {
  if($CountFrames -and -not $Preflight){throw 'Use -CountFrames with -Preflight.'}
  if($ProgressEvents -and (-not $Json -or (-not $PSBoundParameters.ContainsKey('Video') -and -not $PSBoundParameters.ContainsKey('BatchList')))){
    throw 'Use -ProgressEvents with -Json and a video or batch list.'
  }
  if($ProgressEvents -and $env:VTF_GUI_CANCEL -match '^Local\\VideoToFrames-[0-9a-f]{32}$'){
    $cancelSignal=[Threading.EventWaitHandle]::OpenExisting($env:VTF_GUI_CANCEL)
  }
  if($RecycleSource -and ($Preflight -or (-not $PSBoundParameters.ContainsKey('Video') -and -not $PSBoundParameters.ContainsKey('BatchList')))){
    throw 'Use -RecycleSource only for extraction with -Video or -BatchList.'
  }
  $batch=$PSBoundParameters.ContainsKey('BatchList')
  $picker=-not $PSBoundParameters.ContainsKey('Video') -and -not $batch -and -not ($Json -or $Preflight -or $WarnLarge)
  if($batch) {
    if($PSBoundParameters.ContainsKey('Video')){throw 'Use -Video or -BatchList, not both.'}
    $listFile=Get-VideoFile $BatchList
    $text=[IO.File]::ReadAllText($listFile.FullName).Trim()
    if(-not ($text.StartsWith('[') -and $text.EndsWith(']'))){throw 'The batch list must be a JSON array of video paths.'}
    # Wrap the array to preserve order and correctly detect a one-item or empty array in PowerShell 5.1.
    $list=('{"videos":'+$text+'}') | ConvertFrom-Json
    if(@($list.PSObject.Properties).Count -ne 1 -or $list.videos -isnot [array] -or $list.videos.Count -eq 0){
      throw 'The batch list must be a nonempty JSON array of video paths.'
    }
    $inputs=$list.videos
    foreach($item in $inputs) {
      if($item -isnot [string] -or [string]::IsNullOrWhiteSpace($item)){throw 'Each batch list entry must be a nonempty video path.'}
    }
  } elseif($picker) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog=New-Object System.Windows.Forms.OpenFileDialog
    try {
      $dialog.Title='VideoToFrames: Choose videos or GIFs'
      $dialog.Filter='Videos and GIFs|*.mp4;*.mov;*.mkv;*.avi;*.webm;*.m4v;*.wmv;*.mpg;*.mpeg;*.m2ts;*.mts;*.ts;*.gif|All files|*.*'
      $dialog.Multiselect=$true
      if($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK){exit 0}
      $inputs=$dialog.FileNames
      $batch=$inputs.Count -gt 1
    } finally {$dialog.Dispose()}
  } else {
    if([string]::IsNullOrWhiteSpace($Video)){
      if($Json -and -not ($WarnLarge -or $Preflight)){throw '-Video is required in JSON mode. Use -BatchList for multiple videos.'}
      throw 'Specify an input with -Video or -BatchList.'
    }
    $inputs=@($Video)
  }
  if($WarnLarge -and $SkipLargeWarnings){throw 'Use -WarnLarge or -SkipLargeWarnings, not both.'}
  if($Preflight -and $Resume){throw 'Use -Preflight to check inputs or -Resume to extract frames, not both.'}
  $check=$WarnLarge -or $Preflight -or ($picker -and -not $SkipLargeWarnings)
  $ffmpeg=Find-FFmpeg
  $ffprobe=if($check){Find-FFprobe $ffmpeg}
  $jobs=@(foreach($inputPath in $inputs){
    try {
      $file=Get-VideoFile $inputPath
      $exact=if($CountFrames){Get-DecodedFrameCount $ffmpeg $file.FullName}else{0}
      if($CountFrames){Test-Cancelled}
      $plan=if($check){Get-Preflight $file $ffprobe $exact}
      if($CountFrames){Test-Cancelled}
      @{file=$file; plan=$plan}
    } catch {
      $failedSource=if($batch){$inputPath}else{$null}
      @{result=[ordered]@{ok=$false; video=$failedSource; error=$_.Exception.Message; partialFolder=$null}}
    }
  })

  if($check -and -not $Json) {
    $notices=@(foreach($job in $jobs){
      if($job.plan.warnings.Count -gt 0){
        $messages=$job.plan.warnings | ForEach-Object {$_.message}
        "$($job.file.Name): $($messages -join ' ')"
      }
    })
    if($picker -and $notices.Count -gt 0) {
      $shown=@($notices | Select-Object -First 8)
      if($shown.Count -lt $notices.Count){$shown+="$($notices.Count - $shown.Count) more videos have warnings."}
      $message=($shown -join "`n`n")+"`n`nNo frames have been saved. Continue?"
      $answer=[System.Windows.Forms.MessageBox]::Show($message,'VideoToFrames: Check large jobs',
        [System.Windows.Forms.MessageBoxButtons]::OKCancel,[System.Windows.Forms.MessageBoxIcon]::Warning,
        [System.Windows.Forms.MessageBoxDefaultButton]::Button2)
      if($answer -ne [System.Windows.Forms.DialogResult]::OK){exit 0}
    } else {
      foreach($notice in $notices){[Console]::Error.WriteLine("Warning: $notice")}
    }
  }

  $ffmpegHash=$null
  if(-not $Preflight -and @($jobs | Where-Object {$_.file}).Count){
    $ffmpegLeases=New-Object 'Collections.Generic.List[System.IO.FileStream]'
    $ffmpegHash=Get-FFmpegFingerprint $ffmpeg $ffmpegLeases
  }
  $results=New-Object 'Collections.Generic.List[object]'
  $activeJob=0
  foreach($job in $jobs) {
    $activeJob++
    if($job.result){$result=$job.result}
    elseif($Preflight){$result=[ordered]@{ok=$true; video=$job.file.FullName}}
    else {$result=Invoke-Extraction $job.file $ffmpeg $ffmpegHash ($Resume -or $picker)}
    if($RecycleSource){
      $result.sourceRecycled=$false
      if($result.ok){
        try {
          Test-Cancelled
          if(-not $result._sourceHash -or -not (Test-Path -LiteralPath $result.contactSheet -PathType Leaf)){
            throw 'The extracted output could not be verified.'
          }
          if(-not ('VideoToFrames.SourceRecycler' -as [type])){
            Add-Type -Path (Join-Path $PSScriptRoot 'RecycleSource.cs')
          }
          [VideoToFrames.SourceRecycler]::Recycle($result.video,$result._sourceHash)
          $result.sourceRecycled=$true
        } catch {
          $result.sourceRecycleError=$_.Exception.GetBaseException().Message
        } finally {
          $result.Remove('_sourceHash')
        }
      }
    }
    if(($WarnLarge -or $Preflight) -and $job.plan) {
      $result.estimate=$job.plan.estimate
      $result.warnings=@($job.plan.warnings | Where-Object {$null -ne $_})
    }
    if(-not $Json){Write-Result $result}
    $results.Add($result)
  }
  $failed=@($results | Where-Object {-not $_.ok}).Count
  if($Json) {
    if($batch){[ordered]@{ok=($failed -eq 0); total=$results.Count; succeeded=($results.Count-$failed); failed=$failed; results=$results.ToArray()} | ConvertTo-Json -Depth 6 -Compress}
    else {$results[0] | ConvertTo-Json -Depth 6 -Compress}
  } elseif($batch) {
    $action=if($Preflight){'Checked'}else{'Saved frames for'}
    Write-Output "$action $($results.Count-$failed) of $($results.Count) videos. Failed: $failed."
  }
  if($failed -gt 0){exit 1}
  exit 0
} catch {
  $result=[ordered]@{ok=$false; video=$null; error=$_.Exception.Message; partialFolder=$null}
  if($Json){$result | ConvertTo-Json -Compress}else{Write-Result $result}
  exit 1
} finally {
  foreach($lease in $ffmpegLeases){$lease.Dispose()}
  if($cancelSignal){$cancelSignal.Dispose()}
}
