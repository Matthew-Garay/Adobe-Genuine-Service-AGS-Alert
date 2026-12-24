# Contributing

Thanks for helping. Please read this before opening a PR.

## Ground rules

- This project only stops Adobe Genuine Service. **PRs that add Adobe installers, license keys, cracks or activation bypasses will be closed.**
- Keep every change reversible. Anything the blocker removes or changes must be restored by `-Uninstall`, or be documented as permanent.
- Be respectful: see [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
- Security issues go through [SECURITY.md](SECURITY.md), not public issues.

## Setup

Requirements: Windows 10/11, Windows PowerShell 5.1, and optionally [PSScriptAnalyzer](https://github.com/PowerShell/PSScriptAnalyzer).

```powershell
git clone https://github.com/Matthew-Garay/Adobe-Genuine-Service-AGS-Alert.git
cd Adobe-Genuine-Service-AGS-Alert
Install-Module PSScriptAnalyzer -Scope CurrentUser   # optional, for linting
Invoke-ScriptAnalyzer -Path scripts -Recurse
```

Test in a **virtual machine or disposable Windows install**, since the script stops services, removes folders and registers a scheduled task.

## Workflow

1. Open an issue for anything bigger than a typo.
2. Fork and create a branch: `feat/short-name`, `fix/short-name` or `docs/short-name`.
3. Make focused changes.
4. Run the checks below.
5. Open a PR using the template.

## Code guidelines

- Run as Administrator only through the checks in `Test-IsAdministrator`. Keep `$ErrorActionPreference = 'Stop'`.
- Every change that modifies the system must respect `-WhatIf` (use `ShouldProcess`).
- Do not add dependencies or download anything from the internet.
- Keep the list of paths the script removes as narrow as possible. Only `Get-GenuineCandidatePaths` decides what is deleted.
- Keep user-facing text in English.

## Checks before a PR

- [ ] `Invoke-ScriptAnalyzer -Path scripts -Recurse -Severity Error` shows no errors
- [ ] `-WhatIf` changes nothing on a test machine
- [ ] Tested on Windows (VM): install, `-Status` and `-Uninstall`
- [ ] README, docs and `CHANGELOG.md` updated if behavior changed

## Commit messages

Use [Conventional Commits](https://www.conventionalcommits.org/): `feat:`, `fix:`, `docs:`, `refactor:`, `chore:`, `ci:`.

## Releases

Maintainers keep `CHANGELOG.md` up to date ([Keep a Changelog](https://keepachangelog.com/), [SemVer](https://semver.org/)). For each release: move the `[Unreleased]` entries under a new version heading, commit, and tag the commit `vX.Y.Z` (for example `v1.2.0`).

Use a major version when a change breaks existing use (for example, removing a parameter), a minor version for new features, and a patch version for fixes.
