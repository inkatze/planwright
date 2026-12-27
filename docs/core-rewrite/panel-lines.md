# The panel's lines

The core writes the mission-control panel's status lines from its own
records (`core/internal/panel`): one plain line per open unit of work, one
per item waiting on the operator and one per pull request ready to merge,
each ending with the date and time its record was last read. Where its
records do not tell the whole of one of these, a line says so. They change no
decision, so they are not a slice and have no live switch.

## The command

`planwright panel --program <name>` prints the lines and exits 0:

```text
format<TAB>1
waiting<TAB><text>
ready<TAB><text>[<TAB><owner/name>#<number>]
unit<TAB><text>
unknown<TAB>waiting|ready|unit<TAB><text>
```

It changes no record and never creates or migrates a store. When it cannot
write the lines it prints none and says why by its exit code:

| Exit | Why |
| --- | --- |
| 1 | a record cannot be read |
| 2 | a usage error |
| 3 | there is no store |
| 4 | the store is of another version |
| 5 | another process holds the store |
| 6 | other accounts can reach the store |

What waits on the operator comes first, then what is ready to merge, then the
open units. Text from a record is one line, cut to a length, with nothing
unprintable in it and credentials masked. A session's name in it reads "a
session" where the name has a hyphen and a digit, or two hyphens; another
cannot be told from words.

- **A unit** is named by its title and says the step it is on. Without a
  title it is "a task of the ... spec" or "a one-off change". Without a
  record of its steps, or while the step machine does not decide, what it is
  doing is unknown. Every open session of the
  unit or scope shares its line, and only steps recorded since a session
  began are its own. A worker whose process has ended is said to have ended,
  never to be at its last step. A session is the program's when its row, or
  the nearest of its owners that names a program, names this one; one whose
  program is unknown is on every program's panel, and says so.
- **A waiting item** is an open question, one line each, or one of the
  operator's inbox items not yet read or answered; a permission prompt waits
  until it is answered or its session ends. An item whose owner is no live
  session, or a role none holds, is the operator's here, and a question stays
  when the session that asked it has ended. A question's line starts with "A
  question for you", so its words cannot read as another line.
- **A ready pull request** is an open `readiness` inbox item that names the
  commit found ready. One that names no commit is not known to be ready.
- **An unknown line** stands where the session path or the question records
  do not decide on this machine or the kill switch is thrown, where a
  worker's row is one a trial kept, where a worker's prompts do not reach the
  store, and where nothing records which pull requests are ready.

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
requests. One the core names ready that is a draft there, has no green check
or no review of its head, has open threads or is no longer open is shown as
not known to be ready. Where a pull request needs the operator for something
else, the panel says so and never that nothing waits.

The text and line forms do not make that comparison. The text form lists at
most five lines of each part, and both keep the pending wakes and the
budget's rung.

## Before the value changes

In this order:

1. A released core has the `panel` command.
2. Tasks 10.1 and 13.2 are live, so the session path and the question records
   decide.
3. The title of each unit is recorded, and read through `panel.Unjoined`.
4. A `readiness` inbox item is written per pull request ready to merge: its
   target `<owner/name>#<number>@<commit>`, its body the title. It is closed
   (`answered`) once the pull request has landed or is no longer ready, and
   written anew for a new commit. `panel.Unjoined` then says readiness is
   kept.
5. The worktree of each session the shell launched is recorded, by which a
   unit's steps are found, and so are its permission prompts.
6. The process of each worker the core launched is recorded, by which it is
   known to run.

The change of the value also changes the tests that hold the shell's lines:
`tests/test-mc-panel.sh`, `tests/test-mc-panel-health.sh` and
`tests/test-mc-panel-core-lines.sh`.
