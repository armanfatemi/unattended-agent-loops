#!/usr/bin/env bash
# scripts/lib/agent-preamble.sh
#
# Prints the fixed text agent-loop.yml adds to the agent's system prompt
# (`--append-system-prompt`): where the helper scripts are, and where to find
# the policy and the ledger schema when the consumer repository has no copy
# (design note C6). Only the arguments and the presence of two files change
# it; nothing is read out of the workspace into it.
#
# A system prompt addition and not text in front of the loop prompt, so the
# prompt file still arrives exactly as committed.
#
# Usage:
#   agent-preamble.sh <guard-dir> <workspace>

set -euo pipefail

[ "$#" -eq 2 ] || { echo "usage: agent-preamble.sh <guard-dir> <workspace>" >&2; exit 2; }
GUARD_DIR="$1"
WORKSPACE="$2"

cat <<TEXT
Notes from the unattended loop runtime.

The runtime's helper scripts are in ${GUARD_DIR}/scripts/lib/, which is read-only:
- loop-ledger-append.sh
- gh-api-read.sh
- gh-actions-read.sh
- write-retro-digest.sh
- unattended-path-guard.sh
Where the prompt, a skill or a rule names one of these as scripts/lib/<name>, run it by its full path instead. Type the path literally as the first word of the command, with no interpreter in front and no shell variable, from the repository root. For example:
${GUARD_DIR}/scripts/lib/loop-ledger-append.sh .loop-ledger-entry.json
TEXT

if [ ! -f "${WORKSPACE}/.claude/rules/agent-autonomy.md" ] && [ -f "${GUARD_DIR}/.claude/rules/agent-autonomy.md" ]; then
  cat <<TEXT

This repository has no .claude/rules/agent-autonomy.md. The policy you run under is ${GUARD_DIR}/.claude/rules/agent-autonomy.md. Read it with the Read tool before you do anything else, and follow it.
TEXT
fi
if [ ! -f "${WORKSPACE}/loop-ledgers/README.md" ] && [ -f "${GUARD_DIR}/loop-ledgers/README.md" ]; then
  cat <<TEXT

This repository has no loop-ledgers/README.md. The ledger schema is ${GUARD_DIR}/loop-ledgers/README.md. Read it with the Read tool before you write a ledger entry.
TEXT
fi
