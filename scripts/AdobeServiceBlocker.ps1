<#
.SYNOPSIS
    Windows 10-focused blocker for Adobe Genuine Service (AGS) artifacts without disabling scheduled tasks.

.DESCRIPTION
    Stops AGSService (if present), terminates AdobeGCClient/AdobeCleanUpUtility, optionally checks
    and removes residual folders under Program Files / Program Files (x86), and installs a SYSTEM
    watcher that logs diagnostics without mutating Adobe scheduled tasks.
#>

[CmdletBinding(SupportsShouldProcess = $true, DefaultParameterSetName = 'Install')]
param(
    [Parameter(ParameterSetName = 'Install')]
    [ValidateNotNullOrEmpty()]
    [string]$InstallDirectory = (Join-Path -Path $env:ProgramFiles -ChildPath 'AGSBlocker'),

    [ValidateNotNullOrEmpty()]
    [string]$TaskName = 'AdobeGenuineDailyBlocker',

    [Parameter(ParameterSetName = 'Install')]
    [ValidatePattern('^([01]\d|2[0-3]):[0-5]\d$')]
    [string]$DailyTime = '07:30',

    [Parameter(ParameterSetName = 'Install')]
    [switch]$SkipPurge,

    [Parameter(ParameterSetName = 'Install')]
    [switch]$KeepBackup,

    [Parameter(ParameterSetName = 'Install')]
    [switch]$Force,

    [Parameter(ParameterSetName = 'Uninstall', Mandatory = $true)]
    [switch]$Uninstall,

    [Parameter(ParameterSetName = 'Status', Mandatory = $true)]
    [switch]$Status
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$script:ToolVersion     = '1.3.0'
$script:ServiceName     = 'AGSService'
$script:ProcessNames    = @('AGSService', 'AdobeGCClient', 'AdobeCleanUpUtility')
$script:TargetExeNames  = @('AdobeGCClient.exe', 'AGSService.exe', 'AdobeCleanUpUtility.exe')
$script:BlockerFileName = 'Invoke-AGSBlock.ps1'
$script:StateFileName   = 'state.json'

function Write-Step {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('Info', 'Ok', 'Warn', 'Error')][string]$Level = 'Info'
    )
    $style = @{
        Info  = @('[*]', 'Cyan')
        Ok    = @('[+]', 'Green')
        Warn  = @('[!]', 'Yellow')
        Error = @('[x]', 'Red')
    }[$Level]
    Write-Host "$($style[0]) $Message" -ForegroundColor $style[1]
}

function Test-IsAdministrator {
    $identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object -TypeName Security.Principal.WindowsPrincipal -ArgumentList $identity
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-Windows10Environment {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
    $psMajor = $PSVersionTable.PSVersion.Major
    return [pscustomobject]@{
        Caption      = if ($os) { $os.Caption } else { 'Unknown' }
        BuildNumber  = if ($os) { $os.BuildNumber } else { 'Unknown' }
        PSVersion    = $PSVersionTable.PSVersion.ToString()
        IsPS5Plus    = ($psMajor -ge 5)
    }
}

function Get-GenuineCandidatePaths {
    $roots = @(
        ${env:ProgramFiles},
        ${env:ProgramFiles(x86)},
        $env:ProgramData
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique

    $candidates = New-Object System.Collections.Generic.List[string]
    foreach ($root in $roots) {
        $paths = @(
            (Join-Path $root 'Common Files\Adobe\AdobeGCClient'),
            (Join-Path $root 'Common Files\Adobe\AdobeGCInvoker'),
            (Join-Path $root 'Adobe\Adobe Genuine Software Integrity Service')
        )
        foreach ($p in $paths) {
            if (Test-Path -LiteralPath $p) { [void]$candidates.Add($p) }
        }
    }
    return @($candidates | Select-Object -Unique)
}

function Stop-TargetProcesses {
    param([string[]]$Names = $script:ProcessNames)
    Get-Process -Name $Names -ErrorAction SilentlyContinue | ForEach-Object {
        Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
    }
}

function Stop-RunningBlockers {
    param([string]$ScriptName = $script:BlockerFileName)
    $currentPid = $PID
    Get-CimInstance -ClassName Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object {
            $_.ProcessId -ne $currentPid -and
            $_.CommandLine -and
            $_.CommandLine -like "*$ScriptName*"
        } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

function Remove-GenuineArtifacts {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory)][string]$BackupRoot, [switch]$CreateBackup)

    $removed = @()
    $failed  = @()
    $paths   = Get-GenuineCandidatePaths
    if (-not $paths -or $paths.Count -eq 0) {
        return [pscustomobject]@{ Removed = @(); Failed = @(); Remaining = @() }
    }

    Stop-TargetProcesses

    if ($CreateBackup) {
        $backupDir = Join-Path $BackupRoot 'backups'
        if (-not (Test-Path -LiteralPath $backupDir)) { $null = New-Item -Path $backupDir -ItemType Directory -Force }
        $zipPath = Join-Path $backupDir ("AdobeGenuine-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + ".zip")
        try { Compress-Archive -Path $paths -DestinationPath $zipPath -CompressionLevel Optimal -Force }
        catch { Write-Step "Backup omitido/fallido: $($_.Exception.Message)" -Level Warn }
    }

    foreach ($target in $paths) {
        if (-not $PSCmdlet.ShouldProcess($target, 'Remove Adobe Genuine directory')) { continue }
        try {
            & takeown.exe /F $target /R /D Y 2>$null | Out-Null
            & icacls.exe $target /grant '*S-1-5-32-544:F' /T /C /Q 2>$null | Out-Null
            Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop
            $removed += $target
        }
        catch { $failed += "$target ($($_.Exception.Message))" }
    }

    return [pscustomobject]@{
        Removed   = $removed
        Failed    = $failed
        Remaining = @(Get-GenuineCandidatePaths)
    }
}

function Get-BlockerPayload {
    $processList = ($script:ProcessNames | ForEach-Object { "'$_'" }) -join ', '
    $exeFilter   = ($script:TargetExeNames | ForEach-Object { "ProcessName = '$_'" }) -join ' OR '

    return @"
# Generated by AdobeServiceBlocker v$($script:ToolVersion) (no scheduled-task disabling).
`$ErrorActionPreference = 'Continue'
`$log = Join-Path -Path `$PSScriptRoot -ChildPath 'blocker.log'
`$targetProcesses = @($processList)

function Rotate-Log {
    if ((Test-Path -LiteralPath `$log) -and (Get-Item -LiteralPath `$log).Length -gt 1MB) {
        Move-Item -LiteralPath `$log -Destination "`$log.1" -Force -ErrorAction SilentlyContinue
    }
}
function Write-Log([string]`$Message) {
    Rotate-Log
    '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), `$Message |
        Out-File -LiteralPath `$log -Append -Encoding utf8
}
function Enforce-ServiceOnly {
    `$service = Get-Service -Name '$($script:ServiceName)' -ErrorAction SilentlyContinue
    if (`$service) {
        if (`$service.Status -ne 'Stopped') {
            Stop-Service -Name `$service.Name -Force -ErrorAction SilentlyContinue
            Write-Log "Stopped service `$(`$service.Name)"
        }
        if (`$service.StartType -ne 'Disabled') {
            Set-Service -Name `$service.Name -StartupType Disabled -ErrorAction SilentlyContinue
            Write-Log "Disabled service `$(`$service.Name) (was `$(`$service.StartType))"
        }
    }
}
function Kill-TargetProcesses {
    Get-Process -Name `$targetProcesses -ErrorAction SilentlyContinue | ForEach-Object {
        `$procName = `$_.ProcessName; `$procId = `$_.Id
        Stop-Process -Id `$procId -Force -ErrorAction SilentlyContinue
        Write-Log "Terminated process `$procName (PID `$procId)"
    }
}

Write-Log "Background blocker v$($script:ToolVersion) started (PID `$PID)"
Enforce-ServiceOnly
Kill-TargetProcesses

`$sourceId = 'AdobeGCClientStartWatcher'
Unregister-Event -SourceIdentifier `$sourceId -ErrorAction SilentlyContinue
`$query = "SELECT * FROM Win32_ProcessStartTrace WHERE $exeFilter"
`$eventSub = Register-CimIndicationEvent -Query `$query -SourceIdentifier `$sourceId -ErrorAction SilentlyContinue
if (-not `$eventSub) { Write-Log "CIM event unavailable; polling fallback (1500ms)" }

`$lastMaintenance = Get-Date
while (`$true) {
    if (`$eventSub) {
        `$ev = Wait-Event -SourceIdentifier `$sourceId -Timeout 0 -ErrorAction SilentlyContinue
        while (`$ev) {
            `$evName = `$ev.SourceEventArgs.NewEvent.ProcessName
            `$evPid  = `$ev.SourceEventArgs.NewEvent.ProcessId
            Remove-Event -EventIdentifier `$ev.EventIdentifier -ErrorAction SilentlyContinue
            if (`$evPid) {
                Stop-Process -Id `$evPid -Force -ErrorAction SilentlyContinue
                Write-Log "Instant-killed `$(`$evName) (PID `$evPid)"
            }
            Kill-TargetProcesses
            `$ev = Wait-Event -SourceIdentifier `$sourceId -Timeout 0 -ErrorAction SilentlyContinue
        }
    }
    Kill-TargetProcesses
    if (((Get-Date) - `$lastMaintenance).TotalSeconds -ge 120) {
        Enforce-ServiceOnly
        `$lastMaintenance = Get-Date
    }
    Start-Sleep -Milliseconds 1500
}
"@
}

function Initialize-SecureDirectory {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory)][string]$Path)
    if (-not $PSCmdlet.ShouldProcess($Path, 'Create secure directory')) { return }
    if (-not (Test-Path -LiteralPath $Path)) { $null = New-Item -Path $Path -ItemType Directory -Force }
    $icaclsArgs = @($Path, '/inheritance:r', '/grant:r', '*S-1-5-18:(OI)(CI)F', '/grant:r', '*S-1-5-32-544:(OI)(CI)F', '/grant:r', '*S-1-5-32-545:(OI)(CI)RX')
    $null = & icacls.exe @icaclsArgs
    if ($LASTEXITCODE -ne 0) { throw "icacls failed on '$Path' (exit $LASTEXITCODE)." }
}

function Save-OriginalState {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory)][string]$Directory)
    $statePath = Join-Path -Path $Directory -ChildPath $script:StateFileName
    if (Test-Path -LiteralPath $statePath) { return }
    $service = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    $state = [ordered]@{
        toolVersion      = $script:ToolVersion
        installedAt      = (Get-Date).ToString('o')
        serviceStartType = if ($service) { [string]$service.StartType } else { $null }
    }
    if ($PSCmdlet.ShouldProcess($statePath, 'Save service state')) {
        $state | ConvertTo-Json | Out-File -LiteralPath $statePath -Encoding utf8
    }
}

function Install-BlockerScript {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Directory)
    $path = Join-Path -Path $Directory -ChildPath $script:BlockerFileName
    if ($PSCmdlet.ShouldProcess($path, 'Write blocker script')) {
        [IO.File]::WriteAllText($path, (Get-BlockerPayload), (New-Object -TypeName Text.UTF8Encoding -ArgumentList $true))
    }
    return $path
}

function Install-BlockerTask {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory)][string]$BlockerPath, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$At)
    $powershell = Join-Path -Path $env:SystemRoot -ChildPath 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments  = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$BlockerPath`""
    $action     = New-ScheduledTaskAction -Execute $powershell -Argument $arguments
    $triggers   = @(
        New-ScheduledTaskTrigger -AtStartup
        New-ScheduledTaskTrigger -Daily -At ([datetime]::ParseExact($At, 'HH:mm', $null))
    )
    $principal  = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $settings   = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
    if ($PSCmdlet.ShouldProcess($Name, 'Register scheduled task')) {
        $null = ScheduledTasks\Register-ScheduledTask -TaskName $Name -Action $action -Trigger $triggers -Principal $principal -Settings $settings -Description 'Keeps AGSService stopped without altering scheduled tasks.' -Force
    }
}

function Invoke-Install {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([int])]
    param()
    $envInfo = Test-Windows10Environment
    Write-Step "OS: $($envInfo.Caption) (Build $($envInfo.BuildNumber)) | PowerShell $($envInfo.PSVersion)"

    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($existing -and -not $Force) {
        Write-Step "Task '$TaskName' already exists. Use -Force or -Uninstall." -Level Warn
        return 1
    }
    if ($Force -and $PSCmdlet.ShouldProcess($script:BlockerFileName, 'Stop existing watchers')) {
        Stop-RunningBlockers -ScriptName $script:BlockerFileName
        Start-Sleep -Milliseconds 300
    }

    Initialize-SecureDirectory -Path $InstallDirectory
    Save-OriginalState -Directory $InstallDirectory

    if (-not $SkipPurge) {
        $res = Remove-GenuineArtifacts -BackupRoot $InstallDirectory -CreateBackup:$KeepBackup
        foreach ($r in $res.Removed) { Write-Step "Removed: $r" -Level Ok }
        foreach ($f in $res.Failed)  { Write-Step "Failed: $f" -Level Warn }
        Write-Step ("Remaining folders: " + ($(if ($res.Remaining.Count -eq 0) { 'None' } else { $res.Remaining -join ', ' }))) -Level ($(if ($res.Remaining.Count -eq 0) { 'Ok' } else { 'Warn' }))
    }

    $blockerPath = Install-BlockerScript -Directory $InstallDirectory
    Install-BlockerTask -BlockerPath $blockerPath -Name $TaskName -At $DailyTime
    if ($PSCmdlet.ShouldProcess($TaskName, 'Start task')) {
        Start-ScheduledTask -TaskName $TaskName
        Write-Step "Installed & started. Log: $(Join-Path $InstallDirectory 'blocker.log')" -Level Ok
    }
    return 0
}

function Invoke-Uninstall {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([int])]
    param()
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    $directory = $InstallDirectory
    $scriptName = $script:BlockerFileName
    if ($task) {
        $m = [regex]::Match([string]$task.Actions[0].Arguments, '-File\s+"([^"]+)"')
        if ($m.Success) { $directory = Split-Path $m.Groups[1].Value -Parent; $scriptName = Split-Path $m.Groups[1].Value -Leaf }
    }
    Stop-RunningBlockers -ScriptName $scriptName
    Start-Sleep -Milliseconds 300

    $statePath = Join-Path -Path $directory -ChildPath $script:StateFileName
    $originalStartType = 'Manual'
    if (Test-Path -LiteralPath $statePath) {
        $saved = (Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).serviceStartType
        if ($saved) { $originalStartType = [string]$saved }
    }
    if ($task -and $PSCmdlet.ShouldProcess($TaskName, 'Unregister task')) {
        ScheduledTasks\Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    }
    $service = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    if ($service -and $PSCmdlet.ShouldProcess($script:ServiceName, "Restore to $originalStartType")) {
        Set-Service -Name $script:ServiceName -StartupType $originalStartType
    }
    if ((Test-Path -LiteralPath $directory) -and $PSCmdlet.ShouldProcess($directory, 'Remove install dir')) {
        Remove-Item -LiteralPath $directory -Recurse -Force
    }
    return 0
}

function Get-BlockerStatus {
    [CmdletBinding()]
    param()
    $envInfo = Test-Windows10Environment
    $service = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    $task    = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    $info    = if ($task) { $task | Get-ScheduledTaskInfo } else { $null }
    $watchers = @(Get-CimInstance -ClassName Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -like "*$($script:BlockerFileName)*" })
    $remaining = @(Get-GenuineCandidatePaths)
    $logPath = Join-Path -Path $InstallDirectory -ChildPath 'blocker.log'

    [pscustomobject]@{
        OS                    = "$($envInfo.Caption) ($($envInfo.BuildNumber))"
        ServiceInstalled      = [bool]$service
        ServiceStatus         = if ($service) { [string]$service.Status } else { 'n/a' }
        ServiceStartType      = if ($service) { [string]$service.StartType } else { 'n/a' }
        GenuineFoldersPresent = ($remaining.Count -gt 0)
        RemainingPaths        = $remaining
        RunningAdobeProcs     = @(Get-Process -Name $script:ProcessNames -ErrorAction SilentlyContinue).Count
        BackgroundWatchers    = $watchers.Count
        WatcherPIDs           = @($watchers | ForEach-Object { $_.ProcessId })
        BlockerTask           = if ($task) { [string]$task.State } else { 'Not installed' }
        LastRun               = if ($info) { $info.LastRunTime } else { $null }
        LastResult            = if ($info) { $info.LastTaskResult } else { $null }
        LogExists             = (Test-Path -LiteralPath $logPath)
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not (Test-IsAdministrator)) {
        Write-Step 'Run PowerShell as Administrator.' -Level Error
        exit 1
    }
    Write-Step "AdobeServiceBlocker v$($script:ToolVersion)"
    try {
        $code = switch ($PSCmdlet.ParameterSetName) {
            'Uninstall' { Invoke-Uninstall }
            'Status'    { Get-BlockerStatus | Format-List | Out-Host; 0 }
            default     { Invoke-Install }
        }
        exit $code
    }
    catch {
        Write-Step "Failed: $($_.Exception.Message)" -Level Error
        exit 1
    }
}
