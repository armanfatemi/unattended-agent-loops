#!/usr/bin/env bash
# scripts/lib/validate-tool-list.test.sh
#
# Unit test for scripts/lib/validate-tool-list.sh. Exits non-zero on any
# failure. Run from anywhere:
#   bash scripts/lib/validate-tool-list.test.sh
#
# It reads the REAL baseline lists out of .github/workflows/agent-loop.yml
# (the BASELINE_ALLOW / BASELINE_DENY block scalars of the "Assemble tool lists"
# step), so it proves the shipped baseline — not a copy — passes the grammar.
# The workflow also runs this test before assembling the lists.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${HERE}/../.." && pwd)"
WORKFLOW="${ROOT}/.github/workflows/agent-loop.yml"
# shellcheck source=scripts/lib/validate-tool-list.sh
. "${HERE}/validate-tool-list.sh"

PASS=0
FAIL=0
ok() {
  PASS=$((PASS + 1))
}
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

# Print the lines of the YAML block scalar `<key>: |` from the workflow.
block() {
  awk -v key="$1" '
    $0 ~ "^[[:space:]]*" key ":[[:space:]]*\\|[[:space:]]*$" {
      match($0, /^[[:space:]]*/); base = RLENGTH; inb = 1; next
    }
    inb {
      if ($0 ~ /^[[:space:]]*$/) next
      match($0, /^[[:space:]]*/)
      if (RLENGTH <= base) exit
      sub(/^[[:space:]]+/, ""); print
    }' "${WORKFLOW}"
}

ALLOW_BLOCK="$(block BASELINE_ALLOW)"
DENY_BLOCK="$(block BASELINE_DENY)"
if [ -n "${ALLOW_BLOCK}" ]; then ok; else bad "could not extract BASELINE_ALLOW from ${WORKFLOW}"; fi
if [ -n "${DENY_BLOCK}" ]; then ok; else bad "could not extract BASELINE_DENY from ${WORKFLOW}"; fi

# 1. Every shipped baseline entry matches the grammar.
while IFS= read -r e; do
  [ -n "$e" ] || continue
  if tool_entry_is_valid "$e"; then ok; else bad "baseline allow entry rejected: '$e'"; fi
done <<< "${ALLOW_BLOCK}"
while IFS= read -r e; do
  [ -n "$e" ] || continue
  if tool_entry_is_valid "$e"; then ok; else bad "baseline deny entry rejected: '$e'"; fi
done <<< "${DENY_BLOCK}"

# 2. Entries the design and probe results require to be present.
for must in 'Bash(scripts/lib/*)' 'Bash(gh run rerun:*)' 'Bash(gh run list:*)' \
  'Bash(gh run view:*)' 'Bash(gh run download:*)' 'Bash(rm:*)' 'Bash(date:*)' \
  'Bash(echo:*)' 'Bash(test:*)' 'Bash(touch:*)' 'Bash(diff:*)' \
  'Bash(gh pr create:*)' 'Bash(gh pr view:*)' 'Bash(gh pr list:*)' \
  'Bash(gh pr diff:*)' 'Bash(gh pr checks:*)' 'Bash(gh pr status:*)' 'Bash(gh pr comment:*)' \
  'Bash(gh pr edit:*)'; do
  if grep -qxF "$must" <<< "${ALLOW_BLOCK}"; then ok; else bad "baseline allow is missing $must"; fi
done
for must in 'Bash(gh pr merge:*)' 'Bash(gh pr review:*)' 'Bash(npx:*)' 'Bash(pnpm dlx:*)' 'Bash(bash:*)' \
  'Bash(sh:*)' 'Bash(python:*)' 'Bash(python3:*)' 'Bash(ssh:*)' 'Bash(nc:*)' \
  'Bash(openssl:*)' 'Bash(curl:*)' 'Bash(wget:*)' 'Bash(git config:*)' \
  'Bash(git remote:*)' 'Bash(git -c:*)' 'Bash(git push --force:*)' \
  'Bash(git push --delete:*)' 'Bash(gh api -X:*)' 'Bash(gh api --method:*)' \
  'Edit(scripts/**)' 'Write(scripts/**)' 'Edit(.claude/settings*)' \
  'Write(.claude/settings*)' 'Edit(.github/**)' 'Write(.github/**)'; do
  if grep -qxF "$must" <<< "${DENY_BLOCK}"; then ok; else bad "baseline deny is missing $must"; fi
done
# Probe P7: a redirect needs an Edit rule covering the target; the workspace
# rule and an absolute rule (leading //) must be expressible and valid.
if grep -qxF 'Edit(**)' <<< "${ALLOW_BLOCK}"; then ok; else bad "baseline allow is missing Edit(**)"; fi
# No absolute Edit/Write allow in the baseline — one over $RUNNER_TEMP
# would cover the runner's GITHUB_ENV/GITHUB_PATH command files.
if grep -qE '^(Edit|Write)\(/' <<< "${ALLOW_BLOCK}"; then bad "baseline allow must not contain an absolute Edit/Write rule"; else ok; fi
if grep -qF 'RUNNER_TEMP' "${WORKFLOW}" && grep -qE 'BASELINE_ALLOW=.*Edit\(' "${WORKFLOW}"; then
  bad "the workflow must not append an Edit rule to BASELINE_ALLOW at runtime"
else
  ok
fi
for good in 'Edit(**)' 'Edit(//home/runner/work/_temp/**)'; do
  if tool_entry_is_valid "$good"; then ok; else bad "path rule should be valid: $good"; fi
done
for badrule in 'Edit(///x)' 'Edit()' 'Edit(a b)' 'Edit(/x/**;y)'; do
  if tool_entry_is_valid "$badrule"; then bad "path rule should be invalid: $badrule"; else ok; fi
done
# Dropped per probe P5 (arbitrary code execution, no loop needs them). The
# bare `gh pr` group is out too: `gh pr -R <repo> merge` starts with `gh pr`,
# so a bare-group allow admits it and the `gh pr merge` deny misses it.
for mustnot in 'Bash(pnpm run:*)' 'Bash(pnpm exec:*)' 'Bash(npm run:*)' 'Bash(npm exec:*)' \
  'Bash(./node_modules/.bin/*)' 'Bash' 'Bash(gh api:*)' \
  'Bash(gh pr:*)' 'Bash(gh:*)' 'Bash(gh pr merge:*)' 'Bash(gh pr review:*)'; do
  if grep -qxF "$mustnot" <<< "${ALLOW_BLOCK}"; then bad "baseline allow must not contain $mustnot"; else ok; fi
done

# 2b. The staged helper scripts: one exact rule each, at the path the
# workflow stages them to, and no glob over that directory.
GUARD_DIR="$(sed -n 's/^  GUARD_DIR: //p' "${WORKFLOW}")"
if [ -n "${GUARD_DIR}" ]; then ok; else bad "no workflow-level GUARD_DIR in ${WORKFLOW}"; fi
for h in loop-ledger-append gh-api-read gh-actions-read write-retro-digest unattended-path-guard; do
  if grep -qxF "Bash(${GUARD_DIR}/scripts/lib/${h}.sh:*)" <<< "${ALLOW_BLOCK}"; then ok; else bad "baseline allow is missing the staged ${h}.sh"; fi
done
if [ "$(grep -c '^Bash(/' <<< "${ALLOW_BLOCK}")" = 5 ]; then ok; else bad "baseline allow has an absolute Bash rule other than the five staged helpers"; fi
for e in 'Bash(/opt/unattended-agent-guard/scripts/lib/*)' 'Bash(/opt/unattended-agent-guard/*)' \
  'Bash(/opt/unattended-agent-guard/scripts/lib/../../../../bin/bash:*)' 'Bash(/opt/unattended-agent-guard/scripts/lib/x.sh)' \
  'Bash(/opt/unattended-agent-guard/scripts/lib/sub/x.sh:*)' 'Bash(/opt/unattended-agent-guard/scripts/agent-precheck.sh:*)' \
  'Bash(/opt/unattended-agent-guard-2/scripts/lib/x.sh:*)' 'Bash(/opt/other/scripts/lib/x.sh:*)' 'Bash(/bin/bash:*)' \
  'Edit(/opt/unattended-agent-guard/scripts/lib/x.sh:*)'; do
  if tool_entry_is_valid "$e"; then bad "grammar accepted '$e'"; else ok; fi
done

# 3. Grammar rejections.
# shellcheck disable=SC2016 # `$(id)` is a literal test input, not an expansion
for e in 'Bash' 'Bash(*)' 'Bash(c*rl:*)' 'Bash(git * main)' 'Bash(-rf:*)' 'Bash(/usr/bin/curl:*)' \
  'Bash(git status && curl:*)' 'Bash(git status;curl:*)' 'Bash(echo $(id):*)' 'Bash(a|b:*)' \
  'bash' 'Bash()' 'Bash(git status:*) ' 'mcp__x__y' 'Edit(/etc/passwd)' \
  'Bash(git "status":*)'; do
  if tool_entry_is_valid "$e"; then bad "grammar accepted '$e'"; else ok; fi
done
# Grammar acceptances outside the baseline.
for e in 'Bash(gh api repos/octo-org/octo-repo/compare/*)' 'Bash(sh -c:*)' 'Bash(curl:*)' 'Edit(docs/x.md)'; do
  if tool_entry_is_valid "$e"; then ok; else bad "grammar rejected well-formed '$e'"; fi
done

# 4. End-to-end: extras that overlap the deny list are rejected (exit 1, no stdout).
run_validator() {
  BASELINE_ALLOW="${ALLOW_BLOCK}" BASELINE_DENY="${DENY_BLOCK}" EXTRA_ALLOWED_TOOLS="$1" \
    bash "${HERE}/validate-tool-list.sh" 2> /dev/null
}
for extra in 'Bash(sh -c:*)' 'Bash(curl:*)' 'Bash(curl https://example.com:*)' 'Bash(gh api:*)' \
  'Bash(gh:*)' 'Bash(gh pr:*)' 'Bash(gh pr merge 1:*)' 'Bash(gh pr review:*)' 'Bash(git push:*)' 'Bash(bash -c:*)' 'Bash(python3 -c:*)' \
  'Bash(npx prettier:*)' 'Bash(pnpm exec:*)' 'Bash(pnpm run build:*)' 'Bash(./node_modules/.bin/tsx:*)' \
  'WebFetch' 'Edit' 'Edit(.github/workflows/x.yml)' 'Write(scripts/lib/evil.sh)' \
  'Edit(.claude/settings.local.json)' 'Bash(git -c:*)' 'Bash(env:*)' \
  'Bash(gh api repos/x:*),Bash(curl:*)' 'Bash(*)' 'Bash' 'Bash(git status && curl:*)'; do
  if OUT="$(run_validator "$extra")"; then
    bad "validator accepted extra '$extra'"
  elif [ -n "$OUT" ]; then
    bad "validator printed output for rejected extra '$extra'"
  else
    ok
  fi
done

# 4b. End-to-end: a `gh` extra with a flag before the subcommand is rejected.
# `gh pr -R <repo> merge 5` starts with `gh pr -R`, not `gh pr merge`, so none
# of these overlaps a deny entry and only the flag-first rule stops them.
DENY_ENTRIES=()
while IFS= read -r e; do
  [ -n "$e" ] && DENY_ENTRIES+=("$e")
done <<< "${DENY_BLOCK}"
# Guard against a vacuous "no overlap" below: the list is populated, and the
# overlap test does fire on an entry that overlaps it.
if [ "${#DENY_ENTRIES[@]}" -gt 0 ] && tool_entry_conflicts 'Bash(gh pr merge 1:*)' "${DENY_ENTRIES[@]}"; then
  ok
else
  bad "the deny list did not load, or the overlap test no longer sees Bash(gh pr merge 1:*)"
fi
for extra in 'Bash(gh pr -R:*)' 'Bash(gh pr --repo octo-org/octo-repo:*)' 'Bash(gh pr -R octo-org/octo-repo merge:*)' \
  'Bash(gh -R:*)' 'Bash(gh --repo octo-org/octo-repo:*)' 'Bash(gh issue -R:*)' 'Bash(gh run --repo:*)'; do
  if tool_entry_conflicts "$extra" "${DENY_ENTRIES[@]}"; then
    bad "'$extra' overlaps a deny entry, so this case no longer exercises the flag-first rule"
  else
    ok
  fi
  if OUT="$(run_validator "$extra")"; then
    bad "validator accepted flag-before-subcommand extra '$extra'"
  elif [ -n "$OUT" ]; then
    bad "validator printed output for rejected extra '$extra'"
  else
    ok
  fi
done
# A flag AFTER the subcommand is an ordinary extra.
for extra in 'Bash(gh release view --repo octo-org/octo-repo:*)' 'Bash(gh label list --repo:*)'; do
  if run_validator "$extra" > /dev/null; then ok; else bad "validator rejected '$extra' (flag after the subcommand)"; fi
done

# 5. End-to-end: well-formed, non-conflicting extras are appended.
OUT="$(run_validator 'Bash(gh api repos/octo-org/octo-repo/compare/*), Bash(gh api repos/octo-org/octo-repo/pulls/*)')" \
  || bad "validator rejected valid read-only gh api extras"
ALLOWED_LINE="$(printf '%s\n' "$OUT" | sed -n 's/^ALLOWED_TOOLS=//p')"
DENIED_LINE="$(printf '%s\n' "$OUT" | sed -n 's/^DISALLOWED_TOOLS=//p')"
case "$ALLOWED_LINE" in
  *',Bash(gh api repos/octo-org/octo-repo/compare/*),Bash(gh api repos/octo-org/octo-repo/pulls/*)') ok ;;
  *) bad "extras not appended (trimmed) to ALLOWED_TOOLS: ${ALLOWED_LINE}" ;;
esac
case "$ALLOWED_LINE" in Read,*) ok ;; *) bad "ALLOWED_TOOLS does not start with the baseline" ;; esac
case "$DENIED_LINE" in *'Bash(curl:*)'*) ok ;; *) bad "DISALLOWED_TOOLS lost Bash(curl:*)" ;; esac
if [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = "2" ]; then ok; else bad "expected exactly two output lines"; fi

# 6. An empty extra list yields the baseline alone; an empty baseline fails.
OUT="$(run_validator '')" || bad "validator rejected an empty extra list"
case "$(printf '%s\n' "$OUT" | sed -n 's/^ALLOWED_TOOLS=//p')" in *',') bad "trailing comma with no extras" ;; *) ok ;; esac
if BASELINE_ALLOW='' BASELINE_DENY="${DENY_BLOCK}" EXTRA_ALLOWED_TOOLS='' bash "${HERE}/validate-tool-list.sh" > /dev/null 2>&1; then
  bad "validator accepted an empty baseline allow list"
else
  ok
fi

# 7. A malformed baseline entry fails the run too (not only extras).
if BASELINE_ALLOW="${ALLOW_BLOCK}"$'\n''Bash' BASELINE_DENY="${DENY_BLOCK}" EXTRA_ALLOWED_TOOLS='' \
  bash "${HERE}/validate-tool-list.sh" > /dev/null 2>&1; then
  bad "validator accepted a bare Bash baseline entry"
else
  ok
fi

echo "validate-tool-list: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
