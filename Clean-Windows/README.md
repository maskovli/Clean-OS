# Clean-Windows

> Interactive Windows 10/11 performance audit & cleanup. Status: **planning + skeleton** — not yet functional.

PowerShell counterpart to [Clean-macOS](../Clean-macOS/). Same two-phase flow (analyze → per-item confirm), same logging philosophy, same safety rules around managed corporate agents.

## Status

This folder contains:

| File | Status |
|------|--------|
| `Clean-Windows.ps1` | Skeleton only — argument parsing, helpers, phase function stubs. Does not yet delete anything. |
| `README.md` | This file — feature roadmap and design notes. |

## Planned analyze phases

The Windows version mirrors the six-phase macOS structure, with platform-specific content.

### [1/6] Health snapshot
- Free disk per drive (Get-PSDrive), warn at <15%, error at <10%
- RAM committed / available (Get-CimInstance Win32_OperatingSystem)
- Pagefile usage
- Uptime (Get-CimInstance Win32_OperatingSystem.LastBootUpTime); warn at >14 days
- Top 5 CPU consumers (`Get-Process | Sort-Object CPU -Descending`)
- Background agents to call out (Defender, OneDrive sync, Intune Management Extension, Search Indexer)
- Windows Update service state
- Search index status

### [2/6] User profile caches
- `%LOCALAPPDATA%\Temp`
- `%TEMP%`
- `%LOCALAPPDATA%\Microsoft\Windows\INetCache`
- `%LOCALAPPDATA%\Microsoft\Windows\WebCache`
- `%LOCALAPPDATA%\Microsoft\Windows\Explorer\thumbcache_*.db` (icon cache)
- Browser caches: Edge, Chrome, Firefox, Brave
- Recycle Bin per drive

### [3/6] System caches & update bloat
- `C:\Windows\Temp`
- `C:\Windows\SoftwareDistribution\Download` (Windows Update download cache)
- `C:\Windows\Logs\CBS` (Component Based Servicing logs)
- `C:\Windows\Logs\WindowsUpdate`
- `C:\Windows\Installer\$PatchCache$`
- `C:\Windows\Prefetch` (informational — usually keep)
- WinSxS component store size (`DISM /Online /Cleanup-Image /AnalyzeComponentStore`)
- `Windows.old` (only present after major version upgrade — huge)
- Memory dumps: `C:\Windows\MEMORY.DMP` + `C:\Windows\Minidump\*`
- `C:\Windows\SoftwareDistribution\DataStore\Logs\*`

### [4/6] Installed applications inventory
- All entries from registry uninstall keys (HKLM + HKCU + WOW6432Node)
- Last-used heuristic: AppCompat database, Prefetch presence, Recently Used registry
- Flag x86 apps that could be replaced with x64 native (informational)
- Detect duplicates and old versions side-by-side
- Universal Windows Apps (Get-AppxPackage) — separate list because uninstall path is different

### [5/6] Startup & background services
- Startup folder (per-user + all-users)
- Run / RunOnce registry keys (HKCU + HKLM)
- Task Scheduler tasks added by third-party apps (filter out Microsoft\Windows\*)
- Services with `StartMode = Auto` from non-Microsoft publishers
- Active scheduled tasks (`Get-ScheduledTask`)
- Listed but never auto-modified — same philosophy as Clean-macOS

### [6/6] Other locations & creative checks
- WSL distros (`wsl --list --verbose`) with `ext4.vhdx` sizes
- Docker Desktop data (`%LOCALAPPDATA%\Docker\wsl\*`)
- Old .NET SDKs / runtimes (`dotnet --list-sdks`, `dotnet --list-runtimes`)
- Hyper-V VHD sizes
- OneDrive cache state
- Mail app stored attachments
- Microsoft Store cached app installers
- Print spooler queue stuck jobs
- Old user profiles on multi-user machines (`C:\Users\<other>` not used in 90+ days)
- Event log sizes (warn if > 100 MB total)
- Telemetry / ETW logs
- Pinned start-menu apps whose underlying app is missing
- BSOD frequency from last 90 days

### Optional: developer caches
- npm / pnpm / yarn cache (per-user)
- pip cache (`%LOCALAPPDATA%\pip\Cache`)
- NuGet packages cache
- Maven `.m2` repo
- Gradle caches
- Visual Studio `.vs`, `bin`, `obj` folders across `~\source\repos`
- JetBrains caches
- `node_modules` finder (same pattern as Clean-macOS)

## What it will intentionally NOT do

- Touch Windows Defender or its quarantine (managed)
- Modify Intune/SCCM-deployed apps or their policies
- Modify domain Group Policy or AD-joined config
- Clear DNS cache or arp tables without consent (default no)
- Remove pagefile or hiberfile (informational only — those are tied to system features)
- Run `sfc /scannow` or `DISM /RestoreHealth` (these can take 30+ min; show command for user to run manually)
- Auto-uninstall any application
- Cache the user's password
- Auto-restart the machine

## Cleanup tiers

Same as macOS:

| Tier | Meaning |
|------|---------|
| `safe` | App auto-rebuilds; no data loss |
| `moderate` | Needs app/system restart; re-downloads |
| `aggressive` | Irreversible — `Windows.old`, user profiles, etc. — require typed `yes` to confirm |

## Notes specific to Windows

- **Run as administrator** required for system-level cleanups (`C:\Windows\Temp`, SoftwareDistribution, DISM ops). Script will warn if not elevated.
- **Defender real-time scanning** can make file deletion very slow, same as macOS. Mitigation: live progress watcher for ops > 1 GB.
- **Group Policy** may prevent some operations. Script logs and skips with explanation rather than failing hard.
- **Built-in alternatives**:
  - Storage Sense (Settings → System → Storage) handles temp files automatically
  - Disk Cleanup (`cleanmgr /sageset`) is the classic tool
  - `DISM /Online /Cleanup-Image /StartComponentCleanup /ResetBase` for WinSxS

Clean-Windows aims to expose what those tools hide, give per-item visibility, and surface less-obvious findings.

## How to contribute (when the time comes)

Same constraints as Clean-macOS:
- Single-file PowerShell script
- No external modules required (must work on stock PS 5.1 that ships with Windows 10+)
- Every destructive op is gated by a per-item prompt
- Logs everything

PRs welcome once the skeleton is fleshed out. For now, this is a roadmap document.
