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

# ---- (4) permission-mode and other skip-permissions flags -----------------
PERM_MODE="--permission""-mode"
ALLOW_SKIP="--allow-dangerously-skip-""permissions"
expect 1 "permission-mode flag on the agent line" \
  "$(wf permmode block "${GOOD_AGENT} ${PERM_MODE} acceptEdits")"
F="$(wf permmode-comment block "${GOOD_AGENT}")"
printf '          # never pass %s here\n' "${PERM_MODE}" >>"${F}"
expect 0 "permission-mode flag only in a comment" "${F}"
expect 1 "allow-...-skip-permissions flag on the agent line" \
  "$(wf allowskip block "${GOOD_AGENT} ${ALLOW_SKIP}")"
# The bypass mode set through a settings JSON, with no flag the two greps
# above would see.
BYPASS_MODE="bypass""Permissions"
expect 1 "bypass mode in an inline --settings JSON" \
  "$(wf settings-json block "${GOOD_AGENT} --settings '{\"permissions\":{\"defaultMode\":\"${BYPASS_MODE}\"}}'")"
F="$(wf settings-overlay block "${GOOD_AGENT}")"
printf '          echo %s > "${GUARD_SETTINGS}"\n' "'{\"permissions\":{\"defaultMode\":\"${BYPASS_MODE}\"}}'" >>"${F}"
expect 1 "bypass mode in a settings overlay written by a later line" "${F}"
F="$(wf bypass-mode-comment block "${GOOD_AGENT}")"
printf '          # never set defaultMode to %s\n' "${BYPASS_MODE}" >>"${F}"
expect 0 "bypass mode named only in a comment" "${F}"

# ---- (5) a harden-runner step must not be disabled ------------------------
# hr <name> <step-lines...>: a workflow whose first step is the given lines,
# followed by a later step and the agent step.
hr() {
  local f="${WORK}/$1.yml"
  shift
  {
    echo 'name: Agent loop'
    echo 'on:'
    echo '  workflow_call:'
    echo 'jobs:'
    echo '  agent-loop:'
    echo '    runs-on: ubuntu-latest'
    echo '    steps:'
    printf '%s\n' "$@"
    echo '      - name: Run the loop agent'
    echo '        run: |'
    echo "          ${GOOD_AGENT}"
  } >"${f}"
  echo "${f}"
}
HR_USES='        uses: step-security/harden-runner@dc2769abcc0fcfbadfc1df54081c1608579ef6b2 # v2.22.2'
HR_WITH=('        with:' '          egress-policy: block')
expect 0 "plain harden-runner step (hr fixture baseline)" \
  "$(hr hr-plain '      - name: Harden runner' "${HR_USES}" "${HR_WITH[@]}")"
expect 1 "if: \${{ false }} after uses:" \
  "$(hr hr-if-after '      - name: Harden runner' "${HR_USES}" "        if: \${{ false }}" "${HR_WITH[@]}")"
expect 1 "if: false between - name: and uses:" \
  "$(hr hr-if-before '      - name: Harden runner' '        if: false' "${HR_USES}" "${HR_WITH[@]}")"
expect 1 "- if: false on the dash line, uses: below" \
  "$(hr hr-if-dash '      - if: false' "${HR_USES}" "${HR_WITH[@]}")"
expect 1 "quoted \"if\": false" \
  "$(hr hr-if-quoted '      - name: Harden runner' "${HR_USES}" '        "if" : false' "${HR_WITH[@]}")"
expect 1 "continue-on-error: true" \
  "$(hr hr-coe '      - name: Harden runner' "${HR_USES}" '        continue-on-error: true' "${HR_WITH[@]}")"
expect 1 "flow-form step with if" \
  "$(hr hr-flow "      - { uses: 'step-security/harden-runner@dc2769abcc0fcfbadfc1df54081c1608579ef6b2', if: false, with: { egress-policy: block } }")"
expect 0 "if: only on a later step" \
  "$(hr hr-if-later '      - name: Harden runner' "${HR_USES}" "${HR_WITH[@]}" \
    '      - name: Later step' '        if: false' '        run: echo hi')"
expect 0 "if: only on an earlier step" \
  "$(hr hr-if-earlier '      - name: Earlier step' '        if: false' '        run: echo hi' \
    '      - name: Harden runner' "${HR_USES}" "${HR_WITH[@]}")"
expect 0 "if: only in a comment inside the step" \
  "$(hr hr-if-comment '      - name: Harden runner' '        # if: false would disable this' "${HR_USES}" "${HR_WITH[@]}")"

# ---- (5) only the validated endpoint list may be an expression -------------
ENDPOINTS=('        with:' '          egress-policy: block' '          allowed-endpoints: >' '            api.github.com:443')
expect 0 "the preflight output in allowed-endpoints" \
  "$(hr hr-ep-ok '      - name: Harden runner' "${HR_USES}" "${ENDPOINTS[@]}" "            \${{ needs.preflight.outputs.extra_allowed_endpoints }}")"
expect 1 "the raw input in allowed-endpoints" \
  "$(hr hr-ep-raw '      - name: Harden runner' "${HR_USES}" "${ENDPOINTS[@]}" "            \${{ inputs.extra_allowed_endpoints }}")"
expect 1 "the raw input beside the preflight output on one line" \
  "$(hr hr-ep-both '      - name: Harden runner' "${HR_USES}" "${ENDPOINTS[@]}" \
    "            \${{ needs.preflight.outputs.extra_allowed_endpoints }} \${{inputs.extra_allowed_endpoints}}")"
expect 1 "a fallback to the raw input inside the expression" \
  "$(hr hr-ep-or '      - name: Harden runner' "${HR_USES}" "${ENDPOINTS[@]}" \
    "            \${{ needs.preflight.outputs.extra_allowed_endpoints || inputs.extra_allowed_endpoints }}")"
expect 1 "egress-policy from an input" \
  "$(hr hr-policy-input '      - name: Harden runner' "${HR_USES}" '        with:' "          egress-policy: \${{ inputs.egress_policy }}")"
expect 0 "an expression only in a later step" \
  "$(hr hr-ep-later '      - name: Harden runner' "${HR_USES}" "${ENDPOINTS[@]}" '      - name: Later' "        run: echo \${{ inputs.x }}")"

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

  # The runtime default for "Setup environment" is the setup action's own
  # Node step written out a second time. Same pin, same version.
  ACTION="${REPO_ROOT}/.github/actions/setup-environment/action.yml"
  if [ -f "${ACTION}" ]; then
    NODE_RE='s/^ *uses: \(actions\/setup-node@[0-9a-f]\{40\}\).*/\1/p'
    WF_PIN="$(sed -n "${NODE_RE}" "${REAL_WF}")"
    if [ -n "${WF_PIN}" ] && [ "${WF_PIN}" = "$(sed -n "${NODE_RE}" "${ACTION}")" ]; then ok; else bad "the setup-node pin differs between agent-loop.yml and the setup action"; fi
    WF_NODE="$(sed -n 's/^ *node-version: "\([0-9.]*\)"$/\1/p' "${REAL_WF}")"
    if [ -n "${WF_NODE}" ] && [ "${WF_NODE}" = "$(sed -n 's/^ *default: "\([0-9.]*\)"$/\1/p' "${ACTION}")" ]; then ok; else bad "the Node version differs between agent-loop.yml and the setup action"; fi
  fi

  # Two broken copies of the real file. Each must differ from the original
  # (so the case cannot pass vacuously) and must fail.
  # (a) `if: ${{ false }}` inserted into the harden-runner step, after `uses:`.
  awk '{ print } /^[ ]*uses:[ ]*step-security\/harden-runner@/ { match($0, /^[ ]*/); print substr($0, 1, RLENGTH) "if: ${{ false }}" }' \
    "${REAL_WF}" >"${WORK}/real-hr-if.yml"
  # (b) a permission-mode flag added to the `claude -p` invocation.
  sed "s/\\(claude -p \"\${PROMPT}\"\\)/\\1 ${PERM_MODE} bypassPermissions/" \
    "${REAL_WF}" >"${WORK}/real-permmode.yml"
  for COPY in real-hr-if real-permmode; do
    if cmp -s "${REAL_WF}" "${WORK}/${COPY}.yml"; then
      bad "${COPY}: the broken copy is identical to the real file (the edit did not apply)"
      continue
    fi
    ok
    set +e
    OUT="$(bash "${CHECK}" "${WORK}/${COPY}.yml" "${REAL_MARKER}" 2>&1)"
    RC=$?
    set -e
    if [ "${RC}" -eq 1 ]; then ok; else bad "${COPY}: want rc=1, got rc=${RC}: ${OUT}"; fi
  done
fi

echo "actionlint-containment-assertions: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
