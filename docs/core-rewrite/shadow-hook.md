# The shadow hook

While the core's decision engine is being built, it runs beside the shell
guards and decides nothing: at every tool call it works out what it would
answer, writes that to its decision log, and says nothing to the harness. The
shell guards still decide every call, so no session's permission outcome
changes, save one: once the question check's live switch is on, a question
bound for the operator that fails the check is returned to its session (see
[The question check](#the-question-check)). The log is what a later go-live
is judged on (core-rewrite REQ-H1.5).

## Where it is registered

`hooks/hooks.json` registers one entry, `scripts/core-shadow-hook.sh`, twice:

- on `PreToolUse` for every tool, beside the existing guards;
- on `PermissionDenied`, the harness's event for a call its auto-mode
  classifier refused.

`hooks.json` reaches every session the plugin is loaded in, so every session
type gets the hook once: a headless worker, a tmux session, a tower, a mission
control and a subagent. The settings profiles under `config/` add guards of
their own and must not register it a second time
(`tests/test-core-shadow-hook.sh` holds both).

## What the entry script does

`core-shadow-hook.sh <event>` hands the hook payload to
`libexec/planwright hook <event>` and then exits 0, with nothing on stdout but
the one refusal below, whatever the executable did:

- It runs the launcher with `PLANWRIGHT_CORE_NO_FETCH` set, so a tool call
  never waits on a download. Until a verified executable is installed (the
  plugin version's, or an older one the launcher runs in its place), the call
  is skipped with a warning on stderr naming the command that installs it,
  `libexec/planwright --version` (see [delivery.md](delivery.md)), and
  proceeds.
- It drops whatever the executable prints on stdout, so no decision can reach
  the harness, except a single line holding a `PreToolUse` refusal printed by
  an executable that exited 0: the question check's return of a question. The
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
profile's `sandbox` entry), indexed by the
store's `decisions` table. Beside the outcome, tier, class and reason, an
entry carries:

- `digest`: the digest of the decision's inputs (the session's row, the tool,
  its input, the working directory and the resolved write targets);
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
  still marks it.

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
the reasons a refused question is returned with. A check that cannot read its
rules logs an `ask` naming why, and while live returns every question. A block
naming a rule this build has no judge for is judged by the rules it knows, the
unknown one named in the entry, and keeps the check in shadow: it holds
nothing and feeds no window. The report does not count these entries.

The check is logged always and holds a question only while its live switch is
on. Each question records the digest of the check's own package and of the
rules it was judged by as the switch's version; a different version, a changed
package or a changed block, returns the check to shadow, and a release that
changes neither leaves it as it was
([live-switch.md](live-switch.md#what-a-changed-check-is)). Once live, a
refused question is answered with a `PreToolUse` deny whose reason tells the session to rewrite it, and is
never shown to the operator. Once that answer is written the executable exits
0 whatever else failed in the call, naming the failure on stderr, so the
entry passes the answer on.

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
  whose floor check names any kind, the entry's `floor` field naming it. A
  floor act the hidden credentials would make fail still counts: the window
  judges what the profile allows, not what the OS would leave of the act.
  The check's version is the digest of the profile's own package, so a release
  that changes that package restarts an open clean window and one that does
  not leaves it open. A session of no known type is logged and feeds no
  window.

The shadow report reads only the engine's entries, so these neither add to
its counts nor fail it.

## A call the harness refused

On `PermissionDenied` the hook decides the refused call again. When the
engine's verb tier allows it (the call runs one of the core's own verbs) it
writes an entry with event `permission-denied`, tier `harness`, the verb, the
session, and the harness's reason with credentials redacted (core-rewrite
REQ-E1.13). A refusal of any other call writes nothing. The engine offers no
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
