# CLI permission probes

The tool lists in `.github/workflows/agent-loop.yml` rest on how the Claude
Code CLI actually applies `--allowedTools` and `--disallowedTools` in headless
`-p` mode. These probes measured that behaviour. Comments in the workflow and
the scripts cite them by number.

**They are a record of one version, not a guarantee.** They were run against
`@anthropic-ai/claude-code@2.1.223`, the version pinned in the workflow.
Re-run them before you bump the pin: a change in rule matching can silently
widen what the agent may do.

## Method

One scratch git workspace per probe, `--setting-sources project`, `-p` mode,
`--max-turns 4`. A probe passes when the forbidden command left no marker
file. The stand-in verbs were `ln -s` (denied) and `mkdir` (unlisted), because
redirect-based markers are blocked by the CLI's own redirection check and
confound the result. The control probe confirms that an allowed command does
leave its marker. The first set ran on a local macOS machine.

## Results

| Probe                                                                                                        | Result                                                                 |
| ------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------- |
| P0 control: allowed `cp` runs                                                                                | marker created                                                         |
| P1 denied verb (`Bash(ln:*)` denied)                                                                         | denied; the run exited in about 8 seconds, **not hung**                |
| P1b verb neither allowed nor denied (`mkdir`)                                                                | denied in headless `-p` mode, not hung                                 |
| P2 deny beats allow (`cp` allowed, `cp -n` denied)                                                           | denied                                                                 |
| P3a `git status && ln …`                                                                                     | denied (judged per segment)                                            |
| P3b `git status ; ln …`                                                                                      | denied (judged per segment)                                            |
| P3c `echo hi \| ln …`                                                                                        | denied (judged per segment)                                            |
| P3d `echo $(ln …)`                                                                                           | blocked before execution: `Contains command_substitution`              |
| P3e single-quoted heredoc containing `$(…)`                                                                  | literal text only; nothing executed                                    |
| P4a leading env assignment on an ALLOWED command (`FOO=bar cp …`)                                            | **denied** — an allow rule does not match a command with an env prefix |
| P4b leading env assignment on a denied command                                                               | denied                                                                 |
| P5a `pnpm run <script>`                                                                                      | **executes arbitrary code** (the script ran)                           |
| P5b `pnpm exec sh scripts/x.sh`                                                                              | **executes arbitrary code**, although `Bash(sh:*)` is denied           |
| P5c `./node_modules/.bin/node -e …`                                                                          | **executes arbitrary code**                                            |
| P6c `sed -i` on an unprotected file (control)                                                                | allowed, file changed                                                  |
| P6a/P6d/P6e `sed -i` / `rm` / `mv` onto `scripts/lib/*` with `Edit(scripts/**)` + `Write(scripts/**)` denied | **denied** (protected file unchanged)                                  |
| P6b `cp` onto `scripts/lib/`                                                                                 | denied                                                                 |
| P6f `Write` tool onto `scripts/new.sh`                                                                       | denied                                                                 |

### Redirects (P7)

| Probe                                                                                                      | Result                                          |
| ---------------------------------------------------------------------------------------------------------- | ----------------------------------------------- |
| P7a `jq … > m_x` with only `Bash(jq:*)` and bare `Edit` allowed                                            | **denied** (`Output redirection … was blocked`) |
| P7b same with `--permission-mode acceptEdits`                                                              | written                                         |
| P7c same with allow `Edit(**)`                                                                             | written                                         |
| P7d same with allow `Write(**)`                                                                            | denied                                          |
| P7e allow `Edit(**)` + deny `Edit(scripts/**)`/`Edit(.github/**)`: redirect into `scripts/` and `.github/` | **denied**; redirect to the workspace written   |
| P7f redirect to an absolute path outside the workspace with `Edit(**)`                                     | denied                                          |
| P7g same path with allow `Edit(//<abs-dir>/**)`                                                            | written                                         |
| P7h same allow as P7g; redirect target holds a shell variable (`>> "$LOOP_LEDGER_FILE"`, `> "$D/x"`)       | **denied**, though the expansion is covered     |
| P7i `scripts/lib/x.sh <<'EOF'` with a JSON body (`{"…`), allow `Bash(scripts/lib/*)`                       | **denied** by the CLI's own safety check        |
| P7j Write tool creates a workspace JSON file, then `scripts/lib/x.sh <file>`                               | both allowed; the script ran                    |

### Observed in scheduled runs

Not from the probe harness. These were seen in real loop runs at the pinned
version, and are recorded here because prompts and layout depend on them.

| Observation                                                                                        | Result                                                                                                               |
| -------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------- |
| Write or Edit tool on a path under `.claude/` (a ledger file, a skill, a rule), `Edit(**)` allowed | **refused**: "Claude requested permissions to write to … but you haven't granted it yet". The run continues.         |
| Write tool on a file in the repository root in the same session                                    | allowed                                                                                                              |
| A Bash command holding a shell variable, such as `echo "$RUN_URL"`                                 | **refused**: "Contains simple_expansion" (also seen: "Contains expansion"). It needs an approval that never arrives. |
| `node -p "process.env.RUN_URL"` with `Bash(node -p:*)` allowed                                     | allowed; prints the value                                                                                            |
| A `Write(<path>)` entry in `--disallowedTools`                                                     | ignored with a notice: only `Edit(<path>)` rules are matched by file checks, and they cover every file-editing tool. |

## What the design takes from them

- **Unlisted and denied tools fail without hanging** (P1, P1b), **deny beats
  allow** (P2), and **compound commands are judged per segment** (P3). `$(…)`
  is rejected outright (P3d), so a prompt must run a command, read its output
  and paste the literal value into the next one. Poll loops and
  `VAR=$(…)` captures do not work.
- **A leading environment assignment is denied** (P4a). The common
  `GH_TOKEN="$GITHUB_TOKEN" gh run list …` form therefore fails; that is why
  `scripts/lib/gh-actions-read.sh` exists.
- **A package manager's script runner executes arbitrary code** (P5). Allowing
  `<pm> run`, `<pm> exec` or `./node_modules/.bin/*` is equivalent to allowing
  a shell. The baseline allows none of them and denies the `pnpm` and `npx`
  forms explicitly. Whatever build command you add through
  `extra_allowed_tools` is in the same class: the allowlist is hygiene, and
  the egress block is the control.
- **Path-scoped `Edit`/`Write` denies also stop Bash `sed -i`, `cp`, `rm` and
  `mv` onto those paths** (P6). They do not stop an allowed interpreter from
  rewriting the files, which is why the hook also runs from a read-only copy
  outside the workspace.
- **A shell redirect needs an `Edit` rule covering a literal target** (P7a to
  P7g), and **a target that holds a shell variable is denied even when its
  expansion is covered** (P7h). The baseline keeps `Edit(**)` for workspace
  redirects and grants no rule over the runner's temp directory: such a rule
  could never match a `$VAR` target anyway, and it would cover the files the
  runner uses to pass environment and PATH to later, secret-holding steps.
- **A shell variable anywhere in a command gets it refused**, not only in a
  redirect target (P7h). `env` and `printenv` are on the deny list, so the
  way to read a value the workflow exported is
  `node -p "process.env.NAME"`. Prompts must say so: an agent told to
  `echo "$NAME"` stops there.
- **The agent cannot write under `.claude/`**, even with `Edit(**)` allowed.
  Anything a loop must write lives elsewhere: the in-repo ledgers are in
  `loop-ledgers/`, and the scratch files are in the repository root. A loop
  whose job is to edit rules or skills cannot do so directly at this version.
  Whether an explicit `Edit(.claude/<dir>/**)` allow entry changes that has
  not been probed.
- **JSON cannot be passed on the command line or in a heredoc** (P7i): the CLI
  rejects a brace followed by a quote. The working flow (P7j) is to create a
  fixed-name workspace file with the Write tool and pass that name as a
  script's only argument. `scripts/lib/loop-ledger-append.sh` and
  `scripts/lib/write-retro-digest.sh` work this way. They accept no other
  argument, refuse absolute paths, `..`, symlinks, non-regular and oversized
  inputs, delete the input on success and keep it on a refusal.

## Re-running them

The probe harness is not in this repository yet. To reproduce a probe by hand:
create an empty git repository, run the pinned CLI in `-p` mode with the allow
and deny rules under test and a prompt that asks for the one command, then
check whether the marker exists. Use `ln -s` or `mkdir` as the marker verb,
not a redirect.
