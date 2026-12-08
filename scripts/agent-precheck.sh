#!/usr/bin/env bash
# agent-precheck.sh
#
# PreToolUse hook helper for the Bash tool. Reads the Claude Code hook JSON
# from stdin, extracts the command being run, and blocks (exit 2) if the
# command matches a pattern that requires explicit human approval —
# terraform apply/destroy, secret rotation, destructive kubectl/flux, etc.
#
# This is the deterministic floor under the tool allowlist: whatever a prompt
# or a skill says, these commands cannot run from a Claude session, attended
# or not, without a human removing the hook first.
#
# ⚠️ Exit code MUST be 2, not 1. Per Claude Code's PreToolUse hook contract,
# only exit 2 blocks the tool call — exit 1 is a non-blocking error (the
# stderr is shown in the transcript, but the command still runs). With
# `exit 1` every "BLOCK:" message is a warning, not an enforcement. It can
# look as if it works in an interactive session, because a person sees the
# message and declines the permission prompt that follows; a headless run
# has no such backstop. Do not regress this.

set -euo pipefail

# Read the hook JSON. If jq is missing or input isn't JSON, fall back to
# reading the whole stdin as the command — better to over-match than to
# silently allow a destructive command.
#
# Edge cases handled:
#   - jq not installed       -> fallback: raw stdin
#   - input not JSON         -> jq fails, fallback: raw stdin
#   - command key missing    -> jq returns empty, fallback: raw stdin
#   - command key is null    -> jq -r returns the string "null", which
#                                passes the [ -n ] check. Treat literal
#                                "null" as empty so the fallback engages.
INPUT="$(cat)"
CMD=""
if command -v jq >/dev/null 2>&1; then
  CMD="$(echo "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null || true)"
fi
[ "$CMD" = "null" ] && CMD=""
[ -n "$CMD" ] || CMD="$INPUT"

# Pattern is sourced from scripts/lib/destructive-commands-regex.sh
# (single source of truth).
# We use the runtime variant (NOT _DOCS) because a Bash invocation
# of `rm -rf` is too noisy to block at the hook layer — most are
# developer cleanup. The _DOCS variant, which does include `rm -rf`,
# is for scanning plan or proposal text.
#
# Fail-closed: if the lib can't be sourced (cwd wrong, file missing),
# block the command rather than letting it through. This is the safety
# floor — a missing lib means we cannot verify safety, so we err safe.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
LIB="${SCRIPT_DIR}/lib/destructive-commands-regex.sh"
if [ -z "$SCRIPT_DIR" ] || [ ! -f "$LIB" ]; then
  echo "BLOCK: agent-precheck safety hook cannot resolve its lib at $LIB. Failing closed." >&2
  exit 2
fi
# shellcheck disable=SC1091
. "$LIB"
PATTERN="$DESTRUCTIVE_COMMANDS_PATTERN"

# Unattended agent loops (.github/workflows/agent-loop.yml exports
# UNATTENDED_RUN=1 to the CLI, and the hook inherits it) also block the
# exfiltration / history-rewrite verbs in DESTRUCTIVE_COMMANDS_PATTERN_UNATTENDED
# (curl, wget, every `gh secret` verb, force/ref-delete pushes). Interactive
# sessions keep the narrower pattern. Fail closed if the lib predates it.
if [ "${UNATTENDED_RUN:-}" = "1" ]; then
  if [ -z "${DESTRUCTIVE_COMMANDS_PATTERN_UNATTENDED:-}" ]; then
    echo "BLOCK: UNATTENDED_RUN=1 but $LIB defines no DESTRUCTIVE_COMMANDS_PATTERN_UNATTENDED. Failing closed." >&2
    exit 2
  fi
  PATTERN="${PATTERN}|${DESTRUCTIVE_COMMANDS_PATTERN_UNATTENDED}"
fi

if printf '%s\n' "$CMD" | grep -qE "$PATTERN"; then
  cat >&2 <<EOF
BLOCK: agent-precheck safety hook

The command appears to require explicit human approval:
  $CMD

The canonical list of blocked patterns lives in
  scripts/lib/destructive-commands-regex.sh
Read that file (or grep your command against \$DESTRUCTIVE_COMMANDS_PATTERN
there) for the authoritative set.

Stop here and report what you were about to run. A person runs this command
themselves if it is really needed; an unattended run records it in its ledger
and exits.

To run it from an attended Claude session, a person must remove or relax this
hook in .claude/settings.json first.
EOF
  exit 2
fi

exit 0
