# Unattended agent loops

Run Claude Code on a schedule in GitHub Actions, with nobody watching, and
keep it contained: it can open pull requests and nothing else.

This is the runtime behind the scheduled agent loops (dependency triage,
test-gap filling, housekeeping) of a private production monorepo, extracted
so you can copy it. It is a GitHub Actions workflow, a handful of small shell
scripts with tests, a written policy, and the notes on why each control
exists.

## Status

Early. The workflow and scripts were lifted from a private repository where
they run on a schedule. In this repository the scripts' tests pass and the
smoke loop has run end to end: it pushed a branch and opened a labelled pull
request as the App. That run was made while this repository was private,
where the egress block does not enforce (see "What it does not do"), so the
block itself has not been exercised here yet. Expect rough edges in setup,
and please report them.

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

1. [`docs/setup.md`](docs/setup.md): copy the files, create the GitHub App,
   protect the default branch, run the smoke loop.
2. [`docs/writing-a-loop.md`](docs/writing-a-loop.md): add a loop of your own.
3. [`docs/design-notes.md`](docs/design-notes.md): why each control exists and
   what is left open.
4. [`docs/cli-permission-probes.md`](docs/cli-permission-probes.md): the
   measured CLI behaviour the tool lists depend on.

Requirements: a GitHub repository where you can create rulesets and a GitHub
App, GitHub-hosted `ubuntu-latest` runners, and an Anthropic API key. The
runtime depends on the runner user not being root, so do not move it to a
self-hosted runner that runs as root.

## Layout

```
.github/workflows/agent-loop.yml             the runtime (reusable workflow)
.github/workflows/loop-smoke.yml             example loop, manual trigger
.github/workflows/ci.yml                     script tests and guardrail checks
.github/workflows/unattended-path-guard.yml  PR tripwire for protected paths
.github/actions/setup-environment/           your toolchain install
scripts/agent-precheck.sh                    PreToolUse hook: blocks destructive commands
scripts/lib/                                 helper scripts and their tests
.claude/rules/agent-autonomy.md              the policy
.claude/loop-prompts/                        one prompt per loop
loop-ledgers/                                ledger schema, and in-repo history
docs/                                        setup, design notes, probes
```

## Not included yet

The loops that run on top of this in the repository it came from (dependency
triage, test-gap filling, a weekly retro that reads the ledgers) depend on
skills that are specific to that repository. Generic versions are planned.
The runtime already supports them.

## Contributing

Issues and pull requests are welcome, especially reports from a first setup:
which step was unclear, which host the egress list was missing, which command
your loop needed. Run `for t in scripts/lib/*.test.sh; do bash "$t"; done`
before opening a pull request.

For a security problem, see [`SECURITY.md`](SECURITY.md).

## License

MIT. See [`LICENSE`](LICENSE).
