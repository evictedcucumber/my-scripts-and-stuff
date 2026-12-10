<#
.SYNOPSIS
    Idempotently registers a Scheduled Task that runs attach_yubikey.ps1
    automatically whenever a USB device is connected, fully hidden/backgrounded.

.DESCRIPTION
    Registers (creating or replacing) a Task Scheduler task named
    'AttachYubiKeyToWSL' with an event trigger on USB device-connect events
    (Microsoft-Windows-DriverFrameworks-UserMode/Operational, Event ID 2003).
    That event fires for any USB device (it cannot be narrowed to Yubico by
    the event's XPath), so attach_yubikey.ps1 no-ops when it isn't a YubiKey
    and retries briefly while the device finishes enumerating.

    Because the task runs elevated, it must not run files a standard user can
    edit. The script copies attach_yubikey.ps1 (from the folder next to this
    script) and generates the wrapper into <Program Files>\yubikey_attach,
    which standard users cannot pre-create. The folder is created with an ACL
    of Administrators and SYSTEM full control and Users read and execute only,
    no inheritance, and that ACL is reset on every run. An existing folder
    that is a reparse point or not owned by Administrators/SYSTEM is refused.
    Every installed file is deleted and rewritten on each run. The task runs
    that copy, so re-run this script after editing attach_yubikey.ps1 in the
    repo.

    The task runs as the registering user (Interactive logon, not SYSTEM) with
    the highest privileges, so it only fires while that user is logged on.
    `usbipd attach --wsl` shells out to wsl.exe, which Microsoft Store WSL
    cannot launch from Session 0 (https://github.com/microsoft/WSL/issues/9231).

    The action runs a generated VBScript wrapper
    (run_attach_yubikey_hidden.vbs, in the install folder) through wscript.exe,
    because powershell.exe -WindowStyle Hidden still flashes a console window.
    Disabling Windows Script Host (see windows_setup.ps1) breaks it. Each
    attach run is stopped after 5 minutes.

    The event log is enabled if it was off; the script records that in a
    marker file so -Remove can disable it again (a log that was already
    enabled is left alone).

    Safe to re-run. -Remove unregisters the task, disables the event log if
    this script enabled it, and deletes the install folder. Supports
    -WhatIf/-Confirm.

    Superseded; see the note for this script in the README.

.PARAMETER Remove
    Unregister the scheduled task, restore the event log setting and delete
    the install folder instead of registering.

.EXAMPLE
    .\register_yubikey_attach_task.ps1

    Registers (or refreshes) the AttachYubiKeyToWSL scheduled task.

.EXAMPLE
    .\register_yubikey_attach_task.ps1 -Remove

    Unregisters the task and deletes the install folder.

.NOTES
    Requirements: Windows, PowerShell 5.1+, Windows Task Scheduler
    (ScheduledTasks module, built in), run elevated. attach_yubikey.ps1
    must be in the same folder as this script.
#>

#Requires -Version 5.1
#Requires -RunAsAdministrator

[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$Remove
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$TaskName = 'AttachYubiKeyToWSL'
$TaskDescription = 'Runs attach_yubikey.ps1 to attach a connected YubiKey to WSL whenever a USB device is connected.'

# Admin-writable only: the task runs elevated, so a user-writable folder
# (e.g. Documents) would be a UAC bypass. Standard users cannot create
# entries in Program Files, unlike ProgramData.
$InstallDir = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'yubikey_attach'
$SourceScript = Join-Path $PSScriptRoot 'attach_yubikey.ps1'
$AttachScript = Join-Path $InstallDir 'attach_yubikey.ps1'
$EventLogMarker = Join-Path $InstallDir 'enabled_event_log'

$TaskUserId = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name

$PowerShellExe = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
$WScriptExe = Join-Path ([Environment]::SystemDirectory) 'wscript.exe'
$HiddenWrapperScript = Join-Path $InstallDir 'run_attach_yubikey_hidden.vbs'

$EventLogName = 'Microsoft-Windows-DriverFrameworks-UserMode/Operational'
$EventProvider = 'Microsoft-Windows-DriverFrameworks-UserMode'
$EventId = 2003

if (-not (Get-Module -ListAvailable -Name ScheduledTasks)) {
    Write-Error "Required module 'ScheduledTasks' not available."
    exit 1
}

if ($Remove) {
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        if ($PSCmdlet.ShouldProcess($TaskName, 'Unregister scheduled task')) {
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
            Write-Output "Unregistered scheduled task '$TaskName'."
        }
    }
    else {
        Write-Output "Scheduled task '$TaskName' not present."
    }

    if (Test-Path -LiteralPath $InstallDir) {
        if ((Get-Item -LiteralPath $InstallDir -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            Write-Error "Refusing to touch '$InstallDir': it is a reparse point."
            exit 1
        }
    }

    if (Test-Path -LiteralPath $EventLogMarker) {
        if ($PSCmdlet.ShouldProcess($EventLogName, 'Disable event log channel (enabled by this script)')) {
            & wevtutil.exe set-log $EventLogName /enabled:false
            if ($LASTEXITCODE -ne 0) {
                Write-Error "Failed to disable event log channel '$EventLogName' (wevtutil exit $LASTEXITCODE)."
                exit 1
            }
            Write-Output "Disabled event log channel '$EventLogName'."
        }
    }

    if (Test-Path -LiteralPath $InstallDir) {
        if ($PSCmdlet.ShouldProcess($InstallDir, 'Delete install folder')) {
            Remove-Item -LiteralPath $InstallDir -Recurse -Force
            Write-Output "Removed $InstallDir"
        }
    }

    exit 0
}

if (-not (Test-Path -LiteralPath $SourceScript)) {
    Write-Error "attach_yubikey.ps1 not found at $SourceScript - it must sit next to this script."
    exit 1
}

if (-not (Test-Path -LiteralPath $PowerShellExe)) {
    Write-Error "powershell.exe not found at expected path: $PowerShellExe"
    exit 1
}

if (-not (Test-Path -LiteralPath $WScriptExe)) {
    Write-Error "wscript.exe not found at expected path: $WScriptExe"
    exit 1
}

function Assert-TrustedInstallDir {
    # A standard user must not have been able to pre-create the folder or
    # swap it for a junction.
    $item = Get-Item -LiteralPath $InstallDir -Force
    if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "Refusing to use '$InstallDir': it is a reparse point."
    }
    $owner = (Get-Acl -LiteralPath $InstallDir).GetOwner([System.Security.Principal.SecurityIdentifier])
    if ($owner.Value -notin 'S-1-5-32-544', 'S-1-5-18') {
        throw "Refusing to use '$InstallDir': owned by $owner, not Administrators or SYSTEM."
    }
}

function Initialize-InstallDir {
    # SIDs keep it locale-independent: S-1-5-32-544 Administrators,
    # S-1-5-18 SYSTEM, S-1-5-32-545 Users.
    $admins = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $system = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $users = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-545')
    $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    $none = [System.Security.AccessControl.PropagationFlags]::None
    $allow = [System.Security.AccessControl.AccessControlType]::Allow

    $acl = [System.Security.AccessControl.DirectorySecurity]::new()
    $acl.SetOwner($admins)
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($entry in @(
            @($admins, [System.Security.AccessControl.FileSystemRights]::FullControl),
            @($system, [System.Security.AccessControl.FileSystemRights]::FullControl),
            @($users, [System.Security.AccessControl.FileSystemRights]::ReadAndExecute))) {
        $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($entry[0], $entry[1], $inherit, $none, $allow))
    }

    if (Test-Path -LiteralPath $InstallDir) {
        Assert-TrustedInstallDir
        Set-Acl -LiteralPath $InstallDir -AclObject $acl
    }
    else {
        $null = [System.IO.Directory]::CreateDirectory($InstallDir, $acl)
    }
}

function Install-File {
    # Always delete and rewrite: an existing file keeps its owner and ACL.
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Content,
        [Parameter(Mandatory)] [string] $Encoding
    )

    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Force
    }
    Set-Content -LiteralPath $Path -Value $Content -Encoding $Encoding
}

$log = Get-WinEvent -ListLog $EventLogName -ErrorAction SilentlyContinue
if ($null -eq $log) {
    Write-Error "Event log channel '$EventLogName' not found on this system."
    exit 1
}

# VBScript string literals escape an embedded quote by doubling it.
$innerCommandLine = "`"$PowerShellExe`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$AttachScript`""
$vbsEscapedCommandLine = $innerCommandLine -replace '"', '""'

$vbsContent = @"
Set objShell = CreateObject("WScript.Shell")
objShell.Run "$vbsEscapedCommandLine", 0, True
"@

if ($PSCmdlet.ShouldProcess($InstallDir, 'Create folder with restricted ACL and install the attach script and VBScript wrapper')) {
    Initialize-InstallDir
    Install-File -Path $AttachScript -Content ([System.IO.File]::ReadAllText($SourceScript)) -Encoding ASCII
    # UTF-16LE (with BOM) so wscript reads the paths correctly even if the
    # username / deployment path contains non-ASCII characters.
    Install-File -Path $HiddenWrapperScript -Content $vbsContent -Encoding Unicode
    Write-Output "Installed $AttachScript and $HiddenWrapperScript (admin-writable only)."
}

if (-not $log.IsEnabled -and $PSCmdlet.ShouldProcess($EventLogName, 'Enable event log channel')) {
    try {
        $log.IsEnabled = $true
        $log.SaveChanges()
    }
    catch {
        # Some operational/analytic channels reject the config-object write;
        # wevtutil is the reliable fallback.
        Write-Warning "Enabling '$EventLogName' via API failed ($($_.Exception.Message)); trying wevtutil."
        & wevtutil.exe set-log $EventLogName /enabled:true
        if ($LASTEXITCODE -ne 0) {
            Write-Error "Failed to enable event log channel '$EventLogName' (wevtutil exit $LASTEXITCODE)."
            exit 1
        }
    }

    # Lets -Remove disable the log again only if it was off before.
    if (Test-Path -LiteralPath $InstallDir -PathType Container) {
        Install-File -Path $EventLogMarker -Content $EventLogName -Encoding ASCII
    }
    else {
        Write-Warning "Install folder was not created; -Remove will not disable '$EventLogName'."
    }
}

# //B (batch mode) suppresses wscript's own error dialogs/prompts.
$action = New-ScheduledTaskAction -Execute $WScriptExe `
    -Argument "//B `"$HiddenWrapperScript`""

$triggerClass = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace 'Root/Microsoft/Windows/TaskScheduler'
$trigger = New-CimInstance -CimClass $triggerClass -ClientOnly
$trigger.Subscription = @"
<QueryList><Query Id="0" Path="$EventLogName"><Select Path="$EventLogName">*[System[Provider[@Name='$EventProvider'] and (EventID=$EventId)]]</Select></Query></QueryList>
"@
$trigger.Enabled = $true

$principal = New-ScheduledTaskPrincipal -UserId $TaskUserId -LogonType Interactive -RunLevel Highest

# ExecutionTimeLimit caps a stuck usbipd/wsl.exe invocation so it can't block
# every later trigger (MultipleInstances IgnoreNew would drop them otherwise).
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

if ($PSCmdlet.ShouldProcess($TaskName, 'Register scheduled task')) {
    $registerArgs = @{
        TaskName    = $TaskName
        Description = $TaskDescription
        Action      = $action
        Trigger     = $trigger
        Principal   = $principal
        Settings    = $settings
        Force       = $true
    }
    Register-ScheduledTask @registerArgs | Out-Null

    Write-Output "Scheduled task '$TaskName' registered: runs $AttachScript (hidden, as $TaskUserId) on USB device connect."
}
