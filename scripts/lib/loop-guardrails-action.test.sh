#!/usr/bin/env bash
# scripts/lib/loop-guardrails-action.test.sh
#
# Unit test for scripts/lib/loop-guardrails-action.sh, the entry point of the
# root action.yml: which checks run, and that a failure in any one of them
# fails the action. The rules themselves are tested next to their scripts.
# Exits non-zero on any failure. Run from anywhere:
#   bash scripts/lib/loop-guardrails-action.test.sh

# shellcheck disable=SC2016 # fixtures and messages hold literal ${{ }} and backticks
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${HERE}/../.." && pwd)"
ENTRY="${HERE}/loop-guardrails-action.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

SHA="3d3c42e5aac5ba805825da76410c181273ba90b1"
REMOTE="armanfatemi/unattended-agent-loops/.github/workflows/agent-loop.yml"
REPO="${WORK}/repo"
WF="${REPO}/.github/workflows"
# A consumer repository: one remote caller, no vendored runtime, no
# scripts/ directory of its own.
fresh() {
  rm -rf "${REPO}"
  mkdir -p "${WF}"
  echo 'PROD_DEPLOY_TOKEN' >"${REPO}/.github/unattended-forbidden-names"
  printf 'permissions: {}\njobs:\n  a:\n    uses: %s@%s\n' "${REMOTE}" "${SHA}" >"${WF}/loop-x.yml"
}

# expect <0|1> <description> <fragment> [VAR=value...]
expect() {
  local want="$1" desc="$2" fragment="$3" rc
  shift 3
  set +e
  OUT="$(cd "${REPO}" && env -u WORKFLOWS_PATH -u FORBIDDEN_NAMES_PATH -u CHECK_PINS "$@" bash "${ENTRY}" 2>&1)"
  rc=$?
  set -e
  if [ "${rc}" -eq "${want}" ] && grep -qF -- "${fragment}" <<<"${OUT}"; then ok
  else bad "${desc}: want rc=${want} and '${fragment}', got rc=${rc}: ${OUT}"
  fi
}

fresh
expect 0 "clean consumer repository" 'Every action is SHA-pinned' A=1
expect 0 "containment is skipped without a vendored runtime" 'No vendored agent-loop.yml' A=1
expect 0 "empty inputs mean the defaults" 'Loop guardrails clean (1 file(s) checked)' WORKFLOWS_PATH= FORBIDDEN_NAMES_PATH= CHECK_PINS=

echo '    secrets: inherit' >>"${WF}/loop-x.yml"
expect 1 "a guardrail violation fails the action" 'Uses `secrets: inherit`' A=1
expect 1 "later checks still run after a failure" 'Every action is SHA-pinned' A=1

fresh
echo '      - uses: x/y@v1' >"${WF}/ci.yml"
expect 1 "an unpinned action fails the action" 'Action is not pinned' A=1
expect 1 "CHECK_PINS=true" 'Action is not pinned' CHECK_PINS=true
expect 0 "CHECK_PINS=false" 'Pin check skipped' CHECK_PINS=false
expect 1 "any other CHECK_PINS value is refused, not read as false" 'must be `true` or `false`' CHECK_PINS=no

fresh
mkdir -p "${REPO}/.github/actions/a"
echo '    - uses: x/y@v1' >"${REPO}/.github/actions/a/action.yml"
expect 1 "local actions are pin-checked" 'file=.github/actions/a/action.yml,line=1' A=1

fresh
echo 'on: workflow_call' >"${WF}/agent-loop.yml"
expect 1 "a vendored runtime gets the containment assertions" 'no `step-security/harden-runner` step' A=1
cp "${REPO_ROOT}/.github/workflows/agent-loop.yml" "${WF}/agent-loop.yml"
expect 0 "this repository's runtime, vendored" 'harden-runner egress restricted' A=1
sed 's/egress-policy: block/egress-policy: audit/' "${REPO_ROOT}/.github/workflows/agent-loop.yml" >"${WF}/agent-loop.yml"
expect 1 "audit mode without a burn-in marker" 'burn-in marker .github/unattended-egress-burn-in-until does not exist' A=1
echo '2999-12-31' >"${REPO}/.github/unattended-egress-burn-in-until"
expect 0 "audit mode with a burn-in marker" 'accepted until 2999-12-31' A=1

fresh
mkdir -p "${REPO}/ci/flows"
printf 'permissions: {}\n# OTHER_NAME\n' >"${REPO}/ci/flows/loop-y.yml"
echo 'OTHER_NAME' >"${REPO}/ci/names"
expect 1 "both paths reach the check" '::error file=ci/flows/loop-y.yml::Mentions a name listed in ci/names' \
  WORKFLOWS_PATH=ci/flows FORBIDDEN_NAMES_PATH=ci/names
echo '      - uses: x/y@v1' >"${REPO}/ci/flows/other.yml"
expect 1 "the pin check follows the workflows path" 'file=ci/flows/other.yml,line=1' WORKFLOWS_PATH=ci/flows

rm -rf "${REPO}/.github"
expect 1 "nothing checked out" '.github/workflows is not a directory' A=1

# ---- action.yml ------------------------------------------------------------------
ACTION="${REPO_ROOT}/action.yml"
if grep -E '^[[:space:]]*run:' "${ACTION}" | grep -F '${{' >/dev/null; then
  bad "action.yml interpolates an expression into run:"
else ok; fi
for WIRE in 'WORKFLOWS_PATH: ${{ inputs.workflows-path }}' \
  'FORBIDDEN_NAMES_PATH: ${{ inputs.forbidden-names-path }}' 'CHECK_PINS: ${{ inputs.check-pins }}'; do
  if grep -qF -- "${WIRE}" "${ACTION}"; then ok; else bad "action.yml does not pass ${WIRE}"; fi
done

echo "loop-guardrails-action: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
