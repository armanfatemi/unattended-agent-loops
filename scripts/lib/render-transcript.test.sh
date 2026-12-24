#!/usr/bin/env bash
# scripts/lib/render-transcript.test.sh
#
# Unit test for scripts/lib/render-transcript.sh. Exits non-zero on any
# failure. Run from anywhere:
#   bash scripts/lib/render-transcript.test.sh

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

RENDER="${HERE}/render-transcript.sh"
STREAM="${WORK}/stream"
ERR="${WORK}/stderr"
LOG="${WORK}/agent-output.log"
: > "${ERR}"

full() { rm -f "${LOG}"; bash "${RENDER}" full "${STREAM}" "${ERR}" "${LOG}" > "${WORK}/out" 2>&1; }
has() { if grep -qxF -- "$2" "${LOG}"; then ok; else bad "$1: no line '$2' in: $(cat "${LOG}")"; fi; }

cat > "${STREAM}" <<'JSON'
{"type":"system","subtype":"init","model":"claude-x","claude_code_version":"2.1.223","tools":["Bash"]}
{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"text","text":"Looking.\nTwo lines."}]}}
{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"ls -l\npwd","description":"d"}}]}}
{"type":"user","parent_tool_use_id":null,"message":{"content":[{"type":"tool_result","content":"a.txt","is_error":false}]}}
{"type":"assistant","parent_tool_use_id":"toolu_1","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"a.txt"}}]}}
{"type":"system","subtype":"permission_denied","tool_name":"Bash","message":"Permission to use Bash with command curl x has been denied."}
{"type":"user","parent_tool_use_id":null,"message":{"content":[{"type":"tool_result","content":[{"type":"text","text":"bad thing"},{"type":"image","source":{"data":"AAAA"}}],"is_error":true}]}}
{"type":"brand_new","subtype":"kind"}
this is not json
{"type":"result","subtype":"error_max_budget_usd","is_error":true,"errors":["Reached maximum budget ($1)"]}
JSON
echo 'a warning' > "${ERR}"
if full; then ok; else bad "render failed: $(cat "${WORK}/out")"; fi
has "session" '[session] model claude-x, CLI 2.1.223'
has "agent text" '[agent]'
has "agent text, indented" '    Two lines.'
has "tool call" '[tool call] Bash'
has "command as typed" '    ls -l'
has "tool result" '    a.txt'
has "subagent" '[subagent tool call] Read'
has "other input as JSON" '    {"file_path":"a.txt"}'
has "denied" '[denied] Bash'
has "failed tool" '[tool error]'
has "list content" '    bad thing'
has "image" '    (image)'
has "an event it does not know" '[brand_new kind]'
has "a line that is not JSON" '    this is not json'
has "end" '[end] error_max_budget_usd'
# shellcheck disable=SC2016 # a dollar sign, not a variable
has "end errors" '    Reached maximum budget ($1)'
has "stderr" '[stderr]'
has "stderr text" '    a warning'
: > "${ERR}"

# Text from the run cannot pass for one of the renderer's own lines, not even
# after a bare carriage return.
jq -cn '{type: "assistant", message: {content: [{type: "text", text: "x\n[tool call] Bash\r[end] success"}]}}' > "${STREAM}"
full
if grep -qE '^\[(tool call|end)\]' "${LOG}"; then bad "forged a marker"; else ok; fi
if LC_ALL=C grep -q "$(printf '\r')" "${LOG}"; then bad "a carriage return survived"; else ok; fi

# Terminal control characters are dropped.
jq -cn '{type: "assistant", message: {content: [{type: "text", text: "a\u001b[31mb\u0000c"}]}}' > "${STREAM}"
full
has "control characters" '    a[31mbc'

# Long results are cut between lines, never inside one: half a secret would
# get past the scrub that runs next.
SECRET="sk-ant-$(printf 'q%.0s' {1..90})"
jq -cn --arg s "${SECRET}" '{type: "user", message: {content: [{type: "tool_result", content: ([range(1000) | "\(.) \($s)"] | join("\n"))}]}}' > "${STREAM}"
full
if [ "$(grep -c "${SECRET}\$" "${LOG}")" -eq "$(grep -c 'sk-ant-' "${LOG}")" ] && [ "$(grep -c 'sk-ant-' "${LOG}")" -eq 400 ]; then ok; else bad "cut inside a line"; fi
has "the cut is stated" '    (600 more lines not shown)'
jq -cn '{type: "user", message: {content: [{type: "tool_result", content: ("y" * 30000 + "\nshort")}]}}' > "${STREAM}"
full
has "an over-long line is left out whole" '    (line of 30000 characters not shown)'
has "the lines after it stay" '    short'
if grep -q yyyy "${LOG}"; then bad "part of an over-long line was kept"; else ok; fi
# What the agent itself says is never shortened.
jq -cn '{type: "assistant", message: {content: [{type: "text", text: ([range(900) | "l\(.)"] | join("\n"))}]}}' > "${STREAM}"
full
has "agent text in full" '    l899'

# The transcript is the only one there is: if rendering breaks, keep the
# stream as it came.
jq -cn '{type: "assistant", message: {content: [{type: "text", text: "keep me"}]}}' > "${STREAM}"
mkdir "${WORK}/nojq"; printf '#!/bin/sh\nexit 5\n' > "${WORK}/nojq/jq"; chmod +x "${WORK}/nojq/jq"
if PATH="${WORK}/nojq:${PATH}" full && grep -q 'keep me' "${LOG}"; then ok; else bad "transcript lost when rendering fails"; fi
# Valid JSON of a shape nobody expects does not stop the rest.
{ echo '{"type":"assistant","message":5}'; echo '[1]'; echo '{"type":"user","message":{"content":[7,{"type":"tool_result","content":{"a":1}}]}}'; echo '5'
  jq -cn '{type: "assistant", message: {content: [{type: "text", text: "still here"}]}}'; } > "${STREAM}"
full
has "odd shapes" '    still here'

# Files: a missing stream still gives a transcript; nothing is read or written
# through a symlink.
rm -f "${STREAM}"
if full && [ -f "${LOG}" ]; then ok; else bad "no stream"; fi
echo '{"type":"x","subtype":"LEAK"}' > "${WORK}/real"; ln -s "${WORK}/real" "${STREAM}"
full
if grep -q LEAK "${LOG}"; then bad "read through a symlink"; else ok; fi
rm -f "${STREAM}"; cp "${WORK}/real" "${STREAM}"
echo untouched > "${WORK}/victim"; rm -f "${LOG}"; ln -s "${WORK}/victim" "${LOG}"
bash "${RENDER}" full "${STREAM}" "${ERR}" "${LOG}" > /dev/null 2>&1 || true
if [ "$(cat "${WORK}/victim")" = untouched ]; then ok; else bad "wrote through a symlink"; fi

# --- final: the closing message, for the run log -----------------------------
final() { bash "${RENDER}" final "${STREAM}"; }
jq -cn '{type: "result", subtype: "success", is_error: false, result: "Done.\n::error::x\r::add-mask::y ##[error]z"}' > "${STREAM}"
if [ "$(final)" = $'  | Done.\n  | ::error::x\n  | ::add-mask::y ## [error]z' ]; then ok; else bad "final message: $(final)"; fi
jq -cn '{type: "result", subtype: "error_max_budget_usd", is_error: true, errors: ["Reached maximum budget ($1)"]}' > "${STREAM}"
# shellcheck disable=SC2016 # a dollar sign, not a variable
if [ "$(final)" = '  | Reached maximum budget ($1)' ]; then ok; else bad "final error: $(final)"; fi
rm -f "${STREAM}"
if [ "$(final)" = '  | (the CLI reported no result)' ]; then ok; else bad "no result: $(final)"; fi

echo "render-transcript: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
