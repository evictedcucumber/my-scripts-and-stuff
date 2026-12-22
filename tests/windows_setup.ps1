<#
.SYNOPSIS
    Self-checks for the logic in scripts/setup/windows_setup.ps1.

.DESCRIPTION
    Parses the script, loads only the functions under test (never runs it), and
    checks them against temp files and stubs. Prints one line per failure and
    exits 1 if any check failed.

.NOTES
    Run from the repo root: pwsh -NoProfile -NonInteractive -File tests/windows_setup.ps1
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
$scriptPath = Join-Path $repoRoot 'scripts/setup/windows_setup.ps1'
$functionNames = 'Get-ListEntryName', 'Get-LocalPasswordPolicy', 'Set-PasswordPolicy', 'Get-AuditSetting', 'Set-AuditPolicy', 'Remove-OldTempItem', 'Clear-TempFolder'
. ([scriptblock]::Create((Get-LoadableText -Path $scriptPath -FunctionName $functionNames)))

# Stubs: they replace every call that would read or change the machine.
function Get-Item {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test stub that keeps the code under test off the real system.')]
    param()
    $script:StubItem
}
function Get-ChildItem {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test stub that keeps the code under test off the real system.')]
    param()
    $script:ChildItemCalls++
}
function Add-StepWarning { param([string]$Message) $script:StepWarnings.Add($Message) }
function secedit.exe {
    [System.IO.File]::WriteAllText($args[2], $script:SeceditText, [System.Text.UnicodeEncoding]::new($false, $true))
    $global:LASTEXITCODE = $script:SeceditExit
}
function auditpol.exe {
    if ($args[0] -eq '/backup') {
        [System.IO.File]::WriteAllLines(($args[1] -replace '^/file:'), [string[]]$script:AuditRows)
    }
    else {
        $script:AuditCalls.Add(($args -join ' '))
    }
    $global:LASTEXITCODE = $script:AuditExit
}
function net.exe {
    $script:NetCalls.Add(($args -join ' '))
    $global:LASTEXITCODE = $script:NetExit
}

function Get-FakeKey {
    param([System.Collections.Specialized.OrderedDictionary]$Values)
    $key = [pscustomobject]@{ Values = $Values }
    Add-Member -InputObject $key -MemberType ScriptMethod -Name GetValueNames -Value { @($this.Values.Keys) }
    Add-Member -InputObject $key -MemberType ScriptMethod -Name GetValue -Value { param($Name) $this.Values[$Name] }
    $key
}

$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) "windows_setup_test_$([guid]::NewGuid().ToString('N'))"
$savedTemp = $env:TEMP
$global:LASTEXITCODE = 0
try {
    New-Item -ItemType Directory -Path $testRoot | Out-Null

    # Get-ListEntryName
    $script:StubItem = $null
    Assert-Equal 'list: missing key' '1' (Get-ListEntryName -Path 'HKCU:\x' -Value 'v')
    $script:StubItem = Get-FakeKey ([ordered]@{})
    Assert-Equal 'list: empty key' '1' (Get-ListEntryName -Path 'HKCU:\x' -Value 'v')
    $script:StubItem = Get-FakeKey ([ordered]@{ '1' = 'a'; '2' = 'b' })
    Assert-Equal 'list: value present' '2' (Get-ListEntryName -Path 'HKCU:\x' -Value 'b')
    Assert-Equal 'list: value absent gets the next number' '3' (Get-ListEntryName -Path 'HKCU:\x' -Value 'c')
    Assert-Equal 'list: match is case-sensitive' '3' (Get-ListEntryName -Path 'HKCU:\x' -Value 'B')
    $script:StubItem = Get-FakeKey ([ordered]@{ '1' = 'a'; '5' = 'b'; 'MRUList' = 'x'; '' = 'default' })
    Assert-Equal 'list: next number follows the highest, names that are not numbers are ignored' '6' (Get-ListEntryName -Path 'HKCU:\x' -Value 'c')
    $script:StubItem = Get-FakeKey ([ordered]@{ '1' = 7 })
    Assert-Equal 'list: non-string data compares as text' '1' (Get-ListEntryName -Path 'HKCU:\x' -Value '7')

    # Set-AdobeHostsBlock: only its merge statements run (from the list text to the desired lines);
    # the download, hash check, hosts path and file reads and writes are left out.
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$errors)
    $hostsFunction = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Set-AdobeHostsBlock' }, $true)
    $statements = @($hostsFunction.Body.EndBlock.Statements)
    function Get-AssignedName {
        param($Statement)
        if ($Statement -is [System.Management.Automation.Language.AssignmentStatementAst] -and
            $Statement.Left -is [System.Management.Automation.Language.VariableExpressionAst]) {
            return $Statement.Left.VariablePath.UserPath
        }
        ''
    }
    $names = @($statements | ForEach-Object { Get-AssignedName $_ })
    $first = [array]::IndexOf($names, 'listText')
    $last = [array]::IndexOf($names, 'desiredLines')
    Assert-Equal 'hosts: merge statements found' $true (($first -ge 0) -and ($last -gt $first))
    $mergeText = (($statements[($first + 1)..$last] | Where-Object { (Get-AssignedName $_) -notin 'hostsPath', 'currentLines' } |
            ForEach-Object { $_.Extent.Text }) -join "`n")
    $merge = [scriptblock]::Create("param(`$listText, `$currentLines, `$hostsPath)`n$mergeText`n[pscustomobject]@{ Entries = @(`$entries); Desired = @(`$desiredLines) }")
    function Merge-HostFile {
        param([string]$ListText, [string[]]$CurrentLines = @())
        & $merge $ListText $CurrentLines 'hosts'
    }

    $empty = Merge-HostFile ''
    $begin = $empty.Desired[0]
    $end = $empty.Desired[-1]
    Assert-Equal 'hosts: empty list gives an empty block' 2 $empty.Desired.Count
    $list = "# comment`r`n`r`n0.0.0.0 a.example.com`r`n  0.0.0.0   b-b.example.com  # note`n0.0.0.0 c_c.example.com`n"
    $result = Merge-HostFile $list @('127.0.0.1 localhost', '# mine')
    Assert-Equal 'hosts: entries normalised, comments and blanks dropped' @('0.0.0.0 a.example.com', '0.0.0.0 b-b.example.com', '0.0.0.0 c_c.example.com') $result.Entries
    Assert-Equal 'hosts: block appended to a file without one' @('127.0.0.1 localhost', '# mine', $begin, '0.0.0.0 a.example.com', '0.0.0.0 b-b.example.com', '0.0.0.0 c_c.example.com', $end) $result.Desired

    $current = @('127.0.0.1 localhost', $begin, '0.0.0.0 old.example.com', $end, '# after')
    $result = Merge-HostFile '0.0.0.0 new.example.com' $current
    Assert-Equal 'hosts: old block replaced, lines around it kept' @('127.0.0.1 localhost', '# after', $begin, '0.0.0.0 new.example.com', $end) $result.Desired
    $result = Merge-HostFile '0.0.0.0 new.example.com' @($begin, 'x', $end, 'mid', $begin, 'y', $end)
    Assert-Equal 'hosts: every old block removed, one written' @('mid', $begin, '0.0.0.0 new.example.com', $end) $result.Desired
    $same = Merge-HostFile '0.0.0.0 new.example.com' @('127.0.0.1 localhost')
    $again = Merge-HostFile '0.0.0.0 new.example.com' $same.Desired
    Assert-Equal 'hosts: a second merge changes nothing' $same.Desired $again.Desired
    Assert-Failure 'hosts: block without its end' { Merge-HostFile '0.0.0.0 a.example.com' @('x', $begin, 'y') } 'without'
    Assert-Failure 'hosts: other address in the list' { Merge-HostFile '127.0.0.1 a.example.com' } 'Unexpected line'
    Assert-Failure 'hosts: bad host name in the list' { Merge-HostFile '0.0.0.0 a.example.com/x' } 'Unexpected line'
    Assert-Failure 'hosts: extra field in the list' { Merge-HostFile '0.0.0.0 a.example.com b.example.com' } 'Unexpected line'

    # Get-LocalPasswordPolicy and Set-PasswordPolicy (secedit.exe and net.exe are stubs)
    $env:TEMP = $testRoot
    function Invoke-PasswordPolicy {
        param([int]$Length, [int]$Threshold, [switch]$DryRun, [int]$NetExit = 0)
        $script:SeceditText = "[System Access]`r`nMinimumPasswordLength = $Length`r`nLockoutBadCount = $Threshold`r`n"
        $script:SeceditExit = 0
        $script:NetExit = $NetExit
        $script:NetCalls = [System.Collections.Generic.List[string]]::new()
        $script:StepWarnings = [System.Collections.Generic.List[string]]::new()
        Set-PasswordPolicy -WhatIf:$DryRun -Confirm:$false *> $null
        @($script:NetCalls)
    }
    $script:SeceditText = "MinimumPasswordLength = 9`r`nLockoutBadCount = 3`r`n"
    $script:SeceditExit = 0
    $policy = Get-LocalPasswordPolicy
    Assert-Equal 'policy read: values' @(9, 3) @($policy.MinimumLength, $policy.LockoutThreshold)
    $script:SeceditText = "MinimumPasswordLength = 9`r`n"
    Assert-Failure 'policy read: key missing' { Get-LocalPasswordPolicy } 'missing from the secedit export'
    $script:SeceditText = "MinimumPasswordLength = 9`r`nLockoutBadCount = 3`r`n"
    $script:SeceditExit = 1
    Assert-Failure 'policy read: secedit fails' { Get-LocalPasswordPolicy } 'secedit /export failed'
    Assert-Equal 'policy read: no export file left behind' 0 @([System.IO.Directory]::GetFiles($testRoot, 'windows_setup_secpol_*')).Count

    Assert-Equal 'policy: both fine' @() @(Invoke-PasswordPolicy 14 10)
    Assert-Equal 'policy: stricter values are kept' @() @(Invoke-PasswordPolicy 20 3)
    Assert-Equal 'policy: lowest lockout threshold is fine' @() @(Invoke-PasswordPolicy 14 1)
    Assert-Equal 'policy: short length' @('accounts /minpwlen:14') @(Invoke-PasswordPolicy 13 10)
    Assert-Equal 'policy: lockout never' @('accounts /lockoutthreshold:10') @(Invoke-PasswordPolicy 14 0)
    Assert-Equal 'policy: lockout too lax' @('accounts /lockoutthreshold:10') @(Invoke-PasswordPolicy 14 11)
    Assert-Equal 'policy: both change in one call' @('accounts /minpwlen:14 /lockoutthreshold:10') @(Invoke-PasswordPolicy 0 0)
    Assert-Equal 'policy: -WhatIf changes nothing' @() @(Invoke-PasswordPolicy 0 0 -DryRun)
    Assert-Equal 'policy: -WhatIf leaves no export file behind' 0 @([System.IO.Directory]::GetFiles($testRoot, 'windows_setup_secpol_*')).Count
    Assert-Failure 'policy: net accounts fails' { Invoke-PasswordPolicy 0 0 -NetExit 2 } 'net accounts failed'

    $script:SeceditText = 'garbage'
    $script:SeceditExit = 0
    $script:NetCalls = [System.Collections.Generic.List[string]]::new()
    $script:StepWarnings = [System.Collections.Generic.List[string]]::new()
    Set-PasswordPolicy -Confirm:$false | Out-Null
    Assert-Equal 'policy: unreadable policy warns and changes nothing' @(1, 0) @($script:StepWarnings.Count, $script:NetCalls.Count)

    # Get-AuditSetting and Set-AuditPolicy (auditpol.exe is a stub that writes a German backup file)
    $logon = '{0CCE9215-69AE-11D9-BED3-505054503030}'
    $script:AuditSubcategories = @(@{ Name = 'Logon'; Guid = $logon; Success = $true; Failure = $true })
    function Invoke-AuditPolicy {
        param([int]$Setting, [switch]$DryRun, [string]$Guid = $logon)
        $script:AuditExit = 0
        $script:AuditCalls = [System.Collections.Generic.List[string]]::new()
        $script:AuditRows = @(
            'Computername,Richtlinienziel,Unterkategorie,Unterkategorie-GUID,Aufnahmeeinstellung,Ausschlusseinstellung,Einstellungswert'
            "PC,System,Anmelden,$Guid,Erfolg und Fehler,,$Setting"
            "PC,S-1-5-21-1,Anmelden,$Guid,Erfolg,,3"
            'PC,,Option:CrashOnAuditFail,,Deaktiviert,,0'
        )
        Set-AuditPolicy -WhatIf:$DryRun -Confirm:$false *> $null
        @($script:AuditCalls)
    }
    Assert-Equal 'audit: both already on' @() @(Invoke-AuditPolicy 3)
    Assert-Equal 'audit: only failure missing' @("/set /subcategory:$logon /failure:enable") @(Invoke-AuditPolicy 1)
    Assert-Equal 'audit: only success missing' @("/set /subcategory:$logon /success:enable") @(Invoke-AuditPolicy 2)
    Assert-Equal 'audit: both missing' @("/set /subcategory:$logon /success:enable /failure:enable") @(Invoke-AuditPolicy 0)
    Assert-Equal 'audit: -WhatIf changes nothing' @() @(Invoke-AuditPolicy 0 -DryRun)
    Assert-Failure 'audit: subcategory missing from the backup' { Invoke-AuditPolicy 3 -Guid '{00000000-0000-0000-0000-000000000000}' } 'failed: Logon'
    $script:AuditExit = 5
    Assert-Failure 'audit: backup fails' { Get-AuditSetting } 'auditpol /backup failed'
    Assert-Equal 'audit: no backup file left behind' 0 @([System.IO.Directory]::GetFiles($testRoot, 'windows_setup_audit_*')).Count

    # Remove-OldTempItem (real files in the temp folder only; folders are not deleted, which needs cmd.exe)
    function Get-TempItem {
        param([string]$Name)
        Microsoft.PowerShell.Management\Get-ChildItem -LiteralPath $testRoot -Force | Where-Object Name -eq $Name
    }
    $cutoff = (Get-Date).AddHours(-24)
    $oldFile = Join-Path $testRoot 'old.txt'
    $newFile = Join-Path $testRoot 'new.txt'
    Set-Content -LiteralPath $oldFile -Value 'x' -Encoding ASCII
    Set-Content -LiteralPath $newFile -Value 'x' -Encoding ASCII
    ([System.IO.FileInfo]::new($oldFile)).LastWriteTime = (Get-Date).AddDays(-3)
    Assert-Equal 'temp item: recent file is left' 1 (Remove-OldTempItem -Item (Get-TempItem 'new.txt') -Cutoff $cutoff)
    Assert-Equal 'temp item: recent file still exists' $true (Test-Path -LiteralPath $newFile)
    Assert-Equal 'temp item: old file is deleted' 0 (Remove-OldTempItem -Item (Get-TempItem 'old.txt') -Cutoff $cutoff)
    Assert-Equal 'temp item: old file is gone' $false (Test-Path -LiteralPath $oldFile)
    $recentDir = Join-Path $testRoot 'recent'
    New-Item -ItemType Directory -Path $recentDir | Out-Null
    Assert-Equal 'temp item: recent folder is left' 1 (Remove-OldTempItem -Item (Get-TempItem 'recent') -Cutoff $cutoff)
    Assert-Equal 'temp item: recent folder still exists' $true (Test-Path -LiteralPath $recentDir)

    $target = Join-Path $testRoot 'target.txt'
    $link = Join-Path $testRoot 'link.txt'
    Set-Content -LiteralPath $target -Value 'x' -Encoding ASCII
    ([System.IO.FileInfo]::new($target)).LastWriteTime = (Get-Date).AddDays(-3)
    $linked = $true
    try {
        New-Item -ItemType SymbolicLink -Path $link -Target $target | Out-Null
    }
    catch {
        $linked = $false
        Write-Output "SKIP temp item: link check, no symbolic link allowed here ($($_.Exception.Message))"
    }
    if ($linked) {
        Assert-Equal 'temp item: old link is left' 1 (Remove-OldTempItem -Item (Get-TempItem 'link.txt') -Cutoff $cutoff)
        Assert-Equal 'temp item: link and target still exist' @($true, $true) @((Test-Path -LiteralPath $link), (Test-Path -LiteralPath $target))
    }

    # Clear-TempFolder guards. -WhatIf and a Get-ChildItem stub mean nothing is listed or deleted.
    # Off Windows, GetFolderPath('Windows') is empty and the real Join-Path rejects it.
    function Join-Path {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test stub that keeps the code under test off the real system.')]
        param([AllowEmptyString()][string]$Path, [string]$ChildPath)
        if ($Path -eq '') { return $ChildPath }
        Microsoft.PowerShell.Management\Join-Path -Path $Path -ChildPath $ChildPath
    }
    function Invoke-ClearTemp {
        param([string]$Temp, [IO.FileAttributes]$Attributes = [IO.FileAttributes]::Directory)
        $env:TEMP = $Temp
        $script:StubItem = [pscustomobject]@{ Attributes = $Attributes }
        $script:StepWarnings = [System.Collections.Generic.List[string]]::new()
        $script:ChildItemCalls = 0
        Clear-TempFolder -WhatIf | Out-Null
        @($script:StepWarnings)
    }
    $warnings = Invoke-ClearTemp ''
    Assert-Equal 'clear: empty TEMP is skipped with a warning' 1 @($warnings | Where-Object { $_ -match 'empty; skipped' }).Count
    $driveRoot = [System.IO.Path]::GetPathRoot($testRoot)
    $warnings = Invoke-ClearTemp $driveRoot
    Assert-Equal 'clear: drive root is refused' 1 @($warnings | Where-Object { $_ -like 'Refusing to empty *: it is a drive root or a link.' -and $_ -like "*$driveRoot*" }).Count
    $warnings = Invoke-ClearTemp $testRoot ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)
    Assert-Equal 'clear: link is refused' 1 @($warnings | Where-Object { $_ -like "Refusing to empty $testRoot*" }).Count
    Assert-Equal 'clear: nothing listed after a refusal' 0 $script:ChildItemCalls
    $warnings = Invoke-ClearTemp $testRoot
    Assert-Equal 'clear: ordinary folder is not refused' 0 @($warnings | Where-Object { $_ -like 'Refusing*' }).Count
    Assert-Equal 'clear: -WhatIf lists and deletes nothing' 0 $script:ChildItemCalls
    Remove-Item -LiteralPath Function:\Join-Path
}
finally {
    $env:TEMP = $savedTemp
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Output "$($script:Checked - $script:Failed) of $($script:Checked) checks passed"
if ($script:Failed -gt 0) {
    exit 1
}
