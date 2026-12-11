#requires -Version 5.1
param([string]$FFmpegPath)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Drawing
if ($FFmpegPath) {
  $ffmpeg=(Get-Item -LiteralPath $FFmpegPath).FullName
} else {
  $ffmpeg='C:\FFmpeg\bin\ffmpeg.exe'
  if(-not(Test-Path -LiteralPath $ffmpeg)){ $ffmpeg=(Get-Command ffmpeg.exe -CommandType Application).Source }
}
$ffprobe=Join-Path (Split-Path -Parent $ffmpeg) 'ffprobe.exe'
$extractor=Join-Path $PSScriptRoot 'VideoToFrames.ps1'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('VideoToFrames-test-'+[Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixture)
function Check($ok,[string]$message){ if(-not $ok){throw $message}; Write-Output "PASS: $message" }
function Extract([string]$source,[string]$format='png',[int]$expected=0){
  $raw=& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $extractor -Video $source -Format $format -FFmpegPath $ffmpeg -Json
  $code=$LASTEXITCODE
  if($code -ne $expected){throw "Wrong exit code $code (expected $expected). $raw"}
  return ($raw | ConvertFrom-Json)
}
function Run-Json([int]$expected,[string[]]$switches){
  $raw=& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $extractor -FFmpegPath $ffmpeg -Json @switches
  $code=$LASTEXITCODE
  if($code -ne $expected){throw "Wrong exit code $code (expected $expected). $raw"}
  return ($raw | ConvertFrom-Json)
}
function Write-Batch([string]$path,[string[]]$videos){
  [IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $videos),(New-Object Text.UTF8Encoding $false))
}
function New-InterruptedState($complete,[int]$keep,[switch]$Move){
  $stage=Join-Path $fixture ('.VideoToFrames-partial-'+[Guid]::NewGuid().ToString('N'))
  $ready=Join-Path $stage 'ready'
  [void][IO.Directory]::CreateDirectory($stage)
  if($Move){[IO.Directory]::Move($complete.folder,$ready)}
  else {Copy-Item -LiteralPath $complete.folder -Destination $ready -Recurse -Force}
  foreach($i in (($keep+1)..$complete.frames)){
    if($i -gt $keep){[IO.File]::Delete((Join-Path $ready ('frame_{0:D9}.{1}' -f $i,$complete.format)))}
  }
  # Leave a recorded but unmoved frame plus a cut-off journal record, as a power loss can do.
  $journal=Join-Path $ready '.VideoToFrames-frames.sha256'
  $stream=[IO.File]::OpenWrite($journal)
  try {
    $stream.SetLength(($keep+1)*65)
    $stream.Position=$stream.Length
    $stream.WriteByte(65)
  } finally {$stream.Dispose()}
  [IO.File]::Delete((Join-Path $ready '.VideoToFrames-sheet.sha256'))
  [IO.File]::Delete((Join-Path $ready 'contact-sheet.png'))
  return $ready
}

function Check-ContactSheet($result,[int]$columns,[int]$rows,[int]$cellWidth,[int]$cellHeight){
  Check ($result.contactSheet -eq (Join-Path $result.folder 'contact-sheet.png')) 'JSON names the contact sheet'
  $sheet=New-Object Drawing.Bitmap $result.contactSheet
  try {
    Check ($sheet.Width -eq ($columns*$cellWidth+2*($columns-1)) -and $sheet.Height -eq ($rows*$cellHeight+2*($rows-1))) 'The sheet fits the frame grid without stretching'
    for($i=0;$i -lt $result.frames;$i++){
      $path=Join-Path $result.folder ('frame_{0:D9}.{1}' -f ($i+1),$result.format)
      $frame=New-Object Drawing.Bitmap $path
      try {
        $left=($i % $columns)*($cellWidth+2)
        $top=[int][Math]::Floor($i / $columns)*($cellHeight+2)
        foreach($pixel in @(@(6,8),@(16,27),@(33,26),@(46,18),@(56,31))){
          $x=$pixel[0];$y=$pixel[1]
          if($sheet.GetPixel($left+$x,$top+$y).ToArgb() -ne $frame.GetPixel($x,$y).ToArgb()){
            throw "Frame $($i+1) is missing or in the wrong cell."
          }
        }
      } finally {$frame.Dispose()}
    }
    if($result.frames -lt $columns*$rows){
      Check ($sheet.GetPixel($sheet.Width-1,$sheet.Height-1).ToArgb() -eq [Drawing.Color]::FromArgb(24,24,24).ToArgb()) 'Unused cells stay blank'
    }
    Write-Output 'PASS: The sheet contains every frame in sequence'
  } finally {$sheet.Dispose()}
}
try {
  $clip=Join-Path $fixture ('RC [%] caf'+[char]0x00e9+'.mkv')
  # Irregular gaps: retain source frame numbers 0, 1, 4, 5, 6, and 9.
  & $ffmpeg -nostdin -loglevel error -y -f lavfi -i 'testsrc=size=64x48:rate=10:duration=1' -vf 'select=lt(mod(n\,5)\,2)+eq(mod(n\,5)\,4)' -fps_mode passthrough -c:v ffv1 $clip
  if($LASTEXITCODE -ne 0){throw 'Fixture generation failed'}
  $hash=(Get-FileHash -LiteralPath $clip).Hash
  $times=@(& $ffprobe -v error -select_streams v:0 -show_entries frame=best_effort_timestamp -of csv=p=0 $clip)
  Check (($times -join ',') -eq '0,100,400,500,600,900') 'Fixture has six irregularly spaced frames'
  $a=Extract $clip
  Check ($a.ok -and $a.frames -eq 6 -and (Split-Path -Parent $a.folder) -eq $fixture) 'All six frames are saved beside the video'
  Check (($a.PSObject.Properties.Name -join ',') -eq 'ok,video,folder,frames,format,contactSheet') 'Default single-video JSON is unchanged'
  $actual=@(Get-ChildItem -LiteralPath $a.folder -Filter 'frame_*.png' -File | Sort-Object Name | ForEach-Object Name)
  Check (($actual -join ',') -eq ((1..6 | ForEach-Object { 'frame_{0:D9}.png' -f $_ }) -join ',')) 'Frames have sequential filenames'
  Push-Location -LiteralPath $a.folder
  try {
    $src=@(& $ffmpeg -v error -i $clip -map 0:V:0 -pix_fmt rgb24 -fps_mode passthrough -f framehash '-' | Where-Object {$_ -notmatch '^#'} | ForEach-Object { ($_ -split ',')[-1].Trim() })
    $out=@(& $ffmpeg -v error -i 'frame_%09d.png' -pix_fmt rgb24 -f framehash '-' | Where-Object {$_ -notmatch '^#'} | ForEach-Object { ($_ -split ',')[-1].Trim() })
  } finally { Pop-Location }
  Check ($src.Count -eq 6 -and ($src -join ',') -eq ($out -join ',')) 'All PNG pixels match the source frames in order'
  Check-ContactSheet $a 3 2 64 48
  $sheetHash=(Get-FileHash -LiteralPath $a.contactSheet).Hash
  $b=Extract $clip jpg
  Check ($b.ok -and $b.frames -eq 6 -and $b.folder -eq ($a.folder+'-2') -and (Test-Path -LiteralPath (Join-Path $b.folder 'frame_000000006.jpg'))) 'JPEG rerun creates a separate folder'
  Check-ContactSheet $b 3 2 64 48
  Check ((Get-FileHash -LiteralPath $a.contactSheet).Hash -eq $sheetHash) 'Rerunning does not overwrite the first sheet'
  $odd=Join-Path $fixture 'five.mkv'
  & $ffmpeg -nostdin -loglevel error -y -i $clip -frames:v 5 -fps_mode passthrough -c:v ffv1 $odd
  if($LASTEXITCODE -ne 0){throw 'Five-frame fixture generation failed'}
  $five=Extract $odd
  Check ($five.frames -eq 5) 'The odd-frame fixture has five frames'
  Check-ContactSheet $five 3 2 64 48
  $wide=Join-Path $fixture 'wide.mkv'
  & $ffmpeg -nostdin -loglevel error -y -f lavfi -i 'testsrc=size=1280x720:rate=1:duration=2' -c:v ffv1 $wide
  if($LASTEXITCODE -ne 0){throw 'Wide fixture generation failed'}
  $large=Extract $wide
  $scaled=New-Object Drawing.Bitmap $large.contactSheet
  try {Check ($large.frames -eq 2 -and $scaled.Width -eq 642 -and $scaled.Height -eq 180) 'Large frames are reduced proportionally to thumbnail size'}
  finally {$scaled.Dispose()}
  Check ($hash -eq (Get-FileHash -LiteralPath $clip).Hash) 'The original video was not changed'
  $c=Extract (Join-Path $fixture 'missing.mp4') png 1
  Check (-not $c.ok -and $null -eq $c.partialFolder) 'Missing input returns a clean JSON error'
  $bad=Join-Path $fixture 'not-a-video.mp4'; [IO.File]::WriteAllText($bad,'not a video')
  $d=Extract $bad png 1
  Check (-not $d.ok -and $null -eq $d.partialFolder -and -not (Test-Path -LiteralPath (Join-Path $fixture 'not-a-video_frames'))) 'Bad input does not make a finished folder'

  $batchList=Join-Path $fixture 'video list.json'
  $clipOtherExt=[IO.Path]::ChangeExtension($clip,'.avi')
  Copy-Item -LiteralPath $clip -Destination $clipOtherExt
  Write-Batch $batchList @($clip,$bad,$clipOtherExt)
  $batch=Run-Json 1 @('-BatchList',$batchList)
  Check (-not $batch.ok -and $batch.total -eq 3 -and $batch.succeeded -eq 2 -and $batch.failed -eq 1) 'A batch saves both valid videos despite a failure'
  Check (($batch.results.video -join '|') -eq (@($clip,$bad,$clipOtherExt) -join '|')) 'Batch results keep input order'
  Check (-not $batch.results[1].ok -and $null -eq $batch.results[1].partialFolder -and $batch.results[2].ok) 'The bad video has its own result and does not stop the queue'
  Check ($batch.results[0].folder -eq ($a.folder+'-3') -and $batch.results[2].folder -eq ($a.folder+'-4') -and
    (Get-FileHash -LiteralPath $batch.results[0].contactSheet).Hash -eq $sheetHash -and
    (Test-Path -LiteralPath $batch.results[2].contactSheet -PathType Leaf)) 'Same-stem videos receive separate numbered folders'
  Check ($batch.results[0].PSObject.Properties.Name -notcontains 'warnings') 'Batch runs skip preflight unless requested'
  Write-Batch $batchList @($odd)
  $one=Run-Json 0 @('-BatchList',$batchList,'-WarnLarge')
  Check ($one.ok -and $one.results -is [array] -and $one.results.Count -eq 1 -and $one.results[0].warnings.Count -eq 0 -and
    $one.results[0].estimate.metadataAvailable) 'A one-item batch keeps the batch format and includes opt-in estimates'
  [IO.File]::WriteAllText($batchList,'["valid",null]')
  $invalid=Run-Json 1 @('-BatchList',$batchList)
  Check (-not $invalid.ok -and $invalid.error -match 'nonempty video path') 'Invalid list entries are rejected before extraction'

  $largeSheet=Join-Path $fixture 'large sheet.mp4'
  $longJob=Join-Path $fixture 'long job.mp4'
  & $ffmpeg -nostdin -loglevel error -y -f lavfi -i 'color=c=black:s=640x360:r=60:d=6' -c:v mpeg4 -threads 1 $largeSheet
  if($LASTEXITCODE -ne 0){throw 'Large contact sheet fixture generation failed'}
  & $ffmpeg -nostdin -loglevel error -y -f lavfi -i 'color=c=black:s=32x32:r=30:d=201' -c:v mpeg4 -threads 1 $longJob
  if($LASTEXITCODE -ne 0){throw 'Long job fixture generation failed'}
  Write-Batch $batchList @($largeSheet,$longJob,$bad)
  $plan=Run-Json 0 @('-BatchList',$batchList,'-Preflight')
  Check ($plan.ok -and $plan.succeeded -eq 3 -and $plan.results[0].warnings.Count -eq 1 -and
    $plan.results[0].warnings[0].code -eq 'large_contact_sheet') 'A short video can warn only about its contact sheet'
  $dimensions=$plan.results[0].estimate.contactSheet
  Check ($dimensions.width -eq 6116 -and $dimensions.height -eq 3456 -and $plan.results[0].estimate.frames -eq 360) 'The warning uses the same thumbnail limits as the contact sheet'
  Check ($plan.results[1].warnings.Count -eq 1 -and $plan.results[1].warnings[0].code -eq 'long_extraction' -and
    $plan.results[1].estimate.frames -eq 6030) 'Many small frames warn about extraction without warning about the sheet'
  Check (-not $plan.results[2].estimate.metadataAvailable -and $null -eq $plan.results[2].estimate.frames -and $null -eq
    $plan.results[2].estimate.contactSheet) 'Missing metadata is unknown, not a zero-frame estimate'
  Check (-not (Test-Path -LiteralPath (Join-Path $fixture 'large sheet_frames')) -and
    -not (Test-Path -LiteralPath (Join-Path $fixture 'long job_frames')) -and
    -not (Get-ChildItem -LiteralPath $fixture -Directory -Filter '.VideoToFrames-partial-*' -Force)) 'Preflight creates no output or staging folders'

  $interrupted=New-InterruptedState $a 3
  $retry=Run-Json 0 @('-Resume','-Video',$clip)
  Check ($retry.resume.status -eq 'continued' -and $retry.resume.reusedFrames -eq 3 -and -not (Test-Path -LiteralPath $interrupted)) 'Resume reuses only the verified prefix after a partial journal write'
  $expectedHashes=@(Get-ChildItem -LiteralPath $a.folder -Filter 'frame_*.png' -File | Sort-Object Name | Get-FileHash | ForEach-Object Hash)
  $resumedHashes=@(Get-ChildItem -LiteralPath $retry.folder -Filter 'frame_*.png' -File | Sort-Object Name | Get-FileHash | ForEach-Object Hash)
  Check ($retry.frames -eq 6 -and ($resumedHashes -join ',') -eq ($expectedHashes -join ',') -and
    (Get-FileHash -LiteralPath $retry.contactSheet).Hash -eq $sheetHash) 'Resumed variable-rate frames and contact sheet match a fresh extraction'

  $gif=Join-Path $fixture 'looping animation.gif'
  & $ffmpeg -nostdin -loglevel error -y -i $clip -fps_mode passthrough -loop 0 $gif
  if($LASTEXITCODE -ne 0){throw 'GIF fixture generation failed'}
  $gifFresh=Extract $gif jpg
  Check ($gifFresh.frames -eq 6) 'An animated GIF saves one pass through the loop'
  $null=New-InterruptedState $gifFresh 4 -Move
  $gifRetry=Run-Json 0 @('-Resume','-Video',$gif,'-Format','jpg')
  $gifAgain=Extract $gif jpg
  $gifHashes=@(Get-ChildItem -LiteralPath $gifRetry.folder -Filter 'frame_*.jpg' -File | Sort-Object Name | Get-FileHash | ForEach-Object Hash)
  $gifFreshHashes=@(Get-ChildItem -LiteralPath $gifAgain.folder -Filter 'frame_*.jpg' -File | Sort-Object Name | Get-FileHash | ForEach-Object Hash)
  Check ($gifRetry.resume.status -eq 'continued' -and $gifRetry.resume.reusedFrames -eq 4 -and $gifRetry.frames -eq 6 -and
    ($gifHashes -join ',') -eq ($gifFreshHashes -join ',')) 'A resumed GIF produces the same JPEGs in the same order'

  $tamper=Join-Path $fixture 'tampered-input.mkv'
  Copy-Item -LiteralPath $clip -Destination $tamper
  $tamperOriginal=Extract $tamper
  $tamperStage=New-InterruptedState $tamperOriginal 2 -Move
  $tamperedFrame=Join-Path $tamperStage 'frame_000000001.png'
  [IO.File]::WriteAllText($tamperedFrame,'changed')
  $tamperRetry=Run-Json 0 @('-Resume','-Video',$tamper)
  Check ($tamperRetry.resume.status -eq 'new' -and $tamperRetry.resume.reusedFrames -eq 0 -and
    [IO.File]::ReadAllText($tamperedFrame) -eq 'changed') 'A changed checkpoint frame is not reused or overwritten'
  $tamperOld=New-InterruptedState $tamperRetry 2 -Move
  Copy-Item -LiteralPath $odd -Destination $tamper -Force
  $differentSource=Run-Json 0 @('-Resume','-Video',$tamper)
  Check ($differentSource.resume.status -eq 'new' -and $differentSource.frames -eq 5 -and
    (Test-Path -LiteralPath $tamperOld)) 'A changed video starts fresh and leaves its old checkpoint alone'
  $differentSettings=Run-Json 0 @('-Resume','-Video',$tamper,'-Format','jpg')
  Check ($differentSettings.resume.status -eq 'new' -and $differentSettings.format -eq 'jpg') 'A different image format cannot reuse earlier frames'
  [IO.File]::WriteAllText($differentSource.contactSheet,'changed sheet')
  $sheetRetry=Run-Json 0 @('-Resume','-Video',$tamper)
  Check ($sheetRetry.resume.status -eq 'new' -and $sheetRetry.folder -ne $differentSource.folder -and
    [IO.File]::ReadAllText($differentSource.contactSheet) -eq 'changed sheet') 'A changed completed sheet is not reused or overwritten'

  $toolInput=Join-Path $fixture 'changed-tool.mkv'
  Copy-Item -LiteralPath $clip -Destination $toolInput
  $toolOriginal=Extract $toolInput
  $toolStage=New-InterruptedState $toolOriginal 2 -Move
  $manifest=Join-Path $toolStage '.VideoToFrames-source.json'
  $identity=[IO.File]::ReadAllText($manifest) | ConvertFrom-Json
  $identity.ffmpegSha256='0'*64
  [IO.File]::Delete($manifest)
  [IO.File]::WriteAllText($manifest,($identity | ConvertTo-Json -Compress))
  $toolRetry=Run-Json 0 @('-Resume','-Video',$toolInput)
  Check ($toolRetry.resume.status -eq 'new' -and $toolRetry.resume.reusedFrames -eq 0 -and
    (Test-Path -LiteralPath $toolStage)) 'A different FFmpeg identity cannot reuse the checkpoint'

  Write-Batch $batchList @($gif,$bad,$clip)
  $batchResume=Run-Json 1 @('-BatchList',$batchList,'-Resume','-Format','jpg')
  Check ($batchResume.succeeded -eq 2 -and $batchResume.failed -eq 1 -and $batchResume.results[0].resume.status -eq 'completed' -and
    $batchResume.results[2].resume.status -eq 'completed' -and $batchResume.results[0].folder -in @($gifRetry.folder,$gifAgain.folder) -and
    $batchResume.results[2].folder -eq $b.folder) 'Batch resume verifies finished outputs and continues after individual failures'

  # Exercise a relocatable app folder containing the same paired runtime.
  $isolated=Join-Path $fixture 'app local runtime'
  $media=Join-Path $isolated 'tools\ffmpeg'
  [void][IO.Directory]::CreateDirectory($media)
  Copy-Item -LiteralPath $extractor -Destination (Join-Path $isolated 'VideoToFrames.ps1')
  Copy-Item -LiteralPath $ffmpeg -Destination (Join-Path $media 'ffmpeg.exe')
  Copy-Item -LiteralPath $ffprobe -Destination (Join-Path $media 'ffprobe.exe')
  Get-ChildItem -LiteralPath (Split-Path -Parent $ffmpeg) -File -Filter '*.dll' |
    Where-Object {$_.Name -match '^(avcodec|avdevice|avfilter|avformat|avutil|postproc|swresample|swscale)-[0-9]+\.dll$'} |
    Copy-Item -Destination $media
  $source=Join-Path $fixture 'local-runtime.mkv'
  Copy-Item -LiteralPath $clip -Destination $source
  $localScript=Join-Path $isolated 'VideoToFrames.ps1'
  function Invoke-LocalRuntime {
    $json=& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $localScript -Video $source -Json -Resume
    if($LASTEXITCODE -ne 0){throw "App-local runtime failed: $json"}
    return ($json | ConvertFrom-Json)
  }
  $original=Invoke-LocalRuntime
  Check ($original.ok -and $original.frames -eq 6) 'An app-local pair extracts all frames without a configured path'
  $withoutChange=Invoke-LocalRuntime
  Check ($withoutChange.resume.status -eq 'completed' -and $withoutChange.folder -eq $original.folder) 'Unchanged bundled components preserve resume'
  $component=Join-Path $media 'avcodec-999999.dll'
  [IO.File]::WriteAllText($component,'unused test component')
  $afterChange=Invoke-LocalRuntime
  Check ($afterChange.resume.status -eq 'new' -and $afterChange.folder -ne $original.folder -and (Test-Path -LiteralPath $original.folder)) 'A changed shared runtime never reuses or overwrites previous output'
} finally {
  $resolved=(Resolve-Path -LiteralPath $fixture).ProviderPath
  if($resolved -eq $fixture -and (Split-Path -Leaf $resolved) -match '^VideoToFrames-test-[a-f0-9]{32}$' -and (Split-Path -Parent $resolved) -eq [IO.Path]::GetTempPath().TrimEnd('\')){
    Remove-Item -LiteralPath $resolved -Recurse -Force
  }
}
