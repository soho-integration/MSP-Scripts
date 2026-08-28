#Requires -Modules Microsoft.Graph.Users, Microsoft.Graph.Groups, ExchangeOnlineManagement, CredentialManager

<#
.SYNOPSIS
    Creates a HopeCAT student account in Microsoft 365 and emails credentials.

.NOTES
    DEPRECATED 2026-08-28. HopeCAT student accounts are now created by the
    "Create Cloud User" button on a HaloPSA ticket (n8n "New Cloud User
    (Modular)" workflow: creates the user via CIPP, assigns + verifies the
    A1 student license, emails credentials via SMTP2GO, posts a recap note).
    Config lives in Ops Dashboard -> Client Management (HopeCAT, C-0004).
    Keep this script only as a manual fallback.

.DESCRIPTION
    Creates a new M365 user, assigns a license, and sends an email with
    login credentials and instructions to the student's personal email.

.PARAMETER PersonalEmail
    The student's personal email address (where credentials will be sent).

.PARAMETER FirstName
    The student's first name.

.PARAMETER LastName
    The student's last name.

.EXAMPLE
    .\HC-Create_Student_Acct_v2.ps1 -PersonalEmail "student@gmail.com" -FirstName "John" -LastName "Doe"
#>

Param(
    [Parameter(Mandatory = $true)][string]$PersonalEmail,
    [Parameter(Mandatory = $true)][string]$FirstName,
    [Parameter(Mandatory = $true)][string]$LastName,
    [string]$TenantId = "336cf8a2-84a7-481a-a96f-8ac419292a12",
    [string]$LicenseSkuId = "314c4481-f395-4525-be8b-2ec4bb1e9d91"
)

$ErrorActionPreference = 'Stop'

# --- Configuration ---
$SmtpCredentialTarget = 'smtp2go'
$SmtpServer = 'mail.smtp2go.com'
$SmtpPort = 587
$SmtpFrom = 'info@soho-integration.com'
$CcRecipient = 'megan.gabriel@hopecat.org'
$BccRecipient = 'reports@soho-integration.com'

# --- Derived values ---
$email = "$FirstName.$LastName@hopecat.org"
$FullName = "$FirstName $LastName"
$today = Get-Date -Format "dd-MM-yyyy"

# --- Import modules ---
Import-Module Microsoft.Graph.Users
Import-Module Microsoft.Graph.Groups

# --- Connect to services (before transcript to avoid listener conflict) ---
Write-Host -ForegroundColor Yellow "Connecting to Microsoft Graph API..."
Connect-MgGraph -TenantId $TenantId -Scopes "User.ReadWrite.All", "Group.ReadWrite.All", "GroupMember.ReadWrite.All", "Directory.ReadWrite.All"

Write-Host -ForegroundColor Yellow "Connecting to Exchange Online..."
Connect-ExchangeOnline

# --- Transcript setup (after connections to avoid EventSource listener errors) ---
$transcriptDir = "C:\transcripts"
if (-not (Test-Path $transcriptDir)) {
    New-Item -ItemType Directory -Path $transcriptDir | Out-Null
}
Start-Transcript -Path "$transcriptDir\createHOPECATStudentusers-$FullName-$today.txt" -Append

# --- Generate random password ---
Add-Type -AssemblyName System.Web
$tempPassword = [System.Web.Security.Membership]::GeneratePassword(12, 1)

# --- Functions ---

function Check_for_User {
    try {
        $null = Get-MgUser -UserId $email -ErrorAction Stop
        return $true
    }
    catch {
        return $false
    }
}

function Create_Account {
    $params = @{
        accountEnabled    = $true
        mailNickname      = "$FirstName.$LastName"
        displayName       = $FullName
        givenName         = $FirstName
        surname           = $LastName
        userPrincipalName = $email
        usageLocation     = "US"
        passwordProfile   = @{
            forceChangePasswordNextSignIn = $true
            password                      = $tempPassword
        }
    }

    New-MgUser -BodyParameter $params
    Write-Host -ForegroundColor Green "Account for $FirstName $LastName has been created."
}

function Assign_License {
    # Wait for Graph API replication before assigning license
    $maxRetries = 5
    $retryDelay = 15
    $assigned = $false

    for ($i = 1; $i -le $maxRetries; $i++) {
        try {
            $params = @{
                addLicenses    = @(
                    @{ skuId = $LicenseSkuId }
                )
                removeLicenses = @()
            }
            Set-MgUserLicense -UserId $email -BodyParameter $params -ErrorAction Stop
            Write-Host -ForegroundColor Green "License assigned to $FirstName $LastName."
            $assigned = $true
            break
        }
        catch {
            if ($i -lt $maxRetries) {
                Write-Host -ForegroundColor Yellow "License assignment attempt $i failed. Retrying in ${retryDelay}s..."
                Start-Sleep -Seconds $retryDelay
            }
            else {
                throw "Failed to assign license after $maxRetries attempts: $_"
            }
        }
    }
}

function Email_UserInfo {
    Write-Host -ForegroundColor Green "Preparing email for $FirstName $LastName..."

    $cred = Get-StoredCredential -Target $SmtpCredentialTarget
    if (-not $cred) {
        throw "No stored credential found for target '$SmtpCredentialTarget'. Use New-StoredCredential to create it (do NOT hardcode passwords in scripts)."
    }

    $subject = "** ATTN: Important Information from SoHo Integration regarding your HopeCAT Account **"

    $body = @"
<b>ATTN: $FullName</b><br>
<br>
Your temporary HopeCAT email account credentials are below. Please log into your HopeCAT account at
<a href="https://portal.office.com">https://portal.office.com</a> using these credentials:<br>
<br>
User Name: <b>$email</b><br>
Password: <b>$tempPassword</b><br>
<br>
Once you log in, you will be prompted to change your password. Please choose a complex password or phrase
that is 8 characters or more so that your account is secure. DO NOT use the same password you have used
anywhere else.<br>
<br>
Once logged in, you will see the Outlook icon - this will take you to your employee mailbox.
You can also access your HopeCAT email account at
<a href="https://outlook.office.com">https://outlook.office.com</a>.<br>
<br>
<b>If you need to access Microsoft Teams directly, the link is:
<a href="https://teams.microsoft.com">https://teams.microsoft.com</a>.</b><br>
<br>
Thank you,<br>
<br>
SoHo Integration Help Desk | (724) 638-7646<br>
help@soho-integration.com
"@

    $mailParams = @{
        SmtpServer                 = $SmtpServer
        Port                       = $SmtpPort
        UseSSL                     = $true
        Credential                 = $cred
        From                       = $SmtpFrom
        To                         = $PersonalEmail
        CC                         = $CcRecipient
        BCC                        = $BccRecipient
        Subject                    = $subject
        Body                       = $body
        DeliveryNotificationOption = 'OnFailure', 'OnSuccess'
    }

    Send-MailMessage -BodyAsHtml @mailParams
    Write-Host -ForegroundColor Green "Email sent to $FirstName at $PersonalEmail."
}

# --- Main execution ---

if (Check_for_User) {
    Write-Host -ForegroundColor Red "User '$email' already exists. Exiting script."
}
else {
    Write-Host -ForegroundColor Green "User does not exist. Creating account for $FirstName $LastName..."
    Create_Account
    Assign_License
    Email_UserInfo
}

# --- Cleanup ---
Write-Host -ForegroundColor Green "Disconnecting from Graph API..."
Disconnect-MgGraph
Disconnect-ExchangeOnline -Confirm:$false
Write-Host -ForegroundColor Green "Task complete."
Stop-Transcript
