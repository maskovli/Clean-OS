# =============================================================================
# Clean-Windows.ps1 — interactive Windows 10/11 performance audit & cleanup
#
# STATUS: skeleton only. Argument parsing, helpers, and phase stubs exist.
# Actual cleanup logic is not yet implemented — see README.md for the roadmap.
#
# Mirrors the architecture of Clean-macOS:
#   1. ANALYZE  — read-only inventory + sized findings
#   2. CLEAN    — per-category Yes/No confirmation, never batch-destructive
#
# Author: maskovli — github.com/maskovli/Clean-OS
# License: MIT
# =============================================================================

[CmdletBinding()]
param(
    [switch]$AnalyzeOnly,
    [switch]$Yes,
    [switch]$IncludeDev,
    [switch]$SkipDev,
    [switch]$NoColor,
    [switch]$Help
)

$ErrorActionPreference = 'Continue'
$ScriptName    = 'Clean-Windows'
$ScriptVersion = '0.1.0-skeleton'
$LogDir        = Join-Path $env:LOCALAPPDATA 'Clean-Windows\Logs'
$LogFile       = Join-Path $LogDir ("{0:yyyy-MM-dd_HHmmss}.log" -f (Get-Date))

# Findings accumulator — each entry: @{ Label; SizeBytes; Path; Tier; Note }
$script:Findings        = New-Object System.Collections.ArrayList
$script:ReclaimedBytes  = 0

# -----------------------------------------------------------------------------
# Colors
# -----------------------------------------------------------------------------
$script:UseColor = -not $NoColor.IsPresent -and $Host.UI.RawUI -and -not $env:NO_COLOR
function Write-Section { param([string]$Text, [int]$Step, [int]$Of)
    $prefix = if ($Step) { "[$Step/$Of] " } else { "" }
    if ($script:UseColor) {
        Write-Host "`n[36m---- $prefix$Text[0m" -NoNewline; Write-Host ""
    } else {
        Write-Host "`n---- $prefix$Text"
    }
}
function Write-Info   { param($t) Write-Host "  i  $t" -ForegroundColor Cyan;    Add-LogEntry "INFO: $t" }
function Write-Ok     { param($t) Write-Host "  v  $t" -ForegroundColor Green;   Add-LogEntry "OK:   $t" }
function Write-Warn2  { param($t) Write-Host "  !  $t" -ForegroundColor Yellow;  Add-LogEntry "WARN: $t" }
function Write-Err2   { param($t) Write-Host "  x  $t" -ForegroundColor Red;     Add-LogEntry "ERR:  $t" }
function Write-Hint   { param($t) Write-Host "       $t" -ForegroundColor DarkGray }

# -----------------------------------------------------------------------------
# Logging
# -----------------------------------------------------------------------------
function Add-LogEntry { param([string]$Line)
    $ts = Get-Date -Format 'HH:mm:ss'
    "$ts $Line" | Out-File -FilePath $LogFile -Append -Encoding UTF8
}

# -----------------------------------------------------------------------------
# Interactive prompts
# -----------------------------------------------------------------------------
function Ask-YN { param([string]$Question, [ValidateSet('y','n')][string]$Default = 'n')
    if ($Yes) {
        Write-Host "  ?  $Question [auto: yes]" -ForegroundColor Yellow
        Add-LogEntry "ASK: $Question -> auto-yes"
        return $true
    }
    $hint = if ($Default -eq 'y') { '[Y/n]' } else { '[y/N]' }
    Write-Host "  ?  $Question $hint " -NoNewline -ForegroundColor Yellow
    $r = Read-Host
    if ([string]::IsNullOrWhiteSpace($r)) { $r = $Default }
    Add-LogEntry "ASK: $Question -> $r"
    return $r -match '^[Yy]'
}

function Ask-Action { param([string]$Question)
    # returns one of: yes | no | details | quit
    if ($Yes) { return 'yes' }
    Write-Host "  ?  $Question [yes/no/details/quit] " -NoNewline -ForegroundColor Yellow
    $r = Read-Host
    Add-LogEntry "ASK: $Question -> $r"
    switch -Regex ($r) {
        '^[Yy]' { return 'yes' }
        '^[Dd]' { return 'details' }
        '^[Qq]' { return 'quit' }
        default { return 'no' }
    }
}

# -----------------------------------------------------------------------------
# Utility
# -----------------------------------------------------------------------------
function Format-Bytes { param([long]$B)
    if ($B -le 0) { return '0 B' }
    $units = 'B','KB','MB','GB','TB'; $i = 0; $v = [double]$B
    while ($v -ge 1024 -and $i -lt 4) { $v /= 1024; $i++ }
    if ($i -eq 0) { '{0:N0} {1}' -f $v, $units[$i] } else { '{0:N1} {1}' -f $v, $units[$i] }
}

function Get-PathSize { param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0L }
    try {
        return (Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue |
                Measure-Object -Property Length -Sum).Sum
    } catch { return 0L }
}

function Add-Finding { param(
    [string]$Label, [long]$SizeBytes, [string]$Path,
    [ValidateSet('safe','moderate','aggressive')][string]$Tier,
    [string]$Note = ''
)
    $null = $script:Findings.Add([pscustomobject]@{
        Label=$Label; SizeBytes=$SizeBytes; Path=$Path; Tier=$Tier; Note=$Note
    })
}

function Test-Elevation {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# -----------------------------------------------------------------------------
# Help
# -----------------------------------------------------------------------------
if ($Help) {
@"
$ScriptName v$ScriptVersion

Usage:
  .\Clean-Windows.ps1 [options]

Options:
  -AnalyzeOnly   Read-only report. Never prompts, never deletes anything.
  -Yes           Auto-accept 'safe' cleanups without prompting.
  -IncludeDev    Analyze dev caches (Visual Studio, npm, pip, NuGet, ...).
  -SkipDev       Skip dev caches.
  -NoColor       Plain output.
  -Help          Show this help.

Log file: $LogFile
"@ | Write-Host
    return
}

# =============================================================================
# Preflight
# =============================================================================
function Invoke-Preflight {
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    Add-LogEntry "Started by user=$env:USERNAME elevated=$(Test-Elevation)"

    Write-Host ""
    Write-Host "  $ScriptName v$ScriptVersion  -- Windows performance audit (skeleton)" -ForegroundColor Cyan
    Write-Host "  Log: $LogFile" -ForegroundColor DarkGray
    Write-Host ""

    if (-not (Test-Elevation)) {
        Write-Warn2 "Not running as Administrator. System-level cleanups will be skipped."
        Write-Hint  "For full functionality, right-click PowerShell -> Run as administrator."
    }
}

# =============================================================================
# Phase 1: Health snapshot (TODO)
# =============================================================================
function Invoke-PhaseHealth {
    Write-Section -Text 'Health snapshot' -Step 1 -Of 6
    # TODO: disk per drive, RAM, swap, uptime, top CPU, Defender state, indexer status
    Write-Hint "[skeleton] Not yet implemented. See README.md for planned content."
}

# =============================================================================
# Phase 2: User profile caches (TODO)
# =============================================================================
function Invoke-PhaseUserCaches {
    Write-Section -Text 'User profile caches' -Step 2 -Of 6
    # TODO: %TEMP%, Edge/Chrome/Firefox caches, thumbcache, INetCache, WebCache, Recycle Bin
    Write-Hint "[skeleton] Not yet implemented."
}

# =============================================================================
# Phase 3: System caches & update bloat (TODO)
# =============================================================================
function Invoke-PhaseSystemCaches {
    Write-Section -Text 'System caches & update bloat' -Step 3 -Of 6
    # TODO: C:\Windows\Temp, SoftwareDistribution\Download, CBS logs, Installer cache,
    # Windows.old, MEMORY.DMP, Minidump, DISM AnalyzeComponentStore
    Write-Hint "[skeleton] Not yet implemented."
}

# =============================================================================
# Phase 4: Installed applications inventory (TODO)
# =============================================================================
function Invoke-PhaseApps {
    Write-Section -Text 'Installed applications inventory' -Step 4 -Of 6
    # TODO: registry uninstall keys (HKLM, HKCU, WOW6432Node) + Get-AppxPackage
    # heuristic for last-used via Prefetch / AppCompat
    Write-Hint "[skeleton] Not yet implemented."
}

# =============================================================================
# Phase 5: Startup & background services (TODO)
# =============================================================================
function Invoke-PhaseStartup {
    Write-Section -Text 'Startup & background services' -Step 5 -Of 6
    # TODO: startup folders, Run/RunOnce keys, scheduled tasks (non-MS), services Auto-start (non-MS)
    Write-Hint "[skeleton] Not yet implemented."
}

# =============================================================================
# Phase 6: Other locations & creative checks (TODO)
# =============================================================================
function Invoke-PhaseMisc {
    Write-Section -Text 'Other locations & creative checks' -Step 6 -Of 6
    # TODO: WSL ext4.vhdx, Docker, .NET SDKs, Hyper-V VHDs, OneDrive, Store cache,
    # event log sizes, BSOD history, telemetry, multi-user profile age
    Write-Hint "[skeleton] Not yet implemented."
}

# =============================================================================
# Phase 7 (optional): Developer caches (TODO)
# =============================================================================
function Invoke-PhaseDev {
    if ($SkipDev) { return }
    if (-not $IncludeDev -and -not $AnalyzeOnly) {
        if (-not (Ask-YN -Question 'Analyze developer caches (npm, NuGet, .vs, ...)?' -Default n)) { return }
    }
    Write-Section -Text 'Developer caches'
    # TODO: npm, pnpm, yarn, pip, NuGet, .m2, Gradle, .vs, bin/obj, JetBrains caches, node_modules
    Write-Hint "[skeleton] Not yet implemented."
}

# =============================================================================
# Findings summary + cleanup (TODO)
# =============================================================================
function Invoke-FindingsSummary {
    Write-Section -Text 'Findings summary'
    if ($script:Findings.Count -eq 0) {
        Write-Ok "Nothing actionable found."
        return
    }
    # TODO: print table + total
    Write-Hint "[skeleton] Findings table not yet implemented."
}

function Invoke-Cleanup {
    if ($AnalyzeOnly) {
        Write-Info "-AnalyzeOnly specified, skipping cleanup phase."
        return
    }
    # TODO: iterate $script:Findings, prompt Ask-Action, dispatch to per-item cleanup,
    # use Format-Bytes for size display, log every action, support live progress
    # watcher for ops > 1 GB (same idea as Clean-macOS start_progress / stop_progress)
    Write-Hint "[skeleton] Cleanup phase not yet implemented."
}

function Invoke-Done {
    Write-Host ""
    Write-Host "  ==== Done ====" -ForegroundColor Cyan
    Write-Ok "Total space reclaimed this run: $(Format-Bytes -B $script:ReclaimedBytes)"
    Write-Ok "Log written to: $LogFile"
    Write-Host ""
    Write-Info "Skeleton run finished. To turn this into a working tool, see README.md."
}

# =============================================================================
# Main
# =============================================================================
Invoke-Preflight
Invoke-PhaseHealth
Invoke-PhaseUserCaches
Invoke-PhaseSystemCaches
Invoke-PhaseApps
Invoke-PhaseStartup
Invoke-PhaseMisc
Invoke-PhaseDev
Invoke-FindingsSummary
Invoke-Cleanup
Invoke-Done
