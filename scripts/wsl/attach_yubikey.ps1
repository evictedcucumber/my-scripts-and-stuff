<#
.SYNOPSIS
    Attaches connected YubiKeys to WSL via usbipd-win.

.DESCRIPTION
    Finds every USB device with Yubico's vendor id (VID 1050, any product id)
    and attaches each one that is not already attached to WSL with
    `usbipd attach --wsl`. A device that has never been shared is bound first
    (`usbipd bind`, a one-time persistent operation).

    Devices are read from `usbipd state` (JSON), falling back to parsing
    `usbipd list` text on older usbipd-win versions. If no YubiKey is listed
    yet (e.g. right after plug-in, before enumeration finishes) it retries up
    to 5 times, 2 seconds apart.

    usbipd.exe is taken only from <Program Files>\usbipd-win (never PATH, as
    this runs elevated); the path used is printed.

    Supports -WhatIf/-Confirm. Exits 0 when nothing needs attaching, 1 if any
    device failed.

    Superseded; see the note for this script in the README.

.EXAMPLE
    .\attach_yubikey.ps1

    Attaches the YubiKey to WSL (binding it first if it was never shared).

.EXAMPLE
    .\attach_yubikey.ps1 -WhatIf

    Reports what would be bound and attached without changing anything.

.NOTES
    Requirements: Windows, PowerShell 5.1+, usbipd-win
    (https://github.com/dorssel/usbipd-win), run elevated.
#>

#Requires -Version 5.1
#Requires -RunAsAdministrator

[CmdletBinding(SupportsShouldProcess)]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Yubico's USB vendor id; matches every YubiKey regardless of product id
# (the PID changes with the enabled interfaces).
$YubicoVid = '1050'
$MaxAttempts = 5
$RetrySeconds = 2

function Resolve-Usbipd {
    $installed = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'usbipd-win\usbipd.exe'
    if (Test-Path -LiteralPath $installed -PathType Leaf) {
        return $installed
    }
    return $null
}

function Get-YubiKeyFromState {
    # `usbipd state` (JSON) needs usbipd-win 4.0+. Returns $null if unavailable
    # so the caller falls back to the text output.
    $json = & $script:Usbipd state 2>$null
    if ($LASTEXITCODE -ne 0) {
        return $null
    }

    try {
        $state = ($json -join "`n") | ConvertFrom-Json
    }
    catch {
        Write-Verbose "usbipd state output is not valid JSON: $($_.Exception.Message)"
        return $null
    }
    if ($null -eq $state -or -not ($state.PSObject.Properties.Name -contains 'Devices')) {
        return $null
    }

    $script:StateWorks = $true

    # Devices without a BusId are persisted shares that are not plugged in.
    foreach ($device in @($state.Devices)) {
        if ($device.BusId -and $device.InstanceId -match "VID_$YubicoVid&") {
            [pscustomobject]@{
                BusId    = [string]$device.BusId
                Shared   = [bool]$device.PersistedGuid
                Attached = [bool]$device.ClientIPAddress
            }
        }
    }
}

function Get-YubiKeyFromList {
    # usbipd list columns: BUSID  VID:PID  DEVICE (may contain spaces)  STATE.
    # STATE can be multi-word ("Not shared"), so match it on the whole line.
    $listOutput = & $script:Usbipd list
    if ($LASTEXITCODE -ne 0) {
        throw "'usbipd list' failed (exit code $LASTEXITCODE)."
    }

    foreach ($text in $listOutput) {
        $line = "$text".Trim()
        $busId = ($line -split '\s+')[0]
        # Skips headers and the persisted-devices section (GUID instead of bus id).
        if ($busId -notmatch '^[0-9]+-[0-9]+(\.[0-9]+)*$' -or $line -notmatch "\b${YubicoVid}:[0-9a-fA-F]{4}\b") {
            continue
        }
        [pscustomobject]@{
            BusId    = $busId
            Shared   = $line -notmatch '\bNot shared\b'
            Attached = $line -match '\bAttached\b'
        }
    }
}

function Get-YubiKey {
    $fromState = Get-YubiKeyFromState
    if ($script:StateWorks) {
        return $fromState
    }
    return Get-YubiKeyFromList
}

$script:Usbipd = Resolve-Usbipd
$script:StateWorks = $false
if (-not $script:Usbipd) {
    Write-Error "usbipd.exe not found at '$(Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'usbipd-win')'. Install usbipd-win: https://github.com/dorssel/usbipd-win"
    exit 1
}
Write-Output "Using usbipd: $script:Usbipd"

for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
    $devices = @(Get-YubiKey)
    if ($devices.Count -gt 0) {
        break
    }
    if ($attempt -lt $MaxAttempts) {
        Write-Verbose "No YubiKey listed yet (attempt $attempt of $MaxAttempts); retrying in $RetrySeconds s."
        Start-Sleep -Seconds $RetrySeconds
    }
}

if ($devices.Count -eq 0) {
    Write-Output "No YubiKey (VID $YubicoVid) found after $MaxAttempts attempts."
    exit 0
}

$failed = 0
foreach ($device in $devices) {
    $busId = $device.BusId

    if ($device.Attached) {
        Write-Output "YubiKey already attached to WSL (busid $busId)."
        continue
    }

    if (-not $device.Shared) {
        if ($PSCmdlet.ShouldProcess("USB device $busId", 'Share persistently (usbipd bind, one-time)')) {
            Write-Output "YubiKey (busid $busId) is not shared; binding it now (one-time, persistent)..."
            & $script:Usbipd bind --busid $busId
            if ($LASTEXITCODE -ne 0) {
                Write-Warning "usbipd bind failed for busid $busId (exit code $LASTEXITCODE)."
                $failed++
                continue
            }
        }
    }

    if (-not $PSCmdlet.ShouldProcess("USB device $busId", 'Attach to WSL (usbipd attach --wsl)')) {
        continue
    }

    & $script:Usbipd attach --wsl --busid $busId
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "usbipd attach failed for busid $busId (exit code $LASTEXITCODE)."
        $failed++
        continue
    }

    Write-Output "YubiKey attached to WSL with busid $busId."
}

if ($failed -gt 0) {
    Write-Error "$failed YubiKey(s) could not be attached."
    exit 1
}
