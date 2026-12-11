#requires -Version 5.1
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Drawing
$ffmpeg='C:\FFmpeg\bin\ffmpeg.exe'
if(-not(Test-Path -LiteralPath $ffmpeg)){ $ffmpeg=(Get-Command ffmpeg.exe -CommandType Application).Source }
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
} finally {
  $resolved=(Resolve-Path -LiteralPath $fixture).ProviderPath
  if($resolved -eq $fixture -and (Split-Path -Leaf $resolved) -match '^VideoToFrames-test-[a-f0-9]{32}$' -and (Split-Path -Parent $resolved) -eq [IO.Path]::GetTempPath().TrimEnd('\')){
    Remove-Item -LiteralPath $resolved -Recurse -Force
  }
}