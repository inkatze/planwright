# The step machine

Every custom-steps record now passes through the core. `scripts/step-record.sh`
and `scripts/step-run.sh` are shims onto `planwright step-record` and
`planwright step-run`; the shell bodies they held are kept as
`scripts/step-record-shell.sh` and `scripts/step-run-shell.sh`, the path the
machine's live switch falls back to.

## The machine

Units, points and steps are states of one machine (`core/internal/steps`).
A move the table below does not list is refused.

| Entity | From | Verb | To |
| --- | --- | --- | --- |
| unit | (none), open | open | open |
| point | (none), resolved | resolve | resolved |
| point | resolved | complete | completed |
| point | resolved | halt | halted |
| step | resolved, ended | begin | begun |
| step | begun | end | ended |
| step | resolved | skip | skipped |

On top of the table:

- a point resolves again only while none of its steps has moved, and a
  resolve is the whole list or nothing (an unreadable row, a duplicate, an
  unknown kind or posture, a parked or asked step all refuse it);
- a prompt- or skill-kind step begins or is skipped only after its point's
  resolve, the delivery of its prompt, a re-fired one included;
- a `skip` row naming an id no catalog entry carries resolves with no kind:
  the step is only recorded skipped, under whatever kind the record names;
- a point completes only once every resolved step has a record (a recorded
  skip counts) and no pass is under way, except that a step ending `halted` or
  `failed` under `on-failure: halt` ends the point `halted` with the steps
  after it unrecorded;
- `convergence` completes only after a last pass that applied nothing. What
  that pass did is read from the review loop's own record
  ([the review loop](review-loop.md)): the last loop of the same work tree
  that started and ended inside the recorded times of the point's last
  recorded step, whose last pass applied a change when it moved the head. With
  no such loop, or one with no pass, that step's recorded outcome says it, as
  it does for a list a halting step ended, where no loop is read. The loops
  are read from the newest back to the one that ran inside the step, or to the
  first begun earlier than the step; one of those that cannot be read, or
  gives no start, refuses the completion;
- a re-fire records under `post-pr`, naming the point (`pre-ci` or `pre-pr`)
  that declared the step;
- a run recorded before the machine decided is adopted whole and takes no
  more records; each record it adopted is marked unverified, since its bytes
  are whatever the cache held.

## While the switch is off

The slice is `step-machine`, a `replaces` slice compared on its `verdict`, its
window the `core_shadow_window_after_engine` setting, its go-live core-rewrite
Task 11.1. Off, every call is the shell body's, unchanged: the core reads the
switch and hands the call over. Two things are added:

- each completion the body accepted is replayed through the machine from the
  run's records and its kept resolve rows, and whether the machine agrees goes
  into the slice's shadow window under the machine's own version (a run it
  cannot read whole is not judged, nor is a convergence whose loop it cannot
  read unless the machine refuses it for an unlisted reason anyway). A
  completion is judged once, as it is written, with whatever the machine
  refused since the completion before it; a later point's comparison takes it
  as the shell did. One whose comparison was not made is never compared, nor
  is a step the machine refused ahead of it. A correction counts with every
  completion after it in its run.
  The recorder walks that comparison, so a change to it restarts the trial
  too. The [intended differences](#intended-differences) leave the count;
- `step-record.sh begin --run <id> --point <point> --step <id>
  [--refire-of <point>]` keeps the
  core's clock reading and the head git holds in the store (never in a file a
  caller could write; it fails with no store, and is refused with a
  `--worktree` other than the work tree it runs in), so a `write` that names no
  `--start`, `--end`, `--head`, `--end-head` or `--start-source` records those
  stamps, a skill or prompt step's with the start source `begin`, on either
  side of the switch. A caller can move to the stamp-free form before the switch turns on;
  a write naming them is the body's to judge, as before. A stamp-free write
  is refused when its run directory is a link, and a record its body printed
  into another run is set aside.

### Intended differences

The machine is built to refuse three completions the shell body accepts. Each
is logged and tallied under its entry and leaves the window clean:

| Entry | The machine refuses because | Asked for by |
| --- | --- | --- |
| `no-record` | a resolved step has no record | REQ-C1.4 |
| `last-pass-applied` | the last review pass applied a change | REQ-C1.4 |
| `correction` | the run holds a correction (`supersede`) record, which the machine never takes | REQ-C1.2 |

The match is on every reason the machine has for refusing that one
completion, so a completion refused for anything else as well counts as a
difference; one refused for several of these is tallied under the first in the
table. A correction is left out of the replay first: the run without it has to
agree, or differ only by another entry. A record whose type and point are not
the ones its file name gives, a correction among them, counts as a difference.

## While the switch is on

The store holds every record, and the record cache under
`<worktree>/.claude/steps/` is its export:

- `write` refuses any time or head argument: the core stamps a step's start
  and head at its `begin` (or at the runner verb that began it) and its end and
  end head at the `write`; a completion's head is the one git holds. A
  `--full-suite` write is the exception: it keeps the suite runner's own
  times;
- the machine judges each write first; the shell body then writes the record
  file as it always did, and the core stores it with its own stamps in place.
  The core takes only a record file whose path the body printed, and only a
  step, completion or full-suite record whose type and point match its file
  name; a printed record of any other kind is refused and set aside;
- `supersede` is refused: a stored record is never rewritten;
- a call works only on the cache of the git work tree it runs in: a
  `--worktree` naming any other is refused, and so is a `.claude`, `steps` or
  run directory reached through a link;
- a record file the store does not hold, a recorder run outside the core
  included, is renamed `.foreign-<name>` so no reader takes it, unless it
  changed between this call's last reading of the filesystem's clock (taken
  before the verb and again after it) and the reconcile (another call's body
  may have written it for that call to take), and a stored record's file
  that was edited is restored. A record the body printed but never wrote, or
  printed into a run the machine does not hold, refuses the call;
- the runner's `resolve` is recorded as the points' delivery once it printed
  rows that deliver every step;
- the first live call leaves `.core-live` in the cache, and from then on a
  store or switch the core cannot read, a change to the machine or to the
  recorder that it cannot record while the switch is on, or a build that keeps
  no store, fails the call in that worktree, or in any directory below it (a
  worktree nested under a decided checkout included), rather than handing it to
  the shell body.

## Where the store is

A release executable keeps its store beside its installed versions in the
data home ([delivery](delivery.md)), so no setting a session controls moves
it. Any other build has no store unless a test names one with
`PLANWRIGHT_CORE_STORE`; with no store the switch reads off, and in a
worktree the machine has decided in, or any directory below one, the call
fails instead.

## What it does not do yet

Nothing runs the switch's turn on its own (`planwright live-switch evaluate
step-machine` does when asked), so the machine does not decide anywhere yet: Task 11.1 owns its shadow record and its go-live. The
audit and render verbs, and the record format itself, stay the shell body's.
A session launched under the sandbox profile reaches the recorder's
`step-record` through the record broker
([the sandbox profile](sandbox.md#the-launch)), so the records are written
outside its sandbox; `step-run` is not brokered
([its known limit](sandbox.md#what-the-go-live-run-records)).
