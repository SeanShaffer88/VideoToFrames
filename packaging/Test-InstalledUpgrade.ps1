#requires -Version 5.1
param([Parameter(Mandatory)][string]$Candidate, [Parameter(Mandatory)][string]$FFmpeg)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'This script installs and removes VideoToFrames. Run only in a disposable GitHub-hosted Windows runner.'
}
$lab = Join-Path $env:RUNNER_TEMP ('VideoToFrames-upgrade-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($lab)
$previous = Join-Path $lab 'VideoToFrames-v1.2.0-x64-Setup.exe'
Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/SeanShaffer88/VideoToFrames/releases/download/v1.2.0/VideoToFrames-v1.2.0-x64-Setup.exe' -OutFile $previous -TimeoutSec 75
$oldHash = 'aef67dc039867b27cc96f8b4048566bfb9e7d308ddbefd2a360f620d4d870f5b'
if ((Get-FileHash -LiteralPath $previous).Hash -ine $oldHash) { throw 'The published predecessor digest changed.' }
$target = Join-Path $lab 'Program with spaces'
$marker = Join-Path $target 'My own note.txt'
$nested = Join-Path $target 'My captures'
$source = Join-Path $lab 'Fixture clip.mkv'
& $FFmpeg -nostdin -loglevel error -f lavfi -i 'testsrc=size=64x48:rate=4:duration=2' -c:v ffv1 $source
if ($LASTEXITCODE -ne 0) { throw 'Could not generate the media fixture.' }
$sourceHash = (Get-FileHash -LiteralPath $source).Hash

function Run-Checked([string]$File, [string[]]$ArgumentList) {
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $File
    $start.Arguments = ($ArgumentList | ForEach-Object { '"' + $_ + '"' }) -join ' '
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $proc = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $proc.StandardOutput.ReadToEndAsync()
        $stderr = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(100000)) { $proc.Kill(); throw "Timed out: $File" }
        $json = $stdout.GetAwaiter().GetResult()
        $err = $stderr.GetAwaiter().GetResult()
        if ($proc.ExitCode -ne 0) { throw "Unexpected exit code from $File. Output: $json $err" }
        return ($json | ConvertFrom-Json)
    } finally { $proc.Dispose() }
}

$install = @('--install','--silent','--json','--scope','user','--no-desktop','--dir',$target)
$verify = @('--verify','--json','--dir',$target)
$remove = @('--uninstall','--keep-data','--silent','--json','--scope','user','--dir',$target)
$installedExe = Join-Path $target 'VideoToFrames.exe'
$candidatePath = (Resolve-Path -LiteralPath $Candidate).Path
$expected = [Diagnostics.FileVersionInfo]::GetVersionInfo($candidatePath).ProductVersion
if ($expected -notmatch '^\d+\.\d+\.\d+$') { throw 'The release candidate has no usable version.' }
Write-Host "Candidate SHA-256: $((Get-FileHash -LiteralPath $candidatePath).Hash)"
if (-not (Run-Checked $previous $install).ok -or -not (Test-Path -LiteralPath $installedExe -PathType Leaf)) { throw 'The published 1.2.0 install failed.' }
[IO.File]::WriteAllText($marker, 'This file was saved by the user.')
[void][IO.Directory]::CreateDirectory($nested)
$nestedFile = Join-Path $nested 'Keep me.txt'
[IO.File]::WriteAllText($nestedFile, 'Unrelated nested file.')
$keepHashes = @($marker,$nestedFile | Get-FileHash | ForEach-Object Hash)
if (-not (Run-Checked $candidatePath $install).ok) { throw 'The in-place upgrade failed.' }

$result = Run-Checked $candidatePath $verify
if (-not $result.ok -or $result.failed -ne 0 -or [Diagnostics.FileVersionInfo]::GetVersionInfo($installedExe).ProductVersion -ne $expected) {
    throw 'The updated payload and version did not verify.'
}
Write-Host "CrimsonInstall verified $($result.passed) installed items."

$ps51 = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
$extract = Run-Checked $ps51 @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',(Join-Path $target 'VideoToFrames.ps1'),'-FFmpegPath',$FFmpeg,'-Video',$source,'-SampleSeconds','1','-TimestampSheet','-Json')
if (-not $extract.ok -or $extract.frames -ne 2 -or -not (Test-Path -LiteralPath $extract.contactSheet -PathType Leaf)) {
    throw 'The upgraded app did not extract two sampled frames and a timestamped contact sheet.'
}
if (-not (Run-Checked (Join-Path $target 'Uninstall.exe') $remove).ok -or (Test-Path -LiteralPath $installedExe)) {
    throw 'The upgraded app did not uninstall.'
}
if ((Compare-Object $keepHashes @($marker,$nestedFile | Get-FileHash | ForEach-Object Hash)) -or
    (Get-FileHash -LiteralPath $source).Hash -ne $sourceHash -or -not (Test-Path -LiteralPath $extract.contactSheet -PathType Leaf)) {
    throw 'Uninstall did not preserve unrelated files, the source, and the saved contact sheet.'
}
Write-Host 'PASS: Verified a 1.2.0 upgrade, a real extraction, and safe uninstall on a disposable Windows runner.'
