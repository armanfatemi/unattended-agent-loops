# The loop report

Every run uploads a ledger, one artifact per run. `scripts/loop-report.sh`
reads them together and answers three questions: what did the loops do, what
did it cost, and why did one go quiet. It uses no model and no agent, and it
changes nothing.

```bash
scripts/loop-report.sh                       # the origin remote, last 7 days
scripts/loop-report.sh --repo owner/name --days 30
scripts/loop-report.sh --json
```

It needs `bash` (3.2 is enough), `gh` logged in as you, `jq`, `git`, `unzip`
and standard tools. Exit code 0 means the report was printed, 2 that it could
not be made. Something smaller that could not be read does not change the exit
code: it is listed under "This report is incomplete".

`.github/workflows/loops-report.yml` runs the same script and writes to the
job summary. Start it by hand, or uncomment its weekly schedule. It has a
read-only token and no secret. It is not an agent loop, which is why its name
does not match `loop-*.yml`. The summary is as readable as the repository's
other workflow runs, so on a public repository it is public.

## What it shows

For each loop:

| Part                                          | Where it comes from                                                                                                               |
| --------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| Runs by outcome                               | The last ledger line that names the run. If none does, the last line: the artifact already says which run it belongs to.          |
| Pull requests and acceptance rate             | The ledger names them, GitHub says what became of them. The rate is merged / (merged + closed); open ones are not counted in it.  |
| Cost and turns                                | `run-metrics.json` in the same artifact, when there is one. The cost is the CLI's own estimate, not a bill.                       |
| Runs without a ledger                         | GitHub's list of runs, compared with the artifacts. Each has a reason.                                                            |
| Missing context, rule friction, surprises     | Every line of the ledger. The newest 10 per loop, at most 5 from one run, each cut at 500 characters.                             |
| Stop reasons, denied tools                    | `run-metrics.json`.                                                                                                               |

**Unknown is not zero.** A cost is "unknown" when no run reported one, and
"known for 3 of 5 runs" when some did. The sum then covers those runs only.

A pull request in a ledger is a claim. It counts when it is in this
repository, was opened by a bot, and was created after the run began. The
others are reported as a number. A pull request that could not be read counts
as opened, with an unknown state.

A loop with no runs is still listed. If GitHub disabled its workflow, as it
does with schedules in a public repository without activity, the report says
so.

## Runs without a ledger

| Reason                             | What it means                                                                                                                                       |
| ---------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
| cancelled while pending            | No job had started. All loops share one concurrency group, and GitHub cancels an older pending run when a new one queues. Move a schedule apart.     |
| cancelled after it had started     | Somebody, or a time limit, stopped it.                                                                                                              |
| ended without uploading a ledger   | It crashed early, or the secret scrub refused the upload. Read the run's log.                                                                       |
| the artifact has expired           | It is older than the retention period.                                                                                                              |
| the artifact was refused           | The zip or the ledger in it was not what a run uploads. Look at it by hand, with care.                                                               |
| unknown                            | The API did not answer. The error is quoted.                                                                                                        |

## What it cannot see

- **Anything older than 90 days.** Artifacts are kept that long, or less if
  your repository's setting is lower. The files under `loop-ledgers/` go back
  further, but hold only the runs that opened a pull request.
- **Why a pending run was cancelled.** Such a run leaves nothing behind but
  its line in GitHub's list. The report can say that it happened, not what it
  would have done.
- **A run that never existed.** GitHub can skip a scheduled run under load. No
  run is listed then, so compare the number of runs with the schedule.
- **Work the ledger leaves out.** If a run opened a pull request and crashed
  before it wrote its entry, the pull request is not in the report. Search for
  the `unattended` label to find it.
- **Whether an entry is true.** The outcome and the notes are the agent's own
  account. Only the pull requests are checked.
- **Earlier attempts of a run.** A re-run replaces the ledger, and the cost of
  the first attempt is not added.
- **A loop under an unusual name with no recent run.** A workflow not named
  `loop-*.yml` is recognised by its latest run in the window, which must have
  called `agent-loop.yml`.
- **More than 300 runs.** The newest are read, and the report says how many
  were not.

## Why it is safe to run

Every call to GitHub goes through one function, `gh_get`. It takes one
endpoint from a short fixed list and always runs `gh api --method GET`.

A ledger is written by an agent that reads text from strangers, so it may
carry an injection aimed at whoever reads it next:

- each entry is reduced to one line, without control, invisible or
  direction-changing characters, and cut to a fixed length;
- in the Markdown it is shown inside a code span, with its own backticks
  replaced. GitHub renders no Markdown, HTML, link, image or @mention there;
- `::` and `##[`, which a runner reads as commands, are broken up;
- it is only ever data to `jq`, never part of a command or a format string;
- runs that come from a fork are left out, because a fork can upload an
  artifact under any name.

The zip files are not trusted either. The content of `loop-ledger.jsonl` and
`run-metrics.json` is streamed to fixed files, at most 1 MiB each, and nothing
is extracted by name. An archive is refused when it is larger than 50 MiB,
holds more than 100 files, a link or a path that leaves its directory, or does
not hold exactly one ledger.

**The words are still an agent's.** Cleaning stops the text from acting on the
page or the runner. It does not stop it from lying to you, and it does not make
the report safe input for another agent. The JSON output is cleaned and capped
in the same way, but it is not escaped for Markdown or HTML: do that where you
show it.
