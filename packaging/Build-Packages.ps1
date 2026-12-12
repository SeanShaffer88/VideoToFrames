#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$')] [string]$Version,
    [Parameter(Mandatory)] [string]$OutputDirectory,
    [string]$ToolCache,
    [string]$SevenZip,
    [string]$Python = 'python',
    [switch]$FetchBuildTools
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$repo = Split-Path -Parent $PSScriptRoot
$pins = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'build-tools.json') -Raw | ConvertFrom-Json
$dist = [IO.Path]::GetFullPath($OutputDirectory)
if (Test-Path -LiteralPath $dist) { throw "Choose a new output directory: $dist" }
if (-not $ToolCache) { $ToolCache = Join-Path ([IO.Path]::GetTempPath()) ('vtf-build-tools-' + [Guid]::NewGuid().ToString('N')) }
$ToolCache = [IO.Path]::GetFullPath($ToolCache)
[void][IO.Directory]::CreateDirectory($ToolCache)
if (-not $SevenZip) {
    $SevenZip = (Get-Command 7z.exe -ErrorAction SilentlyContinue).Source
    if (-not $SevenZip) { $SevenZip = Join-Path $env:ProgramFiles '7-Zip/7z.exe' }
}
if (-not (Test-Path -LiteralPath $SevenZip -PathType Leaf)) { throw '7-Zip is required to inspect the installer without running it.' }
function Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Use-Pin([string]$Filename, [string]$Uri, [string]$Sha) {
    $cached = Join-Path $ToolCache $Filename
    if (-not (Test-Path -LiteralPath $cached -PathType Leaf)) {
        if (-not $FetchBuildTools) { throw "Missing pinned build file '$Filename' in $ToolCache. Provide a verified cache or allow build downloads with -FetchBuildTools." }
        $partial = Join-Path $ToolCache ($Filename + '.' + [Guid]::NewGuid().ToString('N') + '.partial')
        Invoke-WebRequest -Uri $Uri -OutFile $partial -UseBasicParsing -MaximumRedirection 8 -TimeoutSec 150
        if ((Hash $partial) -ne $Sha) { throw "Pinned build file changed: $Filename" }
        [IO.File]::Move($partial, $cached)
    }
    if ((Hash $cached) -ne $Sha) { throw "Pinned build file changed: $Filename" }
    return $cached
}
$stub = Use-Pin $pins.setup.name $pins.setup.url $pins.setup.sha256
$pafToolArtifact = Use-Pin $pins.paf.name $pins.paf.url $pins.paf.sha256
$work = Join-Path $dist 'work'
[void][IO.Directory]::CreateDirectory($work)
$shared = Join-Path $work 'devtools'
[void][IO.Directory]::CreateDirectory($shared)
foreach ($tool in $pins.devtools.PSObject.Properties) {
    $uri = "https://raw.githubusercontent.com/SeanShaffer88/DevTools/$($pins.devtoolsCommit)/portableapps/tools/$($tool.Name)"
    $cached = Use-Pin $tool.Name $uri $tool.Value
    Copy-Item -LiteralPath $cached -Destination (Join-Path $shared $tool.Name)
}
$builder = Join-Path $work 'installer-tool'
& $SevenZip x '-y' "-o$builder" $pafToolArtifact | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot extract the official PortableApps.com build tool.' }

$pafTree = Join-Path $work 'VideoToFramesPortable'
$info = Join-Path $pafTree 'App/AppInfo'

# Render the EXE and PortableApps icons from the same art, without asking
# legacy GDI+ to decode or resize a PNG-backed icon.
& "$env:WINDIR/System32/WindowsPowerShell/v1.0/powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $repo 'Build-Launcher.ps1') -PortableIconsDirectory $info -Version $Version
if ($LASTEXITCODE -ne 0) { throw 'VideoToFrames launcher build failed.' }
$exe = Join-Path $repo 'dist/VideoToFrames.exe'
$ico = Join-Path $repo 'dist/VideoToFrames.ico'
$setupInput = Join-Path $work 'setup-input'
$payload = Join-Path $setupInput 'payload'
[void][IO.Directory]::CreateDirectory($payload)
$payloadFiles = @('VideoToFrames.exe','VideoToFrames.cmd','VideoToFrames.ps1','RecycleSource.cs','LICENSE','README.md')
Copy-Item -LiteralPath $exe -Destination $payload
foreach ($name in $payloadFiles | Select-Object -Skip 1) { Copy-Item -LiteralPath (Join-Path $repo $name) -Destination $payload }
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'CrimsonInstall-LICENSE.txt') -Destination $payload
Copy-Item -LiteralPath $ico -Destination $setupInput
Copy-Item -LiteralPath (Join-Path $repo 'LICENSE') -Destination $setupInput
$manifest = Join-Path $setupInput 'installer.toml'
(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'setup.toml') -Raw).Replace('version = "0.0.0"', "version = `"$Version`"") | Set-Content -LiteralPath $manifest -Encoding ASCII
$setup = Join-Path $dist "VideoToFrames-v$Version-x64-Setup.exe"
if ((Get-Item -LiteralPath $stub).Length -le 0) { throw 'Pinned Setup stub is empty.' }
function Invoke-Crimson([string[]]$Arguments, [string]$Label) {
    $stdout = Join-Path $work ($Label + '.json')
    $stderr = Join-Path $work ($Label + '.stderr')
    if (@($Arguments | Where-Object { $_ -match '[\x00-\x1f"]' }).Count -gt 0) { throw 'Invalid CrimsonInstall argument.' }
    $quoted = ($Arguments | ForEach-Object { '"' + $_ + '"' }) -join ' '
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $stub
    $start.Arguments = $quoted
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $start.StandardErrorEncoding = [Text.Encoding]::UTF8
    $proc = [Diagnostics.Process]::Start($start)
    try {
        $outText = $proc.StandardOutput.ReadToEndAsync()
        $errText = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(120000)) { $proc.Kill(); throw "CrimsonInstall timed out: $Label" }
        $encoding = New-Object Text.UTF8Encoding $false
        [IO.File]::WriteAllText($stdout, $outText.GetAwaiter().GetResult(), $encoding)
        [IO.File]::WriteAllText($stderr, $errText.GetAwaiter().GetResult(), $encoding)
        if ($proc.ExitCode -ne 0) { throw "CrimsonInstall $Label failed ($($proc.ExitCode)): $(Get-Content -LiteralPath $stdout, $stderr -Raw)" }
    } finally {
        $proc.Dispose()
    }
    return (Get-Content -LiteralPath $stdout -Raw | ConvertFrom-Json)
}
$pack = Invoke-Crimson @('pack','--manifest',$manifest,'--payload',$payload,'--stub',$stub,'--out',$setup,'--json') 'setup-build'
if (-not $pack.stamped.version -or -not $pack.stamped.icon) { throw 'Setup must stamp its version and original icon.' }
$setupInspection = Invoke-Crimson @('inspect',$setup,'--json') 'setup-inspect'
if (-not $setupInspection.bundle -or -not $setupInspection.crc_ok -or
    $setupInspection.program_name -cne 'VideoToFrames' -or $setupInspection.version -cne $Version -or
    $setupInspection.exe_name -cne 'VideoToFrames.exe' -or $setupInspection.sha256 -ne (Hash $setup)) {
    throw 'Cannot verify the packed Setup identity or hash.'
}
$setupTree = Join-Path $work 'setup-payload-inspection'
$null = Invoke-Crimson @('extract',$setup,'--to',$setupTree,'--json') 'setup-extract'

# The actual extraction interface remains in the nested App directory. Only the
# branded root launcher and settings that must survive upgrades belong outside it.
$pafPayload = Join-Path $pafTree 'App/VideoToFrames'
$source = Join-Path $pafTree 'Other/Source'
foreach ($dir in @($pafPayload,$info,$source,(Join-Path $pafTree 'Data'))) { [void][IO.Directory]::CreateDirectory($dir) }
foreach ($name in $payloadFiles) { Copy-Item -LiteralPath (Join-Path $payload $name) -Destination $pafPayload }
Copy-Item -LiteralPath $ico -Destination (Join-Path $info 'appicon.ico')
Copy-Item -LiteralPath (Join-Path $repo 'LICENSE') -Destination $source
$officialLicense = Join-Path $builder 'Other/Source/License.txt'
Copy-Item -LiteralPath $officialLicense -Destination (Join-Path $source 'PortableApps.comInstaller-LICENSE.txt')
@'
VideoToFrames and its portable launcher use the included MIT license.
Source and packaging scripts: https://github.com/SeanShaffer88/VideoToFrames
The PortableApps.com Installer source is included separately.
'@ | Set-Content -LiteralPath (Join-Path $source 'Readme.txt') -Encoding ASCII
$compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { throw 'The Windows x64 .NET Framework compiler is required.' }
$portableLauncher = Join-Path $pafTree 'VideoToFramesPortable.exe'
& $compiler /nologo /target:winexe /platform:anycpu /reference:System.Windows.Forms.dll "/win32icon:$ico" "/out:$portableLauncher" (Join-Path $PSScriptRoot 'PortableLauncher.cs') (Join-Path $repo 'dist/AssemblyVersion.g.cs')
if ($LASTEXITCODE -ne 0) { throw 'Portable launcher build failed.' }

@"
[Format]
Type=PortableApps.comFormat
Version=3.9
[Details]
Name=VideoToFrames Portable
AppID=VideoToFramesPortable
Publisher=Sean Shaffer
Homepage=github.com/SeanShaffer88/VideoToFrames
Category=Music & Video
Description=Save every frame from a video or animated GIF as an image.
Language=English
[License]
Shareable=true
OpenSource=true
Freeware=true
CommercialUse=true
[Version]
PackageVersion=$Version.0
DisplayVersion=$Version
[Dependencies]
Requires64bitOS=yes
[Control]
Icons=1
Start=VideoToFramesPortable.exe
"@ | Set-Content -LiteralPath (Join-Path $info 'appinfo.ini') -Encoding ASCII
@'
[MainDirectories]
RemoveAppDirectory=true
RemoveDataDirectory=false
RemoveOtherDirectory=true
[Source]
IncludeInstallerSource=true
'@ | Set-Content -LiteralPath (Join-Path $info 'installer.ini') -Encoding ASCII
@'
<!doctype html>
<html lang="en"><meta charset="utf-8"><title>VideoToFrames Portable</title>
<h1>VideoToFrames Portable</h1>
<p>Open VideoToFramesPortable.exe to choose a video or animated GIF.</p>
<p>Use FFmpeg 6 or later. Include ffmpeg.exe and ffprobe.exe on PATH, or place a complete compatible FFmpeg build in Data\FFmpeg\bin. The installer does not download or include FFmpeg.</p>
<p>Outputs are saved next to the media file. The portable package has no program settings to migrate. Close the tool before moving the entire folder.</p>
<p><a href="https://github.com/SeanShaffer88/VideoToFrames">Source and help</a> · <a href="Other/Source/LICENSE">License</a></p></html>
'@ | Set-Content -LiteralPath (Join-Path $pafTree 'help.html') -Encoding UTF8

# Use the shared, hash-pinned builder. Make only its single process invocation
# noninteractive in the disposable copy. Do not change the installed tool.
$sharedBuild = Join-Path $shared 'build-paf.ps1'
$sharedText = Get-Content -LiteralPath $sharedBuild -Raw
$startAnchor = 'Start-Process -FilePath $brandedExe'
if ([regex]::Matches($sharedText, [regex]::Escape($startAnchor)).Count -ne 1) { throw 'Shared PAF builder process invocation changed.' }
$sharedText = $sharedText.Replace($startAnchor, ($startAnchor + ' -WindowStyle Hidden'))
# Leave the shared builder's scratch copy for review instead of removing its
# computed directory recursively. Our build never touches an installed builder.
$cleanupAnchor = '    Remove-Item -Recurse -Force $workDir -ErrorAction SilentlyContinue'
if ([regex]::Matches($sharedText, [regex]::Escape($cleanupAnchor)).Count -ne 1) { throw 'Shared PAF builder cleanup changed.' }
$sharedText = $sharedText.Replace($cleanupAnchor, '    Write-Host "Branded tool copy retained at $workDir"')
Set-Content -LiteralPath $sharedBuild -Value $sharedText -Encoding UTF8
& $sharedBuild -PackageDir $pafTree -InstallerDir $builder -Icon (Join-Path $info 'appicon.ico') -SevenZip $SevenZip -Python $Python -AllowStockBanner -NoLauncher -BuildTimeoutSec 100
$paf = Join-Path $work "VideoToFramesPortable_$Version.paf.exe"
if (-not (Test-Path -LiteralPath $paf -PathType Leaf)) { throw 'PortableApps.com did not produce a genuine PAF.' }
$pafVerified = Join-Path $work 'verified package with spaces'
& $SevenZip x '-y' "-o$pafVerified" $paf | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot read back the final PAF.' }
$check = Join-Path $shared 'check-package.py'
$verifyIcons = Join-Path $PSScriptRoot 'verify-icons.py'
$rootExe = Join-Path $pafVerified 'VideoToFramesPortable.exe'
& $Python $verifyIcons $check $ico $exe $setup $paf $rootExe | Set-Content -LiteralPath (Join-Path $work 'embedded-icons.json') -Encoding UTF8
if ($LASTEXITCODE -ne 0) { throw 'One or more shipped executables did not embed the original icon.' }
foreach ($name in $payloadFiles) {
    $expected = Hash (Join-Path $payload $name)
    if ((Hash (Join-Path $setupTree $name)) -ne $expected -or (Hash (Join-Path $pafVerified "App/VideoToFrames/$name")) -ne $expected) {
        throw "Payload verification failed: $name"
    }
}
if ((Hash $rootExe) -ne (Hash $portableLauncher)) { throw 'PAF root launcher differs from the built launcher.' }
foreach ($binary in @($setup, $paf, $rootExe, (Join-Path $setupTree 'VideoToFrames.exe'))) {
    $versionInfo = [Diagnostics.FileVersionInfo]::GetVersionInfo($binary)
    # CrimsonInstall's display string uses three parts. Compare the fixed PE version.
    $fixed = '{0}.{1}.{2}.{3}' -f $versionInfo.FileMajorPart, $versionInfo.FileMinorPart, $versionInfo.FileBuildPart, $versionInfo.FilePrivatePart
    if ($fixed -cne "$Version.0") { throw "Packaged executable has the wrong file version ($fixed): $binary" }
}
if ((Hash (Join-Path $setupTree 'CrimsonInstall-LICENSE.txt')) -ne (Hash (Join-Path $PSScriptRoot 'CrimsonInstall-LICENSE.txt')) -or
    (Hash (Join-Path $pafVerified 'Other/Source/PortableApps.comInstaller-LICENSE.txt')) -ne (Hash $officialLicense) -or
    -not (Test-Path -LiteralPath (Join-Path $pafVerified 'Other/Source/PortableApps.comInstaller.nsi') -PathType Leaf)) {
    throw 'A package omits its installer license or source.'
}
Copy-Item -LiteralPath $paf -Destination $dist
@($setup, (Join-Path $dist ([IO.Path]::GetFileName($paf)))) | ForEach-Object {
    "$(Hash $_)  $([IO.Path]::GetFileName($_))"
} | Set-Content -LiteralPath (Join-Path $dist 'SHA256SUMS.txt') -Encoding ASCII
Get-ChildItem -LiteralPath $dist -File | Select-Object Name,Length
