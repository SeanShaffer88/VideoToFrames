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
  [switch]$Resume,
  [switch]$Help
)
$ErrorActionPreference='Stop'
if($Help) {
  'Usage: .\VideoToFrames.ps1 [-Video <file> | -BatchList <videos.json>] [-Format png|jpg] [-FFmpegPath <ffmpeg.exe>] [-Json]'
  'Use -WarnLarge for warnings in a command. Use -Preflight to check a job without saving frames.'
  'Use -Resume with -Video or -BatchList to reuse verified frames or a verified completed result.'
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
function Get-ContactSheetLayout([long]$frameCount,[int]$frameWidth,[int]$frameHeight) {
  $maxSide=8192
  $columns=[int][Math]::Ceiling([Math]::Sqrt($frameCount))
  $rows=[int][Math]::Ceiling($frameCount / $columns)
  if($columns -gt $maxSide -or $rows -gt $maxSide){throw 'There are too many frames for one contact sheet.'}
  $slotWidth=[int][Math]::Floor($maxSide / $columns)
  $slotHeight=[int][Math]::Floor($maxSide / $rows)
  $gap=if([Math]::Min($slotWidth,$slotHeight) -ge 16){2}else{0}
  $widthLimit=[Math]::Min(320,$slotWidth-$gap)
  $heightLimit=[Math]::Min(240,$slotHeight-$gap)
  $scale=[Math]::Min(1.0,[Math]::Min($widthLimit / $frameWidth,$heightLimit / $frameHeight))
  $width=[int][Math]::Max(1,[Math]::Floor($frameWidth * $scale))
  $height=[int][Math]::Max(1,[Math]::Floor($frameHeight * $scale))
  return @{columns=$columns; rows=$rows; tileWidth=$width; tileHeight=$height; gap=$gap
    width=$columns*$width+($columns-1)*$gap; height=$rows*$height+($rows-1)*$gap}
}

function New-ContactSheet([string]$directory,[string]$frameFormat,[long]$frameCount,[string]$sheetPath) {
  # Keep one decoded frame in memory. Bound the output even for long videos.
  Add-Type -AssemblyName System.Drawing
  $first=[Drawing.Image]::FromFile((Join-Path $directory ('frame_000000001.'+$frameFormat)))
  try {
    $layout=Get-ContactSheetLayout $frameCount $first.Width $first.Height
  } finally {$first.Dispose()}
  $columns=$layout.columns; $width=$layout.tileWidth; $height=$layout.tileHeight; $gap=$layout.gap

  $sheet=New-Object Drawing.Bitmap $layout.width,$layout.height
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
    $sheet.Save($sheetPath,[Drawing.Imaging.ImageFormat]::Png)
  } finally {$sheet.Dispose()}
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

function Get-Preflight($file,[string]$ffprobe) {
  $metadata=Read-VideoMetadata $ffprobe $file.FullName
  $stream=$metadata.streams | Select-Object -First 1
  $duration=Get-PositiveNumber $stream.duration
  if($stream -and -not $duration){$duration=Get-PositiveNumber $metadata.format.duration}
  $frames=Get-PositiveNumber $stream.nb_frames
  if(-not $frames -and $duration -and $stream.avg_frame_rate -match '^([0-9]+)/([1-9][0-9]*)$'){
    $fps=(Get-PositiveNumber $Matches[1]) / (Get-PositiveNumber $Matches[2])
    $frames=Get-PositiveNumber ([Math]::Ceiling($fps * $duration))
  }
  $width=Get-PositiveNumber $stream.width
  $height=Get-PositiveNumber $stream.height
  $rotation=$stream.side_data_list | Where-Object {$null -ne $_.rotation} | Select-Object -First 1
  [double]$angle=0
  $angleText=if($rotation){$rotation.rotation}else{$stream.tags.rotate}
  if([double]::TryParse([string]$angleText,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$angle) -and
    ([Math]::Abs($angle) % 180) -eq 90){$width,$height=$height,$width}
  $estimate=[ordered]@{sourceBytes=$file.Length; metadataAvailable=($null -ne $stream); durationSeconds=$duration; frames=$frames; contactSheet=$null}
  $warnings=@()
  if($file.Length -ge 1GB -or $duration -ge 300 -or $frames -ge 6000 -or ($frames * $width * $height) -ge 10000000000){
    $warnings+=[ordered]@{code='long_extraction'; message='Frame extraction may take a while and use more disk space.'}
  }
  if($frames -and $width -and $height) {
    if($frames -gt (8192L * 8192L)){
      $warnings+=[ordered]@{code='large_contact_sheet'; message='The estimated frame count is too high for one contact sheet.'}
    } else {
      $layout=Get-ContactSheetLayout $frames $width $height
      $estimate.contactSheet=[ordered]@{width=$layout.width; height=$layout.height}
      if(($layout.width * $layout.height) -ge 20000000) {
        $warnings+=[ordered]@{code='large_contact_sheet'; message="The contact sheet is estimated at $($layout.width) x $($layout.height) pixels. The PNG file size can vary."}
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
      $old.format -ine $identity.format -or $old.ffmpegSha256 -cne $identity.ffmpegSha256){return $null}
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

function New-ExtractionResult([string]$source,[string]$folder,[long]$count,[string]$status,[long]$reused) {
  $result=[ordered]@{ok=$true; video=$source; folder=$folder; frames=$count; format=$Format; contactSheet=(Join-Path $folder 'contact-sheet.png')}
  if($Resume){$result.resume=[ordered]@{status=$status; reusedFrames=$reused}}
  return $result
}

function Invoke-Extraction($file,[string]$ffmpeg,[string]$ffmpegHash,[bool]$resumePartial) {
  $source=$file.FullName
  $stage=$null; $lease=$null; $sourceStream=$null; $scratch=$null; $ready=$null; $verified=$null
  $reused=0L; $count=0L; $folder=$null
  try {
    $parent=$file.DirectoryName
    $stem=$file.BaseName+'_frames'
    # Prevent edits and replacements between the source hash and FFmpeg's read.
    $sourceStream=[IO.File]::Open($source,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    $pathStream=[IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($source))
    try { $pathHash=Get-HexDigest $pathStream } finally { $pathStream.Dispose() }
    $identity=[ordered]@{recipe=1; sourcePathSha256=$pathHash; format=$Format; sourceSha256=(Get-HexDigest $sourceStream); ffmpegSha256=$ffmpegHash}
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
            return (New-ExtractionResult $source $candidate.FullName $verified.count 'completed' $verified.count)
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
      $skip=if($count){' -vf "select=gte(n\,'+$count+')"'}else{''}
      $inputOptions=if($count){' -reinit_filter 0'}else{''}
      $requireFrames=if($count){''}else{' -abort_on empty_output'}
      $p.Arguments='-hide_banner -nostdin -loglevel error -xerror'+$requireFrames+' -n -protocol_whitelist file'+$inputOptions+' -i "'+$source+'" -map 0:V:0'+$skip+' -fps_mode passthrough '+$flags+' -atomic_writing 1 -start_number '+($count+1)+' frame_%09d.'+$Format
      try {
        [void]$process.Start()
        $log=$process.StandardError.ReadToEndAsync()
        do {
          $finished=$process.WaitForExit(150)
          do {
            $before=$count
            $count=Save-FrameProgress $scratch $ready $Format $count
          } while(($count-$before) -eq 128)
        } while(-not $finished)
        if($process.ExitCode -ne 0){throw ('FFmpeg could not extract the video. '+$log.Result.Trim())}
      } finally {
        try { if(-not $process.HasExited){$process.Kill();$process.WaitForExit()} } catch [InvalidOperationException] {}
        $process.Dispose()
      }
    }
    if($count -eq 0){throw 'No video frames were found.'}
    $sheet=Join-Path $ready 'contact-sheet.png'
    if(-not $verified.sheetHash -or -not $reused) {
      if(-not $Json){Write-Host 'Making the contact sheet.'}
      try {
        $temporarySheet=Join-Path $scratch 'contact-sheet.png'
        $sheetDigest=Join-Path $ready '.VideoToFrames-sheet.sha256'
        New-ContactSheet $ready $Format $count $temporarySheet
        if([IO.File]::Exists($sheetDigest)){
          # A previous process wrote the checksum but did not publish the sheet.
          if(-not (Test-PlainPath $sheetDigest) -or [IO.File]::Exists($sheet)){throw 'The saved contact sheet is not verified.'}
          [IO.File]::Delete($sheetDigest)
        }
        Write-HiddenText $sheetDigest (Get-CheckedHash $temporarySheet)
        [IO.File]::Move($temporarySheet,$sheet)
      } catch { throw "The frames were extracted, but the contact sheet could not be saved. $($_.Exception.Message)" }
    }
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
    return (New-ExtractionResult $source $folder $count $status $reused)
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
    if($scratch){try { [IO.Directory]::Delete($scratch,$false) } catch {}}
    if($stage -and ($folder -or -not [IO.Directory]::Exists($ready))){
      try { [IO.File]::Delete((Join-Path $stage '.VideoToFrames-lock')); [IO.Directory]::Delete($stage,$false) } catch {}
    }
  }
}


$ffmpegLease=$null
try {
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
      $plan=if($check){Get-Preflight $file $ffprobe}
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
  foreach($job in $jobs) {
    if($job.result){$result=$job.result}
    elseif($Preflight){$result=[ordered]@{ok=$true; video=$job.file.FullName}}
    else {$result=Invoke-Extraction $job.file $ffmpeg $ffmpegHash ($Resume -or $picker)}
    if($WarnLarge -or $Preflight) {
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
}
