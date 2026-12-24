#!/usr/bin/env bash
# scripts/lib/stage-runtime.sh
#
# Copies the loop runtime out of its own checkout into a root-owned,
# read-only directory, then deletes the checkout. Run by the "Stage the
# runtime" step of .github/workflows/agent-loop.yml, right after that
# checkout and before anything else has run (design notes C1 and C6).
#
# Usage:
#   stage-runtime.sh <runtime-checkout> <runtime-sha> <guard-dir> <workspace>
#
#   <runtime-checkout>  checkout of the repository that holds agent-loop.yml,
#                       at <runtime-sha>, inside <workspace>. In a repository
#                       that vendors the runtime it is a second checkout of
#                       that same repository.
#   <runtime-sha>       `job.workflow_sha`. NOT `github.sha`, which names the
#                       caller's commit.
#   <guard-dir>         where the copies go, /opt/unattended-agent-guard.
#   <workspace>         the consumer's checkout.
#
# What is staged, always from the commit's blobs and never from the working
# tree: the PreToolUse hook, every scripts/lib/ file, agent-loop.yml (the
# tool-list test reads its baseline), and, when the runtime has them, the
# policy and the ledger schema. A settings overlay that runs the staged hook
# is generated beside them. It also sets the default permission mode: a
# `defaultMode` in the consumer's committed `.claude/settings.json` applies in
# headless runs, and the bypass mode there would void the tool lists. The
# overlay takes precedence over it (docs/design-notes.md, C6).
#
# Modes: directories and `*.sh` 0555, everything else 0444. The agent runs
# the helper scripts directly (`bash <path>` is on its deny list), and that
# needs the execute bit.
#
# Writes to $GITHUB_OUTPUT: `dir`, `settings`, and `manifest`, the
# `sha256sum` lines of every staged file. Step outputs live in the job
# context, which nothing on the runner can rewrite, so later steps compare
# the directory with the manifest. The files are root-owned from here on, but
# the setup steps still have sudo: the "Lock the guard" step re-checks the
# manifest and then revokes it.
#
# The scratch files the agent writes (for the ledger and digest scripts, and
# the pull request text of the starter-loop prompts) are added to the
# consumer's `.git/info/exclude`, so a consumer needs no `.gitignore` entry to
# keep them out of a commit.
#
# Fails closed, writing no outputs, on: a sha that is not 40 hex digits or not
# the checkout's HEAD, a missing required file, a staged path that is not a
# regular file, no sudo, or a copy that differs from its blob.

set -euo pipefail

die() {
  echo "::error::stage-runtime.sh: $*" >&2
  exit 1
}

[ "$#" -eq 4 ] || die "usage: stage-runtime.sh <runtime-checkout> <runtime-sha> <guard-dir> <workspace>"
RUNTIME="$1"
SHA="$2"
GUARD_DIR="$3"
WORKSPACE="$4"
[ -n "${GITHUB_OUTPUT:-}" ] || die "GITHUB_OUTPUT is not set."

[[ "${SHA}" =~ ^[0-9a-f]{40}$ ]] || die "the runtime commit '${SHA}' is not a 40-hex SHA."
case "${GUARD_DIR}" in /?*) ;; *) die "the guard directory must be an absolute path." ;; esac
# The checkout is deleted below; never delete anything but a directory
# strictly inside the workspace.
case "${RUNTIME}" in
  */../* | */..) die "the runtime checkout path contains '..'." ;;
  "${WORKSPACE}"/?*) ;;
  *) die "the runtime checkout '${RUNTIME}' is not inside the workspace." ;;
esac
# Without its own .git, git would answer from the workspace's repository.
[ -d "${RUNTIME}/.git" ] && [ ! -L "${RUNTIME}/.git" ] || die "${RUNTIME} is not a repository of its own."
[ -d "${WORKSPACE}/.git" ] || die "${WORKSPACE} is not a git checkout."

rt_git() { git --git-dir="${RUNTIME}/.git" "$@"; }

HEAD_SHA="$(rt_git rev-parse HEAD)"
[ "${HEAD_SHA}" = "${SHA}" ] \
  || die "the runtime checkout is at ${HEAD_SHA}, not at the workflow's commit ${SHA}."
sudo -n true 2> /dev/null \
  || die "sudo is unavailable, so the hook cannot be placed in a root-owned directory. If a runner-hardening step disabled sudo, it must run without that option; the workflow revokes sudo itself before the agent starts."

REQUIRED=(
  scripts/agent-precheck.sh
  scripts/lib/destructive-commands-regex.sh
  scripts/lib/loop-ledger-append.sh
  scripts/lib/gh-api-read.sh
  scripts/lib/gh-actions-read.sh
  scripts/lib/write-retro-digest.sh
  scripts/lib/unattended-path-guard.sh
  .github/workflows/agent-loop.yml
)
for f in "${REQUIRED[@]}"; do
  rt_git cat-file -e "${SHA}:${f}" 2> /dev/null || die "the runtime commit ${SHA} has no ${f}."
done

BUILD="$(mktemp -d)"
trap 'chmod -R u+w "${BUILD:?}"; rm -rf "${BUILD:?}"' EXIT
mkdir "${BUILD}/guard"

# Each line: "<mode> <type> <object>", a tab, the path.
MANIFEST=""
while IFS=$'\t' read -r META f; do
  case "${META}" in
    "100644 blob "* | "100755 blob "*) ;;
    *) die "${f} is not a regular file in the runtime commit (${META})." ;;
  esac
  mkdir -p "${BUILD}/guard/$(dirname "${f}")"
  rt_git cat-file blob "${SHA}:${f}" > "${BUILD}/guard/${f}"
  SUM="$(rt_git cat-file blob "${SHA}:${f}" | sha256sum | cut -d' ' -f1)"
  MANIFEST+="${SUM}  ${f}"$'\n'
done < <(rt_git -c core.quotePath=false ls-tree -r --full-tree "${SHA}" -- \
  scripts/agent-precheck.sh scripts/lib/ .github/workflows/agent-loop.yml \
  .claude/rules/agent-autonomy.md loop-ledgers/README.md)

jq -n --arg hook "bash ${GUARD_DIR}/scripts/agent-precheck.sh" \
  '{disableAllHooks: false,
    permissions: {defaultMode: "default"},
    hooks: {PreToolUse: [{matcher: "Bash",
                          hooks: [{type: "command", command: $hook}]}]}}' \
  > "${BUILD}/guard/settings.json"
MANIFEST+="$(sha256sum < "${BUILD}/guard/settings.json" | cut -d' ' -f1)  settings.json"$'\n'

sudo rm -rf "${GUARD_DIR:?}"
sudo cp -R "${BUILD}/guard" "${GUARD_DIR}"
sudo chown -R root:root "${GUARD_DIR}"
sudo find "${GUARD_DIR}" -type f ! -name '*.sh' -exec chmod 0444 {} +
sudo find "${GUARD_DIR}" -type f -name '*.sh' -exec chmod 0555 {} +
sudo find "${GUARD_DIR}" -type d -exec chmod 0555 {} +

# Prove the staged copies match the commit's blobs.
(cd "${GUARD_DIR}" && printf '%s' "${MANIFEST}" | sha256sum -c - > /dev/null) \
  || die "a staged file does not match the runtime commit."

for name in /.loop-ledger-entry.json /.retro-digest-input.json /.loop-pr-body.md; do
  mkdir -p "${WORKSPACE}/.git/info"
  echo "${name}" >> "${WORKSPACE}/.git/info/exclude"
done

rm -rf "${RUNTIME:?}"

{
  echo "dir=${GUARD_DIR}"
  echo "settings=${GUARD_DIR}/settings.json"
  echo "manifest<<GUARD_MANIFEST_EOF"
  printf '%s' "${MANIFEST}"
  echo "GUARD_MANIFEST_EOF"
} >> "${GITHUB_OUTPUT}"

echo "Staged the runtime from ${SHA} in ${GUARD_DIR}:"
printf '%s' "${MANIFEST}"
