#!/usr/bin/env bash
# scripts/lib/check-pins.test.sh
#
# Unit test for scripts/lib/check-pins.sh with fixture files in a temp dir,
# plus a run against this repository's own workflows and actions.
# Exits non-zero on any failure. Run from anywhere:
#   bash scripts/lib/check-pins.test.sh

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${HERE}/../.." && pwd)"
CHECK="${HERE}/check-pins.sh"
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
DIGEST="sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667"
REPO="${WORK}/repo"
WF=".github/workflows/ci.yml"
fresh() {
  rm -rf "${REPO}"
  mkdir -p "${REPO}/.github/workflows"
}

run() {
  set +e
  OUT="$(cd "${REPO}" && bash "${CHECK}" "$@" 2>&1)"
  RC=$?
  set -e
}

# pinned <line>: a file whose second line is <line> passes.
pinned() {
  fresh
  printf 'jobs:\n%s\n' "$1" >"${REPO}/${WF}"
  run
  if [ "${RC}" -eq 0 ] && ! grep -qF '::error' <<<"${OUT}"; then ok
  else bad "want clean [$1], got rc=${RC}: ${OUT}"
  fi
}

# unpinned <action|image> <line>: exactly one annotation, of that kind, on
# line 2, so a case cannot pass because the other rule fired.
unpinned() {
  local msg='Action is not pinned to a 40-hex commit SHA' n
  if [ "$1" = image ]; then msg='Container image is not pinned by digest'; fi
  fresh
  printf 'jobs:\n%s\n' "$2" >"${REPO}/${WF}"
  run
  n="$(grep -c '^::error file=' <<<"${OUT}" || true)"
  if [ "${RC}" -eq 1 ] && [ "${n}" -eq 1 ] && grep -qF -- "::error file=${WF},line=2::${msg}" <<<"${OUT}"; then ok
  else bad "want one $1 finding [$2], got rc=${RC}: ${OUT}"
  fi
}

# ---- 1. actions --------------------------------------------------------------
pinned "      - uses: actions/checkout@${SHA} # v7.0.1"
pinned "        uses: actions/checkout@${SHA}"
pinned "      - uses: \"actions/checkout@${SHA}\""
pinned "      - uses: 'actions/checkout@${SHA}'"
pinned "      - \"uses\": actions/checkout@${SHA}"
pinned "      - { uses: actions/checkout@${SHA}, with: {} }"
pinned "      - {uses: actions/checkout@${SHA}}"
pinned "      - { name: x, \"uses\": \"actions/checkout@${SHA}\" }"
pinned "    uses: owner/repo/.github/workflows/agent-loop.yml@${SHA}"
pinned '      - uses: ./.github/actions/setup-environment'
pinned '      - uses: ./'
pinned '      - uses: "./"'
pinned '      - { uses: ./ }'
pinned '      # - uses: actions/checkout@v7'
pinned '      # - { uses: actions/checkout@v7 }'

unpinned action '      - uses: actions/checkout@v7'
unpinned action '        uses: actions/checkout@main'
unpinned action '      - uses: "actions/checkout@v7"'
unpinned action "      - uses: 'actions/checkout@v7'"
unpinned action '      - uses: actions/checkout'
unpinned action "      - uses: actions/checkout@v7 # ${SHA}"
unpinned action "      - uses: actions/checkout@${SHA%?}"
unpinned action "      - uses: actions/checkout@${SHA}0"
unpinned action '      - "uses": actions/checkout@v7'
unpinned action "      - 'uses' : actions/checkout@v7"
unpinned action '      - { uses: actions/checkout@v7 }'
unpinned action '      - { name: x, "uses": "actions/checkout@v7" }'
unpinned action "  a: { b: { uses: x/y@${SHA} }, c: { uses: x/y@v1 } }"
unpinned action "      - { uses: actions/checkout@v7 } # uses: ./"
unpinned action '    uses: owner/repo/.github/workflows/agent-loop.yml@main'
unpinned action '        uses:'

# ---- 2. container images -------------------------------------------------------
pinned "    container: node:24@${DIGEST}"
pinned "        image: \"postgres:18@${DIGEST}\""
pinned "      LINT_IMAGE: rhysd/actionlint:1.7.12@${DIGEST}"
pinned "            rhysd/actionlint:1.7.12@${DIGEST} -color"
pinned "    services: { db: { image: postgres:18@${DIGEST} } }"
pinned '    # image: postgres:18'
pinned '    # services: { db: { image: postgres:18 } }'

unpinned image '    container: node:24'
unpinned image '        image: postgres:18'
unpinned image '        image: "postgres:18"'
unpinned image '        "image": postgres:18'
unpinned image "    'container' : node:24"
unpinned image '      LINT_IMAGE: rhysd/actionlint:1.7.12'
unpinned image '            rhysd/actionlint:1.7.12 -color'
unpinned image '    services: { db: { image: postgres:18 } }'
unpinned image '  a: { runs-on: x, "container": "node:24" }'
unpinned image '      # an image reference in a comment counts: docker://alpine:3'

# `uses: docker://` is refused by both rules without a digest, and by the
# first one even with a digest: only a commit SHA satisfies it.
fresh
printf 'jobs:\n      - uses: docker://alpine:3\n' >"${REPO}/${WF}"
run
if [ "${RC}" -eq 1 ] && [ "$(grep -c '^::error file=' <<<"${OUT}")" -eq 2 ]; then ok; else bad "docker:// without a digest: rc=${RC}: ${OUT}"; fi
unpinned action "      - uses: docker://alpine:3@${DIGEST}"

# ---- which files are read --------------------------------------------------------
fresh
mkdir -p "${REPO}/.github/actions/a/b"
echo '    - uses: x/y@v1' >"${REPO}/.github/actions/a/b/action.yml"
run
if [ "${RC}" -eq 1 ] && grep -qF '::error file=.github/actions/a/b/action.yml,line=1::' <<<"${OUT}"; then ok
else bad "local actions are read, nested ones too: rc=${RC}: ${OUT}"; fi
fresh
echo '    - uses: x/y@v1' >"${REPO}/action.yml"
run action.yml
if [ "${RC}" -eq 1 ] && grep -qF '::error file=action.yml,line=1::' <<<"${OUT}"; then ok; else bad "a single file argument: rc=${RC}: ${OUT}"; fi
run ./.github/workflows/ ./action.yml
if [ "${RC}" -eq 1 ] && grep -qF '::error file=action.yml,line=1::' <<<"${OUT}"; then ok; else bad "leading ./ is dropped: rc=${RC}: ${OUT}"; fi
run .github/workflows nowhere
if [ "${RC}" -eq 1 ] && grep -qF '::error::nowhere' <<<"${OUT}"; then ok; else bad "a missing argument must fail: rc=${RC}: ${OUT}"; fi
rm -rf "${REPO}/.github"
run
if [ "${RC}" -eq 1 ] && grep -qF '::error::.github/workflows' <<<"${OUT}"; then ok; else bad "no workflows directory must fail: rc=${RC}: ${OUT}"; fi
if [ "$(id -u)" -ne 0 ]; then
  fresh
  echo 'x: y' >"${REPO}/${WF}"
  chmod 000 "${REPO}/${WF}"
  run
  if [ "${RC}" -eq 1 ] && grep -qF 'could not be read' <<<"${OUT}"; then ok; else bad "an unreadable file must fail: rc=${RC}: ${OUT}"; fi
  chmod 600 "${REPO}/${WF}"
fi

fresh
printf -- '- uses: x/y@v1\n- uses: x/z@v1\n  image: a:1\n' >"${REPO}/${WF}"
run
if [ "${RC}" -eq 1 ] && grep -qF '::error::3 unpinned' <<<"${OUT}"; then ok; else bad "every finding is reported: rc=${RC}: ${OUT}"; fi

# ---- the real repository -----------------------------------------------------------
set +e
OUT="$(cd "${REPO_ROOT}" && bash "${CHECK}" .github/workflows .github/actions action.yml 2>&1)"
RC=$?
set -e
if [ "${RC}" -eq 0 ]; then ok; else bad "this repository: rc=${RC}: ${OUT}"; fi

echo "check-pins: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
