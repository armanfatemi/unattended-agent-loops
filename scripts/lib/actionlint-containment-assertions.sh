#!/usr/bin/env bash
# scripts/lib/actionlint-containment-assertions.sh
#
# Assertions (4) and (5) of design note C5 (docs/design-notes.md), run by the
# "Agent containment" step of .github/workflows/ci.yml against
# .github/workflows/agent-loop.yml ONLY — the loop callers are `uses:`
# jobs and cannot hold steps. Assertions (1) to (3) are the "Loop guardrails"
# step of the same workflow.
#
# Usage:
#   actionlint-containment-assertions.sh <workflow-file> <burn-in-marker-file> [today]
#
#   [today]  YYYY-MM-DD; defaults to `date -u +%F`. Tests pass it explicitly.
#
# (4) The workflow passes `--allowedTools` (on a non-comment line) and no
#     non-comment line contains the permission-bypass flag. A line is a
#     comment when its first non-space character is `#`, so an explanatory
#     comment that names the flag cannot trip the check.
# (5) The workflow has a `step-security/harden-runner` step and every such
#     step sets `egress-policy: block`. `audit` is accepted only while the
#     committed marker file holds a valid YYYY-MM-DD date that is today or
#     later; an expired, missing or malformed marker with `audit` fails, as
#     does a missing step or a missing/other `egress-policy` value.
#
# Exit 0 when both hold; exit 1 with `::error::` lines otherwise; exit 2 on
# bad usage.

set -euo pipefail

usage() {
  echo "usage: $0 <workflow-file> <burn-in-marker-file> [YYYY-MM-DD]" >&2
  exit 2
}

[ $# -ge 2 ] && [ $# -le 3 ] || usage
WF="$1"
MARKER="$2"
TODAY="${3:-$(date -u +%F)}"

is_iso_date() {
  [[ "$1" =~ ^([0-9]{4})-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$ ]]
}
is_iso_date "${TODAY}" || { echo "today '${TODAY}' is not YYYY-MM-DD" >&2; exit 2; }

if [ ! -f "${WF}" ]; then
  echo "::error::${WF} does not exist."
  exit 1
fi

VIOLATIONS=0
fail() {
  echo "::error file=${WF}::$*"
  VIOLATIONS=$((VIOLATIONS + 1))
}

# Non-comment lines, numbered as "<n>:<text>".
NONCOMMENT="$(grep -nvE '^[[:space:]]*#' "${WF}" || true)"

# The flag is assembled from fragments so this file never contains it whole.
BYPASS_FLAG="--dangerously-skip-""permissions"

# ---- (4) explicit tool allowlist, no bypass flag ---------------------------
if ! grep -qF -- '--allowedTools' <<<"${NONCOMMENT}"; then
  fail "(4) no non-comment line passes \`--allowedTools\` — the agent step must run under an explicit tool allowlist (design note C1)."
fi
if HITS="$(grep -F -- "${BYPASS_FLAG}" <<<"${NONCOMMENT}")"; then
  fail "(4) the permission-bypass flag is back on a non-comment line. The loops run under \`--allowedTools\`/\`--disallowedTools\`; re-adding the bypass voids the allowlist (design note C1)."
  sed 's/^/      /' <<<"${HITS}"
fi

# ---- (5) harden-runner with egress-policy block ----------------------------
# For each non-comment `uses: step-security/harden-runner@` line, scan the
# lines that follow until the next step (a `- ` list item at the same or a
# shallower indent than the step's dash) and print the egress-policy value,
# or MISSING. One line per harden-runner step.
POLICIES="$(awk '
  function indent(s) { match(s, /^[ ]*/); return RLENGTH }
  function flush() { if (inside) { print (policy == "" ? "MISSING" : policy) } inside = 0; policy = "" }
  /^[[:space:]]*#/ { next }
  inside && /^[ ]*- / && indent($0) <= dash { flush() }
  /^[ ]*(- )?uses:[ ]*["\047]?step-security\/harden-runner@/ {
    flush()
    inside = 1
    # The step starts at the dash on this line or on an earlier `- name:` line.
    dash = ($0 ~ /^[ ]*- /) ? indent($0) : lastdash
    next
  }
  /^[ ]*- / { lastdash = indent($0) }
  inside && /^[ ]*egress-policy:/ {
    v = $0
    sub(/^[ ]*egress-policy:[ ]*/, "", v)
    sub(/[ ]+#.*$/, "", v)
    gsub(/["\047 ]/, "", v)
    policy = v
  }
  END { flush() }
' "${WF}")"

if [ -z "${POLICIES}" ]; then
  fail "(5) no \`step-security/harden-runner\` step. The agent job's first step must restrict egress (design note C2)."
else
  while IFS= read -r POLICY; do
    case "${POLICY}" in
      block) ;;
      audit)
        if [ ! -f "${MARKER}" ]; then
          fail "(5) harden-runner is in \`audit\` mode but the burn-in marker ${MARKER} does not exist. Flip \`egress-policy\` to \`block\`."
          continue
        fi
        UNTIL="$(tr -d '[:space:]' <"${MARKER}")"
        if ! is_iso_date "${UNTIL}"; then
          fail "(5) harden-runner is in \`audit\` mode but ${MARKER} does not hold a YYYY-MM-DD date (found '${UNTIL}')."
        elif [[ "${UNTIL}" < "${TODAY}" ]]; then
          fail "(5) the egress burn-in ended ${UNTIL} (today is ${TODAY}). Flip \`egress-policy\` to \`block\` and delete ${MARKER}."
        else
          echo "ℹ️  harden-runner is in \`audit\` mode; accepted until ${UNTIL} (${MARKER})."
        fi
        ;;
      MISSING)
        fail "(5) a harden-runner step sets no \`egress-policy\`. Set it to \`block\` explicitly."
        ;;
      *)
        fail "(5) harden-runner \`egress-policy\` is '${POLICY}'; it must be \`block\` (or \`audit\` during a dated burn-in)."
        ;;
    esac
  done <<<"${POLICIES}"
fi

if [ "${VIOLATIONS}" -gt 0 ]; then
  echo "::error::${VIOLATIONS} unattended-agent containment violation(s) in ${WF}. See docs/design-notes.md, note C5."
  exit 1
fi
echo "✅ ${WF}: explicit tool allowlist, no bypass flag, harden-runner egress restricted."
