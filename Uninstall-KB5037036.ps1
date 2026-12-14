<#
.SYNOPSIS
    Uninstalls KB5037036 (2026-04 Cumulative Update for .NET Framework 3.5, 4.8 and 4.8.1
    for Windows 10 Version 22H2 for x64).

.DESCRIPTION
    Runs wusa.exe /uninstall against KB5037036. Verifies the update is present before
    attempting removal, writes a transcript log, and (optionally) suppresses the reboot
    so it can be scheduled. Designed to run elevated, e.g. via an RMM (Action1, NinjaOne).

.PARAMETER NoRestart
    Suppress the automatic reboot. The machine will need a reboot to finish removal.

.PARAMETER Force
    Skip the precheck and call wusa.exe even when the KB doesn't appear installed.
    Useful because Get-HotFix and Windows Update history don't always agree.

.PARAMETER LogPath
    Folder for the transcript log. Defaults to C:\ProgramData\SoHo\Logs.

.EXAMPLE
    powershell.exe -ExecutionPolicy Bypass -File .\Uninstall-KB5037036.ps1 -NoRestart

.EXAMPLE
    powershell.exe -ExecutionPolicy Bypass -File .\Uninstall-KB5037036.ps1 -Force -NoRestart

.NOTES
    Exit codes:
        0    Success (uninstalled, or not present)
        1    Not running elevated
        2    wusa.exe failed
        3010 wusa requested reboot to complete (treated as success)
#>

[CmdletBinding()]
param(
    [switch]$NoRestart,
    [switch]$Force,
    [string]$LogPath = 'C:\ProgramData\SoHo\Logs'
)

$KB        = 'KB5037036'
$KBNumber  = '5037036'
$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    Write-Host "[$stamp] [$Level] $Message"
}

# Elevation check
$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Log "Script must run elevated (Administrator)." 'ERROR'
    exit 1
}

# Transcript
if (-not (Test-Path $LogPath)) {
    New-Item -ItemType Directory -Path $LogPath -Force | Out-Null
}
$transcript = Join-Path $LogPath ("Uninstall-{0}-{1}.log" -f $KB, (Get-Date -Format 'yyyyMMdd-HHmmss'))
Start-Transcript -Path $transcript -Force | Out-Null

function Test-KBInstalled {
    param([string]$KBId, [string]$KBNum)

    $found = $false
    $sources = @()
    $dismPackageName = $null

    # 1. Get-HotFix / Win32_QuickFixEngineering
    $hf = Get-HotFix -Id $KBId -ErrorAction SilentlyContinue
    if ($hf) { $found = $true; $sources += 'Get-HotFix' }

    # 2. Windows Update history via COM searcher
    try {
        $session  = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        $count    = $searcher.GetTotalHistoryCount()
        if ($count -gt 0) {
            $history = $searcher.QueryHistory(0, $count)
            $hit = $history | Where-Object {
                $_.Title -match $KBNum -and $_.ResultCode -eq 2  # 2 = Succeeded
            } | Select-Object -First 1
            if ($hit) {
                $found = $true; $sources += "UpdateHistory ($($hit.Date.ToString('yyyy-MM-dd')))"
            }
        }
    } catch {
        Write-Log "Update history check failed: $($_.Exception.Message)" 'WARN'
    }

    # 3. DISM package list (captures the package identity for fallback removal)
    try {
        $dism = & dism.exe /online /get-packages /format:list 2>$null | Out-String
        $match = [regex]::Match($dism, "Package Identity\s*:\s*(\S*KB$KBNum\S*)", 'IgnoreCase')
        if ($match.Success) {
            $found = $true
            $sources += 'DISM'
            $dismPackageName = $match.Groups[1].Value
        }
    } catch { }

    [pscustomobject]@{
        Installed       = $found
        Sources         = ($sources -join ', ')
        DismPackageName = $dismPackageName
    }
}

function Invoke-DismRemove {
    param([string]$PackageName, [switch]$NoRestart)

    $dismArgs = @('/online', '/remove-package', "/packagename:$PackageName", '/quiet')
    if ($NoRestart) { $dismArgs += '/norestart' }

    Write-Log ("Running: dism.exe {0}" -f ($dismArgs -join ' '))
    $proc = Start-Process -FilePath "$env:SystemRoot\System32\dism.exe" `
                          -ArgumentList $dismArgs -Wait -PassThru -WindowStyle Hidden
    return $proc.ExitCode
}

try {
    Write-Log "Checking for $KB on $env:COMPUTERNAME ..."

    $check = Test-KBInstalled -KBId $KB -KBNum $KBNumber
    if ($check.Installed) {
        Write-Log "Found $KB via: $($check.Sources)."
    } elseif ($Force) {
        Write-Log "$KB not detected, but -Force was supplied. Proceeding anyway." 'WARN'
    } else {
        Write-Log "$KB is not installed (checked Get-HotFix, Update history, DISM). Nothing to do."
        Write-Log "If Windows Update > Update history still shows it, re-run with -Force."
        exit 0
    }

    # wusa /quiet REQUIRES /norestart on Win10/11 or it returns exit 87.
    # We always pass /norestart and handle the reboot ourselves if needed.
    $wusaArgs = @("/uninstall", "/kb:$KBNumber", "/quiet", "/norestart")
    Write-Log ("Running: wusa.exe {0}" -f ($wusaArgs -join ' '))

    $proc = Start-Process -FilePath "$env:SystemRoot\System32\wusa.exe" `
                          -ArgumentList $wusaArgs `
                          -Wait -PassThru -WindowStyle Hidden

    $wusaCode = $proc.ExitCode
    $removed  = $false
    $rebootNeeded = $false

    switch ($wusaCode) {
        0       { Write-Log "wusa reports $KB uninstalled."; $removed = $true }
        3010    { Write-Log "wusa reports $KB uninstalled; reboot required." 'WARN'; $removed = $true; $rebootNeeded = $true }
        2359302 { Write-Log "wusa: $KB not applicable on this system."; $removed = $true }
        default { Write-Log "wusa.exe returned exit code $wusaCode." 'WARN' }
    }

    # Fallback: DISM package removal when wusa won't do it (common for .NET cumulative updates)
    if (-not $removed) {
        if (-not $check.DismPackageName) {
            # Re-scan in case we entered via -Force
            $check = Test-KBInstalled -KBId $KB -KBNum $KBNumber
        }

        if ($check.DismPackageName) {
            Write-Log "Falling back to DISM remove-package: $($check.DismPackageName)"
            $dismCode = Invoke-DismRemove -PackageName $check.DismPackageName -NoRestart

            switch ($dismCode) {
                0    { Write-Log "DISM removed $KB."; $removed = $true }
                3010 { Write-Log "DISM removed $KB; reboot required." 'WARN'; $removed = $true; $rebootNeeded = $true }
                default {
                    Write-Log "DISM remove-package returned exit code $dismCode. See C:\Windows\Logs\DISM\dism.log" 'ERROR'
                }
            }
        } else {
            Write-Log "No DISM package identity found for $KB. wusa exit $wusaCode is likely terminal." 'ERROR'
            Write-Log "This KB may be marked permanent by Microsoft. Options: System Restore, or check 'appwiz.cpl > View installed updates' for an MSP-style entry." 'ERROR'
        }
    }

    if (-not $removed) { exit 2 }

    # Handle reboot
    if ($rebootNeeded -and -not $NoRestart) {
        Write-Log "Initiating reboot in 60 seconds. Run 'shutdown /a' to abort." 'WARN'
        Start-Process -FilePath "$env:SystemRoot\System32\shutdown.exe" `
                      -ArgumentList @('/r', '/t', '60', '/c', "Reboot to finish removing $KB") `
                      -WindowStyle Hidden
    } elseif ($rebootNeeded) {
        Write-Log "Reboot required to finalize removal (suppressed by -NoRestart)." 'WARN'
    }

    exit 0
}
catch {
    Write-Log "Unhandled error: $($_.Exception.Message)" 'ERROR'
    exit 2
}
finally {
    Stop-Transcript | Out-Null
}
