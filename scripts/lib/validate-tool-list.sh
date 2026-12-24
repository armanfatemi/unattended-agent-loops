#!/usr/bin/env bash
# scripts/lib/validate-tool-list.sh
#
# Validates and assembles the Claude CLI `--allowedTools` / `--disallowedTools`
# lists for the unattended agent loops (.github/workflows/agent-loop.yml,
# "Assemble tool lists" step). Design: docs/design-notes.md, note C1.
#
# Usage (as a command):
#   BASELINE_ALLOW='<entries>' BASELINE_DENY='<entries>' \
#   EXTRA_ALLOWED_TOOLS='<entries>' scripts/lib/validate-tool-list.sh
#
#   Entries are separated by newlines and/or commas; surrounding whitespace is
#   trimmed and blank entries are dropped. On success it prints two lines,
#     ALLOWED_TOOLS=<comma-joined baseline allow + extras>
#     DISALLOWED_TOOLS=<comma-joined baseline deny>
#   suitable for appending to "$GITHUB_ENV". On any invalid entry it prints one
#   `::error::` line per problem to stderr and exits 1 (nothing on stdout).
#
# Usage (as a library): `. scripts/lib/validate-tool-list.sh` exposes
#   tool_entry_is_valid <entry>             -> 0 when the entry matches the grammar
#   tool_entry_conflicts <extra> <deny...>  -> 0 when <extra> overlaps a deny entry
#   tool_entry_gh_flag_first <entry>        -> 0 when a `gh` rule has a flag before the subcommand
#
# ---------------------------------------------------------------------------
# Grammar (every entry, baseline AND extra, must match one of these; POSIX ERE)
# ---------------------------------------------------------------------------
#   bare tool : ^[A-Z][A-Za-z]+$                      e.g. Read, Grep, WebFetch
#               ...except bare `Bash`, which would allow every shell command.
#   Bash rule : ^Bash\([A-Za-z0-9_.][A-Za-z0-9_./-]*( [A-Za-z0-9_./:-]+)*(:\*|/\*)?\)$
#               e.g. Bash(git status:*), Bash(scripts/lib/*), Bash(gh api -X:*),
#                    Bash(gh api repos/octo-org/octo-repo/compare/*)
#   guard rule: ^Bash\(/opt/unattended-agent-guard/scripts/lib/[a-z0-9-]+\.sh:\*\)$
#               one helper script in the root-owned copy of the runtime (design
#               note C6). The only absolute command admitted: the file name is
#               spelled out, with no `/*` form, so neither a `..` nor another
#               file in that directory fits the rule.
#   path rule : ^(Read|Edit|Write)\((//)?[A-Za-z0-9_.*][A-Za-z0-9_./*-]*\)$
#               e.g. Edit(scripts/**), Write(.claude/settings*), Edit(**) (workspace),
#                    Edit(//home/runner/work/_temp/**) (absolute path: a leading `//`).
#               An Edit allow is what lets a shell redirect (`> file`) write: the CLI
#               blocks redirection unless an Edit rule covers a LITERAL target
#               (probes P7, P7h — a target holding a shell variable is denied
#               regardless). The baseline grants no absolute rule: an allow over
#               $RUNNER_TEMP would also cover the runner's GITHUB_ENV/GITHUB_PATH
#               files, so ledger/digest writes go through allowlisted scripts.
#
# Changes from the first draft of the grammar
#   (^([A-Za-z]+|Bash\([A-Za-z0-9_./*-]+( [A-Za-z0-9_-]+)*(:\*)?\))$):
#   - `*` is only legal as the rule's final `:*` (prefix) or `/*` (directory
#     glob) — keeps Bash(scripts/lib/*) valid, rejects Bash(*), Bash(c*rl:*)
#     and Bash(git * main).
#   - The command word may not start with `-` or `/` (the guard rule excepted).
#   - Later words also admit `/`, `.` and `:` so read-only `gh api <endpoint>`
#     extras and a script name such as `npm run format:check` can be expressed.
#   - Bare `Bash` is rejected outright.
#   - Path-scoped Read/Edit/Write rules are admitted so the deny list can carry
#     Edit(scripts/**) etc. (design note C1, "Self-protection").
#
# ---------------------------------------------------------------------------
# Extras rule (applies to EXTRA_ALLOWED_TOOLS only, never to the baseline)
# ---------------------------------------------------------------------------
# An extra may NEVER overlap a deny entry, in either direction:
#   - equal                         Bash(curl:*)          vs deny Bash(curl:*)
#   - narrower, inside a deny       Bash(sh -c:*)         vs deny Bash(sh:*)
#   - broader, covering a deny      Bash(gh api:*)        vs deny Bash(gh api -X:*)
#   - same tool, overlapping path   Edit(.github/x.yml)   vs deny Edit(.github/**)
#   - bare tool vs a rule of it     Edit                  vs deny Edit(scripts/**)
# The CLI's deny-beats-allow would mostly neutralise these at runtime anyway;
# rejecting them at assembly time makes an attempt to re-allow a denied verb a
# loud red run instead of a silently dead rule. The baseline is exempt because
# it intentionally pairs a broad allow with narrower denies
# (Bash(git push origin:*) + Bash(git push origin --force:*), Edit + Edit(scripts/**)).
#
# An extra may also never put a flag directly after `gh` or after `gh <group>`:
#   Bash(gh pr -R:*)   Bash(gh pr --repo owner/name:*)   Bash(gh -R:*)
# `gh` takes its inherited flags (`-R/--repo`) before the subcommand, so
# `gh pr -R <repo> merge 5` starts with `gh pr -R` and not with `gh pr merge`.
# An allow for that prefix admits the merge, the deny for `gh pr merge` never
# matches it, and the overlap rule above does not see it either (the two
# prefixes do not overlap). A flag after the subcommand is fine:
# Bash(gh release view --repo owner/name:*).

_TOOL_RE_BARE='^[A-Z][A-Za-z]+$'
_TOOL_RE_BASH='^Bash\([A-Za-z0-9_.][A-Za-z0-9_./-]*( [A-Za-z0-9_./:-]+)*(:\*|/\*)?\)$'
_TOOL_RE_GUARD='^Bash\(/opt/unattended-agent-guard/scripts/lib/[a-z0-9-]+\.sh:\*\)$'
_TOOL_RE_PATH='^(Read|Edit|Write)\((//)?[A-Za-z0-9_.*][A-Za-z0-9_./*-]*\)$'
# A flag as the word right after `gh`, or right after `gh <group>`.
_TOOL_RE_GH_FLAG_FIRST='^Bash\(gh( [^ -][^ ]*)? -'

tool_entry_is_valid() {
  local e="$1"
  [ "$e" = "Bash" ] && return 1
  [[ "$e" =~ $_TOOL_RE_BARE ]] && return 0
  [[ "$e" =~ $_TOOL_RE_BASH ]] && return 0
  [[ "$e" =~ $_TOOL_RE_GUARD ]] && return 0
  [[ "$e" =~ $_TOOL_RE_PATH ]] && return 0
  return 1
}

# 0 when a `gh` rule puts a flag before the subcommand (see "Extras rule").
tool_entry_gh_flag_first() {
  [[ "$1" =~ $_TOOL_RE_GH_FLAG_FIRST ]]
}

# Split "Tool(inner)" -> prints "Tool" and "inner" on two lines; bare -> "Tool" and "".
_tool_split() {
  local e="$1"
  if [[ "$e" == *"("*")" ]]; then
    local tool="${e%%(*}"
    local inner="${e#*(}"
    inner="${inner%)}"
    printf '%s\n%s\n' "$tool" "$inner"
  else
    printf '%s\n\n' "$e"
  fi
}

# Normalise a rule's inner text to a comparable prefix.
#   Bash: strip a trailing `:*`; a trailing `/*` becomes a directory prefix
#         ending in `/` (glob). Prints "<prefix>|<glob 0|1>".
#   path: strip trailing `*`s; always a prefix match. Prints "<prefix>|1".
_tool_norm() {
  local tool="$1" inner="$2"
  if [ "$tool" = "Bash" ]; then
    inner="${inner%:\*}"
    if [[ "$inner" == */\* ]]; then
      printf '%s|1\n' "${inner%\*}"
    else
      printf '%s|0\n' "$inner"
    fi
  else
    while [[ "$inner" == *\* ]]; do inner="${inner%\*}"; done
    printf '%s|1\n' "$inner"
  fi
}

_prefix_overlap() {
  # $1/$2 = prefix A / glob A, $3/$4 = prefix B / glob B
  local a="$1" ga="$2" b="$3" gb="$4"
  [ "$a" = "$b" ] && return 0
  [[ "$a" == "$b "* ]] && return 0
  [[ "$b" == "$a "* ]] && return 0
  [ "$gb" = "1" ] && [[ "$a" == "$b"* ]] && return 0
  [ "$ga" = "1" ] && [[ "$b" == "$a"* ]] && return 0
  return 1
}

tool_entry_conflicts() {
  local extra="$1"
  shift
  local et ei
  { read -r et; read -r ei; } < <(_tool_split "$extra")
  local d dt di en dn
  for d in "$@"; do
    { read -r dt; read -r di; } < <(_tool_split "$d")
    [ "$et" = "$dt" ] || continue
    # Bare tool on either side covers every rule of that tool.
    if [ -z "$ei" ] || [ -z "$di" ]; then
      return 0
    fi
    en="$(_tool_norm "$et" "$ei")"
    dn="$(_tool_norm "$dt" "$di")"
    if _prefix_overlap "${en%|*}" "${en##*|}" "${dn%|*}" "${dn##*|}"; then
      return 0
    fi
  done
  return 1
}

# Print newline/comma separated entries from $1, one per line, trimmed,
# blanks dropped. (bash 3.2 compatible: no namerefs, no mapfile.)
_tool_parse_list() {
  local item
  printf '%s\n' "$1" | tr ',' '\n' | while IFS= read -r item; do
    item="${item#"${item%%[![:space:]]*}"}"
    item="${item%"${item##*[![:space:]]}"}"
    [ -n "$item" ] && printf '%s\n' "$item"
  done
  return 0
}

validate_tool_lists() {
  local allow=() deny=() extra=() e
  while IFS= read -r e; do allow+=("$e"); done < <(_tool_parse_list "${BASELINE_ALLOW:-}")
  while IFS= read -r e; do deny+=("$e"); done < <(_tool_parse_list "${BASELINE_DENY:-}")
  while IFS= read -r e; do extra+=("$e"); done < <(_tool_parse_list "${EXTRA_ALLOWED_TOOLS:-}")

  local failed=0
  if [ "${#allow[@]}" -eq 0 ] || [ "${#deny[@]}" -eq 0 ]; then
    echo "::error::Baseline allow or deny list is empty — refusing to assemble an unrestricted tool list." >&2
    return 1
  fi
  for e in "${allow[@]}"; do
    if ! tool_entry_is_valid "$e"; then
      echo "::error::Invalid baseline allow entry: '$e'" >&2
      failed=1
    fi
  done
  for e in "${deny[@]}"; do
    if ! tool_entry_is_valid "$e"; then
      echo "::error::Invalid baseline deny entry: '$e'" >&2
      failed=1
    fi
  done
  if [ "${#extra[@]}" -gt 0 ]; then
    for e in "${extra[@]}"; do
      if ! tool_entry_is_valid "$e"; then
        echo "::error::Invalid extra_allowed_tools entry: '$e' (see the grammar in scripts/lib/validate-tool-list.sh)" >&2
        failed=1
      elif tool_entry_conflicts "$e" "${deny[@]}"; then
        echo "::error::extra_allowed_tools entry '$e' overlaps the deny list — extras may never re-allow a denied tool." >&2
        failed=1
      elif tool_entry_gh_flag_first "$e"; then
        echo "::error::extra_allowed_tools entry '$e' puts a flag before the gh subcommand — that prefix admits any subcommand after the flag, including denied ones. Name the subcommand first, e.g. Bash(gh release view --repo owner/name:*)." >&2
        failed=1
      fi
    done
  fi
  [ "$failed" -eq 0 ] || return 1

  local joined_allow joined_deny
  joined_allow="$(IFS=,; printf '%s' "${allow[*]}")"
  if [ "${#extra[@]}" -gt 0 ]; then
    joined_allow="${joined_allow},$(IFS=,; printf '%s' "${extra[*]}")"
  fi
  joined_deny="$(IFS=,; printf '%s' "${deny[*]}")"
  printf 'ALLOWED_TOOLS=%s\n' "$joined_allow"
  printf 'DISALLOWED_TOOLS=%s\n' "$joined_deny"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -euo pipefail
  validate_tool_lists
fi
