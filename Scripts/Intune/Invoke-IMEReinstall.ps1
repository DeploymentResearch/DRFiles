<#
.SYNOPSIS
    Forces a reinstall of the Intune Management Extension (IME).
.DESCRIPTION
    Removes all IME tracking keys from the MDM MSI job store (EnterpriseDesktopAppManagement),
    uninstalls the IME if present, and triggers an MDM sync so Intune re-pushes the current
    IME version. A backup of the EnterpriseDesktopAppManagement key is exported before any changes.
    Run as administrator or SYSTEM. Set $ReportOnly to $true to only list the IME tracking keys.
    Note: Intune only re-pushes the IME if something IME-dependent (Win32 app, PowerShell script,
    remediation, custom compliance, etc.) is assigned to the device or user.
.LINK
    https://github.com/DeploymentResearch/DRFiles
.LINK
    https://www.linkedin.com/in/jarwidmark
.NOTES
    Author:  Johan Arwidmark / deploymentresearch.com
    License: MIT. Provided as is, without warranty of any kind.
             Use at your own risk. Shared in the spirit of community learning.
    Version: 1.0.0

    Change history:
      1.0.0 - 2026-12-07 - Initial release
#>

# Settings
$BasePath   = "HKLM:\SOFTWARE\Microsoft\EnterpriseDesktopAppManagement"
$FileMatch  = "IntuneWindowsAgent"
$BackupFile = "C:\Windows\Temp\EnterpriseDesktopAppManagement_Backup.reg"
$ReportOnly = $false   # Set to $true to only list the IME tracking keys, $false to actually delete

# Backup the whole key first
reg.exe export "HKLM\SOFTWARE\Microsoft\EnterpriseDesktopAppManagement" $BackupFile /y | Out-Null
Write-Host "Backup saved to $BackupFile"

# Find all IME tracking keys, under any SID
$ImeKeys = Get-ChildItem -Path $BasePath | ForEach-Object {
    $MsiPath = Join-Path $_.PSPath "MSI"
    if (Test-Path $MsiPath) {
        Get-ChildItem -Path $MsiPath | Where-Object {
            $Props = Get-ItemProperty -Path $_.PSPath
            ($Props.CurrentDownloadUrl -match $FileMatch) -or ($Props.DownloadUrlList -match $FileMatch)
        }
    }
}

Write-Host "Found $($ImeKeys.Count) IME tracking keys"

if ($ReportOnly) {
    $ImeKeys | Select-Object PSChildName
} else {
    # Uninstall IME if present
    $Ime = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*", "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*" -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -eq "Microsoft Intune Management Extension" }
    foreach ($App in $Ime) {
        Write-Host "Uninstalling IME $($App.DisplayVersion) ($($App.PSChildName))"
        Start-Process msiexec.exe -ArgumentList "/x $($App.PSChildName) /qn /norestart" -Wait
    }

    # Remove the IME tracking keys
    $ImeKeys | ForEach-Object {
        Remove-Item -Path $_.PSPath -Recurse -Force
        Write-Host "Removed $($_.PSChildName)"
    }

    # Trigger an MDM sync
    Get-ScheduledTask | Where-Object { $_.TaskName -eq "PushLaunch" } | Start-ScheduledTask
    Write-Host "Sync triggered, IME should reinstall within a few minutes"
}
