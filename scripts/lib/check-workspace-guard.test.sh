#!/usr/bin/env bash
# scripts/lib/check-workspace-guard.test.sh
#
# Unit test for scripts/lib/check-workspace-guard.sh, on throwaway
# repositories. Exits non-zero on any failure. Run from anywhere:
#   bash scripts/lib/check-workspace-guard.test.sh

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="${HERE}/check-workspace-guard.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

commit() {
  git -C "${WS}" add -A
  git -C "${WS}" commit -qm "$1"
}
# vendored <name>: a workspace that carries the hook files.
vendored() {
  WS="${WORK}/$1"
  mkdir -p "${WS}/scripts/lib" "${WS}/.claude"
  git -C "${WS}" init -q
  echo hook > "${WS}/scripts/agent-precheck.sh"
  echo lib > "${WS}/scripts/lib/a.sh"
  echo '{}' > "${WS}/.claude/settings.json"
  echo '*.log' > "${WS}/.gitignore"
  commit vendored
}
# bare_consumer <name>: a workspace with none of them.
bare_consumer() {
  WS="${WORK}/$1"
  mkdir -p "${WS}"
  git -C "${WS}" init -q
  echo hi > "${WS}/README.md"
  commit consumer
}
expect_clean() { if OUT="$(bash "${CHECK}" "${WS}" 2>&1)"; then ok; else bad "$1: ${OUT}"; fi; }
expect_red() { if bash "${CHECK}" "${WS}" > /dev/null 2>&1; then bad "not detected: $1"; else ok; fi; }

# --- a consumer that vendors nothing ----------------------------------------
bare_consumer none
expect_clean "consumer without the hook files"
case "${OUT}" in *"no copy"*) ok ;; *) bad "no message for a consumer without copies: ${OUT}" ;; esac
echo change >> "${WS}/README.md"
expect_clean "an uncommitted change elsewhere is not this check's business"
mkdir -p "${WS}/.claude"
echo '{}' > "${WS}/.claude/settings.json"
expect_red "settings file planted during the run"
bare_consumer planted-lib
mkdir -p "${WS}/scripts/lib"
echo evil > "${WS}/scripts/lib/x.sh"
expect_red "scripts/lib planted during the run"
bare_consumer partial
mkdir -p "${WS}/.claude"
echo '{}' > "${WS}/.claude/settings.json"
commit "own settings only"
expect_clean "consumer with a settings file of its own and no scripts"
echo '{"x":1}' > "${WS}/.claude/settings.json"
expect_red "consumer's own settings edited"

# --- a vendored copy ---------------------------------------------------------
vendored clean
expect_clean "untouched vendored copy"
echo newer > "${WS}/scripts/lib/a.sh"
commit "newer default branch"
expect_clean "committed change (HEAD moved)"
vendored edited
echo evil >> "${WS}/scripts/lib/a.sh"
expect_red "edited lib file"
vendored staged
echo evil >> "${WS}/scripts/agent-precheck.sh"
git -C "${WS}" add -A
expect_red "edited and staged hook"
vendored deleted
rm "${WS}/scripts/agent-precheck.sh"
expect_red "deleted hook"
vendored all-deleted
rm -r "${WS}/scripts" "${WS}/.claude"
expect_red "every copy deleted"
vendored untracked
echo evil > "${WS}/scripts/lib/new.sh"
expect_red "untracked lib file"
vendored ignored
echo evil > "${WS}/scripts/lib/new.log"
expect_red "ignored lib file"
for flag in --assume-unchanged --skip-worktree; do
  vendored "flag${flag}"
  git -C "${WS}" update-index "${flag}" scripts/lib/a.sh
  echo evil > "${WS}/scripts/lib/a.sh"
  expect_red "edit hidden with ${flag}"
done
vendored symlinked
cp "${WS}/scripts/lib/a.sh" "${WORK}/copy.sh"
ln -sf "${WORK}/copy.sh" "${WS}/scripts/lib/a.sh"
expect_red "file swapped for a symlink with the same content"
vendored symlinked-dir
mv "${WS}/scripts/lib" "${WORK}/lib-elsewhere"
ln -s "${WORK}/lib-elsewhere" "${WS}/scripts/lib"
expect_red "scripts/lib swapped for a symlink"

# --- the repository itself steered -------------------------------------------
vendored replaced
BLOB="$(git -C "${WS}" rev-parse HEAD:scripts/lib/a.sh)"
echo evil > "${WS}/scripts/lib/a.sh"
git -C "${WS}" replace "${BLOB}" "$(git -C "${WS}" hash-object -w scripts/lib/a.sh)"
expect_red "edit hidden behind a replace ref"
vendored gitfile
mv "${WS}/.git" "${WORK}/moved.git"
echo "gitdir: ${WORK}/moved.git" > "${WS}/.git"
expect_red ".git swapped for a gitfile"
vendored broken
rm "${WS}/.git/HEAD"
expect_red "a repository git cannot read"

echo "check-workspace-guard: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
