# LidAwake

**Close your laptop lid and keep everything running.** One click in the Windows tray, a bit like Amphetamine on the Mac.

![LidAwake's tray icon: an empty cup when off, an orange steaming cup when on, on dark and light taskbars](docs/icons.png)

Keep-awake tools like PowerToys Awake stop Windows from falling asleep *on its own*, but closing the lid still puts the laptop to sleep. LidAwake handles both: click the cup, close the lid, walk away. Downloads, builds, AI agents and calls keep going. Click it again and your laptop behaves normally.

- **Left-click** the tray icon to switch on or off
- Turn on **for 30 minutes, or 1, 2, 4 or 8 hours**
- **Turns itself off at 10% battery** so a closed laptop can't run itself flat (you can untick this)
- Optional **keep screen on too**
- **Starts with Windows**, needs **no admin rights**
- **Puts your settings back**, even after a crash or a restart
- **0% CPU** while idle, matches a dark or light taskbar

## Install

### Exe edition (simplest)

1. Download **LidAwake.exe** from the [latest release](https://github.com/Chintufp/LidAwake/releases/latest).
2. Move it to a folder where it can stay (for example `Documents\LidAwake`) and double-click it.
3. Windows will probably say *"Windows protected your PC"*, because the exe isn't code-signed. Click **More info → Run anyway**. The source is all here if you'd like to check it or build it yourself.

### Script edition

The same app as one readable PowerShell file. It runs on the PowerShell that comes with Windows, so there's no .exe to download.

1. Download **LidAwake-script.zip** from the [latest release](https://github.com/Chintufp/LidAwake/releases/latest) and unzip it.
2. In that folder, run:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
   ```

### From source

```powershell
git clone https://github.com/Chintufp/LidAwake
cd LidAwake
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Edition Exe
```

Leave out `-Edition Exe` to install the script edition. Building needs nothing extra: `build.ps1` uses the C# compiler that is part of Windows.

## Using it

Look for the coffee cup next to the clock. On Windows 11 it pins itself there the first time it runs; otherwise check the **^** overflow.

| | |
|---|---|
| Empty cup | **Off.** Windows behaves normally. |
| Orange steaming cup | **On.** Closing the lid won't put the PC to sleep. |
| Left-click | Switch on or off |
| Right-click | Timers, options, exit |

> **Heads-up:** a closed laptop that's still running can get hot. Don't put it in a bag while LidAwake is on.

## How it works

Windows has two separate reasons for putting a laptop to sleep:

1. **The idle timer** ("put my device to sleep after 10 minutes"). Apps can pause it by holding a *wake lock*, which tells Windows "I'm busy, don't sleep". That's what PowerToys Awake and similar tools do.
2. **The lid switch.** Closing the lid runs the *lid close action* from your power plan, which is "Sleep" by default. Closing the lid counts as a deliberate action, so Windows ignores wake locks here. That's why keep-awake tools can't keep a closed laptop running.

So when you switch LidAwake on, it:

- sets **"When I close the lid" to "Do nothing"** (on battery and plugged in) in your current power plan. It's the same setting you'd change by hand in *Control Panel → Power Options*.
- stops the idle timer. The exe edition holds a wake lock (`SetThreadExecutionState`, the same thing PowerToys Awake uses). The script edition sets "Sleep after" to *Never* while it's on.

Before it changes anything, it saves your original values under `HKCU\Software\LidAwake`. When you switch it off, it puts them back. If LidAwake was killed or the PC restarted while it was on, it fixes things the next time it starts. One deliberate exception: if your lid was already set to "Do nothing", switching LidAwake off sets it to **Sleep**, because *off* means normal laptop behaviour.

It needs no admin rights because Windows lets every user change their own power plan.

### Which edition?

| | Exe edition | Script edition |
|---|---|---|
| Written in | C# ([`src/LidAwake.cs`](src/LidAwake.cs)) | PowerShell ([`LidAwake.ps1`](LidAwake.ps1)) |
| Stops the idle timer with | a wake lock | "Sleep after: Never" while on |
| Memory | about 25 MB | about 100 MB (it's a PowerShell process) |
| CPU while idle | 0% | 0% |
| Get it | one .exe download | unzip and run `install.ps1` |

Both editions have the same menu and share their saved settings. You can switch editions at any time, and each can repair what the other changed.

## Command line

```text
LidAwake.exe on [minutes]   switch on (starts LidAwake if it isn't running)
LidAwake.exe off            switch off
LidAwake.exe toggle
LidAwake.exe exit

LidAwake.ps1 -On [-Minutes N]   start switched on
LidAwake.ps1 -Restore           put changed power settings back (when LidAwake isn't running)
```

## Uninstall

- **Exe edition:** right-click the cup, untick **Start with Windows**, click **Exit** (that puts your settings back), then delete `LidAwake.exe`.
- **Installed with `install.ps1`:** from the same folder, run

  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall
  ```

## Building and testing

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\build.ps1        # dist\LidAwake.exe and dist\LidAwake-script.zip
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\smoke.ps1  # changes real power settings: use a test PC
```

Every push is built and tested by GitHub Actions on a fresh Windows machine. Pushing a `v*` tag publishes a release.

## License

[MIT](LICENSE)
