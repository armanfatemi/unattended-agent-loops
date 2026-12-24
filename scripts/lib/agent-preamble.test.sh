#!/usr/bin/env bash
# scripts/lib/agent-preamble.test.sh
#
# Unit test for scripts/lib/agent-preamble.sh. Exits non-zero on any failure.
# Run from anywhere:
#   bash scripts/lib/agent-preamble.test.sh

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${HERE}/../.." && pwd)"
PREAMBLE="${HERE}/agent-preamble.sh"
WORKFLOW="${ROOT}/.github/workflows/agent-loop.yml"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

GUARD="${WORK}/guard"
WS="${WORK}/ws"
mkdir -p "${GUARD}/.claude/rules" "${GUARD}/loop-ledgers" "${WS}"
: > "${GUARD}/.claude/rules/agent-autonomy.md"
: > "${GUARD}/loop-ledgers/README.md"

# A consumer with neither document is pointed at the runtime's copies.
OUT="$(bash "${PREAMBLE}" "${GUARD}" "${WS}")"
for want in "${GUARD}/scripts/lib/loop-ledger-append.sh .loop-ledger-entry.json" \
  "is ${GUARD}/.claude/rules/agent-autonomy.md" "is ${GUARD}/loop-ledgers/README.md"; do
  if grep -qF -- "${want}" <<< "${OUT}"; then ok; else bad "missing: ${want}"; fi
done

# One with its own copies is not.
mkdir -p "${WS}/.claude/rules" "${WS}/loop-ledgers"
: > "${WS}/.claude/rules/agent-autonomy.md"
: > "${WS}/loop-ledgers/README.md"
OUT="$(bash "${PREAMBLE}" "${GUARD}" "${WS}")"
if grep -qF 'agent-autonomy' <<< "${OUT}"; then bad "names the runtime's policy over the consumer's"; else ok; fi
if grep -qF 'loop-ledgers/' <<< "${OUT}"; then bad "names the runtime's schema over the consumer's"; else ok; fi
if grep -qF 'gh-api-read.sh' <<< "${OUT}"; then ok; else bad "helper list missing"; fi

# Every helper it names exists, is allowed by the shipped baseline at the
# path the workflow stages to, and the other way round.
GUARD_DIR="$(sed -n 's/^  GUARD_DIR: //p' "${WORKFLOW}")"
if [ -n "${GUARD_DIR}" ]; then ok; else bad "no workflow-level GUARD_DIR in ${WORKFLOW}"; fi
NAMED="$(sed -n 's/^- \(.*\.sh\)$/\1/p' <<< "${OUT}" | sort)"
ALLOWED="$(sed -n "s|^ *Bash(${GUARD_DIR}/scripts/lib/\(.*\):\*)\$|\1|p" "${WORKFLOW}" | sort)"
if [ -n "${NAMED}" ] && [ "${NAMED}" = "${ALLOWED}" ]; then ok; else bad "helpers named (${NAMED}) and allowed (${ALLOWED}) differ"; fi
while IFS= read -r h; do
  if [ -f "${HERE}/${h}" ]; then ok; else bad "names a helper that does not exist: ${h}"; fi
done <<< "${NAMED}"

# Every helper a shipped loop prompt tells the agent to run is one of them;
# otherwise that loop is denied in a repository that calls the runtime.
if [ -d "${ROOT}/.claude/loop-prompts" ]; then
  while IFS= read -r h; do
    if grep -qxF "${h}" <<< "${NAMED}"; then ok; else bad "a loop prompt uses scripts/lib/${h}, which is not a staged helper"; fi
  done < <(grep -ohE 'scripts/lib/[a-z0-9-]+\.sh' "${ROOT}"/.claude/loop-prompts/*.md | sed 's|.*/||' | sort -u)
fi

echo "agent-preamble: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
