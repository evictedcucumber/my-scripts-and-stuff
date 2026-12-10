<#
.SYNOPSIS
    Runs Windows maintenance in one pass: Windows Update, driver updates, winget
    upgrades, DISM/SFC repair, Disk Cleanup, WSL disk compaction, a disk health
    check, defrag/retrim and a Microsoft Defender scan.

.DESCRIPTION
    Takes no options. It prints what it is about to do, asks for confirmation
    once, then runs unattended. Declining, or running without an interactive
    console, exits with code 1 and changes nothing.

    Destructive: Disk Cleanup empties the Recycle Bin and deletes temp files;
    component store cleanup drops superseded component versions; Defender
    quarantines or removes active threats. Disruptive: "wsl --shutdown" ends
    every running WSL session; winget may close running apps.

    If it is not running as Administrator it relaunches itself elevated after
    the confirmation (one UAC prompt; declining exits non-zero). Each step runs
    in its own console window, which closes a few seconds after the step ends,
    so the main window shows a clean progress list. After confirmation it warns
    about a pending reboot and nearly-full volumes, then creates a System
    Restore point (Windows may decline it if a point was made in the last 24
    hours).

    Each step is independent: a failure is logged and the run continues. At the
    end an OK / WARN / FAIL / SKIP summary with durations is printed; WARN means
    the step finished but found something worth a look. The exit code is
    non-zero if any step failed. It never reboots: when the summary reports a
    pending reboot, restart the machine yourself.

    Logs: each run writes a folder with every step's output.log and summary.txt
    under %ProgramData%\windows_maintenance\runs (the path is printed at the
    start and end). That folder is readable and writable only by
    Administrators and SYSTEM, except summary.txt, which the invoking user can
    read, and the user-scope winget step's folder, which the invoking user can
    read and where only that step's pid, result and output log files are
    writable by that user. The newest 10 runs
    are kept. A run that dies on an unexpected error writes it to error.txt in
    its folder. Only one run can be active at a time.

    Every step has a time limit (1 to 10 hours; longest for Windows Update, the
    HDD defrag and Defender). A step that exceeds it is stopped and reported
    as WARN.

    Stages (each starts when the previous one has finished):
      a. One at a time: Windows Update, driver updates, winget (user), winget
         (system), health check.
      b. In parallel: integrity check then Disk Cleanup, alongside the HDD
         defrag.
      c. WSL compaction, alone.
      d. Retrim of the remaining (SSD) volumes.
      e. Microsoft Defender, alone.

    Steps:
      Windows Update - installs software updates, including Office and other
        Microsoft products (registers the Microsoft Update service on first
        use). Drivers are left to the next step. Reboots are suppressed and
        reported.

      Driver updates - installs the drivers offered through Windows Update
        (vendor-submitted, WHQL-certified; not third-party driver repositories).
        Reboots are suppressed and reported.

      winget - "winget upgrade --all --include-unknown", non-interactively: a
        user pass without elevation, then an elevated system pass for
        machine-wide packages. If some packages fail, the pass is WARN with the
        number of failures. Upgrading Microsoft.WSL runs "wsl --shutdown".
        To skip packages, copy winget_ignore.sample.txt to winget_ignore.txt
        next to this script and list one winget package Id per line (the Id
        column of "winget list": letters, digits, ".", "_", "+" and "-", not
        starting with "-").
        Blank lines, whole-line "#" comments and trailing " # comment" text
        are ignored; any other line is skipped with a warning. Listed
        packages are pinned for the run and unpinned afterwards; existing
        pins are kept. The pins this script adds are recorded, so pins left
        behind by a run that was killed are removed at the next start (a pin
        that cannot be removed stays recorded for the next one). If a
        listed package cannot be pinned, the pass skips "upgrade --all" and
        is WARN, so a package on the list is never upgraded.

      System file integrity - "DISM /Online /Cleanup-Image /RestoreHealth", then
        "sfc /scannow". Unrepairable corruption fails the step; a repair is
        reported. Repairing from an ISO is left to you.

      Disk Cleanup - runs Disk Cleanup on every fixed drive (not just C:). It
        deletes what the other Disk Cleanup handlers offer: the Recycle Bin,
        temp files, thumbnails, Delivery Optimization and Windows Update
        leftovers, and so on. It keeps Downloads, Previous Installations
        (Windows.old), Device Driver Packages, Windows ESD installation files,
        system error memory dumps and minidumps, Windows error reports and
        language packs. Then it trims the WinSxS component store. If the
        integrity step failed, the component store cleanup is skipped (WARN).

      WSL disk compaction - WSL 2 disks never shrink on their own. Runs "fstrim"
        in each distro that is already running (stopped distros are not
        started), "wsl --shutdown", then "Optimize-VHD -Mode Full" on each
        distro's .vhdx and reports the space reclaimed. WSL is left stopped.
        The step is skipped (SKIP) when the Hyper-V module or service is
        missing, and a disk is skipped (WARN) when its host disk is unhealthy
        or short of free space; all of that is checked before WSL is shut
        down, which only happens when at least one disk can be compacted.
        After the shutdown each image is checked again and skipped (WARN) if
        it is still locked or attached. A power loss mid-compaction can
        corrupt a distro disk: keep backups ("wsl --export"). Distros are
        read from the current user, so elevate with the same account.

      Health check (report only) - physical disk health, SSD wear, temperature
        and error counters, an online filesystem scan per volume (never
        repairs), low free space, the last 7 days of disk / NTFS / WHEA errors,
        unexpected shutdowns and bugchecks, boot times and startup entries. An
        unhealthy disk or volume fails the step; softer findings are WARN.

      Optimize volumes - Optimize-Volume on every fixed NTFS/ReFS volume with a
        drive letter, as the built-in "Optimize Drives" task does: defrag on
        HDDs, retrim on SSDs. A volume whose disk is not Healthy is skipped
        (WARN).

      Microsoft Defender - updates signatures, runs a quick scan, has Defender
        quarantine or remove any active threats, then runs a full scan (can take
        hours). An active threat or failed scan fails the step; a threat
        Defender handled is WARN. Skipped when another antivirus has put
        Defender in passive mode.

.PARAMETER Relaunched
    Internal. Set on the script's own elevated relaunch. Do not pass by hand.

.PARAMETER RunStep
    Internal. Names the single step to run in this process (set when launching
    a step's console window). Do not pass by hand.

.PARAMETER RunDir
    Internal. The run directory: chosen by the launcher for the elevated
    relaunch, and the directory a -RunStep child reads and writes (result JSON
    and output.log). Set by the orchestrator.

.PARAMETER Nonce
    Internal. A random per-run token. -Relaunched and -RunStep are refused
    without it, and a -RunStep child must also find it in its step folder
    inside the Administrators-only run directory. Do not pass by hand.

.EXAMPLE
    .\windows_maintenance.ps1

    Prints the plan, asks once to confirm, then runs every step unattended
    (prompting for UAC elevation if not already an administrator).

.NOTES
    Requirements:
      - Windows 10 / 11 (or matching Server) and PowerShell 5.1+. No
        #Requires -RunAsAdministrator: the script self-elevates.
      - Internet access for Windows Update, driver updates and winget.
      - PSWindowsUpdate 2.2.1.5, installed for all users from the PowerShell
        Gallery if that exact version is absent from Program Files (an older
        copy is left in place); this may prompt once to trust PSGallery on a
        locked-down host.
      - winget (App Installer).
      - WSL compaction: the Hyper-V PowerShell module
        (Microsoft-Hyper-V-Management-PowerShell) and the Hyper-V Virtual
        Machine Management service (vmms) running; otherwise the step is
        skipped and WSL is left alone.
      - Restore point: System Protection enabled on the system drive.
      - Disk Cleanup: cleanmgr.exe (an optional feature on Server).

    Security: the elevated run executes this script and reads winget_ignore.txt
    with -ExecutionPolicy Bypass, so keep both in a folder that only
    Administrators can write to; anyone who can edit them can run code as
    Administrator.

    The elevated processes load modules only from the machine-wide module
    paths (not the per-user folders), import PSWindowsUpdate from Program
    Files, and run winget only from the App Installer package under Program
    Files, never from PATH.

    Written for desktops: there are no battery / AC-power checks.
#>

#Requires -Version 5.1

[CmdletBinding()]
param(
    # Internal - set by the script when it relaunches itself / launches a step.
    # There are no user-facing options: every run does everything.
    [switch]$Relaunched,
    [ValidateSet('WindowsUpdate', 'DriverUpdate', 'Winget', 'WingetSystem', 'Integrity', 'DiskCleanup', 'WslCompact', 'HealthCheck', 'DefragHdd', 'OptimizeOther', 'Defender')]
    [string]$RunStep,
    [string]$RunDir,
    [ValidatePattern('^[0-9a-f]{32}$')]
    [string]$Nonce
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# How this runs: the orchestrator launches a fresh console per step that re-invokes
# this script with -RunStep <name> and reads its result JSON from -RunDir. A step streams
# progress with Write-Output and reports via $script:StepDetail; $script:StepStatus =
# 'WARN' | 'SKIP' | 'FAIL' down-grades it from OK (throwing also means FAIL);
# $script:RebootRequired flags a pending reboot. Adding a step: add it to the -RunStep
# ValidateSet, $script:StepTitles, $script:StepTimeoutMinutes, the switch in
# Invoke-MaintenanceStep and $plannedStages.

$script:Results = [System.Collections.Generic.List[psobject]]::new()
$script:RebootRequired = $false
$script:IsAdmin = $false
$script:StepDetail = ''
$script:StepStatus = 'OK'
$script:StepCount = 0
$script:StepsStarted = 0
$script:StepTitles = @{
    WindowsUpdate = 'Windows Update'
    DriverUpdate  = 'Driver updates (Windows Update)'
    Winget        = 'winget upgrade --all (user)'
    WingetSystem  = 'winget upgrade --all (system, elevated)'
    Integrity     = 'System file integrity (DISM + SFC)'
    DiskCleanup   = 'Disk Cleanup + WinSxS'
    WslCompact    = 'WSL disk compaction (Optimize-VHD)'
    HealthCheck   = 'Health check (disks, event log)'
    DefragHdd     = 'Defrag hard disk volumes'
    OptimizeOther = 'Optimize SSD / other volumes'
    Defender      = 'Microsoft Defender update + scan'
}
# Minutes a step window may run before the orchestrator stops it and records WARN.
$script:StepTimeoutMinutes = @{
    WindowsUpdate = 240
    DriverUpdate  = 120
    Winget        = 90
    WingetSystem  = 90
    Integrity     = 120
    DiskCleanup   = 120
    WslCompact    = 120
    HealthCheck   = 60
    DefragHdd     = 360
    OptimizeOther = 120
    Defender      = 600
}
$script:HostExe = (Get-Process -Id $PID).Path
if ([string]::IsNullOrEmpty($script:HostExe)) {
    $script:HostExe = 'powershell.exe'
}

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Initialize-MachineModulePath {
    # An elevated process would otherwise autoload modules from the user-writable
    # per-user module folders, which precede Program Files in PSModulePath.
    $machinePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
    if ([string]::IsNullOrWhiteSpace($machinePath)) {
        throw 'The machine-wide PSModulePath is not set; refusing to load modules elevated.'
    }
    $env:PSModulePath = $machinePath
}

function Get-RunNonce {
    $bytes = [byte[]]::new(16)
    $generator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $generator.GetBytes($bytes)
    }
    finally {
        $generator.Dispose()
    }
    return ([System.BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
}

function Assert-NotReparsePoint {
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint)) {
        throw "Refusing to use ${Path}: it is a reparse point (symlink or junction)."
    }
}

function Initialize-AdminOnlyDirectory {
    # Creates the directory if needed and limits it to Administrators and SYSTEM
    # (protected: no inherited rules). An existing directory must already belong to
    # one of them, otherwise a standard user could have created it first.
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $admins = [System.Security.Principal.SecurityIdentifier]::new([System.Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid, $null)
    $system = [System.Security.Principal.SecurityIdentifier]::new([System.Security.Principal.WellKnownSidType]::LocalSystemSid, $null)

    $security = [System.Security.AccessControl.DirectorySecurity]::new()
    $security.SetAccessRuleProtection($true, $false)
    foreach ($sid in @($admins, $system)) {
        $security.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
                $sid, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        # Created with the ACL in one step: New-Item then Set-Acl would briefly
        # leave the folder inheriting the parent's Users-create rule.
        [System.IO.Directory]::CreateDirectory($Path, $security) | Out-Null
        return
    }

    Assert-NotReparsePoint -Path $Path
    $owner = (Get-Acl -LiteralPath $Path).GetOwner([System.Security.Principal.SecurityIdentifier])
    if ($owner -ne $admins -and $owner -ne $system) {
        throw "Refusing to use ${Path}: it is owned by $owner, not Administrators or SYSTEM."
    }
    Set-Acl -LiteralPath $Path -AclObject $security
}

function Invoke-DirectoryRemoval {
    # rd /s deletes a junction or symlink itself and never descends into it, even one
    # swapped in after the folder was listed; Remove-Item -Recurse can follow it.
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    & (Join-Path $env:SystemRoot 'System32\cmd.exe') /d /c rd /s /q $Path | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "rd /s /q exited $LASTEXITCODE for $Path"
    }
}

function Invoke-ProcessTreeKill {
    param(
        [Parameter(Mandatory)] [int] $ProcessId
    )

    $taskkill = Join-Path $env:SystemRoot 'System32\taskkill.exe'
    & $taskkill /PID $ProcessId /T /F | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "taskkill could not stop process $ProcessId (exit $LASTEXITCODE)."
    }
}

function Read-StepResult {
    # result.json comes from a step window (the user-scope winget step runs
    # unelevated), so it is untrusted: return only validated fields, or $null.
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($item.Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint) -or $item.Length -gt 65536) {
            Write-Verbose "Ignoring $Path (reparse point or too large)."
            return $null
        }
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
    }
    catch {
        Write-Verbose "Could not read ${Path}: $($_.Exception.Message)"
        return $null
    }

    $status = [string](Get-PropertyValue -InputObject $raw -Name 'Status')
    if (@('OK', 'WARN', 'SKIP', 'FAIL') -cnotcontains $status) {
        return $null
    }
    $detail = ([string](Get-PropertyValue -InputObject $raw -Name 'Detail')) -replace '[\x00-\x1F\x7F]', ' '
    if ($detail.Length -gt 1000) {
        $detail = $detail.Substring(0, 1000)
    }
    return [pscustomobject]@{
        Status         = $status
        Detail         = $detail
        RebootRequired = ($true -eq (Get-PropertyValue -InputObject $raw -Name 'RebootRequired'))
    }
}

function Test-StepAuthorized {
    # Child side: this -RunStep was launched by the orchestrator of this machine. The
    # run directory must be a direct child of the Administrators-only runs root, and
    # the step folder in it must hold the nonce passed on the command line.
    param(
        [Parameter(Mandatory)] [string] $RunDir,
        [Parameter(Mandatory)] [string] $Step,
        [Parameter(Mandatory)] [string] $Nonce
    )

    try {
        $fullRunDir = [System.IO.Path]::GetFullPath($RunDir)
        if ((Split-Path -Path $fullRunDir -Parent) -ine $script:RunsRoot -or
            (Split-Path -Path $fullRunDir -Leaf) -notmatch '^\d{8}_\d{6}$') {
            return $false
        }
        $nonceFile = Join-Path (Join-Path $fullRunDir $Step) 'nonce.txt'
        if (-not (Test-Path -LiteralPath $nonceFile)) {
            return $false
        }
        return ((Get-Content -LiteralPath $nonceFile -Raw -Encoding ASCII).Trim() -ceq $Nonce)
    }
    catch {
        Write-Verbose "Nonce check failed: $($_.Exception.Message)"
        return $false
    }
}

function Format-ProcessArgument {
    # Start-Process joins -ArgumentList tokens unquoted, so quote values the way
    # CommandLineToArgvW reads them: backslashes are literal except before a quote.
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Value
    )

    if ($Value -ne '' -and $Value -notmatch '[\s"]') {
        return $Value
    }
    $escaped = $Value -replace '(\\*)"', '$1$1\"' -replace '(\\*)$', '$1$1'
    return '"' + $escaped + '"'
}

function Initialize-StepDirectory {
    # Orchestrator side: the step's folder inside the (Administrators-only) run
    # directory, holding the nonce its window checks. A step that runs unelevated
    # gets read access to the folder and write access to only the three files it
    # writes, created here: it can add, rename or delete nothing in a tree an
    # elevated process later deletes recursively.
    param(
        [Parameter(Mandatory)] [string] $StepDir,
        [switch] $UserWritable
    )

    New-Item -ItemType Directory -Path $StepDir -Force | Out-Null
    Assert-NotReparsePoint -Path $StepDir
    Set-Content -LiteralPath (Join-Path $StepDir 'nonce.txt') -Value $script:Nonce -Encoding ASCII
    if (-not $UserWritable) {
        return
    }

    $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl = Get-Acl -LiteralPath $StepDir
    $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
            $user, 'ReadAndExecute', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    Set-Acl -LiteralPath $StepDir -AclObject $acl

    foreach ($name in 'pid.txt', 'result.json', 'output.log') {
        $file = Join-Path $StepDir $name
        New-Item -ItemType File -Path $file | Out-Null
        $fileAcl = Get-Acl -LiteralPath $file
        $fileAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
                $user, 'Read, WriteData, AppendData, WriteAttributes', 'Allow'))
        Set-Acl -LiteralPath $file -AclObject $fileAcl
    }
}

function Invoke-UnelevatedStepWindow {
    # runas /trustlevel returns once the process is spawned, so wait on the step's
    # pid.txt and result.json instead of the process handle. Returns $true if the
    # step ran past its time limit and was stopped.
    param(
        [Parameter(Mandatory)] [string[]] $ChildArgs,
        [Parameter(Mandatory)] [string] $StepDir,
        [Parameter(Mandatory)] [int] $TimeoutMinutes
    )

    $pidFile = Join-Path $StepDir 'pid.txt'
    $resultFile = Join-Path $StepDir 'result.json'

    $launched = Get-Date
    $inner = (@((Format-ProcessArgument $script:HostExe)) + $ChildArgs) -join ' '
    $runas = Start-Process -FilePath 'runas.exe' `
        -ArgumentList @('/trustlevel:0x20000', (Format-ProcessArgument $inner)) `
        -Wait -PassThru -WindowStyle Hidden -ErrorAction Stop
    if ($runas.ExitCode -ne 0) {
        throw "runas /trustlevel exited $($runas.ExitCode)"
    }

    # The step writes its own pid into the empty pid.txt created for it. The file is
    # writable by the unelevated step, so only accept the pid of a host process that
    # started after the launch.
    $childPid = $null
    $deadline = $launched.AddSeconds(60)
    while ($null -eq $childPid) {
        if (Test-Path -LiteralPath $pidFile) {
            try {
                $text = Get-Content -LiteralPath $pidFile -Raw -Encoding ASCII
                if ($text -match '^\s*(\d{1,9})\s*$') {
                    $candidate = Get-Process -Id ([int]$Matches[1]) -ErrorAction Stop
                    if ($candidate.Path -eq $script:HostExe -and $candidate.StartTime -ge $launched.AddSeconds(-5)) {
                        $childPid = $candidate.Id
                    }
                }
            }
            catch {
                Write-Verbose "pid.txt not usable yet: $($_.Exception.Message)"
            }
        }
        if ($null -eq $childPid) {
            if ((Get-Date) -gt $deadline) {
                throw 'unelevated step window did not start within 60s'
            }
            Start-Sleep -Milliseconds 500
        }
    }

    $timeoutAt = $launched.AddMinutes($TimeoutMinutes)
    while ((Get-Item -LiteralPath $resultFile -Force).Length -eq 0) {
        if (-not (Get-Process -Id $childPid -ErrorAction SilentlyContinue)) {
            return $false
        }
        if ((Get-Date) -gt $timeoutAt) {
            Invoke-ProcessTreeKill -ProcessId $childPid
            return $true
        }
        Start-Sleep -Seconds 1
    }
    # result.json is written just before the window pauses/closes; let it exit.
    Get-Process -Id $childPid -ErrorAction SilentlyContinue | Wait-Process -Timeout 60 -ErrorAction SilentlyContinue
    return $false
}

function Open-StepWindow {
    # Orchestrator side: launch one step in its own console window without
    # waiting for it, and return what Complete-StepWindow needs. The unelevated
    # path does block until its step ends, so give such a step a stage of its own.
    param(
        [Parameter(Mandatory)] [ValidateScript({ $script:StepTitles.ContainsKey($_) })] [string] $Step,
        [Parameter(Mandatory)] [int] $Order,
        [Parameter(Mandatory)] [string] $Ordinal,
        [switch] $Unelevated
    )

    $stepDir = Join-Path $script:RunDir $Step
    $runUnelevated = $Unelevated -and $script:IsAdmin
    $timeoutMinutes = $script:StepTimeoutMinutes[$Step]

    $childArgs = @(
        '-NoProfile'
        '-ExecutionPolicy'
        'Bypass'
        '-File'
        (Format-ProcessArgument $script:SelfPath)
        '-RunStep'
        $Step
        '-RunDir'
        (Format-ProcessArgument $script:RunDir)
        '-Nonce'
        $script:Nonce
    )

    $start = Get-Date
    $process = $null
    $timedOut = $false
    $launchError = $null
    try {
        Initialize-StepDirectory -StepDir $stepDir -UserWritable:$runUnelevated
        if ($runUnelevated) {
            $timedOut = Invoke-UnelevatedStepWindow -ChildArgs $childArgs -StepDir $stepDir -TimeoutMinutes $timeoutMinutes
        }
        else {
            $process = Start-Process -FilePath $script:HostExe -ArgumentList $childArgs -PassThru -ErrorAction Stop
            # Cache the handle now: without it .ExitCode reads empty once the
            # process has exited.
            $null = $process.Handle
        }
    }
    catch {
        $launchError = "could not launch step window: $($_.Exception.Message)"
    }

    return [pscustomobject]@{
        Name           = $script:StepTitles[$Step]
        Order          = $Order
        Ordinal        = $Ordinal
        ResultFile     = Join-Path $stepDir 'result.json'
        Process        = $process
        Start          = $start
        LaunchError    = $launchError
        TimeoutMinutes = $timeoutMinutes
        TimedOut       = $timedOut
    }
}

function Complete-StepWindow {
    # Orchestrator side: fold the result a finished step wrote into $script:Results.
    param(
        [Parameter(Mandatory)] $Run
    )

    $span = (Get-Date) - $Run.Start
    $duration = '{0:hh\:mm\:ss}' -f $span
    $ordinal = $Run.Ordinal

    if ($Run.LaunchError) {
        Write-Warning "$ordinal - FAILED  $($Run.LaunchError)"
        $script:Results.Add([pscustomobject]@{ Order = $Run.Order; Step = $Run.Name; Status = 'FAIL'; Duration = $duration; Detail = $Run.LaunchError })
        return
    }

    if ($Run.TimedOut) {
        $detail = "timed out after $($Run.TimeoutMinutes) min; the step window was stopped"
        Write-Warning "$ordinal - WARN  ($duration)  $detail"
        $script:Results.Add([pscustomobject]@{ Order = $Run.Order; Step = $Run.Name; Status = 'WARN'; Duration = $duration; Detail = $detail })
        return
    }

    $result = Read-StepResult -Path $Run.ResultFile
    if ($null -eq $result) {
        $exitText = if ($Run.Process) { [string]$Run.Process.ExitCode } else { 'unknown' }
        $detail = "step window exited without a valid result (exit code $exitText)"
        Write-Warning "$ordinal - FAILED  ($duration)  $detail"
        $script:Results.Add([pscustomobject]@{ Order = $Run.Order; Step = $Run.Name; Status = 'FAIL'; Duration = $duration; Detail = $detail })
        return
    }

    if ($result.RebootRequired) {
        $script:RebootRequired = $true
    }
    $status = $result.Status
    $detail = $result.Detail

    $line = "$ordinal - $status  ($duration)  $detail"
    if ($status -eq 'OK') {
        Write-Output $line
    }
    else {
        Write-Warning $line
    }
    $script:Results.Add([pscustomobject]@{ Order = $Run.Order; Step = $Run.Name; Status = $status; Duration = $duration; Detail = $detail })
}

function Invoke-StepStage {
    param(
        [Parameter(Mandatory)] [hashtable[]] $Lanes
    )

    $laneStates = @(
        foreach ($lane in $Lanes) {
            [pscustomobject]@{
                Pending = [System.Collections.Generic.Queue[hashtable]]::new([hashtable[]]$lane.Steps)
                Run     = $null
            }
        }
    )

    while ($true) {
        $active = $false
        foreach ($laneState in $laneStates) {
            $run = $laneState.Run
            if ($run -and $null -ne $run.Process -and -not $run.Process.HasExited -and
                ((Get-Date) - $run.Start).TotalMinutes -gt $run.TimeoutMinutes) {
                Invoke-ProcessTreeKill -ProcessId $run.Process.Id
                $run.TimedOut = $true
            }
            if ($run -and ($null -eq $run.Process -or $run.TimedOut -or $run.Process.HasExited)) {
                Complete-StepWindow -Run $run
                $laneState.Run = $null
            }
            if (-not $laneState.Run -and $laneState.Pending.Count -gt 0) {
                $planned = $laneState.Pending.Dequeue()
                $script:StepsStarted++
                $ordinal = '[{0}/{1}] {2}' -f $script:StepsStarted, $script:StepCount, $script:StepTitles[$planned.Step]
                Write-Output "$ordinal - running in a separate window..."
                $laneState.Run = Open-StepWindow @planned -Order $script:StepsStarted -Ordinal $ordinal
            }
            if ($laneState.Run) {
                $active = $true
            }
        }
        if (-not $active) {
            return
        }
        Start-Sleep -Seconds 1
    }
}

function Disable-ConsoleQuickEdit {
    # A stray click in a QuickEdit console freezes its output until Enter/Esc, so a step
    # looks hung; turn QuickEdit off for this window (non-fatal).
    try {
        if (-not ('MaintenanceConsole' -as [type])) {
            Add-Type -Namespace '' -Name 'MaintenanceConsole' -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)] public static extern System.IntPtr GetStdHandle(int nStdHandle);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetConsoleMode(System.IntPtr hConsole, out uint mode);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool SetConsoleMode(System.IntPtr hConsole, uint mode);
'@
        }
        $handle = [MaintenanceConsole]::GetStdHandle(-10)   # STD_INPUT_HANDLE
        $mode = [uint32]0
        if ([MaintenanceConsole]::GetConsoleMode($handle, [ref]$mode)) {
            # Clear ENABLE_QUICK_EDIT_MODE (0x40); ENABLE_EXTENDED_FLAGS (0x80) makes it apply.
            [void][MaintenanceConsole]::SetConsoleMode($handle, ($mode -band (-bnot [uint32]0x40)) -bor 0x80)
        }
    }
    catch {
        Write-Verbose "Could not disable QuickEdit: $($_.Exception.Message)"
    }
}

function Invoke-MaintenanceStep {
    param(
        [Parameter(Mandatory)] [ValidateScript({ $script:StepTitles.ContainsKey($_) })] [string] $Step,
        [Parameter(Mandatory)] [string] $RunDir
    )

    $title = $script:StepTitles[$Step]
    Disable-ConsoleQuickEdit

    # The orchestrator created the step folder (and its nonce); do not follow a link there.
    $stepDir = Join-Path $RunDir $Step
    Assert-NotReparsePoint -Path $stepDir
    # Written in place: an unelevated step may modify only the files made for it.
    Set-Content -LiteralPath (Join-Path $stepDir 'pid.txt') -Value $PID -Encoding ASCII

    try {
        $Host.UI.RawUI.WindowTitle = "maintenance: $title"
    }
    catch {
        Write-Verbose "Could not set window title: $($_.Exception.Message)"
    }

    $transcribing = $false
    try {
        Start-Transcript -LiteralPath (Join-Path $stepDir 'output.log') -Force | Out-Null
        $transcribing = $true
    }
    catch {
        Write-Verbose "Transcript unavailable: $($_.Exception.Message)"
    }

    Write-Output ('=' * 72)
    Write-Output "  $title   -   $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
    Write-Output ('=' * 72)

    $script:StepDetail = ''
    $script:StepStatus = 'OK'
    $script:RebootRequired = $false
    $status = 'OK'
    $detail = ''
    try {
        switch ($Step) {
            'WindowsUpdate' { Invoke-WindowsUpdate }
            'DriverUpdate' { Invoke-DriverUpdate }
            'Winget' { Invoke-WingetUpgrade -Scope User }
            'WingetSystem' { Invoke-WingetUpgrade -Scope System }
            'Integrity' { Invoke-IntegrityRepair -StepDir $stepDir }
            'DiskCleanup' { Invoke-DiskCleanup -SagerunProfile $script:SagerunProfile -RunDir $RunDir }
            'WslCompact' { Invoke-WslCompaction }
            'HealthCheck' { Invoke-HealthCheck }
            'DefragHdd' { Invoke-VolumeOptimization -Media Hdd }
            'OptimizeOther' { Invoke-VolumeOptimization -Media Other }
            'Defender' { Invoke-DefenderMaintenance }
        }
        $status = $script:StepStatus
        $detail = $script:StepDetail
    }
    catch {
        $status = 'FAIL'
        $detail = $_.Exception.Message
        Write-Warning "FAILED: $detail"
    }

    if ($transcribing) {
        try {
            Stop-Transcript | Out-Null
        }
        catch {
            Write-Verbose "Stop-Transcript: $($_.Exception.Message)"
        }
    }

    $payload = [pscustomobject]@{
        Step           = $Step
        Status         = $status
        Detail         = $detail
        RebootRequired = [bool]$script:RebootRequired
    }
    try {
        $payload | ConvertTo-Json -Compress |
            Set-Content -LiteralPath (Join-Path $stepDir 'result.json') -Encoding UTF8
    }
    catch {
        Write-Warning "Could not write result.json: $($_.Exception.Message)"
    }

    Write-Output ''
    Write-Output ('-' * 72)
    switch ($status) {
        'OK' { Write-Output "Step complete: $detail" }
        'SKIP' { Write-Output "Step skipped: $detail" }
        'WARN' { Write-Warning "Step finished with warnings: $detail" }
        default { Write-Warning "Step failed: $detail" }
    }

    # Never wait for a keypress: the outcome is in the orchestrator's summary
    # and this step's output.log. Linger briefly so the result is glanceable.
    Start-Sleep -Seconds 3

    if ($status -eq 'FAIL') {
        exit 1
    }
    exit 0
}

function Invoke-RunRetention {
    param(
        [Parameter(Mandatory)] [string] $Root,
        [Parameter(Mandatory)] [int] $Keep
    )

    $runs = @(
        Get-ChildItem -LiteralPath $Root -Directory -ErrorAction Stop |
            Where-Object { $_.Name -match '^\d{8}_\d{6}$' } |
            Sort-Object -Property Name -Descending
    )
    foreach ($oldRun in @($runs | Select-Object -Skip $Keep)) {
        if ($oldRun.Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint)) {
            Write-Warning "Not deleting $($oldRun.FullName): it is a reparse point."
            continue
        }
        try {
            Invoke-DirectoryRemoval -Path $oldRun.FullName
        }
        catch {
            Write-Warning "Could not delete old run directory $($oldRun.FullName): $($_.Exception.Message)"
        }
    }
}

function Test-PendingReboot {
    foreach ($key in @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
        )) {
        if (Test-Path -LiteralPath $key) {
            return $true
        }
    }
    return $false
}

function Get-PropertyValue {
    # StrictMode-safe: $null when the object lacks the property.
    param(
        [Parameter(Mandatory)] [AllowNull()] $InputObject,
        [Parameter(Mandatory)] [string] $Name
    )

    if ($null -eq $InputObject) {
        return $null
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($property) {
        return $property.Value
    }
    return $null
}

function Format-ByteSize {
    param(
        [Parameter(Mandatory)] [double] $Bytes
    )

    $magnitude = [math]::Abs($Bytes)
    $sign = if ($Bytes -lt 0) { '-' } else { '' }
    if ($magnitude -ge 1GB) {
        return ('{0}{1:N1} GB' -f $sign, ($magnitude / 1GB))
    }
    if ($magnitude -ge 1MB) {
        return ('{0}{1:N0} MB' -f $sign, ($magnitude / 1MB))
    }
    return ('{0}{1:N0} KB' -f $sign, ($magnitude / 1KB))
}

function Format-WrappedLine {
    param(
        [Parameter(Mandatory)] [string] $Text,
        [int] $Width = 76,
        [string] $FirstIndent = '  - ',
        [string] $NextIndent = '    '
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    $current = $FirstIndent
    $lineIsEmpty = $true
    foreach ($word in ($Text -split '\s+')) {
        if ($word -eq '') {
            continue
        }
        if ($lineIsEmpty) {
            $current += $word
            $lineIsEmpty = $false
        }
        elseif (($current.Length + 1 + $word.Length) -gt $Width) {
            $lines.Add($current)
            $current = $NextIndent + $word
        }
        else {
            $current += " $word"
        }
    }
    $lines.Add($current)
    return $lines.ToArray()
}

function Get-FixedVolumeSpace {
    $space = @{}
    try {
        $volumes = @(
            Get-Volume -ErrorAction Stop |
                Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' }
        )
        foreach ($volume in $volumes) {
            $space[[string]$volume.DriveLetter] = [pscustomobject]@{
                Free = [int64]$volume.SizeRemaining
                Size = [int64]$volume.Size
            }
        }
    }
    catch {
        Write-Verbose "Could not read volume free space: $($_.Exception.Message)"
    }
    return $space
}

function Get-VolumeDiskInfo {
    # One partition/disk lookup per volume. Health and MediaType are $null when
    # unknown (e.g. Storage Spaces); callers treat unknown health as "go ahead".
    param(
        [Parameter(Mandatory)] [string] $DriveLetter
    )

    $health = $null
    $mediaType = $null
    try {
        $disk = Get-Partition -DriveLetter $DriveLetter -ErrorAction Stop |
            Get-Disk -ErrorAction Stop |
            Select-Object -First 1
        if ($disk) {
            $health = [string]$disk.HealthStatus
            $physical = Get-PhysicalDisk -ErrorAction Stop |
                Where-Object { [string]$_.DeviceId -eq [string]$disk.Number } |
                Select-Object -First 1
            if ($physical) {
                $mediaType = [string]$physical.MediaType
            }
        }
    }
    catch {
        Write-Verbose "Could not determine the disk of ${DriveLetter}: $($_.Exception.Message)"
    }
    return [pscustomobject]@{ Health = $health; MediaType = $mediaType }
}

function Get-WslInventory {
    # Distros registered for the current user. Registry read errors are warned
    # about and added to $ReadErrors so the caller can report them.
    param(
        [System.Collections.Generic.List[string]] $ReadErrors
    )

    $root = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
    if (-not (Test-Path -LiteralPath $root)) {
        return @()
    }

    $found = [System.Collections.Generic.List[psobject]]::new()
    try {
        $keys = @(Get-ChildItem -LiteralPath $root -ErrorAction Stop)
    }
    catch {
        Write-Warning "Could not read the WSL registry key ${root}: $($_.Exception.Message)"
        if ($null -ne $ReadErrors) {
            $ReadErrors.Add("WSL registry key unreadable ($($_.Exception.Message))")
        }
        return @()
    }
    foreach ($key in $keys) {
        try {
            $item = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop
        }
        catch {
            Write-Warning "Could not read WSL registry entry $($key.PSChildName): $($_.Exception.Message)"
            if ($null -ne $ReadErrors) {
                $ReadErrors.Add("WSL registry entry $($key.PSChildName) unreadable")
            }
            continue
        }
        $name = Get-PropertyValue -InputObject $item -Name 'DistributionName'
        $base = Get-PropertyValue -InputObject $item -Name 'BasePath'
        if (-not $name -or -not $base) {
            continue
        }
        $vhdName = Get-PropertyValue -InputObject $item -Name 'VhdFileName'
        if (-not $vhdName) {
            $vhdName = 'ext4.vhdx'
        }
        $version = Get-PropertyValue -InputObject $item -Name 'Version'
        # BasePath is stored with a "\\?\" long-path prefix; drop it.
        $basePath = ([string]$base) -replace '^\\\\\?\\', ''
        $found.Add([pscustomobject]@{
                Name    = [string]$name
                Version = if ($null -eq $version) { 0 } else { [int]$version }
                VhdPath = Join-Path -Path $basePath -ChildPath ([string]$vhdName)
            })
    }
    return $found.ToArray()
}

function Test-FileLocked {
    # Fail closed: a file that cannot be opened exclusively counts as locked.
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $stream = $null
    try {
        $stream = [System.IO.File]::Open(
            $Path,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None)
        return $false
    }
    catch {
        Write-Verbose "Could not open exclusively (${Path}): $($_.Exception.Message)"
        return $true
    }
    finally {
        if ($stream) {
            $stream.Dispose()
        }
    }
}

function Get-MaintenancePlan {
    # What this run is about to do, grouped by how much it can hurt.
    $destructive = [System.Collections.Generic.List[string]]::new()
    $disruptive = [System.Collections.Generic.List[string]]::new()
    $other = [System.Collections.Generic.List[string]]::new()

    $disruptive.Add('winget upgrade --all: upgrades every installed app. An app that is running may be closed or restarted by its installer, and a failed upgrade can leave an app broken until reinstalled.')

    # wsl --shutdown comes from two places: the compaction step (needs the
    # Hyper-V module, otherwise it skips itself before shutting anything down)
    # and winget upgrading Microsoft.WSL.
    $wslPresent = [bool](Get-Command -Name wsl.exe -CommandType Application -ErrorAction SilentlyContinue)
    $canCompact = [bool](Get-Command -Name Optimize-VHD -ErrorAction SilentlyContinue)
    $shutdownSources = [System.Collections.Generic.List[string]]::new()
    if ($canCompact) {
        $shutdownSources.Add('the WSL disk compaction step')
    }
    $shutdownSources.Add('winget if it upgrades Microsoft.WSL')
    if ($wslPresent) {
        $distros = @(Get-WslInventory)
        $distroText = if ($distros.Count -gt 0) {
            'Registered distros: ' + (($distros | ForEach-Object { $_.Name }) -join ', ') + '.'
        }
        else {
            'No distros are registered for this user.'
        }
        $runningText = if (Test-WslRunning) { 'WSL is running right now.' } else { 'WSL is not running right now.' }
        $dockerText = if (Get-Process -Name 'Docker Desktop' -ErrorAction SilentlyContinue) {
            ' Docker Desktop is running and will lose its WSL backend.'
        }
        else {
            ''
        }
        $disruptive.Add("wsl --shutdown (run by $($shutdownSources -join ' and ')): every running WSL distro is terminated immediately - unsaved work, running processes, containers, and remote sessions (VS Code, SSH) inside WSL are lost, including the terminal this script may have been started from if that is a WSL shell. $distroText $runningText$dockerText")
    }
    if ($canCompact -and $wslPresent) {
        $disruptive.Add('WSL disk compaction: each distro disk (.vhdx) is trimmed and then compacted with Optimize-VHD while WSL is stopped, and WSL is left stopped afterwards. A power loss or crash mid-compaction can corrupt a distro disk - back up anything irreplaceable first (wsl --export).')
    }
    elseif ($wslPresent) {
        $other.Add('WSL disk compaction will be skipped: the Hyper-V PowerShell module (Optimize-VHD) is not installed.')
    }
    $destructive.Add('Disk Cleanup on every fixed drive: empties the Recycle Bin and deletes temp files, thumbnails, Delivery Optimization and Windows Update leftovers. Not touched: the Downloads folder, previous Windows installation(s), device driver packages, Windows ESD files, crash dumps, Windows error reports and language packs.')
    $destructive.Add('DISM component store cleanup: removes superseded Windows component versions to free WinSxS space; they cannot be restored afterwards. Skipped if the system file repair step fails.')
    $destructive.Add('Microsoft Defender: threats still active after the quick scan are quarantined or removed (Remove-MpThreat; Defender picks the action), which can delete the affected files.')
    $disruptive.Add('Driver updates: may replace graphics / network / storage drivers - the screen or network can drop briefly and a faulty driver can misbehave (a restore point is created first).')
    $other.Add('Windows Update: installs OS updates plus Office and other Microsoft product updates (registers the Microsoft Update service if it is not already - the "Receive updates for other Microsoft products" setting). A reboot may be needed afterwards; this script never reboots.')
    $other.Add('System file repair: DISM RestoreHealth and sfc /scannow replace damaged Windows files with good copies (RestoreHealth may download them from Windows Update).')
    $other.Add('Health check: read-only disk / filesystem / event-log report (nothing is repaired).')
    $other.Add('Optimize volumes: defrag on HDDs, retrim on SSDs.')
    $other.Add('Microsoft Defender: signature update, a quick scan, then a full scan (can take hours).')
    $other.Add('A System Restore point is created first (skipped by Windows if System Protection is off or one was made in the last 24 hours).')
    $other.Add('Expect heavy CPU and disk use for a long while (DISM, Disk Cleanup, optimize, Defender). Each step runs in its own console window, some of them at the same time, and after this question the run needs no further input.')

    return [pscustomobject]@{
        Destructive = $destructive.ToArray()
        Disruptive  = $disruptive.ToArray()
        Other       = $other.ToArray()
    }
}

function Show-MaintenancePlan {
    # Prints the plan from Get-MaintenancePlan, grouped by how much each part
    # can hurt, before the confirmation prompt.
    param(
        [Parameter(Mandatory)] $Plan
    )

    Write-Output ('=' * 72)
    Write-Output '  Windows maintenance - what this run will do'
    Write-Output ('=' * 72)

    $sections = @(
        @{ Title = 'DESTRUCTIVE (cannot be undone)'; Items = @($Plan.Destructive) }
        @{ Title = 'DISRUPTIVE (interrupts running work)'; Items = @($Plan.Disruptive) }
        @{ Title = 'ALSO CHANGES / RUNS'; Items = @($Plan.Other) }
    )
    foreach ($section in $sections) {
        if ($section.Items.Count -eq 0) {
            continue
        }
        Write-Output ''
        Write-Output $section.Title
        foreach ($item in $section.Items) {
            Write-Output (Format-WrappedLine -Text $item)
        }
    }
    Write-Output ''
}

function Test-MaintenanceConsent {
    # True only for an explicit y / yes. Anything else - including no answer or
    # a session that cannot prompt - declines.
    if (-not [Environment]::UserInteractive) {
        Write-Warning 'Not an interactive session - cannot ask for confirmation, so nothing was changed.'
        return $false
    }

    $answer = $null
    try {
        $answer = Read-Host 'Proceed with all of the above? [y/N]'
    }
    catch {
        Write-Warning "Could not read an answer ($($_.Exception.Message)) - nothing was changed."
        return $false
    }
    if ([string]::IsNullOrWhiteSpace($answer)) {
        return $false
    }
    return ($answer.Trim() -match '^(y|yes)$')
}

function Invoke-Preflight {
    # Cheap sanity checks before anything changes. Warnings only - nothing
    # here blocks the run.
    param(
        [Parameter(Mandatory)] [hashtable] $Space
    )

    if (Test-PendingReboot) {
        Write-Warning 'A reboot is already pending (from an earlier update). DISM / component cleanup and updates can fail or do nothing until it is done - consider rebooting first and re-running.'
    }

    foreach ($letter in ($Space.Keys | Sort-Object)) {
        $volume = $Space[$letter]
        if ($volume.Size -le 0) {
            continue
        }
        $percentFree = 100 * $volume.Free / $volume.Size
        if ($percentFree -lt 10) {
            Write-Warning ('{0}: has only {1:N0}% free ({2} of {3}) - nearly-full volumes slow down, especially SSDs.' -f
                $letter, $percentFree, (Format-ByteSize $volume.Free), (Format-ByteSize $volume.Size))
        }
    }
}

function Invoke-RestorePoint {
    # Best-effort safety net via the SystemRestore WMI class (works in pwsh, unlike
    # Checkpoint-Computer). Windows silently declines in some cases, so look for the point afterwards.
    $description = 'windows_maintenance {0}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm')
    try {
        $created = Invoke-CimMethod -Namespace 'root/default' -ClassName 'SystemRestore' -MethodName 'CreateRestorePoint' `
            -Arguments @{ Description = $description; RestorePointType = [uint32]12; EventType = [uint32]100 } `
            -ErrorAction Stop
    }
    catch {
        Write-Warning "Restore point not created: $($_.Exception.Message)"
        return
    }
    if ($created.ReturnValue -ne 0) {
        Write-Warning "Restore point not created: CreateRestorePoint returned $($created.ReturnValue). Continuing without a fresh one."
        return
    }

    $latest = Get-CimInstance -Namespace 'root/default' -ClassName 'SystemRestore' -ErrorAction SilentlyContinue |
        Sort-Object -Property SequenceNumber -Descending |
        Select-Object -First 1
    if ($latest -and $latest.Description -eq $description) {
        Write-Output "Restore point created: $description"
    }
    else {
        Write-Warning 'No new restore point was created (System Protection is off for the system drive, or Windows already made one in the last 24 hours). Continuing without a fresh one.'
    }
}

function Initialize-PSWindowsUpdate {
    # Loads PSWindowsUpdate 2.2.1.5. The step runs elevated, so the module is
    # installed for all users (a user-writable module path would be code run as
    # Administrator) and imported by its manifest path under Program Files.
    $version = [version]'2.2.1.5'
    $manifest = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) "WindowsPowerShell\Modules\PSWindowsUpdate\$version\PSWindowsUpdate.psd1"

    if (-not (Test-Path -LiteralPath $manifest)) {
        Write-Output "PSWindowsUpdate $version not present; installing it for all users from the PowerShell Gallery..."

        # Older Windows 10 builds still negotiate TLS 1.0/1.1 by default and the
        # Gallery refuses those - force at least TLS 1.2 for this session.
        try {
            [Net.ServicePointManager]::SecurityProtocol =
                [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        }
        catch {
            Write-Verbose "Could not raise SecurityProtocol to TLS 1.2: $($_.Exception.Message)"
        }

        $nuget = Get-PackageProvider -Name NuGet -ErrorAction SilentlyContinue
        if (-not $nuget -or $nuget.Version -lt [version]'2.8.5.201') {
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope AllUsers | Out-Null
        }

        Install-Module -Name PSWindowsUpdate -RequiredVersion $version -Scope AllUsers -Force -AllowClobber -Repository PSGallery
    }

    Import-Module -Name $manifest -Force
}

function Initialize-MicrosoftUpdateService {
    # Registers the Microsoft Update service so -MicrosoftUpdate can search it; warns and
    # returns $false on failure. Progress goes to the information stream: Write-Output would
    # become part of the return value.
    $microsoftUpdateId = '7971f918-a847-4430-9279-4a52d1efe18d'
    try {
        $registered = @(
            Get-WUServiceManager -ErrorAction Stop |
                Where-Object { [string]$_.ServiceID -eq $microsoftUpdateId }
        )
        if ($registered.Count -eq 0) {
            Write-Information -InformationAction Continue -MessageData 'Registering the Microsoft Update service (updates for Office and other Microsoft products)...'
            Add-WUServiceManager -ServiceID $microsoftUpdateId -Confirm:$false -ErrorAction Stop | Out-Null
        }
        return $true
    }
    catch {
        Write-Warning "Microsoft Update service unavailable ($($_.Exception.Message)); continuing with Windows Update only."
        return $false
    }
}

function Resolve-UpdateOutcome {
    # Counts updates by each one's final result (Result / ResultCode from
    # PSWindowsUpdate, or the installed flag in Status), not by how many rows were
    # returned: -Install emits one row per update per stage (Accepted, Downloaded,
    # Installed or Failed), so only the last row of each update counts.
    # All failed: FAIL. Some failed or not installed: WARN.
    param(
        [AllowEmptyCollection()] [object[]] $Applied,
        [Parameter(Mandatory)] [string] $Noun
    )

    $installed = 0
    $failed = [System.Collections.Generic.List[string]]::new()
    $notInstalled = [System.Collections.Generic.List[string]]::new()
    $latest = [ordered]@{}
    foreach ($row in @($Applied | Where-Object { $_.PSObject.Properties['Title'] })) {
        $key = [string](Get-PropertyValue -InputObject $row -Name 'KB')
        if ($key -eq '') {
            $key = [string](Get-PropertyValue -InputObject $row -Name 'Title')
        }
        $latest[$key] = $row
    }
    foreach ($update in $latest.Values) {
        $result = [string](Get-PropertyValue -InputObject $update -Name 'Result')
        $code = [string](Get-PropertyValue -InputObject $update -Name 'ResultCode')
        $flags = [string](Get-PropertyValue -InputObject $update -Name 'Status')
        $title = [string](Get-PropertyValue -InputObject $update -Name 'Title')
        if ($result -match 'Fail|Abort|Error' -or @('3', '4', '5') -contains $code) {
            $failed.Add($title)
        }
        elseif ($result -match 'Installed' -or $code -eq '2' -or ($result -eq '' -and $code -eq '' -and $flags -match '^.I')) {
            $installed++
        }
        else {
            $notInstalled.Add($title)
        }
    }

    $detail = "$installed $Noun(s) installed"
    if ($failed.Count -gt 0) {
        $detail += "; $($failed.Count) failed: $($failed -join ', ')"
    }
    if ($notInstalled.Count -gt 0) {
        $detail += "; $($notInstalled.Count) not installed: $($notInstalled -join ', ')"
    }
    if (Test-PendingReboot) {
        $script:RebootRequired = $true
        $detail += '; REBOOT REQUIRED'
    }
    $script:StepDetail = $detail

    if ($failed.Count -gt 0 -and $installed -eq 0) {
        throw $detail
    }
    if ($failed.Count -gt 0 -or $notInstalled.Count -gt 0) {
        $script:StepStatus = 'WARN'
    }
}

function Invoke-WindowsUpdate {
    # Installs software updates, plus Office and other Microsoft products when
    # the Microsoft Update service is usable. Drivers are left to the driver-update step.
    Initialize-PSWindowsUpdate

    # -UpdateType Software keeps drivers out; the driver step installs them.
    $updateArgs = @{
        UpdateType   = 'Software'
        AcceptAll    = $true
        Install      = $true
        IgnoreReboot = $true
        Confirm      = $false
        Verbose      = $true
        ErrorAction  = 'Stop'
    }
    if (Initialize-MicrosoftUpdateService) {
        $updateArgs['MicrosoftUpdate'] = $true
    }
    $applied = @(Get-WindowsUpdate @updateArgs)

    if ($applied.Count -gt 0) {
        $applied |
            Select-Object -Property Status, Result, KB, Size, Title |
            Format-Table -AutoSize |
            Out-String |
            Write-Output
    }
    else {
        Write-Output 'No applicable updates.'
    }
    Resolve-UpdateOutcome -Applied $applied -Noun 'update'
}

function Invoke-DriverUpdate {
    Initialize-PSWindowsUpdate

    $applied = @(
        Get-WindowsUpdate -UpdateType Driver -AcceptAll -Install -IgnoreReboot `
            -Confirm:$false -Verbose -ErrorAction Stop
    )

    if ($applied.Count -gt 0) {
        $applied |
            Select-Object -Property Status, Result, KB, Size, Title |
            Format-Table -AutoSize |
            Out-String |
            Write-Output
    }
    else {
        Write-Output 'No applicable driver updates.'
    }
    Resolve-UpdateOutcome -Applied $applied -Noun 'driver update'
}

function Resolve-Winget {
    # Full path of winget.exe, or $null when winget is not installed. Elevated, only the
    # App Installer package under Program Files is used: the PATH alias lives in the
    # user-writable %LOCALAPPDATA%\Microsoft\WindowsApps.
    if (-not $script:IsAdmin) {
        $command = Get-Command -Name winget.exe -CommandType Application -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($command) {
            return $command.Source
        }
    }

    try {
        $package = Get-ChildItem -LiteralPath (Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'WindowsApps') `
            -Filter 'Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe' -Directory -ErrorAction Stop |
            Sort-Object -Property { [version](($_.Name -split '_')[1]) } -Descending |
            Select-Object -First 1
        if ($package) {
            $exe = Join-Path $package.FullName 'winget.exe'
            if (Test-Path -LiteralPath $exe) {
                return $exe
            }
        }
    }
    catch {
        Write-Verbose "WindowsApps fallback lookup failed: $($_.Exception.Message)"
    }
    return $null
}

function Get-WslRunningDistro {
    # Names of the running WSL distributions, from "wsl --list --running --quiet"
    # and its exit code (no wsl.exe message text is parsed). wsl.exe writes UTF-16LE.
    $wsl = Get-Command -Name wsl.exe -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $wsl) {
        return @()
    }

    $previousEncoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::Unicode
        $listed = & $wsl.Source --list --running --quiet 2>$null
        $code = $LASTEXITCODE
    }
    catch {
        Write-Verbose "Could not list running WSL distributions: $($_.Exception.Message)"
        return @()
    }
    finally {
        [Console]::OutputEncoding = $previousEncoding
    }
    if ($code -ne 0) {
        return @()
    }

    $names = @(
        foreach ($line in @($listed)) {
            $name = ([string]$line -replace "`0", '').Trim()
            if ($name -ne '') {
                $name
            }
        }
    )
    return $names
}

function Test-WslRunning {
    # True if a WSL distribution is currently running.
    # The WSL2 utility VM process is present only while a distro is up - a
    # locale-independent signal that does not depend on wsl.exe output.
    if (Get-Process -Name 'vmmemWSL' -ErrorAction SilentlyContinue) {
        return $true
    }
    return (@(Get-WslRunningDistro).Count -gt 0)
}

function Add-WingetPin {
    # Pins a package so "upgrade --all" skips it (winget has no --exclude).
    # Returns 'Added' (this call created the pin), 'Existing' (already pinned, left
    # alone) or 'Failed'.
    param(
        [Parameter(Mandatory)] [string] $Winget,
        [Parameter(Mandatory)] [string] $Id
    )

    $pins = & $Winget pin list --id $Id --exact --accept-source-agreements --disable-interactivity 2>$null
    $listCode = $LASTEXITCODE
    if ($listCode -eq 0 -and ($pins -join "`n") -match [regex]::Escape($Id)) {
        return 'Existing'
    }
    if ($listCode -ne 0) {
        # Cannot tell whether a pin exists; try to add one. If it already existed the
        # add fails and the package is reported as unpinned (the safe direction).
        Write-Verbose "winget pin list exited $listCode for $Id"
    }

    & $Winget pin add --id $Id --exact --accept-source-agreements --disable-interactivity 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        return 'Added'
    }
    return 'Failed'
}

function Invoke-WingetUnpin {
    param(
        [Parameter(Mandatory)] [string] $Winget,
        [Parameter(Mandatory)] [string] $Id
    )

    & $Winget pin remove --id $Id --exact --accept-source-agreements --disable-interactivity 2>$null | Out-Null
    return ($LASTEXITCODE -eq 0)
}

function Get-WingetPinRecordPath {
    # Where a pass records the pins it added, to clean up after a killed run. The user pass
    # may run unelevated, so it uses the user's profile; the system pass uses ProgramData.
    param(
        [Parameter(Mandatory)] [ValidateSet('User', 'System')] [string] $Scope
    )

    $root = if ($Scope -eq 'System') { [Environment]::GetFolderPath('CommonApplicationData') } else { $env:LOCALAPPDATA }
    return Join-Path $root "windows_maintenance\winget_pins_$($Scope.ToLowerInvariant()).txt"
}

function Get-WingetPinRecord {
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return @()
    }
    return @(Get-Content -LiteralPath $Path -Encoding ASCII | Where-Object { $_ -match '^\w[\w.+-]*$' })
}

function Get-WingetIgnoreList {
    # One winget package Id per line of winget_ignore.txt next to this script. Blank lines,
    # whole-line "#" comments and trailing " # comment" text are ignored; a line that is
    # not a valid Id is warned about and skipped.
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return @()
    }

    $ids = [System.Collections.Generic.List[string]]::new()
    $lineNumber = 0
    foreach ($line in Get-Content -LiteralPath $Path -Encoding UTF8) {
        $lineNumber++
        $text = ($line -replace '\s+#.*$', '').Trim()
        if ($text -eq '' -or $text.StartsWith('#')) {
            continue
        }
        if ($text -notmatch '^\w[\w.+-]*$') {
            Write-Warning "${Path} line ${lineNumber} ignored: '$text' is not a valid winget package Id."
            continue
        }
        if ($ids -notcontains $text) {
            $ids.Add($text)
        }
    }
    return $ids.ToArray()
}

function Invoke-WingetUpgrade {
    # User pass: de-elevated, user scope. System pass: elevated, no scope filter.
    param(
        [Parameter(Mandatory)] [ValidateSet('User', 'System')] [string] $Scope
    )

    $winget = Resolve-Winget
    if (-not $winget) {
        throw 'winget (App Installer) not found. Install it from the Microsoft Store or https://aka.ms/getwinget.'
    }

    if ($Scope -eq 'User' -and $script:IsAdmin) {
        Write-Warning 'The user-scope pass is running elevated (could not de-elevate); user-scope packages may be installed as Administrator.'
    }
    if ($Scope -eq 'System' -and -not $script:IsAdmin) {
        throw 'The system pass needs Administrator.'
    }

    $wingetArgs = @(
        'upgrade'
        '--all'
        '--include-unknown'
        '--accept-source-agreements'
        '--accept-package-agreements'
        '--disable-interactivity'
    )
    if ($Scope -eq 'User') {
        $wingetArgs += @('--scope', 'user')
    }

    $ignoreFile = Join-Path $PSScriptRoot 'winget_ignore.txt'
    $configIgnoreList = @(Get-WingetIgnoreList -Path $ignoreFile)

    # Upgrading Microsoft.WSL runs "wsl --shutdown"; the up-front confirmation
    # already covered that, so the package is not held back.
    if (Test-WslRunning) {
        Write-Output "WSL is running and a WSL shutdown was approved for this run - Microsoft.WSL is not held back."
    }

    # An earlier run killed before it could unpin leaves its temporary pins behind.
    $pinRecord = Get-WingetPinRecordPath -Scope $Scope
    $leftoverPins = [System.Collections.Generic.List[string]]::new()
    foreach ($id in @(Get-WingetPinRecord -Path $pinRecord)) {
        Write-Output "Removing the temporary pin an earlier run left behind: $id"
        if (-not (Invoke-WingetUnpin -Winget $winget -Id $id)) {
            Write-Warning "Could not remove the leftover pin for $id; remove it with: winget pin remove --id $id"
            $leftoverPins.Add($id)
        }
    }
    if ($leftoverPins.Count -gt 0) {
        Set-Content -LiteralPath $pinRecord -Value $leftoverPins -Encoding ASCII
    }
    elseif (Test-Path -LiteralPath $pinRecord) {
        Remove-Item -LiteralPath $pinRecord -Force
    }

    # Ignored packages are pinned for the run; pins that already existed stay. If one
    # cannot be pinned, upgrade --all is skipped so it is never upgraded.
    $addedPins = [System.Collections.Generic.List[string]]::new()
    $unpinned = [System.Collections.Generic.List[string]]::new()
    $wingetOutput = $null
    $code = 0
    try {
        if ($configIgnoreList.Count -gt 0) {
            Write-Output "Skipping configured package(s) ($ignoreFile): $($configIgnoreList -join ', ')"
            New-Item -ItemType Directory -Path (Split-Path -Path $pinRecord -Parent) -Force | Out-Null
            foreach ($id in $configIgnoreList) {
                switch (Add-WingetPin -Winget $winget -Id $id) {
                    'Added' {
                        Add-Content -LiteralPath $pinRecord -Value $id -Encoding ASCII
                        $addedPins.Add($id)
                    }
                    'Failed' { $unpinned.Add($id) }
                }
            }
        }

        if ($unpinned.Count -eq 0) {
            Write-Output "$winget $($wingetArgs -join ' ')"
            # Tee so the output still shows in the window / transcript while we keep a
            # copy to count per-package failures from.
            & $winget @wingetArgs | Tee-Object -Variable wingetOutput
            $code = $LASTEXITCODE
        }
    }
    finally {
        $stillPinned = [System.Collections.Generic.List[string]]::new($leftoverPins)
        foreach ($id in $addedPins) {
            if (-not (Invoke-WingetUnpin -Winget $winget -Id $id)) {
                Write-Warning "Could not remove the temporary pin for $id; remove it with: winget pin remove --id $id"
                $stillPinned.Add($id)
            }
        }
        if ($stillPinned.Count -gt 0) {
            Set-Content -LiteralPath $pinRecord -Value $stillPinned -Encoding ASCII
        }
        elseif (Test-Path -LiteralPath $pinRecord) {
            Remove-Item -LiteralPath $pinRecord -Force
        }
    }

    if ($unpinned.Count -gt 0) {
        $script:StepStatus = 'WARN'
        $script:StepDetail = "could not pin $($unpinned -join ', ') (see $ignoreFile); skipped upgrade --all so they are not upgraded"
        Write-Warning $script:StepDetail
        return
    }

    # 0x8A15002B: nothing to upgrade. 0x8A15005F: a package needs an install
    # location, and winget stops before upgrading anything. 0x8A15002C: upgrade --all
    # attempted every package and at least one failed.
    $noApplicableUpgrades = -1978335189
    $installLocationRequired = -1978335137
    $updateAllHasFailure = -1978335188
    if ($code -eq 0) {
        $script:StepDetail = "winget upgrades applied"
        return
    }
    if ($code -eq $noApplicableUpgrades) {
        $script:StepDetail = "nothing to upgrade"
        return
    }
    if ($code -eq $installLocationRequired) {
        throw "winget upgraded nothing: a package needs an install location (named above). Add its Id to $ignoreFile."
    }

    # winget attempts every package. The user pass cannot upgrade machine-wide installs
    # (0x80070005 / 2147942405, 0x80073D28 / 2147958056); the system pass does, so those
    # are not failures here. The count comes from winget's English "installer failed" lines
    # when present; the verdict rests on the exit codes.
    $failures = @($wingetOutput | Where-Object { "$_" -match 'installer failed with exit code' })
    $needsAdmin = @()
    if ($Scope -eq 'User') {
        $needsAdmin = @($wingetOutput | Where-Object { "$_" -match '\b(2147942405|0x80070005|2147958056|0x80073d28)\b' })
    }
    if ($code -eq $updateAllHasFailure -or $failures.Count -gt 0) {
        $failedCount = [math]::Max(0, $failures.Count - $needsAdmin.Count)
        $adminNote = if ($needsAdmin.Count -gt 0) { "; $($needsAdmin.Count) need Administrator, left for the system pass" } else { '' }
        if ($failures.Count -gt 0 -and $failedCount -eq 0) {
            $script:StepDetail = "winget upgrades applied$adminNote"
            return
        }
        $script:StepStatus = 'WARN'
        if ($failures.Count -gt 0) {
            $script:StepDetail = "$failedCount package upgrade(s) failed; the rest were attempted$adminNote"
        }
        else {
            $script:StepDetail = "one or more package upgrades failed (see the winget output above); the rest were attempted$adminNote"
        }
        return
    }

    $hex = '0x{0:X8}' -f ($code -band 0xFFFFFFFF)
    throw "winget exited $code ($hex)."
}

function Get-SfcOutcome {
    # What sfc concluded, from the [SR] entries in CBS.log since $Since (locale-independent):
    # Clean, Repaired, Unrepairable or Unknown; "could not tell" is never reported as Clean.
    param(
        [Parameter(Mandatory)] [datetime] $Since
    )

    $cbsLog = Join-Path $env:SystemRoot 'Logs\CBS\CBS.log'
    if (-not (Test-Path -LiteralPath $cbsLog)) {
        return 'Unknown'
    }

    try {
        $entries = @(Select-String -LiteralPath $cbsLog -Pattern '\[SR\]' -ErrorAction Stop)
    }
    catch {
        Write-Verbose "Could not read ${cbsLog}: $($_.Exception.Message)"
        return 'Unknown'
    }

    $verifyComplete = $false
    $repaired = $false
    $unrepairable = $false
    foreach ($entry in $entries) {
        $line = $entry.Line
        # Lines start with an ISO timestamp: "2026-09-29 12:34:56, Info ...".
        if ($line.Length -lt 19) {
            continue
        }
        $stamp = [datetime]::MinValue
        if (-not [datetime]::TryParse($line.Substring(0, 19), [ref]$stamp)) {
            continue
        }
        if ($stamp -lt $Since) {
            continue
        }
        if ($line -match 'Verify complete') {
            $verifyComplete = $true
        }
        if ($line -match 'Cannot repair') {
            $unrepairable = $true
        }
        if ($line -match 'Repairing corrupted file|Repairing [1-9]\d* component') {
            $repaired = $true
        }
    }

    # "Repairing N components" is logged before a repair is attempted, so it does
    # not outweigh a "Cannot repair".
    if ($unrepairable) {
        return 'Unrepairable'
    }
    if ($repaired) {
        return 'Repaired'
    }
    if ($verifyComplete) {
        return 'Clean'
    }
    return 'Unknown'
}

function Save-DismLogTail {
    # Best-effort copy of the end of dism.log into the step's folder; true if written.
    param(
        [Parameter(Mandatory)] [string] $StepDir
    )

    try {
        $dismLog = Join-Path $env:SystemRoot 'Logs\DISM\dism.log'
        Get-Content -LiteralPath $dismLog -Tail 200 -ErrorAction Stop |
            Set-Content -LiteralPath (Join-Path $StepDir 'dism_tail.log') -Encoding UTF8 -ErrorAction Stop
        return $true
    }
    catch {
        Write-Verbose "Could not copy the end of dism.log: $($_.Exception.Message)"
        return $false
    }
}

function Invoke-IntegrityRepair {
    # DISM RestoreHealth, then sfc /scannow; unrepairable corruption fails it.
    param(
        [Parameter(Mandatory)] [string] $StepDir
    )

    $problems = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    $notes = [System.Collections.Generic.List[string]]::new()

    # RestoreHealth scans the component store and only repairs it when it is
    # damaged, so a separate ScanHealth pass would just double the runtime.
    $dism = Join-Path $env:SystemRoot 'System32\Dism.exe'
    Write-Output 'DISM /Online /Cleanup-Image /RestoreHealth ...'
    & $dism /Online /Cleanup-Image /RestoreHealth /NoRestart
    $dismCode = $LASTEXITCODE
    if ($dismCode -eq 0) {
        $notes.Add('component store OK')
    }
    elseif ($dismCode -eq 3010) {
        # 3010 = ERROR_SUCCESS_REBOOT_REQUIRED.
        $script:RebootRequired = $true
        $notes.Add('component store repaired (reboot required)')
    }
    else {
        $hex = '0x{0:X8}' -f ($dismCode -band 0xFFFFFFFF)
        $logNote = if (Save-DismLogTail -StepDir $StepDir) { '; end of dism.log saved as dism_tail.log' } else { '' }
        $problems.Add("DISM RestoreHealth failed (exit $hex$logNote)")
    }

    # sfc runs even if DISM failed - it reports on the live system files, which
    # is still worth knowing.
    $sfc = Join-Path $env:SystemRoot 'System32\sfc.exe'
    Write-Output ''
    Write-Output 'sfc /scannow ...'
    $sfcStart = Get-Date
    & $sfc /scannow
    $sfcCode = $LASTEXITCODE
    # CBS.log stamps are whole seconds, so a line from the first second of the run
    # would otherwise compare as older than $sfcStart.
    switch (Get-SfcOutcome -Since $sfcStart.AddSeconds(-2)) {
        'Clean' { $notes.Add('sfc found no integrity violations') }
        'Repaired' { $notes.Add('sfc repaired corrupt files') }
        'Unrepairable' { $problems.Add('sfc found corrupt files it could not repair (details in CBS.log)') }
        default { $warnings.Add("sfc result not recognised (exit $sfcCode) - check its output above / CBS.log") }
    }

    if ($problems.Count -gt 0) {
        throw ((@($problems) + @($warnings) + @($notes)) -join '; ')
    }
    if ($warnings.Count -gt 0) {
        $script:StepStatus = 'WARN'
        $script:StepDetail = (@($warnings) + @($notes)) -join '; '
        return
    }
    $script:StepDetail = $notes -join '; '
}

function Test-ComponentStoreVerified {
    # False when the integrity step failed or left no result (store not known healthy).
    param(
        [Parameter(Mandatory)] [string] $RunDir
    )

    $result = Read-StepResult -Path (Join-Path $RunDir 'Integrity\result.json')
    return ($null -ne $result -and @('OK', 'WARN') -contains $result.Status)
}

function Invoke-DiskCleanup {
    # cleanmgr /sagerun with the handlers that remove things worth keeping disabled, then DISM
    # WinSxS cleanup, only when the store is healthy.
    param(
        [Parameter(Mandatory)] [int] $SagerunProfile,
        [Parameter(Mandatory)] [string] $RunDir
    )

    $storeVerified = Test-ComponentStoreVerified -RunDir $RunDir
    $ran = [System.Collections.Generic.List[string]]::new()
    $cleanWarnings = [System.Collections.Generic.List[string]]::new()

    $cleanmgr = Join-Path $env:SystemRoot 'System32\cleanmgr.exe'
    if (-not (Test-Path -LiteralPath $cleanmgr)) {
        Write-Warning 'cleanmgr.exe not present (optional Feature on Server SKUs); skipping the /sagerun pass.'
    }
    else {
        # Handlers left disabled: each removes something you may want to keep. Every other
        # handler is enabled. Matched loosely on purpose: a differently named key on some
        # build must still be excluded.
        $excluded = @(
            '^Downloads'              # DownloadsFolder: empties %USERPROFILE%\Downloads
            'Previous Installation'   # Windows.old - the OS rollback
            'Device Driver Package'   # old driver versions - driver rollback
            'Windows ESD'             # source for a local "Reset this PC"
            'Memory Dump'             # system error memory dump / minidump files - crash analysis
            'System error'            # same, under the other handler name
            'Windows Error Report'    # reports support may ask for
            'Language Pack'           # installed display languages
        )
        if (-not $storeVerified) {
            $excluded += '^Update Cleanup'    # Windows Update Cleanup: old component versions
        }

        $flag = 'StateFlags{0:D4}' -f $SagerunProfile
        $caches = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches'
        $handlers = @(Get-ChildItem -LiteralPath $caches -ErrorAction Stop)
        $kept = [System.Collections.Generic.List[string]]::new()
        try {
            foreach ($handler in $handlers) {
                # 2 = enabled for this profile, 0 = disabled.
                $value = 2
                foreach ($pattern in $excluded) {
                    if ($handler.PSChildName -match $pattern) {
                        $value = 0
                        $kept.Add($handler.PSChildName)
                        break
                    }
                }
                New-ItemProperty -LiteralPath $handler.PSPath -Name $flag -PropertyType DWord `
                    -Value $value -Force | Out-Null
            }
            Write-Output "Configured $($handlers.Count) cleanup handler(s) for /sagerun:$SagerunProfile; left disabled: $($kept -join ', ')."

            # /sagerun can hand work to child processes and return early, so wait for
            # the process we start and then for any lingering cleanmgr / dismhost.
            # standards-exception: PS-21 cleanmgr's exit code says nothing about the
            # result (it hands work to child processes); completion is detected by
            # waiting on those processes instead.
            $cleanmgrProcess = Start-Process -FilePath $cleanmgr -ArgumentList "/sagerun:$SagerunProfile" -PassThru
            if (-not $cleanmgrProcess.WaitForExit(3600000)) {
                Write-Warning 'cleanmgr did not finish within 60 minutes; stopping it.'
                $cleanWarnings.Add('cleanmgr timed out after 60 min and was stopped')
                try {
                    $cleanmgrProcess.Kill()
                }
                catch {
                    Write-Verbose "Could not stop cleanmgr: $($_.Exception.Message)"
                }
            }
            Get-Process -Name 'cleanmgr', 'dismhost' -ErrorAction SilentlyContinue |
                Wait-Process -Timeout 1800 -ErrorAction SilentlyContinue
            $lingering = @(Get-Process -Name 'cleanmgr', 'dismhost' -ErrorAction SilentlyContinue)
            if ($lingering.Count -gt 0) {
                $lingeringNames = ($lingering | ForEach-Object { $_.ProcessName } | Sort-Object -Unique) -join ', '
                Write-Warning "Still running after the wait: $lingeringNames."
                $cleanWarnings.Add("$lingeringNames still running after the wait")
            }
        }
        finally {
            # Leave no StateFlags profile behind in the registry (absent values are fine).
            foreach ($handler in $handlers) {
                Remove-ItemProperty -LiteralPath $handler.PSPath -Name $flag -ErrorAction SilentlyContinue
            }
        }
        $ran.Add("cleanmgr /sagerun:$SagerunProfile")
    }

    if (-not $storeVerified) {
        Write-Warning 'The system file integrity step failed or left no result, so the component store is not known to be healthy: skipping DISM StartComponentCleanup and the Update Cleanup handler.'
        $script:StepStatus = 'WARN'
        $ran.Add('skipped DISM StartComponentCleanup and Update Cleanup (integrity step failed)')
    }
    else {
        $dism = Join-Path $env:SystemRoot 'System32\Dism.exe'
        Write-Output 'DISM /Online /Cleanup-Image /StartComponentCleanup ...'
        & $dism /Online /Cleanup-Image /StartComponentCleanup /NoRestart
        $dismCode = $LASTEXITCODE
        if ($dismCode -eq 3010) {
            # 3010 = reboot needed to finish; report it, don't fail.
            $script:RebootRequired = $true
            $ran.Add('DISM StartComponentCleanup (reboot required)')
        }
        elseif ($dismCode -ne 0) {
            throw "DISM StartComponentCleanup failed (exit $dismCode)."
        }
        else {
            $ran.Add('DISM StartComponentCleanup')
        }
    }

    if ($cleanWarnings.Count -gt 0) {
        $script:StepStatus = 'WARN'
        $ran.AddRange($cleanWarnings)
    }
    $script:StepDetail = ($ran -join ', ')
}

function Invoke-WslTrim {
    # Best-effort fstrim in one running distro so freed blocks can be reclaimed (the caller
    # skips stopped distros: this would start them); bounded so a wedged distro cannot hang the step.
    param(
        [Parameter(Mandatory)] [string] $Wsl,
        [Parameter(Mandatory)] [string] $Distro
    )

    Write-Output "  fstrim in $Distro ..."
    # standards-exception: PS-21 needs a bounded wait (WaitForExit, then Kill)
    # so a wedged distro cannot hang the step; best effort, so no exit code.
    $process = Start-Process -FilePath $Wsl -NoNewWindow -PassThru `
        -ArgumentList @('-d', (Format-ProcessArgument $Distro), '-u', 'root', '--exec', 'fstrim', '-av')
    if (-not $process.WaitForExit(120000)) {
        Write-Warning "  fstrim in $Distro did not finish within 2 minutes; continuing."
        try {
            $process.Kill()
        }
        catch {
            Write-Verbose "Could not stop fstrim: $($_.Exception.Message)"
        }
    }
}

function Invoke-WslCompaction {
    # Compacts each WSL 2 distro's .vhdx with Optimize-VHD (Hyper-V module + vmms service).
    # Every guard runs before "wsl --shutdown", so a machine that cannot compact never has WSL
    # shut down for nothing.
    $wsl = Get-Command -Name wsl.exe -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    $skipReason = $null
    if (-not $wsl) {
        $skipReason = 'WSL is not installed'
    }
    elseif (-not (Get-Command -Name Optimize-VHD -ErrorAction SilentlyContinue) -or
        -not (Get-Command -Name Get-VHD -ErrorAction SilentlyContinue)) {
        $skipReason = 'Optimize-VHD not available - enable the Microsoft-Hyper-V-Management-PowerShell feature; WSL was left running'
    }
    else {
        $vmms = Get-Service -Name 'vmms' -ErrorAction SilentlyContinue
        if (-not $vmms -or $vmms.Status -ne 'Running') {
            $skipReason = 'Hyper-V Virtual Machine Management service (vmms) is not running; WSL was left running'
        }
    }
    if ($skipReason) {
        $script:StepStatus = 'SKIP'
        $script:StepDetail = $skipReason
        Write-Warning $skipReason
        return
    }

    $targets = [System.Collections.Generic.List[psobject]]::new()
    $skipped = [System.Collections.Generic.List[string]]::new()
    $readErrors = [System.Collections.Generic.List[string]]::new()
    foreach ($distro in @(Get-WslInventory -ReadErrors $readErrors)) {
        if ($distro.Version -eq 1) {
            # WSL 1 keeps its files in the Windows filesystem - no disk image.
            continue
        }

        $reason = $null
        if (-not (Test-Path -LiteralPath $distro.VhdPath)) {
            $reason = 'no disk image found'
        }
        elseif ($distro.VhdPath -notmatch '^[A-Za-z]:\\') {
            $reason = 'disk image is not on a local drive letter'
        }
        else {
            $letter = $distro.VhdPath.Substring(0, 1)
            $health = (Get-VolumeDiskInfo -DriveLetter $letter).Health
            $volume = Get-Volume -DriveLetter $letter -ErrorAction SilentlyContinue
            $imageSize = (Get-Item -LiteralPath $distro.VhdPath).Length
            $needed = [math]::Max(1GB, [int64]($imageSize * 0.1))
            if ($health -and $health -ne 'Healthy') {
                $reason = "host disk reports $health"
            }
            elseif ($volume -and $volume.SizeRemaining -lt $needed) {
                $reason = 'only {0} free on {1}: (needs {2})' -f (Format-ByteSize $volume.SizeRemaining), $letter, (Format-ByteSize $needed)
            }
        }

        if ($reason) {
            Write-Warning "  $($distro.Name): skipped - $reason"
            $skipped.Add("$($distro.Name) ($reason)")
            continue
        }
        $targets.Add($distro)
    }

    if ($targets.Count -eq 0) {
        $script:StepStatus = if ($skipped.Count -gt 0 -or $readErrors.Count -gt 0) { 'WARN' } else { 'SKIP' }
        $script:StepDetail = if ($skipped.Count -gt 0 -or $readErrors.Count -gt 0) {
            (@('nothing compacted') + @(if ($skipped.Count -gt 0) { "skipped: $($skipped -join ', ')" }) + @($readErrors)) -join '; '
        }
        else {
            'no WSL 2 distributions with a disk image'
        }
        Write-Output "$script:StepDetail (WSL was not shut down)."
        return
    }

    Write-Output 'Trimming free space inside each running distro (fstrim) so the compaction can reclaim it...'
    $running = @(Get-WslRunningDistro)
    foreach ($target in $targets) {
        if ($target.Name -match '^docker-desktop') {
            continue
        }
        if ($running -notcontains $target.Name) {
            Write-Output "  fstrim in $($target.Name) skipped: not running (it is not started just to trim)"
            continue
        }
        try {
            Invoke-WslTrim -Wsl $wsl.Source -Distro $target.Name
        }
        catch {
            Write-Warning "  fstrim in $($target.Name) failed: $($_.Exception.Message)"
        }
    }

    # Approved in the up-front confirmation. Wait until WSL is really down -
    # compacting a disk image that is still attached would fail or corrupt.
    Write-Output 'wsl --shutdown ...'
    & $wsl.Source --shutdown
    if ($LASTEXITCODE -ne 0) {
        throw "wsl --shutdown failed (exit $LASTEXITCODE)"
    }
    $deadline = (Get-Date).AddSeconds(60)
    while ((Test-WslRunning) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 2
    }
    if (Test-WslRunning) {
        $script:StepStatus = 'WARN'
        $script:StepDetail = 'WSL did not stop within 60 seconds - nothing was compacted'
        Write-Warning $script:StepDetail
        return
    }

    $compacted = [System.Collections.Generic.List[string]]::new()
    $failed = [System.Collections.Generic.List[string]]::new()
    $reclaimedTotal = [int64]0
    foreach ($target in $targets) {
        $name = $target.Name
        $path = $target.VhdPath
        try {
            # Guard: something (e.g. Docker Desktop restarting its backend) may
            # have grabbed the disk again since the shutdown.
            if (Test-FileLocked -Path $path) {
                Write-Warning "  ${name}: disk image is in use (did something restart WSL?) - skipped"
                $skipped.Add("$name (in use)")
                continue
            }
            $vhd = Get-VHD -Path $path -ErrorAction Stop
            if ($vhd.Attached) {
                Write-Warning "  ${name}: disk image is attached - skipped"
                $skipped.Add("$name (attached)")
                continue
            }

            $before = [int64]$vhd.FileSize
            Write-Output "Optimize-VHD -Path '$path' -Mode Full  ($name, $(Format-ByteSize $before))"
            Optimize-VHD -Path $path -Mode Full -ErrorAction Stop
            $after = [int64](Get-Item -LiteralPath $path).Length
            $reclaimedTotal += ($before - $after)
            $compacted.Add(('{0} {1}' -f $name, (Format-ByteSize ($before - $after))))
        }
        catch {
            Write-Warning "  ${name}: compaction failed - $($_.Exception.Message)"
            $failed.Add($name)
        }
    }
    Write-Output 'WSL was left stopped; it starts again the next time it is used.'

    $parts = [System.Collections.Generic.List[string]]::new()
    if ($compacted.Count -gt 0) {
        $parts.Add("reclaimed $(Format-ByteSize $reclaimedTotal): $($compacted -join ', ')")
    }
    if ($skipped.Count -gt 0) {
        $parts.Add("skipped: $($skipped -join ', ')")
    }
    $parts.AddRange($readErrors)
    if ($failed.Count -gt 0) {
        $parts.Add("failed: $($failed -join ', ')")
        throw ($parts -join '; ')
    }
    if ($skipped.Count -gt 0 -or $readErrors.Count -gt 0) {
        $script:StepStatus = 'WARN'
    }
    $script:StepDetail = $parts -join '; '
}

function Get-HealthEvent {
    # Events matching the filter. An empty array means the log was read and holds none (the
    # healthy case); $null means it could not be read, and a warning is added.
    param(
        [Parameter(Mandatory)] [hashtable] $Filter,
        [Parameter(Mandatory)] [System.Collections.Generic.List[string]] $Warnings,
        [int] $MaxEvents = 0
    )

    $query = @{ FilterHashtable = $Filter; ErrorAction = 'Stop' }
    if ($MaxEvents -gt 0) {
        $query.MaxEvents = $MaxEvents
    }
    try {
        return , @(Get-WinEvent @query)
    }
    catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') {
            return , @()
        }
        $Warnings.Add("could not read the $($Filter.LogName) log ($($_.Exception.Message))")
        return $null
    }
}

function Get-StartupExecutable {
    # The program path of a startup command line, without its arguments (which may hold secrets).
    param(
        [AllowEmptyString()] [string] $Command
    )

    $text = $Command.Trim()
    if ($text -match '^"([^"]+)"') {
        return $Matches[1]
    }
    if ($text -match '^(.+?\.(exe|bat|cmd|com|lnk|vbs|ps1))(\s|$)') {
        return $Matches[1]
    }
    return ($text -split '\s+')[0]
}

function Invoke-HealthCheck {
    # Reads, never repairs. A disk / volume that is unhealthy is a FAIL (needs
    # attention now); softer findings are WARNs.
    $critical = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()

    Write-Output '--- Physical disks ---'
    $disks = @(Get-PhysicalDisk -ErrorAction Stop | Sort-Object -Property DeviceId)
    foreach ($disk in $disks) {
        $counter = $null
        try {
            $counter = $disk | Get-StorageReliabilityCounter -ErrorAction Stop
        }
        catch {
            Write-Verbose "No reliability counters for $($disk.FriendlyName): $($_.Exception.Message)"
        }
        $wear = Get-PropertyValue -InputObject $counter -Name 'Wear'
        $temperature = Get-PropertyValue -InputObject $counter -Name 'Temperature'
        $powerOnHours = Get-PropertyValue -InputObject $counter -Name 'PowerOnHours'
        $uncorrected = [int64](Get-PropertyValue -InputObject $counter -Name 'ReadErrorsUncorrected') +
            [int64](Get-PropertyValue -InputObject $counter -Name 'WriteErrorsUncorrected')

        $line = '{0} ({1}, {2}): health {3}' -f $disk.FriendlyName, $disk.MediaType, (Format-ByteSize $disk.Size), $disk.HealthStatus
        if ($null -ne $wear) {
            $line += ", wear ${wear}%"
        }
        if ($null -ne $temperature) {
            $line += ", ${temperature} C"
        }
        if ($null -ne $powerOnHours) {
            $line += ", ${powerOnHours} power-on hours"
        }
        Write-Output "  $line"

        if ([string]$disk.HealthStatus -ne 'Healthy') {
            $critical.Add("disk $($disk.FriendlyName) is $($disk.HealthStatus)")
        }
        elseif ([string]$disk.OperationalStatus -ne 'OK') {
            $warnings.Add("disk $($disk.FriendlyName) status $($disk.OperationalStatus)")
        }
        if ($null -ne $wear -and [int]$wear -ge 80) {
            $warnings.Add("disk $($disk.FriendlyName) wear at ${wear}%")
        }
        if ($null -ne $temperature -and [int]$temperature -ge 70) {
            $warnings.Add("disk $($disk.FriendlyName) running hot (${temperature} C)")
        }
        if ($uncorrected -gt 0) {
            $warnings.Add("disk $($disk.FriendlyName) reports $uncorrected uncorrected read/write error(s)")
        }
    }

    Write-Output ''
    Write-Output '--- Volumes ---'
    $volumes = @(
        Get-Volume -ErrorAction Stop |
            Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' } |
            Sort-Object -Property DriveLetter
    )
    foreach ($volume in $volumes) {
        $letter = [string]$volume.DriveLetter
        $percentFree = if ($volume.Size -gt 0) { 100 * $volume.SizeRemaining / $volume.Size } else { 0 }
        Write-Output ('  {0}: {1}  {2} free of {3} ({4:N0}%)  health {5}' -f
            $letter, $volume.FileSystemType, (Format-ByteSize $volume.SizeRemaining), (Format-ByteSize $volume.Size), $percentFree, $volume.HealthStatus)

        if ([string]$volume.HealthStatus -ne 'Healthy') {
            $critical.Add("volume ${letter}: is $($volume.HealthStatus)")
        }
        if ($percentFree -lt 10) {
            $warnings.Add(('{0}: only {1:N0}% free' -f $letter, $percentFree))
        }

        if (@('NTFS', 'ReFS') -notcontains [string]$volume.FileSystemType) {
            continue
        }
        Write-Output "  Repair-Volume -DriveLetter $letter -Scan ..."
        try {
            $scan = [string](Repair-Volume -DriveLetter $letter -Scan -ErrorAction Stop)
            if ($scan -match 'NoErrors') {
                Write-Output "  ${letter}: no filesystem errors found"
            }
            elseif ($scan -match 'Error|Corrupt|Needed') {
                $critical.Add("${letter}: filesystem scan reported '$scan' (fix with Repair-Volume -DriveLetter $letter -OfflineScanAndFix)")
            }
            else {
                $warnings.Add("${letter}: filesystem scan finished with an unrecognised result '$scan'")
            }
        }
        catch {
            $warnings.Add("${letter}: filesystem scan could not run ($($_.Exception.Message))")
        }
    }

    Write-Output ''
    Write-Output '--- System event log, last 7 days ---'
    $since = (Get-Date).AddDays(-7)

    $storageProviders = @('disk', 'Ntfs', 'Microsoft-Windows-Ntfs', 'volmgr', 'stornvme', 'storahci', 'Microsoft-Windows-WHEA-Logger')
    $storageEvents = Get-HealthEvent -Warnings $warnings `
        -Filter @{ LogName = 'System'; ProviderName = $storageProviders; Level = 1, 2; StartTime = $since }
    if ($null -eq $storageEvents) {
        Write-Output '  could not read the System log for storage / hardware events'
    }
    elseif ($storageEvents.Count -gt 0) {
        $groups = @($storageEvents | Group-Object -Property ProviderName, Id | Sort-Object -Property Count -Descending | Select-Object -First 5)
        foreach ($group in $groups) {
            $sample = $group.Group[0]
            $firstLine = if ($sample.Message) { ($sample.Message -split "\r?\n")[0] } else { '(no message text)' }
            Write-Output ('  {0,4} x {1} event {2}: {3}' -f $group.Count, $sample.ProviderName, $sample.Id, $firstLine)
        }
        $topEvent = $groups[0].Group[0]
        $warnings.Add("$($storageEvents.Count) storage/hardware error event(s) (most: $($topEvent.ProviderName) $($topEvent.Id))")
    }
    else {
        Write-Output '  no disk / filesystem / hardware (WHEA) error events'
    }

    $unexpectedShutdowns = Get-HealthEvent -Warnings $warnings `
        -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $since }
    if ($null -ne $unexpectedShutdowns -and $unexpectedShutdowns.Count -gt 0) {
        Write-Output "  $($unexpectedShutdowns.Count) unexpected shutdown(s) (Kernel-Power 41)"
        $warnings.Add("$($unexpectedShutdowns.Count) unexpected shutdown(s)")
    }
    $bugchecks = Get-HealthEvent -Warnings $warnings `
        -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; Id = 1001; StartTime = $since }
    if ($null -ne $bugchecks -and $bugchecks.Count -gt 0) {
        Write-Output "  $($bugchecks.Count) bugcheck / blue screen(s)"
        $warnings.Add("$($bugchecks.Count) bugcheck(s)")
    }

    Write-Output ''
    Write-Output '--- Boot performance ---'
    $bootTimes = [System.Collections.Generic.List[string]]::new()
    $bootEvents = Get-HealthEvent -Warnings $warnings -MaxEvents 5 `
        -Filter @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100 }
    foreach ($bootEvent in $bootEvents) {
        $node = ([xml]$bootEvent.ToXml()).SelectSingleNode("//*[local-name()='Data'][@Name='BootTime']")
        if ($node) {
            $bootTimes.Add(('{0:N0}s' -f ([double]$node.InnerText / 1000)))
        }
    }
    if ($bootTimes.Count -gt 0) {
        Write-Output "  last boots, newest first: $($bootTimes -join ', ')"
    }
    elseif ($null -ne $bootEvents) {
        Write-Output '  no boot performance data'
    }

    Write-Output ''
    $startup = $null
    try {
        $startup = @(Get-CimInstance -ClassName Win32_StartupCommand -ErrorAction Stop | Sort-Object -Property Name)
    }
    catch {
        $warnings.Add("could not read the startup entries ($($_.Exception.Message))")
    }
    if ($null -ne $startup) {
        Write-Output "--- Startup entries ($($startup.Count)) ---"
        foreach ($entry in $startup) {
            Write-Output ('  {0}  [{1}]  {2}' -f $entry.Name, $entry.Location, (Get-StartupExecutable -Command ([string]$entry.Command)))
        }
    }

    if ($critical.Count -gt 0) {
        $script:StepStatus = 'FAIL'
        $script:StepDetail = (@($critical) + @($warnings)) -join '; '
        return
    }
    if ($warnings.Count -gt 0) {
        $script:StepStatus = 'WARN'
        $script:StepDetail = $warnings -join '; '
        return
    }
    $script:StepDetail = "$($disks.Count) disk(s) and $($volumes.Count) volume(s) healthy; no recent hardware errors"
}

function Invoke-VolumeOptimization {
    # Optimize-Volume on each fixed NTFS/ReFS volume of the given kind, skipping unhealthy disks.
    # Hdd is hard disks only; Other is the rest (incl. unknown media), so each volume lands in exactly one.
    param(
        [Parameter(Mandatory)] [ValidateSet('Hdd', 'Other')] [string] $Media
    )

    # One disk lookup per volume: the kind picks the lane, the health gates the run.
    $targets = @(
        Get-Volume |
            Where-Object {
                $_.DriveLetter -and
                $_.DriveType -eq 'Fixed' -and
                @('NTFS', 'ReFS') -contains $_.FileSystemType
            } |
            Sort-Object -Property DriveLetter |
            ForEach-Object {
                $info = Get-VolumeDiskInfo -DriveLetter ([string]$_.DriveLetter)
                if (($info.MediaType -eq 'HDD') -eq ($Media -eq 'Hdd')) {
                    [pscustomobject]@{ Volume = $_; Health = $info.Health }
                }
            }
    )

    if ($targets.Count -eq 0) {
        $script:StepDetail = if ($Media -eq 'Hdd') { 'no eligible hard disk volumes' } else { 'no eligible SSD / other volumes' }
        return
    }

    $optimized = [System.Collections.Generic.List[string]]::new()
    $failed = [System.Collections.Generic.List[string]]::new()
    $skipped = [System.Collections.Generic.List[string]]::new()
    foreach ($target in $targets) {
        $volume = $target.Volume
        $letter = [string]$volume.DriveLetter

        # Don't thrash a failing disk for hours; back it up first. (Unknown health goes ahead.)
        $health = $target.Health
        if ($health -and $health -ne 'Healthy') {
            Write-Warning "  ${letter}: skipped - its disk reports $health; back it up and check it before optimizing"
            $skipped.Add("${letter}: (disk $health)")
            continue
        }

        Write-Output "Optimize-Volume -DriveLetter $letter  ($($volume.FileSystemType))"
        try {
            Optimize-Volume -DriveLetter $letter -Verbose -ErrorAction Stop
            $optimized.Add("${letter}:")
        }
        catch {
            Write-Warning "  ${letter}: optimization failed - $($_.Exception.Message)"
            $failed.Add("${letter}:")
        }
    }

    if ($failed.Count -gt 0) {
        throw "failed for $($failed -join ' ') (ok: $($optimized -join ' '))"
    }
    if ($skipped.Count -gt 0) {
        $script:StepStatus = 'WARN'
        $parts = [System.Collections.Generic.List[string]]::new()
        if ($optimized.Count -gt 0) {
            $parts.Add("optimized $($optimized -join ' ')")
        }
        $parts.Add("skipped $($skipped -join ' ')")
        $script:StepDetail = $parts -join '; '
        return
    }
    $script:StepDetail = "optimized $($optimized -join ' ')"
}

function Invoke-DefenderMaintenance {
    # Updates signatures, runs a quick then a full scan, and has Defender act on active threats.
    # An active threat or failed scan fails the step; stale signatures or a handled threat warn.
    if (-not (Get-Command -Name Get-MpComputerStatus -ErrorAction SilentlyContinue)) {
        $script:StepStatus = 'SKIP'
        $script:StepDetail = 'Microsoft Defender cmdlets not available'
        return
    }

    $service = Get-Service -Name WinDefend -ErrorAction SilentlyContinue
    if (-not $service -or $service.Status -ne 'Running') {
        $script:StepStatus = 'SKIP'
        $script:StepDetail = 'the Microsoft Defender service (WinDefend) is not running'
        Write-Output $script:StepDetail
        return
    }
    try {
        $status = Get-MpComputerStatus -ErrorAction Stop
    }
    catch {
        $script:StepStatus = 'SKIP'
        $script:StepDetail = "could not read the Defender status ($($_.Exception.Message))"
        Write-Output $script:StepDetail
        return
    }
    $mode = [string](Get-PropertyValue -InputObject $status -Name 'AMRunningMode')
    if (-not $status.AMServiceEnabled -or $mode -match 'Passive|Not running') {
        # A third-party antivirus owns protection; scanning with Defender here
        # would be noise (and is often blocked).
        $script:StepStatus = 'SKIP'
        $script:StepDetail = "Defender is not the active antivirus (mode: $mode)"
        Write-Output $script:StepDetail
        return
    }

    $warnings = [System.Collections.Generic.List[string]]::new()
    $problems = [System.Collections.Generic.List[string]]::new()

    Write-Output 'Update-MpSignature ...'
    try {
        Update-MpSignature -ErrorAction Stop
    }
    catch {
        Write-Warning "Signature update failed: $($_.Exception.Message)"
        $warnings.Add('signature update failed')
    }

    try {
        $status = Get-MpComputerStatus -ErrorAction Stop
    }
    catch {
        Write-Warning "Could not refresh the Defender status: $($_.Exception.Message)"
        $warnings.Add('could not refresh the Defender status after the signature update')
    }
    $signatureAge = Get-PropertyValue -InputObject $status -Name 'AntivirusSignatureAge'
    $realTime = Get-PropertyValue -InputObject $status -Name 'RealTimeProtectionEnabled'
    $tamper = Get-PropertyValue -InputObject $status -Name 'IsTamperProtected'
    Write-Output ('Signatures: {0} day(s) old (updated {1})   Real-time protection: {2}   Tamper protection: {3}' -f
        $signatureAge, (Get-PropertyValue -InputObject $status -Name 'AntivirusSignatureLastUpdated'), $realTime, $tamper)
    if ($null -ne $signatureAge -and [int]$signatureAge -gt 3) {
        $warnings.Add("signatures are $signatureAge day(s) old")
    }
    if ($realTime -eq $false) {
        $warnings.Add('real-time protection is OFF')
    }

    $scanStart = Get-Date
    try {
        Invoke-DefenderScan -ScanType QuickScan -Status $status -TimeoutMinutes 60 -Warnings $warnings
    }
    catch {
        Write-Warning "Quick scan failed: $($_.Exception.Message)"
        $problems.Add("quick scan failed: $($_.Exception.Message)")
    }

    # Remove-MpThreat cannot be told which action to apply.
    $active = @(Get-ActiveThreatName)
    if ($active.Count -gt 0) {
        $names = $active -join ', '
        Write-Warning "$($active.Count) active threat(s) after the quick scan: $names. Having Defender quarantine or remove them, then running the full scan."
        try {
            Remove-MpThreat -ErrorAction Stop
            $warnings.Add("Defender told to quarantine or remove: $names")
        }
        catch {
            Write-Warning "Remove-MpThreat failed: $($_.Exception.Message)"
            $warnings.Add("Remove-MpThreat failed for: $names")
        }
    }

    try {
        Invoke-DefenderScan -ScanType FullScan -Status $status -TimeoutMinutes 480 -Warnings $warnings
    }
    catch {
        Write-Warning "Full scan failed: $($_.Exception.Message)"
        $problems.Add("full scan failed: $($_.Exception.Message)")
    }

    # Threats still active are a FAIL; ones Defender already quarantined / removed since
    # the scan started (real-time detections included) are worth a WARN.
    $active = @(Get-ActiveThreatName)
    $detected = @(
        Get-MpThreatDetection -ErrorAction SilentlyContinue |
            Where-Object { (Get-PropertyValue -InputObject $_ -Name 'InitialDetectionTime') -ge $scanStart }
    )
    if ($active.Count -gt 0) {
        $names = $active -join ', '
        Write-Warning "Active threat(s): $names"
        $problems.Add("$($active.Count) active threat(s): $names")
    }
    elseif ($detected.Count -gt 0) {
        $warnings.Add("$($detected.Count) threat detection(s) since the scan started, handled by Defender")
    }

    if ($problems.Count -gt 0) {
        throw ((@($problems) + @($warnings)) -join '; ')
    }
    if ($warnings.Count -gt 0) {
        $script:StepStatus = 'WARN'
        $script:StepDetail = $warnings -join '; '
        return
    }
    $script:StepDetail = "Quick + full scan clean; signatures $signatureAge day(s) old"
}

function Get-ActiveThreatName {
    # Names of the threats Defender still lists as active (not yet remediated).
    Get-MpThreat -ErrorAction SilentlyContinue |
        Where-Object { Get-PropertyValue -InputObject $_ -Name 'IsActive' } |
        ForEach-Object { Get-PropertyValue -InputObject $_ -Name 'ThreatName' } |
        Where-Object { $_ }
}

function Invoke-DefenderScan {
    # Runs one Defender scan as a job and shows a progress bar meanwhile.
    # Defender reports no live progress, so the bar is estimated from how long
    # the last scan of the same type took ($Status: Get-MpComputerStatus).
    param(
        [Parameter(Mandatory)] [ValidateSet('QuickScan', 'FullScan')] [string] $ScanType,
        [Parameter(Mandatory)] $Status,
        [Parameter(Mandatory)] [int] $TimeoutMinutes,
        [Parameter(Mandatory)] [System.Collections.Generic.List[string]] $Warnings
    )

    $kind = $ScanType -replace 'Scan$'
    $activity = "Microsoft Defender $($kind.ToLower()) scan"
    $lastStart = Get-PropertyValue -InputObject $Status -Name "${kind}ScanStartTime"
    $lastEnd = Get-PropertyValue -InputObject $Status -Name "${kind}ScanEndTime"
    $estimate = $null
    if ($null -ne $lastStart -and $null -ne $lastEnd -and $lastEnd -gt $lastStart) {
        $estimate = $lastEnd - $lastStart
        Write-Output ('Start-MpScan -ScanType {0} (last one took {1:hh\:mm\:ss}) ...' -f $ScanType, $estimate)
    }
    else {
        Write-Output "Start-MpScan -ScanType $ScanType (no previous scan to estimate from) ..."
    }

    $started = Get-Date
    $job = Start-MpScan -ScanType $ScanType -AsJob -ErrorAction Stop
    try {
        while ($job.State -in 'NotStarted', 'Running') {
            $elapsed = (Get-Date) - $started
            if ($elapsed.TotalMinutes -ge $TimeoutMinutes) {
                Write-Progress -Activity $activity -Completed
                Write-Warning "$ScanType did not finish within $TimeoutMinutes minutes; stopping it."
                $Warnings.Add("$($ScanType.ToLower()) timed out after $TimeoutMinutes min and was stopped")
                Stop-Job -Job $job
                if (Get-Command -Name Stop-MpScan -ErrorAction SilentlyContinue) {
                    Stop-MpScan -ErrorAction SilentlyContinue
                }
                return
            }
            $progress = @{
                Activity = $activity
                Status   = '{0:hh\:mm\:ss} elapsed' -f $elapsed
            }
            if ($null -ne $estimate) {
                $remaining = ($estimate - $elapsed).TotalSeconds
                $progress.PercentComplete = [math]::Min(99, [int](100 * $elapsed.TotalSeconds / $estimate.TotalSeconds))
                if ($remaining -gt 0) {
                    $progress.SecondsRemaining = [int]$remaining
                }
                else {
                    $progress.Status += ', taking longer than the last scan'
                }
            }
            Write-Progress @progress
            Wait-Job -Job $job -Timeout 2 | Out-Null
        }
        Write-Progress -Activity $activity -Completed
        Receive-Job -Job $job -ErrorAction Stop | Out-Null
        if ($job.State -ne 'Completed') {
            throw "$ScanType ended in state $($job.State)"
        }
    }
    finally {
        Remove-Job -Job $job -Force
    }
    Write-Output ('{0} finished in {1:hh\:mm\:ss}' -f $ScanType, ((Get-Date) - $started))
}

function Grant-SummaryRead {
    # The unelevated launcher window cannot read the Administrators-only run folder;
    # let the invoking user read just this file so the launcher can echo the summary.
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $acl = Get-Acl -LiteralPath $Path
    $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
            [System.Security.Principal.WindowsIdentity]::GetCurrent().User, 'Read', 'Allow'))
    Set-Acl -LiteralPath $Path -AclObject $acl
}

$script:SelfPath = $PSCommandPath
# cleanmgr /sagerun profile number (StateFlags<N>).
$script:SagerunProfile = 100
# Per-run logs. Not under %TEMP%: a later run's Disk Cleanup would empty them. Under
# ProgramData (Administrators and SYSTEM only), not a user-writable profile folder,
# because elevated processes write and delete there. GetFolderPath, not
# $env:ProgramData: a per-user environment override could redirect the variable.
$script:RunsRoot = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'windows_maintenance\runs'
$script:RunsKept = 10

$script:IsAdmin = Test-Administrator
if ($script:IsAdmin) {
    Initialize-MachineModulePath
}

# Child mode: this process was launched by the orchestrator to run one step.
if ($RunStep) {
    if ([string]::IsNullOrEmpty($RunDir) -or [string]::IsNullOrEmpty($Nonce)) {
        Write-Error '-RunStep requires -RunDir and -Nonce.'
        exit 1
    }
    if (-not (Test-StepAuthorized -RunDir $RunDir -Step $RunStep -Nonce $Nonce)) {
        Write-Error '-RunStep is only for the maintenance run that launches it (run directory or nonce not recognised).'
        exit 1
    }
    Invoke-MaintenanceStep -Step $RunStep -RunDir $RunDir
    exit 1  # Invoke-MaintenanceStep always exits; this is just a guard.
}

if ($Relaunched -and (-not $script:IsAdmin -or [string]::IsNullOrEmpty($RunDir) -or [string]::IsNullOrEmpty($Nonce))) {
    Write-Error '-Relaunched is only for the elevated relaunch this script starts itself (it needs Administrator, -RunDir and -Nonce).'
    exit 1
}

# Up-front plan and consent, before anything (even UAC); the elevated relaunch skips it.
# The only prompt of the run.
if (-not $Relaunched) {
    $plan = Get-MaintenancePlan
    Show-MaintenancePlan -Plan $plan
    if (-not (Test-MaintenanceConsent)) {
        Write-Warning 'Cancelled - nothing was changed. Re-run and answer y to proceed.'
        exit 1
    }
}

# Self-elevate: relaunch elevated in a new console and mirror its exit code. Step windows
# inherit the elevation. The elevated console writes summary.txt for this window to echo.
# This window cannot write to the Administrators-only runs folder, so it picks the run
# directory and a nonce and hands both over; the elevated side validates the directory and
# stores the nonce in each step folder, where only a step window it launched can match it.
if (-not $script:IsAdmin) {
    Write-Output 'Most steps need Administrator - relaunching elevated (a UAC prompt will appear)...'
    $launchRunDir = Join-Path $script:RunsRoot (Get-Date -Format 'yyyyMMdd_HHmmss')

    $childArgs = @(
        '-NoProfile'
        '-ExecutionPolicy'
        'Bypass'
        '-File'
        (Format-ProcessArgument $PSCommandPath)
        '-Relaunched'
        '-RunDir'
        (Format-ProcessArgument $launchRunDir)
        '-Nonce'
        (Get-RunNonce)
    )

    try {
        $child = Start-Process -FilePath $script:HostExe -ArgumentList $childArgs `
            -Verb RunAs -Wait -PassThru -ErrorAction Stop
    }
    catch {
        Write-Error ("Could not elevate ({0}). Re-run from an elevated prompt." -f $_.Exception.Message)
        exit 1
    }

    try {
        Get-Content -LiteralPath (Join-Path $launchRunDir 'summary.txt') -Encoding UTF8 | Write-Output
    }
    catch {
        Write-Warning "Could not show the summary ($($_.Exception.Message)); the logs are in $launchRunDir."
    }
    exit ([int]$child.ExitCode)
}

$overallStart = Get-Date
$runDirReady = $false
$summaryTranscript = $false
$mutexHeld = $false
$exitCode = 1
$mutex = [System.Threading.Mutex]::new($false, 'Global\windows_maintenance')
try {
    try {
        $mutexHeld = $mutex.WaitOne(0)
    }
    catch [System.Threading.AbandonedMutexException] {
        # A previous run died while holding it; this one now owns it.
        $mutexHeld = $true
    }
    if (-not $mutexHeld) {
        Write-Warning 'Another windows_maintenance run is already in progress; not starting a second one.'
        exit 1
    }

    Initialize-AdminOnlyDirectory -Path (Split-Path -Path $script:RunsRoot -Parent)
    Initialize-AdminOnlyDirectory -Path $script:RunsRoot

    if ($Relaunched) {
        # The launcher chose the directory: it must be a new run folder directly in the runs root.
        $script:RunDir = [System.IO.Path]::GetFullPath($RunDir)
        if ((Split-Path -Path $script:RunDir -Parent) -ine $script:RunsRoot -or
            (Split-Path -Path $script:RunDir -Leaf) -notmatch '^\d{8}_\d{6}$' -or
            (Test-Path -LiteralPath $script:RunDir)) {
            throw "-RunDir '$RunDir' is not a new run folder in $script:RunsRoot."
        }
    }
    else {
        $script:RunDir = Join-Path $script:RunsRoot (Get-Date -Format 'yyyyMMdd_HHmmss')
        $script:Nonce = Get-RunNonce
    }
    New-Item -ItemType Directory -Path $script:RunDir | Out-Null
    Assert-NotReparsePoint -Path $script:RunDir
    $runDirReady = $true
    try {
        Invoke-RunRetention -Root $script:RunsRoot -Keep $script:RunsKept
    }
    catch {
        Write-Warning "Could not prune old runs: $($_.Exception.Message)"
    }

    Write-Output "Windows maintenance run - $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
    Write-Output "Host: $env:COMPUTERNAME   User: $env:USERNAME   Elevated: $script:IsAdmin   Disk Cleanup profile: $script:SagerunProfile"
    Write-Output "Per-step windows and logs: $script:RunDir"
    $spaceBefore = Get-FixedVolumeSpace
    Invoke-Preflight -Space $spaceBefore
    Invoke-RestorePoint

    # Order matters: repair the component store before cleaning it, compact WSL
    # disks before the SSD retrim so the freed space gets retrimmed, and health-check
    # the disks (its filesystem scan reads every volume) before the defrag starts.
    # Updates stay one at a time: they share the update agent and Windows' single
    # MSI install slot, a driver update can drop the network, Disk Cleanup deletes
    # update leftovers, and winget upgrading Microsoft.WSL runs wsl --shutdown.
    $plannedStages = @(
        @{
            Lanes = @(
                @{
                    Steps = @(
                        @{ Step = 'WindowsUpdate' }
                        @{ Step = 'DriverUpdate' }
                        @{ Step = 'Winget'; Unelevated = $true }
                        @{ Step = 'WingetSystem' }
                        @{ Step = 'HealthCheck' }
                    )
                }
            )
        }
        @{
            Lanes = @(
                @{
                    Steps = @(
                        @{ Step = 'Integrity' }
                        @{ Step = 'DiskCleanup' }
                    )
                }
                @{
                    Steps = @(
                        @{ Step = 'DefragHdd' }
                    )
                }
            )
        }
        @{
            # Alone: it shuts WSL down and needs the disk images unlocked, so no
            # defrag may be reading the disks it compacts.
            Lanes = @(
                @{
                    Steps = @(
                        @{ Step = 'WslCompact' }
                    )
                }
            )
        }
        @{
            Lanes = @(
                @{
                    Steps = @(
                        @{ Step = 'OptimizeOther' }
                    )
                }
            )
        }
        @{
            # Alone: the full scan also reads the hard disk and could hold a WSL
            # disk image open.
            Lanes = @(
                @{
                    Steps = @(
                        @{ Step = 'Defender' }
                    )
                }
            )
        }
    )

    foreach ($plannedStage in $plannedStages) {
        foreach ($plannedLane in $plannedStage.Lanes) {
            $script:StepCount += $plannedLane.Steps.Count
        }
    }
    foreach ($plannedStage in $plannedStages) {
        Invoke-StepStage -Lanes $plannedStage.Lanes
    }

    # Mirror the summary to summary.txt so the un-elevated launcher window can
    # echo it after this (elevated, auto-closing) console is gone.
    try {
        Start-Transcript -LiteralPath (Join-Path $script:RunDir 'summary.txt') -Force | Out-Null
        $summaryTranscript = $true
    }
    catch {
        Write-Verbose "Summary transcript unavailable: $($_.Exception.Message)"
    }

    $span = (Get-Date) - $overallStart
    Write-Output ''
    Write-Output ('=' * 72)
    Write-Output ('  SUMMARY   (total {0:hh\:mm\:ss})' -f $span)
    Write-Output ('=' * 72)
    $script:Results |
        Sort-Object -Property Order |
        Format-Table -AutoSize -Property Step, Status, Duration, Detail |
        Out-String |
        Write-Output

    Write-Output "Per-step output logs: $script:RunDir"

    $spaceAfter = Get-FixedVolumeSpace
    $spaceLines = [System.Collections.Generic.List[string]]::new()
    foreach ($letter in ($spaceBefore.Keys | Sort-Object)) {
        if (-not $spaceAfter.ContainsKey($letter)) {
            continue
        }
        $freeBefore = $spaceBefore[$letter].Free
        $freeAfter = $spaceAfter[$letter].Free
        $sign = if ($freeAfter -ge $freeBefore) { '+' } else { '' }
        $spaceLines.Add(('  {0}: {1} free -> {2} free ({3}{4})' -f
                $letter, (Format-ByteSize $freeBefore), (Format-ByteSize $freeAfter), $sign, (Format-ByteSize ($freeAfter - $freeBefore))))
    }
    if ($spaceLines.Count -gt 0) {
        Write-Output 'Free space, start -> end of run:'
        Write-Output $spaceLines.ToArray()
    }

    if ($script:RebootRequired) {
        Write-Warning 'A system reboot is required to finish installing updates. This script does not reboot.'
    }

    $exitCode = 0

    $failedSteps = @($script:Results | Where-Object { $_.Status -eq 'FAIL' })
    if ($failedSteps.Count -gt 0) {
        Write-Warning "$($failedSteps.Count) of $($script:Results.Count) step(s) failed - see the summary above."
        $exitCode = 1
    }

    # WARN never fails the run, but do not let a finding scroll past unnoticed.
    $warnSteps = @($script:Results | Where-Object { $_.Status -eq 'WARN' })
    if ($warnSteps.Count -gt 0) {
        Write-Warning "$($warnSteps.Count) step(s) finished with warnings ($(($warnSteps | ForEach-Object { $_.Step }) -join ', ')) - details in the summary above and the per-step logs."
    }

    if ($exitCode -eq 0) {
        if ($warnSteps.Count -gt 0) {
            Write-Output 'All maintenance steps completed (with warnings).'
        }
        else {
            Write-Output 'All maintenance steps completed successfully.'
        }
    }
}
catch {
    $exitCode = 1
    $failure = "The maintenance run stopped on an error: $($_.Exception.Message)"
    Write-Warning $failure
    if ($runDirReady) {
        try {
            Set-Content -LiteralPath (Join-Path $script:RunDir 'error.txt') -Value ($failure, ($_ | Out-String)) -Encoding UTF8
        }
        catch {
            Write-Warning "Could not write error.txt: $($_.Exception.Message)"
        }
    }
}
finally {
    if ($summaryTranscript) {
        try {
            Stop-Transcript | Out-Null
            Grant-SummaryRead -Path (Join-Path $script:RunDir 'summary.txt')
        }
        catch {
            Write-Verbose "Summary finish: $($_.Exception.Message)"
        }
    }
    if ($mutexHeld) {
        $mutex.ReleaseMutex()
    }
    $mutex.Dispose()

    # Never wait for a keypress; when this is the elevated relaunch, linger briefly
    # before its console closes.
    if ($Relaunched) {
        Start-Sleep -Seconds 5
    }
}

exit $exitCode
