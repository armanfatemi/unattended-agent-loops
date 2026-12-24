#!/usr/bin/env bash
# scripts/lib/doctor.test.sh
#
# Unit test for scripts/doctor.sh against a stub `gh` that serves canned
# responses from a directory and refuses anything that is not a plain GET.
# No network. Exits non-zero on any failure. Run from anywhere:
#   bash scripts/lib/doctor.test.sh

set -euo pipefail
set +x

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOCTOR="${HERE}/../doctor.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

export FIX="${WORK}/fixtures"
export CALLS="${WORK}/calls"
export WRITES="${WORK}/writes"
OUT="${WORK}/out"
ERR="${WORK}/err"
STUB="${WORK}/bin"
mkdir -p "${STUB}"
: > "${CALLS}"
: > "${WRITES}"

# The stub answers `gh api --method GET --paginate <endpoint>` and nothing
# else. An endpoint maps to a fixture name: the part after repos/<owner>/<repo>,
# without its query, with `/` turned into `_` (`repo` for the repository
# itself). `<name>.err` makes the call fail with that message.
cat > "${STUB}/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${CALLS}"
if [ "$#" -ne 5 ] || [ "$1 $2 $3 $4" != "api --method GET --paginate" ]; then
  printf '%s\n' "$*" >> "${WRITES}"
  echo "gh: stub refuses this call" >&2
  exit 1
fi
EP="${5%%\?*}"
NAME="$(printf '%s' "${EP}" | sed -E 's#^repos/[^/]+/[^/]+/?##; s#/#_#g')"
NAME="${NAME:-repo}"
if [ -f "${FIX}/${NAME}.err" ]; then
  cat "${FIX}/${NAME}.err" >&2
  exit 1
fi
if [ -f "${FIX}/${NAME}" ]; then
  cat "${FIX}/${NAME}"
  exit 0
fi
echo "gh: Not Found (HTTP 404)" >&2
exit 1
STUBEOF
chmod +x "${STUB}/gh"

# --- fixtures: a repository that is set up correctly ------------------------
WF_SHA=1111111111111111111111111111111111111111
GUARD_SHA=2222222222222222222222222222222222222222
OTHER_SHA=3333333333333333333333333333333333333333

put() { cat > "${FIX}/$1"; }
# blob <sha> < content: stored the way the API returns it, base64 with
# newlines inside the string.
blob() {
  jq -Rs '{encoding: "base64", content: (@base64 | .[0:20] + "\n" + .[20:])}' > "${FIX}/git_blobs_$1"
}
# edit <fixture> <jq program>
edit() {
  jq "$2" "${FIX}/$1" > "${WORK}/edit"
  cp "${WORK}/edit" "${FIX}/$1"
}
deny() { echo "gh: Must have admin rights to Repository. (HTTP 403)" > "${FIX}/$1.err"; }

reset() {
  rm -rf "${FIX:?}"
  mkdir -p "${FIX}"
  put repo <<< '{"default_branch":"main","private":false,"owner":{"type":"User"}}'
  put actions_secrets <<< '{"total_count":3,"secrets":[{"name":"ANTHROPIC_API_KEY"},{"name":"UNATTENDED_AGENT_APP_ID"},{"name":"UNATTENDED_AGENT_PRIVATE_KEY"}]}'
  put actions_variables <<< '{"total_count":1,"variables":[{"name":"UNATTENDED_AGENT_BOT_LOGIN","value":"my-agent[bot]"}]}'
  put labels <<< '[{"name":"unattended"},{"name":"unattended-violation"},{"name":"smoke"}]'
  put actions_permissions_workflow <<< '{"default_workflow_permissions":"read","can_approve_pull_request_reviews":false}'
  put rules_branches_main <<'J'
[{"type":"non_fast_forward","ruleset_id":7},
 {"type":"pull_request","ruleset_id":7,"parameters":{"required_approving_review_count":1,"dismiss_stale_reviews_on_push":true,"require_last_push_approval":true}},
 {"type":"required_status_checks","ruleset_id":7,"parameters":{"required_status_checks":[{"context":"Script tests"},{"context":"Workflow validation"},{"context":"Unattended Path Guard"}]}}]
J
  put rulesets_7 <<< '{"id":7,"name":"main rules","bypass_actors":[]}'
  put git_trees_HEAD <<J
{"truncated":false,"tree":[
 {"path":".claude/loop-prompts/smoke.md","type":"blob","sha":"${OTHER_SHA}"},
 {"path":".github/workflows","type":"tree","sha":"${OTHER_SHA}"},
 {"path":".github/workflows/agent-loop.yml","type":"blob","sha":"${OTHER_SHA}"},
 {"path":".github/workflows/loop-smoke.yml","type":"blob","sha":"${WF_SHA}"},
 {"path":"scripts/lib/unattended-path-guard.sh","type":"blob","sha":"${GUARD_SHA}"}]}
J
  blob "${WF_SHA}" <<'Y'
jobs:
  smoke:
    uses: ./.github/workflows/agent-loop.yml
    with:
      # loop_name: not-this-one
      loop_name: smoke
      prompt_path: .claude/loop-prompts/smoke.md
Y
  blob "${GUARD_SHA}" <<'S'
#!/usr/bin/env bash
DEFAULT_BOT_LOGIN=""
S
  blob "${OTHER_SHA}" <<< 'on: { workflow_call: {} }'
}

RC=0
LAST=""
doctor() {
  RC=0
  LAST=""
  PATH="${STUB}:${PATH}" bash "${DOCTOR}" "$@" > "${OUT}" 2> "${ERR}" || RC=$?
}
# Several assertions often look at one report. The doctor runs again only when
# a fixture changed since the last run.
check() {
  local state
  state="$(cd "${FIX}" && cksum -- *)"
  [ "${state}" != "${LAST}" ] || return 0
  doctor --repo octo-org/octo.repo --json
  LAST="${state}"
}
# want <label> <expected exit code> <check id> <status> [text in the message]
want() {
  local got
  check
  got="$(jq -r --arg id "$3" '.checks[] | select(.id == $id) | .status' "${OUT}" 2> /dev/null || true)"
  if [ "${got}" != "$4" ]; then
    bad "$1: $3 want $4, got '${got}' ($(head -n 1 "${ERR}"))"
  elif [ "${RC}" -ne "$2" ]; then
    bad "$1: want exit $2, got ${RC}"
  elif [ -n "${5:-}" ] && ! jq -e --arg id "$3" --arg t "$5" \
    '.checks[] | select(.id == $id) | .message | contains($t)' "${OUT}" > /dev/null; then
    bad "$1: the message of $3 does not contain '$5': $(jq -r --arg id "$3" '.checks[] | select(.id == $id) | .message' "${OUT}")"
  else
    ok
  fi
}

# --- 1. a good repository passes everything ---------------------------------
reset
check
if [ "${RC}" -eq 0 ] && [ "$(jq -r '[.checks[] | select(.status != "PASS") | .id] | join(",")' "${OUT}")" = "push-ruleset" ]; then
  ok
else
  bad "good repository: exit ${RC}, not PASS: $(jq -c '[.checks[] | select(.status != "PASS")]' "${OUT}")"
fi
want "public repository" 0 push-ruleset INFO
if jq -e '.repository == "octo-org/octo.repo" and .default_branch == "main" and .summary.FAIL == 0
          and .summary.PASS == ([.checks[] | select(.status == "PASS")] | length)
          and (.checks | all(.step | test("^docs/setup.md, step [0-9]$")))' "${OUT}" > /dev/null; then
  ok
else
  bad "JSON shape: $(cat "${OUT}")"
fi

# --- 2. secrets -------------------------------------------------------------
reset
edit actions_secrets '.secrets |= map(select(.name != "ANTHROPIC_API_KEY"))'
want "missing secret" 1 secret:ANTHROPIC_API_KEY FAIL
want "the other secret" 1 secret:UNATTENDED_AGENT_APP_ID PASS
edit repo '.owner.type = "Organization"'
want "organization secrets unreadable" 0 secret:ANTHROPIC_API_KEY UNKNOWN
put actions_organization-secrets <<< '{"secrets":[{"name":"ANTHROPIC_API_KEY"}]}'
want "secret shared by the organization" 0 secret:ANTHROPIC_API_KEY PASS organization
put actions_organization-secrets <<< '{"secrets":[]}'
want "secret in neither store" 1 secret:ANTHROPIC_API_KEY FAIL
reset
deny actions_secrets
want "secrets unreadable" 0 secret:ANTHROPIC_API_KEY UNKNOWN 403
reset
printf '' | put actions_secrets
want "empty secrets response" 0 secret:ANTHROPIC_API_KEY UNKNOWN
put actions_secrets <<< '{"unexpected":true}'
want "odd secrets response" 0 secret:ANTHROPIC_API_KEY UNKNOWN
# Two pages arrive as two JSON documents.
put actions_secrets <<< '{"secrets":[{"name":"ANTHROPIC_API_KEY"}]}{"secrets":[{"name":"UNATTENDED_AGENT_APP_ID"},{"name":"UNATTENDED_AGENT_PRIVATE_KEY"}]}'
want "second page" 0 secret:UNATTENDED_AGENT_PRIVATE_KEY PASS

# --- 3. labels --------------------------------------------------------------
reset
put labels <<< '[{"name":"unattended"}]'
want "present label" 1 label:unattended PASS
want "missing label" 1 label:unattended-violation FAIL
want "missing loop label" 1 label:smoke FAIL
if jq -e '.checks[] | select(.id == "label:smoke") | .fix | contains("gh label create \"smoke\" --repo octo-org/octo.repo")' "${OUT}" > /dev/null; then ok; else bad "label fix"; fi
reset
deny labels
want "labels unreadable" 0 label:unattended UNKNOWN
want "labels unreadable, loop label" 0 label:smoke UNKNOWN

# --- 4. bot login -----------------------------------------------------------
reset
want "login from the variable" 0 bot-login PASS 'my-agent[bot]'
edit actions_variables '.variables[0].value = "my-agent"'
want "login without [bot]" 1 bot-login FAIL
edit actions_variables '.variables[0].value = "My-Agent[bot]"'
want "login in upper case" 1 bot-login FAIL
edit actions_variables '.variables[0].value = "my-agent[bot]\n"'
want "login with a trailing newline" 1 bot-login FAIL
edit actions_variables '.variables = []'
want "no login anywhere" 1 bot-login FAIL
blob "${GUARD_SHA}" <<< 'DEFAULT_BOT_LOGIN="committed-agent[bot]"  # ours'
want "login from the script" 0 bot-login PASS 'committed-agent[bot]'
blob "${GUARD_SHA}" <<< 'DEFAULT_BOT_LOGIN="nonsense"'
want "malformed login in the script" 1 bot-login FAIL
rm "${FIX}/git_blobs_${GUARD_SHA}"
want "script unreadable" 0 bot-login UNKNOWN
reset
blob "${GUARD_SHA}" <<< 'DEFAULT_BOT_LOGIN="committed-agent[bot]"'
deny actions_variables
want "variables unreadable" 0 bot-login UNKNOWN
reset
edit actions_variables '.variables = []'
edit repo '.owner.type = "Organization"'
want "organization variables unreadable" 0 bot-login UNKNOWN
put actions_organization-variables <<< '{"variables":[{"name":"UNATTENDED_AGENT_BOT_LOGIN","value":"org-agent[bot]"}]}'
want "login from an organization variable" 0 bot-login PASS 'org-agent[bot]'
reset
edit actions_variables '.variables = []'
deny git_trees_HEAD
want "file list unreadable" 0 bot-login UNKNOWN
reset
edit actions_variables '.variables = []'
edit git_trees_HEAD '.tree |= map(select(.path | startswith("scripts/") | not))'
want "no guard script and no variable" 1 bot-login FAIL
edit git_trees_HEAD '.truncated = true'
want "guard script not in a truncated file list" 0 bot-login UNKNOWN

# --- 5. rulesets ------------------------------------------------------------
reset
put rules_branches_main <<< '[]'
for ID in pull-request stale-approvals last-push force-push "check:Script tests" "check:Workflow validation" "check:Unattended Path Guard"; do
  want "no rulesets" 1 "ruleset:${ID}" FAIL
done
want "no rulesets, nothing to bypass" 1 ruleset:bypass INFO
reset
edit rules_branches_main 'map(if .type == "pull_request" then .parameters.required_approving_review_count = 0 else . end)'
want "no approval required" 1 ruleset:pull-request FAIL
reset
edit rules_branches_main 'map(if .type == "pull_request" then .parameters.dismiss_stale_reviews_on_push = false else . end)'
want "stale approvals kept" 1 ruleset:stale-approvals FAIL
want "stale approvals kept, the rest" 1 ruleset:pull-request PASS
reset
edit rules_branches_main 'map(if .type == "pull_request" then .parameters.require_last_push_approval = false else . end)'
want "no last-push approval" 1 ruleset:last-push FAIL
reset
edit rules_branches_main 'map(select(.type != "non_fast_forward"))'
want "force push allowed" 1 ruleset:force-push FAIL
reset
edit rules_branches_main 'map(if .type == "required_status_checks" then .parameters.required_status_checks |= .[0:2] else . end)'
want "a check is not required" 1 "ruleset:check:Unattended Path Guard" FAIL
want "a check is required" 1 "ruleset:check:Script tests" PASS
# Two rulesets, each with half of the settings, add up.
reset
put rules_branches_main <<'J'
[{"type":"non_fast_forward","ruleset_id":7},
 {"type":"pull_request","ruleset_id":7,"parameters":{"required_approving_review_count":0,"dismiss_stale_reviews_on_push":true,"require_last_push_approval":false}},
 {"type":"required_status_checks","ruleset_id":7,"parameters":{"required_status_checks":[{"context":"Script tests"}]}},
 {"type":"pull_request","ruleset_id":8,"parameters":{"required_approving_review_count":2,"dismiss_stale_reviews_on_push":false,"require_last_push_approval":true}},
 {"type":"required_status_checks","ruleset_id":8,"parameters":{"required_status_checks":[{"context":"Workflow validation"},{"context":"Unattended Path Guard"}]}}]
J
put rulesets_8 <<< '{"id":8,"name":"second","bypass_actors":[{"actor_id":99,"actor_type":"Integration","bypass_mode":"pull_request"}]}'
for ID in pull-request stale-approvals last-push force-push "check:Script tests" "check:Workflow validation" "check:Unattended Path Guard" bypass:7; do
  want "combined rulesets" 1 "ruleset:${ID}" PASS
done
want "an App bypasses the second ruleset" 1 ruleset:bypass:8 FAIL 99
reset
deny rules_branches_main
for ID in pull-request stale-approvals last-push force-push "check:Script tests" bypass; do
  want "rules unreadable" 0 "ruleset:${ID}" UNKNOWN
done
reset
edit rulesets_7 '.bypass_actors = [{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"always"}]'
want "admins may bypass" 0 ruleset:bypass:7 WARN "repository admins"
edit rulesets_7 '.bypass_actors += [{"actor_id":99,"actor_type":"Integration","bypass_mode":"always"}]'
want "an App may bypass" 1 ruleset:bypass:7 FAIL
edit rulesets_7 'del(.bypass_actors)'
want "bypass list withheld" 0 ruleset:bypass:7 UNKNOWN
edit rulesets_7 '.bypass_actors = null'
want "bypass list null" 0 ruleset:bypass:7 UNKNOWN
deny rulesets_7
want "ruleset unreadable" 0 ruleset:bypass:7 UNKNOWN
# A default branch with a slash is percent-encoded.
reset
edit repo '.default_branch = "release/1.x"'
mv "${FIX}/rules_branches_main" "${FIX}/rules_branches_release%2F1.x"
want "branch name with a slash" 0 ruleset:pull-request PASS

# --- 6. default token -------------------------------------------------------
reset
edit actions_permissions_workflow '.default_workflow_permissions = "write"'
want "write default token" 1 token:default FAIL
reset
edit actions_permissions_workflow '.can_approve_pull_request_reviews = true'
want "Actions may approve" 1 token:approve FAIL
reset
put actions_permissions_workflow <<< '{}'
want "odd token response" 0 token:default UNKNOWN
want "odd token response" 0 token:approve UNKNOWN
deny actions_permissions_workflow
want "token setting unreadable" 0 token:default UNKNOWN
want "token setting unreadable" 0 token:approve UNKNOWN

# --- 7. egress and push rulesets --------------------------------------------
reset
want "public egress" 0 egress PASS
edit repo '.private = true'
want "private egress" 0 egress WARN StepSecurity
want "private push ruleset" 0 push-ruleset INFO "not checked"
edit repo 'del(.private)'
want "visibility missing" 0 egress UNKNOWN
want "visibility missing" 0 push-ruleset UNKNOWN

# --- 8. prompts and loop workflows ------------------------------------------
reset
want "prompt exists" 0 prompt:loop-smoke.yml PASS
edit git_trees_HEAD '.tree |= map(select(.path | startswith(".claude/") | not))'
want "prompt missing" 1 prompt:loop-smoke.yml FAIL .claude/loop-prompts/smoke.md
edit git_trees_HEAD '.truncated = true'
want "prompt not in a truncated file list" 0 prompt:loop-smoke.yml UNKNOWN
reset
deny git_trees_HEAD
want "file list unreadable" 0 loops UNKNOWN
reset
rm "${FIX}/git_blobs_${WF_SHA}"
want "loop workflow unreadable" 0 loop:loop-smoke.yml UNKNOWN
reset
edit git_trees_HEAD '.tree |= map(select(.path | endswith("loop-smoke.yml") | not))'
want "no loop workflow" 0 loops WARN
reset
blob "${WF_SHA}" <<< 'on: push'
want "loop file that names no loop" 0 loop:loop-smoke.yml UNKNOWN
# shellcheck disable=SC2016 # a literal Actions expression
blob "${WF_SHA}" <<< '      loop_name: ${{ inputs.x }}
      prompt_path: ${{ inputs.y }}'
want "loop name is an expression" 0 loop:loop-smoke.yml UNKNOWN
want "prompt path is an expression" 0 prompt:loop-smoke.yml UNKNOWN
# Quoted values, trailing comments, CRLF, and a caller found by its `uses:`
# line instead of its name (here the remote form).
reset
edit git_trees_HEAD '.tree |= map(if .path | endswith("loop-smoke.yml") then .path = ".github/workflows/nightly.yaml" else . end)'
printf '    uses: "octo/x/.github/workflows/agent-loop.yml@abc" # v1\r\n      loop_name: "smoke" # name\r\n      "prompt_path": ./.claude/loop-prompts/smoke.md # path\r\n' | blob "${WF_SHA}"
want "caller found by uses" 0 prompt:nightly.yaml PASS
want "quoted loop name" 0 label:smoke PASS
# A loop name is pasted into a suggested command, so an odd one is refused.
reset
blob "${WF_SHA}" <<'Y'
      loop_name: 'x$(id)'
      prompt_path: .claude/loop-prompts/smoke.md
Y
want "odd loop name" 1 loop:loop-smoke.yml FAIL
if grep -q 'label create.*(id)' "${OUT}"; then bad "an odd loop name reached a command"; else ok; fi

# --- 9. backpressure cap ----------------------------------------------------
reset
want "cap unset" 0 pr-cap PASS "default of 5"
cap() { edit actions_variables ".variables = [{name: \"UNATTENDED_AGENT_BOT_LOGIN\", value: \"a[bot]\"}, {name: \"UNATTENDED_PR_CAP\", value: \"$1\"}]"; }
cap 8
want "cap 8" 0 pr-cap PASS 8
for BAD_CAP in 0 -1 five 2.5 '5 6' 99999999999999999999; do
  cap "${BAD_CAP}"
  want "cap '${BAD_CAP}'" 1 pr-cap FAIL
done
cap 101
want "cap above what the runtime counts" 0 pr-cap WARN 100
deny actions_variables
want "cap unreadable" 0 pr-cap UNKNOWN

# --- 10. text output --------------------------------------------------------
reset
edit actions_secrets '.secrets = []'
deny labels
edit rulesets_7 '.name = "x\u001b[31mred\nPASS  forged"'
doctor --repo octo-org/octo.repo
if [ "${RC}" -eq 1 ] && grep -q '^FAIL  *secret:ANTHROPIC_API_KEY .*step 3' "${OUT}" \
  && grep -q '^UNKNOWN  *label:unattended ' "${OUT}" && grep -q '^  *fix: .*ANTHROPIC_API_KEY' "${OUT}"; then
  ok
else
  bad "text output: $(cat "${OUT}")"
fi
if grep -q $'\033' "${OUT}" || grep -q '^PASS  forged' "${OUT}"; then bad "control characters from the API reached the terminal"; else ok; fi
if grep -qi 'could not be determined' "${OUT}"; then ok; else bad "the summary does not call out UNKNOWN"; fi

# --- 11. cannot run at all: exit 2, no report -------------------------------
reset
rm "${FIX}/repo"
check
if [ "${RC}" -eq 2 ] && [ ! -s "${OUT}" ] && grep -q 'HTTP 404' "${ERR}"; then ok; else bad "unreadable repository: exit ${RC}"; fi
reset
for ARGS in '--repo' '--repo octo-org' '--repo a/b/c' '--repo a/..' '--repo -x/y' '--fix' 'octo-org/octo.repo'; do
  : > "${CALLS}.n"
  # shellcheck disable=SC2086 # split into words on purpose
  CALLS="${CALLS}.n" doctor ${ARGS}
  if [ "${RC}" -eq 2 ] && [ ! -s "${CALLS}.n" ]; then ok; else bad "arguments '${ARGS}' should be refused before any call"; fi
done
doctor --help
if [ "${RC}" -eq 0 ] && grep -q -- '--repo' "${OUT}"; then ok; else bad "--help"; fi

# --- 12. the current repository comes from the origin remote ----------------
git init -q "${WORK}/clone"
origin() { # <url> <expected exit code> [expected repository]
  git -C "${WORK}/clone" config remote.origin.url "$1"
  (cd "${WORK}/clone" && doctor --json && exit "${RC}") && RC=0 || RC=$?
  if [ "${RC}" -eq "$2" ] && { [ -z "${3:-}" ] || [ "$(jq -r .repository "${OUT}")" = "$3" ]; }; then
    ok
  else
    bad "origin $1: exit ${RC}, $(head -n 1 "${ERR}")"
  fi
}
unset GH_HOST
origin https://github.com/octo-org/octo.repo.git 0 octo-org/octo.repo
origin git@github.com:octo-org/octo.repo.git 0 octo-org/octo.repo
origin ssh://git@github.com/octo-org/octo.repo 0 octo-org/octo.repo
origin https://user:hunter2@gitlab.example/octo-org/octo.repo 2
if grep -q hunter2 "${ERR}"; then bad "a credential in the origin URL was printed"; else ok; fi

# --- 13. GET only -----------------------------------------------------------
# Everything the runs above asked for was a plain GET (the stub records the
# rest), and none of it named a single secret.
if [ -s "${CALLS}" ] && [ ! -s "${WRITES}" ]; then ok; else bad "calls that were not a plain GET: $(cat "${WRITES}")"; fi
if grep -q 'secrets/' "${CALLS}"; then bad "a single secret was requested"; else ok; fi
# The script runs `gh` in exactly one place.
GH_LINES="$(grep -vE '^[[:space:]]*#' "${DOCTOR}" | grep -cE '(^|[;&|(!]|exec|command|env|if|then|do|else)[[:space:]]*gh[[:space:]]' || true)"
if [ "${GH_LINES}" = 1 ]; then ok; else bad "doctor.sh should run gh on one line, found ${GH_LINES}"; fi
if grep -vE '^[[:space:]]*#' "${DOCTOR}" | grep -qE '(curl|wget|eval)[[:space:]]'; then bad "doctor.sh has another way out"; else ok; fi

# That place is api_get. Called directly with hostile arguments it must refuse
# before gh starts.
api() {
  # shellcheck disable=SC2016 # expanded by the inner shell
  PATH="${STUB}:${PATH}" bash -c 'source "$1"; shift; REPO=octo-org/octo.repo; TMP="$1"; shift; api_get "$@"' \
    _ "${DOCTOR}" "${WORK}" "$@" > /dev/null 2>&1
}
E=repos/octo-org/octo.repo
reset
: > "${CALLS}"
if api "${E}/labels?per_page=100" array "${WORK}/o" && [ "$(cat "${CALLS}")" = "api --method GET --paginate ${E}/labels?per_page=100" ]; then
  ok
else
  bad "api_get should accept a listed endpoint: $(cat "${CALLS}")"
fi
refuse() {
  : > "${CALLS}"
  if api "$@"; then bad "api_get accepted: $*"; elif [ -s "${CALLS}" ]; then bad "api_get called gh for: $*"; else ok; fi
}
refuse -X array "${WORK}/o"
refuse --method=POST array "${WORK}/o"
refuse --input=x array "${WORK}/o"
refuse graphql object "${WORK}/o"
refuse user object "${WORK}/o"
refuse "${E}/labels" array "${WORK}/o" -X POST
refuse "${E}/labels" array "${WORK}/o" -f name=x
refuse "${E}/labels" array
refuse "${E}/labels -X POST" array "${WORK}/o"
refuse "${E}/labels"$'\n'"-XPOST" array "${WORK}/o"
refuse repos/octo-org/octoXrepo/labels array "${WORK}/o"
refuse "${E}/actions/secrets/ANTHROPIC_API_KEY" object "${WORK}/o"
refuse "${E}/actions/workflows/1/dispatches" object "${WORK}/o"
refuse "${E}/rules/branches/../../labels" array "${WORK}/o"
refuse "https://evil.example/${E}/labels" array "${WORK}/o"

echo "doctor: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
