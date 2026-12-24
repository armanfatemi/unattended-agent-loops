#!/usr/bin/env bash
# scripts/lib/validate-endpoints.test.sh
#
# Unit test for scripts/lib/validate-endpoints.sh. Exits non-zero on any
# failure. Run from anywhere:
#   bash scripts/lib/validate-endpoints.test.sh

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="${HERE}/validate-endpoints.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

# Run where a file name could be picked up if an entry were ever globbed.
: > "${WORK}/a.example.com:443"
cd "${WORK}"

expect_out() { # <input> <expected stdout>
  local out
  if out="$(EXTRA_ALLOWED_ENDPOINTS="$1" bash "${CHECK}" 2> /dev/null)" && [ "${out}" = "$2" ]; then
    ok
  else
    bad "input '$1': got '${out:-}', want '$2'"
  fi
}
expect_fail() {
  local out
  if out="$(EXTRA_ALLOWED_ENDPOINTS="$1" bash "${CHECK}" 2> /dev/null)"; then
    bad "accepted '$1'"
  elif [ -n "${out}" ]; then
    bad "printed output for rejected input '$1'"
  else
    ok
  fi
}

expect_out '' ''
expect_out '   ' ''
expect_out 'proxy.golang.org:443' 'proxy.golang.org:443'
expect_out 'pypi.org:443 files.pythonhosted.org:443' 'pypi.org:443 files.pythonhosted.org:443'
# A folded or literal YAML scalar: runs of blanks and newlines collapse.
expect_out $'  pypi.org:443\n  a-b.example.co.uk:8443\t\n' 'pypi.org:443 a-b.example.co.uk:8443'
expect_out 'a.example.com:1 a.example.com:65535' 'a.example.com:1 a.example.com:65535'

# Wildcards: each would open more than one host.
for e in '*:443' '*.example.com:443' '*.com:443' 'a.*.com:443' '?.example.com:443' 'example.com:*' '[a].example.com:443'; do
  expect_fail "$e"
done
# Not host:port.
for e in 'example.com' 'example.com:' ':443' 'https://example.com:443' 'example.com:443/path' \
  'user@example.com:443' 'example.com:443:443' 'example.com,b.example.com:443' 'a.example.com:443,b.example.com:443'; do
  expect_fail "$e"
done
# Not a public DNS name: addresses, single labels, malformed labels.
for e in '10.0.0.1:443' '169.254.169.254:80' '[::1]:443' 'localhost:443' 'com:443' '-a.example.com:443' \
  'a-.example.com:443' 'a..example.com:443' '.example.com:443' 'example.com.:443' 'EXAMPLE.com:443' \
  'a_b.example.com:443' "$(printf 'a%.0s' {1..64}).example.com:443" 'example.123:443' 'exämple.com:443'; do
  expect_fail "$e"
done
# Ports out of range.
for e in 'example.com:0' 'example.com:65536' 'example.com:0443' 'example.com:99999999999999999999' 'example.com:-1' 'example.com:4 43'; do
  expect_fail "$e"
done
# Text that could mean something to a shell, an expression or a workflow command.
# shellcheck disable=SC2016 # literal test inputs
for e in '$(id).example.com:443' '`id`:443' '${{ secrets.X }}:443' 'egress-policy:audit' '::set-output:443' ';example.com:443' '--x.example.com:443'; do
  expect_fail "$e"
done
# One bad entry rejects the whole list.
expect_fail 'pypi.org:443 *:443'
expect_fail $'pypi.org:443\negress-policy: audit'
expect_fail $'pypi.org:443\rexample.com:443'

echo "validate-endpoints: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
