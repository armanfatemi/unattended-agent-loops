#!/usr/bin/env bash
# scripts/lib/write-retro-digest.test.sh
#
# Unit test for scripts/lib/write-retro-digest.sh. Exits non-zero on any
# failure. Run from anywhere:
#   bash scripts/lib/write-retro-digest.test.sh

set -euo pipefail
set +x

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WRITE="${HERE}/write-retro-digest.sh"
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
DIGEST="${RT}/retro-digest.json"
IN=".retro-digest-input.json"

# call [args...] -> exit code, run from the workspace.
call() {
  local code=0
  (cd "${WS}" && RUNNER_TEMP="${RT}" bash "${WRITE}" "$@") > /dev/null 2>&1 || code=$?
  return "${code}"
}
# run <input content> [args...]: writes the input file first.
run() {
  printf '%s' "$1" > "${WS}/${IN}"
  shift
  call "$@"
}
expect_ok() { if run "$1" "${IN}"; then ok; else bad "expected success: $2"; fi; }
expect_fail() { if run "$1" "${IN}"; then bad "expected refusal: $2"; else ok; fi; }

# --- 1. happy path; input removed --------------------------------------------
expect_ok '{"text": "Weekly retro: 3 loops ran."}' "plain text"
if jq -e '. == {"text": "Weekly retro: 3 loops ran."}' "${DIGEST}" > /dev/null; then ok; else bad "digest content wrong: $(cat "${DIGEST}")"; fi
if [ ! -e "${WS}/${IN}" ]; then ok; else bad "input file not removed after success"; fi

# --- 2. Slack control characters are escaped entirely ----------------------
expect_ok '{"text": "hi <!channel> <!here> <@U123> <#C1> <https://e.com|click> <!subteam^S1|t> a & b &lt; ok"}' "control characters"
if jq -e '.text == "hi &lt;!channel&gt; &lt;!here&gt; &lt;@U123&gt; &lt;#C1&gt; &lt;https://e.com|click&gt; &lt;!subteam^S1|t&gt; a &amp; b &amp;lt; ok"' "${DIGEST}" > /dev/null; then ok; else bad "not escaped: $(cat "${DIGEST}")"; fi
if jq -e '.text | test("[<>]") | not' "${DIGEST}" > /dev/null; then ok; else bad "a raw < or > survived"; fi
# The JSON-escaped spelling of `<` must not slip through: jq decodes it first.
expect_ok '{"text": "\u003c!channel\u003e"}' "escaped <"
if jq -e '.text == "&lt;!channel&gt;"' "${DIGEST}" > /dev/null; then ok; else bad "escaped mention not neutralised: $(cat "${DIGEST}")"; fi

# --- 3. payload allowlist; input kept on failure -----------------------------
cp "${DIGEST}" "${WORK}/before.json"
expect_fail '{"text": "x", "blocks": []}' "extra key"
if [ -e "${WS}/${IN}" ]; then ok; else bad "input file removed after a refusal"; fi
expect_fail '{"text": "x", "channel": "#general"}' "channel override"
expect_fail '{"blocks": []}' "no text"
expect_fail '{"text": 1}' "non-string text"
expect_fail '{"text": null}' "null text"
expect_fail '[{"text": "x"}]' "array"
expect_fail '{"text": "a"}{"text": "b"}' "two objects"
expect_fail '{"text": ' "malformed"
expect_fail '' "empty"
if cmp -s "${DIGEST}" "${WORK}/before.json"; then ok; else bad "a refused payload changed the digest"; fi

# --- 4. the argument: the fixed name only -----------------------------------
for args in "" "other.json" "${WS}/${IN}" "./${IN}" "../workspace/${IN}" "${IN} extra" "-"; do
  # shellcheck disable=SC2086
  if run '{"text": "x"}' ${args}; then bad "argument accepted: '${args}'"; else ok; fi
done
rm -f "${WS:?}/${IN:?}"
if call "${IN}"; then bad "missing input accepted"; else ok; fi
printf '{"text": "x"}' > "${WORK}/real.json"
ln -s "${WORK}/real.json" "${WS}/${IN}"
if call "${IN}"; then bad "symlinked input accepted"; else ok; fi
if [ -e "${WORK}/real.json" ]; then ok; else bad "symlink target was removed"; fi
rm -f "${WS:?}/${IN:?}"
mkdir "${WS}/${IN}"
if call "${IN}"; then bad "directory input accepted"; else ok; fi
rmdir "${WS}/${IN}"
expect_fail "{\"text\": \"$(head -c 270000 /dev/zero | tr '\0' 'x')\"}" "oversize input"
if [ -e "${WS}/${IN}" ]; then ok; else bad "oversize input removed"; fi

# --- 5. target must not be a symlink or a directory -------------------------
rm -f "${DIGEST:?}"
: > "${WORK}/victim"
ln -s "${WORK}/victim" "${DIGEST}"
expect_fail '{"text": "x"}' "symlinked target"
if [ ! -s "${WORK}/victim" ]; then ok; else bad "write followed a symlink"; fi
rm -f "${DIGEST:?}"
mkdir -p "${DIGEST}"
expect_fail '{"text": "x"}' "directory target"
rmdir "${DIGEST}"

# --- 6. verbatim special characters; no temp file left; environment ---------
expect_ok '{"text": "it'"'"'s $HOME and `backticks` and {\"a\"}"}' "special characters"
if jq -e '.text == "it'"'"'s $HOME and `backticks` and {\"a\"}"' "${DIGEST}" > /dev/null; then ok; else bad "digest not verbatim: $(cat "${DIGEST}")"; fi
LEFT="$(find "${RT}" -name '.retro-digest.*' | wc -l | tr -d ' ')"
if [ "${LEFT}" = "0" ]; then ok; else bad "${LEFT} temp file(s) left in RUNNER_TEMP"; fi
printf '{"text":"x"}' > "${WS}/${IN}"
code=0
(cd "${WS}" && env -u RUNNER_TEMP bash "${WRITE}" "${IN}") > /dev/null 2>&1 || code=$?
if [ "${code}" -ne 0 ]; then ok; else bad "unset RUNNER_TEMP accepted"; fi

echo "write-retro-digest: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
