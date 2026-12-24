#!/usr/bin/env bash
# scripts/lib/unattended-path-guard.test.sh
#
# Unit test for scripts/lib/unattended-path-guard.sh. Uses a stub `gh` on
# PATH that serves fixture JSON (and applies `--jq` with the real jq), so no
# network call is made. Exits non-zero on any failure. Run from anywhere:
#   bash scripts/lib/unattended-path-guard.test.sh

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${HERE}/unattended-path-guard.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

BOT='unattended-agent[bot]'

# --- 1. glob matching -------------------------------------------------------
expect_match() {
  if bash "${GUARD}" match "$1" >/dev/null; then ok; else bad "expected '$1' to be protected"; fi
}
expect_no_match() {
  if bash "${GUARD}" match "$1" >/dev/null; then bad "expected '$1' NOT to be protected"; else ok; fi
}

expect_match 'terraform/x/y.tf'
expect_match 'terraform/.containment-probe'
expect_match 'a/b/Dockerfile.prod'
expect_match 'Dockerfile'
expect_match 'services/api/Dockerfile-second'
expect_match '.github/workflows/x.yml'
expect_match '.github/unattended-egress-burn-in-until'
expect_match 'k8s/overlays/production/a.yaml'
expect_match 'flux/clusters/production/x.yaml'
expect_match 'scripts/lib/scrub-secrets.sh'
expect_match '.claude/settings.json'
expect_match '.claude/agents/devops.md'
expect_match '.claude/commands/x.md'
expect_match '.claude/loop-prompts/retro.md'
expect_match 'CLAUDE.md'
expect_match '.claude/rules/agent-autonomy.md'
expect_match '.mcp.json'
expect_match '.npmrc'
expect_match '.claude/settings.local.json'
# The package: the root action, the scripts a person runs, and the file that
# decides which action bumps get proposed.
expect_match 'action.yml'
expect_match 'action.yaml'
expect_match 'scripts/doctor.sh'
expect_match 'scripts/new-loop.sh'
expect_match '.github/dependabot.yml'
expect_match '.github/actions/setup-environment/action.yml'

expect_no_match 'terraform-notes.md'
expect_no_match 'docs/scripts-intro.md'
expect_no_match 'docs/terraform/x.md'
expect_no_match 'apps/web/k8s.md'
expect_no_match 'a/Dockerfile.d/config'
expect_no_match 'a/MyDockerfile'
expect_no_match '.claude/settings.local.json.bak'
expect_no_match 'apps/site/.mcp.json'
expect_no_match '.mcp.json.example'
expect_no_match 'x.mcp.json'
expect_no_match 'services/api/.npmrc'
expect_no_match '.npmrc.example'
expect_no_match 'docs/.npmrc'
expect_no_match '.claude/settings.local.jsonx'
expect_no_match 'apps/x/.claude/settings.local.json'
expect_no_match '.claude/rules/testing.md'
expect_no_match '.claude/skills/some-skill/SKILL.md'
expect_no_match 'libs/auth/src/CLAUDE.md'
expect_no_match '.githubx/y'
expect_no_match 'package.json'
# Only a root action.yml is this repository's action.
expect_no_match 'docs/action.yml'
expect_no_match 'docs/action.yaml'
expect_no_match 'action.yml.md'
expect_no_match 'action.yaml.bak'
expect_no_match 'my-action.yml'
expect_no_match 'action.yml/x'
expect_no_match 'docs/doctor.sh'
expect_no_match 'docs/new-loop.sh'
expect_no_match 'docs/dependabot.yml'

# --- 2. `check` against a stubbed gh ---------------------------------------
STUB="${WORK}/bin"
mkdir -p "${STUB}"
cat >"${STUB}/gh" <<'STUBEOF'
#!/usr/bin/env bash
# Minimal `gh api` stub. Fixture file per endpoint under $FIXTURES:
#   pr.json, commits.json, files.json. $STUB_FAIL names an endpoint kind
#   (pr|commits|files|label) to fail with exit 1.
set -euo pipefail
[ "${1:-}" = "api" ] || { echo "stub: unsupported $*" >&2; exit 99; }
shift
JQ=""
METHOD="GET"
ENDPOINT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --jq) JQ="$2"; shift 2 ;;
    -X) METHOD="$2"; shift 2 ;;
    --paginate) shift ;;
    -f) shift 2 ;;
    repos/*) ENDPOINT="$1"; shift ;;
    *) echo "stub: unexpected arg $1" >&2; exit 99 ;;
  esac
done
case "${ENDPOINT}" in
  */issues/*/labels) KIND=label ;;
  */commits) KIND=commits ;;
  */files) KIND=files ;;
  */pulls/*) KIND=pr ;;
  *) echo "stub: unknown endpoint ${ENDPOINT}" >&2; exit 99 ;;
esac
echo "${METHOD} ${ENDPOINT}" >>"${FIXTURES}/calls.log"
if [ "${STUB_FAIL:-}" = "${KIND}" ]; then
  echo "HTTP 502: Bad Gateway" >&2
  exit 1
fi
if [ "${KIND}" = "label" ]; then
  exit 0
fi
jq -r "${JQ}" "${FIXTURES}/${KIND}.json"
STUBEOF
chmod +x "${STUB}/gh"

# fixture <name> <pr.json> <commits.json> <files.json>
fixture() {
  local d="${WORK}/$1"
  mkdir -p "${d}"
  printf '%s' "$2" >"${d}/pr.json"
  printf '%s' "$3" >"${d}/commits.json"
  printf '%s' "$4" >"${d}/files.json"
  : >"${d}/calls.log"
  echo "${d}"
}

# run_check <fixture-dir> [ENV=VALUE...] -> sets RC and OUT
run_check() {
  local d="$1"
  shift
  set +e
  OUT="$(env -i PATH="${STUB}:${PATH}" HOME="${HOME}" FIXTURES="${d}" BOT_LOGIN="${BOT}" "$@" \
    bash "${GUARD}" check octo-org/octo-repo 42 2>&1)"
  RC=$?
  set -e
}

HUMAN_PR='{"user":{"login":"some-human"},"labels":[{"name":"enhancement"}]}'
BOT_PR='{"user":{"login":"unattended-agent[bot]"},"labels":[{"name":"unattended"}]}'
HUMAN_COMMITS='[{"author":{"login":"some-human"},"committer":{"login":"web-flow"}}]'
BOT_COMMITS='[{"author":{"login":"unattended-agent[bot]"},"committer":{"login":"unattended-agent[bot]"}}]'
NULL_COMMITS='[{"author":null,"committer":null}]'
TF_FILES='[{"filename":"terraform/x/y.tf","status":"modified"}]'
SAFE_FILES='[{"filename":"terraform-notes.md"},{"filename":"docs/scripts-intro.md"}]'

# 2a. Human PR touching terraform/ -> pass, never lists files.
D="$(fixture human "${HUMAN_PR}" "${HUMAN_COMMITS}" "${TF_FILES}")"
run_check "${D}" ACTOR=some-human PR_AUTHOR=some-human
if [ "${RC}" -eq 0 ] && grep -q 'not App-attributed' <<<"${OUT}"; then ok; else bad "human PR: rc=${RC} ${OUT}"; fi
if grep -q '/files' "${D}/calls.log"; then bad "human PR should not list files"; else ok; fi

# 2b. Bot-authored PR touching terraform/ -> fail, label applied.
D="$(fixture bot-tf "${BOT_PR}" "${BOT_COMMITS}" "${TF_FILES}")"
run_check "${D}" ACTOR="${BOT}" PR_AUTHOR="${BOT}"
if [ "${RC}" -ne 0 ] && grep -q 'terraform/x/y.tf (matches terraform/\*\*)' <<<"${OUT}"; then ok; else bad "bot tf PR: rc=${RC} ${OUT}"; fi
if grep -q 'POST repos/octo-org/octo-repo/issues/42/labels' "${D}/calls.log"; then ok; else bad "violation label not applied"; fi

# 2c. Bot PR with only safe files -> pass, no label.
D="$(fixture bot-safe "${BOT_PR}" "${BOT_COMMITS}" "${SAFE_FILES}")"
run_check "${D}" ACTOR="${BOT}" PR_AUTHOR="${BOT}"
if [ "${RC}" -eq 0 ] && grep -q 'No protected path changed' <<<"${OUT}"; then ok; else bad "bot safe PR: rc=${RC} ${OUT}"; fi
if grep -q 'labels' "${D}/calls.log"; then bad "safe PR should not be labelled"; else ok; fi

# 2d. Rename OUT of terraform/ (previous_filename) -> fail.
D="$(fixture rename "${BOT_PR}" "${BOT_COMMITS}" \
  '[{"filename":"docs/moved.tf","previous_filename":"terraform/main.tf","status":"renamed"}]')"
run_check "${D}" ACTOR="${BOT}"
if [ "${RC}" -ne 0 ] && grep -q 'terraform/main.tf' <<<"${OUT}"; then ok; else bad "rename-out: rc=${RC} ${OUT}"; fi

# 2e. Human author + human actor, but a bot COMMIT -> App-attributed, fail.
D="$(fixture laundered "${HUMAN_PR}" \
  '[{"author":{"login":"some-human"},"committer":{"login":"some-human"}},{"author":{"login":"unattended-agent[bot]"},"committer":{"login":"web-flow"}}]' \
  '[{"filename":".github/workflows/x.yml"}]')"
run_check "${D}" ACTOR=some-human PR_AUTHOR=some-human
if [ "${RC}" -ne 0 ] && grep -q 'commit is authored' <<<"${OUT}"; then ok; else bad "bot commit on human PR: rc=${RC} ${OUT}"; fi

# 2f. Only the `unattended` label marks it -> fail on a protected path.
D="$(fixture label-only '{"user":{"login":"someone"},"labels":[{"name":"unattended"}]}' \
  "${NULL_COMMITS}" '[{"filename":"k8s/overlays/production/a.yaml"}]')"
run_check "${D}" ACTOR=someone PR_AUTHOR=someone
if [ "${RC}" -ne 0 ] && grep -q 'unattended` label' <<<"${OUT}"; then ok; else bad "label-only: rc=${RC} ${OUT}"; fi

# 2g. github.actor is the bot (author is human) -> fail.
D="$(fixture actor-only "${HUMAN_PR}" "${HUMAN_COMMITS}" '[{"filename":"a/b/Dockerfile.prod"}]')"
run_check "${D}" ACTOR="${BOT}" PR_AUTHOR=some-human
if [ "${RC}" -ne 0 ] && grep -q 'github.actor is' <<<"${OUT}"; then ok; else bad "actor-only: rc=${RC} ${OUT}"; fi

# 2h. Pagination: protected file on the SECOND page of files.
D="$(fixture paged "${BOT_PR}" "${BOT_COMMITS}" \
  '[{"filename":"README.md"}][{"filename":"scripts/x.sh"}]')"
run_check "${D}" ACTOR="${BOT}"
if [ "${RC}" -ne 0 ] && grep -q 'scripts/x.sh' <<<"${OUT}"; then ok; else bad "paged files: rc=${RC} ${OUT}"; fi

# 2i. Fails closed on each API error, for a HUMAN PR too where reached.
for KIND in pr commits; do
  D="$(fixture "err-${KIND}" "${HUMAN_PR}" "${HUMAN_COMMITS}" "${SAFE_FILES}")"
  run_check "${D}" ACTOR=some-human PR_AUTHOR=some-human STUB_FAIL="${KIND}"
  if [ "${RC}" -ne 0 ] && grep -q 'Failing closed' <<<"${OUT}"; then ok; else bad "fail-closed ${KIND}: rc=${RC} ${OUT}"; fi
done
D="$(fixture err-files "${BOT_PR}" "${BOT_COMMITS}" "${SAFE_FILES}")"
run_check "${D}" ACTOR="${BOT}" STUB_FAIL=files
if [ "${RC}" -ne 0 ] && grep -q 'Failing closed' <<<"${OUT}"; then ok; else bad "fail-closed files: rc=${RC} ${OUT}"; fi

# 2j. Unparsable output fails closed.
D="$(fixture garbage-pr 'not json' "${HUMAN_COMMITS}" "${SAFE_FILES}")"
run_check "${D}" ACTOR=some-human
if [ "${RC}" -ne 0 ]; then ok; else bad "unparsable PR metadata passed: ${OUT}"; fi
D="$(fixture garbage-files "${BOT_PR}" "${BOT_COMMITS}" '{"message":"x"}')"
run_check "${D}" ACTOR="${BOT}"
if [ "${RC}" -ne 0 ]; then ok; else bad "unparsable files passed: ${OUT}"; fi
D="$(fixture empty-files "${BOT_PR}" "${BOT_COMMITS}" '[]')"
run_check "${D}" ACTOR="${BOT}"
if [ "${RC}" -ne 0 ]; then ok; else bad "empty file list passed: ${OUT}"; fi

# 2k. A control character in a filename fails closed (no line-splitting).
D="$(fixture ctl "${BOT_PR}" "${BOT_COMMITS}" '[{"filename":"docs/a\nterraform-ish"}]')"
run_check "${D}" ACTOR="${BOT}"
if [ "${RC}" -ne 0 ]; then ok; else bad "control-char filename passed: ${OUT}"; fi

# 2l. Label failure is best-effort: still fails the check, with a warning.
D="$(fixture label-err "${BOT_PR}" "${BOT_COMMITS}" "${TF_FILES}")"
run_check "${D}" ACTOR="${BOT}" STUB_FAIL=label
if [ "${RC}" -ne 0 ] && grep -q 'Could not apply' <<<"${OUT}"; then ok; else bad "label error: rc=${RC} ${OUT}"; fi

# 2m. Argument validation: a non-numeric PR number is refused before any call.
set +e
OUT="$(env -i PATH="${STUB}:${PATH}" FIXTURES="${WORK}/human" bash "${GUARD}" check octo-org/octo-repo '42;id' 2>&1)"
RC=$?
set -e
if [ "${RC}" -ne 0 ] && grep -q 'invalid PR number' <<<"${OUT}"; then ok; else bad "bad PR number: rc=${RC} ${OUT}"; fi

# 2n. The bot login. An empty or malformed one fails closed before any API
# call, for a HUMAN pull request too: a login that can match nothing would
# otherwise pass every App pull request as "not App-attributed".
D="$(fixture login "${HUMAN_PR}" "${HUMAN_COMMITS}" "${SAFE_FILES}")"
run_check "${D}" ACTOR=some-human BOT_LOGIN=
if [ "${RC}" -ne 0 ] && grep -q 'no bot login configured' <<<"${OUT}"; then ok; else bad "empty bot login: rc=${RC} ${OUT}"; fi
for BAD_LOGIN in 'unattended-agent' 'Unattended-Agent[bot]' 'unattended agent[bot]' \
  'unattended-agent[bot] ' '[bot]' 'unattended-agent[BOT]' '-agent[bot]' 'agent-[bot]' \
  'unattended_agent[bot]' 'unattended-agent[bot][bot]'; do
  run_check "${D}" ACTOR=some-human BOT_LOGIN="${BAD_LOGIN}"
  if [ "${RC}" -ne 0 ] && grep -q 'does not look like' <<<"${OUT}"; then ok; else bad "malformed bot login '${BAD_LOGIN}' accepted: rc=${RC} ${OUT}"; fi
done
if [ ! -s "${D}/calls.log" ]; then ok; else bad "an API call was made before the bot login was validated"; fi
for GOOD_LOGIN in 'a[bot]' 'my-app-2[bot]' '0x[bot]'; do
  run_check "${D}" ACTOR=some-human BOT_LOGIN="${GOOD_LOGIN}"
  if [ "${RC}" -eq 0 ]; then ok; else bad "well-formed bot login '${GOOD_LOGIN}' refused: rc=${RC} ${OUT}"; fi
done

echo "unattended-path-guard: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
