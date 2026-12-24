# Changelog

Notable changes to this repository, for people who call the guardrails action
or the runtime at a commit SHA and need to know what changes between two of
them. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
[`docs/releasing.md`](docs/releasing.md) says what counts as a breaking
change.

## [Unreleased]

### Added

- The README shows how to use the guardrails action, with the commit to pin.

### Changed

- The README presents this repository as a reference design and points to
  GitHub Agentic Workflows for most uses. No new features are planned.
- The README and `docs/guardrails-action.md` warn that the action does not find
  agent workflows outside its naming rule. It is no longer meant to be listed on
  GitHub Marketplace.

## [0.1.0] - 2026-12-24

The first release. "Changed" is for people who copied or pinned an earlier
commit.

### Added

- The root `action.yml`, "Unattended Agent Loop Guardrails", which runs this
  repository's loop, containment and pin checks in another repository. Inputs:
  `workflows-path`, `forbidden-names-path` and `check-pins`
  ([`docs/guardrails-action.md`](docs/guardrails-action.md)).
- Three starter loops, `dependency-triage`, `test-gaps` and `docs-drift`, with
  a manual trigger only. Each has opened one pull request in a test repository
  ([`docs/loops.md`](docs/loops.md)). `docs-drift` checks at most three
  documents per run and has a spend cap of 3 US dollars. `docs/test-gaps.md`
  is the list the `test-gaps` loop works from, and ships empty.
- `scripts/doctor.sh`, which checks a repository's setup with read-only calls,
  and `scripts/new-loop.sh`, which writes the workflow and the prompt of a new
  loop ([`docs/doctor.md`](docs/doctor.md)).
- Runtime: the `max_budget_usd` input, a spend cap per run passed to the CLI as
  `--max-budget-usd`. **The default is 10 US dollars**, where a run used to be
  bounded only by its timeout, so a loop that spends more now fails with
  `aborted` in its ledger. Range 0.01 to 100. A run can end above the cap by the
  cost of its last response
  ([`docs/design-notes.md`](docs/design-notes.md), L9).
- Runtime: `run-metrics.json` in the run artifact, with the estimated cost, the
  turns, the duration, the stop reason and the denied tool calls
  ([`loop-ledgers/README.md`](loop-ledgers/README.md#run-metrics)). The job
  summary shows the cost, the turns, the number of denied calls and the stop
  reason.
- `agent-loop.yml` can be called from another repository at a commit SHA, with
  no copied files ([`docs/use-as-a-package.md`](docs/use-as-a-package.md)). The
  `extra_allowed_endpoints` input adds exact hosts to the egress list.
- `scripts/loop-report.sh` and the `loops-report.yml` workflow, which show what
  the loops did across runs ([`docs/loop-report.md`](docs/loop-report.md)).
- Weekly Dependabot version updates for the pinned actions. They start when
  `.github/dependabot.yml` reaches the default branch.
- This changelog and [`docs/releasing.md`](docs/releasing.md).

### Changed

- Runtime: `agent-output.log` now holds the whole session, with every tool call
  and its result, and not only the agent's closing message. It is scrubbed as
  before. The closing message is printed in the step "Write the transcript and
  the run metrics".
- **Stricter:** a run fails when `UNATTENDED_PR_CAP` is not a whole number, or
  when the open pull requests cannot be counted. Both used to let the run start
  as if the queue were under the cap. A cap over 100 now works; it could never
  be reached before.
- A run that times out or is cancelled is recorded as `aborted`. It could be
  recorded as `noop` before.
- The runtime sets the default permission mode itself, so a mode in the calling
  repository's `.claude/settings.json` no longer applies to a loop.
- The runtime keeps `.loop-pr-body.md` out of a consumer's commits.
- The loop guardrails and the pin check moved out of `ci.yml` into
  `scripts/lib/loop-guardrails.sh` and `scripts/lib/check-pins.sh`, each with
  a test.
- **Stricter:** the loop guardrails fail a workflow that calls an
  `agent-loop.yml` in another repository by anything but a 40-hex commit SHA.
- **Stricter:** a workflow named `agent-loop.yml` that itself calls a runtime
  must declare a `permissions` key, like any other caller.
- **Stricter:** the pin check also reads `uses`, `image` and `container` keys
  that are quoted, spaced from their colon or inside a `{ ... }` mapping, and
  fails when a path it was given is missing or cannot be read. In this
  repository's CI it covers the root `action.yml` too.
- **Stricter:** the path guard protects a root `action.yml` and `action.yaml`.
  If you copied the guard and have a push ruleset, add both paths to it.
- `.gitignore` lists `.loop-pr-body.md`, the scratch file the starter-loop
  prompts write.

### Known limits

- The spend cap is checked after each model response, so a run can end above
  it. Set a spend limit on the API key's workspace too.
- A run stopped by its timeout has no cost figure, so the loop report's totals
  can be too low.
- On a public repository, run transcripts are public. Known secrets are
  scrubbed from them.
- The runtime does not work on GitHub Enterprise Server.

[Unreleased]: https://github.com/armanfatemi/unattended-agent-loops/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/armanfatemi/unattended-agent-loops/releases/tag/v0.1.0
