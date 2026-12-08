#!/usr/bin/env bash
# scripts/lib/gh-api-read.sh
#
# GET-only wrapper over `gh api` for the unattended agent loops, restricted to
# a handful of read endpoints on this repository.
#
# Why: a per-loop allow rule such as `Bash(gh api repos/<owner>/<repo>/pulls/*)`
# is not read-only. The baseline denies (`Bash(gh api -X:*)`, `-f`, `--input`, …)
# only match those flags directly after `api`; placed AFTER the endpoint they
# still match the allow prefix, so `-X PUT …/pulls/1/merge` or a review
# approval reached the App token. This script accepts only
#
#   scripts/lib/gh-api-read.sh <endpoint> [--jq <expr>] [--paginate]
#
# and always runs `gh api --method GET <endpoint> …`. Any other flag (-X,
# --method, -f, -F, --field, --raw-field, --input, -H, --hostname, …), a
# repeated option, or an extra positional is rejected. Allowed through the
# `Bash(scripts/lib/*)` rule. Authenticates with the ambient GH_TOKEN (the
# App installation token), exactly like the `gh api` call it replaces.
#
# The `--jq` filter runs inside gh's embedded jq, which can read the process
# environment (`env`, `$ENV`), stdin (`input`, `inputs`) and write to stderr
# (`debug`, `stderr`). So (a) a filter naming any of env, $ENV, input, inputs,
# debug, stderr, $__loc__, $__prog_name or $__prog_args as a whole word is
# rejected, and (b) gh runs under `env -i` with only PATH (fixed), HOME,
# GH_TOKEN (or GITHUB_TOKEN when GH_TOKEN is unset) and GH_HOST (if set), so
# no other secret is in its environment even if a filter got through.
#
# The repository is $GITHUB_REPOSITORY, which the Actions runner sets. It
# must be a plain `owner/name` slug and is escaped before it goes into the
# pattern. The agent cannot usefully change it: a leading `VAR=x` assignment
# is denied by the allowlist (docs/cli-permission-probes.md, P4a), `export`
# and `env` are not allowed, and a different value would still only yield
# GET requests under an installation token scoped to this repository.
#
# Endpoint grammar:
#   ^repos/<owner>/<repo>/(pulls|contents|compare|commits|issues)/[A-Za-z0-9_./:?=&%+-]*$
# plus: no `..` PATH SEGMENT and no percent-encoded `.` or `/` (`%2e`, `%2f`).
# A bare `..` substring is allowed on purpose: the compare API's range syntax
# is `base...head` / `base..head`, which a loop comparing branches uses.

set -euo pipefail

die() {
  echo "gh-api-read.sh: $*" >&2
  exit 64
}

REPO_SLUG="${GITHUB_REPOSITORY:-}"
[[ "${REPO_SLUG}" =~ ^[A-Za-z0-9_-]+/[.]?[A-Za-z0-9_-][A-Za-z0-9_.-]*$ ]] \
  || die "GITHUB_REPOSITORY ('${REPO_SLUG}') is not an owner/name slug; refusing to guess the repository."
# A dot is the only regex metacharacter the slug grammar admits.
ENDPOINT_RE="^repos/${REPO_SLUG//./\\.}/(pulls|contents|compare|commits|issues)/[A-Za-z0-9_./:?=&%+-]*\$"

[ "$#" -ge 1 ] || die "usage: gh-api-read.sh <endpoint> [--jq <expr>] [--paginate]"
ENDPOINT="$1"
shift

[[ "${ENDPOINT}" =~ ${ENDPOINT_RE} ]] \
  || die "endpoint '${ENDPOINT}' is not an allowed read on repos/${REPO_SLUG} (pulls|contents|compare|commits|issues)."
case "/${ENDPOINT%%\?*}/" in
  */../*) die "endpoint '${ENDPOINT}' contains a '..' path segment." ;;
esac
shopt -s nocasematch
case "${ENDPOINT}" in
  *%2e* | *%2f*) die "endpoint '${ENDPOINT}' contains a percent-encoded '.' or '/'." ;;
esac
shopt -u nocasematch

JQ_SET=0
JQ_EXPR=""
PAGINATE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --jq)
      [ "${JQ_SET}" -eq 0 ] || die "--jq given more than once."
      [ "$#" -ge 2 ] || die "--jq needs an expression."
      JQ_SET=1
      JQ_EXPR="$2"
      shift 2
      ;;
    --paginate)
      [ "${PAGINATE}" -eq 0 ] || die "--paginate given more than once."
      PAGINATE=1
      shift
      ;;
    *)
      die "unsupported argument '$1'; only <endpoint> [--jq <expr>] [--paginate] are accepted (GET only)."
      ;;
  esac
done

# Whole-word match; `\$?` also catches the `$`-prefixed spellings ($ENV,
# $__loc__, …). `.environment` or `.input_url` do not match; a field literally
# named `.env` or `.input` is refused too (fail closed).
JQ_DENY_RE='(^|[^A-Za-z0-9_])[$]?(env|ENV|input|inputs|debug|stderr|__loc__|__prog_name|__prog_args)([^A-Za-z0-9_]|$)'
if [ "${JQ_SET}" -eq 1 ] && [[ "${JQ_EXPR}" =~ ${JQ_DENY_RE} ]]; then
  die "--jq expression uses '${BASH_REMATCH[0]}'; env, \$ENV, input(s), debug, stderr and \$__loc__/\$__prog_* are not allowed."
fi

GH_BIN="$(command -v gh || true)"
case "${GH_BIN}" in
  /*) [ -x "${GH_BIN}" ] || die "gh at ${GH_BIN} is not executable." ;;
  *) die "gh not found on PATH." ;;
esac

ARGS=(api --method GET "${ENDPOINT}")
if [ "${JQ_SET}" -eq 1 ]; then
  # `--jq=<expr>` so an expression beginning with `-` is never read as a flag.
  ARGS+=("--jq=${JQ_EXPR}")
fi
if [ "${PAGINATE}" -eq 1 ]; then
  ARGS+=(--paginate)
fi

# Minimal environment for gh: nothing else from the caller's environment
# (ANTHROPIC_API_KEY, a tracker token, …) reaches it.
GH_ENV=(PATH=/usr/bin:/bin "HOME=${HOME:-/nonexistent}")
if [ -n "${GH_TOKEN:-}" ]; then
  GH_ENV+=("GH_TOKEN=${GH_TOKEN}")
elif [ -n "${GITHUB_TOKEN:-}" ]; then
  GH_ENV+=("GITHUB_TOKEN=${GITHUB_TOKEN}")
fi
if [ -n "${GH_HOST:-}" ]; then
  GH_ENV+=("GH_HOST=${GH_HOST}")
fi

exec env -i "${GH_ENV[@]}" "${GH_BIN}" "${ARGS[@]}"
