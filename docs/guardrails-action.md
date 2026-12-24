# The guardrails action

The checks that `ci.yml` runs on this repository's loop workflows, as an
action that any repository can call. Use it where you run unattended agent
loops, with a copy of the runtime or by calling a remote one.

⚠️ **It does not find other agent workflows.** The agent rules read only the
files listed under "What it checks". One that runs an agent under another name
passes, whatever it is allowed to do, so do not read a green check as "our
agents are safe". For workflows in general, use
[zizmor](https://docs.zizmor.sh/).

**It protects nothing unless it is a required check.** A failed check that is
not required does not stop a merge. After the first run, add the job to
_Require status checks to pass_ in the ruleset on your default branch
([`setup.md`](setup.md), "Protect the default branch").

## Usage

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
      - uses: armanfatemi/unattended-agent-loops@<40-hex commit SHA>
```

Replace the placeholder with the full SHA of a commit you have read. The pin
check refuses a tag or a branch, this action's own included.

Three things about that file:

- **Do not add a `paths:` filter.** A required check whose workflow is
  filtered out never reports, and the pull request cannot merge.
- **Do not name it `loop-*.yml`.** Files with that name are checked as loop
  workflows.
- **It needs no secret and no write scope.** The action reads the checkout,
  makes no network call and does not use the token.

The action needs `bash` and the usual text tools, so any GitHub-hosted Linux
or macOS runner will do.

## Inputs

All are optional.

| Input                  | Default             | Meaning                                                                                                                                                                                               |
| ---------------------- | ------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `workflows-path`       | `.github/workflows` | Directory that holds the workflow files. A directory that does not exist fails the check.                                                                                                             |
| `forbidden-names-path` | empty               | File listing secret names, one per line, `#` for comments. Empty means `.github/unattended-forbidden-names`; if that file is missing or lists nothing, you get a warning. A file named here must exist. |
| `check-pins`           | `true`              | Whether to run the pin check. Any value other than `true` or `false` fails the check.                                                                                                                 |

Paths are relative to the repository root.

## What it checks

**Loop guardrails** ([`design-notes.md`](design-notes.md), L8). Checked files
are `agent-loop.yml`, every workflow named `loop-*.yml`, and any other
workflow with a `uses:` line that names `agent-loop.yml`, here or in another
repository. Each one fails if it:

1. declares an `environment:` key;
2. uses `secrets: inherit`;
3. contains a name from the forbidden-names file, comments included;
4. grants a write scope to the default token, or is a caller with no
   `permissions` key;
5. calls a runtime in another repository by anything but a 40-hex commit SHA.

A repository with none of these files passes, and the log says there was
nothing to check.

**Agent containment** (C5). Runs only when the workflows directory holds an
`agent-loop.yml`, which is taken to be a copy of the runtime. It must pass an
explicit tool allowlist, carry no permission-bypass or permission-mode flag,
and block egress. `audit` mode is accepted while the date in
`.github/unattended-egress-burn-in-until` has not passed. If you call a remote
runtime, name your caller `loop-<name>.yml`: a caller named `agent-loop.yml`
fails here.

**Pins.** In every workflow, not only the loops, and every file under
`.github/actions`: each action or reusable workflow at a 40-hex commit SHA,
each container image at an `@sha256:` digest. Set `check-pins: false` if
another tool already does this. Rule 5 above still applies.

## What it misses

The checks match text line by line. They do not parse YAML and they do not
evaluate expressions. They catch a mistake or a careless edit, not an author
who is trying to get past them. [`design-notes.md`](design-notes.md), C5,
lists the known misses of the first two groups. The ones to know about here:

- a value on a different line from its key: `secrets:` with `inherit` on the
  next line, or `uses: >-` with the runtime's name below it;
- a secret name built by an expression;
- a renamed copy of the runtime, or one named `agent-loop.yaml`. Its callers
  are found only if they are named `loop-*.yml` or name `agent-loop.yaml`;
- what a remote runtime contains. A SHA says that it cannot change, not that
  it is safe. Read the commit you pin;
- a second image on a line where the first one has a digest;
- a root `action.yml` of your own, which the pin check does not read;
- a pull request that edits the workflow calling this action, since a pull
  request runs its own copy of that file. Review every change under
  `.github/`.

The pin check also refuses some lines that are safe, because it cannot tell:

- a bare `container:` key with the image on the next line. Write
  `container: { image: name@sha256:… }`;
- a `docker://` action, even one with a digest;
- `image: Dockerfile` in a local Docker action;
- a `docker://` reference in a comment.

## Publishing to GitHub Marketplace

**Not at present.** A listing would suggest a general check for agent workflows,
which this is not. The steps are kept in case that changes; the last paragraph
says how to take a listing down.

For the owner of this repository. Nothing in the repository publishes,
tags or releases by itself. The steps follow
[GitHub's documentation](https://docs.github.com/en/actions/how-tos/create-and-publish-actions/publish-in-github-marketplace)
as it was when this was written.

GitHub lists an action only from a public repository with one `action.yml` or
`action.yaml` at the root. The `action.yml` files in sub-folders are allowed and
are not listed. The `name` must not match another Marketplace action, a
Marketplace category, or a GitHub user or organization that is not yours. The
reusable workflow `agent-loop.yml` cannot be listed.

1. Merge the action to the default branch and wait for CI to pass there.
2. Check that the name is still free: open
   `https://github.com/marketplace/actions/unattended-agent-loop-guardrails`.
   A 404 means that no listing uses it.
3. Turn on two-factor authentication for your account if it is off. GitHub
   requires it to publish.
4. Open `action.yml` on GitHub and click **Draft a release** in the banner.
5. Select **Publish this Action to the GitHub Marketplace**. The first time,
   the checkbox is disabled until you follow the link and accept the GitHub
   Marketplace Developer Agreement.
6. Fix anything GitHub reports about the metadata until it says that
   everything looks good. Pick a primary category.
7. Enter a new version tag, such as `v1.0.0`, and a title. In the notes, give
   the full commit SHA next to the tag, because that is what users should
   pin.
8. Click **Publish release**. The listing is live at once; GitHub does not
   review it.
9. Call the action by that SHA from another repository, once on clean
   workflows and once on a pull request that adds `secrets: inherit` to a
   loop, and check that the second one fails.

Do not move a tag after publishing it. To take the listing down, edit each
published release, clear the Marketplace checkbox and update the release.
