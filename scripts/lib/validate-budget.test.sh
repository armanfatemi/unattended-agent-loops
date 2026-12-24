#!/usr/bin/env bash
# scripts/lib/validate-budget.test.sh
#
# Unit test for scripts/lib/validate-budget.sh. Exits non-zero on any
# failure. Run from anywhere:
#   bash scripts/lib/validate-budget.test.sh

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

CHECK="${HERE}/validate-budget.sh"

for v in 10 0.5 0.01 2.25 7.10 99.99 100 100.00; do
  if out="$(MAX_BUDGET_USD="$v" bash "${CHECK}" 2> /dev/null)" && [ "${out}" = "$v" ]; then ok; else bad "'$v': got '${out:-}'"; fi
done

# Empty is refused and does not mean "no cap": an unset variable in the
# caller must not remove it. The rest is accepted by the CLI in part
# (`Infinity`, `1e1`), so the CLI's own check is not enough.
# shellcheck disable=SC2016 # literal test inputs
for v in '' ' ' 0 0.0 0.00 -1 +1 abc 1e1 Infinity NaN 0x10 .5 5. 1.234 01 1,5 '$5' '5 ' ' 5' '5 --model x' \
  100.01 101 1000 99999999999999999999 '$(id)' $'5\n6' $'5\n'; do
  if out="$(MAX_BUDGET_USD="$v" bash "${CHECK}" 2> "${WORK}/err")"; then
    bad "accepted '$v'"
  elif [ -n "${out}" ] || [ "$(grep -c '' "${WORK}/err")" -ne 1 ] || ! grep -q '^::error::' "${WORK}/err"; then
    bad "'$v': stdout '${out}', stderr '$(cat "${WORK}/err")'"
  else
    ok
  fi
done
if (unset MAX_BUDGET_USD; bash "${CHECK}") > /dev/null 2>&1; then bad "accepted an unset variable"; else ok; fi

echo "validate-budget: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
