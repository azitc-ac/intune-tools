# Intune Tools

Tools for Microsoft Intune, one folder per tool. Windows PowerShell 5.1, Microsoft Graph.

| Tool | What it does |
| --- | --- |
| [**GroupAppAssignment**](GroupAppAssignment/README.md) | Intune assignments seen from a group (or All users / All devices): apps, configuration profiles (templates and settings catalog), compliance, app configuration, app protection, policy sets – what is assigned in which mode, plus adding, changing and removing assignments. Platform filter (default iOS). |
| [**IntuneWin32Helper**](IntuneWin32Helper/README.md) | Create and deploy Intune Win32 apps with PSADT: packages the source, builds detection and requirement rules, uploads to Intune and updates existing apps. WinGet apps supported; the target tenant is picked once per run across several apps. |

## Rückkehrpunkte

Freigegebene Stände stehen mit ihren bekannten
Einschränkungen in [RELEASES.md](RELEASES.md). Dort steht auch, wie man dorthin
zurückkehrt und welche Grenzen der aktuelle Stand hat.

## Repository conventions

All `.ps1` files are UTF-8 with BOM (otherwise Windows PowerShell 5.1 mangles non-ASCII characters) and run
on Windows PowerShell 5.1. Line endings: CRLF via `.gitattributes`.

Each tool carries its own `VERSION` file, one line, read by the tool and shown in its window title,
so a screenshot shows which build ran. IntuneWin32Helper's checks live in its `Tests/` folder
(`Tests/Invoke-RepoChecks.ps1` plus the `Tests/Test-*.ps1` behaviour tests), GroupAppAssignment's in
`Test-GroupAppAssignment.ps1`.

Repository hooks: `sh .githooks/installieren.sh` once per working copy. The pre-commit hook runs the
checks of every tool touched by the commit and bumps that tool's `VERSION`.

Author: Alexander Zarenko IT Consulting (AZITC).

## License

MIT – see `LICENSE`.
