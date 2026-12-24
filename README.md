# Unattended agent loops

Run Claude Code on a schedule in GitHub Actions, with nobody watching, and
keep it contained: its output is pull requests, and a person merges them.

This is the runtime behind the scheduled agent loops (dependency triage,
test-gap filling, housekeeping) of a private production monorepo, extracted
so you can call it from your own repository or copy it. It is a GitHub Actions
workflow, a handful of small shell scripts with tests, a written policy, and
the notes on why each control exists.

> **This is a reference design, not a product. For most people the better
> choice is [GitHub Agentic Workflows](https://github.com/github/gh-aw).** It is
> maintained by GitHub, runs Claude and other agents on a schedule, and has a
> stronger design: its agent
> [never gets write access](https://github.github.com/gh-aw/introduction/architecture/),
> while the agent here holds a token that can push branches. No new features
> are planned here.

What may still be worth your time:

- [`docs/design-notes.md`](docs/design-notes.md): why each control exists, and
  what it does not stop.
- [`docs/cli-permission-probes.md`](docs/cli-permission-probes.md): how one
  version of the Claude Code CLI matches permission rules, as measured.
- The scripts and their tests, small enough to read before you copy one.
- [The test repository](https://github.com/armanfatemi/unattended-agent-loops-sandbox),
  with real runs, their transcripts and the pull requests they opened.

## The guardrails action

⚠️ **It is made for the loops in this repository. A green check does not mean
that your agent workflows are safe.** Its agent rules read only files named
`loop-*.yml` and workflows that call the runtime below. A workflow with another
name that runs an agent with full write access, a production environment and
its permission checks turned off passes. To check workflows in general, use
[zizmor](https://docs.zizmor.sh/).

For those files it fails on a deploy environment, inherited secrets, a secret
name you forbid or a write token. In every workflow it fails on an action not
pinned to a commit SHA and on a container image not pinned to a digest. As
`.github/workflows/guardrails.yml`:

```yaml
name: Loop guardrails

on:
  pull_request:

permissions:
  contents: read

jobs:
  loop-guardrails:
    name: Loop guardrails
    runs-on: ubuntu-latest
    timeout-minutes: 5
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: armanfatemi/unattended-agent-loops@1e69714f534d49a4426c106e324e534c2f97dd6b # v0.1.0
```

It needs no secret and makes no network call. Make the job a required check, or
a failure does not stop a merge. Copy the commit SHA and not `@v0.1.0`: the pin
check refuses tags. `check-pins: "false"` turns the pin check off.

The inputs, the exact rules and what they miss are in
[`docs/guardrails-action.md`](docs/guardrails-action.md).

## Two ways to run loops

**Call the runtime.** Your repository holds a small workflow and a prompt. The
rest comes from the commit you pin:

```yaml
jobs:
  my-loop:
    uses: armanfatemi/unattended-agent-loops/.github/workflows/agent-loop.yml@1e69714f534d49a4426c106e324e534c2f97dd6b # v0.1.0
    permissions:
      contents: read
      pull-requests: read
    with:
      loop_name: my-loop
      prompt_path: .claude/loop-prompts/my-loop.md
    secrets:
      ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}
      UNATTENDED_AGENT_APP_ID: ${{ secrets.UNATTENDED_AGENT_APP_ID }}
      UNATTENDED_AGENT_PRIVATE_KEY: ${{ secrets.UNATTENDED_AGENT_PRIVATE_KEY }}
```

You still create the GitHub App and protect your default branch yourself.
[`docs/use-as-a-package.md`](docs/use-as-a-package.md) has the whole list, and
what you give up compared with a copy.

**Copy it.** You get everything, including the CI checks and the pull-request
path guard, and you can edit all of it: [`docs/setup.md`](docs/setup.md).

## Status

Early: [v0.1.0](CHANGELOG.md) is the first version. The workflow and scripts
were lifted from a private repository where they run on a schedule.

- The scripts' tests pass in CI.
- The smoke loop has run end to end on GitHub's runners in both forms: called
  from the same repository, and called at a pinned commit from a
  [separate one](https://github.com/armanfatemi/unattended-agent-loops-sandbox).
  Each run opened a labelled pull request as the App and cost under 0.60 US
  dollars by the CLI's own estimate.
- `test-gaps`, `dependency-triage` and `docs-drift` have each opened one pull
  request in that test repository ([`docs/loops.md`](docs/loops.md)).
- There, a run that reached its spend cap and a run that reached its timeout
  were both stopped and recorded as `aborted`, and a host outside the egress
  list was reachable only for the loop that listed it in
  `extra_allowed_endpoints`.

Expect rough edges in setup, and please report them.

## What you get

A loop is a prompt plus a trigger. The runtime, `agent-loop.yml`, does this
around every run:

1. **Blocks network egress** to everything except a short list of hosts.
2. **Skips the run** if too many agent-opened pull requests are already
   waiting for review.
3. **Builds an explicit tool allowlist and deny list** and validates every
   entry. There is no permission-bypass flag.
4. **Installs one exact version of the Claude Code CLI** and refuses to run
   any other.
5. **Mints a short-lived GitHub App token** just before the agent starts. The
   App can write contents and pull requests and has no Workflows permission.
   Once the branch ruleset from `docs/setup.md` is in place it cannot push to
   the default branch or merge.
6. **Moves the safety hook out of the agent's reach**: copies it to a
   root-owned read-only directory, then revokes the runner's sudo and Docker.
7. **Runs the agent** on your prompt.
8. **Checks the guard was not tampered with**, scrubs the secret values it
   knows from the transcript, and uploads the transcript and a ledger entry
   as an artifact.

Around it:

- `ci.yml` fails a pull request whose loop workflows declare an Environment,
  inherit secrets, name a production credential or grant a write scope, or
  whose runtime re-adds the bypass flag or turns off the egress block. These
  are text checks that catch mistakes, not a parser
  (`docs/design-notes.md`, C5).
- `unattended-path-guard.yml` fails any agent-authored pull request that
  touches workflows, the guard scripts, agent settings or infrastructure.
- `.claude/rules/agent-autonomy.md` is the policy the agent reads: it may
  start **restorative** work (restoring something to an intent a person
  already expressed) and may only propose **generative** work.

## What it does not do

- It does not make prompt injection impossible. It limits what an injected
  agent can reach: no arbitrary hosts, no production credentials, no merge.
- It does not review the pull requests. A person does. The backpressure cap
  exists so that stays possible.
- It is not a sandbox for arbitrary code. Any build tool you allow can run
  any code on the runner. See `docs/design-notes.md`, "Known residuals".
- It does not keep a loop's output private. On a public repository the pull
  requests, comments and uploaded transcripts are readable by anyone, and the
  agent can put anything it can read into them, including the keys in its
  own environment. `docs/setup.md` has a section on public repositories.
- It does not block egress on a private repository unless you have a
  StepSecurity trial or subscription. The egress tool is free for public
  repositories only; without a plan it runs, reports success and enforces
  nothing. The run summary says so. Nothing else does.
- Several controls only hold once you configure your repository's rulesets,
  and one of them, the push ruleset, is not available on public repositories
  or on every plan. `docs/setup.md` says which controls, and what is left
  without it.

## Start here

1. [`docs/use-as-a-package.md`](docs/use-as-a-package.md) to call the runtime,
   or [`docs/setup.md`](docs/setup.md) to copy it. Both need the GitHub App and
   the branch ruleset from `setup.md`.
2. [`docs/doctor.md`](docs/doctor.md): `scripts/doctor.sh` checks your setup
   without changing it, and `scripts/new-loop.sh` writes the files of a new
   loop.
3. [`docs/loops.md`](docs/loops.md): the loops that come with the repository.
   [`docs/loop-report.md`](docs/loop-report.md) shows what they did across runs.
4. [`docs/writing-a-loop.md`](docs/writing-a-loop.md): add a loop of your own.
5. [`docs/design-notes.md`](docs/design-notes.md): why each control exists and
   what is left open.
6. [`docs/cli-permission-probes.md`](docs/cli-permission-probes.md): the
   measured CLI behaviour the tool lists depend on.

Requirements: a GitHub repository where you can create rulesets and a GitHub
App, GitHub-hosted `ubuntu-latest` runners, and an Anthropic API key. The
runtime depends on the runner user not being root, so do not move it to a
self-hosted runner that runs as root.

## Layout

```
.github/workflows/agent-loop.yml             the runtime (reusable workflow)
.github/workflows/loop-*.yml                 the loops, manual trigger only
.github/workflows/loops-report.yml           outcomes and cost across runs
action.yml                                   the guardrail checks as an action
.github/workflows/ci.yml                     script tests and guardrail checks
.github/workflows/unattended-path-guard.yml  PR tripwire for protected paths
.github/actions/setup-environment/           your toolchain install
scripts/agent-precheck.sh                    PreToolUse hook: blocks destructive commands
scripts/doctor.sh, scripts/new-loop.sh       check a setup, scaffold a loop
scripts/loop-report.sh                       the report, from your terminal
scripts/lib/                                 helper scripts and their tests
.claude/rules/agent-autonomy.md              the policy
.claude/loop-prompts/                        one prompt per loop
loop-ledgers/                                ledger schema, and in-repo history
docs/                                        setup, design notes, probes
```

## Contributing

Issues and pull requests are welcome, especially reports from a first setup:
which step was unclear, which host the egress list was missing, which command
your loop needed. Run `for t in scripts/lib/*.test.sh; do bash "$t"; done`
before opening a pull request.

For a security problem, see [`SECURITY.md`](SECURITY.md).

## License

MIT. See [`LICENSE`](LICENSE).
