#!/usr/bin/env bash
# scripts/loop-report.sh
#
# Reports what the unattended agent loops did over the last days: runs by
# outcome, the pull requests they opened and what became of them, cost, and
# the notes the agents left. No model and no agent is involved. What the
# report cannot see: docs/loop-report.md.
#
# Usage:
#   scripts/loop-report.sh [--repo <owner>/<name>] [--days <n>] [--json]
#
#   --repo   the repository to report on. Default: the `origin` remote of the
#            current directory.
#   --days   how far back to look, 1 to 365. Default: 7.
#   --json   print one JSON object instead of Markdown.
#   --help   print this text.
#
# Exit codes: 0 the report was printed, 2 it could not be made (bad arguments,
# a missing tool, or the repository is unreadable). Something smaller that
# could not be read is named in the report, and its values are "unknown".
#
# READ-ONLY. Every call goes through gh_get, which accepts a short list of
# endpoints and always runs `gh api --method GET`.
#
# UNTRUSTED INPUT. The ledger is written by an agent that reads text from
# strangers. Its strings are data here: jq cleans and caps them, the Markdown
# shows each inside one code span, and none is ever part of a command, a jq
# program or a format string. The zip files are untrusted too: see unpack.
#
# Needs bash (3.2 is enough), gh, jq, git, unzip and standard tools.

set -euo pipefail
set +x
export LC_ALL=C

REPO=""
BASE=""
TMP=""
API_ERROR=""

# Limits. The artifact also carries the transcript, hence the larger number.
MAX_ZIP_BYTES=52428800
MAX_FILE_BYTES=1048576
MAX_ZIP_FILES=100
MAX_RUNS=300
RETENTION_DAYS=90

die() {
  echo "loop-report.sh: $*" >&2
  exit 2
}

usage() { sed -n '3,/^$/{s/^# \{0,1\}//;p;}' "${BASH_SOURCE[0]}"; }

# ---------------------------------------------------------------------------
# gh_get <endpoint>
#
# The only place that runs gh. One argument, so a caller cannot add a flag;
# the endpoint must match the list below in full; the method is always GET.
# The answer goes to stdout, every page of it for a list, except for a request
# for a single item (`per_page=1`).
# ---------------------------------------------------------------------------
gh_get() {
  [ "$#" -eq 1 ] || return 1
  local endpoint="$1" base re page
  base="repos/${REPO//./\\.}"
  re="^${base}(/(pulls/[0-9]+|actions/(workflows|workflows/[0-9]+/runs|runs/[0-9]+/(artifacts|jobs)|artifacts/[0-9]+/zip)))?([?]per_page=(1|100)(&created=%3E%3D[0-9TZ:-]+)?)?\$"
  [[ "${endpoint}" =~ ${re} ]] || return 1
  case "${endpoint}" in
    *per_page=100*) page="--paginate" ;;
    *) page="" ;;
  esac
  gh api --method GET ${page:+"${page}"} "${endpoint}" 2> "${TMP}/stderr" < /dev/null
}

set_api_error() {
  API_ERROR="$(grep '^gh: ' "${TMP}/stderr" 2> /dev/null | head -n 1 | cut -c 5-200 || true)"
  [ -n "${API_ERROR}" ] || API_ERROR="the request failed"
}

# api_get <endpoint> <output file>: one or more JSON objects, one per page.
# Returns 1 with the reason in API_ERROR.
api_get() {
  API_ERROR=""
  if ! gh_get "$1" > "$2"; then
    set_api_error
    return 1
  fi
  if ! jq -es 'length > 0 and all(type == "object")' "$2" > /dev/null 2>&1; then
    API_ERROR="unexpected answer from the API"
    return 1
  fi
}

note() { jq -cn --arg text "$1" '$text' >> "${TMP}/notes"; }

repo_from_origin() {
  local url re host="${GH_HOST:-github.com}"
  url="$(git config --get remote.origin.url 2> /dev/null || true)"
  [ -n "${url}" ] || die "no origin remote here; pass --repo <owner>/<name>."
  url="${url%/}"
  url="${url%.git}"
  re="^(https?://([^/@]*@)?|ssh://git@|git@)${host//./\\.}[:/]([^/:]+/[^/:]+)\$"
  [[ "${url}" =~ ${re} ]] || die "the origin remote is not a repository on ${host}; pass --repo <owner>/<name>."
  REPO="${BASH_REMATCH[3]}"
}

# ---------------------------------------------------------------------------
# jq definitions shared by the programs below. `clean` is what every string
# written by an agent goes through:
#   - invisible and direction-changing characters are dropped, control
#     characters and line separators become spaces, so it is one line;
#   - backticks become quotes, so it cannot close a code span;
#   - `::` and `##[` are broken up. The runner reads both as commands, the
#     second one anywhere in a line;
#   - it is cut to a maximum length.
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016 # jq variables, not shell ones
JQ_DEFS='
def clean($max):
  (if type == "string" then . else tojson end)
  | gsub("[\\p{Cf}]"; "") | gsub("[\\p{Cc}\\p{Zl}\\p{Zp}]"; " ")
  | gsub(" +"; " ") | sub("^ "; "") | sub(" $"; "")
  | gsub("`"; "\u0027") | gsub(":(?=:)"; ": ") | gsub("##\\["; "## [")
  | if length > $max then .[0:$max] + "…" else . end;
# The items of a list field, over every line of the ledger. A lone value is
# read as a list of one.
def items($field): [.[] | .[$field] | if type == "array" then .[] else . end | select(. != null)];
# A number in a believable range, or null. The first test drops NaN.
def num($max): if type == "number" and . == . and . >= 0 and . <= $max then . else null end;
def total: map(select(. != null)) | if length == 0 then null else add end;
'

# ---------------------------------------------------------------------------
# Which workflows are loops: every `loop-*.yml`, and every other workflow whose
# latest run in the window called agent-loop.yml. The API names the reusable
# workflows of a run, so no workflow file has to be read.
# ---------------------------------------------------------------------------
collect_runs() {
  local id file state query total got
  query="created=%3E%3D${SINCE}"
  api_get "repos/${REPO}/actions/workflows?per_page=100" "${TMP}/workflows" \
    || die "cannot list the workflows of ${REPO}: ${API_ERROR}"
  jq -r '.workflows[] | select(.path | startswith(".github/workflows/"))
         | [.id, (.path | sub(".*/"; "")), .state] | @tsv' "${TMP}/workflows" > "${TMP}/workflow-list"

  while IFS=$'\t' read -r id file state; do
    case "${file}" in
      agent-loop.yml | agent-loop.yaml) continue ;;
      loop-*) ;;
      *)
        if ! api_get "repos/${REPO}/actions/workflows/${id}/runs?per_page=1&${query}" "${TMP}/runs"; then
          note "Cannot read the runs of ${file} (${API_ERROR}), so it is not known whether it is a loop."
          continue
        fi
        jq -e 'any(.workflow_runs[].referenced_workflows[]?; .path | test("/agent-loop\\.ya?ml(@|$)"))' \
          "${TMP}/runs" > /dev/null || continue
        ;;
    esac
    if ! api_get "repos/${REPO}/actions/workflows/${id}/runs?per_page=100&${query}" "${TMP}/runs"; then
      note "Cannot read the runs of ${file} (${API_ERROR}). It is missing from this report."
      continue
    fi
    total="$(jq -s '.[0].total_count' "${TMP}/runs")"
    got="$(jq -s 'map(.workflow_runs | length) | add' "${TMP}/runs")"
    [ "${total}" = "${got}" ] || note "GitHub returned only ${got} of ${total} runs of ${file}. Use a shorter window."

    # A fork can add a workflow of any name in its pull request, and its run
    # could upload an artifact that looks like a ledger.
    jq -c --arg workflow "${file}" '.workflow_runs[]
      | {run_id: .id, created_at, status, conclusion, workflow: $workflow,
         own: (.head_repository.id != null and .head_repository.id == .repository.id)}' "${TMP}/runs" > "${TMP}/found"
    got="$(jq -s 'map(select(.own | not)) | length' "${TMP}/found")"
    [ "${got}" -eq 0 ] || note "${got} runs of ${file} came from a fork and were left out."
    jq -c 'select(.own) | del(.own)' "${TMP}/found" >> "${TMP}/all-runs"
    jq -cn --arg file "${file}" --arg state "${state}" '{workflow: $file, state: $state}' >> "${TMP}/loops"
  done < "${TMP}/workflow-list"

  jq -cs --argjson max "${MAX_RUNS}" 'sort_by(.created_at, .run_id) | reverse | .[0:$max][]' "${TMP}/all-runs" > "${TMP}/run-list"
  got="$(jq -s 'length' "${TMP}/all-runs")"
  [ "${got}" -le "${MAX_RUNS}" ] \
    || note "Only the newest ${MAX_RUNS} runs were read; $((got - MAX_RUNS)) older ones were not. Use a shorter window."
}

# ---------------------------------------------------------------------------
# unpack <zip file>: writes ${TMP}/ledger and, when there is one,
# ${TMP}/metrics. Returns 1 with the reason in REFUSED.
#
# Nothing is extracted by name: the content of the two expected files is
# streamed to files with fixed names here, so an entry cannot choose where it
# lands or become a link. An archive with a link or an escaping path is refused
# all the same, because upload-artifact makes neither.
# ---------------------------------------------------------------------------
REFUSED=""
unpack() {
  local zip="$1" count
  rm -f "${TMP}/ledger" "${TMP}/metrics"
  REFUSED="it is not a readable zip file"
  unzip -Z -h "${zip}" > "${TMP}/zip-head" 2> /dev/null < /dev/null || return 1
  count="$(sed -n 's/.*number of entries: \([0-9][0-9]*\)$/\1/p' "${TMP}/zip-head" | tail -n 1)"
  [ -n "${count}" ] || return 1
  REFUSED="it holds more than ${MAX_ZIP_FILES} files"
  [ "${#count}" -le 6 ] && [ "${count}" -le "${MAX_ZIP_FILES}" ] || return 1
  REFUSED="it is not a readable zip file"
  unzip -Z -1 "${zip}" > "${TMP}/zip-names" 2> /dev/null < /dev/null || return 1
  unzip -Z -s "${zip}" > "${TMP}/zip-list" 2> /dev/null < /dev/null || return 1
  # A line break in a name would let one entry pose as several.
  [ "$(wc -l < "${TMP}/zip-names" | tr -d ' ')" = "${count}" ] || return 1
  REFUSED="it holds a link or a special file"
  ! grep -qE '^[lbcps][-r?]' "${TMP}/zip-list" || return 1
  REFUSED="it holds a path that leaves its directory"
  # shellcheck disable=SC1003 # a literal backslash
  ! grep -qE '^/|^[A-Za-z]:|(^|/)\.\.(/|$)|\\' "${TMP}/zip-names" || return 1
  REFUSED="it does not hold exactly one loop-ledger.jsonl"
  [ "$(grep -cxF loop-ledger.jsonl "${TMP}/zip-names" || true)" = 1 ] || return 1
  stream "${zip}" loop-ledger.jsonl "${TMP}/ledger" || return 1
  # The metrics are optional: without them the cost is unknown, no more.
  if [ "$(grep -cxF run-metrics.json "${TMP}/zip-names" || true)" = 1 ]; then
    stream "${zip}" run-metrics.json "${TMP}/metrics" || rm -f "${TMP}/metrics"
  fi
  REFUSED=""
}

# stream <zip file> <entry> <output file>: at most MAX_FILE_BYTES, counted on
# what comes out and not on the size the archive claims. The empty password
# keeps unzip from asking for one at the terminal.
stream() {
  local rc=0
  unzip -p -P '' "$1" "$2" 2> /dev/null < /dev/null | head -c "$((MAX_FILE_BYTES + 1))" > "$3" || rc=$?
  REFUSED="$2 is larger than ${MAX_FILE_BYTES} bytes"
  [ "$(wc -c < "$3")" -le "${MAX_FILE_BYTES}" ] || return 1
  REFUSED="$2 cannot be read"
  [ "${rc}" -eq 0 ] || return 1
}

# ---------------------------------------------------------------------------
# One record per run and loop, in ${TMP}/records.
# ---------------------------------------------------------------------------
# no_ledger <run as JSON> <loop name or ""> <reason>
no_ledger() {
  jq -c --arg loop "$2" --arg reason "$3" "${JQ_DEFS}"'
    . + {kind: "no_ledger", loop: (if $loop == "" then null else $loop end), reason: ($reason | clean(300))}' \
    <<< "$1" >> "${TMP}/records"
}

# why_no_artifact <run id> <conclusion> <created_at>
why_no_artifact() {
  if [ "$2" = "cancelled" ]; then
    # GitHub cancels an older pending run when a new one queues. Such a run
    # has no job with a step.
    if ! api_get "repos/${REPO}/actions/runs/$1/jobs?per_page=100" "${TMP}/jobs"; then
      echo "cancelled; unknown whether it had started"
    elif jq -es 'any(.[].jobs[]?; (.steps | length) > 0)' "${TMP}/jobs" > /dev/null; then
      echo "cancelled after it had started"
    else
      echo "cancelled while pending: no job had started"
    fi
  elif [[ "$3" < "${RETENTION_START}" ]]; then
    echo "no artifact, and older than the ${RETENTION_DAYS}-day retention"
  elif [ "$2" = "success" ]; then
    echo "ended (success) without uploading a ledger"
  else
    echo "ended ($2) without uploading a ledger: it crashed early, or the upload was refused"
  fi
}

read_run() {
  local run="$1" id created status conclusion loop artifact size expired rc
  IFS=$'\t' read -r id created status conclusion \
    < <(jq -r '[.run_id, .created_at, .status, (.conclusion // "no conclusion")] | @tsv' <<< "${run}")
  if [ "${status}" != "completed" ]; then
    jq -c '. + {kind: "in_progress", loop: null}' <<< "${run}" >> "${TMP}/records"
    return
  fi
  if ! api_get "repos/${REPO}/actions/runs/${id}/artifacts?per_page=100" "${TMP}/artifacts"; then
    no_ledger "${run}" "" "unknown: cannot list its artifacts (${API_ERROR})"
    return
  fi
  # The loop's name comes from the artifact's name, which the workflow sets,
  # and not from the ledger. A re-run uploads the name again: the newest wins.
  jq -rs --arg id "${id}" '[.[].artifacts[] | . as $a | .name
      | capture("\\Aloop-ledger-(?<loop>[A-Za-z0-9][A-Za-z0-9_.-]{0,63})-" + $id + "\\z") | . + {a: $a}]
    | group_by(.loop)[] | max_by(.a.created_at, .a.id)
    | [.loop, .a.id, .a.size_in_bytes, .a.expired] | @tsv' "${TMP}/artifacts" > "${TMP}/ledgers"
  if [ ! -s "${TMP}/ledgers" ]; then
    no_ledger "${run}" "" "$(why_no_artifact "${id}" "${conclusion}" "${created}")"
    return
  fi
  while IFS=$'\t' read -r loop artifact size expired; do
    if [ "${expired}" = "true" ]; then
      no_ledger "${run}" "${loop}" "the artifact has expired"
      continue
    fi
    if ! [[ "${size}" =~ ^[0-9]{1,8}$ ]] || [ "${size}" -gt "${MAX_ZIP_BYTES}" ]; then
      no_ledger "${run}" "${loop}" "the artifact was refused: it is larger than ${MAX_ZIP_BYTES} bytes"
      continue
    fi
    rc=0
    gh_get "repos/${REPO}/actions/artifacts/${artifact}/zip" | head -c "$((MAX_ZIP_BYTES + 1))" > "${TMP}/zip" || rc=$?
    if [ "$(wc -c < "${TMP}/zip")" -gt "${MAX_ZIP_BYTES}" ]; then
      no_ledger "${run}" "${loop}" "the artifact was refused: it is larger than ${MAX_ZIP_BYTES} bytes"
    elif [ "${rc}" -ne 0 ]; then
      set_api_error
      no_ledger "${run}" "${loop}" "unknown: cannot download its artifact (${API_ERROR})"
    elif ! unpack "${TMP}/zip"; then
      no_ledger "${run}" "${loop}" "the artifact was refused: ${REFUSED}"
    elif ! read_ledger "${run}" "${loop}" "${id}"; then
      no_ledger "${run}" "${loop}" "the artifact was refused: loop-ledger.jsonl holds no JSON object"
    fi
  done < "${TMP}/ledgers"
}

# read_ledger <run as JSON> <loop> <run id>
#
# The last line that names this run decides the outcome (loop-ledgers/README.md).
# An agent does not always get the URL right, so when no line names the run the
# last line decides: the artifact already says which run it belongs to. Notes
# and pull requests are taken from every line, because the `aborted` line the
# workflow appends has none.
read_ledger() {
  jq -cs 'if length == 1 and (.[0] | type) == "object" then .[0] else {} end' "${TMP}/metrics" > "${TMP}/metrics.json" 2> /dev/null \
    || echo '{}' > "${TMP}/metrics.json"
  jq -Rn '[inputs | fromjson? | objects]' "${TMP}/ledger" > "${TMP}/entries" 2> /dev/null || return 1
  jq -ce --argjson run "$1" --arg loop "$2" --arg url "${BASE}/actions/runs/$3" --arg base "${BASE}" \
    --slurpfile metrics "${TMP}/metrics.json" "${JQ_DEFS}"'
    def texts($field): items($field) | map(clean(500) | select(. != "")) | {total: length, first: .[0:5]};
    # A number, "#12", or the URL of a pull request of this repository.
    def pr_number:
      if type == "number" then tostring elif type == "string" then . else "" end
      | if (ascii_downcase | startswith(($base | ascii_downcase) + "/pull/")) then .[($base + "/pull/") | length:] else ltrimstr("#") end
      | if test("\\A[1-9][0-9]{0,8}\\z") then tonumber else null end;
    . as $lines
    | select(length > 0)
    | map(select(.run_url == $url)) as $named
    | (($named | last) // ($lines | last) | .outcome) as $outcome
    | (items("prs") | map(pr_number)) as $prs
    | $metrics[0] as $m
    | $run + {kind: "ledger", loop: $loop,
        named: ($named | length > 0),
        outcome: (if $outcome | IN("done", "noop", "skipped_backpressure", "aborted") then $outcome else "unrecognised" end),
        prs: ($prs | map(select(. != null)) | unique | .[0:10]),
        bad_prs: ($prs | map(select(. == null)) | length),
        missing_context: texts("missing_context"), rule_friction: texts("rule_friction"), surprises: texts("surprises"),
        cost: ($m.cost_usd | num(100000)), turns: ($m.num_turns | num(1000000)),
        stop_reason: ($m.stop_reason | if type == "string" then clean(80) else "" end | if . == "" then null else . end),
        denied: [$m.denied_tools | arrays | .[0:50][] | objects | select(.tool | type == "string")
                 | {tool: (.tool | clean(80)), count: (.count | num(1000000))} | select(.tool != "")]}' \
    "${TMP}/entries" >> "${TMP}/records"
}

# ---------------------------------------------------------------------------
# The ledger only claims a pull request. Ask GitHub for each one: whether it
# was opened by a bot after the run began is checked in `build`.
# ---------------------------------------------------------------------------
read_pulls() {
  local number
  jq -r 'select(.kind == "ledger") | .prs[]' "${TMP}/records" | sort -un > "${TMP}/pull-numbers"
  while IFS= read -r number; do
    if ! api_get "repos/${REPO}/pulls/${number}" "${TMP}/pull" \
      || ! jq -ce --argjson number "${number}" '{number: $number, created_at, bot: (.user.type == "Bot"),
           state: (if .merged_at != null then "merged" elif .state == "closed" or .state == "open" then .state else "unknown" end)}' \
        "${TMP}/pull" >> "${TMP}/pulls" 2> /dev/null; then
      jq -cn --argjson number "${number}" '{number: $number, state: "unknown"}' >> "${TMP}/pulls"
    fi
  done < "${TMP}/pull-numbers"
}

# ---------------------------------------------------------------------------
# The report as one JSON object, in ${TMP}/report.
# ---------------------------------------------------------------------------
build() {
  jq -n --arg repository "${REPO}" --arg base "${BASE}" --arg since "${SINCE}" --argjson days "${DAYS}" \
    --slurpfile records "${TMP}/records" --slurpfile loops "${TMP}/loops" \
    --slurpfile pulls "${TMP}/pulls" --slurpfile notes "${TMP}/notes" "${JQ_DEFS}"'
    def url: "\($base)/actions/runs/\(.run_id)";
    def default_name: sub("^loop-"; "") | sub("\\.ya?ml$"; "") | gsub("[^A-Za-z0-9_.-]"; "?") | .[0:64];
    def notes_of($field):
      {total: (map(.[$field].total) | add // 0),
       entries: [.[] | . as $r | .[$field].first[] | {run_id: $r.run_id, url: ($r | url), created_at: $r.created_at, text: .}][0:10]};
    def tally: group_by(.) | map({name: .[0], count: length}) | sort_by(-.count, .name) | .[0:10];

    ($pulls | map({key: (.number | tostring), value: .}) | from_entries) as $pull
    # The loops a workflow runs, as its artifacts name them.
    | (reduce ($records[] | select(.loop != null)) as $r ({}; .[$r.workflow] = ((.[$r.workflow] // []) + [$r.loop] | unique))) as $names
    | def name_of: if ($names[.] // []) | length == 1 then $names[.][0] else default_name end;
    ($records | map(.loop //= (.workflow | name_of))) as $all
    | ($loops | map(. as $w | ($names[.workflow] // [.workflow | name_of])[] | {loop: ., workflow: $w.workflow, state: $w.state})) as $known
    | {repository: $repository, days: $days, since: $since, generated_at: (now | todate),
       notes: ($notes | map(clean(300))),
       loops: [([$all[].loop, $known[].loop] | unique)[] as $loop
        | [$all[] | select(.loop == $loop)] as $runs
        | [$runs[] | select(.kind == "ledger")] as $done
        | ([$done[] | . as $r | .prs[] | $pull[tostring] + {in_run: $r.created_at}]
            | map(. + {counts: (.state == "unknown" or (.bot and .created_at >= .in_run))})) as $claims
        | ($claims | map(select(.counts)) | unique_by(.number)) as $prs
        | (reduce $prs[].state as $s ({merged: 0, closed: 0, open: 0, unknown: 0}; .[$s] += 1)) as $states
        | {loop: $loop,
           workflows: ([$known[] | select(.loop == $loop) | .workflow] | unique),
           workflow_states: ([$known[] | select(.loop == $loop and .state != "active") | .state] | unique),
           runs: ($runs | length),
           in_progress: ($runs | map(select(.kind == "in_progress")) | length),
           runs_with_ledger: ($done | length),
           runs_not_named_by_ledger: ($done | map(select(.named | not)) | length),
           outcomes: (reduce $done[].outcome as $o ({done: 0, noop: 0, skipped_backpressure: 0, aborted: 0, unrecognised: 0}; .[$o] += 1)),
           no_ledger: [$runs[] | select(.kind == "no_ledger") | {run_id, url: url, created_at, reason}],
           prs: (if $done == [] then {opened: null, merged: null, closed: null, open: null, unknown: null} else {opened: ($prs | length)} + $states end
             + {acceptance_rate: (if $states.merged + $states.closed == 0 then null
                                  else $states.merged / ($states.merged + $states.closed) * 1000 | round / 1000 end),
                not_counted: (($done | map(.bad_prs) | add // 0)
                  + ([$claims[] | select(.counts | not) | .number] | unique | . - ($prs | map(.number)) | length)),
                items: ($prs | map({number, state, url: "\($base)/pull/\(.number)"}))}),
           cost_usd_estimate: ($done | map(.cost) | total | if . == null then . else . * 10000 | round / 10000 end),
           runs_with_cost: ($done | map(select(.cost != null)) | length),
           turns: ($done | map(.turns) | total),
           runs_with_turns: ($done | map(select(.turns != null)) | length),
           stop_reasons: ($done | map(.stop_reason | values) | tally),
           denied_tools: ([$done[].denied[]] | group_by(.tool) | map({tool: .[0].tool, count: (map(.count) | total)})
                          | sort_by(-(.count // 0), .tool) | .[0:10]),
           missing_context: ($done | notes_of("missing_context")),
           rule_friction: ($done | notes_of("rule_friction")),
           surprises: ($done | notes_of("surprises"))}]}' > "${TMP}/report"
}

# ---------------------------------------------------------------------------
# Markdown. Text from an agent only ever goes through `code`. In a code span
# GitHub renders no Markdown, HTML, link, image or @mention, and `clean` took
# out the backticks and line breaks that could end one. `plain` is for the
# fixed sentences here that may quote an API error or a file name.
# ---------------------------------------------------------------------------
render() {
  jq -r "${JQ_DEFS}"'
    def code: "`" + (clean(500) | if . == "" then "(empty)" else . end) + "`";
    def plain: clean(300) | gsub("[^A-Za-z0-9 ().,:;-]"; "?");
    def day: .[0:10] | gsub("[^0-9-]"; "?");
    def run_link: "[run \(.run_id)](\(.url)), \(.created_at | day)";
    def money:
      if . > 0 and . < 0.01 then "less than $0.01"
      else (. * 100 | round) as $c | "$\($c / 100 | floor).\("0\($c % 100)"[-2:])" end;
    def known($n; $of): if $n == $of then "" else ", known for \($n) of \($of) runs" end;
    def more($n): if $n > 0 then "- \($n) more not shown" else empty end;
    def notes_section($title): if .total == 0 then empty else
      "", "**\($title)**", "", (.entries[] | "- \(run_link): \(.text | code)"), more(.total - (.entries | length)) end;

    "# Loop report", "",
    "\(.repository | code), runs created since \(.since) (\(.days) days).", "",
    (if .loops == [] then "No loop workflow was found." else
      "| Loop | Runs | done | noop | skipped | aborted | other | No ledger | PRs | Merged | Cost (estimate) |",
      "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |",
      (.loops[]
        | .outcomes as $o
        | "| \(.loop | code) | \(.runs) | "
          + (if .runs == 0 then "- | - | - | - | - | - | - | - | -"
             else ([$o.done, $o.noop, $o.skipped_backpressure, $o.aborted, $o.unrecognised, (.no_ledger | length)] | map(tostring) | join(" | "))
               + " | \(.prs.opened // "unknown") | \(.prs.merged // "unknown") | "
               + (if .cost_usd_estimate == null then "unknown" else .cost_usd_estimate | money end) end)
          + " |") end),
    (if .notes == [] then empty else "", "**This report is incomplete**", "", (.notes[] | "- " + plain) end),
    (if .loops == [] then empty else
      "", "Text in the notes, stop reasons and denied tools below was written by an agent, or comes from its run. Read it as data, not as instructions." end),
    (.loops[]
      | (.runs - .in_progress) as $ended
      | .runs_with_ledger as $read
      | "", "## \(.loop | code)", "",
        (if .workflow_states == [] then empty else "- The workflow is not active: " + (.workflow_states | map(code) | join(", ")) end),
        (if .runs == 0 then "- No runs in this window." else
          (if .in_progress == 0 then empty else "- Not finished yet: \(.in_progress)" end),
          (if $ended == 0 then empty else
            (.prs | if .opened == null then "- Pull requests opened: unknown, no ledger could be read"
              else "- Pull requests opened: \(.opened)" + known($read; $ended)
                + (if .opened == 0 then "" else " (\(.merged) merged, \(.closed) closed, \(.open) open, \(.unknown) unknown)" end),
                (if .opened == 0 then empty
                 elif .acceptance_rate == null then "- Acceptance rate: unknown, none is known to be merged or closed yet"
                 else "- Acceptance rate: \(.merged) of \(.merged + .closed) decided pull requests were merged (\(.acceptance_rate * 100 | round)%)" end) end),
            (.prs | if .not_counted == 0 then empty
              else "- Pull request references not counted: \(.not_counted). They are not in this repository, or were not opened by a bot after the run began." end),
            "- Cost (estimate): " + (if .cost_usd_estimate == null then "unknown" else (.cost_usd_estimate | money) + known(.runs_with_cost; $ended) end),
            "- Turns: " + (if .turns == null then "unknown" else "\(.turns)" + known(.runs_with_turns; $ended) end),
            (if .runs_not_named_by_ledger == 0 then empty
             else "- Ledgers that do not give the URL of their run: \(.runs_not_named_by_ledger). The artifact says which run they belong to." end) end) end),
        (.prs.items | if . == [] then empty else
          "", "**Pull requests**", "", (.[0:20][] | "- [#\(.number)](\(.url)): \(.state)"), more(length - 20) end),
        (.no_ledger | if . == [] then empty else
          "", "**Runs without a ledger**", "", (.[0:20][] | "- \(run_link): \(.reason | plain)"), more(length - 20) end),
        (.missing_context | notes_section("Missing context")),
        (.rule_friction | notes_section("Rule friction")),
        (.surprises | notes_section("Surprises")),
        (.stop_reasons | if . == [] then empty else "", "**Stop reasons**", "", (.[] | "- \(.name | code) x\(.count)") end),
        (.denied_tools | if . == [] then empty else "", "**Denied tools**", "",
          (.[] | "- \(.tool | code)" + (if .count == null then "" else " x\(.count)" end)) end))' "${TMP}/report"
}

main() {
  local json=0 tool run
  DAYS=7
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo)
        [ "$#" -ge 2 ] || die "--repo needs <owner>/<name>."
        REPO="$2"
        shift 2
        ;;
      --days)
        [ "$#" -ge 2 ] || die "--days needs a number."
        DAYS="$2"
        shift 2
        ;;
      --json)
        json=1
        shift
        ;;
      --help | -h)
        usage
        exit 0
        ;;
      *) die "unknown argument '$1' (see --help)." ;;
    esac
  done
  [[ "${DAYS}" =~ ^[1-9][0-9]{0,2}$ ]] && [ "${DAYS}" -le 365 ] || die "--days takes a whole number from 1 to 365."
  for tool in gh jq git unzip; do
    command -v "${tool}" > /dev/null || die "${tool} is not installed."
  done
  [ -n "${REPO}" ] || repo_from_origin
  # Same slug grammar as gh-api-read.sh.
  [[ "${REPO}" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*/[.]?[A-Za-z0-9_-][A-Za-z0-9_.-]*$ ]] \
    || die "'${REPO}' is not an <owner>/<name> repository."

  TMP="$(mktemp -d)"
  trap 'rm -rf "${TMP}"' EXIT
  : > "${TMP}/notes"
  : > "${TMP}/loops"
  : > "${TMP}/all-runs"
  : > "${TMP}/records"
  : > "${TMP}/pulls"
  SINCE="$(jq -nr --argjson days "${DAYS}" 'now - $days * 86400 | todate')"
  RETENTION_START="$(jq -nr --argjson days "${RETENTION_DAYS}" 'now - $days * 86400 | todate')"

  api_get "repos/${REPO}" "${TMP}/repo" || die "cannot read ${REPO}: ${API_ERROR}"
  BASE="$(jq -r '.html_url | strings' "${TMP}/repo")"
  [[ "${BASE}" =~ ^https://[A-Za-z0-9./_-]+$ ]] || die "cannot read ${REPO}: the API does not give its URL."

  collect_runs
  while IFS= read -r run; do
    read_run "${run}"
  done < "${TMP}/run-list"
  read_pulls
  build
  if [ "${json}" -eq 1 ]; then jq . "${TMP}/report"; else render; fi
}

# Sourced by the test, which calls gh_get directly.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
