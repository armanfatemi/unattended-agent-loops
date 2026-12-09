# Security policy

This repository is security tooling: its job is to contain an agent that runs
without supervision. A way around one of its controls is a vulnerability.

## Reporting

Please report privately, through GitHub's "Report a vulnerability" button on
this repository's Security tab. Do not open a public issue for something that
would let an agent escape the containment described in
`docs/design-notes.md`.

Useful reports include:

- a command that passes the tool allowlist or the PreToolUse hook and should
  not;
- a way for the agent to change the relocated hook, the tool lists, or a later
  step's environment;
- a way to get a secret value into an uploaded artifact or the job summary;
- a way for the App identity to change a protected path, push to the default
  branch, or reach a credential it was not given;
- a pull request that the path guard should have failed and did not.

## What is already known

`docs/design-notes.md` lists the residual risks the design accepts, under
"Known residuals" and in the notes themselves. Two of them matter most on a
public repository: text the agent writes to a pull request or a comment is
not scrubbed, and the CI checks match text and can be evaded by an author who
sets out to (notes C2, C3 and C5). A report that one of those residuals is
worse than described is welcome. A report that restates one is not a
vulnerability.

## Scope

The controls here assume GitHub-hosted runners, the pinned CLI version, and
the repository rulesets described in `docs/setup.md`. A repository that
skipped the rulesets is outside what this project can protect.
