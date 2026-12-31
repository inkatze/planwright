# Sessions, events and the collection of dead work

The core keeps one row per session, the events sent to them, the locks they
hold and every long-lived process planwright starts, and it collects work
proven dead (`core/internal/sessions` over `core/internal/store`). Its live
switch, `session-path`, is off when merged ([the live switch](live-switch.md)):
until it turns on the shell scripts decide, the core keeps a shadow copy
beside them, and it ends nothing, removes nothing and raises nothing.

## The registry and the locks

`scripts/fleet-state.sh` and `scripts/orchestrate-lock.sh` are shims: each
hands its call to the core, and the shell code is beside it in
`fleet-state-shell.sh` and `orchestrate-lock-shell.sh`. The calls that write
the registry (`register`, `amend`, `retire`) or take and give back a lock go
through the core; any other goes to the shell body whole.

- **Switch off.** The body answers. The core compares its answer and what it
  left behind with its own, records a difference in the switch's window, and
  copies the row into the store as a shadow row, which no reader of live
  sessions sees.
- **Switch on.** The store decides in one transaction, then the body writes
  the registry line, which is now an export: older scripts and sessions still
  read it. A line that could not be written is owed, and written by the next
  call that names the worker or the next look at the workers, unless the body
  has registered the worker since: that later line is taken in instead. A later
  line that only repeats the row is an export cut short, and is finished. After
  a last row of the worker's that cannot be read only a register writes a line,
  so a `register` that could not write its own says to register it again.
- **A changed session path.** Each call that goes through the core first
  records this build's version of the session path. One that differs from the
  version on record ends the trial's window and turns a live switch off. The
  core's turn and `planwright sessions move` record none: they take a switch
  turned on for another version as off. Each asks once, as it starts, so one
  already under way when the switch turns off runs on; the kill switch stops a
  collection before its next step.
- **The store cannot be read, or the version cannot be recorded in it.** The
  body answers, a `retire` included where the core only ever ran in its trial.
  Once the core, with its switch on, has begun to decide a registry call in
  that fleet home, or to take in or write a worker's line there, a `retire` is
  refused, whether the switch is still on or not. So is one whose fleet home
  cannot be named or looked into.
- **No core that knows the two is installed**, as after an update whose core
  is still to come. The launcher runs the body, and refuses a `retire` where
  it finds that the core has begun to decide
  ([delivery](delivery.md#the-registry-lock-and-rule-scripts-before-their-core-is-here)).
- **The kill switch** ([the shadow hook](shadow-hook.md)) gives every call
  back to the bodies while it is thrown.

A retire is refused while an item of that worker is unread, naming the item. A
worker marked completed is no exception. It is also refused when the registry
cannot be read, or when the worker was registered again since it was judged. A
recover or a relaunch keeps the worker's owner, and a relaunch is refused until
the recorded process is shown to have exited. Nothing outside the tests calls
the two yet.

A session is alive when its recorded process is: the pid with the start time
it was recorded with. A pid with another start time is another process. A
registry line carries no start time, so a process younger than its line is
unclear unless it carries the worker's handle, whatever process the worker had
before. A worker registered again with no pid in its line is unclear too. No
call lists the process table to answer that.

## Events

An event names its kind, its subject (`pr:12`) and the subject's version, and
the store applies it through one gate. The gate drops what it can show has
moved on: a repeat inside the horizon, one whose subject has since changed,
and one older than the last applied. It never drops the first decision,
blocker, failure or landing of a subject, one that carries a request still
open, one of a class it does not know, or one whose subject could not be read.
Routine events wake a session once per window, together. Each drop is counted
with its key and no payload, and a gate that drops more than its share says so
itself.

The shell scripts that send events keep their own store for now, so no event
in production goes through this gate yet.

## Collecting dead work

Every `core_collection_interval` the core looks at each worker. Two things
prove its work dead, and nothing else does:

| Proof | And its worktree is |
| --- | --- |
| its recorded process has exited | not known, gone, or without uncommitted change and its branch pushed |
| its owner is gone (retired, or its process exited) | there, without uncommitted change, its branch pushed, and no process holds it open |

"Pushed" is the remote's own answer that its branch is at the local head, so a
branch deleted on the remote is not pushed. A worktree git cannot read, one
with files in a submodule or files git was told to pass over, and one whose own
git settings name a command, a proxy, anything under `http` or a lifted check
on credentials are unclear, and nothing is collected on what is unclear. A
program's mission control is a role another session can take, so it is never a
gone owner.

A registered worker whose line of the registry is missing or cannot be taken in
is not judged in that look. As an owner it is unclear, not gone, and a worktree
it works in is held. Where its recorded process has exited, each such look is
logged, and its owner is told after every `core_collection_raise_after` of them.
It is never ended for that: its line may name a process that runs.

Age, silence and a loaded host are not evidence. A worker something speaks
against but nothing proves dead is reported to its owner with the reason, left
running, and reported again after `core_collection_raise_after` looks.
`core_collection_idle` is how long a worker nothing else speaks against goes
unheard of before it is reported this way; any other reason is reported at the
next look.

To collect a worker, the core reads the evidence again before each step, and
stops when it no longer holds:

1. It ends what is left of the worker's process group and every process that
   carries the worker's handle in its environment. A runner or loop recorded
   for a program is left. So is a process that carries the worker's handle, or
   that an earlier pass told to end, while another worker's runs under it, as
   under a terminal multiplexer, and another session's own process that carries
   the worker's handle or none. Each is left with all below it but the worker's
   recorded process: it is named, as one that will not end is, and the
   collection stops there. Of one left for what runs under it that has exited
   meanwhile, what still runs below it is named.

   Some processes only their handle shows to be the worker's: they are neither
   in the recorded process's group from while it ran nor below that process or
   one of that group. Such a process, and one only an earlier pass's telling shows
   to be the worker's, is left the same way while anything below it leads a
   process group of its own, does not carry that handle, cannot be read while
   nothing else shows it to be the worker's, is a program's runner or loop, or is
   itself left for what runs under it: a server hands its handle to every session
   opened in it. One below it that an earlier pass told to end does not count,
   unless it is itself left for what runs under it. macOS does not show the
   environment of the system's own programs, a shell or a `sleep` say, so there
   such a process is left while one of those runs below it that nothing else
   shows to be the worker's.

   While any process is left for what runs under it, so is each one that only
   its handle shows to be the worker's and that started after the recorded
   process was last seen running, or up to two seconds before that, since times
   are kept in whole seconds, or when no such time is on record. That holds for
   one an earlier pass told to end too: it may be what someone left running from
   a session in that server. It is named too, and stands for all below it.

   A process that was told to end and still runs when the pass stops is recorded
   as the worker's, and the next pass ends it by the same rules. Before each
   round of signals the core asks again whether the worker is the one it judged,
   and sends none when it is not or that cannot be told. When another call has
   retired it meanwhile, the log names what still runs, where one left with all
   below it stands for that. A process that started since the judgement is left
   and named: it may be the worker started again under its handle.
2. It copies the worktree's untracked and ignored files to
   `reclaimed/<repository>/<branch>` in the program's home, or in the store's
   directory for a worker of no configured program, then removes the worktree.
   A second copy of the same branch gets `~2` after its name. The branch stays.
3. It retires the row, last, so a pass cut short is taken up by the next. One
   cut short after the worktree of a worker with no process on record is gone
   is the exception: nothing proves that worker dead any more, so it is reported
   and left. An unread item of the worker stays in the inbox.

The kill switch thrown while a pass runs stops it before its next step.

Each collection and each worker left running is a line in the store's
collection log. With the switch off the looks are made all the same, so the
trial shows what the collection would do: each worker it would collect is
logged as `would-collect`, and no process is ended, no worktree removed, no
line closed and no owner told. Where processes of that worker would be left,
and the worker with them, the same line names them and says why, sorted as the
collection itself sorts them; one left with all below it stands for that. Each
look, in the trial too, records in the store when it saw a worker's recorded
process run, so the trial counts from the same time as the collection, and the
first look after the switch turns on goes on from there. A look asks the remotes
of the worktrees it judges, in the trial too. One can be made by hand with
`planwright sessions turn`.

## Long-lived processes

Each runner and watcher loop is recorded with the install root it runs from
(`planwright sessions record`, called by `scripts/mc-watch.sh`), and leads a
process group of its own, so ending it ends its children.

Before a new runner starts, `planwright sessions move` ends the program's
processes of any other install and prints a tab-separated row for each: what
became of it, its kind, name and pid. One that will not end is raised as a
failure, the command exits 3, and the runner does not start beside it. With
the switch off it ends and prints nothing. A recorded process that runs from a
root other than the installed one is raised as a failure at the core's next
turn.

`planwright doctor processes` prints each program's recorded processes, one
tab-separated row each: `process`, the program, the kind, the name, the pid,
whether it runs, and its root. A program with none prints `none`.

## The core's turn

Any session's tool call sets off the core's turn when one is due, whether or
not a [service mode](service-mode.md) daemon runs: every program's overdue
escalations, the notifications they owe the operator, the check for processes
of another install, and the collection. The turn is one detached process,
claimed through the store so that two calls never start two. The call waits for
none of it, and nothing about another program is shown to the session whose
call it was. What the last turn printed is in `turn.log` in the store's
directory. A notification that could not be sent is tried again after
`core_redelivery_interval`. One is made once, whether by this turn or by
[service mode](service-mode.md); the turn delivers nothing to an inbox, which
is service mode's to do. A `core_collection_*` setting that cannot be read
stops the collection alone. While [the request ledger](request-ledger.md) is
on, every turn also takes in the messages kept aside and, unless the kill
switch is thrown, raises open requests and due follow-ups. With the switch off
the turn is that and the logging look, and one is started every ten minutes at
the most, so a look can come that much after its interval. With the kill switch
thrown no call sets one off.

## Rebuilding a lost store

```sh
libexec/planwright sessions rebuild --from <old store> --store <new store>
```

fills an empty store. The rules, follow-ups, decisions, requests, approvals
and host capabilities come from the text exports and the decision log in the
old directory. The workers come from the registry, and where each one works
from its worktree and the forge. Approvals come back used and expired and
capabilities switched off, for the operator to give again, and the workers
come back as shadow rows. A worker that cannot be rebuilt whole is named, and
the command then exits 1 with the rest in place. Events, locks, inbox items,
questions put to the operator and their answer records, recorded runners and loops, and the live switches are not rebuilt: an event's
source sends it again, a lock is taken again, a runner is recorded when it
next starts, and a switch starts off.

## Fixture index

The event gate keeps the meaning of control-plane's requirements, each checked
here by the tests named:

| control-plane entry | Tests |
| --- | --- |
| REQ-D1.1, one gate at the append point | `TestAnEventIsJudgedAgainstItsSubjectsLast`, `TestAnUnkeyedEventIsRefused`, `TestOnlyTheGateWritesAnEventThatWakes` |
| REQ-D1.2, repeat, stale and off-order drops | `TestTheGateDropsWhatHasMovedOn`, `TestADropIsCountedWithItsKeyAndNoPayload` |
| REQ-D1.4, drop ledger and over-keen event | `TestADropIsCountedWithItsKeyAndNoPayload`, `TestAnOverKeenGateSaysSo` |
| REQ-D1.5, coalescing and no timer wake | `TestRoutineEventsCoalesceIntoOneWake` |
| REQ-D1.6, never drop an open request | `TestTheGateDropsWhatHasMovedOn`, `TestAnEventsRequestsAreReadFromTheLedger`, `TestRoutineEventsCoalesceIntoOneWake` |

REQ-D1.3 is superseded by REQ-D1.6, whose tests carry its fixtures.
