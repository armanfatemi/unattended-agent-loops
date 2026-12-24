#!/usr/bin/env bash
# scripts/lib/run-metrics.sh
#
# What a loop run cost and which tool calls it was refused (design note L9).
#
# Usage:
#   LOOP_NAME=<name> RUN_URL=<url> run-metrics.sh write <stream> <metrics-file>
#   run-metrics.sh summary <metrics-file>
#   run-metrics.sh stop-reason <metrics-file>
#
#   write        reads the agent CLI's `--output-format stream-json` output and
#                writes one JSON object:
#                  {"loop", "run_url", "cost_usd", "num_turns", "duration_ms",
#                   "stop_reason", "denied_tools": [{"tool", "count"}]}
#                Schema: loop-ledgers/README.md, "Run metrics".
#   summary      prints rows for the job summary's table.
#   stop-reason  prints the stop reason, or nothing when it is not known.
#
# Everything comes from the CLI's last `result` event. A value that is missing
# or not of the expected type is null, never 0: a run that was killed prints no
# such event, and nobody knows what it cost.
#
# The stream and the metrics file are untrusted. The agent chooses the tool
# names, and both files sit where code it ran can rewrite them. So `write`
# copies numbers within bounds, a stop reason from a closed set, and tool names
# that look like one, and no other text. `summary` and `stop-reason` check the
# file again and print numbers and words from the closed set only (design note
# C3). None of this makes the numbers true: an agent that forges a result event
# can understate its cost. The invoice is the record.
#
# `write` fails only when it cannot write the file.

set -euo pipefail
export LC_ALL=C

die() {
  echo "run-metrics.sh: $*" >&2
  exit 1
}

regular() { [ -f "$1" ] && [ ! -L "$1" ]; }

# shellcheck disable=SC2016 # a jq program
write_program='
  def num($max): if type == "number" and . >= 0 and . <= $max then . else null end;
  def whole($max): num($max) | if . != null and floor != . then null else . end;
  # The subtype alone is not enough: an API failure is reported as subtype
  # "success" with is_error true.
  def reason:
    if .subtype == "error_max_budget_usd" or .terminal_reason == "budget_exhausted" then "max_budget"
    elif .subtype == "error_max_turns" or .terminal_reason == "max_turns" then "max_turns"
    elif .terminal_reason == "api_error" or .terminal_reason == "model_error" then "api_error"
    elif .terminal_reason == "aborted_streaming" or .terminal_reason == "aborted_tools" then "interrupted"
    elif .is_error == true then "error"
    elif .is_error == false and .subtype == "success" then "completed"
    else null end;
  def tool: (if type == "object" then .tool_name else null end)
    | if type == "string" and test("\\A[A-Za-z][A-Za-z0-9_-]{0,63}\\z") then . else "other" end;
  def tally: group_by(.tool) | map({tool: .[0].tool, count: (map(.count) | add)}) | sort_by(-.count, .tool);
  # At most 20 names; the rest is added up under "other".
  def denied:
    if type != "array" then null else
      map({tool: tool, count: 1}) | tally
      | if length > 20 then .[:20] + [{tool: "other", count: (.[20:] | map(.count) | add)}] else . end
    end;
  (last(inputs | fromjson? | select(type == "object" and .type == "result")) // {})
  | {loop: $loop, run_url: $run_url,
     cost_usd: (.total_cost_usd | num(100000) | if . == null then . else . * 1000000 | round / 1000000 end),
     num_turns: (.num_turns | whole(1000000)),
     duration_ms: (.duration_ms | whole(1000000000)),
     stop_reason: reason,
     denied_tools: (.permission_denials | denied)}'

write() {
  local stream="$1" out="$2" new source=/dev/null
  if regular "${stream}"; then source="${stream}"; else
    echo "run-metrics.sh: no agent output to read; every value is unknown."
  fi
  # Built beside the target and renamed over it, so a symlink planted there is
  # replaced and never followed.
  new="$(mktemp "$(dirname -- "${out}")/.run-metrics.XXXXXX")"
  # shellcheck disable=SC2064 # expand now: `new` is local
  trap "rm -f -- '${new}'" EXIT
  jq -nR --arg loop "${LOOP_NAME:?}" --arg run_url "${RUN_URL:?}" "${write_program}" < "${source}" > "${new}" \
    || die "could not read the agent output."
  if [ -e "${out}" ] || [ -L "${out}" ]; then
    [ -L "${out}" ] || [ -f "${out}" ] || die "${out} is not a regular file."
    rm -f -- "${out}"
  fi
  mv -f -- "${new}" "${out}"
}

# field <metrics-file> <jq expression giving a number, a string or null>
field() {
  regular "$1" || return 0
  jq -r "if type == \"object\" then ($2) else null end | values" "$1" 2> /dev/null || true
}

stop_reason() {
  local reason
  reason="$(field "$1" '.stop_reason')"
  case "${reason}" in
    completed | max_budget | max_turns | api_error | interrupted | error) echo "${reason}" ;;
  esac
}

summary() {
  local cost turns denied reason
  cost="$(field "$1" '.cost_usd | numbers')"
  if [[ "${cost}" =~ ^[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]{1,3})?$ ]]; then cost="\$$(printf '%.4f' "${cost}")"; else cost=unknown; fi
  turns="$(field "$1" '.num_turns')"
  [[ "${turns}" =~ ^[0-9]{1,9}$ ]] || turns=unknown
  denied="$(field "$1" '.denied_tools | if type == "array" then map(.count) | if all(type == "number") then add // 0 else null end else null end')"
  [[ "${denied}" =~ ^[0-9]{1,9}$ ]] || denied=unknown
  reason="$(stop_reason "$1")"
  echo "| Cost (estimate by the CLI) | ${cost} |"
  echo "| Turns | ${turns} |"
  echo "| Denied tool calls | ${denied} |"
  echo "| Stop reason | ${reason:-unknown} |"
}

case "${1:-}:$#" in
  write:3) write "$2" "$3" ;;
  summary:2) summary "$2" ;;
  stop-reason:2) stop_reason "$2" ;;
  *) echo "usage: run-metrics.sh write <stream> <metrics-file> | summary <metrics-file> | stop-reason <metrics-file>" >&2; exit 2 ;;
esac
