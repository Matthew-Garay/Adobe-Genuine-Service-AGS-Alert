<#
.SYNOPSIS
    Stops, disables, and cleans Adobe Genuine Service (AGS) artifacts while keeping it disabled.

.DESCRIPTION
    AdobeServiceBlocker v1.2.0 installs a SYSTEM-managed blocker in a secured directory
    (Administrators and SYSTEM only), removes or purges Adobe Genuine files/folders
    under Program Files and Program Files (x86), verifies they are no longer present,
    and runs a background watcher that terminates AGSService, AdobeGCClient, and
    AdobeCleanUpUtility if they reappear.

.PARAMETER InstallDirectory
    Target folder for Invoke-AGSBlock.ps1, state.json, logs, and optional backups.
    Default: "$env:ProgramFiles\AGSBlocker".

.PARAMETER TaskName
    Scheduled task name. Default: AdobeGenuineDailyBlocker.

.PARAMETER DailyTime
    Daily maintenance check time in HH:mm (24h). Default: 07:30.

.PARAMETER SkipPurge
    Keep AdobeGCClient folders instead of removing them during install.

.PARAMETER KeepBackup
    Save a zip backup of removed AdobeGCClient directories inside InstallDirectory\backups.

.PARAMETER Force
    Overwrite existing task/watcher and re-run cleanup.

.PARAMETER Uninstall
    Stop watcher, remove task and install directory, and restore original service/task state.

.PARAMETER Status
    Report current service, processes, watcher, tasks, and remaining Program Files paths.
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

$script:ToolVersion       = '1.2.0'
$script:ServiceName       = 'AGSService'
$script:ProcessNames      = @('AGSService', 'AdobeGCClient', 'AdobeCleanUpUtility')
$script:TargetExeNames    = @('AdobeGCClient.exe', 'AGSService.exe', 'AdobeCleanUpUtility.exe')
$script:AdobeTaskPatterns = @('AdobeGCInvoker*', '*Adobe-Genuine*')
$script:BlockerFileName   = 'Invoke-AGSBlock.ps1'
$script:StateFileName     = 'state.json'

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
            if (Test-Path -LiteralPath $p) {
                [void]$candidates.Add($p)
            }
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
        ForEach-Object {
            Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
        }
}

function Remove-GenuineArtifacts {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$BackupRoot,
        [switch]$CreateBackup
    )

    $removed = @()
    $failed  = @()
    $paths   = Get-GenuineCandidatePaths

    if (-not $paths -or $paths.Count -eq 0) {
        return [pscustomobject]@{ Removed = @(); Failed = @(); Remaining = @() }
    }

    if ($PSCmdlet.ShouldProcess(($script:ProcessNames -join ', '), 'Stop Adobe Genuine processes')) {
        Stop-TargetProcesses
    }

    if ($CreateBackup -and $PSCmdlet.ShouldProcess($BackupRoot, 'Save backup zip of Adobe Genuine directories')) {
        $backupDir = Join-Path $BackupRoot 'backups'
        if (-not (Test-Path -LiteralPath $backupDir)) {
            $null = New-Item -Path $backupDir -ItemType Directory -Force
        }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $zipPath = Join-Path $backupDir "AdobeGenuine-$stamp.zip"
        try {
            Compress-Archive -Path $paths -DestinationPath $zipPath -CompressionLevel Optimal -Force
        }
        catch {
            Write-Step "Backup skipped/failed: $($_.Exception.Message)" -Level Warn
        }
    }

    foreach ($target in $paths) {
        if (-not $PSCmdlet.ShouldProcess($target, 'Remove Adobe Genuine directory')) { continue }
        try {
            & takeown.exe /F $target /R /D Y 2>$null | Out-Null
            & icacls.exe $target /grant '*S-1-5-32-544:F' /T /C /Q 2>$null | Out-Null
            Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop
            $removed += $target
        }
        catch {
            $failed += "$target ($($_.Exception.Message))"
        }
    }

    $remaining = @(Get-GenuineCandidatePaths)
    return [pscustomobject]@{
        Removed   = $removed
        Failed    = $failed
        Remaining = $remaining
    }
}

function Get-BlockerPayload {
    $processList = ($script:ProcessNames      | ForEach-Object { "'$_'" }) -join ', '
    $taskList    = ($script:AdobeTaskPatterns | ForEach-Object { "'$_'" }) -join ', '
    $exeFilter   = ($script:TargetExeNames | ForEach-Object { "ProcessName = '$_'" }) -join ' OR '

    return @"
# Generated by AdobeServiceBlocker v$($script:ToolVersion). Do not edit: reinstall instead.
`$ErrorActionPreference = 'Continue'
`$log = Join-Path -Path `$PSScriptRoot -ChildPath 'blocker.log'
`$targetProcesses = @($processList)
`$taskPatterns    = @($taskList)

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

function Enforce-ServiceAndTasks {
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

    foreach (`$pattern in `$taskPatterns) {
        Get-ScheduledTask -TaskName `$pattern -ErrorAction SilentlyContinue |
            Where-Object { `$_.State -ne 'Disabled' } |
            ForEach-Object {
                `$null = Disable-ScheduledTask -InputObject `$_ -ErrorAction SilentlyContinue
                Write-Log "Disabled scheduled task `$(`$_.TaskPath)`$(`$_.TaskName)"
            }
    }
}

function Kill-TargetProcesses {
    Get-Process -Name `$targetProcesses -ErrorAction SilentlyContinue | ForEach-Object {
        `$procName = `$_.ProcessName
        `$procId   = `$_.Id
        Stop-Process -Id `$procId -Force -ErrorAction SilentlyContinue
        Write-Log "Terminated process `$procName (PID `$procId)"
    }
}

`$myName = [IO.Path]::GetFileName(`$MyInvocation.MyCommand.Path)
Get-CimInstance -ClassName Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object {
        `$_.ProcessId -ne `$PID -and
        `$_.CommandLine -and
        `$_.CommandLine -like "*`$myName*"
    } |
    ForEach-Object {
        Stop-Process -Id `$_.ProcessId -Force -ErrorAction SilentlyContinue
    }

Write-Log "Background blocker started (PID `$PID)"
Enforce-ServiceAndTasks
Kill-TargetProcesses

`$sourceId = 'AdobeGCClientStartWatcher'
Unregister-Event -SourceIdentifier `$sourceId -ErrorAction SilentlyContinue

`$query = "SELECT * FROM Win32_ProcessStartTrace WHERE $exeFilter"
`$eventSub = Register-CimIndicationEvent -Query `$query -SourceIdentifier `$sourceId -ErrorAction SilentlyContinue
if (-not `$eventSub) {
    Write-Log "CIM event subscription unavailable; running polling fallback (1000ms)"
}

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
                Write-Log "Instant-killed `$(`$evName) on launch (PID `$evPid)"
            }
            Kill-TargetProcesses
            `$ev = Wait-Event -SourceIdentifier `$sourceId -Timeout 0 -ErrorAction SilentlyContinue
        }
    }

    Kill-TargetProcesses

    if (((Get-Date) - `$lastMaintenance).TotalSeconds -ge 60) {
        Enforce-ServiceAndTasks
        `$lastMaintenance = Get-Date
    }

    Start-Sleep -Milliseconds 1000
}
"@
}

function Initialize-SecureDirectory {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory)][string]$Path)

    if (-not $PSCmdlet.ShouldProcess($Path, 'Create directory writable only by Administrators and SYSTEM')) { return }

    if (-not (Test-Path -LiteralPath $Path)) {
        $null = New-Item -Path $Path -ItemType Directory -Force
    }

    $icaclsArgs = @(
        $Path, '/inheritance:r',
        '/grant:r', '*S-1-5-18:(OI)(CI)F',
        '/grant:r', '*S-1-5-32-544:(OI)(CI)F',
        '/grant:r', '*S-1-5-32-545:(OI)(CI)RX'
    )
    $null = & icacls.exe @icaclsArgs
    if ($LASTEXITCODE -ne 0) { throw "icacls failed to secure '$Path' (exit code $LASTEXITCODE)." }
}

function Save-OriginalState {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory)][string]$Directory)

    $statePath = Join-Path -Path $Directory -ChildPath $script:StateFileName
    if (Test-Path -LiteralPath $statePath) { return }

    $service = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    $enabledTasks = foreach ($pattern in $script:AdobeTaskPatterns) {
        Get-ScheduledTask -TaskName $pattern -ErrorAction SilentlyContinue |
            Where-Object { $_.State -ne 'Disabled' } |
            ForEach-Object { [pscustomobject]@{ TaskPath = $_.TaskPath; TaskName = $_.TaskName; State = [string]$_.State } }
    }

    $state = [ordered]@{
        toolVersion      = $script:ToolVersion
        installedAt      = (Get-Date).ToString('o')
        serviceStartType = if ($service) { [string]$service.StartType } else { $null }
        enabledTasks     = @($enabledTasks)
    }

    if ($PSCmdlet.ShouldProcess($statePath, 'Save original service and task state')) {
        $state | ConvertTo-Json -Depth 4 | Out-File -LiteralPath $statePath -Encoding utf8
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
    param(
        [Parameter(Mandatory)][string]$BlockerPath,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$At
    )

    $powershell = Join-Path -Path $env:SystemRoot -ChildPath 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments  = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$BlockerPath`""

    $action    = New-ScheduledTaskAction -Execute $powershell -Argument $arguments
    $triggers  = @(
        New-ScheduledTaskTrigger -AtStartup
        New-ScheduledTaskTrigger -Daily -At ([datetime]::ParseExact($At, 'HH:mm', $null))
    )
    $principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                    -StartWhenAvailable -MultipleInstances IgnoreNew `
                    -ExecutionTimeLimit ([TimeSpan]::Zero)

    if ($PSCmdlet.ShouldProcess($Name, 'Register scheduled task')) {
        $null = ScheduledTasks\Register-ScheduledTask -TaskName $Name -Action $action -Trigger $triggers `
                    -Principal $principal -Settings $settings `
                    -Description 'Keeps Adobe Genuine Service disabled and removes/blocks AdobeGCClient artifacts.' `
                    -Force
    }
}

function Invoke-Install {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([int])]
    param()

    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($existing -and -not $Force) {
        Write-Step "Scheduled task '$TaskName' already exists. Use -Force to reinstall, or -Uninstall to remove it." -Level Warn
        return 1
    }

    if ($Force -and $PSCmdlet.ShouldProcess($script:BlockerFileName, 'Stop existing background blocker before reinstall')) {
        Stop-RunningBlockers -ScriptName $script:BlockerFileName
        Start-Sleep -Milliseconds 300
    }

    Write-Step "Preparing secure directory: $InstallDirectory"
    Initialize-SecureDirectory -Path $InstallDirectory
    Save-OriginalState -Directory $InstallDirectory

    if (-not $SkipPurge) {
        Write-Step "Checking Program Files for Adobe Genuine artifacts..."
        $purgeResult = Remove-GenuineArtifacts -BackupRoot $InstallDirectory -CreateBackup:$KeepBackup
        foreach ($r in $purgeResult.Removed) { Write-Step "Removed: $r" -Level Ok }
        foreach ($f in $purgeResult.Failed)  { Write-Step "Could not remove: $f" -Level Warn }
        if ($purgeResult.Remaining.Count -eq 0) {
            Write-Step "Verification OK: Adobe Genuine folders are not present in Program Files." -Level Ok
        }
        else {
            Write-Step "Remaining paths: $($purgeResult.Remaining -join ', ')" -Level Warn
        }
    }

    $blockerPath = Install-BlockerScript -Directory $InstallDirectory
    Write-Step "Blocker script written: $blockerPath" -Level Ok

    Install-BlockerTask -BlockerPath $blockerPath -Name $TaskName -At $DailyTime
    Write-Step "Scheduled task registered: $TaskName (at startup and daily at $DailyTime, as SYSTEM)" -Level Ok

    if ($PSCmdlet.ShouldProcess($TaskName, 'Start background blocker now')) {
        Start-ScheduledTask -TaskName $TaskName
        $logPath = Join-Path -Path $InstallDirectory -ChildPath 'blocker.log'
        Write-Step "Background blocker started. Log: $logPath" -Level Ok
    }
    return 0
}

function Invoke-Uninstall {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([int])]
    param()

    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    $directory = $null
    $scriptName = $script:BlockerFileName
    if ($task) {
        $match = [regex]::Match([string]$task.Actions[0].Arguments, '-File\s+"([^"]+)"')
        if ($match.Success) {
            $directory  = Split-Path -Path $match.Groups[1].Value -Parent
            $scriptName = Split-Path -Path $match.Groups[1].Value -Leaf
        }
    }
    if (-not $directory) { $directory = $InstallDirectory }

    if ($PSCmdlet.ShouldProcess($scriptName, 'Stop running background blocker process')) {
        Stop-RunningBlockers -ScriptName $scriptName
        Start-Sleep -Milliseconds 300
    }

    $statePath = Join-Path -Path $directory -ChildPath $script:StateFileName
    $originalStartType = 'Manual'
    $savedTasks = @()
    if (Test-Path -LiteralPath $statePath) {
        $stateObj = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($stateObj.serviceStartType) { $originalStartType = [string]$stateObj.serviceStartType }
        if ($stateObj.enabledTasks)     { $savedTasks = @($stateObj.enabledTasks) }
    }

    if ($task -and $PSCmdlet.ShouldProcess($TaskName, 'Unregister scheduled task')) {
        ScheduledTasks\Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Step "Scheduled task removed: $TaskName" -Level Ok
    }

    $service = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    if ($service -and $PSCmdlet.ShouldProcess($script:ServiceName, "Restore startup type to $originalStartType")) {
        Set-Service -Name $script:ServiceName -StartupType $originalStartType
        Write-Step "$($script:ServiceName) startup type restored to $originalStartType" -Level Ok
    }

    foreach ($entry in $savedTasks) {
        $t = Get-ScheduledTask -TaskPath $entry.TaskPath -TaskName $entry.TaskName -ErrorAction SilentlyContinue
        if ($t -and $t.State -eq 'Disabled' -and $PSCmdlet.ShouldProcess($entry.TaskName, 'Restore previously enabled task')) {
            $null = Enable-ScheduledTask -InputObject $t
            Write-Step "Restored scheduled task: $($entry.TaskPath)$($entry.TaskName)" -Level Ok
        }
    }

    if ((Test-Path -LiteralPath $directory) -and $PSCmdlet.ShouldProcess($directory, 'Remove install directory')) {
        Remove-Item -LiteralPath $directory -Recurse -Force
        Write-Step "Install directory removed: $directory" -Level Ok
    }
    return 0
}

function Get-BlockerStatus {
    [CmdletBinding()]
    param()

    $service = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    $task    = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    $info    = if ($task) { $task | Get-ScheduledTaskInfo } else { $null }

    $watchers = @(
        Get-CimInstance -ClassName Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -and $_.CommandLine -like "*$($script:BlockerFileName)*" }
    )

    $adobeTasks = foreach ($pattern in $script:AdobeTaskPatterns) {
        Get-ScheduledTask -TaskName $pattern -ErrorAction SilentlyContinue |
            ForEach-Object { '{0} ({1})' -f $_.TaskName, $_.State }
    }

    $remainingPaths = @(Get-GenuineCandidatePaths)

    [pscustomobject]@{
        ServiceInstalled      = [bool]$service
        ServiceStatus         = if ($service) { [string]$service.Status }    else { 'n/a' }
        ServiceStartType      = if ($service) { [string]$service.StartType } else { 'n/a' }
        GenuineFoldersPresent = ($remainingPaths.Count -gt 0)
        RemainingPaths        = $remainingPaths
        RunningAdobeProcs     = @(Get-Process -Name $script:ProcessNames -ErrorAction SilentlyContinue).Count
        BackgroundWatchers    = $watchers.Count
        WatcherPIDs           = @($watchers | ForEach-Object { $_.ProcessId })
        BlockerTask           = if ($task) { [string]$task.State } else { 'Not installed' }
        LastRun               = if ($info) { $info.LastRunTime } else { $null }
        LastResult            = if ($info) { $info.LastTaskResult } else { $null }
        NextRun               = if ($info) { $info.NextRunTime } else { $null }
        AdobeGenuineTasks     = @($adobeTasks)
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not (Test-IsAdministrator)) {
        Write-Step 'This script must be run from an elevated PowerShell session (Run as Administrator).' -Level Error
        exit 1
    }

    Write-Step "AdobeServiceBlocker v$($script:ToolVersion)"
    try {
        $exitCode = switch ($PSCmdlet.ParameterSetName) {
            'Uninstall' { Invoke-Uninstall }
            'Status'    { Get-BlockerStatus | Format-List | Out-Host; 0 }
            default     { Invoke-Install }
        }
        exit $exitCode
    }
    catch {
        Write-Step "Failed: $($_.Exception.Message)" -Level Error
        exit 1
    }
}
