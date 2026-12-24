#!/usr/bin/env bash
# scripts/lib/backpressure-check.test.sh
#
# Unit test for scripts/lib/backpressure-check.sh, with a stub `gh`. Exits
# non-zero on any failure. Run from anywhere:
#   bash scripts/lib/backpressure-check.test.sh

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

CHECK="${HERE}/backpressure-check.sh"

# Stub gh: prints $STUB_OUT, records its arguments, exits $STUB_EXIT.
mkdir "${WORK}/bin"
cat > "${WORK}/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" > "${STUB_ARGS}"
printf '%s' "${STUB_OUT}"
exit "${STUB_EXIT}"
STUB
chmod +x "${WORK}/bin/gh"
export PATH="${WORK}/bin:${PATH}" STUB_ARGS="${WORK}/args"

prs() { jq -cn --argjson n "$1" '[range($n) | {number: (. + 1)}]'; }
# run <cap> <gh stdout> [gh exit]: sets RC; the outputs are in ${WORK}/out.
run() {
  : > "${WORK}/out"
  RC=0
  PR_CAP="$1" STUB_OUT="$2" STUB_EXIT="${3:-0}" GITHUB_OUTPUT="${WORK}/out" \
    bash "${CHECK}" > "${WORK}/log" 2>&1 || RC=$?
}
expect() { # <label> <expected outputs>
  if [ "${RC}" -eq 0 ] && [ "$(cat "${WORK}/out")" = "$2" ]; then ok; else
    bad "$1: exit ${RC}, outputs '$(cat "${WORK}/out")', log: $(cat "${WORK}/log")"
  fi
}
refused() { # <label>: non-zero, an ::error:: line, and no output at all
  if [ "${RC}" -ne 0 ] && [ ! -s "${WORK}/out" ] && grep -q '^::error::' "${WORK}/log"; then ok; else
    bad "$1: exit ${RC}, outputs '$(cat "${WORK}/out")', log: $(cat "${WORK}/log")"
  fi
}

run 5 "$(prs 0)"; expect "none open" $'open_prs=0\ncap=5\nskip=false'
run 5 "$(prs 4)"; expect "under the cap" $'open_prs=4\ncap=5\nskip=false'
run 5 "$(prs 5)"; expect "at the cap" $'open_prs=5\ncap=5\nskip=true'
run 5 "$(prs 9)"; expect "over the cap" $'open_prs=9\ncap=5\nskip=true'
run '' "$(prs 5)"; expect "unset cap falls back to 5" $'open_prs=5\ncap=5\nskip=true'
if grep -q '^::warning::' "${WORK}/log"; then ok; else bad "no warning for an unset cap"; fi
run 0 "$(prs 0)"; expect "a cap of 0 skips every run" $'open_prs=0\ncap=0\nskip=true'
run 08 "$(prs 7)"; expect "a leading zero is decimal" $'open_prs=7\ncap=8\nskip=false'

# A cap that is not a whole number must stop the run, never let it go ahead.
# shellcheck disable=SC2016 # literal test inputs
for cap in five 5.5 -1 +5 '5 5' ' 5' '5 ' 1e1 0x10 '$(id)' $'5\nskip=false' 99999999999999999999; do
  run "${cap}" "$(prs 50)"; refused "cap '${cap}'"
done

# A count that is not known must stop the run, never read as zero.
run 5 '' 1; refused "gh fails with no output"
run 5 '[]' 1; refused "gh fails after printing an empty list"
run 5 ''; refused "gh prints nothing and exits 0"
run 5 'null'; refused "gh prints null"
run 5 '{"message":"Not Found"}'; refused "gh prints an object"
run 5 '[] []'; refused "gh prints two values"
run 5 'oops'; refused "gh prints something else"

# gh must be asked for at least as many pull requests as the cap, or a large
# cap could never be reached.
run 5 "$(prs 0)"
if grep -q -- '--label unattended --state open --limit 100 ' "${WORK}/args"; then ok; else bad "gh arguments: $(cat "${WORK}/args")"; fi
run 250 "$(prs 250)"; expect "a cap over 100" $'open_prs=250\ncap=250\nskip=true'
if grep -q -- '--limit 250 ' "${WORK}/args"; then ok; else bad "gh arguments: $(cat "${WORK}/args")"; fi

echo "backpressure-check: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
