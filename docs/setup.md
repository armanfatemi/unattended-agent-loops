# Setup

How to put the loop runtime into a repository of your own and get one green
smoke run. Budget an hour for steps 1 to 6 and about a week of elapsed time
for the egress burn-in in step 7.

You need admin access to the repository and, if it belongs to an organization,
permission to create a GitHub App there.

## 1. Copy the files

Copy this repository's contents into yours, keeping the paths:

| Path                                          | What it is                                                     |
| --------------------------------------------- | -------------------------------------------------------------- |
| `.github/workflows/agent-loop.yml`            | The runtime every loop calls.                                  |
| `.github/workflows/loop-smoke.yml`            | The example loop.                                              |
| `.github/workflows/ci.yml`                    | Script tests and the guardrail checks.                         |
| `.github/workflows/unattended-path-guard.yml` | Pull-request tripwire for protected paths.                     |
| `.github/actions/setup-environment/`          | Toolchain install. You will edit this.                         |
| `.github/unattended-forbidden-names`          | Secret names no loop workflow may mention. You will edit this. |
| `scripts/agent-precheck.sh`, `scripts/lib/`   | The PreToolUse hook and the helper scripts, with their tests.  |
| `.claude/settings.json`                       | Registers the hook. Merge it into yours if you have one.       |
| `.claude/rules/agent-autonomy.md`             | The policy loops run under.                                    |
| `.claude/loop-prompts/`, `loop-ledgers/`      | Prompts, and the ledger schema.                                |
| `.gitignore` entries                          | Scratch file names the agent writes.                           |

You can also skip this step and call `agent-loop.yml` from this repository at a
commit you pin. [`use-as-a-package.md`](use-as-a-package.md) says what to add
instead and what you then do without. Steps 2, 3 and 5 are the same.

Then run the tests locally. They need `bash` and `jq` and make no network
calls:

```bash
for t in scripts/lib/*.test.sh; do bash "$t" || echo "FAILED: $t"; done
```

## 2. Create the GitHub App

This is the identity every loop writes as. Create it in the organization that
owns the repository (or under your account for a personal repository).

- **Repository permissions:** Contents: Read and write. Pull requests: Read
  and write. Metadata: Read-only (GitHub selects it for you).
- **Leave Workflows at "No access".** This is what stops the App pushing a
  workflow file. Do not grant Actions, Administration, Secrets or Issues.
- Webhook: not needed; untick "Active".
- Install it on **this repository only**.
- Generate a private key and note the App ID.

The App issues no long-lived token. Each run mints an installation token that
expires after an hour.

## 3. Add secrets, a variable and labels

Repository secrets:

| Secret                         | Value                                                                        |
| ------------------------------ | ---------------------------------------------------------------------------- |
| `ANTHROPIC_API_KEY`            | A metered API key for the Claude Code CLI. Give it a spend limit of its own. |
| `UNATTENDED_AGENT_APP_ID`      | The App ID from step 2.                                                      |
| `UNATTENDED_AGENT_PRIVATE_KEY` | The private key from step 2, the whole PEM file.                             |

Repository variable (optional): `UNATTENDED_PR_CAP`, the number of open
`unattended` pull requests at which loops skip their run. Default 5.

Labels: create `unattended`, `unattended-violation` and one per loop
(`smoke` for the example). A loop cannot open its PR with a label that does
not exist.

## 4. Configure the three per-repository values

1. **The bot login.** In `scripts/lib/unattended-path-guard.sh`, set
   `DEFAULT_BOT_LOGIN` to your App's bot login, `<app-slug>[bot]`. Until you
   do, the path guard fails on every pull request from a branch of the
   repository. That is deliberate. The workflow also accepts a repository
   variable, `UNATTENDED_AGENT_BOT_LOGIN`, which takes precedence; use it if
   you want the script to stay exactly as shipped. Pull requests from forks
   are not checked at all (see "Public repositories" below), so they need
   neither. The value must have the form `<app-slug>[bot]`; the guard
   refuses anything else. Set it in the commit that adds these files
   if you can. Otherwise set it before step 5: once the guard is a required
   check, the pull request that sets the login is judged by the empty value
   on the base branch, and fails.
2. **Forbidden secret names.** In `.github/unattended-forbidden-names`, list
   the names of the secrets that can change production. CI then fails if a
   loop workflow mentions one.
3. **Protected paths.** `PROTECTED_GLOBS` and the matcher below it in
   `scripts/lib/unattended-path-guard.sh` list the paths the App must not
   change. The defaults cover workflows, the guard scripts, agent settings and
   prompts, a root `action.yml`, package-registry and MCP configuration,
   Dockerfiles and three infrastructure directories. Add yours; update the test with them.

## 5. Protect the default branch

Without this step the controls above are advisory.

- **Branch ruleset on the default branch.** Add these rules (named as GitHub
  showed them when this was written), and do **not** put the App on the
  bypass list:
  - _Require a pull request before merging_, with at least one required
    approval, _Dismiss stale pull request approvals when new commits are
    pushed_ and _Require approval of the most recent reviewable push_. The
    App cannot approve its own pull request, so nothing it opens can merge
    until a person has approved the commits that are actually there.
  - _Require status checks to pass_: `Script tests`, `Workflow validation`,
    `Unattended Path Guard`.
  - _Block force pushes_.

  The App's own permissions would let it merge. This ruleset is the only
  thing that stops it, and it is what makes "PR-only" a property of the
  repository instead of a habit of the prompt. If the App should not be able
  to merge even an approved pull request, add a second ruleset with _Restrict
  updates_ whose bypass list holds only the people who merge. Keep it
  separate: a bypass actor bypasses every rule in its ruleset.

  Leave the repository setting "Allow GitHub Actions to create and approve
  pull requests" off, so that the job's default token cannot be the approver.

- **Push ruleset restricting file paths:** add the same paths as
  `PROTECTED_GLOBS`, again without the App on the bypass list. This is the
  preventive half of path containment: the branch carrying the edit cannot
  exist. The pull-request guard is the detective half.

  GitHub offers push rulesets only on private and internal repositories, and
  only on paid plans (GitHub Team and above when this was written). **A public
  repository cannot have one.** Check GitHub's current documentation for your
  plan. Without a push ruleset you still have two things:
  - The App has no Workflows permission, so GitHub refuses a push from it that
    creates or updates a file under `.github/workflows/`. This project has not
    tested whether GitHub also refuses a push that only deletes one.
  - The pull-request guard fails an App pull request that touches any
    protected path. It counts only if `Unattended Path Guard` is a required
    check: a pull request that removed the guard workflow is then left with a
    required check that never reports, and cannot merge.

  What you lose is prevention for the other protected paths (the guard
  scripts, agent settings and prompts, the local action, Dockerfiles,
  infrastructure). The App can push a branch that changes them, and only the
  guard and the reviewer stand between that branch and the default branch.
  Write that into your own threat model.

- If production deploys from the default branch with a standing credential,
  move that credential into an Environment restricted to the default branch.

Check the result instead of trusting it. As the App, try to push a commit to
the default branch, try to push a branch that edits a file under
`.github/workflows/`, and try to merge a pull request the App opened. All
three must be rejected. If you have a push ruleset, also try a branch that
edits a file under `scripts/lib/`.

## 6. Run the smoke loop

First run `scripts/doctor.sh`. It reads your settings, changes nothing, and
lists what is missing from steps 3 to 5 ([`doctor.md`](doctor.md)).

Actions → "Loop — smoke" → Run workflow. A good run:

- finishes in a few minutes with a green job;
- opens one pull request, authored by your App, labelled `unattended` and
  `smoke`, adding one line to `loop-ledgers/smoke.jsonl`;
- uploads an artifact `loop-ledger-smoke-<run id>` holding the ledger and the
  transcript;
- shows `Secret scrub: success` and `Last ledger outcome: done` in the run
  summary;
- carries no harden-runner notice saying runtime security is disabled. If it
  does, the egress block is not running in this repository (step 7 says why);
- makes the `Unattended Path Guard` job on that pull request log
  `PR #<n> is App-attributed` and pass. If the log says `not App-attributed`,
  the bot login from step 4 is wrong. Fix it before anything else: with a
  wrong login the guard passes every pull request the App opens.

If it fails, the step that failed tells you which control stopped it, and the
transcript in the artifact shows any tool call that was denied. A run that
stops on a denied command is the system working; widen the lists only for
something the loop really needs.

Close the smoke PR without merging, or merge it. Either is fine.

## 7. Egress burn-in

`agent-loop.yml` ships with `egress-policy: block` and a host list that fits a
repository with no build step. Yours has one, and its package registry,
binary downloads and telemetry endpoints are not on the list. In `block` mode
a missing host fails the run, sometimes in a confusing place.

1. In `agent-loop.yml`, change `egress-policy: block` to `audit`.
2. Commit a file `.github/unattended-egress-burn-in-until` containing a date,
   `YYYY-MM-DD`, a week or two ahead. CI accepts `audit` only until that date,
   so the burn-in cannot be left on by accident.
3. Add your dependency install to `.github/actions/setup-environment/` and
   your build and test commands to the loop's `extra_allowed_tools`.
4. Run each loop several times. After each run, read the harden-runner
   summary on the job and note every endpoint contacted and which process
   contacted it.
5. Add the hosts you accept to `allowed-endpoints`, exact names where you can.
   Leave out telemetry hosts; tools treat a failed send as a no-op.
6. Change the policy back to `block`, delete the marker file, and run each
   loop once more. Confirm the artifact still uploads.

harden-runner is a third-party action from StepSecurity, free for public
repositories. **In a private repository it enforces nothing unless the
account has a StepSecurity trial or subscription.** The step still succeeds
and the job stays green. The only sign is a notice in the run summary: "Your
GitHub Actions Runtime Security is currently disabled". Nothing in this
repository detects that, so read the summary of the first run in every
repository, and again whenever your plan changes.

## 8. Add a real loop

See `writing-a-loop.md`. Add a `schedule:` trigger only after the loop has run
green by hand a few times.

## Public repositories

Everything above works on a public repository, with three differences to
decide about before the first scheduled run.

- **What a loop writes is public.** Pull request text and comments can be
  read by anyone, and so can the uploaded transcript, by anyone signed in to
  GitHub, for as long as the artifact is kept (`retention-days` in
  `agent-loop.yml`). The agent's environment holds `ANTHROPIC_API_KEY`, the
  App token and the job's default token. The scrub removes those values from
  the uploaded files. It does not look at what the agent writes to a pull
  request. An agent that has been steered by something it read can therefore
  publish the model key. Give that key its own spend limit, rotate it when a
  run surprises you, and prefer a private repository for loops that read
  text from strangers.
- **There is no push ruleset** (step 5). Path containment is the App's
  missing Workflows permission plus the pull-request guard.
- **Pull requests from forks pass the path guard unchecked.** The App is
  installed on this repository only, so a branch in a fork cannot have been
  pushed by the agent, and GitHub would not hand the guard the bot login for
  such a pull request anyway. A person reviews it like any outside
  contribution. This holds only while the App is installed nowhere else:
  if you install it on a fork too, delete the "Classify" step in
  `unattended-path-guard.yml`. Loops never run for a fork: no loop workflow
  has a `pull_request` trigger, and none should be given one.

## Upgrading the CLI pin

`CLAUDE_CLI_VERSION` in `agent-loop.yml` is an exact version on purpose.
Before changing it, re-run the permission probes in
`cli-permission-probes.md` against the new version: the tool lists depend on
matching behaviour that is measured, not documented.
