#!/usr/bin/env bash
# scripts/lib/new-loop.test.sh
#
# Unit test for scripts/new-loop.sh in throwaway git repositories, with a stub
# `gh` that only records that it was called. No network. Exits non-zero on any
# failure. Run from anywhere:
#   bash scripts/lib/new-loop.test.sh

set -euo pipefail
set +x

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NEW_LOOP="${HERE}/../new-loop.sh"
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
export GH_CALLED="${WORK}/gh-called"
cat > "${STUB}/gh" <<'STUBEOF'
#!/usr/bin/env bash
echo "$*" >> "${GH_CALLED}"
STUBEOF
chmod +x "${STUB}/gh"

OUT="${WORK}/out"
SHA=0123456789abcdef0123456789abcdef01234567
REPO_DIR=""
N=0
# fresh [no-runtime]: a new empty repository, by default with a runtime in it.
fresh() {
  N=$((N + 1))
  REPO_DIR="${WORK}/repo ${N}"
  mkdir -p "${REPO_DIR}/.github/workflows" "${REPO_DIR}/sub"
  git init -q "${REPO_DIR}"
  [ "${1:-}" = no-runtime ] || : > "${REPO_DIR}/.github/workflows/agent-loop.yml"
}
run() { (cd "${REPO_DIR}/${CD:-}" && PATH="${STUB}:${PATH}" bash "${NEW_LOOP}" "$@") > "${OUT}" 2>&1; }
files() { (cd "${REPO_DIR}" && find .github .claude -type f 2> /dev/null | grep -v agent-loop.yml || true); }
has() { if grep -qF -- "$2" "$1"; then ok; else bad "$(basename "$1") lacks: $2"; fi; }
# Lines that are not comments.
code() { grep -vE '^[[:space:]]*#' "$1"; }
lacks_code() { if code "$1" | grep -qE -- "$2"; then bad "$(basename "$1") has: $2"; else ok; fi; }

# --- 1. the local form ------------------------------------------------------
fresh
if run nightly-docs; then ok; else bad "nightly-docs: $(cat "${OUT}")"; fi
WF="${REPO_DIR}/.github/workflows/loop-nightly-docs.yml"
PROMPT="${REPO_DIR}/.claude/loop-prompts/nightly-docs.md"
if [ -f "${WF}" ] && [ -f "${PROMPT}" ]; then ok; else bad "files not created"; fi
has "${WF}" '    uses: ./.github/workflows/agent-loop.yml'
has "${WF}" 'loop_name: nightly-docs'
has "${WF}" 'prompt_path: .claude/loop-prompts/nightly-docs.md'
has "${WF}" '  workflow_dispatch:'
has "${WF}" '  # schedule:'
lacks_code "${WF}" 'schedule|cron'
lacks_code "${WF}" 'environment|inherit|write|pull_request:|push:'
for S in ANTHROPIC_API_KEY UNATTENDED_AGENT_APP_ID UNATTENDED_AGENT_PRIVATE_KEY; do
  has "${WF}" "      ${S}: \${{ secrets.${S} }}"
done
if [ "$(code "${WF}" | grep -c 'permissions:')" = 2 ]; then ok; else bad "want a workflow and a job permissions block"; fi
if grep -q '__[A-Z]*__' "${WF}" "${PROMPT}"; then bad "a placeholder was left in"; else ok; fi

# The prompt has the four parts, the ledger steps, and stops while unedited.
# shellcheck disable=SC2016 # literal backticks
has "${PROMPT}" '**Loop identity (ledger `loop` field): `nightly-docs`**'
for H in '## What to do' '## Backpressure' '## Stop conditions'; do has "${PROMPT}" "${H}"; done
has "${PROMPT}" 'scripts/lib/loop-ledger-append.sh .loop-ledger-entry.json'
has "${PROMPT}" 'Never merge anything'
has "${PROMPT}" '--label unattended --label nightly-docs'
has "${PROMPT}" 'TODO'
if grep -o '{"ts".*}' "${PROMPT}" | jq -e '.loop == "nightly-docs"' > /dev/null; then ok; else bad "ledger example is not JSON"; fi

# Next steps are printed, not run.
has "${OUT}" 'gh label create nightly-docs'
has "${OUT}" 'scripts/doctor.sh'
if [ -e "${GH_CALLED}" ]; then bad "gh was run: $(cat "${GH_CALLED}")"; else ok; fi

# --- 2. the remote form -----------------------------------------------------
fresh no-runtime
if run triage --remote "${SHA}"; then ok; else bad "--remote: $(cat "${OUT}")"; fi
has "${REPO_DIR}/.github/workflows/loop-triage.yml" \
  "    uses: armanfatemi/unattended-agent-loops/.github/workflows/agent-loop.yml@${SHA}"
lacks_code "${REPO_DIR}/.github/workflows/loop-triage.yml" 'uses: \./'
fresh no-runtime
if run --remote "${SHA}" triage; then ok; else bad "--remote before the name"; fi

reject() {
  fresh "${RUNTIME:-}"
  if run "$@"; then bad "should be refused: $*"; elif [ -n "$(files)" ]; then bad "files written for a refused call: $*"; else ok; fi
}
RUNTIME=no-runtime reject triage
has "${OUT}" '--remote'
reject x --remote
reject x --remote main
reject x --remote v1.0.0
reject x --remote "${SHA%?}"
reject x --remote "${SHA}0"
reject x --remote 0123456789ABCDEF0123456789ABCDEF01234567
reject x --remote "${SHA}" --remote "${SHA}"
reject x --remote "${SHA}"$'\n'"x"

# --- 3. names ---------------------------------------------------------------
reject
reject ''
for BAD_NAME in Nightly nightly_docs nightly.docs 'nightly docs' -nightly nightly- nightly--docs 1nightly ../evil \
  a/b 'x;id' "x'y" 'é' $'a\nb' unattended unattended-violation null true --force \
  a2345678901234567890123456789012345678901234567890x; do
  reject "${BAD_NAME}"
done
reject one two
for GOOD_NAME in a a1 weekly-retro-2; do
  fresh
  if run "${GOOD_NAME}"; then ok; else bad "should be accepted: ${GOOD_NAME}"; fi
done

# --- 4. never overwrites ----------------------------------------------------
fresh
mkdir -p "${REPO_DIR}/.claude/loop-prompts"
echo mine > "${REPO_DIR}/.claude/loop-prompts/docs.md"
if run docs; then bad "overwrote a prompt"; else ok; fi
if [ "$(files)" = .claude/loop-prompts/docs.md ] && [ "$(cat "${REPO_DIR}/.claude/loop-prompts/docs.md")" = mine ]; then ok; else bad "existing prompt changed, or a workflow was written"; fi
for EXT in yml yaml; do
  fresh
  echo mine > "${REPO_DIR}/.github/workflows/loop-docs.${EXT}"
  if run docs; then bad "overwrote loop-docs.${EXT}"; else ok; fi
  if [ "$(files)" = ".github/workflows/loop-docs.${EXT}" ]; then ok; else bad "a prompt was written beside loop-docs.${EXT}"; fi
done
fresh
ln -s "${WORK}/elsewhere" "${REPO_DIR}/.github/workflows/loop-docs.yml"
if run docs || [ -e "${WORK}/elsewhere" ]; then bad "wrote through a dangling symlink"; else ok; fi

# --- 5. where it writes -----------------------------------------------------
fresh
if CD=sub run docs && [ -f "${REPO_DIR}/.github/workflows/loop-docs.yml" ]; then ok; else bad "should write at the repository root"; fi
REPO_DIR="${WORK}/plain"
mkdir -p "${REPO_DIR}"
if GIT_CEILING_DIRECTORIES="${WORK}" run docs; then bad "should refuse outside a git repository"; else ok; fi

fresh
if run --help && grep -q -- '--remote' "${OUT}"; then ok; else bad "--help"; fi

echo "new-loop: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
