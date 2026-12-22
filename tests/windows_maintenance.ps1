<#
.SYNOPSIS
    Self-checks for the pure logic in scripts/maintenance/windows_maintenance.ps1.

.DESCRIPTION
    Parses the script, loads only the functions under test (never runs it), and
    checks them against temp files and stubs. Prints one line per failure and
    exits 1 if any check failed.

.NOTES
    Run from the repo root: pwsh -NoProfile -NonInteractive -File tests/windows_maintenance.ps1
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Checked = 0
$script:Failed = 0

function Format-Value {
    param($Value)
    ConvertTo-Json -InputObject $Value -Compress -Depth 3
}

function Assert-Equal {
    param([string]$Name, $Expected, $Actual)
    $script:Checked++
    $want = Format-Value $Expected
    $got = Format-Value $Actual
    if ($want -cne $got) {
        $script:Failed++
        Write-Output "FAIL ${Name}: expected $want, got $got"
    }
}

function Assert-Failure {
    param([string]$Name, [scriptblock]$Action, [string]$Pattern)
    $script:Checked++
    try {
        & $Action | Out-Null
    }
    catch {
        if ($_.Exception.Message -notmatch $Pattern) {
            $script:Failed++
            Write-Output "FAIL ${Name}: expected an error matching '$Pattern', got '$($_.Exception.Message)'"
        }
        return
    }
    $script:Failed++
    Write-Output "FAIL ${Name}: expected an error matching '$Pattern', but none was thrown"
}

# Text of the named top-level functions plus the top-level assignments of plain string
# constants (script-level patterns the functions may read), so the script never runs.
function Get-LoadableText {
    param([string]$Path, [string[]]$FunctionName)
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$errors)
    if ($errors) {
        throw "Cannot parse ${Path}: $($errors[0].Message)"
    }
    $statements = @($ast.EndBlock.Statements)
    $constants = $statements | Where-Object {
        $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $_.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
        $_.Right -is [System.Management.Automation.Language.CommandExpressionAst] -and
        $_.Right.Expression -is [System.Management.Automation.Language.StringConstantExpressionAst]
    }
    $functions = foreach ($name in $FunctionName) {
        $found = $statements | Where-Object {
            $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $name
        }
        if (-not $found) {
            throw "Function $name not found in $Path"
        }
        $found
    }
    (@($constants) + @($functions) | ForEach-Object { $_.Extent.Text }) -join "`n"
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$scriptPath = Join-Path $repoRoot 'scripts/maintenance/windows_maintenance.ps1'
$functionNames = 'Get-PropertyValue', 'Format-ProcessArgument', 'Test-StepAuthorized', 'Resolve-UpdateOutcome',
'Get-WingetIgnoreList', 'Get-SfcOutcome', 'Format-WrappedLine', 'Get-WslCompactionBlocker', 'Get-MaintenancePlan',
'Invoke-WslCompaction', 'Get-FixedVolume', 'Invoke-VolumeOptimization', 'Invoke-DefenderMaintenance'
. ([scriptblock]::Create((Get-LoadableText -Path $scriptPath -FunctionName $functionNames)))

# Stub for the one registry reader Resolve-UpdateOutcome calls.
function Test-PendingReboot { $script:PendingReboot }

$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) "windows_maintenance_test_$([guid]::NewGuid().ToString('N'))"
$savedSystemRoot = $env:SystemRoot
try {
    New-Item -ItemType Directory -Path $testRoot | Out-Null

    # Format-ProcessArgument
    $q = '"'
    $bs = '\'
    Assert-Equal 'arg plain' 'abc' (Format-ProcessArgument 'abc')
    Assert-Equal 'arg plain with trailing backslash is untouched' 'C:\x\' (Format-ProcessArgument 'C:\x\')
    Assert-Equal 'arg empty' "$q$q" (Format-ProcessArgument '')
    Assert-Equal 'arg space' "${q}a b$q" (Format-ProcessArgument 'a b')
    Assert-Equal 'arg quote' "${q}a${bs}${q}b$q" (Format-ProcessArgument "a${q}b")
    Assert-Equal 'arg backslash before quote is doubled' "${q}a${bs}${bs}${bs}${q}b$q" (Format-ProcessArgument "a${bs}${q}b")
    Assert-Equal 'arg trailing backslashes doubled when quoted' "${q}C:${bs}Program Files${bs}x${bs}${bs}$q" (Format-ProcessArgument 'C:\Program Files\x\')
    Assert-Equal 'arg backslash mid-path stays single' "${q}C:${bs}a b${bs}c$q" (Format-ProcessArgument 'C:\a b\c')

    # Test-StepAuthorized
    $script:RunsRoot = [System.IO.Path]::GetFullPath((Join-Path $testRoot 'runs'))
    $runDir = Join-Path $script:RunsRoot '20260101_120000'
    New-Item -ItemType Directory -Path (Join-Path $runDir 'Step1') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $runDir 'Step1/nonce.txt') -Value 'AbC123' -Encoding ASCII
    $nested = Join-Path (Join-Path $script:RunsRoot 'sub') '20260101_120000'
    New-Item -ItemType Directory -Path (Join-Path $nested 'Step1') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $nested 'Step1/nonce.txt') -Value 'AbC123' -Encoding ASCII
    $badName = Join-Path $script:RunsRoot 'latest'
    New-Item -ItemType Directory -Path (Join-Path $badName 'Step1') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $badName 'Step1/nonce.txt') -Value 'AbC123' -Encoding ASCII

    Assert-Equal 'auth ok (file has trailing newline)' $true (Test-StepAuthorized -RunDir $runDir -Step 'Step1' -Nonce 'AbC123')
    Assert-Equal 'auth wrong nonce' $false (Test-StepAuthorized -RunDir $runDir -Step 'Step1' -Nonce 'abc124')
    Assert-Equal 'auth nonce is case-sensitive' $false (Test-StepAuthorized -RunDir $runDir -Step 'Step1' -Nonce 'abc123')
    Assert-Equal 'auth missing step folder' $false (Test-StepAuthorized -RunDir $runDir -Step 'Other' -Nonce 'AbC123')
    Assert-Equal 'auth run dir not named like a run' $false (Test-StepAuthorized -RunDir $badName -Step 'Step1' -Nonce 'AbC123')
    Assert-Equal 'auth run dir not a direct child of the runs root' $false (Test-StepAuthorized -RunDir $nested -Step 'Step1' -Nonce 'AbC123')
    Assert-Equal 'auth run dir outside the runs root' $false (Test-StepAuthorized -RunDir (Join-Path $testRoot '20260101_120000') -Step 'Step1' -Nonce 'AbC123')

    # Resolve-UpdateOutcome
    function Invoke-Outcome {
        param([object[]]$Rows, [bool]$Reboot = $false)
        $script:PendingReboot = $Reboot
        $script:StepStatus = 'OK'
        $script:StepDetail = ''
        $script:RebootRequired = $false
        $threw = ''
        try {
            Resolve-UpdateOutcome -Applied $Rows -Noun 'update'
        }
        catch {
            $threw = $_.Exception.Message
        }
        [pscustomobject]@{ Status = $script:StepStatus; Detail = $script:StepDetail; Reboot = $script:RebootRequired; Threw = $threw }
    }
    function Get-FakeRow {
        param([string]$Title, [string]$KB = '', [string]$Result, [string]$ResultCode, [string]$Status)
        $row = [ordered]@{ Title = $Title; KB = $KB }
        if ($Result) { $row.Result = $Result }
        if ($ResultCode) { $row.ResultCode = $ResultCode }
        if ($Status) { $row.Status = $Status }
        [pscustomobject]$row
    }

    $r = Invoke-Outcome @()
    Assert-Equal 'outcome none: detail' '0 update(s) installed' $r.Detail
    Assert-Equal 'outcome none: status' 'OK' $r.Status

    $r = Invoke-Outcome @((Get-FakeRow 'A' 'KB1' -Status 'A--'), (Get-FakeRow 'A' 'KB1' -Status 'D--'), (Get-FakeRow 'A' 'KB1' -Result 'Installed' -Status '-I-'))
    Assert-Equal 'outcome stages of one update count once' '1 update(s) installed' $r.Detail
    Assert-Equal 'outcome installed: status' 'OK' $r.Status

    $r = Invoke-Outcome @((Get-FakeRow 'A' 'KB1' -ResultCode '2'), (Get-FakeRow 'B' 'KB2' -Status '-I-'))
    Assert-Equal 'outcome ResultCode 2 and Status flag I are installed' '2 update(s) installed' $r.Detail

    $r = Invoke-Outcome @((Get-FakeRow 'A' 'KB1' -Result 'Installed'), (Get-FakeRow 'B' 'KB2' -Result 'Failed'))
    Assert-Equal 'outcome some failed: detail' '1 update(s) installed; 1 failed: B' $r.Detail
    Assert-Equal 'outcome some failed: status' 'WARN' $r.Status
    Assert-Equal 'outcome some failed: no throw' '' $r.Threw

    $r = Invoke-Outcome @((Get-FakeRow 'A' 'KB1' -ResultCode '4'), (Get-FakeRow 'B' 'KB2' -Result 'Aborted'), (Get-FakeRow 'C' 'KB3' -ResultCode '5'))
    Assert-Equal 'outcome all failed throws the detail' '0 update(s) installed; 3 failed: A, B, C' $r.Threw
    Assert-Equal 'outcome all failed keeps the detail' '0 update(s) installed; 3 failed: A, B, C' $r.Detail

    $r = Invoke-Outcome @((Get-FakeRow 'A' 'KB1' -Result 'Installed'), (Get-FakeRow 'B' 'KB2' -Status 'A--'))
    Assert-Equal 'outcome not installed: detail' '1 update(s) installed; 1 not installed: B' $r.Detail
    Assert-Equal 'outcome not installed: status' 'WARN' $r.Status

    $r = Invoke-Outcome @((Get-FakeRow 'No KB' -Result 'Installed'), (Get-FakeRow 'No KB' -Result 'Failed'))
    Assert-Equal 'outcome without KB is keyed by title (last row wins)' '0 update(s) installed; 1 failed: No KB' $r.Threw

    $r = Invoke-Outcome @([pscustomobject]@{ Other = 1 }, (Get-FakeRow 'A' 'KB1' -Result 'Installed'))
    Assert-Equal 'outcome ignores rows without a Title' '1 update(s) installed' $r.Detail

    $r = Invoke-Outcome @((Get-FakeRow 'A' 'KB1' -Result 'Installed')) -Reboot $true
    Assert-Equal 'outcome pending reboot: detail' '1 update(s) installed; REBOOT REQUIRED' $r.Detail
    Assert-Equal 'outcome pending reboot: flag' $true $r.Reboot
    $r = Invoke-Outcome @((Get-FakeRow 'A' 'KB1' -Result 'Installed'))
    Assert-Equal 'outcome no pending reboot: flag' $false $r.Reboot

    # Get-WingetIgnoreList
    $ignoreFile = Join-Path $testRoot 'winget_ignore.txt'
    Assert-Equal 'ignore list: missing file' @() @(Get-WingetIgnoreList -Path $ignoreFile)
    Set-Content -LiteralPath $ignoreFile -Encoding UTF8 -Value @(
        '# whole-line comment', '', '   ', 'Microsoft.Edge', '  Git.Git   # trailing comment', '    # indented comment',
        'a+b-c.d', 'Microsoft.Edge', 'not an id', 'Foo/Bar', 'Mozilla.Firefox')
    $ids = @(Get-WingetIgnoreList -Path $ignoreFile -WarningVariable ignoreWarnings -WarningAction SilentlyContinue)
    Assert-Equal 'ignore list: ids, comments dropped, duplicates removed' @('Microsoft.Edge', 'Git.Git', 'a+b-c.d', 'Mozilla.Firefox') $ids
    Assert-Equal 'ignore list: one warning per invalid line' 2 @($ignoreWarnings).Count
    Assert-Equal 'ignore list: warning names the line' $true ("$($ignoreWarnings[0])" -match 'line 9 ignored')
    Set-Content -LiteralPath $ignoreFile -Encoding UTF8 -Value @('# only comments', '')
    Assert-Equal 'ignore list: only comments' @() @(Get-WingetIgnoreList -Path $ignoreFile)

    # Get-SfcOutcome (CBS.log lives under a temp SystemRoot)
    $env:SystemRoot = Join-Path $testRoot 'win'
    $cbsLog = Join-Path $env:SystemRoot 'Logs\CBS\CBS.log'
    New-Item -ItemType Directory -Path (Split-Path -Parent $cbsLog) -Force | Out-Null
    $since = [datetime]'2026-01-01 12:00:00'
    function Get-SfcOutcomeFor {
        param([string[]]$Line)
        Set-Content -LiteralPath $cbsLog -Value $Line -Encoding ASCII
        Get-SfcOutcome -Since $since
    }
    $old = '2026-01-01 11:59:59, Info                  CSI    00000001 [SR] '
    $new = '2026-01-01 12:30:00, Info                  CSI    00000002 [SR] '
    Assert-Equal 'sfc: no log' 'Unknown' (Get-SfcOutcome -Since $since)
    Assert-Equal 'sfc: log without [SR] entries' 'Unknown' (Get-SfcOutcomeFor '2026-01-01 12:30:00, Info CBS Verify complete')
    Assert-Equal 'sfc: clean' 'Clean' (Get-SfcOutcomeFor "${new}Verify complete")
    Assert-Equal 'sfc: only entries before the start' 'Unknown' (Get-SfcOutcomeFor "${old}Verify complete")
    Assert-Equal 'sfc: entry exactly at the start counts' 'Clean' (Get-SfcOutcomeFor "2026-01-01 12:00:00, Info CSI 1 [SR] Verify complete")
    Assert-Equal 'sfc: repaired' 'Repaired' (Get-SfcOutcomeFor "${new}Repairing corrupted file x", "${new}Verify complete")
    Assert-Equal 'sfc: repairing N components counts as repaired' 'Repaired' (Get-SfcOutcomeFor "${new}Repairing 2 components", "${new}Verify complete")
    Assert-Equal 'sfc: repairing 0 components is clean' 'Clean' (Get-SfcOutcomeFor "${new}Repairing 0 components", "${new}Verify complete")
    Assert-Equal 'sfc: cannot repair beats repairing' 'Unrepairable' (Get-SfcOutcomeFor "${new}Repairing 3 components", "${new}Cannot repair member file x", "${new}Verify complete")
    Assert-Equal 'sfc: repaired entries before the start are ignored' 'Clean' (Get-SfcOutcomeFor "${old}Cannot repair member file x", "${new}Verify complete")
    Assert-Equal 'sfc: short and undated [SR] lines are skipped' 'Clean' (Get-SfcOutcomeFor '[SR] x', 'not a date at all [SR] Cannot repair', "${new}Verify complete")

    # Format-WrappedLine, called the way the script does: -Text only
    $a70 = 'a' * 70
    Assert-Equal 'wrap short' @('  - hello world') @(Format-WrappedLine -Text 'hello  world')
    Assert-Equal 'wrap blank text' @('  - ') @(Format-WrappedLine -Text '   ')
    Assert-Equal 'wrap leading and trailing whitespace' @('  - a b') @(Format-WrappedLine -Text "  a`tb  ")
    Assert-Equal 'wrap exactly 76 columns stays on one line' @("  - $a70 b") @(Format-WrappedLine -Text "$a70 b")
    Assert-Equal 'wrap at 77 columns' @("  - $a70", '    bb') @(Format-WrappedLine -Text "$a70 bb")
    $long = 'x' * 100
    Assert-Equal 'wrap a word longer than the width is kept whole' @("  - first", "    $long") @(Format-WrappedLine -Text "first $long")
    $words = 1..60 | ForEach-Object { "word$_" }
    $lines = @(Format-WrappedLine -Text ($words -join ' '))
    Assert-Equal 'wrap long text: no line over 76 columns' 0 @($lines | Where-Object { $_.Length -gt 76 }).Count
    Assert-Equal 'wrap long text: continuation lines indented' 0 @($lines | Select-Object -Skip 1 | Where-Object { -not $_.StartsWith('    ') }).Count
    Assert-Equal 'wrap long text: no words lost' ($words -join ' ') (($lines -join ' ') -replace '^\s*-\s+' -replace '\s+', ' ').Trim()

    # WSL compaction: the plan announces it only when the step would not skip itself
    function Get-Command {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test stub that keeps the code under test off the real system.')]
        [CmdletBinding()]
        param([string]$Name, [string]$CommandType)
        if ($script:Commands -contains $Name) { [pscustomobject]@{ Name = $Name; Source = $Name; Type = $CommandType } }
    }
    function Get-Service {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test stub that keeps the code under test off the real system.')]
        [CmdletBinding()]
        param([string]$Name)
        [pscustomobject]@{ Name = $Name; Status = $script:ServiceStatus }
    }
    function Get-WslInventory { param($ReadErrors) $null = $ReadErrors; $script:Distros }
    function Test-WslRunning { $false }
    function Test-CompactionPlan {
        param([string[]]$Commands, [string]$ServiceStatus = 'Running', [int[]]$DistroVersion = @(2))
        $script:Commands = $Commands
        $script:ServiceStatus = $ServiceStatus
        $script:Distros = @($DistroVersion | ForEach-Object { [pscustomobject]@{ Name = "d$_"; Version = $_; VhdPath = 'missing' } })
        $plan = Get-MaintenancePlan
        $announced = @($plan.Disruptive | Where-Object { $_ -like 'WSL disk compaction: *' }).Count
        $shutdown = @($plan.Disruptive | Where-Object { $_ -like '*the WSL disk compaction step*' }).Count
        $skipped = @($plan.Other | Where-Object { $_ -like 'WSL disk compaction will be skipped: *' }).Count
        @($announced, $shutdown, $skipped)
    }
    $all = 'wsl.exe', 'Optimize-VHD', 'Get-VHD'
    Assert-Equal 'compaction plan: possible' @(1, 1, 0) (Test-CompactionPlan $all)
    Assert-Equal 'compaction plan: vmms stopped' @(0, 0, 1) (Test-CompactionPlan $all -ServiceStatus 'Stopped')
    Assert-Equal 'compaction plan: no Get-VHD' @(0, 0, 1) (Test-CompactionPlan 'wsl.exe', 'Optimize-VHD')
    Assert-Equal 'compaction plan: only WSL 1 distros' @(0, 0, 1) (Test-CompactionPlan $all -DistroVersion 1)
    Assert-Equal 'compaction plan: no WSL' @(0, 0, 0) (Test-CompactionPlan 'Optimize-VHD', 'Get-VHD')
    $null = Test-CompactionPlan $all -ServiceStatus 'Stopped'
    Invoke-WslCompaction *> $null
    Assert-Equal 'compaction step: vmms stopped skips' 'SKIP' $script:StepStatus
    $null = Test-CompactionPlan $all
    Invoke-WslCompaction *> $null
    Assert-Equal 'compaction step: missing disk image warns' 'WARN' $script:StepStatus

    # Invoke-VolumeOptimization: a failed lookup is an error, not "no volumes"
    function Get-Volume {
        [CmdletBinding()]
        param()
        if ($script:VolumeFails) { Write-Error 'lookup failed' }
    }
    $script:VolumeFails = $true
    $ErrorActionPreference = 'Continue'
    Assert-Failure 'optimize: volume lookup fails' { Invoke-VolumeOptimization -Media Hdd } 'lookup failed'
    $ErrorActionPreference = 'Stop'
    $script:VolumeFails = $false
    Invoke-VolumeOptimization -Media Hdd
    Assert-Equal 'optimize: no volumes' 'no eligible hard disk volumes' $script:StepDetail

    # Invoke-DefenderMaintenance: only an explicit false means Defender is off. The signature
    # update stub stops the step there, before any scan.
    function Get-MpComputerStatus { [CmdletBinding()] param() $script:MpStatus }
    function Write-Output {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test stub that stops the step before it scans.')]
        param($InputObject)
        if ($InputObject -like 'Update-MpSignature*') { throw 'reached the signature update' }
        $InputObject
    }
    $script:Commands = @('Get-MpComputerStatus')
    $script:ServiceStatus = 'Running'
    $script:MpStatus = [pscustomobject]@{ AMRunningMode = 'Normal' }
    Assert-Failure 'defender: missing AMServiceEnabled goes ahead' { Invoke-DefenderMaintenance } 'reached the signature update'
    $script:MpStatus = [pscustomobject]@{ AMServiceEnabled = $false; AMRunningMode = 'Normal' }
    $script:StepStatus = 'OK'
    Invoke-DefenderMaintenance | Out-Null
    Assert-Equal 'defender: disabled is skipped' 'SKIP' $script:StepStatus
    Remove-Item -LiteralPath Function:\Write-Output
}
finally {
    $env:SystemRoot = $savedSystemRoot
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Output "$($script:Checked - $script:Failed) of $($script:Checked) checks passed"
if ($script:Failed -gt 0) {
    exit 1
}
