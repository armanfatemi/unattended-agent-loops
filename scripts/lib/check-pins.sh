#!/usr/bin/env bash
# scripts/lib/check-pins.sh
#
# Fails on an action or a container image that is not pinned to content. Run
# by the "No unpinned actions or container images" step of
# .github/workflows/ci.yml, and in other repositories by the root action.yml
# (docs/guardrails-action.md).
#
# Usage, from the root of the repository to check:
#   check-pins.sh [path...]
#
#   path  a directory (read recursively) or a file. Default: .github/workflows,
#         and .github/actions if there is one. A path that does not exist is
#         a failure, so a wrong path cannot pass as "clean".
#
# A tag (`@v6`) is a mutable pointer: whoever controls the upstream repository
# can move it, and every workflow that names it runs the new code on its next
# trigger, on a runner that may hold a model API key and a write-capable App
# token. A 40-hex commit SHA cannot be moved. Nothing here updates the pins
# for you: bump them by hand, or enable Dependabot's `github-actions`
# ecosystem, which rewrites the SHA and its `# vX.Y.Z` comment together.
#
# The checks match text line by line and do not parse YAML. Where a line is
# ambiguous they refuse it: a bare `container:` key with its image on the
# next line, a `docker:` action (only a commit SHA satisfies rule 1), and a
# `docker:` image reference in a comment are all findings.
#
# Exit 0 when clean; exit 1 with `::error` lines otherwise.

set -euo pipefail

PATHS=()
if [ $# -eq 0 ]; then
  set -- .github/workflows
  if [ -d .github/actions ]; then set -- "$@" .github/actions; fi
fi
for P in "$@"; do
  # Repo-relative, with no `./` and no trailing `/`, so that GitHub attaches
  # the annotation to the file.
  P="${P#./}"
  while [ "${P}" != "${P%/}" ] && [ "${P}" != "/" ]; do P="${P%/}"; done
  P="${P:-.}"
  if [ ! -e "${P}" ]; then
    echo "::error::${P} does not exist, so its pins were not checked. Check out the repository first, and check the path."
    exit 1
  fi
  PATHS+=("${P}")
done

VIOLATIONS=0
Q="[\"']?"
COMMENT_RE='^[[:space:]]*#'

# search <regex>: matching lines as "<file>:<line>:<text>". No match is fine;
# a grep error is not, because the file it could not read was not checked.
search() {
  local rc=0
  HITS="$(grep -rnHE -- "$1" "${PATHS[@]}")" || rc=$?
  if [ "${rc}" -gt 1 ]; then
    echo "::error::Some files could not be read, so their pins were not checked."
    exit 1
  fi
}

# split <hit>
split() {
  local rest="${1#*:}"
  FILE="${1%%:*}"
  LINE_NO="${rest%%:*}"
  LINE="${rest#*:}"
}

# 1. Every non-local `uses:` must reference a full commit SHA.
USES_RE="^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*['\"]?"
LOCAL_RE="${USES_RE}\./"
PINNED_RE="${USES_RE}[^[:space:]'\"@]+@[0-9a-f]{40}(['\"]|[[:space:]]|\$)"
# The same key quoted, spaced from its colon, or inside a `{ ... }` mapping.
# There can be several on a line, and each value is judged by itself.
OTHER_USES_RE="(^[[:space:]]*(-[[:space:]]+)?|[{,][[:space:]]*)${Q}uses${Q}[[:space:]]*:"
OTHER_VALUE_RE="${OTHER_USES_RE}[[:space:]]*${Q}[^[:space:],}\"']*"
OTHER_OK_RE="${OTHER_USES_RE}[[:space:]]*${Q}(\./.*|[^@]+@[0-9a-f]{40})\$"

line_is_pinned() {
  local value
  if [[ "${LINE}" =~ ${USES_RE} ]]; then
    [[ "${LINE}" =~ ${LOCAL_RE} ]] || [[ "${LINE}" =~ ${PINNED_RE} ]]
    return
  fi
  [[ "${LINE}" =~ ${COMMENT_RE} ]] && return 0
  while IFS= read -r value; do
    [[ "${value}" =~ ${OTHER_OK_RE} ]] || return 1
  done < <(grep -oE -- "${OTHER_VALUE_RE}" <<<"${LINE}")
}

search "${OTHER_USES_RE}"
while IFS= read -r HIT; do
  [ -n "${HIT}" ] || continue
  split "${HIT}"
  if line_is_pinned; then continue; fi
  echo "::error file=${FILE},line=${LINE_NO}::Action is not pinned to a 40-hex commit SHA. Use \`owner/repo@<sha> # vX.Y.Z\`."
  echo "      ${HIT}"
  VIOLATIONS=$((VIOLATIONS + 1))
done <<<"${HITS}"

# 2. Container images must carry an `@sha256:` digest. The second pattern is
#    the `image` or `container` key quoted, spaced from its colon, or inside a
#    `{ ... }` mapping; it skips comment lines.
IMAGE_RE='^[[:space:]]*[A-Z0-9_]*_IMAGE:|^[[:space:]]*(image|container):|docker://|^[[:space:]]+[a-z0-9.-]+(/[a-z0-9._-]+)+(:[A-Za-z0-9._-]+)?[[:space:]]+-'
OTHER_IMAGE_RE="(^[[:space:]]*(-[[:space:]]+)?|[{,][[:space:]]*)${Q}(image|container)${Q}[[:space:]]*:"
search "${IMAGE_RE}|${OTHER_IMAGE_RE}"
while IFS= read -r HIT; do
  [ -n "${HIT}" ] || continue
  split "${HIT}"
  [[ "${HIT}" == *@sha256:* ]] && continue
  if [[ "${LINE}" =~ ${COMMENT_RE} ]] && ! [[ "${LINE}" =~ ${IMAGE_RE} ]]; then continue; fi
  # `container: { image: ... }` is one finding, and so is a line that
  # matches both patterns.
  echo "::error file=${FILE},line=${LINE_NO}::Container image is not pinned by digest. Append \`@sha256:<index digest>\`."
  echo "      ${HIT}"
  VIOLATIONS=$((VIOLATIONS + 1))
done <<<"${HITS}"

if [ "${VIOLATIONS}" -gt 0 ]; then
  echo "::error::${VIOLATIONS} unpinned action or image reference(s)."
  exit 1
fi
echo "Every action is SHA-pinned and every container image is digest-pinned."
