# The self-hosted macOS runner

CI's two macOS jobs (`macos-suite` and `macos-smoke` in
`.github/workflows/ci.yml`) can run on a self-hosted runner on the offload
Mac instead of GitHub's hosted macOS. Both jobs run only on a push to `main`
and on no pull-request event, so that runner only ever takes this
repository's merged code, and only after a repository variable turns it on.
Without the variable the jobs run on GitHub's `macos-latest`.

| Name | Value |
| --- | --- |
| Runner account on the Mac | `gharunner` (a standard account, not admin) |
| Runner labels | `self-hosted`, `macOS`, `ARM64`, `offload-mac-ci` |
| Label the workflow selects on | `offload-mac-ci` (no GitHub-hosted image carries it) |
| Switch | repository variable `PLANWRIGHT_MAC_RUNNER` |

The account and labels must match what the dotfiles repository provisions on
the Mac. The labels appear in the two `runs-on:` lines of `ci.yml`, which
must stay identical.

## When the macOS jobs run

Both macOS jobs run only on a push, and `ci.yml` runs on a push to `main`
only, so they run after a merge, unless a newer merge takes over (below), and
never on a pull request: a pull-request run lists them as skipped, whether the
pull request is a draft, ready or labelled, and neither a ready flip nor a
label starts a `ci` run. Nothing waits on macOS before a merge. The ready-guard and the
mission-control readiness check count the skipped macOS checks as passing,
like any skipped check, and a pull request's required checks are `check` and
`title`.

Each push to `main` gets a `ci` run of its own that no later push cancels or
replaces. The macOS jobs alone give way: a newer push cancels an older one's,
or has them skipped if they have not started, so skipped or cancelled macOS
jobs after a burst of merges are no runner fault. A release commit's run keeps
its own, and so does a re-run of all jobs. On each run the `check` job's
`macOS results` step joins both jobs, so a macOS failure fails the run and
`main` is red, while a job a newer push took over does not fail it, and if the
run passes that way it does not decide whether `main` is red
(`docs/CONTRIBUTING.md` has the rule, and what a red `main` holds back).
`check:workflow-posture` holds the workflow to this: no macOS job reachable
from a pull-request event, a run per push that nothing cancels, macOS jobs that
only a newer push takes over, and `check` joining the macOS results on a push.

## How a run picks its runner

The `plan` job's `mac` step (`scripts/ci-mac-plan.sh`) decides, and prints
its reason in the run summary:

- **Self-hosted** only when `PLANWRIGHT_MAC_RUNNER` is `self-hosted` **and**
  the event is a push (the workflow's only push trigger is `main`).
- **GitHub's hosted macOS** in every other case: the variable unset or any
  other value, or an event that is not a push, where the macOS jobs do not
  run at all. An unknown case falls back to hosted, never the other way.

Both jobs then run on
`${{ needs.plan.outputs.mac_runner == 'self-hosted' &&
fromJSON('[...labels...]') || 'macos-latest' }}`.
`check:workflow-posture` (`scripts/check-workflow-posture.sh --matrix ci.yml`)
accepts exactly this shape as a macOS job: the selector must be the plan
job's choice, the label list must name `self-hosted` and `macOS`, and
`macos-latest` must be the fallback. Any other selector (`true`, say) or a
bare self-hosted label list fails it, and so does a macOS job without the
push-only `if:`, because any of them could send a pull request's code to the
Mac.

## Fork policy

The repository is public, so no fork's code may ever run on the Mac. Three
layers keep it off, and only the last two hold against a hostile fork:

1. **The workflow** (above) runs no macOS job on any pull request, a fork's
   or this repository's own. This covers honest forks. It cannot stop a fork
   whose pull request edits `ci.yml` to name the labels itself, because a
   `pull_request` run uses the pull request's copy of the workflow.
2. **The runner's job-started hook** (below) refuses, before any step runs,
   every job that is not a push to this repository. A fork that rewrote the
   workflow fails here, on the runner, where its edit cannot reach.
3. **The repository's fork-approval setting** should be
   `all_external_contributors`, so no outside contributor's workflow runs at
   all until a maintainer has read it and approved the run. It was
   `first_time_contributors` when this runner was set up. Set it with:

   ```sh
   gh api -X PUT repos/inkatze/planwright/actions/permissions/fork-pr-contributor-approval \
     -f approval_policy=all_external_contributors
   ```

Trigger review: `ci.yml` fires only on `pull_request` and on `push` to
`main`. No workflow here uses `pull_request_target` (the posture guard bans
it). The one `workflow_run` workflow (`release-please.yml`) runs on
`ubuntu-latest`, never the Mac, and every other workflow's Ubuntu jobs run on
hosted runners too. Any new
trigger that can carry another
repository's code must stay on hosted runners. The hook refuses everything
but `push`, so a new trigger is refused there by default.

The macOS jobs carry `permissions: contents: read` and reference no stored
secret. The `gharunner` account should hold no credentials either: no `gh`
sign-in, no SSH keys, nothing in its keychain the jobs could read.

### The job-started hook

The runner runs this script before every job when its `.env` file (in the
runner's install directory) sets
`ACTIONS_RUNNER_HOOK_JOB_STARTED=<absolute path to the script>`. A non-zero
exit fails the job before its first step. It fails closed: a wrong
repository, any event but a push, or a missing value all refuse.

```sh
#!/bin/sh
# Refuse any job whose code is not this repository's own.
set -eu
repo=inkatze/planwright
refuse() {
  echo "offload-mac-ci: refusing this job: $*" >&2
  exit 1
}
[ "${GITHUB_REPOSITORY:-}" = "$repo" ] \
  || refuse "repository '${GITHUB_REPOSITORY:-}' is not $repo"
[ "${GITHUB_EVENT_NAME:-}" = push ] \
  || refuse "event '${GITHUB_EVENT_NAME:-}' is not push"
```

If the runner ever stops passing the `GITHUB_*` values to the hook, the hook
refuses every job, which fails loudly rather than letting anything through.
After installing the hook, check it once: the macOS jobs of a push to `main`
must pass the hook (their log shows the hook ran), and the hook must refuse
when run by hand with `GITHUB_EVENT_NAME=pull_request`.

## The shard count

`scripts/ci-mac-plan.sh` prints the count for each path.

The hosted path runs ten shards. From the per-file macOS times of four `main`
runs of 2026-12-24 and 2026-12-25, the longest of ten takes about 19 minutes
on a usual hosted Mac, 1 minute of setup included, against about 43 for the
longest of four. At most five of the repository's hosted macOS jobs were seen
running at once, so the shards run in two rounds, about 35 minutes in all, and
the smoke job takes the first Mac the second round frees. Six shards would
also need two rounds, the second for one shard and the smoke job alone, and
take about 53 minutes. Five would need one round of about 35 minutes, the smoke
job following the first shard to end, with each shard that much nearer its
timeout.

The self-hosted path runs four shards, so the runners that are free each take a
shard and no single job has to fit the whole suite inside its timeout (one
shard holding the whole suite needed about 90 minutes). `scripts/run-tests.sh`
runs as many test files at once as the machine has cores, so runners sharing
one machine split its cores between their shards; each shard's job timeout
leaves room for that.

Estimate, from the last green `ci` run before the self-hosted path was added
(no queueing): the four hosted shards of that time took 18, 24, 9 and 22
minutes on 3-core hosted Macs, about 200 core-minutes of suite. On the
offload Mac (16 cores, `hw.ncpu`, which counts efficiency cores too) that
comes to roughly 10 to 20 minutes for the suite, plus about 2 minutes of setup
and the smoke job's minute after it.
That is about 13 to 23 minutes for the macOS side, against 24 minutes for
that run with no queueing and 69 minutes for a run that queued for hosted
Macs. This is an estimate, and a low one, because the suite has grown since
(the longest of four hosted shards would now take the 43 minutes above); the
first self-hosted runs measure it.

More runner instances on the Mac do not add compute. Every instance runs as
`gharunner`, and the suite's parallel ticket pool is per user, so the
instances share one pool of 16. A second instance would only stop two
merges' runs from waiting on each other. The Mac's other work (the
fleet account's workers) competes with CI for the same cores.

The runner app is persistent, not ephemeral: an ephemeral runner needs a
fresh registration token per job, which needs an admin credential on the Mac,
and the hook already keeps foreign code off. `actions/checkout` cleans the
workspace each job.

## What the Mac must provide

The jobs narrow `PATH` to the system directories plus a directory linking
`gh`, `node`, `mise` and the Claude CLI, so they meet macOS's own bash 3.2,
awk and sed. `jdx/mise-action` installs mise and the pinned tools, and the job
installs the pinned Claude CLI with `npm install -g`. So `gharunner`'s runner
service needs `git`, `gh` and `node` (with an npm global prefix it can write)
on its `PATH`, with no Homebrew GNU tools ahead of the system ones. `gh` needs
no sign-in.

## Registering and deregistering

Registration and removal tokens need admin access to the repository, so fetch
them where `gh` is signed in as an admin, then run the runner's scripts on the
Mac as `gharunner` in the runner's install directory.

Register in this order. The labels are public in `ci.yml`, so a fork can
target them as soon as the runner is online; the runner must never be online
without the hook.

1. Set the fork-approval policy (see [Fork policy](#fork-policy)).
2. Configure the runner without starting it (the OS and architecture labels
   `self-hosted`, `macOS` and `ARM64` are added automatically):

   ```sh
   gh api -X POST repos/inkatze/planwright/actions/runners/registration-token --jq .token
   ./config.sh --url https://github.com/inkatze/planwright --token <token> \
     --name offload-mac-ci --labels offload-mac-ci --unattended --replace
   ```

3. Install the [job-started hook](#the-job-started-hook) outside the runner's
   install directory (GitHub's guidance, since runner updates replace that
   directory), and add its `ACTIONS_RUNNER_HOOK_JOB_STARTED` line to the
   runner's `.env`. The runner reads `.env` only when it starts, so a later
   edit needs a restart.
4. Start the runner as a service that comes up at boot without anyone
   logging in. On macOS the runner's `./svc.sh install` writes a LaunchAgent
   to the account's `~/Library/LaunchAgents`, which runs only inside a login
   session, and `gharunner` normally has none. So either install a
   LaunchDaemon that runs as `gharunner` (built from the runner's
   `bin/actions.runner.plist.template`, an admin act for the dotfiles side),
   or have `gharunner` log in automatically. Otherwise the runner goes
   offline at every reboot and, with the switch on, macOS jobs queue.

Then turn the switch on:

```sh
gh variable set PLANWRIGHT_MAC_RUNNER --body self-hosted --repo inkatze/planwright
```

Deregister: turn the switch off first (below), stop and remove the service
in whichever form step 4 installed it (`./svc.sh stop` then
`./svc.sh uninstall` for the LaunchAgent), then:

```sh
gh api -X POST repos/inkatze/planwright/actions/runners/remove-token --jq .token
./config.sh remove --token <token>
```

If the Mac is gone, remove the runner from GitHub instead: list it with
`gh api repos/inkatze/planwright/actions/runners` and delete it with
`gh api -X DELETE repos/inkatze/planwright/actions/runners/<id>`.

## When the runner is offline

A job waiting for a self-hosted runner does not fail fast. `timeout-minutes`
counts only from when a job starts (45 minutes for the suite, 15 for the
smoke), and GitHub keeps a queued job waiting up to 24 hours before failing
it. The workflow cannot check whether the runner is online, because that API
needs an admin credential the read-only token lacks. So when the Mac will be
away (asleep, off the network, its runner stopped):

```sh
gh variable delete PLANWRIGHT_MAC_RUNNER --repo inkatze/planwright
```

New runs then use GitHub's hosted macOS. For a run already stuck in the
queue, cancel it and re-run **all** of its jobs (`gh run cancel <run-id>`,
then `gh run rerun <run-id>`). Re-running only the failed jobs reuses the old
`plan` job's choice and queues for the Mac again. The next push to `main`
usually cancels the waiting macOS jobs of an older run, which then ends by
itself. With no newer push, on a release commit's run or on a re-run, they wait
until someone cancels the run. A cancelled run decides nothing about whether
`main` is red, and its re-run does. Set the variable back when the runner is up
again.
