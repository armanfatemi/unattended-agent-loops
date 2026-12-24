#!/usr/bin/env bash
# scripts/lib/loop-guardrails-action.sh
#
# Entry point of the root action.yml (docs/guardrails-action.md). Runs the
# guardrail scripts that sit next to this file against the repository in the
# current directory, which is the caller's checkout.
#
# Inputs, through the environment; unset or empty means the default:
#   WORKFLOWS_PATH        .github/workflows
#   FORBIDDEN_NAMES_PATH  .github/unattended-forbidden-names; a path given
#                         here must exist
#   CHECK_PINS            `true` (default) or `false`
#
# Every check runs even if an earlier one failed, so one push shows every
# finding. Exit 0 when all of them pass, 1 otherwise.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIR="${WORKFLOWS_PATH:-.github/workflows}"
FAILED=0

echo "::group::Loop guardrails"
if [ -n "${FORBIDDEN_NAMES_PATH:-}" ]; then
  bash "${HERE}/loop-guardrails.sh" "${DIR}" "${FORBIDDEN_NAMES_PATH}" || FAILED=1
else
  bash "${HERE}/loop-guardrails.sh" "${DIR}" || FAILED=1
fi
echo "::endgroup::"

# The containment assertions read the runtime itself. A repository that calls
# a remote runtime has no copy to read; the SHA pin is its control.
echo "::group::Agent containment"
if [ -f "${DIR%/}/agent-loop.yml" ]; then
  bash "${HERE}/actionlint-containment-assertions.sh" \
    "${DIR%/}/agent-loop.yml" .github/unattended-egress-burn-in-until || FAILED=1
else
  echo "No vendored agent-loop.yml in ${DIR}: containment assertions skipped."
fi
echo "::endgroup::"

echo "::group::Pinned actions and container images"
case "${CHECK_PINS:-true}" in
  true)
    if [ -d .github/actions ]; then
      bash "${HERE}/check-pins.sh" "${DIR}" .github/actions || FAILED=1
    else
      bash "${HERE}/check-pins.sh" "${DIR}" || FAILED=1
    fi
    ;;
  false) echo "Pin check skipped (check-pins: false)." ;;
  *)
    echo "::error::The check-pins input must be \`true\` or \`false\`."
    FAILED=1
    ;;
esac
echo "::endgroup::"

exit "${FAILED}"
