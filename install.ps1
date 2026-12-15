<#
  Installs LidAwake for the current user (no admin needed), adds it to the Start menu and starts it.

    .\install.ps1                  script edition (runs on Windows' built-in PowerShell)
    .\install.ps1 -Edition Exe     exe edition (uses LidAwake.exe next to this file, or builds it from src\)
    .\install.ps1 -Uninstall       turn it off, put your power settings back and remove it

  If Windows won't run scripts, start it like this:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
#>
param(
    [ValidateSet('Script', 'Exe')][string]$Edition = 'Script',
    [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
$dest = Join-Path $env:LOCALAPPDATA 'Programs\LidAwake'
$installedExe = Join-Path $dest 'LidAwake.exe'
$installedScript = Join-Path $dest 'LidAwake.ps1'
$shortcut = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\LidAwake.lnk'
$conhost = Join-Path $env:WINDIR 'System32\conhost.exe'

function Get-ScriptInstances {
    Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" |
        Where-Object { $_.CommandLine -like '*\LidAwake.ps1*' -and $_.CommandLine -notlike '*-Restore*' -and $_.ProcessId -ne $PID }
}

function Stop-LidAwake {
    # The exe edition puts its settings back itself when asked to exit.
    if ((Get-Process LidAwake -ErrorAction SilentlyContinue) -and (Test-Path $installedExe)) {
        Start-Process $installedExe -ArgumentList 'exit' -Wait
        Get-Process LidAwake -ErrorAction SilentlyContinue | Wait-Process -Timeout 10 -ErrorAction SilentlyContinue
    }
    Get-Process LidAwake -ErrorAction SilentlyContinue | Stop-Process -Force
    # The script edition is stopped; whichever edition starts next repairs any settings it left changed.
    Get-ScriptInstances | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
}

function Restore-Settings {
    $ps1 = @((Join-Path $root 'LidAwake.ps1'), $installedScript) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($ps1) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ps1 -Restore; return ($LASTEXITCODE -eq 0) }
    if (Test-Path $installedExe) { $p = Start-Process $installedExe -ArgumentList 'off' -Wait -PassThru; return ($p.ExitCode -eq 0) }
    return $true
}

if ($Uninstall) {
    Stop-LidAwake
    $restored = Restore-Settings
    Remove-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name LidAwake -ErrorAction SilentlyContinue
    Remove-Item $shortcut -ErrorAction SilentlyContinue
    Remove-Item $dest -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $env:LOCALAPPDATA 'LidAwake') -Recurse -Force -ErrorAction SilentlyContinue
    if ($restored) {
        Remove-Item 'HKCU:\Software\LidAwake' -Recurse -ErrorAction SilentlyContinue
        Write-Host 'LidAwake is removed and your power settings are back to normal.'
    } else {
        Write-Warning "LidAwake is removed, but some power settings couldn't be put back. The originals are saved in HKCU\Software\LidAwake; check Control Panel > Power Options."
    }
    return
}

# If LidAwake is on right now (say, something is running with the lid closed), the new copy starts on too.
$wasOn = (Get-ItemProperty 'HKCU:\Software\LidAwake' -ErrorAction SilentlyContinue).Engaged_Lid -eq 1

Stop-LidAwake
New-Item -ItemType Directory -Force $dest | Out-Null

if ($Edition -eq 'Exe') {
    $exe = @((Join-Path $root 'LidAwake.exe'), (Join-Path $root 'dist\LidAwake.exe')) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $exe) {
        if (-not (Test-Path (Join-Path $root 'src\LidAwake.cs'))) {
            throw 'No LidAwake.exe here. Download it from the Releases page, or install the script edition.'
        }
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'build.ps1')
        if ($LASTEXITCODE) { throw 'Building LidAwake.exe failed' }
        $exe = Join-Path $root 'dist\LidAwake.exe'
    }
    Copy-Item $exe $installedExe -Force
    Remove-Item $installedScript, (Join-Path $dest 'LidAwake.ico') -ErrorAction SilentlyContinue
    $target = $installedExe
    $arguments = ''
    $icon = "$installedExe,0"
} else {
    Copy-Item (Join-Path $root 'LidAwake.ps1') $installedScript -Force
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installedScript -ExportIcon (Join-Path $dest 'LidAwake.ico')
    Remove-Item $installedExe -ErrorAction SilentlyContinue
    # The classic console host makes -WindowStyle Hidden really hide it (Windows Terminal ignores it).
    $target = $conhost
    $arguments = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$installedScript`""
    $icon = (Join-Path $dest 'LidAwake.ico') + ',0'
}

$sc = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
$sc.TargetPath = $target
$sc.Arguments = $arguments
$sc.WorkingDirectory = $dest
$sc.IconLocation = $icon
$sc.Description = 'Keep your PC running, even with the lid closed'
$sc.WindowStyle = 7   # minimized, so nothing flashes
$sc.Save()

$startArgs = $arguments
if ($wasOn) { $startArgs = if ($Edition -eq 'Exe') { 'on' } else { "$arguments -On" } }
try {
    if ($startArgs) { Start-Process -FilePath $target -ArgumentList $startArgs } else { Start-Process -FilePath $target }
} catch {
    Write-Warning "LidAwake is installed but didn't start: $($_.Exception.Message) Check Windows Security's notifications."
    return
}
Write-Host "Installed the $($Edition.ToLower()) edition to $dest and started it."
if ($wasOn) { Write-Host 'It was on before the update, so it has been switched back on (a timer, if you had one, was cleared).' }
Write-Host 'Look for the coffee cup next to the clock: click it to switch on or off, right-click for options.'
