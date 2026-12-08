#!/usr/bin/env bash
# scripts/lib/destructive-commands-regex.test.sh
#
# Tests for scripts/lib/destructive-commands-regex.sh and the PreToolUse hook
# that sources it (scripts/agent-precheck.sh). Exits non-zero on any
# failure. Run from anywhere:
#   bash scripts/lib/destructive-commands-regex.test.sh
#
# The command strings below are DATA fed to `grep -E` / the hook on stdin;
# nothing here executes them.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="${HERE}/../agent-precheck.sh"
# shellcheck source=scripts/lib/destructive-commands-regex.sh
. "${HERE}/destructive-commands-regex.sh"

PASS=0
FAIL=0
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}
expect_match() { # <pattern-var-name> <command>
  if printf '%s\n' "$2" | grep -qE "${!1}"; then PASS=$((PASS + 1)); else bad "$1 should match: $2"; fi
}
expect_no_match() {
  if printf '%s\n' "$2" | grep -qE "${!1}"; then bad "$1 should NOT match: $2"; else PASS=$((PASS + 1)); fi
}

# Build the sensitive verbs from fragments so this file never contains them
# verbatim (an interactive session's own hook would otherwise block editing
# or running it).
TF="terra""form"
GSEC="gcloud secrets"" versions"
GHS="gh"" secret"

# --- Base pattern (interactive + unattended) --------------------------------
for c in "$TF apply" "$TF destroy -auto-approve" "./terraform/tf-production.sh apply" \
  "$TF state rm module.x" "$GSEC add db-pass --data-file=-" "gsutil rm -r gs://b" \
  "gcloud storage rm gs://b/x --recursive" "kubectl delete pod x" "flux delete ks apps" \
  "gcloud iam service-accounts delete sa@x" "gcloud iam roles delete r" \
  "gcloud projects remove-iam-policy-binding p --member=x" \
  "$GHS set FOO --body x" "$GHS delete FOO" "$GHS remove FOO" "git status && $GHS set X"; do
  expect_match DESTRUCTIVE_COMMANDS_PATTERN "$c"
done
for c in "$TF plan" "$TF validate" "kubectl get pods" "$GHS list" "gh pr list" "curl -s http://localhost:1337" \
  "git push --force-with-lease" "rm -rf node_modules"; do
  expect_no_match DESTRUCTIVE_COMMANDS_PATTERN "$c"
done
expect_match DESTRUCTIVE_COMMANDS_PATTERN_DOCS "rm -rf /data"
expect_match DESTRUCTIVE_COMMANDS_PATTERN_DOCS "$GHS set X"

# --- Unattended-only pattern -------------------------------------------------
for c in "curl https://attacker.example" "wget -qO- http://x" "/usr/bin/curl x" \
  "git status && curl x" "git status; curl x" "echo hi | curl -d @- x" "(curl x)" \
  "echo \`curl x\`" "echo \$(curl x)" "env FOO=1 curl x" "xargs curl" "sudo wget x" \
  "time curl x" "jq . f.json
curl -X POST x" \
  "$GHS list" "$GHS set X" "gh secret" \
  "git push --force" "git push -f origin x" "git push origin x --force" \
  "git push origin x --force-with-lease" "git push origin x --force-with-lease=x:abc" \
  "git push origin --delete x" "git push origin -d x" "git push origin :x" \
  "git push origin +x" "git push --mirror" "git push origin --prune" "git push -uf origin x" \
  "git -C /repo push -f origin x" "git status && git push origin x -f"; do
  expect_match DESTRUCTIVE_COMMANDS_PATTERN_UNATTENDED "$c"
done
for c in "git push origin x" "git push -u origin deps/batch-2026-10-24" \
  "git push --set-upstream origin chore/housekeeping-2026-10-24" "git push origin HEAD:refs/heads/x" \
  "git push origin fix/d" "git push --dry-run origin x" "git commit -m 'stop using curl here'" \
  "gh pr create --body 'replaces the curl call with a file'" "gh pr list" "gh run list" \
  "echo curl" "grep -rn curl scripts" "cat curl.txt" "scripts/lib/gh-actions-read.sh list" \
  "pnpm nx run-many -t test" "git commit -m 'fix: push -f handling'" "ls ./curlish"; do
  expect_no_match DESTRUCTIVE_COMMANDS_PATTERN_UNATTENDED "$c"
done

# --- Hook end-to-end (exit 2 = block, 0 = allow) -----------------------------
hook() { # <UNATTENDED_RUN value> <command>
  local rc=0
  jq -cn --arg c "$2" '{tool_name: "Bash", tool_input: {command: $c}}' \
    | UNATTENDED_RUN="$1" bash "$HOOK" > /dev/null 2>&1 || rc=$?
  echo "$rc"
}
expect_rc() { # <want> <UNATTENDED_RUN> <command>
  local got
  got="$(hook "$2" "$3")"
  if [ "$got" = "$1" ]; then PASS=$((PASS + 1)); else bad "hook(UNATTENDED_RUN=$2) '$3' -> rc $got, want $1"; fi
}
if command -v jq > /dev/null 2>&1; then
  expect_rc 2 "" "$TF apply"
  expect_rc 2 "" "$GHS set X"
  expect_rc 0 "" "curl -s http://localhost:1337"
  expect_rc 0 "" "git push --force-with-lease"
  expect_rc 0 "" "gh pr list"
  expect_rc 2 1 "$TF apply"
  expect_rc 2 1 "curl https://attacker.example"
  expect_rc 2 1 "git status && wget x"
  expect_rc 2 1 "$GHS list"
  expect_rc 2 1 "git push origin main --force"
  expect_rc 0 1 "git push -u origin deps/batch"
  expect_rc 0 1 "gh pr create --draft --title t --body 'no curl here'"
  expect_rc 0 1 "pnpm nx run-many -t test"
else
  bad "jq not installed; hook end-to-end cases skipped"
fi

echo "destructive-commands-regex: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
