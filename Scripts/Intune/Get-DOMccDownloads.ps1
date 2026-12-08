<#
.SYNOPSIS
    Lists completed Delivery Optimization downloads that used a specific Microsoft Connected Cache (MCC) server.
.DESCRIPTION
    Parses Delivery Optimization ETL logs (dosvc*.etl) with Get-DeliveryOptimizationLog, and reads the
    download completed records (CTelemetryLogger::TraceDownloadCompletedImpl). A download is counted as
    using the MCC when the cache host matches $MccIp and bytes were received from it (DOINC bytes > 0).

    Windows Update and Edge often download one file as several DO jobs (byte ranges), so by default the
    jobs are grouped per file. Set $GroupByFile to $false to list each job instead.

    Byte counters used from the log:
      DOINC = bytes from the MCC (cache server)
      CDN   = bytes over HTTP, including the MCC bytes
      LAN, Group, LinkLocal, inet = bytes from peers
    Get-DeliveryOptimizationLog returns TimeCreated in UTC. Completed shows the local time of the
    machine running the script, and CompletedUtc shows UTC (useful when comparing several devices).
    Run in an elevated PowerShell prompt when reading the live log folder.
.LINK
    https://github.com/DeploymentResearch/DRFiles
.LINK
    https://www.linkedin.com/in/jarwidmark
.NOTES
    Author:  Johan Arwidmark / deploymentresearch.com
    License: MIT. Provided as is, without warranty of any kind.
             Use at your own risk. Shared in the spirit of community learning.
    Version: 1.0.1

    Change history:
      1.0.0 - 2026-12-08 - Initial release
      1.0.1 - 2026-12-08 - Log timestamps are UTC; Completed now shows local time, CompletedUtc added
#>

# Settings
$MccIp       = "192.168.0.5"
$LogFolder   = "$env:windir\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Logs"   # Or a folder with copied dosvc*.etl files
$GroupByFile = $true                          # $true = one line per file, $false = one line per DO job
$ExportCsv   = "C:\Temp\DO-MCC-Downloads.csv" # Set to "" to skip the CSV export

# Function to read one field from a DO log message
function Get-DOField {
    param($Text, $Pattern)
    $Match = [regex]::Match($Text, $Pattern)
    if ($Match.Success) { return $Match.Groups[1].Value.Trim() }
    return ""
}

# Function to read a byte counter from the bytes: [...] block
function Get-DOBytes {
    param($Block, $Name)
    $Match = [regex]::Match($Block, "(?:^|, )$Name\: (\d+)")
    if ($Match.Success) { return [int64]$Match.Groups[1].Value }
    return [int64]0
}

# Flush the in-memory log to disk when reading the live log folder
$DefaultLogFolder = "$env:windir\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Logs"
if ($LogFolder -eq $DefaultLogFolder) {
    Get-DeliveryOptimizationLog -Flush | Out-Null
}

$EtlFiles = Get-ChildItem -Path $LogFolder -Filter "dosvc*.etl" | Sort-Object Name
if (-not $EtlFiles) {
    Write-Warning "No dosvc*.etl files found in $LogFolder"
    return
}

$MccIpPattern = [regex]::Escape($MccIp)
$Jobs = foreach ($Etl in $EtlFiles) {
    Write-Host "Parsing $($Etl.Name)"
    Get-DeliveryOptimizationLog -Path $Etl.FullName |
        Where-Object { $_.Function -like "*TraceDownloadCompletedImpl*" -and $_.Message -like "jobId:*" } |
        ForEach-Object {
            # TimeCreated is UTC; normalize it in case the Kind is not set
            if ($_.TimeCreated.Kind -eq [DateTimeKind]::Local) {
                $TimeUtc = $_.TimeCreated.ToUniversalTime()
            } else {
                $TimeUtc = [datetime]::SpecifyKind($_.TimeCreated, [DateTimeKind]::Utc)
            }

            $Message   = $_.Message
            $CacheHost = Get-DOField $Message "cacheHost = ([^,]*)"
            $Bytes     = Get-DOField $Message "bytes: \[([^\]]*)\]"
            $Url       = Get-DOField $Message "cdnUrl = ([^,\s]+)"

            [PSCustomObject]@{
                Completed    = $TimeUtc.ToLocalTime()
                CompletedUtc = $TimeUtc
                Caller    = Get-DOField $Message "caller: ([^,]*)"
                FileId    = Get-DOField $Message "fileId: ([^,]*)"
                JobId     = Get-DOField $Message "^jobId: ([^,]*)"
                FileName  = (($Url -split "\?")[0] -split "/")[-1]
                CacheHost = $CacheHost
                FileSize  = Get-DOBytes $Bytes "File"
                MccBytes  = Get-DOBytes $Bytes "DOINC"
                HttpBytes = (Get-DOBytes $Bytes "CDN") - (Get-DOBytes $Bytes "DOINC")
                PeerBytes = (Get-DOBytes $Bytes "LAN") + (Get-DOBytes $Bytes "Group") + (Get-DOBytes $Bytes "LinkLocal") + (Get-DOBytes $Bytes "inet")
                Url       = $Url
            }
        }
}

# Keep only jobs that received bytes from the MCC
$MccJobs = $Jobs | Where-Object { $_.CacheHost -match $MccIpPattern -and $_.MccBytes -gt 0 }
Write-Host "Found $(@($Jobs).Count) completed DO jobs, $(@($MccJobs).Count) of them used the MCC at $MccIp"

if (-not $MccJobs) { return }

if ($GroupByFile) {
    $Result = $MccJobs | Group-Object FileId | ForEach-Object {
        $Group = $_.Group | Sort-Object Completed
        [PSCustomObject]@{
            Completed    = $Group[-1].Completed
            CompletedUtc = $Group[-1].CompletedUtc
            Caller    = $Group[0].Caller
            FileName  = $Group[0].FileName
            "FileSize (MB)" = [math]::Round(($Group | Measure-Object FileSize -Maximum).Maximum / 1MB, 2)
            "From MCC (MB)" = [math]::Round(($Group | Measure-Object MccBytes -Sum).Sum / 1MB, 2)
            "From HTTP (MB)" = [math]::Round(($Group | Measure-Object HttpBytes -Sum).Sum / 1MB, 2)
            "From Peers (MB)" = [math]::Round(($Group | Measure-Object PeerBytes -Sum).Sum / 1MB, 2)
            Jobs      = $Group.Count
            FileId    = $_.Name
        }
    } | Sort-Object Completed
} else {
    $Result = $MccJobs | Sort-Object Completed | Select-Object Completed, CompletedUtc, Caller, FileName,
        @{ Name = "FileSize (MB)"; Expression = { [math]::Round($_.FileSize / 1MB, 2) } },
        @{ Name = "From MCC (MB)"; Expression = { [math]::Round($_.MccBytes / 1MB, 2) } },
        @{ Name = "From HTTP (MB)"; Expression = { [math]::Round($_.HttpBytes / 1MB, 2) } },
        @{ Name = "From Peers (MB)"; Expression = { [math]::Round($_.PeerBytes / 1MB, 2) } },
        JobId, FileId
}

$Result | Format-Table Completed, Caller, FileName, "FileSize (MB)", "From MCC (MB)", "From HTTP (MB)", "From Peers (MB)" -AutoSize

$TotalMcc = ($MccJobs | Measure-Object MccBytes -Sum).Sum
Write-Host ("Total downloaded from the MCC at {0}: {1} MB" -f $MccIp, [math]::Round($TotalMcc / 1MB, 2))

if ($ExportCsv) {
    $ExportFolder = Split-Path $ExportCsv -Parent
    if (-not (Test-Path $ExportFolder)) { New-Item -Path $ExportFolder -ItemType Directory -Force | Out-Null }
    $Result | Export-Csv -Path $ExportCsv -NoTypeInformation
    Write-Host "Exported to $ExportCsv"
}
