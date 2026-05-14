# Clean-OS

> Interactive cleanup tools for macOS and Windows. Analyze first, confirm each cleanup. No bloatware, no surprises.

[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

A pair of cross-OS cleanup utilities for people whose daily-driver machines have collected years of cache, temp files, abandoned apps, and background services. Built by an IT pro for IT pros — but usable by anyone.

## The two tools

| Tool | Platform | Status | Language |
|------|----------|--------|----------|
| [Clean-macOS](Clean-macOS/) | macOS 13+ (Apple Silicon and Intel) | **stable** | Bash 3.2 |
| [Clean-Windows](Clean-Windows/) | Windows 10/11 | **planning + skeleton** | PowerShell 5.1 / 7 |

## What they share

Both tools follow the same design principles:

- **Two-phase flow** — read-only **analyze** report, then per-item `y / n / d`etails `/ q`uit cleanup
- **Never destructive without consent** — every cleanup item prompts; no global "clean everything" mode
- **Never touches managed agents** — Defender, Intune, MDM clients, security software are filtered out of suggestion lists
- **Logs everything** to a timestamped file under the user's local app-log directory
- **One file, native shell** — no installer, no dependencies beyond what ships with the OS
- **Surfaces *why* the machine is slow** — top CPU consumers, background-agent CPU hogs explained, long uptimes flagged, indexing status checked

## Why a new tool when CleanMyMac / CCleaner exist?

Paid "all-in-one optimizer" apps install their own background agents, push subscriptions, and lock real-world cleanup behind a UI that hides what is being deleted. Clean-OS is the opposite: every operation is visible in the terminal, every cleanup is gated on a per-item prompt, and the source is auditable in a single file per platform.

## Quick start

```bash
# macOS
git clone https://github.com/maskovli/Clean-OS.git
cd Clean-OS/Clean-macOS
./Clean-macOS.sh --analyze-only

# Windows (when ready)
git clone https://github.com/maskovli/Clean-OS.git
cd Clean-OS\Clean-Windows
.\Clean-Windows.ps1 -AnalyzeOnly
```

## Real-world test results

| Date | Machine | OS | Tool | Reclaimed |
|------|---------|----|----|-----------|
| 2026-05 | MacBook Pro M1 Max, 32 GB | macOS 26.5 | Clean-macOS v2.0.0 | **84.5 GB** |

The biggest single find on that run was **74.7 GB of Apple Podcasts streamed media cache** in `~/Library/Containers/com.apple.podcasts/Data/tmp/StreamedMedia/` — a folder the Podcasts app never prunes automatically. See [Clean-macOS/README.md](Clean-macOS/README.md) for the full breakdown.

## License

[MIT](LICENSE). Use, modify, redistribute freely. Provided AS-IS with no warranty.

## Contributing

Pull requests welcome, especially:
- Additional creative checks (things most cleanup scripts miss)
- Windows port of features already in Clean-macOS
- Bug reports with reproduction steps

Keep changes single-file and dependency-free — that's the design constraint.
