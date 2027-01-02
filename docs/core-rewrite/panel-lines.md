# The panel's lines

The core can write the mission-control panel's status lines from its own
records (`core/internal/panel`); the shipped panel does not show them yet
([below](#who-writes-the-lines-the-panel-shows)). There is one plain line per
open unit of work, one per item waiting on the operator and one per pull
request ready to merge, each ending with the date and time its record was last
read. Where its records do not tell the whole of one of these, a line says so.
They change no decision, so they are not a slice and have no live switch.

## The command

`planwright panel --program <name>` prints the lines and exits 0. It reads the
installed core's own store, or the one in the directory `--store <dir>` names.

```text
format<TAB>1
waiting<TAB><text>
ready<TAB><text>[<TAB><owner/name>#<number>]
unit<TAB><text>
unknown<TAB>waiting|ready|unit<TAB><text>
```

It changes no record and never creates or migrates a store. SQLite can fold a
write-ahead log that an ended writer left into the database file when the read
closes, as after any reader. When the command cannot write the lines it prints
none and says why by its exit code:

| Exit | Why |
| --- | --- |
| 1 | a record cannot be read, or this build does not open a store at that place |
| 2 | a usage error |
| 3 | there is no store |
| 4 | the store is of another version |
| 5 | another process holds the store |
| 6 | other accounts can reach the store, or its directory is a symbolic link |

What waits on the operator comes first, then what is ready to merge, then the
open units. Text from a record is one line, cut to a length, with nothing
unprintable in it and credentials masked. A session's name in it reads "a
session" where the name has a hyphen and a digit, or two hyphens; another
cannot be told from words.

- **A unit** is open while a session of it is. It is named by its title and
  says the step it is on. Without a title it is "a task of the ... spec", "a
  one-off change" or "a piece of work". Without a record of its steps, or while
  the step machine does not decide, what it is doing is unknown. Every open
  session of the unit or scope shares its line, which says the step of the
  newest that has one and has not ended. A session's steps are those of a run
  opened since it was last registered, since the step machine was turned on for
  its recorded check and since the kill switch was released; it has none once
  its worktree's newest run is of another branch.
  Where that newest session's run was opened while another session was in its
  worktree that is not one of the unit's open ones now, what the unit is doing
  is unknown. A worker whose process has ended is said to have ended, never to
  be at its last step. A point is said to have stopped once a step that stops
  it has failed or halted. A session marked as done has no line unless it is
  not known to have ended and the newest run in its worktree, of its branch and
  opened since it was last registered, is at a point that is neither closed nor
  stopped. A session is the program's
  when its row, or the nearest of its owners that names a program, names this
  one; one whose program is unknown is on every program's panel, and its unit's
  line says so when no session of it there has a known one.
- **A waiting item** is an open question, one line each, or a prompt, question,
  result, failure, raised request or due follow-up in the operator's inbox, or
  pushed to them, not yet read or answered; a permission prompt waits until it
  is answered or its session ends. The request items raised about one request
  share a line, by its id and with none of its words; the repeated reminder of
  all that are overdue has a line of its own. A message passed on to a session
  that works on its request has none: one the operator owns is pushed to them.
  News of a request, such as its outcome or a missed date, waits once a push is
  owed for it: until then it is for a session to show, and has no line here.
  An item whose owner is no live session, a session whose process has ended, or
  a role none holds, is the operator's here. An item is of the program it names,
  else of its sender's, else of the session's that owns it, and of every program
  when none is known. A question a session put to the operator stays when that
  session has ended; one only on a session's screen goes with that session, and
  one of a permission prompt goes with the prompt unless a session shows it. A
  question's line starts with "A question for you".
- **A ready pull request** is one whose newest `readiness` inbox item is open
  and names the commit found ready. One that names no commit is not known to be
  ready, nor is one whose repository's name reads as a credential, which is not
  shown. Another program's record counts here only when it is closed and the
  newest of all: an open one of another program, also one opened again since,
  leaves this program's line as its own record gives it.
- **An unknown line** stands where the session path or the question records do
  not decide on this machine or the kill switch is thrown, where a worker's row
  is one a trial kept, where an item is with a session not known to run, where
  a worker's prompts do not reach the store, and where nothing records which
  pull requests are ready.

A program whose records are whole and hold nothing has no lines.

## Who writes the lines the panel shows

`LINES_FROM` in `scripts/mc-panel.sh` decides:

- `shell`, the shipped value: the panel shows the sessions, counts and health
  checks the shell reads, and never asks the core.
- `core`: the panel shows the core's lines in their place, with no session,
  scope, count or health line. The cards, their order and their colours are
  the same.

With `core`, the panel says that what is going on is unknown, and why, when
the core's program is missing, is older than the panel, does not answer in
time, fails, answers in another form or cannot read its records. It never
says that nothing waits, or that nothing is in progress, beside an unknown
line of that kind. Lines read earlier in the session stay, each with the time
it was read, under words that say they are from the last read. The panel never
downloads the core's program.

The drawn panel also holds these lines against its last look at the pull
requests. One of the operator's own the core names ready that is a draft
there, has no green check or no review of its head, or has open threads is
shown as not known to be ready; so is one waiting on the operator's review
that is a draft, one that is in neither list when both are whole, and a line
that names no pull request. Where a pull request needs the operator for
something else, the panel says so and never that nothing waits. Where that look
is missing, is old, is of no known age or left some out, it says that whether
one, or another beside those it shows, needs the operator is not known; so it
does of the operator's own beside an unknown line of what waits or is ready.
A long list of units is cut, and says so; an unknown
line never is. A line that takes more than one row goes on indented.

The text and line forms do not make that comparison. The text form lists at
most five lines of each part and five of what is unknown of it. The line form
sums the lines up and gives no time. Where the core has no line of what waits
or is ready, known or unknown, both say that whether a pull request needs the
operator is unknown. Both keep the pending wakes and the budget's rung.

## Before the value changes

In this order:

1. A released core has the `panel` command.
2. Tasks 10.1 and 13.2 are live, so the session path, the step machine and
   the question records decide.
3. The title of each unit is recorded, and read through `panel.Unjoined`.
4. A `readiness` inbox item is written per pull request ready to merge: its
   target `<owner/name>#<number>@<commit>`, its body the title. It is closed
   (`answered`) once the pull request has landed or is no longer ready, and
   written anew for a new commit. `panel.Unjoined` then says readiness is
   kept.
5. The worktree of each session the shell launched is recorded, by which a
   unit's steps are found, and so are its permission prompts.
6. The process of each worker the core launched, and of each mission control,
   is recorded, by which it is known to run.

The change of the value also changes the paragraph on health lines in
`docs/mission-control.md`, the tests that hold the shell's lines
(`tests/test-mc-panel.sh`, `tests/test-mc-panel-health.sh`,
`tests/test-mc-panel-registry.sh`, `tests/test-mc-panel-cost.sh` and
`tests/test-mc-panel-core-lines.sh`) and the one that sets the value itself
(`core/cmd/planwright/panel_test.go`).
