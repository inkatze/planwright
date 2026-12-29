# The launch rules

What a launch is refused for beside the [launch check](launch-check.md)'s own
inputs, judged in the core (`core/internal/launchrules`). Its live switch,
`launch-rules`, is off when it merges, and works whether or not the launch
check's is on. The kill switch lifts the rules with the rest of the core. While
the switch is off a launch reads it and nothing else, and is never refused. Once
the rules have decided in a fleet home, `mission-control/launch-rules-live`
marks it: a switch that cannot be read counts as on there, and as off before. A
launch that would be the first they decide is refused where the mark cannot be
left.

Once a launch has started, the trial judges it and records what it is
for, beside it and with nothing waiting: a launch that failed, a flight the
bound declined and a dry run are not in the trial, and one whose judging is cut
short is not either. One that started as the rules came into force is recorded
and not in the trial. What counts against the rules is a refusal of a launch on
their own list of those that must pass (`MustAllow`), and the switch turns on
only while each launch on it does.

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
`--operator-asked` does not take a launch past this. A reason is one line of
plain text, at most 1000 bytes; one without a letter or a digit is none.

| Given | Passes when |
| --- | --- |
| `--reason` | always, whatever the list |
| `--goal` | the goal is on the list |
| neither | the work, or the session that starts it, has a purpose recorded |

A goal given beside a reason, or by a session that is not asked, is recorded only
where the list holds it or none is set; the launch passes without it, and is
told.

A relaunch, or a launch onto a branch or an open pull request, takes the
purpose last recorded for that work, and a session started by another takes its
starter's. So does the script a launcher hands its launch on to, where its row
says what is on record for it. What is so taken is not checked against the list
again, and stands where the list cannot be read. A mission control has no purpose of its own to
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

Each launch has a record of its own there too (REQ-G1.18), one more every time
it is made: its program, name and kind, the tasks of signed plans it names, but
for those known to be finished, and what it is for, or that it gave nothing.
They are written with the switch on, when the rules let the launch through, and
with it off, once it has started; for a unit `/orchestrate` dispatches, with its
dispatch. A launch these rules refuse, a dry run and one that is only queued
have none. One they let through keeps its record where something after them
refuses it or it fails, and one whose watching is cut short has none. No launch
fails for want of this record; the core names one it could not write on its own
stderr. A purpose recorded without one, by a core that wrote none, still counts
as a launch, of which neither the kind nor the tasks are known. Where a record
cannot be read whole, that is said of its launch, and the others are still read.
What looks like a secret in its tasks is masked, a plan's name included, and
such a task counts as not read.

A launch queued under the usage hold (`scripts/mc-usage.sh enqueue`) is judged
for its purpose when it is queued, and replayed with what it was queued with;
whether it would start a signed task is judged at the replay. Its entry, which
only this account reads, holds a reason as it was given until it is replayed.

A reason's words stay on the host where they were given. A launch sent to
another host with `scripts/fleet-remote.sh` carries its goal, or only the name of
the launch that holds the reason, which is written down here first, whether or
not the rules are on. Where they have decided here, a goal is written down first too,
if the list here holds it, and a launch given neither carries what this host has
on record for its work, unless it goes onto a pull request. The other host takes
that where it has no record of its own for the work, and does not check it
against its list. A launch whose record cannot be written here is not sent. What the brief itself
says is the caller's.

## Signed tasks

An unfinished task of a signed spec, one Ready or Active, starts only through
`/orchestrate`. Any other launch that would start one is refused with the step
that does, whether or not a goals list is set. Neither a reason nor
`--operator-asked` takes it past this.

A launch would start a task when it is asked what it is for (above) and names
the task in either place:

- its scope, in the form `<spec>:task-<id>`, or `<spec>:task-<id>-<id>` for two
  on an offload, the launcher taking one task only;
- an `/execute-task` line that opens its brief, a flight's ask or an offload's
  petition, past any line or character before it that shows nothing,
  a control character the session is not sent counting as one. A line
  quoted further down starts nothing. A line that names no
  spec takes that of the launch's branch, and is unreadable where that names
  none. So is one that names no task, a malformed one or tasks of more than one
  plan, and one that does not end within 64 KiB. A venture's `T-<n>` is no
  signed task.

It passes when the task's dispatch is on record for the launch's branch, when
the spec is not signed or the task is finished, or when that branch heads an open
pull request of the repository, which must be the one `--pr` names if it names
one. A pull request from a fork does not count. The launch's branch is the one its
session is placed on; `--spec-branch` names another for the landing hold alone.

Status and state are read from the default branch by
`scripts/launch-task-read.sh`: as `/orchestrate` fetched it, or as last fetched
where the remote does not answer. A repository with no remote is read at its own
default branch. A task is finished when `scripts/orchestrate-state.sh` derives
it completed. What cannot be read counts as signed and unfinished, holds the
launch and raises `launch-input-unreadable`.

### The dispatch record

`/orchestrate` records each unit on every backend, before it creates anything,
with `scripts/orchestrate-dispatch-record.sh record`. The core runs the checks
of a dispatch by their own scripts first, each task being the selector's
(`scripts/orchestrate-select.sh --task`) and the plan passing the freshness gate
(`scripts/orchestrate-meta-step.sh gate`), and writes nothing where one fails.
The record is in the decision log, for the repository, task and branch, and
with it what the unit is for: the goal its spec is listed under, else the spec
itself. The same script's `end` ends it after a launch that failed and left no
worker. A branch, a marker or a session's name never stands for a record.

When the switch turns on, each task then in flight is recorded once: an
unfinished task of a signed spec that `scripts/orchestrate-state.sh` derives in
progress, or that a branch with work of its own names, as a bundle's does. It is
looked for in the repositories of every configured program and session here and
the one the turn is taken from. The records are written before the switch turns
on, and ended where it then does not. A task whose one branch cannot be told, a
program's repository that git cannot read, and a plan only the default branch
holds while a branch of its tasks has work, each keep the switch off, and the
turn names it. A turn over a switch already on records nothing. The tasks are
read once more after the switch is on; one that cannot be recorded then leaves it
on, and the turn says so and exits 1. A task worked on only under a branch that
does not name it is not seen.

A record stays on the host it was written on. A launch that
`scripts/fleet-remote.sh` sends to another host for a task of the scope form
above, from a checkout of its repository, carries this host's word that the
task's dispatch stands here, and nothing where it does not. The other host takes
the word for that task on its own branch alone, and only in a launch that comes
`--from-remote` to an account that opted in to such launches ([fleet
guide](../fleet.md#what-each-host-checks-of-a-remote-worker-launch)); given any
other way it is refused, whatever else the launch gives. That host then keeps a
record of its own, which names the host whose word it took and which ending the
first does not end. It takes it back where that launch is refused, is stopped
before its session is called, or died before that and is retired, unless another
session there has the same scope. It cannot check the word: it rests on whoever may already
start workers in that account.

Where the rules have never decided in a fleet home, the record's script answers
`off`, checks nothing and records no dispatch, only the launch. Where they were
switched off after, it still runs the checks and records what passes, so that
switching on again finds it; a check that fails then stops nothing and answers
`off`.
