<#
    Intune Remediations DETECTION script for Check-NemesIIS.ps1 (detection-only package).

    Credit: the NemesIIS check itself (Check-NemesIIS.ps1, including the fixed-build
    table and verdict logic) is the work of offseq:
    https://github.com/offseq/nemesiis-check
    This wrapper only runs that script and reshapes its output for Intune.

    USE AT YOUR OWN RISK. Provided as-is with no warranty or support (see LICENSE below).
    Test on non-production machines first. The checks are intended to be read-only,
    but you are responsible for reviewing the code, validating the results, and any
    effect running it has in your environment. Verdicts rely on the fixed-build table
    in Check-NemesIIS.ps1, which is not verified here against Microsoft's advisories.
    Endpoint security tools may flag it (SYSTEM running a temp script with
    -ExecutionPolicy Bypass and reading w3wp modules), so tell your security team first.

    Setup: paste the full, unmodified contents of Check-NemesIIS.ps1 between the
    @' and '@ markers below. Single-quoted here-string, so nothing is expanded.
    The only thing that would break it is a line starting with '@ inside the
    original, so check for that after pasting.

    Behaviour
      - Runs the check in a child 64-bit powershell.exe, so the original's `exit`
        can't end this script before it reports.
      - Writes ONE line of compressed JSON to STDOUT, kept under Intune's 2,048-char limit.
      - exit 0 when PATCHED / NOT_AFFECTED_PLATFORM, exit 1 for everything else,
        so pending-restart, no-fix and unknown results also show as "With issues".

    Output schema (always the same keys, so a parser can rely on them)
      Schema        "nemesiis-intune/1"
      Verdict       PATCHED | NOT_AFFECTED_PLATFORM | VULNERABLE_UNPATCHED |
                    NO_FIX_AVAILABLE_REVIEW | UNKNOWN | PATCHED_PENDING_RESTART | SCRIPT_ERROR
      Compliant     true when Verdict is PATCHED or NOT_AFFECTED_PLATFORM
      Exposed       false when the platform isn't affected (BelowFix is then informational)
      ExitCode      the original script's exit code (null on SCRIPT_ERROR)
      Host, OS, IISVersion, AspNetInUse, RebootPending, Elevated, CheckedUtc (ISO 8601)
      FixKBs        array of installed fix KBs
      BelowFix      array of { Version, FixedIn, Copies } for System.Web.dll builds below the fix
      Truncated     true if BelowFix/FixKBs had to be dropped to fit 2,048 chars
      Error         message on SCRIPT_ERROR, otherwise null

    Package settings: Run as logged-on user = No, Signature check = No (or sign it),
    Run in 64-bit PowerShell = Yes (64-bit is also handled below if left at No).

    LICENSE
    This wrapper:        Copyright (c) 2026 <YOUR NAME>
    Check-NemesIIS.ps1:  Copyright (c) 2026 OffSeq
                         https://github.com/offseq/nemesiis-check
    Both are released under the MIT License, reproduced here because a copy of
    Check-NemesIIS.ps1 is included in this file:

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
#>

# Embedded copy of Check-NemesIIS.ps1 (unmodified). Fixed-build data is only as current as this copy.
#   Source commit: bffb494ed23cdb03e9acdf19071d47d9f28be6c2    Copied: 2026-12-09
#   Permalink: https://github.com/offseq/nemesiis-check/blob/bffb494ed23cdb03e9acdf19071d47d9f28be6c2/Check-NemesIIS.ps1
#   Check for a newer version at https://github.com/offseq/nemesiis-check/commits/main/Check-NemesIIS.ps1
$CheckScript = @'
<#
  Host-side NemesIIS (CVE-2026-142748) check. Read-only; run elevated on the IIS host; Windows PowerShell 4.0+ or PowerShell 7.
  Fixed builds per MSRC affectedProduct API / CVRF (2026-12-08 release). Prints one JSON object; list fields are always arrays.
  Verdict (exit code):
    PATCHED (0)                  every System.Web.dll at or above its fixed build, no older copy loaded in a w3wp
    NOT_AFFECTED_PLATFORM (0)    no IIS, or IIS without ASP.NET (no InetStp component and no handler mapping)
    VULNERABLE_UNPATCHED (1)     a System.Web.dll below its fixed build
    NO_FIX_AVAILABLE_REVIEW (2)  no MSRC fix for this OS build / .NET line (2012 R2, out-of-support or unknown builds)
    UNKNOWN (3)                  required data unreadable (not elevated, no System.Web.dll, w3wp modules unreadable)
    PATCHED_PENDING_RESTART (4)  patched on disk; reboot pending or a w3wp still has an older System.Web loaded
  Unreadable data: SitesError set, AspNetHandlers/AspNetInUse null, W3SVC or LoadedSystemWeb.Version UNREADABLE, InstalledFixKBs QUERY_FAILED.
  Fleet (remote exit code is lost; unreachable hosts produce no row):
    Invoke-Command -ComputerName (Get-Content hosts.txt) -FilePath .\Check-NemesIIS.ps1 | ConvertFrom-Json |
        Select-Object Host, Verdict, OS, InstalledFixKBs | Export-Csv nemesiis.csv -NoTypeInformation
#>
# 32-bit hosts (e.g. RMM agents) see redirected HKLM\SOFTWARE keys: rerun as 64-bit.
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess -and $PSCommandPath) {
    & "$env:WINDIR\sysnative\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath
    exit $LASTEXITCODE
}
function Get-FixedBuild([version]$v, [int]$osBuild) {
    # MSRC rows per OS build: .NET 3.5 (CLR2), 4.6.2-4.7.2, 4.8, 4.8.1. No row means no fix (2012 R2, out-of-support or unknown builds).
    $row = switch ($osBuild) {
        14393 { '2.0.50727.8990', '4.7.4152.0', '4.8.4813.0', '' }
        17763 { '2.0.50727.9077', '4.7.4152.0', '4.8.4813.0', '' }
        { $_ -in 19044, 19045, 20348 } { '2.0.50727.9192', '', '4.8.4813.0', '4.8.9366.0' }
        { $_ -in 22631, 26100, 26200, 28000 } { '2.0.50727.9192', '', '', '4.8.9366.0' }
        26300 { '2.0.50727.9192', '', '', '4.8.10011.0' }
    }
    # 4.8 file builds: 4.8 below 9000, 4.8.1 from 9000; 10000+ is the 26H2 servicing line of 4.8.1.
    $i = if ($v.Major -eq 2) { 0 } elseif ($v.Major -eq 4 -and $v.Minor -in 6, 7) { 1 } elseif ($v.Major -eq 4 -and $v.Minor -eq 8) {
        if ($v.Build -lt 9000) { 2 } elseif ($v.Build -lt 10000 -or $osBuild -eq 26300) { 3 } }
    if ($row -and $null -ne $i -and $row[$i]) { $row[$i] } else { $null }
}
function Get-FileVersion($vi) { [version]"$($vi.FileMajorPart).$($vi.FileMinorPart).$($vi.FileBuildPart).$($vi.FilePrivatePart)" }

$nt     = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
$build  = [int]$nt.CurrentBuildNumber
# Caption only: Win32_OperatingSystem is denied to non-admin network logons.
$os     = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
$fixKbs = 'KB5134786', 'KB5137282', 'KB5137284', 'KB5137285', 'KB5137286', 'KB5137287', 'KB5137288',
          'KB5137289', 'KB5137290', 'KB5137295', 'KB5137297', 'KB5137299', 'KB5138063'

$dlls = foreach ($f in Get-ChildItem "$env:WINDIR\Microsoft.NET\Framework*\v*\System.Web.dll",
        "$env:WINDIR\Microsoft.NET\assembly\GAC_*\System.Web\*\System.Web.dll",
        "$env:WINDIR\assembly\GAC_*\System.Web\*\System.Web.dll" -ErrorAction SilentlyContinue) {
    $v   = Get-FileVersion $f.VersionInfo
    $min = Get-FixedBuild $v $build
    [pscustomobject]@{ Path = $f.FullName; Version = "$v"; FixedIn = $min
        Status = if (-not $min) { 'NO_MSRC_FIX' } elseif ($v -ge [version]$min) { 'PATCHED' } else { 'VULNERABLE' } }
}

# Service key, not Get-Service: the SCM hides services from non-admin network logons.
$w3svc = Test-Path 'HKLM:\SYSTEM\CurrentControlSet\Services\W3SVC'
$svc   = Get-Service W3SVC -ErrorAction SilentlyContinue
$iis   = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\InetStp' -ErrorAction SilentlyContinue
$comp  = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\InetStp\Components' -ErrorAction SilentlyContinue
# Registry instead of Get-WindowsFeature: same on client and server SKUs, no module needed.
$aspnet = @('ASPNET45', 'ASPNET', 'NetFxExtensibility45', 'NetFxExtensibility' | Where-Object { $comp.$_ -eq 1 })

$sites = @(); $sitesError = $null; $handlers = $null
if ($w3svc) {
    try {
        Add-Type -Path "$env:WINDIR\System32\inetsrv\Microsoft.Web.Administration.dll"
        $sm = New-Object Microsoft.Web.Administration.ServerManager
        # Throws if applicationHost.config is unreadable; ServerManager.Sites would just be empty.
        $hs = $sm.GetApplicationHostConfiguration().GetSection('system.webServer/handlers').GetCollection()
        # Catches aspnet_regiis registrations that leave no InetStp\Components entry.
        $handlers = @($hs | Where-Object { $_['type'] -like 'System.Web.UI.PageHandlerFactory*' -or $_['scriptProcessor'] -like '*aspnet_isapi.dll' }).Count
        $sites = @(foreach ($s in $sm.Sites) {
            $apps = @(foreach ($a in $s.Applications) {
                $pool = $sm.ApplicationPools[$a.ApplicationPoolName]
                $clr  = if ($pool) { $pool.ManagedRuntimeVersion } else { 'MISSING_POOL' }
                $bits = if ($pool.Enable32BitAppOnWin64 -or -not [Environment]::Is64BitOperatingSystem) { 32 } else { 64 }
                $gac  = if ($clr -eq 'v2.0') { "$env:WINDIR\assembly\GAC_$bits\" } else { "$env:WINDIR\Microsoft.NET\assembly\GAC_$bits\" }
                $sw   = ($dlls | Where-Object { $_.Path.StartsWith($gac, 'OrdinalIgnoreCase') }).Status -join ','
                $path = [Environment]::ExpandEnvironmentVariables("$($a.VirtualDirectories['/'].PhysicalPath)")
                $tf   = try { $sm.GetWebConfiguration($s.Name, $a.Path).GetSection('system.web/httpRuntime')['targetFramework'] } catch { 'CONFIG_ERROR' }
                $pre  = try { ([xml](Get-Content -LiteralPath (Join-Path $path 'PrecompiledApp.config') -Raw -ErrorAction Stop)).precompiledApp.updatable } catch { $null }
                [pscustomobject]@{ Path = $a.Path; PhysicalPath = $path; AppPool = $a.ApplicationPoolName
                    Clr = $clr; Bitness = $bits; Pipeline = "$($pool.ManagedPipelineMode)"
                    SystemWebStatus = if ($clr -notmatch '^v[24]') { $null } elseif ($sw) { $sw } else { 'DLL_NOT_FOUND' }
                    # Akamai: targetFramework >= 4.6.2 disables the legacy path handling (defence in depth, not a fix)
                    HttpRuntimeTargetFramework = $tf; PrecompiledUpdatable = $pre }
            })
            $state = try { "$($s.State)" } catch { 'Unknown' }
            [pscustomobject]@{ Name = $s.Name; State = $state; Applications = $apps
                Bindings = ($s.Bindings | ForEach-Object { "$($_.Protocol)/$($_.BindingInformation)" }) -join ';' }
        })
    } catch { $sitesError = $_.Exception.Message }
}

$reboot = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
          (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
$kbs = try { @(Get-HotFix -ErrorAction Stop | Where-Object HotFixID -in $fixKbs | ForEach-Object HotFixID) } catch { @('QUERY_FAILED') }
# Old System.Web stays mapped in running workers until recycle.
$loaded = @(Get-Process w3wp -ErrorAction SilentlyContinue | ForEach-Object {
    $p = $_
    try {
        $files = @($p.Modules | ForEach-Object FileName)
        # Windows PowerShell lists only modules of its own bitness: ask one matching the worker.
        if ([Environment]::Is64BitOperatingSystem -and ($p.Path -like '*\SysWOW64\*') -eq [Environment]::Is64BitProcess -and -not ($files -match '\\System\.Web(\.ni)?\.dll$')) {
            $files = @(& "$env:WINDIR\$(if ([Environment]::Is64BitProcess) { 'SysWOW64' } else { 'sysnative' })\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "(Get-Process -Id $($p.Id) -ErrorAction Stop).Modules.FileName")
        }
        # Without access the module list is empty rather than an error.
        if (-not $files) { throw }
        $files -match '\\System\.Web(\.ni)?\.dll$' | ForEach-Object { [pscustomobject]@{ Pid = $p.Id; Path = $_; Version = "$(Get-FileVersion (Get-Item -LiteralPath $_).VersionInfo)" } }
    } catch { [pscustomobject]@{ Pid = $p.Id; Path = $null; Version = 'UNREADABLE' } }
})
$stale = @($loaded | Where-Object { $_.Version -ne 'UNREADABLE' -and [version]$_.Version -lt ((Get-FixedBuild ([version]$_.Version) $build) -as [version]) }).Count -gt 0
$inUse = if ($sitesError) { $null } else { @($sites | Where-Object State -eq 'Started' | ForEach-Object Applications | Where-Object Clr -match '^v[24]').Count -gt 0 }

$verdict = if (-not $w3svc) { 'NOT_AFFECTED_PLATFORM' }
    elseif (-not $build) { 'UNKNOWN' }
    elseif (-not $aspnet -and -not $handlers) { if ($comp -and $null -ne $handlers) { 'NOT_AFFECTED_PLATFORM' } else { 'UNKNOWN' } }
    elseif (-not $dlls) { 'UNKNOWN' }
    elseif ($dlls.Status -contains 'VULNERABLE') { 'VULNERABLE_UNPATCHED' }
    elseif ($dlls.Status -contains 'NO_MSRC_FIX') { 'NO_FIX_AVAILABLE_REVIEW' }
    elseif ($reboot -or $stale) { 'PATCHED_PENDING_RESTART' }
    elseif ($loaded.Version -contains 'UNREADABLE') { 'UNKNOWN' }
    else { 'PATCHED' }

[pscustomobject]@{
    TimestampUtc     = (Get-Date).ToUniversalTime().ToString('o')
    Host             = $env:COMPUTERNAME
    OS               = "$(if ($os) { $os.Caption } else { $nt.ProductName }) build $build.$($nt.UBR)"
    PSVersion        = "$($PSVersionTable.PSVersion)"
    Elevated         = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    IISVersion       = if ($iis) { "$($iis.MajorVersion).$($iis.MinorVersion)" } else { $null }
    W3SVC            = if (-not $w3svc) { $null } elseif ($svc) { "$($svc.Status)" } else { 'UNREADABLE' }
    AspNetComponents = $aspnet -join ','
    AspNetHandlers   = $handlers
    AspNetInUse      = $inUse
    LoadedSystemWeb  = $loaded
    SystemWeb        = @($dlls)
    RebootPending    = $reboot
    InstalledFixKBs  = $kbs -join ','
    Sites            = $sites
    SitesError       = $sitesError
    Verdict          = $verdict
} | ConvertTo-Json -Depth 5
exit [int]@{ VULNERABLE_UNPATCHED = 1; NO_FIX_AVAILABLE_REVIEW = 2; UNKNOWN = 3; PATCHED_PENDING_RESTART = 4 }[$verdict]
'@

$MaxLen = 2000   # headroom under Intune's 2,048

function Out-Result {
    param([System.Collections.Specialized.OrderedDictionary]$Data)
    $json = [pscustomobject]$Data | ConvertTo-Json -Compress -Depth 4
    if ($json.Length -gt $MaxLen) {
        $Data.BelowFix  = @()
        $Data.FixKBs    = @()
        $Data.Truncated = $true
        $json = [pscustomobject]$Data | ConvertTo-Json -Compress -Depth 4
    }
    Write-Output $json
}

$result = [ordered]@{
    Schema        = 'nemesiis-intune/1'
    Verdict       = 'SCRIPT_ERROR'
    Compliant     = $false
    Exposed       = $null
    ExitCode      = $null
    Host          = $env:COMPUTERNAME
    OS            = $null
    IISVersion    = $null
    AspNetInUse   = $null
    RebootPending = $null
    Elevated      = $null
    CheckedUtc    = $null
    FixKBs        = @()
    BelowFix      = @()
    Truncated     = $false
    Error         = $null
}

$code = $null
$tmp = Join-Path $env:TEMP ("NemesIIS_{0}.ps1" -f [guid]::NewGuid())
try {
    if ($CheckScript.Trim() -like '### >>> PASTE*') { throw 'Check-NemesIIS.ps1 has not been pasted into this script.' }
    Set-Content -LiteralPath $tmp -Value $CheckScript -Encoding UTF8

    $base = if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) { 'Sysnative' } else { 'System32' }
    $ps   = Join-Path $env:SystemRoot "$base\WindowsPowerShell\v1.0\powershell.exe"

    # Keep stderr so a silent failure is reported with its reason instead of as a blank result
    $all    = & $ps -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $tmp 2>&1
    $code   = $LASTEXITCODE
    $stdout = @($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n"
    $stderr = @($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { $_.ToString() }) -join ' '
    if (-not $stdout.Trim()) { throw ("Check script produced no output (exit $code). $stderr").Trim() }
    $r = $stdout | ConvertFrom-Json -ErrorAction Stop
    if (-not $r.Verdict) { throw "Check script output had no Verdict (exit $code)." }

    # Windows PowerShell 5.1 may turn the timestamp into a DateTime, which it would re-serialise as \/Date()\/
    $ts = if ($r.TimestampUtc -is [datetime]) { $r.TimestampUtc.ToUniversalTime().ToString('o') } else { [string]$r.TimestampUtc }

    $result.Verdict       = [string]$r.Verdict
    $result.Compliant     = $r.Verdict -in 'PATCHED', 'NOT_AFFECTED_PLATFORM'
    $result.Exposed       = $r.Verdict -ne 'NOT_AFFECTED_PLATFORM'
    $result.ExitCode      = $code
    $result.Host          = if ($r.Host) { [string]$r.Host } else { $env:COMPUTERNAME }
    $result.OS            = $r.OS
    $result.IISVersion    = $r.IISVersion
    $result.AspNetInUse   = $r.AspNetInUse
    $result.RebootPending = $r.RebootPending
    $result.Elevated      = $r.Elevated
    $result.CheckedUtc    = $ts
    $result.FixKBs        = @($r.InstalledFixKBs | Where-Object { $_ } | ForEach-Object { [string]$_ })
    # The same build sits in Framework/Framework64/GAC_32/GAC_64, so group to one entry per build
    $result.BelowFix      = @($r.SystemWeb | Where-Object { $_.Status -ne 'PATCHED' } |
        Group-Object Version, FixedIn | ForEach-Object {
            [ordered]@{ Version = [string]$_.Group[0].Version; FixedIn = [string]$_.Group[0].FixedIn; Copies = $_.Count }
        })
}
catch {
    $result.ExitCode = $code
    $msg = $_.Exception.Message
    $result.Error = if ($msg.Length -gt 500) { $msg.Substring(0, 500) } else { $msg }
}
finally {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
}

Out-Result $result
if ($result.Compliant) { exit 0 } else { exit 1 }
