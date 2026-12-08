# Agent Autonomy Rules

Governs **unattended** agent runs — scheduled loops, cron workflows, and any
Claude session that executes without a human watching and merging in real time.
It does NOT constrain interactive (human-attended) sessions. This file gates on
**execution context** (unattended vs. interactive), not on file paths, so it
has no `paths:` frontmatter and always loads.

The runtime that operationalises this file is
`.github/workflows/agent-loop.yml`; the reasoning behind each control is in
`docs/design-notes.md`. Edit the examples below to fit your repository. Keep
the structure.

## The line: restorative vs. generative

An unattended agent may **initiate** only _restorative_ work — work that
restores reality to intent someone already expressed. It may **propose**
_generative_ work but never implement it unattended.

The test is the task's **origin**, not its size. A 3-line schema change is
generative; a 400-line lockfile regeneration is restorative.

**Restorative (an unattended agent MAY do this, PR-only):**

- Apply a dependency update or security bump that a bot already opened.
- Quarantine a flaky test that is failing on green code.
- Reconcile a document that has drifted from the code it describes.
- Fix a bug that has a filed report or a failing CI run.
- Add a test that a person put on a list of known gaps.
- Patch a dependency named in a CVE or advisory.

**Generative (an unattended agent may only PROPOSE — an issue or a draft
proposal):**

- A new API field, endpoint, type or mutation.
- A new automation, loop or workflow.
- A schema or data-model change.
- Adopting a new dependency (not bumping an existing one).
- A product-direction, pricing or UX change.

When an unattended run notices generative work, it records the idea as an
issue or a proposal draft and stops. **Proposal → implementation always
requires explicit human approval.**

## Every restorative PR must cite the intent it restores

An unattended PR body MUST link the standing intent it restores: an issue, a
CVE or advisory, a failing CI run, a reported bug, or the output of a staleness
checker. "Restorative" is a claim the reviewer can check, not a vibe. Each
loop's prompt says, in its own terms, what it cites. Nothing in CI verifies
that the citation is present: this is enforced by human review.

## PR-only output under a restricted machine identity

- Unattended runs execute under a **dedicated machine identity**, a GitHub App
  — never a person's credentials, and never the default `GITHUB_TOKEN` with
  write access.
- The App holds only `contents: write` and `pull_requests: write` on this
  repository, with the **"Workflows" permission left at no access** and no
  Actions write — so it cannot create or update a file under
  `.github/workflows/**` and cannot call the workflow-dispatch API. (Contents
  write does allow a `repository_dispatch` event, so no privileged job may
  sit behind that trigger.)
- It **cannot push to the default branch and cannot merge PRs** (a merge is a
  push to the default branch). That is enforced by the branch ruleset, whose
  bypass list does not include the App, and by nothing else: the App's own
  permissions would allow a merge.
- The job's default `GITHUB_TOKEN` is read-only for every loop. It is in the
  agent's environment, so a write scope on it is a write scope for the agent.
- Every unattended PR carries the `unattended` label plus the name of the loop
  that opened it.

## The CI trust boundary is the real deploy perimeter

"Cannot push to the default branch" is necessary but NOT sufficient. If
production deploys from the default branch using a standing credential, then
any workflow that can read that credential is inside the deploy perimeter.
Close it three ways:

1. **Deploy credentials live in an Environment restricted to the default
   branch**, declared on the job that reads them. A workflow triggered from any
   other ref is refused access.
2. **No `secrets: inherit` in unattended or PR-triggered workflows.** Each
   declares an explicit, minimal `secrets:` block: the App id and private key,
   and the model API key. The App issues no long-lived token; the workflow
   mints a short-lived installation token at runtime.
3. **No workflow write for the App** (above), so it cannot introduce a
   privileged workflow at all.

⚠️ Scheduled runs execute on the default branch, so a branch-restricted
Environment does **not** exclude them. For unattended workflows the fence is
the CI check that forbids the `environment:` key in any loop workflow
(`.github/workflows/ci.yml`, "Loop guardrails").

## No production write credentials for unattended runs

An unattended run may hold ONLY read-only production credentials, and only
when a loop needs them. It must **never** be granted a deploy token, a cloud
identity bound to a write-capable role, or application service secrets. List
those secret names in `.github/unattended-forbidden-names`.

## Rules-editing loops are contained structurally

A loop that proposes edits to the files that govern agents (rules, skills) is
a special case, because its failure mode — slow guardrail erosion ratified by
a tired reviewer, or an edited instruction that executes later in a more
privileged session — is invisible in any single diff. If you add one:

- **Writable:** only `.claude/rules/**` and `.claude/skills/**`, **except this
  file**, which needs a distinct, explicit human sign-off in the PR.
- **Never touch:** `.claude/settings.json`, `.claude/agents/**`,
  `.claude/commands/**`, `.claude/loop-prompts/**`, `.github/**`, `CLAUDE.md`,
  or repository settings.
- **Size cap:** a hard limit on changed lines, enforced as a CI check.
- The reviewer asks "does this diff weaken a constraint on agents?" and
  rejects it absent a separate justification.

At the CLI version this repository pins, a headless agent cannot write under
`.claude/` at all (`docs/cli-permission-probes.md`), so such a loop can only
propose its edit as text, in the pull request body or in a file elsewhere,
for a person to apply. Treat that as the safer default, not as an obstacle to
remove.

## Backpressure — batch the reviewer, don't firehose

Before doing any work, a loop checks the count of open `unattended`-labelled
PRs (drafts included). At or above the cap (repository variable
`UNATTENDED_PR_CAP`, default 5) it skips its run and records
`skipped_backpressure` in its ledger. The count-then-open check is best-effort
across concurrent loops; the hard guarantee is the shared
`concurrency: unattended-agent-loops` group, which lets one agent run at a
time.

The point: unattended output accumulates into one reviewable batch, not an
unbounded stream.
