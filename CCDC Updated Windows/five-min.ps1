# CDO 5-min plan <3
# 
#
#
#

# ----------------------------------------------------------------------------
# Detect if Server is DC or not
# ----------------------------------------------------------------------------
$isDC           = (Get-WmiObject Win32_ComputerSystem).DomainRole -ge 4
$isDomainJoined = (Get-WmiObject Win32_ComputerSystem).PartOfDomain

Write-Host "`n[*] Environment Detection:" -ForegroundColor Cyan
if ($isDC) {
    Write-Host "    Domain Controller detected" -ForegroundColor Yellow
} elseif ($isDomainJoined) {
    Write-Host "    Domain-joined machine detected" -ForegroundColor Yellow
} else {
    Write-Host "    Standalone local machine detected" -ForegroundColor Yellow
}

# ----------------------------------------------------------------------------
# Backup before making changes..
# ----------------------------------------------------------------------------
Write-Host "`n[*] Backing up Processes..." -ForegroundColor Yellow
Get-Process | Export-Csv ./baseline_processes.csv -NoTypeInformation

Write-Host "[*] Backing up Services..." -ForegroundColor Yellow
Get-Service | Where-Object {$_.Status -eq 'Running'} | Export-Csv ./baseline_services.csv -NoTypeInformation

Write-Host "[*] Getting list of open ports..." -ForegroundColor Yellow
netstat -ano -p tcp > ./baseline_netstat.txt

# ----------------------------------------------------------------------------
# Backup group policy if on DC
# ----------------------------------------------------------------------------
if ($isDC) {
    Write-Host "`n[*] Backing up GPOs..." -ForegroundColor Yellow
    Import-Module GroupPolicy

    $backupPath = Join-Path $PSScriptRoot "GPOBackup"
    if (!(Test-Path $backupPath)) {
        New-Item -ItemType Directory -Path $backupPath -Force | Out-Null
    }

    Backup-GPO -All -Path $backupPath
    Write-Host "[+] All GPOs backed up to $backupPath" -ForegroundColor Green

    Get-GPO -All | ForEach-Object {
        Get-GPOReport -Guid $_.Id -ReportType HTML -Path "$backupPath\$($_.DisplayName -replace '[\\/:*?"<>|]','_').html"
    }
    Write-Host "[+] GPO reports generated" -ForegroundColor Green
}

# ----------------------------------------------------------------------------
# Change current user password
# ----------------------------------------------------------------------------

function Get-Set-Password {
    param($user)

    while ($true) {
        try {
            $pw   = Read-Host -AsSecureString -Prompt "New password for '$user'?"
            $conf = Read-Host -AsSecureString -Prompt "Confirm password"

            $pwPlainText   = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto([System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($pw))
            $confPlainText = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto([System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($conf))

            if ($pwPlainText -eq $confPlainText -and $pwPlainText -ne "") {
                Set-ADAccountPassword -Identity $user -NewPassword (ConvertTo-SecureString -AsPlainText $pwPlainText -Force) -Reset
                Write-Host "Success!!`n" -ForegroundColor Green

                $pwPlainText   = $null
                $confPlainText = $null
                [System.GC]::Collect()
                $pw.Dispose()
                $conf.Dispose()
                return
            } else {
                Write-Host "Either the passwords didn't match, or you typed nothing" -ForegroundColor Yellow
            }
        } catch {
            Write-Host $_.Exception.Message "`n"
            Write-Host "There was an error with your password submission. Try again...`n" -ForegroundColor Yellow
        }
    }
}

function Change-Password {
    $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    if ($currentUser.AuthenticationType -ne "Local") {
        Write-Host "User is a domain user."
        Get-Set-Password -User $env:username
    } else {
        Write-Host "User is a local user."
        while ($true) {
            try {
                $pw   = Read-Host -AsSecureString -Prompt "New password for $($env:Username):"
                $conf = Read-Host -AsSecureString -Prompt "Confirm password for $($env:Username):"

                $pwPlainText   = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto([System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($pw))
                $confPlainText = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto([System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($conf))

                if ($pwPlainText -eq $confPlainText -and $pwPlainText -ne "") {
                    Get-LocalUser -Name $env:Username | Set-LocalUser -Password $pw
                    Write-Host "Success!!`n" -ForegroundColor Green

                    $pwPlainText   = $null
                    $confPlainText = $null
                    [System.GC]::Collect()
                    $pw.Dispose()
                    $conf.Dispose()
                    return
                } else {
                    Write-Host "Either the passwords didn't match, or you typed nothing" -ForegroundColor Yellow
                }
            } catch {
                Write-Host $_.Exception.Message "`n"
                Write-Host "There was an error with your password submission. Try again...`n" -ForegroundColor Yellow
            }
        }
    }
}

Write-Host "`n=== Change Current User Password ===" -ForegroundColor Magenta
Change-Password

# ----------------------------------------------------------------------------
# Create 2 New admin users if on DC
# ----------------------------------------------------------------------------
if ($isDC) {
    Write-Host "`n=== Create 2 New Admin Users ===" -ForegroundColor Magenta

    $domainDN = (Get-ADDomain).DistinguishedName
    $targetOU = "CN=Users," + $domainDN

    foreach ($i in 1..2) {
        Write-Host "`n--- Creating User #$i ---" -ForegroundColor Cyan

        $username    = Read-Host "Enter Username:"
        $displayName = Read-Host "Enter Full name for new user e.g. Jon Fortnite"
        $password    = Read-Host "Enter Password:" -AsSecureString

        try {
            New-ADUser -Name $username `
                       -SamAccountName $username `
                       -DisplayName $displayName `
                       -Path $targetOU `
                       -AccountPassword $password `
                       -Enabled $true `
                       -ChangePasswordAtLogon $false

            Add-ADGroupMember -Identity "Domain Admins"       -Members $username
            Add-ADGroupMember -Identity "Remote Desktop Users" -Members $username
            Add-ADGroupMember -Identity "Administrators"       -Members $username
            Add-ADGroupMember -Identity "Schema Admins"       -Members $username
            Add-ADGroupMember -Identity "Enterprise Admins"       -Members $username

            Write-Host "[+] Successfully created $username and added to Domain Admins." -ForegroundColor Green
        } catch {
            Write-Host "[!] Failed to create $username. Error: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

# ----------------------------------------------------------------------------
# Hardens system
# ----------------------------------------------------------------------------
Write-Host "`n=== System Hardening ===" -ForegroundColor Magenta

# Enable firewall and backup rules
Write-Host "[*] Enabling Firewall on all profiles..." -ForegroundColor Yellow
Set-NetFirewallProfile -Profile Domain, Public, Private -Enabled True

$fwBackup = Join-Path $PSScriptRoot "firewallbackup.csv"
if (!(Test-Path $fwBackup)) {
    Get-NetFirewallRule | Export-Csv $fwBackup -NoTypeInformation
    Write-Host "[+] Firewall rules backed up to $fwBackup" -ForegroundColor Green
} else {
    Write-Host "[!] Firewall backup already exists, skipping." -ForegroundColor Yellow
}

#  Disable Guest accounts
Write-Host "[*] Disabling Guest accounts..." -ForegroundColor Yellow
if ($isDC) {
    try { Disable-ADAccount -Identity "Guest" } catch { Write-Host "No AD Guest account" -ForegroundColor Yellow }
}
try { Disable-LocalUser -Name "Guest" } catch { Write-Host "No local Guest account" -ForegroundColor Yellow }

# Remove any blank passwords
Write-Host "[*] Disabling blank password logins..." -ForegroundColor Yellow
reg ADD "HKLM\SYSTEM\CurrentControlSet\Control\Lsa" /v LimitBlankPasswordUse /t REG_DWORD /d 1 /f

# Stop and purge print spooler
Write-Host "[*] Stopping and disabling Print Spooler..." -ForegroundColor Red
Get-Service -Name Spooler | Stop-Service -Force
Set-Service  -Name Spooler -StartupType Disabled

# ----------------------------------------------------------------------------
# Disable SMBv1
# ----------------------------------------------------------------------------
Write-Host "[*] Hardening SMB..." -ForegroundColor Yellow
function Upgrade-SMB {
    try {
        # Detect tcurrent version
        $smbv1Enabled = (Get-SmbServerConfiguration).EnableSMB1Protocol
        $smbv2Enabled = (Get-SmbServerConfiguration).EnableSMB2Protocol
        $restart = $false

        # Step 2: Decide on the upgrade path based on the detected version

        # Enable SMBv2 (assuming that by enabling SMBv2, SMBv3 will also be enabled if supported)
        if ($smbv2Enabled -eq $false) {
            Set-SmbServerConfiguration -EnableSMB2Protocol $true -Force
            Write-Host "Upgraded to SMBv2/SMBv3." -ForegroundColor Green
            $restart = $true
        } elseif ($smbv2Enabled -eq $true) {
            Write-Host "SMBv2 detected. No upgrade required if SMBv3 is supported alongside." -ForegroundColor Cyan
        }

        if ($smbv1Enabled -eq $true) {
            Write-Host "SMBv1 detected. disabling..." -ForegroundColor Yellow

            # Disable SMBv1
            Set-SmbServerConfiguration -EnableSMB1Protocol $false -Force
            $restart = $true
        }

        # Restart might be required after these changes
        if ($restart -eq $true) {
            Write-Host "Please consider restarting the machine for changes to take effect." -ForegroundColor Red
        }
    } catch {
        Write-Host $_.Exception.Message -ForegroundColor Yellow
        Write-Host "Error Occurred..."
    }
}
Upgrade-SMB

# --- WDigest / Mimikatz ---
Write-Host "[*] Patching WDigest (Mimikatz mitigation)..." -ForegroundColor Yellow
function Patch-Mimikatz {
    try {
        $registryPath = "HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\WDigest"

        if (Test-Path $registryPath) {
            $exists = Get-ItemProperty -Path $registryPath -Name "UseLogonCredential" -ErrorAction SilentlyContinue
            if ($null -eq $exists) {
                New-ItemProperty -Path $registryPath -Name "UseLogonCredential" -Value 0 -PropertyType DWord | Out-Null
            } else {
                Set-ItemProperty -Path $registryPath -Name "UseLogonCredential" -Value 0 -Type DWord
            }
            Write-Host "[+] WDigest patched successfully." -ForegroundColor Green
        } else {
            Write-Host "[!] WDigest registry key not found: $registryPath" -ForegroundColor Yellow
        }
    } catch {
        Write-Host $_.Exception.Message -ForegroundColor Yellow
        Write-Host "[!] Error in Patch-Mimikatz."
    }
}
Patch-Mimikatz

# prevent LLMNR/Netbios poisoning
Write-Host "[*] Disabling LLMNR and NetBIOS..." -ForegroundColor Yellow
$llmnrPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient"
if (!(Test-Path $llmnrPath)) {
    New-Item -Path $llmnrPath -Force | Out-Null
}
Set-ItemProperty -Path $llmnrPath -Name EnableMulticast -Value 0

Get-WmiObject Win32_NetworkAdapterConfiguration | Where-Object { $_.IPEnabled } |
    ForEach-Object { $_.SetTcpipNetbios(2) }
Write-Host "[+] LLMNR and NetBIOS disabled." -ForegroundColor Green

# Enable auditing
Write-Host "[*] Enabling audit policies..." -ForegroundColor Yellow
auditpol /set /category:"Account Logon"      /success:enable /failure:enable
auditpol /set /category:"Logon/Logoff"       /success:enable /failure:enable
auditpol /set /category:"Account Management" /success:enable /failure:enable
auditpol /set /category:"Privilege Use"      /success:enable /failure:enable
Write-Host "[+] Audit policies enabled." -ForegroundColor Green

# ----------------------------------------------------------------------------
# Check for asrep roastable accounts/ preauth
# ----------------------------------------------------------------------------
if ($isDC) {
    function Invoke-ASREPRoastCheck {
        try {
            Import-Module ActiveDirectory -ErrorAction Stop

            $vulnerableUsers = Get-ADUser -Filter 'DoesNotRequirePreAuth -eq $true' -Properties DoesNotRequirePreAuth

            if ($null -eq $vulnerableUsers) {
                Write-Host "[+] No AS-REP Roastable accounts found." -ForegroundColor Green
                return
            }

            Write-Host "Vulnerable Accounts Found:" -ForegroundColor Yellow
            $vulnerableUsers | Select-Object Name, SamAccountName, DistinguishedName | Format-Table

            $title   = "Remediate Vulnerability"
            $message = "Disable 'Do Not Require Pre-Authentication' for these $($vulnerableUsers.Count) accounts?"
            $yes     = New-Object System.Management.Automation.Host.ChoiceDescription "&Yes", "Enables Pre-Auth for these users."
            $no      = New-Object System.Management.Automation.Host.ChoiceDescription "&No",  "Leaves settings as they are."
            $options = [System.Management.Automation.Host.ChoiceDescription[]]($yes, $no)
            $result  = $host.ui.PromptForChoice($title, $message, $options, 1)

            if ($result -eq 0) {
                foreach ($user in $vulnerableUsers) {
                    Set-ADAccountControl -Identity $user.SamAccountName -DoesNotRequirePreAuth $false
                    Write-Host "[+] Fixed: $($user.SamAccountName)" -ForegroundColor Green
                }
                Write-Host "[+] AS-REP Roast patch applied to $($vulnerableUsers.Count) users." -ForegroundColor Green
            } else {
                Write-Host "No changes made." -ForegroundColor Cyan
            }
        } catch {
            Write-Warning "Error: $($_.Exception.Message)"
        }
    }
    Invoke-ASREPRoastCheck
}

# ----------------------------------------------------------------------------
# Check for accounts susceptible to kerberoasting
# ----------------------------------------------------------------------------
if ($isDC) {
    Write-Host "[*] Checking for Kerberoastable accounts..." -ForegroundColor Yellow
    $vulnKerb = Get-ADUser -Filter {ServicePrincipalName -ne "$null"} -Properties ServicePrincipalName |
        Where-Object { $_.SamAccountName -ne "krbtgt" } 
	if ($vulnKerb) {
		Write-Host "[!]Remove unnecessary SPNS to prevent Kerberoasting" -ForegroundColor Red
		$vulnKerb | Select-Object SamAccountName, ServicePrincipalName | Format-Table
	} else {
		Write-Host "No kerberoastable accounts found." -ForegroundColor Green
	}
}

# ----------------------------------------------------------------------------
# our fav suite, commented out for now
# ----------------------------------------------------------------------------
<#
$url         = "https://download.sysinternals.com/files/SysinternalsSuite.zip"
$destBaseDir = Read-Host "Enter the Base Directory:"
$folderName  = Read-Host "Enter a name for the new folder:"
$targetPath  = Join-Path $destBaseDir $folderName
$zipFile     = Join-Path $targetPath "downloaded_archive.zip"
if (!(Test-Path $targetPath)) { New-Item -ItemType Directory -Path $targetPath -Force | Out-Null }
try {
    Invoke-WebRequest -Uri $url -OutFile $zipFile -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
    Expand-Archive -Path $zipFile -DestinationPath $targetPath -Force
    Write-Host "[+] Sysinternals extracted to $targetPath" -ForegroundColor Green
} catch {
    Write-Host "[!] Download/extract failed." -ForegroundColor Red
}
#>

# ----------------------------------------------------------------------------
# Create our own GPO 
# ----------------------------------------------------------------------------
if ($isDC) {
    Write-Host "`n=== Creating CDO GPO ===" -ForegroundColor Magenta

    $gpoName    = "CDO"
    $domainDN   = (Get-ADDomain).DistinguishedName
    $domainFQDN = (Get-ADDomain).DNSRoot

    $gpo = Get-GPO -Name $gpoName -ErrorAction SilentlyContinue
    if ($null -eq $gpo) {
        $gpo = New-GPO -Name $gpoName
        Write-Host "[+] Created GPO: $gpoName" -ForegroundColor Green
    }

    $existingLink = Get-GPInheritance -Target $domainDN |
        Select-Object -ExpandProperty GpoLinks |
        Where-Object { $_.DisplayName -eq $gpoName }
    if ($null -eq $existingLink) {
        New-GPLink -Name $gpoName -Target $domainDN -Enforced Yes
        Write-Host "[+] GPO linked to domain root" -ForegroundColor Green
    }

    function Set-GPORegValue {
        param($GpoName, $Key, $ValueName, $Value, $Type = "DWord")
        Set-GPRegistryValue -Name $GpoName `
                            -Key $Key `
                            -ValueName $ValueName `
                            -Value $Value `
                            -Type $Type | Out-Null
    }

    # 1. Script Block Logging
    Set-GPORegValue $gpoName "HKLM\SOFTWARE\Policies\Microsoft\Windows\PowerShell\ScriptBlockLogging" "EnableScriptBlockLogging" 1

    # 2. PowerShell Transcription
    Set-GPORegValue $gpoName "HKLM\SOFTWARE\Policies\Microsoft\Windows\PowerShell\Transcription" "EnableTranscripting" 1
    Set-GPORegValue $gpoName "HKLM\SOFTWARE\Policies\Microsoft\Windows\PowerShell\Transcription" "EnableInvocationHeader" 1
    Set-GPORegValue $gpoName "HKLM\SOFTWARE\Policies\Microsoft\Windows\PowerShell\Transcription" "OutputDirectory" "C:\PSTranscripts" -Type "String"

    # 3. Module Logging
    Set-GPORegValue $gpoName "HKLM\SOFTWARE\Policies\Microsoft\Windows\PowerShell\ModuleLogging" "EnableModuleLogging" 1
    Set-GPORegValue $gpoName "HKLM\SOFTWARE\Policies\Microsoft\Windows\PowerShell\ModuleLogging\ModuleNames" "*" 1

    # 4. RDP NLA
    Set-GPORegValue $gpoName "HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services" "UserAuthentication" 1
    Set-GPORegValue $gpoName "HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services" "SecurityLayer" 2

    # 5. Disable Ease of Access shortcut keys
    Set-GPORegValue $gpoName "HKLM\SOFTWARE\Policies\Microsoft\Windows\Accessibility" "AllowStickyKeys" 0
    Set-GPORegValue $gpoName "HKLM\SOFTWARE\Policies\Microsoft\Windows\Accessibility" "AllowFilterKeys" 0
    Set-GPORegValue $gpoName "HKLM\SOFTWARE\Policies\Microsoft\Windows\Accessibility" "AllowToggleKeys" 0

    Write-Host "`n[*] Forcing GPO update across domain..." -ForegroundColor Yellow
    gpupdate /force
    Write-Host "[+] GPO '$gpoName' applied domain-wide." -ForegroundColor Green
}

