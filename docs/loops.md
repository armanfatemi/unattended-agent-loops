# Loops

The loops that come with this repository. Each one is a caller workflow and a
prompt on top of `agent-loop.yml`. To write your own, see `writing-a-loop.md`.

| Loop                | Does                                                             | Workflow                     |
| ------------------- | ---------------------------------------------------------------- | ---------------------------- |
| `smoke`             | Proves the setup works. Adds one ledger line.                    | `loop-smoke.yml`             |
| `dependency-triage` | Applies a small group of bot dependency updates on one branch.   | `loop-dependency-triage.yml` |
| `test-gaps`         | Adds one test from a list people keep, and proves it can fail.   | `loop-test-gaps.yml`         |
| `docs-drift`        | Corrects one documentation statement that the code proves wrong. | `loop-docs-drift.yml`        |

**What has been run.** In a separate
[test repository](https://github.com/armanfatemi/unattended-agent-loops-sandbox)
that calls the runtime at a pinned commit, `test-gaps` opened
[a pull request](https://github.com/armanfatemi/unattended-agent-loops-sandbox/pull/5)
with one test and the proof that it can fail, and `dependency-triage` opened
[one](https://github.com/armanfatemi/unattended-agent-loops-sandbox/pull/6)
that combines two Dependabot updates. `docs-drift` opened
[one](https://github.com/armanfatemi/unattended-agent-loops-sandbox/pull/7)
that corrects a default we had changed in the code only. They cost 0.79, 1.14
and 0.66 US dollars by the CLI's estimate. That is one small repository:
expect to adjust a prompt after your first transcript, and please report what
you had to change.

Two of them cannot do work in this repository at all. Its only dependencies
are GitHub Actions, and all of its code and tests are under `scripts/`, which
is protected. They are for repositories that have a package manifest and
ordinary source files.

## What the three have in common

- They do restorative work only (`.claude/rules/agent-autonomy.md`), and the
  pull request cites the intent it restores.
- They open at most one pull request per run, labelled `unattended` and with
  the loop's name. They never merge.
- **One open pull request per loop.** A run that finds an open pull request
  with its own label ends in `noop`. That prevents duplicates and conflicts in
  the ledger file, and it means a loop waits for you. A pull request you close
  without merging is taken as a "no", and its work is not proposed again.
- They write a ledger entry on every path and stop at the first denied call.
- They ship with a manual trigger only.

Before the first run, finish `setup.md` through a green smoke run, and run the
loops from the default branch: that is the branch their pull requests target.

## Labels

A loop cannot open its pull request with a label that does not exist, and the
prompts do not create labels. Do it once, by hand:

```bash
gh label create unattended --description "Opened by an unattended agent loop"
gh label create dependency-triage --description "Opened by the dependency-triage loop"
gh label create test-gaps --description "Opened by the test-gaps loop"
gh label create docs-drift --description "Opened by the docs-drift loop"
```

`setup.md` step 3 covers `unattended`, `unattended-violation` and `smoke`; skip
the ones you already have.

## dependency-triage

Takes up to five open pull requests from Dependabot or Renovate that touch the
same ecosystem and directory, merges their commits into one branch, and opens
one pull request that lists them.

**Needs**

- Dependabot or Renovate, already opening pull requests as `dependabot[bot]`
  or `renovate[bot]`. For a self-hosted Renovate under another App, add its
  login to the accepted list in the prompt, and change `app/renovate` in the
  prompt's listing command.
- Bot commits that GitHub shows as **verified**. The loop leaves out a pull
  request with any commit that is unverified or by someone else, because
  anyone with write access can push to a bot's branch.
- CI on your pull requests. That is the validation unless you allow commands
  in the loop.

**Leaves out:** major updates, anything that touches a protected path
(workflow files, Dockerfiles, `.npmrc`), pull requests that change more than
manifests and lockfiles, and pull requests that conflict with the rest of the
group. It cannot see whether the bot's own pull request passed CI: the App has
no Checks permission.

**Expect it to combine only some of them.** Bot pull requests for one npm
directory all edit the same two files, so updates to neighbouring lines
conflict, and the loop drops the one that does. In the test repository it
combined two of three. If you use Dependabot, its own `groups` setting avoids
the conflict and may be all you need.

**Afterwards:** the loop does not touch the bot's pull requests. Bots usually
close theirs once the update is on the default branch; close any that stay.

**Tools and hosts:** none beyond the baseline by default. To validate inside
the run, allow an install and a test command, and add your registry to
`allowed-endpoints` in `agent-loop.yml` (`registry.npmjs.org` is already
there; Python needs `pypi.org` and `files.pythonhosted.org`, Go
`proxy.golang.org` and `sum.golang.org`, Rust `index.crates.io` and
`static.crates.io`). Confirm with an egress burn-in (`setup.md`, step 7).

⚠️ Validating inside the run executes the new versions' code while
`ANTHROPIC_API_KEY` and the App token are in the environment. The egress block
limits where a malicious release could send them, but GitHub and your registry
stay reachable. `--ignore-scripts` stops npm's install scripts and does nothing
about code the tests load. The CI of the pull request can run the same checks
without those secrets, which is why the list is empty.

## test-gaps

Takes the first open item in [`test-gaps.md`](test-gaps.md) it can do, writes
the test, breaks the code to see the test fail, restores the code, and opens a
pull request with the test, the ticked item and the proof.

**Needs**

- Items in `docs/test-gaps.md`, written by a person in the format given there.
  The file ships empty, and an empty list is a `noop`.
- A test command in `extra_allowed_tools`. Without one the loop ends in
  `aborted` as soon as there is an item, because it cannot prove the test.
- Dependencies installed by `.github/actions/setup-environment/`, which runs
  before the App token is created and before the agent starts.

**Stops without a pull request** when the test fails on unchanged code. That
may be a real bug, and it is recorded in the ledger for you. Take the item off
the list or fix the code, or the next run stops at the same place.

**Tools and hosts:** your test runner, for example `Bash(npm test:*)`,
`Bash(pytest:*)`, `Bash(go test:*)` or `Bash(cargo test:*)`. `npx`,
`pnpm exec`, `pnpm run`, `python` and `./node_modules/.bin/` are on the deny
list and cannot be allowed. Hosts: your package registry, for the install
step.

## docs-drift

Looks for a path, command, flag, option name or default in a Markdown file
that the code contradicts, and corrects the document. The pull request quotes
the document and the code with file and line.

**Needs** nothing beyond the smoke setup.

**Does not edit** when it cannot tell which side is wrong. It writes both sides
into the ledger's `surprises`, which only the run's artifact keeps if no pull
request is opened. Read those: a document that is right about code that is
wrong is a bug report. It also cannot edit files under `.claude/` or a
protected document such as `CLAUDE.md`, and it checks at most three documents
per run, so a `noop` does not mean the documentation is correct.

**Cost:** the first run, with a looser limit on documents, read almost every
document in this repository and cost 3.77 US dollars by the CLI's estimate. The
prompt now stops at three, and the next run cost 1.86. The caller sets
`max_budget_usd` to 3.

**Tools and hosts:** none beyond the baseline.

## Turning on a schedule

1. Run the loop by hand until you have seen a `done` and a `noop`, and read
   both transcripts. `writing-a-loop.md`, "Before you schedule it", says what
   to look for.
2. In `.github/workflows/loop-<name>.yml`, uncomment the two lines:

   ```yaml
   schedule:
     - cron: "11 4 * * 4"
   ```

   Times are UTC. The shipped ones are weekly, on different days and at
   different minutes, because all loops share one concurrency group and GitHub
   cancels older pending runs. Keep them apart if you change them.

3. Merge that to the default branch. GitHub reads schedules only from there.

To turn a loop off, comment the lines out again, or disable the workflow in the
Actions tab. Every scheduled run costs API usage, a `noop` included; only a
backpressure skip does not start the agent.
