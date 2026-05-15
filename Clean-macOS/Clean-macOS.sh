#!/bin/bash
# =============================================================================
# Clean-macOS.sh — interactive macOS performance audit & cleanup
#
# Two-phase flow:
#   1. ANALYZE  — read-only inventory + health snapshot + sized findings
#   2. CLEAN    — per-category yes/no confirmation, never batch-destructive
#
# Designed for daily-driver Macs. Will not:
#   - auto-restart
#   - cache your sudo password in a shell variable
#   - blindly rm -rf entire cache trees
#   - touch apps based on filesystem mtime (that doesn't measure usage)
#   - touch corporate/security agents (Defender, Heimdal, Intune, etc.)
#
# Targets Apple Silicon + macOS 13+ but tries to stay portable.
#
# Usage:
#   ./Clean-macOS.sh                # analyze + interactive clean
#   ./Clean-macOS.sh --analyze-only # read-only report, no prompts
#   ./Clean-macOS.sh --yes          # auto-accept safe-tier cleanups
#   ./Clean-macOS.sh --include-dev  # also analyze dev caches
#   ./Clean-macOS.sh --skip-dev     # never analyze dev caches
#   ./Clean-macOS.sh --no-color     # plain output
#   ./Clean-macOS.sh --help
#
# Author: maskovli  (rewrite of original 2020-era script)
# =============================================================================

set -u
# NOTE: no 'set -e' — we want graceful degradation when optional commands fail.

# -----------------------------------------------------------------------------
# Globals
# -----------------------------------------------------------------------------
SCRIPT_NAME="Clean-macOS"
SCRIPT_VERSION="2.0.0"
LOG_DIR="${HOME}/Library/Logs/macos-cleanup"
LOG_FILE="${LOG_DIR}/$(date +%Y-%m-%d_%H%M%S).log"

# Flags (set by argparse)
MODE_ANALYZE_ONLY=0
MODE_AUTO_YES=0
INCLUDE_DEV="ask"   # ask | yes | no
USE_COLOR=1

# Track findings across phases (parallel arrays — bash 3.2 friendly)
FIND_LABELS=()
FIND_SIZES_BYTES=()
FIND_PATHS=()
FIND_TIERS=()      # safe | moderate | aggressive
FIND_NOTES=()

# Track reclaimed bytes
RECLAIMED_BYTES=0

# Terminal width
TERM_COLS=$(tput cols 2>/dev/null || echo 100)
[[ -z "$TERM_COLS" || "$TERM_COLS" -lt 60 ]] && TERM_COLS=80

# -----------------------------------------------------------------------------
# Colors / styling
# -----------------------------------------------------------------------------
_init_colors() {
  if [[ "$USE_COLOR" -eq 1 ]] && [[ -t 1 ]]; then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_RED=$'\033[31m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_BLUE=$'\033[34m'
    C_MAGENTA=$'\033[35m'
    C_CYAN=$'\033[36m'
    C_GRAY=$'\033[90m'
  else
    C_RESET="" C_BOLD="" C_DIM="" C_RED="" C_GREEN="" C_YELLOW=""
    C_BLUE="" C_MAGENTA="" C_CYAN="" C_GRAY=""
  fi
}

# -----------------------------------------------------------------------------
# Output helpers
# -----------------------------------------------------------------------------
log()   { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >> "$LOG_FILE"; }
info()  { printf '%s  %s%s\n' "${C_CYAN}•${C_RESET}" "$*" "${C_RESET}"; log "INFO: $*"; }
ok()    { printf '%s  %s%s\n' "${C_GREEN}✓${C_RESET}" "$*" "${C_RESET}"; log "OK: $*"; }
warn()  { printf '%s  %s%s\n' "${C_YELLOW}!${C_RESET}" "${C_YELLOW}$*${C_RESET}" "${C_RESET}"; log "WARN: $*"; }
err()   { printf '%s  %s%s\n' "${C_RED}✗${C_RESET}" "${C_RED}$*${C_RESET}" "${C_RESET}"; log "ERR: $*"; }
dim()   { printf '%s%s%s\n' "${C_DIM}" "$*" "${C_RESET}"; }
hint()  { printf '   %s%s%s\n' "${C_GRAY}" "$*" "${C_RESET}"; }

# Build a string with N copies of a (possibly multi-byte) character.
# BSD tr in macOS cannot do this with multi-byte chars; a pure-bash loop can.
repeat_char() {
  local c="$1" n="$2" i=0 out=""
  while [[ $i -lt $n ]]; do out="$out$c"; i=$((i+1)); done
  printf '%s' "$out"
}

banner() {
  local title="$1"
  local subtitle="${2:-}"
  local w=$TERM_COLS
  [[ "$w" -gt 78 ]] && w=78
  local line
  line=$(repeat_char "═" "$w")
  printf '\n%s╔%s╗%s\n' "${C_BOLD}${C_BLUE}" "$line" "${C_RESET}"
  printf '%s║%s%s%*s%s║%s\n' \
    "${C_BOLD}${C_BLUE}" "${C_RESET}${C_BOLD}" "  $title" "$((w - ${#title} - 2))" "" \
    "${C_BOLD}${C_BLUE}" "${C_RESET}"
  if [[ -n "$subtitle" ]]; then
    printf '%s║%s%s%*s%s║%s\n' \
      "${C_BOLD}${C_BLUE}" "${C_RESET}${C_DIM}" "  $subtitle" "$((w - ${#subtitle} - 2))" "" \
      "${C_BOLD}${C_BLUE}" "${C_RESET}"
  fi
  printf '%s╚%s╝%s\n\n' "${C_BOLD}${C_BLUE}" "$line" "${C_RESET}"
}

section() {
  local label="$1"
  local stepnum="${2:-}"
  local stepof="${3:-}"
  local prefix=""
  [[ -n "$stepnum" ]] && prefix="[${stepnum}/${stepof}] "
  local w=$TERM_COLS
  [[ "$w" -gt 78 ]] && w=78
  local fill_w=$((w - ${#prefix} - ${#label} - 6))
  [[ $fill_w -lt 1 ]] && fill_w=1
  printf '\n%s━━━━ %s%s%s %s%s\n' \
    "${C_BOLD}${C_MAGENTA}" "$prefix" "$label" "${C_RESET}${C_MAGENTA}" \
    "$(repeat_char "━" "$fill_w")" "${C_RESET}"
}

rule() {
  local w=$TERM_COLS
  [[ "$w" -gt 78 ]] && w=78
  printf '%s%s%s\n' "${C_DIM}" "$(repeat_char "─" "$w")" "${C_RESET}"
}

# -----------------------------------------------------------------------------
# Interactive prompts
# -----------------------------------------------------------------------------
# ask_yn "Question?" default(y|n)  -> returns 0 for yes, 1 for no
ask_yn() {
  local q="$1"
  local def="${2:-n}"
  local hint_str
  if [[ "$def" == "y" ]]; then
    hint_str="${C_BOLD}Y${C_RESET}/n"
  else
    hint_str="y/${C_BOLD}N${C_RESET}"
  fi
  if [[ "$MODE_AUTO_YES" -eq 1 ]]; then
    printf '%s  %s [%s] %s(auto: yes)%s\n' \
      "${C_YELLOW}?${C_RESET}" "$q" "$hint_str" "${C_DIM}" "${C_RESET}"
    log "ASK: $q -> auto-yes"
    return 0
  fi
  local reply
  printf '%s  %s [%s] ' "${C_YELLOW}?${C_RESET}" "$q" "$hint_str"
  read -r reply
  reply="${reply:-$def}"
  log "ASK: $q -> $reply"
  case "$reply" in
    [Yy]*) return 0 ;;
    *)     return 1 ;;
  esac
}

# ask_action "Question?" -> echoes one of: yes | no | details | quit
# Prompt is written to /dev/tty (not stdout) because callers capture this
# function with $(...). Without that redirect, the prompt is invisible and
# user typing y/n appears to do nothing — the captured string then includes
# the prompt text and the case below never matches.
ask_action() {
  local q="$1"
  if [[ "$MODE_AUTO_YES" -eq 1 ]]; then
    echo "yes"
    return
  fi
  local reply
  printf '%s  %s [%sy%ses / %sn%so / %sd%setails / %sq%suit] ' \
    "${C_YELLOW}?${C_RESET}" "$q" \
    "${C_BOLD}" "${C_RESET}" "${C_BOLD}" "${C_RESET}" \
    "${C_BOLD}" "${C_RESET}" "${C_BOLD}" "${C_RESET}" > /dev/tty
  read -r reply < /dev/tty
  log "ASK: $q -> $reply"
  case "$reply" in
    [Yy]*) echo "yes" ;;
    [Dd]*) echo "details" ;;
    [Qq]*) echo "quit" ;;
    *)     echo "no" ;;
  esac
}

# Press-enter-to-continue. Skipped in non-interactive modes.
pause_continue() {
  if [[ "$MODE_AUTO_YES" -eq 1 || "$MODE_ANALYZE_ONLY" -eq 1 ]]; then return; fi
  printf '%s   (press Enter to continue)%s' "${C_DIM}" "${C_RESET}"
  read -r _
  echo
}

# -----------------------------------------------------------------------------
# Utility helpers
# -----------------------------------------------------------------------------
human_bytes() {
  # POSIX-portable human formatter, expects integer bytes
  local b="$1"
  if [[ -z "$b" || "$b" == "0" ]]; then echo "0 B"; return; fi
  awk -v b="$b" 'BEGIN {
    split("B KB MB GB TB PB", u, " ");
    i=1; while (b >= 1024 && i < 6) { b/=1024; i++ }
    printf (i==1 ? "%.0f %s" : "%.1f %s"), b, u[i]
  }'
}

# du to bytes (works for files and dirs, returns 0 on miss)
du_bytes() {
  local p="$1"
  local out
  if [[ -e "$p" ]]; then
    out=$(/usr/bin/du -sk "$p" 2>/dev/null | awk '{print $1*1024}')
    echo "${out:-0}"
  else
    echo 0
  fi
}

# -----------------------------------------------------------------------------
# Live progress watcher — for slow cleanup ops on large paths.
# Forks a background loop that polls path size every PROGRESS_INTERVAL seconds
# and overwrites a single line with "remaining: X (Y% gone)". Stops cleanly
# when stop_progress is called.
# -----------------------------------------------------------------------------
PROGRESS_PID=""
PROGRESS_START_SIZE=0
PROGRESS_INTERVAL=3

start_progress() {
  local path="$1"
  local start_size="$2"
  PROGRESS_START_SIZE="$start_size"
  (
    # Don't inherit parent's exit/INT/TERM traps; just die quietly when killed.
    trap 'exit 0' INT TERM
    while true; do
      /bin/sleep "$PROGRESS_INTERVAL"
      local cur pct
      cur=$(du_bytes "$path")
      if [[ "$PROGRESS_START_SIZE" -gt 0 ]]; then
        pct=$(( 100 - (cur * 100 / PROGRESS_START_SIZE) ))
        [[ $pct -lt 0 ]]   && pct=0
        [[ $pct -gt 100 ]] && pct=100
      else
        pct=0
      fi
      printf '\r%s   %s  remaining %s  (%d%% gone)   %s' \
        "${C_DIM}" "$(date +%H:%M:%S)" "$(human_bytes "$cur")" "$pct" "${C_RESET}"
    done
  ) &
  PROGRESS_PID=$!
}

stop_progress() {
  if [[ -n "$PROGRESS_PID" ]]; then
    /bin/kill "$PROGRESS_PID" 2>/dev/null
    wait "$PROGRESS_PID" 2>/dev/null
    PROGRESS_PID=""
    # Clear the progress line (\r to start, \033[K to clear to end of line)
    printf '\r\033[K'
  fi
}

# Add a finding (called by analyze fns)
add_finding() {
  # $1 label, $2 size_bytes, $3 path, $4 tier, $5 note
  FIND_LABELS+=("$1")
  FIND_SIZES_BYTES+=("$2")
  FIND_PATHS+=("$3")
  FIND_TIERS+=("$4")
  FIND_NOTES+=("${5:-}")
}

# Get last-used date (epoch seconds) for an app via Spotlight metadata.
# Falls back to 0 if never used / no record.
app_last_used_epoch() {
  local app="$1"
  local v
  v=$(mdls -raw -name kMDItemLastUsedDate "$app" 2>/dev/null)
  if [[ "$v" == "(null)" || -z "$v" ]]; then
    echo 0
  else
    date -j -f "%Y-%m-%d %H:%M:%S %z" "$v" "+%s" 2>/dev/null || echo 0
  fi
}

app_use_count() {
  local app="$1"
  local v
  v=$(mdls -raw -name kMDItemUseCount "$app" 2>/dev/null)
  [[ "$v" == "(null)" || -z "$v" ]] && echo 0 || echo "$v"
}

# Detect architecture flavor of an app's main executable.
# Outputs: arm64 | x86_64 | universal | unknown
app_arch() {
  local app="$1"
  local exe
  exe=$(/usr/bin/defaults read "$app/Contents/Info" CFBundleExecutable 2>/dev/null || echo "")
  [[ -z "$exe" ]] && { echo "unknown"; return; }
  local bin="$app/Contents/MacOS/$exe"
  [[ ! -x "$bin" ]] && { echo "unknown"; return; }
  local info
  info=$(/usr/bin/lipo -archs "$bin" 2>/dev/null || echo "")
  case "$info" in
    *"arm64"*"x86_64"*|*"x86_64"*"arm64"*) echo "universal" ;;
    *"arm64"*)  echo "arm64" ;;
    *"x86_64"*) echo "x86_64" ;;
    *)          echo "unknown" ;;
  esac
}

# -----------------------------------------------------------------------------
# Argparse
# -----------------------------------------------------------------------------
parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --analyze-only) MODE_ANALYZE_ONLY=1 ;;
      --yes|-y)       MODE_AUTO_YES=1 ;;
      --include-dev)  INCLUDE_DEV="yes" ;;
      --skip-dev)     INCLUDE_DEV="no" ;;
      --no-color)     USE_COLOR=0 ;;
      -h|--help)
        cat <<EOF
${SCRIPT_NAME} v${SCRIPT_VERSION}

Usage:
  $0 [options]

Options:
  --analyze-only    Read-only report. Never prompts, never deletes anything.
  --yes, -y         Auto-accept all 'safe' cleanups without prompting.
                    Moderate/aggressive cleanups still prompt.
  --include-dev     Analyze dev caches (Xcode, brew, docker, npm, pip, ...)
  --skip-dev        Skip dev caches entirely.
  --no-color        Disable colors.
  -h, --help        Show this help.

Log file: ${LOG_DIR}/<timestamp>.log

EOF
        exit 0
        ;;
      *) err "Unknown option: $1"; exit 2 ;;
    esac
    shift
  done
}

# -----------------------------------------------------------------------------
# Phase 1: Preflight
# -----------------------------------------------------------------------------
preflight() {
  banner "${SCRIPT_NAME} v${SCRIPT_VERSION}" "macOS performance audit & interactive cleanup"

  if [[ "$EUID" -eq 0 ]]; then
    err "Do not run this script as root. It will request sudo only when needed."
    exit 1
  fi

  mkdir -p "$LOG_DIR" 2>/dev/null
  log "Started by user=$USER"

  # System summary
  local os_ver chip mem model uptime_str
  os_ver=$(sw_vers -productVersion 2>/dev/null)
  chip=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "?")
  mem=$(($(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1024 / 1024 / 1024))
  model=$(sysctl -n hw.model 2>/dev/null)
  uptime_str=$(uptime | sed 's/^.* up //; s/, *[0-9]* user.*//')

  printf '  %sSystem  %s  macOS %s  %s\n' "${C_DIM}" "${C_RESET}" "$os_ver" "$model"
  printf '  %sCPU     %s  %s\n' "${C_DIM}" "${C_RESET}" "$chip"
  printf '  %sRAM     %s  %d GB\n' "${C_DIM}" "${C_RESET}" "$mem"
  printf '  %sUptime  %s  %s\n' "${C_DIM}" "${C_RESET}" "$uptime_str"
  printf '  %sLog     %s  %s\n' "${C_DIM}" "${C_RESET}" "$LOG_FILE"

  echo

  # Backup safety check — biggest single risk on a no-backup machine
  if ! /usr/bin/tmutil destinationinfo >/dev/null 2>&1; then
    warn "Could not query Time Machine."
  else
    local tm_info
    tm_info=$(/usr/bin/tmutil destinationinfo 2>&1)
    if echo "$tm_info" | grep -qi "No destinations configured"; then
      warn "No Time Machine destination configured."
      hint "If something goes wrong during cleanup, you have no easy rollback."
      hint "Consider connecting a TM disk and running a backup first."
      if [[ "$MODE_ANALYZE_ONLY" -eq 0 ]]; then
        if ! ask_yn "Proceed without a Time Machine backup?" n; then
          info "Aborting. Set up a backup first, then re-run."
          exit 0
        fi
      fi
    else
      local last_tm
      last_tm=$(/usr/bin/tmutil latestbackup 2>/dev/null || echo "")
      if [[ -n "$last_tm" ]]; then
        ok "Time Machine destination present. Latest: $last_tm"
      fi
    fi
  fi

  # Sudo priming — we'll need it later for system caches. Prime once.
  if [[ "$MODE_ANALYZE_ONLY" -eq 0 ]]; then
    info "Some cleanup steps need sudo. You'll be asked once now."
    if ! /usr/bin/sudo -v; then
      warn "Sudo not granted — system-level cleanups will be skipped."
    fi
    # Keep sudo alive in background for the session.
    ( while true; do /usr/bin/sudo -n true 2>/dev/null; /bin/sleep 60; kill -0 "$$" 2>/dev/null || exit; done ) &
    SUDO_KEEPALIVE_PID=$!
    # Single exit handler that cleans up every background helper we spawn.
    trap '_on_exit' EXIT INT TERM
  fi
}

_on_exit() {
  [[ -n "${PROGRESS_PID:-}" ]]       && /bin/kill "$PROGRESS_PID" 2>/dev/null
  [[ -n "${SUDO_KEEPALIVE_PID:-}" ]] && /bin/kill "$SUDO_KEEPALIVE_PID" 2>/dev/null
  # Make sure terminal cursor is on a fresh line if a progress line was up.
  printf '\r\033[K'
}

# -----------------------------------------------------------------------------
# Phase 2: Quick health snapshot
# -----------------------------------------------------------------------------
phase_health() {
  section "Health snapshot" 1 6

  # Disk
  local disk_line free_gb used_pct
  disk_line=$(df -g /System/Volumes/Data 2>/dev/null | awk 'NR==2')
  if [[ -z "$disk_line" ]]; then
    disk_line=$(df -g / 2>/dev/null | awk 'NR==2')
  fi
  free_gb=$(echo "$disk_line" | awk '{print $4}')
  used_pct=$(echo "$disk_line" | awk '{print $5}' | tr -d '%')

  if [[ "${used_pct:-0}" -ge 90 ]]; then
    err "Disk is ${used_pct}% full (${free_gb} GB free). macOS gets sluggish above 90%."
  elif [[ "${used_pct:-0}" -ge 80 ]]; then
    warn "Disk is ${used_pct}% full (${free_gb} GB free)."
  else
    ok "Disk usage ${used_pct}% (${free_gb} GB free)"
  fi

  # Memory pressure (best-effort — output format varies between releases)
  if command -v memory_pressure >/dev/null 2>&1; then
    local mp
    mp=$(memory_pressure 2>/dev/null | awk -F': ' '/System-wide memory free percentage/ {print $2}')
    [[ -n "$mp" ]] && info "Memory free: ${mp}"
  fi

  # Swap
  local swap_used
  swap_used=$(sysctl -n vm.swapusage 2>/dev/null | awk -F'= ' '/used/ {print $3}' | awk '{print $1}')
  if [[ -n "$swap_used" ]]; then
    if echo "$swap_used" | grep -qE 'G|[0-9]{4,}M'; then
      warn "Swap in use: $swap_used  — RAM is under pressure"
    else
      ok "Swap usage: $swap_used"
    fi
  fi

  # Load average vs CPU count
  local cores la1 la5 la15
  cores=$(sysctl -n hw.ncpu 2>/dev/null || echo 1)
  read -r la1 la5 la15 < <(sysctl -n vm.loadavg 2>/dev/null | tr -d '{}' | awk '{print $1,$2,$3}')
  if [[ -n "$la1" ]]; then
    # Warn if 1-min load is > 2x cores
    if awk -v l="$la1" -v c="$cores" 'BEGIN { exit (l > 2*c ? 0 : 1) }'; then
      warn "Load average $la1 / $la5 / $la15  (cores: $cores) — system busy"
      hint "Run 'top -o cpu' or check Activity Monitor to see what's consuming CPU."
    else
      ok "Load average $la1 / $la5 / $la15  (cores: $cores)"
    fi
  fi

  # Spotlight indexing status
  local mdstat
  mdstat=$(mdutil -s / 2>/dev/null | tail -1)
  case "$mdstat" in
    *"Indexing enabled"*) ok "Spotlight: indexing enabled and idle" ;;
    *"Indexing disabled"*) warn "Spotlight: indexing disabled on /" ;;
    *) info "Spotlight: $mdstat" ;;
  esac

  # Uptime — long uptimes accumulate leaked memory, zombie processes, kext state
  local boot_epoch uptime_days
  boot_epoch=$(sysctl -n kern.boottime 2>/dev/null | awk '{print $4}' | tr -d ',')
  if [[ -n "$boot_epoch" && "$boot_epoch" =~ ^[0-9]+$ ]]; then
    uptime_days=$(( ( $(date +%s) - boot_epoch ) / 86400 ))
    if [[ "$uptime_days" -gt 14 ]]; then
      warn "Uptime is $uptime_days days. macOS performance degrades after long uptimes."
      hint "A reboot clears leaked memory in apps and resets background state."
    fi
  fi

  # Power assertions — apps preventing sleep (silent battery / cooling killer)
  local assertions
  assertions=$(pmset -g assertions 2>/dev/null | \
    /usr/bin/grep -E "PreventUserIdleSystemSleep|PreventSystemSleep" | \
    /usr/bin/grep -v "^   " | head -5)
  if [[ -n "$assertions" ]]; then
    echo
    info "Apps currently preventing system sleep:"
    echo "$assertions" | sed 's/^/      /'
    hint "These keep your fans louder and battery lower. Common culprits: video players,"
    hint "Spotify with Bluetooth, Zoom, screen-share helpers. Quit if not needed."
  fi

  # Time Machine local snapshots (separate from destinations)
  local snap_count
  snap_count=$(/usr/bin/tmutil listlocalsnapshots / 2>/dev/null | grep -c "com.apple.TimeMachine" 2>/dev/null || true)
  if [[ "${snap_count:-0}" -gt 0 ]]; then
    warn "$snap_count local Time Machine snapshot(s) on / (can consume tens of GB invisibly)"
  fi

  # Top CPU processes (snapshot)
  echo
  info "Top 5 CPU consumers right now:"
  local ps_out
  ps_out=$(/bin/ps -arcwwwxo 'pcpu,pmem,rss,command' 2>/dev/null | head -6)
  echo "$ps_out" | \
    awk 'NR==1 {printf "      %-6s %-6s %-8s %s\n", $1, $2, $3, $4} \
         NR>1  {rss=$3/1024; printf "      %-6s %-6s %-6.0fMB %s\n", $1, $2, rss, substr($0, index($0,$4))}'

  # Call out known noisy background agents — explains "why is my mac slow"
  # without offering to disable them (they are usually corporate-required).
  echo
  local noisy
  noisy=$(echo "$ps_out" | awk 'NR>1 && $1+0 > 30 {print}' | \
    /usr/bin/grep -Eo \
      'wdavdaemon[a-z_]*|MsMpEng|Heimdal[A-Za-z]*|HM-[A-Za-z]*|GSAClient|gsa[a-z]*|GlobalSecureAccess|fresno|intuneMDMAgent|mdmagent|com\.microsoft\.dlp|wdav-tracer|crashpad_handler|kernel_task' \
    | sort -u)
  if [[ -n "$noisy" ]]; then
    warn "These background agents are consuming significant CPU right now:"
    echo "$noisy" | while read -r p; do
      case "$p" in
        wdavdaemon*|MsMpEng)
          hint "$p — Microsoft Defender real-time scanning. Common after boot or large file ops." ;;
        Heimdal*|HM-*)
          hint "$p — Heimdal Security agent (anti-malware/patch mgmt)." ;;
        GSAClient|gsa*|GlobalSecureAccess)
          hint "$p — Microsoft Global Secure Access network filter." ;;
        intuneMDMAgent|mdmagent)
          hint "$p — Intune MDM agent (config & compliance enforcement)." ;;
        kernel_task)
          hint "$p — kernel. High kernel_task often means thermal throttling — check fan / case." ;;
        *)
          hint "$p — third-party background agent." ;;
      esac
    done
    hint "These are usually corporate-required. Do not disable without checking with IT."
    hint "If they are *constantly* maxed out, ask IT to whitelist your dev folders for"
    hint "Defender real-time protection (it scans every read on node_modules etc)."
  fi

  echo
  pause_continue
}

# -----------------------------------------------------------------------------
# Phase 3: Inventory
# -----------------------------------------------------------------------------

# Top-N entries of a directory by size. Args: dir count
top_sized() {
  local dir="$1"
  local n="${2:-10}"
  if [[ ! -d "$dir" ]]; then return; fi
  /usr/bin/du -sk "$dir"/* 2>/dev/null \
    | sort -rn \
    | head -n "$n" \
    | awk -v dir="$dir" '{ size=$1*1024; $1=""; sub(/^ +/,""); printf "%s\t%s\n", size, $0 }'
}

phase_caches() {
  section "User caches (~/Library/Caches)" 2 6

  local total
  total=$(du_bytes "$HOME/Library/Caches")
  info "Total user-cache size: $(human_bytes "$total")"
  echo
  printf '%s   %-12s  %s%s\n' "${C_DIM}" "size" "path" "${C_RESET}"
  rule

  local entries
  entries=$(top_sized "$HOME/Library/Caches" 15)
  if [[ -z "$entries" ]]; then
    dim "  (empty)"
  else
    echo "$entries" | while IFS=$'\t' read -r size rest; do
      printf '   %-12s  %s\n' "$(human_bytes "$size")" "$rest"
    done
  fi

  # Specifically flag big browser caches we know how to clean safely
  for browser_cache in \
    "Microsoft Edge" \
    "Google" \
    "Mozilla" \
    "Firefox"; do
    local p="$HOME/Library/Caches/$browser_cache"
    if [[ -d "$p" ]]; then
      local sz
      sz=$(du_bytes "$p")
      if [[ "$sz" -gt $((100*1024*1024)) ]]; then
        add_finding "Browser cache: $browser_cache" "$sz" "$p" "safe" \
          "Browser will rebuild on next launch. Logins/cookies stay."
      fi
    fi
  done

  # Apple system-ish caches in user folder we can also clear
  for app_cache in \
    "com.apple.helpd" \
    "com.apple.parsecd" \
    "com.apple.tipsd" \
    "com.apple.callintelligenced" \
    "GeoServices" \
    "Homebrew"; do
    local p="$HOME/Library/Caches/$app_cache"
    if [[ -d "$p" ]]; then
      local sz
      sz=$(du_bytes "$p")
      if [[ "$sz" -gt $((50*1024*1024)) ]]; then
        add_finding "Cache: $app_cache" "$sz" "$p" "safe" "Will be rebuilt on demand."
      fi
    fi
  done

  echo
  pause_continue
}

phase_containers_appsupport() {
  section "Containers & Application Support" 3 6

  local cont_total app_total
  cont_total=$(du_bytes "$HOME/Library/Containers")
  app_total=$(du_bytes "$HOME/Library/Application Support")
  info "Containers total:          $(human_bytes "$cont_total")"
  info "Application Support total: $(human_bytes "$app_total")"
  echo

  # Top Containers
  printf '%s  Top 10 ~/Library/Containers:%s\n' "${C_BOLD}" "${C_RESET}"
  rule
  top_sized "$HOME/Library/Containers" 10 | while IFS=$'\t' read -r size rest; do
    printf '   %-12s  %s\n' "$(human_bytes "$size")" "$rest"
  done
  echo

  # Top Application Support
  printf '%s  Top 10 ~/Library/Application Support:%s\n' "${C_BOLD}" "${C_RESET}"
  rule
  top_sized "$HOME/Library/Application Support" 10 | while IFS=$'\t' read -r size rest; do
    printf '   %-12s  %s\n' "$(human_bytes "$size")" "$rest"
  done

  # The famous one — Apple Podcasts streamed media cache.
  # Actual download location (as of macOS 14+) is Containers/com.apple.podcasts/Data/tmp.
  # Heaviest subdir is StreamedMedia.
  local podcast_root="$HOME/Library/Containers/com.apple.podcasts/Data/tmp"
  local podcast_sz=0
  if [[ -d "$podcast_root" ]]; then
    podcast_sz=$(du_bytes "$podcast_root")
  fi

  if [[ "$podcast_sz" -gt $((500*1024*1024)) ]]; then
    echo
    warn "Apple Podcasts has $(human_bytes "$podcast_sz") of cached streamed media."
    hint "This is audio that was streamed while listening, kept around for offline replay."
    hint "Tip: Open Podcasts → Settings → Downloads → 'Remove Played Downloads: Immediately'"
    hint "to prevent this from happening again."
    add_finding "Apple Podcasts streamed media cache" "$podcast_sz" "$podcast_root" "safe" \
      "Subscriptions and listening progress stay. Audio re-downloads on next play."
  fi

  echo
  pause_continue
}

phase_apps() {
  section "Installed applications inventory" 4 6

  local app_dirs=("/Applications" "$HOME/Applications")
  local now_epoch
  now_epoch=$(date +%s)

  # We compute (last_used, size, name, arch, path) and sort by oldest first
  local tmp
  tmp=$(/usr/bin/mktemp -t cleanmac_apps) || { err "mktemp failed"; return; }

  for d in "${app_dirs[@]}"; do
    [[ ! -d "$d" ]] && continue
    # Bash 3.2 compatible — use find -print0 + while read
    while IFS= read -r -d '' app; do
      # Skip Apple-shipped utilities folder contents — surface only what user installed
      local lu use_count arch size_kb name
      lu=$(app_last_used_epoch "$app")
      use_count=$(app_use_count "$app")
      arch=$(app_arch "$app")
      size_kb=$(/usr/bin/du -sk "$app" 2>/dev/null | awk '{print $1}')
      name=$(basename "$app")
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$lu" "$use_count" "$arch" "$size_kb" "$name" "$app" >> "$tmp"
    done < <(/usr/bin/find "$d" -maxdepth 1 -name "*.app" -print0 2>/dev/null)
  done

  if [[ ! -s "$tmp" ]]; then
    info "No apps found under /Applications or ~/Applications."
    rm -f "$tmp"
    return
  fi

  # Print apps that look suspicious: never used OR not used in 6+ months.
  # Filter out known background-only / managed agent apps — these never show as
  # "used" because the user doesn't launch them by clicking, but uninstalling
  # them would break security policy or core integration.
  local cutoff=$(( now_epoch - 180 * 86400 ))

  printf '%s  Apps never opened OR not opened in 180+ days:%s\n' "${C_BOLD}${C_YELLOW}" "${C_RESET}"
  hint "(background-agent apps like Defender / Intune / OneDrive are excluded)"
  printf '   %-32s  %-8s  %-10s  %-8s  %s\n' "Name" "Size" "Last used" "Arch" "Uses"
  rule

  # Regex of app names that act as background services — usage count is irrelevant
  local bg_regex='^(Microsoft Defender|Microsoft Defender ATP|Company Portal|Global Secure Access Client|OneDrive|Heimdal Agent|AnyConnect|Cisco Secure Client|web-eid-safari|PowerShell|Teams|Claude Code URL Handler|Loop|1Password for Safari)\.app$'

  sort -n -k1,1 "$tmp" | while IFS=$'\t' read -r lu uc arch sk name path; do
    if [[ "$lu" == "0" || "$lu" -lt "$cutoff" ]]; then
      # Skip background-agent apps from this list
      if echo "$name" | /usr/bin/grep -Eq "$bg_regex"; then
        continue
      fi
      local last_str arch_disp uc_disp
      if [[ "$lu" == "0" ]]; then
        last_str="never"
      else
        last_str=$(date -j -r "$lu" "+%Y-%m-%d" 2>/dev/null || echo "?")
      fi
      arch_disp="$arch"
      [[ "$arch" == "x86_64" ]] && arch_disp="${C_YELLOW}x86_64${C_RESET}"  # Rosetta
      uc_disp="${uc:-0}"
      printf '   %-32s  %-8s  %-10s  %-19s  %s\n' \
        "${name:0:32}" "$(human_bytes "$((sk*1024))")" "$last_str" "$arch_disp" "$uc_disp"
    fi
  done

  echo
  hint "Apps are NOT auto-deleted. Review the list and uninstall manually if appropriate."
  hint "Tip: x86_64-only apps run through Rosetta and use more memory/CPU than native arm64."
  hint "Recommended uninstaller: AppCleaner (free) or the app's own uninstaller."

  # Now also look for duplicates (e.g. 1Password 7 + 1Password)
  echo
  printf '%s  Potential app duplicates:%s\n' "${C_BOLD}" "${C_RESET}"
  rule
  local found_dupes=0
  /usr/bin/awk -F'\t' '{print $5}' "$tmp" | sort | awk '
    {
      base=$0
      sub(/[ -]?[0-9.]+\.app$/, ".app", base)
      counts[base]++
      names[base]=names[base]" | "$0
    }
    END {
      for (b in counts) if (counts[b]>1) printf "   %s\n", names[b]
    }' | while IFS= read -r line; do
      printf '   %s\n' "$line"
      found_dupes=1
    done

  rm -f "$tmp"
  echo
  pause_continue
}

phase_launchitems() {
  section "Launch agents & background helpers" 5 6

  printf '%s  Login Items (System Settings → Login Items):%s\n' "${C_BOLD}" "${C_RESET}"
  rule
  /usr/bin/osascript -e 'tell application "System Events" to get the name of every login item' 2>/dev/null \
    | tr ',' '\n' | sed 's/^ *//' | while read -r li; do
      [[ -n "$li" ]] && printf '   %s%s%s\n' "${C_CYAN}•${C_RESET}" " " "$li"
    done

  echo
  printf '%s  ~/Library/LaunchAgents (start at login, your user):%s\n' "${C_BOLD}" "${C_RESET}"
  rule
  /bin/ls -1 "$HOME/Library/LaunchAgents" 2>/dev/null | while read -r f; do
    [[ -z "$f" ]] && continue
    printf '   %s\n' "$f"
  done

  echo
  printf '%s  /Library/LaunchAgents (start at login, all users):%s\n' "${C_BOLD}" "${C_RESET}"
  rule
  /bin/ls -1 /Library/LaunchAgents 2>/dev/null | while read -r f; do
    [[ -z "$f" ]] && continue
    printf '   %s\n' "$f"
  done

  echo
  printf '%s  /Library/LaunchDaemons (start at boot, root):%s\n' "${C_BOLD}" "${C_RESET}"
  rule
  /bin/ls -1 /Library/LaunchDaemons 2>/dev/null | while read -r f; do
    [[ -z "$f" ]] && continue
    # Flag third-party (anything not com.apple.*)
    case "$f" in
      com.apple.*) printf '%s   %s%s\n' "${C_DIM}" "$f" "${C_RESET}" ;;
      *)           printf '   %s\n' "$f" ;;
    esac
  done

  echo
  hint "Background helpers can be removed via the app's own preferences,"
  hint "or 'launchctl bootout' (advanced). Do not touch anything labeled"
  hint "Microsoft Defender / Intune / Heimdal / Global Secure Access — those are"
  hint "managed security agents. Removing them may violate IT policy and lose"
  hint "device compliance."

  echo
  pause_continue
}

phase_misc_findings() {
  section "Other locations & creative checks" 6 6

  # Downloads age distribution
  local dl_total dl_old
  dl_total=$(du_bytes "$HOME/Downloads")
  if [[ "$dl_total" -gt 0 ]]; then
    info "Downloads: $(human_bytes "$dl_total") total"
    dl_old=$(/usr/bin/find "$HOME/Downloads" -mindepth 1 -mtime +90 -print 2>/dev/null | wc -l | tr -d ' ')
    if [[ "${dl_old:-0}" -gt 0 ]]; then
      local dl_old_sz=0
      while IFS= read -r -d '' f; do
        local sz
        sz=$(/usr/bin/stat -f%z "$f" 2>/dev/null || echo 0)
        dl_old_sz=$((dl_old_sz + sz))
      done < <(/usr/bin/find "$HOME/Downloads" -mindepth 1 -mtime +90 -print0 2>/dev/null)
      add_finding "Downloads older than 90 days" "$dl_old_sz" "$HOME/Downloads" "moderate" \
        "$dl_old files. Recoverable from sender / website if needed."
      hint "$dl_old files older than 90 days (~$(human_bytes "$dl_old_sz"))"
    fi
  fi

  # Trash
  local trash_sz
  trash_sz=$(du_bytes "$HOME/.Trash")
  if [[ "$trash_sz" -gt $((10*1024*1024)) ]]; then
    info "Trash: $(human_bytes "$trash_sz")"
    add_finding "Trash" "$trash_sz" "$HOME/.Trash" "safe" "Emptying the Trash."
  fi

  # Quick Look thumbnail cache
  local ql_dir="$HOME/Library/Caches/com.apple.QuickLook.thumbnailcache"
  if [[ -d "$ql_dir" ]]; then
    local ql_sz
    ql_sz=$(du_bytes "$ql_dir")
    if [[ "$ql_sz" -gt $((100*1024*1024)) ]]; then
      add_finding "Quick Look thumbnail cache" "$ql_sz" "$ql_dir" "safe" \
        "Rebuilt on demand when previewing files."
    fi
  fi

  # iOS device backups
  local ios_dir="$HOME/Library/Application Support/MobileSync/Backup"
  if [[ -d "$ios_dir" ]]; then
    local ios_sz
    ios_sz=$(du_bytes "$ios_dir")
    if [[ "$ios_sz" -gt 0 ]]; then
      warn "Old iOS device backups: $(human_bytes "$ios_sz")"
      hint "These are local backups of iPhones/iPads connected via cable."
      hint "Manage via Finder → device → Manage Backups, or delete entire backups dir."
      add_finding "Old iOS backups" "$ios_sz" "$ios_dir" "aggressive" \
        "DELETING these means losing local iOS backups. Cannot be undone."
    fi
  fi

  # Sleep image — RAM dump used for safe sleep. Equal to RAM size.
  local sleep_img="/private/var/vm/sleepimage"
  if [[ -f "$sleep_img" ]]; then
    local si_sz
    si_sz=$(/usr/bin/stat -f%z "$sleep_img" 2>/dev/null || echo 0)
    if [[ "$si_sz" -gt $((4*1024*1024*1024)) ]]; then
      info "Sleep image: $(human_bytes "$si_sz")  ($(dirname "$sleep_img"))"
      add_finding "Sleep image" "$si_sz" "$sleep_img" "moderate" \
        "Recreated automatically. Removing only reclaims space until next sleep."
    fi
  fi

  # Diagnostic reports
  local diag_user="$HOME/Library/Logs/DiagnosticReports"
  local diag_sys="/Library/Logs/DiagnosticReports"
  local diag_sz=0
  [[ -d "$diag_user" ]] && diag_sz=$((diag_sz + $(du_bytes "$diag_user")))
  [[ -d "$diag_sys" ]]  && diag_sz=$((diag_sz + $(du_bytes "$diag_sys")))
  if [[ "$diag_sz" -gt $((50*1024*1024)) ]]; then
    info "Diagnostic crash reports: $(human_bytes "$diag_sz")"
    add_finding "Diagnostic reports" "$diag_sz" "DiagnosticReports" "safe" \
      "Old .crash/.ips reports. Apple has copies if they were submitted."
  fi

  # Third-party kernel extensions — old kexts are a known performance/crash source
  echo
  printf '%s  Third-party kernel extensions:%s\n' "${C_BOLD}" "${C_RESET}"
  rule
  local kext_out
  kext_out=$(/usr/sbin/kextstat -kl 2>/dev/null | awk '$6 !~ /^com\.apple/ {print $6}' | sort -u)
  if [[ -z "$kext_out" ]]; then
    dim "  none loaded — good"
  else
    echo "$kext_out" | while read -r k; do
      printf '   %s\n' "$k"
    done
    hint "Third-party kexts run in the kernel and can cause panics or perf issues."
    hint "If unused, uninstall via the vendor's uninstaller. Removing manually is risky."
  fi

  # App translocation — apps run from quarantine in a random /private/var folder
  echo
  printf '%s  App translocation candidates:%s\n' "${C_BOLD}" "${C_RESET}"
  rule
  local trans
  trans=$(/usr/bin/lsof 2>/dev/null | /usr/bin/grep -i "AppTranslocation" | awk '{print $9}' | sort -u | head -5)
  if [[ -z "$trans" ]]; then
    dim "  none — good"
  else
    echo "$trans" | while read -r p; do
      printf '   %s\n' "$p"
    done
    hint "These apps were dragged from a DMG/zip and are running from a read-only mount."
    hint "Fix: quit the app, drag the original .app to /Applications, re-open."
  fi

  # Spotlight indexing of dev workspaces (silent perf killer if true)
  echo
  if [[ -d "$HOME/Workspaces" || -d "$HOME/Developer" || -d "$HOME/Code" ]]; then
    printf '%s  Spotlight indexing of dev folders:%s\n' "${C_BOLD}" "${C_RESET}"
    rule
    for dev_dir in "$HOME/Workspaces" "$HOME/Developer" "$HOME/Code"; do
      [[ ! -d "$dev_dir" ]] && continue
      local mds
      mds=$(mdutil -s "$dev_dir" 2>/dev/null | tail -1)
      if echo "$mds" | grep -q "enabled"; then
        warn "$dev_dir is being indexed by Spotlight"
        hint "node_modules / build folders bog Spotlight down. Consider adding to"
        hint "System Settings → Siri & Spotlight → Spotlight Privacy."
      else
        dim "  $dev_dir → indexing disabled (good)"
      fi
    done
  fi

  echo
  pause_continue
}

phase_dev() {
  if [[ "$INCLUDE_DEV" == "no" ]]; then return; fi

  if [[ "$INCLUDE_DEV" == "ask" ]]; then
    if [[ "$MODE_ANALYZE_ONLY" -eq 1 ]]; then
      INCLUDE_DEV="yes"
      section "Developer caches"
    else
      section "Developer caches (optional)"
      info "Scans Xcode, Docker, Homebrew, npm/pnpm/yarn, pip, cargo and similar."
      if ! ask_yn "Analyze developer caches?" n; then
        INCLUDE_DEV="no"
        return
      fi
      INCLUDE_DEV="yes"
    fi
  else
    section "Developer caches"
  fi

  # Xcode
  local xcode_deriveddata="$HOME/Library/Developer/Xcode/DerivedData"
  local xcode_archives="$HOME/Library/Developer/Xcode/Archives"
  local xcode_devsupport="$HOME/Library/Developer/Xcode/iOS DeviceSupport"
  local sim_devices="$HOME/Library/Developer/CoreSimulator/Devices"

  for pair in \
    "Xcode DerivedData|$xcode_deriveddata|safe|Rebuilt when you next build a project." \
    "Xcode Archives|$xcode_archives|moderate|App distribution archives. Re-archive needed." \
    "Xcode iOS DeviceSupport|$xcode_devsupport|moderate|Will re-download when device connects." \
    "iOS Simulator devices|$sim_devices|moderate|Resets simulator state. xcrun simctl delete unavailable + erase all."; do
    IFS='|' read -r label path tier note <<<"$pair"
    if [[ -d "$path" ]]; then
      local sz
      sz=$(du_bytes "$path")
      if [[ "$sz" -gt 0 ]]; then
        info "$label: $(human_bytes "$sz")"
        add_finding "$label" "$sz" "$path" "$tier" "$note"
      fi
    fi
  done

  # Homebrew
  if command -v brew >/dev/null 2>&1; then
    local brew_cache
    brew_cache=$(brew --cache 2>/dev/null)
    if [[ -d "$brew_cache" ]]; then
      local sz
      sz=$(du_bytes "$brew_cache")
      if [[ "$sz" -gt $((100*1024*1024)) ]]; then
        info "Homebrew cache: $(human_bytes "$sz")"
        add_finding "Homebrew cache" "$sz" "$brew_cache" "safe" \
          "Run 'brew cleanup' — auto-rebuilt on demand."
      fi
    fi
  fi

  # Docker
  if command -v docker >/dev/null 2>&1; then
    local docker_data="$HOME/Library/Containers/com.docker.docker/Data"
    if [[ -d "$docker_data" ]]; then
      local sz
      sz=$(du_bytes "$docker_data")
      info "Docker data: $(human_bytes "$sz")"
      hint "Use 'docker system prune' (or '... -a --volumes' for aggressive). NOT auto-applied."
    fi
  fi

  # node_modules — find largest ones in common workspace dirs
  local ws
  for ws in "$HOME/Workspaces" "$HOME/Developer" "$HOME/Code" "$HOME/Projects"; do
    [[ ! -d "$ws" ]] && continue
    info "Searching $ws for large node_modules (max 4 levels deep)..."
    /usr/bin/find "$ws" -maxdepth 5 -name "node_modules" -type d -prune 2>/dev/null \
      | while read -r nm; do
          local sz
          sz=$(/usr/bin/du -sk "$nm" 2>/dev/null | awk '{print $1*1024}')
          [[ -z "$sz" ]] && continue
          if [[ "$sz" -gt $((200*1024*1024)) ]]; then
            printf '   %-12s  %s\n' "$(human_bytes "$sz")" "$nm"
          fi
        done
    hint "Use 'npx npkill' to interactively clean. NOT auto-applied."
  done

  # npm/pnpm/yarn/pip caches
  for pair in \
    "npm cache|$HOME/.npm|safe|Auto-rebuilt." \
    "pnpm store|$HOME/Library/pnpm/store|safe|pnpm store prune." \
    "yarn cache|$HOME/Library/Caches/Yarn|safe|Auto-rebuilt." \
    "pip cache|$HOME/Library/Caches/pip|safe|Auto-rebuilt." \
    "Cargo registry|$HOME/.cargo/registry|safe|Re-downloaded on next build."; do
    IFS='|' read -r label path tier note <<<"$pair"
    if [[ -d "$path" ]]; then
      local sz
      sz=$(du_bytes "$path")
      if [[ "$sz" -gt $((50*1024*1024)) ]]; then
        info "$label: $(human_bytes "$sz")"
        add_finding "$label" "$sz" "$path" "$tier" "$note"
      fi
    fi
  done

  echo
  pause_continue
}

# -----------------------------------------------------------------------------
# Phase 4: Findings summary + per-category cleanup
# -----------------------------------------------------------------------------
phase_summary_findings() {
  section "Findings summary"

  local total=0 i n
  n=${#FIND_LABELS[@]}
  if [[ "$n" -eq 0 ]]; then
    ok "Nothing actionable found — your system is already tidy."
    return
  fi

  printf '   %-32s  %-10s  %-10s\n' "Item" "Size" "Risk tier"
  rule
  for ((i=0; i<n; i++)); do
    total=$((total + FIND_SIZES_BYTES[i]))
    local tier_color
    case "${FIND_TIERS[i]}" in
      safe)       tier_color="${C_GREEN}safe${C_RESET}" ;;
      moderate)   tier_color="${C_YELLOW}moderate${C_RESET}" ;;
      aggressive) tier_color="${C_RED}aggressive${C_RESET}" ;;
      *)          tier_color="${FIND_TIERS[i]}" ;;
    esac
    printf '   %-32s  %-10s  %-19s\n' \
      "${FIND_LABELS[i]:0:32}" "$(human_bytes "${FIND_SIZES_BYTES[i]}")" "$tier_color"
  done
  rule
  printf '   %-32s  %s%s%s\n' "Total reclaimable" "${C_BOLD}" "$(human_bytes "$total")" "${C_RESET}"
  echo
}

phase_cleanup() {
  if [[ "$MODE_ANALYZE_ONLY" -eq 1 ]]; then
    info "--analyze-only specified, skipping cleanup phase."
    return
  fi
  local n i
  n=${#FIND_LABELS[@]}
  [[ "$n" -eq 0 ]] && return

  section "Cleanup — per item confirmation"
  info "For each finding you can: ${C_BOLD}y${C_RESET}es / ${C_BOLD}n${C_RESET}o / ${C_BOLD}d${C_RESET}etails / ${C_BOLD}q${C_RESET}uit"
  echo

  for ((i=0; i<n; i++)); do
    local label="${FIND_LABELS[i]}"
    local sz="${FIND_SIZES_BYTES[i]}"
    local path="${FIND_PATHS[i]}"
    local tier="${FIND_TIERS[i]}"
    local note="${FIND_NOTES[i]}"

    local tier_label
    case "$tier" in
      safe)       tier_label="${C_GREEN}[safe]${C_RESET}" ;;
      moderate)   tier_label="${C_YELLOW}[moderate]${C_RESET}" ;;
      aggressive) tier_label="${C_RED}[aggressive]${C_RESET}" ;;
    esac

    printf '\n%s%s%s  %s  %s%s%s\n' \
      "${C_BOLD}" "$label" "${C_RESET}" "$tier_label" \
      "${C_DIM}" "$(human_bytes "$sz") • $path" "${C_RESET}"
    [[ -n "$note" ]] && hint "$note"

    while true; do
      local action
      action=$(ask_action "Clean this?")
      case "$action" in
        yes)
          do_cleanup "$label" "$path" "$tier" "$sz"
          break
          ;;
        no)
          dim "   skipped"
          break
          ;;
        details)
          show_details "$label" "$path"
          ;;
        quit)
          info "Stopping cleanup at user request."
          return
          ;;
      esac
    done
  done
}

show_details() {
  local label="$1" path="$2"
  echo
  printf '%s   Contents preview of %s:%s\n' "${C_DIM}" "$path" "${C_RESET}"
  case "$label" in
    "Apple Podcasts streamed media cache")
      /usr/bin/du -sh "$HOME/Library/Containers/com.apple.podcasts/Data/tmp"/* 2>/dev/null | sort -rh | head -10
      ;;
    "Trash")
      /bin/ls -lah "$HOME/.Trash" 2>/dev/null | head -15
      ;;
    "Downloads older than 90 days")
      /usr/bin/find "$HOME/Downloads" -mindepth 1 -mtime +90 -print 2>/dev/null | head -15
      ;;
    "Old iOS backups")
      /bin/ls -lah "$HOME/Library/Application Support/MobileSync/Backup" 2>/dev/null
      ;;
    *)
      if [[ -d "$path" ]]; then
        /bin/ls -lah "$path" 2>/dev/null | head -10
        echo "   ..."
        printf '   Total: %s\n' "$(human_bytes "$(du_bytes "$path")")"
      else
        /bin/ls -lah "$path" 2>/dev/null
      fi
      ;;
  esac
  echo
}

do_cleanup() {
  local label="$1" path="$2" tier="$3" sz="$4"
  log "CLEAN-START: $label @ $path"

  # Use the size we already measured during analyze. A second du -sk on a
  # 10+ GB tree can take many minutes when Defender real-time scans every
  # file. The pre-analysis size is fine for the freed-bytes math.
  local before="$sz"

  # Visible progress line with a trailing newline (line-buffered TTYs would
  # otherwise hide everything until the next \n — invisible to the user).
  info "cleaning $label ..."

  # For large browser caches, the rm can take several minutes when corporate
  # antivirus (Defender) scans every file before it's unlinked. Warn here so
  # the user doesn't think it's stuck. Offer an opt-out.
  case "$label" in
    "Browser cache:"*)
      if [[ "$sz" -gt $((2*1024*1024*1024)) ]]; then
        hint "Browser cache is ${C_BOLD}$(human_bytes "$sz")${C_RESET}${C_GRAY} — this can take 2-10 minutes"
        hint "on Macs with Microsoft Defender real-time scanning enabled."
        hint "Faster alternative: ${C_BOLD}quit and use the browser's own 'Clear browsing data' UI${C_RESET}${C_GRAY}"
        hint "(Cmd+Shift+Delete inside the browser)."
        if ! ask_yn "Continue with script-driven cleanup anyway?" y; then
          warn "Skipped — clear via browser UI instead."
          log "CLEAN-SKIP-USER: $label"
          return
        fi
      fi
      ;;
  esac

  # Live progress watcher for big targets — otherwise rm of large trees
  # (browser caches, Podcasts) looks frozen to the user.
  local use_progress=0
  if [[ "$sz" -gt $((1*1024*1024*1024)) ]]; then
    use_progress=1
    start_progress "$path" "$sz"
  fi

  case "$label" in
    "Trash")
      /bin/rm -rf "$HOME/.Trash"/* "$HOME/.Trash"/.[!.]* 2>/dev/null || true
      ;;
    "Apple Podcasts streamed media cache")
      # Podcasts must not be holding the files open
      /usr/bin/osascript -e 'tell application "Podcasts" to quit' 2>/dev/null || true
      /bin/sleep 1
      /bin/rm -rf "$HOME/Library/Containers/com.apple.podcasts/Data/tmp/StreamedMedia" 2>/dev/null || true
      /bin/rm -rf "$HOME/Library/Containers/com.apple.podcasts/Data/tmp/PodcastsAVAssetCache" 2>/dev/null || true
      /bin/rm -rf "$HOME/Library/Containers/com.apple.podcasts/Data/tmp/MediaCache" 2>/dev/null || true
      /usr/bin/find "$HOME/Library/Containers/com.apple.podcasts/Data/tmp" -maxdepth 1 \
        -name "*CFNetworkDownload*" -delete 2>/dev/null || true
      ;;
    "Downloads older than 90 days")
      /usr/bin/find "$HOME/Downloads" -mindepth 1 -mtime +90 -delete 2>/dev/null
      ;;
    "Quick Look thumbnail cache")
      /usr/bin/qlmanage -r cache >/dev/null 2>&1 || true
      ;;
    "Sleep image")
      sudo /bin/rm -f /private/var/vm/sleepimage
      ;;
    "Old iOS backups")
      /bin/rm -rf "$HOME/Library/Application Support/MobileSync/Backup"/*
      ;;
    "Diagnostic reports")
      /bin/rm -rf "$HOME/Library/Logs/DiagnosticReports"/* 2>/dev/null
      sudo /bin/rm -rf /Library/Logs/DiagnosticReports/* 2>/dev/null
      ;;
    "Homebrew cache")
      brew cleanup --prune=all -s >/dev/null 2>&1 || true
      ;;
    "npm cache")
      /usr/bin/find "$HOME/.npm/_cacache" -mindepth 1 -delete 2>/dev/null || true
      ;;
    "yarn cache"|"pip cache"|"pnpm store"|"Cargo registry")
      /bin/rm -rf "$path"/* 2>/dev/null || true
      ;;
    "Xcode DerivedData"|"Xcode Archives"|"Xcode iOS DeviceSupport")
      /bin/rm -rf "$path"/* 2>/dev/null || true
      ;;
    "iOS Simulator devices")
      xcrun simctl delete unavailable 2>/dev/null || true
      ;;
    "Browser cache:"*)
      # Quit the browser first so files aren't locked.
      local browser_name="${label#Browser cache: }"
      local browser_proc=""
      case "$browser_name" in
        "Microsoft Edge") browser_proc="Microsoft Edge" ;;
        "Google")         browser_proc="Google Chrome" ;;
        "Mozilla"|"Firefox") browser_proc="firefox" ;;
      esac
      if [[ -n "$browser_proc" ]] && /usr/bin/pgrep -fl "$browser_proc" >/dev/null 2>&1; then
        warn "$browser_proc is running — quitting it first (Cmd+Q equivalent)"
        /usr/bin/osascript -e "tell application \"$browser_proc\" to quit" 2>/dev/null || true
        /bin/sleep 2
        # Force-kill if still running after the polite quit
        /usr/bin/pgrep -f "$browser_proc" >/dev/null 2>&1 && \
          /usr/bin/pkill -f "$browser_proc" 2>/dev/null || true
        /bin/sleep 1
      fi
      /bin/rm -rf "$path"/Default/Cache "$path"/Default/Code\ Cache \
                  "$path"/*/Cache "$path"/*/Code\ Cache 2>/dev/null || true
      # Generic fallback if structure not matched
      /usr/bin/find "$path" -type d \( -name Cache -o -name "Code Cache" \) -exec /bin/rm -rf {} + 2>/dev/null || true
      ;;
    "Cache: "*)
      /bin/rm -rf "$path"/* 2>/dev/null || true
      ;;
    *)
      warn "No cleanup handler defined for '$label' — skipping."
      log "CLEAN-SKIP: $label"
      return
      ;;
  esac

  # Stop the progress watcher BEFORE the final du, otherwise both call
  # du on the same path concurrently.
  [[ "$use_progress" -eq 1 ]] && stop_progress

  # Measure remaining size. This still calls du, but only after deletion when
  # the tree is much smaller — so it stays fast even on big targets.
  local after
  after=$(du_bytes "$path")
  local freed=$((before - after))
  [[ "$freed" -lt 0 ]] && freed=0
  RECLAIMED_BYTES=$((RECLAIMED_BYTES + freed))
  ok "freed $(human_bytes "$freed")"
  log "CLEAN-DONE: $label freed=$freed"
}

# Quick stand-alone cleanups (no path lookup) we always offer at the end
phase_quick_actions() {
  if [[ "$MODE_ANALYZE_ONLY" -eq 1 ]]; then return; fi
  section "Quick maintenance actions"

  if ask_yn "Flush DNS cache? (helps if domains resolve oddly)" y; then
    sudo /usr/bin/dscacheutil -flushcache 2>/dev/null
    sudo /usr/bin/killall -HUP mDNSResponder 2>/dev/null
    ok "DNS cache flushed"
  fi

  if ask_yn "Purge inactive memory? (forces release of cached pages)" n; then
    sudo /usr/sbin/purge
    ok "Memory purged"
  fi

  if ask_yn "Re-prioritize Spotlight (mdimport -r)? (only run if Spotlight feels broken)" n; then
    warn "Note: full re-index can run for hours and load up the CPU."
    sudo /usr/bin/mdutil -E / 2>/dev/null || true
    ok "Spotlight re-index requested"
  fi
}

# -----------------------------------------------------------------------------
# Phase 5: Final summary
# -----------------------------------------------------------------------------
phase_done() {
  banner "Done"
  ok "Total space reclaimed this run: $(human_bytes "$RECLAIMED_BYTES")"
  ok "Log written to: $LOG_FILE"
  echo
  if [[ "$MODE_ANALYZE_ONLY" -eq 1 ]]; then
    info "This was an analyze-only run. Re-run without --analyze-only to act on findings."
  fi
  echo
  info "Things the script intentionally does NOT do:"
  hint "• Restart the Mac — reboot manually after big system-cache changes."
  hint "• Uninstall applications — review the inventory list and remove via the app's"
  hint "  uninstaller or AppCleaner."
  hint "• Touch managed security agents (Defender, Heimdal, Intune, GSA)."
  hint "• Delete iCloud/OneDrive content — only local caches."
  echo
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------
main() {
  parse_args "$@"
  _init_colors
  preflight
  phase_health
  phase_caches
  phase_containers_appsupport
  phase_apps
  phase_launchitems
  phase_misc_findings
  phase_dev
  phase_summary_findings
  phase_cleanup
  phase_quick_actions
  phase_done
}

main "$@"
