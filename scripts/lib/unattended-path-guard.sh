#!/usr/bin/env bash
# scripts/lib/unattended-path-guard.sh
#
# CI tripwire for App-authored pull requests that touch a protected path
# (docs/design-notes.md, note C4). Called by
# .github/workflows/unattended-path-guard.yml.
#
# Usage:
#   unattended-path-guard.sh check <owner/repo> <pr-number>
#   unattended-path-guard.sh match <path>     # exit 0 iff <path> is protected
#
# `check` environment (all optional except GH_TOKEN for the gh CLI):
#   ACTOR       github.actor of the triggering event
#   PR_AUTHOR   pull_request.user.login from the event payload
#   BOT_LOGIN   the App's bot login, overriding DEFAULT_BOT_LOGIN below
#
# Decision:
#   APP-ATTRIBUTED = the PR author (event payload OR API) is the bot
#                 OR github.actor is the bot
#                 OR the PR carries the `unattended` label
#                 OR any commit's author/committer login is the bot.
#   Not App-attributed           -> exit 0 ("not App-attributed").
#   App-attributed, no match     -> exit 0.
#   App-attributed, any match    -> print each violation, label the PR
#                                   `unattended-violation` (best-effort), exit 1.
#   Any API error / bad output   -> exit 1 (FAILS CLOSED), for every PR.
#
# Changed files include BOTH `filename` and `previous_filename`, so a rename
# OUT of a protected directory is a violation too.
#
# No PR-controlled string is ever evaluated: values arrive as arguments or
# environment variables, are only compared or printed, and the PR number is
# validated as digits before it is placed in an API path.

set -euo pipefail

# CONFIGURE: the bot login of YOUR unattended-agent GitHub App, in the form
# "<app-slug>[bot]". Committing it here keeps it under review, and the PR
# workflow runs this script from the PR BASE, so a pull request cannot change
# it for its own check. Left empty with no BOT_LOGIN in the environment,
# `check` fails closed on every pull request, and so does a value that is not
# of that form. A well-formed login that is simply wrong (a typo, or an App
# that was renamed) cannot be detected here: it matches nothing, and only the
# `unattended` label still attributes the pull request. After changing it,
# open one pull request as the App and read this job's log.
DEFAULT_BOT_LOGIN=""
BOT_LOGIN="${BOT_LOGIN:-${DEFAULT_BOT_LOGIN}}"

# The restricted globs of design note C4, in ruleset syntax. They must mirror
# the paths of your push ruleset: change both together, and the matcher below
# with them. The list is kept as documentation and printed with each
# violation; the matcher below
# implements them explicitly (bash `case` lets `*` cross `/`, which is wrong
# for `**/Dockerfile*`, so each glob gets its own rule).
PROTECTED_GLOBS=(
  'terraform/**'
  '.github/**'
  'scripts/**'
  '**/Dockerfile*'
  'k8s/**'
  'flux/**'
  '.claude/settings.json'
  '.claude/agents/**'
  '.claude/commands/**'
  '.claude/loop-prompts/**'
  'CLAUDE.md'
  '.claude/rules/agent-autonomy.md'
  '.mcp.json'
  '.npmrc'
  '.claude/settings.local.json'
  'action.yml'
  'action.yaml'
)

# Prints the matching glob and returns 0 when $1 is protected; returns 1
# otherwise. `dir/**` matches every path strictly under `dir/`;
# `**/Dockerfile*` matches a final path component starting with `Dockerfile`
# at any depth (including the repository root); the rest are exact paths.
protected_glob_for() {
  local path="$1" base
  case "${path}" in
    terraform/?*) echo 'terraform/**'; return 0 ;;
    .github/?*) echo '.github/**'; return 0 ;;
    scripts/?*) echo 'scripts/**'; return 0 ;;
    k8s/?*) echo 'k8s/**'; return 0 ;;
    flux/?*) echo 'flux/**'; return 0 ;;
    .claude/agents/?*) echo '.claude/agents/**'; return 0 ;;
    .claude/commands/?*) echo '.claude/commands/**'; return 0 ;;
    .claude/loop-prompts/?*) echo '.claude/loop-prompts/**'; return 0 ;;
    .claude/settings.json) echo '.claude/settings.json'; return 0 ;;
    CLAUDE.md) echo 'CLAUDE.md'; return 0 ;;
    .claude/rules/agent-autonomy.md) echo '.claude/rules/agent-autonomy.md'; return 0 ;;
    .mcp.json) echo '.mcp.json'; return 0 ;;
    .npmrc) echo '.npmrc'; return 0 ;;
    .claude/settings.local.json) echo '.claude/settings.local.json'; return 0 ;;
    # The root action, which other repositories run as a required check. Root
    # only: an `action.yml` elsewhere is not the published one, and
    # `.github/**` covers the local actions.
    action.yml) echo 'action.yml'; return 0 ;;
    action.yaml) echo 'action.yaml'; return 0 ;;
  esac
  base="${path##*/}"
  case "${base}" in
    Dockerfile*) echo '**/Dockerfile*'; return 0 ;;
  esac
  return 1
}

die() {
  echo "::error::Unattended Path Guard: $*" >&2
  echo "Failing closed: the guard could not establish that this PR is safe." >&2
  exit 1
}

cmd_check() {
  local repo="$1" pr="$2"
  [[ "${repo}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "invalid repository '${repo}'"
  [[ "${pr}" =~ ^[0-9]+$ ]] || die "invalid PR number '${pr}'"
  [ -n "${BOT_LOGIN}" ] \
    || die "no bot login configured. Set DEFAULT_BOT_LOGIN in scripts/lib/unattended-path-guard.sh to your App's bot login (\"<app-slug>[bot]\"), or pass BOT_LOGIN."
  # GitHub derives an App's bot login from its slug: lower-case letters,
  # digits and hyphens, then "[bot]". A value of any other shape can never
  # equal a real login, and a login that matches nothing would let every App
  # pull request through as "not App-attributed". Refuse it instead.
  [[ "${BOT_LOGIN}" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?\[bot\]$ ]] \
    || die "bot login '${BOT_LOGIN}' does not look like \"<app-slug>[bot]\" (lower-case letters, digits and hyphens)."

  local reasons=()
  if [ "${PR_AUTHOR:-}" = "${BOT_LOGIN}" ]; then
    reasons+=("event pull_request.user.login is ${BOT_LOGIN}")
  fi
  if [ "${ACTOR:-}" = "${BOT_LOGIN}" ]; then
    reasons+=("github.actor is ${BOT_LOGIN}")
  fi

  # PR author + labels, re-read from the API (the event payload is a
  # snapshot; labels can change between events). One line per value:
  # "author\t<login>" then "label\t<name>" for each label.
  local meta
  meta="$(gh api "repos/${repo}/pulls/${pr}" \
    --jq '"author\t" + (.user.login // ""), (.labels[]? | "label\t" + .name)')" \
    || die "could not read PR #${pr} (gh api repos/${repo}/pulls/${pr} failed)"
  grep -q $'^author\t' <<<"${meta}" || die "PR #${pr} metadata is unparsable"
  local kind value
  while IFS=$'\t' read -r kind value; do
    if [ "${kind}" = "author" ] && [ "${value}" = "${BOT_LOGIN}" ]; then
      reasons+=("PR author (API) is ${BOT_LOGIN}")
    elif [ "${kind}" = "label" ] && [ "${value}" = "unattended" ]; then
      reasons+=("PR carries the \`unattended\` label")
    fi
  done <<<"${meta}"

  # Commit authors/committers: github.actor is only the LAST pusher, so a
  # human pushing on top of an App commit must not launder it. One login per
  # line; commits whose author/committer is not a GitHub user print nothing.
  local commits
  commits="$(gh api --paginate "repos/${repo}/pulls/${pr}/commits" \
    --jq '.[] | (.author.login // empty), (.committer.login // empty)')" \
    || die "could not list the commits of PR #${pr}"
  if grep -qxF -- "${BOT_LOGIN}" <<<"${commits}"; then
    reasons+=("a commit is authored or committed by ${BOT_LOGIN}")
  fi

  if [ ${#reasons[@]} -eq 0 ]; then
    echo "✅ PR #${pr} is not App-attributed (author, actor, labels and commits checked) — no path restriction applies."
    return 0
  fi

  echo "PR #${pr} is App-attributed:"
  printf '  - %s\n' "${reasons[@]}"

  # Every changed path, including the OLD name of a rename. A control
  # character in a filename is refused rather than split across lines.
  local files
  files="$(gh api --paginate "repos/${repo}/pulls/${pr}/files" \
    --jq '.[] | (.filename, (.previous_filename // empty))
               | if test("[[:cntrl:]]") then error("control character in filename") else . end')" \
    || die "could not list the changed files of PR #${pr}"
  [ -n "${files}" ] || die "PR #${pr} reports no changed files"

  local violations=0 f glob
  while IFS= read -r f; do
    [ -n "${f}" ] || continue
    if glob="$(protected_glob_for "${f}")"; then
      echo "::error::Protected path changed by an App-attributed PR: ${f} (matches ${glob})"
      violations=$((violations + 1))
    fi
  done <<<"${files}"

  if [ "${violations}" -eq 0 ]; then
    echo "✅ No protected path changed."
    return 0
  fi

  echo ""
  echo "::error::${violations} protected-path change(s) in an App-attributed PR. The unattended App may not edit: ${PROTECTED_GLOBS[*]}"
  if gh api -X POST "repos/${repo}/issues/${pr}/labels" \
      -f 'labels[]=unattended-violation' >/dev/null 2>&1; then
    echo "Labelled PR #${pr} \`unattended-violation\`."
  else
    echo "::warning::Could not apply the \`unattended-violation\` label (does it exist?). The check still fails."
  fi
  return 1
}

case "${1:-}" in
  check)
    [ $# -eq 3 ] || die "usage: $0 check <owner/repo> <pr-number>"
    cmd_check "$2" "$3"
    ;;
  match)
    [ $# -eq 2 ] || { echo "usage: $0 match <path>" >&2; exit 2; }
    protected_glob_for "$2"
    ;;
  *)
    echo "usage: $0 check <owner/repo> <pr-number> | match <path>" >&2
    exit 2
    ;;
esac
