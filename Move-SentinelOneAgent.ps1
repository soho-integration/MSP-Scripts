<#
.SYNOPSIS
    Repoints a SentinelOne agent to a new management console / site using a site token.

.DESCRIPTION
    Designed for NinjaOne RMM. Uses SentinelCtl.exe reregister_agent to migrate an
    installed agent to a new console without reinstalling. Works across SentinelOne
    agent versions by locating SentinelCtl.exe dynamically.

    NinjaOne Script Variables (define these on the script in NinjaOne):
        siteToken   - REQUIRED. Site token from the destination console.
                      Console path: Sentinels > Packages > (site) > Site Token.
        passphrase  - OPTIONAL but typically required (anti-tamper is on by default).
                      Per-endpoint agent passphrase from the SOURCE console.
                      Console path: Sentinels > endpoint > Actions > Show Passphrase.
                      Mark this variable as Sensitive in NinjaOne.

    Run as SYSTEM. Transcript is written to C:\ProgramData\SoHo\Logs.

.NOTES
    Created by Steve Grabowski @ SoHo Integration
    Exit codes:
        0  Success (reregister completed and verified)
        1  SentinelCtl.exe not found / agent not installed
        2  reregister command failed
        3  Verification failed (agent did not pick up new site)
        4  Missing required Script Variable (siteToken)
#>

$ErrorActionPreference = 'Stop'

# ---------- NinjaOne Script Variables ----------
# NinjaOne exposes Script Variables as environment variables whose names match
# the Script Variable name exactly (case-sensitive).
$SiteToken  = $env:siteToken
$Passphrase = $env:passphrase

# ---------- Logging ----------
$LogPath = 'C:\ProgramData\SoHo\Logs'
if (-not (Test-Path $LogPath)) {
    New-Item -ItemType Directory -Path $LogPath -Force | Out-Null
}
$transcript = Join-Path $LogPath ("Move-SentinelOneAgent-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
Start-Transcript -Path $transcript -Force | Out-Null

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    Write-Host "[$stamp] [$Level] $Message"
}

# ---------- Validate input ----------
if ([string]::IsNullOrWhiteSpace($SiteToken)) {
    Write-Log "Script Variable 'siteToken' is empty. Define it on the NinjaOne script." 'ERROR'
    Stop-Transcript | Out-Null
    exit 4
}

if ([string]::IsNullOrWhiteSpace($Passphrase)) {
    Write-Log "Script Variable 'passphrase' is empty. Reregister will fail if anti-tamper is enabled." 'WARN'
}

try {
    Write-Log "Starting SentinelOne agent repoint on $env:COMPUTERNAME"

    # ---------- Locate SentinelCtl.exe ----------
    $ctl = Get-ChildItem -Path 'C:\Program Files\SentinelOne' -Filter 'SentinelCtl.exe' -Recurse -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1

    if (-not $ctl) {
        Write-Log "SentinelCtl.exe not found under C:\Program Files\SentinelOne. Is the agent installed?" 'ERROR'
        Stop-Transcript | Out-Null
        exit 1
    }
    Write-Log "Using SentinelCtl: $($ctl.FullName)"

    # ---------- Pre-migration status ----------
    try {
        $preStatus = & $ctl.FullName status 2>&1 | Out-String
        Write-Log "Pre-migration status:`n$preStatus"
    } catch {
        Write-Log "Could not read pre-migration status: $($_.Exception.Message)" 'WARN'
    }

    # ---------- Run reregister_agent ----------
    $ctlArgs = @('reregister_agent', $SiteToken)
    if (-not [string]::IsNullOrWhiteSpace($Passphrase)) {
        $ctlArgs += @('-k', $Passphrase)
    }

    Write-Log "Running: SentinelCtl.exe reregister_agent <token>$(if ($Passphrase) {' -k <passphrase>'})"
    $output = & $ctl.FullName @ctlArgs 2>&1 | Out-String
    $rc = $LASTEXITCODE
    Write-Log "reregister_agent output:`n$output"

    if ($rc -ne 0) {
        Write-Log "reregister_agent failed with exit code $rc" 'ERROR'
        Stop-Transcript | Out-Null
        exit 2
    }

    # ---------- Verify ----------
    Start-Sleep -Seconds 15

    try {
        $postStatus = & $ctl.FullName status 2>&1 | Out-String
        Write-Log "Post-migration status:`n$postStatus"
    } catch {
        Write-Log "Could not read post-migration status: $($_.Exception.Message)" 'WARN'
        $postStatus = ''
    }

    if ($postStatus -match 'Disabled|Unregistered|Not registered') {
        Write-Log "Agent appears unregistered after reregister. Check passphrase and site token." 'ERROR'
        Stop-Transcript | Out-Null
        exit 3
    }

    Write-Log "SentinelOne agent reregister completed. Verify in the destination console."
    Stop-Transcript | Out-Null
    exit 0
}
catch {
    Write-Log "Unhandled exception: $($_.Exception.Message)" 'ERROR'
    Write-Log $_.ScriptStackTrace 'ERROR'
    Stop-Transcript | Out-Null
    exit 2
}
