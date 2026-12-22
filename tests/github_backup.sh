#!/usr/bin/env bash
# Black-box self-checks for scripts/git/github_backup.sh. Only the argument and
# OWNERS validation that runs before any network access or clone is covered; gh,
# 7z and setsid are stubs that fail, so nothing real can be contacted or started.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/git/github_backup.sh"

TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT

mkdir -- "$TMP/bin" "$TMP/out"
for tool in gh 7z setsid; do
  printf '#!/usr/bin/env bash\necho "stub %s called" >&2\nexit 1\n' "$tool" >"$TMP/bin/$tool"
  chmod +x -- "$TMP/bin/$tool"
done
export PATH="$TMP/bin:$PATH" OUTPUT_DIR="$TMP/out"
unset GH_BACKUP_IGNORE

failed=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failed=1
}

# expect_error DESC CODE MESSAGE [VAR=VALUE...] [-- ARGS...]: exit CODE, MESSAGE on stderr
expect_error() {
  local desc="$1" code="$2" message="$3" vars=() err rc
  shift 3
  while [[ $# -gt 0 && "$1" != -- ]]; do
    vars+=("$1")
    shift
  done
  shift || true
  err="$(env "${vars[@]}" "$SCRIPT" "$@" 2>&1 >/dev/null </dev/null)" && rc=0 || rc=$?
  [[ "$rc" == "$code" ]] || fail "$desc: expected exit $code, got $rc"
  [[ "$err" == *"$message"* ]] || fail "$desc: expected stderr to contain: $message"
  [[ "$err" != *"stub "* ]] || fail "$desc: reached an external tool"
}

expect_error "invalid owner" 1 "Error: invalid owner 'bad/owner'" OWNERS="good bad/owner"
expect_error "invalid owner with dot" 1 "Error: invalid owner 'a.b'" OWNERS="a.b"
expect_error "whitespace-only OWNERS" 1 "Error: OWNERS is set but contains no owners." OWNERS=$' \n\t '
expect_error "unknown option" 2 "Error: " OWNERS=good -- --bogus
expect_error "surplus argument" 2 "Error: " OWNERS=good -- extra

exit "$failed"
