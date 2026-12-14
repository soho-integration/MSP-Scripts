<#
.SYNOPSIS
    Reports file count and total disk space used by the Dell SARemediation backup folder.

.DESCRIPTION
    Designed for NinjaRMM. Scans C:\ProgramData\Dell\SARemediation\SystemRepair\Snapshots\Backup
    recursively and outputs:
      - Total file count
      - Total size (bytes, MB, GB)
      - Top-level subfolder breakdown
    Exits 0 on success, 1 if the path is missing, 2 on enumeration error.

.NOTES
    Safe for NinjaRMM script results. No external modules required.
#>

$ErrorActionPreference = 'Stop'
$BackupPath = 'C:\ProgramData\Dell\SARemediation\SystemRepair\Snapshots\Backup'

Write-Output "=== Dell SARemediation Backup Folder Report ==="
Write-Output "Path: $BackupPath"
Write-Output "Host: $env:COMPUTERNAME"
Write-Output "Timestamp: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
Write-Output ""

if (-not (Test-Path -LiteralPath $BackupPath)) {
    Write-Output "RESULT: Folder does not exist."
    exit 1
}

try {
    $files = Get-ChildItem -LiteralPath $BackupPath -Recurse -File -Force -ErrorAction SilentlyContinue
} catch {
    Write-Output "RESULT: Error enumerating folder: $($_.Exception.Message)"
    exit 2
}

$fileCount = ($files | Measure-Object).Count
$totalBytes = ($files | Measure-Object -Property Length -Sum).Sum
if ($null -eq $totalBytes) { $totalBytes = 0 }

$totalMB = [math]::Round($totalBytes / 1MB, 2)
$totalGB = [math]::Round($totalBytes / 1GB, 2)

Write-Output "Total Files: $fileCount"
Write-Output "Total Size:  $totalBytes bytes ($totalMB MB / $totalGB GB)"
Write-Output ""

Write-Output "--- Top-Level Subfolder Breakdown ---"
$subfolders = Get-ChildItem -LiteralPath $BackupPath -Directory -Force -ErrorAction SilentlyContinue
if (-not $subfolders) {
    Write-Output "(no subfolders)"
} else {
    $rows = foreach ($folder in $subfolders) {
        $folderFiles = Get-ChildItem -LiteralPath $folder.FullName -Recurse -File -Force -ErrorAction SilentlyContinue
        $folderBytes = ($folderFiles | Measure-Object -Property Length -Sum).Sum
        if ($null -eq $folderBytes) { $folderBytes = 0 }
        [pscustomobject]@{
            Folder    = $folder.Name
            FileCount = ($folderFiles | Measure-Object).Count
            SizeMB    = [math]::Round($folderBytes / 1MB, 2)
            SizeGB    = [math]::Round($folderBytes / 1GB, 2)
        }
    }
    $rows | Sort-Object SizeMB -Descending | Format-Table -AutoSize | Out-String | Write-Output
}

exit 0
