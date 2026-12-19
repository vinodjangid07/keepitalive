<#
.SYNOPSIS
    Displays the current keepalive status of all configured Supabase projects.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = "",
    [string]$StatePath  = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($ConfigPath)) { $ConfigPath = Join-Path $scriptDir "projects.json" }
if ([string]::IsNullOrWhiteSpace($StatePath))  { $StatePath  = Join-Path $scriptDir "state.json" }

function Get-PropValue {
    param(
        $Object,
        [string]$Name,
        $Default = $null
    )
    if ($null -eq $Object) { return $Default }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    return $prop.Value
}

function Format-Age {
    param([TimeSpan]$Span)
    if ($Span.TotalSeconds -lt 60) { return "$([int]$Span.TotalSeconds)s ago" }
    if ($Span.TotalMinutes -lt 60) { return "$([int]$Span.TotalMinutes)m ago" }
    if ($Span.TotalHours -lt 48)   { return "$([Math]::Round($Span.TotalHours, 1))h ago" }
    return "$([Math]::Round($Span.TotalDays, 1))d ago"
}

if (-not (Test-Path $ConfigPath)) {
    Write-Host "Config file not found: $ConfigPath" -ForegroundColor Yellow
    Write-Host "Copy projects.example.json to projects.json and add your Supabase projects."
    exit 1
}

$config = Get-Content -Path $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$minIntervalHours = [double](Get-PropValue $config "minIntervalHours" 24)
$maxIntervalHours = [double](Get-PropValue $config "maxIntervalHours" 120)
if ($minIntervalHours -gt $maxIntervalHours) { $minIntervalHours = $maxIntervalHours }
if ($minIntervalHours -lt 1) { $minIntervalHours = 1 }

$stateMap = @{}
if (Test-Path $StatePath) {
    $rawState = Get-Content -Path $StatePath -Raw -Encoding UTF8
    if (-not [string]::IsNullOrWhiteSpace($rawState)) {
        $stateObj = $rawState | ConvertFrom-Json
        foreach ($prop in $stateObj.PSObject.Properties) {
            $stateMap[$prop.Name] = $prop.Value
        }
    }
}

$rawProjects = Get-PropValue $config "projects" @()
if (-not $rawProjects -or $rawProjects.Count -eq 0) {
    Write-Host "No projects configured in $ConfigPath."
    exit 0
}

$nowUtc = (Get-Date).ToUniversalTime()
$rows = @()

foreach ($p in $rawProjects) {
    $name    = [string](Get-PropValue $p "name" "")
    $url     = ([string](Get-PropValue $p "url" "")).Trim()
    $enabled = [bool](Get-PropValue $p "enabled" $true)
    if ([string]::IsNullOrWhiteSpace($name)) { $name = $url }
    $key = $url.TrimEnd("/").ToLowerInvariant()

    if (-not $enabled) {
        $rows += [PSCustomObject]@{
            Project     = $name
            State       = "DISABLED"
            LastSuccess = "-"
            NextDue     = "-"
            LastError   = ""
        }
        continue
    }

    if (-not $stateMap.ContainsKey($key)) {
        $rows += [PSCustomObject]@{
            Project     = $name
            State       = "NEVER"
            LastSuccess = "Never"
            NextDue     = "Now"
            LastError   = ""
        }
        continue
    }

    $entry = $stateMap[$key]
    $rawLastSuccess = Get-PropValue $entry "lastSuccess" ""
    $lastStatus     = [string](Get-PropValue $entry "lastStatus" "")
    $lastError      = [string](Get-PropValue $entry "lastError" "")

    $lastSuccessDisplay = "Never"
    $nextDueDisplay     = "Now"
    $computedState      = if ($lastStatus) { $lastStatus } else { "NEVER" }

    $lsUtc = $null
    if ($rawLastSuccess -is [DateTime]) {
        $lsUtc = $rawLastSuccess.ToUniversalTime()
    } elseif ($rawLastSuccess -is [DateTimeOffset]) {
        $lsUtc = $rawLastSuccess.ToUniversalTime().UtcDateTime
    } elseif (-not [string]::IsNullOrWhiteSpace([string]$rawLastSuccess)) {
        try {
            $lsUtc = [DateTime]::Parse([string]$rawLastSuccess, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        } catch {
            $lastSuccessDisplay = [string]$rawLastSuccess
        }
    }

    if ($null -ne $lsUtc) {
        $age = $nowUtc - $lsUtc
        $lastSuccessDisplay = "{0} ({1})" -f $lsUtc.ToLocalTime().ToString("yyyy-MM-dd HH:mm"), (Format-Age $age)

        $nextDueUtc = $lsUtc.AddHours($minIntervalHours)
        if ($nextDueUtc -le $nowUtc) {
            $nextDueDisplay = "Now"
            if ($computedState -eq "OK") { $computedState = "DUE" }
        } else {
            $until = $nextDueUtc - $nowUtc
            $nextDueDisplay = "in $([Math]::Round($until.TotalHours, 1))h"
        }
    }

    $rows += [PSCustomObject]@{
        Project     = $name
        State       = $computedState
        LastSuccess = $lastSuccessDisplay
        NextDue     = $nextDueDisplay
        LastError   = $lastError
    }
}

Write-Host ""
Write-Host "KeepItAlive Status  (interval: every ${minIntervalHours}h)" -ForegroundColor Cyan
$rows | Format-Table -AutoSize -Wrap

$attention = @($rows | Where-Object { $_.State -in @("PAUSED?", "FAIL", "AUTH_ERROR") })
if ($attention.Count -gt 0) {
    Write-Host "$($attention.Count) project(s) need attention! Check history.log for full details." -ForegroundColor Red
}
