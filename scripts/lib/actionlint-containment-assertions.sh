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
# (4) The workflow passes `--allowedTools` (on a non-comment line), and no
#     non-comment line contains a `skip-permissions` flag (the permission-
#     bypass flag and its `--allow-...` variant), a `--permission-mode` flag,
#     or the name of the bypass permission mode (which a `--settings` JSON or
#     a settings overlay written by the workflow can set with no flag at
#     all): the agent step sets no permission mode, so any of these changes
#     how the tool lists are applied. A line is a comment when its first
#     non-space character is `#`, so an explanatory comment that names a flag
#     cannot trip the check. Not covered: a mode set in a settings file
#     outside the workflow, and a flag split across shell quotes.
# (5) The workflow has a `step-security/harden-runner` step and every such
#     step sets `egress-policy: block`. `audit` is accepted only while the
#     committed marker file holds a valid YYYY-MM-DD date that is today or
#     later; an expired, missing or malformed marker with `audit` fails, as
#     does a missing step or a missing/other `egress-policy` value. No such
#     step may carry an `if` or `continue-on-error` key anywhere in the step
#     (before or after its `uses:` line, on its `- ` line, key quoted or not):
#     either one can switch the egress restriction off while the step stays
#     in the file. The only `${{ }}` expression such a step may contain is
#     `needs.preflight.outputs.extra_allowed_endpoints`, the list the preflight
#     job validated: a caller's raw input there could open every host.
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

# The flags are assembled from fragments so this file never contains them
# whole.
BYPASS_FLAG="--dangerously-skip-""permissions"
SKIP_PERMS="skip-""permissions"
PERM_MODE="--permission""-mode"
BYPASS_MODE="bypass""Permissions"

# ---- (4) explicit tool allowlist, no bypass flag, mode flag or bypass mode ---
if ! grep -qF -- '--allowedTools' <<<"${NONCOMMENT}"; then
  fail "(4) no non-comment line passes \`--allowedTools\` — the agent step must run under an explicit tool allowlist (design note C1)."
fi
if HITS="$(grep -F -- "${SKIP_PERMS}" <<<"${NONCOMMENT}")"; then
  fail "(4) a \`${SKIP_PERMS}\` flag (the permission-bypass flag \`${BYPASS_FLAG}\` or a variant of it) is on a non-comment line. The loops run under \`--allowedTools\`/\`--disallowedTools\`; re-adding the bypass voids the allowlist (design note C1)."
  sed 's/^/      /' <<<"${HITS}"
fi
if HITS="$(grep -F -- "${PERM_MODE}" <<<"${NONCOMMENT}")"; then
  fail "(4) a \`${PERM_MODE}\` flag is on a non-comment line. The agent step sets no permission mode, so any mode changes how \`--allowedTools\`/\`--disallowedTools\` are applied (design note C1)."
  sed 's/^/      /' <<<"${HITS}"
fi
if HITS="$(grep -F -- "${BYPASS_MODE}" <<<"${NONCOMMENT}")"; then
  fail "(4) the permission mode \`${BYPASS_MODE}\` is named on a non-comment line. A \`--settings\` JSON or a settings overlay can set it without any flag, and it voids the allowlist just as the bypass flag does (design note C1)."
  sed 's/^/      /' <<<"${HITS}"
fi

# ---- (5) harden-runner: egress-policy block, never disabled ----------------
# Split the file into list items: an item starts at a `- ` line and runs until
# the next non-blank, non-comment line at the same or a shallower indent than
# its dash (a nested, deeper `- ` stays inside it). An item that holds a
# non-comment `uses: step-security/harden-runner@` line is a harden-runner
# step; for each, print one line
# "<egress-policy|MISSING><TAB><n,n,...|-><TAB><n,n,...|->". The second field
# lists the line numbers of any `if` / `continue-on-error` key in that step,
# the third those holding an expression other than the validated endpoint list
# (`-` when there is none). Keys are matched at the start
# of a line, after the item's dash, or after `{`/`,` in a flow mapping,
# quoted or not, with optional space before the colon.
POLICIES="$(awk '
  function indent(s) { match(s, /^[ ]*/); return RLENGTH }
  function flush() {
    if (inside && is_hr) { print (policy == "" ? "MISSING" : policy) "\t" (disablers == "" ? "-" : disablers) "\t" (exprs == "" ? "-" : exprs) }
    inside = 0; is_hr = 0; policy = ""; disablers = ""; exprs = ""
  }
  BEGIN { Q = "[\"\047]?" }
  /^[[:space:]]*#/ { next }
  /^[[:space:]]*$/ { next }
  inside && indent($0) <= dash { flush() }
  !inside && /^[ ]*-([ ]|$)/ { inside = 1; dash = indent($0) }
  !inside { next }
  $0 ~ ("(^[ ]*(-[ ]+)?|[{,][ ]*)" Q "uses" Q "[ ]*:[ ]*" Q "step-security/harden-runner@") { is_hr = 1 }
  $0 ~ ("(^[ ]*(-[ ]+)?|[{,][ ]*)" Q "(if|continue-on-error)" Q "[ ]*:") {
    disablers = disablers (disablers == "" ? "" : ",") NR
  }
  {
    rest = $0
    gsub(/[$][{][{][ ]*needs[.]preflight[.]outputs[.]extra_allowed_endpoints[ ]*[}][}]/, "", rest)
    if (index(rest, "${{")) { exprs = exprs (exprs == "" ? "" : ",") NR }
  }
  /^[ ]*egress-policy:/ {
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
  while IFS=$'\t' read -r POLICY DISABLERS EXPRS; do
    if [ "${EXPRS}" != "-" ]; then
      fail "(5) a \`step-security/harden-runner\` step contains an expression (line ${EXPRS}) other than \`needs.preflight.outputs.extra_allowed_endpoints\`. Only the list the preflight job validated may reach this step; a raw input could open every host (design notes C2 and C6)."
    fi
    if [ "${DISABLERS}" != "-" ]; then
      fail "(5) a harden-runner step carries an \`if\` or \`continue-on-error\` key (line(s) ${DISABLERS}). Either one can switch the egress restriction off while the step stays in the file; the step must run unconditionally and fail the job when it fails (design note C2)."
    fi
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
echo "✅ ${WF}: explicit tool allowlist, no bypass or permission-mode flag, harden-runner egress restricted and never disabled."
