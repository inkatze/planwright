# The live switch

A slice is a task whose code changes a live decision or a session's outcome.
Its code merges switched off: while its live switch is off, the path it
replaces still decides and no session's outcome changes. One mechanism,
`core/internal/liveswitch`, holds every slice's switch (core-rewrite
REQ-H1.12).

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
  included, needs a record naming the version recorded when it is asked for,
  or `none` for a switch off where none is recorded.
  When another version is recorded after that and before the act takes the
  store's write lock, a go-live or a return to the trial is refused, its
  record left unused, while a switch off goes through, since refusing it could
  leave a live switch on. An act that would change
  nothing is refused and leaves its record unused: an early go-live of a slice
  already live everywhere, a switch off of one the operator already turned
  off, and a return to the trial of one already off and not held that has no
  unclean window, open or closed.
- **The core, on a changed check.** `Rebase` records what a slice's shadow
  record is judged by: the version of its check, and the digest of each
  package outside its own that judges its differences
  ([below](#what-a-changed-check-is)). A change to either ends the slice's
  window, open or closed, clean or unclean, and a new one opens with the next
  input, carrying nothing over (a slice live everywhere opens none). So does the
  first record of either where the window held none. A changed version also turns a live switch
  off, so the check is back in shadow until a new window closes clean. Changed
  judging code alone leaves a live switch on. A switch the operator turned off
  stays off.
- **No session.** There is no call that turns a switch on without one of the
  first two above. Besides the three, only a hold (below) writes one off. The executable's `planwright live-switch` command turns a switch
  only through `Evaluate` and `Act` (below), so it turns one on only on the
  core's own checks or the operator's approval record.

Every turn on or off is written to the decision log under the `live-switch`
tier and to the store as an `operator-report` event; the decision's index
row, the event and the switch share one transaction. A window a changed check
ends without turning its switch off is logged under the same tier, with its dates, what it counted
and the digests it was judged by; the ending of an unclean one is reported to
the operator too, naming what it was unclean on and which digest changed. A switch
off, a return to the trial and a hold that end an unclean window say in their
own report what it was unclean on. The
log line is written
before that transaction commits and stays if it does not, so a turn counts as
logged only once the store's index holds it: a line no index row points at
records nothing.

A registration may carry a **hold**: the reason its switch must stay off
whatever its window holds. Under one the switch reads as off and is written
off, every turn leaves it off and says the reason, every act that would turn
it on is refused naming it, and an act turning it off still works. Removing the hold leaves the
switch off until a later turn or act. The decision engine's registration
carries one.

## The shadow window

A slice's shadow run calls `Observe` for each input it saw, saying whether
its result differed from the replaced path's. The first input opens the
window. How a window closes clean depends on the slice's kind:

| Kind | Closes | Unclean when |
| --- | --- | --- |
| `permission` (it decides permissions) | at its length, once it holds a decision from every session type | the new path allowed a floor act, or a call recorded as refused by the replaced path on a floor ground |
| `replaces` (it replaces a path) | at its length | a result differed on a field the slice names |
| `no-path` (it replaces nothing) | at its length | it would have refused a case the must-allow set holds |

A window opens only with an input, so one that saw nothing never closes. An
unclean window stays unclean until a changed check ends it or the operator
returns the slice to its trial. A window still open at twice its length is
raised once, as an Awaiting-input entry for the slice's go-live task;
`Evaluate` returns the entry and reports it, and the session running that task
records it.

An ended window is kept. Every one ended since the switch was last on
everywhere is shown
with the present one's state, and again when the switch turns on.

### What a window leaves uncounted

Three kinds of input leave the differences. Each is logged with its reason,
tallied in the window under it, and shown when the window closes.

- **An intended difference**, for a slice that replaces a path. The slice's
  registration lists each one with the requirement that asks for it, the code
  that recognises it, a case it excuses and a near miss it does not; a test
  holds every entry to those. An input may say what it held (`Detail`), which
  is logged with it and printed by the slice's report. No retention limit
  trims these entries.
- **An unread call**, for the sandbox profile alone: one the profile allows
  and whose act the floor cannot work out. A call holding an act the floor is
  sure of is a difference whatever else is in it, and the engine, which decides
  through the floor, counts an unread call it allows as a difference.
- **An input that was not compared**, for a slice that says why. It is no
  agreement: a window that holds nothing else has compared nothing, so it stays
  open, and is raised past twice its length like one that lacks a session type.

The sandbox profile's window closes only when, besides every other condition,
the store holds a run, on the host the window opened on and for this version of
the profile, that showed the real sandbox refusing the writes the profile
denies. That holds with no unread call too. A window holding unread calls also
waits until:

1. the unread calls are at most `core_shadow_unread_limit` in 100 of the shell
   calls the profile allowed;
2. a sample of them has been reviewed. A session's turn draws it once, at
   random, when everything else holds: `core_shadow_unread_sample` calls, or all
   when there are fewer. Another session reads each one and records a verdict,
   `harmless`, `floor` or `unsure`. The first verdict on a call stands. A session
   that ran a turn over the window cannot review its sample, and one whose
   verdict stands on any drawn call cannot then close it;
3. the operator has ruled on each call the reader was unsure of.

A call judged or ruled a floor act, one the operator cannot judge either, and
one whose text can no longer be read are each a difference. With no unread call
there is no sample and no review. A window that the missing sandbox
run, or any of the three above, still holds open at twice its length is raised as one missing a session type is.

**Where a call's text comes from.** The harness gives the hook every session
type's calls in the same form (a tower's, a worker's, a subagent's), so the
text is read from the call itself: the tool, its directory and the command, or
the whole input where no command can be read from it. The store masks credentials in it before it
is written, as the decision log does, and drops it once the review and every
ruling are recorded, or when the window ends. A call logged after the review
and the rulings is counted, its text not kept. The call's id, session and
tool-use id stay.

**The operator's rulings.** `planwright live-switch unjudged` shows the calls at
the operator's own terminal. A ruling counts only once merged after that: a
line in `config/live-switch-rulings`, holding a call's id and a verdict and
never its text. The core reads that file from the forge, on the default branch
of the repository the release comes from, which is compiled in. It counts a
line only when the pull request that added it was merged there by the
repository's owner. A line of any other form, or a call ruled on twice, makes
the whole file unreadable. An approval record naming the act
`live-switch-ruling-<verdict>`, the call's id and the version counts too.

## What a changed check is

A slice's version is its own code and its rules, never the executable's build
(core-rewrite REQ-H1.13), so a release that changes neither, nor a package that
judges the slice's differences, leaves its window and its switch as they were.

- **Its own code** is every file directly in the package its registration
  names, a comment included, but not the `_test.go` files and nothing in a
  directory below, `testdata/` among them. The package embeds those files and
  exports their digest (`core/internal/slicecode`), so every build of one tree
  carries the same digest, whatever its path, platform or version.
- **The packages that judge its differences**, where those lie outside its own:
  for the engine and the sandbox profile the floor, the hook, and what the
  floor reads a call, a credential's place and a token's shape with; for the
  step machine the recorder that walks it. Each is digested the same way. They
  are no part of the version, so a change to one restarts the trial and leaves
  a live switch on.
- **Not counted**: the other code the slice imports, the code that only hands
  it its inputs, and the Go toolchain. A change there that should restart a
  trial takes the operator's return to the trial, which a trial with no unclean
  window refuses until the operator has switched the slice off.

Only the operator merges a change to any of these, since
`scripts/merge-class.sh` refuses it to every automatic class:

- a slice's own package or one that judges its differences, tests included;
- a slice's rules, or the script that reads them;
- the registrations, the `live-switch` command's files, and `hook.go` and
  `verbs.go` beside them in `core/cmd/planwright`;
- this mechanism, the must-allow check, and every core package that they, the
  registrations or the command's files are built on, the one that reads the
  rulings among them;
- the tables the must-allow check judges by;
- the rulings file;
- the script that names the trials a merge restarts;
- the calls and scripts that hand the launch check's and the model tiers'
  trials what they compare, and `recorder.go`, which opens the store.

Where the merge restarts a slice's trial, CI names the slice on the pull
request, in the name of a check.

During an upgrade, sessions on the old and new plugin versions share one
store, each running its own copy of the slice and reading its own rules. Where
the two versions hold the same code, rules and judging packages, nothing
restarts. Where they differ, each alternation ends the window, so none closes
until one version alone has run its full length; where the code or the rules
differ, it also turns a live switch off. The direction is safe (back to shadow),
though the log is noisy; it settles once the old sessions end, and the check
then needs a full clean window to go live again. The first release recording
versions and judging packages in this form ends every window that held none, or
another form of them, even where the code and rules are the same. A turn holds
to this before any input does: it turns nothing on from a window another version
or other judging code judged.

## Two steps

A slice registered with a program goes live for that program's sessions
first. The second step, everywhere, needs the same clean window and passing
must-allow check, and waits until the first step's slice report is recorded
([below](#the-slice-report)). An early go-live takes one step at a time under the
same rule.

## The slice report

A slice that went live reports what it did and how the measures of the
[baseline](baseline.md) moved (core-rewrite REQ-G1.9). `planwright live-switch
slice-report <slice>` prints the report's form as the store's records fill it:

- the go-live task, the executable that printed it, and since when the switch
  has been on and for whom;
- the switch, its windows and its excused differences, as `report` prints them;
- each turn of the switch the decision log holds, numbered, with every trial
  restarted and report recorded between them;
- the judgements logged under the slice's own name, counted by the turn they
  follow, the event, the session type, the program and the outcome. Only the
  question check and the sandbox profile log there: the engine logs under each
  act's class instead, and the other slices log none, so their forms count none;
- each reason among them for not allowing something, with how often and when first
  and last, the 100 most frequent.

For the question check, a `deny` before the switch turned on is a question it
would have returned and one after it a question it returned, save where it could
not record its version or its rules name one it cannot judge: it then only logs.
An `ask` is a question asked while its rules could not be read, which a live check
returns too. The sandbox profile's `sandbox` entries say what the profile would do
with a call, before and after its switch turns; its `launch` entries are the
logged admissions, given or refused, and a launch refused before its admission
leaves none. The decision log drops its oldest entries at its limits, so print the
form while the trial is still in it, and record it while the switch's last turn
is: once that entry is dropped, a form printed before is refused, and one printed
again counts only what the log still holds.

What the store does not hold is marked `TO FILL`: each of the six measures at the
baseline, while live and whether it moved, and the entries raised for a measure
that did not. Nothing fills these in for the reader. The filled report holds
figures, so it is kept beside the baseline's records and never in a repository.

`planwright live-switch record-report <slice> --report <file>` records the filled
report by its digest, in the decision log and as an `operator-report` event. It
refuses a file with a field still marked, one without a full row for each of the
six measures or with nothing said under `Raised to the operator`, one of another
slice, one whose `Live since` line is not the switch's present turn, and any
report of a slice that is not live. It moves no switch, but a two-step slice's second step waits for the
report of its first.

## Turning a slice on

The session running the slice's go-live task does this on the host whose store
holds the trial, from an installed release. Each step waits for the one before.

1. `planwright live-switch report <slice>`: the window is open for its length,
   its line says `clean`, and the check it names is the one `planwright
   live-switch checks` prints for this release.
2. `planwright must-allow` exits 0: the same check over the shipped routine
   classes. While it fails for the classes in force, the next step answers
   `no change` and names it.
3. `planwright live-switch evaluate <slice>` prints `turned on everywhere: ...`,
   or `turned on for program <p> only: ...` for a two-step slice's first step.
   Where the window holds unread calls, the first turn draws their sample and
   prints `no change: ...`; run it again once the sample is reviewed and every
   ruling is given.
4. The switch is read at every call a slice decides, so the next one of a session
   it covers is the slice's, a session already running included. A slice that acts
   at a launch covers only sessions launched from then on.
5. After a window as long as the baseline's, print the form with `slice-report`,
   fill it, raise what did not move, and record it with `record-report`. For a
   two-step slice, run `evaluate` again, which prints `turned on everywhere: ...`.

**The way back** is `planwright live-switch off <slice> --approval <id>`, on the
operator's approval record. It prints `now off: ...`, holds from the next call or
launch, and lasts until another act of the operator's. Without a record
the command turns nothing off
([what it does not do yet](#what-it-does-not-do-yet)). A session still running
another build of the slice also turns the switch off with its next input
([what a changed check is](#what-a-changed-check-is)), so end the sessions of an
older release before the switch turns on. An executable too old for the store's
schema cannot open it at all, so its hook answers nothing for a session on it.

## Registering a slice

A slice's code task declares a `liveswitch.Slice` and adds it, its switch
off, to `registered` in `core/cmd/planwright/registered.go`, the one list every
command builds the mechanism with; its go-live task turns it on. A test fails a
slice a package declares that the list lacks, one nothing records the version
of, and a named package or rule file an automatic merge class would admit.
The slice gives its name, its go-live task, its kind, the fields it is compared
on (a `replaces` slice), its first program (a two-step switch), the
setting holding its window's length, its package and the digest that package
exports of its own code, without which `Rebase` refuses it and it never goes
live, the packages that judge its differences from outside, the files its rules
are read from, any intended differences, whether it leaves unread calls
uncounted, and any hold. An input that differs carries the values its intended
differences are matched on in `Case`; without them none is recognised. What
the report should show of it goes in `Detail`. The
mechanism's `Rules` option gives the digest of the rules each slice's check
reads now, as the slice passes it to `Rebase`. The slice calls `Rebase` with
the digest of the rules it read (empty only for a slice that has none)
whether its switch is on or off, before it asks `Live` or calls `Observe`:
`Live` alone does not notice a changed check. When `Rebase` fails, the slice
observes nothing and, if it rebases before it decides, takes its switch as off.
Where the core has decided before, some refuse instead. The session path
refuses a `retire`, whether its switch is on or off, but not where it has
decided only lock calls. The step machine refuses the call, and readiness
answers not ready, unless the switch is off: then only the trial's input is
lost. The engine rebases only once its answer is out, so a failed `Rebase`
costs it that call's shadow input and not the answer. Before the answer it asks
`Current`, which says whether the switch was turned for this check, and then
`Live`, in that order: a switch another session turns off between the two is
then read as off. A `Current` that fails leaves the engine not live. A slice
that cannot read its rules does not call `Rebase`; the question check then asks
`Live` alone and, while live, returns the question. A slice asks `Live` before
deciding and runs the replaced path whenever the answer is no; a switch that
cannot be read answers no. A slice that must tell a switch read as off from one
it could not read asks `Deciding` instead, which also returns the switch's
state, and an error when the state cannot be read or is none it knows. Two
calls join these steps for a slice whose work is not a hook's: `DecidingFor`
holds a switch that is on to the check about to decide before it answers, and
`Trial` records the version and then the input.

## Settings

The window lengths and the early go-live are settings, listed with their
defaults in the [options reference](../options-reference.md):
`core_shadow_window_sandbox_profile`, `core_shadow_window_engine`,
`core_shadow_window_after_engine`, `core_shadow_window` (the question check
and any slice added later) and `core_early_go_live`. The two bounds on unread
calls, `core_shadow_unread_limit` and `core_shadow_unread_sample`, are listed
there too, but say what the release was built with: no layer changes them. A window length that cannot
be read stops the turn of each slice keyed on it, which then turns on and raises
nothing, until it reads again; an early go-live setting that
cannot be read refuses every early go-live. Neither stops a switch back off
or back to the trial.

## The command

`planwright live-switch` runs the mechanism over the installed executable's
store (`--store` names another; `--root` or `PLANWRIGHT_ROOT` the settings
root). It opens only a store that already exists and never creates one; like
the hook, it migrates an older store and keeps its settings snapshot there.

- `planwright live-switch evaluate <slice>` runs `Evaluate`, the core's own
  turn, over the one slice named, and prints one line for it: what it did and
  why (`turned on everywhere: ...`, `turned on for program <p> only: ...`,
  `raised for Task <t>'s Awaiting input: ...`, `no change: <why>`), or
  `not judged this turn` when the window's setting or the opened store could not
  be read or its switch could not be written, the error on stderr saying why. A
  store that cannot be opened prints only the error. A turn naming no slice is refused. A window already raised
  is said again at every turn while it stays open; the `operator-report` event
  is the durable copy, and the session running the go-live task records the
  entry.
- `planwright live-switch on|off|trial <slice> --approval <id>` runs `Act`:
  the operator's early go-live, switch off or return to the trial. The commit
  the record must name is the check the slice's shadow record judges (the
  version its shadow run last recorded), read from the store and never taken
  from the caller; a refusal because no record matches prints the act, target
  and commit a matching record names. A slice whose shadow run has recorded
  no check can only be switched off, on a record that names the commit `none`.
  An act that ran prints one line for the slice: `turned on everywhere: ...`,
  `turned on for program <p> only: ...`, or `now off: ...`, since a switch back
  off or a return to the trial can leave a switch that was already off.
- `planwright live-switch slice-report <slice>` prints the slice report's form,
  and `planwright live-switch record-report <slice> --report <file>` records the
  filled one ([the slice report](#the-slice-report)).
- `planwright live-switch report <slice>` prints where the slice's trial stands:
  the switch, the present window with what it counted,
  the unread share by session type, the sample, each window ended since the
  switch was last on everywhere, and every excused difference logged for the
  slice, whichever window it fell in, that says what it held.
- `planwright live-switch sample <slice>` prints the drawn calls for the session
  that reads them, and `planwright live-switch review <slice> <id>=<verdict> ...`
  records its verdicts, every drawn call in one go. A refused review is not
  recorded, but the first verdict it gave on a drawn call stands, unless a word
  in it is no verdict, when nothing is recorded. From a session that ran a turn
  over the window, or outside any session, only `floor` stands.
- `planwright live-switch unjudged <slice>` shows the operator the calls their
  reader was unsure of. It writes to the controlling terminal, not to its
  output, refuses to run inside a session, and records the calls as shown once
  the operator types `yes`. It fails when calls were waiting and
  none could be recorded, or when no sample is drawn; when one is and none of
  its calls waits, it says so and exits 0.
- `planwright live-switch checks` prints what this build judges each slice's
  trial by, and reads no store. CI compares two builds' lines.

A call's text is printed with every character a terminal would act on written
out.

The command exits 0 when what was asked ran, whether or not a switch moved; 1
when a slice could not be judged, or an act, a review, a showing or a slice report
was refused (no sample drawn included), a busy store named on stderr; 2 on a usage
error; and the shell's status on an interrupt or hangup.

## What it does not do yet

Besides `planwright live-switch`, the executable builds the mechanism in
these places: `planwright hook pretooluse`, for the question check, the engine
([shadow-hook.md](shadow-hook.md)), the sandbox profile's shadow and service
mode; `planwright service run`, which asks `Current` and `Live` at every turn
([service mode](service-mode.md)); `planwright guard`, which asks the engine
slice's `Live`; the step recorders ([the step machine](step-machine.md));
`planwright sandbox profile`, the launch path that asks the profile's `Live`
([sandbox.md](sandbox.md)); `planwright review-loop` ([the review
loop](review-loop.md)); `planwright readiness judge`
([readiness](readiness.md)); `planwright launch-check` ([the launch
check](launch-check.md)); `planwright tiers judge` ([model
tiers](model-tiers.md)); the registry, lock and rule calls, the session
path's turn and `planwright sessions move` ([sessions](sessions.md));
`planwright hook userpromptsubmit` and `planwright hook stop`, `planwright
request`, `planwright handover` and `planwright mc-rules` ([the request
ledger](request-ledger.md)), whose switch the service's turn asks too; and the
operator's answers ([shadow-hook.md](shadow-hook.md#the-operators-answers)),
where `planwright hook pretooluse` calls `Rebase` and asks `Live`, `planwright
hook posttooluse` also calls `Observe` while the switch is off, `planwright
approval ask` asks `Current` and `Live`, and raising a worker's prompt reads
the switch's state from the store. The
sandbox launch path does not call `Rebase`, but the hook's shadow run records a
changed profile, so a launch before that run's next input still finds the
switch as it was.

For the engine, the hook and the guard read the kill switch, `Live` and the
version the switch was turned for before the call's decision or shadow input
is written, and answer only for that version; the hook rebases and records its
shadow input once its answer is out, as service mode does. A `Rebase` to the version already held
only reads.

Nothing runs `planwright live-switch evaluate` on its own: a go-live task's
session or the operator runs it. Run it only on an installed release that holds
every fix the slice's go-live task lists under Awaiting input, and never for a
slice with no entry there. Nothing records a sandbox run yet, so the profile's
window does not close. No command writes an approval record, so `on`, `off` and
`trial` refuse every act until the approval records go live; a session must
never be able to write one. Reports are stored as events, which nothing
delivers yet. The store itself is write-denied to sessions by the sandbox
profile, not by this package.
