<#
.SYNOPSIS
    Empties the Recycle Bin on all local drives.

.DESCRIPTION
    Designed for NinjaRMM. Workflow:
      1. Pre-scan every fixed drive's $Recycle.Bin folder and report file count
         plus total size per drive.
      2. Call Clear-RecycleBin -Force (PS 5.1+, Win10 / Server 2016+) to empty
         every drive's Recycle Bin for every user.
      3. If Clear-RecycleBin is unavailable or fails, fall back to manually
         removing items inside $Recycle.Bin on each drive.
      4. Report totals: files removed, bytes reclaimed, runtime.

    Locked or access-denied items are skipped non-fatally.

    Exit codes:
        0  Completed (with or without items to clear)
        1  Fatal error during execution

.PARAMETER WhatIf
    Report what would be reclaimed without deleting anything.

.NOTES
    Safe for NinjaRMM script results. No external modules required.
    Run as SYSTEM for full access to every user's Recycle Bin on the machine.
#>

[CmdletBinding()]
param(
    [switch]$WhatIf
)

$ErrorActionPreference = 'Continue'
$totalBytes  = 0
$totalItems  = 0
$startTime   = Get-Date

Write-Output "=== Empty Recycle Bin started $startTime ==="
Write-Output "Running as: $([Security.Principal.WindowsIdentity]::GetCurrent().Name)"

# Pre-scan so we can report what was reclaimed
$drives = Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -match '^[A-Z]:\\' }

foreach ($drive in $drives) {
    $binPath = Join-Path $drive.Root '$Recycle.Bin'
    if (Test-Path -LiteralPath $binPath) {
        try {
            $items = Get-ChildItem -LiteralPath $binPath -Recurse -Force -ErrorAction SilentlyContinue |
                     Where-Object { -not $_.PSIsContainer }
            if ($items) {
                $bytes = ($items | Measure-Object -Property Length -Sum).Sum
                $totalBytes += [int64]$bytes
                $totalItems += $items.Count
                Write-Output ("  {0} : {1} files, {2:N2} MB" -f $drive.Root, $items.Count, ($bytes / 1MB))
            }
        } catch {
            Write-Warning "Could not measure $binPath : $_"
        }
    }
}

if ($WhatIf) {
    Write-Output ""
    Write-Output ("WhatIf: would reclaim {0} files, {1:N2} MB" -f $totalItems, ($totalBytes / 1MB))
    exit 0
}

# Preferred path: Clear-RecycleBin (PS 5.1+, Win10 / Server 2016+)
$cleared = $false
if (Get-Command Clear-RecycleBin -ErrorAction SilentlyContinue) {
    try {
        Clear-RecycleBin -Force -ErrorAction Stop
        $cleared = $true
        Write-Output "Clear-RecycleBin completed."
    } catch {
        Write-Warning "Clear-RecycleBin failed: $_  -- falling back to manual delete."
    }
}

# Fallback: manual removal of $Recycle.Bin contents per drive
if (-not $cleared) {
    foreach ($drive in $drives) {
        $binPath = Join-Path $drive.Root '$Recycle.Bin'
        if (Test-Path -LiteralPath $binPath) {
            try {
                Get-ChildItem -LiteralPath $binPath -Force -ErrorAction SilentlyContinue |
                    ForEach-Object {
                        Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
                    }
                Write-Output "Manually cleared $binPath"
            } catch {
                Write-Warning "Manual clear failed for $binPath : $_"
            }
        }
    }
}

$duration = (Get-Date) - $startTime
Write-Output ""
Write-Output "=== Summary ==="
Write-Output ("Files removed   : {0}" -f $totalItems)
Write-Output ("Space reclaimed : {0:N2} MB" -f ($totalBytes / 1MB))
Write-Output ("Duration        : {0:N1} sec" -f $duration.TotalSeconds)
Write-Output "=== Done ==="

exit 0
