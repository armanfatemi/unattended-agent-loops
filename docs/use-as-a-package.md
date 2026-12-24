# Use it as a package

Call the runtime from your own repository without copying it. Your repository
holds a caller workflow and a prompt file. The scripts, the hook, the policy
and the workflow itself come from the commit you pin.

Copying everything (`setup.md`, step 1) still works and gives you more: the
CI checks on the loop workflows and the pull-request path guard. "What the
package does not bring" below lists the difference.

## What you add

Two files. `scripts/new-loop.sh <name> --remote <sha>` from a clone of this
repository writes both ([`doctor.md`](doctor.md)). By hand, first the caller, `.github/workflows/loop-housekeeping.yml`:

```yaml
name: Loop — housekeeping

on:
  # Manual only until a few runs have been green. Then add a schedule.
  workflow_dispatch:

permissions:
  contents: read

jobs:
  housekeeping:
    # Replace the placeholder with a full 40-hex commit SHA, never a branch or a tag.
    uses: armanfatemi/unattended-agent-loops/.github/workflows/agent-loop.yml@0000000000000000000000000000000000000000
    # Read-only. The loop's writes go through the GitHub App token.
    permissions:
      contents: read
      pull-requests: read
    with:
      loop_name: housekeeping
      prompt_path: .claude/loop-prompts/housekeeping.md
      timeout_minutes: 30
      # Your build and test commands, if the loop runs them:
      # extra_allowed_tools: "Bash(npm ci:*),Bash(npm test:*)"
      # Hosts those commands need, beyond the built-in list:
      # extra_allowed_endpoints: "pypi.org:443 files.pythonhosted.org:443"
    secrets:
      ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}
      UNATTENDED_AGENT_APP_ID: ${{ secrets.UNATTENDED_AGENT_APP_ID }}
      UNATTENDED_AGENT_PRIVATE_KEY: ${{ secrets.UNATTENDED_AGENT_PRIVATE_KEY }}
```

Then the prompt, `.claude/loop-prompts/housekeeping.md`. Start from
[`smoke.md`](../.claude/loop-prompts/smoke.md) and read
[`writing-a-loop.md`](writing-a-loop.md).

To find the SHA to pin:

```bash
gh api repos/armanfatemi/unattended-agent-loops/commits/main --jq .sha
```

Pin the SHA because the workflow receives your model key and your App's
private key. A branch or a tag can be moved to other code; a commit cannot.
Read the diff between the two commits before you change the pin.

Do not write `secrets: inherit`, do not add an `environment:` key, and do not
grant a write scope. In your repository nothing checks this until you add the
[guardrails action](guardrails-action.md).

## What you still configure per repository

The package brings no accounts and no settings. Each repository needs, from
[`setup.md`](setup.md):

- the GitHub App, installed on that repository, with Workflows at "No access"
  (step 2);
- the three secrets, the optional `UNATTENDED_PR_CAP` variable, and the
  labels `unattended` plus one per loop (step 3);
- the branch ruleset on the default branch, without the App on its bypass
  list (step 5). This is the only thing that stops the App merging. For the
  required checks, name the guardrails action's job and your own;
- the push ruleset on protected paths, where your plan has it (step 5);
- a look at the harden-runner notice in the first run's summary (step 7). On
  a private repository without a StepSecurity plan, the egress block enforces
  nothing.

## Optional files the runtime picks up

| File in your repository                        | Without it                                                                       |
| ---------------------------------------------- | -------------------------------------------------------------------------------- |
| `.github/actions/setup-environment/action.yml` | The runtime installs Node.js 24 and nothing else. Add it to install your own.    |
| `.claude/rules/agent-autonomy.md`              | The agent is told to read the runtime's copy of the policy.                      |
| `loop-ledgers/README.md`                       | The agent is told to read the runtime's copy of the ledger schema.               |

The agent runs the helper scripts from `/opt/unattended-agent-guard/scripts/lib/`,
a read-only copy outside your checkout, and is told so in its system prompt. A
prompt that says `scripts/lib/loop-ledger-append.sh` works unchanged. The
protected-path list in that copy is the default one, so
`unattended-path-guard.sh match` does not know paths you protect yourself. The two
scratch files those scripts read are kept out of commits for you.

## Extra egress hosts

`extra_allowed_endpoints` adds exact `host:port` entries to the egress list
for one loop. A wildcard, an IP address or a URL fails the run before the
agent job starts. There is no input that switches the block to audit, so
`setup.md`'s burn-in needs a copy of the workflow. Without one, add the hosts
your build is known to need, run the loop by hand, and read the harden-runner
summary for what was blocked.

Each host you add is a place an agent that has been steered can send data.
Add package registries. Do not add a host that accepts uploads from anyone.

## What to know about your own `.claude/` and `scripts/lib/`

- Your committed `.claude/settings.json` is loaded, as it is in a person's
  session, so its hooks run in the loop too. Its permission mode does not
  apply; the runtime sets the default one. An `allow` rule in it did not widen
  the loop when probed at the pinned CLI version, but that is one version's
  behaviour: keep broad `allow` rules in `.claude/settings.local.json`, which
  is not loaded.
- If your repository has a `scripts/lib/` directory of its own, the agent may
  run the scripts in it and may not edit them. The runtime protects that path
  under every caller. A setup step that leaves uncommitted files in it, or a
  symlink committed there, fails the run's tamper check.

## What the package does not bring

- **The CI checks on your loop workflows.** Calling the runtime does not
  check the caller for `secrets: inherit`, an `environment:` key, a write
  scope or an unpinned action. Add the
  [guardrails action](guardrails-action.md) to your repository and make its
  job a required check.
- **The pull-request path guard.** `unattended-path-guard.yml` and its script
  are not part of the reusable workflow. Copy both if you cannot have a push
  ruleset; without either, only the reviewer stops an App pull request that
  edits your prompts, agent settings or Dockerfiles.
- **A Marketplace listing.** GitHub Marketplace lists actions, not reusable
  workflows. The `uses:` line above is the whole installation.
- **GitHub Enterprise Server.** The runtime finds its own commit through
  `job.workflow_repository` and `job.workflow_sha`, which GitHub Enterprise
  Server does not provide. The run stops in the `preflight` job there, for a
  copied runtime too.
- **A private copy of the runtime.** The run fetches the runtime with your
  job's default token, which can read public repositories and your own. A
  private fork called from a different repository fails at the checkout.
