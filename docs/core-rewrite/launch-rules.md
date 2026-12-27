# The launch rules

What a launch is refused for beside the [launch check](launch-check.md)'s own
inputs, judged in the core (`core/internal/launchrules`). Its live switch,
`launch-rules`, is off when it merges, and works whether or not the launch
check's is on. While it is off a launch reads the switch and nothing else, and is
never refused. Once it has started, the trial judges it and records what it is
for, beside it and with nothing waiting: a launch that failed, a flight the
bound declined and a dry run are not in the trial, and one whose judging is cut
short is not either. One that started as the rules came into force is recorded
and not in the trial.

Three scripts ask before they start or place anything, each refusing with an
exit of its own: `scripts/mission-control-launch.sh` 4,
`scripts/flight-dispatch.sh` 6 and `scripts/offload-dispatch.sh` 7. Once the
rules have decided in a fleet home, a core that cannot answer refuses there. A
launch refused by both the launch check and these rules gets one message only
while both switches are on. A refusal over what cannot be read raises an event
where the launch, or the session starting it, is of a program.

## What a launch is for

A launch whose settings profile may change a repository, or that has none,
names the goal it moves with `--goal <name>` or says why it moves none with
`--reason "<words>"`. A mission control, a tower and an orchestrator are not
asked. The operator's own ask is a reason, and the launch states it:
`--operator-asked` does not take a launch past this. A reason without a letter
or a digit is none.

| Given | Passes when |
| --- | --- |
| `--reason` | always; the list is not read |
| `--goal` | the goal is on the list |
| neither | the work, or the session that starts it, has a purpose recorded |

A relaunch, or a launch onto a branch or an open pull request, takes the
purpose last recorded for that work, and a session started by another takes its
starter's. What is so taken is not checked against the list again, and stands
where the list cannot be read. A mission control has no purpose of its own to
hand on, so what it starts says one.

### The goals list

`launch_goals_file` names the list: an absolute path or one opening with `~/`,
set in the operator's own settings layer. A repository's settings cannot name
it. The core reads the file and never writes it.

One goal stands on a line: its name, then each spec that serves it as
`owner/name:spec`. A line opening with `#` and a blank one are passed over.

```text
# What this month is for
fast-ci acme/widgets:quick-tests acme/widgets:test-budget
core-live acme/tools:quick-tests

# A goal no spec serves
tidy-docs
```

A name is lowercase letters, digits and hyphens. A line of any other form, or a
goal named twice, leaves the whole list unread. A spec under two goals counts
for the first.

| The list | A launch that must say what it is for |
| --- | --- |
| none is set | is asked nothing; what it gives is recorded |
| cannot be read | is held when it names a goal, with a `launch-input-unreadable` event, or gives neither |
| its setting cannot be read | is held, with that event, unless it gives a reason or takes a recorded purpose |

`scripts/mc-config.sh doctor` says when no list is set or it cannot be read.

### Where it is kept

The purpose is in the decision log before the session starts, under the
launch's name and under its repository and branch, and on the launcher's session
row as `goal`, `reason` or `reason-held`, with `queued` for one replayed. A
launch whose purpose cannot be recorded is refused. A secret in a reason is
masked there.

A launch queued under the usage hold (`scripts/mc-usage.sh enqueue`) is judged
when it is queued, and replayed with what it was queued with. Its entry, which
only this account reads, holds a reason as it was given until it is replayed.

A reason's words stay on the host where they were given. A launch sent to
another host with `scripts/fleet-remote.sh` carries its goal, or only the name of
the launch that holds the reason, which is written down here first, whether or
not the rules are on. What the brief itself says is the caller's.
