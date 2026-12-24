#!/usr/bin/env bash
# scripts/lib/validate-endpoints.sh
#
# Validates the `extra_allowed_endpoints` input of
# .github/workflows/agent-loop.yml, in the `preflight` job, before the agent
# job hands the result to harden-runner (design notes C2 and C6).
#
# Usage:
#   EXTRA_ALLOWED_ENDPOINTS='<host:port> <host:port>' scripts/lib/validate-endpoints.sh
#
# Entries are separated by blanks or newlines. On success it prints the
# entries on ONE line, separated by single spaces (an empty line when there
# are none). On any invalid entry it prints one `::error::` line per problem
# to stderr and exits 1, with nothing on stdout.
#
# An entry is an exact lower-case DNS name and a port:
#   - at least two labels of [a-z0-9-], 1 to 63 characters each, neither
#     starting nor ending with `-`, 253 characters in all;
#   - a last label that starts with a letter, which excludes IPv4 addresses
#     (a bare address says nothing to a reviewer about who is behind it);
#   - a port from 1 to 65535, with no leading zero.
# No wildcard is accepted. harden-runner understands `*.example.com`, so one
# entry could otherwise open every host under a domain, or every host.
#
# The error text quotes the entry with `%q`, so a control character in it
# cannot start a workflow command of its own.

set -euo pipefail
export LC_ALL=C

LABEL='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
TLD='[a-z]([a-z0-9-]{0,61}[a-z0-9])?'
ENTRY_RE="^((${LABEL}\.)+${TLD}):([1-9][0-9]{0,4})\$"

# `read -a` splits without pathname expansion, so `*` stays a literal.
ENTRIES=()
IFS=$' \t\n' read -r -d '' -a ENTRIES <<< "${EXTRA_ALLOWED_ENDPOINTS:-}" || true

FAILED=0
if [ "${#ENTRIES[@]}" -gt 0 ]; then
  for ENTRY in "${ENTRIES[@]}"; do
    if [[ "${ENTRY}" =~ ${ENTRY_RE} ]]; then
      HOST="${ENTRY%:*}"
      PORT="${ENTRY##*:}"
      if [ "${#HOST}" -le 253 ] && [ "${PORT}" -le 65535 ]; then
        continue
      fi
    fi
    printf '::error::Invalid extra_allowed_endpoints entry %q: want an exact lower-case host name and a port, such as pypi.org:443. Wildcards, IP addresses and URLs are not accepted.\n' "${ENTRY}" >&2
    FAILED=1
  done
fi
[ "${FAILED}" -eq 0 ] || exit 1

if [ "${#ENTRIES[@]}" -gt 0 ]; then
  echo "${ENTRIES[*]}"
else
  echo
fi
