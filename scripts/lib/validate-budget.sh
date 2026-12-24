#!/usr/bin/env bash
# scripts/lib/validate-budget.sh
#
# Validates the `max_budget_usd` input of .github/workflows/agent-loop.yml, in
# the `preflight` job, before the agent job passes it to the CLI as
# `--max-budget-usd` (design note L9).
#
# Usage:
#   MAX_BUDGET_USD='<amount>' scripts/lib/validate-budget.sh
#
# Prints the amount and exits 0, or prints one `::error::` line to stderr and
# exits 1 with nothing on stdout.
#
# Accepted: a plain decimal from 0.01 to 100 with at most two decimals. The
# CLI's own check is looser: it takes `Infinity`, which is no cap at all, and
# `1e1`. Empty is refused and does not mean "no cap", so an unset variable in
# the caller cannot remove it. The upper bound is there to catch a slip such
# as 1000 for 10.00; a run is an hour at most.

set -euo pipefail
export LC_ALL=C

AMOUNT="${MAX_BUDGET_USD:-}"
if [[ "${AMOUNT}" =~ ^(0|[1-9][0-9]{0,2})(\.([0-9]{1,2}))?$ ]]; then
  CENTS="${BASH_REMATCH[3]:-0}"
  [ "${#CENTS}" -eq 2 ] || CENTS="${CENTS}0"
  TOTAL="$((BASH_REMATCH[1] * 100 + 10#${CENTS}))"
  if [ "${TOTAL}" -ge 1 ] && [ "${TOTAL}" -le 10000 ]; then
    echo "${AMOUNT}"
    exit 0
  fi
fi
printf '::error::Invalid max_budget_usd %q: want an amount in US dollars from 0.01 to 100 with at most two decimals, such as 10 or 2.50. Leave the input out to get the default cap.\n' "${AMOUNT}" >&2
exit 1
