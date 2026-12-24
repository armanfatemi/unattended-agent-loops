#!/usr/bin/env bash
# scripts/doctor.sh
#
# Checks how a repository is set up for the unattended agent loops, and
# changes nothing. Run by a person, with their own `gh` login. What each check
# means, and what it cannot see: docs/doctor.md.
#
# Usage:
#   scripts/doctor.sh [--repo <owner>/<name>] [--json]
#
#   --repo   the repository to check. Default: the `origin` remote of the
#            current directory.
#   --json   print one JSON object instead of text.
#   --help   print this text.
#
# One line per check:
#   PASS     the setting is what docs/setup.md asks for.
#   WARN     it works, but there is something to know or decide.
#   FAIL     a control is missing or wrong.
#   UNKNOWN  the doctor could not find out (no permission, an API error, an
#            answer it does not understand). Never read it as a PASS.
#   INFO     nothing to check, something to know.
#
# Exit codes: 0 no FAIL, 1 at least one FAIL, 2 the doctor could not run (bad
# arguments, a missing tool, or the repository itself is unreadable). UNKNOWN
# does not change the exit code.
#
# Files (loop workflows, prompts, the path guard) are read from the default
# branch on GitHub, not from the working tree: that is the copy a scheduled
# run uses.
#
# READ-ONLY. Every call goes through api_get, which accepts a short list of
# endpoints and always runs `gh api --method GET`. Secret values cannot be
# read through the API at all; only their names are listed.
#
# Needs bash (3.2 is enough), gh, jq, git and standard tools.

set -euo pipefail
set +x
export LC_ALL=C

REPO=""
TMP=""
API_ERROR=""

REQUIRED_SECRETS="ANTHROPIC_API_KEY UNATTENDED_AGENT_APP_ID UNATTENDED_AGENT_PRIVATE_KEY"
GUARD_PATH="scripts/lib/unattended-path-guard.sh"
# The cap agent-loop.yml falls back to, and the most open PRs it counts.
DEFAULT_CAP=5
COUNT_LIMIT=100
# How an Actions expression starts.
EXPR="\${{"

die() {
  echo "doctor.sh: $*" >&2
  exit 2
}

usage() { sed -n '3,/^$/{s/^# \{0,1\}//;p;}' "${BASH_SOURCE[0]}"; }

# ---------------------------------------------------------------------------
# api_get <endpoint> <array|object> <output file>
#
# The only place that runs gh. Three arguments, no more, so a caller cannot
# add a flag; the endpoint must match the list below in full; the method is
# always GET. The response lands in the file as one or more JSON documents
# (one per page). Returns 1 with the reason in API_ERROR when the call fails
# or the answer is not JSON of the expected kind.
# ---------------------------------------------------------------------------
api_get() {
  API_ERROR="refused by api_get"
  [ "$#" -eq 3 ] || return 1
  local endpoint="$1" kind="$2" out="$3" base re
  base="repos/${REPO//./\\.}"
  re="^${base}(/(actions/(secrets|variables|organization-secrets|organization-variables|permissions/workflow)|labels|rules/branches/[A-Za-z0-9_.%~-]+|rulesets/[0-9]+|git/trees/HEAD|git/blobs/[0-9a-f]+))?([?](per_page=100|recursive=1))?\$"
  [[ "${endpoint}" =~ ${re} ]] || return 1

  if ! gh api --method GET --paginate "${endpoint}" > "${out}" 2> "${TMP}/stderr" < /dev/null; then
    API_ERROR="$(grep '^gh: ' "${TMP}/stderr" | head -n 1 | cut -c 5-300 || true)"
    [ -n "${API_ERROR}" ] || API_ERROR="$(head -n 1 "${TMP}/stderr" | cut -c 1-300)"
    [ -n "${API_ERROR}" ] || API_ERROR="gh failed without a message"
    return 1
  fi
  if ! jq -es --arg kind "${kind}" 'length > 0 and all(type == $kind)' "${out}" > /dev/null 2>&1; then
    API_ERROR="unexpected answer from the API"
    return 1
  fi
  API_ERROR=""
}

# emit <status> <id> <setup step> <message> [fix]
# Names and values from the API end up in the message, so control characters
# are replaced: they could otherwise forge a line or drive the terminal.
emit() {
  jq -cn --arg status "$1" --arg id "$2" --arg step "$3" --arg message "$4" --arg fix "${5:-}" \
    '{id: $id, status: $status, message: $message, fix: (if $fix == "" then null else $fix end),
      step: ("docs/setup.md, step " + $step)}
     | map_values(if type == "string" then gsub("[[:cntrl:]]"; " ") else . end)' >> "${TMP}/checks"
}

# The two fixes for an UNKNOWN.
FIX_ACCESS="Run the doctor as a repository admin, or check this setting by hand."

# ---------------------------------------------------------------------------
# Secrets and variables. An organization can share either with the repository,
# so a name the repository lacks is only missing once the organization's list
# has been read too.
# ---------------------------------------------------------------------------
check_secrets() {
  local name org="unread" org_error=""
  if ! api_get "repos/${REPO}/actions/secrets?per_page=100" object "${TMP}/secrets" \
    || ! jq -r '.secrets[].name' "${TMP}/secrets" > "${TMP}/secret-names" 2> /dev/null; then
    for name in ${REQUIRED_SECRETS}; do
      emit UNKNOWN "secret:${name}" 3 "cannot list the repository's secrets (${API_ERROR:-unexpected answer from the API})" "${FIX_ACCESS}"
    done
    return
  fi
  if [ "${OWNER_TYPE}" = "User" ]; then
    org="none"
  elif api_get "repos/${REPO}/actions/organization-secrets?per_page=100" object "${TMP}/org-secrets" \
    && jq -r '.secrets[].name' "${TMP}/org-secrets" > "${TMP}/org-secret-names" 2> /dev/null; then
    org="read"
  else
    org_error="${API_ERROR:-unexpected answer from the API}"
  fi
  for name in ${REQUIRED_SECRETS}; do
    if grep -qxF "${name}" "${TMP}/secret-names"; then
      emit PASS "secret:${name}" 3 "exists (its value cannot be checked)"
    elif [ "${org}" = "read" ] && grep -qxF "${name}" "${TMP}/org-secret-names"; then
      emit PASS "secret:${name}" 3 "exists, shared by the organization (its value cannot be checked)"
    elif [ "${org}" = "unread" ]; then
      emit UNKNOWN "secret:${name}" 3 "not a repository secret, and the organization's shared secrets cannot be listed (${org_error})" "${FIX_ACCESS}"
    else
      emit FAIL "secret:${name}" 3 "does not exist" \
        "Add the Actions secret ${name} under Settings > Secrets and variables > Actions."
    fi
  done
}

VARS_STATE="" # read | unknown
VARS_ERROR=""
read_variables() {
  VARS_STATE="unknown"
  if ! api_get "repos/${REPO}/actions/variables?per_page=100" object "${TMP}/variables" \
    || ! jq -c '.variables[] | {name, value}' "${TMP}/variables" > "${TMP}/all-variables" 2> /dev/null; then
    VARS_ERROR="cannot list the repository's variables (${API_ERROR:-unexpected answer from the API})"
    return
  fi
  VARS_STATE="read"
  [ "${OWNER_TYPE}" != "User" ] || return 0
  # Appended after the repository's own, which win.
  if ! api_get "repos/${REPO}/actions/organization-variables?per_page=100" object "${TMP}/org-variables" \
    || ! jq -c '.variables[] | {name, value}' "${TMP}/org-variables" >> "${TMP}/all-variables" 2> /dev/null; then
    VARS_STATE="repository-only"
    VARS_ERROR="not a repository variable, and the organization's shared variables cannot be listed (${API_ERROR:-unexpected answer from the API})"
  fi
}

# get_variable <name>: sets VAR_STATE (set | unset | unknown) and writes the
# value to ${TMP}/value as a JSON string, so that a stray newline survives.
VAR_STATE=""
get_variable() {
  VAR_STATE="unknown"
  [ "${VARS_STATE}" != "unknown" ] || return 0
  jq -s --arg name "$1" '[.[] | select(.name == $name) | .value | strings] | first // empty' \
    "${TMP}/all-variables" > "${TMP}/value"
  if [ -s "${TMP}/value" ] && [ "$(cat "${TMP}/value")" != '""' ]; then
    VAR_STATE="set"
  elif [ "${VARS_STATE}" = "read" ]; then
    VAR_STATE="unset"
  fi
}

# ---------------------------------------------------------------------------
# Files on the default branch. A file counts as missing only when a complete
# listing lacks it: a 404 for one file can also mean "no permission".
# ---------------------------------------------------------------------------
TREE_STATE="" # complete | truncated | unknown
TREE_ERROR=""
read_tree() {
  TREE_STATE="unknown"
  if ! api_get "repos/${REPO}/git/trees/HEAD?recursive=1" object "${TMP}/tree" \
    || ! jq -r '.tree[] | select(.type == "blob") | [.sha, .path] | @tsv' "${TMP}/tree" > "${TMP}/files" 2> /dev/null; then
    TREE_ERROR="cannot list the files on ${BRANCH} (${API_ERROR:-unexpected answer from the API})"
  elif jq -e '.truncated == false' "${TMP}/tree" > /dev/null; then
    TREE_STATE="complete"
  else
    TREE_STATE="truncated"
    TREE_ERROR="GitHub returned only part of the file list of ${BRANCH}"
  fi
}

sha_of() { awk -F '\t' -v path="$1" '$2 == path { print $1; exit }' "${TMP}/files"; }

# fetch_file <blob sha> <output file>
fetch_file() {
  api_get "repos/${REPO}/git/blobs/$1" object "${TMP}/blob" || return 1
  if ! jq -er '.content | strings | gsub("\n"; "") | @base64d' "${TMP}/blob" > "$2" 2> /dev/null; then
    API_ERROR="unexpected answer from the API"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Loop workflows: every `loop-*.yml` and every workflow with a `uses:` line
# naming agent-loop.yml, the same rule as "Loop guardrails" in ci.yml. Read as
# text, not parsed: a value that is an expression, or on another line than its
# key, is reported as UNKNOWN.
# ---------------------------------------------------------------------------
# yaml_values <key> <file>: the value of each `<key>: value` line outside
# comments, without quotes or a trailing comment.
yaml_values() {
  tr -d '\r' < "$2" \
    | sed -nE "/^[[:space:]]*#/d; s/^[[:space:]]*[\"']?$1[\"']?[[:space:]]*:[[:space:]]*//p" \
    | sed -E "s/^\"([^\"]*)\".*/\\1/; t
              s/^'([^']*)'.*/\\1/; t
              s/(^|[[:space:]]+)#.*//; s/[[:space:]]+\$//"
}

check_loops() {
  local path sha file value found=0 file_ok
  : > "${TMP}/loop-names"
  if [ "${TREE_STATE}" = "unknown" ]; then
    emit UNKNOWN loops 8 "${TREE_ERROR}, so no loop's label or prompt was checked" "${FIX_ACCESS}"
    return
  fi
  if [ "${TREE_STATE}" = "truncated" ]; then
    emit UNKNOWN loops 8 "${TREE_ERROR}; a loop workflow may be missing from this report" "Check any loop not listed here by hand."
  fi
  while IFS=$'\t' read -r sha path; do
    case "${path}" in
      .github/workflows/*/* | .github/workflows/agent-loop.yml) continue ;;
      .github/workflows/*.yml | .github/workflows/*.yaml) ;;
      *) continue ;;
    esac
    file="${path##*/}"
    if ! fetch_file "${sha}" "${TMP}/workflow"; then
      emit UNKNOWN "loop:${file}" 8 "cannot read ${path} (${API_ERROR}), so it is not known whether it is a loop" "Run the doctor again, or check the file by hand."
      continue
    fi
    case "${file}" in
      loop-*) ;;
      *)
        grep -vE '^[[:space:]]*#' "${TMP}/workflow" > "${TMP}/code" || true
        grep -qE "[\"']?uses[\"']?[[:space:]]*:.*agent-loop\.ya?ml" "${TMP}/code" || continue
        ;;
    esac
    found=1

    file_ok=0
    while IFS= read -r value; do
      if [[ "${value}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
        printf '%s\n' "${value}" >> "${TMP}/loop-names"
        file_ok=1
      elif [ -n "${value}" ] && [[ "${value}" != *"${EXPR}"* ]]; then
        emit FAIL "loop:${file}" 8 "loop_name '${value}' is not a plain name" "Use lowercase letters, digits and hyphens: it names a label, a ledger file and an artifact."
        file_ok=1
      fi
    done < <(yaml_values loop_name "${TMP}/workflow")
    if [ "${file_ok}" -eq 0 ]; then
      emit UNKNOWN "loop:${file}" 8 "no literal loop_name found in ${path}, so its label was not checked" "Write loop_name as a plain value, or check its label by hand."
    fi

    file_ok=0
    while IFS= read -r value; do
      if [ -z "${value}" ] || [[ "${value}" == *"${EXPR}"* ]]; then continue; fi
      file_ok=1
      value="${value#./}"
      if [ -n "$(sha_of "${value}")" ]; then
        emit PASS "prompt:${file}" 8 "${value} exists on ${BRANCH}"
      elif [ "${TREE_STATE}" = "truncated" ]; then
        emit UNKNOWN "prompt:${file}" 8 "${value} is not in the file list, but ${TREE_ERROR}" "Check that the file exists on ${BRANCH}."
      else
        emit FAIL "prompt:${file}" 8 "${value} does not exist on ${BRANCH}, so every run of this loop fails" "Commit the prompt, or correct prompt_path in ${path}."
      fi
    done < <(yaml_values prompt_path "${TMP}/workflow")
    if [ "${file_ok}" -eq 0 ]; then
      emit UNKNOWN "prompt:${file}" 8 "no literal prompt_path found in ${path}" "Write prompt_path as a plain value, or check the file by hand."
    fi
  done < "${TMP}/files"
  if [ "${found}" -eq 0 ] && [ "${TREE_STATE}" = "complete" ]; then
    emit WARN loops 8 "no loop workflow on ${BRANCH}" "Add one: scripts/new-loop.sh <name>."
  fi
}

check_labels() {
  local name
  { printf 'unattended\nunattended-violation\n'; sort -u "${TMP}/loop-names"; } | awk '!seen[$0]++' > "${TMP}/want-labels"
  if ! api_get "repos/${REPO}/labels?per_page=100" array "${TMP}/labels" \
    || ! jq -r '.[].name' "${TMP}/labels" > "${TMP}/label-names" 2> /dev/null; then
    while IFS= read -r name; do
      emit UNKNOWN "label:${name}" 3 "cannot list the labels (${API_ERROR:-unexpected answer from the API})" "${FIX_ACCESS}"
    done < "${TMP}/want-labels"
    return
  fi
  while IFS= read -r name; do
    if grep -qxF -- "${name}" "${TMP}/label-names"; then
      emit PASS "label:${name}" 3 "exists"
    else
      emit FAIL "label:${name}" 3 "does not exist, so whatever applies it fails" "gh label create \"${name}\" --repo ${REPO}"
    fi
  done < "${TMP}/want-labels"
}

# ---------------------------------------------------------------------------
# Bot login. The variable wins over DEFAULT_BOT_LOGIN, as in
# unattended-path-guard.yml, and the form is the one the guard accepts.
# ---------------------------------------------------------------------------
check_bot_login() {
  local source sha fix="Set the variable UNATTENDED_AGENT_BOT_LOGIN, or DEFAULT_BOT_LOGIN in ${GUARD_PATH}, to <app-slug>[bot]."
  get_variable UNATTENDED_AGENT_BOT_LOGIN
  case "${VAR_STATE}" in
    unknown)
      emit UNKNOWN bot-login 4 "UNATTENDED_AGENT_BOT_LOGIN: ${VARS_ERROR}" "${FIX_ACCESS}"
      return
      ;;
    set) source="variable UNATTENDED_AGENT_BOT_LOGIN" ;;
    *)
      source="DEFAULT_BOT_LOGIN in ${GUARD_PATH}"
      if [ "${TREE_STATE}" = "unknown" ]; then
        emit UNKNOWN bot-login 4 "the variable is not set, and ${TREE_ERROR}" "${FIX_ACCESS}"
        return
      fi
      sha="$(sha_of "${GUARD_PATH}")"
      if [ -z "${sha}" ] && [ "${TREE_STATE}" = "truncated" ]; then
        emit UNKNOWN bot-login 4 "the variable is not set, and ${TREE_ERROR}" "Check DEFAULT_BOT_LOGIN in ${GUARD_PATH} by hand."
        return
      elif [ -z "${sha}" ]; then
        emit FAIL bot-login 4 "the variable is not set, and ${GUARD_PATH} is not on ${BRANCH}" "${fix}"
        return
      elif ! fetch_file "${sha}" "${TMP}/guard"; then
        emit UNKNOWN bot-login 4 "the variable is not set, and ${GUARD_PATH} cannot be read (${API_ERROR})" "Run the doctor again."
        return
      fi
      sed -nE "s/^DEFAULT_BOT_LOGIN=[\"']?([^\"'[:space:]]*).*/\\1/p" "${TMP}/guard" | jq -Rn '[inputs] | last // ""' > "${TMP}/value"
      if [ "$(cat "${TMP}/value")" = '""' ]; then
        emit FAIL bot-login 4 "not configured: the path guard fails every pull request from a branch of the repository" "${fix}"
        return
      fi
      ;;
  esac
  if jq -e 'test("\\A[a-z0-9]([a-z0-9-]*[a-z0-9])?\\[bot\\]\\z")' "${TMP}/value" > /dev/null; then
    emit PASS bot-login 4 "$(jq -r . "${TMP}/value") from ${source} (only its form is checked; step 6 shows whether it is your App's)"
  else
    emit FAIL bot-login 4 "$(cat "${TMP}/value") from ${source} is not of the form <app-slug>[bot], so the path guard refuses it" "${fix}"
  fi
}

# agent-loop.yml compares the cap with `[ OPEN -ge CAP ]`. A value that is not
# a number makes that test fail, and the run goes ahead as if under the cap.
check_cap() {
  local value fix="Set the variable UNATTENDED_PR_CAP to a whole number from 1 to ${COUNT_LIMIT}, or delete it."
  get_variable UNATTENDED_PR_CAP
  if [ "${VAR_STATE}" = "unknown" ]; then
    emit UNKNOWN pr-cap 3 "UNATTENDED_PR_CAP: ${VARS_ERROR}" "${FIX_ACCESS}"
  elif [ "${VAR_STATE}" = "unset" ]; then
    emit PASS pr-cap 3 "UNATTENDED_PR_CAP is not set; loops use the default of ${DEFAULT_CAP}"
  elif ! jq -e 'test("\\A[0-9]+\\z")' "${TMP}/value" > /dev/null; then
    emit FAIL pr-cap 3 "UNATTENDED_PR_CAP is $(cat "${TMP}/value"), not a positive whole number, so the cap is not applied" "${fix}"
  elif ! jq -e 'test("[1-9]")' "${TMP}/value" > /dev/null; then
    emit FAIL pr-cap 3 "UNATTENDED_PR_CAP is 0, so loops always skip their run" "${fix}"
  elif ! jq -e 'test("\\A0*[1-9][0-9]{0,8}\\z")' "${TMP}/value" > /dev/null; then
    emit FAIL pr-cap 3 "UNATTENDED_PR_CAP is too large to compare, so the cap is not applied" "${fix}"
  else
    value="$(jq -r . "${TMP}/value")"
    if [ "${value}" -gt "${COUNT_LIMIT}" ]; then
      emit WARN pr-cap 3 "UNATTENDED_PR_CAP is ${value}, but the runtime counts at most ${COUNT_LIMIT} open pull requests, so the cap is never reached" "${fix}"
    else
      emit PASS pr-cap 3 "UNATTENDED_PR_CAP is ${value}"
    fi
  fi
}

# ---------------------------------------------------------------------------
# Rulesets. `rules/branches/<branch>` returns the rules of every ACTIVE
# ruleset that covers the branch, the organization's included, so settings
# spread over several rulesets add up here as they do on GitHub. Classic
# branch protection is not read, so the FAIL messages speak of rulesets only.
# ---------------------------------------------------------------------------
# rule_check <id> <jq condition over the list of rules> <pass> <fail> <fix>
rule_check() {
  local verdict
  verdict="$(jq -s "add | if (${2}) then \"yes\" else \"no\" end" "${TMP}/rules" 2> /dev/null || true)"
  case "${verdict}" in
    '"yes"') emit PASS "ruleset:$1" 5 "$3" ;;
    '"no"') emit FAIL "ruleset:$1" 5 "$4" "$5" ;;
    *) emit UNKNOWN "ruleset:$1" 5 "the rules on ${BRANCH} have a form the doctor does not know" "Check the ruleset by hand." ;;
  esac
}

check_rulesets() {
  local id context encoded pr='any(.[]; .type == "pull_request" and'
  encoded="$(jq -rn --arg b "${BRANCH}" '$b | @uri')"
  if ! api_get "repos/${REPO}/rules/branches/${encoded}?per_page=100" array "${TMP}/rules"; then
    for id in pull-request stale-approvals last-push force-push "check:Script tests" \
      "check:Workflow validation" "check:Unattended Path Guard" bypass; do
      emit UNKNOWN "ruleset:${id}" 5 "cannot read the rules on ${BRANCH} (${API_ERROR})" "${FIX_ACCESS}"
    done
    return
  fi

  rule_check pull-request "${pr} .parameters.required_approving_review_count >= 1)" \
    "${BRANCH} takes changes only through a pull request with an approval" \
    "no active ruleset requires a pull request with at least one approval on ${BRANCH}" \
    "Add \"Require a pull request before merging\" with 1 or more required approvals."
  rule_check stale-approvals "${pr} .parameters.dismiss_stale_reviews_on_push == true)" \
    "a new push dismisses earlier approvals" \
    "no active ruleset on ${BRANCH} dismisses approvals when new commits are pushed" \
    "Turn on \"Dismiss stale pull request approvals when new commits are pushed\"."
  rule_check last-push "${pr} .parameters.require_last_push_approval == true)" \
    "the most recent push needs an approval from someone else" \
    "no active ruleset on ${BRANCH} requires approval of the most recent push" \
    "Turn on \"Require approval of the most recent reviewable push\"."
  rule_check force-push 'any(.[]; .type == "non_fast_forward")' \
    "force pushes are blocked" \
    "no active ruleset blocks force pushes to ${BRANCH}" \
    "Turn on \"Block force pushes\"."
  for context in "Script tests" "Workflow validation" "Unattended Path Guard"; do
    rule_check "check:${context}" \
      "any(.[]; .type == \"required_status_checks\" and any(.parameters.required_status_checks[]; .context == \"${context}\"))" \
      "is a required check" \
      "no active ruleset on ${BRANCH} makes this a required check" \
      "Add \"${context}\" under \"Require status checks to pass\"."
  done
  check_bypass
}

# Who may skip a ruleset. GitHub leaves `bypass_actors` out of the answer for
# anyone who cannot edit the ruleset: absent is UNKNOWN, not "nobody".
check_bypass() {
  local id name actors
  jq -rs 'add | [.[].ruleset_id | numbers] | unique[]' "${TMP}/rules" > "${TMP}/ruleset-ids" 2> /dev/null || true
  if jq -es 'add | length == 0' "${TMP}/rules" > /dev/null; then
    emit INFO ruleset:bypass 5 "no active ruleset covers ${BRANCH}, so there is no bypass list to read"
    return
  elif [ ! -s "${TMP}/ruleset-ids" ]; then
    emit UNKNOWN ruleset:bypass 5 "the rules on ${BRANCH} do not say which ruleset they belong to" "Check each bypass list by hand."
    return
  fi
  while IFS= read -r id; do
    if ! api_get "repos/${REPO}/rulesets/${id}" object "${TMP}/ruleset"; then
      emit UNKNOWN "ruleset:bypass:${id}" 5 "cannot read ruleset ${id} (${API_ERROR})" "Check its bypass list by hand."
      continue
    fi
    name="$(jq -r '.name // "unnamed" | tostring' "${TMP}/ruleset")"
    if ! jq -e '.bypass_actors | type == "array"' "${TMP}/ruleset" > /dev/null; then
      emit UNKNOWN "ruleset:bypass:${id}" 5 "GitHub does not show you the bypass list of ruleset \"${name}\"" "Ask someone who can edit the ruleset to run the doctor."
      continue
    fi
    # Role ids 2, 4 and 5 are GitHub's built-in maintain, write and admin.
    actors="$(jq -r '[.bypass_actors[]
        | (if .actor_type == "RepositoryRole" then
             ({"2": "maintainers", "4": "everyone with write access", "5": "repository admins"}[.actor_id | tostring]
              // "repository role \(.actor_id)")
           elif .actor_type == "Integration" then "App \(.actor_id)"
           elif .actor_id == null then "\(.actor_type)"
           else "\(.actor_type) \(.actor_id)" end) + " (\(.bypass_mode))"] | join(", ")' "${TMP}/ruleset")"
    if jq -e '.bypass_actors | length == 0' "${TMP}/ruleset" > /dev/null; then
      emit PASS "ruleset:bypass:${id}" 5 "nobody can bypass ruleset \"${name}\""
    elif jq -e 'any(.bypass_actors[]; .actor_type == "Integration")' "${TMP}/ruleset" > /dev/null; then
      emit FAIL "ruleset:bypass:${id}" 5 "an App can bypass every rule in ruleset \"${name}\": ${actors}" \
        "Remove the App from the bypass list. If it is the agent's App, nothing stops it merging."
    else
      emit WARN "ruleset:bypass:${id}" 5 "can bypass every rule in ruleset \"${name}\": ${actors}" \
        "Keep only the people who need it, and remember that the rules do not hold for them."
    fi
  done < "${TMP}/ruleset-ids"
}

check_default_token() {
  local fix="Settings > Actions > General > Workflow permissions:"
  if ! api_get "repos/${REPO}/actions/permissions/workflow" object "${TMP}/token"; then
    emit UNKNOWN token:default 5 "cannot read the workflow permissions (${API_ERROR})" "${FIX_ACCESS}"
    emit UNKNOWN token:approve 5 "cannot read the workflow permissions (${API_ERROR})" "${FIX_ACCESS}"
    return
  fi
  case "$(jq -r '.default_workflow_permissions | tostring' "${TMP}/token")" in
    read) emit PASS token:default 5 "a workflow's default token is read-only" ;;
    write) emit FAIL token:default 5 "a workflow without a permissions block gets a read-write token" "${fix} choose \"Read repository contents and packages permissions\"." ;;
    *) emit UNKNOWN token:default 5 "the answer does not say what the default token may do" "${FIX_ACCESS}" ;;
  esac
  case "$(jq -r '.can_approve_pull_request_reviews | tostring' "${TMP}/token")" in
    false) emit PASS token:approve 5 "GitHub Actions cannot approve pull requests" ;;
    true) emit FAIL token:approve 5 "GitHub Actions can approve pull requests, so a workflow's token could be the approver" "${fix} turn off \"Allow GitHub Actions to create and approve pull requests\"." ;;
    *) emit UNKNOWN token:approve 5 "the answer does not say whether Actions can approve pull requests" "${FIX_ACCESS}" ;;
  esac
}

check_visibility() {
  case "$(jq -r '.private | tostring' "${TMP}/repo")" in
    false)
      emit PASS egress 7 "public repository: harden-runner needs no paid plan here (read a run's summary to see that it blocks)"
      emit INFO push-ruleset 5 "GitHub offers no push ruleset on a public repository; path containment is the App's missing Workflows permission plus the path guard"
      ;;
    true)
      emit WARN egress 7 "private repository: harden-runner enforces nothing here without a StepSecurity plan, and the job stays green" \
        "Read the summary of a run: a \"Runtime Security is currently disabled\" notice means egress is not blocked."
      emit INFO push-ruleset 5 "not checked: a push ruleset on the protected paths is possible here, depending on your plan"
      ;;
    *)
      emit UNKNOWN egress 7 "the API does not say whether the repository is private" "Check it by hand; a private repository needs a StepSecurity plan."
      emit UNKNOWN push-ruleset 5 "the API does not say whether the repository is private" "Check it by hand."
      ;;
  esac
}

# The origin remote of the current directory, by hand: `gh repo view` would
# send a GraphQL POST. The URL is never printed, it can hold a credential.
repo_from_origin() {
  local url re host="${GH_HOST:-github.com}"
  url="$(git config --get remote.origin.url 2> /dev/null || true)"
  [ -n "${url}" ] || die "no origin remote here; pass --repo <owner>/<name>."
  url="${url%/}"
  url="${url%.git}"
  re="^(https?://([^/@]*@)?|ssh://git@|git@)${host//./\\.}[:/]([^/:]+/[^/:]+)\$"
  [[ "${url}" =~ ${re} ]] || die "the origin remote is not a repository on ${host}; pass --repo <owner>/<name>."
  REPO="${BASH_REMATCH[3]}"
}

report_text() {
  echo "Setup of ${REPO} (default branch ${BRANCH})"
  echo
  jq -r '(.status + "        ")[0:8] + " " + .id + "  " + .message + "  [" + .step + "]"
         + (if .fix then "\n         fix: " + .fix else "" end)' "${TMP}/checks"
  echo
  jq -rs 'def n($s): map(select(.status == $s)) | length;
    "\(n("PASS")) PASS, \(n("WARN")) WARN, \(n("FAIL")) FAIL, \(n("UNKNOWN")) UNKNOWN, \(n("INFO")) INFO"
    + (if n("UNKNOWN") > 0 then "\nUNKNOWN is not a pass: those settings could not be determined." else "" end)' "${TMP}/checks"
}

report_json() {
  jq -s --arg repository "${REPO}" --arg branch "${BRANCH}" \
    '. as $checks | {repository: $repository, default_branch: $branch,
      summary: (reduce ("PASS", "WARN", "FAIL", "UNKNOWN", "INFO") as $s ({};
        .[$s] = ([$checks[] | select(.status == $s)] | length))),
      checks: $checks}' "${TMP}/checks"
}

main() {
  local json=0 tool
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo)
        [ "$#" -ge 2 ] || die "--repo needs <owner>/<name>."
        REPO="$2"
        shift 2
        ;;
      --json)
        json=1
        shift
        ;;
      --help | -h)
        usage
        exit 0
        ;;
      *) die "unknown argument '$1' (see --help)." ;;
    esac
  done
  for tool in gh jq git; do
    command -v "${tool}" > /dev/null || die "${tool} is not installed."
  done
  [ -n "${REPO}" ] || repo_from_origin
  # Same slug grammar as gh-api-read.sh.
  [[ "${REPO}" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*/[.]?[A-Za-z0-9_-][A-Za-z0-9_.-]*$ ]] \
    || die "'${REPO}' is not an <owner>/<name> repository."

  TMP="$(mktemp -d)"
  trap 'rm -rf "${TMP}"' EXIT
  : > "${TMP}/checks"

  api_get "repos/${REPO}" object "${TMP}/repo" || die "cannot read ${REPO}: ${API_ERROR}"
  BRANCH="$(jq -r '.default_branch | strings' "${TMP}/repo")"
  OWNER_TYPE="$(jq -r '.owner.type | strings' "${TMP}/repo")"
  [ -n "${BRANCH}" ] || die "cannot read ${REPO}: the API does not name its default branch."

  read_tree
  read_variables
  check_secrets
  check_cap
  check_loops
  check_labels
  check_bot_login
  check_rulesets
  check_default_token
  check_visibility

  if [ "${json}" -eq 1 ]; then report_json; else report_text; fi
  ! jq -es 'any(.status == "FAIL")' "${TMP}/checks" > /dev/null || exit 1
}

# Sourced by the test, which calls api_get directly.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
