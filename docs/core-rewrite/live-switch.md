# The live switch

A slice is a task whose code changes a live decision or a session's outcome.
Its code merges switched off: while its live switch is off, the path it
replaces still decides and no session's outcome changes. One mechanism,
`core/internal/liveswitch`, holds every slice's switch (core-rewrite
REQ-H1.5).

## Who turns a switch

- **The core, on its own checks.** `Evaluate` turns a switch on once the
  slice's shadow window has closed clean and the must-allow check passes
  (core-rewrite REQ-H1.6). The check judges the engine the hook runs, with
  the routine classes in force: the operator's file in the data home, else
  the shipped one, and the one kept when that file does not load. A failing
  check names the policy it judged. (`planwright must-allow` judges the
  shipped file.) It runs both checks again at every step. A switch turns on
  only for the version that was tested: the version recorded for the slice,
  read under the store's write lock, must be this executable's own code for
  it with the rules its check reads now (the engine's are the routine
  classes the must-allow check just judged). Another version, none recorded,
  rules that cannot be read, or rules that name one this build has no judge for
  hold that slice, and the turn says so.
- **The operator, on an approval record.** `Act` takes the record's id and
  performs one of three acts only when the record names that act, the slice
  and the commit, is unused and has not expired: `live-switch-on` (an early
  go-live, before the window closes, the must-allow check still passing and
  the version recorded still the one tested, as on the core's own turn),
  `live-switch-off` (off, where it stays) and `live-switch-trial` (off, with a
  new window opening at the slice's next input). Each act, a switch off
  included, needs a record naming the version recorded when it is asked for.
  When another version is recorded after that and before the act takes the
  store's write lock, a go-live or a return to the trial is refused, its
  record left unused, while a switch off goes through, since refusing it could
  leave a live switch on. An act that would change
  nothing is refused and leaves its record unused: an early go-live of a slice
  already live everywhere, a switch off of one the operator already turned
  off, and a return to the trial of one already off and not held that has no
  unclean window, open or closed.
- **The core, on a changed check.** `Rebase` records the version of a slice's
  check its shadow record judges: the digest of the slice's own code, with the
  digest of the rules it reads where it reads any
  ([below](#what-a-changed-check-is)). A different version turns a live switch off
  and ends its window, so the check is back in shadow until a new window
  closes clean; in shadow it ends an open clean window, logged, and a new one
  opens with the next input. An unclean window stays as it is, and so does a
  switch the operator turned off.
- **No session.** There is no call that sets a switch without one of the
  three above. The executable's `planwright live-switch` command runs only
  `Evaluate` and `Act` (below), so it turns a switch on only on the core's
  own checks or the operator's approval record.

Every turn on or off is written to the decision log under the `live-switch`
tier and to the store as an `operator-report` event; the decision's index
row, the event and the switch share one transaction. A window a changed check
restarts in shadow is logged under the same tier and not reported. The log line is written
before that transaction commits and stays if it does not, so a turn counts as
logged only once the store's index holds it: a line no index row points at
records nothing.

## The shadow window

A slice's shadow run calls `Observe` for each input it saw, saying whether
its result differed from the replaced path's. The first input opens the
window. How a window closes clean depends on the slice's kind:

| Kind | Closes | Unclean when |
| --- | --- | --- |
| `permission` (it decides permissions) | at its length, once it holds a decision from every session type | the new path allowed a floor act, or a call the replaced path refused on a floor ground |
| `replaces` (it replaces a path) | at its length | a result differed on a field the slice names |
| `no-path` (it replaces nothing) | at its length | it would have refused a case the must-allow set holds |

A window opens only with an input, so one that saw nothing never closes. An
unclean window stays unclean, through a changed check in shadow too: the
operator's return to the trial starts a new one. A changed check on a live
switch, one the operator turned on early over an unclean window included,
ends that window with the switch, so a new window closing clean can turn it
back on. A window still open at twice its
length is raised once, as an Awaiting-input entry for the slice's go-live
task; `Evaluate` returns the entry and reports it, and the session running
that task records it.

## What a changed check is

A slice's version is its own code and its rules, never the executable's build
(core-rewrite REQ-H1.11), so a release that changes neither leaves its window
and its switch as they were.

- **Its own code** is every file directly in the package its registration
  names, a comment included, but not the `_test.go` files and nothing in a
  directory below, `testdata/` among them. The package embeds those files and
  exports their digest (`core/internal/slicecode`), so every build of one tree
  carries the same digest, whatever its path, platform or version.
- **Not counted**: the code the slice imports, the code that calls it, and the
  Go toolchain. A change there that should restart a trial takes the
  operator's return to the trial, which a trial with no unclean window
  refuses until the operator has switched the slice off, or that code moves
  into the slice's own package.

During an upgrade, sessions on the old and new plugin versions share one
store, each running its own copy of the slice and reading its own rules. Where
the two versions hold the same code and rules, nothing restarts. Where they
differ, each alternation is a changed check: a live switch turns off, and a
window in shadow keeps restarting. The direction is safe (back to shadow),
though the log is noisy; it settles once the old sessions end, and the check
then needs a full clean window to go live again. The first release recording
versions in this form differs from every release before it, so for the
question check and the sandbox profile that upgrade is a changed check even
where their code and rules are the same.

## Two steps

A slice registered with a program goes live for that program's sessions
first. The second step, everywhere, needs the same clean window and passing
must-allow check, and waits until the first step's slice report is recorded
(`RecordReport`). An early go-live takes one step at a time under the same
rule.

## Registering a slice

A slice's code task declares a `liveswitch.Slice` and adds it, its switch
off, to the list the mechanism is built with; its go-live task turns it on.
The slice gives its name, its go-live task, its kind, the fields it is compared
on (a `replaces` slice), its first program (a two-step switch), the
setting holding its window's length, and the digest its package exports of its
own code, without which `Rebase` refuses it and it never goes live. The
mechanism's `Rules` option gives the digest of the rules each slice's check
reads now, as the slice passes it to `Rebase`. The slice calls `Rebase` with
the digest of the rules it read (empty only for a slice that has none)
whether its switch is on or off, before it asks `Live` or calls `Observe`:
`Live` alone does not notice a changed check. When `Rebase` fails, the slice
takes its switch as off and observes nothing. The engine is the exception: it
rebases only once its answer is out, so a failed `Rebase` costs it that call's
shadow input and not the answer. Before the answer it asks `Current`, which
says whether the switch was turned for this check, and then `Live`, in that
order: a switch another session turns off between the two is then read as off.
A `Current` that fails leaves the engine not live. A slice that cannot read its
rules does not call `Rebase`; the question check then asks `Live` alone and,
while live, returns the question. A slice asks `Live` before deciding and runs
the replaced path whenever the answer is no; a switch that cannot be read
answers no. A slice that must tell a switch read as off from one it could not
read asks `Deciding` instead, which also returns the switch's state, and an
error when the state cannot be read or is none it knows.

## Settings

The window lengths and the early go-live are settings, listed with their
defaults in the [options reference](../options-reference.md):
`core_shadow_window_sandbox_profile`, `core_shadow_window_engine`,
`core_shadow_window_after_engine`, `core_shadow_window` (the question check
and any slice added later) and `core_early_go_live`. A window length that cannot
be read stops an `Evaluate` turn judging a slice keyed on it from turning on
or raising any switch, until it reads again; an early go-live setting that
cannot be read refuses every early go-live. Neither stops a switch back off
or back to the trial.

## The command

`planwright live-switch` runs the mechanism over the installed executable's
store (`--store` names another; `--root` or `PLANWRIGHT_ROOT` the settings
root). It opens only a store that already exists and never creates one; like
the hook, it migrates an older store and keeps its settings snapshot there.

- `planwright live-switch evaluate [<slice>]` runs `Evaluate`, the core's own
  turn, and prints one line for the slice named, or for every registered
  slice when none is: what it did and why (`turned on everywhere: ...`,
  `turned on for program <p> only: ...`,
  `raised for Task <t>'s Awaiting input: ...`, `no change: <why>`), or
  `not judged this turn` when the turn ended before it or its switch could
  not be written, the error on stderr saying which. Named, the slice is
  judged whatever its state. With none named, a slice whose switch cannot
  move (live everywhere, turned off by the operator, or with no window open)
  is reported without being judged, so it takes no write lock, and the rest
  are judged oldest window first, so a window opened later never delays one
  that has waited longer when a busy store ends the turn early. A window
  already raised is said again at every turn while it stays open; the
  `operator-report` event is the durable copy, and the session running the
  go-live task records the entry.
- `planwright live-switch on|off|trial <slice> --approval <id>` runs `Act`:
  the operator's early go-live, switch off or return to the trial. The commit
  the record must name is the check the slice's shadow record judges (the
  version its shadow run last recorded), read from the store and never taken
  from the caller; a refusal because no record matches prints the act, target
  and commit a matching record names. A slice whose shadow run has recorded
  no check yet cannot be acted on. An act that ran prints one line for the
  slice: `turned on everywhere: ...`, `turned on for program <p> only: ...`,
  or `now off: ...`, since a switch back off or a return to the trial can
  leave a switch that was already off.

The command exits 0 when the turn or the act ran, whether or not a switch
moved; 1 when a slice could not be judged or an act was refused, a busy
store named on stderr; 2 on a usage error; and the shell's status on an
interrupt or hangup.

## What it does not do yet

Besides `planwright live-switch`, the executable builds the mechanism in
these places: `planwright hook pretooluse`, for the question check and the
engine's own slice (`engine`, go-live task 8.1, window
`core_shadow_window_engine`), which call `Rebase`, `Observe` and `Live`, and
for the sandbox profile's shadow, which calls `Rebase` and `Observe` only
([shadow-hook.md](shadow-hook.md)), and for service mode, which asks `Current`
and `Live` and, while off, calls `Rebase` and `Observe`; `planwright service
run`, which asks `Current` and `Live` at every turn and, once live, runs
`Evaluate` as a duty ([service mode](service-mode.md)); `planwright guard`, which asks the engine
slice's `Live`; the step recorders, which ask `Live` on every call ([the step
machine](step-machine.md)); `planwright sandbox profile`, the launch path
that asks the profile's `Live` ([sandbox.md](sandbox.md)); `planwright
review-loop`, which asks `Live` when a loop starts and calls `Observe` when a
loop the replaced rule ran ends ([the review loop](review-loop.md));
`planwright readiness judge`, which asks `Deciding` and calls `Observe` while
the switch is off ([readiness](readiness.md)); the registry and lock shims,
which call `Rebase` and `Observe` and ask `Deciding`; the operator's answers
([shadow-hook.md](shadow-hook.md#the-operators-answers)), where `planwright
hook pretooluse` calls `Rebase` and asks `Live`, `planwright hook posttooluse`
also calls `Observe` while the switch is off, `planwright approval ask` asks
`Current` and `Live`, and raising a worker's prompt reads the switch's state
from the store; and the session path's
turn and `planwright sessions move`, which ask
`Deciding` and `Current` ([sessions](sessions.md)). The step recorders, the review
loop and readiness do not call `Rebase`, so a change to their code restarts no
window yet, and with no version recorded none of the three can go live. The
sandbox launch path does not call `Rebase` either, but the hook's shadow run
records a changed profile, so a launch before that run's next input still finds
the switch as it was.

For the engine, the hook and the guard read the kill switch, `Live` and the
version the switch was turned for before the call's decision or shadow input
is written, and answer only for that version; the hook rebases and records its
shadow input once its answer is out, as service mode does. A `Rebase` to the version already held
only reads.

Nothing runs `planwright live-switch evaluate` on a schedule until service
mode is live and its daemon takes the turn ([service mode](service-mode.md)):
the operator runs it. No command writes an approval record, so `on`, `off` and
`trial` refuse every act until the approval records go live; a session must
never be able to write one. Reports are stored as events, which nothing
delivers yet. The store itself is write-denied to sessions by the sandbox
profile, not by this package.
