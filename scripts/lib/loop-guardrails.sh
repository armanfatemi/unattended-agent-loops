#!/usr/bin/env bash
# scripts/lib/loop-guardrails.sh
#
# The loop guardrails of design note L8 (docs/design-notes.md): what keeps a
# workflow that runs an unattended agent out of the deploy perimeter. Run by
# the "Loop guardrails" step of .github/workflows/ci.yml, and in other
# repositories by the root action.yml (docs/guardrails-action.md).
#
# Usage, from the root of the repository to check:
#   loop-guardrails.sh [workflows-dir [forbidden-names-file]]
#
#   workflows-dir         default .github/workflows. A missing directory is a
#                         failure, so a wrong path cannot pass as "clean".
#   forbidden-names-file  default .github/unattended-forbidden-names. The
#                         default file may be missing or empty: that prints a
#                         warning. A file named here must exist.
#
# A cron-triggered workflow runs with `github.ref` set to the default branch,
# so a deployment Environment restricted to that branch does NOT exclude it.
# What keeps an unattended agent out of the deploy perimeter is that the loop
# workflows never declare an `environment:` key, never use `secrets: inherit`,
# and never name a production credential.
#
# The agent also holds the job's default token (it needs it for `gh run`
# reads), so a write scope granted to a loop caller is a write scope granted
# to the agent. Loop callers are therefore read-only, and every write goes
# through the App token. A caller must also declare a `permissions` key at
# all, because without one the token takes the repository's default grant.
#
# A caller may use a runtime in another repository. Whoever controls that
# repository can move a tag or a branch, and the runtime receives the model
# API key and the App's private key, so a remote runtime must be named by a
# full commit SHA.
#
# Checked files: agent-loop.yml, every workflow named `loop-*.yml`, and ANY
# other workflow with a `uses:` line that names agent-loop.yml, in this
# repository or a remote one. The name glob is the deny-by-default net: it
# still catches a caller whose `uses:` line is spelled in a way the grep does
# not recognise. Name your loop workflows `loop-<name>.yml`.
#
# The checks match text line by line and do not parse YAML. Design note C5
# lists what they are known to miss.
#
# Exit 0 when clean; exit 1 with `::error` lines otherwise; exit 2 on bad
# usage.

set -euo pipefail

if [ $# -gt 2 ]; then
  echo "usage: $0 [workflows-dir [forbidden-names-file]]" >&2
  exit 2
fi

# Repo-relative, with no `./` and no trailing `/`: GitHub attaches an
# annotation to a file only when the path is spelled that way.
tidy() {
  local p="${1#./}"
  while [ "${p}" != "${p%/}" ] && [ "${p}" != "/" ]; do p="${p%/}"; done
  printf '%s\n' "${p:-.}"
}
DIR="$(tidy "${1:-.github/workflows}")"
NAMES_FILE="$(tidy "${2:-.github/unattended-forbidden-names}")"
RUNTIME="${DIR}/agent-loop.yml"

if [ ! -d "${DIR}" ]; then
  echo "::error::${DIR} is not a directory, so no workflow was checked. Check out the repository first, and check the path."
  exit 1
fi
if [ $# -eq 2 ] && [ ! -f "${NAMES_FILE}" ]; then
  echo "::error::The forbidden-names file ${NAMES_FILE} does not exist."
  exit 1
fi

Q="[\"']?"

# A `uses` key naming the runtime on a non-comment line, in block or
# `{ ... }` form. Prose that merely mentions the file is not swept in. The
# comment filter reads its whole input (`> /dev/null`, not `grep -q`): under
# `pipefail` an early exit can SIGPIPE the first grep, fail the pipeline, and
# silently skip a caller.
calls_runtime() {
  grep -E "${Q}uses${Q}[[:space:]]*:.*agent-loop\.ya?ml" "$1" | grep -vE '^[[:space:]]*#' >/dev/null
}

CANDIDATES=()
if [ -f "${RUNTIME}" ]; then
  CANDIDATES+=("${RUNTIME}")
fi
for NAMED in "${DIR}"/loop-*.yml "${DIR}"/loop-*.yaml; do
  if [ -f "${NAMED}" ]; then
    CANDIDATES+=("${NAMED}")
  fi
done
for WORKFLOW in "${DIR}"/*.yml "${DIR}"/*.yaml; do
  [ -f "${WORKFLOW}" ] || continue
  # grep's "cannot read" and "no match" look the same inside an `if`.
  if [ ! -r "${WORKFLOW}" ]; then
    echo "::error file=${WORKFLOW}::The file cannot be read, so it was not checked."
    exit 1
  fi
  if calls_runtime "${WORKFLOW}"; then
    CANDIDATES+=("${WORKFLOW}")
  fi
done

if [ ${#CANDIDATES[@]} -eq 0 ]; then
  echo "No agent-loop workflow files present — nothing to check."
  exit 0
fi

DEDUPED=()
while IFS= read -r FILE; do
  [ -n "${FILE}" ] || continue
  DEDUPED+=("${FILE}")
done < <(printf '%s\n' "${CANDIDATES[@]}" | sort -u)

# Forbidden secret names: fixed strings, one per line. Anything from a `#` to
# the end of the line is a comment; blank lines are ignored.
NAMES="$(mktemp)"
trap 'rm -f "${NAMES}"' EXIT
if [ -f "${NAMES_FILE}" ]; then
  sed 's/#.*$//; s/^[[:space:]]*//; s/[[:space:]]*$//' "${NAMES_FILE}" | grep -v '^$' >"${NAMES}" || true
fi
if [ ! -s "${NAMES}" ]; then
  echo "::warning file=${NAMES_FILE}::No forbidden secret names are listed, so check 3 is not enforcing anything. List the names of your production deploy credentials."
fi

# Lines whose first non-blank character is `#`, as `grep -n` prints them.
# Every check but 3 skips those, so prose in a comment is fine.
COMMENT_RE='^[0-9]+:[[:space:]]*#'

VIOLATIONS=0
# violation <message> [matching-lines]
violation() {
  echo "::error file=${FILE}::$1"
  if [ $# -gt 1 ]; then
    # shellcheck disable=SC2001 # every line of a multi-line value
    sed 's/^/      /' <<<"$2"
  fi
  VIOLATIONS=$((VIOLATIONS + 1))
}

# unpinned_runtimes <file>: every `uses` value that names a runtime outside
# this repository without a full commit SHA, one per line. Each value on a
# line is judged by itself, so neither a pinned neighbour in a `{ ... }`
# mapping nor a SHA in a trailing comment can vouch for it. A YAML tag or
# anchor before the value is skipped over.
unpinned_runtimes() {
  local key="${Q}uses${Q}[[:space:]]*:[[:space:]]*([&!][^[:space:]]*[[:space:]]+)*${Q}"
  { grep -vE '^[[:space:]]*#' "$1" || true; } \
    | { grep -oE "${key}[^[:space:],}\"']+" || true; } \
    | sed -E "s/^${key}//" \
    | { grep -E 'agent-loop\.ya?ml' || true; } \
    | { grep -vE '^\./|@[0-9a-f]{40}$' || true; }
}

for FILE in "${DEDUPED[@]}"; do
  echo "checking ${FILE}"

  # 1. No `environment` key, quoted or not, at the start of a line or inside
  #    a `{ ... }` mapping.
  if MATCHES="$(grep -nE "(^|[{,])[[:space:]]*(-[[:space:]]+)?${Q}environment${Q}[[:space:]]*:" "${FILE}" | grep -vE "${COMMENT_RE}")"; then
    violation "Declares an \`environment:\` key. A cron-triggered workflow runs against the default branch, so a deployment Environment does not exclude it: this would put an unattended agent inside the deploy perimeter." "${MATCHES}"
  fi

  # 2. No `secrets: inherit`, quoted or not, anywhere on a non-comment line.
  if MATCHES="$(grep -nE "${Q}secrets${Q}[[:space:]]*:[[:space:]]*${Q}inherit" "${FILE}" | grep -vE "${COMMENT_RE}")"; then
    violation "Uses \`secrets: inherit\`. Enumerate the exact secrets this loop needs: inherit hands an unattended run the whole secret store." "${MATCHES}"
  fi

  # 3. No production credential name anywhere, comments included.
  #    Case-insensitive, because secret names are.
  if [ -s "${NAMES}" ] && MATCHES="$(grep -niFf "${NAMES}" "${FILE}")"; then
    violation "Mentions a name listed in ${NAMES_FILE}. No unattended loop may hold, or be one edit away from holding, a production write credential." "${MATCHES}"
  fi

  # 4. No write scope on the default token: `<scope>: write`, `write-all`,
  #    block or `{ ... }` form. And, on every file but the runtime itself, a
  #    `permissions` key at all: without one the token takes the repository's
  #    default grant, which may be read-write. (A reusable workflow's token is
  #    bounded by its caller's, so the runtime declares none. A file that
  #    calls a runtime is a caller, whatever its name.)
  if { [ "${FILE}" != "${RUNTIME}" ] || calls_runtime "${FILE}"; } \
    && ! grep -nE "(^|[{,])[[:space:]]*${Q}permissions${Q}[[:space:]]*:" "${FILE}" | grep -vE "${COMMENT_RE}" >/dev/null; then
    violation "Declares no \`permissions\` key. Without one the default token takes the repository's default grant, which may be read-write, and that token is in the agent's environment. Give the calling job an explicit read-only \`permissions:\` block."
  fi
  if MATCHES="$(grep -nE ":[[:space:]]*${Q}write(-all)?${Q}[[:space:]]*([,}#]|\$)" "${FILE}" | grep -vE "${COMMENT_RE}")"; then
    violation "Grants a write scope to the default token. That token is in the agent's environment, so the agent would hold the scope (and \`actions: write\` would let it dispatch workflows). Loop callers are read-only; writes go through the App token." "${MATCHES}"
  fi

  # 5. A runtime in another repository is named by a 40-hex commit SHA.
  MATCHES="$(unpinned_runtimes "${FILE}")"
  if [ -n "${MATCHES}" ]; then
    violation "Calls a remote agent-loop runtime that is not pinned to a 40-hex commit SHA. Whoever controls that repository could move the ref, and the runtime receives this loop's secrets. Use \`owner/repo/.github/workflows/agent-loop.yml@<sha> # vX.Y.Z\`." "${MATCHES}"
  fi
done

if [ "${VIOLATIONS}" -gt 0 ]; then
  echo "::error::${VIOLATIONS} loop guardrail violation(s). See docs/design-notes.md, L8, in armanfatemi/unattended-agent-loops."
  exit 1
fi
echo "Loop guardrails clean (${#DEDUPED[@]} file(s) checked)."
