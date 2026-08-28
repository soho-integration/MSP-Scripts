# Collect User Information

Param (
[Parameter(Mandatory=$true)][string]$PersonalEmail,
[Parameter(Mandatory=$true)][string]$FirstName,
[Parameter(Mandatory=$true)][string]$LastName
)

$moduleNames = @("Microsoft.Graph","CredentialManager","MSOnline","ExchangeOnlineManagement")
foreach ($moduleName in $moduleNames) {
   if (Get-Module -ListAvailable -Name $moduleName) {
        Write-Host "The module '$moduleName' is installed on this system."
    } else {
        Write-Host "The module '$moduleName' is NOT installed on this system."
        Install-Module -Name $moduleName
        Import-Module $moduleName
    }
}

$email = $FirstName + "." + $LastName + "@hopecat.org"
$FullName = "$FirstName $LastName"
$today = get-date -Format "dd-MM-yyy"
Start-Transcript -Path "C:\transcripts\createHOPECATStudentusers-$Fullname-$today.txt" -Append



Import-Module Microsoft.Graph.Users
Import-Module Microsoft.Graph.Groups
write-host -ForegroundColor Yellow "Connecting to Microsoft Graph API....."

# Connects to Graph with specified Tenant ID with scopes required for this script
# This ID is for SoHo Integration
Connect-MgGraph -tenantid "336cf8a2-84a7-481a-a96f-8ac419292a12" -Scopes "User.ReadWrite.All", "Group.ReadWrite.All","GroupMember.ReadWrite.All","Directory.ReadWrite.All"
Connect-ExchangeOnline

# Generate Random Password
add-type -AssemblyName System.Web
$tempPassword = [System.Web.Security.Membership]::GeneratePassword(12,1)


function Check_for_User{
    $results = Get-MgUser -UserId $email
    if($results){
        $true
    } else {
        $false
    }
}

function Create_Account{



# Create User Account
$params = @{
	accountEnabled = $true
    mailNickname = $FirstName + "." + $LastName
	displayName = $FullName
	givenName = $FirstName
    surname = $LastName
	userPrincipalName = $email
    usageLocation = "US"
	passwordProfile = @{
		forceChangePasswordNextSignIn = $true
		password = $tempPassword
	}
}

New-MgUser -BodyParameter $params

write-host -ForegroundColor Green "Account for $FirstName $Lastname has been created..."
}



function Assign_License{
# Assign License

$params = @{
	addLicenses = @(
		@{
			skuId = "314c4481-f395-4525-be8b-2ec4bb1e9d91"
		}
	)
    removeLicenses = @(
	)
}

# A UPN can also be used as -UserId.
Set-MgUserLicense -UserId $email -BodyParameter $params
write-host -ForegroundColor Green "Licensing has been applied to $FirstName $Lastname 's account..."
}

function Email_UserInfo{
    write-host -ForegroundColor Green "Preparing email for $FirstName $Lastname ......"

    
    # Credential must be provisioned once out-of-band (never hardcode it here):
    #   New-StoredCredential -Target 'smtp2go' -UserName 'info@soho-integration.com' -Password (Read-Host -AsSecureString)
    $cred1 = Get-StoredCredential -Target smtp2go
    if (-not $cred1) { throw "No stored credential found for target 'smtp2go'. Provision it with New-StoredCredential first." }


    # Now create Email Subject & Body
    $subject = "** ATTN: Important Information from SoHo Integration regarding your HopeCAT Account **"
    $body = "<b>ATTN: $Fullname</b><br>" 
    $body += "<br>"
    $body += "Your temporary HopeCAT email account credentials are below.  Please log into your HopeCAT account at <a href=https://portal.office.com>https://portal.office.com</a> using these credentials:<br>"
    $body += "<br>"
    $body += "User Name: <b>$email</b><br>"
    $body += "Password:  <b>$tempPassword</b><br>"
    $body += "<br>"
    $body += "Once you log in, you will be prompted to change your password.  Please choose a complex password, or phrase that is 8 characters or more so that your account is secure.  DO NOT use the same password you have used anywhere else.<br>"
    $body += "<br>"
    $body += "Once logged in, you will see the Outlook icon – this will take you to your employee mailbox.  You can also access your HopeCAT email account at https://outlook.office.com.<br>"
    $body += "<br>"
    $body += "<br>"
    $body += "<b>If you would need to access Microsoft Teams directly, the link for that is:  <a href=https://teams.microsoft.com>https://teams.microsoft.com</a>.<b><br>"
    $body += "<br>"
    $body += "Thank you,<br>"
    $body += "<br>"
    $body += "SoHo Integration Help Desk | (724) 638-7646"
    $body += "<br>"
    $body += "help@soho-integration.com"

    

    $mailParams = @{
        SmtpServer                 = 'mail.smtp2go.com'
        Port                       = '587' # or '25' if not using TLS
        UseSSL                     = $true ## or not if using non-TLS
        Credential                 = $cred1
        From                       = 'info@soho-integration.com'
        To                         = "$personalEmail"
        CC                         = "megan.gabriel@hopecat.org"
        #To                         = "steve@soho-integration.com"
        BCC                        = "reports@soho-integration.com"
        Subject                    = "$subject"
        Body                       = "$body"
        DeliveryNotificationOption = 'OnFailure', 'OnSuccess'
    }

    ## Send the message

    Send-MailMessage -BodyAsHtml @mailParams 
    write-host -ForegroundColor Green "Email sent to $FirstName ..."


}



if(check_for_user){
    write-host -ForegroundColor Red "User Exists, exiting script!"
} else {
    write-host -ForegroundColor Green "User does not exist, creating account for $FirstName $Lastname now!"
    Create_Account
    Assign_License
    Email_UserInfo

}

#
write-host -ForegroundColor Green "Disconnecting from Graph API..."
#Disconnect-MgGraph
write-host -ForegroundColor Green "Task Complete!"
stop-transcript




