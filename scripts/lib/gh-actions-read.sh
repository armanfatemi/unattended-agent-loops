#!/usr/bin/env bash
# scripts/lib/gh-actions-read.sh
#
# Run ONE `gh run <list|view|download|rerun> ...` call authenticated as the
# job's default GITHUB_TOKEN instead of the ambient GH_TOKEN.
#
# Why: in the unattended agent loops (.github/workflows/agent-loop.yml)
# GH_TOKEN is the GitHub App installation token, which holds no Actions scope,
# while GITHUB_TOKEN carries the calling job's `actions: read`, when granted.
# `gh` prefers GH_TOKEN whenever it is set. The old in-prompt fix was a leading
# assignment, `GH_TOKEN="$GITHUB_TOKEN" gh run list ...`, but the agent's
# `--allowedTools` allowlist DENIES any command with a leading env assignment
# (probe P4a), so the agent calls this script instead; it is allowed
# through the `Bash(scripts/lib/*)` rule.
#
# Usage:
#   scripts/lib/gh-actions-read.sh list --workflow <file> --json databaseId,url
#   scripts/lib/gh-actions-read.sh download <run-id> --name <artifact> --dir <dir>
#
# Only the four `gh run` subcommands below are accepted. `rerun` is listed
# for loops that re-run cancelled checks, but it needs `actions: write`,
# which ci.yml does not let a loop caller grant: the agent holds this token,
# and that scope would also let it dispatch workflows. Expect a 403.
# Never use this for writes to PRs, issues or git: those must stay on the App.

set -euo pipefail

case "${1:-}" in
  list | view | download | rerun) ;;
  *)
    echo "gh-actions-read.sh: first argument must be one of list|view|download|rerun (got '${1:-}')." >&2
    exit 64
    ;;
esac

if [ -z "${GITHUB_TOKEN:-}" ]; then
  echo "gh-actions-read.sh: GITHUB_TOKEN is not set; nothing to authenticate the Actions read with." >&2
  exit 1
fi

GH_TOKEN="${GITHUB_TOKEN}" exec gh run "$@"
