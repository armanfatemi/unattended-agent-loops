#!/usr/bin/env bash
# scripts/lib/run-metrics.test.sh
#
# Unit test for scripts/lib/run-metrics.sh. The result events are cut down
# from what CLI 2.1.223 printed against a stub API. Exits non-zero on any
# failure. Run from anywhere:
#   bash scripts/lib/run-metrics.test.sh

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

METRICS="${HERE}/run-metrics.sh"
STREAM="${WORK}/stream"
OUT="${WORK}/run-metrics.json"
export LOOP_NAME=smoke RUN_URL=https://github.com/o/r/actions/runs/1

# result <jq update>: a successful run's result event, changed as told.
result() {
  jq -cn "{type: \"result\", subtype: \"success\", is_error: false, terminal_reason: \"completed\",
    stop_reason: \"end_turn\", num_turns: 8, duration_ms: 683, total_cost_usd: 0.045, result: \"All done.\",
    permission_denials: [{tool_name: \"Bash\", tool_use_id: \"a\", tool_input: {command: \"curl x\"}},
      {tool_name: \"Write\", tool_use_id: \"b\", tool_input: {}}, {tool_name: \"Bash\", tool_use_id: \"c\", tool_input: {}}]} | $1"
}
# expect <label> <jq condition on the metrics file>, for what is in ${STREAM}
expect() {
  rm -f "${OUT}"
  if bash "${METRICS}" write "${STREAM}" "${OUT}" > "${WORK}/log" 2>&1 \
    && jq -es "length == 1 and (.[0] | (keys_unsorted == [\"loop\",\"run_url\",\"cost_usd\",\"num_turns\",\"duration_ms\",\"stop_reason\",\"denied_tools\"]) and ($2))" "${OUT}" > /dev/null; then
    ok
  else
    bad "$1: $(cat "${OUT}" "${WORK}/log" 2>&1)"
  fi
}
UNKNOWN='.cost_usd == null and .num_turns == null and .duration_ms == null and .stop_reason == null and .denied_tools == null and .loop == "smoke"'

# --- write: what the CLI prints ----------------------------------------------
{ echo '{"type":"system","subtype":"init"}'; result .; } > "${STREAM}"
expect "a good run" '. == {loop: "smoke", run_url: "https://github.com/o/r/actions/runs/1", cost_usd: 0.045, num_turns: 8,
  duration_ms: 683, stop_reason: "completed", denied_tools: [{tool: "Bash", count: 2}, {tool: "Write", count: 1}]}'
result '.permission_denials = []' > "${STREAM}"
expect "no denial is an empty list, not unknown" '.denied_tools == []'

reason() { # <jq update> <expected stop reason as JSON>
  result "$1" > "${STREAM}"
  expect "stop reason for $1" ".stop_reason == $2"
}
reason '.subtype = "error_max_budget_usd" | .is_error = true | .terminal_reason = "budget_exhausted" | .stop_reason = "tool_use"' '"max_budget"'
reason '.subtype = "error_max_turns" | .is_error = true | .terminal_reason = "max_turns"' '"max_turns"'
# An API failure carries the subtype "success".
reason '.is_error = true | .terminal_reason = "api_error"' '"api_error"'
reason '.subtype = "error_during_execution" | .is_error = true | .terminal_reason = "aborted_streaming"' '"interrupted"'
reason '.subtype = "error_during_execution" | .is_error = true | .terminal_reason = "new"' '"error"'
reason 'del(.terminal_reason) | .is_error = true' '"error"'
reason '.subtype = "something new"' null
reason 'del(.is_error)' null
reason '.subtype = ["success"]' null

result '.total_cost_usd = 0.013500000000000002' > "${STREAM}"
expect "the cost is rounded" '.cost_usd == 0.0135'

# --- write: unknown is null, never 0 -----------------------------------------
rm -f "${STREAM}"; expect "no stream" "${UNKNOWN}"
: > "${STREAM}"; expect "empty stream" "${UNKNOWN}"
echo '{"type":"assistant","message":{"content":[]}}' > "${STREAM}"; expect "killed before the result" "${UNKNOWN}"
{ echo 'not json'; echo '"type":"result"'; echo '{"type":"result","total_cost'; } > "${STREAM}"; expect "a broken line" "${UNKNOWN}"
echo '{"type":"result"}' > "${STREAM}"; expect "a bare result" "${UNKNOWN}"

# --- write: the stream is untrusted ------------------------------------------
for v in '"5"' -1 1e999 null '{"a":1}' '[1]' true; do
  result ".total_cost_usd = $v | .num_turns = $v | .duration_ms = $v" > "${STREAM}"
  expect "numbers given as $v" '.cost_usd == null and .num_turns == null and .duration_ms == null and .stop_reason == "completed"'
done
result '.num_turns = 1.5 | .duration_ms = 2.5' > "${STREAM}"
expect "fractions of a turn" '.num_turns == null and .duration_ms == null'
# A result object the agent put in a message or a tool call is not the CLI's.
{ result .; jq -cn '{type: "assistant", message: {content: [{type: "tool_use", input: {type: "result", total_cost_usd: 99}}]}}'; } > "${STREAM}"
expect "a nested result object" '.cost_usd == 0.045'
{ result '.total_cost_usd = 1'; result '.total_cost_usd = 2'; } > "${STREAM}"
expect "the last result counts" '.cost_usd == 2'
result '.permission_denials = [{tool_name: "x\n::error::y"}, {tool_name: ("A" * 65)}, {tool_name: 5}, {}, "Bash", {tool_name: "mcp__a-b__c"}]' > "${STREAM}"
expect "odd tool names" '.denied_tools == [{tool: "other", count: 5}, {tool: "mcp__a-b__c", count: 1}]'
result '.permission_denials = ([range(80) | {tool_name: "T\(.)"}] + [range(5) | {tool_name: "Bash"}])' > "${STREAM}"
expect "many tool names" '(.denied_tools | length) == 21 and .denied_tools[0] == {tool: "Bash", count: 5} and .denied_tools[-1].tool == "other" and ([.denied_tools[].count] | add) == 85'
result '.permission_denials = {"tool_name":"Bash"}' > "${STREAM}"
expect "denials that are not a list" '.denied_tools == null'
result '.result = "SECRET-TEXT" | .errors = ["SECRET-TEXT"] | .permission_denials[0].tool_input.command = "SECRET-TEXT"' > "${STREAM}"
expect "no free text is carried over" '(tostring | contains("SECRET-TEXT")) | not'

# --- write: files ------------------------------------------------------------
result . > "${WORK}/real"
rm -f "${STREAM}"; ln -s "${WORK}/real" "${STREAM}"; expect "a symlinked stream is not read" "${UNKNOWN}"
rm -f "${STREAM}"; mkfifo "${STREAM}"; expect "a fifo does not hang" "${UNKNOWN}"
rm -f "${STREAM}"; cp "${WORK}/real" "${STREAM}"
echo untouched > "${WORK}/victim"; rm -f "${OUT}"; ln -s "${WORK}/victim" "${OUT}"
bash "${METRICS}" write "${STREAM}" "${OUT}" > /dev/null 2>&1 || true
if [ "$(cat "${WORK}/victim")" = untouched ]; then ok; else bad "wrote through a symlink"; fi
rm -f "${OUT}"; mkdir "${OUT}"
if bash "${METRICS}" write "${STREAM}" "${OUT}" > /dev/null 2>&1; then bad "a directory in the way must be an error"; else ok; fi
rmdir "${OUT}" 2> /dev/null || rm -rf "${OUT:?}"

# --- summary and stop-reason: closed set and numbers only --------------------
summary() { # <label> <expected rows>
  if [ "$(bash "${METRICS}" summary "${OUT}" 2>&1)" = "$2" ]; then ok; else bad "$1: $(bash "${METRICS}" summary "${OUT}" 2>&1)"; fi
}
rows() { printf '| Cost (estimate by the CLI) | %s |\n| Turns | %s |\n| Denied tool calls | %s |\n| Stop reason | %s |' "$@"; }
bash "${METRICS}" write "${STREAM}" "${OUT}" > /dev/null
# shellcheck disable=SC2016 # a dollar sign, not a variable
summary "a good run" "$(rows '$0.0450' 8 3 completed)"
if [ "$(bash "${METRICS}" stop-reason "${OUT}")" = completed ]; then ok; else bad "stop-reason"; fi
ALL_UNKNOWN="$(rows unknown unknown unknown unknown)"
# The file sits where a process the agent left behind can rewrite it.
echo '{"cost_usd":"| x","num_turns":"::error::","stop_reason":"<img src=x>","denied_tools":[{"tool":"a","count":"9 |"}]}' > "${OUT}"
summary "a forged file" "${ALL_UNKNOWN}"
if [ -z "$(bash "${METRICS}" stop-reason "${OUT}")" ]; then ok; else bad "stop-reason repeated a value outside the set"; fi
printf '%s\n' '{"stop_reason":"completed\nx","denied_tools":null}' > "${OUT}"; summary "a line break in the reason" "${ALL_UNKNOWN}"
echo 'nope' > "${OUT}"; summary "not JSON" "${ALL_UNKNOWN}"
echo '{"denied_tools":[]}' > "${OUT}"; summary "none denied" "$(rows unknown unknown 0 unknown)"
rm -f "${OUT}"; summary "no file" "${ALL_UNKNOWN}"
result . > "${WORK}/real"; ln -s "${WORK}/real" "${OUT}"; summary "a symlink" "${ALL_UNKNOWN}"

echo "run-metrics: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
