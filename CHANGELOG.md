# Changelog

All notable changes to this project are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.2.0] - 2026-12-24

### Added

- Install removes the Adobe Genuine folders from Program Files, Program Files (x86) and ProgramData (`AdobeGCClient`, `AdobeGCInvoker`, `Adobe Genuine Software Integrity Service`) and checks that they are gone. `-SkipPurge` keeps them; `-KeepBackup` saves a zip of them first.
- A background watcher stops `AGSService`, `AdobeGCClient` and `AdobeCleanUpUtility` as soon as they start, using process start events with a one-second polling fallback.
- The service and the Adobe Genuine scheduled tasks are checked every minute, so changes made by Adobe are reverted.
- `-Force` stops a running blocker before reinstalling.
- `-Status` shows whether the watcher is running.
- `-DailyTime`, `-InstallDirectory`, `-TaskName`, `-SkipPurge` and `-KeepBackup` parameters.

### Changed

- Default daily check time is `07:30` (it was `09:00`).

### Fixed

- `-WhatIf` stopped the Adobe Genuine processes. It now only previews the changes.

## [1.0.0] - 2026-11-21

### Added

- First release: stops and disables `AGSService`, terminates `AGSService` and `AdobeGCClient`, and disables the Adobe Genuine scheduled tasks.
- Daily and startup `SYSTEM` task that repeats those checks.
- Original service startup type saved on install and restored by `-Uninstall`.
- Rotating log file, `-Status`, `-Uninstall` and `-WhatIf`.

[Unreleased]: https://github.com/Matthew-Garay/Adobe-Genuine-Service-AGS-Alert/compare/v1.2.0...HEAD
[1.2.0]: https://github.com/Matthew-Garay/Adobe-Genuine-Service-AGS-Alert/compare/v1.0...v1.2.0
[1.0.0]: https://github.com/Matthew-Garay/Adobe-Genuine-Service-AGS-Alert/releases/tag/v1.0
