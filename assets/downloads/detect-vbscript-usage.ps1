<#
.TITLE
    VBScript Usage Detection

.SYNOPSIS
    Detects whether a Windows device still uses VBScript by reading the VBScriptDeprecationAlert events (ID 4096).

.DESCRIPTION
    Reads warning events with ID 4096 from the provider VBScriptDeprecationAlert in the
    Application log for the last days (default 30) and summarizes which host processes
    loaded VBScript. Returns exit code 1 if usage was found, so the device shows up as
    "with issues" in Intune Remediations and the summary appears in the pre-remediation
    detection output column. Also reports the state of the VBSCRIPT Feature on Demand.

.TAGS
    Remediation,Detection

.PLATFORM
    Windows

.PERMISSIONS
    DeviceManagementConfiguration.Read.All

.AUTHOR
    AI Generated (IntuneAutomation.com)

.VERSION
    1.0

.CHANGELOG
    1.0 - Initial release

.LASTUPDATE
    2026-12-21

.EXAMPLE
    .\detect-vbscript-usage.ps1
    Returns exit 1 and a short summary if VBScript was used in the last 30 days.

.NOTES
    - Runs in SYSTEM context via Intune Remediations (64-bit PowerShell). Detection only, no remediation script needed.
    - The event is logged from Windows client versions released in 2024 or later (Windows 11 24H2 and newer).
    - Windows suppresses repeated events for the same user and host for 10 minutes; long-running hosts may log only once.
    - No events does not prove that there is no dependency (Microsoft FAQ, 2026-12-11). Scheduled or rare jobs may not have run yet.
    - The Application log may roll over before the lookback period ends; increase the log size if needed.
    - Intune shows at most 2048 characters of output, so the summary is shortened.
    - .PERMISSIONS lists the Graph scope an admin needs to read the results in Intune; the script itself makes no Graph calls.
#>

$ErrorActionPreference = "Stop"
$LookbackDays = 30
$MaxOutputLength = 2000

function Get-EventDataValue {
    param(
        [System.Diagnostics.Eventing.Reader.EventRecord]$EventRecord,
        [string]$Name
    )
    try {
        $xml = [xml]$EventRecord.ToXml()
        $node = $xml.Event.EventData.Data | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
        if ($node) { return [string]$node.'#text' }
    }
    catch {
        # Fall back to message parsing below
    }
    if ($EventRecord.Message -match "$Name\s*[:=]\s*(.+)") { return $Matches[1].Trim() }
    return $null
}

try {
    # ===== FEATURE ON DEMAND STATE =====
    $fodState = "unknown"
    try {
        $capability = Get-WindowsCapability -Online -Name "VBSCRIPT*" -ErrorAction Stop | Select-Object -First 1
        if ($capability) { $fodState = [string]$capability.State }
        else { $fodState = "not present (pre-24H2)" }
    }
    catch {
        $fodState = "unknown"
    }

    # ===== READ EVENTS =====
    $filter = @{
        LogName      = "Application"
        ProviderName = "VBScriptDeprecationAlert"
        Id           = 4096
        StartTime    = (Get-Date).AddDays(-$LookbackDays)
    }

    # Get-WinEvent throws when nothing matches or the provider is missing (pre-24H2); both mean no usage logged
    $events = @(Get-WinEvent -FilterHashtable $filter -ErrorAction SilentlyContinue)

    if ($events.Count -eq 0) {
        Write-Output "No VBScript usage in the last $LookbackDays days. FOD: $fodState"
        exit 0
    }

    # ===== SUMMARIZE =====
    $summary = $events | ForEach-Object {
        $process = Get-EventDataValue -EventRecord $_ -Name "ProcessName"
        if (-not $process) { $process = "unknown" }
        [PSCustomObject]@{
            Process = Split-Path -Path $process -Leaf
            Time    = $_.TimeCreated
        }
    } | Group-Object -Property Process | Sort-Object -Property Count -Descending | ForEach-Object {
        $last = ($_.Group | Sort-Object -Property Time -Descending | Select-Object -First 1).Time
        "$($_.Name) x$($_.Count) (last $($last.ToString('yyyy-MM-dd')))"
    }

    $output = "VBScript used: $($events.Count) events in $LookbackDays days. FOD: $fodState. Hosts: $($summary -join '; ')"

    # Command line of the most recent event helps to find the actual .vbs file
    $latestTree = Get-EventDataValue -EventRecord $events[0] -Name "ProcessTreeEnhanced"
    if ($latestTree) {
        $output += " | Latest: $($latestTree -replace '\s+', ' ')"
    }

    if ($output.Length -gt $MaxOutputLength) {
        $output = $output.Substring(0, $MaxOutputLength) + "..."
    }

    Write-Output $output
    exit 1
}
catch {
    Write-Output "Detection error: $($_.Exception.Message)"
    exit 2
}
