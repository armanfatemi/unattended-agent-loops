# The setup doctor and the loop scaffold

Two command-line tools for a person at a terminal. Neither is used by a loop.

- `scripts/doctor.sh` checks a repository's setup and changes nothing.
- `scripts/new-loop.sh` writes the two files a new loop needs.

They need `bash` (3.2 is enough), `jq`, `git` and standard tools. The doctor
also needs `gh`, logged in as you.

## The doctor

```bash
scripts/doctor.sh                       # the repository of the origin remote
scripts/doctor.sh --repo owner/name
scripts/doctor.sh --json
```

Several controls in this runtime do nothing, quietly, when a setting is
missing: a path guard that is not a required check, an unset bot login, a cap
that is not a number. The doctor reads those settings and prints one line
each, with a fix and the step of `setup.md` it belongs to.

| Status    | Meaning                                                                                       |
| --------- | --------------------------------------------------------------------------------------------- |
| `PASS`    | The setting is what `setup.md` asks for.                                                      |
| `WARN`    | It works, but there is something to know or decide.                                           |
| `FAIL`    | A control is missing or wrong.                                                                |
| `UNKNOWN` | The doctor could not find out: no permission, an API error, or an answer it does not know.   |
| `INFO`    | Nothing to check, something to know.                                                          |

**`UNKNOWN` is not a pass.** It does not change the exit code either, so read
the summary line, or `.summary.UNKNOWN` in the JSON.

Exit codes: 0 when nothing failed, 1 when something did, 2 when the doctor
could not run (bad arguments, a missing tool, an unreadable repository).

Run it as a repository admin. With less access, GitHub refuses the lists of
secrets and variables and the workflow permissions, and leaves the bypass list
out of a ruleset. Those lines are then `UNKNOWN`.

### What it checks

| Check                         | `FAIL` when                                                                                                                                                                    |
| ----------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `secret:<name>`               | One of the three secrets from step 3 is neither a repository secret nor shared by the organization.                                                                            |
| `label:<name>`                | `unattended`, `unattended-violation` or the label of a loop does not exist.                                                                                                    |
| `bot-login`                   | Neither `UNATTENDED_AGENT_BOT_LOGIN` nor `DEFAULT_BOT_LOGIN` is set, or the one in force is not of the form `<app-slug>[bot]`.                                                  |
| `ruleset:<rule>`              | No active ruleset on the default branch asks for it. Rulesets are combined, the organization's included.                                                                       |
| `ruleset:bypass:<id>`         | An App is on the bypass list, since it may be the agent's. Anyone else on it is a `WARN`.                                                                                       |
| `token:default`               | A workflow's default token is read-write.                                                                                                                                      |
| `token:approve`               | GitHub Actions can approve pull requests.                                                                                                                                      |
| `prompt:<file>`               | A loop workflow's `prompt_path` does not exist.                                                                                                                                |
| `loop:<file>`, `loops`        | A `loop_name` is not a plain name. Otherwise these lines appear only when a workflow could not be read, or when there is no loop at all.                                        |
| `pr-cap`                      | `UNATTENDED_PR_CAP` is set to something other than a positive whole number. The runtime's comparison then fails and the run goes ahead. Above 100 is a `WARN`: the runtime counts no further. |
| `egress`                      | Never. It is a `WARN` on a private repository, where harden-runner enforces nothing without a StepSecurity plan.                                                                |
| `push-ruleset`                | Never. It is information: a public repository cannot have one.                                                                                                                 |

Workflows, prompts and the path guard are read from the default branch on
GitHub, not from your working tree, because that is the copy a scheduled run
uses. Merge first, then check.

### What it cannot tell you

A clean report means the settings are there. It does not mean the controls
work. The doctor does not know:

- whether a secret's value is right. The API never returns one;
- whether the bot login is your App's. A well-formed wrong login makes the
  guard pass every pull request the App opens. The smoke pull request in
  step 6 is the test;
- what permissions the App has and where it is installed. GitHub shows those
  to the App's owner under its settings. Check that Workflows is "No access";
- whether egress is really blocked in a run. The run summary says so;
- whether a push ruleset exists on a private repository, or covers the right
  paths;
- anything set through classic branch protection. `setup.md` uses rulesets,
  and a rule that exists only in the classic settings is reported as `FAIL`;
- a `loop_name` or `prompt_path` that is an expression or sits on another
  line than its key. Workflows are read as text, and these are `UNKNOWN`.

### Why it is safe to run

Every call to GitHub goes through one function, `api_get`. It takes an
endpoint from a short fixed list, accepts no other flag, and always runs
`gh api --method GET`. `doctor.test.sh` checks that it refuses anything else,
that `gh` runs nowhere else in the script, and that every call made during the
tests was a plain GET. The fixes are printed for you to run. Secrets are
listed by name only.

## The scaffold

```bash
scripts/new-loop.sh weekly-retro
scripts/new-loop.sh weekly-retro --remote <40-character commit SHA>
```

It writes `.github/workflows/loop-weekly-retro.yml` and
`.claude/loop-prompts/weekly-retro.md`, modelled on the smoke loop: manual
trigger only, with the schedule commented out, read-only permissions and an
explicit `secrets:` block. It refuses to overwrite a file, and prints the
steps left to you, the `gh label create` command among them, without running
any.

The name must be lowercase kebab-case. With `--remote` the workflow calls the
runtime in `armanfatemi/unattended-agent-loops` at that commit instead of the
copy in your repository. Only a full commit SHA is accepted, because a tag or
a branch can be moved to other code.

The prompt starts with a TODO, and tells the agent to stop without doing
anything while the TODO is there. `writing-a-loop.md` explains what to put in
its place.
