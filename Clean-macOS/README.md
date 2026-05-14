# Clean-macOS

> Interactive macOS performance audit & cleanup. Analyze first, confirm each cleanup. No bloatware, no surprises.

Built for daily-driver Macs that have been continuously upgraded for years and feel slow. Replaces the original `Clean-macOS.sh` (which was broken — it called `diskutil repairPermissions` which no longer exists since macOS 10.11, and stored sudo passwords in shell variables).

![Banner and health snapshot](screenshots/01-banner-health.png)

## At a glance

- **Two phases**: read-only **analyze** → per-item confirm **cleanup**
- **Never destructive without consent**: every cleanup item prompts `y / n / d`etails `/ q`uit
- **Never touches managed agents**: Defender, Heimdal, Intune, Global Secure Access etc. are filtered out
- **Logs everything** to `~/Library/Logs/macos-cleanup/<timestamp>.log`
- **One file, no dependencies**: pure Bash 3.2 (macOS default)
- **Targets Apple Silicon + macOS 13+**, also works on Intel and older versions

Real-world test on a 4-year-old MacBook Pro M1 Max with 32 GB RAM, continuously upgraded to macOS 26.5:
**87.2 GB of reclaimable cache identified, 84.5 GB cleaned safely** in a single run.

## Quick start

```bash
# From the script's directory:
./Clean-macOS.sh                 # full interactive run
./Clean-macOS.sh --analyze-only  # read-only report, no prompts
./Clean-macOS.sh --help          # all flags
```

## What it analyzes

Six analyze phases, then a findings summary, then per-item cleanup prompts.

### [1/6] Health snapshot

Quick read of system health — disk, memory, swap, load average vs CPU count, Spotlight indexing status, uptime, power assertions, top 5 CPU consumers, and an explanatory call-out for noisy background agents.

Background-agent detection is what often explains "why is my Mac slow":

| Agent | What it is |
|-------|------------|
| `wdavdaemon*` / `MsMpEng` | Microsoft Defender real-time scanning |
| `Heimdal*` / `HM-*` | Heimdal Security agent |
| `GSAClient`, `gsa*` | Microsoft Global Secure Access |
| `intuneMDMAgent` | Intune MDM agent |
| `kernel_task` (sustained high) | Often thermal throttling — check fan/case |

### [2/6] User caches

![User caches](screenshots/02-user-caches.png)

Top 15 entries under `~/Library/Caches`, with size. Flags browser caches (Edge, Chrome, Firefox, Brave) and Apple service caches > 50 MB.

### [3/6] Containers & Application Support

![Containers and Application Support](screenshots/03-containers-appsupport.png)

Top 10 of `~/Library/Containers` and `~/Library/Application Support`.

Special-cases the **Apple Podcasts streamed media cache** which can silently grow to 50-100+ GB. The real path is `Containers/com.apple.podcasts/Data/tmp/StreamedMedia/` and the Podcasts app never prunes it automatically — every streamed episode lives there forever.

### [4/6] Installed applications

![Apps inventory](screenshots/04-apps-inventory.png)

Lists apps under `/Applications` and `~/Applications` that have **never been opened** or **not opened in 180+ days**. Uses real Spotlight metadata (`mdls -name kMDItemLastUsedDate`, `mdls -name kMDItemUseCount`), not filesystem mtime — mtime is changed by macOS during updates and is meaningless as a usage signal.

The list filters out background-agent apps (Defender, OneDrive, Company Portal, Heimdal, GSA, Yubico Auth, web-eid, PowerShell helper, Teams helper, Claude Code URL Handler, etc.) that aren't supposed to be launched manually.

Flags `x86_64`-only apps that run through Rosetta on Apple Silicon — they use more memory and CPU than native `arm64` builds.

**No app is auto-deleted.** Use AppCleaner (free) or the vendor's uninstaller to remove apps, which cleans up support files too.

### [5/6] Launch agents & background helpers

![Launch agents](screenshots/05-launch-agents.png)

Inventory across all four locations:

| Location | When it starts |
|----------|----------------|
| System Settings → Login Items | At login (managed via UI) |
| `~/Library/LaunchAgents` | At login, your user only |
| `/Library/LaunchAgents` | At login, all users |
| `/Library/LaunchDaemons` | At boot, as root |

Marked but **not removed**. Removing a `.plist` while the parent app is still installed is fragile — the app often re-creates it on next launch. The right way is to uninstall the app via its own uninstaller (Zoom has one; Adobe has Creative Cloud Cleaner Tool; etc.) and the agent goes with it.

Items prefixed `com.microsoft.intune*`, `com.microsoft.wdav*`, `com.microsoft.naas.globalsecure*`, `com.heimdal*` are managed corporate agents — removing them may break IT compliance.

### [6/6] Other locations & creative checks

Things most cleanup scripts miss:

- **Downloads age distribution** — files older than 90 days
- **iOS device backups** in `~/Library/Application Support/MobileSync/Backup` (from cable-connected iPhones/iPads)
- **Sleep image** at `/private/var/vm/sleepimage` (equal to RAM size on machines with safe-sleep)
- **Diagnostic crash reports** in `~/Library/Logs/DiagnosticReports` and `/Library/Logs/DiagnosticReports`
- **Third-party kernel extensions** (`kextstat | grep -v com.apple`) — known performance/crash source
- **App translocation** — apps dragged from a `.dmg` and run from a random `/private/var/folders/.../AppTranslocation/` mount
- **Spotlight indexing of dev folders** — `~/Workspaces`, `~/Developer`, `~/Code` being indexed wrecks Spotlight performance (node_modules etc.)

### Optional: developer caches

Skipped by default. Covers:

- Xcode DerivedData, Archives, iOS DeviceSupport (old iOS versions Xcode never deletes)
- iOS Simulator devices
- Homebrew cache (`brew cleanup --prune=all -s`)
- Docker data
- `node_modules` in `~/Workspaces`, `~/Developer`, `~/Code`, `~/Projects` (only reports — use `npx npkill` to clean)
- npm / pnpm / yarn / pip / cargo caches

## Findings summary

![Findings summary](screenshots/08-findings-summary.png)

All actionable items aggregated with size + risk tier:

| Tier | Meaning |
|------|---------|
| <span style="color:#0a0">safe</span> | App auto-rebuilds on demand. No data loss. |
| <span style="color:#aa0">moderate</span> | Needs app or system restart, may re-download. |
| <span style="color:#a00">aggressive</span> | Irreversible (e.g. local iOS backups). Require explicit confirm. |

## Cleanup prompts

![Cleanup prompt example](screenshots/09-cleanup-prompt.png)

Each item: `y` / `n` / `d`etails / `q`uit.

For **browser caches > 2 GB**, the script warns that Microsoft Defender real-time scanning makes the rm slow (2-10 minutes for tens of thousands of small files) and offers to skip it. The faster alternative is the browser's own "Clear browsing data" UI — `Cmd+Shift+Delete` inside the browser. The browser uses its own file handles which Defender doesn't intercept the same way, so it finishes in seconds.

## Quick maintenance actions

![Done summary](screenshots/10-done.png)

After per-item cleanup, three optional one-shots:

1. **Flush DNS cache** (default yes) — `dscacheutil -flushcache` + `killall -HUP mDNSResponder`
2. **Purge inactive memory** (default no) — `sudo purge`
3. **Re-prioritize Spotlight** (default no) — only run if Spotlight feels broken; full reindex can run for hours and load up the CPU

## What the script intentionally does NOT do

- Restart the Mac — reboot manually after big system-cache changes
- Uninstall applications — use AppCleaner or the vendor's uninstaller
- Touch managed security agents (Defender, Heimdal, Intune, GSA)
- Delete iCloud / OneDrive content — only local caches
- Cache the sudo password in a shell variable — uses `sudo -v` for OS-level caching with a backgrounded keep-alive loop
- Auto-delete apps based on filesystem mtime (which doesn't measure usage)

## Flags

```
--analyze-only    Read-only report. No prompts, no deletions.
--yes, -y         Auto-accept "safe" cleanups without prompting.
                  Moderate / aggressive cleanups still prompt.
--include-dev     Analyze dev caches without asking.
--skip-dev        Never analyze dev caches.
--no-color        Plain output.
-h, --help        Show help.
```

## Logging

Every run writes a timestamped log:

```
~/Library/Logs/macos-cleanup/<timestamp>.log
```

The log records every prompt, every cleanup action, and every freed-bytes measurement. Useful if something gets cleaned that shouldn't have, or if you want a record of what was done.

## Live progress for big cleanups

For any cleanup item over **1 GB**, the script forks a background watcher that re-measures the target every 3 seconds and updates a single status line in place:

```
   09:50:32  remaining 2.1 GB  (76% gone)
```

This makes Defender-slowed deletions visible — without it, `rm -rf` on tens of thousands of small files looks frozen for many minutes. The watcher is killed cleanly when the cleanup finishes (and from the exit trap if the user hits `Ctrl+C`).

If you ever want to verify externally — open another terminal and:

```bash
while true; do
  echo "$(date +%H:%M:%S)  $(du -sh ~/Library/Caches/Microsoft\ Edge 2>/dev/null | awk '{print $1}')"
  sleep 5
done
```

## Known limitations

- **Firefox / Mozilla cache cleanup**: uses `cache2/` instead of `Cache/`. The current rm pattern doesn't match, so `freed = 0 B`. Workaround: clear via the browser's own UI.
- **No automated app uninstaller**: by design — use AppCleaner.

## Why not CleanMyMac / MacPaw?

Those tools work but are paid subscriptions, install their own background agents and helper daemons, and most of what they do can be done with native macOS tools and shell. This script uses only:

```
du  tmutil  mdls  mdutil  pmset  kextstat  lsof  launchctl  osascript
pgrep  pkill  brew  dscacheutil  killall  purge  qlmanage  defaults  sysctl
```

## Repo layout

```
macOS/Clean-macOS/
├── Clean-macOS.sh    # main script
├── README.md                   # this file
└── screenshots/                # screenshots referenced above (01..10)
```

## Disclaimer

Provided AS-IS with no warranty. Test in a low-stakes environment before running on a mission-critical machine. The author has run it on his own daily-driver machine — see "Real-world test" above. Has a Time Machine? Even better. Has none? The script warns you and asks for explicit confirmation before destructive operations.
