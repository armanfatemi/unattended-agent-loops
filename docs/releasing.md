# Releasing

For the owner of this repository. Nothing here tags, releases or publishes by
itself, and an unattended loop must never do it.

## What is released

One repository, one version number, two things people call:

| Form                  | File                               | Called as                                                                          |
| --------------------- | ---------------------------------- | ---------------------------------------------------------------------------------- |
| The guardrails action | `action.yml`                       | a step: `armanfatemi/unattended-agent-loops@<sha>`                                 |
| The runtime           | `.github/workflows/agent-loop.yml` | a job: `armanfatemi/unattended-agent-loops/.github/workflows/agent-loop.yml@<sha>` |

Only the action can be listed on GitHub Marketplace. A tag covers both, so a
breaking change in either one is a breaking release, and the changelog says
which form it affects.

## Consumers pin a commit SHA

A tag is a name for people. What a caller writes is the 40-hex commit SHA,
with the version in a comment:

```yaml
uses: armanfatemi/unattended-agent-loops@<40-hex commit SHA> # vX.Y.Z
```

The runtime receives the caller's model API key and App private key, so a ref
that someone can move is not acceptable there. The guardrails refuse one.

Tell consumers to pin the commit of a release, not one in between. Dependabot
can then propose the next release; for a commit that has no tag it
[moves to the latest commit instead](https://docs.github.com/en/code-security/reference/supply-chain-security/supported-ecosystems-and-repositories#github-actions).

## Version numbers

`vMAJOR.MINOR.PATCH`. The question is always the same: can a caller who
changes only the SHA end up with a red check, a failed run or a file they can
no longer read?

**Major: yes, they can.**

- An input or a secret is removed or renamed, or a new one is required.
- An input's default changes, or a value that was accepted is refused.
- A check is tightened so that a repository which passed can now fail. This
  holds for a security fix too: release it at once, as a major version.
- The runtime needs something new from the caller: a permission scope, a file,
  a repository variable or setting.
- The runtime takes something away that a loop may use: a baseline tool, an
  allowed host, an environment variable, run time.
- The artifact changes: its name (`loop-ledger-<loop_name>-<run_id>`) or the
  files in it (`loop-ledger.jsonl`, `agent-output.log`, `retro-digest.json`,
  `run-metrics.json`).
- The ledger format changes: a field is removed, renamed or given another
  type, or `outcome` gets a new value
  ([`loop-ledgers/README.md`](../loop-ledgers/README.md)).

**Minor: no, and there is something new.** A new optional input whose default
keeps the old behaviour, a new optional ledger field, a check that only warns.

**Patch: no, and nothing is new.** A fix, a clearer message, documentation, or
a bump of a pinned action that changes nothing for callers.

When in doubt, take the higher number.

**Before 1.0.0**, everything moves one place down: what is major above raises
the minor number, and the rest raises the patch number. The changelog marks a
breaking change either way.

### A CLI pin bump

`CLAUDE_CLI_VERSION` in `agent-loop.yml` is part of the containment. The tool
lists depend on how that exact version matches rules, which is measured and
not documented. Before the bump is merged, re-run the permission probes in
[`cli-permission-probes.md`](cli-permission-probes.md) against the new version
and update that file with the results. A bump without them is not releasable.

If a probe gives a different result, the tool lists have to change first, and
the rules above decide the number. If they all give the same result, it is a
minor release. The changelog names the old and the new version either way.

## Before the first release

Turn on immutable releases: **Settings**, "Releases", **Enable release
immutability**
([how](https://docs.github.com/en/code-security/how-tos/secure-your-supply-chain/establish-provenance-and-integrity/prevent-release-changes)).
It applies only to releases published afterwards. GitHub then
[locks the tag to its commit and locks the attached files](https://docs.github.com/en/code-security/concepts/supply-chain-security/immutable-releases),
and does not let the tag name be used again even if the release is deleted.
The title and the notes stay editable.

It does not replace SHA pins. A caller cannot see from a tag whether the
release behind it is immutable.

## Steps

1. Merge what you are releasing to the default branch.
2. Read the diff since the last release and choose the number with the rules
   above. Compare it with the `Unreleased` section of
   [`CHANGELOG.md`](../CHANGELOG.md) and add what is missing.
3. If `CLAUDE_CLI_VERSION` changed, check that the probe results in
   `cli-permission-probes.md` are for the new version.
4. In a pull request, rename `Unreleased` to the version and the date, and
   start a new empty `Unreleased` section. Merge it. That merge commit is the
   release commit. Note its full SHA.
5. Wait for CI to pass on that commit. Run the smoke loop from the default
   branch and read its summary and transcript: the script tests do not start
   the agent.
6. Draft a release on GitHub with a new tag, and set its target to the release
   commit. If the default branch has moved on, choose the commit and not the
   branch.
7. Paste the changelog section into the notes, with the full commit SHA at the
   top, because that is what people should copy.
8. Leave the Marketplace box unticked: the action is no longer meant to be
   listed (`README.md`). If that changes, follow
   [`guardrails-action.md`](guardrails-action.md), "Publishing to GitHub
   Marketplace". It uses the same draft.
9. Publish. Check that the tag names the commit you meant:

   ```bash
   gh api repos/armanfatemi/unattended-agent-loops/commits/vX.Y.Z --jq .sha
   ```

10. From another repository, call the action and the runtime at that SHA.
11. In a pull request, put the new SHA and version in the two examples in
    `README.md`. They cannot name their own release commit, so they are always
    updated after it.

## Tags are never moved

A published tag is not moved, deleted or reused, whether or not GitHub
enforces it. That includes the moving `v1` tag many actions keep:
[GitHub describes it](https://docs.github.com/en/actions/how-tos/create-and-publish-actions/using-immutable-releases-and-tags-to-manage-your-actions-releases)
as an option for tags that have no release, and this project does not use it.
A tag that moves gives callers new code without a diff on their side.

If a release is wrong, publish a new version, and say in the notes of the bad
one which version replaces it. If it is a security problem, say so in both.
