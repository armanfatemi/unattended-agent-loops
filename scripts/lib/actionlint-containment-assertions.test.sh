#!/usr/bin/env bash
# scripts/lib/actionlint-containment-assertions.test.sh
#
# Unit test for scripts/lib/actionlint-containment-assertions.sh with fixture
# workflow files, plus a run against the real agent-loop.yml.
# Exits non-zero on any failure. Run from anywhere:
#   bash scripts/lib/actionlint-containment-assertions.test.sh

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${HERE}/../.." && pwd)"
CHECK="${HERE}/actionlint-containment-assertions.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

TODAY="2026-10-24"
FLAG="--dangerously-skip-""permissions"
MARKER="${WORK}/burn-in-until"

# wf <name> <egress-policy|NONE|NOSTEP> <agent-line>
wf() {
  local f="${WORK}/$1.yml"
  {
    echo 'name: Agent loop'
    echo 'on:'
    echo '  workflow_call:'
    echo 'jobs:'
    echo '  agent-loop:'
    echo '    runs-on: ubuntu-latest'
    echo '    steps:'
    if [ "$2" != "NOSTEP" ]; then
      echo '      # Egress restriction'
      echo '      - name: Harden runner'
      echo '        uses: step-security/harden-runner@dc2769abcc0fcfbadfc1df54081c1608579ef6b2 # v2.22.2'
      echo '        with:'
      if [ "$2" != "NONE" ]; then
        echo "          egress-policy: $2"
      fi
      echo '          allowed-endpoints: >'
      echo '            api.github.com:443'
    fi
    echo '      - name: Later step'
    echo '        with:'
    echo '          egress-policy: block'
    echo '        run: echo hi'
    echo '      - name: Run the loop agent'
    echo '        run: |'
    echo "          $3"
  } >"${f}"
  echo "${f}"
}

# expect <0|1> <description> <file> [marker-content|ABSENT]
expect() {
  local want="$1" desc="$2" file="$3" marker="${4:-ABSENT}" rc
  if [ "${marker}" = "ABSENT" ]; then rm -f "${MARKER}"; else printf '%s\n' "${marker}" >"${MARKER}"; fi
  set +e
  OUT="$(bash "${CHECK}" "${file}" "${MARKER}" "${TODAY}" 2>&1)"
  rc=$?
  set -e
  if [ "${want}" -eq 0 ] && [ "${rc}" -eq 0 ]; then ok
  elif [ "${want}" -ne 0 ] && [ "${rc}" -eq 1 ]; then ok
  else bad "${desc}: want ${want}, got rc=${rc}: ${OUT}"
  fi
}

GOOD_AGENT='claude -p "$P" --allowedTools "$A" --disallowedTools "$D"'

# ---- (5) egress policy -----------------------------------------------------
expect 0 "block, no marker" "$(wf block block "${GOOD_AGENT}")"
expect 0 "quoted block" "$(wf qblock '"block"' "${GOOD_AGENT}")"
expect 0 "audit, future marker" "$(wf audit audit "${GOOD_AGENT}")" "2099-12-31"
expect 0 "audit, marker == today" "$(wf audit-today audit "${GOOD_AGENT}")" "${TODAY}"
expect 1 "audit, expired marker" "$(wf audit-exp audit "${GOOD_AGENT}")" "2026-10-23"
expect 1 "audit, missing marker" "$(wf audit-none audit "${GOOD_AGENT}")" ABSENT
expect 1 "audit, malformed marker" "$(wf audit-bad audit "${GOOD_AGENT}")" "next friday"
expect 1 "audit, impossible month" "$(wf audit-m13 audit "${GOOD_AGENT}")" "2026-13-01"
expect 1 "no harden-runner step (later step's egress-policy: block must not count)" \
  "$(wf nostep NOSTEP "${GOOD_AGENT}")"
expect 1 "harden-runner without egress-policy" "$(wf nopolicy NONE "${GOOD_AGENT}")"
expect 1 "unknown egress-policy" "$(wf other allow "${GOOD_AGENT}")"

# ---- (4) allowlist + bypass flag ------------------------------------------
expect 1 "bypass flag re-added on a non-comment line" \
  "$(wf bypass block "claude -p \"\$P\" ${FLAG} --allowedTools \"\$A\"")"
F="$(wf bypass-comment block "${GOOD_AGENT}")"
printf '      # Never re-add %s here: the allowlist replaces it.\n          # %s\n' "${FLAG}" "${FLAG}" >>"${F}"
expect 0 "bypass flag only in comments" "${F}"
expect 1 "no --allowedTools" "$(wf noallow block 'claude -p "$P"')"
F="$(wf allow-comment block 'claude -p "$P"')"
printf '      # --allowedTools is documented here but not passed\n' >>"${F}"
expect 1 "--allowedTools only in a comment" "${F}"

# ---- usage / missing file -------------------------------------------------
set +e
bash "${CHECK}" "${WORK}/does-not-exist.yml" "${MARKER}" "${TODAY}" >/dev/null 2>&1
RC=$?
bash "${CHECK}" >/dev/null 2>&1
RC2=$?
set -e
if [ "${RC}" -eq 1 ]; then ok; else bad "missing workflow should fail (rc=${RC})"; fi
if [ "${RC2}" -eq 2 ]; then ok; else bad "no args should be usage error (rc=${RC2})"; fi

# ---- the real file, today -------------------------------------------------
REAL_WF="${REPO_ROOT}/.github/workflows/agent-loop.yml"
REAL_MARKER="${REPO_ROOT}/.github/unattended-egress-burn-in-until"
if [ -f "${REAL_WF}" ]; then
  if OUT="$(bash "${CHECK}" "${REAL_WF}" "${REAL_MARKER}" 2>&1)"; then ok; else bad "real agent-loop.yml: ${OUT}"; fi
fi

echo "actionlint-containment-assertions: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
