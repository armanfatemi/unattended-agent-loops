#!/usr/bin/env bash
# scripts/lib/scrub-secrets.test.sh
#
# Unit test for scripts/lib/scrub-secrets.sh, using FAKE secrets only.
# Exits non-zero on any failure. Run from anywhere:
#   bash scripts/lib/scrub-secrets.test.sh

set -euo pipefail
set +x

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRUB="${HERE}/scrub-secrets.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

# Fake values. SPECIAL carries characters special to sed, basic/extended
# regex, perl and the shell: . * [ ] ^ $ \ / & | + ? ( ) { } and a quote.
export FAKE_PLAIN="sk-ant-fake-0123456789abcdefXYZ"
export FAKE_TOKEN="ghs_FakeInstallationToken0123456789"
export FAKE_SPECIAL='a.b*c[d]^$e\f/g&h|i+j?(k){l}"m'"'"'n'
export FAKE_EMPTY=""
# Long enough that GNU `base64` would wrap its encoding at 76 columns.
FAKE_LONG="sk-ant-api03-$(printf 'Fake%04d' $(seq 1 14) | tr -d ' ')"
export FAKE_LONG
NAMES="FAKE_PLAIN FAKE_TOKEN FAKE_SPECIAL FAKE_EMPTY FAKE_LONG"

b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
hexl() { printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'; }

contains() { grep -qF -f <(printf '%s\n' "$2") -- "$1"; }

# --- 1. every form of every value is redacted, in a log AND a JSONL ledger --
LOG="${WORK}/agent-output.log"
LEDGER="${WORK}/loop-ledger.jsonl"
SPECIAL_URL_UPPER='a.b%2Ac%5Bd%5D%5E%24e%5Cf%2Fg%26h%7Ci%2Bj%3F%28k%29%7Bl%7D%22m%27n'
SPECIAL_URL_LOWER="$(printf '%s' "${SPECIAL_URL_UPPER}" | perl -pe 's/%([0-9A-F]{2})/"%".lc($1)/ge')"
{
  echo "plain: ${FAKE_PLAIN} and ${FAKE_TOKEN}"
  echo "special: ${FAKE_SPECIAL}"
  echo "b64: $(b64 "${FAKE_PLAIN}")"
  echo "b64nl: $(printf '%s\n' "${FAKE_TOKEN}" | base64 | tr -d '\n')"
  echo "b64 special: $(b64 "${FAKE_SPECIAL}")"
  echo "url upper: ${SPECIAL_URL_UPPER}"
  echo "url lower: ${SPECIAL_URL_LOWER}"
  echo "hex: $(hexl "${FAKE_TOKEN}")"
  echo "HEX: $(hexl "${FAKE_SPECIAL}" | tr 'a-f' 'A-F')"
  echo "Authorization: Bearer ${FAKE_TOKEN}"
  echo "regex bait: axbxc and a.b and literal [d] stay"
  echo "long: ${FAKE_LONG} long-b64: $(b64 "${FAKE_LONG}")"
} > "${LOG}"
# Hand-written JSONL (no jq dependency). FAKE_SPECIAL is left out: JSON would
# escape its `"` and `\`, and that escaped spelling is a different string (a
# known limit of fixed-string scrubbing).
{
  printf '{"outcome":"done","surprises":["token %s"]}\n' "${FAKE_TOKEN}"
  printf '{"raw":"%s","b64":"%s"}\n' "${FAKE_PLAIN}" "$(b64 "${FAKE_PLAIN}")"
} > "${LEDGER}"

OUT="$(SCRUB_SECRET_NAMES="${NAMES}" bash "${SCRUB}" scrub "${LOG}" "${LEDGER}" "${WORK}/missing.json" 2>&1)" \
  && ok || bad "scrub exited non-zero on scrubbable input: ${OUT}"

for v in "${FAKE_PLAIN}" "${FAKE_TOKEN}" "${FAKE_SPECIAL}" "${FAKE_LONG}"; do
  for form in "${v}" "$(b64 "${v}")" "$(hexl "${v}")"; do
    for f in "${LOG}" "${LEDGER}"; do
      if contains "${f}" "${form}"; then bad "a form survived in $(basename "${f}")"; else ok; fi
    done
  done
done
for form in "${SPECIAL_URL_UPPER}" "${SPECIAL_URL_LOWER}" "$(printf '%s\n' "${FAKE_TOKEN}" | base64 | tr -d '\n')"; do
  if contains "${LOG}" "${form}"; then bad "url/b64-newline form survived"; else ok; fi
done
grep -qF '[REDACTED:FAKE_PLAIN]' "${LOG}" && ok || bad "FAKE_PLAIN label missing"
grep -qF '[REDACTED:FAKE_TOKEN]' "${LOG}" && ok || bad "FAKE_TOKEN label missing"
grep -qF '[REDACTED:FAKE_SPECIAL]' "${LOG}" && ok || bad "FAKE_SPECIAL label missing"
grep -qF 'Authorization: Bearer [REDACTED:FAKE_TOKEN]' "${LOG}" && ok || bad "bearer line not redacted in place"
# Regex metacharacters must be literal: `a.b` must not have eaten `axbxc`.
grep -qF 'regex bait: axbxc and a.b and literal [d] stay' "${LOG}" && ok || bad "fixed-string match over-matched"
if command -v jq > /dev/null 2>&1; then
  jq -e . "${LEDGER}" > /dev/null && ok || bad "ledger is no longer valid JSONL after scrubbing"
fi
grep -qF '"surprises":["token [REDACTED:FAKE_TOKEN]"]' "${LEDGER}" && ok || bad "ledger token not redacted in place"
grep -qF 'missing.json does not exist; skipped' <<< "${OUT}" && ok || bad "missing file not reported as skipped"
grep -qF 'FAKE_EMPTY is empty or unset; skipped' <<< "${OUT}" && ok || bad "empty value not skipped"

# The script's own output must never contain a value.
for v in "${FAKE_PLAIN}" "${FAKE_TOKEN}" "${FAKE_SPECIAL}"; do
  if grep -qF -f <(printf '%s\n' "${v}") <<< "${OUT}"; then bad "script output leaked a value"; else ok; fi
done

# --- 2. check mode: clean file passes, residue fails, file is untouched -----
OUT="$(SCRUB_SECRET_NAMES="${NAMES}" bash "${SCRUB}" check "${LOG}" 2>&1)" \
  && ok || bad "check failed on an already-scrubbed file: ${OUT}"

GITCONFIG="${WORK}/config"
printf '[http]\n\textraheader = AUTHORIZATION: basic %s\n' "$(b64 "${FAKE_TOKEN}")" > "${GITCONFIG}"
BEFORE="$(cat "${GITCONFIG}")"
if OUT="$(SCRUB_SECRET_NAMES="${NAMES}" bash "${SCRUB}" check "${GITCONFIG}" 2>&1)"; then
  bad "check passed on a file holding a base64 token"
else
  ok
fi
[ "$(cat "${GITCONFIG}")" = "${BEFORE}" ] && ok || bad "check mode modified the file"
grep -qF 'base64 form of FAKE_TOKEN' <<< "${OUT}" && ok || bad "check did not name the residue kind/label"
if grep -qF -f <(printf '%s\n' "$(b64 "${FAKE_TOKEN}")") <<< "${OUT}"; then bad "check output leaked a value"; else ok; fi

# --- 3. usage errors -------------------------------------------------------
if SCRUB_SECRET_NAMES="${NAMES}" bash "${SCRUB}" bogus "${LOG}" > /dev/null 2>&1; then
  bad "unknown mode accepted"
else ok; fi
if SCRUB_SECRET_NAMES="" bash "${SCRUB}" scrub "${LOG}" > /dev/null 2>&1; then
  bad "empty SCRUB_SECRET_NAMES accepted"
else ok; fi
if SCRUB_SECRET_NAMES='BAD-NAME' bash "${SCRUB}" scrub "${LOG}" > /dev/null 2>&1; then
  bad "invalid variable name accepted"
else ok; fi
if FAKE_SHORT=abc SCRUB_SECRET_NAMES='FAKE_SHORT' bash "${SCRUB}" scrub "${LOG}" > /dev/null 2>&1; then
  bad "a value shorter than 8 characters was accepted"
else ok; fi
if SCRUB_SECRET_NAMES="${NAMES}" bash "${SCRUB}" scrub > /dev/null 2>&1; then
  bad "no FILE argument accepted"
else ok; fi

# --- 4. a file with no secrets is left byte-identical ----------------------
CLEAN="${WORK}/clean.log"
printf 'nothing to see\n' > "${CLEAN}"
SCRUB_SECRET_NAMES="${NAMES}" bash "${SCRUB}" scrub "${CLEAN}" > /dev/null 2>&1 && ok || bad "scrub of clean file failed"
[ "$(cat "${CLEAN}")" = "nothing to see" ] && ok || bad "clean file was modified"

echo "scrub-secrets.test.sh: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
