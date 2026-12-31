<div align="center">

<img src="assets/logos/adobe-acrobat.png" alt="Adobe Acrobat" width="88" height="88">

# Adobe Genuine Service Blocker

**Stops Adobe Genuine Service (AGS) and keeps it disabled, so Adobe Acrobat stops showing unlicensed-app alerts.** It runs in the background and reverts the changes Adobe makes to the service and its tasks.

Windows 10 and 11 &nbsp;·&nbsp; PowerShell 5.1+ &nbsp;·&nbsp; Uninstall command included &nbsp;·&nbsp; No external dependencies

<br>

<p>
<img src="assets/screenshots/adobe-genuine-alert.png" alt="The Adobe Genuine Service alert dialog that the blocker prevents" width="520">
</p>

</div>

<br>

## How to Install

> [!IMPORTANT]
> The script needs **Administrator** rights. The one-line command stops if PowerShell is not elevated; a local copy asks for permission and opens again.

### Option 1 · One command (recommended)

**1.** Open the **Start menu**, search for **PowerShell**, right-click it and choose **Run as administrator**.

**2.** Only the first time, and only if Windows blocks scripts:

```powershell
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy Bypass
```

**3.** Run the blocker:

```powershell
irm https://raw.githubusercontent.com/Matthew-Garay/Adobe-Genuine-Service-AGS-Alert/main/scripts/AdobeServiceBlocker.ps1 | iex
```

> [!NOTE]
> `irm` downloads the script from GitHub and `iex` runs it in memory. To run a fixed release instead of the latest code, replace `main` in the URL with a tag such as `v1.2.0`. Options can differ between releases.

### Option 2 · Run a local copy

Use this if you want to read the script before running it.

**1.** Download the repository with **Code → Download ZIP** and extract it, or clone it:

```powershell
git clone https://github.com/Matthew-Garay/Adobe-Genuine-Service-AGS-Alert.git
```

**2.** Open PowerShell as Administrator inside the folder and run:

```powershell
.\scripts\AdobeServiceBlocker.ps1
```

**3.** To uninstall it:

```powershell
.\scripts\AdobeServiceBlocker.ps1 -Uninstall
```

> [!TIP]
> Run `.\scripts\AdobeServiceBlocker.ps1 -WhatIf` first to see the changes without applying them.

<br>

## Options

| Command | What it does |
| --- | --- |
| `.\AdobeServiceBlocker.ps1` | Installs the blocker, removes the Adobe Genuine folders and starts the background watcher |
| `-Status` | Shows the service, processes, watcher and scheduled tasks. Changes nothing |
| `-WhatIf` | Shows what would change without applying it |
| `-Uninstall` | Removes the scheduled task and the install folder, removes the firewall rules and restores the service startup type. Deleted tasks and folders are not restored |
| `-Force` | Reinstalls over an existing installation |
| `-DailyTime 13:30` | Time of the daily check, in 24-hour `HH:mm` format (default `07:30`) |
| `-NoFirewall` | Does not create the outbound firewall rules |
| `-KeepBackup` | Saves a zip of the removed folders in `InstallDirectory\backups` |
| `-InstallDirectory <path>` | Install folder (default `%ProgramFiles%\AGSBlocker`) |
| `-TaskName <name>` | Name of the scheduled task (default `AdobeGenuineDailyBlocker`) |

<br>

## What It Does

- Stops `AGSService` and sets its startup type to **Disabled**.
- Watches for `AGSService`, `AdobeGCClient` and `AdobeCleanUpUtility`, and stops them as soon as they start. If process events are not available, it checks every two seconds instead.
- Checks the service and the Adobe Genuine scheduled tasks every two minutes, so a change made by an Adobe update is reverted.
- **Deletes** the Adobe Genuine and Adobe update scheduled tasks (`AdobeGCInvoker`, `Adobe-Genuine`, `Adobe Acrobat Update Task` and `AdobeUpdate`).
- Creates outbound firewall rules (`Block_AGS_*`) for the Adobe Genuine programs, unless you use `-NoFirewall`.
- Runs at Windows startup and every day at the set time, as `SYSTEM`.
- Saves the original service state in `state.json`, so `-Uninstall` can restore it.
- Logs every action to `blocker.log` in the install folder.

> [!CAUTION]
> During install, the blocker **deletes** the Adobe Genuine folders in `Common Files\Adobe` (`AdobeGCClient`, `AdobeGCInvoker`) and `Adobe\Adobe Genuine Software Integrity Service`, under Program Files, Program Files (x86) and ProgramData. Deleted files are not sent to the Recycle Bin. Use `-KeepBackup` to keep a zip of them.
>
> It also **deletes** the Acrobat update task, so Acrobat no longer updates itself. Install security updates by hand from **Help → Check for updates**.

<br>

## Detected AGS Prompts & Error Messages

These are the alerts that come from AGS, and that the blocker stops:

- **Countdown banners:** `THIS APP WILL DISABLE IN 10 DAYS / 5 DAYS / 1 DAY`, `THIS UNLICENSED ADOBE APP WILL BE DISABLED SOON`, `THIS UNLICENSED ADOBE APP HAS BEEN DISABLED`, `UNLICENSED ADOBE APP DETECTED`
- **Main alerts:** `This unlicensed Adobe app is not genuine and will be disabled soon`, `This unlicensed Adobe app has been disabled`, `Sorry, this Adobe app is not available`, `You have one or more unlicensed Adobe apps on your device`, `The Adobe software you are using is not genuine`
- **Window and service titles:** `Adobe Genuine Service Alert`, `Adobe Genuine Software Integrity Service`, `Adobe Genuine Verification Failure`, `Adobe Acrobat - Unlicensed App`
- **Grace-period and lockout copy:** *"Adobe offers you a 5-day grace period to switch to a genuine Adobe app at a discount and uninstall unlicensed Adobe apps."* / *"This unlicensed Adobe app has been disabled. We've alerted you multiple times that this app is not genuine and will be disabled."*

<br>

## System Requirements

<table>
  <tr>
    <td align="center" valign="top" width="25%"><img src="assets/requirements/windows.svg" alt="" width="48" height="48"><br><b>Windows 10 or 11</b><br><sub>32-bit or 64-bit</sub></td>
    <td align="center" valign="top" width="25%"><img src="assets/requirements/powershell.svg" alt="" width="48" height="48"><br><b>PowerShell 5.1+</b><br><sub>Included with Windows</sub></td>
    <td align="center" valign="top" width="25%"><img src="assets/requirements/admin.svg" alt="" width="48" height="48"><br><b>Administrator</b><br><sub>Stops services and removes files</sub></td>
    <td align="center" valign="top" width="25%"><img src="assets/logos/adobe-acrobat.png" alt="" width="48" height="48"><br><b>Adobe Acrobat</b><br><sub>The app that shows the alerts</sub></td>
  </tr>
</table>

<br>

## FAQ

<details>
<summary><b>Does this activate or license Adobe Acrobat?</b></summary>
<br>
No. The blocker stops Adobe Genuine Service and its alerts. It does not change your Acrobat license.
</details>

<details>
<summary><b>Why does it need Administrator rights?</b></summary>
<br>
It stops and configures a Windows service, changes scheduled tasks and removes folders in Program Files. Windows only allows that for administrators, so the script needs an elevated PowerShell.
</details>

<details>
<summary><b>Can I undo it?</b></summary>
<br>
Partly. <code>-Uninstall</code> removes the blocker and its firewall rules, and restores the service startup type. It does not bring back the deleted scheduled tasks or folders: for those, repair or reinstall Acrobat. With <code>-KeepBackup</code> you also have a zip of the folders.
</details>

<details>
<summary><b>Something went wrong. Where do I look?</b></summary>
<br>
Every action is written to <code>blocker.log</code> in <code>%ProgramFiles%\AGSBlocker</code>. Run <code>-Status</code> for the current state. The <a href="docs/troubleshooting.md">troubleshooting guide</a> lists the common problems and how to fix them.
</details>

<br>

## Project Structure

```text
Adobe-Genuine-Service-AGS-Alert/
├── scripts/
│   └── AdobeServiceBlocker.ps1       Blocker: install, -Status, -Uninstall
├── assets/                           Logo, screenshot, contact and requirement icons
├── docs/
│   └── troubleshooting.md            Common problems and how to read the log
├── .github/                          Issue and pull request templates, CI workflows
├── CHANGELOG.md                      Version history
├── CONTRIBUTING.md                   How to contribute
├── SECURITY.md                       How to report vulnerabilities
├── CODE_OF_CONDUCT.md                Community guidelines
├── LICENSE                           MIT License
└── README.md                         This file
```

<br>

## Contact

<div align="center">

<a href="mailto:1911.garay.perez@gmail.com" title="Gmail"><img src="assets/contact/gmail.svg" alt="Gmail" width="52" height="52"></a>&nbsp;&nbsp;&nbsp;&nbsp;<a href="https://github.com/Matthew-Garay" title="GitHub"><img src="assets/contact/github.svg" alt="GitHub" width="52" height="52"></a>&nbsp;&nbsp;&nbsp;&nbsp;<a href="https://www.linkedin.com/in/matthewgarayperez/" title="LinkedIn"><img src="assets/contact/linkedin.svg" alt="LinkedIn" width="52" height="52"></a>

</div>

<br>

---

<div align="center">
  <sub><b>Adobe Genuine Service Blocker</b> &nbsp;·&nbsp; Version 1.6.0 &nbsp;·&nbsp; MIT License</sub><br>
  <sub>Adobe Acrobat and Adobe Genuine Service are trademarks of Adobe Inc. App icons by <a href="https://icons8.com">Icons8</a>.</sub>
</div>
