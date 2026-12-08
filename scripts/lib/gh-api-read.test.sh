#!/usr/bin/env bash
# scripts/lib/gh-api-read.test.sh
#
# Unit test for scripts/lib/gh-api-read.sh against a stub `gh` that records
# its argv. Exits non-zero on any failure. Run from anywhere:
#   bash scripts/lib/gh-api-read.test.sh

set -euo pipefail
set +x

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
READ="${HERE}/gh-api-read.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

STUB="${WORK}/bin"
mkdir -p "${STUB}"
cat > "${STUB}/gh" <<'STUBEOF'
#!/usr/bin/env bash
# Records one argument per line so the test can compare argv exactly, and
# dumps its environment. Paths are baked in: the wrapper runs gh under
# `env -i`, so no test variable reaches the stub.
printf '%s\n' "$@" > "__ARGV__"
/usr/bin/env > "__ENVF__"
STUBEOF
ARGV_FILE="${WORK}/argv"
ENV_FILE="${WORK}/env"
sed -i.bak -e "s#__ARGV__#${ARGV_FILE}#" -e "s#__ENVF__#${ENV_FILE}#" "${STUB}/gh"
chmod +x "${STUB}/gh"

# The wrapper reads the repository from GITHUB_REPOSITORY. The dot in the
# name is deliberate: it must be matched literally, not as a regex wildcard.
export GITHUB_REPOSITORY=octo-org/octo.repo
R=repos/octo-org/octo.repo

run() {
  rm -f "${ARGV_FILE:?}"
  PATH="${STUB}:${PATH}" bash "${READ}" "$@" > /dev/null 2>&1
}
# expect_argv "<expected argv, newline-separated>" <args...>
expect_argv() {
  local want="$1"
  shift
  if ! run "$@"; then
    bad "expected success: $*"
    return
  fi
  local got
  got="$(cat "${ARGV_FILE}")"
  if [ "${got}" = "${want}" ]; then ok; else bad "argv for '$*': want [${want//$'\n'/ }] got [${got//$'\n'/ }]"; fi
}
expect_reject() {
  if run "$@"; then
    bad "expected rejection: $*"
  elif [ -e "${ARGV_FILE}" ]; then
    bad "gh was invoked for a rejected call: $*"
  else
    ok
  fi
}

# --- 1. accepted reads always become `gh api --method GET <endpoint> …` -----
expect_argv $'api\n--method\nGET\n'"${R}/pulls/12/comments" "${R}/pulls/12/comments"
expect_argv $'api\n--method\nGET\n'"${R}/pulls/12/reviews"$'\n--jq=.[].state' "${R}/pulls/12/reviews" --jq '.[].state'
expect_argv $'api\n--method\nGET\n'"${R}/contents/package.json?ref=abc123"$'\n--jq=.content' "${R}/contents/package.json?ref=abc123" --jq .content
expect_argv $'api\n--method\nGET\n'"${R}/compare/main...feature-x"$'\n--jq=.status' "${R}/compare/main...feature-x" --jq .status
expect_argv $'api\n--method\nGET\n'"${R}/commits/abc"$'\n--paginate' "${R}/commits/abc" --paginate
expect_argv $'api\n--method\nGET\n'"${R}/issues/5/comments"$'\n--jq=.[].body\n--paginate' "${R}/issues/5/comments" --paginate --jq '.[].body'
# A jq expression that begins with `-` stays a value, never a flag.
expect_argv $'api\n--method\nGET\n'"${R}/pulls/1"$'\n--jq=-1' "${R}/pulls/1" --jq -1

# --- 2. write flags and anything else are rejected --------------------------
expect_reject "${R}/pulls/1/merge" -X PUT
expect_reject -X PUT "${R}/pulls/1/merge"
expect_reject "${R}/pulls/1/reviews" --method POST
expect_reject "${R}/pulls/1/reviews" --method=POST
expect_reject "${R}/pulls/1/reviews" -f event=APPROVE
expect_reject "${R}/issues/1/comments" -f body=x
expect_reject "${R}/issues/1/comments" -F body=x
expect_reject "${R}/issues/1/comments" --field body=x
expect_reject "${R}/issues/1/comments" --raw-field body=x
expect_reject "${R}/pulls/1/reviews" --input f
expect_reject "${R}/pulls/1" -H 'X-HTTP-Method-Override: PUT'
expect_reject "${R}/pulls/1" --hostname evil.example
expect_reject "${R}/pulls/1" --jq
expect_reject "${R}/pulls/1" --jq . --jq .
expect_reject "${R}/pulls/1" --paginate --paginate
expect_reject "${R}/pulls/1" "${R}/pulls/2"
expect_reject "${R}/pulls/1" --jq=.title
expect_reject

# --- 3. endpoints outside the allowlist -------------------------------------
expect_reject repos/other/repo/pulls/1
expect_reject repos/octo-org/octo.repo-fork/pulls/1
expect_reject repos/octo-org/octoXrepo/pulls/1
expect_reject "${R}/actions/secrets"
expect_reject "${R}/git/refs/heads/main"
expect_reject "${R}"
expect_reject "${R}/pulls"
expect_reject "/${R}/pulls/1"
expect_reject user
expect_reject graphql
expect_reject "${R}/pulls/../../../user"
expect_reject "${R}/pulls/1/.."
expect_reject "${R}/contents/%2e%2e/x"
expect_reject "${R}/contents/a%2Fb"
expect_reject "${R}/pulls/1 extra"
expect_reject "${R}/pulls/1;id"
expect_reject "${R}/pulls/1"$'\n'"x"
expect_reject "https://api.github.com/${R}/pulls/1"

# --- 4. --jq may not reach env / stdin / stderr ------------------------------
expect_reject "${R}/pulls/1" --jq env
expect_reject "${R}/pulls/1" --jq '$ENV'
expect_reject "${R}/pulls/1" --jq '$ENV.GH_TOKEN'
expect_reject "${R}/pulls/1" --jq '.a|env'
expect_reject "${R}/pulls/1" --jq '.a | env.HOME'
expect_reject "${R}/pulls/1" --jq 'input'
expect_reject "${R}/pulls/1" --jq '[inputs]'
expect_reject "${R}/pulls/1" --jq '.a|debug'
expect_reject "${R}/pulls/1" --jq 'stderr'
expect_reject "${R}/pulls/1" --jq '$__loc__'
expect_reject "${R}/pulls/1" --jq '$__prog_name'
expect_reject "${R}/pulls/1" --jq '$__prog_args'
expect_argv $'api\n--method\nGET\n'"${R}/contents/a"$'\n--jq=.content' "${R}/contents/a" --jq .content
expect_argv $'api\n--method\nGET\n'"${R}/pulls/1/files"$'\n--jq=.[] | {n: .name}' "${R}/pulls/1/files" --jq '.[] | {n: .name}'
expect_argv $'api\n--method\nGET\n'"${R}/pulls/1"$'\n--jq=.environment, .input_url' "${R}/pulls/1" --jq '.environment, .input_url'

# --- 5. gh sees only the minimal environment --------------------------------
rm -f "${ENV_FILE:?}"
if env GH_TOKEN=ghs_fake ANTHROPIC_API_KEY=sk-fake TRACKER_API_TOKEN=tracker-fake GH_HOST=github.com \
  PATH="${STUB}:${PATH}" bash "${READ}" "${R}/pulls/1" > /dev/null 2>&1; then
  # PWD/SHLVL are set by the stub's own bash, not inherited.
  GOT_ENV="$(sort "${ENV_FILE}" | grep -Ev '^(_|PWD|SHLVL|OLDPWD)=' | sed 's/=.*//' | tr '\n' ' ')"
  WANT_ENV="GH_HOST GH_TOKEN HOME PATH "
  if [ "${GOT_ENV}" = "${WANT_ENV}" ]; then ok; else bad "gh environment: want [${WANT_ENV}] got [${GOT_ENV}]"; fi
  if grep -q '^PATH=/usr/bin:/bin$' "${ENV_FILE}"; then ok; else bad "gh PATH not sanitised"; fi
  if grep -q 'sk-fake\|tracker-fake' "${ENV_FILE}"; then bad "a secret reached gh's environment"; else ok; fi
else
  bad "env-dump call failed"
fi
rm -f "${ENV_FILE:?}"
if env -u GH_TOKEN GITHUB_TOKEN=gho_fake PATH="${STUB}:${PATH}" bash "${READ}" "${R}/pulls/1" > /dev/null 2>&1 \
  && grep -q '^GITHUB_TOKEN=gho_fake$' "${ENV_FILE}" && ! grep -q '^GH_TOKEN=' "${ENV_FILE}"; then
  ok
else
  bad "GITHUB_TOKEN fallback not passed when GH_TOKEN is unset"
fi

# --- 6. the repository slug comes from GITHUB_REPOSITORY, and only a slug ---
for BAD_SLUG in '' 'octo-org' 'octo-org/octo.repo/extra' 'octo-org/octo repo' '../octo.repo' 'octo-org/.*' \
  'octo-org/..' 'octo.org/octo.repo'; do
  rm -f "${ARGV_FILE:?}"
  if GITHUB_REPOSITORY="${BAD_SLUG}" PATH="${STUB}:${PATH}" bash "${READ}" "${R}/pulls/1" > /dev/null 2>&1; then
    bad "GITHUB_REPOSITORY='${BAD_SLUG}' should be refused"
  elif [ -e "${ARGV_FILE}" ]; then
    bad "gh was invoked with GITHUB_REPOSITORY='${BAD_SLUG}'"
  else
    ok
  fi
done
rm -f "${ARGV_FILE:?}"
if env -u GITHUB_REPOSITORY PATH="${STUB}:${PATH}" bash "${READ}" "${R}/pulls/1" > /dev/null 2>&1; then
  bad "an unset GITHUB_REPOSITORY should be refused"
else
  ok
fi
# A repository whose name starts with a dot (`.github`) is a valid slug.
rm -f "${ARGV_FILE:?}"
if GITHUB_REPOSITORY=octo-org/.github PATH="${STUB}:${PATH}" bash "${READ}" repos/octo-org/.github/pulls/1 > /dev/null 2>&1 \
  && [ -e "${ARGV_FILE}" ]; then
  ok
else
  bad "a dot-prefixed repository name should be accepted"
fi

echo "gh-api-read: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
