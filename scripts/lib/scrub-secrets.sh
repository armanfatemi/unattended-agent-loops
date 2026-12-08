#!/usr/bin/env bash
# scripts/lib/scrub-secrets.sh
#
# Redact known secret VALUES from files before they leave the runner
# (design note C3). GitHub masks registered secrets in
# the Actions UI log, but NOT inside an uploaded artifact, so the unattended
# agent's transcript, ledger and digest are scrubbed here before upload.
#
# Usage:
#   SCRUB_SECRET_NAMES="ANTHROPIC_API_KEY APP_TOKEN" \
#   ANTHROPIC_API_KEY=... APP_TOKEN=... \
#     scripts/lib/scrub-secrets.sh scrub FILE...
#   ... scripts/lib/scrub-secrets.sh check FILE...
#
#   scrub  replace every known form of every named value with
#          `[REDACTED:<NAME>]` in place, then run `check`.
#   check  never modifies anything; exits 1 if any form of any named value is
#          still present in any FILE.
#
# SCRUB_SECRET_NAMES is a space-separated list of ENVIRONMENT VARIABLE NAMES;
# the values are read from those variables, never from arguments, so they
# never appear in argv. A name whose variable is empty or unset is skipped
# (e.g. a token that was not minted on a backpressure-skip run). A missing
# FILE is skipped with a notice.
#
# Forms covered for each value: the plain value; standard base64 and
# unpadded base64url of the value and of the value followed by a newline
# (`echo "$X" | base64`); RFC 3986 percent-encoding (upper- and lower-case
# hex); and the lower- and upper-case hex encoding of its bytes. Replacement
# is a fixed-string match (perl `\Q...\E`), so characters special to sed or a
# regex in a value are matched literally. Longest forms are replaced first.
#
# Honest limit: a value that is split, wrapped, or otherwise transformed (a
# base64 blob in which it is not aligned, a line-wrapped base64) is not
# caught. Not exporting the secret and the egress block are the stronger
# controls; this is the last line on the artifact.
#
# Exit codes: 0 clean, 1 residue found (or a scrub failed), 2 usage error.
#
# NEVER add `set -x` to this file and never echo a value: the whole point is
# that the values do not reach any log.

set -euo pipefail
set +x

MIN_LEN=8

usage() {
  echo "usage: SCRUB_SECRET_NAMES='NAME ...' scrub-secrets.sh <scrub|check> FILE..." >&2
  exit 2
}

MODE="${1:-}"
case "${MODE}" in
  scrub | check) shift ;;
  *) usage ;;
esac
[ "$#" -ge 1 ] || usage

if [ -z "${SCRUB_SECRET_NAMES:-}" ]; then
  echo "scrub-secrets.sh: SCRUB_SECRET_NAMES is empty; nothing would be scrubbed." >&2
  exit 2
fi

b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
b64url() { b64 "$1" | tr '+/' '-_' | tr -d '='; }
hexl() { printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'; }

# RFC 3986: keep the unreserved set, percent-encode every other BYTE.
# $2 = printf format for the hex digits: %02X or %02x.
urlenc() {
  local LC_ALL=C s="$1" fmt="$2" out="" c i
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "${c}" in
      [A-Za-z0-9._~-]) out+="${c}" ;;
      *)
        # shellcheck disable=SC2059 # the format is one of two fixed literals
        out+="%$(printf "${fmt}" "'${c}")"
        ;;
    esac
  done
  printf '%s' "${out}"
}

FORMS=()
LABELS=()
KINDS=()
add_form() {
  local form="$1" label="$2" kind="$3" i
  [ -n "${form}" ] || return 0
  for i in "${!FORMS[@]}"; do
    [ "${FORMS[i]}" = "${form}" ] && return 0
  done
  FORMS+=("${form}")
  LABELS+=("${label}")
  KINDS+=("${kind}")
}

for NAME in ${SCRUB_SECRET_NAMES}; do
  if ! [[ "${NAME}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    echo "scrub-secrets.sh: '${NAME}' is not a valid environment variable name." >&2
    exit 2
  fi
  VALUE="${!NAME:-}"
  if [ -z "${VALUE}" ]; then
    echo "scrub-secrets.sh: ${NAME} is empty or unset; skipped."
    continue
  fi
  if [ "${#VALUE}" -lt "${MIN_LEN}" ]; then
    # Redacting a 1-7 character string would shred the files and still mean
    # nothing; a real credential is never that short, so this is a wiring bug.
    echo "scrub-secrets.sh: ${NAME} is shorter than ${MIN_LEN} characters; refusing (wiring error?)." >&2
    exit 2
  fi
  NL_VALUE="${VALUE}"$'\n'
  HEX="$(hexl "${VALUE}")"
  add_form "${VALUE}" "${NAME}" plain
  add_form "$(b64 "${VALUE}")" "${NAME}" base64
  add_form "$(b64 "${NL_VALUE}")" "${NAME}" base64
  add_form "$(b64url "${VALUE}")" "${NAME}" base64url
  add_form "$(b64url "${NL_VALUE}")" "${NAME}" base64url
  add_form "$(urlenc "${VALUE}" '%02X')" "${NAME}" url-encoded
  add_form "$(urlenc "${VALUE}" '%02x')" "${NAME}" url-encoded
  add_form "${HEX}" "${NAME}" hex
  add_form "$(printf '%s' "${HEX}" | tr 'a-f' 'A-F')" "${NAME}" hex
done

if [ "${#FORMS[@]}" -eq 0 ]; then
  echo "scrub-secrets.sh: no non-empty values to scrub."
  exit 0
fi

# Values travel to perl through the environment only (never argv, never the
# program text). Cleared again before the residue check.
export SCRUB_FORM_COUNT="${#FORMS[@]}"
for i in "${!FORMS[@]}"; do
  export "SCRUB_FORM_${i}=${FORMS[i]}" "SCRUB_LABEL_${i}=${LABELS[i]}"
done

scrub_file() {
  # -0777 slurps the whole file, so a value is matched even across what the
  # writer considered line boundaries. Counts go to STDERR (STDOUT is the
  # rewritten file under -i).
  perl -0777 -i -pe '
    BEGIN {
      @pairs = sort { length($b->[0]) <=> length($a->[0]) }
               map { [ $ENV{"SCRUB_FORM_$_"}, $ENV{"SCRUB_LABEL_$_"} ] }
               0 .. $ENV{SCRUB_FORM_COUNT} - 1;
    }
    for my $p (@pairs) {
      my ($form, $label) = @$p;
      my $repl = "[REDACTED:" . $label . "]";
      my $n = s/\Q$form\E/$repl/g;
      $count{$label} += $n if $n;
    }
    END {
      for my $l (sort keys %count) {
        print STDERR "  redacted $count{$l} occurrence(s) of $l in $ARGV\n";
      }
    }
  ' "$1"
}

STATUS=0
if [ "${MODE}" = scrub ]; then
  for f in "$@"; do
    if [ ! -f "${f}" ]; then
      echo "scrub-secrets.sh: ${f} does not exist; skipped."
      continue
    fi
    echo "Scrubbing ${f}"
    if ! scrub_file "${f}"; then
      echo "scrub-secrets.sh: scrubbing ${f} failed." >&2
      STATUS=1
    fi
  done
fi

for i in "${!FORMS[@]}"; do
  unset "SCRUB_FORM_${i}" "SCRUB_LABEL_${i}"
done
unset SCRUB_FORM_COUNT

# Residue check. The pattern goes to grep via a process substitution, so the
# value is never an argument and grep's output is discarded (-q).
for f in "$@"; do
  [ -f "${f}" ] || continue
  for i in "${!FORMS[@]}"; do
    if grep -qF -f <(printf '%s\n' "${FORMS[i]}") -- "${f}"; then
      echo "scrub-secrets.sh: ${f} still contains a ${KINDS[i]} form of ${LABELS[i]}." >&2
      STATUS=1
    fi
  done
done

if [ "${STATUS}" -ne 0 ]; then
  echo "scrub-secrets.sh: secret residue remains (mode=${MODE}); failing closed." >&2
  exit 1
fi
echo "scrub-secrets.sh: ${MODE} clean (${#FORMS[@]} form(s) across $# file(s))."
