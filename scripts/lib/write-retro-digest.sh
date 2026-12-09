#!/usr/bin/env bash
# scripts/lib/write-retro-digest.sh
#
# Write a reporting loop's Slack digest to $RUNNER_TEMP/retro-digest.json from
# the fixed-name workspace file `.retro-digest-input.json`. Meant for a loop
# that reports to a channel (a weekly retro, say): the shared workflow uploads
# the file in the run's artifact and a later job in the CALLER posts it, so
# the webhook never reaches the agent.
#
# Why a script: a shell redirect to a target containing a variable
# (`> "$RUNNER_TEMP/retro-digest.json"`) is denied by the pinned CLI (probe
# P7h), nothing is allowed to write under $RUNNER_TEMP directly, and JSON
# cannot travel on the command line or in a heredoc (the CLI rejects a brace
# followed by a quote, probe P7i). The agent writes the payload with the Write
# tool, then runs (allowed through the `Bash(scripts/lib/*)` rule):
#
#   scripts/lib/write-retro-digest.sh .retro-digest-input.json
#
# Refuses (non-zero exit, message on stderr, input left in place) unless the
# only argument is exactly `.retro-digest-input.json` (relative to the current
# directory), a regular non-symlink file of at most 256 KiB holding exactly one
# JSON object whose ONLY key is `text` and whose value is a string. Slack's
# control characters are escaped entirely (`&`→`&amp;`, then `<`→`&lt;`,
# `>`→`&gt;`), so no mention (`<!channel>`, `<!here>`, `<@U…>`,
# `<!subteam^…>`), channel link or `<url|label>` can fire. The input is read
# once (copied without dereferencing, the copy validated). The write is atomic
# (temp file in $RUNNER_TEMP + `mv`) and refuses a symlink or non-regular
# target. On success the input file is deleted. The input name is
# gitignored.

set -euo pipefail

die() {
  echo "write-retro-digest.sh: $*" >&2
  exit 1
}

[ -n "${RUNNER_TEMP:-}" ] || die "RUNNER_TEMP is not set."
INPUT_NAME=".retro-digest-input.json"
MAX_BYTES=262144
[ "$#" -eq 1 ] && [ "$1" = "${INPUT_NAME}" ] \
  || die "usage: write-retro-digest.sh ${INPUT_NAME} (write {\"text\": \"…\"} to that file with the Write tool first; no other argument is accepted)."
TEMP_REAL="$(cd -P -- "${RUNNER_TEMP}" 2>/dev/null && pwd)" \
  || die "RUNNER_TEMP '${RUNNER_TEMP}' is not a directory."

TARGET="${TEMP_REAL}/retro-digest.json"
[ ! -L "${TARGET}" ] || die "refusing to write: ${TARGET} is a symlink."
if [ -e "${TARGET}" ] && [ ! -f "${TARGET}" ]; then
  die "refusing to write: ${TARGET} exists and is not a regular file."
fi

WORKDIR="$(mktemp -d "${TEMP_REAL}/.retro-digest.XXXXXX")"
trap 'rm -rf -- "${WORKDIR:?}"' EXIT

# Read the input ONCE (`cp -P` never dereferences) and validate the copy.
cp -P -- "${INPUT_NAME}" "${WORKDIR}/input" 2>/dev/null \
  || die "${INPUT_NAME} does not exist or cannot be read."
[ ! -L "${WORKDIR}/input" ] || die "refusing ${INPUT_NAME}: it is a symlink."
[ -f "${WORKDIR}/input" ] || die "${INPUT_NAME} is not a regular file."
SIZE="$(wc -c < "${WORKDIR}/input" | tr -d ' ')"
[ "${SIZE}" -le "${MAX_BYTES}" ] || die "${INPUT_NAME} is ${SIZE} bytes; the limit is ${MAX_BYTES}."
if ! jq -e -s \
  'length == 1 and (.[0] | type == "object" and keys == ["text"] and (.text | type == "string"))' \
  "${WORKDIR}/input" > /dev/null 2>&1; then
  die "${INPUT_NAME} must hold exactly one JSON object {\"text\": \"<string>\"} with no other keys; left in place — fix it and re-run."
fi

# Escape Slack's control characters entirely (`&` first), so no `<!channel>`,
# `<@U…>`, `<#C…>` or `<url|label>` sequence survives as markup.
TMP="${WORKDIR}/out"
jq -c '{text: (.text | gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;"))}' "${WORKDIR}/input" > "${TMP}"
chmod 0644 "${TMP}"
# Re-check right before the rename: the target must not have become a
# symlink or a directory in the meantime (`mv` would follow a directory).
[ ! -L "${TARGET}" ] || die "refusing to write: ${TARGET} is a symlink."
if [ -e "${TARGET}" ] && [ ! -f "${TARGET}" ]; then
  die "refusing to write: ${TARGET} exists and is not a regular file."
fi
mv -f -- "${TMP}" "${TARGET}"
rm -f -- "${INPUT_NAME}"
