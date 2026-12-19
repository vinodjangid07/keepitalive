<#
.SYNOPSIS
    Registers KeepItAlive to run silently in the background when you log in to Windows.
#>
[CmdletBinding()]
param(
    [string]$TaskName = "KeepItAlive-Supabase",
    [int]$DelaySeconds = 30
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptPath = Join-Path $PSScriptRoot "keepalive.ps1"
if (-not (Test-Path $scriptPath)) {
    Write-Error "Could not find keepalive.ps1 at $scriptPath"
    exit 1
}

$arg = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`""
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $arg -WorkingDirectory $PSScriptRoot

$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$trigger.Delay = "PT${DelaySeconds}S"

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -Hidden `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10)

$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -Principal $principal `
    -Description "Pings free-tier Supabase portfolio projects once per configured interval at logon." `
    -Force | Out-Null

Write-Host "Registered scheduled task '$TaskName'." -ForegroundColor Green
Write-Host "It will run silently in the background ${DelaySeconds}s after you log in."
Write-Host "To remove it later, run: .\remove-startup.ps1"
