#!/usr/bin/env bash
# scripts/lib/loop-report.test.sh
#
# Unit test for scripts/loop-report.sh against a stub `gh` that serves canned
# responses and zip files from a directory and refuses anything that is not a
# plain GET. No network. Exits non-zero on any failure. Run from anywhere:
#   bash scripts/lib/loop-report.test.sh
#
# shellcheck disable=SC2016 # jq programs and literal `$` and backticks
# shellcheck disable=SC1010 # `entry <id> done`: an outcome, not the keyword

set -euo pipefail
set +x

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORT="${HERE}/../loop-report.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $*" >&2
}

export FIX="${WORK}/fixtures"
export CALLS="${WORK}/calls"
export WRITES="${WORK}/writes"
OUT="${WORK}/out"
ERR="${WORK}/err"
STUB="${WORK}/bin"
mkdir -p "${STUB}"
: > "${CALLS}"
: > "${WRITES}"

# The stub answers `gh api --method GET [--paginate] <endpoint>` and nothing
# else. An endpoint maps to a fixture name: the part after repos/<owner>/<repo>,
# without its query, with `/` turned into `_` (`repo` for the repository
# itself). `<name>.err` makes the call fail with that message.
cat > "${STUB}/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${CALLS}"
case "$#:$*" in
  "4:api --method GET repos/"* | "5:api --method GET --paginate repos/"*) ;;
  *)
    printf '%s\n' "$*" >> "${WRITES}"
    echo "gh: stub refuses this call" >&2
    exit 1
    ;;
esac
EP="${!#}"
EP="${EP%%\?*}"
NAME="$(printf '%s' "${EP}" | sed -E 's#^repos/[^/]+/[^/]+/?##; s#/#_#g')"
NAME="${NAME:-repo}"
if [ -f "${FIX}/${NAME}.err" ]; then
  cat "${FIX}/${NAME}.err" >&2
  exit 1
fi
if [ -f "${FIX}/${NAME}" ]; then
  cat "${FIX}/${NAME}"
  exit 0
fi
echo "gh: Not Found (HTTP 404)" >&2
exit 1
STUBEOF
chmod +x "${STUB}/gh"

BASE=https://github.com/octo-org/octo.repo
RECENT="$(jq -nr 'now - 86400 | todate')"

# --- fixtures ---------------------------------------------------------------
reset() {
  rm -rf "${FIX:?}"
  mkdir -p "${FIX}"
  echo '{"full_name":"octo-org/octo.repo","html_url":"'"${BASE}"'"}' > "${FIX}/repo"
  echo '{"total_count":0,"workflows":[]}' > "${FIX}/actions_workflows"
}
# edit <fixture> <jq program> [jq args]
edit() {
  local file="${FIX}/$1" program="$2"
  shift 2
  jq "$@" "${program}" "${file}" > "${WORK}/edit"
  cp "${WORK}/edit" "${file}"
}
# workflow <id> <file name> [state]
workflow() {
  edit actions_workflows '.workflows += [{id: $id, path: (".github/workflows/" + $f), state: $s}] | .total_count += 1' \
    --argjson id "$1" --arg f "$2" --arg s "${3:-active}"
  echo '{"total_count":0,"workflow_runs":[]}' > "${FIX}/actions_workflows_$1_runs"
}
# run <workflow id> <run id> [conclusion] [created_at]: a finished run, with
# no artifact and one job that did some work.
run() {
  edit "actions_workflows_$1_runs" '.workflow_runs += [{id: $id, status: "completed", conclusion: $c, created_at: $at,
      referenced_workflows: [{path: "octo-org/octo.repo/.github/workflows/agent-loop.yml@0"}],
      repository: {id: 1}, head_repository: {id: 1}}] | .total_count += 1' \
    --argjson id "$2" --arg c "${3:-success}" --arg at "${4:-${RECENT}}"
  echo '{"total_count":0,"artifacts":[]}' > "${FIX}/actions_runs_$2_artifacts"
  echo '{"total_count":1,"jobs":[{"steps":[{"name":"x"}]}]}' > "${FIX}/actions_runs_$2_jobs"
}
# artifact <run id> <loop>: publishes the files in ${WORK}/zip as the run's
# ledger artifact, number 9<run id>. zip_add <file> < content fills it.
zip_new() { rm -rf "${WORK}/zip" "${WORK}/a.zip"; mkdir -p "${WORK}/zip"; }
zip_add() { cat > "${WORK}/zip/$1"; }
zip_pack() { (cd "${WORK}/zip" && zip -qry ../a.zip .); }
artifact() {
  cp "${WORK}/a.zip" "${FIX}/actions_artifacts_9$1_zip"
  edit "actions_runs_$1_artifacts" '.artifacts += [{id: $id, name: $n, size_in_bytes: 1000, expired: false, created_at: "2026-01-01T00:00:00Z"}]
      | .total_count += 1' --argjson id "9$1" --arg n "loop-ledger-$2-$1"
}
# ledger <run id> <loop> [metrics]: stdin is the ledger.
ledger() {
  zip_new
  zip_add loop-ledger.jsonl
  echo transcript | zip_add agent-output.log
  if [ -n "${3:-}" ]; then printf '%s' "$3" | zip_add run-metrics.json; fi
  zip_pack
  artifact "$1" "$2"
}
# entry <run id> <outcome> [jq object merged in]
entry() {
  local extra="${3:-}"
  jq -cn --arg url "${BASE}/actions/runs/$1" --arg o "$2" \
    "{ts: \"x\", loop: \"smoke\", run_url: \$url, outcome: \$o, prs: [], missing_context: [], rule_friction: [], surprises: []} + (${extra:-null})"
}
# pull <number> <open|closed> <merged_at or null> [created_at] [user type]
pull() {
  jq -n --argjson n "$1" --arg s "$2" --argjson m "$3" --arg at "${4:-$(jq -nr 'now | todate')}" --arg t "${5:-Bot}" \
    '{number: $n, state: $s, merged_at: $m, created_at: $at, user: {type: $t}}' > "${FIX}/pulls_$1"
}

RC=0
report() {
  RC=0
  PATH="${STUB}:${PATH}" bash "${REPORT}" --repo octo-org/octo.repo "$@" > "${OUT}" 2> "${ERR}" || RC=$?
}
# is <label> <jq filter over the JSON report> <expected compact value>
is() {
  local got
  got="$(jq -c "$2" "${OUT}" 2>&1 || true)"
  if [ "${got}" = "$3" ]; then ok; else bad "$1: want $3, got ${got} (exit ${RC}, $(head -n 1 "${ERR}"))"; fi
}
has() { if grep -qF -- "$2" "${OUT}"; then ok; else bad "$1: the report lacks '$2'"; fi; }
hasnt() { if grep -qF -- "$2" "${OUT}"; then bad "$1: the report contains '$2'"; else ok; fi; }

# --- 1. outcomes: the last line for the run wins ----------------------------
reset
workflow 1 loop-smoke.yml
workflow 2 ci.yml
workflow 3 nightly.yml
workflow 4 loop-quiet.yml disabled_inactivity
run 1 101
{ entry 101 done '{prs: ["'"${BASE}"'/pull/11"], missing_context: ["early note"]}'; entry 101 aborted; } | ledger 101 smoke
run 1 102
entry 102 noop | ledger 102 smoke
run 1 103
# A line that names another run does not decide this one, wherever it stands.
{ entry 103 done '{prs: [12, "#13"]}'; entry 999 noop; } | ledger 103 smoke
run 1 104
entry 104 done '{run_url: "", prs: "'"${BASE}"'/pull/14"}' | ledger 104 smoke
run 1 105
entry 105 '<script>' | ledger 105 smoke
run 1 106
entry 106 skipped_backpressure | ledger 106 smoke
# ci.yml calls no runtime. nightly.yml does, under another name.
run 2 201
edit actions_workflows_2_runs '.workflow_runs[].referenced_workflows = []'
run 3 301
entry 301 noop | ledger 301 nightly
pull 11 closed '"2026-01-01T00:00:00Z"'
pull 12 closed null
pull 13 open null
pull 14 closed '"2026-01-01T00:00:00Z"'
report --json
if [ "${RC}" -eq 0 ]; then ok; else bad "report exited ${RC}: $(cat "${ERR}")"; fi
L='.loops[] | select(.loop == "smoke")'
is "loops" '[.loops[].loop]' '["nightly","quiet","smoke"]'
is "outcomes" "${L} | .outcomes" '{"done":2,"noop":1,"skipped_backpressure":1,"aborted":1,"unrecognised":1}'
is "a PR from an earlier line is kept" "${L} | .prs.opened" 4
is "PR states" "${L} | .prs | [.merged, .closed, .open, .unknown]" '[2,1,1,0]'
is "acceptance rate" "${L} | .prs.acceptance_rate" 0.667
is "a note from an earlier line is kept" "${L} | .missing_context.entries[0].text" '"early note"'
is "ledger that does not name its run" "${L} | .runs_not_named_by_ledger" 1
is "disabled loop with no runs" '.loops[] | select(.loop == "quiet") | [.runs, .workflow_states]' '[0,["disabled_inactivity"]]'
report
has "headline" "2 of 3 decided pull requests were merged (67%)"
has "disabled loop" "disabled_inactivity"
has "quiet loop" "No runs in this window."
hasnt "raw outcome" "<script>"

# --- 2. cost: known, partly known, unknown ----------------------------------
reset
workflow 1 loop-smoke.yml
run 1 101
entry 101 noop | ledger 101 smoke
report --json
is "no metrics file: cost is null" "${L} | [.cost_usd_estimate, .turns, .runs_with_cost]" '[null,null,0]'
is "no PR decided: rate is null" "${L} | .prs.acceptance_rate" null
report
has "cost unknown" "Cost (estimate): unknown"
has "turns unknown" "Turns: unknown"
hasnt "no zero cost" '$0'
run 1 102
entry 102 done | ledger 102 smoke '{"loop":"smoke","run_url":"u","cost_usd":1.25,"num_turns":10,"duration_ms":5,"stop_reason":"end_turn","denied_tools":[{"tool":"Bash","count":2}]}'
run 1 103
entry 103 done | ledger 103 smoke '{"loop":"smoke","run_url":"u","cost_usd":null,"num_turns":4,"denied_tools":null}'
run 1 104
entry 104 done | ledger 104 smoke '{"cost_usd":"9","num_turns":-1,"duration_ms":1e999,"stop_reason":[],"denied_tools":[{"tool":"Bash","count":3},7,{"tool":"`x`"}]}'
run 1 105
entry 105 done | ledger 105 smoke 'not json'
run 1 106
entry 106 done | ledger 106 smoke '{"cost_usd":0}{"cost_usd":0}'
report --json
is "null and bad metrics do not count" "${L} | [.cost_usd_estimate, .runs_with_cost, .turns, .runs_with_turns]" '[1.25,1,14,2]'
is "denied tools" "${L} | .denied_tools" '[{"tool":"Bash","count":5},{"tool":"'"'x'"'","count":null}]'
report
has "partial cost" 'Cost (estimate): $1.25, known for 1 of 6 runs'
has "partial turns" "Turns: 14, known for 2 of 6 runs"

# --- 3. runs without a ledger -----------------------------------------------
reset
workflow 1 loop-smoke.yml
run 1 101 cancelled
edit actions_runs_101_jobs '.jobs = [{steps: []}]'
run 1 102 cancelled
run 1 103 failure
run 1 104 success
edit actions_runs_104_artifacts '.artifacts = [{id: 9104, name: "loop-ledger-smoke-104", size_in_bytes: 1, expired: true, created_at: "x"}]'
run 1 105 success 2020-01-01T00:00:00Z
run 1 106 success
run 1 107
edit actions_workflows_1_runs '(.workflow_runs[] | select(.id == 107)) |= (.status = "queued" | .conclusion = null)'
run 1 108
rm "${FIX}/actions_runs_108_artifacts"
echo "gh: Forbidden (HTTP 403)" > "${FIX}/actions_runs_108_artifacts.err"
run 1 109 cancelled
rm "${FIX}/actions_runs_109_jobs"
run 1 110
entry 110 done | ledger 110 smoke
rm "${FIX}/actions_artifacts_9110_zip"
# An artifact of some other name is not a ledger, nor one for another run.
run 1 111 failure
edit actions_runs_111_artifacts '.artifacts = [{id: 1, name: "coverage", expired: false}, {id: 2, name: "loop-ledger-smoke-110", expired: false}]'
report --json
why() { is "no ledger, run $1" "${L} | .no_ledger[] | select(.run_id == $1) | .reason" "\"$2\""; }
why 101 "cancelled while pending: no job had started"
why 102 "cancelled after it had started"
why 103 "ended (failure) without uploading a ledger: it crashed early, or the upload was refused"
why 104 "the artifact has expired"
why 105 "no artifact, and older than the 90-day retention"
why 106 "ended (success) without uploading a ledger"
why 108 "unknown: cannot list its artifacts (Forbidden (HTTP 403))"
why 109 "cancelled; unknown whether it had started"
why 110 "unknown: cannot download its artifact (Not Found (HTTP 404))"
why 111 "ended (failure) without uploading a ledger: it crashed early, or the upload was refused"
is "a queued run is not a missing one" "${L} | [.runs, .in_progress, (.no_ledger | length), .runs_with_ledger]" '[11,1,10,0]'
is "PRs unknown without a ledger" "${L} | .prs.opened" null
report
has "missing runs are linked" "[run 101](${BASE}/actions/runs/101)"
has "PRs unknown" "Pull requests opened: unknown"

# --- 4. pull requests are checked, not believed -----------------------------
reset
workflow 1 loop-smoke.yml
run 1 101
entry 101 done '{prs: ["https://github.com/evil/repo/pull/1", "'"${BASE}"'/pull/20/../21", "'"${BASE}"'/pull/22", 23, 24, 24]}' | ledger 101 smoke
pull 22 closed '"2026-01-01T00:00:00Z"' 2020-01-01T00:00:00Z
pull 23 closed '"2026-01-01T00:00:00Z"' "" User
report --json
is "only the loop's own PRs count" "${L} | .prs | [.opened, .merged, .unknown, .not_counted]" '[1,0,1,4]'
if grep -q 'evil\|pulls/20\|pulls/21' "${CALLS}"; then bad "a hostile PR reference reached the API"; else ok; fi

# --- 5. hostile text --------------------------------------------------------
# Every agent-written string must end up inside one code span on one line.
reset
workflow 1 loop-smoke.yml
run 1 101
jq -cn --arg url "${BASE}/actions/runs/101" '{run_url: $url, outcome: "done", loop: "@everyone", prs: [],
  missing_context: ["HOSTILE\n# heading\n::error::forged\r\n::add-mask::x", "HOSTILE ` closes ``` the span <img src=x onerror=1>", " \u200b\n "],
  rule_friction: ["HOSTILE ![i](https://evil.example/i.png) [l](javascript:x) @octocat #1 | a | $(id) %s %n", "HOSTILE \u001b[31m \u0007 \u202e bidi \u2028 \u0085 end", "HOSTILE ##[error]old ##[group]"],
  surprises: ["HOSTILE \\", {HOSTILE: "`"}, null, 7]}' > "${WORK}/hostile"
ledger 101 smoke '{"stop_reason":"HOSTILE`<b>","denied_tools":[{"tool":"HOSTILE`|\n@x","count":1}]}' < "${WORK}/hostile"
report
if [ "$(grep -c HOSTILE "${OUT}")" -ge 8 ]; then ok; else bad "the hostile entries are missing: $(cat "${OUT}" "${ERR}")"; fi
SPAN='^- ([^`]*)`[^`]+`( x[0-9]+)?$'
if grep HOSTILE "${OUT}" | grep -vE "${SPAN}" > "${WORK}/escaped"; then bad "text outside its code span: $(cat "${WORK}/escaped")"; else ok; fi
if grep -HnE '^[[:space:]]*(::|# heading)|##\[' "${OUT}"; then bad "a workflow command or a heading survived"; else ok; fi
hasnt "no workflow command, even inside a line" "::"
if LC_ALL=C tr -d '\n' < "${OUT}" | LC_ALL=C grep -q '[[:cntrl:]]'; then bad "a control character survived"; else ok; fi
if jq -Rse 'test("[\\p{Cf}\\p{Zl}\\p{Zp}]")' "${OUT}" > /dev/null; then bad "an invisible character survived"; else ok; fi
if grep -qE '`` |``$' "${OUT}"; then bad "an empty code span"; else ok; fi
has "format directives are plain text" '$(id) %s %n'
report --json
if grep -qE '::|##\[' "${OUT}"; then bad "a workflow command survived in the JSON"; else ok; fi
is "the ledger's own loop name is ignored" '[.loops[].loop]' '["smoke"]'

# A loop name from an artifact must be a plain name.
run 1 102
entry 102 noop | ledger 102 'a`b'
report --json
is "a bad loop name is not a ledger" "[.loops[].loop]" '["smoke"]'

# --- 6. caps ----------------------------------------------------------------
reset
workflow 1 loop-smoke.yml
for I in 101 102 103 104; do
  run 1 "${I}"
  entry "${I}" noop '{surprises: ([range(50) | "note \(.) " + ("é" * 2000)])}' | ledger "${I}" smoke
done
report --json
is "entries are capped" "${L} | .surprises | [(.entries | length), .total]" '[10,200]'
is "one run cannot fill the list" "${L} | [.surprises.entries[].run_id] | group_by(.) | map(length) | max <= 5" true
is "text is capped" "${L} | [.surprises.entries[].text | length] | max" 501
report
has "says what is missing" "190 more not shown"

# --- 7. hostile zips --------------------------------------------------------
reset
workflow 1 loop-smoke.yml
refused() {
  report --json
  is "$1" "${L} | [.runs_with_ledger, .no_ledger[0].reason]" "[0,\"the artifact was refused: $2\"]"
}
one() {
  reset
  workflow 1 loop-smoke.yml
  run 1 101
  artifact 101 smoke
}
GOOD="$(entry 101 done)"

zip_new
ln -s /etc/passwd "${WORK}/zip/loop-ledger.jsonl"
zip_pack
one
refused "symlinked ledger" "it holds a link or a special file"
zip_new
zip_add loop-ledger.jsonl <<< "${GOOD}"
ln -s /etc/passwd "${WORK}/zip/other"
zip_pack
one
refused "symlink beside the ledger" "it holds a link or a special file"

zip_new
zip_add loop-ledger.jsonl <<< "${GOOD}"
zip_pack
echo planted > "${WORK}/planted"
(cd "${WORK}/zip" && zip -q ../a.zip ../planted)
one
refused "path traversal" "it holds a path that leaves its directory"

zip_new
zip_add loop-ledger.jsonl <<< "${GOOD}"
zip_add loop-ledger.jsonX <<< "${GOOD}"
zip_pack
LC_ALL=C perl -pi -e 's/loop-ledger\.jsonX/loop-ledger.jsonl/g' "${WORK}/a.zip"
one
refused "two ledgers" "it does not hold exactly one loop-ledger.jsonl"

zip_new
zip_add agent-output.log <<< x
zip_pack
one
refused "no ledger inside" "it does not hold exactly one loop-ledger.jsonl"
mkdir -p "${WORK}/zip/sub"
mv "${WORK}/zip/agent-output.log" "${WORK}/zip/sub/loop-ledger.jsonl"
rm "${WORK}/a.zip"
zip_pack
one
refused "a ledger in a subdirectory" "it does not hold exactly one loop-ledger.jsonl"

zip_new
head -c 3000000 /dev/zero | zip_add loop-ledger.jsonl
zip_pack
one
refused "zip bomb" "loop-ledger.jsonl is larger than 1048576 bytes"

zip_new
zip_add loop-ledger.jsonl <<< "${GOOD}"
(cd "${WORK}/zip" && zip -q -P secret ../a.zip loop-ledger.jsonl)
one
refused "encrypted" "loop-ledger.jsonl cannot be read"

zip_new
for I in $(seq 1 120); do : > "${WORK}/zip/f${I}"; done
zip_add loop-ledger.jsonl <<< "${GOOD}"
zip_pack
one
refused "too many files" "it holds more than 100 files"

echo 'not a zip' > "${WORK}/a.zip"
one
refused "not a zip" "it is not a readable zip file"

zip_new
zip_add loop-ledger.jsonl <<< "${GOOD}"
zip_pack
one
edit actions_runs_101_artifacts '.artifacts[].size_in_bytes = 99999999999'
: > "${CALLS}"
refused "announced as too large" "it is larger than 52428800 bytes"
if grep -q /zip "${CALLS}"; then bad "an oversized artifact was downloaded"; else ok; fi
one
head -c 52428900 /dev/zero > "${FIX}/actions_artifacts_9101_zip"
refused "larger than announced" "it is larger than 52428800 bytes"

zip_new
printf 'nope\n[1]\n"x"\n' | zip_add loop-ledger.jsonl
zip_pack
one
refused "no entry in the ledger" "loop-ledger.jsonl holds no JSON object"
printf 'nope\n%s\n' "${GOOD}" | ledger 101 smoke
report --json
is "a bad line is skipped" "${L} | .outcomes.done" 1

# Only the expected files are looked at, and an oversized metrics file does
# not cost the run its ledger.
zip_new
zip_add loop-ledger.jsonl <<< "${GOOD}"
head -c 3000000 /dev/zero | zip_add run-metrics.json
zip_add surprise.sh <<< 'touch /tmp/no'
zip_pack
one
report --json
is "oversized metrics are unknown" "${L} | [.outcomes.done, .cost_usd_estimate]" '[1,null]'

# --- 8. which runs count ----------------------------------------------------
# A run of a fork's branch could carry an artifact of any content.
reset
workflow 1 loop-smoke.yml
run 1 101
entry 101 done | ledger 101 smoke
run 1 102
entry 102 done | ledger 102 smoke
edit actions_workflows_1_runs '.workflow_runs[1].head_repository.id = 2'
run 1 103
edit actions_workflows_1_runs '.workflow_runs[2].head_repository = null'
report --json
is "fork runs are left out" "[(${L} | .runs), (.notes | map(select(test(\"fork\"))) | length)]" '[1,1]'
# A re-run uploads a second artifact of the same name: the newest counts.
entry 101 aborted > "${WORK}/second"
zip_new
zip_add loop-ledger.jsonl < "${WORK}/second"
zip_pack
cp "${WORK}/a.zip" "${FIX}/actions_artifacts_777_zip"
edit actions_runs_101_artifacts '.artifacts = [{id: 777, name: "loop-ledger-smoke-101", size_in_bytes: 1, expired: false, created_at: "2026-02-01T00:00:00Z"}] + .artifacts'
report --json
is "re-run" "${L} | [.runs, .outcomes.aborted, .outcomes.done]" '[1,1,0]'
# A list GitHub cut short is said to be short.
edit actions_workflows_1_runs '.total_count = 1500'
report --json
is "incomplete run list" '.notes | map(select(test("only 3 of 1500"))) | length' 1
# A workflow whose runs cannot be read is not a quiet one.
rm "${FIX}/actions_workflows_1_runs"
report --json
is "unreadable workflow" '[(.loops | length), (.notes | length)]' '[0,1]'
# Only so many runs are read, newest first.
reset
workflow 1 loop-smoke.yml
edit actions_workflows_1_runs '.total_count = 310 | .workflow_runs = [range(310) | {id: (1000 + .), status: "queued", created_at: "2026-01-01T00:00:00Z", repository: {id: 1}, head_repository: {id: 1}}]'
report --json
is "run cap" "[(${L} | .runs), (.notes | map(select(test(\"10 older\"))) | length)]" '[300,1]'

# --- 9. arguments -----------------------------------------------------------
reset
arg() {
  report "${@:2}"
  if [ "${RC}" -eq "$1" ]; then ok; else bad "arguments '${*:2}': exit ${RC}, want $1"; fi
}
arg 0
has "nothing to report" "No loop workflow was found."
arg 0 --days 30
arg 0 --help
for D in 0 -1 07 366 1e3 '7;id' '' $'7\n8'; do arg 2 --days "${D}"; done
arg 2 --days
arg 2 --nope
arg 2 --repo 'a/b/c'
arg 2 --repo '../x'
arg 2 --repo 'octo-org/octo.repo?x=1'
echo "gh: Not Found (HTTP 404)" > "${FIX}/repo.err"
arg 2
rm "${FIX}/repo.err" "${FIX}/actions_workflows"
arg 2

# --- 10. GET only -----------------------------------------------------------
if [ -s "${CALLS}" ] && [ ! -s "${WRITES}" ]; then ok; else bad "calls that were not a plain GET: $(cat "${WRITES}")"; fi
GH_LINES="$(grep -vE '^[[:space:]]*#' "${REPORT}" | grep -cE '(^|[;&|(!]|exec|command|env|if|then|do|else)[[:space:]]*gh[[:space:]]' || true)"
if [ "${GH_LINES}" = 1 ]; then ok; else bad "loop-report.sh should run gh on one line, found ${GH_LINES}"; fi
if grep -vE '^[[:space:]]*#' "${REPORT}" | grep -qE '(curl|wget|eval)[[:space:]]'; then bad "loop-report.sh has another way out"; else ok; fi

# That place is gh_get. Called directly with hostile arguments it must refuse
# before gh starts.
get() {
  # shellcheck disable=SC2016 # expanded by the inner shell
  PATH="${STUB}:${PATH}" bash -c 'source "$1"; shift; REPO=octo-org/octo.repo; TMP="$1"; shift; gh_get "$@"' \
    _ "${REPORT}" "${WORK}" "$@" > /dev/null 2>&1
}
E=repos/octo-org/octo.repo
reset
: > "${CALLS}"
if get "${E}/actions/workflows?per_page=100" && [ "$(cat "${CALLS}")" = "api --method GET --paginate ${E}/actions/workflows?per_page=100" ]; then
  ok
else
  bad "gh_get should accept a listed endpoint: $(cat "${CALLS}")"
fi
refuse() {
  : > "${CALLS}"
  if get "$@"; then bad "gh_get accepted: $*"; elif [ -s "${CALLS}" ]; then bad "gh_get called gh for: $*"; else ok; fi
}
refuse -X
refuse --input=x
refuse graphql
refuse user
refuse
refuse "${E}/pulls/1" -X POST
refuse "${E}/pulls/1 -X POST"
refuse "${E}/pulls/1"$'\n'"-XPOST"
refuse "${E}/pulls/1/merge"
refuse "${E}/pulls/../actions/secrets"
refuse "${E}/actions/secrets"
refuse "${E}/actions/workflows/1/dispatches"
refuse "${E}/actions/runs/1/rerun"
refuse "${E}/actions/artifacts/1"
refuse repos/octo-org/octoXrepo/pulls/1
refuse "https://evil.example/${E}/pulls/1"

echo "loop-report: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
