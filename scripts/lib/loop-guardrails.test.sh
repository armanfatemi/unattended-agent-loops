#!/usr/bin/env bash
# scripts/lib/loop-guardrails.test.sh
#
# Unit test for scripts/lib/loop-guardrails.sh with fixture repositories in a
# temp dir, plus a run against this repository's own workflows.
# Exits non-zero on any failure. Run from anywhere:
#   bash scripts/lib/loop-guardrails.test.sh

# shellcheck disable=SC2016 # fixtures and messages hold literal ${{ }} and backticks
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${HERE}/../.." && pwd)"
CHECK="${HERE}/loop-guardrails.sh"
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
LOCAL="./.github/workflows/agent-loop.yml"
REMOTE="armanfatemi/unattended-agent-loops/.github/workflows/agent-loop.yml"
WF=".github/workflows"

# Every case starts from an empty repository in ${REPO}.
REPO="${WORK}/repo"
fresh() {
  rm -rf "${REPO}"
  mkdir -p "${REPO}/${WF}"
  echo 'PROD_DEPLOY_TOKEN' >"${REPO}/.github/unattended-forbidden-names"
}

# caller <file> <uses-value> [extra-line...]: a clean, read-only caller, with
# the extra lines appended to its job.
caller() {
  local f="${REPO}/${WF}/$1" uses="$2"
  shift 2
  {
    echo 'on: workflow_dispatch'
    echo 'jobs:'
    echo '  loop:'
    echo "    uses: ${uses}"
    echo '    permissions:'
    echo '      contents: read'
    if [ $# -gt 0 ]; then printf '%s\n' "$@"; fi
  } >"${f}"
}

# run [args...]: run the check from the fixture repository.
run() {
  set +e
  OUT="$(cd "${REPO}" && bash "${CHECK}" "$@" 2>&1)"
  RC=$?
  set -e
}

# clean <description> [args...]: exit 0 and no error annotation.
clean() {
  local desc="$1"
  shift
  run "$@"
  if [ "${RC}" -eq 0 ] && ! grep -qF '::error' <<<"${OUT}"; then ok
  else bad "${desc}: want clean, got rc=${RC}: ${OUT}"
  fi
}

# violates <description> <file> <message-fragment> [args...]: exit 1 with
# EXACTLY one file annotation, on that file and with that message, so a case
# cannot pass because some other rule fired.
violates() {
  local desc="$1" file="$2" msg="$3" n
  shift 3
  run "$@"
  n="$(grep -c '^::error file=' <<<"${OUT}" || true)"
  if [ "${RC}" -eq 1 ] && [ "${n}" -eq 1 ] \
    && grep -F -- "::error file=${file}::" <<<"${OUT}" | grep -F -- "${msg}" >/dev/null; then ok
  else bad "${desc}: want one '${msg}' on ${file}, got rc=${RC}: ${OUT}"
  fi
}

# line_ok / line_bad: one extra line in an otherwise clean loop-x.yml.
line_ok() { fresh; caller loop-x.yml "${LOCAL}" "$2"; clean "$1"; }
line_bad() { fresh; caller loop-x.yml "${LOCAL}" "$3"; violates "$1" "${WF}/loop-x.yml" "$2"; }

# ---- which files are checked ----------------------------------------------
BAD_LINE='    environment: production'
ENV_MSG='Declares an `environment:` key'

fresh
clean "no loop workflows: nothing to check"
if grep -qF 'nothing to check' <<<"${OUT}"; then ok; else bad "no loop workflows: no message: ${OUT}"; fi

fresh
printf 'jobs:\n  deploy:\n%s\n' "${BAD_LINE}" >"${REPO}/${WF}/deploy.yml"
clean "an ordinary deploy workflow is not a loop"
printf '# uses: %s\n' "${LOCAL}" >>"${REPO}/${WF}/deploy.yml"
clean "a comment that mentions the runtime does not make a caller"

for NAME in loop-x.yml loop-x.yaml; do
  fresh
  printf 'permissions: {}\n%s\n' "${BAD_LINE}" >"${REPO}/${WF}/${NAME}"
  violates "${NAME} is checked by name alone" "${WF}/${NAME}" "${ENV_MSG}"
done

for NAME in nightly.yml nightly.yaml; do
  fresh
  caller "${NAME}" "${LOCAL}" "${BAD_LINE}"
  violates "${NAME} is checked because it calls the runtime" "${WF}/${NAME}" "${ENV_MSG}"
done

for USES in "    uses: \"${LOCAL}\"" "    uses: '${LOCAL}'" "    \"uses\": ${LOCAL}" "    'uses' : ${LOCAL}" \
  "  a: { uses: ${LOCAL} }" "  a: { \"uses\": \"${LOCAL}\" }" "    uses: ./.github/workflows/agent-loop.yaml"; do
  fresh
  printf 'permissions: {}\njobs:\n%s\n%s\n' "${USES}" "${BAD_LINE}" >"${REPO}/${WF}/nightly.yml"
  violates "caller spelled [${USES}]" "${WF}/nightly.yml" "${ENV_MSG}"
done

# A caller with many matching lines: an early-exiting filter could SIGPIPE
# the first grep and skip the file.
fresh
{
  echo 'permissions: {}'
  echo "${BAD_LINE}"
  I=0
  while [ "${I}" -lt 4000 ]; do echo "    uses: ${LOCAL}"; I=$((I + 1)); done
} >"${REPO}/${WF}/nightly.yml"
violates "caller with thousands of matching lines" "${WF}/nightly.yml" "${ENV_MSG}"

fresh
printf 'jobs:\n%s\n' "${BAD_LINE}" >"${REPO}/${WF}/agent-loop.yml"
violates "the vendored runtime is checked" "${WF}/agent-loop.yml" "${ENV_MSG}"

fresh
caller loop-x.yml "${LOCAL}"
clean "a clean caller"
if grep -qF '(1 file(s) checked)' <<<"${OUT}"; then ok; else bad "a file found twice is counted once: ${OUT}"; fi

# ---- 1. environment --------------------------------------------------------
for LINE in '    environment: production' '    environment:' '    "environment": production' \
  "    'environment' : production" '    - environment: production' \
  '  a: { environment: production }' '  a: { x: 1, "environment": production }'; do
  line_bad "environment [${LINE}]" "${ENV_MSG}" "${LINE}"
done
line_ok "environment in a comment" '    # environment: production'
line_ok "a longer key ending in environment" '      setup-environment: x'
line_ok "a key starting with environment" '      environment_name: x'

# ---- 2. secrets: inherit ---------------------------------------------------
INHERIT_MSG='Uses `secrets: inherit`'
for LINE in '    secrets: inherit' '    secrets: "inherit"' "    'secrets' : 'inherit'" \
  '  a: { secrets: inherit }' '  a: { "secrets": "inherit" }'; do
  line_bad "inherit [${LINE}]" "${INHERIT_MSG}" "${LINE}"
done
line_ok "inherit in a comment" '    # never secrets: inherit'
line_ok "explicit secrets" '    secrets: { ANTHROPIC_API_KEY: "${{ secrets.ANTHROPIC_API_KEY }}" }'

# ---- 3. forbidden names ----------------------------------------------------
NAME_MSG='Mentions a name listed in .github/unattended-forbidden-names'
for LINE in '      T: ${{ secrets.PROD_DEPLOY_TOKEN }}' '      T: ${{ secrets.prod_deploy_token }}' \
  "      T: \${{ secrets['PROD_DEPLOY_TOKEN'] }}" '    with: { t: "${{ secrets.PROD_DEPLOY_TOKEN }}" }' \
  '    # comments count too: PROD_DEPLOY_TOKEN'; do
  line_bad "forbidden name [${LINE}]" "${NAME_MSG}" "${LINE}"
done
line_ok "another secret name" '      T: ${{ secrets.STAGING_TOKEN }}'

fresh
caller loop-x.yml "${LOCAL}" '    # mentions COMMENTED_OUT and SPACED_NAME'
printf '# COMMENTED_OUT\n\n   \n' >"${REPO}/.github/unattended-forbidden-names"
clean "names file with only comments and blank lines"
if grep -qF '::warning file=.github/unattended-forbidden-names::' <<<"${OUT}"; then ok; else bad "an empty names file should warn: ${OUT}"; fi
printf '  SPACED_NAME  # why\r\n' >"${REPO}/.github/unattended-forbidden-names"
violates "a name with spaces, a trailing comment and a CR" "${WF}/loop-x.yml" "${NAME_MSG}"
rm "${REPO}/.github/unattended-forbidden-names"
clean "no names file at the default path"
if grep -qF '::warning file=.github/unattended-forbidden-names::' <<<"${OUT}"; then ok; else bad "a missing names file should warn: ${OUT}"; fi

# ---- 4. permissions --------------------------------------------------------
WRITE_MSG='Grants a write scope to the default token'
for LINE in '      actions: write' '      actions: write # why' '      actions: "write"' "      'actions' : 'write'" \
  '    permissions: write-all' '    permissions: { actions: write }' \
  '    permissions: { actions: write, contents: read }' '    permissions: { "actions": "write" }'; do
  line_bad "write scope [${LINE}]" "${WRITE_MSG}" "${LINE}"
done
line_ok "write scope in a comment" '      # actions: write'
line_ok "a value that only starts with write" '      mode: writeable'

PERM_MSG='Declares no `permissions` key'
fresh
printf 'jobs:\n  a:\n    uses: %s\n' "${LOCAL}" >"${REPO}/${WF}/nightly.yml"
violates "caller with no permissions key" "${WF}/nightly.yml" "${PERM_MSG}"
echo '    # permissions: read-all' >>"${REPO}/${WF}/nightly.yml"
violates "permissions only in a comment" "${WF}/nightly.yml" "${PERM_MSG}"
for LINE in 'permissions: {}' '"permissions": read-all' "    'permissions' : read-all" \
  "  b: { uses: ${LOCAL}, permissions: { contents: read } }"; do
  fresh
  printf 'jobs:\n  a:\n    uses: %s\n%s\n' "${LOCAL}" "${LINE}" >"${REPO}/${WF}/nightly.yml"
  clean "permissions spelled [${LINE}]"
done
fresh
printf 'on: workflow_call\n' >"${REPO}/${WF}/agent-loop.yml"
clean "the vendored runtime may omit permissions"
printf 'jobs:\n  a:\n    uses: %s@%s\n' "${REMOTE}" "${SHA}" >"${REPO}/${WF}/agent-loop.yml"
violates "a caller that is itself named agent-loop.yml may not" "${WF}/agent-loop.yml" "${PERM_MSG}"

# ---- 5. a remote runtime is pinned to a commit ------------------------------
PIN_MSG='Calls a remote agent-loop runtime that is not pinned'
for USES in "${REMOTE}@${SHA}" "${REMOTE}@${SHA} # v1.0.0" "\"${REMOTE}@${SHA}\"" "'${REMOTE}@${SHA}'" \
  "a-fork/renamed/.github/workflows/agent-loop.yml@${SHA}" "${LOCAL}" "\"${LOCAL}\"" "${LOCAL} # the agent-loop.yml runtime"; do
  fresh
  caller nightly.yml "${USES}"
  clean "pinned or local runtime [${USES}]"
done
for USES in "${REMOTE}@main" "${REMOTE}@v1" "${REMOTE}@v1.2.3 # ${SHA}" "${REMOTE}@${SHA%?}" "${REMOTE}@${SHA}0" \
  "${REMOTE}" "\"${REMOTE}@main\"" "'${REMOTE}@main'" "a-fork/renamed/.github/workflows/agent-loop.yaml@main" \
  "${REMOTE}@main # ${LOCAL}" "${REMOTE}@main # uses: ${REMOTE}@${SHA}" "!!str ${REMOTE}@main" "&rt \"${REMOTE}@main\""; do
  fresh
  caller nightly.yml "${USES}"
  violates "unpinned remote runtime [${USES}]" "${WF}/nightly.yml" "${PIN_MSG}"
done
for LINE in "  b: { uses: ${REMOTE}@main }" "  b: { \"uses\": \"${REMOTE}@main\", with: {} }" "    \"uses\": ${REMOTE}@main" \
  "  b: { c: { uses: ${REMOTE}@${SHA} }, d: { uses: ${REMOTE}@main } }"; do
  line_bad "unpinned remote runtime [${LINE}]" "${PIN_MSG}" "${LINE}"
done
line_ok "pinned, flow form" "  b: { uses: ${REMOTE}@${SHA}, with: {} }"
line_ok "pinned, flow form, tight braces" "  b: {uses: ${REMOTE}@${SHA}}"
line_ok "unpinned remote runtime in a comment" "    # uses: ${REMOTE}@main"

# A remote caller gets every other rule too.
fresh
caller nightly.yml "${REMOTE}@${SHA}" '    secrets: inherit'
violates "a remote caller is checked like a local one" "${WF}/nightly.yml" "${INHERIT_MSG}"

# ---- several violations are all reported ------------------------------------
fresh
caller loop-a.yml "${LOCAL}" '    environment: production' '    secrets: inherit'
caller loop-b.yml "${LOCAL}" '      actions: write'
run
if [ "${RC}" -eq 1 ] && grep -qF '::error::3 loop guardrail violation(s)' <<<"${OUT}"; then ok
else bad "three violations in two files: rc=${RC}: ${OUT}"; fi

# ---- arguments --------------------------------------------------------------
fresh
mkdir -p "${REPO}/ci/flows"
printf 'permissions: {}\n# OTHER_NAME\n' >"${REPO}/ci/flows/loop-x.yml"
echo 'OTHER_NAME' >"${REPO}/ci/names"
clean "the default directory does not reach another one"
violates "both paths given" "ci/flows/loop-x.yml" 'Mentions a name listed in ci/names' ci/flows ci/names
violates "leading ./ and trailing / are dropped from annotations" "ci/flows/loop-x.yml" 'Mentions a name listed in ci/names' ./ci/flows/ ci/names
printf 'on: workflow_call\n' >"${REPO}/ci/flows/agent-loop.yml"
echo 'NOTHING' >"${REPO}/ci/names"
clean "the runtime exemption follows the directory" ./ci/flows/ ci/names

run ci/nowhere
if [ "${RC}" -eq 1 ] && grep -qF '::error::' <<<"${OUT}"; then ok; else bad "missing workflows directory must fail: rc=${RC}: ${OUT}"; fi
run ci/flows ci/no-names
if [ "${RC}" -eq 1 ] && grep -qF '::error::' <<<"${OUT}"; then ok; else bad "a named but missing names file must fail: rc=${RC}: ${OUT}"; fi
run a b c
if [ "${RC}" -eq 2 ]; then ok; else bad "three arguments should be a usage error (rc=${RC})"; fi
if [ "$(id -u)" -ne 0 ]; then
  fresh
  caller loop-x.yml "${LOCAL}"
  chmod 000 "${REPO}/${WF}/loop-x.yml"
  run
  if [ "${RC}" -eq 1 ] && grep -qF 'cannot be read' <<<"${OUT}"; then ok; else bad "an unreadable workflow must fail: rc=${RC}: ${OUT}"; fi
  chmod 600 "${REPO}/${WF}/loop-x.yml"
fi

# ---- the real repository -----------------------------------------------------
set +e
OUT="$(cd "${REPO_ROOT}" && bash "${CHECK}" 2>&1)"
RC=$?
set -e
if [ "${RC}" -eq 0 ] && grep -qF "checking ${WF}/agent-loop.yml" <<<"${OUT}" \
  && grep -qF "checking ${WF}/loop-smoke.yml" <<<"${OUT}"; then ok
else bad "this repository: rc=${RC}: ${OUT}"; fi

echo "loop-guardrails: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
