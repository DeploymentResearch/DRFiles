<#
.SYNOPSIS
    Removes leftover unattend.xml files after Windows Autopilot or OSD.

.DESCRIPTION
    Checks the Panther and Sysprep folders for unattend.xml and deletes any copy found.
    Writes a line for each file deleted, and an error message if a delete fails.

.LINK
    https://github.com/DeploymentResearch/DRFiles

.LINK
    https://www.linkedin.com/in/jarwidmark

.NOTES
    Author: Johan Arwidmark / deploymentresearch.com

    License: MIT
    This script is provided "as is" without warranty of any kind, express or implied.

    Version: 1.1
    Change history:
    1.0 - Initial version
    1.1 - Added try/catch error handling and Write-Host output for deleted files
#>

# Unattend files to remove
$UnattendFiles = @(
    "C:\Windows\Panther\unattend.xml"
    "C:\Windows\System32\Sysprep\unattend.xml"
)

foreach ($File in $UnattendFiles) {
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
