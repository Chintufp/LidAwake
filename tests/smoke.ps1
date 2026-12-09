# End-to-end check that both editions really change Windows' power settings and put them back.
# It changes the machine's real power settings, so CI runs it on a throwaway runner.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\smoke.ps1   (after build.ps1)
$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot
$exe = Join-Path $root 'dist\LidAwake.exe'
$ps1 = Join-Path $root 'LidAwake.ps1'
$regPath = 'HKCU:\Software\LidAwake'

$LidSub = '4f971e89-eebd-4455-a8de-9e59040e7347'; $LidId = '5ca83367-6e45-459f-a27b-476b1d01c936'
$SleepSub = '238c9fa8-0aad-41ed-83f4-97be242c8f20'; $SleepId = '29f6c1db-86da-48c5-9fdb-f2b67b1f44da'

function Get-Pair([string]$Sub, [string]$Id) {
    $hex = [regex]::Matches(((powercfg /qh SCHEME_CURRENT $Sub $Id) -join "`n"), '0x[0-9a-fA-F]{8}')
    return , @([Convert]::ToUInt32($hex[$hex.Count - 2].Value, 16), [Convert]::ToUInt32($hex[$hex.Count - 1].Value, 16))
}
function Get-Lid { Get-Pair $LidSub $LidId }
function Get-SleepTimer { Get-Pair $SleepSub $SleepId }

function Test-Engaged([string]$Name) { (Get-ItemProperty $regPath -ErrorAction SilentlyContinue)."Engaged_$Name" -eq 1 }

function Wait-Until([scriptblock]$Condition, [string]$What, [int]$Seconds = 30) {
    $end = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $end) { if (& $Condition) { return }; Start-Sleep -Milliseconds 300 }
    throw "Timed out waiting for: $What"
}

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) {
        $log = Join-Path $env:LOCALAPPDATA 'LidAwake\LidAwake.log'
        if (Test-Path $log) { Write-Host '--- LidAwake.log'; Get-Content $log | Write-Host }
        throw "FAIL: $Message"
    }
    Write-Host "ok   $Message"
}

function Set-KnownState {
    # Lid = Sleep, sleep timer = 30 min plugged in / 15 min on battery.
    powercfg /setacvalueindex SCHEME_CURRENT $LidSub $LidId 1
    powercfg /setdcvalueindex SCHEME_CURRENT $LidSub $LidId 1
    powercfg /setacvalueindex SCHEME_CURRENT $SleepSub $SleepId 1800
    powercfg /setdcvalueindex SCHEME_CURRENT $SleepSub $SleepId 900
    powercfg /setactive SCHEME_CURRENT
}

function Get-ScriptInstance {
    Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" |
        Where-Object { $_.CommandLine -like '*LidAwake.ps1*' -and $_.ProcessId -ne $PID } | Select-Object -First 1
}

Set-KnownState
Remove-Item $regPath -Recurse -ErrorAction SilentlyContinue
New-Item $regPath -Force | Out-Null
Set-ItemProperty $regPath -Name FirstRunDone -Value 1   # skip the welcome note and startup entry

# ---------------------------------------------------------------- exe edition
Write-Host '== exe edition'
Start-Process $exe -ArgumentList 'on'
Wait-Until { Test-Engaged 'Lid' } 'exe to switch on'
$lid = Get-Lid
Assert-True ($lid[0] -eq 0 -and $lid[1] -eq 0) 'ON: lid close set to Do nothing'
$sleep = Get-SleepTimer
Assert-True ($sleep[0] -eq 1800 -and $sleep[1] -eq 900) 'ON: sleep timer left alone (the exe uses a wake lock instead)'
$requests = (powercfg /requests) -join "`n"
if ($LASTEXITCODE -eq 0) { Assert-True ($requests -match 'LidAwake\.exe') 'ON: wake lock listed by powercfg /requests' }
else { Write-Host 'skip wake-lock check (powercfg /requests needs admin)' }
$mem = (Get-Process LidAwake).WorkingSet64 / 1MB
Write-Host ('info exe edition memory: {0:N1} MB' -f $mem)

Start-Process $exe -ArgumentList 'exit' -Wait
Wait-Until { -not (Get-Process LidAwake -ErrorAction SilentlyContinue) } 'exe to exit'
Assert-True (-not (Test-Engaged 'Lid')) 'OFF: nothing left switched on'
$lid = Get-Lid
Assert-True ($lid[0] -eq 1 -and $lid[1] -eq 1) 'OFF: lid close back to Sleep'

# ---------------------------------------------------------------- exe: repair after a crash
Write-Host '== exe repair after being killed'
Start-Process $exe -ArgumentList 'on'
Wait-Until { Test-Engaged 'Lid' } 'exe to switch on'
Get-Process LidAwake | Stop-Process -Force
Assert-True ((Get-Lid)[0] -eq 0) 'killed while ON: lid still Do nothing'
$p = Start-Process $exe -ArgumentList 'off' -Wait -PassThru
Assert-True ($p.ExitCode -eq 0) '"LidAwake.exe off" ran'
Assert-True ((Get-Lid)[0] -eq 1 -and -not (Test-Engaged 'Lid')) 'repaired: lid close back to Sleep'

# ---------------------------------------------------------------- script edition
Write-Host '== script edition'
Set-KnownState
Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$ps1`" -On"
Wait-Until { (Test-Engaged 'Lid') -and (Test-Engaged 'Sleep') } 'script to switch on'
$lid = Get-Lid
Assert-True ($lid[0] -eq 0 -and $lid[1] -eq 0) 'ON: lid close set to Do nothing'
$sleep = Get-SleepTimer
Assert-True ($sleep[0] -eq 0 -and $sleep[1] -eq 0) 'ON: sleep timer set to Never'
$instance = Get-ScriptInstance
Write-Host ('info script edition memory: {0:N1} MB' -f ((Get-Process -Id $instance.ProcessId).WorkingSet64 / 1MB))

Stop-Process -Id $instance.ProcessId -Force   # simulate a crash
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ps1 -Restore
Assert-True ($LASTEXITCODE -eq 0) '-Restore ran'
$lid = Get-Lid; $sleep = Get-SleepTimer
Assert-True ($lid[0] -eq 1 -and $lid[1] -eq 1) 'repaired: lid close back to Sleep'
Assert-True ($sleep[0] -eq 1800 -and $sleep[1] -eq 900) 'repaired: sleep timer back to 30 / 15 min'

# ---------------------------------------------------------------- shared settings
Write-Host '== editions repair each other'
Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$ps1`" -On"
Wait-Until { (Test-Engaged 'Lid') -and (Test-Engaged 'Sleep') } 'script to switch on'
Stop-Process -Id (Get-ScriptInstance).ProcessId -Force
$p = Start-Process $exe -ArgumentList 'off' -Wait -PassThru
$lid = Get-Lid; $sleep = Get-SleepTimer
Assert-True ($p.ExitCode -eq 0 -and $lid[0] -eq 1 -and $sleep[0] -eq 1800 -and $sleep[1] -eq 900) 'the exe put back what the script changed'

Write-Host 'All checks passed.'
