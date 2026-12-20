<#
.SYNOPSIS
    Removes the KeepItAlive Windows Task Scheduler startup task.
#>
[CmdletBinding()]
param(
    [string]$TaskName = "KeepItAlive-Supabase",
    [string]$HourlyTaskName = "KeepItAlive-Supabase-Hourly"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

foreach ($name in @($TaskName, $HourlyTaskName)) {
    $existing = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if ($null -eq $existing) {
        Write-Host "Scheduled task '$name' is not registered." -ForegroundColor Yellow
    } else {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false
        Write-Host "Removed scheduled task '$name'." -ForegroundColor Green
    }
}
