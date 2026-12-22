#!/usr/bin/env bash
# Black-box self-checks for configs/windows_sandbox/build_wsb.sh, run on a copy
# of the three files (the script works relative to its own location).
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT

cp -- "$ROOT"/configs/windows_sandbox/{build_wsb.sh,sandbox_setup.ps1,windows_sandbox.wsb} "$TMP/"
SCRIPT="$TMP/build_wsb.sh"

failed=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failed=1
}
check_passes() { "$SCRIPT" --check >/dev/null 2>&1 || fail "$1: expected --check to pass"; }
check_fails() { ! "$SCRIPT" --check >/dev/null 2>&1 || fail "$1: expected --check to fail"; }

check_passes "committed files"

printf '# changed\n' >>"$TMP/sandbox_setup.ps1"
check_fails "after sandbox_setup.ps1 changed"

"$SCRIPT" >/dev/null || fail "regeneration: expected build to succeed"
check_passes "after regeneration"

sed -i 's|<vGPU>Default</vGPU>|<vGPU>Disable</vGPU>|' "$TMP/windows_sandbox.wsb"
check_fails "after non-payload .wsb text changed"

"$SCRIPT" >/dev/null || fail "regeneration: expected build to succeed"
check_passes "after second regeneration"

# Usage errors: exit 2 and an "Error:" message on stderr
for arg in --bogus extra; do
  err="$("$SCRIPT" "$arg" 2>&1 >/dev/null)" && rc=0 || rc=$?
  [[ "$rc" == 2 ]] || fail "'$arg': expected exit 2, got $rc"
  [[ "$err" == *"Error: "* ]] || fail "'$arg': expected an Error: message on stderr"
done

exit "$failed"
