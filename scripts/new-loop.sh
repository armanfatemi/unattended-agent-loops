#!/usr/bin/env bash
# scripts/new-loop.sh
#
# Writes the two files a new loop needs, modelled on the smoke loop:
#   .github/workflows/loop-<name>.yml   the caller workflow, manual trigger only
#   .claude/loop-prompts/<name>.md      the prompt, with TODOs to fill in
#
# Usage:
#   scripts/new-loop.sh <name> [--remote <sha>]
#
#   <name>     lowercase kebab-case, starting with a letter, at most 50
#              characters. It becomes the ledger name, the label, the artifact
#              name and both file names.
#   --remote   call the runtime in armanfatemi/unattended-agent-loops at this
#              full 40-character commit SHA, instead of the copy in this
#              repository.
#   --help     print this text.
#
# Run it anywhere inside the repository the loop is for. It refuses to
# overwrite a file. It runs no `gh` command and changes nothing on GitHub: the
# steps left to you are printed. docs/writing-a-loop.md has the reasoning.

set -euo pipefail
set +x
export LC_ALL=C

REMOTE_RUNTIME="armanfatemi/unattended-agent-loops/.github/workflows/agent-loop.yml"
LOCAL_RUNTIME=".github/workflows/agent-loop.yml"

die() {
  echo "new-loop.sh: $*" >&2
  exit 1
}

usage() { sed -n '3,/^$/{s/^# \{0,1\}//;p;}' "${BASH_SOURCE[0]}"; }

NAME=""
NAME_SET=0
SHA=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --remote)
      [ -z "${SHA}" ] || die "--remote given more than once."
      [ "$#" -ge 2 ] || die "--remote needs a commit SHA."
      [[ "$2" =~ ^[0-9a-f]{40}$ ]] \
        || die "--remote needs a full 40-character lowercase commit SHA. A tag or a branch can be moved."
      SHA="$2"
      shift 2
      ;;
    --help | -h)
      usage
      exit 0
      ;;
    -*) die "unknown option '$1' (see --help)." ;;
    *)
      [ "${NAME_SET}" -eq 0 ] || die "one name at a time."
      NAME="$1"
      NAME_SET=1
      shift
      ;;
  esac
done

[ -n "${NAME}" ] || die "usage: new-loop.sh <name> [--remote <sha>]"
[[ "${NAME}" =~ ^[a-z][a-z0-9]*(-[a-z0-9]+)*$ ]] \
  || die "the name must be lowercase kebab-case and start with a letter, for example 'weekly-retro'."
# GitHub's limit for a label.
[ "${#NAME}" -le 50 ] || die "the name is longer than 50 characters."
case "${NAME}" in
  unattended | unattended-violation) die "'${NAME}' is a label the runtime already uses." ;;
  true | false | null | yes | no | on | off | y | n) die "YAML does not read '${NAME}' as text; pick another name." ;;
esac

ROOT="$(git rev-parse --show-toplevel 2> /dev/null)" || die "not inside a git repository."
cd "${ROOT}"

if [ -n "${SHA}" ]; then
  RUNTIME="${REMOTE_RUNTIME}@${SHA}"
else
  [ -f "${LOCAL_RUNTIME}" ] \
    || die "${LOCAL_RUNTIME} is not in this repository. Copy the runtime first (docs/setup.md, step 1), or pass --remote <sha>."
  RUNTIME="./${LOCAL_RUNTIME}"
fi

WORKFLOW=".github/workflows/loop-${NAME}.yml"
PROMPT=".claude/loop-prompts/${NAME}.md"
# Both are checked before either is written. `-L` catches a dangling symlink.
for FILE in "${WORKFLOW}" "${WORKFLOW%.yml}.yaml" "${PROMPT}"; do
  if [ -e "${FILE}" ] || [ -L "${FILE}" ]; then
    die "${FILE} already exists; nothing was written."
  fi
done

# The name and the runtime reference are the only values filled in. Neither
# can hold a `|`, `&` or `\`: both were matched against a fixed grammar above.
fill() { sed -e "s|__NAME__|${NAME}|g" -e "s|__RUNTIME__|${RUNTIME}|g"; }

# noclobber: a file that appeared since the check above is still not replaced.
set -C
mkdir -p .github/workflows .claude/loop-prompts

fill > "${WORKFLOW}" <<'YAML'
name: Loop — __NAME__

# TODO: say in one or two sentences what this loop restores.
#
# This file is ONLY a trigger and a credential manifest. Behaviour lives in the
# prompt at `.claude/loop-prompts/__NAME__.md`; the runtime lives in
# `agent-loop.yml`.
#
# Three things must stay true of every caller, and the "Loop guardrails" step
# in ci.yml checks them: no `environment:` key, no `secrets: inherit`, and no
# name listed in `.github/unattended-forbidden-names`.

on:
  # Manual only until the loop has run green by hand a few times. Then add a
  # schedule, on an off-peak minute no other loop uses:
  #
  # schedule:
  #   - cron: "17 6 * * 1"
  workflow_dispatch:

# Least privilege by default. The loop job re-declares its own set below: a
# reusable workflow inherits the CALLING JOB's `permissions:` block, so that
# block is what scopes the agent's default `GITHUB_TOKEN`.
permissions:
  contents: read

jobs:
  loop:
    name: __NAME__ loop
    uses: __RUNTIME__
    # READ-ONLY by design: every write goes through the App token. Add only the
    # read scopes this loop needs, for example `actions: read`.
    permissions:
      contents: read
      pull-requests: read
    with:
      loop_name: __NAME__
      prompt_path: .claude/loop-prompts/__NAME__.md
      timeout_minutes: 30
      # Your build and test commands, if the loop runs any:
      # extra_allowed_tools: "Bash(npm ci:*),Bash(npm test:*)"
    secrets:
      ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}
      UNATTENDED_AGENT_APP_ID: ${{ secrets.UNATTENDED_AGENT_APP_ID }}
      UNATTENDED_AGENT_PRIVATE_KEY: ${{ secrets.UNATTENDED_AGENT_PRIVATE_KEY }}
YAML

fill > "${PROMPT}" <<'MARKDOWN'
# Loop prompt — __NAME__

You are running **unattended** in GitHub Actions. No human is watching this run.

**Loop identity (ledger `loop` field): `__NAME__`**

## What to do

TODO: replace this paragraph with the task, ideally one line naming a skill in
`.claude/skills/`. Say where the work comes from (a list a person maintains, a
checker's output, a failing run) and what makes an item done. The task must be
restorative: `.claude/rules/agent-autonomy.md`.

If the paragraph above still starts with "TODO", this prompt was never
finished. Do no work: write the ledger with `outcome` set to `aborted` and
`missing_context` saying so, and stop.

Run each command as its own Bash call. Command substitution (`$(…)`),
leading `VAR=value` assignments and any shell variable (`$NAME`) are
rejected, so run a command, read its output, and paste the literal value
into the next one.

1. Read `.claude/rules/agent-autonomy.md` and `loop-ledgers/README.md`.
2. Run `date -u +%Y%m%d-%H%M%S` and keep the value as `<stamp>`. Run
   `date -u +%Y-%m-%dT%H:%M:%SZ` and keep the value as `<ts>`. Run
   `node -p "process.env.RUN_URL"` and keep the value as `<run-url>`.
3. Find the work. If there is none, write the ledger with `outcome` set to
   `noop` and stop.
4. Run `git switch -c unattended/__NAME__-<stamp>` and do the work.
5. Add ONE line to `loop-ledgers/__NAME__.jsonl` (create the file with the
   Write tool if it does not exist, otherwise append with the Edit tool,
   leaving every existing line untouched), in the format shown under "Stop
   conditions". `prs` stays empty in this line: the pull request does not
   exist yet.
6. Commit the files you changed by name, then run
   `git push -u origin unattended/__NAME__-<stamp>`.
7. Open the pull request:

   `gh pr create --title "<title>" --label unattended --label __NAME__ --body "<body>"`

   The body MUST link the intent this work restores: an issue, an advisory, a
   failing CI run or a checker's output. Include `<run-url>`. Keep the PR URL
   it prints as `<pr-url>`.

If any step is denied or fails, do not look for another way to do it. Record
what was denied in the ledger entry's `surprises`, set `outcome` to `aborted`,
write the ledger and stop.

## Backpressure

`agent-loop.yml` already checked the open-`unattended`-PR cap before starting
you; you are under it. Do not open more than one PR, and do not re-check the
cap yourself.

## Stop conditions

- **At most ONE pull request.** It is your terminal action.
- **Never merge anything.**
- **Write the ledger before you exit** — always, on every path including
  "gave up". Append one JSON object, using the schema in
  `loop-ledgers/README.md`, through `scripts/lib/loop-ledger-append.sh`,
  in exactly two steps:
  1. Use the **Write tool** to create `.loop-ledger-entry.json` (in the
     repository root, your working directory) containing the JSON object, e.g.
     `{"ts": "<ts>", "loop": "__NAME__", "run_url": "<run-url>", "outcome": "done", "prs": ["<pr-url>"], "issues": [], "missing_context": [], "retries": [], "rule_friction": [], "surprises": []}`.
  2. Run `scripts/lib/loop-ledger-append.sh .loop-ledger-entry.json`.

  The script checks it is one JSON object, appends it compacted to the file
  named by `$LOOP_LEDGER_FILE`, and deletes `.loop-ledger-entry.json`. If it
  refuses, it leaves the file in place: fix it with the Write tool and re-run.
  **Do not pass JSON on the command line or in a heredoc** (your shell rejects
  a brace followed by a quote), and **never use a shell redirect with a
  variable target** such as `>> "$LOOP_LEDGER_FILE"` (denied — the entry would
  be lost). The file name is gitignored; never commit it.

- No human is available. Never ask a question — record the ambiguity in the
  ledger's `missing_context` and stop.
MARKDOWN

cat <<NEXT
Created ${WORKFLOW}
Created ${PROMPT}

Next:
  1. Fill in the TODOs in both files. Until you do, the prompt tells the agent
     to stop without doing anything.
  2. Create the label. The loop cannot open its pull request without it:
       gh label create ${NAME} --description "Opened by the ${NAME} loop"
  3. Set the job's read scopes and extra_allowed_tools to what the loop needs
     (docs/writing-a-loop.md).
  4. Merge both files through a pull request, then check the setup:
       scripts/doctor.sh
  5. Run it by hand: Actions, "Loop — ${NAME}", Run workflow. Add a schedule
     once it has been green a few times.
NEXT
