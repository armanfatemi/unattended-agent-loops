# Design notes

Why the loop runtime is built the way it is. Comments in
`.github/workflows/agent-loop.yml` and the scripts cite these notes by number:
**L** notes are about running a loop at all, **C** notes are about containing
the agent while it runs.

The starting assumption behind the C notes: everything the agent reads
(issues, PR comments, dependency changelogs) is untrusted input, so the agent
itself must be treated as possibly working for someone else. A single
PreToolUse hook with a pattern list is not enough against that, and neither
is any one control below. They are layered on purpose.

## Running a loop

### L1. One reusable workflow, thin callers

Every loop is a small workflow (trigger, read-only `permissions:`, explicit
`secrets:`) that calls `agent-loop.yml`. One invocation pattern, one secret
store, one ledger mechanism; the files are versioned and reviewed like
everything else.

### L2. Headless CLI, pinned, on a short leash

The agent is the Claude Code CLI in `-p` mode, so a loop reads the same rules
and skills from the checkout that a person's session does.

- **Pinned version, committed in the workflow.** Not a repository variable: a
  variable has no diff and no review, and an unset one would fall back to
  `latest`. The install step fails if the version is empty or does not match.
- **Timeout ceiling of 60 minutes.** GitHub's default is six hours. The
  ceiling is also what keeps the run inside the App token's one-hour lifetime.
- **The App token is minted late**, right before the agent step, not at job
  start.
- **Permissions are per loop, and read-only.** The reusable workflow sets
  none; each caller job declares the read scopes its loop needs. The loop's
  writes go through the App token. The job's default token is in the agent's
  environment too, because `gh run` reads need it, so a write scope granted
  to a caller is a write scope held by the agent. `ci.yml` rejects one, and
  rejects a caller with no `permissions` key, whose token would take the
  repository's default grant.
- **One global concurrency group**, `cancel-in-progress: false`. One agent
  runs at a time and a running loop is never killed mid-PR. Caveat: GitHub
  keeps one pending run per group and cancels older pending ones, and a
  cancelled run writes no ledger entry.

### L4. Prompts are thin

A loop prompt says which skill to follow, the loop's identity string, and the
stop conditions (one PR at most, never merge, ledger before exit). Behaviour
lives in the skill, so there is one source of truth for attended and
unattended runs.

### L5. Every run writes a ledger entry

One JSON line per run: outcome, PRs, and four free-text lists
(`missing_context`, `retries`, `rule_friction`, `surprises`). Uploaded as an
artifact on every run and committed in-repo, under `loop-ledgers/`, on runs
that open a PR. That directory is deliberately outside `.claude/`, where the
agent cannot write. The
workflow writes the entries the agent cannot: a backpressure skip, a crash,
and a synthesized `noop` when a green run forgot. Schema:
`loop-ledgers/README.md`.

### L6. A reporting loop reads everything and proposes little

A weekly loop can read the week's ledgers and review comments, post a digest,
and propose at most one small change to rules and skills. At the pinned CLI
version it cannot write under `.claude/` itself, so the proposal is text for
a person to apply. Its digest must be
able to run when the PR queue is full (`run_on_backpressure`), because a full
queue is what it most needs to report. The runtime supports this loop; a
generic version of the loop itself is not in this repository yet.

### L7. Backpressure

Before any expensive step, the workflow counts open PRs labelled `unattended`.
At or above the cap it writes `skipped_backpressure` and exits green. Green,
because a full review queue is the system working as designed.

When the cap is not a whole number, or GitHub does not return a list of pull
requests, the step fails and the run ends `aborted`. Neither may read as
"under the cap": an unknown count is not zero.

### L8. Scheduled workflows must not be able to reach the deploy perimeter

A branch-restricted deployment Environment keeps PR and branch workflows away
from deploy credentials. It does not keep out a `schedule` workflow, which
runs on the default branch. So four invariants are checked mechanically for
`agent-loop.yml`, every workflow named `loop-*.yml` and every workflow that
calls the runtime: no `environment:` key, no `secrets: inherit`, no mention of
a production credential name, no write scope on the default token. A caller
must also declare a `permissions` key at all, because without one the token
takes the repository's default grant, which may be read-write. The check
runs on pull requests (`ci.yml`), where it can block the diff that introduces
a violation. A check inside the loop would run after the secrets were already
injected. C5 says what these checks miss.

### L9. A spend cap, and a record of what each run cost

Without a cap, a run that goes in circles is stopped only by the timeout. The
`max_budget_usd` input goes to the CLI as `--max-budget-usd`. Reaching it
makes the CLI exit 1, so the step fails, the run is red and the last ledger
entry is `aborted` with a line that names the cap. That holds even when the
agent had already opened its pull request and written `done`.

**It can be overshot.** The CLI compares its own estimate with the cap after
a response has arrived and been paid for. Measured at the pinned version
against a stub API, a run with a cap of 1 USD and a single response priced at
22.505 USD ended at 22.505. The overshoot is the price of
the last response, or of several when subagents run at the same time.
Subagents count towards the cap. The amount is computed by the CLI from
token counts and list prices, so it is an estimate. The hard limit is a spend
limit on the API key's workspace; set one as well.

**The default is 10 USD, not "no cap".** Nothing had been released when it was added, so
this is the one time a default can be set without breaking a caller who
updates a pin; adding it later would be a major change (`releasing.md`). The
figure is a judgement, not a measurement, because no earlier run recorded its
cost. It is meant to be above what a loop that opens one pull request needs
and to stop one that is stuck. Adjust it per loop once `run-metrics.json`
shows real figures. The range is 0.01 to 100. There is no value for "no cap",
and an empty one is refused, so an unset variable in a caller cannot remove
it. The `preflight` job checks the amount, because the CLI's own check
accepts `Infinity`.

**The record.** The CLI runs with `--output-format stream-json`. Its output
goes to a file and not through a pipe, so nothing that reads it can change
the exit status, which alone decides the step's result. A later step turns the
file into `agent-output.log`, now the whole session and not only the closing
message, and into `run-metrics.json`: cost, turns, duration, stop reason and
the denied tool calls (schema: `loop-ledgers/README.md`). If that step fails,
the run keeps the result it had.

That output is untrusted: the agent chooses the tool names, and code it runs
can rewrite the file. Only bounded numbers, a stop reason from a closed set
and strings shaped like a tool name are copied from it. That keeps text out;
it does not make the figures true. An agent that forges its output can report
a lower cost. The API provider's usage page is the record for money.

A call to a tool the CLI has removed altogether, such as `WebFetch` when it is
denied without a pattern, fails as "No such tool available" and is not
counted as a denial. Look for those in the transcript.

## Containing the agent

### C1. An explicit tool allowlist and deny list, not the bypass flag

The agent step passes `--allowedTools` and `--disallowedTools`. In headless
mode a call outside the allowlist is denied rather than prompted, deny beats
allow, and compound commands are judged per segment
(`cli-permission-probes.md`). The baseline is git, a narrow slice of `gh`,
read-only inspection and the loop's own scripts. A caller adds its toolchain
through `extra_allowed_tools`; every entry is validated against a grammar,
may not overlap a deny entry, and, for `gh`, may not put a flag before the
subcommand (the first item below says why).

Four things follow from how the CLI matches rules:

- **Allow a subcommand, not a command group.** `gh pr` takes a `--repo` flag
  before its subcommand, so `gh pr -R <repo> merge 5` starts with `gh pr` and
  not with `gh pr merge`. A broad allow for `gh pr` admits it, and the deny
  for `gh pr merge` misses it. The baseline therefore names the `gh pr`
  subcommands it allows (`create`, `view`, `list`, `diff`, `checks`,
  `status`, `comment`, `edit`), as it does for `git` and `gh run`, and a
  prompt puts `--repo` after the subcommand. `merge` and `review` are never
  allowed. For the same reason the validator rejects an extra such as
  `Bash(gh pr -R:*)`: it overlaps no deny entry, and would admit every
  subcommand after the flag.
- **`gh api` is not allowed, not even per endpoint.** Deny rules for `-X`,
  `--method`, `-f` and `--input` only match directly after `api`, so a write
  flag placed after an allowed endpoint gets through. REST reads go through
  `scripts/lib/gh-api-read.sh`, which accepts a short list of endpoints on
  this repository and always sends `GET`.
- **Nothing may write under the runner's temp directory.** A rule covering it
  would also cover the files GitHub Actions uses to pass environment and PATH
  to later steps, which hold secrets. The ledger and the digest are written
  by two small scripts that take a fixed-name workspace file as their only
  argument.
- **Self-protection of the guard itself.** The agent can run code as the
  runner user, so a hash check of the hook is only detective. Before the agent
  starts, the hook and `scripts/lib/*` are copied from the checked-out commit
  into a root-owned, read-only directory outside the workspace, the hook runs
  from that copy, and the runner's sudo and Docker access are revoked. After
  the agent exits, the copies are compared with hashes taken from the commit.

**The allowlist is hygiene, not the exfiltration control.** Any interpreter or
build tool you allow can run arbitrary code. What stops data leaving the
runner is C2; what stops the agent weakening its own guard is C4.

The same goes for merging. The deny entries for `gh pr merge` and
`gh pr review` are hygiene: `node -p` is in the baseline, and an agent holding
the App token can call GitHub's merge endpoint with it. What stops a merge is
the branch ruleset (`setup.md`, step 5), and nothing else.

### C2. Egress is blocked except for a short list of hosts

The first step of the job is `step-security/harden-runner` with
`egress-policy: block`. With egress blocked, an injected `curl` to an
attacker's host fails even if a tool slips past the allowlist. Start in
`audit` to learn which hosts your toolchain needs: an unknown host in `block`
mode fails every run.

The block is only as real as the tool behind it. harden-runner is free for
public repositories; in a private repository without a StepSecurity trial or
subscription the step succeeds and blocks nothing, and the job stays green
with a notice in its summary. The checks in C5 read the workflow file, so
they cannot see this. Read the run summary.

Residual: GitHub itself stays reachable, so an injected agent holding the App
token can still write to GitHub within that token's two permissions. C4 bounds
what such a write can do; egress cannot. Two consequences are easy to miss:

- **A pull request body or a comment is an exit.** The agent's environment
  holds the model API key, the App token and the default token, and it may
  write text to GitHub. On a public repository that text is public. The scrub
  in C3 covers the uploaded files only.
- **Contents write is enough to send a `repository_dispatch` event.** The App
  cannot call the workflow-dispatch API, but any workflow in the repository
  that listens for `repository_dispatch` can be triggered by the agent, with
  a payload it chooses. Do not put a privileged job behind that trigger.

### C3. Do not hand secrets to the agent; scrub what remains

- A loop gets only the credentials it declared. A webhook for posting a digest
  never enters the agent's job: the agent writes a file and a separate job in
  the caller posts it.
- GitHub masks secrets in the log UI but not inside uploaded artifacts. After
  the agent exits, the transcript, the ledger, the digest and the run metrics
  are scrubbed of every known secret value (plain, base64, URL-encoded and hex forms), checked
  again, and copied without following symlinks before upload. If a value
  survives, the upload is skipped and the run fails.
- The job summary is built from fixed strings and workflow-owned values, never
  from agent-written text. The cost, the number of turns and the number of
  denied calls come from the CLI's output (L9); they are shown as numbers, and
  the stop reason as one word from a closed set. Tool names are not shown. The
  one exception is `loops-report.yml`, whose purpose is to quote the ledgers. It
  runs no agent, holds a read-only token, and puts the cleaned text in code
  spans (`loop-report.md`).
- The transcript in the artifact holds every tool result, so it repeats what
  the agent read. Tool results are not printed to the run log, which nothing
  scrubs beyond GitHub's own masking.

Honest limits: the scrub knows only the secret values the workflow lists,
does not catch a split or transformed value, and covers the uploaded files,
not what the agent writes to GitHub. Not exporting a secret, and C2, are the
stronger controls. On a public repository the uploaded transcript is readable
by anyone with a GitHub account, for as long as the artifact is kept.

### C4. Path containment: an App permission, a push ruleset and a CI tripwire

Some files steer later, more privileged sessions: workflows, the guard
scripts, agent settings and prompts, package-registry configuration,
infrastructure. The App must not be able to change them.

- **Preventive, workflows only:** the App has no Workflows permission, so
  GitHub refuses a push from it that creates or updates a workflow file.
- **Preventive, every protected path:** a push ruleset that restricts those
  paths, with the App absent from its bypass list. The branch carrying the
  edit cannot exist. GitHub offers push rulesets only on private and internal
  repositories on paid plans; a public repository cannot have one.
- **Detective:** `unattended-path-guard.yml` fails any pull request that is
  attributed to the App (by author, actor, label or any commit) and touches a
  protected path, including a rename out of one. It fails closed on API
  errors, and it runs the guard script from the pull request's base, so a
  pull request cannot rewrite the script it is judged by. A pull request
  from a fork is passed without the check: the App is installed on this
  repository only, so it cannot have pushed a fork's branch.

The tripwire alone is not enough: a pull request runs its own copy of the
workflow file, so a PR that edits or deletes the guard workflow changes or
removes the guard. The Workflows permission stops the App making such an
edit. Whether it also stops a pure deletion is untested here, which is one
reason the guard must be a required check: a PR without it then cannot merge.
Where there is no push ruleset, the other protected paths have the detective
control only.

Consequence to expect: the App can no longer push dependency bumps to
workflows or Dockerfiles. Leave those to a person.

### C5. Tripwires on the invariants above

`ci.yml` fails if `agent-loop.yml` stops passing `--allowedTools`, gains a
permission-bypass, other `skip-permissions` or permission-mode flag on a
non-comment line, names the bypass permission mode on one (a settings JSON can
set it with no flag), loses its harden-runner step in `block` mode, or gives
that step an `if:` or `continue-on-error:` key (anywhere in the step, quoted or
not, including on its `- ` line). `audit` is accepted only while a committed marker
file holds a date that has not passed, so a burn-in cannot be left on by
accident.

These checks, and the ones in L8, match text line by line. They do not parse
YAML and they do not evaluate expressions. They are there to catch a mistake
or a careless edit on the pull request that makes it. Known misses:

- a secret name built by an expression, such as
  `secrets[format('PROD_{0}', 'TOKEN')]`;
- a caller that is not named `loop-*.yml` and whose `uses:` value sits on a
  different line from its key, or that calls a renamed copy of the runtime;
- a value on a different line from its key: `secrets:` with `inherit` on the
  next line, or a scope with `write` on the next line;
- a `permissions` key that exists in the file but not on the calling job;
- a harden-runner step that is present and enabled but is not the first step
  of the agent job;
- a permission mode set in a settings file outside the workflow, or a flag
  split across shell quotes;
- anything in a pull request that also edits `ci.yml`, since a pull request
  runs its own copy of that file.

A reviewer who reads every change under `.github/` is still required.

### C6. The runtime comes from its own commit, not from the caller's checkout

`agent-loop.yml` can be called from another repository
(`use-as-a-package.md`). The caller's checkout then has none of the scripts,
and `github.sha` names the caller's commit. GitHub provides
`job.workflow_repository` and `job.workflow_sha`, the repository and commit
the running workflow file was loaded from, so the runtime checks itself out
at that commit. A copied runtime (`uses: ./...`) takes the same path: there
the two repositories are the same one.

- **Resolved once, or not at all.** The `preflight` job requires a repository
  name and a 40-hex SHA. An empty `ref` would make the checkout fall back to a
  default branch. Staging compares the checkout's HEAD with the SHA again.
- **Staged first, locked last.** The files are copied from the commit's blobs
  into `/opt/unattended-agent-guard` before anything else runs, and the
  checkout is deleted, so it is never in the consumer's `git status` and never
  a writable source for a later step. The setup action still has sudo after
  that, so the copy is compared with the manifest, a step output, right before
  sudo is revoked, and again after the agent.
- **Five exact rules for the helpers.** The agent runs the staged scripts by
  absolute path. The tool-list grammar admits an absolute command only for a
  named `.sh` file in that directory, with no glob, so `..` does not fit.
  They have mode 0555 because `bash <path>` is denied. Their paths reach the
  agent in a fixed system-prompt addition. `cat` refuses a file outside the
  workspace, so that text says to use the Read tool.
- **Extra hosts are validated in a job of their own.** harden-runner has to be
  the first step of the agent job, and it reads its list right there. The
  `preflight` job checks `extra_allowed_endpoints` before that job exists, and
  the agent job uses only its output. The containment check in C5 rejects any
  other expression in that step. The cost is one short extra job per run.
- **The caller's settings cannot loosen the mode.** The agent loads the
  consumer's committed `.claude/settings.json`. A `defaultMode` there that
  bypasses permissions made an unlisted command run at the pinned version, in
  a probe against a stub API. The staged overlay sets the default mode, takes
  precedence, and the same probe was then refused.

Residual: whoever can push to the commit you pin controls the run, which is
why the pin is a SHA. The L8 checks reach the caller's workflows only if that
repository adds the guardrails action (`guardrails-action.md`).

## Known residuals

- A background process the agent leaves running can still race the artifact
  staging step. The no-dereference copy narrows this; it does not close it.
- `find -exec` and `sed`'s `e` command are in the baseline and can execute
  programs. C2 is the control.
- The PreToolUse hook is a pattern list, so it only stops the commands it
  names. It is the second layer; the allowlist does not depend on it.
- Nothing verifies that an unattended PR really is restorative. That is the
  reviewer's job.
