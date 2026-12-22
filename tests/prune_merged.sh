#!/usr/bin/env bash
# Black-box self-checks for scripts/git/prune_merged.sh, using throwaway repos.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/git/prune_merged.sh"

# Isolate git from the user's config and from a calling hook's GIT_* variables.
unset "${!GIT_@}"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com

TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT
TMP="$(cd -P -- "$TMP" && pwd)"

failed=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failed=1
}
assert_has() { [[ "$2" == *"$3"* ]] || fail "$1: expected output to contain: $3"; }
assert_lacks() { [[ "$2" != *"$3"* ]] || fail "$1: expected output NOT to contain: $3"; }
assert_rc() { [[ "$2" == "$3" ]] || fail "$1: expected exit $3, got $2"; }
assert_dir() { [[ -d "$2" ]] || fail "$1: expected directory to exist: $2"; }
assert_no_dir() { [[ ! -e "$2" ]] || fail "$1: expected path to be gone: $2"; }

commit() { # commit FILE: add a commit touching FILE
  printf '%s\n' "$1 $RANDOM" >>"$1"
  git add -- "$1"
  git commit -q -m "change $1"
}
has_branch() { git rev-parse --verify --quiet "refs/heads/$1" >/dev/null; }

REPO="$TMP/repo"
git init -q -b main "$REPO"
cd -- "$REPO"
commit base.txt

# Branches
git switch -q -c merged-ff && commit ff.txt
git switch -q main && git merge -q --ff-only merged-ff

git switch -q -c rebased && commit rebased.txt
git switch -q main && commit main1.txt && git cherry-pick rebased >/dev/null

git switch -q -c squashed && commit squash1.txt && commit squash2.txt
git switch -q main && git merge -q --squash squashed >/dev/null && git commit -q -m squash

git switch -q -c unmerged && commit unmerged.txt
git switch -q main
git branch fresh

# Worktrees
git worktree add -q -b wt-merged "$TMP/wt-merged"
(cd -- "$TMP/wt-merged" && commit wtm.txt)
git merge -q --ff-only wt-merged
git worktree add -q -b wt-dirty "$TMP/wt-dirty"
(cd -- "$TMP/wt-dirty" && commit wtd.txt)
git merge -q --no-edit wt-dirty
printf 'x\n' >"$TMP/wt-dirty/untracked.txt"
git worktree add -q -b wt-unmerged "$TMP/wt-unmerged"
(cd -- "$TMP/wt-unmerged" && commit wtu.txt)
git worktree add -q -b wt-fresh "$TMP/wt-fresh"

run() { # run ARGS...: sets out (stdout+stderr) and rc, stdin not a terminal
  out="$("$SCRIPT" "$@" 2>&1 </dev/null)" && rc=0 || rc=$?
}

run --dry-run
assert_rc "dry-run" "$rc" 0
assert_has "ancestor branch" "$out" "merged-ff (ancestor of main)"
assert_has "rebased branch" "$out" "rebased (patches already in main)"
assert_has "squashed branch" "$out" "squashed (squash-equivalent in main)"
assert_has "unmerged branch" "$out" "branch unmerged: not merged into main"
assert_has "new branch" "$out" "branch fresh: no commits yet"
assert_has "merged worktree" "$out" "$TMP/wt-merged [wt-merged] (merged: ancestor of main)"
assert_has "unmerged worktree" "$out" "worktree $TMP/wt-unmerged [wt-unmerged]: not merged into main"
assert_has "new worktree" "$out" "worktree $TMP/wt-fresh [wt-fresh]: no commits yet"
assert_has "dirty worktree" "$out" "worktree $TMP/wt-dirty [wt-dirty]: uncommitted or untracked changes"
assert_lacks "dirty worktree not planned" "$out" "$TMP/wt-dirty [wt-dirty] (merged"
assert_has "dry run note" "$out" "Dry run: nothing changed."
assert_dir "dry-run keeps worktree" "$TMP/wt-merged"
has_branch merged-ff || fail "dry-run keeps branches"

run
assert_rc "no -y without terminal" "$rc" 1
assert_has "no -y message" "$out" "Error: stdin is not a terminal"
assert_dir "no -y keeps worktree" "$TMP/wt-merged"
has_branch merged-ff || fail "no -y keeps branches"

run -y
assert_rc "real run" "$rc" 0
assert_no_dir "merged worktree removed" "$TMP/wt-merged"
for b in merged-ff rebased squashed wt-merged; do
  ! has_branch "$b" || fail "real run: branch $b should be deleted"
done
for b in main unmerged fresh wt-dirty wt-unmerged wt-fresh; do
  has_branch "$b" || fail "real run: branch $b should be kept"
done
for d in wt-dirty wt-unmerged wt-fresh; do
  assert_dir "real run keeps $d" "$TMP/$d"
done

# Usage errors: exit 2 and an "Error:" message on stderr
for arg in "--bogus" "extra" "--base"; do
  err="$("$SCRIPT" "$arg" 2>&1 >/dev/null </dev/null)" && rc=0 || rc=$?
  assert_rc "'$arg'" "$rc" 2
  assert_has "'$arg' on stderr" "$err" "Error: "
done

exit "$failed"
