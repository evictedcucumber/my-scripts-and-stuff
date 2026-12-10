#!/usr/bin/env bash
#
# Backs up all GitHub repos (public and private) of one or more users/orgs into
# a single password-encrypted 7z archive, one top-level <owner>/ folder each.
# Repos are normal clones with full history and a local branch per remote branch.
#
# Validates gh access and the repo counts before cloning, and aborts with every
# problem listed if anything is missing.
#
# All git traffic goes over HTTPS using gh's credentials (never SSH), whatever
# gh's git_protocol setting is.
#
# Git LFS objects are fetched when git-lfs is installed;
# submodules are fetched best effort. Both only warn when they fail. Symlinks
# are stored as links, not followed. The archive is built under a temporary
# name and only renamed once it passes `7z t`.
#
# Requirements: gh (authenticated), git, 7z, setsid (util-linux);
#               git-lfs (optional, for repos that use LFS)
#
set -euo pipefail
umask 077

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------

usage() {
  cat <<'EOF'
Usage: github_backup.sh [-h|--help]

Back up every GitHub repo owned by each of OWNERS into a single 7z archive,
one <owner>/ folder per owner. Prompts for a password and encrypts the archive
(contents and file names) with it. Configured through environment variables,
not arguments.

Environment:
  OWNERS              GitHub users/orgs to back up, space/newline separated
                      (default: evictedcucumber Zezura-Archive).
  OWNER               Single owner; used only when OWNERS is unset.
  OUTPUT_DIR          Where the archive is written (default: current directory);
                      created if missing.
  GH_BACKUP_IGNORE    Extra "owner/name" repos to skip (space/newline separated).
                      The permanent skip list is IGNORE_LIST in the script.

Before cloning it checks that gh can see everything: token scopes, org
membership/SSO, and listed vs reported repo counts. Every problem is listed and
the run aborts; for org access try `gh auth refresh -s read:org`. It also aborts
if the archive (github-backup-<UTC timestamp>.7z) already exists. At most 5000
repos per owner are listed (a warning is printed if the limit is hit).
Owners must match [A-Za-z0-9-]+; duplicates are ignored (case-insensitive), and
the ignore list is case-insensitive.

Git LFS objects (all of them) are fetched when git-lfs is installed. Submodules are fetched over HTTPS only. A failure in either is a
warning listed at the end, not a failed repo. Symlinks are stored as links.

The archive is created with mode 600 under a temporary name, verified with
`7z t`, and only then renamed to its final name.
Exits 1 if any repo failed; the archive is still created from the rest.

Requirements: gh (authenticated), git, 7z, setsid (util-linux); git-lfs is
optional (without it, repos that use LFS are backed up with pointer files only
and listed as warnings).

Options:
  -h, --help          Show this help.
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
  echo "Error: unexpected argument: $1 (this script takes no arguments)." >&2
  usage >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

# A lone OWNER is honoured when OWNERS is unset (backwards compatibility).
DEFAULT_OWNERS=(evictedcucumber Zezura-Archive)

if [[ -n "${OWNERS:-}" ]]; then
  # -d '' makes read span newlines; it returns non-zero at EOF (no NUL).
  read -r -d '' -a OWNER_LIST <<< "$OWNERS" || true
elif [[ -n "${OWNER:-}" ]]; then
  OWNER_LIST=("$OWNER")
else
  OWNER_LIST=("${DEFAULT_OWNERS[@]}")
fi

if [[ ${#OWNER_LIST[@]} -eq 0 ]]; then
  echo "Error: OWNERS is set but contains no owners." >&2
  exit 1
fi

# Validate each owner and drop case-insensitive duplicates (they would share a folder).
declare -A seen_owners=()
unique_owners=()
for owner in "${OWNER_LIST[@]}"; do
  if [[ ! "$owner" =~ ^[A-Za-z0-9-]+$ ]]; then
    echo "Error: invalid owner '$owner' (allowed: letters, digits, '-')." >&2
    exit 1
  fi
  if [[ -n "${seen_owners[${owner,,}]:-}" ]]; then
    continue
  fi
  seen_owners["${owner,,}"]=1
  unique_owners+=("$owner")
done
OWNER_LIST=("${unique_owners[@]}")

# Repos to skip, as "owner/name".
IGNORE_LIST=()

if [[ -n "${GH_BACKUP_IGNORE:-}" ]]; then
  read -r -d '' -a _extra_ignore <<< "$GH_BACKUP_IGNORE" || true
  IGNORE_LIST+=("${_extra_ignore[@]}")
fi

OUTPUT_DIR="${OUTPUT_DIR:-$PWD}"
TIMESTAMP="$(date -u +%Y%m%d-%H%M%SZ)"
ARCHIVE_NAME="github-backup-${TIMESTAMP}.7z"

# ---------------------------------------------------------------------------
# Sanity checks
# ---------------------------------------------------------------------------

for cmd in gh git 7z setsid; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: required command '$cmd' not found in PATH." >&2
    exit 1
  fi
done

if ! gh auth status --hostname github.com >/dev/null 2>&1; then
  echo "Error: gh is not authenticated. Run 'gh auth login' first." >&2
  exit 1
fi

# Optional: LFS objects can only be fetched when git-lfs is installed.
HAVE_LFS=false
if git lfs version >/dev/null 2>&1; then
  HAVE_LFS=true
fi

# Fail fast, before the slow clone loop.
mkdir -p -- "$OUTPUT_DIR"
OUTPUT_DIR="$(cd -- "$OUTPUT_DIR" && pwd)"
if [[ ! -w "$OUTPUT_DIR" ]]; then
  echo "Error: output directory is not writable: $OUTPUT_DIR" >&2
  exit 1
fi

ARCHIVE_PATH="${OUTPUT_DIR}/${ARCHIVE_NAME}"
TMP_ARCHIVE="${OUTPUT_DIR}/.partial-${ARCHIVE_NAME}"

if [[ -e "$ARCHIVE_PATH" ]]; then
  echo "Error: archive already exists: $ARCHIVE_PATH" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# Archive password (asked up front, before the slow clone loop)
# ---------------------------------------------------------------------------

if ! IFS= read -r -s -p "Archive password: " ARCHIVE_PASSWORD </dev/tty; then
  echo >&2
  echo "Error: could not read the archive password (no terminal?)." >&2
  exit 1
fi
echo >&2

if ! IFS= read -r -s -p "Confirm password: " password_confirm </dev/tty; then
  echo >&2
  echo "Error: could not read the password confirmation." >&2
  exit 1
fi
echo >&2

if [[ -z "$ARCHIVE_PASSWORD" ]]; then
  echo "Error: the archive password must not be empty." >&2
  exit 1
fi

if [[ "$ARCHIVE_PASSWORD" != "$password_confirm" ]]; then
  echo "Error: the passwords do not match." >&2
  exit 1
fi
unset password_confirm

# ---------------------------------------------------------------------------
# Git transport: always HTTPS, authenticated by gh
#
# Never SSH, so no SSH key (or hardware-key PIN/touch prompt) is needed. Set via
# GIT_CONFIG_* so it covers every git command below (fetch, submodules) without
# touching the user's git config: gh is the only credential helper for
# github.com, and SSH-style github.com URLs (e.g. in .gitmodules) become HTTPS.
# Only the https transport is allowed (so a submodule cannot use file:// or
# ssh://), and a transfer below 1000 B/s for 60 s is aborted instead of hanging.
# ---------------------------------------------------------------------------

export GIT_CONFIG_COUNT=8
export GIT_CONFIG_KEY_0='credential.https://github.com.helper'
export GIT_CONFIG_VALUE_0=''
export GIT_CONFIG_KEY_1='credential.https://github.com.helper'
export GIT_CONFIG_VALUE_1='!gh auth git-credential'
export GIT_CONFIG_KEY_2='url.https://github.com/.insteadOf'
export GIT_CONFIG_VALUE_2='git@github.com:'
export GIT_CONFIG_KEY_3='url.https://github.com/.insteadOf'
export GIT_CONFIG_VALUE_3='ssh://git@github.com/'
export GIT_CONFIG_KEY_4='protocol.allow'
export GIT_CONFIG_VALUE_4='never'
export GIT_CONFIG_KEY_5='protocol.https.allow'
export GIT_CONFIG_VALUE_5='always'
export GIT_CONFIG_KEY_6='http.lowSpeedLimit'
export GIT_CONFIG_VALUE_6='1000'
export GIT_CONFIG_KEY_7='http.lowSpeedTime'
export GIT_CONFIG_VALUE_7='60'

# Never fall back to an interactive username/password prompt.
export GIT_TERMINAL_PROMPT=0

# ---------------------------------------------------------------------------
# Validate gh access (problems are collected in ACCESS_ERRORS and reported together)
# ---------------------------------------------------------------------------

echo "Validating gh access..."

ACCESS_ERRORS=()

if ! auth_info="$(gh api user --jq '"\(.login) \(.public_repos) \(.total_private_repos // "")"')"; then
  echo "Error: 'gh api user' failed; cannot identify the authenticated user." >&2
  exit 1
fi
read -r AUTH_USER AUTH_PUBLIC AUTH_PRIVATE <<< "$auth_info" || true

# Classic OAuth tokens (gh auth login) report their scopes in this header.
# Fine-grained PATs / GITHUB_TOKEN don't; the repo count cross-check below
# still catches missing access for those.
TOKEN_SCOPES="$(
  gh api --include user 2>/dev/null | tr -d '\r' |
    sed -n 's/^[Xx]-[Oo][Aa]uth-[Ss]copes: *//p' | head -n 1
)" || true

has_scope() {
  [[ ", ${TOKEN_SCOPES}, " == *", $1, "* ]]
}

if [[ -z "$TOKEN_SCOPES" ]]; then
  echo "WARNING: could not read token scopes (fine-grained token?); relying on the repo count check." >&2
elif ! has_scope repo; then
  ACCESS_ERRORS+=("token is missing the 'repo' scope (private repos would be skipped): run 'gh auth refresh -s repo'")
fi

# Expected repo counts per owner, as reported by GitHub. An empty private count
# means GitHub didn't expose it to this token, so that half of the check is
# skipped.
declare -A EXPECTED_PUBLIC=()
declare -A EXPECTED_PRIVATE=()

for owner in "${OWNER_LIST[@]}"; do
  if ! owner_type="$(gh api "users/$owner" --jq '.type' 2>/dev/null)"; then
    ACCESS_ERRORS+=("$owner: account not found, or not visible to this token")
    continue
  fi

  if [[ "$owner_type" == "Organization" ]]; then
    if [[ -n "$TOKEN_SCOPES" ]] && ! has_scope read:org; then
      ACCESS_ERRORS+=("$owner: token is missing the 'read:org' scope: run 'gh auth refresh -s read:org'")
      continue
    fi

    # Fails when not a member, or when the org blocks OAuth apps or enforces SAML
    # SSO without authorising the gh token. GitHub's message is often misleading
    # (e.g. asking for admin:org when you simply aren't a member), so only SAML
    # is singled out.
    if ! membership="$(gh api "user/memberships/orgs/$owner" --jq '.state' 2>&1)"; then
      if [[ "$membership" == *SAML* ]]; then
        ACCESS_ERRORS+=("$owner: the org enforces SAML SSO and this token isn't authorised for it: run 'gh auth refresh' and authorise $owner")
      else
        ACCESS_ERRORS+=("$owner: cannot confirm you are a member. If you are, the org may block GitHub CLI: approve it at https://github.com/organizations/$owner/settings/oauth_application_policy")
      fi
      continue
    fi

    if [[ "$membership" != "active" ]]; then
      ACCESS_ERRORS+=("$owner: org membership is '$membership', not 'active' (accept the invite on github.com)")
      continue
    fi

    org_counts="$(gh api "orgs/$owner" --jq '"\(.public_repos) \(.total_private_repos // "")"')" || {
      ACCESS_ERRORS+=("$owner: 'gh api orgs/$owner' failed")
      continue
    }
    read -r EXPECTED_PUBLIC["$owner"] EXPECTED_PRIVATE["$owner"] <<< "$org_counts" || true
  elif [[ "${owner,,}" == "${AUTH_USER,,}" ]]; then
    EXPECTED_PUBLIC["$owner"]="$AUTH_PUBLIC"
    EXPECTED_PRIVATE["$owner"]="${AUTH_PRIVATE:-}"
  else
    echo "WARNING: $owner is another user's account (gh is logged in as $AUTH_USER); only its public repos can be backed up." >&2
    EXPECTED_PUBLIC["$owner"]="$(gh api "users/$owner" --jq '.public_repos')" || true
  fi
done

if [[ ${#ACCESS_ERRORS[@]} -gt 0 ]]; then
  echo "Error: gh cannot access everything this backup needs:" >&2
  printf '  - %s\n' "${ACCESS_ERRORS[@]}" >&2
  exit 1
fi

echo "gh access OK (logged in as $AUTH_USER${TOKEN_SCOPES:+, scopes: $TOKEN_SCOPES})."

# ---------------------------------------------------------------------------
# Build repo list
# ---------------------------------------------------------------------------

REPO_LIMIT=5000
ALL_REPOS=()

for owner in "${OWNER_LIST[@]}"; do
  echo "Fetching repo list for $owner from GitHub..."

  LIST_ARGS=(
    repo list "$owner"
    --limit "$REPO_LIMIT"
    --json 'nameWithOwner,visibility'
    --jq '.[] | "\(.visibility) \(.nameWithOwner)"'
  )

  if ! repo_list="$(gh "${LIST_ARGS[@]}")"; then
    echo "Error: 'gh repo list $owner' failed." >&2
    exit 1
  fi

  owner_repos=()
  listed_public=0
  listed_private=0

  # Each line is "<VISIBILITY> <owner/name>"; INTERNAL counts as private.
  while read -r visibility name; do
    [[ -z "$name" ]] && continue
    owner_repos+=("$name")
    if [[ "$visibility" == "PUBLIC" ]]; then
      listed_public=$((listed_public + 1))
    else
      listed_private=$((listed_private + 1))
    fi
  done <<< "$repo_list"

  echo "  $owner: ${#owner_repos[@]} repo(s) ($listed_public public, $listed_private private)"

  # Fewer listed than GitHub reports means some are invisible to this token
  # (OAuth app restrictions, SSO, a fine-grained token without access to them).
  expected_public="${EXPECTED_PUBLIC[$owner]:-}"
  expected_private="${EXPECTED_PRIVATE[$owner]:-}"
  if [[ -n "$expected_public" ]] && ((listed_public < expected_public)); then
    ACCESS_ERRORS+=("$owner: listed $listed_public public repo(s) but GitHub reports $expected_public")
  fi
  if [[ -n "$expected_private" ]] && ((listed_private < expected_private)); then
    ACCESS_ERRORS+=("$owner: listed $listed_private private repo(s) but GitHub reports $expected_private; the token cannot see them all")
  fi

  if [[ ${#owner_repos[@]} -eq 0 ]]; then
    echo "WARNING: no repos returned for owner '$owner'." >&2
    continue
  fi

  if [[ ${#owner_repos[@]} -ge $REPO_LIMIT ]]; then
    echo "WARNING: hit the $REPO_LIMIT repo limit for $owner; some repos may be missing from the backup." >&2
  fi

  ALL_REPOS+=("${owner_repos[@]}")
done

if [[ ${#ACCESS_ERRORS[@]} -gt 0 ]]; then
  echo "Error: the repo list is incomplete:" >&2
  printf '  - %s\n' "${ACCESS_ERRORS[@]}" >&2
  exit 1
fi

if [[ ${#ALL_REPOS[@]} -eq 0 ]]; then
  echo "Error: no repos returned for any owner (${OWNER_LIST[*]})." >&2
  exit 1
fi

REPOS=()

for repo in "${ALL_REPOS[@]}"; do
  skip=false

  for ignored in "${IGNORE_LIST[@]}"; do
    [[ -z "$ignored" ]] && continue
    if [[ "${repo,,}" == "${ignored,,}" ]]; then
      skip=true
      break
    fi
  done

  if [[ "$skip" == true ]]; then
    echo "Skipping (ignored): $repo"
  else
    REPOS+=("$repo")
  fi
done

echo "Found ${#ALL_REPOS[@]} repo(s), backing up ${#REPOS[@]}."

if [[ ${#REPOS[@]} -eq 0 ]]; then
  echo "Nothing to back up."
  exit 0
fi

# ---------------------------------------------------------------------------
# Temp directory
# ---------------------------------------------------------------------------

WORKDIR="$(mktemp -d -t gh-backup.XXXXXXXX)"
echo "Using temp dir: $WORKDIR"

free_kb="$(df -Pk -- "$WORKDIR" | awk 'NR == 2 {print $4}')" || free_kb=""
if [[ "$free_kb" =~ ^[0-9]+$ ]] && ((free_kb < 1048576)); then
  echo "WARNING: less than 1 GiB free in $WORKDIR; the clones may not fit." >&2
fi

cleanup() {
  echo "Cleaning up temp dir: $WORKDIR"
  rm -rf -- "${WORKDIR:?}"
  rm -f -- "$TMP_ARCHIVE"
}

trap cleanup EXIT

FAILED=()
WARNINGS=()

# prepare_repo exits with 1 on failure, otherwise the sum of these bits.
PREP_SUBMODULES=2
PREP_LFS=4

# ---------------------------------------------------------------------------
# Prepare a single cloned repo: fetch every tag, materialise a local branch
# for every remote branch, pull in submodules and LFS objects.
#
# Runs in a subshell so `cd` stays scoped. Each critical step needs `|| exit 1`
# because `set -e` is off inside a function called as an `if !` condition.
# ---------------------------------------------------------------------------

prepare_repo() {
  (
    cd -- "$1" || exit 1

    echo "Fetching all tags..."
    git fetch origin --tags --force || exit 1

    local status=0

    # Best effort: a submodule that cannot be fetched (removed remote, no
    # access) must not fail the parent repo, which is still fully backed up.
    # A no-op (exit 0) when the repo has no .gitmodules.
    if ! git submodule update --init --recursive; then
      echo "WARNING: submodules could not be fetched" >&2
      status=$((status | PREP_SUBMODULES))
    fi

    # A no-op in a repo without LFS objects. LFS may be used on any branch or
    # tag, not only at HEAD.
    if [[ "$HAVE_LFS" == true ]]; then
      echo "Fetching all LFS objects..."
      if ! git lfs fetch --all; then
        echo "WARNING: LFS objects could not be fetched" >&2
        status=$((status | PREP_LFS))
      fi
    else
      local -a tips
      mapfile -t tips < <(git for-each-ref --format='%(objectname)' refs/heads refs/remotes refs/tags)
      if ((${#tips[@]} > 0)) &&
        git grep -q -e 'filter=lfs' "${tips[@]}" -- ':(glob)**/.gitattributes' 2>/dev/null; then
        echo "WARNING: repo uses Git LFS but git-lfs is not installed" >&2
        status=$((status | PREP_LFS))
      fi
    fi

    echo "Creating local branches..."

    local refs
    refs="$(git for-each-ref --format='%(refname)' refs/remotes/origin)" || exit 1

    local -a remote_refs
    mapfile -t remote_refs <<< "$refs"

    local remote_ref branch
    for remote_ref in "${remote_refs[@]}"; do
      # origin/HEAD is a symbolic ref, not a branch.
      [[ -z "$remote_ref" || "$remote_ref" == refs/remotes/origin/HEAD ]] && continue
      branch="${remote_ref#refs/remotes/origin/}"
      git show-ref --verify --quiet "refs/heads/$branch" && continue
      # Best effort: an unusable ref name only costs that one local branch,
      # and the remote-tracking ref is still in the archive.
      git branch --track "$branch" "$remote_ref" >/dev/null 2>&1 || true
    done

    echo "Repository ready."
    exit "$status"
  )
}

# ---------------------------------------------------------------------------
# Clone repos
# ---------------------------------------------------------------------------

for repo in "${REPOS[@]}"; do
  # "owner/name" -> <owner>/<name>/, so same-named repos of different owners cannot collide.
  dest="${WORKDIR}/${repo}"

  echo
  echo "==== $repo ===="

  # A full https:// URL makes gh clone over HTTPS even if its git_protocol is
  # ssh (a bare "owner/name" would follow git_protocol).
  if ! gh repo clone "https://github.com/${repo}.git" "$dest"; then
    echo "WARNING: failed to clone $repo" >&2
    FAILED+=("$repo")
    rm -rf -- "$dest"
    continue
  fi

  prepare_status=0
  prepare_repo "$dest" || prepare_status=$?
  if ((prepare_status & 1 || prepare_status > 7)); then
    echo "WARNING: failed to prepare $repo" >&2
    FAILED+=("$repo")
    continue
  fi
  if ((prepare_status & PREP_SUBMODULES)); then
    WARNINGS+=("$repo: submodules not fetched")
  fi
  if ((prepare_status & PREP_LFS)); then
    WARNINGS+=("$repo: LFS objects not backed up")
  fi
done

# ---------------------------------------------------------------------------
# Failed repos and warnings summary
# ---------------------------------------------------------------------------

if [[ ${#WARNINGS[@]} -gt 0 ]]; then
  echo >&2
  echo "Backed up, but incomplete:" >&2
  printf '  %s\n' "${WARNINGS[@]}" >&2
fi

if [[ ${#FAILED[@]} -gt 0 ]]; then
  echo >&2
  echo "The following repos failed:" >&2
  printf '  %s\n' "${FAILED[@]}" >&2
fi

if [[ ${#FAILED[@]} -eq ${#REPOS[@]} ]]; then
  echo
  echo "Error: every repo failed; not creating an archive." >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# Create + verify archive
# ---------------------------------------------------------------------------

echo
echo "Creating archive: $ARCHIVE_PATH"

# 7z reads the password from stdin rather than a -p<password> argument, so it
# never shows in the process list. setsid detaches 7z from the terminal, which
# it would otherwise prompt on instead of reading stdin. 7z asks twice on create.
# -snl stores symlinks as links instead of following them. The archive is built
# under a temporary name (removed by the cleanup trap on failure) and renamed
# only after it verifies; umask 077 keeps it private (mode 600) throughout.
if ! (
  cd -- "$WORKDIR" &&
    printf '%s\n' "$ARCHIVE_PASSWORD" "$ARCHIVE_PASSWORD" |
    setsid -w 7z a -t7z -mx=9 -mhe=on -snl -p "$TMP_ARCHIVE" .
); then
  echo "Error: failed to create archive: $ARCHIVE_PATH" >&2
  exit 1
fi

echo "Verifying archive..."
if ! printf '%s\n' "$ARCHIVE_PASSWORD" | setsid -w 7z t "$TMP_ARCHIVE" >/dev/null; then
  echo "Error: archive failed verification: $ARCHIVE_PATH" >&2
  exit 1
fi

mv -- "$TMP_ARCHIVE" "$ARCHIVE_PATH"

echo
echo "Done."
echo "Archive: $ARCHIVE_PATH"
echo "Backed up $(( ${#REPOS[@]} - ${#FAILED[@]} )) of ${#REPOS[@]} repo(s)"
echo "Failed: ${#FAILED[@]}"

if [[ ${#FAILED[@]} -gt 0 ]]; then
  echo "WARNING: the archive is incomplete; see the failed repos above." >&2
  exit 1
fi
