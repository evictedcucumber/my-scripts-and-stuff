#!/usr/bin/env bash
#
# update_flake.sh
#
# Runs `nix flake update` for the flake in the current directory and commits
# the resulting flake.lock change with the message
# "chore(flake): sync YYYY-MM-DD". Never pushes.
#
# Refuses to run if the current directory has no flake.nix, is not inside a
# git repo, has a gitignored flake.lock, or already has uncommitted changes to
# flake.lock (so the sync commit never swallows unrelated work). Only
# flake.lock is committed; other staged or unstaged changes are left alone.
# If the lock changed and the calling shell has a direnv environment loaded,
# runs `direnv reload` so it picks up the new lock.
#
# Usage:
#   update_flake.sh [options]
#
# Options:
#   -h, --help   Show this help.
#
# Requirements: nix (with flakes enabled), git; direnv (optional)
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: update_flake.sh [options]

Run `nix flake update` for the flake in the current directory and commit the
resulting flake.lock change as "chore(flake): sync YYYY-MM-DD". Never pushes.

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
    *)
      echo "Error: unexpected argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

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
