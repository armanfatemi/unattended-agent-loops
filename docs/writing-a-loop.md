# Writing a loop

A loop is three things: a caller workflow, a prompt, and usually a skill.

## 1. Decide whether it should be a loop

A loop may only do **restorative** work: work that restores reality to an
intent somebody already expressed (`.claude/rules/agent-autonomy.md`). Good
candidates have a list a person maintains and a check that says when an item
is done:

- consolidate the dependency PRs a bot opened into one, validated;
- add one test from a hand-written list of known gaps, and prove it fails
  when the code is broken;
- reconcile documents that a checker reports as stale;
- pick up tracker issues that a person labelled as ready for an agent.

If the loop would decide _what_ to build, it is generative. Have it open an
issue instead.

## 2. The caller workflow

Copy `.github/workflows/loop-smoke.yml` to `loop-<name>.yml`. Keep the
`loop-` prefix: CI finds loop workflows by that name as well as by their
`uses:` line. Then change:

- `loop_name` and `prompt_path`;
- the job's `permissions:` to the read scopes this loop needs, and no write
  scope. Writes go through the App token. Keep the block: CI rejects a caller
  with no `permissions` key, because its token would take the repository's
  default grant;
- `extra_allowed_tools`, if the loop runs your build or tests, for example
  `Bash(npm ci:*),Bash(npm test:*)`. Each entry is validated: it must fit the
  grammar in `scripts/lib/validate-tool-list.sh`, may not overlap a deny
  entry, and a `gh` entry may not put a flag before the subcommand
  (`Bash(gh release view --repo …:*)`, not `Bash(gh release -R:*)`). Anything that runs your code can run any code, so the egress block,
  not this list, is what limits the damage;
- the trigger. Start with `workflow_dispatch` only.

Keep the `secrets:` block explicit. Do not add an `environment:` key, do not
use `secrets: inherit`, and do not grant a write scope. CI fails the pull
request if you do.

All loops share one concurrency group, so they run one at a time. Spread the
cron minutes anyway: GitHub keeps one pending run per group and cancels older
pending ones.

## 3. The prompt

Model it on `.claude/loop-prompts/smoke.md`. A prompt has four parts and
should stay short:

1. **Identity.** The ledger `loop` string, matching `loop_name`.
2. **What to do.** Ideally one line naming a skill in `.claude/skills/`, so a
   person running the same task by hand follows the same instructions. Give
   the skill an "unattended mode" section: never merge, never ask a question,
   take the documented default or record the ambiguity and stop.
3. **Backpressure.** The workflow already checked the cap. The prompt only
   says "one PR at most".
4. **Stop conditions.** At most one pull request; never merge; write the
   ledger on every path. Copy this section from the smoke prompt verbatim,
   including the two-step ledger write.

## What the agent cannot do, and what to write instead

These come from how the CLI applies its permission rules
(`cli-permission-probes.md`). A prompt that ignores them produces a run full
of denied calls.

| Does not work                                           | Write this instead                                                                     |
| ------------------------------------------------------- | -------------------------------------------------------------------------------------- |
| `X=$(command)` or any `$(…)`                            | Run the command, read the output, paste the literal value into the next command.       |
| `echo "$NAME"`, or `$NAME` anywhere in a command        | `node -p "process.env.NAME"`, then paste the value.                                    |
| `VAR=value command`                                     | A wrapper under `scripts/lib/`, for example `gh-actions-read.sh`.                      |
| `command >> "$SOME_VAR"`                                | The Write tool for a workspace file; the ledger and digest scripts for anything else.  |
| JSON on the command line or in a heredoc                | Write the JSON to a file with the Write tool and pass the file name.                   |
| `gh api …`                                              | `scripts/lib/gh-api-read.sh <endpoint> [--jq <expr>] [--paginate]`, GET only.          |
| `gh pr merge`, `gh pr review`                           | Nothing. A person merges and reviews.                                                  |
| `gh pr -R <repo> view 5` (a flag before the subcommand) | `gh pr view 5 --repo <repo>`. The allowed subcommands are listed in `agent-loop.yml`.  |
| `gh run …` when the caller grants Actions read          | `scripts/lib/gh-actions-read.sh <list\|view\|download\|rerun> …`.                      |
| `curl`, `wget`, WebFetch, WebSearch                     | Nothing. A loop that needs the web needs a different design.                           |
| A polling loop that waits for CI                        | Open the PR and stop. CI results are for the reviewer, or for the next run.            |
| Editing `scripts/**`, `.github/**`, `.claude/settings*` | Nothing. Record the need in the ledger's `rule_friction`.                              |
| Writing any file under `.claude/`                       | A path outside `.claude/`. The CLI refuses the write; ledgers live in `loop-ledgers/`. |

## A loop that needs a third-party credential

For example an issue tracker. Do what the runtime does for GitHub, per loop:

1. Add an optional secret and a boolean input to `agent-loop.yml`, and export
   the secret to the agent step **only** when the input is true.
2. Add the secret's name to `SCRUB_SECRET_NAMES` in all three places.
3. Add the host to the egress list.
4. Put the calls behind a script under `scripts/lib/` that accepts a narrow
   set of operations, and allow that script, not `curl`.
5. Use a scoped token on a bot account, never a person's.

## A loop that reports to a channel

The agent must never hold the webhook. Have it write the message with
`scripts/lib/write-retro-digest.sh`, which escapes Slack control characters
and writes `retro-digest.json` into the run's artifact. Then add a second job
to the caller that downloads the artifact, validates the file again, and
posts it. Set `run_on_backpressure: true` if the report must go out even when
the PR queue is full.

## Before you schedule it

- Run it by hand until it has produced a `done`, a `noop` and, if you can
  provoke one, an `aborted`.
- Read the transcripts. Every denied call is either a prompt to fix or a rule
  doing its job.
- Read the ledger entries. If `missing_context` is never populated, the
  prompt is probably not asking for it clearly.
