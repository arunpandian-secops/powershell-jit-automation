$GroupName = "Helpdesk-JIT"
$Minutes   = 60
$LogFolder = "C:\JIT-Logs"
$CsvLog    = "$LogFolder\JIT-Audit.csv"
$TextLog   = "$LogFolder\JIT-Audit.log"

if (!(Test-Path $LogFolder)) { New-Item -ItemType Directory -Path $LogFolder -Force | Out-Null }

# 1. Ask Purpose
$Purpose = Read-Host "1. Enter Purpose / Reason"
if ([string]::IsNullOrWhiteSpace($Purpose)) {
    Write-Host "Purpose is required! Exiting..." -ForegroundColor Red
    exit
}

# 2 & 3. Show Windows Credential Box (Username & Password)
$Cred = $Host.UI.PromptForCredential("AD JIT Access Request", "Enter your AD Username and Password", "", "")
if (-not $Cred) {
    Write-Host "Credential prompt cancelled!" -ForegroundColor Red
    exit
}

$RawUser   = $Cred.GetNetworkCredential().UserName
$UserName  = if ($RawUser -match "\\") { $RawUser.Split("\")[1] } else { $RawUser }
$PlainPass = $Cred.GetNetworkCredential().Password

# Helper Function to Save Audit Logs
function Write-JITLog {
    param($Status, $Method)
    $StartTime  = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $ExpiryTime = (Get-Date).AddMinutes($Minutes).ToString("yyyy-MM-dd HH:mm:ss")

    $Line = "[$StartTime] Status: $Status | User: $UserName | Group: $GroupName | Purpose: $Purpose | Expires: $ExpiryTime | Host: $env:COMPUTERNAME"
    Add-Content -Path $TextLog -Value $Line

    [PSCustomObject]@{
        RequestTime = $StartTime
        Status      = $Status
        Username    = $UserName
        Group       = $GroupName
        Purpose     = $Purpose
        DurationMin = $Minutes
        ExpiryTime  = $ExpiryTime
        Host        = $env:COMPUTERNAME
        Method      = $Method
    } | Export-Csv -Path $CsvLog -Append -NoTypeInformation
}

# Verify AD Username & Password
Add-Type -AssemblyName System.DirectoryServices.AccountManagement
$Context = New-Object System.DirectoryServices.AccountManagement.PrincipalContext([System.DirectoryServices.AccountManagement.ContextType]::Domain)

if (-not $Context.ValidateCredentials($UserName, $PlainPass)) {
    Write-Host "FAILED: Invalid Username or Password!" -ForegroundColor Red
    Write-JITLog -Status "FAILED (Invalid Credentials)" -Method "None"
    exit
}

# Grant Temporary Access to Helpdesk-JIT Group
Import-Module ActiveDirectory

try {
    $TTL = New-TimeSpan -Minutes $Minutes
    Add-ADGroupMember -Identity $GroupName -Members $UserName -MemberTimeToLive $TTL -ErrorAction Stop
    Write-JITLog -Status "GRANTED" -Method "AD-PAM-TTL"
    Write-Host "SUCCESS: '$UserName' added to '$GroupName' for $Minutes mins." -ForegroundColor Green
}
catch {
    Add-ADGroupMember -Identity $GroupName -Members $UserName
    $TaskName = "JIT-Remove-$UserName"
    $Action   = New-ScheduledTaskAction -Execute "PowerShell.exe" -Argument "-NoProfile -Command `"Import-Module ActiveDirectory; Remove-ADGroupMember -Identity '$GroupName' -Members '$UserName' -Confirm:`$false; Unregister-ScheduledTask -TaskName '$TaskName' -Confirm:`$false`""
    $Trigger  = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes($Minutes)
    Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger -User "SYSTEM" -Force | Out-Null

    Write-JITLog -Status "GRANTED" -Method "ScheduledTask"
    Write-Host "SUCCESS: '$UserName' added to '$GroupName' for $Minutes mins (Scheduled Removal)." -ForegroundColor Green
}

Write-Host "Log saved at: $TextLog" -ForegroundColor Cyan
