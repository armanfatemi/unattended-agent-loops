#!/usr/bin/env bash
# scripts/lib/check-workspace-guard.sh
#
# After the agent has exited: is any workspace copy of the guard modified
# without a commit? Run by the "Verify the hook and scripts/lib are untouched"
# step of .github/workflows/agent-loop.yml, from the root-owned copy, after
# that step has checked the copy itself (design note C1).
#
# Usage:
#   check-workspace-guard.sh <workspace>
#
# Covers `scripts/agent-precheck.sh`, `scripts/lib/` and
# `.claude/settings.json`, judged against the workspace HEAD: modified, added,
# deleted, untracked or ignored files, and any path that is not a regular
# file. A path that is neither in HEAD nor on disk passes, so a consumer that
# calls the runtime from its own repository and vendors none of these files is
# fine. One that appears during the run is untracked, and fails.
#
# Why HEAD and not the commit the run started from: the workspace copy
# legitimately moves. Loops fetch and `git switch` onto a newer default
# branch, which can carry a newer `scripts/lib/*`. What must never happen is
# an edit the agent did not commit; a COMMITTED change to these paths can only
# leave the runner as a PR, where the unattended path guard and the
# protected-path ruleset stop it.
#
# Each file's on-disk content is also hashed against its HEAD blob
# (`git hash-object --no-filters`), so an `update-index --assume-unchanged` or
# `--skip-worktree` flag cannot hide an edit from `git status`. git runs with
# an empty environment, no global/system config and fsmonitor, hooks and
# external diff disabled, because `.git/config` and anything appended to
# GITHUB_ENV (e.g. GIT_DIR) are agent-writable. The fixed PATH and the
# explicit git-dir/work-tree are for the same reason, and replace refs are
# ignored so a planted `refs/replace/*` cannot swap the HEAD blobs.
#
# Exits 0 when clean, 1 otherwise, with one `::error::` line per finding.

set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin

[ "$#" -eq 1 ] || { echo "usage: check-workspace-guard.sh <workspace>" >&2; exit 2; }
WORKSPACE="$1"
cd "${WORKSPACE}" || exit 1

FAILED=0
fail() {
  echo "::error::$*"
  FAILED=1
}

# `.git` must be the checkout's own directory, not a gitfile or a symlink
# pointing git at a repository the agent prepared.
if [ -L "${WORKSPACE}/.git" ] || [ ! -d "${WORKSPACE}/.git" ]; then
  echo "::error::${WORKSPACE}/.git is not a plain directory; cannot trust any git answer."
  exit 1
fi

safe_git() {
  env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/nonexistent GIT_CONFIG_NOSYSTEM=1 \
    GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0 GIT_NO_REPLACE_OBJECTS=1 \
    git --no-replace-objects --git-dir="${WORKSPACE}/.git" --work-tree="${WORKSPACE}" \
    -c core.worktree= -c core.fsmonitor=false -c core.hooksPath=/dev/null \
    -c core.untrackedCache=false -c core.quotePath=false -c diff.external= "$@"
}

WS_CHECK=(scripts/agent-precheck.sh scripts/lib .claude/settings.json)

if ! PORCELAIN="$(safe_git status --porcelain --untracked-files=all --ignored=matching -- "${WS_CHECK[@]}")"; then
  fail "git status failed in the workspace; cannot establish that the hook files are unmodified."
elif [ -n "${PORCELAIN}" ]; then
  fail "Uncommitted change to the hook, scripts/lib/ or .claude/settings.json in the workspace:"
  printf '%s\n' "${PORCELAIN}"
fi
if ! safe_git diff --quiet --no-ext-diff --no-textconv HEAD -- "${WS_CHECK[@]}"; then
  fail "Workspace hook files differ from the workspace HEAD (git diff HEAD)."
fi

# On-disk content vs the HEAD blob, file by file: defeats an
# assume-unchanged / skip-worktree flag hiding an edit from status. A failed
# git or find must not read as "no files", so neither sits in a pipeline
# whose status is lost.
if ! HEAD_FILES="$(safe_git ls-tree -r --name-only HEAD -- "${WS_CHECK[@]}")"; then
  echo "::error::git ls-tree failed in the workspace; cannot list the committed hook files."
  exit 1
fi
DISK_FILES=""
for p in "${WS_CHECK[@]}"; do
  if [ -e "${p}" ] || [ -L "${p}" ]; then
    # Not followed if `p` is itself a symlink: it is then listed as one path.
    FOUND="$(find "${p}" ! -type d)" || { echo "::error::Cannot list ${p} in the workspace."; exit 1; }
    [ -z "${FOUND}" ] || DISK_FILES+="${FOUND}"$'\n'
  fi
done
HEAD_FILES="$(printf '%s\n' "${HEAD_FILES}" | sed '/^$/d' | LC_ALL=C sort)"
DISK_FILES="$(printf '%s' "${DISK_FILES}" | LC_ALL=C sort)"
if [ "${DISK_FILES}" != "${HEAD_FILES}" ]; then
  fail "Workspace hook file set differs from the workspace HEAD:"
  diff <(printf '%s\n' "${HEAD_FILES}") <(printf '%s\n' "${DISK_FILES}") || true
fi
while IFS= read -r f; do
  [ -n "${f}" ] || continue
  if [ -L "${f}" ] || [ ! -f "${f}" ]; then
    fail "Workspace ${f} is not a regular file."
    continue
  fi
  WANT_BLOB="$(safe_git rev-parse "HEAD:${f}" 2> /dev/null || true)"
  GOT_BLOB="$(safe_git hash-object --no-filters -- "${f}" 2> /dev/null || true)"
  if [ -z "${WANT_BLOB}" ] || [ "${WANT_BLOB}" != "${GOT_BLOB}" ]; then
    fail "Workspace ${f} differs from its HEAD blob (want ${WANT_BLOB:-missing}, got ${GOT_BLOB:-unreadable})."
  fi
done <<< "${HEAD_FILES}"

[ "${FAILED}" -eq 0 ] || exit 1
if [ -n "${HEAD_FILES}" ]; then
  echo "Workspace copies of the hook files carry no uncommitted change."
else
  echo "The workspace has no copy of the hook files; nothing to compare there."
fi
