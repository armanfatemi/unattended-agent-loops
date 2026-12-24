# Changelog

Notable changes to this repository, for people who call the guardrails action
or the runtime at a commit SHA and need to know what changes between two of
them. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
[`docs/releasing.md`](docs/releasing.md) says what counts as a breaking
change.

## [Unreleased]

Nothing has been released yet.

### Added

- The root `action.yml`, "Unattended Agent Loop Guardrails", which runs this
  repository's loop, containment and pin checks in another repository. Inputs:
  `workflows-path`, `forbidden-names-path` and `check-pins`
  ([`docs/guardrails-action.md`](docs/guardrails-action.md)).
- Three starter loops, `dependency-triage`, `test-gaps` and `docs-drift`, with
  a manual trigger only. None of them has been run yet
  ([`docs/loops.md`](docs/loops.md)). `docs/test-gaps.md` is the list the
  `test-gaps` loop works from, and ships empty.
- `scripts/doctor.sh`, which checks a repository's setup with read-only calls,
  and `scripts/new-loop.sh`, which writes the workflow and the prompt of a new
  loop ([`docs/doctor.md`](docs/doctor.md)).
- Weekly Dependabot version updates for the pinned actions. They start when
  `.github/dependabot.yml` reaches the default branch.
- This changelog and [`docs/releasing.md`](docs/releasing.md).

### Changed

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
