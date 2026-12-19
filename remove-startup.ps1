<#
.SYNOPSIS
    Removes the KeepItAlive Windows Task Scheduler startup task.
#>
[CmdletBinding()]
param(
    [string]$TaskName = "KeepItAlive-Supabase"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($null -eq $existing) {
    Write-Host "Scheduled task '$TaskName' is not registered." -ForegroundColor Yellow
    exit 0
}

Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
Write-Host "Removed scheduled task '$TaskName'." -ForegroundColor Green
