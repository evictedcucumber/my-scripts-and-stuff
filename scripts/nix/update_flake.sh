#!/usr/bin/env bash
#
# Updates a flake's lock file and commits it. Never pushes.
#
# Requirements: nix (with flakes enabled), git; direnv (optional)
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: update_flake.sh [-h|--help] [--]

Run `nix flake update` for the flake in the current directory and commit the
resulting flake.lock change as "chore(flake): sync YYYY-MM-DD". Never pushes.

Refuses to run if the current directory has no flake.nix, is not inside a git
repo, has a gitignored or untracked flake.lock, has uncommitted changes to
flake.nix or flake.lock, or is in the middle of a merge, rebase, cherry-pick or
revert. Only flake.lock is committed; other changes are left alone. If the lock
changed and a direnv environment is loaded in the calling shell, runs
`direnv reload`.

Requirements: nix (with flakes enabled), git; direnv (optional).

Options:
  -h, --help   Show this help.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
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
      exit 1
      ;;
    *)
      break
      ;;
  esac
done

if [[ $# -gt 0 ]]; then
  echo "Error: unexpected argument: $1" >&2
  usage >&2
  exit 1
fi

for cmd in nix git; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: required command '$cmd' not found in PATH." >&2
    exit 1
  fi
done

if [[ ! -f flake.nix ]]; then
  echo "Error: no flake.nix in the current directory: $PWD" >&2
  exit 1
fi

if ! git rev-parse --show-toplevel >/dev/null 2>&1; then
  echo "Error: not inside a git repo: $PWD" >&2
  exit 1
fi

if git check-ignore -q -- flake.lock; then
  echo "Error: flake.lock is gitignored." >&2
  exit 1
fi

if ! git ls-files --error-unmatch -- flake.lock >/dev/null 2>&1; then
  echo "Error: flake.lock is not tracked by git; commit it first." >&2
  exit 1
fi

for name in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply; do
  if [[ -e "$(git rev-parse --git-path "$name")" ]]; then
    echo "Error: a merge, rebase, cherry-pick or revert is in progress ($name)." >&2
    exit 1
  fi
done

if [[ -n "$(git status --porcelain -- flake.nix)" ]]; then
  echo "Error: flake.nix has uncommitted changes; commit them first." >&2
  exit 1
fi

if [[ -n "$(git status --porcelain -- flake.lock)" ]]; then
  echo "Error: flake.lock already has uncommitted changes." >&2
  exit 1
fi

nix flake update

if [[ -z "$(git status --porcelain -- flake.lock)" ]]; then
  echo "Already up to date; nothing to commit."
  exit 0
fi

if [[ -n "${DIRENV_DIR:-}" ]] && command -v direnv >/dev/null 2>&1; then
  if ! direnv reload; then
    echo "Warning: 'direnv reload' failed." >&2
  fi
fi

git add -- flake.lock
git commit -m "chore(flake): sync $(date +%F)" -- flake.lock

echo "Committed flake.lock (not pushed)."
