<#
  LidAwake, script edition: one click in the tray keeps Windows fully running, even with the lid closed.
  Runs on Windows' built-in PowerShell, so there's nothing to compile or install. The exe edition
  (src\LidAwake.cs) behaves the same and shares the saved settings below. See README.md.

  While ON it changes these Windows power settings (battery and plugged in) for the current plan:
    - When I close the lid             -> Do nothing
    - Put my device to sleep after     -> Never      (also "hibernate after", if hibernation is on)
    - Turn off my screen after         -> Never      (only with "Keep screen on" ticked)
  Turning it OFF puts each one back. The originals are saved in HKCU\Software\LidAwake before
  anything changes, so if LidAwake is killed or the PC restarts while ON, the next start repairs it.
  If the lid had been left on "Do nothing" by hand, OFF sets it to Sleep.

  It only uses Windows' own powercfg tool. Between clicks nothing runs (0% CPU); while ON a
  once-a-minute battery check runs if "Turn off below 10% battery" is ticked.

  Start:   powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File LidAwake.ps1
  Options: -On [-Minutes N]      start already switched on
           -Restore              put any changed power settings back and quit (when LidAwake isn't running)
           -ExportIcon <path>    write the app icon (.ico) and quit
           -ExportPreview <path> write a PNG of the icons and quit
#>
param(
    [switch]$On,
    [int]$Minutes = 0,
    [switch]$Restore,
    [string]$ExportIcon,
    [string]$ExportPreview
)

Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$Version = '1.1.0'
$HomePage = 'https://github.com/Chintufp/LidAwake'
$RegPath = 'HKCU:\Software\LidAwake'
$DataDir = Join-Path $env:LOCALAPPDATA 'LidAwake'
$BatteryThreshold = 10
$Dash = [char]0x2014

$Power = @{
    Lid       = @{ Sub = '4f971e89-eebd-4455-a8de-9e59040e7347'; Id = '5ca83367-6e45-459f-a27b-476b1d01c936'; Fallback = 1 }
    Sleep     = @{ Sub = '238c9fa8-0aad-41ed-83f4-97be242c8f20'; Id = '29f6c1db-86da-48c5-9fdb-f2b67b1f44da'; Fallback = 1800 }
    Hibernate = @{ Sub = '238c9fa8-0aad-41ed-83f4-97be242c8f20'; Id = '9d7815a6-7ee4-497e-8888-515a05f02364'; Fallback = 0 }
    Screen    = @{ Sub = '7516b95f-f776-4464-8c53-06167f40cc99'; Id = '3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e'; Fallback = 600 }
}
$OverrideNames = 'Lid', 'Sleep', 'Hibernate', 'Screen'

# ---------------------------------------------------------------- settings and log

function Get-Setting([string]$Name, $Default) {
    $item = Get-ItemProperty -Path $RegPath -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $Default }
    return $item.$Name
}

function Set-Setting([string]$Name, $Value) {
    if (-not (Test-Path $RegPath)) { New-Item -Path $RegPath -Force | Out-Null }
    Set-ItemProperty -Path $RegPath -Name $Name -Value $Value
}

function Write-Log([string]$Message) {
    try {
        New-Item -ItemType Directory -Force $DataDir | Out-Null
        Add-Content -Path (Join-Path $DataDir 'LidAwake.log') -Value ('{0:s}  {1}' -f (Get-Date), $Message)
    } catch { }
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action } catch { Write-Log ('Error: ' + $_.Exception.Message + ' @ ' + $_.ScriptStackTrace) }
}

# ---------------------------------------------------------------- power settings (via powercfg)

function Get-ActiveScheme {
    $out = (powercfg /getactivescheme) -join ' '
    $m = [regex]::Match($out, '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}')
    if (-not $m.Success) { throw "Couldn't read the active power plan." }
    return $m.Value
}

# Returns @(ac, dc), or $null if the setting doesn't exist on this PC.
function Read-PowerValue([string]$Scheme, [string]$Name) {
    $s = $Power[$Name]
    $out = (powercfg /qh $Scheme $s.Sub $s.Id) -join "`n"
    if ($LASTEXITCODE -ne 0) { return $null }
    # The output always ends with "current AC" then "current DC", in any display language.
    $hex = [regex]::Matches($out, '0x[0-9a-fA-F]{8}')
    if ($hex.Count -lt 2) { return $null }
    return , @([Convert]::ToUInt32($hex[$hex.Count - 2].Value, 16), [Convert]::ToUInt32($hex[$hex.Count - 1].Value, 16))
}

function Write-PowerValue([string]$Scheme, [string]$Name, [uint32]$Ac, [uint32]$Dc) {
    $s = $Power[$Name]
    powercfg /setacvalueindex $Scheme $s.Sub $s.Id $Ac | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Windows wouldn't change the $Name setting (powercfg error $LASTEXITCODE)." }
    powercfg /setdcvalueindex $Scheme $s.Sub $s.Id $Dc | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Windows wouldn't change the $Name setting (powercfg error $LASTEXITCODE)." }
}

function Update-ActivePlan { powercfg /setactive SCHEME_CURRENT | Out-Null }

function Test-HibernationOn {
    (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -ErrorAction SilentlyContinue).HibernateEnabled -eq 1
}

function Enable-Override([string]$Name, [uint32]$Value) {
    $scheme = Get-ActiveScheme
    if ((Get-Setting "Engaged_$Name" 0) -eq 1 -and (Get-Setting "Scheme_$Name" '') -ne $scheme) {
        Disable-Override $Name | Out-Null   # the power plan was switched while ON; fix the old one first
    }
    if ((Get-Setting "Engaged_$Name" 0) -ne 1) {
        $current = Read-PowerValue $scheme $Name
        if ($null -eq $current) { Write-Log "Skipped $Name (not available on this PC)"; return }
        Set-Setting "Scheme_$Name" $scheme
        Set-Setting "AC_$Name" ([string]$current[0])
        Set-Setting "DC_$Name" ([string]$current[1])
        Set-Setting "Engaged_$Name" 1   # saved before anything is changed
    }
    Write-PowerValue $scheme $Name $Value $Value
}

# Returns $true if it changed something.
function Disable-Override([string]$Name) {
    if ((Get-Setting "Engaged_$Name" 0) -ne 1) { return $false }
    $scheme = Get-Setting "Scheme_$Name" ''
    if (-not $scheme) { $scheme = Get-ActiveScheme }
    $fallback = [string]$Power[$Name].Fallback
    $ac = [uint32](Get-Setting "AC_$Name" $fallback)
    $dc = [uint32](Get-Setting "DC_$Name" $fallback)
    if ($Name -eq 'Lid') {
        # OFF means closing the lid sleeps, even if it had been left on "Do nothing" by hand.
        if ($ac -eq 0) { $ac = 1 }
        if ($dc -eq 0) { $dc = 1 }
    }
    Write-PowerValue $scheme $Name $ac $dc
    Set-Setting "Engaged_$Name" 0
    return $true
}

function Restore-PowerSettings {
    $changed = $false
    $errors = @()
    foreach ($name in $OverrideNames) {
        try { if (Disable-Override $name) { $changed = $true } } catch { $errors += $_.Exception.Message }
    }
    if ($changed) { Update-ActivePlan }
    if ($errors) { throw ($errors -join ' ') }
}

function Test-LidIgnoredByWindows {
    try {
        $v = Read-PowerValue (Get-ActiveScheme) 'Lid'
        return ($null -ne $v -and $v[0] -eq 0 -and $v[1] -eq 0)
    } catch { return $false }
}

# ---------------------------------------------------------------- icon art

function New-Point([double]$X, [double]$Y) { New-Object System.Drawing.PointF ([single]$X), ([single]$Y) }

# ON: a steaming coffee cup in Claude orange. OFF: an empty cup outline in the taskbar's text colour.
# Drawn on a 16x16 grid and scaled to the size asked for.
function New-CupBitmap([bool]$IsOn, [bool]$LightTaskbar, [int]$Size) {
    $bmp = New-Object System.Drawing.Bitmap $Size, $Size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.Clear([System.Drawing.Color]::Transparent)
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $scale = [single]($Size / 16.0)
        $g.ScaleTransform($scale, $scale)

        if ($IsOn) { $color = [System.Drawing.Color]::FromArgb(255, 0xD9, 0x77, 0x57) }
        elseif ($LightTaskbar) { $color = [System.Drawing.Color]::FromArgb(255, 0x1C, 0x1C, 0x1C) }
        else { $color = [System.Drawing.Color]::White }

        $body = New-Object System.Drawing.Drawing2D.GraphicsPath
        $body.AddLine([single]1.6, [single]6.4, [single]11.0, [single]6.4)
        $body.AddLine([single]11.0, [single]6.4, [single]11.0, [single]11.5)
        $body.AddArc([single]6.0, [single]9.0, [single]5.0, [single]5.0, [single]0, [single]90)
        $body.AddLine([single]8.5, [single]14.0, [single]4.1, [single]14.0)
        $body.AddArc([single]1.6, [single]9.0, [single]5.0, [single]5.0, [single]90, [single]90)
        $body.CloseFigure()

        $handle = New-Object System.Drawing.Pen $color, ([single]1.4)
        $handle.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $handle.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $g.DrawArc($handle, [single]9.2, [single]7.6, [single]5.2, [single]4.6, [single]-90, [single]180)

        if ($IsOn) {
            $fill = New-Object System.Drawing.SolidBrush $color
            $g.FillPath($fill, $body)
            $steam = New-Object System.Drawing.Pen $color, ([single]1.1)
            $steam.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
            $steam.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
            $g.DrawBezier($steam, (New-Point 4.6 4.8), (New-Point 3.6 3.6), (New-Point 5.6 2.6), (New-Point 4.6 1.0))
            $g.DrawBezier($steam, (New-Point 7.9 4.8), (New-Point 6.9 3.6), (New-Point 8.9 2.6), (New-Point 7.9 1.0))
            $fill.Dispose(); $steam.Dispose()
        } else {
            $outline = New-Object System.Drawing.Pen $color, ([single]1.3)
            $outline.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
            $g.DrawPath($outline, $body)
            $outline.Dispose()
        }
        $handle.Dispose(); $body.Dispose()
    } finally { $g.Dispose() }
    return $bmp
}

function Get-DibBytes([System.Drawing.Bitmap]$Bmp) {
    $w = $Bmp.Width; $h = $Bmp.Height
    $maskStride = [int][Math]::Floor(($w + 31) / 32) * 4
    $ms = New-Object System.IO.MemoryStream
    $bw = New-Object System.IO.BinaryWriter $ms
    $bw.Write([int]40); $bw.Write([int]$w); $bw.Write([int]($h * 2))
    $bw.Write([int16]1); $bw.Write([int16]32)
    $bw.Write([int]0); $bw.Write([int]($w * $h * 4 + $maskStride * $h))
    $bw.Write([int]0); $bw.Write([int]0); $bw.Write([int]0); $bw.Write([int]0)
    $rect = New-Object System.Drawing.Rectangle 0, 0, $w, $h
    $bits = $Bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    try {
        $row = New-Object byte[] ($w * 4)
        for ($y = $h - 1; $y -ge 0; $y--) {   # DIBs are stored bottom-up
            [System.Runtime.InteropServices.Marshal]::Copy([IntPtr]($bits.Scan0.ToInt64() + [int64]$y * $bits.Stride), $row, 0, $row.Length)
            $bw.Write($row)
        }
    } finally { $Bmp.UnlockBits($bits) }
    $bw.Write((New-Object byte[] ($maskStride * $h)))
    $bw.Flush()
    return , $ms.ToArray()
}

function Get-PngBytes([System.Drawing.Bitmap]$Bmp) {
    $ms = New-Object System.IO.MemoryStream
    $Bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    return , $ms.ToArray()
}

# .ico with 32-bit entries (PNG for 256px) so the edges keep their transparency.
function ConvertTo-IcoBytes([System.Drawing.Bitmap[]]$Images) {
    $entries = New-Object 'System.Collections.Generic.List[byte[]]'
    foreach ($b in $Images) {
        if ($b.Width -ge 256) { $entries.Add([byte[]](Get-PngBytes $b)) } else { $entries.Add([byte[]](Get-DibBytes $b)) }
    }
    $ms = New-Object System.IO.MemoryStream
    $w = New-Object System.IO.BinaryWriter $ms
    $w.Write([int16]0); $w.Write([int16]1); $w.Write([int16]$Images.Count)
    $offset = 6 + 16 * $Images.Count
    for ($i = 0; $i -lt $Images.Count; $i++) {
        $sz = $Images[$i].Width
        $dim = if ($sz -ge 256) { 0 } else { $sz }
        $w.Write([byte]$dim); $w.Write([byte]$dim); $w.Write([byte]0); $w.Write([byte]0)
        $w.Write([int16]1); $w.Write([int16]32)
        $w.Write([int]$entries[$i].Length); $w.Write([int]$offset)
        $offset += $entries[$i].Length
    }
    foreach ($e in $entries) { $w.Write($e) }
    $w.Flush()
    return , $ms.ToArray()
}

function New-CupIcon([bool]$IsOn, [bool]$LightTaskbar, [int]$Size) {
    $bmp = New-CupBitmap $IsOn $LightTaskbar $Size
    try {
        $bytes = [byte[]](ConvertTo-IcoBytes @($bmp))
        $ms = New-Object System.IO.MemoryStream (, $bytes)
        return New-Object System.Drawing.Icon $ms, $Size, $Size
    } finally { $bmp.Dispose() }
}

if ($ExportIcon) {
    $bitmaps = foreach ($sz in 16, 20, 24, 32, 40, 48, 64, 256) { New-CupBitmap $true $false $sz }
    [System.IO.File]::WriteAllBytes($ExportIcon, [byte[]](ConvertTo-IcoBytes $bitmaps))
    foreach ($b in $bitmaps) { $b.Dispose() }
    return
}

if ($ExportPreview) {
    # Off and on, as they look on a dark and on a light taskbar.
    $sheet = New-Object System.Drawing.Bitmap 400, 200
    $g = [System.Drawing.Graphics]::FromImage($sheet)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $font = New-Object System.Drawing.Font 'Segoe UI', 11
    foreach ($row in 0, 1) {
        $light = $row -eq 1
        $bg = if ($light) { [System.Drawing.Color]::FromArgb(243, 243, 243) } else { [System.Drawing.Color]::FromArgb(32, 32, 32) }
        $fg = if ($light) { [System.Drawing.Color]::FromArgb(90, 90, 90) } else { [System.Drawing.Color]::FromArgb(170, 170, 170) }
        $g.FillRectangle((New-Object System.Drawing.SolidBrush $bg), 0, $row * 100, 400, 100)
        $col = 0
        foreach ($isOn in $false, $true) {
            $icon = New-CupBitmap $isOn $light 64
            $g.DrawImage($icon, 40 + $col * 200, $row * 100 + 18)
            $label = if ($isOn) { 'on' } else { 'off' }
            $g.DrawString($label, $font, (New-Object System.Drawing.SolidBrush $fg), [single](120 + $col * 200), [single]($row * 100 + 38))
            $icon.Dispose()
            $col++
        }
    }
    $sheet.Save($ExportPreview, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $sheet.Dispose()
    return
}

if ($Restore) {
    $running = $null
    if ([System.Threading.Mutex]::TryOpenExisting('Local\LidAwake.SingleInstance', [ref]$running)) {
        Write-Host 'LidAwake is running. Turn it off from its tray menu instead.'
        exit 1
    }
    try { Restore-PowerSettings; Write-Host 'Power settings are back to normal.' }
    catch { Write-Host "Couldn't put everything back: $($_.Exception.Message)"; exit 1 }
    return
}

# ---------------------------------------------------------------- startup and tray placement

$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$LaunchExe = Join-Path $env:WINDIR 'System32\conhost.exe'
$LaunchArgs = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`""

function Test-Startup { $null -ne (Get-ItemProperty $RunKey -Name LidAwake -ErrorAction SilentlyContinue) }

function Set-Startup([bool]$Enabled) {
    if ($Enabled) { Set-ItemProperty $RunKey -Name LidAwake -Value "`"$LaunchExe`" $LaunchArgs" }
    else { Remove-ItemProperty $RunKey -Name LidAwake -ErrorAction SilentlyContinue }
}

# Windows 11 hides new tray icons in the ^ overflow; show this one in the taskbar (first run only).
function Show-TrayIconInTaskbar {
    $root = 'HKCU:\Control Panel\NotifyIconSettings'
    if (-not (Test-Path $root)) { return $false }
    foreach ($key in Get-ChildItem $root) {
        $p = Get-ItemProperty $key.PSPath
        if ($p.ExecutablePath -like '*\powershell.exe' -and $p.InitialTooltip -like 'LidAwake*') {
            Set-ItemProperty $key.PSPath -Name IsPromoted -Value 1 -Type DWord
            return $true
        }
    }
    return $false
}

# ---------------------------------------------------------------- app

$createdNew = $false
$mutex = [System.Threading.Mutex]::new($true, 'Local\LidAwake.SingleInstance', [ref]$createdNew)
if (-not $createdNew) { return }   # already running

[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetUnhandledExceptionMode([System.Windows.Forms.UnhandledExceptionMode]::CatchException)
[System.Windows.Forms.Application]::add_ThreadException({ param($s, $e) Write-Log ('Unhandled: ' + $e.Exception) })

$script:Active = $false
$script:Until = $null
$script:KeepScreen = (Get-Setting 'KeepScreenOn' 0) -eq 1
$script:BatteryGuard = (Get-Setting 'BatteryGuard' 1) -eq 1
$script:IconOn = $null
$script:IconOff = $null
$script:IconLight = $null

# If the last run ended while ON (killed, crashed, restarted), put the settings back now.
# Starting with -On takes them over as they are instead, so there's no moment where the lid would sleep.
if (-not $On) { Invoke-Safely { Restore-PowerSettings } }

$tray = New-Object System.Windows.Forms.NotifyIcon
$endTimer = New-Object System.Windows.Forms.Timer
$batteryTimer = New-Object System.Windows.Forms.Timer
$batteryTimer.Interval = 60000

function Show-Note([string]$Title, [string]$Text) {
    $tray.ShowBalloonTip(5000, $Title, $Text, [System.Windows.Forms.ToolTipIcon]::None)
}

function Update-Icons {
    $light = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue).SystemUsesLightTheme -eq 1
    if ($script:IconOn -and $script:IconLight -eq $light) { return }
    $dpi = (Get-ItemProperty 'HKCU:\Control Panel\Desktop\WindowMetrics' -ErrorAction SilentlyContinue).AppliedDPI
    if (-not $dpi) { $dpi = 96 }
    $size = [int][Math]::Round(16 * $dpi / 96)
    $old = @($script:IconOn, $script:IconOff)
    $script:IconOn = New-CupIcon $true $light $size
    $script:IconOff = New-CupIcon $false $light $size
    $script:IconLight = $light
    $tray.Icon = if ($script:Active) { $script:IconOn } else { $script:IconOff }
    foreach ($i in $old) { if ($i) { $i.Dispose() } }
}

function Update-Ui {
    Update-Icons
    if (-not $script:Active) {
        if (Test-LidIgnoredByWindows) { $status = "Off $Dash Windows is set to ignore the lid" }
        else { $status = "Off $Dash closing the lid sleeps" }
    } elseif ($null -eq $script:Until) {
        $status = "On $Dash stays awake with the lid closed"
    } else {
        $status = "On until $($script:Until.ToString('t')) $Dash lid can be closed"
    }
    $miStatus.Text = $status
    $miToggle.Text = if ($script:Active) { 'Turn off' } else { 'Turn on' }
    $miScreen.Checked = $script:KeepScreen
    $miBattery.Checked = $script:BatteryGuard
    $miStartup.Checked = Test-Startup
    $tray.Icon = if ($script:Active) { $script:IconOn } else { $script:IconOff }
    $tip = "LidAwake: $status"
    if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }
    $tray.Text = $tip
}

function Start-Awake([int]$ForMinutes = 0) {
    $problem = $null
    try {
        Enable-Override 'Lid' 0
        Enable-Override 'Sleep' 0
        if (Test-HibernationOn) { Enable-Override 'Hibernate' 0 }
        if ($script:KeepScreen) { Enable-Override 'Screen' 0 } else { Disable-Override 'Screen' | Out-Null }
        Update-ActivePlan
    } catch { $problem = $_.Exception.Message; Write-Log "Turn on: $problem" }

    $script:Active = $true
    if ($ForMinutes -gt 0) { $script:Until = (Get-Date).AddMinutes($ForMinutes); Set-EndTimer }
    else { $script:Until = $null; $endTimer.Stop() }
    if ($script:BatteryGuard) { $batteryTimer.Start() }
    Update-Ui
    if ($problem) { Show-Note "Couldn't change all power settings" $problem }
    Test-Battery
}

function Stop-Awake([string]$Reason) {
    $script:Active = $false
    $script:Until = $null
    $endTimer.Stop()
    $batteryTimer.Stop()
    $problem = $null
    try { Restore-PowerSettings } catch { $problem = $_.Exception.Message; Write-Log "Turn off: $problem" }
    Update-Ui
    if ($problem) { Show-Note "Couldn't put a power setting back" "$problem Check Control Panel > Power Options." }
    elseif ($Reason) { Show-Note 'LidAwake turned off' $Reason }
}

function Switch-Awake { if ($script:Active) { Stop-Awake $null } else { Start-Awake 0 } }

function Set-EndTimer {
    $endTimer.Stop()
    $ms = ($script:Until - (Get-Date)).TotalMilliseconds
    if ($ms -le 0) { Stop-Awake "Time's up. Your PC can sleep normally again."; return }
    $endTimer.Interval = [int][Math]::Min($ms + 250, [int]::MaxValue)
    $endTimer.Start()
}

function Test-Battery {
    if (-not ($script:Active -and $script:BatteryGuard)) { return }
    $ps = [System.Windows.Forms.SystemInformation]::PowerStatus
    if ($ps.PowerLineStatus -ne [System.Windows.Forms.PowerLineStatus]::Offline) { return }
    $pct = [int][Math]::Round($ps.BatteryLifePercent * 100)
    if ($pct -le $BatteryThreshold) {
        Stop-Awake "Battery is at $pct%, so your PC can sleep again. Plug in, or untick `"Turn off below $BatteryThreshold% battery`"."
    }
}

$endTimer.add_Tick({
    Invoke-Safely {
        $endTimer.Stop()
        if ($script:Active -and $null -ne $script:Until) {
            if ((Get-Date) -ge $script:Until) { Stop-Awake "Time's up. Your PC can sleep normally again." } else { Set-EndTimer }
        }
    }
})
$batteryTimer.add_Tick({ Invoke-Safely { Test-Battery } })

# ---- menu (right-click); left-click toggles
$miStatus = New-Object System.Windows.Forms.MenuItem 'Off'
$miStatus.Enabled = $false
$miToggle = New-Object System.Windows.Forms.MenuItem 'Turn on'
$miToggle.DefaultItem = $true
$miToggle.add_Click({ Invoke-Safely { Switch-Awake } })

$miFor = New-Object System.Windows.Forms.MenuItem 'Turn on for'
foreach ($choice in @(@(30, '30 minutes'), @(60, '1 hour'), @(120, '2 hours'), @(240, '4 hours'), @(480, '8 hours'))) {
    $item = New-Object System.Windows.Forms.MenuItem $choice[1]
    $item.Tag = $choice[0]
    $item.add_Click({ param($s, $e) $m = [int]$s.Tag; Invoke-Safely { Start-Awake $m } })
    [void]$miFor.MenuItems.Add($item)
}

$miScreen = New-Object System.Windows.Forms.MenuItem 'Keep screen on too'
$miScreen.add_Click({
    Invoke-Safely {
        $script:KeepScreen = -not $script:KeepScreen
        Set-Setting 'KeepScreenOn' ([int]$script:KeepScreen)
        if ($script:Active) {
            if ($script:KeepScreen) { Enable-Override 'Screen' 0 } else { Disable-Override 'Screen' | Out-Null }
            Update-ActivePlan
        }
        Update-Ui
    }
})

$miBattery = New-Object System.Windows.Forms.MenuItem "Turn off below $BatteryThreshold% battery"
$miBattery.add_Click({
    Invoke-Safely {
        $script:BatteryGuard = -not $script:BatteryGuard
        Set-Setting 'BatteryGuard' ([int]$script:BatteryGuard)
        if ($script:Active -and $script:BatteryGuard) { $batteryTimer.Start() } else { $batteryTimer.Stop() }
        Update-Ui
        Test-Battery
    }
})

$miStartup = New-Object System.Windows.Forms.MenuItem 'Start with Windows'
$miStartup.add_Click({ Invoke-Safely { Set-Startup (-not (Test-Startup)); Update-Ui } })

$miAbout = New-Object System.Windows.Forms.MenuItem "About LidAwake $Version"
$miAbout.add_Click({ Invoke-Safely { Start-Process $HomePage } })

$miExit = New-Object System.Windows.Forms.MenuItem 'Exit'
$miExit.add_Click({
    Invoke-Safely {
        if ($script:Active) { Stop-Awake $null } else { Restore-PowerSettings }
    }
    $tray.Visible = $false
    [System.Windows.Forms.Application]::Exit()
})

$menu = New-Object System.Windows.Forms.ContextMenu
foreach ($mi in @($miStatus, '-', $miToggle, $miFor, '-', $miScreen, $miBattery, $miStartup, '-', $miAbout, $miExit)) {
    if ($mi -is [string]) { [void]$menu.MenuItems.Add('-') } else { [void]$menu.MenuItems.Add($mi) }
}
$menu.add_Popup({ Invoke-Safely { Update-Ui } })

$tray.ContextMenu = $menu
$tray.add_MouseClick({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Invoke-Safely { Switch-Awake } }
})
Invoke-Safely { Update-Ui }
$tray.Visible = $true

if (Test-Startup) { Set-Startup $true }   # keep the path current if the script moved

if ((Get-Setting 'FirstRunDone' 0) -ne 1) {
    Set-Setting 'FirstRunDone' 1
    Set-Startup $true
    Show-Note 'LidAwake is in your tray' 'Click the cup to keep your PC fully running, even with the lid closed. Right-click for more.'
    $script:PromoteTries = 0
    $promoteTimer = New-Object System.Windows.Forms.Timer
    $promoteTimer.Interval = 3000
    $promoteTimer.add_Tick({
        Invoke-Safely {
            $script:PromoteTries++
            if ((Show-TrayIconInTaskbar) -or $script:PromoteTries -ge 5) { $promoteTimer.Stop() }
        }
    })
    $promoteTimer.Start()
}

if ($On) { Invoke-Safely { Start-Awake $Minutes } }

[System.Windows.Forms.Application]::Run()

$tray.Dispose()
$mutex.ReleaseMutex()
