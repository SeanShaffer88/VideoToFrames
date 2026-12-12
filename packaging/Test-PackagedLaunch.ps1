#requires -Version 5.1
[CmdletBinding()]
param (
    [Parameter(Mandatory)] [string]$PortableRoot,
    [string]$FFmpegDirectory
)
$ErrorActionPreference = 'Stop'
$publishedTree = (Resolve-Path -LiteralPath $PortableRoot).Path
$root = Join-Path ([IO.Path]::GetTempPath()) ('vtf-portable-test-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$tree = Join-Path $root 'Portable install with spaces'
Copy-Item -LiteralPath $publishedTree -Destination $tree -Recurse
$videos = Join-Path $root 'User media with spaces & punctuation'
[void][IO.Directory]::CreateDirectory($videos)
$launcher = Join-Path $tree 'VideoToFramesPortable.exe'
$toolRoot = Join-Path $tree 'Data/FFmpeg/bin'
$nested = Join-Path $tree 'App/VideoToFrames/VideoToFrames.exe'
foreach ($binary in @($launcher,$nested)) {
    $bytes = [IO.File]::ReadAllBytes($binary)
    $pe = [BitConverter]::ToInt32($bytes, 60)
    if ([BitConverter]::ToUInt32($bytes, $pe) -ne 0x4550 -or
        [BitConverter]::ToUInt16($bytes, $pe+24+68) -ne 2) {
        throw "The packaged launcher is not a Windows GUI executable: $binary"
    }
}
Write-Output 'Both packaged launchers use the Windows GUI subsystem.'
function Invoke-Portable([string]$Path) {
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $launcher
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.WorkingDirectory = $videos
    $start.Arguments = ('-Video "{0}" -Format jpg -Json' -f $Path)
    # Remove outside FFmpeg lookup paths without changing host-wide settings.
    $start.EnvironmentVariables['PATH'] = "$env:WINDIR\System32;$env:WINDIR"
    $start.EnvironmentVariables['SystemDrive'] = $root
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(45000)) { $process.Kill(); throw 'Portable app did not exit.' }
        $out = $stdout.GetAwaiter().GetResult()
        $err = $stderr.GetAwaiter().GetResult()
        $json = $out | ConvertFrom-Json
        [pscustomobject]@{ Exit=$process.ExitCode; Json=$json; StandardError=$err }
    } finally { $process.Dispose() }
}
$missing = Invoke-Portable 'no such video.mp4'
if ($missing.Exit -ne 1 -or $missing.Json.ok -ne $false -or [string]::IsNullOrWhiteSpace($missing.Json.error)) {
    throw "The portable entry did not return an actionable JSON error and exit 1: $($missing | ConvertTo-Json -Compress)"
}
Write-Output 'PAF root launcher reached its nested script and returned JSON/exit 1 for missing input.'
if (-not $FFmpegDirectory) { return }
$ffmpeg = Join-Path $FFmpegDirectory 'ffmpeg.exe'
$probe = Join-Path $FFmpegDirectory 'ffprobe.exe'
foreach ($tool in @($ffmpeg,$probe)) {
    if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) { throw "Missing media test dependency: $tool" }
}
$videoName = 'tiny frames & spacing.mp4'
$video = Join-Path $videos $videoName
& $ffmpeg -hide_banner -loglevel error -f lavfi -i 'color=c=cyan:size=32x32:rate=4:duration=1' -frames:v 4 -c:v mpeg4 $video
if ($LASTEXITCODE -ne 0) { throw 'Cannot generate the synthetic video.' }
$original = (Get-FileHash -LiteralPath $video).Hash
[void][IO.Directory]::CreateDirectory($toolRoot)
foreach ($tool in @($ffmpeg,$probe)) {
    $dest = Join-Path $toolRoot ([IO.Path]::GetFileName($tool))
    try { New-Item -ItemType HardLink -Path $dest -Target $tool -ErrorAction Stop | Out-Null }
    catch { Copy-Item -LiteralPath $tool -Destination $dest }
}
$proof = Invoke-Portable $videoName
if ($proof.Exit -ne 0 -or $proof.Json.ok -ne $true -or $proof.Json.frames -ne 4 -or -not (Test-Path -LiteralPath $proof.Json.contactSheet -PathType Leaf)) {
    throw "Portable FFmpeg proof failed: $($proof | ConvertTo-Json -Compress)"
}
$frames = @(Get-ChildItem -LiteralPath $proof.Json.folder -File -Filter 'frame_*.jpg').Count
if ($frames -ne 4 -or (Get-FileHash -LiteralPath $video).Hash -ne $original) {
    throw 'Portable test produced the wrong frame set or changed its input.'
}
Write-Output 'PAF root launcher used FFmpeg from Data with other lookups disabled, extracted four frames, saved a contact sheet and left the video unchanged.'
