#!/usr/bin/env bash
# scripts/lib/loop-ledger-append.sh
#
# Append ONE loop-ledger entry (a JSON object read from the fixed-name file
# `.loop-ledger-entry.json`) to the file named by $LOOP_LEDGER_FILE, compacted
# onto a single JSONL line.
#
# Why a script: in the unattended agent loops (.github/workflows/
# agent-loop.yml) a shell redirect is only permitted when an Edit rule
# covers a LITERAL target, and a target containing a shell variable
# (`>> "$LOOP_LEDGER_FILE"`) is denied even when its expansion is covered
# (probe P7h). Nothing is allowed to write under $RUNNER_TEMP
# directly — an allow rule there would also cover the runner's
# GITHUB_ENV/GITHUB_PATH command files. JSON cannot travel on the command line
# or in a heredoc either: the CLI rejects a brace followed by a quote as
# "expansion obfuscation" (probe P7i). So the agent writes the entry to a
# fixed-name workspace file with the Write tool, then runs the copy the
# workflow staged outside the workspace (allowed by a rule for that one file):
#
#   /opt/unattended-agent-guard/scripts/lib/loop-ledger-append.sh .loop-ledger-entry.json
#
# The path in this repository, scripts/lib/loop-ledger-append.sh, is allowed
# too. Either way it runs from the repository root, where the entry file is.
#
# Refuses (non-zero exit, message on stderr, input file left in place) unless:
#   - the only argument is exactly `.loop-ledger-entry.json` (relative to the
#     current directory; no other name, no absolute path, no `..`), and that
#     file is a regular file, not a symlink, at most 256 KiB;
#   - it holds exactly one JSON value, and that value is an object;
#   - $LOOP_LEDGER_FILE is set, absolute, ends in `.jsonl`, and sits DIRECTLY
#     inside $RUNNER_TEMP (both resolved with `cd -P`, so `..` and symlinked
#     directories cannot point it elsewhere);
#   - the ledger file, if it exists, is a regular file and not a symlink.
# On success the entry is appended compacted onto one line and the input file
# is deleted. The input is read once (copied without dereferencing, then
# validated as the copy), and the new ledger is built in a private 0600 temp
# file beside the target and renamed over it, so the target is never written
# through a path that could be swapped for a symlink mid-run. Two concurrent
# appends are each all-or-nothing (the later rename wins; neither leaves a
# partial line). The schema itself is the loop's job
# (loop-ledgers/README.md); the shared workflow re-validates the whole
# file as JSONL after the agent exits. `.loop-ledger-entry.json` is kept out of
# commits by scripts/lib/stage-runtime.sh.

set -euo pipefail

die() {
  echo "loop-ledger-append.sh: $*" >&2
  exit 1
}

[ -n "${RUNNER_TEMP:-}" ] || die "RUNNER_TEMP is not set."
[ -n "${LOOP_LEDGER_FILE:-}" ] || die "LOOP_LEDGER_FILE is not set."
INPUT_NAME=".loop-ledger-entry.json"
MAX_BYTES=262144
[ "$#" -eq 1 ] && [ "$1" = "${INPUT_NAME}" ] \
  || die "usage: loop-ledger-append.sh ${INPUT_NAME} (write the entry to that file with the Write tool first; no other argument is accepted)."
case "${LOOP_LEDGER_FILE}" in
  /*) ;;
  *) die "LOOP_LEDGER_FILE must be an absolute path (got '${LOOP_LEDGER_FILE}')." ;;
esac
case "${LOOP_LEDGER_FILE}" in
  *.jsonl) ;;
  *) die "LOOP_LEDGER_FILE must name a .jsonl file (got '${LOOP_LEDGER_FILE}')." ;;
esac

TEMP_REAL="$(cd -P -- "${RUNNER_TEMP}" 2>/dev/null && pwd)" \
  || die "RUNNER_TEMP '${RUNNER_TEMP}' is not a directory."
LEDGER_DIR="$(dirname -- "${LOOP_LEDGER_FILE}")"
DIR_REAL="$(cd -P -- "${LEDGER_DIR}" 2>/dev/null && pwd)" \
  || die "the ledger's directory '${LEDGER_DIR}' does not exist."
[ "${DIR_REAL}" = "${TEMP_REAL}" ] \
  || die "LOOP_LEDGER_FILE must sit directly inside RUNNER_TEMP (${TEMP_REAL}); its directory resolves to ${DIR_REAL}."

TARGET="${TEMP_REAL}/$(basename -- "${LOOP_LEDGER_FILE}")"

# Private scratch dir in the ledger's own directory, so the final `mv` is a
# same-filesystem rename. mktemp creates it 0700 and files below 0600.
WORKDIR="$(mktemp -d "${TEMP_REAL}/.loop-ledger-append.XXXXXX")"
trap 'rm -rf -- "${WORKDIR:?}"' EXIT

# Read the input ONCE: `cp -P` copies a symlink as a symlink (never its
# target), so the checks below run on the copy, and a swap of the original
# after this point changes nothing.
cp -P -- "${INPUT_NAME}" "${WORKDIR}/entry" 2>/dev/null \
  || die "${INPUT_NAME} does not exist or cannot be read."
[ ! -L "${WORKDIR}/entry" ] || die "refusing ${INPUT_NAME}: it is a symlink."
[ -f "${WORKDIR}/entry" ] || die "${INPUT_NAME} is not a regular file."
SIZE="$(wc -c < "${WORKDIR}/entry" | tr -d ' ')"
[ "${SIZE}" -le "${MAX_BYTES}" ] || die "${INPUT_NAME} is ${SIZE} bytes; the limit is ${MAX_BYTES}."
if ! jq -e -s 'length == 1 and (.[0] | type == "object")' "${WORKDIR}/entry" > /dev/null 2>&1; then
  die "${INPUT_NAME} must hold exactly one JSON object (the ledger entry); left in place — fix it and re-run."
fi

# Build the whole new ledger privately — the existing content (copied the
# same no-dereference way) plus the new line — then rename it over the
# target. Nothing is ever appended through a path the agent could swap.
[ ! -L "${TARGET}" ] || die "refusing to append: ${TARGET} is a symlink."
NEW="${WORKDIR}/ledger"
: > "${NEW}"
if [ -e "${TARGET}" ]; then
  cp -P -- "${TARGET}" "${WORKDIR}/current" || die "cannot read ${TARGET}."
  [ ! -L "${WORKDIR}/current" ] || die "refusing to append: ${TARGET} is a symlink."
  [ -f "${WORKDIR}/current" ] || die "refusing to append: ${TARGET} exists and is not a regular file."
  cat -- "${WORKDIR}/current" > "${NEW}"
  # Keep the JSONL line-aligned if the existing file lacks a final newline.
  if [ -s "${NEW}" ] && [ "$(tail -c 1 -- "${NEW}" | od -An -c | tr -d ' ')" != '\n' ]; then
    printf '\n' >> "${NEW}"
  fi
fi
jq -c . "${WORKDIR}/entry" >> "${NEW}"
chmod 0600 "${NEW}"

# Re-check immediately before the rename: `mv` onto a directory would move
# INTO it; onto a symlink it replaces the link itself (never its target).
[ ! -L "${TARGET}" ] || die "refusing to append: ${TARGET} became a symlink."
if [ -e "${TARGET}" ] && [ ! -f "${TARGET}" ]; then
  die "refusing to append: ${TARGET} exists and is not a regular file."
fi
mv -f -- "${NEW}" "${TARGET}"
rm -f -- "${INPUT_NAME}"
