# my-scripts-and-stuff

A repository with all my scripts. Each one is standalone, and its help
(`--help` for bash, `Get-Help <path> -Full` for PowerShell) lists its options and
requirements. See [CLAUDE.md](CLAUDE.md) for repo layout and conventions, and
[docs/standards/](docs/standards/README.md) for the rules every script must
follow.

Getting started: clone the repo, then run `direnv allow` (or `nix develop`) to
load the dev tools the bash scripts need (`flake.nix`, x86_64-linux).

## scripts/archive/archive_directory.ps1

Compresses a directory's contents into a password-encrypted `.7z` with 7-Zip's
strongest settings and saves it in your Downloads folder as `YYYY-MM-DD.7z`.

```powershell
# archives the contents of C:\projects\foo -> %USERPROFILE%\Downloads\2026-09-05.7z
.\scripts\archive\archive_directory.ps1 C:\projects\foo
```

Help: `Get-Help .\scripts\archive\archive_directory.ps1 -Full`

## scripts/git/github_backup.sh

Backs up every repo (public and private) of each GitHub owner in `OWNERS` into
one password-encrypted, timestamped `.7z`. Each repo is a full clone (all
branches and tags) with its submodules, plus Git LFS objects when `git-lfs` is
installed; repos missing either are listed as incomplete. Wikis, issues, pull
requests and releases are not backed up. Exits 1 if any repo failed.

```bash
./scripts/git/github_backup.sh                                   # back up the default OWNERS into $PWD
OWNERS="someone some-org" OUTPUT_DIR=~/backups ./scripts/git/github_backup.sh
```

Help: `./scripts/git/github_backup.sh --help`

## scripts/git/prune_merged.sh

Cleans up the git repo you run it in (from any directory inside it): removes
clean linked worktrees and deletes local branches already merged into `main`.
Prints the plan, with a reason for everything it keeps (dirty, new or unmerged
work), and asks before changing anything.

```bash
./scripts/git/prune_merged.sh            # show the plan, confirm, then prune
./scripts/git/prune_merged.sh -n         # show the plan only
./scripts/git/prune_merged.sh -b develop # check merges against develop instead of main
```

Help: `./scripts/git/prune_merged.sh --help`

## scripts/maintenance/windows_maintenance.ps1

Windows-side helper (not run from WSL/bash) that runs a batch of maintenance
tasks: Windows Update, drivers, winget, DISM/SFC, Disk Cleanup, WSL disk
compaction, a health check, defrag and Defender scans. It asks once up front,
then runs unattended, and relaunches itself elevated. The script and
`winget_ignore.txt` must sit in a folder only administrators can write to.

```powershell
.\scripts\maintenance\windows_maintenance.ps1
```

Optional setup: to skip winget packages, copy
[`winget_ignore.sample.txt`](scripts/maintenance/winget_ignore.sample.txt) to
`winget_ignore.txt` next to the script and list one winget package `Id` per line.

Help: `Get-Help .\scripts\maintenance\windows_maintenance.ps1 -Full`

## scripts/nix/update_flake.sh

Runs `nix flake update` for the flake in the current directory and commits the
`flake.lock` change as `chore(flake): sync YYYY-MM-DD`. Refuses to run with
uncommitted `flake.nix`/`flake.lock` changes. Never pushes.

```bash
cd ~/repos/foo && ~/path/to/my-scripts-and-stuff/scripts/nix/update_flake.sh
```

Help: `./scripts/nix/update_flake.sh --help`

## scripts/setup/windows_setup.ps1

Sets up a Windows host: enables or disables optional features, installs winget
packages, applies ported WinUtil tweaks and hardening, and imports the O&O
ShutUp10++ settings. Idempotent, so re-run it to restore anything missing;
`-WhatIf` is supported. It prompts before irreversible steps; pass
`-Confirm:$false` for unattended runs. Needs Windows PowerShell 5.1.

```powershell
# from an elevated Windows PowerShell prompt
.\scripts\setup\windows_setup.ps1
```

To change the O&O ShutUp10++ settings, set them in the app and replace
[configs/ooshutup10/ooshutup10.cfg](configs/ooshutup10/ooshutup10.cfg) with
**File → Export settings…**.

Help: `Get-Help .\scripts\setup\windows_setup.ps1 -Full`

## scripts/wsl/copy_to_downloads.sh

Run from inside WSL: copies a file or directory to the Windows user's Downloads
folder.

```bash
./scripts/wsl/copy_to_downloads.sh ~/reports/2026-09        # -> C:\Users\me\Downloads\2026-09
./scripts/wsl/copy_to_downloads.sh --force ./build/app.zip
./scripts/wsl/copy_to_downloads.sh --dry-run --force ./build/app.zip   # preview, change nothing
```

Help: `./scripts/wsl/copy_to_downloads.sh --help`

## scripts/wsl/attach_yubikey.ps1 and register_yubikey_attach_task.ps1

> **Superseded** by the `yubikey` fish function in nixos-config for manual
> toggling. The auto-attach task causes a freeze on insert and keeps the key
> from Windows whenever WSL is running. Remove it with
> `register_yubikey_attach_task.ps1 -Remove` (elevated).

`attach_yubikey.ps1` attaches a connected YubiKey to WSL via usbipd-win.
`register_yubikey_attach_task.ps1` registers a Scheduled Task that runs it
whenever a USB device is connected. Both run from an elevated PowerShell prompt.
The task runs a copy installed in `%ProgramFiles%\yubikey_attach`, so re-run the
register script after editing `attach_yubikey.ps1`.

```powershell
.\scripts\wsl\attach_yubikey.ps1
.\scripts\wsl\register_yubikey_attach_task.ps1
```

Files left in `%USERPROFILE%\Documents\Scripts` by older versions are no longer
used and can be deleted by hand.

Help: `Get-Help .\scripts\wsl\attach_yubikey.ps1 -Full`,
`Get-Help .\scripts\wsl\register_yubikey_attach_task.ps1 -Full`

## configs/windows_sandbox/windows_sandbox.wsb

A Windows Sandbox config that sets up a fresh sandbox with dark mode, winget and
the Microsoft Store. The Store step downloads a pinned third-party install
script (SHA256-checked) and runs it, so the sandbox needs network access. It is self-contained: copy the `.wsb` anywhere on the
Windows host and double-click it.

```bash
./scripts/wsl/copy_to_downloads.sh --force configs/windows_sandbox/windows_sandbox.wsb
```

Requires Windows 11 with the Windows Sandbox feature enabled.

The `.wsb` is generated: after editing `sandbox_setup.ps1`, run
`configs/windows_sandbox/build_wsb.sh` and commit both files.
