#!/usr/bin/env bash
#
# Removes clean, merged linked worktrees and deletes merged local branches in
# the current git repo. Merged means an ancestor of the base branch, or fully
# rebased or squash-merged into it. Remote branches are never touched.
#
# Requirements: git 2.36+ (for `git worktree list -z`)
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: prune_merged.sh [-b|--base BRANCH] [-n|--dry-run] [-y|--yes] [-h|--help]
                       [--]

Remove clean, merged worktrees and delete merged local branches in the current
git repo. Run from anywhere inside the repo. Prints the plan and asks before
changing anything.

A branch counts as merged when it is an ancestor of the base (regular or
fast-forward merge), when all its commits' patches are already in the base
(rebase merge), or when its combined diff matches one base commit (squash
merge). If origin/BASE exists, merged into that counts too. A branch with no
commits of its own yet (its reflog holds only creation or rename entries, and
it was not created from a remote branch) is never merged, so new branches
survive.

A worktree is removed only if it is merged, clean (no staged, unstaged or
untracked changes; gitignored files go with it), unlocked, has no operation in
progress, holds no other worktree, is not on the base branch, and is neither the
main worktree nor the current one. The plan lists the gitignored paths that go
with a worktree. A branch is deleted only if merged and not checked out in a
kept worktree. Worktrees whose directory is missing (for example an unmounted
drive) are kept and reported; run `git worktree prune` yourself for those. The
base branch is never touched.

Everything is re-checked after confirmation; anything that changed since the
plan is not touched and counts as a failure. Deleted branches are reported with
their old SHA.

Exit status: 0 on success or nothing to do; 1 on any failure, on "no" at the
prompt, or if stdin is not a terminal and -y is not given; 2 on bad options or
arguments.

Requirements: git 2.36+.

Options:
  -b, --base BRANCH  Local branch to check merges against (default: main).
                     --base=BRANCH works too.
  -n, --dry-run      Print the plan and exit without changing anything.
  -y, --yes          Don't ask for confirmation (required when stdin is not a
                     terminal).
  -h, --help         Show this help.
EOF
}

BASE=main
DRY_RUN=0
ASSUME_YES=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -b | --base)
      if [[ $# -lt 2 ]]; then
        echo "Error: $1 needs a branch name" >&2
        usage >&2
        exit 2
      fi
      BASE="$2"
      shift 2
      ;;
    --base=*)
      BASE="${1#*=}"
      shift
      ;;
    -n | --dry-run)
      DRY_RUN=1
      shift
      ;;
    -y | --yes)
      ASSUME_YES=1
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "Error: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      break
      ;;
  esac
done

if [[ $# -gt 0 ]]; then
  echo "Error: unexpected argument: $1" >&2
  usage >&2
  exit 2
fi

if ! git rev-parse --git-dir >/dev/null 2>&1; then
  echo "Error: not inside a git repository" >&2
  exit 1
fi

if ! git rev-parse --verify --quiet "refs/heads/$BASE^{commit}" >/dev/null; then
  echo "Error: no local branch '$BASE' (use --base to pick another)" >&2
  exit 1
fi

CURRENT_TOP=$(git rev-parse --show-toplevel 2>/dev/null || true)

# Refs to check merges against: the local base, plus origin's when it exists.
TARGETS=("refs/heads/$BASE")
if git rev-parse --verify --quiet "refs/remotes/origin/$BASE^{commit}" >/dev/null; then
  TARGETS+=("refs/remotes/origin/$BASE")
fi

# A branch with no commits of its own has a reflog of only creation and rename
# entries, and was not created from a remote-tracking ref (that one already has
# commits). Its tip being an ancestor of the base then proves nothing. Without a
# reflog to ask (detached commit, logs off or expired), fall back to the tip
# equalling the local base tip.
no_commits_yet() {
  local ref="$1" entry from log=()
  if [[ "$ref" == refs/heads/* ]]; then
    mapfile -t log < <(git reflog show --format=%gs "$ref" 2>/dev/null)
  fi
  if ((${#log[@]} == 0)); then
    [[ "$(git rev-parse "$ref^{commit}")" == "$(git rev-parse "refs/heads/$BASE")" ]]
    return
  fi
  for entry in "${log[@]}"; do
    case "$entry" in
      [Bb]"ranch: renamed "*) ;;
      "branch: Created from "*)
        from="${entry#branch: Created from }"
        [[ "$from" == refs/remotes/* || "$from" == remotes/* ]] && return 1
        git rev-parse --verify --quiet "refs/remotes/$from^{commit}" >/dev/null && return 1
        ;;
      *) return 1 ;;
    esac
  done
  return 0
}

# merged_into REF TARGET: ancestor of TARGET, or all patches already in it, or
# squash-equivalent. Sets MERGED_HOW on success.
merged_into() {
  local ref="$1" target="$2" mb cherry merges tree squash

  if git merge-base --is-ancestor "$ref" "$target"; then
    MERGED_HOW="ancestor of ${target#refs/*/}"
    return 0
  fi
  mb=$(git merge-base "$target" "$ref") || return 1

  # git cherry ignores merge commits, so it can't vouch for a branch with any.
  merges=$(git rev-list --merges -n 1 "$ref" --not "$target") || return 1
  if [[ -z "$merges" ]]; then
    cherry=$(git cherry "$target" "$ref") || return 1
    if [[ -n "$cherry" ]] && ! grep -q '^+' <<<"$cherry"; then
      MERGED_HOW="patches already in ${target#refs/*/}"
      return 0
    fi
  fi

  # Squash check: build a throwaway commit of the branch's tree on the merge
  # base; git cherry then reports "-" if TARGET has an equivalent patch.
  tree=$(git rev-parse "$ref^{tree}") || return 1
  [[ "$tree" == "$(git rev-parse "$mb^{tree}")" ]] && return 1
  # Throwaway identity, so commit-tree works without user.name/email.
  squash=$(GIT_AUTHOR_NAME=prune GIT_AUTHOR_EMAIL=prune@localhost \
    GIT_COMMITTER_NAME=prune GIT_COMMITTER_EMAIL=prune@localhost \
    git commit-tree "$tree" -p "$mb" -m squash) || return 1
  cherry=$(git cherry "$target" "$squash") || return 1
  [[ "$cherry" == "-"* ]] || return 1
  MERGED_HOW="squash-equivalent in ${target#refs/*/}"
}

# Sets MERGED_HOW to the first target the ref is merged into; on failure sets
# UNMERGED_REASON.
MERGED_HOW=""
UNMERGED_REASON=""
is_merged() {
  local target
  if no_commits_yet "$1"; then
    UNMERGED_REASON="no commits yet"
    return 1
  fi
  UNMERGED_REASON="not merged into $BASE"
  for target in "${TARGETS[@]}"; do
    merged_into "$1" "$target" && return 0
  done
  return 1
}

worktree_status() {
  git -C "$1" status --porcelain --untracked-files=all --ignore-submodules=none
}

operation_in_progress() {
  local dir="$1" name path
  for name in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG sequencer; do
    path=$(git -C "$dir" rev-parse --path-format=absolute --git-path "$name") || return 0
    [[ -e "$path" ]] && return 0
  done
  return 1
}

# A worktree mid-rebase has a detached HEAD; its branch is in head-name.
# Sets the wt_branch global of the worktree being considered.
rebasing_branch() {
  local dir name file
  [[ -n "$wt_branch" ]] && return 0
  for dir in rebase-merge rebase-apply; do
    file=$(git -C "$1" rev-parse --path-format=absolute --git-path "$dir/head-name") || continue
    [[ -f "$file" ]] || continue
    name=$(<"$file")
    [[ "$name" == refs/heads/* ]] && wt_branch="${name#refs/heads/}"
    return 0
  done
  return 0
}

ALL_WT=()
WT_REMOVE=()
BR_DELETE=()
SKIPPED=()
declare -A KEEP_BRANCH=() WT_HEAD=() WT_BRANCH=() WT_NOTE=() BR_SHA=() BR_NOTE=() WT_IGNORED=()

# Globals describing the worktree being parsed (reset per entry); consider_worktree
# and rebasing_branch read and set them.
wt_path="" wt_head="" wt_branch="" wt_locked=0 wt_prunable=0 wt_bare=0 wt_index=0

# keep_worktree REASON BRANCH_NOTE: REASON (if non-empty) goes in the Kept list;
# BRANCH_NOTE is why the worktree's branch must not be deleted.
keep_worktree() {
  [[ -n "$wt_branch" ]] && KEEP_BRANCH["$wt_branch"]="$2"
  [[ -n "$1" ]] && SKIPPED+=("$1")
  return 0
}

consider_worktree() {
  local wt_ref label="worktree $wt_path${wt_branch:+ [$wt_branch]}" status ignored=()

  if ((wt_index == 0 || wt_bare)); then
    ((wt_bare)) || ALL_WT+=("$wt_path")
    keep_worktree "" "checked out in the main worktree"
    return 0
  fi
  if ((wt_locked)); then
    keep_worktree "$label: locked" "checked out in locked worktree $wt_path"
    return 0
  fi
  if ((wt_prunable)); then
    keep_worktree "$label: directory missing (git worktree prune drops the entry)" "checked out in missing worktree $wt_path"
    return 0
  fi

  ALL_WT+=("$wt_path")
  local kept="checked out in kept worktree $wt_path"
  if [[ -n "$CURRENT_TOP" && "$wt_path" -ef "$CURRENT_TOP" ]]; then
    keep_worktree "$label: it's the current worktree" "$kept"
    return 0
  fi
  if [[ "$wt_branch" == "$BASE" ]]; then
    keep_worktree "$label: it's on $BASE" "$kept"
    return 0
  fi
  if operation_in_progress "$wt_path"; then
    rebasing_branch "$wt_path"
    keep_worktree "$label: rebase/merge/cherry-pick/bisect in progress" "$kept"
    return 0
  fi
  if ! status=$(worktree_status "$wt_path"); then
    keep_worktree "$label: git status failed" "$kept"
    return 0
  fi
  if [[ -n "$status" ]]; then
    keep_worktree "$label: uncommitted or untracked changes" "$kept"
    return 0
  fi
  # Judge a branch checkout by its branch (it has a reflog), else by the commit.
  wt_ref="$wt_head"
  [[ -n "$wt_branch" ]] && wt_ref="refs/heads/$wt_branch"
  if ! is_merged "$wt_ref"; then
    keep_worktree "$label: $UNMERGED_REASON" "$kept"
    return 0
  fi

  mapfile -t ignored < <(git -C "$wt_path" status --porcelain --ignored --untracked-files=normal | grep '^!! ' || true)
  WT_NOTE["$wt_path"]="${wt_branch:+ [$wt_branch]} (merged: $MERGED_HOW)"
  ignored=("${ignored[@]#'!! '}")
  if ((${#ignored[@]} > 0)); then
    WT_IGNORED["$wt_path"]=$(printf '\n      gitignored, lost with it: %s' "${ignored[@]:0:10}")
    ((${#ignored[@]} > 10)) && WT_IGNORED["$wt_path"]+=$'\n      '"+$((${#ignored[@]} - 10)) more"
  fi
  WT_HEAD["$wt_path"]="$wt_head"
  WT_BRANCH["$wt_path"]="$wt_branch"
  WT_REMOVE+=("$wt_path")
  return 0
}

mapfile -d '' WT_LINES < <(git worktree list --porcelain -z)
for line in "${WT_LINES[@]}" ""; do
  case "$line" in
    "worktree "*) wt_path="${line#worktree }" ;;
    "HEAD "*) wt_head="${line#HEAD }" ;;
    "branch refs/heads/"*) wt_branch="${line#branch refs/heads/}" ;;
    locked | "locked "*) wt_locked=1 ;;
    prunable | "prunable "*) wt_prunable=1 ;;
    bare) wt_bare=1 ;;
    "")
      if [[ -n "$wt_path" ]]; then
        consider_worktree
        wt_index=$((wt_index + 1))
      fi
      wt_path="" wt_head="" wt_branch="" wt_locked=0 wt_prunable=0 wt_bare=0
      ;;
  esac
done

# Removing a worktree deletes any worktree nested inside it, so keep those.
REMOVABLE=()
for path in "${WT_REMOVE[@]}"; do
  nested=""
  for other in "${ALL_WT[@]}"; do
    [[ "$other" == "$path" ]] && continue
    if [[ "$other" == "$path"/* ]]; then
      nested="$other"
      break
    fi
  done
  if [[ -n "$nested" ]]; then
    SKIPPED+=("worktree $path: contains worktree $nested")
    branch="${WT_BRANCH[$path]}"
    [[ -n "$branch" ]] && KEEP_BRANCH["$branch"]="checked out in kept worktree $path"
    continue
  fi
  REMOVABLE+=("$path")
done
WT_REMOVE=("${REMOVABLE[@]}")

mapfile -t BRANCHES < <(git for-each-ref --format='%(refname)' refs/heads/)
for ref in "${BRANCHES[@]}"; do
  branch="${ref#refs/heads/}"
  [[ "$branch" == "$BASE" ]] && continue
  if [[ -n "${KEEP_BRANCH[$branch]+set}" ]]; then
    SKIPPED+=("branch $branch: ${KEEP_BRANCH[$branch]}")
    continue
  fi
  if ! is_merged "$ref"; then
    SKIPPED+=("branch $branch: $UNMERGED_REASON")
    continue
  fi
  BR_NOTE["$branch"]="$MERGED_HOW"
  BR_SHA["$branch"]=$(git rev-parse "$ref")
  BR_DELETE+=("$branch")
done

print_list() {
  local title="$1" item
  shift
  (($# == 0)) && return 0
  echo "$title"
  for item in "$@"; do
    echo "  $item"
  done
}

WT_LABELS=()
for path in "${WT_REMOVE[@]}"; do
  WT_LABELS+=("$path${WT_NOTE[$path]:-}${WT_IGNORED[$path]:-}")
done
BR_LABELS=()
for branch in "${BR_DELETE[@]}"; do
  BR_LABELS+=("$branch (${BR_NOTE[$branch]})")
done

print_list "Worktrees to remove:" "${WT_LABELS[@]}"
print_list "Branches to delete:" "${BR_LABELS[@]}"
print_list "Kept:" "${SKIPPED[@]}"

if ((${#WT_REMOVE[@]} + ${#BR_DELETE[@]} == 0)); then
  echo "Nothing to prune."
  exit 0
fi
if ((DRY_RUN)); then
  echo "Dry run: nothing changed."
  exit 0
fi
if ((!ASSUME_YES)); then
  if [[ ! -t 0 ]]; then
    echo "Error: stdin is not a terminal; pass -y to proceed without confirmation" >&2
    exit 1
  fi
  read -rp "Proceed? [y/N] " reply
  if [[ "$reply" != [yY] && "$reply" != [yY][eE][sS] ]]; then
    echo "Aborted."
    exit 1
  fi
fi

FAILED=()

for path in "${WT_REMOVE[@]}"; do
  head=$(git -C "$path" rev-parse HEAD 2>/dev/null || true)
  status=$(worktree_status "$path" 2>/dev/null || echo changed)
  if [[ "$head" != "${WT_HEAD[$path]}" || -n "$status" ]]; then
    FAILED+=("worktree $path: changed since the plan")
    continue
  fi
  if ! git worktree remove "$path"; then
    FAILED+=("worktree $path")
    continue
  fi
  echo "Removed worktree $path"
done

for branch in "${BR_DELETE[@]}"; do
  sha="${BR_SHA[$branch]}"
  if [[ "$(git rev-parse --verify --quiet "refs/heads/$branch" || true)" != "$sha" ]]; then
    FAILED+=("branch $branch: moved since the plan")
    continue
  fi
  if ! git branch -D "$branch" >/dev/null; then
    FAILED+=("branch $branch")
    continue
  fi
  echo "Deleted branch $branch (was ${sha:0:12})"
done

if ((${#FAILED[@]} > 0)); then
  print_list "Failed:" "${FAILED[@]}" >&2
  exit 1
fi
