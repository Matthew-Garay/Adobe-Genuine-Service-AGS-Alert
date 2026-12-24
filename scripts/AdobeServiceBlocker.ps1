<#
.SYNOPSIS
    Stops AGSService, deletes Adobe Genuine and Update scheduled tasks, purges
    residual Adobe Genuine folders, and installs a background watcher on Windows 10/11.

.PARAMETER InstallDirectory
    Target folder for Invoke-AGSBlock.ps1, state.json, logs, and optional backups.
    Default: "$env:ProgramFiles\AGSBlocker".

.PARAMETER TaskName
    Name of the blocker's own scheduled task. Default: AdobeGenuineDailyBlocker.

.PARAMETER DailyTime
    Daily maintenance check time in HH:mm (24h). Default: 07:30.

.PARAMETER KeepBackup
    Save a zip backup of removed Adobe Genuine directories inside InstallDirectory\backups.

.PARAMETER NoFirewall
    Skip creating outbound Windows Defender Firewall block rules.

.PARAMETER Force
    Overwrite existing blocker task/watcher and re-run full cleanup.

.PARAMETER Uninstall
    Stop watcher, remove blocker task, firewall rules, and install directory, and restore AGSService startup type.

.PARAMETER Status
    Show current OS, service, processes, watcher, remaining tasks, firewall rules, and remaining folders.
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
    [switch]$KeepBackup,

    [Parameter(ParameterSetName = 'Install')]
    [switch]$NoFirewall,

    [Parameter(ParameterSetName = 'Install')]
    [switch]$Force,

    [Parameter(ParameterSetName = 'Uninstall', Mandatory = $true)]
    [switch]$Uninstall,

    [Parameter(ParameterSetName = 'Status', Mandatory = $true)]
    [switch]$Status
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$script:ToolVersion     = '1.6.0'
$script:ServiceName     = 'AGSService'
$script:ProcessNames    = @('AGSService', 'AdobeGCClient', 'AdobeCleanUpUtility')
$script:TargetExeNames  = @('AdobeGCClient.exe', 'AGSService.exe', 'AdobeCleanUpUtility.exe')
$script:TaskPatterns    = @('*AdobeGCInvoker*', '*Adobe-Genuine*', '*Adobe Acrobat Update Task*', '*AdobeUpdate*')
$script:BlockerFileName = 'Invoke-AGSBlock.ps1'
$script:StateFileName   = 'state.json'
$script:FirewallPrefix  = 'Block_AGS_'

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

function Get-BoundArgumentList {
    param([hashtable]$BoundParams)
    $list = New-Object System.Collections.Generic.List[string]
    foreach ($key in $BoundParams.Keys) {
        $val = $BoundParams[$key]
        if ($val -is [switch]) {
            if ($val.IsPresent) { [void]$list.Add("-$key") }
        }
        elseif ($null -ne $val) {
            [void]$list.Add("-$key")
            $escaped = ([string]$val).Replace('"', '\"')
            [void]$list.Add("`"$escaped`"")
        }
    }
    return @($list)
}

function Request-ElevatedRelaunch {
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [string[]]$BoundArgs = @()
    )

    $psExe = Join-Path -Path $env:SystemRoot -ChildPath 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$ScriptPath`"") + $BoundArgs

    Write-Step 'No tienes permisos de Administrador. Solicitando elevacion en PowerShell...' -Level Warn
    try {
        $proc = Start-Process -FilePath $psExe -ArgumentList $argList -Verb RunAs -PassThru -ErrorAction Stop
        $proc.WaitForExit()
        return [int]$proc.ExitCode
    }
    catch {
        Write-Step 'No se pudo elevar. Abre PowerShell como Administrador y ejecuta el script de nuevo.' -Level Error
        if ([Environment]::UserInteractive) {
            [void](Read-Host 'Presiona Enter para salir')
        }
        return 1
    }
}

function Get-OSInfo {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
    [pscustomobject]@{
        Caption     = if ($os) { [string]$os.Caption } else { 'Windows' }
        BuildNumber = if ($os) { [string]$os.BuildNumber } else { '0' }
        PSVersion   = $PSVersionTable.PSVersion.ToString()
    }
}

function Get-GenuineCandidatePaths {
    $roots = @(
        ${env:ProgramFiles},
        ${env:ProgramFiles(x86)},
        $env:ProgramData,
        $env:LocalAppData
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique

    $found = New-Object System.Collections.Generic.List[string]
    foreach ($root in $roots) {
        $paths = @(
            (Join-Path $root 'Common Files\Adobe\AdobeGCClient'),
            (Join-Path $root 'Common Files\Adobe\AdobeGCInvoker'),
            (Join-Path $root 'Adobe\Adobe Genuine Software Integrity Service'),
            (Join-Path $root 'Adobe\AdobeGCClient'),
            (Join-Path $root 'Adobe\AdobeGCData')
        )
        foreach ($p in $paths) {
            if (Test-Path -LiteralPath $p) { [void]$found.Add($p) }
        }
    }
    return @($found | Select-Object -Unique)
}

function Get-TargetAdobeTasks {
    param([string]$ExcludeTaskName = $TaskName)
    $allTasks = Get-ScheduledTask -ErrorAction SilentlyContinue
    $matched = New-Object System.Collections.Generic.List[object]

    foreach ($t in $allTasks) {
        if ($t.TaskName -eq $ExcludeTaskName) { continue }
        $fullName = "$($t.TaskPath)$($t.TaskName)"
        foreach ($pattern in $script:TaskPatterns) {
            if ($t.TaskName -like $pattern -or $fullName -like $pattern) {
                [void]$matched.Add($t)
                break
            }
        }
    }
    return @($matched)
}

function Remove-TargetAdobeTasks {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $removed = @()
    $failed  = @()
    $tasks   = Get-TargetAdobeTasks

    foreach ($t in $tasks) {
        $label = "$($t.TaskPath)$($t.TaskName)"
        if (-not $PSCmdlet.ShouldProcess($label, 'Delete scheduled task')) { continue }
        try {
            Unregister-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -Confirm:$false -ErrorAction Stop
            $removed += $label
        }
        catch {
            $failed += "$label ($($_.Exception.Message))"
        }
    }

    return [pscustomobject]@{
        Removed   = $removed
        Failed    = $failed
        Remaining = @(Get-TargetAdobeTasks | ForEach-Object { "$($_.TaskPath)$($_.TaskName)" })
    }
}

function Stop-TargetProcesses {
    Get-Process -Name $script:ProcessNames -ErrorAction SilentlyContinue | ForEach-Object {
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

function Set-AGSFirewallRules {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if (-not (Get-Command -Name New-NetFirewallRule -ErrorAction SilentlyContinue)) {
        Write-Step 'NetSecurity firewall cmdlets not available; skipped firewall rules.' -Level Warn
        return
    }

    $roots = @(${env:ProgramFiles}, ${env:ProgramFiles(x86)}) | Where-Object { $_ } | Select-Object -Unique
    $targets = New-Object System.Collections.Generic.List[string]
    foreach ($root in $roots) {
        foreach ($exe in $script:TargetExeNames) {
            $candidate = Join-Path $root "Common Files\Adobe\AdobeGCClient\$exe"
            if (Test-Path -LiteralPath $candidate) { [void]$targets.Add($candidate) }
        }
    }

    foreach ($exe in ($targets | Select-Object -Unique)) {
        $ruleName = $script:FirewallPrefix + [IO.Path]::GetFileNameWithoutExtension($exe) + '_' + ([math]::Abs($exe.GetHashCode()))
        if (-not $PSCmdlet.ShouldProcess($exe, "Block outbound traffic ($ruleName)")) { continue }
        Remove-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
        New-NetFirewallRule -DisplayName $ruleName -Direction Outbound -Program $exe -Action Block -Profile Any | Out-Null
        Write-Step "Firewall rule active: $ruleName" -Level Ok
    }
}

function Remove-AGSFirewallRules {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if (-not (Get-Command -Name Get-NetFirewallRule -ErrorAction SilentlyContinue)) { return }
    $rules = Get-NetFirewallRule -DisplayName "$($script:FirewallPrefix)*" -ErrorAction SilentlyContinue
    foreach ($r in $rules) {
        if ($PSCmdlet.ShouldProcess($r.DisplayName, 'Remove firewall rule')) {
            Remove-NetFirewallRule -InputObject $r -ErrorAction SilentlyContinue
        }
    }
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
        $zipPath = Join-Path $backupDir ("AdobeGenuine-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.zip')
        try { Compress-Archive -Path $paths -DestinationPath $zipPath -CompressionLevel Optimal -Force }
        catch { Write-Step "Backup skipped: $($_.Exception.Message)" -Level Warn }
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

    return [pscustomobject]@{
        Removed   = $removed
        Failed    = $failed
        Remaining = @(Get-GenuineCandidatePaths)
    }
}

function Get-BlockerPayload {
    $processList = ($script:ProcessNames | ForEach-Object { "'$_'" }) -join ', '
    $exeFilter   = ($script:TargetExeNames | ForEach-Object { "ProcessName = '$_'" }) -join ' OR '
    $patternList = ($script:TaskPatterns | ForEach-Object { "'$_'" }) -join ', '

    return @"
# Generated by AdobeServiceBlocker v$($script:ToolVersion)
`$ErrorActionPreference = 'Continue'
`$log = Join-Path -Path `$PSScriptRoot -ChildPath 'blocker.log'
`$targetProcesses = @($processList)
`$taskPatterns    = @($patternList)
`$selfTaskName    = '$TaskName'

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
    `$svc = Get-Service -Name '$($script:ServiceName)' -ErrorAction SilentlyContinue
    if (`$svc) {
        if (`$svc.Status -ne 'Stopped') {
            Stop-Service -Name `$svc.Name -Force -ErrorAction SilentlyContinue
            Write-Log "Stopped service `$(`$svc.Name)"
        }
        if (`$svc.StartType -ne 'Disabled') {
            Set-Service -Name `$svc.Name -StartupType Disabled -ErrorAction SilentlyContinue
            Write-Log "Disabled service `$(`$svc.Name)"
        }
    }

    Get-ScheduledTask -ErrorAction SilentlyContinue | ForEach-Object {
        if (`$_.TaskName -eq `$selfTaskName) { return }
        `$full = "`$(`$_.TaskPath)`$(`$_.TaskName)"
        foreach (`$pat in `$taskPatterns) {
            if (`$_.TaskName -like `$pat -or `$full -like `$pat) {
                Unregister-ScheduledTask -TaskPath `$_.TaskPath -TaskName `$_.TaskName -Confirm:`$false -ErrorAction SilentlyContinue
                Write-Log "Deleted task `$full"
                break
            }
        }
    }
}
function Kill-TargetProcesses {
    Get-Process -Name `$targetProcesses -ErrorAction SilentlyContinue | ForEach-Object {
        `$n = `$_.ProcessName; `$procId = `$_.Id
        Stop-Process -Id `$procId -Force -ErrorAction SilentlyContinue
        Write-Log "Terminated `$n (PID `$procId)"
    }
}

Write-Log "Watcher v$($script:ToolVersion) started (PID `$PID)"
Enforce-ServiceAndTasks
Kill-TargetProcesses

`$sourceId = 'AdobeGCClientStartWatcher'
Unregister-Event -SourceIdentifier `$sourceId -ErrorAction SilentlyContinue
`$query = "SELECT * FROM Win32_ProcessStartTrace WHERE $exeFilter"
`$eventSub = Register-CimIndicationEvent -Query `$query -SourceIdentifier `$sourceId -ErrorAction SilentlyContinue
if (-not `$eventSub) { Write-Log "CIM trace unavailable; using 2000ms polling fallback" }

`$lastMaint = Get-Date
while (`$true) {
    if (`$eventSub) {
        `$ev = Wait-Event -SourceIdentifier `$sourceId -Timeout 0 -ErrorAction SilentlyContinue
        while (`$ev) {
            `$evName = `$ev.SourceEventArgs.NewEvent.ProcessName
            `$evPid  = `$ev.SourceEventArgs.NewEvent.ProcessId
            Remove-Event -EventIdentifier `$ev.EventIdentifier -ErrorAction SilentlyContinue
            if (`$evPid) {
                Stop-Process -Id `$evPid -Force -ErrorAction SilentlyContinue
                Write-Log "Killed on launch `$(`$evName) (PID `$evPid)"
            }
            Kill-TargetProcesses
            `$ev = Wait-Event -SourceIdentifier `$sourceId -Timeout 0 -ErrorAction SilentlyContinue
        }
    }
    Kill-TargetProcesses
    if (((Get-Date) - `$lastMaint).TotalSeconds -ge 120) {
        Enforce-ServiceAndTasks
        `$lastMaint = Get-Date
    }
    Start-Sleep -Milliseconds 2000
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
    $svc = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    $state = [ordered]@{
        toolVersion      = $script:ToolVersion
        installedAt      = (Get-Date).ToString('o')
        serviceStartType = if ($svc) { [string]$svc.StartType } else { $null }
    }
    if ($PSCmdlet.ShouldProcess($statePath, 'Save original service startup type')) {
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
    $principal  = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings   = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)

    if ($PSCmdlet.ShouldProcess($Name, 'Register scheduled task')) {
        $null = Register-ScheduledTask -TaskName $Name -Action $action -Trigger $triggers -Principal $principal -Settings $settings -Description 'Keeps AGSService stopped, deletes Adobe Genuine/Update tasks, and monitors artifacts.' -Force
    }
}

function Invoke-Install {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([int])]
    param()

    $os = Get-OSInfo
    Write-Step "OS: $($os.Caption) (Build $($os.BuildNumber)) | PS $($os.PSVersion)"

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

    if (-not $NoFirewall) {
        Set-AGSFirewallRules
    }

    Write-Step 'Deleting Adobe Genuine / Update scheduled tasks...'
    $taskRes = Remove-TargetAdobeTasks
    foreach ($r in $taskRes.Removed) { Write-Step "Deleted task: $r" -Level Ok }
    foreach ($f in $taskRes.Failed)  { Write-Step "Could not delete task: $f" -Level Warn }
    if ($taskRes.Remaining.Count -eq 0) {
        Write-Step 'Task check OK: no Adobe Genuine / Update tasks remaining.' -Level Ok
    }

    Stop-TargetProcesses
    $svc = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    if ($svc) {
        Stop-Service -Name $svc.Name -Force -ErrorAction SilentlyContinue
        Set-Service -Name $svc.Name -StartupType Disabled -ErrorAction SilentlyContinue
        Write-Step "Stopped and disabled service: $($svc.Name)" -Level Ok
    }

    Write-Step 'Scanning and deleting Adobe Genuine folders...'
    $res = Remove-GenuineArtifacts -BackupRoot $InstallDirectory -CreateBackup:$KeepBackup
    foreach ($r in $res.Removed) { Write-Step "Removed folder: $r" -Level Ok }
    foreach ($f in $res.Failed)  { Write-Step "Could not remove folder: $f" -Level Warn }
    $remMsg = if ($res.Remaining.Count -eq 0) { 'None' } else { $res.Remaining -join ', ' }
    Write-Step "Folder check: remaining = $remMsg" -Level ($(if ($res.Remaining.Count -eq 0) { 'Ok' } else { 'Warn' }))

    $blockerPath = Install-BlockerScript -Directory $InstallDirectory
    Write-Step "Script written: $blockerPath" -Level Ok

    Install-BlockerTask -BlockerPath $blockerPath -Name $TaskName -At $DailyTime
    Write-Step "Task registered: $TaskName" -Level Ok

    if ($PSCmdlet.ShouldProcess($TaskName, 'Start watcher task')) {
        Start-ScheduledTask -TaskName $TaskName
        Write-Step "Watcher started. Log: $(Join-Path $InstallDirectory 'blocker.log')" -Level Ok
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
    Remove-AGSFirewallRules

    $statePath = Join-Path -Path $directory -ChildPath $script:StateFileName
    $originalStartType = 'Manual'
    if (Test-Path -LiteralPath $statePath) {
        $saved = (Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).serviceStartType
        if ($saved) { $originalStartType = [string]$saved }
    }

    if ($task -and $PSCmdlet.ShouldProcess($TaskName, 'Unregister task')) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Step "Task removed: $TaskName" -Level Ok
    }

    $svc = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    if ($svc -and $PSCmdlet.ShouldProcess($script:ServiceName, "Restore startup type to $originalStartType")) {
        Set-Service -Name $script:ServiceName -StartupType $originalStartType
        Write-Step "Service restored: $originalStartType" -Level Ok
    }

    if ((Test-Path -LiteralPath $directory) -and $PSCmdlet.ShouldProcess($directory, 'Remove install directory')) {
        Remove-Item -LiteralPath $directory -Recurse -Force
        Write-Step "Removed directory: $directory" -Level Ok
    }
    return 0
}

function Get-BlockerStatus {
    [CmdletBinding()]
    param()

    $os = Get-OSInfo
    $svc = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    $info = if ($task) { $task | Get-ScheduledTaskInfo } else { $null }
    $watchers = @(Get-CimInstance -ClassName Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -like "*$($script:BlockerFileName)*" })
    $remainingPaths = @(Get-GenuineCandidatePaths)
    $remainingTasks = @(Get-TargetAdobeTasks | ForEach-Object { "$($_.TaskPath)$($_.TaskName)" })
    $fwCount = @(Get-NetFirewallRule -DisplayName "$($script:FirewallPrefix)*" -ErrorAction SilentlyContinue).Count
    $logPath = Join-Path -Path $InstallDirectory -ChildPath 'blocker.log'

    [pscustomobject]@{
        OS                    = "$($os.Caption) ($($os.BuildNumber))"
        ServiceInstalled      = [bool]$svc
        ServiceStatus         = if ($svc) { [string]$svc.Status } else { 'n/a' }
        ServiceStartType      = if ($svc) { [string]$svc.StartType } else { 'n/a' }
        FirewallRulesActive   = $fwCount
        RemainingAdobeTasks   = $remainingTasks
        GenuineFoldersPresent = ($remainingPaths.Count -gt 0)
        RemainingPaths        = $remainingPaths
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
        $scriptPath = $PSCommandPath
        if (-not $scriptPath) { $scriptPath = $MyInvocation.MyCommand.Path }
        if ($scriptPath) {
            $boundArgs = Get-BoundArgumentList -BoundParams $PSBoundParameters
            $code = Request-ElevatedRelaunch -ScriptPath $scriptPath -BoundArgs $boundArgs
            exit $code
        }
        Write-Step 'Abre PowerShell como Administrador y vuelve a ejecutar este script.' -Level Error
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
