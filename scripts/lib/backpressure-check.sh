#!/usr/bin/env bash
# scripts/lib/backpressure-check.sh
#
# Decides whether a loop run may start: counts the open pull requests labelled
# `unattended` and compares the count with the cap (design note L7). Run by
# the "Backpressure check" step of .github/workflows/agent-loop.yml.
#
# Usage:
#   PR_CAP='<repository variable UNATTENDED_PR_CAP>' scripts/lib/backpressure-check.sh
#
# Needs `gh` with a token that can read pull requests, and $GITHUB_OUTPUT.
# Writes `open_prs`, `cap` and `skip` (`true` at or above the cap). An unset or
# empty cap means 5, with a warning. A cap of 0 skips every run.
#
# Fails closed: exits 1 with an `::error::` line and writes no output when the
# cap is not a whole number or the count is not known. Both used to let a run
# start. `[ 50 -ge five ]` is an error, and an error inside `if` reads as
# false, which here meant "under the cap".

set -euo pipefail

die() {
  printf '::error::%s\n' "$*" >&2
  exit 1
}

DEFAULT_CAP=5
CAP="${PR_CAP:-}"
if [ -z "${CAP}" ]; then
  CAP="${DEFAULT_CAP}"
  echo "::warning::Repo variable UNATTENDED_PR_CAP is unset; falling back to ${CAP}."
fi
# Nine digits at most, so that the comparison below cannot overflow. `%q`
# keeps a line break in the value from starting a workflow command.
if ! [[ "${CAP}" =~ ^[0-9]{1,9}$ ]]; then
  die "$(printf 'The repository variable UNATTENDED_PR_CAP is %q, which is not a whole number. The run stops here, because without a usable cap it cannot tell whether the review queue is full. Set the variable to a number such as 5, or delete it.' "${CAP}")"
fi
CAP="$((10#${CAP}))"

# gh stops counting at `--limit`, so a limit below the cap would mean the cap
# is never reached.
LIMIT=100
[ "${CAP}" -le "${LIMIT}" ] || LIMIT="${CAP}"

# Drafts are included on purpose: a draft still occupies a slot in the human
# review queue.
if ! LIST="$(gh pr list --label unattended --state open --limit "${LIMIT}" --json number)"; then
  die "Could not list the open \`unattended\` pull requests (see the output of gh above). The run stops here: an unknown count is not zero."
fi
# Exactly one JSON list. Empty output, `null` or an error object is not a
# count of zero.
if ! OPEN="$(jq -es 'if length == 1 and (.[0] | type) == "array" then .[0] | length else error("not a list") end' <<< "${LIST}" 2> /dev/null)" \
  || ! [[ "${OPEN}" =~ ^[0-9]+$ ]]; then
  die "gh did not return a list of pull requests. The run stops here: an unknown count is not zero."
fi

SKIP=false
[ "${OPEN}" -lt "${CAP}" ] || SKIP=true

echo "Open \`unattended\` PRs: ${OPEN} (cap ${CAP})"
{
  echo "open_prs=${OPEN}"
  echo "cap=${CAP}"
  echo "skip=${SKIP}"
} >> "${GITHUB_OUTPUT}"
if [ "${SKIP}" = true ]; then
  echo "::notice::Backpressure cap reached (${OPEN} >= ${CAP})."
fi
