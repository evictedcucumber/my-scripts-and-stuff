set shell := ["bash", "-euo", "pipefail", "-c"]
set positional-arguments

# List recipes
default:
    @just --list

# Run lint and test
check: lint test

# Lint all tracked scripts and verify the generated .wsb
lint: _shellcheck _psscriptanalyzer
    ./configs/windows_sandbox/build_wsb.sh --check

# Run every tests/*.sh and tests/*.ps1; fail if any fails
test:
    #!/usr/bin/env bash
    set -euo pipefail
    shopt -s nullglob
    failed=()
    for t in tests/*.sh; do
        bash -- "$t" || failed+=("$t")
    done
    for t in tests/*.ps1; do
        pwsh -NoProfile -NonInteractive -File "$t" || failed+=("$t")
    done
    if ((${#failed[@]})); then
        printf 'FAILED: %s\n' "${failed[@]}" >&2
        exit 1
    fi

# Regenerate windows_sandbox.wsb from sandbox_setup.ps1
build-wsb:
    ./configs/windows_sandbox/build_wsb.sh

# Run PSScriptAnalyzer 1.25.0 on the given files, installing it on demand
psscriptanalyzer +files:
    #!/usr/bin/env bash
    set -euo pipefail
    printf '%s\n' "$@" | pwsh -NoProfile -NonInteractive -Command '
      $files = @($input)
      $missing = @($files | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
      if ($missing) {
        [Console]::Error.WriteLine("Error: file not found: $($missing -join ", ")")
        exit 1
      }
      if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer | Where-Object Version -eq "1.25.0")) {
        try {
          Install-Module -Name PSScriptAnalyzer -RequiredVersion 1.25.0 -Force -Scope CurrentUser -Repository PSGallery -ErrorAction Stop
        } catch {
          [Console]::Error.WriteLine("Error: PSScriptAnalyzer 1.25.0 is missing and could not be installed. Install it once while online: Install-Module PSScriptAnalyzer -RequiredVersion 1.25.0 -Scope CurrentUser")
          exit 1
        }
      }
      Import-Module PSScriptAnalyzer -RequiredVersion 1.25.0
      $results = $files | ForEach-Object { Invoke-ScriptAnalyzer -Path $_ -Severity Warning,Error -ErrorAction Stop }
      $results | Format-Table -AutoSize
      if ($results) { exit 1 }
    '

# Tracked files matching a pattern, NUL-separated, without those deleted but not yet committed
_tracked pattern:
    #!/usr/bin/env bash
    set -euo pipefail
    git ls-files -z -- "$1" | while IFS= read -r -d '' file; do
        [[ ! -e "$file" ]] || printf '%s\0' "$file"
    done

_shellcheck:
    just _tracked '*.sh' | xargs -0 shellcheck -x

_psscriptanalyzer:
    just _tracked '*.ps1' | xargs -0 just psscriptanalyzer
