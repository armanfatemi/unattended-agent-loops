#!/usr/bin/env bash
# scripts/lib/loop-ledger-append.test.sh
#
# Unit test for scripts/lib/loop-ledger-append.sh. Exits non-zero on any
# failure. Run from anywhere:
#   bash scripts/lib/loop-ledger-append.test.sh

set -euo pipefail
set +x

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPEND="${HERE}/loop-ledger-append.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

RT="${WORK}/runner-temp"
WS="${WORK}/workspace"
mkdir -p "${RT}" "${WS}"
LEDGER="${RT}/loop-ledger.jsonl"
IN=".loop-ledger-entry.json"

# call <ledger-file> [args...] -> exit code, run from the workspace.
call() {
  local ledger="$1" code=0
  shift
  (cd "${WS}" && RUNNER_TEMP="${RT}" LOOP_LEDGER_FILE="${ledger}" bash "${APPEND}" "$@") > /dev/null 2>&1 || code=$?
  return "${code}"
}
# run <ledger-file> <input content> [args...]: writes the input file first,
# as the agent's Write tool would.
run() {
  local ledger="$1" content="$2"
  shift 2
  printf '%s' "${content}" > "${WS}/${IN}"
  call "${ledger}" "$@"
}
expect_ok() { if run "$1" "$2" "${IN}"; then ok; else bad "expected success: $3"; fi; }
expect_fail() { if run "$1" "$2" "${IN}"; then bad "expected refusal: $3"; else ok; fi; }

# --- 1. happy path: compacted onto one line each; input removed -------------
expect_ok "${LEDGER}" $'{\n  "loop": "housekeeping",\n  "outcome": "noop"\n}\n' "pretty-printed object"
if [ ! -e "${WS}/${IN}" ]; then ok; else bad "input file not removed after success"; fi
expect_ok "${LEDGER}" '{"loop":"retro","outcome":"done","prs":[1],"surprises":["{\"a\"} it'"'"'s $x"]}' "object with braces, quotes and \$"
if [ "$(wc -l < "${LEDGER}" | tr -d ' ')" = "2" ]; then ok; else bad "ledger should have 2 lines"; fi
if jq -e -s 'length == 2 and .[0].loop == "housekeeping" and .[1].prs == [1] and .[1].surprises[0] == "{\"a\"} it'"'"'s $x"' "${LEDGER}" > /dev/null; then ok; else bad "ledger content wrong: $(cat "${LEDGER}")"; fi

# --- 2. content must be exactly one JSON object; input kept on failure ------
BEFORE="$(cat "${LEDGER}")"
expect_fail "${LEDGER}" '[1,2]' "array"
if [ -e "${WS}/${IN}" ]; then ok; else bad "input file removed after a refusal"; fi
expect_fail "${LEDGER}" '"text"' "string"
expect_fail "${LEDGER}" '{"a":1}{"b":2}' "two objects"
expect_fail "${LEDGER}" '{"a":' "malformed JSON"
expect_fail "${LEDGER}" '' "empty file"
if [ "$(cat "${LEDGER}")" = "${BEFORE}" ]; then ok; else bad "a refused entry changed the ledger"; fi

# --- 3. the argument: the fixed name only -----------------------------------
for args in "" "other.json" "${WS}/${IN}" "./${IN}" "../workspace/${IN}" "${IN} extra" "-"; do
  # shellcheck disable=SC2086
  if run "${LEDGER}" '{"a":1}' ${args}; then bad "argument accepted: '${args}'"; else ok; fi
done
rm -f "${WS:?}/${IN:?}"
if call "${LEDGER}" "${IN}"; then bad "missing input accepted"; else ok; fi
printf '{"a":1}' > "${WORK}/real.json"
ln -s "${WORK}/real.json" "${WS}/${IN}"
if call "${LEDGER}" "${IN}"; then bad "symlinked input accepted"; else ok; fi
if [ -e "${WORK}/real.json" ]; then ok; else bad "symlink target was removed"; fi
rm -f "${WS:?}/${IN:?}"
mkdir "${WS}/${IN}"
if call "${LEDGER}" "${IN}"; then bad "directory input accepted"; else ok; fi
rmdir "${WS}/${IN}"
# Oversize (> 256 KiB) but valid JSON.
expect_fail "${LEDGER}" "{\"surprises\":[\"$(head -c 270000 /dev/zero | tr '\0' 'x')\"]}" "oversize input"
if [ -e "${WS}/${IN}" ]; then ok; else bad "oversize input removed"; fi
expect_ok "${LEDGER}" "{\"surprises\":[\"$(head -c 1000 /dev/zero | tr '\0' 'x')\"]}" "input under the cap"

# --- 4. the ledger must sit directly inside RUNNER_TEMP ---------------------
expect_fail "relative.jsonl" '{"a":1}' "relative ledger path"
expect_fail "${WORK}/outside.jsonl" '{"a":1}' "outside RUNNER_TEMP"
mkdir -p "${RT}/_runner_file_commands"
expect_fail "${RT}/_runner_file_commands/set_env.jsonl" '{"a":1}' "subdirectory of RUNNER_TEMP"
expect_fail "${RT}/../outside.jsonl" '{"a":1}' "'..' escape"
expect_fail "${RT}/loop-ledger.txt" '{"a":1}' "non-.jsonl name"
ln -s "${WORK}" "${RT}/linkdir"
expect_fail "${RT}/linkdir/x.jsonl" '{"a":1}' "symlinked directory"
if [ ! -e "${WORK}/x.jsonl" ]; then ok; else bad "write escaped through a symlinked directory"; fi

# --- 5. the ledger file itself must be a regular file -----------------------
: > "${WORK}/victim"
ln -s "${WORK}/victim" "${RT}/symlinked.jsonl"
expect_fail "${RT}/symlinked.jsonl" '{"a":1}' "symlinked ledger"
if [ ! -s "${WORK}/victim" ]; then ok; else bad "append followed a symlink"; fi
mkdir -p "${RT}/dir.jsonl"
expect_fail "${RT}/dir.jsonl" '{"a":1}' "directory ledger"

# --- 6. atomic rewrite: no leftovers, newline repair, concurrency -----------
if [ -z "$(find "${RT}" -maxdepth 1 -name '.loop-ledger-append.*')" ]; then ok; else bad "temp dir left in RUNNER_TEMP"; fi
printf '{"a":1}' > "${RT}/nonl.jsonl"
expect_ok "${RT}/nonl.jsonl" '{"b":2}' "existing ledger without a final newline"
if jq -e -s 'length == 2' "${RT}/nonl.jsonl" > /dev/null; then ok; else bad "line alignment lost: $(cat "${RT}/nonl.jsonl")"; fi
# GNU form first: on Linux `stat -f` means "filesystem status" and prints a
# report instead of failing, so the BSD form must be the fallback.
PERM="$(stat -c '%a' "${RT}/nonl.jsonl" 2>/dev/null || stat -f '%Lp' "${RT}/nonl.jsonl")"
if [ "${PERM}" = "600" ]; then ok; else bad "ledger mode is ${PERM}, want 600"; fi
# Two appends racing from two workspaces: whatever the interleaving, the
# ledger is valid JSONL whose every line is one complete entry (one may win
# the rename over the other; neither is ever half-written).
CONC="${RT}/conc.jsonl"
printf '{"seed":0}\n' > "${CONC}"
mkdir -p "${WORK}/ws1" "${WORK}/ws2"
printf '{"w":1}' > "${WORK}/ws1/${IN}"
printf '{"w":2}' > "${WORK}/ws2/${IN}"
(cd "${WORK}/ws1" && RUNNER_TEMP="${RT}" LOOP_LEDGER_FILE="${CONC}" bash "${APPEND}" "${IN}") > /dev/null 2>&1 &
P1=$!
(cd "${WORK}/ws2" && RUNNER_TEMP="${RT}" LOOP_LEDGER_FILE="${CONC}" bash "${APPEND}" "${IN}") > /dev/null 2>&1 &
P2=$!
wait "${P1}" || true
wait "${P2}" || true
if jq -e -s 'length >= 2 and length <= 3 and .[0].seed == 0 and (.[1:] | all(.w == 1 or .w == 2))' "${CONC}" > /dev/null 2>&1; then ok; else bad "concurrent appends corrupted the ledger: $(cat "${CONC}")"; fi
if [ ! -e "${WORK}/ws1/${IN}" ] && [ ! -e "${WORK}/ws2/${IN}" ]; then ok; else bad "inputs not removed after concurrent appends"; fi
# A symlink swapped in as the ledger is refused, and its target untouched.
: > "${WORK}/victim2"
ln -s "${WORK}/victim2" "${RT}/swapped.jsonl"
expect_fail "${RT}/swapped.jsonl" '{"a":1}' "symlinked ledger (rename path)"
if [ ! -s "${WORK}/victim2" ] && [ -L "${RT}/swapped.jsonl" ]; then ok; else bad "symlinked ledger or its target was modified"; fi
if [ -e "${WS}/${IN}" ]; then ok; else bad "input removed although the append was refused"; fi

# --- 7. environment ---------------------------------------------------------
printf '{"a":1}' > "${WS}/${IN}"
code=0
(cd "${WS}" && env -u LOOP_LEDGER_FILE RUNNER_TEMP="${RT}" bash "${APPEND}" "${IN}") > /dev/null 2>&1 || code=$?
if [ "${code}" -ne 0 ]; then ok; else bad "unset LOOP_LEDGER_FILE accepted"; fi
code=0
(cd "${WS}" && env -u RUNNER_TEMP LOOP_LEDGER_FILE="${LEDGER}" bash "${APPEND}" "${IN}") > /dev/null 2>&1 || code=$?
if [ "${code}" -ne 0 ]; then ok; else bad "unset RUNNER_TEMP accepted"; fi

# --- 8. run as the staged copy: by absolute path, read-only, no interpreter --
mkdir -p "${WORK}/guard"
cp "${APPEND}" "${WORK}/guard/loop-ledger-append.sh"
chmod 0555 "${WORK}/guard/loop-ledger-append.sh"
STAGED="${RT}/staged.jsonl"
printf '{"loop":"remote"}' > "${WS}/${IN}"
if (cd "${WS}" && RUNNER_TEMP="${RT}" LOOP_LEDGER_FILE="${STAGED}" "${WORK}/guard/loop-ledger-append.sh" "${IN}") > /dev/null 2>&1 \
  && [ "$(cat "${STAGED}")" = '{"loop":"remote"}' ] && [ ! -e "${WS}/${IN}" ]; then
  ok
else
  bad "the staged copy did not append when run directly"
fi

echo "loop-ledger-append: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
