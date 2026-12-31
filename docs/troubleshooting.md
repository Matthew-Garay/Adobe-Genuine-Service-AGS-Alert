# Troubleshooting

Start with the status report. It changes nothing:

```powershell
.\scripts\AdobeServiceBlocker.ps1 -Status
```

The log is in the install folder: `%ProgramFiles%\AGSBlocker\blocker.log` (the previous log is `blocker.log.1`, kept when the log passes 1 MB).

## "Running scripts is disabled on this system"

Allow scripts for your user, then run the script again:

```powershell
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy Bypass
```

## The script does not get Administrator rights

A local copy opens again and Windows asks for permission. If you declined, or you used the one-line command, open PowerShell with **Run as administrator** and run the script again.

## An Acrobat alert still appears

- Run `-Status`. `ServiceStartType` should be `Disabled`, `BackgroundWatchers` should be `1` or more, and `GenuineFoldersPresent` should be `False`.
- If the service is `Running` or the watcher is missing, reinstall with `-Force`.
- Restart Windows and check the log for `Terminated process` and `Disabled service` lines.
- If the alert still appears, open an issue with the `-Status` output (see the bug report template).

## AGSService comes back

The blocker checks the service every two minutes and disables it again. If it stays enabled, check that the scheduled task `AdobeGenuineDailyBlocker` exists and is not disabled, then run `-Force`.

## "Could not remove" during install

The folder is probably in use. Close Adobe apps, restart Windows and run the script again with `-Force`.

## Files from Adobe Genuine are gone and I need them back

Install deletes the folders without moving them to the Recycle Bin. A zip is kept only when the install used `-KeepBackup`; it is in `%ProgramFiles%\AGSBlocker\backups`. Otherwise, reinstall Adobe Acrobat from Adobe's own website.

## I want to uninstall it

```powershell
.\scripts\AdobeServiceBlocker.ps1 -Uninstall
```

This removes the scheduled task, the firewall rules and the install folder, and restores the original `AGSService` startup type. Folders and scheduled tasks deleted during install stay deleted, including the Acrobat update task: repair or reinstall Acrobat to get them back.
