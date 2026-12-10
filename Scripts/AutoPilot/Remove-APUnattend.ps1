<#
.SYNOPSIS
    Removes leftover unattend files before running Sysprep.

.DESCRIPTION
    Checks every location in the Windows implicit answer file search order (installed OS)
    for Unattend.xml and Autounattend.xml, and deletes any copy found. Also removes the
    UnattendFile and UnattendCreatedUser registry values if present, and warns about
    answer files on removable media.
    Writes a line for each item removed, and an error message if a removal fails.

.LINK
    https://github.com/DeploymentResearch/DRFiles

.LINK
    https://www.linkedin.com/in/jarwidmark

.NOTES
    Author: Johan Arwidmark / deploymentresearch.com

    License: MIT
    This script is provided "as is" without warranty of any kind, express or implied.

    Version: 1.3
    Change history:
    1.0 - Initial version
    1.1 - Added try/catch error handling and Write-Host output for deleted files
    1.2 - Added Panther\Unattend folder, Autounattend.xml variants, system drive root,
          UnattendFile registry value, and removable media check
    1.3 - Added removal of the UnattendCreatedUser OOBE registry value
#>

# Folders to check, in Windows implicit search order
$Folders = @(
    "$env:SystemRoot\Panther\Unattend"
    "$env:SystemRoot\Panther"
    "$env:SystemRoot\System32\Sysprep"
    "$env:SystemDrive\"
)

# Answer file names to remove from each folder
$FileNames = @(
    "Unattend.xml"
    "Autounattend.xml"
)

# Registry value that can point Setup to an answer file anywhere
$SetupKey = "HKLM:\SYSTEM\Setup"
$UnattendValue = "UnattendFile"

# OOBE flag that skips the account page (set by some unattend RunSynchronous commands)
$OOBEKey = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\OOBE"
$OOBEValue = "UnattendCreatedUser"

# Delete answer files
foreach ($Folder in $Folders) {
    foreach ($Name in $FileNames) {
        $File = Join-Path -Path $Folder -ChildPath $Name
        try {
            if (Test-Path -Path $File) {
                Remove-Item -Path $File -Force -ErrorAction Stop
                Write-Host "Found and deleted: $File"
            }
        }
        catch {
            Write-Host "Failed to delete $File. Error: $($_.Exception.Message)"
        }
    }
}

# Remove the UnattendFile registry value
try {
    $Value = Get-ItemProperty -Path $SetupKey -Name $UnattendValue -ErrorAction SilentlyContinue
    if ($Value) {
        Write-Host "Found $UnattendValue registry value pointing to: $($Value.$UnattendValue)"
        Remove-ItemProperty -Path $SetupKey -Name $UnattendValue -Force -ErrorAction Stop
        Write-Host "Deleted registry value: $SetupKey\$UnattendValue"
    }
}
catch {
    Write-Host "Failed to delete registry value $SetupKey\$UnattendValue. Error: $($_.Exception.Message)"
}

# Remove the UnattendCreatedUser OOBE flag
try {
    if (Get-ItemProperty -Path $OOBEKey -Name $OOBEValue -ErrorAction SilentlyContinue) {
        Remove-ItemProperty -Path $OOBEKey -Name $OOBEValue -Force -ErrorAction Stop
        Write-Host "Deleted registry value: $OOBEKey\$OOBEValue"
    }
}
catch {
    Write-Host "Failed to delete registry value $OOBEKey\$OOBEValue. Error: $($_.Exception.Message)"
}

# Warn about answer files on removable media (not deleted, remove the media before rebooting)
$RemovableDrives = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType = 2 OR DriveType = 5" -ErrorAction SilentlyContinue
foreach ($Drive in $RemovableDrives) {
    foreach ($Name in $FileNames) {
        $File = Join-Path -Path "$($Drive.DeviceID)\" -ChildPath $Name
        if (Test-Path -Path $File) {
            Write-Host "WARNING: Answer file found on removable media: $File. Remove the media before Sysprep reboots the machine."
        }
    }
}
