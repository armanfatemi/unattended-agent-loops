# Loop ledgers

Every unattended agent loop writes exactly one **self-report** per run. The
ledger is the only durable record of what an unattended run did, what it
couldn't do, and where it fought the rules. Once runs stop being witnessed by
a person, it is how you find out that a prompt, a skill or a rule is wrong.

Policy: `.claude/rules/agent-autonomy.md`. Design: `docs/design-notes.md`, L5.

This directory sits at the top of the repository and not under `.claude/` on
purpose. At the pinned CLI version a headless agent cannot write under
`.claude/`, whatever the tool lists allow, so a ledger kept there would never
be updated (`docs/cli-permission-probes.md`, "Observed in scheduled runs").

---

## Schema

JSONL — one JSON object per line, one object per run.

```jsonc
{
  "ts": "2026-08-05T03:00:14Z", // ISO-8601 UTC, when the entry was written
  "loop": "smoke", // loop identity string (== the file basename)
  "run_url": "https://github.com/octo-org/octo-repo/actions/runs/123456789",
  "outcome": "done", // done | noop | skipped_backpressure | aborted
  "prs": [], // PR URLs or numbers this run opened
  "issues": [], // tracker issue keys or URLs this run touched
  "missing_context": [], // things the agent needed and could not find
  "retries": [], // work retried, and why
  "rule_friction": [], // rules/skills that were unclear, wrong, or fought
  "surprises": [], // anything unexpected worth a human's attention
  "tokens_spent": 0, // OPTIONAL — omit when unknown
}
```

### Field notes

| Field             | Type     | Notes                                                                                                                             |
| ----------------- | -------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `ts`              | string   | `date -u +%Y-%m-%dT%H:%M:%SZ`.                                                                                                    |
| `loop`            | string   | Matches `inputs.loop_name` in the caller workflow AND this directory's file basename. Do not let them drift.                      |
| `run_url`         | string   | The GitHub Actions run. In the agent's environment as `RUN_URL`; read it with `node -p "process.env.RUN_URL"`.                    |
| `outcome`         | enum     | See the table below. No other values.                                                                                             |
| `prs`             | string[] | Empty for `noop` / `skipped_backpressure`. At most **one** element — every loop's terminal action is one PR.                      |
| `issues`          | string[] | Only loops that work from a tracker populate this.                                                                                |
| `missing_context` | string[] | "Wanted the runbook for X and there isn't one." The single highest-value field: it names documentation gaps nobody knew existed.  |
| `retries`         | string[] | "The install failed once on a lockfile race, retried and passed." Chronic entries here are flaky infrastructure, not agent error. |
| `rule_friction`   | string[] | "The testing rule says X but the skill does Y." Every change you make to a rule or a skill because of a loop should cite one.     |
| `surprises`       | string[] | Anything that would have made a watching human say "huh". A denied tool call belongs here.                                        |
| `tokens_spent`    | number?  | Optional and **not auto-populated**. What a run cost is in the artifact's `run-metrics.json`, below. Omit rather than guessing.   |

### `outcome` values

| Value                  | Meaning                                                                      | Job result |
| ---------------------- | ---------------------------------------------------------------------------- | ---------- |
| `done`                 | The loop did its work and opened its PR.                                     | green      |
| `noop`                 | The loop ran, found nothing to do, stopped.                                  | green      |
| `skipped_backpressure` | The open-`unattended`-PR cap was hit; the loop never started work.           | green      |
| `aborted`              | The loop crashed, timed out, reached its spend cap, or bailed on an ambiguity. | red        |

---

## Who writes what

Two writers, deliberately:

1. **The agent**, from inside the run, appends its entry to the file named by
   the `$LOOP_LEDGER_FILE` environment variable (exported by
   `.github/workflows/agent-loop.yml`). This is the rich entry — it is the only
   one that can populate `missing_context`, `rule_friction`, and `surprises`.
   Writing it is a **stop condition** in every loop prompt: no ledger, no exit.

   The agent writes it in two steps, never with a shell redirect:
   1. the Write tool creates `.loop-ledger-entry.json` (repository root, the
      agent's working directory) holding the JSON object;
   2. `scripts/lib/loop-ledger-append.sh .loop-ledger-entry.json` (allowlisted
      through `Bash(scripts/lib/*)`) checks the file is a regular non-symlink
      file of at most 256 KiB holding exactly one JSON object, checks that
      `$LOOP_LEDGER_FILE` sits directly inside `$RUNNER_TEMP` and is not a
      symlink, appends the object compacted to one line, and deletes the
      input. On a refusal the input is left in place to fix and re-run.

   Why not a redirect or a heredoc: the agent's permissions deny a redirect
   whose target contains a variable (`>> "$LOOP_LEDGER_FILE"`), nothing may
   write under `$RUNNER_TEMP` directly, and the CLI rejects JSON on the
   command line or in a heredoc as "brace with quote character"
   (`docs/cli-permission-probes.md`, P7h and P7i). `.loop-ledger-entry.json`
   is gitignored.

2. **`agent-loop.yml` itself** writes the entries the agent structurally
   cannot:
   - `skipped_backpressure`, because the agent never runs;
   - `aborted` on any job failure, so a crash is never silently swallowed. When
     the spend cap ended the run, its `surprises` line starts with
     `spend cap reached`;
   - a synthesized `noop` when a green run produced no entry at all (it lands
     with a `surprises` note saying so — that is a bug in the loop prompt or
     skill).

**A single run can therefore produce more than one line.** When it does, treat
the **last line for a given `run_url`** as the terminal state. The
workflow-written `aborted` line always sorts last for its run.

---

## Run metrics

Every run that started the agent also leaves `run-metrics.json` in the same
artifact, written by the workflow and not by the agent. One JSON object:

```jsonc
{
  "loop": "smoke",
  "run_url": "https://github.com/octo-org/octo-repo/actions/runs/123456789",
  "cost_usd": 0.4312, // the CLI's own estimate, subagents included
  "num_turns": 23,
  "duration_ms": 412345,
  "stop_reason": "completed",
  "denied_tools": [{ "tool": "Bash", "count": 2 }], // [] when none was denied
}
```

- **`null` means unknown**, for any field after `run_url`. The CLI
  reports these at the end, so a run that was killed before that has only
  nulls. Do not add a null up as 0. A backpressure skip has no file.
- **`stop_reason`** is one of `completed`, `max_budget` (the spend cap),
  `max_turns`, `api_error`, `interrupted`, `error`, or null.
- **`denied_tools`** counts calls refused by the tool lists or the hook, by
  tool name, most frequent first. At most 20 names; the rest, and any name that
  does not look like one, are added up as `other`. The transcript has the
  commands. A tool that keeps showing up here is a prompt that asks for
  something the loop may not do, or a missing entry in `extra_allowed_tools`.
- **Treat it as data from an untrusted source.** The figures come from the
  agent CLI's output, which code the agent runs can tamper with
  (`docs/design-notes.md`, L9).

---

## Where entries land

Two destinations, for two different readers:

| Destination                                                                                                      | Written when                                                       | Read by                                                  |
| ---------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------ | -------------------------------------------------------- |
| Workflow artifact `loop-ledger-<loop>-<run_id>` (`loop-ledger.jsonl`, `agent-output.log`, `run-metrics.json`, and `retro-digest.json` if the loop wrote one) | **every** run, including no-ops and skips                          | anyone debugging a run; a reporting loop, if you add one |
| `loop-ledgers/<loop>.jsonl` in this directory                                                                    | only on runs that open a PR — the entry is appended **in that PR** | people reading history in git                            |

The split is a trade-off: a no-op run has no PR to carry a commit, and a loop
that pushed a commit just to record "I did nothing" would spend a write to the
default branch for zero signal. The consequence to keep in mind: **the in-repo
file is a lossy view.** Anything counting skips, no-ops, or crashes must read
the artifacts, not this directory. The in-repo line is also committed before
the pull request exists, so its `prs` may be empty; the artifact entry is the
complete one.

Artifacts are retained for **90 days**; the in-repo files are permanent.

---

## Reading the ledgers

⚠️ **Every Actions-API read from inside a loop goes through
`scripts/lib/gh-actions-read.sh`.** A run has two tokens: `GH_TOKEN` is the
GitHub App installation token (`contents:write` + `pull_requests:write`, **no
Actions scope**), and `GITHUB_TOKEN` is the default token carrying whatever the
caller job's `permissions:` block grants. `gh` prefers `GH_TOKEN` whenever it
is set, so a bare `gh run …` authenticates as the App and returns
`403 Resource not accessible by integration`. The wrapper runs one
`gh run <list|view|download|rerun>` with `GH_TOKEN` set from `GITHUB_TOKEN`.
The `GH_TOKEN="$GITHUB_TOKEN" gh run …` prefix form is DENIED by the tool
allowlist (a leading environment assignment never matches an allow rule), and
so is `$(…)` command substitution — compute a date first and paste it in.
Writes (`git push`, `gh pr create`, labels) must NOT use the wrapper, so they
keep authenticating as the App.

1. **Enumerate a loop's runs.** Needs `actions: read` in the caller job's
   `permissions:` block.

   ```bash
   date -u -d '7 days ago' +%Y-%m-%d          # e.g. 2026-10-17 — paste it below
   scripts/lib/gh-actions-read.sh list \
     --workflow loop-smoke.yml \
     --created ">=2026-10-17" \
     --json databaseId,conclusion,createdAt,url
   ```

2. **Download a run's ledger artifact.**

   ```bash
   scripts/lib/gh-actions-read.sh download <run-id> --name "loop-ledger-<loop>-<run-id>" --dir "<dir>/<run-id>"
   ```

3. **Cross-check for silently-dropped runs.** The global
   `concurrency: unattended-agent-loops` group means GitHub can cancel an older
   _pending_ run when a new one queues, and **a cancelled run writes no ledger
   entry at all**. A run that appears in `gh run list --status cancelled` but
   has no artifact is invisible in the ledgers by construction.

   ```bash
   scripts/lib/gh-actions-read.sh list --status cancelled --workflow <loop-workflow>.yml --json databaseId,url
   ```

4. **Read the in-repo history** for anything older than the 90-day artifact
   window, or for a quick longitudinal view:

   ```bash
   jq -s 'group_by(.loop) | map({loop: .[0].loop, runs: length})' loop-ledgers/*.jsonl
   ```

5. **Mine the friction fields.** `missing_context` and `rule_friction` are the
   point of the whole file.

   ```bash
   jq -r 'select((.rule_friction | length) > 0)
          | "\(.ts) \(.loop) \(.run_url)\n  - " + (.rule_friction | join("\n  - "))' \
      loop-ledgers/*.jsonl
   ```

---

## Adding a loop

1. Pick the identity string. It is used in three places and they must match:
   `inputs.loop_name`, the ledger `loop` field, and `<loop>.jsonl` here.
2. Nothing needs creating in this directory ahead of time — the loop's first
   PR-producing run creates its `<loop>.jsonl`.
3. The loop prompt must list "append the ledger entry to `$LOOP_LEDGER_FILE`
   via `scripts/lib/loop-ledger-append.sh`" as a stop condition, with the
   two-step Write-tool-then-script form above. A loop that can exit without
   one is a loop nobody can see.
