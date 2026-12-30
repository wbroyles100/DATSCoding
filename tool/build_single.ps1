# Packs a finished Release folder into one program, dist\DATSCoding.exe.
# Run "flutter build windows --release" first.
param(
  [string]$Release = "$PSScriptRoot\..\build\windows\x64\runner\Release",
  [string]$Out = "$PSScriptRoot\..\dist\DATSCoding.exe"
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
$Release = (Resolve-Path $Release).Path
$Out = [IO.Path]::GetFullPath($Out)
foreach ($f in 'dats_coding.exe', 'flutter_windows.dll', 'msvcp140.dll', 'vcruntime140.dll',
    'vcruntime140_1.dll', 'data\app.so', 'data\icudtl.dat') {
  if (-not (Test-Path "$Release\$f")) { throw "The Release folder is not complete: $f is missing." }
}
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'The Visual Studio C++ tools were not found.' }

if ((Get-Content "$root\pubspec.yaml" -Raw) -notmatch '(?m)^version:\s*(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?') {
  throw 'pubspec.yaml has no version.'
}
$build = if ($Matches[4]) { $Matches[4] } else { '0' }
$numbers = "$($Matches[1]),$($Matches[2]),$($Matches[3]),$build"
$text = "$($Matches[1]).$($Matches[2]).$($Matches[3])"

$work = "$root\build\single"
New-Item -ItemType Directory -Force $work, (Split-Path $Out) | Out-Null
Copy-Item "$root\windows_single\*" $work -Force
Copy-Item "$root\windows\runner\resources\app_icon.ico" $work -Force
@"
#define VERSION_NUMBERS $numbers
#define VERSION_TEXT "$text"
"@ | Set-Content "$work\version.h" -Encoding ascii
@"
@echo off
set "PATH=$(Split-Path $vswhere);%PATH%"
call "$vs\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
cd /d "%~dp0"
set FLAGS=/nologo /std:c++17 /utf-8 /EHsc /O2 /MT /W4 /guard:cf /DUNICODE /D_UNICODE /DNOMINMAX /D_WIN32_WINNT=0x0A00
cl %FLAGS% pack.cpp /Fe:pack.exe /link bcrypt.lib cabinet.lib || exit /b 1
.\pack.exe "%~1" payload.bin || exit /b 1
rc /nologo launcher.rc || exit /b 1
cl %FLAGS% launcher.cpp launcher.res /Fe:DATSCoding.exe /link /SUBSYSTEM:WINDOWS /MANIFEST:NO /GUARD:CF /DEPENDENTLOADFLAG:0x800 bcrypt.lib cabinet.lib user32.lib shell32.lib ole32.lib || exit /b 1
dumpbin /nologo /dependents DATSCoding.exe
"@ | Set-Content "$work\build.cmd" -Encoding ascii
& cmd /c "`"$work\build.cmd`" `"$Release`""
if ($LASTEXITCODE -ne 0) { throw 'The build failed.' }
Copy-Item "$work\DATSCoding.exe" $Out -Force
Get-Item $Out | Select-Object FullName, Length
