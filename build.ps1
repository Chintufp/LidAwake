# Builds dist\LidAwake.exe with the C# compiler that comes with Windows (.NET Framework 4.x),
# so no SDK or Visual Studio is needed. Also packs the script edition as dist\LidAwake-script.zip.
#   powershell -NoProfile -ExecutionPolicy Bypass -File build.ps1
$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
$dist = Join-Path $root 'dist'
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { throw "C# compiler not found at $csc. It's part of .NET Framework 4, which comes with Windows 10 and 11." }
New-Item -ItemType Directory -Force $dist | Out-Null

# The script edition draws the icon, so both editions share one design.
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'LidAwake.ps1') -ExportIcon (Join-Path $dist 'LidAwake.ico')
if ($LASTEXITCODE) { throw 'Drawing the icon failed' }

& $csc /nologo /target:winexe /optimize+ `
    /r:System.Windows.Forms.dll /r:System.Drawing.dll `
    "/win32manifest:$root\src\app.manifest" "/win32icon:$dist\LidAwake.ico" `
    "/out:$dist\LidAwake.exe" "$root\src\LidAwake.cs"
if ($LASTEXITCODE) { throw 'Compiling LidAwake.exe failed' }

Compress-Archive -Path (Join-Path $root 'LidAwake.ps1'), (Join-Path $root 'install.ps1') `
    -DestinationPath (Join-Path $dist 'LidAwake-script.zip') -Force

Write-Host "Built $dist\LidAwake.exe and $dist\LidAwake-script.zip"
