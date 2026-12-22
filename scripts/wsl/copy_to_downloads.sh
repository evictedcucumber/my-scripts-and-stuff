#!/usr/bin/env bash
#
# Copies a WSL file or directory into the Windows user's Downloads folder. The
# copy keeps the item's name.
#
# Requirements: WSL (wslpath), coreutils; powershell.exe / cmd.exe optional (see --help)
#
set -euo pipefail

DEST_OVERRIDE="${WIN_DOWNLOADS_DIR:-}"
FORCE=false
DRY_RUN=false
CP_OPTS=(-R -L --preserve=timestamps)
SRC=""

usage() {
  cat <<'EOF'
Usage: copy_to_downloads.sh [options] <wsl-path>

Copy a WSL file or directory into the Windows user's Downloads folder.

Options:
  -d, --dest DIR   Destination directory (WSL or Windows path); overrides
                   autodetection. Also settable via WIN_DOWNLOADS_DIR.
  -f, --force      Replace an existing item of the same name at the destination
                   (deleted only after the new copy succeeded); otherwise the
                   copy is refused.
  -n, --dry-run    Validate and show what would be copied (and replaced), but
                   change nothing.
  -v, --verbose    Pass -v to cp.
  -h, --help       Show this help.

Environment:
  WIN_DOWNLOADS_DIR   Destination directory; same as --dest, which wins.

Without --dest, the Downloads folder is read from the Windows "Shell Folders"
registry entry (so a redirected Downloads is honoured), falling back to
%USERPROFILE%\Downloads and finally /mnt/c/Users/$USER/Downloads. Timestamps
are kept; mode and ownership are not (they don't translate to Windows).
Symlinks are followed: the copy contains the files they point to, not links.
The destination must not be the source or inside it.

Requirements: WSL (wslpath), coreutils. powershell.exe / cmd.exe are used for
autodetection when present and are not needed with --dest or WIN_DOWNLOADS_DIR.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -d | --dest)
      [[ $# -ge 2 ]] || { echo "Error: $1 requires an argument." >&2; usage >&2; exit 2; }
      DEST_OVERRIDE="$2"
      shift 2
      ;;
    -f | --force)
      FORCE=true
      shift
      ;;
    -n | --dry-run)
      DRY_RUN=true
      shift
      ;;
    -v | --verbose)
      CP_OPTS+=(-v)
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
  SRC="$1"
  shift
fi

if [[ $# -gt 0 ]]; then
  echo "Error: too many arguments (expected a single source path)." >&2
  usage >&2
  exit 2
fi

if [[ -z "$SRC" ]]; then
  echo "Error: no source path given." >&2
  usage >&2
  exit 2
fi

if ! command -v wslpath >/dev/null 2>&1; then
  echo "Error: 'wslpath' not found - this script must be run inside WSL." >&2
  exit 1
fi

if [[ ! -e "$SRC" ]]; then
  echo "Error: source path does not exist: $SRC" >&2
  exit 1
fi

# Absolute path without resolving a final-component symlink, so the copy keeps
# the name the user pointed at. "." and ".." have no name of their own.
ITEM_NAME="$(basename -- "$SRC")"
if [[ "$ITEM_NAME" == . || "$ITEM_NAME" == .. ]]; then
  SRC_ABS="$(realpath -- "$SRC")"
  ITEM_NAME="$(basename -- "$SRC_ABS")"
else
  SRC_PARENT="$(cd -- "$(dirname -- "$SRC")" && pwd -P)"
  SRC_ABS="${SRC_PARENT%/}/$ITEM_NAME"
fi

if [[ "$SRC_ABS" == "/" || -z "$ITEM_NAME" || "$ITEM_NAME" == "/" ]]; then
  echo "Error: refusing to copy '$SRC' (cannot derive a target name)." >&2
  exit 1
fi

to_wsl_path() {
  # A drive-letter path (C:\..., C:/..., C:foo) goes through wslpath; anything
  # else is assumed to already be a WSL path and passes through unchanged.
  local p="$1"
  case "$p" in
    ?:*) wslpath -u -- "$p" ;;
    *) printf '%s\n' "$p" ;;
  esac
}

query_windows_downloads() {
  # Prefer the registry value (honours a redirected Downloads); fall back to
  # %USERPROFILE%\Downloads. Run from /mnt/c so the Windows tools don't warn
  # about a UNC working directory.
  local win_dir=""

  if command -v powershell.exe >/dev/null 2>&1; then
    # shellcheck disable=SC2016  # $k/$g/$p/$env are PowerShell vars, kept literal
    win_dir="$(
      cd /mnt/c && powershell.exe -NoProfile -NonInteractive -Command '
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
        $k = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders"
        $g = "{374DE290-123F-4565-9164-39C4925E467B}"
        try { $p = (Get-ItemProperty -Path $k -Name $g -ErrorAction Stop).$g } catch { $p = $null }
        if (-not $p) { $p = Join-Path $env:USERPROFILE "Downloads" }
        [Environment]::ExpandEnvironmentVariables($p)
      ' 2>/dev/null | tr -d '\r' | head -n1
    )" || win_dir="" # powershell.exe unusable: fall through to the cmd.exe lookup
  fi

  if [[ -z "$win_dir" ]] && command -v cmd.exe >/dev/null 2>&1; then
    local profile
    # cmd.exe unusable: leave win_dir empty, the caller has a final fallback.
    profile="$(cd /mnt/c && cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r' | head -n1)" || profile=""
    if [[ -n "$profile" && "$profile" != '%USERPROFILE%' ]]; then
      win_dir="${profile}\\Downloads"
    fi
  fi

  if [[ -z "$win_dir" ]]; then
    return 1
  fi
  wslpath -u -- "$win_dir"
}

if [[ -n "$DEST_OVERRIDE" ]]; then
  DOWNLOADS_DIR="$(to_wsl_path "$DEST_OVERRIDE")"
else
  DOWNLOADS_DIR="$(query_windows_downloads || true)"
  if [[ -z "$DOWNLOADS_DIR" ]]; then
    DOWNLOADS_DIR="/mnt/c/Users/${USER:-$(id -un)}/Downloads"
    echo "WARNING: could not detect the Downloads folder; guessing $DOWNLOADS_DIR" >&2
  fi
fi

if [[ ! -d "$DOWNLOADS_DIR" ]]; then
  echo "Error: destination is not a directory: $DOWNLOADS_DIR" >&2
  echo "       Pass --dest or set WIN_DOWNLOADS_DIR to override." >&2
  exit 1
fi

# Resolve the destination physically so symlinks and "." can't hide that it is
# the source (with --force that would delete the source).
DOWNLOADS_DIR="$(cd -P -- "$DOWNLOADS_DIR" && pwd -P)"
DEST_PATH="${DOWNLOADS_DIR%/}/${ITEM_NAME}"
SRC_REAL="$(realpath -- "$SRC_ABS")"

if [[ "$SRC_ABS" == "$DEST_PATH" || "$SRC_REAL" == "$DEST_PATH" || "$SRC_REAL" == "$DEST_PATH"/* || "$DOWNLOADS_DIR/" == "$SRC_REAL"/* ]]; then
  echo "Error: destination overlaps the source: $DEST_PATH" >&2
  exit 1
fi

if [[ ( -e "$DEST_PATH" || -L "$DEST_PATH" ) && "$FORCE" != true ]]; then
  echo "Error: destination already exists: $DEST_PATH" >&2
  echo "       Re-run with --force to replace it." >&2
  exit 1
fi

if [[ "$DRY_RUN" == true ]]; then
  if [[ -e "$DEST_PATH" || -L "$DEST_PATH" ]]; then
    echo "Would replace existing: $DEST_PATH"
  fi
  echo "Would copy: $SRC_ABS"
  echo "        ->  $DEST_PATH"
  echo "Dry run - nothing was changed."
  exit 0
fi

# Copy into a temporary sibling first so a failed copy never costs the old copy.
TMP_DIR="$(mktemp -d -- "$DOWNLOADS_DIR/.copy_to_downloads.XXXXXXXX")"
KEEP_TMP=false
cleanup() {
  [[ "$KEEP_TMP" == true ]] || rm -rf -- "${TMP_DIR:?}"
}
trap cleanup EXIT

echo "Copying: $SRC_ABS"
echo "     ->  $DEST_PATH"

if ! cp "${CP_OPTS[@]}" -- "$SRC_ABS" "$TMP_DIR/$ITEM_NAME"; then
  echo "Error: copy failed." >&2
  exit 1
fi

# Park the old item in TMP_DIR so it can be restored if the move fails.
OLD_PARKED=false
if [[ -e "$DEST_PATH" || -L "$DEST_PATH" ]]; then
  echo "Replacing existing: $DEST_PATH"
  if ! mv -- "$DEST_PATH" "$TMP_DIR/old"; then
    echo "Error: could not move the existing item aside." >&2
    exit 1
  fi
  OLD_PARKED=true
fi

if ! mv -- "$TMP_DIR/$ITEM_NAME" "$DEST_PATH"; then
  echo "Error: could not move the copy into place." >&2
  if [[ "$OLD_PARKED" == true ]] && ! mv -- "$TMP_DIR/old" "$DEST_PATH"; then
    KEEP_TMP=true
    echo "Error: could not restore the old item; the new copy is in $TMP_DIR/$ITEM_NAME and the old one in $TMP_DIR/old" >&2
  fi
  exit 1
fi

# The copy already succeeded; the size and the Windows-style path are only
# cosmetic, so a failure to compute either must not fail the run.
SIZE="$(du -sh -- "$DEST_PATH" 2>/dev/null | cut -f1 || true)"
WIN_DEST="$(wslpath -w -- "$DEST_PATH" 2>/dev/null || true)"

echo "Done.${SIZE:+ ($SIZE)}"
if [[ -n "$WIN_DEST" ]]; then
  echo "Windows path: $WIN_DEST"
fi
