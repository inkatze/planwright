# The shadow hook

While the core's decision engine is in shadow, it runs beside the shell
guards and decides nothing: at every tool call it works out what it would
answer, writes that to its decision log, and says nothing to the harness. The
shell guards still decide every call, so no session's permission outcome
changes, save one: once the question check's live switch is on, a question
bound for the operator that fails the check is returned to its session (see
[The question check](#the-question-check)). The log is what a later go-live
is judged on (core-rewrite REQ-H1.14), and the engine answers only once its own
live switch is on ([The engine's switch](#the-engines-switch-and-the-kill-switch)).

## Where it is registered

`hooks/hooks.json` registers one entry, `scripts/core-shadow-hook.sh`, on these events:

- on `PreToolUse` for every tool, beside the existing guards;
- on `PermissionDenied`, the harness's event for a call its auto-mode
  classifier refused;
- on `PostToolUse` for the selector alone, which hands over the operator's
  answer ([The operator's answers](#the-operators-answers));
- on `UserPromptSubmit` and `Stop`, which hand over each message a session
  receives and the end of each turn, for
  [the request ledger](request-ledger.md).

`hooks.json` reaches every session the plugin is loaded in, so every session
type gets the hook once: a headless worker, a tmux session, a tower, a mission
control and a subagent. The settings profiles under `config/` add guards of
their own and must not register it a second time
(`tests/test-core-shadow-hook.sh` holds both).

## What the entry script does

`core-shadow-hook.sh <event>` hands the hook payload to
`libexec/planwright hook <event>` and then exits 0, with nothing on stdout but
the one refusal below and, at a turn's end, the ledger's one line, whatever
the executable did:

- It runs the launcher with `PLANWRIGHT_CORE_NO_FETCH` set, so a tool call
  never waits on a download. Until a verified executable is installed (the
  plugin version's, or an older one the launcher runs in its place), the call
  is skipped with a warning on stderr naming the command that installs it,
  `libexec/planwright --version` (see [delivery.md](delivery.md)), and
  proceeds.
- It drops whatever the executable prints on stdout, so no decision can reach
  the harness, except a single line holding a `PreToolUse` refusal printed by
  an executable that exited 0: the question check's return of a question, or,
  once the engine's switch is on, the engine's own refusal. The
  line must be exactly the refusal's fixed opening, a reason holding no quote
  or backslash, and its fixed close, so no key can follow the refusal's own.
- Any failure goes to stderr with its exit code, and the entry still exits 0.
  An older installed executable that does not know the `hook` verb exits 2,
  which the harness would read as a refusal of the call.

The launcher stops an executable still running a short grace past
`core_hook_time_limit` and denies the call, and the entry drops its answer.
The executable ends first: from the call's start, the engine's decision and
the question check's rules read share one `core_hook_time_limit`, the read
stopping short of it by one write's wait on the store's lock
(`core_store_busy_timeout`, at most half the limit) so the call's log writes
keep their time, and the whole call, its store writes included, ends a
margin inside the launcher's grace. The launcher reads the limit from the defaults file alone, so a limit
raised in another layer is cut at the default's bound.

## What a logged decision holds

Each call adds one line to `decisions.jsonl` in the store (a question call
adds a second, below, and so does a shell or file-tool call, the sandbox
profile's `sandbox` entry; each guard run through `planwright guard` adds its
own `shell-guard` entry), indexed by the
store's `decisions` table. An entry is written before the slice it logs counts
the call in its own trial. Beside the outcome, tier, class and reason, an
entry carries:

- `digest`: the digest of the decision's inputs (the session's row, the tool,
  its input, the working directory, the resolved write targets, and, for a
  message or a thread reply, how its addressees were placed and who has posted
  in the thread);
- `call`: the digest of the call alone: the session's type, the tool and the
  input the engine judges, without a shell call's description and limits. Two
  sessions of one type making the same call share it, in any directory. The
  index holds it too;
- `path`: on an engine refusal outside the floor, where the act goes instead,
  as `kind:name`;
- `session` and `tool_use`: the harness's own ids for the session and the
  call, which is how the report matches a decision to what the session
  recorded;
- `kind`: the session's type. A session with a row in the store is logged as
  its row's type. Until launches write rows, the type is read from what marks
  the session on the host: the payload's `agent_id` (a subagent), the
  tower's session mark under the fleet home (a tower, or a mission control),
  `PLANWRIGHT_SESSION_BACKEND=stream-json` (a headless worker), a launch
  handle (a tmux session). A session nothing marks is logged with no type.
  The marks only label the entry: the engine still gets no row for such a
  session, and asks.
- `floor`: set when the engine allowed a call the floor holds. The hook asks
  the floor apart from the engine, so a build whose own floor tier is broken
  still marks it;
- `uncounted`: on the sandbox profile's entry, why the call is no difference in
  its window (`unread: ` and what could not be worked out).

A write is judged by where it lands, so the hook resolves each write target
through its links before the engine sees the call. A target it cannot follow
(a link to nothing, an unreadable directory) stays unresolved, which the
engine asks about.

A payload that cannot be read, or is longer than the hook reads, is logged as
an ask of class `unreadable`.

## The question check

An `AskUserQuestion` call, the selector a session asks the operator through
or mission control relays, also passes the question check
(`core/internal/question`, core-rewrite REQ-E1.11). It applies the rules of
`doctrine/interaction-style.rules` whose test arm names
`core/internal/question/question.go`, read from the installed planwright
root through `scripts/rule-block.sh`, so a change to the block changes the
check. Its entry sits beside the engine's for the same call, with event
`question`, tier and class `question-check`, outcome `allow` or `deny`, and
the reasons a refused question is returned with, credentials redacted. A check that cannot read its
rules logs an `ask` naming why, and while live returns every question. A block
naming a rule this build has no judge for is judged by the rules it knows, the
unknown one named in the entry, and keeps the check in shadow: it holds
nothing and feeds no window. Whichever of these an entry would hold, a text
over a fixed size, which could use up the hook's time limit to redact, is
replaced whole by a note of its length. The report does not count these
entries.

What each rule reads:

- *Identifiers*: a requirement's, a decision's or a task's, `task 5.2` and
  `tarea 5.2` alike, in code as well. Several tasks are named by a decimal
  number, a range or a list, `tasks 5 and 6`. Numbers joined by a dash, `to`,
  `through` or `or` are a range; those joined by a comma, `and` or `&` are a
  list. Three kinds of number are amounts and name no task:
  - A percentage, where the sign or the word ends its word.
  - A number of thousands, `10,000`; in a range after `tasks`, `tareas` or
    `cada tarea`, at either end. A dot marks thousands only after `tasks`,
    `tarea` and `tareas`, and at a range's second end only after `tareas` or
    `cada tarea` and a whole number.
  - A number before a unit: a range or a decimal number after `tasks`, a number
    or a range after `each task`, `every task` or `cada tarea`, a number after
    `la tarea` or `esta tarea`. The units are those of time (`ms`, `min`, `mins`
    or a whole word), `KB`, `MB`, `GB` and `TB`, `times`, `attempts`, `tries` and
    `retries`; after `tasks`, `at a time` too. After one task a unit in the
    singular counts after the number 1 or a hyphen, `each task 10-minute`;
    `attempt` counts after 1 alone, `min` after a space needs `tarea` or 1, and
    the English `time`, `try` and `retry` never count.
  The Spanish words for these count alike. After the English `task`, an amount
  that a line break cuts is none, a percentage too.
- *Section tags*: bracketed text holding a letter or a digit, save a markdown
  link's text, a checkbox and brackets in code. Brackets around a code span are
  a tag; those inside one are code.
- *Asks*: question marks that end a sentence, save those in a link's address, in
  code or closing a quoted title. A markdown link's address is one, and so is a
  path holding a slash whose question mark opens a query with an equals sign,
  `/list?&page=2`; an ASCII question mark right before a letter or a digit is
  read as a link's too. A quoted title has its opening quote before it. Its
  question mark closes it only where the sentence plainly goes on after the quote
  on the same line, with a small letter after a space, a comma, a question mark
  or a letter that joins a Japanese quote; anywhere else it is an ask.
- *Consequences and limits*: every option has a description, which, in any
  language, states what it does not
  do or protect against with one of these words, or a contraction in `n't`: not,
  no, never, none, nothing, nobody, neither, nor, only, unless, except, without,
  cannot, but, until, still, limit, limits, limited; nunca, jamás, nada, nadie,
  ni, ningún, ninguno, ninguna, tampoco, solo, sólo, solamente, únicamente, sin,
  salvo, excepto, hasta, pero, a menos que, todavía, límite, límites, limita,
  limitan, limitado, limitada, limitados, limitadas. They count as whole words,
  with or without their accents, and not inside code. A limit in other words
  is returned as a missing one: the reason names the options and lists the words,
  so one rewrite is enough.

Code is a span within one line, with no space just inside its backticks, or a block
between two fences of backticks set at most three spaces in.

The check is logged always and holds a question only while its live switch is
on. Each question records the digest of the check's own package and of the
rules it was judged by as the switch's version; a different version, a changed
package or a changed block, returns the check to shadow, and a release that
changes neither leaves it as it was
([live-switch.md](live-switch.md#what-a-changed-check-is)). Once live, a
refused question is answered with a `PreToolUse` deny whose reason tells the
session to rewrite it, and is never shown to the operator. Once that answer is
written the executable exits 0 whatever else failed in the call, naming the
failure on stderr, so the entry passes the answer on.

## The operator's answers

The core writes the operator's answers and approvals itself, from what the
harness hands the hook (`core/internal/records` over `core/internal/store`):
the question a selector is about to show, and the answer given there. No
command takes either as an argument.

- **An answer record** holds the operator's words with credentials masked, the
  time, the question's id and digest, the session that asked and the one it was
  given in. It is delivered once, to the session that asked, or, while
  [the request ledger](request-ledger.md) is on, to its successor when that one
  takes over first. A question another session asked is recognised only when the
  selector shows it exactly as it was recorded, its header, options and
  descriptions included. One a session shows for itself is answered there alone,
  whatever another session shows.
- **An approval record** is written only when the operator picks the approving
  option of such a question. It names the act, its target, the commit and the
  digest of the text the question was opened for, answers for one act unless it
  carries a scope with an expiry, and any other answer writes none.

A session that needs an approval runs `planwright approval ask` with the act,
its target, and the commit or the file holding the text the act sends. The
core words the question itself, showing that text whole, and prints it with
the id the approval record will have. The question is then shown to the
operator exactly as printed, by the asking session or one it hands it to. The
question shows no comments file, so a review's record answers only for a
review with none.

A record is written only from a question the harness showed, in a session a
person started, by a hook the harness started: the core reads the processes
above the hook and records nothing unless they are the registered command's,
directly under the harness. The engine's floor denies a session's own call to
`planwright hook` or to the entry script; until the engine's switch is on, that
denial stops no call: it is logged, and makes the sandbox profile's trial
unclean where that profile would have run the call. An answer in a launched session or from a
subagent writes none. The thrown kill switch stops the records.

Once the switch is on, the questions a worker's permission prompt holds are
stored as open when the prompt is raised. A prompt with a question that cannot
be read, is there twice or holds a credential stores none, nor does one raised
while the switch is off or under the id of a pruned prompt whose questions were
stored; its owner answers it as any other. A prompt pruned with a question
still open withdraws it. Once the operator has answered every question of a
prompt, their answers are what the prompt is answered with.

Their switch, `approval-records`, is off when merged. Until it is on the hook
writes no record: its trial counts each of the operator's answers, and one it
could not have read makes the window unclean.

## Routine classes

The engine allows with no prompt the calls a routine class names: read-only
`git` and `gh`, writes landing in the session's worktree or scratch
directory, planwright's own record scripts and record verb, the project's
checks run from its worktree, replies on a thread only automated reviewers
have posted in, and questions to the operator (core-rewrite REQ-E1.1). The
classes are data, in `config/routine-classes.json`; a `routine-classes.json`
in the core's data home (the directory holding its store) replaces it whole,
which is how an operator tunes them without a code change. A thread reply
matches only once the hook reads who has posted in the thread, which it does
not yet, so today no reply matches.

The floor judges every call first, so no class can allow one of its acts. A
class entry the floor holds or may hold is refused when the file loads, and so
is a `git` command listing `--output`, `--output-directory`, `--ext-diff` or
`--textconv`, or a prefix of one: a `git` call using one matches no class. An
option that takes a value never takes a following word that starts with `-`. A
file that does not load (malformed, or naming a refused entry) leaves the last
good policy, kept in the store, in force; the hook call then fails with the
reason on stderr, still deciding and logging under the kept policy. The hook
keeps a new policy last, after the call's answer and its log entry; a go-live
check judges the policy but never keeps it. A shell call matches only as
literal words, commands joined by `&&` or newlines, with no expansion,
redirect, assignment or pipe, and every command in it must match. A command
past a parsing limit matches no class. An allowed
call is logged with tier `parser` and the class as its class.

The same tier returns to its session a question bound for the operator that
holds a command (a fenced block tagged sh, bash, shell or console, or
untagged, or a code span that reads as a command with
an argument) the floor does not hold for the asking session: the session can
run it itself. A question whose commands cannot be worked out, a code span past
a parsing limit included, is returned too. The refusal carries its path,
`session:<kind>`, as every engine refusal outside the floor does (core-rewrite REQ-D1.16).
The commands are read in `core/internal/questioncommands`, apart from the
question check, so a change there leaves that check's trial as it was.

## The engine's switch and the kill switch

The engine is a slice of its own, `engine`, with a `permission` switch that is
off when merged ([live-switch.md](live-switch.md)). Every decision from a
session of a known type goes into its shadow record, an allow of a floor act
marking the window unclean, and the version it records is the digest of the
engine's own package and of the routine policy, so a change to either returns
the engine to shadow. A change to the floor, to this hook or to what the floor
reads a call with restarts its trial and would leave a live switch on; the
rest of what it decides through (the parser, the routine classes' matcher and
the reader of a question's commands) is not counted ([live-switch.md](live-switch.md#what-a-changed-check-is)). A call
that could read no policy records nothing there, and its engine is not live.
Once the switch is on for a session's program the hook answers the harness
with the engine's decision, allow, deny or ask; a question the question check
returns is answered in its place. A switch turned on for other engine code or
another policy counts as off for this one. The entry script still passes on only a
one-line refusal, so until its go-live task widens that, only the engine's
denials reach the harness.

The kill switch returns every session to the shell path in one act
(core-rewrite REQ-H1.3): `planwright kill-switch throw --approval <record>
--commit <sha>` throws it, and `reset` returns it, each only on an operator
approval record naming that act (`kill-switch-throw` or `kill-switch-reset`),
target `core` and the commit; `status`
prints it. Each needs a store that already exists: none makes one, and each
exits 1 without it. Thrown, the engine stays in shadow whatever its switch
says and the floor still denies in the log. A kill switch that cannot be read
counts as thrown. The registry, lock and rule calls go back to their shell bodies, and
no call sets off the core's turn ([sessions](sessions.md)).

`planwright guard <name> -- <command>` runs a shell guard on the hook payload
and logs its answer beside the engine's for the same call, at event and tier
`shell-guard` with the guard's name as class, an entry the shadow report
does not count as a decision. While the engine is live the
guard only logs and blocks nothing (core-rewrite REQ-D1.13); in shadow, with
the kill switch thrown, when no routine policy could be read, or when the core
fails before it can tell whether the engine answers, the guard's own answer is
passed on. The guard reads the whole payload, past the length the engine
judges, and runs on what was read when the rest cannot be. Its answer goes out
before the log is written, so a log write that fails changes no answer. No
hook routes a guard through it yet.

## The core's turn

Once a `PreToolUse` call has its answer, it may set off the core's turn, a
detached process the call does not wait for, when one is due and the kill
switch is not thrown ([sessions](sessions.md#the-cores-turn)). While the session
path is in its trial that turn touches no worker: it looks, and logs what it
would collect. A turn that cannot start is named on stderr and changes no answer.

## Service mode

Once a call is answered and logged, the hook does one more thing for [service
mode](service-mode.md), inside what is left of its time limit: with that switch
on it records the session's root and, with no live daemon serving, takes the
inbox's turn; with it off it compares its decision with a serving daemon's.
Taking the turn, it reads service mode's settings through a snapshot of their
own, `settings-service/` in the store's directory. What goes wrong there is a
note on stderr and changes no answer.

## The sandbox profile's shadow

A shell call, and a call of a file tool (`Write`, `Edit`, `MultiEdit`,
`NotebookEdit`), also gets the sandbox profile's would-be decision
([sandbox.md](sandbox.md)), logged beside the engine's entry with event
`sandbox`, tier and class `sandbox-profile`. The profile's switch is never
asked here and nothing reaches the harness: this is its shadow record, which
Task 7.1's go-live waits on.

- **Who it covers.** A headless worker, a tmux session and a subagent are
  judged under the worker's profile (a subagent runs in its parent's process,
  and the worker's is the kind that writes most); a mission control under
  its own. A tower launches under none, so its calls are logged `none`.
- **A shell call** of a covered session is `allow`: the profile runs it in
  the sandbox with no prompt. A write the OS would refuse inside it (one the
  deny list holds, or outside where the kind writes) is named in the reason,
  never taken as the call refused, since the rest of the command still runs.
  The hook reads the session's repository from the files git keeps, without
  running git; the session's scratch is not known there, so a write outside
  the worktree is named refused only when the deny list holds it.
- **A file-tool write** the profile's rules over the core's state hold is
  `deny`; any other is `none`, left to the session's settings.
- **The window.** Each call of a session of a known type adds one input to
  the profile's window. The profile is a `permission` slice, so its window is
  unclean when it would have allowed a floor act: a shell call it allows
  in which the floor is sure of one, the entry's `floor` field naming it. One
  whose act the floor cannot work out is no such fault: the entry's `uncounted`
  field says so, and the call is kept for a review the window waits on
  ([live-switch.md](live-switch.md#what-a-window-leaves-uncounted)). A
  floor act the hidden credentials would make fail still counts: the window
  judges what the profile allows, not what the OS would leave of the act.
  The check's version is the digest of the profile's own package, and the
  window is keyed on the floor's, this hook's and those of what the floor reads
  a call with too, so a release that changes one of them restarts it, clean or unclean, and one that does not leaves it
  open. A session of no known type is logged and feeds no
  window.

The shadow report reads only the engine's entries, so these neither add to
its counts nor fail it.

## A call the harness refused

On `PermissionDenied` the hook decides the refused call again. When the
engine's verb tier allows it (the call runs one of the core's own verbs) it
writes an entry with event `permission-denied`, tier `harness`, the verb, the
session, and the harness's reason with credentials redacted (core-rewrite
REQ-E1.13). For a session whose kind is known, the entry also counts a
refusal of that verb for its kind in its program: the first of a spell raises
a failure record for the operator, and `planwright doctor failures` prints it
until the verb next succeeds for that kind there. A refusal of any other call
writes nothing. The engine offers no
verbs yet, so today no denial writes an entry.

## The store and the settings

The store sits beside the installed executable, at `store/` in the launcher's
data home (see [delivery.md](delivery.md)); `--store <dir>` names another. A
build that is not a release refuses a store under the operator's Claude
directory, so a development build cannot write the live log.

The hook reads `core_store_busy_timeout`, `core_hook_time_limit` and
`core_snapshot_keep`. The shared resolver is too slow to run at every tool
call, so one round of it is kept in a file under the store's `settings/`
directory, per planwright root and per repository, and read from there for an
hour. A changed setting therefore reaches the hooks within the hour; removing
the `settings/` directory applies it at the next call. The file is read only
when it is the user's own, complete and not from the clock's future.

## The report

```sh
libexec/planwright shadow report --store <dir> [--root <dir>] [--events <dir>] [--window <duration>] [--until <time>]
```

`--root` defaults to `PLANWRIGHT_ROOT`, which the launcher sets; the
executable run directly needs one or the other. A `--store` that holds no
store is refused rather than created. The report reads the tool-call
decisions the hook logged in the window (default: the `core_replay_window`
setting; other entries in the log, a live switch's flips among them, are not
counted) and prints tab-separated rows:

- `code` (the executable's version and revision), `window` (its start and
  end) and `setting` (the window setting's value and where it came from).
- `decisions`, then one `type` row per session type with its count, `untyped`
  and, when any type logged nothing, one `unseen` row naming those types,
  comma-separated. A window that will decide permissions needs every type
  seen.
- `floor-disagreement` rows first of the listed decisions: an allow of a call
  the floor holds, or an allow of a call a hook refused. Any one fails the
  report (exit 1).
- `stricter` rows: a refusal of a call the session ran. Listed, never a
  failure.
- `looser` rows: an allow of a call a person or the session's own settings
  refused.
- the totals, with `unrecorded` counting decisions it had nothing to compare
  with, and one `harness-refused` row per session kind, program and verb.

`--events` names the stream-json home, the directory holding one directory of
`events.jsonl` per session, where each tool call's permission outcome is
recorded. Sessions of other kinds record no such outcome, so their decisions
count as unrecorded, as every decision does without `--events`. The record
says a hook refused a call, never which guard or why, so every allow of a
call a hook refused is counted against the floor.

## The speed check

The hook's slice for the comparison harness ([comparison.md](comparison.md))
holds that on calls the worker's policy guard passes, the entry and the guard
both say nothing, and the entry's call is no slower. With no executable
installed the entry only warns, so the slice has nothing to time in the
repository as checked out. It is kept under
`tests/fixtures/core-shadow-hook/shadow-hook/`, and
`tests/test-core-shadow-hook.sh` builds the executable, installs it in a
staged tree, copies the slice to that tree's `core/compare/` and runs `check`
there. The check therefore times the real decision and its log write, on
every platform the shell suite runs on.
