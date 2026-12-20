<#
.SYNOPSIS
    Registers KeepItAlive to run silently in the background when you log in to Windows,
    with an optional hourly background check so pings happen automatically once the
    cooldown expires even if you don't restart your PC.
.DESCRIPTION
    Reads schedule settings from projects.json:
      - schedule.hourlyCheckEnabled  (default: true)
      - schedule.hourlyIntervalHours (default: 1)
    You can also override via -DisableHourly or -IntervalHours.
    Re-run this script after changing schedule settings in projects.json.
#>
[CmdletBinding()]
param(
    [string]$TaskName = "KeepItAlive-Supabase",
    [string]$HourlyTaskName = "KeepItAlive-Supabase-Hourly",
    [int]$DelaySeconds = 30,
    [switch]$DisableHourly,
    [int]$IntervalHours = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$scriptPath = Join-Path $scriptDir "keepalive.ps1"
if (-not (Test-Path $scriptPath)) {
    Write-Error "Could not find keepalive.ps1 at $scriptPath"
    exit 1
}

# Read optional schedule config from projects.json
$hourlyEnabled = $true
$hourlyInterval = 1
$configPath = Join-Path $scriptDir "projects.json"
if (Test-Path $configPath) {
    try {
        $cfg = Get-Content -Path $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $schedProp = $cfg.PSObject.Properties["schedule"]
        if ($null -ne $schedProp -and $null -ne $schedProp.Value) {
            $sched = $schedProp.Value
            $enProp = $sched.PSObject.Properties["hourlyCheckEnabled"]
            if ($null -ne $enProp -and $null -ne $enProp.Value) {
                $hourlyEnabled = [bool]$enProp.Value
            }
            $intProp = $sched.PSObject.Properties["hourlyIntervalHours"]
            if ($null -ne $intProp -and $null -ne $intProp.Value) {
                $hourlyInterval = [int]$intProp.Value
            }
        }
    } catch {
        Write-Warning "Could not read schedule settings from projects.json; using defaults."
    }
}

if ($DisableHourly) { $hourlyEnabled = $false }
if ($IntervalHours -ge 1) { $hourlyInterval = $IntervalHours }
if ($hourlyInterval -lt 1) { $hourlyInterval = 1 }

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -Hidden `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10)

$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited

# 1. Logon task (shows at most one "Skipped" toast per day even across multiple restarts)
# Use conhost.exe --headless so Windows never flashes a console/Terminal window at launch.
$logonArg = "--headless powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`" -FromLogon"
$logonAction = New-ScheduledTaskAction -Execute "conhost.exe" -Argument $logonArg -WorkingDirectory $scriptDir
$logonTrigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$logonTrigger.Delay = "PT${DelaySeconds}S"

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $logonAction `
    -Trigger $logonTrigger `
    -Settings $settings `
    -Principal $principal `
    -Description "Pings free-tier Supabase portfolio projects at logon (max once per cooldown interval)." `
    -Force | Out-Null

Write-Host "Registered logon task '$TaskName' (runs ${DelaySeconds}s after login)." -ForegroundColor Green

# 2. Optional repeating hourly check (completely silent on skip; pings & notifies once due)
if ($hourlyEnabled) {
    $hourlyArg = "--headless powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`" -QuietSkip"
    $hourlyAction = New-ScheduledTaskAction -Execute "conhost.exe" -Argument $hourlyArg -WorkingDirectory $scriptDir
    $hourlyTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) `
        -RepetitionInterval (New-TimeSpan -Hours $hourlyInterval) `
        -RepetitionDuration (New-TimeSpan -Days 3650)

    Register-ScheduledTask `
        -TaskName $HourlyTaskName `
        -Action $hourlyAction `
        -Trigger $hourlyTrigger `
        -Settings $settings `
        -Principal $principal `
        -Description "Checks every ${hourlyInterval}h if any Supabase project cooldown has expired (silent when skipped)." `
        -Force | Out-Null

    Write-Host "Registered hourly check task '$HourlyTaskName' (every ${hourlyInterval}h, silent on skip)." -ForegroundColor Green
} else {
    $existingHourly = Get-ScheduledTask -TaskName $HourlyTaskName -ErrorAction SilentlyContinue
    if ($null -ne $existingHourly) {
        Unregister-ScheduledTask -TaskName $HourlyTaskName -Confirm:$false
        Write-Host "Removed hourly check task '$HourlyTaskName' (disabled)." -ForegroundColor Yellow
    } else {
        Write-Host "Hourly check is disabled (logon-only mode)." -ForegroundColor Yellow
    }
}

Write-Host "To remove all tasks later, run: .\remove-startup.ps1"
