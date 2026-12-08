<#
.SYNOPSIS
    Idempotently registers a Scheduled Task that runs attach_yubikey.ps1
    automatically whenever a USB device is connected, fully hidden/backgrounded.

.DESCRIPTION
    Registers (creating or replacing) a Task Scheduler task named
    'AttachYubiKeyToWSL' with an event trigger on USB device-connect events
    (Microsoft-Windows-DriverFrameworks-UserMode/Operational, Event ID 2003).
    That event fires for any USB device; attach_yubikey.ps1 no-ops when it
    isn't a YubiKey.

    attach_yubikey.ps1 must already be deployed at
    %USERPROFILE%\Documents\Scripts\attach_yubikey.ps1.

    The task runs as the registering user (Interactive logon, not SYSTEM) with
    the highest privileges, so it only fires while that user is logged on.
    `usbipd attach --wsl` shells out to wsl.exe, which Microsoft Store WSL
    cannot launch from Session 0 (https://github.com/microsoft/WSL/issues/9231).

    The action runs a generated VBScript wrapper
    (run_attach_yubikey_hidden.vbs, in the same directory) through wscript.exe,
    because powershell.exe -WindowStyle Hidden still flashes a console window.
    Disabling Windows Script Host (see windows_setup.ps1) breaks it. Each
    attach run is stopped after 5 minutes.

    Safe to re-run. -Remove unregisters the task and deletes the wrapper,
    leaving attach_yubikey.ps1 in place. Supports -WhatIf/-Confirm.

    Superseded; see the note for this script in the README.

.PARAMETER Remove
    Unregister the scheduled task and delete the generated VBScript wrapper
    instead of registering.

.EXAMPLE
    .\register_yubikey_attach_task.ps1

    Registers (or refreshes) the AttachYubiKeyToWSL scheduled task.

.EXAMPLE
    .\register_yubikey_attach_task.ps1 -Remove

    Unregisters the task and deletes the generated VBScript wrapper.

.NOTES
    Requirements: Windows, PowerShell 5.1+, Windows Task Scheduler
    (ScheduledTasks module, built in), run elevated.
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

$ScriptsDir = Join-Path $env:USERPROFILE 'Documents\Scripts'
$AttachScript = Join-Path $ScriptsDir 'attach_yubikey.ps1'

$TaskUserId = "$env:USERDOMAIN\$env:USERNAME"

$PowerShellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$WScriptExe = Join-Path $env:SystemRoot 'System32\wscript.exe'
$HiddenWrapperScript = Join-Path $ScriptsDir 'run_attach_yubikey_hidden.vbs'

$EventLogName = 'Microsoft-Windows-DriverFrameworks-UserMode/Operational'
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

    if (Test-Path -LiteralPath $HiddenWrapperScript) {
        if ($PSCmdlet.ShouldProcess($HiddenWrapperScript, 'Delete VBScript wrapper')) {
            Remove-Item -LiteralPath $HiddenWrapperScript -Force
            Write-Output "Removed $HiddenWrapperScript"
        }
    }

    exit 0
}

if (-not (Test-Path -LiteralPath $AttachScript)) {
    Write-Error "attach_yubikey.ps1 not found at $AttachScript - copy it into that folder first."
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

$log = Get-WinEvent -ListLog $EventLogName -ErrorAction SilentlyContinue
if ($null -eq $log) {
    Write-Error "Event log channel '$EventLogName' not found on this system."
    exit 1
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
}

# VBScript string literals escape an embedded quote by doubling it.
$innerCommandLine = "`"$PowerShellExe`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$AttachScript`""
$vbsEscapedCommandLine = $innerCommandLine -replace '"', '""'

$vbsContent = @"
Set objShell = CreateObject("WScript.Shell")
objShell.Run "$vbsEscapedCommandLine", 0, True
"@

function Test-HiddenWrapper {
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $ExpectedContent
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Write-Verbose "VBScript wrapper missing: $Path"
        return $false
    }

    try {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
    }
    catch {
        Write-Verbose "VBScript wrapper unreadable ($($_.Exception.Message)): $Path"
        return $false
    }

    # Set-Content -Encoding Unicode writes UTF-16LE with a BOM (0xFF 0xFE).
    if ($bytes.Length -lt 2 -or $bytes[0] -ne 0xFF -or $bytes[1] -ne 0xFE) {
        Write-Verbose "VBScript wrapper is not UTF-16LE: $Path"
        return $false
    }

    $actual = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::Unicode)
    $normActual = ($actual -replace "`r`n", "`n").Trim()
    $normExpected = ($ExpectedContent -replace "`r`n", "`n").Trim()
    if ($normActual -ne $normExpected) {
        Write-Verbose "VBScript wrapper content is out of date: $Path"
        return $false
    }

    return $true
}

if (Test-HiddenWrapper -Path $HiddenWrapperScript -ExpectedContent $vbsContent) {
    Write-Output "VBScript wrapper is current: $HiddenWrapperScript"
}
elseif ($PSCmdlet.ShouldProcess($HiddenWrapperScript, 'Write VBScript wrapper')) {
    # UTF-16LE (with BOM) so wscript reads the paths correctly even if the
    # username / deployment path contains non-ASCII characters.
    Set-Content -LiteralPath $HiddenWrapperScript -Value $vbsContent -Encoding Unicode

    if (-not (Test-HiddenWrapper -Path $HiddenWrapperScript -ExpectedContent $vbsContent)) {
        Write-Error "VBScript wrapper failed validation after writing: $HiddenWrapperScript"
        exit 1
    }
    Write-Output "VBScript wrapper (re)generated: $HiddenWrapperScript"
}

# //B (batch mode) suppresses wscript's own error dialogs/prompts.
$action = New-ScheduledTaskAction -Execute $WScriptExe `
    -Argument "//B `"$HiddenWrapperScript`""

$triggerClass = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace 'Root/Microsoft/Windows/TaskScheduler'
$trigger = New-CimInstance -CimClass $triggerClass -ClientOnly
$trigger.Subscription = @"
<QueryList><Query Id="0" Path="$EventLogName"><Select Path="$EventLogName">*[System[(EventID=$EventId)]]</Select></Query></QueryList>
"@
$trigger.Enabled = $true

$principal = New-ScheduledTaskPrincipal -UserId $TaskUserId -LogonType Interactive -RunLevel Highest

# ExecutionTimeLimit caps a stuck usbipd/wsl.exe invocation so it can't block
# every later trigger (MultipleInstances IgnoreNew would drop them otherwise).
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -MultipleInstances IgnoreNew `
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
