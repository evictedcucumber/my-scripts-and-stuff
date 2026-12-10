<#
.SYNOPSIS
    Compresses the contents of a directory into a password-encrypted 7-Zip
    archive named YYYY-MM-DD.7z.

.DESCRIPTION
    Archives the contents of the given directory recursively, with names stored
    relative to it, so archiving C:\projects\foo puts "bar\baz" at the archive
    root, not "foo\bar\baz". Uses 7-Zip's strongest lossless settings:
    max-compression, solid, encrypted headers.

    Prompts for a password (twice, must not be empty) and encrypts the
    archive's contents and file names with it. The password is passed to 7-Zip
    on stdin, never on the command line.

    The archive is named <YYYY-MM-DD>.7z using today's local date. If that name
    already exists a _2, _3, ... suffix is added, unless -Force is given.

    The archive is first written under a temporary name next to the target and
    verified with `7z t`. Only then is it moved into place (replacing an
    existing archive with -Force). On any failure the temporary file is deleted
    and an existing archive is left untouched. A 7-Zip warning (exit 1, e.g.
    locked files skipped) counts as a failure.

    Symbolic links and junctions are stored as links (7-Zip -snl), not followed.

    Supports -WhatIf and -Confirm.

.PARAMETER Path
    Directory whose contents to archive; must not be empty. Its own name is not
    stored.

.PARAMETER DestinationDirectory
    Where to write the archive; created if missing. Defaults to the current
    user's Downloads folder, resolved from the Downloads known-folder registry
    entry and falling back to %USERPROFILE%\Downloads.

.PARAMETER DictionarySize
    LZMA2 dictionary size (e.g. 64m, 128m, 256m, 512m, 1g). A larger
    dictionary can improve the ratio on big inputs but needs roughly 10x that
    much RAM to compress. Defaults to 256m (~2.5 GiB RAM).

.PARAMETER Force
    Replace an existing archive of the same name instead of adding a numeric
    suffix. The old archive is replaced only after the new one has been
    created and verified.

.EXAMPLE
    .\archive_directory.ps1 C:\projects\foo

    Archives the contents of C:\projects\foo into
    %USERPROFILE%\Downloads\<YYYY-MM-DD>.7z.

.EXAMPLE
    .\archive_directory.ps1 C:\projects\foo -DestinationDirectory D:\backups -WhatIf

    Shows which archive would be created in D:\backups without creating it.

.NOTES
    Requirements: Windows, PowerShell 5.1+, 7-Zip (https://www.7-zip.org)
    under %ProgramFiles%\7-Zip (preferred) or on PATH (7z / 7za).

    Compression is CPU- and RAM-heavy at these settings (see -DictionarySize).
    ACLs, alternate streams and creation/access times are not preserved.
    Needs free space for the temporary archive next to the target.
#>

#Requires -Version 5.1

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory, Position = 0)]
    [string]$Path,

    [string]$DestinationDirectory,

    [ValidatePattern('^\d+[bkmgBKMG]?$')]
    [string]$DictionarySize = '256m',

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-DownloadsFolder {
    # Downloads is a known folder and can be redirected, so prefer the shell
    # folders registry entry over assuming %USERPROFILE%\Downloads.
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders'
    $guid = '{374DE290-123F-4565-9164-39C4925E467B}'
    try {
        $value = (Get-ItemProperty -LiteralPath $key -Name $guid -ErrorAction Stop).$guid
        if ($value) {
            return [Environment]::ExpandEnvironmentVariables($value)
        }
    }
    catch {
        Write-Verbose "Downloads shell-folder lookup failed ($($_.Exception.Message)); using the default path."
    }
    return (Join-Path $env:USERPROFILE 'Downloads')
}

function Resolve-SevenZip {
    $roots = @($env:ProgramW6432, $env:ProgramFiles, ${env:ProgramFiles(x86)}) |
        Where-Object { $_ }
    foreach ($root in $roots) {
        $candidate = Join-Path $root '7-Zip\7z.exe'
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }

    foreach ($name in '7z', '7za') {
        $cmd = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($cmd) {
            return $cmd.Source
        }
    }

    return $null
}

$sevenZip = Resolve-SevenZip
if (-not $sevenZip) {
    Write-Error "7-Zip not found. Install it from https://www.7-zip.org and install it under %ProgramFiles%\7-Zip or put 7z(.exe) on PATH."
    exit 1
}

try {
    $sourcePath = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).ProviderPath
}
catch {
    Write-Error "Path not found: $Path"
    exit 1
}

if (-not (Test-Path -LiteralPath $sourcePath -PathType Container)) {
    Write-Error "Not a directory: $sourcePath"
    exit 1
}

try {
    $sourceEntries = @(Get-ChildItem -LiteralPath $sourcePath -Force -ErrorAction Stop)
}
catch {
    Write-Error "Cannot read directory '$sourcePath': $($_.Exception.Message)"
    exit 1
}

if ($sourceEntries.Count -eq 0) {
    Write-Error "Directory is empty, nothing to archive: $sourcePath"
    exit 1
}

$sourcePath = $sourcePath.TrimEnd('\')
if ($sourcePath -match '^[A-Za-z]:$') {
    # A drive root trimmed to "C:" would mean "current dir on C:" to 7-Zip.
    $sourcePath += '\'
}

# The wildcard makes 7-Zip store names relative to the directory and include
# hidden/dotfile entries.
$sourceSpec = Join-Path $sourcePath '*'

if (-not $DestinationDirectory) {
    $DestinationDirectory = Get-DownloadsFolder
}
# Normalise to an absolute path without requiring the folder to exist yet
# (it is created just before compressing, so -WhatIf stays side-effect free).
$DestinationDirectory =
    $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DestinationDirectory).TrimEnd('\')

if (($DestinationDirectory + '\').StartsWith($sourcePath.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
    Write-Warning "Destination is inside the source directory; 7-Zip skips the archive itself, but a separate destination is cleaner."
}

$dateStamp = Get-Date -Format 'yyyy-MM-dd'
$archivePath = Join-Path $DestinationDirectory "$dateStamp.7z"

if (Test-Path -LiteralPath $archivePath) {
    if (-not $Force) {
        $suffix = 2
        do {
            $archivePath = Join-Path $DestinationDirectory ('{0}_{1}.7z' -f $dateStamp, $suffix)
            $suffix++
        } while (Test-Path -LiteralPath $archivePath)
        Write-Warning "An archive for $dateStamp already exists; using $(Split-Path -Leaf $archivePath)."
    }
}

# Same folder as the target so the final Move-Item is a rename, not a copy.
$tempArchivePath = Join-Path $DestinationDirectory ('{0}.{1}.tmp' -f (Split-Path -Leaf $archivePath), [guid]::NewGuid().ToString('N').Substring(0, 8))

# -p with no value makes 7-Zip read the password from stdin.
$sevenZipArgs = @(
    'a'
    '-t7z'
    '-mx=9'
    '-m0=lzma2'
    '-mfb=273'
    "-md=$DictionarySize"
    '-ms=on'
    '-mqs=on'
    '-ssw'
    '-snl'
    '-bsp1'
    '-mhe=on'
    '-sccUTF-8'
    '-p'
    '--'
    $tempArchivePath
    $sourceSpec
)

Write-Output "Source:  $sourcePath (contents)"
Write-Output "Archive: $archivePath"
Write-Output "7-Zip:   $sevenZip"

if (-not $PSCmdlet.ShouldProcess($archivePath, "Create 7-Zip archive of $sourcePath (contents)")) {
    return
}

$securePassword = Read-Host -Prompt 'Archive password' -AsSecureString
$secureConfirm = Read-Host -Prompt 'Confirm password' -AsSecureString
$password = [System.Net.NetworkCredential]::new('', $securePassword).Password

if (-not $password) {
    Write-Error 'The archive password must not be empty.'
    exit 1
}

if ($password -cne [System.Net.NetworkCredential]::new('', $secureConfirm).Password) {
    Write-Error 'The passwords do not match.'
    exit 1
}

if (-not (Test-Path -LiteralPath $DestinationDirectory)) {
    try {
        New-Item -ItemType Directory -Path $DestinationDirectory -Force | Out-Null
    }
    catch {
        Write-Error "Could not create destination directory '$DestinationDirectory': $($_.Exception.Message)"
        exit 1
    }
}

# UTF-8 without a BOM, so non-ASCII passwords reach 7-Zip intact.
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

try {
    Write-Output 'Compressing at -mx=9 (this can take a while)...'
    $password | & $sevenZip @sevenZipArgs
    $exitCode = $LASTEXITCODE
    if ($exitCode -eq 1) {
        Write-Error '7-Zip finished with warnings (exit 1): some files were skipped (locked or unreadable?). No archive was kept.'
    }
    if ($exitCode -ne 0) {
        Write-Error "7-Zip failed (exit code $exitCode)."
    }
    if (-not (Test-Path -LiteralPath $tempArchivePath)) {
        Write-Error "7-Zip reported success but no archive was produced at $tempArchivePath."
    }

    Write-Output 'Verifying the archive...'
    $password | & $sevenZip t -- $tempArchivePath
    if ($LASTEXITCODE -ne 0) {
        Write-Error "Archive verification failed (7-Zip exit code $LASTEXITCODE). The existing archive, if any, was not touched."
    }

    Move-Item -LiteralPath $tempArchivePath -Destination $archivePath -Force:$Force
}
finally {
    if (Test-Path -LiteralPath $tempArchivePath) {
        Remove-Item -LiteralPath $tempArchivePath -Force
    }
}

$sizeMiB = (Get-Item -LiteralPath $archivePath).Length / 1MB
Write-Output ("Done. {0}  ({1:N1} MiB)" -f $archivePath, $sizeMiB)
