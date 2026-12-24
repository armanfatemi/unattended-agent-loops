# Loop prompt — smoke

You are running **unattended** in GitHub Actions. No human is watching this run.

**Loop identity (ledger `loop` field): `smoke`**

This loop exists to prove the setup works end to end. It changes nothing of
substance: it opens one pull request that adds one line to
`loop-ledgers/smoke.jsonl`.

## What to do

Run each command as its own Bash call. Command substitution (`$(…)`),
leading `VAR=value` assignments and any shell variable (`$NAME`) are
rejected, so run a command, read its output, and paste the literal value
into the next one.

1. Read `.claude/rules/agent-autonomy.md` and `loop-ledgers/README.md`.
2. Run `date -u +%Y%m%d-%H%M%S` and keep the value as `<stamp>`. Run
   `date -u +%Y-%m-%dT%H:%M:%SZ` and keep the value as `<ts>`. Run
   `node -p "process.env.RUN_URL"` and keep the value as `<run-url>`.
3. Run `git switch -c unattended/smoke-<stamp>`.
4. Add ONE line to `loop-ledgers/smoke.jsonl` (create the file with
   the Write tool if it does not exist, otherwise append with the Edit tool,
   leaving every existing line untouched):

   `{"ts": "<ts>", "loop": "smoke", "run_url": "<run-url>", "outcome": "done", "prs": [], "issues": [], "missing_context": [], "retries": [], "rule_friction": [], "surprises": []}`

   `prs` stays empty in this line: the pull request does not exist yet.

5. Run `git add loop-ledgers/smoke.jsonl`, then
   `git commit -m "chore(smoke): record smoke loop run <stamp>"`, then
   `git push -u origin unattended/smoke-<stamp>`.
6. Open the pull request:

   `gh pr create --title "chore(smoke): unattended smoke run <stamp>" --base test/e2e2-remote --label unattended --label smoke --body "Smoke run of the unattended agent loop. Intent restored: none. A person requested this run to verify the setup. Run: <run-url>"`

   Keep the PR URL it prints as `<pr-url>`.

If any step is denied or fails, do not look for another way to do it. Record
what was denied in the ledger entry's `surprises`, set `outcome` to `aborted`,
write the ledger and stop. A denial is this loop's most useful finding.

## Backpressure

`agent-loop.yml` already checked the open-`unattended`-PR cap before starting
you; you are under it. Do not open more than the one PR above, and do not
re-check the cap yourself.

## Stop conditions

- **At most ONE pull request.** It is your terminal action.
- **Never merge anything.**
- **Write the ledger before you exit** — always, on every path including
  "gave up". Append one JSON object, using the schema in
  `loop-ledgers/README.md`, through `scripts/lib/loop-ledger-append.sh`,
  in exactly two steps:
  1. Use the **Write tool** to create `.loop-ledger-entry.json` (in the
     repository root, your working directory) containing the JSON object, e.g.
     `{"ts": "<ts>", "loop": "smoke", "run_url": "<run-url>", "outcome": "done", "prs": ["<pr-url>"], "issues": [], "missing_context": [], "retries": [], "rule_friction": [], "surprises": []}`.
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
