# Adoption status

Where the repository stands against the [standards](README.md): what is enforced
automatically and what is still open. The scripts conform except for the open
items below. Update this file when an item is fixed or a new one is found.

## What is enforced today

| Mechanism | Where it runs | Covers |
| --- | --- | --- |
| `shellcheck` on `*.sh` (`SH-50`) | `lefthook` pre-commit ([lefthook.yml](../../lefthook.yml)); CI ([shellcheck.yml](../../.github/workflows/shellcheck.yml)) on `scripts/**/*.sh` and `configs/**/*.sh` | `SH-11` (SC2155), `SH-14`, `SH-15` (quoting), `SH-26` (partly), `SH-50` |
| PSScriptAnalyzer on `*.ps1` (`PS-60`) | `lefthook` pre-commit; CI ([psscriptanalyzer.yml](../../.github/workflows/psscriptanalyzer.yml)) on `scripts/**/*.ps1` and `configs/**/*.ps1` | `PS-12` (approved verbs, singular nouns), `PS-14` (aliases, positional parameters), `PS-22` (`Invoke-Expression`), `PS-40` (`Write-Host`), `PS-60`, and the default BOM check, which only fires for files that contain non-ASCII text (`GEN-10`) |
| `build_wsb.sh --check` | `lefthook` pre-commit when `configs/windows_sandbox/` changes; CI ([windows_sandbox_wsb.yml](../../.github/workflows/windows_sandbox_wsb.yml)) | The generated `windows_sandbox.wsb` is not stale |
| Nix devShell ([flake.nix](../../flake.nix)) | on `cd` via direnv | Provides the tools; `lefthook install` wires the hooks |

Everything else in the standards is enforced by review only. The workflows run
only for their own paths, so a change limited to `docs/` triggers no checks.

## Open items

| Rule | File | Status |
| --- | --- | --- |
| `GEN-33`, `GEN-36` | `windows_maintenance.ps1` | Disk Cleanup empties the Recycle Bin. The up-front plan plus the single `[y/N]` prompt is the only gate; decide whether that counts as the explicit opt-in `GEN-33` asks for. (`PS-50` and `PS-51` exemptions: see [powershell.md](powershell.md).) |
| `PS-15` | `windows_maintenance.ps1`, `register_yubikey_attach_task.ps1`, `sandbox_setup.ps1` | Backtick line continuation remains in a few calls. |
| `GEN-13` | `windows_maintenance.ps1`, `windows_setup.ps1` | Over 100 columns on about 150 and 200 lines respectively, mostly long string literals and `param`/`Write-Warning` lines, which the rule allows. Not audited line by line. |
| `SH-33` | `build_wsb.sh` | Line 11 resolves its directory with `pwd`, not `pwd -P`. |
| `PS-01` | all `.ps1` | `PSUseCompatibleSyntax` (target 5.1) is not enabled, so 7-only syntax is caught by review only. |
| (none) | `windows_setup.ps1` | `CscService` (Offline Files) is set to Disabled where WinUtil uses Manual. Deliberate; noted in the script header. |
