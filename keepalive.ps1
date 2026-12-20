<#
.SYNOPSIS
    Keeps free-tier Supabase portfolio projects alive with minimal background pings.
.DESCRIPTION
    Reads projects from projects.json (gitignored), checks state.json (gitignored)
    to avoid pinging more often than minIntervalHours, waits for internet readiness
    at startup, pings each due project independently, records history in history.log,
    and sends configurable Windows toast notifications (success, skipped, failure).
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = "",
    [string]$StatePath  = "",
    [string]$LogPath    = "",
    [switch]$Force,
    [switch]$DryRun,
    [switch]$Status,
    [switch]$NoToast,
    [switch]$FromLogon,
    [switch]$QuietSkip
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($ConfigPath)) { $ConfigPath = Join-Path $scriptDir "projects.json" }
if ([string]::IsNullOrWhiteSpace($StatePath))  { $StatePath  = Join-Path $scriptDir "state.json" }
if ([string]::IsNullOrWhiteSpace($LogPath))    { $LogPath    = Join-Path $scriptDir "history.log" }

# Ensure TLS 1.2 is enabled (required on Windows PowerShell 5.1)
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { }

if ($Status) {
    $statusScript = Join-Path $scriptDir "status.ps1"
    if (Test-Path $statusScript) {
        & $statusScript -ConfigPath $ConfigPath -StatePath $StatePath
        $exitCode = if (Test-Path Variable:LASTEXITCODE) { $LASTEXITCODE } else { 0 }
        exit $exitCode
    }
}

function Write-HistoryLog {
    param(
        [string]$ProjectName,
        [string]$Result,
        [string]$Detail
    )
    $timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $safeDetail = ($Detail -replace "\r?\n", " ").Trim()
    $line = "$timestamp | $Result | $ProjectName | $safeDetail"
    Add-Content -Path $LogPath -Value $line -Encoding UTF8
    Write-Host $line
}

function Read-JsonFile {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return $null }
    $raw = Get-Content -Path $Path -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return ($raw | ConvertFrom-Json)
}

function Save-State {
    param(
        [hashtable]$StateMap,
        [string]$Path
    )
    $tmpPath = "$Path.tmp"
    $json = $StateMap | ConvertTo-Json -Depth 5
    Set-Content -Path $tmpPath -Value $json -Encoding UTF8
    Move-Item -Path $tmpPath -Destination $Path -Force
}

function Convert-ToIsoUtcString {
    param($Value)
    if ($null -eq $Value) { return "" }
    if ($Value -is [DateTime]) {
        return $Value.ToUniversalTime().ToString("o")
    }
    if ($Value -is [DateTimeOffset]) {
        return $Value.ToUniversalTime().ToString("o")
    }
    return [string]$Value
}

function Get-StateMap {
    param([string]$Path)
    $map = @{}
    $obj = Read-JsonFile -Path $Path
    if ($null -eq $obj) { return $map }
    foreach ($prop in $obj.PSObject.Properties) {
        $entry = $prop.Value
        if ($prop.Name -eq "_meta") {
            $map["_meta"] = @{
                lastSkippedToastDate = [string](Get-PropValue $entry "lastSkippedToastDate" "")
            }
            continue
        }
        $map[$prop.Name] = @{
            name        = [string](Get-PropValue $entry "name" "")
            lastSuccess = Convert-ToIsoUtcString (Get-PropValue $entry "lastSuccess" "")
            lastAttempt = Convert-ToIsoUtcString (Get-PropValue $entry "lastAttempt" "")
            lastStatus  = [string](Get-PropValue $entry "lastStatus" "")
            lastError   = [string](Get-PropValue $entry "lastError" "")
        }
    }
    return $map
}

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

function Show-FailureToast {
    param(
        [string]$Title,
        [string]$Message
    )
    # Windows 11 silently drops toasts with an unregistered AppUserModelID.
    # Using the built-in Windows PowerShell AUMID ensures reliable delivery in Notification Center.
    $appId = "{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe"
    try {
        if ($PSVersionTable.PSVersion.Major -ge 6) {
            # WinRT toast APIs are easiest via built-in Windows PowerShell 5.1
            $escapedTitle = [System.Security.SecurityElement]::Escape($Title)
            $escapedMsg   = [System.Security.SecurityElement]::Escape($Message)
            $ps5Cmd = @"
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
`$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
`$xml.LoadXml('<toast><visual><binding template="ToastGeneric"><text>$escapedTitle</text><text>$escapedMsg</text></binding></visual></toast>')
`$toast = New-Object Windows.UI.Notifications.ToastNotification `$xml
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('$appId').Show(`$toast)
"@
            $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($ps5Cmd))
            Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -WindowStyle Hidden -EncodedCommand $encoded" -WindowStyle Hidden | Out-Null
        } else {
            [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
            [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
            $escapedTitle = [System.Security.SecurityElement]::Escape($Title)
            $escapedMsg   = [System.Security.SecurityElement]::Escape($Message)
            $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
            $xml.LoadXml("<toast><visual><binding template=`"ToastGeneric`"><text>$escapedTitle</text><text>$escapedMsg</text></binding></visual></toast>")
            $toast = New-Object Windows.UI.Notifications.ToastNotification $xml
            [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show($toast)
        }
    } catch {
        Write-Warning "Could not display toast notification: $($_.Exception.Message)"
    }
}

function Wait-ForNetwork {
    param(
        [string]$TestHost,
        [int]$MaxWaitSeconds
    )
    $deadline = (Get-Date).AddSeconds($MaxWaitSeconds)
    $attempt = 0
    while ($true) {
        $attempt++
        try {
            $null = [System.Net.Dns]::GetHostAddresses($TestHost)
            return $true
        } catch {
            # Also check general connectivity via supabase.co in case the project host itself is paused
            try {
                $null = [System.Net.Dns]::GetHostAddresses("supabase.co")
                return $true
            } catch { }
        }

        if ((Get-Date) -ge $deadline) {
            return $false
        }

        $delay = [Math]::Min(5 * $attempt, 15)
        $remaining = [int][Math]::Max(1, ($deadline - (Get-Date)).TotalSeconds)
        $sleepSec = [Math]::Min($delay, $remaining)
        Write-Host "Network not ready yet. Retrying in ${sleepSec}s..."
        Start-Sleep -Seconds $sleepSec
    }
}

function Invoke-ProjectPing {
    param(
        [hashtable]$Project,
        [int]$TimeoutSeconds
    )
    $baseUrl = $Project.url.TrimEnd("/")
    if (-not [string]::IsNullOrWhiteSpace($Project.pingPath)) {
        $path = $Project.pingPath.Trim()
        if (-not $path.StartsWith("/")) { $path = "/$path" }
        $uri = "$baseUrl$path"
    } elseif (-not [string]::IsNullOrWhiteSpace($Project.table)) {
        $encodedTable = [Uri]::EscapeDataString($Project.table.Trim())
        $uri = "$baseUrl/rest/v1/${encodedTable}?select=*&limit=1"
    } else {
        $uri = "$baseUrl/rest/v1/"
    }

    $headers = @{
        "apikey" = $Project.anonKey
        "Accept" = "application/json"
    }
    # Only send Bearer header for legacy JWT anon keys; newer sb_publishable_ keys authenticate via apikey header
    if ($Project.anonKey -like "eyJ*") {
        $headers["Authorization"] = "Bearer $($Project.anonKey)"
    }

    try {
        $response = Invoke-WebRequest -Uri $uri -Method GET -Headers $headers -TimeoutSec $TimeoutSeconds -UseBasicParsing -ErrorAction Stop
        $code = [int]$response.StatusCode
        return @{
            Success = $true
            Status  = "OK"
            Code    = $code
            Detail  = "HTTP $code ($uri)"
        }
    } catch {
        $ex = $_.Exception
        $statusCode = $null
        if ($ex.PSObject.Properties["Response"] -and $null -ne $ex.Response) {
            try {
                $statusCode = [int]$ex.Response.StatusCode
            } catch { }
        }

        $msg = $ex.Message
        $statusLabel = "FAIL"

        if ($null -ne $statusCode) {
            if ($statusCode -in @(401, 403)) {
                $statusLabel = "AUTH_ERROR"
                $msg = "HTTP $statusCode (check anonKey or table RLS permissions)"
            } elseif ($statusCode -in @(502, 503, 504, 520, 521, 522, 523, 524, 530)) {
                $statusLabel = "PAUSED?"
                $msg = "HTTP $statusCode (project may be paused or unavailable)"
            } else {
                $statusLabel = "FAIL"
                $msg = "HTTP $statusCode ($msg)"
            }
        } elseif ($msg -match "name could not be resolved|No such host|NameResolutionFailure") {
            $statusLabel = "PAUSED?"
            $msg = "DNS resolution failed (project may be paused or deleted): $msg"
        } elseif ($msg -match "timed out|timeout|OperationCanceled") {
            $statusLabel = "PAUSED?"
            $msg = "Request timed out after ${TimeoutSeconds}s (project may be paused or unreachable)"
        }

        return @{
            Success = $false
            Status  = $statusLabel
            Code    = $statusCode
            Detail  = $msg
        }
    }
}

# --- Main ---

if (-not (Test-Path $ConfigPath)) {
    $msg = "Config file not found at '$ConfigPath'. Copy projects.example.json to projects.json and add your projects."
    Write-Host $msg -ForegroundColor Yellow
    if (-not $NoToast -and -not $DryRun) {
        Show-FailureToast -Title "KeepItAlive setup needed" -Message "Missing projects.json. Copy projects.example.json to projects.json."
    }
    exit 1
}

$config = Read-JsonFile -Path $ConfigPath
if ($null -eq $config) {
    Write-Host "Config file '$ConfigPath' is empty or invalid JSON." -ForegroundColor Red
    exit 1
}

$minIntervalHours      = [double](Get-PropValue $config "minIntervalHours" 24)
$maxIntervalHours      = [double](Get-PropValue $config "maxIntervalHours" 120)
$networkWaitSeconds    = [int](Get-PropValue $config "networkWaitSeconds" 180)
$requestTimeoutSeconds = [int](Get-PropValue $config "requestTimeoutSeconds" 15)

$notifConfig   = Get-PropValue $config "notifications" $null
$notifyEnabled = [bool](Get-PropValue $notifConfig "enabled" $true)
$notifySuccess = [bool](Get-PropValue $notifConfig "onSuccess" $true)
$notifySkipped = [bool](Get-PropValue $notifConfig "onSkipped" $true)
$notifyFailure = [bool](Get-PropValue $notifConfig "onFailure" $true)

function Send-ConfiguredToast {
    param(
        [string]$Kind,
        [string]$Title,
        [string]$Message
    )
    if ($NoToast -or $DryRun -or -not $notifyEnabled) { return }
    switch ($Kind) {
        "success" { if (-not $notifySuccess) { return } }
        "skipped" { if (-not $notifySkipped) { return } }
        "failure" { if (-not $notifyFailure) { return } }
    }
    Show-FailureToast -Title $Title -Message $Message
}

if ($maxIntervalHours -lt 1) { $maxIntervalHours = 120 }
if ($minIntervalHours -lt 1) {
    Write-Host "Warning: minIntervalHours < 1; clamping to 1 hour." -ForegroundColor Yellow
    $minIntervalHours = 1
} elseif ($minIntervalHours -gt $maxIntervalHours) {
    Write-Host "Warning: minIntervalHours ($minIntervalHours) exceeds maxIntervalHours ($maxIntervalHours); clamping to $maxIntervalHours hours." -ForegroundColor Yellow
    $minIntervalHours = $maxIntervalHours
}

$rawProjects = Get-PropValue $config "projects" @()
$projects = @()
foreach ($p in $rawProjects) {
    $enabled = [bool](Get-PropValue $p "enabled" $true)
    if (-not $enabled) { continue }

    $name     = [string](Get-PropValue $p "name" "")
    $url      = ([string](Get-PropValue $p "url" "")).Trim()
    $anonKey  = ([string](Get-PropValue $p "anonKey" "")).Trim()
    $table    = ([string](Get-PropValue $p "table" "")).Trim()
    $pingPath = ([string](Get-PropValue $p "pingPath" "")).Trim()

    if ([string]::IsNullOrWhiteSpace($name)) { $name = $url }
    if ([string]::IsNullOrWhiteSpace($url) -or [string]::IsNullOrWhiteSpace($anonKey)) {
        Write-Host "Skipping invalid project entry '$name' (missing url or anonKey)." -ForegroundColor Yellow
        continue
    }
    if ($url -match "your-project-ref" -or $anonKey -match "YOUR_.*ANON_KEY") {
        Write-Host "Skipping placeholder project entry '$name'." -ForegroundColor Yellow
        continue
    }

    $projects += @{
        key      = $url.TrimEnd("/").ToLowerInvariant()
        name     = $name
        url      = $url
        anonKey  = $anonKey
        table    = $table
        pingPath = $pingPath
    }
}

if ($projects.Count -eq 0) {
    Write-Host "No active projects configured in '$ConfigPath'."
    exit 0
}

$stateMap = Get-StateMap -Path $StatePath
$now = Get-Date
$dueProjects = @()
$skippedList = @()

foreach ($proj in $projects) {
    $entry = $stateMap[$proj.key]
    if ($Force -or $null -eq $entry -or [string]::IsNullOrWhiteSpace($entry.lastSuccess)) {
        $dueProjects += $proj
        continue
    }

    try {
        $lastSuccessDt = [DateTime]::Parse($entry.lastSuccess, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
        $elapsedHours = ($now.ToUniversalTime() - $lastSuccessDt.ToUniversalTime()).TotalHours
        if ($elapsedHours -ge $minIntervalHours) {
            $dueProjects += $proj
        } else {
            $remaining = [Math]::Round($minIntervalHours - $elapsedHours, 1)
            Write-Host "SKIP | $($proj.name) | last OK $([Math]::Round($elapsedHours, 1))h ago (next in ${remaining}h)"
            $skippedList += "$($proj.name) (next in ${remaining}h)"
        }
    } catch {
        $dueProjects += $proj
    }
}

if ($dueProjects.Count -eq 0) {
    $msg = "All $($projects.Count) project(s) were already pinged within the last $minIntervalHours hour(s). Nothing to do."
    Write-Host $msg

    $shouldNotifySkip = $true
    if ($QuietSkip) {
        $shouldNotifySkip = $false
    } elseif ($FromLogon) {
        $todayStr = (Get-Date).ToString("yyyy-MM-dd")
        $lastSkipDate = ""
        if ($stateMap.ContainsKey("_meta") -and $stateMap["_meta"].ContainsKey("lastSkippedToastDate")) {
            $lastSkipDate = [string]$stateMap["_meta"]["lastSkippedToastDate"]
        }
        if ($lastSkipDate -eq $todayStr) {
            $shouldNotifySkip = $false
        } elseif ($notifyEnabled -and $notifySkipped -and -not $NoToast -and -not $DryRun) {
            $stateMap["_meta"] = @{ lastSkippedToastDate = $todayStr }
            Save-State -StateMap $stateMap -Path $StatePath
        }
    }

    if ($shouldNotifySkip) {
        $skipSummary = $skippedList -join ", "
        Send-ConfiguredToast -Kind "skipped" -Title "KeepItAlive: Skipped ($($skippedList.Count)/$($projects.Count))" -Message $skipSummary
    }
    exit 0
}

if ($DryRun) {
    Write-Host "DRY RUN: would ping $($dueProjects.Count) project(s):"
    foreach ($proj in $dueProjects) {
        $target = if ($proj.pingPath) { $proj.pingPath } elseif ($proj.table) { "/rest/v1/$($proj.table)?select=*&limit=1" } else { "/rest/v1/" }
        Write-Host "  - $($proj.name) -> $($proj.url.TrimEnd('/'))$target"
    }
    exit 0
}

# Wait for internet readiness only when at least one project is actually due
$firstUri = [Uri]$dueProjects[0].url
$networkReady = Wait-ForNetwork -TestHost $firstUri.Host -MaxWaitSeconds $networkWaitSeconds
if (-not $networkReady) {
    Write-HistoryLog -ProjectName "ALL" -Result "NO_NET" -Detail "Network was not ready after ${networkWaitSeconds}s; will retry next run."
    Send-ConfiguredToast -Kind "failure" -Title "KeepItAlive: No internet" -Message "Could not reach Supabase after waiting ${networkWaitSeconds}s."
    exit 2
}

$succeeded = @()
$failed = @()
foreach ($proj in $dueProjects) {
    $attemptIso = (Get-Date).ToUniversalTime().ToString("o")
    $result = Invoke-ProjectPing -Project $proj -TimeoutSeconds $requestTimeoutSeconds

    $existingLastSuccess = ""
    if ($stateMap.ContainsKey($proj.key) -and -not [string]::IsNullOrWhiteSpace($stateMap[$proj.key].lastSuccess)) {
        $existingLastSuccess = $stateMap[$proj.key].lastSuccess
    }

    if ($result.Success) {
        $stateMap[$proj.key] = @{
            name        = $proj.name
            lastSuccess = $attemptIso
            lastAttempt = $attemptIso
            lastStatus  = "OK"
            lastError   = ""
        }
        Write-HistoryLog -ProjectName $proj.name -Result "OK" -Detail $result.Detail
        $succeeded += $proj.name
    } else {
        # Never count a failed attempt as a success
        $stateMap[$proj.key] = @{
            name        = $proj.name
            lastSuccess = $existingLastSuccess
            lastAttempt = $attemptIso
            lastStatus  = $result.Status
            lastError   = $result.Detail
        }
        Write-HistoryLog -ProjectName $proj.name -Result $result.Status -Detail $result.Detail
        $failed += "$($proj.name) ($($result.Status))"
    }
}

Save-State -StateMap $stateMap -Path $StatePath

$parts = @()
if ($succeeded.Count -gt 0)   { $parts += "OK: $($succeeded -join ', ')" }
if ($failed.Count -gt 0)      { $parts += "FAILED: $($failed -join ', ')" }
if ($skippedList.Count -gt 0) { $parts += "SKIP: $($skippedList.Count)" }
$summaryLine = $parts -join " | "

if ($failed.Count -gt 0) {
    Write-Host "`nATTENTION: $($failed.Count) project(s) failed or look paused: $($failed -join ', ')" -ForegroundColor Red
    Send-ConfiguredToast -Kind "failure" -Title "KeepItAlive: $($failed.Count) failed" -Message $summaryLine
    exit 1
}

Send-ConfiguredToast -Kind "success" -Title "KeepItAlive: $($succeeded.Count) pinged OK" -Message $summaryLine
exit 0
