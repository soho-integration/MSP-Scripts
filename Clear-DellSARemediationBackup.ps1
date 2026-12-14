<#
.SYNOPSIS
    Reports on, then deletes, contents of the Dell SARemediation backup folder.

.DESCRIPTION
    Designed for NinjaRMM. Targets:
        C:\ProgramData\Dell\SARemediation\SystemRepair\Snapshots\Backup

    Workflow:
      1. Pre-scan: file count + total size (bytes/MB/GB) and top-level subfolder breakdown.
      2. Delete every file recursively. Files locked / in use / access-denied are skipped
         and reported individually with the exception message.
      3. Remove empty subdirectories afterward (best-effort).
      4. Post-scan: remaining file count + size, plus skipped/failed file list.

    The top-level Backup folder itself is preserved.

    Exit codes:
        0  Success, nothing skipped
        1  Folder does not exist
        2  Fatal enumeration error
        3  Completed with one or more skipped/failed files (partial success)

.PARAMETER WhatIfMode
    If set to $true, performs the scan and lists what WOULD be deleted without
    deleting anything. Useful for a dry run from NinjaRMM with a custom variable.

.NOTES
    Safe for NinjaRMM script results. No external modules required.
    Run as SYSTEM for full access to ProgramData.
#>

[CmdletBinding()]
param(
    [bool]$WhatIfMode = $false
)

$ErrorActionPreference = 'Stop'
$BackupPath = 'C:\ProgramData\Dell\SARemediation\SystemRepair\Snapshots\Backup'

function Format-Size {
    param([long]$Bytes)
    if ($null -eq $Bytes) { $Bytes = 0 }
    $mb = [math]::Round($Bytes / 1MB, 2)
    $gb = [math]::Round($Bytes / 1GB, 2)
    return "$Bytes bytes ($mb MB / $gb GB)"
}

function Get-FolderStats {
    param([string]$Path)
    $stats = [pscustomobject]@{
        FileCount = 0
        Bytes     = [long]0
        Error     = $null
    }
    try {
        $files = Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue
        $stats.FileCount = ($files | Measure-Object).Count
        $sum = ($files | Measure-Object -Property Length -Sum).Sum
        if ($null -ne $sum) { $stats.Bytes = [long]$sum }
    } catch {
        $stats.Error = $_.Exception.Message
    }
    return $stats
}

# ---------- Header ----------
Write-Output "=== Dell SARemediation Backup Cleanup ==="
Write-Output "Path:      $BackupPath"
Write-Output "Host:      $env:COMPUTERNAME"
Write-Output "User:      $env:USERNAME"
Write-Output "Timestamp: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
Write-Output "DryRun:    $WhatIfMode"
Write-Output ""

# ---------- Existence check ----------
if (-not (Test-Path -LiteralPath $BackupPath)) {
    Write-Output "RESULT: Folder does not exist. Nothing to do."
    exit 1
}

# ---------- Pre-scan ----------
Write-Output "--- BEFORE ---"
$pre = Get-FolderStats -Path $BackupPath
if ($pre.Error) {
    Write-Output "RESULT: Error enumerating folder: $($pre.Error)"
    exit 2
}
Write-Output "Total Files: $($pre.FileCount)"
Write-Output "Total Size:  $(Format-Size $pre.Bytes)"
Write-Output ""

Write-Output "--- Top-Level Subfolder Breakdown (before) ---"
$subfolders = Get-ChildItem -LiteralPath $BackupPath -Directory -Force -ErrorAction SilentlyContinue
if (-not $subfolders) {
    Write-Output "(no subfolders)"
} else {
    $rows = foreach ($folder in $subfolders) {
        $s = Get-FolderStats -Path $folder.FullName
        [pscustomobject]@{
            Folder    = $folder.Name
            FileCount = $s.FileCount
            SizeMB    = [math]::Round($s.Bytes / 1MB, 2)
            SizeGB    = [math]::Round($s.Bytes / 1GB, 2)
        }
    }
    $rows | Sort-Object SizeMB -Descending | Format-Table -AutoSize | Out-String | Write-Output
}

# ---------- Enumerate files to delete ----------
Write-Output "--- DELETION ---"
$allFiles = @()
try {
    $allFiles = Get-ChildItem -LiteralPath $BackupPath -Recurse -File -Force -ErrorAction SilentlyContinue
} catch {
    Write-Output "RESULT: Fatal enumeration error: $($_.Exception.Message)"
    exit 2
}

$totalToProcess = ($allFiles | Measure-Object).Count
Write-Output "Files queued for deletion: $totalToProcess"

$deletedCount  = 0
$deletedBytes  = [long]0
$skipped       = New-Object System.Collections.Generic.List[object]

foreach ($file in $allFiles) {
    $fullPath = $file.FullName
    $sizeBytes = 0
    try { $sizeBytes = [long]$file.Length } catch { $sizeBytes = 0 }

    if ($WhatIfMode) {
        Write-Output "[DRYRUN] Would delete: $fullPath"
        continue
    }

    try {
        # Clear read-only/hidden/system attributes that block Remove-Item
        try {
            if ($file.Attributes -band [System.IO.FileAttributes]::ReadOnly) {
                $file.Attributes = $file.Attributes -bxor [System.IO.FileAttributes]::ReadOnly
            }
        } catch {
            # Attribute strip failed; continue and let Remove-Item surface the real error
        }

        Remove-Item -LiteralPath $fullPath -Force -ErrorAction Stop
        $deletedCount++
        $deletedBytes += $sizeBytes
    } catch [System.UnauthorizedAccessException] {
        $skipped.Add([pscustomobject]@{
            Path   = $fullPath
            Size   = $sizeBytes
            Reason = "AccessDenied: $($_.Exception.Message)"
        })
    } catch [System.IO.IOException] {
        $skipped.Add([pscustomobject]@{
            Path   = $fullPath
            Size   = $sizeBytes
            Reason = "InUseOrIOError: $($_.Exception.Message)"
        })
    } catch {
        $skipped.Add([pscustomobject]@{
            Path   = $fullPath
            Size   = $sizeBytes
            Reason = "$($_.Exception.GetType().Name): $($_.Exception.Message)"
        })
    }
}

# ---------- Remove empty subdirectories (best-effort, deepest-first) ----------
if (-not $WhatIfMode) {
    Write-Output ""
    Write-Output "--- Empty subdirectory cleanup ---"
    $emptyRemoved = 0
    $emptyFailed  = 0
    try {
        $dirs = Get-ChildItem -LiteralPath $BackupPath -Recurse -Directory -Force -ErrorAction SilentlyContinue |
                Sort-Object -Property FullName -Descending
        foreach ($dir in $dirs) {
            try {
                $hasChildren = Get-ChildItem -LiteralPath $dir.FullName -Force -ErrorAction SilentlyContinue
                if (-not $hasChildren) {
                    Remove-Item -LiteralPath $dir.FullName -Force -ErrorAction Stop
                    $emptyRemoved++
                }
            } catch {
                $emptyFailed++
            }
        }
    } catch {
        Write-Output "Subdirectory enumeration warning: $($_.Exception.Message)"
    }
    Write-Output "Empty directories removed: $emptyRemoved"
    Write-Output "Empty directories failed:  $emptyFailed"
}

# ---------- Summary ----------
Write-Output ""
Write-Output "--- SUMMARY ---"
Write-Output "Files deleted:  $deletedCount"
Write-Output "Bytes freed:    $(Format-Size $deletedBytes)"
Write-Output "Files skipped:  $($skipped.Count)"

if ($skipped.Count -gt 0) {
    Write-Output ""
    Write-Output "--- Skipped / Failed Files ---"
    $skipped |
        Select-Object @{N='SizeMB';E={[math]::Round($_.Size / 1MB, 2)}}, Reason, Path |
        Format-Table -AutoSize -Wrap |
        Out-String -Width 4096 |
        Write-Output
}

# ---------- Post-scan ----------
Write-Output ""
Write-Output "--- AFTER ---"
$post = Get-FolderStats -Path $BackupPath
if ($post.Error) {
    Write-Output "Post-scan error: $($post.Error)"
} else {
    Write-Output "Remaining Files: $($post.FileCount)"
    Write-Output "Remaining Size:  $(Format-Size $post.Bytes)"
}

# ---------- Exit code ----------
if ($WhatIfMode) {
    Write-Output ""
    Write-Output "RESULT: Dry run complete. No files were deleted."
    exit 0
}

if ($skipped.Count -gt 0) {
    Write-Output ""
    Write-Output "RESULT: Completed with $($skipped.Count) skipped file(s)."
    exit 3
}

Write-Output ""
Write-Output "RESULT: Completed successfully."
exit 0
