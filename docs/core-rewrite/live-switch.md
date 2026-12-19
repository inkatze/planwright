# The live switch

A slice is a task whose code changes a live decision or a session's outcome.
Its code merges switched off: while its live switch is off, the path it
replaces still decides and no session's outcome changes. One mechanism,
`core/internal/liveswitch`, holds every slice's switch (core-rewrite
REQ-H1.5).

## Who turns a switch

- **The core, on its own checks.** `Evaluate` turns a switch on once the
  slice's shadow window has closed clean and the must-allow check passes
  (`planwright must-allow`, core-rewrite REQ-H1.6). It runs both checks again
  at every step.
- **The operator, on an approval record.** `Act` takes the record's id and
  performs one of three acts only when the record names that act, the slice
  and the commit, is unused and has not expired: `live-switch-on` (an early
  go-live, before the window closes, the must-allow check still passing),
  `live-switch-off` (off, where it stays) and `live-switch-trial` (off, with a
  new window opening at the slice's next input). An act that would change
  nothing is refused and leaves its record unused: an early go-live of a slice
  already live everywhere, a switch off of one the operator already turned
  off, and a return to the trial of one already off and not held that has no
  unclean window, open or closed.
- **The core, on a changed check.** `Rebase` records the version of a slice's
  check its shadow record judges (the question check's names the executable's
  build and its rules' digest). A different version turns a live switch off
  and ends its window, so the check is back in shadow until a new window
  closes clean; in shadow it ends an open clean window, logged, and a new one
  opens with the next input. An unclean window stays as it is, and so does a
  switch the operator turned off.
- **No session.** There is no call that sets a switch without one of the
  three above, and no command of the executable turns one on.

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

During an upgrade, sessions on the old and new plugin versions share one
store but run their own build and read their own rule block, so each
alternation is a changed check: a live switch turns off, and a window in
shadow keeps restarting. The direction is safe (back to shadow), though the
log is noisy; it settles once the old sessions end, and the check then needs
a full clean window to go live again.

## Two steps

A slice registered with a program goes live for that program's sessions
first. The second step, everywhere, needs the same clean window and passing
must-allow check, and waits until the first step's slice report is recorded
(`RecordReport`). An early go-live takes one step at a time under the same
rule.

## Registering a slice

A slice's code task declares a `liveswitch.Slice`, which its go-live task
adds to the list the mechanism is built with: its name, its go-live task, its kind, the fields it is compared
on (a `replaces` slice), its first program (a two-step switch), and the
setting holding its window's length. It asks `Live` before deciding and runs
the replaced path whenever the answer is no; a switch that cannot be read
answers no.

## Settings

The window lengths and the early go-live are settings, listed with their
defaults in the [options reference](../options-reference.md):
`core_shadow_window_sandbox_profile`, `core_shadow_window_engine`,
`core_shadow_window_after_engine`, `core_shadow_window` (the question check
and any slice added later) and `core_early_go_live`. A window length that cannot
be read stops `Evaluate` turning on or raising any switch until it reads
again; an early go-live setting that cannot be read refuses every early
go-live. Neither stops a switch back off or back to the trial.

## What it does not do yet

The executable builds the mechanism in three places: `planwright hook
pretooluse`, for the question check, which calls `Rebase`, `Observe` and
`Live`, and for the sandbox profile's shadow, which calls `Rebase` and
`Observe` only ([shadow-hook.md](shadow-hook.md)); the step recorders, which
ask `Live` on every call ([the step machine](step-machine.md)); and
`planwright sandbox profile`, the launch path that asks the profile's `Live`
([sandbox.md](sandbox.md)). No command calls `Evaluate` or `Act` yet: the
first slice's go-live task wires them to a command, so no switch turns on
outside a test until then. Reports are stored for delivery, which the
engine's supervisor and service mode add. The store itself is write-denied to
sessions by the sandbox profile, not by this package.
