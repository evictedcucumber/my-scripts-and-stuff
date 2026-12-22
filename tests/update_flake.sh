#!/usr/bin/env bash
# Black-box self-checks for scripts/nix/update_flake.sh, using a throwaway repo
# and a stub nix that appends a line to flake.lock instead of updating it.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/nix/update_flake.sh"

# Isolate git from the user's config and from a calling hook's GIT_* variables.
unset "${!GIT_@}" DIRENV_DIR
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com

TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT
TMP="$(cd -P -- "$TMP" && pwd)"

mkdir -- "$TMP/bin"
cat >"$TMP/bin/nix" <<'STUB'
#!/usr/bin/env bash
[[ -z "${STUB_NIX_CHANGES_LOCK:-}" ]] || printf 'updated\n' >>flake.lock
STUB
chmod +x -- "$TMP/bin/nix"
export PATH="$TMP/bin:$PATH"

failed=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failed=1
}
assert_rc() { [[ "$2" == "$3" ]] || fail "$1: expected exit $3, got $2"; }
assert_eq() { [[ "$2" == "$3" ]] || fail "$1: expected '$3', got '$2'"; }

run() { # run ARGS...: sets rc
  "$SCRIPT" "$@" >/dev/null 2>&1 </dev/null && rc=0 || rc=$?
}

REPO="$TMP/repo"
git init -q -- "$REPO"
cd -- "$REPO"
printf '{ }\n' >flake.nix
printf 'lock\n' >flake.lock
git add -- flake.nix flake.lock
git commit -q -m initial
head_before="$(git rev-parse HEAD)"

# An unchanged lock is success with no commit.
STUB_NIX_CHANGES_LOCK='' run
assert_rc "unchanged lock" "$rc" 0
assert_eq "unchanged lock: no new commit" "$(git rev-parse HEAD)" "$head_before"

# A changed lock is committed alone; an unrelated staged file stays staged.
printf 'other\n' >other.txt
git add -- other.txt
STUB_NIX_CHANGES_LOCK=1 run
assert_rc "changed lock" "$rc" 0
assert_eq "changed lock: subject" "$(git log -1 --format=%s)" "chore(flake): sync $(date +%F)"
assert_eq "changed lock: commit contents" "$(git show --name-only --format= HEAD)" "flake.lock"
assert_eq "changed lock: other file stays staged" "$(git diff --cached --name-only)" "other.txt"
git rm -q --cached -- other.txt

# Uncommitted flake.nix is refused.
head_before="$(git rev-parse HEAD)"
printf '# edit\n' >>flake.nix
STUB_NIX_CHANGES_LOCK=1 run
assert_rc "dirty flake.nix" "$rc" 1
assert_eq "dirty flake.nix: no new commit" "$(git rev-parse HEAD)" "$head_before"
git checkout -q -- flake.nix

# Usage error.
run --bogus
assert_rc "unknown option" "$rc" 2

exit "$failed"
