# Security Policy

## Supported versions

Only the latest release and the `main` branch receive fixes.

## Reporting a vulnerability

Please **do not open a public issue**. Use GitHub's private reporting:
**Security → Report a vulnerability** on this repository.

If that is unavailable, contact the maintainer through the links on the [GitHub profile](https://github.com/Matthew-Garay).

Include: affected file and line, steps to reproduce, impact, and a suggested fix if you have one.

Expected response: acknowledgement within 7 days and a fix or plan within 30 days.

## Scope

In scope:

- Command injection through parameters, the install folder or the generated blocker script
- Privilege escalation through the install folder, the scheduled task or temp files
- Deletion of files outside the Adobe Genuine paths listed in `Get-GenuineCandidatePaths`
- Weaknesses in the `irm | iex` launch flow

Out of scope:

- Vulnerabilities in Adobe Acrobat or Adobe Genuine Service (report them to Adobe)
- Licensing questions

## For users

Running `irm ... | iex` executes remote code with your privileges. Read the script first, or clone the repository and run it locally. To avoid changes on `main`, use a tagged release in the URL, for example `v1.2.0`.
