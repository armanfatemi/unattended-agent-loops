#!/usr/bin/env bash
# scripts/lib/stage-runtime.test.sh
#
# Unit test for scripts/lib/stage-runtime.sh, with a throwaway runtime
# repository, a throwaway consumer workspace and a stub `sudo`. No network,
# no root. Exits non-zero on any failure. Run from anywhere:
#   bash scripts/lib/stage-runtime.test.sh

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STAGE="${HERE}/stage-runtime.sh"
WORK="$(mktemp -d)"
# The staged tree is read-only by design; make it deletable again.
trap 'chmod -R u+w "${WORK:?}"; rm -rf "${WORK:?}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

# Stub sudo: runs the command as the current user, except `chown`, which it
# records (the test user cannot give files to root).
mkdir -p "${WORK}/bin"
cat > "${WORK}/bin/sudo" <<'STUB'
#!/usr/bin/env bash
[ "${STUB_SUDO_FAILS:-}" != "1" ] || exit 1
[ "$1" != "-n" ] || shift
if [ "$1" = "chown" ]; then echo "$*" >> "${CHOWN_LOG}"; exit 0; fi
exec "$@"
STUB
chmod +x "${WORK}/bin/sudo"
export PATH="${WORK}/bin:${PATH}" CHOWN_LOG="${WORK}/chown.log"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

HELPERS="loop-ledger-append gh-api-read gh-actions-read write-retro-digest unattended-path-guard"

# fresh <name>: a consumer workspace with a runtime checkout inside it.
# Sets WS, RT, SHA, GUARD and OUT.
fresh() {
  WS="${WORK}/$1/ws"
  RT="${WS}/.unattended-agent-runtime"
  GUARD="${WORK}/$1/guard"
  OUT="${WORK}/$1/output"
  mkdir -p "${WS}"
  : > "${OUT}"
  git -C "${WS}" init -q
  echo consumer > "${WS}/README.md"
  git -C "${WS}" add README.md
  git -C "${WS}" commit -qm consumer
  mkdir -p "${RT}/scripts/lib" "${RT}/.github/workflows" "${RT}/.claude/rules" "${RT}/loop-ledgers"
  git -C "${RT}" init -q
  echo 'echo hook' > "${RT}/scripts/agent-precheck.sh"
  for h in ${HELPERS} destructive-commands-regex; do echo "echo $h" > "${RT}/scripts/lib/$h.sh"; done
  echo 'name: x' > "${RT}/.github/workflows/agent-loop.yml"
  echo policy > "${RT}/.claude/rules/agent-autonomy.md"
  echo schema > "${RT}/loop-ledgers/README.md"
  echo '{}' > "${RT}/.claude/settings.json"
  git -C "${RT}" add -A
  git -C "${RT}" commit -qm runtime
  SHA="$(git -C "${RT}" rev-parse HEAD)"
}
stage() { GITHUB_OUTPUT="${OUT}" bash "${STAGE}" "${RT}" "${1-${SHA}}" "${GUARD}" "${WS}" > "${WORK}/log" 2>&1; }
output() { sed -n "s/^$1=//p" "${OUT}"; }
manifest() { sed -n '/^manifest<</,/^GUARD_MANIFEST_EOF$/p' "${OUT}" | sed '1d;$d'; }
mode() { stat -c '%a' "$1" 2> /dev/null || stat -f '%Lp' "$1"; }

# --- 1. happy path -----------------------------------------------------------
fresh happy
# An edit to the checkout that is not in the commit must not be staged.
echo 'echo tampered' > "${RT}/scripts/agent-precheck.sh"
if stage; then ok; else bad "staging failed: $(cat "${WORK}/log")"; fi
if [ "$(cat "${GUARD}/scripts/agent-precheck.sh")" = "echo hook" ]; then ok; else bad "staged the working tree, not the commit"; fi
if [ "$(output dir)" = "${GUARD}" ] && [ "$(output settings)" = "${GUARD}/settings.json" ]; then ok; else bad "outputs wrong: $(cat "${OUT}")"; fi
if (cd "${GUARD}" && manifest | sha256sum -c - > /dev/null); then ok; else bad "the manifest does not match the staged files"; fi
if [ "$(manifest | sed 's/^[0-9a-f]*  //' | LC_ALL=C sort)" = "$(cd "${GUARD}" && find . ! -type d | sed 's|^\./||' | LC_ALL=C sort)" ]; then ok; else bad "the manifest does not list every staged file"; fi
for h in ${HELPERS}; do
  if [ "$(mode "${GUARD}/scripts/lib/$h.sh")" = 555 ]; then ok; else bad "$h.sh is not mode 0555, so the agent cannot run it"; fi
done
if [ "$(mode "${GUARD}/.claude/rules/agent-autonomy.md")" = 444 ]; then ok; else bad "policy copy is not 0444"; fi
if [ -z "$(find "${GUARD}" -perm -200)" ]; then ok; else bad "something in the guard directory is writable"; fi
if [ -f "${GUARD}/loop-ledgers/README.md" ] && [ -f "${GUARD}/.github/workflows/agent-loop.yml" ]; then ok; else bad "schema or workflow copy missing"; fi
if grep -qF "root:root ${GUARD}" "${CHOWN_LOG}"; then ok; else bad "the guard directory was not given to root"; fi
if jq -e --arg h "bash ${GUARD}/scripts/agent-precheck.sh" \
  '.disableAllHooks == false and .permissions.defaultMode == "default" and .hooks.PreToolUse[0].matcher == "Bash" and .hooks.PreToolUse[0].hooks[0].command == $h' \
  "${GUARD}/settings.json" > /dev/null; then ok; else bad "settings overlay wrong"; fi
# The runtime never shows up in the consumer's repository.
if [ ! -e "${RT}" ]; then ok; else bad "the runtime checkout was left behind"; fi
if [ -z "$(git -C "${WS}" status --porcelain --untracked-files=all)" ]; then ok; else bad "consumer git status is not clean"; fi
echo '{}' > "${WS}/.loop-ledger-entry.json"
echo '{}' > "${WS}/.retro-digest-input.json"
echo body > "${WS}/.loop-pr-body.md"
git -C "${WS}" add -A
if [ -z "$(git -C "${WS}" status --porcelain)" ]; then ok; else bad "a scratch file can be committed: $(git -C "${WS}" status --porcelain)"; fi

# --- 2. optional files -------------------------------------------------------
fresh optional
git -C "${RT}" rm -q .claude/rules/agent-autonomy.md loop-ledgers/README.md
git -C "${RT}" commit -qm "vendored copy without the documents"
SHA="$(git -C "${RT}" rev-parse HEAD)"
if stage && [ ! -e "${GUARD}/.claude/rules/agent-autonomy.md" ]; then ok; else bad "a runtime without the policy document must still stage: $(cat "${WORK}/log")"; fi

# --- 3. fails closed, with no outputs ----------------------------------------
refused() {
  if [ -s "${OUT}" ]; then bad "$1: outputs were written"; else ok; fi
}
for sha in '' main 0000000000000000000000000000000000000000 'HEAD'; do
  fresh "sha-${sha:-empty}"
  if stage "${sha}"; then bad "accepted runtime commit '${sha}'"; else ok; fi
  refused "runtime commit '${sha}'"
done
for f in scripts/agent-precheck.sh scripts/lib/gh-api-read.sh .github/workflows/agent-loop.yml; do
  fresh "missing-$(basename "$f")"
  git -C "${RT}" rm -q "$f"
  git -C "${RT}" commit -qm missing
  SHA="$(git -C "${RT}" rev-parse HEAD)"
  if stage; then bad "staged a runtime without $f"; else ok; fi
  refused "missing $f"
done
fresh symlink
ln -sf /etc/passwd "${RT}/scripts/lib/link.sh"
git -C "${RT}" add -A
git -C "${RT}" commit -qm symlink
SHA="$(git -C "${RT}" rev-parse HEAD)"
if stage; then bad "staged a symlink"; else ok; fi
refused symlink
# A runtime directory with no repository of its own: git would silently
# answer from the consumer's repository around it.
fresh nogit
SHA="$(git -C "${WS}" rev-parse HEAD)"
rm -rf "${RT:?}/.git"
if stage; then bad "staged from the enclosing repository"; else ok; fi
refused nogit
# The checkout is deleted at the end, so it must be strictly inside the workspace.
fresh outside
mv "${RT}" "${WORK}/outside/elsewhere"
RT="${WORK}/outside/elsewhere"
if stage; then bad "accepted a runtime checkout outside the workspace"; else ok; fi
if [ -d "${RT}" ]; then ok; else bad "deleted a directory outside the workspace"; fi
fresh nosudo
if STUB_SUDO_FAILS=1 stage; then bad "staged without sudo"; else ok; fi
refused nosudo

echo "stage-runtime: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
