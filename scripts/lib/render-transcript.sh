#!/usr/bin/env bash
# scripts/lib/render-transcript.sh
#
# Turns the agent CLI's `--output-format stream-json` output into text a person
# can read (design note L9). Run by the "Write the transcript and the run
# metrics" step of .github/workflows/agent-loop.yml.
#
# Usage:
#   render-transcript.sh full <stream> <stderr> <transcript>
#   render-transcript.sh final <stream>
#
#   full   writes the whole session: what the agent said, each tool call, each
#          result and each denial, then the CLI's stderr. This becomes
#          `agent-output.log`. The caller scrubs it before upload; nothing
#          here does.
#   final  prints the closing message only, for the run log. Tool results stay
#          out of that log on purpose: it is not scrubbed. Every line gets a
#          prefix and `##[` is broken up, so agent text cannot give the runner
#          a workflow command.
#
# In `full`, a line that starts with `[` is this script's own; text from the
# run is indented by four spaces, so it cannot pass for one.
#
# A tool result is cut to 400 lines and a line over 20000 characters is left
# out, both with a note. Text is only ever dropped by whole lines: the scrub
# looks for complete secret values, and half of one would get past it.
#
# If rendering fails, `full` keeps the raw stream instead. It is the only
# transcript there is.

set -euo pipefail
export LC_ALL=C

regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
# Terminal control characters, all but tab and newline.
strip_controls() { tr -d '\000-\010\013-\037\177'; }

# shellcheck disable=SC2016 # a jq program
full_program='
  def lines: split("\r\n") | join("\n") | split("\r") | join("\n") | split("\n");
  def indent: map("    " + .) | join("\n");
  def text: if type == "string" then . else tojson end;
  def body: text | lines | indent;
  def short: text | lines
    | (length - 400) as $more
    | .[:400] | map(if length > 20000 then "(line of \(length) characters not shown)" else . end)
    | if $more > 0 then . + ["(\($more) more lines not shown)"] else . end
    | indent;
  # For a marker line: one line, and nothing long.
  def word: if type == "string" then lines | join(" ") | if length > 100 then "(long name)" else . end else "?" end;
  def result_text:
    if type == "array" then
      map(if type != "object" then text elif .type == "text" then .text | text else "(\(.type | word))" end) | join("\n")
    else text end;
  def blocks: if type == "object" then .content else null end
    | if type == "string" then [{type: "text", text: .}] elif type == "array" then .[] | objects | [.] else empty end | .[];
  . as $line
  | (try {event: fromjson} catch {raw: true}) as $parsed
  | if $parsed.raw or ($parsed.event | type) != "object" then
      if $line == "" then empty else "[raw]\n" + ($line | short) end
    else
      $parsed.event
      | (if .parent_tool_use_id == null then "" else "subagent " end) as $who
      | if .type == "system" and .subtype == "init" then
          "[session] model \(.model | word), CLI \(.claude_code_version | word)"
        elif .type == "system" and .subtype == "permission_denied" then
          "[denied] \(.tool_name | word)\n" + (.message | short)
        elif .type == "assistant" then
          .message | blocks
          | if .type == "text" then "[\($who)agent]\n" + (.text | body)
            elif .type == "tool_use" then
              "[\($who)tool call] \(.name | word)\n"
              + (.name as $name | .input | if $name == "Bash" and type == "object" and (.command | type) == "string" then .command else . end | short)
            elif .type == "thinking" or .type == "redacted_thinking" then empty
            else "[\($who)\(.type | word)]" end
        elif .type == "user" then
          .message | blocks
          | if .type == "tool_result" then "[\($who)tool \(if .is_error == true then "error" else "result" end)]\n" + (.content | result_text | short)
            elif .type == "text" then "[\($who)input]\n" + (.text | short)
            else "[\($who)\(.type | word)]" end
        elif .type == "result" then
          "[end] \(.subtype | word)" + (if .errors | type == "array" then .errors | map("\n" + short) | join("") else "" end)
        elif .type == "system" and (.subtype | type == "string" and startswith("task_")) then empty
        else "[\(.type | word) \(.subtype | word)]" end
    end'

# shellcheck disable=SC2016 # a jq program
final_program='
  last(inputs | fromjson? | select(type == "object" and .type == "result"))
  | if (.result | type) == "string" and .result != "" then .result
    elif (.errors | type) == "array" then .errors | map(strings) | join("\n")
    else empty end'

full() {
  local stream="$1" stderr="$2" out="$3" new
  # Built beside the target and renamed over it, so a symlink planted there is
  # replaced and never followed.
  new="$(mktemp "$(dirname -- "${out}")/.agent-output.XXXXXX")"
  # shellcheck disable=SC2064 # expand now: `new` is local
  trap "rm -f -- '${new}'" EXIT
  if ! regular "${stream}"; then
    echo "[no output from the agent CLI]" > "${new}"
  elif ! jq -rR "${full_program}" < "${stream}" | strip_controls > "${new}"; then
    echo "::warning::The transcript could not be rendered; agent-output.log holds the CLI's raw JSON stream."
    { echo "[rendering failed; the raw stream follows]"; cat -- "${stream}"; } > "${new}"
  fi
  if regular "${stderr}" && [ -s "${stderr}" ]; then
    { echo "[stderr]"; tr '\r' '\n' < "${stderr}" | strip_controls | sed 's/^/    /'; } >> "${new}"
  fi
  if [ -e "${out}" ] && [ ! -L "${out}" ] && [ ! -f "${out}" ]; then
    echo "render-transcript.sh: ${out} is not a regular file." >&2
    exit 1
  fi
  rm -f -- "${out}"
  mv -f -- "${new}" "${out}"
}

final() {
  local text=""
  if regular "$1"; then text="$(jq -nrR "${final_program}" < "$1" | tr '\r' '\n' | strip_controls)" || text=""; fi
  printf '%s\n' "${text:-(the CLI reported no result)}" | sed 's/##\[/## [/g; s/^/  | /'
}

case "${1:-}:$#" in
  full:4) full "$2" "$3" "$4" ;;
  final:2) final "$2" ;;
  *) echo "usage: render-transcript.sh full <stream> <stderr> <transcript> | final <stream>" >&2; exit 2 ;;
esac
