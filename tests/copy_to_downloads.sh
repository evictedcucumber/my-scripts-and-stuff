#!/usr/bin/env bash
# Black-box self-checks for scripts/wsl/copy_to_downloads.sh. A stub wslpath
# makes it runnable outside WSL; --dest keeps it away from Windows autodetection.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/wsl/copy_to_downloads.sh"

TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT
TMP="$(cd -P -- "$TMP" && pwd)"

mkdir -- "$TMP/bin"
printf '#!/usr/bin/env bash\nexit 1\n' >"$TMP/bin/wslpath"
chmod +x -- "$TMP/bin/wslpath"
export PATH="$TMP/bin:$PATH"
unset WIN_DOWNLOADS_DIR

failed=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failed=1
}
assert_rc() { [[ "$2" == "$3" ]] || fail "$1: expected exit $3, got $2"; }
assert_fails() { [[ "$2" != 0 ]] || fail "$1: expected non-zero exit"; }
assert_has() { [[ "$2" == *"$3"* ]] || fail "$1: expected output to contain: $3"; }
assert_content() { [[ "$(cat -- "$2" 2>/dev/null)" == "$3" ]] || fail "$1: expected $2 to hold '$3'"; }

run() { # run ARGS...: sets out (stdout+stderr) and rc
  out="$("$SCRIPT" "$@" 2>&1)" && rc=0 || rc=$?
}

DEST="$TMP/dest"
SRC="$TMP/src"
mkdir -- "$DEST" "$SRC"
printf 'new\n' >"$SRC/file.txt"

run --dest "$DEST" -n -- "$SRC/file.txt"
assert_rc "dry-run" "$rc" 0
[[ ! -e "$DEST/file.txt" ]] || fail "dry-run: nothing should be copied"

run --dest "$DEST" -- "$SRC/file.txt"
assert_rc "plain copy" "$rc" 0
assert_content "plain copy" "$DEST/file.txt" new

mkdir -- "$SRC/dir"
printf 'inner\n' >"$SRC/dir/a.txt"
run --dest "$DEST" -- "$SRC/dir"
assert_rc "directory copy" "$rc" 0
assert_content "directory copy" "$DEST/dir/a.txt" inner

printf 'changed\n' >"$SRC/file.txt"
run --dest "$DEST" -- "$SRC/file.txt"
assert_fails "existing target" "$rc"
assert_has "existing target" "$out" "destination already exists"
assert_content "existing target untouched" "$DEST/file.txt" new

run --dest "$DEST" -n -f -- "$SRC/file.txt"
assert_rc "dry-run --force" "$rc" 0
assert_content "dry-run --force untouched" "$DEST/file.txt" new

run --dest "$DEST" --force -- "$SRC/file.txt"
assert_rc "--force" "$rc" 0
assert_content "--force replaces" "$DEST/file.txt" changed

# Destination overlapping the source is refused, even with --force.
mkdir -p -- "$SRC/dir/inner"
for flags in "" "--force"; do
  args=()
  [[ -z "$flags" ]] || args+=("$flags")
  run --dest "$SRC" "${args[@]}" -- "$SRC/file.txt"
  assert_fails "dest is source folder ($flags)" "$rc"
  assert_content "source intact after same-folder ($flags)" "$SRC/file.txt" changed
  run --dest "$SRC/dir" "${args[@]}" -- "$SRC"
  assert_fails "dest inside source ($flags)" "$rc"
  assert_content "source intact after dest-inside ($flags)" "$SRC/file.txt" changed
  assert_content "dest-inside dir intact ($flags)" "$SRC/dir/a.txt" inner
done

run --dest "$DEST" -- "$TMP/missing"
assert_rc "missing source" "$rc" 1
assert_has "missing source" "$out" "source path does not exist"

# "." and ".." are copied under the folder's real name.
out="$(cd -- "$SRC/dir/inner" && "$SCRIPT" --dest "$DEST" -n -- . 2>&1)" && rc=0 || rc=$?
assert_rc "current folder" "$rc" 0
assert_has "current folder" "$out" "$DEST/inner"
run --dest "$DEST" -n -f -- "$SRC/dir/inner/.."
assert_rc "parent folder" "$rc" 0
assert_has "parent folder" "$out" "Would copy: $SRC/dir"

run --dest "$DEST" -- ""
assert_rc "empty source" "$rc" 2
assert_has "empty source" "$out" "no source path given"

run --dest "$DEST" -- /
assert_fails "root source" "$rc"
assert_has "root source" "$out" "refusing to copy"

# Usage errors: exit 2 and an "Error:" message on stderr
for args in "--bogus" "$SRC/file.txt extra" "--dest" ""; do
  read -r -a argv <<<"$args"
  [[ "$args" == --dest ]] || argv=(--dest "$DEST" "${argv[@]}")
  err="$("$SCRIPT" "${argv[@]}" 2>&1 >/dev/null)" && rc=0 || rc=$?
  assert_rc "'$args'" "$rc" 2
  assert_has "'$args' on stderr" "$err" "Error: "
done

exit "$failed"
