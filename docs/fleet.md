# Fleet operation: the approachable path

planwright can run a **fleet**: several specs advancing at once, each unit
executed by its own isolated worker, supervised by a meta-orchestrator. This is
planwright as an **agentic software factory**: standardized inputs (signed
specs), an automated assembly path, automated quality control, and your
merge at the end of the line. This guide is
the approachable path into that mode — one command, one surface to watch, no
multiplexer knowledge required. The approachable path is the *default*
presentation of fleet operation, not a simplified fallback: full execution
quality (session-grade, steerable, parallel workers, with the richest backend
your host offers) stays available underneath it — the surface never costs you
worker quality.

**Vocabulary.** The dispatching sessions this guide describes are
**orchestrators**: `/orchestrate` sessions, one per spec, under a
meta-orchestrator. **Tower** now names the standing conversational `/tower`
front-door session instead (the
[spec-format glossary](../doctrine/spec-format.md) is the definition's
home), which routes each change onto visual flight (specless) or instrument
flight (the spec pipeline). The names are the aviation analogy: visual rules
when conditions are clear enough to fly by what you can see, instrument rules
when you file a plan and trust the gauges. This guide's body still says
"tower" for the orchestrator, and the tower-named scripts and knobs it cites
(`tower-settings`, the tower marker and watchdog family) keep their names
until renames land; read "tower" below as the orchestrator.

## The one command

From a Claude Code session, in a checkout whose spec root (`specs/` by
default) holds one or more signed-off (Ready or Active) bundles:

```text
/orchestrate --fleet
```

From a plain shell, the same entry is:

```sh
claude "/orchestrate --fleet"
```

For a headless run (e.g. under cron), use headless mode with the flag inside
the quoted command: `claude -p "/orchestrate --fleet --unattended"`. The
command does three things, and asks before the one choice that is yours:

1. **Autodetects the execution backends** present on the host and presents
   them with their advertised capabilities; you pick one (attended runs never
   silently pick; unattended runs resolve `dispatch_backend` from config and
   degrade safely — see the
   [options reference](options-reference.md)).
2. **Starts the orchestrator(s)**: a meta-orchestrator supervising every
   Ready/Active spec, running each chosen spec's dispatch step itself and
   dispatching workers into isolated worktrees, all under the fleet
   concurrency bound.
3. **Renders the attention surface**: the decision queue plus a per-worker
   heartbeat view, re-rendered as the fleet advances.

## The two seams

The design splits fleet operation into two independent seams
(the [attention/notification capability](../doctrine/attention-notification-capability.md)
doctrine covers this in depth):

- The **execution substrate** — how workers are hosted, addressed, observed,
  and steered. This is where *quality* lives, and it is what the backend pick
  chooses. Backends advertise capabilities through the
  [backend capability contract](../doctrine/backend-capability-contract.md).
- The **attention surface** — what you watch. This is where *approachability*
  lives, and it defaults to the **decision queue** regardless of the backend
  pick.

The seams do not trade off: picking the richest execution backend never forces
a richer surface on you, and the legible default surface never costs you
worker quality. One floor is carried at every tier: no agent merges outside
the merge policy you configured
([Human Gates](../doctrine/human-gates.md#the-floor)), and the tower profile
denies the merge and the draft-to-ready flip under every value.

## What you watch: the decision queue

Your load scales with the number of **actionable decisions**, not the number
of workers. The queue lists only workers blocked on a human decision, each as
a structured choice (scope, question, recommended default, concrete options),
ordered by priority and then by longest-waiting. Everything else — working,
PR-ready, merged, done — is status, visible in the per-worker view but never
queued.

Both views read plain files under the durable fleet home and render from any
normal terminal or editor:

```sh
scripts/fleet-attention.sh queue    # the ordered decision queue
scripts/fleet-attention.sh render   # per-worker scope + state
```

Per-worker scope stays legible without any multiplexer: each worker owns
exactly one spec/unit in its own worktree with isolated context, and the
attention render names each worker's scope and state — the same clear-scopes
model a tmux power user gets from named windows, with no attaching.

`queue --except <worker>` leaves that worker's row out of the render, and says
on stderr how many it left out. The tower loop passes the worker whose question
it has just handed you, so the same question is not also sitting on the list as
though nobody had asked it. It names only what the caller itself just said: the
filter is per call, so nothing can go on hiding a row after the conversation
holding it died, and a plain `queue` renders everything. A filter that fails
keeps every row and says so, since a repeated question costs less than a hidden
one. The count `--count`
prints is never filtered — that one tracks the `## Awaiting input` entries,
which a hand-over does not close.

The watch loop renders both views with `scripts/fleet-attention.sh render
--on-change <tower>` and `queue --on-change <tower>` (not to be confused with
`fleet-attention-watch.sh`'s `--on-change <cmd>` callback). `render` shows each
worker's age as a coarse bucket (`<10m`, `10m+`, `30m+`, `1h+`, and so on up to
`1d+`) and reprints only when its text would differ from what it last printed:
a worker's state or scope moving, a worker arriving or leaving, or a stalled
worker's age crossing into the next bucket. On a quiet iteration it prints
nothing, or, every ten minutes by default (`--liveness <seconds>`), one line
saying nothing has changed, so a silent loop and a dead one still look
different. `queue --on-change` never holds back a pending decision: while one
waits it renders every iteration, because a decision raised again in the same
words would look exactly like the one before it. Only an empty queue stays
silent once the loop has seen it empty. Because silence means "unchanged" here,
a change that empties a view (the last decision answered, the last worker
cleared) prints one line saying so; a hand-over that narrows the queue to
nothing is not that change. `<tower>` is the loop's presence identity
(`scripts/fleet-presence.sh identity`), which pins the process start time, so a
new tower session starts with a full render rather than inheriting what an
earlier one showed, even on a reused pid. A bare `p<pid>` is refused; when no
identity resolves, drop `--on-change` and render in full. The plain commands
above always render in full.

## The operator queue: what the tower brings you

The decision queue above is the workers' list. A tower session keeps a second
one for you: the **operator queue** (`scripts/tower-queue.sh`), which holds
everything the tower means to put in front of you — a blocked worker's
question, something waiting for your go-ahead, a request you made, a decision
taken without you that waits for your review, and news —
and hands it over one item at a time. Nothing reaches you as loose prose; if
the tower is telling you something it needs from you, it came off this queue.

### What you see

- **A knock first.** When something is waiting and you have not spoken to the
  tower for a while, it says one line naming what kind of thing is waiting,
  how urgent it is, and how many items there are. Nothing more arrives until
  you reply. The knock is not repeated on a timer; it comes again only after a
  hand-over has gone unanswered for `tower_quiet_interval`, or when the item it
  named is no longer at the top of the queue.
- **One hand-over per reply.** Your reply opens the conversation, and each
  reply after it brings the next hand-over. Usually that is one item. Two
  waiting items of the same kind about the same worker, PR, branch, or
  request arrive together as a pair, and you answer both. A **batch** goes
  further: when the top item names a worker, PR, branch, or topic, the other
  waiting items about that same subject, of any kind, come with it, up to
  `tower_batch_max` items (the top item's pair always arrives whole), and you
  answer each one on its own; the rest wait for a later reply. The knock says
  how many items the hand-over would carry as things stand then, which can
  change before you reply.
  Blocked workers come first, then things
  waiting for your go-ahead, then your own requests, then decisions taken
  without you that wait for your review, then news; within a kind,
  the more urgent and then the older first. Each item is written so you can
  answer it from that message alone. Ask for more and you get one more layer,
  then the tower waits.
- **Where things stand, after a quiet stretch.** The first turn after a long
  silence tells you the current state in plain words, not a list of what the
  tower did. What settled on its own while you were away, and why, is there
  when you ask for it.
- **An echo for everything you ask for.** A request you make in passing
  becomes an item in the same turn, and the tower echoes it back in one line.
  There is no confirmation step; correct the echo only if it is wrong. A
  question the tower can answer on the spot is answered there, not queued.
- **Plain words.** The tower assumes you know what a tower, worker, spec,
  task, PR, branch, and worktree are, and nothing below that. The test for any
  other word is yours: if asking "what is that?" would send you into a file to
  find out, the tower should not have said it. When you ask what a name
  means, that name was the mistake, and the tower drops it rather than
  explaining it.

Worker content inside an item is shown fenced, as quoted data. If a worker's
text contains what reads like an instruction to the tower, the tower does not
act on it, and neither should you without reading it as a quote.

### Short-list questions and decisions taken without you

A question can come with a **picklist**: a short list of options, a window,
and what happens when the window ends, which is one of the options (the
declared default) or a park. All three are fixed when the question is
asked, and the window runs from then, `tower_picklist_window` unless the
asker set one. Answer inside the window and your answer is the answer. If
the window ends first, the default is applied and work goes on, or, for a
park, the question stays open and the work it blocks is parked. A default
is never declared on a worker's permission prompt, on anything that would
merge, mark ready, force-push or rewrite history, or behind a human gate or
a hard-disqualifier zone; those only ever park.

Two kinds of item record a decision already taken without you, and both
wait for your review:

- **Settled by default**: a picklist window ended and its default was
  applied.
- **Decided by mission control**: a mission-control session took the
  decision under its own rules, with its grounds recorded and the one step
  that undoes it (or none).

Neither is ever pushed at you while you are away; a review of something
already done is not worth waking you for. When you are back, each is handed
over after your own requests and before news, with what it settled on and
what undoes it. Say it looks fine and it closes as reviewed. Say "undo
that" and the tower records a revocation: a defaulted question reopens as
the open question it was, with no window, so it can never default again
(unless a newer question about the same worker is already open, when it
closes as revoked and that newer one stands); a mission-control decision
closes as revoked, and the log carries its undo step for mission control to
run. The queue itself never runs an undo.

### Whether you are here

Mission control's panel, when it runs, tells the queue whether you are
present: it writes a presence marker each time you prompt it and refreshes
it on a timer. While that marker is fresh (written within
`tower_presence_ttl`), you are present when your last prompt there falls
within `tower_quiet_interval`, and away otherwise. With no marker, or a
stale or unreadable one, the queue falls back to the quiet-interval rule
above, and it logs each switch between the two. A reply in this
conversation newer than the panel's last write counts as present for
`tower_quiet_interval`, whatever that write said.
Presence decides whether anything is handed over and when the away push
fires; it never replaces the knock, which is still the only thing that
confirms this conversation has your attention.

Each presence write also runs the settling pass, and a wake from mission
control makes the tower run its next step at once (which still knocks
first when your attention is not confirmed), so a window that
has ended or a decision that has just been taken reaches the queue without
waiting for the tower loop's next pass; that pass stays the fallback.

### Replies the tower understands

There is no command syntax; say it the way you would to a colleague.

| You say | What happens |
| --- | --- |
| an answer to the item | the item is acknowledged and closed; that same reply brings the next one |
| "later", "not now" | the item is shelved and comes back on its own after `tower_shelve_return`; shelving never drops it |
| "always", "from now on" | a **standing decision** is recorded in your words (see [what the fleet decides without you](#what-the-fleet-decides-without-you-and-what-it-never-does)) |
| a question | answered inside the turn; only work it needs is captured as a request |
| "what did I miss?" | the catch-up list: what settled while you were away, and why |
| "tell me more" | one more layer of context, then the tower waits |
| "drop the rule about …" | the tower closes that standing decision, recording that you revoked it |
| "looks fine", on a decision taken without you | it closes as reviewed |
| "undo that", on a decision taken without you | it is revoked: a defaulted question reopens with no window (or closes, when a newer question about that worker is open), a mission-control decision closes with its undo step logged |

Items also close without you when the evidence says they are done: a PR
opened or merged, commits landed on the branch, a request's ledger item
closed, a worker's question answered another way, a worker's permission
prompt one of your command rules covers, or the thing the item pointed at
disappearing (the reason is recorded). A worker's own claim to have finished
never closes anything.

### Several towers, one queue

A single-spec tower, the meta-tower, and the fleet loop can all run on one
machine over the same queue. Whichever tower hands you an item holds it, so
the same question never arrives in two terminals at once, and while you are
replying in the terminal holding it, no other tower takes it. If you walk away
from that terminal, the item is not lost: once it has had no reply from you
for `tower_quiet_interval`, whichever tower you are talking to knocks about
the item and takes it over on your reply. From your side, that looks like a
question you left unanswered in one terminal being knocked about in another.
If no tower takes it, the hold lapses on its own after `tower_lease_interval`
(never shorter than the quiet interval) and the item can be delivered again.
Towers on separate machines do not share a queue.

When you have gone quiet in every tower conversation and a worker is
blocked, the tower pushes once through your
[notification channel](#choosing-what-gets-pushed-at-you), and again only if
things get worse: another worker blocks, or an item first pushed while still
younger than `tower_reknock_age` passes that age. Urgent news never pushes;
it waits for you to come back and knocks then.

### The status-line indicator

With the `statusline` channel selected, the `waiting` field shows what the
tower has for you without your asking: the top item's kind and a total, or
`waiting none`. See [the statusline channel](#the-statusline-channel) for
what `waiting ?` means and how the field is gated.

### What gets logged, and the scorecard

A tower session logs your replies. The prompt-submit hook planwright
registers is a no-op everywhere except a session running a tower loop; there
it stamps the time of your reply, which is the only thing that tells the
tower you are paying attention, and appends the reply (flattened to one line,
bounded, secret-shaped values redacted) to an event log beside every
knock, hand-over, acknowledgement, shelve, settle, and push. The log is
machine-local, under the fleet home, never committed; it rotates after
`tower_log_rotate_age`. The hook only recognises a tower that published its
presence by session id: a tower published by process id gets no attention
stamp, and its knocks go unanswered however much you reply.

The scorecard is computed from that log alone, plus the count of lines it
dropped:

```sh
scripts/tower-queue.sh report    # the scorecard over tower_report_window
```

Its headline is your load: items that reached you per hour of fleet work,
against items settled without you. The settled side is broken out into
items evidence settled, items a picklist default settled, and items mission
control decided, with how often you revoked each of the last two. Beside
it: how long blocked workers waited, turns that asked you more than one
thing (a batch counts once, with the batches and their items beside it),
items delivered in prose with no queue record, friction moments, jargon counted in what the tower
said to you, and items lost across restarts. It also counts log lines any
writer dropped on a busy lock and lines that would not parse, the only signs a
write was lost or torn. Stretches between a tower's
ticks longer than `tower_tick_gap_max` are left out of the fleet hours and
reported as gaps. It runs on demand, never in CI.

### The knobs

These settings tune the queue: `tower_quiet_interval`, `tower_lease_interval`,
`tower_reknock_age`, `tower_shelve_return`, `tower_catchup_limit`,
`tower_tick_gap_max`, `tower_log_rotate_age`, `tower_report_window`,
`tower_hook_lock_wait`, `tower_picklist_window`, `tower_presence_ttl`, and
`tower_batch_max`. Each has its row, with what it controls and its
default, in [the knobs table](#the-knobs-capability-in-core-value-in-overlay)
at the end of this guide. Every interval accepts the `ms`/`s`/`m`/`h`/`d`
suffixes; full rules are in the [options reference](options-reference.md).

## The backend-agnostic status view

`fleet-attention.sh render` shows what workers have *pushed*. The wider view —
every in-flight worker regardless of backend, including ones that never
heartbeat — is `fleet-status.sh`:

```sh
scripts/fleet-status.sh render   # the merged per-worker table
scripts/fleet-status.sh merge    # the same data, machine-readable (TSV)
```

It merges three runtime sources plus the dispatch record, each consumed
through the surface that already owns it, never re-read a second way:

| Source | Read through | Contributes |
| --- | --- | --- |
| Attention store | the store `fleet-attention.sh` maintains | scope, pushed state, age |
| Stream-json capture | `fleet-streamjson.sh status` + the per-worker runtime dir | supervisor liveness, pending-request count, the session-id join key |
| `claude agents --json` | `fleet-liveness.sh oracle --list` (the hardened scanner) | busy / waiting / idle per session |
| Dispatch records | `fleet-state.sh registry` | the dispatched scope (the fallback when the attention store has none, and the only scope a registry-only worker has); the owning tower; every worker a seam registered, including backends with **no runtime presence** (`print`, `subagent`) — never silently omitted. A worker no runtime source knows shows a visible `n/a` state, which means "nothing is heartbeating for it", not "it was never launched": a rung whose dispatch-time identity wiring has not landed yet reads the same way |

### The dispatch record

Every dispatch seam registers its worker at launch, through one helper
(`scripts/fleet-register.sh`) into the one store — the tmux worktree rung, the
headless rung, the stream-json supervisor, and `/offload`'s tmux, print, and
subagent rungs. A record carries what closing a worker needs when the tower that
launched it is gone: the handle, the **owner token** (which tower dispatched
it), the backend, the state directory where the rung keeps one, and the death
handle (`process <pid>`, `tmux-window <session> <window>`, or `none` for a rung
that spawns no process). A tmux window id names a window only for the life of
the server that issued it, since a restarted server numbers from `@0` again, so
the dispatch seams pin it: `tmux-window <session> <window> <server> <name>`,
the server being `<pid>.<start time>` and the name the one the window was
given. A pinned window is live only while all three still hold, and nothing
closes it by id otherwise. A handle written before the pin is never closed by
its id, and counts as live only in its recorded session and only when it was
registered after the running server started.

A column with nothing to put in it is written `-` and reads as the gap it is. An
unowned record renders `unknown-owner` rather than being attributed to anyone,
and a record whose state directory or death handle could not be determined
carries a blank there rather than a guess — a wrong death handle is a reaper
aimed at the wrong window, which is worse than none.

The registry is an append log and the **last record for a worker wins**, so a
seam that only learns a column after the launch supersedes its own earlier
record instead of updating one in place. The tmux worktree rung writes once:
it creates the worker's detached session itself, and registers only once that
session exists (even when the `tmux new-session` call itself failed or hung),
carrying as the death handle the session name and window id that call printed,
or no handle when its output does not name that session and one window id. No
failure arm ever has a record to retract, and the handle is only ever what
this dispatch's own `new-session` reported, never a session found by looking,
so an operator's own shell sitting in the worktree can never be adopted as the
worker's.

**Two more columns name the worker for messaging.** After the death handle a
record carries the worker session's observed **name** and its messaging
**inbox** (the socket's basename, never a path). Registration knows neither, so
it writes both as `-`; the worker's own `SessionStart` hook
(`fleet-messaging.sh self-register`) fills them by reading its per-session
record and calling `fleet-register.sh --amend <worker> --name <name> --inbox
<basename>`, which re-appends the worker's last record with only those two
columns changed (`fleet-state.sh amend`). A value the registry's grammar
refuses (a name with a space, say, which the session-name screen admits) is
dropped with a warning naming it while the other still lands. Nothing reads a
name back after a launch: a worker whose hook never ran keeps both sentinels,
and a tower's downward messages to it take the fallback path. Delivery of the
identity is best-effort for now: every seam registers after its worker
starts, so a hook that runs before the row exists records nothing, and a
stream-json recovery re-registers with the sentinels after the resumed
session has amended. Records written
before these columns (seven fields, or three before the owner) still parse
everywhere.

**Read the death handle as a hint, not an instruction.** The store authenticates
no caller — anything running as the operator can append — a bare pid carries no
start-time anchor and so cannot be told from a recycled one, and `none` is not
an evidence class `fleet-death-evidence.sh` accepts. A destructive verb owes its
own positive death evidence, self-target guard, and containment check on top of
whatever it reads here.

Registration is best-effort by design: a registry that cannot be written
**warns and never fails the dispatch**, since a running worker is a fact and its
bookkeeping is only a record of one. A single malformed optional column is
dropped rather than costing the whole record.

A failed write heals on the next sweep. Before its store write, every
registration leaves a **dispatch marker**, `<fleet-home>/dispatch-markers/<handle>`,
carrying the same fields, so the registry is a rebuildable index of what is on
disk. The sweep's registry reconcile (`scripts/fleet-registry-reconcile.sh`)
works in both directions:

- **Heal.** A marker whose worker has no record, or whose last record is a
  retirement of other fields (a re-dispatch whose write failed), is rebuilt
  through `fleet-register.sh --from-marker`, under the same field grammar a
  dispatch meets. The store writes conditionally under its lock, so concurrent
  sweeps, and a sweep racing the dispatch's own write, leave exactly one
  record.
- **Retire.** A record whose worker has positive death evidence
  (`fleet-death-evidence.sh` on its death handle, or for a `print` unit its
  worktree's removal) is marked closed: an eighth `closed` column appended,
  never a deletion, so the record stays readable per handle while
  `fleet-status.sh` and the stuck-detector's scan stop listing it. Its marker
  goes with it. Alive, unknown or errored evidence keeps the record live. Per
  rung: the two session-grade rungs retire on the `process` verdict, the tmux
  rungs on the `tmux-window` verdict, and a visual flight's `print` record on
  its worktree's removal; a record with no death evidence at all (a
  `subagent` record, an `/offload` `print` record, a tmux record whose window
  was never matched) never retires and is counted `unjudged` in the summary (a
  declared gap in the lifecycle-closure floor, not an oversight). A
  retirement closes exactly the record that was judged, so a re-dispatch under
  the same handle in between is never closed by it. A record its marker no
  longer describes, because a superseding write failed, is judged on its own
  fields and reported `marker-diverged` while it is positively alive (an
  unknown or unjudged one is reported as such); once it retires, the
  marker heals into a record.
- **Refuse.** A marker failing the grammar, naming another handle, or reached
  through a link is refused, audited, and moved aside under
  `dispatch-markers/.refused/`; it is never stored. Refused markers stay
  there for you to inspect and delete; nothing collects them.
- **Adopt.** A retirement renames a marker aside before comparing it and links
  it back when it no longer matches. Where that link cannot be made, the aside
  (`dispatch-markers/.retiring.<pid>.<handle>`) is kept, and the next pass
  links it back to its name once that process is gone, or drops it when a
  newer marker already holds the name. It is never renamed back, which could
  overwrite a marker a dispatch published in between.

A record with no marker, one written before markers existed, is never altered
or retired for that reason. The reconcile terminates nothing, so it runs in
both sweep modes; the kill-switch pauses it, and every heal, retirement and
refusal is an audit record under the `registry-reconcile` mechanism.

The owner token comes from the presence surface's tower identity. A tower that
already knows its own identity exports it as `PLANWRIGHT_TOWER_ID`; a seam can
also be given `--session-id` / `--pid` with `--checkout`, or find the same
inputs in `PLANWRIGHT_TOWER_SESSION_ID` / `PLANWRIGHT_TOWER_PID` /
`PLANWRIGHT_TOWER_CHECKOUT`. The checkout matters: it is hashed into the
composite identity, so it has to be the checkout the tower published under, not
the worker's worktree, or the record names a tower that exists nowhere. With no
identity resolvable the dispatch is recorded as unknown-owner and says so on
stderr. A session the mission-control launcher starts is recorded under
`mission-control:<program>` instead; no presence surface knows that token, so
every tower reads its owner as unrecognized and never reaps it. The stream-json
rung, like the tmux rung's dispatch-env wrapper, clears the dispatcher's tower
identity (`PLANWRIGHT_TOWER_ID`, `_SESSION_ID`, `_PID`, `_CHECKOUT`) from every
session it starts, so no session reads its dispatcher's identity as its own.

Every render starts with a per-source availability line
(`ok` / `absent` / `unavailable`): a source that is missing is **marked**, and
the cells it would have filled read `-` (or `?` for a joinable worker when the
oracle probe failed) — degraded visibly, never an invented verdict. Oracle
sessions no worker claims are listed separately as unjoined sessions: visible,
but never invented into workers (an interactive session is usually an
operator, not a worker). Worker-authored strings (session names, store
fields) pass the echo-safety sanitizer before they reach your terminal.

The `merge` stream is the seam the rendered dashboard below builds on: one
source-reading implementation, two renderers.

## The rendered dashboard

When you are away from the terminal, `fleet-dashboard.sh` renders the same
merged state as a self-contained HTML page, shaped for a phone or browser
glance:

```sh
scripts/fleet-dashboard.sh render                  # the page on stdout
scripts/fleet-dashboard.sh write --out ~/fleet.html
scripts/fleet-dashboard.sh watch --out ~/fleet.html --interval 30
```

It reads exactly one thing — `fleet-status.sh merge` — so there is no second
source-reading implementation to drift from the CLI table. Everything the
table shows, the page shows: the same per-source `ok` / `absent` /
`unavailable` line (a missing source is named with its state and its
diagnostic detail, never dropped), the same `n/a` for a worker with no runtime
presence, and the same degraded-evidence markers — `—` where an absent source
would have filled the cell, *unknown* where the oracle probe failed on a
worker it could otherwise have judged.

What the page adds over the table is glance ergonomics:

- **Attention first.** Workers are grouped **Needs you** / **Active** /
  **Finished**, in that order. A worker lands in *Needs you* when it is
  `awaiting-input` or `hung`, when the oracle reports it `waiting`, or when it
  has a pending stream-json request. *Finished* takes the terminal states —
  `pr-ready`, `merged`, `done`, `ended` — and *Active* takes everything left,
  so a worker with no attention state yet (one known only from its dispatch
  record) sorts as active rather than disappearing. A banner at the top states
  the count, so the answer to "does anything want me?" is the first thing on
  screen.
- **A freshness stamp.** Every page carries the UTC instant it was generated
  and refreshes itself on the same interval `watch` uses. A page whose writer
  loop died reads as stale instead of quietly showing old state. (`--interval`
  always sets that self-refresh; under `watch` it paces the writer loop too.
  With `render` or `write`, which produce one page and stop, match it to
  whatever re-renders the file.)
- **Phone-shaped.** One column on a narrow screen, multi-column past 40rem;
  light and dark palettes follow the device.

### Exposure: there is no listener

The dashboard **serves nothing and opens no socket**. `render` writes to
stdout; `write` and `watch` write an owner-only (`0600`) file. That is the
whole surface — which is how it satisfies the read-only,
no-unauthenticated-network constraint by construction rather than by
configuration: there is no port to leave open and no endpoint to call.

Reaching the page from a phone therefore goes through a channel **you already
authenticate**. In rough order of convenience:

| Channel | Shape |
| --- | --- |
| `file://` in a local browser | zero setup, same machine, no network at all |
| Tailscale (`tailscale serve` over the written file) | tailnet identity + TLS, works from a phone anywhere |
| `ssh -L` to a local static server | your existing SSH credentials |
| A synced path (iCloud, Dropbox, Syncthing) | the sync provider's account |

A built-in HTTP server was considered and rejected: one written in POSIX sh
would be plaintext and unauthenticated by construction, which is exactly what
the constraint forbids, and every credible remedy (TLS, an auth layer) means a
new runtime dependency planwright does not otherwise need. Delegating to a
channel that already solves authentication is both safer and less code.

Whatever channel you pick, keep it authenticated: the page carries worker
handles, spec scopes, and working-directory paths.

### Rendering discipline

Worker-authored strings are entity-encoded for HTML, so markup a worker
authored shows up as text. The page contains no JavaScript at all and declares
a `default-src 'none'` CSP, so even a hypothetical encoding escape has nothing
to execute. Control bytes are already stripped upstream, by the merge layer at
ingest — the terminal-escape posture belongs to the source reader, not to each
renderer, which means the dashboard inherits the same
[echo-safety](../doctrine/security-posture.md) trade the CLI table does:
security over display fidelity for exotic multibyte names.

## The multiplexer as background plumbing

If a multiplexer (tmux) is the selected execution backend, it does **not**
become your problem: the tower can drive it as a **detached background
server** nobody attaches to. A task or flight worker on the tmux rung runs in a
detached session of its own, which `scripts/fleet-dispatch-worktree.sh` creates
with `tmux new-session -d` and never attaches or switches your client to
(`/offload`'s tmux rung opens a detached window instead); workers are observed
and steered there while you keep watching the decision queue. Attaching
remains possible at any time (`tmux attach -t '=<session>'`, the hint a
flight's dispatch report prints) — it is an option for multiplexer-fluent
operators, never a requirement.

Because that dispatch starts the worker inside its session through the env
wrapper, such a worker carries its fleet identity like the headless rungs do.
It therefore raises the same attention signals (a fork-park push, a status
row) that tmux workers started without the wrapper never did; that is the
identity working, not new noise.

A task worker lands on the tmux rung only when its spec resolves there
(`resolve-dispatch-backend.sh`, unattended, read with the configuration of
the repository the worker is placed in) or the tower passes
`--backend tmux`, which it does for an explicit `/orchestrate --backend tmux`
or a yes to the tmux-context ask (an answer the unattended resolution never
reads). For a spec resolving to any other rung `fleet-dispatch-worktree.sh`
refuses the launch with exit 17, before anything is placed, rather than
start a worker whose prompts the chosen rung's supervisor (mission control
included) would never see. `/orchestrate` dispatches a stream-json or headless unit through
`scripts/orchestrate-meta-step.sh`, the prompt riding the launch.
`--attach-dry-run` is not refused: it prints a plan and launches nothing.

### The task worker's opening turn

A tmux task worker starts working from a file handed to it at launch, so its
first turn needs no message and no keystroke, and works whether or not
cross-session messaging is available:

| Piece | What it is |
| --- | --- |
| `fleet-dispatch-worktree.sh dispatch <spec> <id> --brief <abs-file>` | Hands the worker one fixed prompt, `Read <abs-file> and follow it exactly.`, after `--`: the path rides argv, never the content. Only the unit's own task brief is accepted, after canonicalization, on the path charset `[A-Za-z0-9._/@+-]`, non-empty, never a symlink, with the fleet home and every directory below it on the path private to you; `--continue` and `--resume` are refused beside it. |
| `<fleet-home>/tasks/<spec>/<id>/brief.md` | The task brief, written owner-only by `scripts/fleet-task-brief.sh render <spec> <id> [--tower <name>]` from the shipped template `templates/task-brief/brief.md` and validated fields alone. It names the unit's `/execute-task` invocation and, given the tower's session name, that name and the question rule: record the question as a fork first, one message per fork, sent only when `fleet-messaging.sh effective-mode --direction worker-to-tower` prints `tiered` or `open`. Without a name the worker has no upward message path. |
| Retirement | The sweep's residue pass (`fleet-task-brief.sh retire`) removes a task brief once its unit's worktree is gone, past a short grace that covers the render-before-create window. |

The tower's `/orchestrate` tmux dispatch step renders the brief and passes
`--brief` on every task dispatch, adding `--tower` when
`scripts/fleet-messaging.sh self-name` prints the tower's name.

## Personas: pick your combination of the two seams

Each kind of operator resolves as a combination of (execution backend ×
attention surface), not as a separate system:

| Persona | Execution backend | Attention surface | Steer affordance |
| --- | --- | --- | --- |
| a. Multiplexer user | tmux, attached — windows visible, capture/relay at hand | The queue, or the tool's own surface: a backend advertising `provides_attention_surface` owns the queue rendering and planwright defers to it | Direct: type into a worker window, or relay via buffers |
| b. Non-terminal user | tmux driven as a detached server, or the subagent backend (in-harness background workers) — invisible plumbing either way, nothing to attach to | The decision queue, read from any plain terminal or via the notification channel | Answer queue items; the tower relays to workers |
| c. Editor-feedback user | The same background plumbing as (b) | The editor renders the queue and diffs (an editor panel tails the same files; `editor-toast` is the matching notification channel) | An editor affordance submits the queue answer; the tower relays |

Under `--fleet` the meta step dispatches only through the stream-json and
headless rungs; a unit whose resolved rung is tmux or the subagent backend
parks to its spec's `## Awaiting input`, so every persona above gets the
tmux and subagent backends from single-spec towers for now.

Two audit notes behind that table:

- **All durable fleet state is files** — the worker registry, the attention
  store, and the toasts under the cross-spec fleet home; beside them, under
  its `tower-comms/` directory, the operator queue's store, its event log,
  the per-tower attention markers the reply hook writes, and the pre-ship
  fallback that holds your captured requests, approvals, and standing
  decisions until the action-item ledger ships (machine-local, owner-only,
  never committed); the per-spec dispatch
  markers and locks next to each spec; and, for a format-version 1 bundle, the
  `tasks.md` snapshot in git (a format-version 2 bundle keeps no committed
  snapshot and reads status through the on-demand render — see
  [orchestration state](orchestration-state.md)). An editor surface is
  therefore a *renderer* over existing files, not a new execution model.
- **A concrete editor integration is a gated deferral**, built when a concrete
  adopter need appears. The persona-(c) row works today with the editor as a
  plain file viewer; the richer affordances are the deferred part.

## Choosing what gets pushed at you

The default notification channel is `none`: nothing pushes, you read the
queue on demand. Set `notification_channel` (an overlay value; see the
[options reference](options-reference.md)) to `tmux-popup`, `os-notify`,
`editor-toast`, `statusline`, or `push` to match your persona. The channel is
style; the queue is the capability.

`push` is the one that will reach your phone. The seam writes a pending-push
marker under the fleet home, and a tower session relays it by calling Claude
Code's push-notification tool, which reaches your desktop and, with Remote
Control connected, your phone, and which declines to interrupt you while you
are actively working. Nothing in planwright's scripts can call that tool, only
a session can, which is why this channel is relayed rather than pushed.

The relay runs inside the tower loop's own comms step
(`scripts/tower-loop-comms.sh step`), which takes each pending marker under the
fleet lock and prints it as a `push` line for the session to hand to the tool.
Taking and printing is one step, so two towers stepping at once cannot wake you
twice about the same thing. The cost is the inverse: a session that dies
between the take and the tool call drops that line for good. Nothing re-derives
it — the away push is budgeted at two per departure, and a marker written by
something other than the operator queue has no item behind it at all — so treat
a dropped line as a lost notification, not a delayed one. The blocked worker
itself is still in the queue and still waiting; what was lost is the tap on the
shoulder. Anything the relay declines to take (a name that is not a marker key,
a marker somebody else can write, an empty one) is named on stderr and makes
the step non-zero rather than disappearing. Run outside a tower loop, nothing
relays and the markers wait.

### The statusline channel

`notification_channel: statusline` renders the derived fleet stats — the
last-cleanup time, the watchdog-trip count, and the throttle-engaged state —
natively at the bottom of your own Claude Code terminal via its
[statusLine](https://code.claude.com/docs/en/statusline) feature, alongside the
decision-queue depth (`queue`) and, while a tower is running, what the
operator queue has for you (`waiting`). The stats are **derived on demand** from what the daemon
mechanisms already record (the shared audit trail and the live throttle state);
nothing is written to a new file for them.

The `queue` field shows the count of items awaiting a decision, `deferred` when a
backend owns the attention surface itself (so planwright suppresses its own
queue), or `?` if the queue genuinely cannot be read.

A `waiting` field joins it when a tower has published its presence: the
operator queue's top item kind and how many deliverable items it holds
(`waiting question 3`), or `waiting none` when nothing is waiting. Standing
decisions are never delivered, so they are never counted. It is deliberately a
separate field from `queue`: that one counts worker decisions, this one counts
what the tower has for you, and one number for both would be a number meaning
neither.

`waiting ?` means the read did not come back clean: no store, a store that
would not read, a torn line in it, or a kind the grammar does not know. It
never rounds any of those down to a zero, because a zero reads as "nothing
waiting" and that is the one thing a broken read cannot say. On a fresh fleet
home the store does not exist until the first item is queued, so a tower that
has just come up reads `waiting ?` until then.

The gate is a published presence record, not a liveness probe: a probe on a
surface Claude Code re-renders every few hundred milliseconds is the cost this
field exists to avoid. Records are reaped when another tower next scans the
surface, so after the whole fleet stops the last record can outlive it and the
field keeps rendering until something sweeps.

Unlike the other channels, `statusline` is *pull-shaped*: Claude Code invokes a
command on its own schedule rather than the fleet pushing at you. So wiring it up
is two steps — select the channel, and register the command in your own
`settings.json`:

```json
{
  "statusLine": {
    "type": "command",
    "command": "<plugin-root>/scripts/fleet-statusline.sh"
  }
}
```

`fleet-statusline.sh` renders the stats line only while `notification_channel`
resolves to `statusline`; with any other value it prints nothing, so the command
is harmless to leave installed and switching the channel off silently returns
your status line. A one-off render is `scripts/fleet-stats.sh render` (the
multi-line view) or `scripts/fleet-stats.sh line` (the compact one). The
human-facing audit-trail view — queryable by mechanism and time range — is
`scripts/fleet-stats.sh audit [--mechanism <m>] [--since <epoch>] [--until <epoch>]`.

The rest of this guide is the execution-substrate side of the split: how a
backend is picked, what happens when the rich one is missing or dies, how you
plug in a backend of your own, how the towers manage their own context, how
multiple towers coordinate, and which decisions the fleet takes without you.
None of it requires tmux knowledge — tmux appears below only as one backend
among several.

## Picking an execution backend

A backend is not chosen by name; it is chosen by what it **advertises**. Every
backend self-describes against the
[backend capability contract](../doctrine/backend-capability-contract.md):
`interactive`, `can_observe` (read a running worker mid-task),
`can_steer_inflight` (deliver an attributed message into a busy worker),
`provides_attention_surface`, `supports_parallel`, plus whether its workers are
**session-grade** — launched as full top-level sessions that survive the
tower's death — and three cost/plumbing properties: `tier_control` (which
launch-tier dimensions it can set), `overhead` (the fixed per-dispatch cost
class) and `hook_registration` (whether the worker's process fires planwright's
hooks, which selects its liveness mechanism). Backend
selection and the degradation ladder below key on this advertised set, not on
the backend's name; the per-backend dispatch wiring itself is still name-keyed
today, pending later wiring (see the
[options reference](options-reference.md)).

The shipped `dispatch_backend` values, by what they give you:

| Backend | What it is | Observe / steer | Session-grade |
| --- | --- | --- | --- |
| `full-session` (default) | Not a backend but a **semantic value**: resolves at dispatch time to the richest present session-grade rung below (unattended: the richest non-interactive one) | per resolution | yes, when an *eligible* rung is present — the candidate set is the pinned shipped ladder; tmux joins only once the tmux-context ask admits it, and a pluggable session-grade adapter is explicit-literal only |
| `tmux` | Interactive workers in multiplexer windows (attach optional, never required) | yes / yes | yes |
| `stream-json-persistent` | Supervisor-owned persistent headless workers (event-stream observe, message-in steer) via `scripts/fleet-streamjson.sh` | yes / yes | yes (recoverable via `--resume`) |
| `headless-oneshot` | Detached one-shot `claude -p` workers via `scripts/fleet-dispatch-headless.sh` (completion signal + positive-evidence-of-death liveness) | no / no | yes |
| `subagent` | In-harness background workers with isolated context (steerable between turns via resume-with-context, not in-flight) | no / no | no |
| `print` | Prints the launch command; you run the worker yourself | no / no | deferred to you |
| `in-session` | Runs the unit in the tower's own session, one at a time | n/a | no |

The default is `full-session` (flipped from `subagent` in execution-backends
Task 5 — a declared departure from the default-preserving rule,
operator-approved in that spec's primary seed): tasks are beefy enough to
always warrant a full session, and the ladder softens the flip — a host with
no *eligible* session-grade rung degrades to the previous behavior
(`subagent`, then `in-session`), never to a silently-chosen interactive
backend. Eligibility is about the semantic value's **candidate set**, not the
host's capabilities: the candidates are the pinned shipped ladder, so an
advertised tmux (a candidate only once the tmux-context ask admits it) or an
advertised pluggable session-grade adapter (explicit-literal only) does not
by itself stop the degrade. Set `dispatch_backend: subagent` in an overlay to
restore the old default, or a per-spec entry in `dispatch_backend_per_spec`
(a `{<spec>: <backend>}` inline map; the entry wins over the global value) to
pin one spec's backend. An
explicitly configured literal that is not advertised on the host **fails
closed** — the dispatch parks to Awaiting input naming the missing backend,
never a silent substitute (see the
[options reference](options-reference.md)).

Both headless rows are drivable today, and autodetection probes the installed
`claude` CLI for each, reporting the rung present exactly when the CLI is on
PATH. `headless-oneshot`: the tower creates the unit's worktree with
`fleet-dispatch-worktree.sh dispatch <spec> <id> --no-attach`, then launches
the detached worker with `fleet-dispatch-headless.sh launch <spec> <id>
--worktree <dir>` (task text on stdin, as data). The one-shot pins
non-`--bare`, never attaches a permission prompt tool (an unauthorized ask
fails visibly in the captured result — there is no pend path), and leaves a
consumable completion signal; `fleet-dispatch-headless.sh status <spec> <id>`
answers `completed <rc>` / `ended <rc> <cause>` or `limited <rc> <vendor>`
when the result flags `is_error` ([Vendor quotas](quota.md)) / `running` /
`died` (positive evidence only) / `unknown` / `absent`, and `stop <worker>`
closes it (below). `stream-json-persistent` is driven by the
`scripts/fleet-streamjson.sh` supervisor (below). (The presence env overrides
remain a deliberate test/early-adopter escape hatch that bypasses these
defaults.)

### Bare mode and the hook self-check

Bare mode and safe mode skip every plugin hook, so a worker in either would
run with no planwright guard. `scripts/fleet-dispatch-env.sh` refuses, for
every session launched through it, the flags anywhere in its argv (`--bare`,
`-b`, `--bare=…`, `--safe-mode`, `--safe-mode=…`; the CLI itself accepts only
the two long words, and the rest are refused so a future parser cannot reopen
the gap) and a true `CLAUDE_CODE_SIMPLE` or `CLAUDE_CODE_SAFE_MODE` (`1`,
`true`, `yes` or `on`, any case, with every byte that is not a letter or a
digit ignored, which is wider than the CLI reads it) in the launch
environment, exit 2 with a message naming what to drop. `--check` asks the same question without
launching, and `--emit-launch` asks it before printing a line; `--print`
refuses neither.

A settings file can switch hooks off too, with `"disableAllHooks": true` or
with either variable in its `env` block. The wrapper refuses the same way a
launch whose own `--settings` (a file or an inline document, planwright's
profile) does that. It reads the document as text, again wider than the CLI:
a key counts wherever it appears, and a setting it cannot read (a variable's
value written with a JSON escape, or any of the three when its reader fails)
counts as set. A value is read as a document even when a file has its name.
The project's and the user's settings files
(`.claude/settings.json` and `.claude/settings.local.json` in the directory the
session starts in, and `settings.json` under `CLAUDE_CONFIG_DIR` or
`~/.claude`) are not planwright's to refuse: when one of them does it, the
wrapper prints a warning naming the file on stderr as the session starts, and
launches. The wrapper reads the launch's own settings wherever it is handed
the launch's argv. Only the worktree launcher hands its profile over when it
asks, so a refusal there registers nothing. Every other launcher's ask
carries no settings, and its profile is added only where the session is
exec'd: there the refusal arrives as a session that did not start, and for a
`relaunch` after the old worker was stopped.

These launchers ask before they register or place anything: the worktree,
headless and stream-json launchers, the tower launcher (`--dry-run` included),
`scripts/flight-dispatch.sh` on both backends, and `scripts/offload-dispatch.sh`
on its tmux rung (plain or `--profile`) and its print rung. The offload tmux
window also drops both variables, since it starts from the tmux server's
environment rather than the caller's. The mission-control launcher starts its
sessions through the stream-json launcher or the offload tmux rung, each of
which asks; the tower watchdog does not ask, and its relaunch is refused
where the wrapper execs it. The
stream-json `recover` and `relaunch` ask too, before they touch a worker,
`recover` about its extra args as well: a refused one (exit 2, or exit 8 when
the wrapper itself is missing) leaves its last run's record, its receipts and
its running process as they were.

A session can still run without planwright another way (`disableAllHooks` in
a project or user settings file, the plugin disabled or not loaded). The
stream-json supervisor checks for that twice:

- **At the init event**, before the first tool runs: a session whose plugin
  list carries no `planwright@planwright` plugin, or whose skills list carries
  no `planwright:` skill, is retired: the supervisor stops it, raises an
  attention item naming its launch settings (the `--settings` file and the
  directory it started in), and records the run as
  `exit <rc> <epoch> true cause=plugin-missing`. An init event that carries no
  plugin or skills list at all leaves that half to the next check. Only a
  line that opens with the init event's own two keys is read as one, since a
  tool's input can spell the same words. A system event that carries the init
  subtype behind other keys is said once on stderr, and neither recorded as
  the session nor checked; a line that opens any other way is not looked at
  for one.
- **At the first tool call:** it hands the worker a heartbeat path in
  `PLANWRIGHT_HOOK_HEARTBEAT`, which `scripts/hook-heartbeat.sh`, registered in
  `hooks/hooks.json` as a `PreToolUse` hook for every tool, touches on the
  first call. At the worker's first tool call (a `can_use_tool` request, or a
  tool result that is not an error) the file must exist; when it does not, the
  supervisor stops the worker, raises an attention item naming the missing
  hook, and records the run as `exit <rc> <epoch> true cause=hook-missing`. A
  worker whose init event shows a real planwright install (its manifest, hook
  registry and launch wrapper present) too old to ship the hook is not
  checked, and says so on stderr; a plugin that only borrows the name is.

Either stop sends TERM, then KILL if the worker is still alive after a bounded
wait, and the supervisor reads nothing more from that session's stream: a
request or result it writes after the stop is not acted on. The verdict is the
supervisor's own, never a file in the worker's directory. The heartbeat is such
a file, and its path is in the worker's environment: the check catches hooks
that are silently off, not a session that writes the file itself. A launch whose
heartbeat path cannot be resolved to an absolute one is refused, since every
healthy session would otherwise read as hookless. `recover` refuses a worker
whose last run ended `cause=hook-missing` or `cause=plugin-missing` (exit 7):
a resume would start the same settings, so it is launched fresh once they
load planwright.

Outside a supervised worker the hook ends at its first test and changes
nothing. Only the stream-json rung reads a session's stream, so tmux, headless
one-shot and tower sessions get neither check until the core's supervisor
covers every rung; for them the launch refusal above is the guard.

### After an upgrade: workers get the installed copy

Claude Code keeps older versions in its plugin cache beside the installed
one, and a long-running session (mission control, a tower) keeps the root it
started with in `PLANWRIGHT_ROOT` and `CLAUDE_PLUGIN_ROOT`. On every
session-grade rung (tmux, headless, stream-json), these keep that older copy
from reaching the sessions it launches:

- `scripts/resolve-installed-roots.sh --fresh` swaps a cached copy the
  installed record no longer names for the installed root present on disk;
  a root outside the cache, such as a checkout an operator points at, is
  kept as given. The dispatch-env wrapper runs the roots it inherits or
  finds at its own location through it, saying so on stderr. A dispatcher
  passing `--root` (the tmux rung, `offload-dispatch`) resolves that root
  through it first, and the wrapper applies an explicit `--root` as given.
  The wrapper also drops an inherited `PLANWRIGHT_COPY_CHECKED`, so the new
  session runs its own stale-copy check.
- `scripts/fleet-launch-profile.sh` makes the same swap on the root it
  resolves itself, so the settings profile and the hooks it names come from
  that one installed copy.
- `scripts/mission-control-launch.sh`, run from an older cached copy, runs
  the installed launcher with the same arguments, so the brief and the
  cadence section name the installed root's scripts.

A session that still calls an older copy's scripts hears about it: they warn
on stderr, and `scripts/step-record.sh` refuses `new-run` and `status`
(exit 1), naming the installed `step-record.sh` to run instead, because the
installed copy's audit is the one that reads those records. Its other verbs
only warn, so a run opened before an upgrade still finishes.

### The stream-json supervisor runtime and its capture

`scripts/fleet-streamjson.sh` (the Task 4 supervisor primitive) owns each
stream-json worker's stdio: `launch` starts a worker with the pinned
non-`--bare` stream-json shape and passes the prompt as data on stdin
(never interpolated into a shell command line); every `can_use_tool` or
AskUserQuestion control_request becomes a decision-queue item in the
attention store plus a durable journal receipt (a receipt that meets a busy
journal lock is spooled beside the journal and journaled once the lock frees,
by the next request or the supervisor's next tick), with a scan-based
pending-age alarm that escalates overdue items — it never auto-answers, and
kills a worker only when it runs without planwright, its plugin not loaded
or its hook never run (see *Bare mode and
the hook self-check*), or when its session never starts (*A launch whose
session never starts*, below). The supervisor runs that scan itself for its own
worker on a cadence (`PLANWRIGHT_STREAMJSON_ALARM_TICK`, default 60s), so a
receipt pending past `PLANWRIGHT_STREAMJSON_PENDING_AGE` (default 900s)
becomes a high-priority queue item plus one notify push within a tick of
crossing the threshold, with nothing else having to run `alarm-scan` (the
sweep over every worker, which remains). The same tick and sweep report a
steer the worker never read (see `steer` below), printed by `alarm-scan` as
`steer-lost <worker> <id>`. The tick lives in the supervisor, so a
worker an older planwright launched has none. `alarm-scan` reads every runtime
directory whatever version wrote it, and mission control's session-keeper
watcher runs it as `alarm-scan --once` on every pass: an overdue request
becomes a high-priority queue item, is pushed once (the tick and `--once` share
one mark per request; a plain scan pushes on every call). The
mission-control session is woken well before that, three minutes after the
request, by one `pending-prompt-overdue` event (a request no pass had raised
yet gets its `pending-prompt` first), so a prompt whose first wake
was lost or passed over costs it a turn and the operator nothing. A request
that has just arrived wakes it sooner as a `pending-prompt` event, one per pass so a
burst is one wake (a batch whose names outgrow one event's text spans a
few). The event names every request still waiting, worker and request id,
and a request that arrives later is always a new event, never folded into
one already read. The supervisor does not wait for the watcher's cadence:
as it records a request it runs that one sweep itself for the worker's
program, over that worker's requests alone (`scripts/mc-keeper.sh arrival`),
and relays the program's wake (`scripts/mc-wake.sh relay`), so the event and
the wake normally follow the request within seconds. That event names the
worker's own waiting requests and no other worker's, since only the watcher's
pass has settled the dead workers first. The arrival is best-effort. It
raises nothing while the fleet daemon gate is paused or broken; when the
fleet state home, the worker's request journal, the launcher list or its
session kinds, or the program list cannot be read; when the journal is a
link; or when it does not find the worker's program in the program list. It
reads that list and the gate from the layers every checkout shares, the core
and the adopter overlay, never from the checkout it runs in, which is seldom
its program's, nor from a machine-local file its environment names
(`PLANWRIGHT_LOCAL_CONFIG`). A program, or a pause, that only a repository's
own layers or such a file configure is therefore not seen by an arrival, and
such a program's requests are left to the watcher's pass. So is a worker whose
program, read in the order below, comes to a dispatch record (its own or its
parent's) naming a program those shared layers do not configure: the
arrival's read ends there, where a watcher's pass whose layers lack that
program too goes on to the parent or the name. An arrival that
cannot read one of these names what it could not read in the worker's
`supervisor.log`. The supervisor, and so every arrival, keeps its scratch files
under `<fleet-home>/tmp` (the system's own temporary directory where that one
cannot be written), never in the directory it inherited, which is the
launching session's and goes when that session is retired while the worker
runs on. An arrival that
fails or is cut short partway may have raised the event without relaying its
wake, which the watcher's relay or tick then sends (or, for a session running
the panel mod, the mod). The watcher's pass stays the backstop and raises, at
its own cadence, any request an arrival left unannounced, and a worker no
program owns is left to it as before. The two share one lock per program and
one record of what was announced, so they never race to raise one request
twice. While that lock is held, one arrival per worker waits for it and raises
every request the worker records meanwhile; the others end at once, and one
that dies or gives up waiting leaves its requests to the watcher's pass. A
request still inside the pending age can be raised again all the same.
A pass, an arrival's or the watcher's, that stores a request's event
but stops or fails before recording the request as announced leaves the next
pass for that worker to raise it again. A watcher's pass keeps in that record
every request still waiting, whoever it reads as its owner, and every one of a
worker whose journal it cannot read. A request
asked again under its own id after it was settled, its answer lost with a
killed worker, is a new request and is raised as one. And a watcher's pass
that cannot read the launcher list takes a worker nothing else owns as its own
program's, raising requests the program that owns the worker raises too.
Each event goes to the worker's own program: its launcher row's, else the
owner its dispatch record keeps while that program is configured, else its
parent's row or record read the same way (the parent being the session it was
launched from inside), else the configured program its name carries
under the launcher's grammar (`mc-<program>-<kind>-<10 hex>`, a sub-session
such as a polish pass adding `-<suffix>`). A live worker with a request
waiting and no row of its own is raised once to the program its record,
parent or name gives, as a `stream-json-worker-unregistered` event, so its
mission control can retire it or launch it afresh; not while the launcher's
list, the program list or the session kinds cannot be read, nor for a worker
whose registry file the list skipped (another format's row). Each request of
a worker none of these owns, or of a worker whose program has no live mission
control (no launched mission-control row, or every one positively dead), is
raised once, whichever keeper sees it first, as a `stream-json-worker-unowned`
event under the hub program (`mission_control_escalation_hub`), so the stuck
prompt still reaches a mission control; a request arriving after the first is
its own event. With no hub program configured the event stays with the
program whose keeper found it, and its text says so. Routing only decides who
hears a prompt: who may answer it is unchanged.
The same watch lists every stream-json supervisor or `claude -p` worker of
the keeper's user that nothing can reach any more (`scripts/mc-stall.sh orphans`):
a supervisor whose state directory is gone or records another supervisor,
or whose working directory is gone, as a test suite killed before its
cleanup leaves one, and a worker with no supervisor. It also lists a
`tail -f /dev/null` or `sleep infinity` holder whose parent is pid 1 (or, on
a host with procfs, a process named systemd, init or launchd), as a leaked
wait loop leaves them (uutils `tail` busy-wakes on `/dev/null`, so each
burns a core); a service manager that runs one on purpose reads the same, so
the event names what was read and the call stays the operator's. Each is its
own event, by process. One listed for a
minute is raised once for the machine as a
`stream-json-worker-orphaned` event under the hub program, else the program
whose keeper found it. Nothing
signals it: the event says how to check it and stop it by hand.
A pending-age setting the sweeps cannot read
(`PLANWRIGHT_STREAMJSON_PENDING_AGE` not a positive number) or a sweep that ends
non-zero is named on stderr and wakes it once as a `keeper-sweep-failed` event;
the default age stands in for a bad setting. A worker that is
positively dead, or whose run ended (no pid file left beside a complete result
record), is never escalated: what it left pending can no longer be answered,
so the scan closes those receipts undeliverable, as a stop does, clears the
request row it raised (a failure item stays), and prints
`dead <worker> <settled>`, which the session-keeper announces as a
`stream-json-worker-dead` event. While a launch, recover or relaunch of that
worker is in flight, the scan neither settles nor escalates it, leaving its
requests to a later scan. `answer` delivers the
operator's recorded answer as the control_response. A worker that is alive
but in which no process still holds its input pipe open for reading would
block that write's open, with the worker's journal lock held and every later
answer refused as lock-busy, so the open is
given up after `fleet_input_write_timeout_seconds`: exit 4, a
message naming the worker and "input pipe has no reader", nothing written, the
lock released and the request still pending. The remedy is a `relaunch` of the
worker, whose resumed session asks the request again. A `steer` gives up the
same way. Once a reader holds the pipe, the frame is written whole, 4096 bytes
at a time: a macOS named pipe holds 8192 bytes, and one larger write into it
never wakes a reader asleep in kqueue or poll, as the CLI is. A begun frame gets
60 seconds past the open's bound, far more than a reader that is up needs. A
worker that still has not drained it has stopped reading, and the send is
ended: exit 3, the lock released, an answered request marked undeliverable, and
a message saying the frame may be half written. The next frame would run into
that half, so nothing more is written to the worker: a later `answer` or `steer`
exits 4 with nothing written, `status` ends its detail with `input=lost`, and
`pending` shows `-- input channel lost`. A send killed outright mid-frame cannot
say so itself; the next one finds what it left and exits the same way. A `stop`,
then a `recover --cwd` with the worker's worktree, resumes the same session on a fresh pipe; only a start
of a new worker process clears that state. The launch message goes through
the same pipe in the same small writes, with no bound of its own, since a worker
on a loaded computer can be slow to start reading; its writer ends with the
worker, or with an attempt that never starts (below). An
`answer` or `steer` sent while it is still going out waits for it within
`fleet_input_write_timeout_seconds`, then exits 4 with nothing written. A signal
to the verb's process group (^C, a terminal hangup, or
`kill -- -<pgid>`) during either send ends the verb with the signal's exit
code, but only once what the frame did is recorded: a send interrupted before
its frame begins writes nothing, leaving the request pending (a steer puts the
previous turn's result back); one interrupted mid-frame lets the frame finish,
so the request reads answered (a steer keeps its receipt). A signal sent to
the verb's pid alone takes effect once the send settles: an open that is still
waiting settles within `fleet_input_write_timeout_seconds`, a frame already
begun within its own bound, and the frame may still be delivered and
recorded first. Until the send settles the
lock stays held, so another `answer` or
`steer` to that worker in the meantime waits out the lock's own budget (about
5 seconds) and is refused as lock-busy. `recover` resumes a
crashed worker's session via `--resume`, first restoring a mission-control
launcher worker's registry row from the copy its launch kept (refusing, exit 3,
where the row is gone and no copy covers it); `status` surfaces completion and
liveness from the supervisor, the journal and the captured event stream — a
live worker with a pending receipt reports `awaiting-input pending=<n>
oldest=<age>s supervisor=<pid> worker=<pid>` (`oldest=unknown` when no pending
row carries a readable epoch; a spooled receipt counts as pending), never a
healthy-looking `running`. A worker records a `result` at the end of every turn
and stays up for the next, so `awaiting-input` outranks an earlier turn's
`completed`, and the stuck detector likewise keeps such a worker
`waiting-on-a-human` rather than finished.

**A launch whose session never starts.** A session writes its `init` event once
it has read its first message. One given a launch message that has written none
`PLANWRIGHT_STREAMJSON_INIT_BOUND` seconds after its start (default 600) is
taken as hung. The supervisor ends it with the processes that descend from it (one
whose parent has already exited is not found, as with `stop`), keeps what it
wrote as `failed-start.<epoch>-<attempt>.events.jsonl` and `.stderr.log` in the
worker's runtime directory (the newest few attempts, which no later launch
overwrites), and starts the session once more by itself. The new session gets
the launch message whole, followed by any `steer` sent during the wait, each
once; an `answer` or `steer` sent while the attempt is being replaced exits 4
with nothing written. If the retry writes no `init` event either, whether it
hangs or ends by itself, or cannot be started, the launch has
failed: `status` reads `ended` with `cause=no-init`, no pid file is left, and
one high-priority queue item (and its push) names the worker, says where the
logs are, and says to send again anything steered to it meanwhile. A worker
mission control launched keeps its place under the host-wide bound until it is
retired. An attempt that cannot be ended with all of those is not
retried, since what is left could run beside the new session; the launch then
fails the same way, and the item says so. A first attempt that ends by itself
before its `init` event is recorded as an exit, like any other, and not retried.
`launch` returns once the supervisor is up, so this outcome is read from
`status` or the queue, not from its exit code. During the wait and the retry the
supervisor stays up: a second `launch` or a `recover` is refused, and a `stop`
is final. The limit is set well past real starts, since ending a slow one costs
more than waiting on a hung one: over 1286 recorded launches on one computer,
many of them under heavy load, half took 7 seconds or less, 99 in 100 took 184
or less, and the slowest took 241. It counts the supervisor's own one-second
beats rather than the clock, so a computer that slept does not end a healthy
start. A resumed session (`recover`, `relaunch`) is sent no message and writes no
`init` event until one reaches it, so the limit does not apply to it.

A worker that parks itself on the operator (`mission-control-launch.sh wait
<name> --on operator`, then ends its turn) has no request pending, so the
prompt alarm never sees it. The same watch raises it instead: a stream-json
worker, reviewer or ad-hoc session of the program whose row records that
wait, with a pidfile left and its event log still ending at its last turn's
result, parked longer than `mission_control_worker_completed_grace`, wakes its
mission control as one `worker-parked-on-operator` event. The event names the
worker and ends with the first lines of that result, so the reader sees what
it waits on without opening anything. It is raised once per park: the park
starts at the later of that result and the moment the wait was set (the
launcher records it as the row's `waited` field), a message that starts the
worker's next turn ends it, and a turn that ends parked again is a new park.
A wait on CI or a ready flip is no park, and a kickoff relay, which waits on
the operator by design, is left out.

**When the mission control itself does not answer.** The alarm's wake reaches
the one session that should answer, which helps nothing when that session is
stuck. A second session-keeper watcher, `scripts/mc-escalate.sh`, raises what
a program's mission control leaves unanswered one level up, with no model in
the path. Three things qualify: a request of one of the program's own live
workers still pending `mission_control_escalation_window` past the alarm, a
worker still parked on the operator that long past its park alarm, and the
mission control's own tmux pane showing an open dialog for that long. Auto
mode's confirmation after blocked actions is one such dialog, and Remote
Control does not show it. Each becomes a `mission-control-escalated`
event in the hub program's store (`mission_control_escalation_hub`, when its
holder is live), and at twice the window a push to the operator through the
notification seam. With no live hub, or for the hub's own items, the first
level goes to the operator. Each level is raised once.

The operator's answer to such a dialog reaches the pane through
`scripts/mc-pane-answer.sh`. It delivers one digit to that program's own
mission-control pane, never a pane the caller names, and only against the
hub's decisions-log entry noting the operator's answer (`mc-decide.sh note
--shape answer`) about that very dialog: its subject names the dialog's
digest from the escalation, its answer is the digit, it was made after the
watcher first saw the dialog, and it is used once (a `pending` log line,
written before the keystroke, marks it used). The pane is read again just
before the keystroke, under the watcher's lock. It must show the dialog
whole: from the rule that opens it, with no line cut off as the
mission-control side panel's text, so a dialog with a side panel drawn
beside it is answered at its pane, as is one offering no label the relay
takes, and the watcher's escalation says so.
The digit's label must be one that answers this dialog and nothing more
(a short allowlist: Yes, No and their one-time variants), so a rule for
later calls, a mode switch or a trust grant is refused. Its `--help`
lists every refusal. With
`mission_control_escalation_hub: none`, and for the hub's own dialog, there
is no hub to record the answer, so such a dialog is answered at its pane.

`pending [<worker>...]` shows what those pending receipts are asking, so a
tower can bring the operator the actual decision rather than a count. For each
request the journal still reads `pending` (a spooled receipt is listed once it
is journaled, which is also when `answer` can reach it; every worker with one
when none is named, oldest request first; a name with no worker behind it gets
a warning on stderr and exit status 2, and the others are still listed) it
prints `== <worker> <request-id> <tool>`, then the
request with every line prefixed by `|` and a space. A Bash request shows its
command decoded, with any escape it does not decode left visible as escape
text, and a `+ {...}` line before it carrying every other input field but the
description, so a sandbox bypass or a background run is never hidden behind
the command. Any other tool shows its input JSON. Input past the script's
display bound gets a `-- truncated` line. An envelope that ends early (past the
script's read bound, or still being written) gets a
`-- request envelope ends early` line: fields past the cut, a later command or
a sandbox bypass included, are not shown, yet an `answer --allow` would apply
them. Every `--` notice prints before the request's content, so reading the
view through `head` never drops one. A missing, symlinked, or malformed envelope
prints `-- request envelope unreadable` instead. A worker that is positively
dead (every pid it recorded is gone, by `fleet-death-evidence.sh`, or its run
ended: no pid file left beside a complete result record) gets a
`-- worker dead` line under each header: nobody can answer those requests, and
the next `alarm-scan` settles them. A live worker whose input pipe nothing opens
for reading within `fleet_input_write_timeout_seconds` gets a
`-- input pipe has no reader` line under each header instead, so the state
shows before an answer is tried. Every worker is probed at once, under one
deadline the knob sets, so several wedged workers cost one bound, not one
each. The probes run as background jobs, which ignore ^C under dash, so an
interrupted `pending` leaves them to run out the bound; they write nothing to
the pipe and clear their own markers. The probe opens the pipe for writing and
closes it with nothing written, and runs only once the worker's capture is
newer than its supervisor's pid file: earlier, the supervisor may not yet hold
its own write end, and the probe's close would end the worker's input. That
gate compares wall-clock times, so a clock stepped backwards across a
relaunch, or a relaunch landing mid-probe, can still end a starting worker's
input; this is an accepted residual, since both need a relaunch inside one
probe. The request text is the worker's, so
it is treated as untrusted: control bytes are stripped (C1 bytes too, which
mangles some non-ASCII punctuation, the same trade the script's echo
sanitizer makes), a tool name that had to be altered carries a `:sanitized`
suffix, and because every content line carries the prefix, a command
containing a line that starts with `==` cannot pass for another request. The
verb answers, locks and re-queues nothing, and writes only its probe's own
open marker in each probed worker's directory, scratch that the probe removes
and a close clears. A worker directory that takes no marker is left unprobed,
with a warning on stderr naming the worker. A named
worker with no runtime directory, or a journal it cannot read, is exit 2
rather than an empty list. The shipped tower profile approves it through
the tower command guard like any planwright script, provided the tower calls it
by the resolved literal path (`<root>/scripts/fleet-streamjson.sh pending`, per
[plugin-script invocation](../doctrine/plugin-script-invocation.md)); a `~` path
or an unexpanded `$CLAUDE_PLUGIN_ROOT` falls to the permission prompt instead.

Every approval below also needs the command written plainly: one line of simple
commands with literal words, as [the tower posture](tower-posture-delta.md)
lists under "How a line is read". A command holding a variable, an assignment,
a loop or a redirect to a file prompts, so a worker names a path in full.

So that a worker's routine closing moves raise no prompt at all, its command
guard approves three own-unit acts under every self-approval policy: a plain
`git push origin <unit branch>`, a `gh pr edit <n> --body-file <file>` of its
own open pull request, and an `export` of its step context. An act may close
an `&&` chain of partners that each pass the guard on their own: a
`git add` or `git commit` the `own-branch` arm approves, and a gate task
(`mise run`, `lefthook run`, `bats`, a repository `tests/` or `scripts/`
script, a declared command step, or a declared check command naming no
program its write scan refuses, as the `worker_check_commands` row of
`docs/options-reference.md` lists), so `git commit -m <msg> && git push origin
<unit branch>` and `mise run check && git push origin <unit branch>` run
unprompted. A partner joined by `;`, a line break, `||`, `|` or `&`, a partner after
the act, and any file write, other git act, or plugin script other than a step
script or the step resolver `resolve-steps.sh` in the command keep it
prompting. `docs/options-reference.md`
(`worker_self_approval`) has the full conditions.

Three more routine classes need no policy arm. The operator's installed
`review-state.sh` (matched by its literal absolute path under the hook's
`HOME`) runs its `ledger`, `lock`, `register`, `unregister` and `sessions`
verbs, never `evidence run`, `inbox` or `loop`. A reply to, or a resolve of, a
review thread passes when the guard's own read of the forge shows the first
comment from a `[bot]` login and no comment from anyone but a bot or the
authenticated account itself, on the unit's own open pull request.

Outside the check commands below, `mix ci`, `mix format` and `mix test`,
with a short flag list and relative paths of the worktree, and a bare
`mix deps.get`, directly or through `mise exec --`, run unprompted only in a
session whose record names a
unit branch (the record of a `planwright/<spec>/spec`, `spec-rework` or
`amendment-<n>` branch names a PR base but keeps prompting), and only while
the diff of the worktree against the merge base with
`refs/remotes/<pr_base>`, the untracked and ignored
files, and the assume-unchanged and skip-worktree flags show nothing but
images. Anything else the PR adds or changes keeps prompting, documents
included (a base can read one as code), and so does an ignored `_build` or
`deps` directory, which can hold planted code, so this rule never runs
committed code unprompted. Step records keep the rule above: a `--start` or `--end` the
caller supplies prompts. So mid-task, with the worker's own edits and the
build directories in place, a test run passes only as a check command in the
session record: one the repository declares (`worker_check_commands` in
`docs/options-reference.md`), for example
`mise exec -- mix test <path>...;mise exec -- mix test;mise exec -- mix deps.get`,
or a detected stack's routine command, which `worker_stack_checks` adds by
default. Either way the worker runs its own code through the runner: a
repository that wants those runs to prompt sets `worker_stack_checks` to
`false` and declares none.

Every rule reads a command with its routine wrappers taken off: leading
locale and test-partition assignments in any order (`LANG`, `LC_ALL`,
`LC_CTYPE`, `LC_COLLATE`, `LC_MESSAGES`, `LC_NUMERIC`, `LC_TIME` and
`LC_MONETARY` with a plain locale name, `MIX_TEST_PARTITION` with a
plain word, and `ELIXIR_ERL_OPTIONS` holding only the `+fnu` family of
filename-encoding flags), then `nice` bare or as `nice -n <0..19>`. Any other
leading assignment still prompts, since it can change what runs (`PATH`,
`LD_PRELOAD`, `BASH_ENV`, `HOME`, `GIT_*`, `MISE_*`, `MIX_ENV`, `MIX_EXS`,
`ERL_*`, or an `ELIXIR_ERL_OPTIONS` carrying `-eval` or `-pa`), and so does an
own-unit act spelled with a wrapper. The step-context `export` may carry
those locale and partition names too. A run's output may go to a file in the
worker's own scratch root (a literal path or `$TMPDIR/...`), read back with
`tail`; output anywhere else keeps the run prompting.

Before spawning a worker-profile session, `launch` proves the auto-approve
hook the worker will run (`scripts/worker-command-guard.sh` under the plugin
root the dispatch-env wrapper exports, run through that wrapper so it sees the
worker's environment, with no session record, since the launcher's own is not
the worker's and the worker's holds every root outside its worktree to HEAD
as no record does)
will approve the worker's opening move — the
`<root>/scripts/resolve-rule-doc.sh` call `/execute-task` makes before any
task work — once per root the worker could run scripts from: the launcher's
own root, that plugin root, and every root `scripts/resolve-installed-roots.sh`
names (Claude Code's `installed_plugins.json` record and its marketplace
cache), including any it refuses to trust because the root is reached through
a symlink. A root the hook does not approve refuses the launch with exit 9,
naming the root and the command, because the worker would otherwise pend on
exactly that call with nothing to say so; a hook that is missing or not
executable, or a proof that could not run at all, refuses the same way. So
does a hook root (the plugin root the wrapper exports) without an executable
`scripts/policy-guard.sh`: the worker profile leaves merges and history
rewrites to that guard, and a hook that cannot run refuses nothing. So does an
exported plugin root that does not resolve from the worker's directory, since
none of the worker's hooks would run from it; the refusal names that root.

A launch or relaunch given `--mise-task-edit` or `--lefthook-edit` also proves
that hook root's `scripts/worker-mise-edit-guard.sh` judges the opted-in names:
a write of each name set outside the worktree (`mise.toml`, `lefthook.yml`)
must be refused with exit 0 and the hook's one line of hook JSON, and a plain
file there must pass. The generated profile drops those names' broad denies,
so a copy that does not judge them (one from before the opt-in, a missing one,
or one that refuses everything) refuses the launch with exit 9, as does an
unresolvable root. That proof guards containment rather than approvals, so the
knob below neither skips nor softens it. A relaunch runs it and checks the
profile still generates, into a scratch folder, before the stop, so a refused
relaunch leaves the running worker's profile as it was. A resume
(`--resume-session`) takes neither flag: it keeps the opt-ins its launch
recorded.

`PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT` is `refuse` by default; `warn`
downgrades every approval refusal above to a warning and launches, `off` skips
the approval proof, and any other value is a usage error. The installed roots
the proof covers are read through the same resolver the hook trusts them from, so that set cannot
diverge between the two; the hook's remaining arms (`PLANWRIGHT_ROOT`,
`CLAUDE_PLUGIN_ROOT`, `<claude-dir>/planwright`, its own location) are trusted
without a proof of their own.

**A stream-json worker never backgrounds a command.** A stream-json session
takes its turns from stdin, and a background job's completion notice starts
no new turn there. So a worker that runs a command with `run_in_background`
and then ends its turn waits forever, and looks stalled. `launch` asks the
dispatch-env wrapper for the mark through `PLANWRIGHT_LAUNCH_BACKEND`, and
the wrapper, which drops an inherited mark in every form, sets the
session's `PLANWRIGHT_SESSION_BACKEND=stream-json`. The worker profile's
`scripts/background-job-guard.sh` refuses a backgrounded Bash call when it
is set. The refusal tells the worker to run the command in
the foreground with an explicit timeout, and to split a longer run into
bounded calls. It refuses a backgrounded call the worker meant to wait on
inside its turn too, since the hook cannot tell the two apart. A tmux
worker resumes on the notice and never carries `PLANWRIGHT_SESSION_BACKEND`,
so the guard leaves it alone. The launch preflight warns when the worker's
hook root has no `scripts/background-job-guard.sh`.

The worker profile also wires `scripts/noop-padding-guard.sh` beside it, a
deny-emitting hook (the command guard is allow-only) that refuses a Bash
command carrying no-op padding, which only looks different to the permission
check, or a process held open for nothing:
a redirect to or read of the null device, `|| true` or `; true`, a
pass-through `| cat`, an empty heredoc, `cat >` with no input, a placeholder
write, an empty function, a bare `echo` or `echo ok`, `true` or `:` as a step,
`python3 -c 1`, `cd .`, `cd X || cd X`, `cd X; cd -`, a zero-count `head` or
`sed -n 1,0p`, a fixed or `mktemp -u` name under `/tmp`, and `tail -f` on
`/dev/null` or `sleep infinity` (a holder nothing reaps; uutils `tail`
busy-wakes on `/dev/null` too). Each refusal
names the shape and the alternative: send output you do not need to a file in
your own `mktemp -d` scratch directory, and use full paths; wait with `sleep N`,
or follow a real log file as `timeout N tail -f <file>`. It reads the command
quote- and heredoc-aware, so the same words inside a string, a heredoc body or
a file's content pass, and a command it cannot follow (a subshell, a backtick,
a substitution inside double quotes) is deferred whole, as is a command that
hides the padded verb behind a wrapper such as `env` or `sudo`. The holder
check looks through `timeout`, `nohup`, `setsid` and `exec`, and reads a shell
`-c` body and a command or process substitution word for a holder at a command
position, so `bash -c 'sleep infinity'` is refused and `bash -c 'echo sleep
infinity'` is not. A `/tmp` path
is refused only as an unquoted word or a redirect target. The launch
preflight does not check for this guard's script. It cannot judge an
unused variable, a `mkdir -p` of a directory that exists, or a `sed` that
replaces a line with itself from the text alone; those stay with the
supervisor.

`stop <worker> [--grace <secs>]` is the close: it terminates the supervisor and
its children (SIGTERM, then SIGKILL after the grace, since children do not
reliably die with a parent SIGTERM) and releases the locks, scratch temp, and
attention record the worker held. Before each signal it stops the whole tree
with SIGSTOP and re-reads it until nothing new appears, so a child forked while
the close runs cannot be reparented out of reach; a close interrupted in that
window continues the tree before it exits, and only a SIGKILL of the close
itself can leave the tree stopped for the next `stop` to finish.
`--grace` takes a whole number of seconds
within the bounds the script declares; run `stop` with an out-of-range value to
have it name them. The event capture, the persisted session, the rate-limit
reading, and the receipt journal survive a stop: they are the durable record,
not runtime. So does the worker's scratch root, the directory its launch
exported as its `TMPDIR` and named in its session record: it belongs to the
worktree, so every plain stop, `recover`, and relaunch of the worker finds it
again, contents and all, on every rung, until the host reboots or its
temporary-file cleaner ages the files out. The root is a short owner-only
directory inside `/tmp/planwright-<uid>`, a parent only this user may open,
as tmux keeps its sockets (`PLANWRIGHT_FLEET_SCRATCH_BASE` names another
parent, which must be this user's, closed to everyone else, and short enough
to keep worker socket paths within Linux's limit);
`scripts/fleet-scratch.sh` places it and records it in
`<fleet home>/scratch/<key>.tmpdir`, and a close or reclaim removes a root of
this layout only when that record names it. It stays short because Linux caps
a Unix socket path at 108 bytes, so a root under the fleet home left a worker
no socket in its `TMPDIR`, and it stays out of `~/.claude` because a path
there reads as a settings path to the guards a worker's tests exercise. On the stream-json
rung it is the worker's own, keyed by worktree and handle
(`worker-session-record.sh write --session`), because every session mission
control launches from one checkout shares that worktree. A final close
(`stop --final`, which a reap through `fleet-cleanup.sh process` and a
mission-control retire make) removes it, taking that session's files alone.
The other rungs record the worktree-wide root, which their final close
removes. Roots of the earlier layout, under `<fleet home>/scratch/<hash>`,
have no record and go by their shape instead: a worktree-wide one stays,
dropping only the pointer, while another stream-json worker records it or a
session's root sits in it, and a worker's next launch or `recover` moves it to
a short root, its old files left behind. `fleet-cleanup.sh worktree` removes the
worktree's root, every session's, and any of the earlier layout when it
reclaims the worktree. The
journal survives as a file but not untouched — the close
marks its still-`pending` receipts `undeliverable` and discards any spooled
receipt, because a close
makes them undeliverable by definition and a receipt left pending is what
`alarm-scan` re-queues a decision item from. A stop never touches the worktree,
the branch, or the unit's fence: the release set is exactly the reproducible
resources, and worktree reclamation stays with `fleet-cleanup.sh worktree` and
its positive-evidence checks.

Every approval the worker command guard grants also leaves a trace: one line
in `<fleet home>/allow-audit/<record-name>.log`, the directory its session
record names, carrying the time, the session id, the approving arm, and the
command's SHA-256, never its text. This is not the fleet audit trail under
`<fleet home>/audit/`. To check whether a suspected command was auto-approved,
hash the command string from the transcript with its trailing newlines
removed (`printf %s`) and look for the hash. A stop, a reap, and a worktree
reclaim all leave the log in place; a later worker launch prunes it once it
is older than `worker_audit_log_retention_days`. A record that names no usable
log home leaves the worker without the `own-branch` and `scratch` arms, so
those arms never approve a write with no log to trace it in; the options
reference lists what the line records and when a write goes unlogged.

A step record whose times the worker sets by hand always prompts. The guard
never approves a `step-record.sh write` other than a `--completion` write, nor
any write carrying `--start` or `--end`, under any policy value and however
the call is spelled, so every skill, prompt and full-suite record a worker
writes waits on an approver, who can check any times it names against the
session's own events; a skill or prompt record naming none takes the core's
readings from its `step-record.sh begin`. Unattended, that prompt parks for the
operator like any other the policy does not cover. Command steps are
untouched: `step-run.sh` times their records itself. So it does for a skill
step whose row is `in-session`, between `step-run.sh begin` and one
`end --outcome`, which is how `/polish --nested --step-run <run>` records
its convergence run with no prompt; such a record still answers to the
window floor and to the session events audit, which holds its start to
the Skill call. Every other step-script
call passes only on the worktree the session record names, and only in the
verbs the profile's `_about` lists. A call of a shim's retained shell body
(`step-record-shell.sh`, `step-run-shell.sh`) never passes, however it is
spelled: the body records past the core.

Processes are matched on the worker's state directory and on the pids that
directory records, never on a process name or command pattern — the guarantee
is that a stop cannot reach an operator's own `claude` session by resembling
it. The pid half is only as good as the pid files: a pid recorded before a
crash and reused by the host in the meantime is signalled, which is why a stop
clears those files once it has confirmed the tree is gone.

Exit codes are the machine-readable half: `0` for `stopped` and for
`already-closed`, `6` for a `partial` close naming the classes still held, `3`
for a close refused because it was asked for from inside the worker's own
process tree, and `2` for an unknown handle or a process table the close could
not read. The `3` and the second `2` are both refusals to attempt the close, so
a caller retries them at its peril: a self-hosted close is refused
deterministically and will never succeed from that process.
A repeat stop takes exactly what is still held, so
`already-closed` means every class is free and nothing was signalled; a repeat
after a partial close retries only the remainder. A stop does not remove the
worker's dispatch registry record: the periodic sweep retires it, marked
closed, once the worker's death evidence is positive, and until then
`fleet-status.sh` keeps listing the stopped worker.

`stop <worker> --observe` runs the same checks and releases nothing: it prints
`stop <worker> would-release=<classes>` for what a close would take now, or
`already-closed`, and exits `0`. The periodic sweep's observing mode records
its would-have closes from it.

Two adjacent refusals ship with the verb. `recover` breaks a `recover.lock`
whose holder is gone, so one hard kill mid-recovery no longer disables recovery
for that worker; and `launch` elects a single initiator, so a second launch for
a worker that already has one in flight is refused with exit 3 rather than
orphaning the first supervisor. The same refusal covers a worker whose state
still records a live process, which includes a live worker under a dead
supervisor — that case wants `recover`, not a second `launch`.

The headless rung closes the same way: `fleet-dispatch-headless.sh stop
<worker> [--repo-root <dir>] [--grace <secs>] [--expect-dir <dir>] [--observe]` takes the handle `launch`
printed (`headless-<spec>-task-<id>`) and gives the same results, the same exit
codes, and the same refusals, because both verbs run one shared close
(`scripts/fleet-stop-lib.sh`) and one fixture table pins it on both rungs
(`tests/lib/fleet-stop-table.sh`). What differs is only what each rung
acquires. The headless runner takes no lock of its own, so its release set is
the process tree, the completion write's staging temp, and the attention
record; the prompt, the captured result, and `stderr.log` are the run's record
and are kept. A unit the close terminated reads `completed 143` in `status`,
the record the runner writes when it is terminated gracefully, so a
re-dispatch reclaims it like any finished unit. A unit whose run had already
ended keeps its own record, a `died` verdict included. Unlike the stream-json
close, this one never clears the runner's pid file, which `status` and the
launch guard still read; instead the file seeds a close only on a host whose
`ps` truncates argv, and never once the unit carries a record. On a host whose
`ps` shows full argv a pid the host has since reissued is therefore never
signalled; on one that truncates it, the file is the only way to find a live
runner, and a dead runner's reissued pid can still be reached.

The two session-grade rungs, verb by verb:

| Lifecycle operation | `stream-json-persistent` (`fleet-streamjson.sh`) | `headless-oneshot` (`fleet-dispatch-headless.sh`) |
| --- | --- | --- |
| Open | `launch <worker> <scope> --prompt-file <file>` | `launch <spec> <id> --worktree <dir>` |
| Liveness and completion | `status <worker>` | `status <spec> <id>` |
| Close | `stop <worker> [--grace <secs>] [--observe]` | `stop <worker> [--repo-root <dir>] [--grace <secs>] [--expect-dir <dir>] [--observe]` |
| Resume a crashed worker | `recover <worker> [--cwd <dir>]` | none: a one-shot is re-dispatched, not resumed |
| Relaunch a live worker under the current profile | `relaunch <worker> [--grace <secs>]` | none: a one-shot is re-dispatched, not resumed |
| Bring a live worker back as it was launched | `relaunch <worker> --as-launched [--grace <secs>]`, then `release <worker>` for messages it held back | none: a one-shot is re-dispatched, not resumed |
| Read a pending prompt | `pending [<worker>...]` | none: a one-shot has no pend path |
| Answer a pending prompt | `answer <worker> <request-id>` | none: a one-shot has no pend path |
| Steer in flight | `steer <worker>` | none: the rung advertises no steer |

The first three rows are the lifecycle, and both rungs expose all three. The
rest follow from what each rung advertises in the capability contract, not from
a missing close.

A worker reads its permission profile (the `--settings` fragment) once, at
session start, and the launcher resolves the self-approval policy and the
other launch-time inputs from config into the worker's session record once, at
launch. A change to either therefore reaches a running worker only by
relaunch. `relaunch <worker> [--grace <secs>]` is that relaunch for a live
stream-json worker: a plain `stop`, which keeps the scratch root, then
`recover --cwd` with the directory the worker's launch recorded, so the resumed
session gets `--resume <session id>`, the installed profile's path, and a
session record rewritten from current config, whichever directory the verb is
run from. The model tier is re-resolved too: `allocation-apply.sh plan` runs
in that directory at the allocation key and unit the launch recorded
(mission control's launcher records its kind's key), or at
`orchestrate_dispatch` under the worker's handle for a launch that recorded
none, and the resumed session gets `--model` and `--effort` for each dimension
that does not resolve to `inherit`; a tier model, effort or reservation the
launch recorded is handed back to that plan as an override. A launch's
`--mise-task-edit` and `--lefthook-edit` opt-ins are kept too: the relaunch
regenerates the worker's per-launch settings profile, and a profile it cannot
generate is exit `7`, as is an opt-in record a recover or relaunch cannot
trust (see
[the permission-matcher model](permission-matcher-model.md#the-mise-task-file-opt-in)).
Any other extra argument the original launch passed after `--` is not carried
over. (`recover --cwd <dir>` is
available on its own; without it a recover
resumes in the caller's directory, and a session resumes only from the one it
started in.) One relaunch runs per worker at a time. Everything the resume
depends on is checked before the stop, and a refusal leaves the worker
running: exit `3` for a relaunch already in flight, a worker that is not
running (that is `recover`'s case), a lock of the release set held by a live
process other than the worker's own, no recorded launch directory (a worker
launched before the directory was recorded; stop it and run `recover --cwd`
from its worktree), or a tier that does not resolve; exit `4` for no usable
session id; exit `7`, `8` or `9`
for the profile, wrapper, and preflight checks `launch` makes; exit `2` for an
unknown handle, as for `stop`, and for a next start that cannot be recorded.
After the stop, a partial close is exit `6` and a failed resume exit `5`, each
naming the `recover` to run.

`steer` is the primary steer on the stream-json rung: a tower message becomes a
user turn on the worker's own stdin, under the same `[planwright tower relay ->
<worker>]` header the tmux relay pastes, read from a file so its text is never
part of a command. A steer to an idle worker opens a new turn, so it retires the
previous turn's `result`: the worker reads `running` again until that turn
records its own. A steer delivered while the worker is still inside a turn is
not read at once: the session takes it when the tool call in flight returns,
folding it into that turn, or, when the turn is already writing its answer,
as the next turn once that turn's `result` lands (the session reading it then
retires that `result`, so the worker reads `running` again). A long-running
command or bounded wait therefore delays it. A worker reads as idle when a
result is on record or, for a resumed session waiting for its first frame,
when its capture still ends at its last turn's result; `steer` says on stderr
that the message is queued whenever the worker was not idle. Written is not
read, so each steer frame carries its own uuid, recorded in its receipt row,
and the worker runs with `--replay-user-messages`, whose replay of the frame
records the steer as read. A steer is reported unread, once, by the
supervisor's tick or `alarm-scan`, as a high-priority queue item and push
naming the message file to re-send, when `PLANWRIGHT_STREAMJSON_STEER_GRACE`
seconds (default 60) have passed since the `result` or exit record written at
or after it, or, when none has been written and the worker was idle as it was
sent, since it was sent. The session reads frames in order, so an unread steer
sent before one so judged is reported with it. A runtime with no replay record
(a worker an older planwright launched) is never judged, nor is a steer sent
before that record, nor one sent before the stop of an as-launched relaunch,
which answers for it.

Never write a frame into a worker's `in.fifo` by hand. The
worker reads one JSON line at a time, so a frame missing its newline runs into
the next one and kills it. Every frame the supervisor writes, `steer`'s,
`answer`'s, and the launch prompt, is checked before any byte is written: one
newline-terminated line, no raw control byte, a valid JSON object nested at
most 512 levels deep. A frame that fails is refused with exit 2 and nothing is
written. A steer shaped like a new unit of work (a skill command, a launch
brief) is refused with exit 5 and nothing written, unless the
mission-control launcher registers the worker as a tower, orchestrator or
mission-control session: workers are short-lived, so new scope and each new
review round go to a fresh worker carrying a handover brief. `--retask
<reason>` delivers it anyway and logs the override once delivered (an
override that could not be logged is refused, exit 2);
`scripts/retask-guard.sh --help` holds the rule. A steer to a worker whose
input pipe no process holds open for reading is exit 4 with nothing written,
as for `answer`.

**Where the capture lives, and the secret-scan surface.** Each worker's
event-stream capture (`events.jsonl`, plus its stderr log, the logs kept from a
failed start, session id, receipt journal, request envelopes, newest rate-limit reading, which
[docs/quota.md](quota.md) describes, the launch arguments in `launch-record`, and the text of
steers in `kept/` and `restart.d/`) is written under the cross-spec
fleet home at `<fleet-home>/streamjson/<worker>/` — outside every checkout,
so it can never be committed, force-added, or pushed. The capture holds
worker-authored conversation content and tool traffic: treat it as
sensitive. The repository's secret scan (`mise run scan:secrets`, gitleaks
over committed files) therefore does **not** cover this location — that
exclusion is by construction, not oversight. Do not copy capture content
into committed files; anything quoted from a capture into a spec, brief, PR
body, or observation must pass the artifact data-hygiene rule
(doctrine/security-posture.md) first.

At dispatch, `/orchestrate` **autodetects** which backends are actually present
on the host and collects each one's advertised set. It then resolves
`dispatch_backend` through the config overlay (the per-spec map entry first,
then the global value). The semantic `full-session` walks the ladder below to
the richest present non-interactive session-grade rung — it never silently
selects an interactive backend (an unattended tower has no one at the keyboard
to drive one); the one attended wrinkle is the **tmux-context ask**: a tower
that is itself running inside tmux asks once per tower session whether tmux
joins the candidate set (non-blocking — unanswered resolves unattended, the
answer persists spec-locally so later steps re-read it). An explicit literal is
honored when present — a configured value is your standing answer, interactive
included — and fails closed to Awaiting input when the host does not advertise
it. Because `full-session` is the shipped default, that standing answer always
exists, so attended runs do not re-present the backend choice; `detect |
present` stays available to inspect the advertised set on demand.

### Bringing a session back as it was launched

`relaunch` moves a live worker onto what is installed now. `relaunch <worker>
--as-launched` is for a session that hangs: it stops the session and resumes it
with every instruction it had not read, once the parts listed below are the same
as at its launch. When one differs or cannot be read, it leaves the session
running and says why. Nothing starts it by itself.

**What a launch records.** Every launch and resume writes `launch-record` in
the worker's state directory, and one that cannot be written fails the launch.
An as-launched relaunch works the same facts out again and refuses when one
differs, naming it. The owner the launch recorded has to be the one the
registry names, so a session launched by a caller that gave its tower's session
id or process id, and no `PLANWRIGHT_TOWER_ID`, is refused. It compares:

- the settings profile and the permission policy of the session record, by
  content, whether the session runs in the sandbox, and the settings that gives
  the sandbox;
- the permissions, hooks, sandbox, plugins and other keys of the user's, the
  project's and the local Claude settings, except the keys that only change the
  display, each with the file it comes from, and the managed settings files
  whole;
- the scripts that the hooks in those files and in the profile name, the files
  given to them as arguments, and the interpreters: one in the system's own
  folders by its path, and by the place a link outside of them leads to, any
  other by content;
- the `.mcp.json` files from the launch folder up, and out of the user's
  `.claude.json` the tool servers, what its entries for the launch folder and
  the main checkout say about tool servers and allowed tools, and whether either
  folder or one above it is trusted. A `.claude.json`, or an entry in it, that
  sets nothing equals none;
- what the launch arguments after `--` name: a tool server, agents or prompt
  file, a plugin, and of an added folder the settings and the frontmatter of
  its skills, commands and agents;
- every plugin a settings file does not switch off, the synced ones and those
  `CLAUDE_CODE_PLUGIN_DIRS` names among them: the whole of one that has `hooks`,
  `.mcp.json`, `.lsp.json`, `settings.json`, `bin`, `monitors` or a `SKILL.md`
  at its root, or whose manifest does more than describe it, else the
  frontmatter of its skills, commands and agents. The planwright in use counts
  by its hook registry, the scripts that judge a permission, its tool servers,
  its manifest without the version, the description and the keywords, and that
  frontmatter, any other installed planwright as every plugin does;
- the frontmatter of the user's, the project's and the managed skills and
  commands, the user's and the project's agents whole, and a skill folder of the
  user or the project with a plugin manifest whole. The project's are looked for
  from the launch folder up to the top of its repository, and in the main
  checkout;
- the Claude configuration folder, the variables that decide the model's
  address, provider and names, those of Claude Code and planwright that change
  what a session may do, and of the shells, Python, Perl, Ruby, Node and the
  loader `ENV`, `SHELLOPTS`, `POSIXLY_CORRECT`, `ZDOTDIR` and every name that
  starts with `BASH`, `PYTHON`, `PERL`, `RUBY`, `GEM_`, `NODE_`, `LD_` or
  `DYLD_`, exported functions of bash included. The files that
  `CLAUDE_ENV_FILE`, `CLAUDE_CODE_SHELL` and `BASH_ENV` name count by content.

A change to anything that is not on this list is not noticed. `PATH` is not
compared.

A file that counts by its content counts by whether it can be run too, but for
the settings profile, the permission policy, the sandbox's settings, the user's,
the project's and the local settings, those of an added folder, `.claude.json`,
planwright's manifest and `.mcp.json`, and a file that counts by its
frontmatter. That starts at the line that opens it.

What cannot be read, or does not say clearly what it names, counts as a
difference, so the restart is refused. That holds for:

- the name of a file, a folder or a plugin, a link's target, a hook command, or
  a path in a variable or an argument, with a control character in it, such as a
  line end or a tab;
- a settings file, or the manifest of an installed, synced or named plugin, that
  is not one JSON object;
- a link in a folder that counts whole that leaves the folder on its way, or
  leads into what is left out of it (below);
- an added folder with a skill folder that is a plugin, `--plugin-url` and
  `--settings` after `--`, and an option this list does not know with a path
  after it;
- `CLAUDE_CODE_SHELL_PREFIX` or `CLAUDE_CODE_PROCESS_WRAPPER` set, one of the
  three variables above that holds no plain whole path, and `NODE_OPTIONS` with
  anything but options without a value and a number for an option whose name
  says `max`, `size`, `limit` or `timeout`. An option that loads a module,
  or whose name says `config`, refuses in every form;
- a settings file, the profile and the managed ones included, whose `env` sets
  one of those five variables, `NODE_OPTIONS`, `HOME`, `CLAUDE_PLUGIN_ROOT`,
  `CLAUDE_PROJECT_DIR`, `CLAUDE_CODE_PLUGIN_DIRS`,
  `CLAUDE_CODE_PLUGIN_CACHE_DIR` or `CLAUDE_CONFIG_DIR`;
- an installed plugin that no settings file switches off and whose entry names
  no `installPath`;
- a hook command in any but a plain form.

Plain is a script by its whole path outside of the system's own folders, or
`sh`, `bash`, `dash`, `zsh`, `node`, `ruby`, `perl` or `python` (which may carry
a version, as in `python3`) with a script by its whole path and no option before
it, each with plain arguments; quotes; `$HOME`, `$CLAUDE_PROJECT_DIR` and
`$CLAUDE_PLUGIN_ROOT`; several of those joined by `;`, `|`, `||` or `&&`, or
held together by `{ ...; }`, unless another command reads what the group prints;
and `echo`, `true`, `exit` and `>&2`, unless another command reads what they
print. A path that does not start at the root moves with the session's folder,
so it is not plain, and neither is an argument that names a program found
through `PATH`, a file in the launch folder by its bare name, a folder other
than the launch folder and the top of its repository, or a path that is not
there, or a program with arguments that is no script. The words given to a guard in the script
folder of the planwright in use are plain. A hook that needs more can put it in
a script of its own.

A plugin whose hooks write into its own folder, as Python does with
`__pycache__`, differs once they have run for the first time.

A file of planwright or of a plugin counts by its path from the root it belongs
to, so the same content installed at another path is no difference. Any other
path counts whole. Left out of a plugin are a `.git` in it and what Claude Code
marks at its root while a session uses it (`.in_use`, `.orphaned_at`). A path
in a variable that does not start at the root is taken from the launch folder.

Working this out is given `PLANWRIGHT_LAUNCH_RECORD_SECONDS` (default 120).
Past that a launch is refused, as for any record that cannot be written, and so
is a restart.

The list is wide on purpose: a wider one only refuses more. A session whose
worktree changed to another task branch since its launch has another permission
policy, so it is refused too, and so is one launched before an update that
touched any of the above. The versions of Claude Code and planwright are
recorded at each start (`runs`) and do not refuse.

Each of these is kept as a digest under a private key made on that machine, so
the record shows no settings and no address, and no notice prints a digest. The
name of a part is in clear, in the record and in a refusal, and can hold the
name of a plugin, a skill or a folder. The owner, the model, the effort and the
arguments given after `--` are kept as they were given, a path among them
included, because the resume needs them back. The state directory is readable by
its owner only. The key is `launch-record.key` in the fleet home, made by the
first launch, recover or relaunch that needs it; without it no session launched
before can be brought back this way. A managed settings folder in another place
than Claude Code's own is named by `PLANWRIGHT_MANAGED_SETTINGS_DIR`, which adds
that folder to the comparison.

**What it checks before the stop.** The conversation file has to hold the
launch message and has to show, for each steer, whether the session read it. A
message from another session that waits unread, one the session holds back for
approval, a prompt nobody answered, an event stream that cannot be read, or a
steer that was not kept and that the conversation file does not show as read
refuses the restart (exit `3`). After a steer whose receipt could not be
written, every such restart is refused until the worker is launched afresh;
where even that could not be noted, `steer` says so. What the restart must leave
as it was (the head, the branch, the index, every changed or untracked file, the
start of the conversation file) is recorded first, within
`PLANWRIGHT_RESTART_RECORD_SECONDS` (default 60), or the session is not
stopped.

One case it cannot see. When the whole process is suspended, a message another
session sends it waits in a socket and shows in neither file. The restart then
goes ahead and that message is lost. Measured on Linux with Claude Code
2.1.358: the sending session was told "Failed to send", with the delivery
unconfirmed. A sender may ignore that.

**What it sends.** After the resume it compares the record again. If nothing
differs it sends one fixed message (the session was restarted, no new work is
asked, a last action whose outcome is unknown is checked before it is repeated,
an open question is asked again), waits up to `PLANWRIGHT_RESTART_READ_SECONDS`
(default 180) until the conversation file holds it, and then sends each unread
instruction again, whole, once and in order, under the `--retask` it was first
sent with. A steer is kept under `kept/` until the conversation file holds it;
a receipt alone does not count.

**When it does not get to its end.** Each of these is said on stderr and as an
item in the decision queue, but for a stop that ended nothing, which is said on
stderr only, and an earlier restart that was cut off, which is an item only.
Instructions are named by their id and never by their text. A relaunch killed
outright says nothing: the next verb that is refused does.

- Something differs after the resume (exit `5`): nothing is repaired, and every
  message is held. When the session names itself by another id, the fixed
  message has gone out already and the instructions are held. Look at what is
  named, then send them with `fleet-streamjson.sh release <worker>`, typed in a
  terminal of your own. It refuses a session and an unattended pass, and does
  nothing when no message is held. Once the session has ended they cannot be
  released; give the restart up as below.
- The stop ended nothing: its own exit code comes back, `6` among them, the
  session runs on and no restart is open.
- The stop ended only part of the session (exit `6`), the resume failed or the
  session did not read the fixed message (exit `5`), or a signal cut the
  restart off (the signal's own exit code): the restart stands half-way, and
  nothing retries it. To give it up, remove the `restart` file in the worker's
  state directory; then `stop`, `recover` and `relaunch` work as usual. An
  instruction the report names may have been read all the same, so look before
  you send it again.
- An earlier restart was cut off while it sent an instruction: nobody can tell
  whether that one went, so it is never sent again, and you are told once.

While the session runs on, a restart is refused with exit `2` when it, or the
start that would follow it, cannot be recorded, and when `--grace` or
`PLANWRIGHT_RESTART_READ_SECONDS` is no whole number in its range. A settings
profile that cannot be read or generated gives exit `7`, and the checks the plain
form makes too keep their codes. Anything else that is compared or taken before
the stop gives exit `3`, a wrong value of the other two limits included, which
take six digits at most.

From its start until its last instruction is sent, and while it is held or
half-way, a `steer`, `launch`, `recover` or `relaunch` from anyone else is
refused with exit `3` and nothing written.

## The degradation ladder: quality degrades, safety never

When the configured or richest backend is unavailable, the fleet descends a
richest-to-safest ladder ordered by advertised capability, not by name:

1. **Interactive multiplexer with steer** — session-grade, observable,
   steerable, parallel (tmux today).
2. **Interactive multiplexer without steer, or a headless `claude -p` pool** —
   session-grade and parallel, but ambiguity can no longer be steered away
   mid-flight, so it routes to the decision queue instead.
3. **In-harness background subagent** — parallel with isolated context, but
   in-harness: no observe, no steer, workers do not survive the tower.
4. **Synchronous in-session** — the terminal rung (below). No external
   substrate at all, so it always works.

`print` sits off the autonomous ladder: it defers the spawn to you, so
planwright is not driving the worker and never descends *to* it on its own.

Two properties hold on every rung:

- **Degrade capability, never safety.** A descent only ever costs execution
  richness (steer, observe, parallelism). A descent that would drop a *guard*
  is refused — the run aborts rather than trading safety for progress. The
  guards: the worker-settings deny profile (the restricted permission set
  workers run under — reviewed and installed by you, with sign-off, never
  applied by planwright itself), the merge floor and append-only pushed
  history ([Human Gates](../doctrine/human-gates.md#the-floor)), and the
  execution freshness gate (the pre-dispatch check that the spec is unchanged
  since its sign-off).
- **Never silent.** Every descent is logged and surfaced; you can always tell
  which rung you are on.

### Runtime failover

If the chosen backend dies mid-run (the multiplexer server goes away, the
harness loses the subagent runtime), the tower descends **one step** — to the
richest guard-preserving backend still present, skipping absent rungs —
and records the effective
backend spec-locally (in the spec's dispatch-state directory,
`<spec-dir>/.orchestrate/` by default — this effective-backend record never
lands in `tasks.md`, which stays a clean derived ledger), and surfaces the
downgrade:
a logged note, plus a human-facing entry in the spec's `## Awaiting input`
section of `tasks.md`, which the decision queue mirrors — so the downgrade
shows on the attention surface. A second failure descends
one more step, down to the floor. There is no silent downgrade path.

And there is no unsafe one: when nothing safe remains below (the floor itself
failed, or every remaining rung would drop a guard), or the downgrade record
cannot be written, the tower does not press on — it stops and escalates the
same way, an `## Awaiting input` entry asking for your decision. Fail-closed,
never unrecorded.

### The synchronous terminal rung

The floor of the ladder is a contract implementation, not an error state: units
run one at a time in the tower's own session, with a context clear between
units so each starts with bounded context. Slower, but fully functional — every
guard, gate, and review the rich backends run also runs here. A host with
nothing installed beyond Claude Code still operates the whole pipeline.

## Bringing your own backend

A new terminal or multiplexer plugs in by advertising the contract — no edit
to planwright's skills. You ship an executable `planwright-backend-<name>` on
`PATH` that answers `advertise` with one capability line (nine fields; legacy
six- and eight-field lines still parse with fail-safe defaults);
`/orchestrate` autodetects it, reads the set, places it on the ladder, and offers
it like any shipped backend. A backend whose advertisement is missing or
malformed is never selected (unknown capabilities fail safe). The exact adapter
protocol lives in
[the contract doctrine](../doctrine/backend-capability-contract.md#adding-a-backend).

## Self-management: bounded context, disposable towers

Long fleet runs manage their own context instead of quietly degrading:

- **Per-step isolation** (`dispatch_isolation: per-step`, the default): a
  unit's implementation and each step the convergence point runs take their
  own fresh session seeded by `/resume`, so context stays bounded and each
  review's perspective is uncontaminated by the step before it. Backends that
  cannot spawn fresh sessions approximate it with context clears. `per-unit`
  keeps the whole unit in one session for constrained hosts.
- **Context-budget auto-heal**: a tower tracks its completed-step count
  against `context_budget_threshold` and, on nearing it, performs the
  [continue-as-new handover](../doctrine/context-budget-autoheal.md): it
  launches a fresh tower with `scripts/fleet-tower-launch.sh <spec>
  [--unattended]` (a detached headless session named
  `planwright-tower-<spec>-<epoch>-<pid>` under the tower profile, whose printed pid
  the retiring tower confirms alive before it stops) that rebuilds the
  entire in-flight picture from
  durable state (the `tasks.md` snapshot, `gh`, branches, markers, the worker
  registry) and stops. Nothing in-memory is passed — which is also the crash
  story: a tower that dies without handing over is rebuilt from the same
  disk state by the next one.

## Tower crash recovery: the watchdog and the resume signpost

An *ungraceful* tower death (host reboot, killed terminal) never hands over.
Recovery is mode-aware (fleet-autonomy D-4), keyed off a durable **tower
marker** the tower records at watch-loop start
(`scripts/fleet-tower-marker.sh record <spec> --mode unattended|interactive
--pid <pid> --checkout <repo-root> [--session-id <uuid>]
[--tmux-session <name>] [--name <session name>]`) and clears on a graceful
exit. `--name` is the tower's observed session name, from
`scripts/fleet-messaging.sh self-name`: the address a peer tower's advisory
uses. A single-step `/orchestrate` records no marker; a peer finds that tower
through the session listing instead.

- **Unattended towers** are supervised by
  `scripts/fleet-tower-watchdog.sh <spec-dir>` — a deterministic,
  cron-scheduled dead-man's switch (never another tower, never an LLM). Each
  tick it checks the kill-switch gate, demands positive evidence of death
  (`fleet-death-evidence.sh` — a timeout is never evidence), confirms ready
  work by calling through to `/orchestrate`'s own selector, then relaunches a
  fresh memoryless tower from disk state alone into its **own** detached tmux
  session (`planwright-tower-<spec>`, also the tower's session name, launched
  with the tower profile through `--settings`), under the existing per-spec
  advisory lock with death re-verified before acting, so overlapping ticks can never
  double-launch. Repeated failures back off on
  `tower_relaunch_backoff_base * 2^(n-1)` seconds and disable at
  `tower_relaunch_disable_threshold` with a decision-queue entry; a tower
  observed alive again re-arms it. Every action lands in the audit trail.
  Schedule it per supervised spec, e.g.:

  ```cron
  */5 * * * * cd /path/to/repo && scripts/fleet-tower-watchdog.sh <spec-dir>
  ```

  (`<spec-dir>` is the bundle directory, `specs/<spec>` under the default
  spec root; ensure `claude` and `tmux` are on cron's `PATH`).
- **Interactively-led towers** hold the human's actual conversation, which
  only `claude --resume <session-id>` can restore — so nothing relaunches
  them. Instead the `SessionStart` (`startup`) hook
  `scripts/fleet-tower-signpost.sh` detects an orphaned interactive marker
  for the directory you just started `claude` in (recorded pid positively
  dead) and surfaces the exact resume command, with the dead tower's session
  name when the marker recorded one. It never auto-resumes and
  never discards the marker; after resuming or abandoning, clear it with
  `scripts/fleet-tower-marker.sh clear <spec>`.

An ambiguous or unparseable marker fails closed: neither path acts, and the
watchdog queues a repair decision instead of guessing.

## Cross-tower presence: never assume solitude

Concurrent towers on one host — even from **separate clones** of the same
repository — see each other through the presence surface
(concurrent-orchestrator-coordination D-2: one heartbeat file per tower under
the fleet home, partitioned per repository by an origin-anchored repo id;
never a shared registry, never a daemon). It is **awareness only**: the
dispatch-exclusion floor is the per-unit `origin` fence ref, so nothing here
is on the correctness path.

A tower publishes its record at watch-loop start and re-publishes on each
iteration (the heartbeat), refreshing the unit-ids it currently holds a fence
for — the field a peer uses to attribute an orphan fence to its owner — then
discovers peers:

```sh
scripts/fleet-presence.sh publish --checkout <repo-root> \
  (--session-id <uuid> | --pid <pid>) \
  [--tmux-session <name> --tmux-window <name>] \
  [--specs <csv>] [--fenced <csv>] [--meta]
scripts/fleet-presence.sh discover --checkout <repo-root> \
  (--session-id <uuid> | --pid <pid>) [--min-interval <sec>]
```

Every command except `surface` needs an identity (`--session-id`, else
`--pid` for the composite); `surface` resolves the sub-surface path without
verifying or bootstrapping the presence surface itself, though it still
validates the checkout and derives the repo id from `origin`, so it shares
the exit-2 (misconfiguration) and exit-5 (no `origin` remote) postures.
Publish additionally needs a death handle: a tower under tmux
passes the reuse-resistant `tmux-window` pair (preferred even when `--pid`
is also given); bare `--pid` doubles as the degraded fallback handle.
Discover must use **the same identity flags publish used**, or the tower
will not recognize its own record and counts itself as a peer. Discovery classifies each peer through
`fleet-death-evidence.sh` (tri-state; a stale heartbeat is never death),
garbage-collects only positively-dead records (guarded by a re-read-and-skip;
a racing fresh record self-heals on the next heartbeat; a failed unlink is
surfaced as `gc-fail`, never claimed as done), and prints a
`sole-tower=yes|no` summary — a tower that finds **any** live, unknown,
unreadable, or gc-skipped peer must not behave as the only tower. Scans run
on a capped cadence (`--min-interval`, default 30 s, `0` disables): a pass
inside the window prints only `cadence-capped` — no summary line, so a capped
pass is never misread as an empty peer set. Single-step (non-watch) runs may
invoke the same pair ad hoc before dispatching.

Failure postures, all deterministic script logic: a first run bootstraps the
user-private (`0700`) surface (a persistence sentinel distinguishes it from a
**vanished** surface, which fails closed); an unreadable, vanished, or
obstructed surface exits 3 (**unknown peer status** — awareness degrades for
the step while dispatch proceeds on the fence floor; never read as solitude);
a surface that is over-broad, ACL-bearing, owned by another user, or
symlink-tampered (the surface, its persistence sentinel, or the sentinel and
cadence infrastructure directories, in any state — including a dangling link,
where the write would create the redirect's target rather than merely reach it)
is refused outright (exit 4, verify-or-refuse — investigate, then repair it
yourself);
refused input and misconfiguration (including a
`--checkout` that is not a git repository) exit 2; no `origin` remote exits 5
(the genuine solo posture).
`fleet-presence.sh owner --checkout <repo-root> (--session-id <uuid> |
--pid <pid>) <spec>/<unit-id>` resolves a fence ref's owner from **live**
records only (`unknown-owner` when no live record lists it — including a
fence held by an unknown-liveness peer, which surfaces through the strand
path instead). The querying tower's own record is excluded, so asking about
a fence you yourself hold returns `unknown-owner`.

`fleet-presence.sh attribute` takes the same arguments and answers the fence
sweep's different question — *who* holds this fence and are they alive:
`owner <tower-id> <live|unknown|dead|ambiguous>`, or `unknown-owner`. It
includes your own record (reported live, no death probe) so your in-flight
units do not read as orphans, reports a dead owner rather than filtering it
out, and never GCs. `ambiguous` is a recycled pid: a composite identity
`p<pid>.t<start-hash>.c<checkout-hash>` pins the start time of the process
that published it, so a live pid whose start hash no longer matches is a
different process — unclassifiable, and surfaced rather than honored.

`fleet-presence.sh liveness --checkout <repo-root> (--session-id <uuid> |
--pid <pid>) <tower-id>` asks the third question, the one the stuck-detector's
owner-attribution axis needs: is the tower that a dispatch record names as
its owner alive? It reads that one record and probes that one handle:
`tower <tower-id> <self|live|unknown|dead|ambiguous>`, `no-record <tower-id>`
when the surface holds nothing for it, or `unreadable <tower-id> <kind>` for a
record it cannot parse or that names another repository. Every word other
than `self` and `live` is a distinct not-live answer, never folded into live;
like `attribute`, it never GCs, and it stamps no cadence and writes no memo.

## The per-unit fence: one tower per unit

Presence is awareness. The thing that stops two towers dispatching one unit is
a **ref on `origin`** (concurrent-orchestrator-coordination D-5, D-8, D-11):
before a worker forks, a tower creates `refs/planwright-fence/<spec>/<unit-id>`
with an expect-absent compare-and-swap.

**`/orchestrate` takes no fence yet.** It does run `gc` — the reconcile calls it
on each unit that resolves as merged, which is also how that unit's completion
reaches the escalation feedback loop below. But `check` and `fence`, the two that
would actually stop a second tower dispatching a unit, need more room in the
dispatch step than that skill's instruction budget has left, so they are queued
as a follow-up. Until then those two are yours to run, concurrent towers still
coordinate only through presence, and `sweep` — the backstop — finds nothing to
reclaim until something takes a fence for it to find.

`origin` is the one substrate every clone shares and git serializes ref updates
on it, so exactly one tower wins a unit; it is also death-surviving, because the
ref lives on the server rather than in the tower's process. The ref points at
the current `origin/main` tip — an existing commit — so fencing adds no history
to `main`.

```sh
scripts/fleet-fence.sh check --checkout <repo-root> --spec <spec> <unit-id>
scripts/fleet-fence.sh fence --checkout <repo-root> --spec <spec> <unit-id>...
scripts/fleet-fence.sh gc    --checkout <repo-root> --spec <spec> <unit-id>...
                             [--alloc-key <selection-key> --obs-scope <scope> [--obs-dir <dir>]]
scripts/fleet-fence.sh list  --checkout <repo-root> [--spec <spec>]
scripts/fleet-fence.sh sweep --checkout <repo-root> --spec <spec> \
  (--session-id <uuid> | --pid <pid>) [--grace <sec>] [--min-interval <sec>]
  [--alloc-key <selection-key> --obs-scope <scope> [--obs-dir <dir>]]
```

`check` is the selection guard: exit 0 the unit is fenced (skip it), exit 1 it
is free. `fence` takes the unit: exit 0 you hold it, **exit 3 a peer already
does — back off and select another**, exit 4 a transient `origin` failure
(dispatch nothing this pass, retry), exit 5 no `origin` at all, which is the
genuine single-host solo posture where there is no peer to collide with and
dispatch proceeds unfenced. Several unit ids fence a cohesion bundle in one
`git push --atomic`, all-or-none: a peer holding **any** member — lead or not
— backs the whole bundle off, and nothing is left fenced behind.

**Read the per-ref status, never the exit code.** git resolves a same-value
ref update to `[up to date]` *before* it evaluates the lease, and every racing
tower pushes the same `origin/main` tip, so the losing tower's push exits 0.
The winner is the ref whose `--porcelain` status is `*` (new reference); `=`
means a peer got there first. The scripts already do this; it matters if you
are reading the push transcript, or writing anything that fences by hand.

A fence lives until its unit is **terminal** — the PR merged, or the ledger
marks it done. An open, unmerged PR is *not* terminal, so the fence persists
across the whole open-PR window. `gc` deletes a terminal unit's fence and is
idempotent, so two towers cleaning up the same fence never collide.

`sweep` is the backstop for a tower that exited before its unit finished. It
classifies **terminal first, then liveness**: a terminal unit's fence is
deleted whoever owns it; a live owner's fence is left alone; and everything
else — a dead owner, an owner it cannot classify, a fence no presence record
admits to — is **surfaced to the decision queue, never reclaimed**. Taking
over a dead tower's half-finished unit is your call, so the sweep raises an
item offering `reclaim` / `investigate` / `dismiss` and stops there. A fence
nobody admits to is held quietly for one heartbeat interval first, because
that is also what a tower looks like between fencing a unit and its next
heartbeat; the wait is stamped in the queue entry itself, so it holds across
towers and survives a tower that dies mid-wait. An already-raised strand is
skipped while its queue entry is younger than `--min-interval`, measured from
when it was first raised; after that it is re-examined each pass. Either way a
queue of unresolved strands never turns into a storm of `origin` reads: however
many strands are queued, the sweep reads the fence namespace and derives state
once per pass. Deleting a terminal fence does cost a further `origin` read and
a push per fence, but only for the fences that actually went terminal.

If `gh` is installed but cannot answer, the sweep still deletes fences whose
units are provably done from git alone (a merged branch or the completion
trailer) and holds everything else, printing `hold`: it will not raise a
strand against a unit whose merged PR it simply could not see.

## Scaling out: the meta-tower

`/orchestrate --fleet` supervises **all** Ready/Active specs from one
meta-tower session that runs each chosen spec's single-spec step itself,
under that spec's lock (the `--meta` mode, which `--fleet` wraps with the
watch loop and the default attention surface).
Fleet-wide load is capped by
`fleet_max_parallel_units` (in-flight units summed across every spec), enforced
against the live cross-spec derivation so the bound survives any crash;
`max_parallel_units` still caps each spec individually.

Concurrent towers and workers stay safe by a strict
[division of labor](../doctrine/inter-orchestrator-coordination.md): a tower
owns the ledger reconcile, dispatch, and merged-worker cleanup; a worker owns
its own branch — its conflict resolution, its post-merge sync. No tower ever
edits another tower's or worker's branch state. A tower messages a Claude Code
session its `ListAgents` tool lists with `SendMessage`, which queues the
message while that session is mid-turn and never touches its input box. Any
other live worker gets the attributed relay: clearly marked as tower-origin,
delivered by a paste mechanism that cannot be mistaken for the worker typing,
and **never**
answering a worker's harness permission prompt on the tower's own judgment —
a worker's authorization gate belongs to you at every tier. The one answer a
tower records there is yours: a standing decision you wrote that the prompt
falls strictly inside (see
[what the fleet decides without you](#what-the-fleet-decides-without-you-and-what-it-never-does)).

**Pick the relay target explicitly, never by the active pane.** The handle
`orchestrate-relay.sh relay-command` takes must be one you name, or a peer
tower that `scripts/fleet-presence.sh discover` reports `live`, addressed by
the `tmux-window` handle its presence record publishes. `discover` prints the
peer's tower id but not that handle: read it from the record, the file named
by the tower id in the directory `scripts/fleet-presence.sh surface --checkout
<repo-root>` prints, whose ninth tab-separated field
`tmux-window <session> <window>` is the target `<session>:<window>`. A record
whose handle is `process <pid>` (a tower not under tmux) names no window to
relay to: its target has to be one you name. Never
derive it from tmux's `pane_active` flag or "the active pane of the planwright
window": a tower that is closing keeps its pane, and its input line, until the process
exits, so the active pane can be a stale session rather than the live one.
A window-level target resolves to that window's active pane, so where a window
holds more than one pane, address the pane by its `%` id. Read the target with
`observe-command` before anyone submits the paste. `live` means only that the
published tmux window still exists, not that the session in it will read the
paste: a tower partway through closing still passes, and a pane capture
carries no colour, so it cannot tell a dimmed prompt suggestion from typed
input. When there is any doubt which session is the live one, ask the operator
to name the target.

**The relay refuses an open dialog and confirms what it pasted.** The command
`relay-command` emits runs the script's own `deliver` step. It reads the
target pane first and pastes nothing (exit 3) while a selection prompt is
open, because a paste would answer it, while a `[Pasted text]` placeholder
sits staged, or while an earlier relay sits unsubmitted in the input box,
which this one would join on one line. Exit 3 means wait and re-read the
pane, or hand the message to the operator; never force it. The dialog
check reuses the permission-dialog set, so `FLEET_PANE_PROMPT_SIGNATURES`
changes it too. After pasting it waits for the paste's fresh `(#<id>)` tag,
which leads the line, and exits 4 if it never shows: observe the pane before
any re-send, which would stage a duplicate. `PLANWRIGHT_RELAY_CONFIRM_TRIES`
(default 5, at most 20) and `PLANWRIGHT_RELAY_CONFIRM_SLEEP` (seconds, default
1, at most 3) bound that wait. Before reading the pane at all it refuses
(exit 5, nothing pasted) a message shaped like a new unit of work for any
session but one the mission-control launcher registers as a tower,
orchestrator or mission control (a target is read as its window first), the
same rule as the stream-json steer; `--retask <reason>` pastes it anyway,
logged once pasted (an override that could not be logged is refused, exit
2).

**A paste stages; one Enter submits it.** The tmux relay loads its pointer
line with no trailing newline, so the paste never submits itself and a single
Enter in the receiving session submits it. The relay never sends that
keystroke: pressing it stays a human's act. Keep it unterminated: `paste-buffer` sends a trailing
newline as a carriage return, which Claude Code takes into a long paste as a
hidden newline in the input box, so the first Enter is spent on it and only a
second one submits.

## Ghost-text prevention: keeping pane captures unambiguous

Fleet supervision reads a worker's (or an observed tower's) input line by pane
capture. Claude Code can render a greyed-out *prompt suggestion* (ghost text) in
that line — text the operator never typed — which a naive capture could mistake
for real pending input. planwright removes the ambiguity at the source: the
dispatch primitive **constructs** every fleet-launched session through
`scripts/fleet-dispatch-env.sh` as a code path —
`scripts/fleet-dispatch-env.sh --emit-launch <launch-argv>` emits the
wrapper-prefixed launch command (it prints the line; it does not itself mutate
the environment). When that line runs, the wrapper prefix sets the pin
`CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false` in the launched process's
environment — so the pin is guaranteed by the construction (the prefix is always
there), not by a prose step the model must remember (D-5, D-10, REQ-B1.1,
REQ-B1.2). `scripts/offload-dispatch.sh` runs both its rungs through the same
wrapper: the tmux window starts it, with or without `--profile`, and the
`print` rung's launch line carries it. This is prevention, not detection
— an official disable switch applied at launch beats a per-capture heuristic
every time.

The emitted line names a command to run, so both command guards leave it to the
permission prompt; outside mission control's profile they approve the wrapper's
own `--print`, `--check` and `--emit-launch` calls. A call that gives another
script in the guards' `HANDED_SCRIPTS` a command to run, such as
`scripts/full-suite-run.sh` or `scripts/detached-run.sh start`, is left to the
prompt too, unless a guard has rules of its own for that script; a repository
whose workers run one fixed line declares it in `worker_check_commands`. An
allow rule you add follows one discipline: see the
[glob discipline](overlays.md#path-scoped-allow-rules-name-exact-paths).

A **backspace-probe** disambiguation check — send a backspace to the pane and
diff it before and after to tell real input from a rendered suggestion — stays
documented as a defense-in-depth fallback but is deliberately **not** built or
dispatched (REQ-D1.2). Its gate: it is implemented only if a concrete case where
`CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false` fails to prevent the ambiguity is
observed in the drain loop (for example, a future Claude Code surface that
renders suggestions somewhere the env var does not reach). Until then no required
code path depends on it.

## Push-based worker liveness: events, the five states, crash backoff

Worker liveness is **pushed, not polled** (D-1, REQ-A1.1): the plugin registers
the hook events below, and a dispatched worker's own session writes its state
transitions to the attention store the instant they happen, through
`scripts/fleet-liveness.sh`:

| Hook event | Transition pushed |
| --- | --- |
| `Stop` | working → `idle` (the turn ended), plus an **idle exit-edge marker** whenever the row now reads `idle`, written by temp-and-rename like the other markers. A **live fork-park is preserved**, not cleared — a turn-end is not a dead worker, so `Stop` never downgrades an awaiting-human fork-park (fleet-hardening Task 2 NS-4) — and that stop leaves no idle marker |
| `PermissionRequest` | working → `awaiting-input`, queued, plus a pending-permission marker; the row carries the `permission` marker in field 9 and the prompt's own command text in field 12 |
| `PostToolUse` | `awaiting-input` → working — when a live **decision marker** exists: a pending-permission marker (the human allowed the next tool use) or a fork-park marker (the worker resumed from a fork; fleet-hardening Task 2). `idle` → working when the **idle exit-edge marker** exists: the worker resumed after a stop, whatever resumed it (fleet-messaging D-28). The marker is consumed, so the edge writes once, and the write never overwrites an `awaiting-input` row (a decision queued after the stop survives). With no marker present, a fast no-op |
| `SessionEnd` | → `ended` (session termination); drops a leftover idle marker |
| `StopFailure` | → `hung` (a turn ended on an API error resembles a stopped-responding worker — the decided kickoff risk-row-27 mapping); drops a leftover idle marker |
| `Notification` | working → `awaiting-input` + a fork-park marker, for a genuine fork / input-wait `notification_type` only (fleet-hardening Task 2, D-2). The instant a worker parks at an `AskUserQuestion` fork it fires `Notification`; the arm gates on the payload reason (a permission-park, an auth / completion notification, or an unknown type push nothing) and pushes an `awaiting-human` record with the reason — no pane capture |
| `SessionStart` (`startup`, `resume`) | → `working`, carrying the worker's `PLANWRIGHT_WORKER_LAUNCH_TOKEN` in field 9 as `launch:<hex>` when the launch set one. This is the tmux launch's startup confirmation: the dispatch waits, bounded, for the row carrying its own token and reports `started`, `failed-at-startup` (tmux says the session is gone), or `started-unconfirmed` (fleet-hardening D-15). A queued decision is never overwritten |

**The identity gate.** These hooks fire in *every* session the plugin is
enabled in; only a dispatched worker may write. The gate is a
dispatch-time env contract: a worker launched with `PLANWRIGHT_WORKER_HANDLE`
and `PLANWRIGHT_WORKER_SCOPE` in its environment (hook commands inherit the
launched process env) is the one whose transitions the handler records. With
*neither* var set the handler is a silent no-op; a *half-set or malformed*
identity (one var present, the other missing, or a value failing the field
grammar) is refused with a one-line stderr warning — still exit 0 and no write,
so a misconfigured dispatch is visible rather than silently dropped. **The
dispatch-side wiring is in place for the `headless-oneshot` backend**
(`fleet-dispatch-headless.sh` exports
`PLANWRIGHT_WORKER_HANDLE=headless-<spec>-task-<id>` and
`PLANWRIGHT_WORKER_SCOPE=<spec>:<id>` into the detached worker, so its
session's hooks push), **for the tmux worktree rung** (its launch runs the
worker through `fleet-dispatch-env.sh --identity`, with the launch token the
`SessionStart` row carries), **and for the `stream-json-persistent` rung**
(`fleet-streamjson.sh launch` exports, for a worker-profile launch, the handle
and the scope its launch persisted, a relaunch included). Sessions no dispatch seam launched still
no-op this handler and stay on the existing observation path (a graceful
REQ-A1.1 degradation, no breakage).
The hook payload is drained, never parsed,
for every event **except `Notification`**: identity comes from the env contract,
so no payload field is interpolated anywhere. The one exception is the
`Notification` arm (fleet-hardening Task 2), which reads a bounded payload prefix,
extracts `notification_type` with awk (never jq, REQ-K1.5), and strictly
validates it against a fixed allow-list before mapping it to a fixed reason
string — no raw payload text ever reaches a command or the store.

**Guards worth knowing.** A downgrade push (`Stop`/`SessionEnd`/`StopFailure`)
never overwrites an `awaiting-input` row that has no **decision marker**
(pending-permission or fork-park): that row is a queued human decision (a
flailing escalation, a crash-loop disable), and `fleet-autonomy` REQ-A1.3 forbids
auto-resolving it. A live decision marker is the exception — it means this handler queued the
row, so its own exit edge clears it with precedence. The permission and fork-park
flows differ on a plain `Stop`: a permission marker clears on a resume
(`PostToolUse`) or any terminal exit, but a fork-park clears on a resume or a
*genuine* termination (`SessionEnd`/`StopFailure`) while a plain `Stop`
**preserves** it — `Stop` fires on every turn-end (including a park-and-wait) and
races the asynchronous `Notification` with no guaranteed order, so a `Stop` on a
live fork-park means the worker is alive and waiting, not gone (fleet-hardening
Task 2 NS-4). A denied permission whose turn
then ends clears on the `Stop` push; anything beyond that heals on the periodic
ground-truth reconcile (`fleet-autonomy` REQ-A1.8, a later task), which stays the
correctness backstop for every missed or dropped push — push is a latency
optimization, never the source of truth. Precedence between push and reconcile
writes is last-write-wins by commit-time timestamp (the store stamps
heartbeats under the lock), so a reconcile that started before a fresher push
cannot overwrite it with stale state.

**Backend fallback** (`fleet-liveness.sh push-capable <backend>`): which
liveness mechanism a backend gets is read from the capability contract's
`hook_registration` field, never a backend-name case. A hook-registering
backend (`tmux`, `headless-oneshot`, and `stream-json-persistent`) launches a
dispatch-controlled Claude Code process that inherits the identity env and
fires plugin hooks, so it pushes. `subagent` runs workers in-process,
`in-session` shares the tower's own session, and `print` spawns no process at
all (the human runs the printed command, so the dispatch env is never
injected; the capability contract exempts print-backend units from the
liveness predicate) — those keep the existing observation path, and a fleet
composed mostly of them keeps pre-spec observation latency for that slice,
degrading capability, never safety.

**The five-state classifier** (`fleet-liveness.sh classify`, D-2, REQ-A1.2)
resolves exactly one of `working` / `idle` / `hung` / `awaiting-human` /
`flailing` from the store row plus observation evidence. The boundaries it
commits to: a freshly-dispatched worker with no row and no heartbeat evidence
is `working` (dispatch implies immediate activity); `ended` and the progress
states (`pr-ready`/`merged`/`done`) classify as `idle` (no in-flight turn, no
progress expected); `hung` means the heartbeat stopped
(`fleet_hung_heartbeat_seconds`), corroborated by the positive-evidence
predicate (`fleet-death-evidence.sh`) wherever a process/window handle exists
— an `unknown` verdict *refuses* the hung classification, because lost
observability is never death — while with no handle available, elapsed time
alone is the classifier's documented boundary (classification is inherently
time-based where no authoritative query exists); `flailing` means the
heartbeat continues but the progress token (e.g. the worker branch's HEAD sha)
is unchanged across `fleet_flailing_threshold` consecutive observations taken
while the worker was working — a stretch spent awaiting-input, idle, or ended
expects no progress and resets the streak, so a permission block never
inflates it into a spurious escalation on resume. A
`flailing` classification queues exactly one human decision ("this task may be
stuck") and records the escalation in the audit trail — there is no automatic
nudge or restart path at all (`fleet-autonomy` REQ-A1.3). Routine classification is *not*
audited: the trail records actions, not status noise. The classifier consumes
only grammar-validated tokens, never raw pane text — a capture-pane consumer
sanitizes before anything reaches it.

**The agents-json idle oracle** (`fleet-liveness.sh oracle`, execution-backends
D-11, REQ-F1.1): `claude agents --json` is the authoritative busy/blocked
oracle, capability-probed at call time and consulted ahead of every
pane-scrape heuristic. Standalone, `oracle (--cwd <worktree> | --session
<id>)` — exactly one join key, the cwd resolved to its physical path so a
symlinked prefix still matches — prints `busy` / `waiting` / `idle`
(evidence), or `absent` (exit 3 — no session row, which is *no evidence*,
never death: death stays with the positive-evidence baseline above); a probe
that exits non-zero, hangs past its bounded timeout (TERM, then KILL — a
TERM-resistant probe cannot wedge the caller), or returns unparseable output
is oracle-*unavailable* (exit 1, the probe's last stderr line surfaced for
diagnosis), never an empty-fleet read; a session row carrying raw control
characters or exotic escapes in its fields is dropped whole rather than
normalized into a potential key collision. `classify` takes the same join key
via `--oracle-cwd` / `--oracle-session` and prefers oracle evidence whenever
the probe succeeds — the probe runs before the store snapshot, so the guards
read a near-classification-instant row — correcting the recorded pane
false-idle class and missed pushes, bounded by three guards: a queued
awaiting-input decision is never auto-resolved (REQ-A1.3), oracle `idle`
never masks a `hung` row (`waiting` deliberately does: a session observed
blocked at a prompt is the more actionable state), and oracle `idle` needs an
existing store row (the startup default keeps precedence during the launch
window). Oracle `busy` defeats the elapsed-time hung boundary (positive proof
of life) but never masks the flailing streak — observations record the
oracle-effective state, so a stale idle row cannot silently reset the streak.
`fleet-pane-detect.sh classify --cwd <worktree>` runs the same gate after the
fresh-push gate and prints `defer-to-oracle <verdict>` when the oracle
answers (one probe instant serves the gate and the consumer; either defer —
push or oracle — resets the two-frame debounce so a stale pre-defer frame
pair never confirms instantly after a defer era), demoting pane-scrape to
fallback-only for pane-hosted workers; an unusable `--cwd` costs oracle
coverage with a warning, never the detector; workers on other backends fall
back to their backend's own liveness mechanism.

**Crash-loop backoff** (`crash-record` / `crash-check` / `crash-reset`, D-3,
REQ-A1.4): each consecutive crash doubles the relaunch delay from
`fleet_crash_backoff_base_seconds` (capped at 3600s); at
`fleet_crash_disable_threshold` consecutive failures the worker is disabled —
no further relaunch is authorized — and the disable is escalated as a
decision-queue entry. The disable is sticky (a later threshold raise never
silently re-enables a parked worker) and `crash-check` reports it ahead of
everything else — exit 3 even while the kill-switch is set, re-upserting the
disable's queue entry if it went missing — so the terminal state is never
masked. `crash-check` consults the operator kill-switch
(`fleet_daemon_pause`) before authorizing any relaunch; bookkeeping and
escalation are deliberately not gated (pausing the record of what happened
would hide problems). Backoff and disable actions log through the audit
trail; a human clears the streak with `crash-reset`, and `crash-count` reads
it without changing it. A disable is also a unit's
terminal state, so `crash-record` reports it to the escalation feedback loop
when given the identity to report — `--alloc-unit`, `--alloc-key`,
`--obs-scope` and `--obs-dir`, all-or-none. `/orchestrate`'s reconcile is what
gives it: it runs this on the dead worker it proved before parking the orphan.
The report goes **after** the orphan is parked, not before. `crash-record` is
not idempotent — its own contract forbids re-invoking it for the same crash —
and the reconcile is stateless, so the parked entry is the only thing that stops
the next pass observing that same death and counting it again. Ordering it after
the park trades a crash that goes uncounted when a pass dies mid-step for a
spurious disable, and an uncounted crash is much the cheaper loss.

Note what that does **not** buy on its own. The streak is per worker handle and
the reconcile never re-dispatches, so one reconcile pass records one crash; the
disable — and with it the `disabled` report — is reached only when the same
handle dies `fleet_crash_disable_threshold` times, which today takes a human
re-dispatching it under that same handle. The `completed` half needs no such help. Described with its
twin where the ledger's feedback loop is covered below.

### Flight lifecycle pushes

A visual flight's three lifecycle events reach the attention store by push from
the process that caused them, never by a tower polling for them, so they land
with no tower session running (`scripts/flight-lifecycle.sh push`). The
guarantee is bounded or surfaced: a push that misses the store says so on the
pusher's stderr, and the flight sweep still derives the flight's state from its
branch, worktree, and landing, so a missed push leaves the flight readable on
demand rather than lost:

| Event | Pushed by | Row written |
| --- | --- | --- |
| `dispatch` | `flight-dispatch.sh`, once the flight is placed | `working` (tmux rung, when the worker's startup went unconfirmed and it has written nothing since its launch; a worker that confirmed or reported its own state keeps its row, and one that died at startup gets none), `idle` (print rung, no process until the operator launches it) |
| `awaiting-decision` | the worker, at any park, as its brief directs | `awaiting-input` with the kind of park alone (its detail stays in the private partial record), the one event the decision queue shows |
| `completion` | the worker, right after it lands, as its brief directs | `pr-ready` (PR landing) or `done` (record landing); the landing reference is kept beside the brief and sent through `notification_channel`, a record landing with its branch |

Each row is the flight worker's own (`tmux-flight-<id>` or `print-flight-<id>`,
scope `flight:<id>`), so the tower reads flights through the same `render` and
`queue` as every other worker. Neither status push overwrites a queued
decision. A retired flight's row is cleared before its brief is removed; a
clear that fails keeps the brief, so the next sweep retries it.

### What planwright registers, and the event it deliberately does not

The liveness hooks above are observers: they watch a session and write to the
attention store (the flight sweep below, to the derived flight index), and a
session behaves identically whether they fire or not.
That is true of every event planwright registers — `PreToolUse`, `PostToolUse`,
`SessionStart`, `SessionEnd`, `Stop`, `StopFailure`, `Notification`,
`PermissionRequest`, `PermissionDenied`, `UserPromptSubmit`, `WorktreeRemove`. Some of them *can*
block, but only if a handler explicitly says so; a quiet handler changes
nothing. The `PreToolUse` heartbeat (`scripts/hook-heartbeat.sh`) is quiet
too, but its absence is not: a stream-json worker whose heartbeat never fires
is stopped by its supervisor (see *Bare mode and the hook self-check*). The
`UserPromptSubmit` handler is one of two whose cost a session can
see: in a tower session it stamps the attention marker, appends a `reply` line,
and waits up to `tower_hook_lock_wait` for the fleet lock before dropping that
line; that wait is paid on the prompt, on top of the hook's own parsing,
presence lookup and marker write, so the knob bounds the lock wait rather than
the whole cost. It still exits 0 on every path, so the prompt goes through
whatever it did. The `SessionStart` flight sweep (`scripts/flight-sweep.sh hook
session-start`) is the other one with a visible cost: on a fresh start in a
checkout that has flight branches, outside a worker's session, it reads each
flight's PR from the forge to refresh the derived flight index, the reads
together held to about fifteen seconds, so a session start can wait that long
plus the sweep's local reads (git, and the worker liveness probes). On a host
with neither `timeout` nor `gtimeout` to bound the PR reads it does nothing. It
too exits 0 on every path.

`WorktreeCreate` is the exception, and planwright does not register it.
Registering a hook there **replaces** native git worktree creation: the hook
becomes the creator, and a handler that stays quiet has refused the operation.
planwright once registered a passive tracker on it, reading a `worktree_path`
that event never sends (it sends a bare `name`), so the tracker echoed nothing
and worktree creation broke on every installed machine — with the reason on
stderr, which the harness discards. So worktree tracking rides two paths that
cannot refuse anything instead: `record-create` at the dispatch seam, and the
`fleet-worktree-track.sh scan` reconcile for trees created any other way.

Two things keep that from regressing. Every registered event has a payload
fixture under `tests/fixtures/hook-payloads/` holding its real stdin key set,
read out of the CLI rather than the docs (which omit `WorktreeCreate`'s input
schema and have drifted on others). And `mise run check` runs
`scripts/check-hook-contracts.sh`, which fails if anything is registered on an
event whose silence refuses the operation, if a registered event has no
fixture, or if a decision hook emits JSON naming the wrong event. The
`SessionStart` entry running `fleet-messaging.sh self-register` is an observer
too: in a dispatched worker's session it records the worker's session name and
inbox in the registry, and in any other session it does nothing. If you add a
hook, add its fixture; if the guard reports an event it does not model, read
that event's dispatch site and record what its silence means before registering
anything on it.

**If you are writing a handler that can refuse**, say why on a channel the
operator sees — `systemMessage`, or the event's own decision field. Stderr is
discarded on most events, so a reason left there is indistinguishable from an
unexplained platform failure.

## The four-state stuck-detector: positive signals, owner attribution, stage

Every stuck state looks like silence. A monitor that sampled a frozen
worker's last pane line reported eleven identical healthy heartbeats,
because the line was stable *precisely because* the worker was stuck
(fleet-lifecycle-closure D-4, obs:50eac4ac). So the detector does not watch
for change. `scripts/fleet-stuck-detector.sh` enumerates four states, each
established by its **own** positive signal, and a surface carrying none of
them classifies none of them. The store's five push states from the
[liveness section above](#push-based-worker-liveness-events-the-five-states-crash-backoff)
are *inputs* to this classification, not its output vocabulary: a pushed
`working` row is one signal among several, and the detector's four words are
a different axis.

```sh
scripts/fleet-stuck-detector.sh classify <worker> [--pane <capture>] \
    [--worktree <dir>] [--tower-id <token>] ...
scripts/fleet-stuck-detector.sh scan        # every worker the registry or the store knows
```

| State | Established by | Never by |
| --- | --- | --- |
| `dead` | `fleet-death-evidence.sh`'s positive verdict on the dispatch record's death handle (REQ-C1.5) | alive, unknown, an errored or refused call, a `none` handle, no handle |
| `waiting-on-a-human` | a hook push (the attention store's `awaiting-input` row), a pending request in the stream-json journal, or a positively matched permission-prompt signature in a captured pane (REQ-C1.2) | elapsed time, a quiet pane |
| `finished-but-unreaped` | a successful session-ended record — the `ended` push, the supervisor's `result success` not flagged `is_error`, a zero headless `exit` — while the worker is not positively dead (REQ-C1.3) | a completion whose work is unlanded, a frame flagging `is_error`, or a session that ended without completing (below) |
| `working` | a pushed `working` row, a running-turn marker in the pane footer, or both stream-json runtime pidfiles present with positive alive evidence on the death handle and no result yet | absence of a stop signal |

Precedence runs top to bottom: death evidence outranks a stale push, a queued
human decision outranks a captured result, a captured result outranks a stale
working row. Anything else is `unclassified` with a reason (`no-signal`,
`turn-ended`, `fork-answered`, `stop-failure`, `completion-failed`,
`completion-unlanded`) — a fifth word, never a default state, that a consumer
leaves alone and surfaces. A session that ended without completing (a
non-zero exit, a non-success result subtype, or a success subtype whose frame
flagged `is_error` — the turn completed the protocol while the run died) is
`completion-failed`, never finished: for a non-zero exit and for a flagged
frame the supervisor's own status renders it `ended`, and the detector agrees.

**A self-reported completion is not sufficient** (REQ-C1.4, obs:cc13d432). A
worker whose `result=success` sits beside an uncommitted tree or beside
commits absent from the remote-tracking ref is `unclassified
completion-unlanded`, not finished. The evidence is local git state only
(the content-free plumbing `ls-files` and `diff-index --cached`, and the
commit count against the remote-tracking ref: the upstream when set,
otherwise every remote-tracking ref) — no fetch, no `gh`, no per-worker forge
query — so the check is cheap and works offline. The worktree comes from
`--worktree`, else the registry state dir when that is itself a git toplevel
(the tmux rung records the worktree there); a path the worker authored, such
as the event stream's `cwd`, is never used, because a worker could point the
check at any clean repository and launder its own stranded work. When none
resolves, `tree unverifiable` is reported, which is not "demonstrably
unlanded".

**Owner attribution rides every state** (REQ-C1.6): `this-tower` when the
dispatch record's owner token equals this tower's identity (`--tower-id`,
else `PLANWRIGHT_TOWER_ID`, else `fleet-presence.sh identity`),
`live-peer` when `fleet-presence.sh liveness` reports the token live, and
`dead-or-unknown` for everything else — an absent token, a dead or unknown
or ambiguous tower, a record the surface does not hold, a surface that cannot
be read, or no identity to ask with. Degradation always lands on
dead-or-unknown, never on this-tower: the same signal means opposite things
depending on who owns the worker, and a reaper must never mistake a peer's
worker for its own.

**Stage** (REQ-C1.7) is a separate axis from liveness, derived cheaply from
the stream-json event stream's most recent stage-bearing event: `launched`
(init only), `implementing` (a tool use), `converging` (a review-skill
invocation), `handing-off` (a push in a Bash tool use), `completed` (a result
event). With no stream it is `-` and `stage-source absent` says so; the
unit branch's commit count is reported alongside where a worktree resolves.

**The output is one pinned grammar** (REQ-C1.8), tab-separated:

```text
worker    <handle> <state> <owner> <stage> <reason>
evidence  <handle> <signal> <value>
anomaly   <handle> <what>
```

The evidence signals and anomaly words are enumerated in the script header,
in emission order; a worker's anomalies follow its evidence rows. A malformed
store or registry line becomes an `anomaly` row and the worker still
classifies from what remains; every value is a validated token or passes the
echo-discipline sanitizer. No model reads any of it. A periodic sweep uses
`scan`, which reads each store once and asks the presence surface once per
distinct owner token; the per-worker `classify` form pays the identity
resolution on every call unless `--tower-id` or `PLANWRIGHT_TOWER_ID` is
given.

**The pane signatures are a platform surface.** The permission-dialog text
and the busy footer markers live in one sourced file,
`scripts/fleet-pane-vocabulary.sh`, shared with `fleet-pane-detect.sh`,
`fleet-stuck-detector.sh`, the relay's `deliver` step and mission control's
stall detector (`scripts/mc-stall.sh`) and escalation watcher and pane relay
(`scripts/mc-escalate.sh`, `scripts/mc-pane-answer.sh`, through
`scripts/mc-session-pane.sh`, which keeps the auto-mode phrases, the footers
and rule glyphs that bound a dialog, and the relay's answerable labels itself,
so the overrides that follow do not reach them);
`FLEET_PANE_PROMPT_SIGNATURES` overrides the dialog set for a bespoke TUI
the way `FLEET_PANE_PROMPT_ANCHORS` overrides the idle anchors. The strings
are verified against the installed CLI's own bundle at each change and
re-checked by REQ-C1.2's manual half and the REQ-A1.6 deliberate-wedge
rehearsal, because a silent divergence would degrade the detector to exactly
the blind spot it exists to close (kickoff risk row 2).

### Reaping a leaked worker: `fleet-cleanup.sh process`

The detector's verdict is what the reap acts on. `scripts/fleet-cleanup.sh
process <worker> <trigger> <reasoning>` closes a worker whose owning tower is
gone, whose session died or finished cleanly, and whose process tree has not,
and refuses
everything else:

- a `print`-backend unit, which spawned no process (exit `8`);
- a worker owned by a live peer tower, under any evidence (exit `7`);
- a worker on a backend with no process close, such as tmux, whose window
  `window` reclaims (exit `5`);
- a headless worker whose dispatch record names no state directory (exit
  `5`). The headless close is bound to that directory, so a handle that
  resolves to a same-named unit in another checkout is refused, not closed on
  this one's evidence;
- anything short of positive evidence on both axes (exit `5`): the owning
  tower is positively dead, and the session positively ended, by death
  evidence or a clean completion. Unknown means alive;
- this tower's own worker (exit `5`), which the tower closes with the rung's
  `stop` directly;
- a dead owner's session that ended without finishing cleanly, a failed
  completion or one with unlanded work (exit `9`). The detector leaves those
  unclassified for you, and the reap does too.

It passes the paused kill-switch (exit `4`) and malformed input (exit `2`)
through exactly as the `window` and `worktree` classes do. The close itself
is the rung's own `stop`, so there is one kill path in the fleet, and a close
asked for from inside the worker's own tree is the self-target block (exit
`3`). A reap releases the process only: the fence, the branch, and the
worktree are untouched, and a strand already surfaced to you stays surfaced,
because reaping is not reclaiming. Each reap writes one `process-cleanup`
audit record naming the worker, its owner, the evidence class, and what was
released. A partial close is exit `5` with a `cleanup-partial` record naming
what it released and what is still held, written even when nothing came free,
since the rung may have signalled the tree before finding a class still held;
a rung that died on a signal mid-close is recorded the same way, its extent
unreported, as is a partial result line the reap cannot parse. A signal sent
to the reap itself once the close is under way is held until the close is
recorded, and the reap then exits `5`. A close that could not be recorded is
exit `6`.

A reap runs under its worker's **reap lock** (`scripts/fleet-reap-lock.sh`,
`<fleet-home>/reap-locks/<worker>`), so towers sweeping one fleet close a
worker once and record one termination. A reap that finds another holding the
lock stands down with exit `5`, nothing signalled; the holder is closing that
worker, and a later sweep finds it already closed. The hold belongs to the
reaping process, so a reaper killed mid-reap leaves a lock the next one breaks
on its holder's absence. A reap that cannot take the lock at all refuses the
same way rather than assuming it is alone. Once it holds the lock, the reap
reads the worker's verdict again and stands down if it changed while it
waited, so a worker another reaper closed and a tower re-dispatched under the
same handle is never closed on the old verdict.

`--observe` makes the same decision, refusals and exit codes included, then
asks the rung's `stop --observe` what a close would take now instead of
closing. A worker with something to take gets a `would-cleanup` record naming
`released=none` and the `would-release=` set; one with nothing left is a clean
no-op. Nothing is signalled either way.

### The periodic sweep: `fleet-sweep.sh`

The tower closes its own workers when their units finish. The sweep is the
other end: it runs on a schedule, whether or not anything looks wrong, and
catches what no tower closed, the case that leaks because the tower that
should have closed it is gone. Nothing waits for a count to look alarming.

```sh
scripts/fleet-sweep.sh --watch --repo /path/to/repo --tower-id <tower-id>   # every fleet_sweep_interval
scripts/fleet-sweep.sh --repo /path/to/repo --tower-id <tower-id>           # one cycle
```

**The sweep runs only from inside a tower.** A tower starts it with its own
identity, which the reap needs to tell a live peer from a dead owner. Started
with no tower identity (no `--tower-id`, `PLANWRIGHT_TOWER_ID`,
`PLANWRIGHT_TOWER_SESSION_ID` or `PLANWRIGHT_TOWER_PID`), the other passes
still run, but the reap asks nothing of any worker and declines every
candidate in one line that names why:

```text
reap     -  declined  no tower identity: all 2 candidate(s) declined; the sweep runs only from inside a tower (...)
```

The knobs are read from the `--repo` checkout's overlay layers wherever the
sweep is started. The wait between cycles is never under one second.

Each cycle runs seven passes: the worktree disk scan, so a worktree nothing
recorded is tracked; the dirty-tree pass; the `tasks.md` reconcile backstop,
which first clears a per-spec lock whose recorded holder is provably gone
(`orchestrate-lock.sh sweep`, audited as `reconcile lock-sweep`);
the process reap; the registry reconcile, which heals and retires dispatch
records from their markers (see *The dispatch record*) and, terminating
nothing, runs in both modes; the residues, which retire a gone
flight's brief directory (clearing its attention row, and removing with it
the private partial record a parked flight rendered there, so that record
lasts while the worktree exists and is gone with the sweep that retires the
flight), prune the flight index of a checkout that no longer exists, and
retire a task brief whose unit's worktree is gone; and the flight crash policy, below.
The registry reconcile follows the reap so a worker closed this cycle is
retired in the same one, and the flight passes follow the reconcile so the
dispatch records they read are already settled.

**Flight workers under the crash policy.** `scripts/flight-lifecycle.sh
supervise` is the last pass. A visual flight whose completion was pushed (its
landing reference beside the brief) is never a crash, whatever the sweep reads
its landing as. Otherwise its worker is a crash only when the shared flight
sweep reads it `dead` (positive death evidence and no landing), or reads it
landed with a dead worker that never pushed its completion (no
landing reference beside the brief), queued no decision, and ran under a brief
carrying the landed check: that worker still owed the work after landing,
which its relaunch finishes (on the PR home only while its PR is open, parking
for the operator otherwise; on the file home by pushing the completion). A
completion push that cannot keep its landing reference fails, and the brief
parks the flight on that failure, so its queued decision keeps the sweep from
relaunching a finished flight.
Each death is counted once and relaunched at most once (both claimed
atomically, keyed by the registry's death handle, so two sweeps racing on one
death start one worker, and none relaunches it before its count is recorded;
a count that wrote nothing is retried the next cycle, a relaunch that did not
start counts as another crash, and a death left `waiting` is warned every
cycle) through
`crash-record` under the same `fleet_crash_backoff_base_seconds` and
`fleet_crash_disable_threshold` knobs as any worker; once `crash-check`
authorizes it, the worker relaunches into the flight's own worktree and branch
with its own brief (`fleet-dispatch-worktree.sh dispatch --flight <id>
--relaunch`, the same guarded launch every dispatch passes, which creates
nothing and registers the new worker), and at the disable threshold nothing
relaunches and the disable is a decision-queue entry. The relaunched worker is
pinned to the planwright root dispatch recorded beside the brief; a flight
placed before that record existed takes the launcher's root, and a record that
is not a regular file holding one printable absolute path, or that names a root
no longer installed, refuses the relaunch, which counts as another crash. Each relaunch and
disable is audited. The guarantee is bounded or surfaced: a worker whose death cannot be proven (a print-rung
flight, an unreachable tmux server, a relaunch whose window could not be
matched) is never relaunched and reads `unknown` in the sweep's render.

The reap hands every worker whose session has ended to `fleet-cleanup.sh
process`, so it refuses what that refuses and kills only through the rungs'
`stop`.

**It observes until you promote it.** At the default the reap writes the
`would-cleanup` record for each worker it would have closed and kills nothing,
once per worker until that worker's evidence changes or it stops being a
candidate and comes back, rather than every cycle,
so the trail shows what promotion would do before it does it. Set
`fleet_sweep_reap: terminate` in this machine's local overlay to let it close
them; the value is refused from any shared layer, and from a local file the
repository itself tracks, reaches through a symlink, or ships inside a nested
`.claude` repository (the full rule is in the options reference). Set it back,
or delete it, and the next cycle observes again.

**For now, terminate is refused everywhere.** A stream-json close kills the
processes named in the pid files the worker left behind. After a crash, the
host can hand one of those pids to an unrelated process, and a close would kill
that process and everything under it. Until the close checks that a recorded
pid still belongs to the worker, a `terminate` set in this machine's local
overlay is read but not acted on: the sweep observes, writes the same
`would-cleanup` records, and warns once per cycle that terminate is refused and
why.

Every cycle the kill-switch lets through prints what it did, one line per
candidate and a summary (tab-separated; spaced here for reading). A paused
cycle prints only its warning.

```text
scan     ok
reap     <worker>  observed  would-release=process,locks,scratch,attention
reap     <worker>  declined  refusing '<worker>': it is owned by live peer tower <id>, ...
summary  mode=observe  workers=4  candidates=2  reaped=0  observed=1  declined=1  already-closed=0  status=ok
registry heal     <worker>  headless-oneshot
registry retire   <worker>  process-dead
registry keep     <worker>  evidence-unknown
registry refuse   <marker>  refusing marker '<marker>': it names another handle
registry summary  markers=7  healed=1  retired=1  kept=1  unjudged=1  live=2  refused=1  status=ok
```

The registry summary's `live` counts alive records their marker still
matches, the steady state. Its buckets need not add up to `markers`: a
retired record's leftover marker being finished, and a marker whose step
failed (which turns `status` to `degraded`), land in none of them.

A declined candidate carries the refusal the reap gave, so a sweep that turned
everything down never reads like one that found nothing. A close that acted
counts as reaped whatever came of it: `partial` when something is still held,
`unrecorded` when the audit write failed, which also turns the summary's
`status` to `degraded`. A kill-switch set mid-pass reports the remaining
candidates `paused`. The tower's own workers are declined too: it closes
them with the rung's `stop`.
`fleet_daemon_pause` pauses the whole cycle. A sweep stopped by a signal,
one cycle or a watch loop, leaves no temp file behind in the fleet home.

### Stale attention rows: `fleet-attention-reconcile.sh`

A tower clears the attention rows it wrote when their units finish. A tower
that died first leaves its rows `working`, and no later tower clears a row it
did not write. The `/orchestrate` reconcile sweep, which runs at start and on
every `--watch` iteration, ends by judging every row in the store on durable
evidence:

```sh
scripts/fleet-attention-reconcile.sh --repo /path/to/primary-checkout
```

A row that claims a live worker (`working`, `idle`, `hung`, `ended`) is
cleared when the worker's registry death handle is positively dead
(`scripts/fleet-death-evidence.sh`). A row nothing on record can still be
running for (no death handle on record, or a status row such as `pr-ready`)
is cleared when its spec unit derives completed
(`scripts/orchestrate-state.sh`; every task of a bundle range). An
awaiting-input row is always kept, as is a worker that is alive or whose
death verdict is unknown, even on a completed unit, a worker whose registry
record carries no death-handle field (torn, or written before the registry
recorded handles), every row while the registry cannot be read, and a row
whose unit is still in flight. A worker whose registry record lives in another
checkout is not judged on this checkout's specs. Each clear goes through
`fleet-attention.sh clear --if-row`, so a worker that wrote since it was judged
keeps its new row; each clear is audited under the `attention-reconcile`
mechanism. `fleet_daemon_pause` pauses the pass.
The pass clears display rows only: a dead worker's pending stream-json
receipts are the rung's to settle, which its `stop` does and so does the first
`alarm-scan` that finds every pid the worker recorded positively dead or its
run ended (no pid file left beside a complete result record) with no launch,
recover or relaunch of it in flight.

## Processor time of a session: `fleet-processor-time.sh`

A session can be alive and yet do nothing at all.
`scripts/fleet-processor-time.sh` shows it: it reads the processor time of a
session's process and of every process below it, and compares two such
readings.

```sh
scripts/fleet-processor-time.sh read <pid> <start> <tick-pid> <tick-start> > first
scripts/fleet-processor-time.sh read <pid> <start> <tick-pid> <tick-start> > second   # a span and ten seconds later
scripts/fleet-processor-time.sh compare first second
```

`<pid>` stands in `worker.pid` in the session's state directory. `<tick-pid>` is
the child of the session's supervisor whose command line holds
`fleet-streamjson.sh _tick <worker>`; `scripts/fleet-death-evidence.sh start
<pid>` prints a `<start>`.

| Answer | Meaning |
| --- | --- |
| `some` | A process used processor time between the readings, however far apart they are. |
| `none` | The same processes show exactly the same time, for the whole span. |
| `unknown` | Nothing can be concluded, even beside a rise; the reason stands beside the word. |

**It only reads.** It stops, signals and messages nothing, and nothing in
planwright acts on its answer. `none` does not mean that a session is dead or
that it may be cleaned up: only `scripts/fleet-death-evidence.sh` answers that,
and it calls such a session alive. No call of the reader exits 0, so a script
that takes exit 0 as leave to act gets none here, not even from a reading that
was printed. `--help` opens with the exit codes.

**The control.** The tick process that a stream-json session's supervisor runs
beside it wakes every second, whatever the session does. Each reading holds its
time too. When it shows none either, the host stood still or the reading
failed, and the answer is `unknown`.

**A stopped session.** A process that is stopped, traced, in an uninterruptible
wait or, on Linux, in a frozen control group makes the answer `unknown`.

**What it cannot see.** The host may have slept between the two readings; a
caller sees that by how far apart its checks are. A process that came and went
between two readings shows only in the time its parent spent on starting it: on
macOS always, on Linux when that parent did not wait for it. A process that was
detached from the session is no longer below it and is not read. A session in
planwright's sandbox never answers `none`, because its record broker runs below
it and wakes several times a second. A control group that is still being frozen,
because another process in it cannot be halted yet, does not show as frozen. A
thread or child that has ended keeps the name of its control group; while that
group is frozen, the answer is `unknown`, though the rest of the session runs. A
session that keeps starting very short threads may need another reading, since a
thread that ends while it is read makes that reading `unknown`.

### Why a span is 900 seconds

A span has to outlast one model request and one foreground command; any other
wait shows by the small rise measured below. Claude Code's documentation
([environment variables](https://code.claude.com/docs/en/env-vars),
[network configuration](https://code.claude.com/docs/en/network-config), read
2026-12-26) gives these limits, with no setting changed:

| Wait | Longest |
| --- | --- |
| A model request, silent | 10 minutes for each attempt until the answer begins; a started answer that falls silent is closed after 3 to 5 minutes, one that brings only keep-alive signals after about 12.5 minutes at most |
| A model request, in total | open: the documentation says that a started streaming answer has no such limit, and names no other |
| A foreground command | 10 minutes |

`API_TIMEOUT_MS`, `CLAUDE_STREAM_FIRST_BYTE_TIMEOUT_MS`,
`CLAUDE_STREAM_IDLE_TIMEOUT_MS`, `CLAUDE_BYTE_STREAM_IDLE_TIMEOUT_MS`,
`BASH_MAX_TIMEOUT_MS` and `BASH_DEFAULT_TIMEOUT_MS` raise them. Where one is
raised to 900 seconds or more, pass a longer span with `--span`; a shorter one
is refused. Where a limit is turned off (`API_TIMEOUT_MS=0`, or a stream
watchdog set to `0`), no span is known to outlast the wait.

### What healthy sessions use

Measured on 2026-12-26 over spans of about 18 minutes, or as the row says, on
some fifty sessions on Linux and three on macOS, most of them Claude Code
2.1.358. The unit is a hundredth of a second on both systems, and the bar was a
rise of ten units over 15 minutes.

| State | Linux, least rise | macOS, least rise |
| --- | --- | --- |
| Turn ended, idle, many of them for hours | 258 in 1067 s | 101 in 1081 s |
| Waiting on a permission prompt or a question | 257 in 1067 s | not measured |
| Waiting on a silent foreground command | 420 in 549 s, inside one command, which ends at 10 minutes | not measured |
| Receiving a long answer, running a slow test, waiting for the network | not measured | not measured |

The least of all, scaled to 900 seconds, is about 217 units on Linux and 84 on
macOS. Whether a session that receives a long answer uses time in every span is
not measured. A later version of Claude Code may idle with less, so measure
again before anything acts on `none`.

## Resource governance: models, throttling, and the auto-mode line

Three deterministic mechanisms govern what a dispatched unit costs and what it
is allowed to run as (REQ-E1.1–REQ-E1.4). All three are script logic — never
in-context model judgment (D-18), never a confidence-calibrated routing
cascade (D-11).

**Model, effort, and command come from a rule table.**
`scripts/fleet-resource-select.sh select <task-type>` resolves one
model/effort/command row per task type — `execution` (the `/execute-task`
workhorse: strong model, high effort), `bookkeeping` (the reconcile/drain
sweep: mid tier), `drain` (the read-only gate pass: light tier). All three
columns are overlay-tunable per type (Task 10, REQ-E1.8): the model column
(`fleet_model_*` — the stable Claude Code aliases `fable | opus | sonnet |
haiku`), the effort column (`fleet_effort_*` — `low | medium | high`), and the
command column (`fleet_command_*` — the dispatch-entry set `execute-task |
orchestrate | drain`). The shipped defaults preserve today's table, so an
operator who configures nothing gets today's mapping. The selectable command
set is disjoint from the steps a point may run by construction — the
`fleet_command_*` enum is exactly the dispatch-entry set, each member a
pipeline entry the step resolver refuses as a step target, so an out-of-enum
command is refused at every overlay layer (REQ-E1.2), and the dispatch table
and the convergence point can never both claim the same skill.

The table itself now lives in `scripts/allocation-select.sh`, generalized so
any launch point can resolve through one resolver rather than fleet dispatch
alone (model-allocation D-5); `fleet-resource-select.sh` is the fleet-scoped
front door onto it and its CLI is unchanged. Each column reads the general
`allocation_<column>_<task-type>` knob first, and the `fleet_*` knobs named
above are its **deprecated fallback**: core ships all nine of those general
knobs (three columns across the three task types) as `unset`, which is exactly
what keeps the legacy family in charge, so an existing overlay keeps working
untouched and needs no migration.
The legacy family is documented, not removed. The same family also carries
rows for the three non-fleet surfaces, which ship `inherit` instead.
Per-knob detail is in the [options reference](options-reference.md); the
operator's guide to the whole policy — the ladder, the ledger, the petition,
and how to turn any of it on — is [Model allocation](allocation.md).

**Throttling is reactive, off Claude Code's own signal.** There is no
supported way to query account-level usage, so the fleet reacts to the one
authoritative signal that exists: the native rate-limit prompt a session
renders (D-12). `scripts/fleet-throttle.sh observe` is the reactive entry
point: a tower whose pane capture or worker output shows the prompt feeds
the captured text in, and observe sanitizes it, parses the signaled reset
time, and pauses **fleet-wide** dispatch until then; every tower consults
`fleet-throttle.sh check` before dispatching, so dispatch resumes at the
signaled reset with no daemon firing at the boundary.
Concurrent observations with different parsed reset times resolve to the
**max** under the fleet lock — the conservative direction. A relative reset
("in N minutes") anchors to an absolute time **once per prompt-event**:
re-observing the identical prompt while the anchor holds never recomputes or
ratchets it; only a changed excerpt or an elapsed anchor re-anchors. A
wall-clock reset observed at/just past its own stated minute is treated as
effectively now (a short grace hold, never a next-day jump). A signal whose
reset time cannot be parsed (the prompt is version-sensitive UI text)
degrades to the bounded `fleet_throttle_default_hold` with a warning — never
an indefinite pause, never an immediate resume. Engagement is a daemon
action: kill-switch-gated (`fleet_daemon_pause`) and audit-logged
(`fleet-audit.sh`, mechanism `throttle`), so Task 8's stats can render
throttle-engaged state from the trail. An operator ends a hold early with
`scripts/fleet-throttle.sh clear` — the manual-resume lever: audit-logged
like every state change, but not gate-checked, because the kill-switch
pauses autonomous actions, never the operator's own lever.

**Gating is proactive, off Claude Code's own `/usage`.** The reactive
throttle only fires at the wall; `scripts/fleet-usage-gate.sh` reads real
account-level usage *ahead* of it (D-23). `fleet-usage-gate.sh capture` takes
a captured `/usage` render on stdin (a throwaway-pane scrape, off the hot
path), strips control bytes, parses **both** windows Claude Code renders — the
session (~5-hour) and the weekly — **by label**, plausibility-checks each
(0–100 and the expected shape), and caches the extracted signal per-tower with
a read timestamp. A scrape needs a TUI, which a background (stream-json)
session lacks, so the gate first reads the **status-line mirror**: a copy of
Claude Code's own rate-limit windows that the operator's own `statusLine`
command writes, from the rate-limit fields Claude Code hands it, to
`${XDG_CACHE_HOME:-$HOME/.cache}/claude-usage/rate-limits.json` as
`{"five_hour":{"used_percentage":N,"resets_at":EPOCH},"seven_day":{...},"spend_limit":{...}}`
(`$PLANWRIGHT_USAGE_MIRROR` names another absolute path; set empty, it is
skipped). `scripts/fleet-usage-mirror.sh` writes it, atomically, from the
rate-limit fields Claude Code passes a statusLine command; `scripts/fleet-statusline.sh`
does not. Setup is in [the usage mirror](#the-usage-mirror). Each window
comes from the first source holding it fresh: the mirror, a regular file
with no control byte, within `fleet_usage_signal_ttl_seconds` by file age,
and per window a 0–100 percentage whose reset is still ahead and no further
out than one window span plus slack (an hour for the session window, a day
for the weekly); then the capture cache. A window the mirror lacks
falls back instead of reading 0%. The mirror is only as fresh as the last
status-line redraw, so it goes stale while no interactive session draws one.
`fleet-usage-gate.sh evaluate` maps each window's percentage
to a rung on one monotone restriction ladder —
`normal → downshift → reduce-concurrency → defer-heavy → defer-all` — by
deterministic `≥` comparison against the overlay-resolved per-window thresholds
(`fleet_usage_session_*`, `fleet_usage_weekly_*`; strictly ascending and in
1–100, validated; rungs at 100, the wall, may repeat; `off` disables a rung,
so every soft rung `off` beside a `fleet_usage_weekly_defer_all` leaves one
ladder stop, though the per-tier caps below still apply until set to `100`).
The **more restrictive** window governs; the session window
is **capped at `defer-heavy`** (a session spike never proactively halts the
fleet), while only the weekly window can reach `defer-all` (the weekly wall can
halt work for days). `fleet-usage-gate.sh admit <model>` answers the
dispatch-time question: at `defer-heavy` heavy tiers (`opus`, `fable`) wait
while cheaper ones dispatch; at `defer-all` everything waits. The ladder's live
state (current rung, last transition) is **derived from the shared audit
trail**, not stored (D-28), so a memoryless, cron-relaunched tower recovers the
fleet rung; each transition is taken under the same advisory lock, logged
**edge-triggered** (only on an actual rung change), and carries only the
extracted percentages and the rung decision — never the raw `/usage` render,
which can carry account or plan identifiers. Every rung transition is a
throttle-family daemon action: kill-switch-gated (`fleet_daemon_pause`) and
audit-logged (mechanism `usage-gate`), and the current rung folds into the
existing throttle line Task 8's stats already render (no new stat type). A
window no source holds fresh and plausible is reported **unavailable**:
governance falls back to the reactive throttle (the deterministic floor) with
no block and no guessed number, and unavailability sustained across
`fleet_usage_sustained_loss_count` consecutive read cadences raises the
required operator surface (a warning escalating to an Awaiting-input hold), so
losing every source is never silent. A fresh mirror masks a broken `/usage`
parse, which the drift check below catches. The proactive read is
**shared-aware by construction**: `/usage` is account-global, already
reflecting every concurrent tower, all workers, and unrelated same-account
work, so no per-orchestrator usage reservation is kept. Because the `/usage`
render is an undocumented, version-fragile surface (D-23), the parser carries a
`[manual]` drift check — the automatable core (parse, plausibility, hygiene,
ladder) is in CI; confirming the parser still matches a live `/usage` format is
the operator's periodic manual check.

Schedule the evaluation on the `fleet_usage_read_cadence_seconds` cadence,
off the dispatch hot path: the rung moves only when `evaluate` runs, and the
gate never scrapes `/usage` synchronously per dispatch. With the status-line
mirror in place the evaluation alone is enough. Install exactly one of the
two lines below: each `evaluate` counts as one cadence toward
`fleet_usage_sustained_loss_count`, so running both halves it.

With the status-line mirror:

```cron
*/5 * * * * cd /path/to/repo && scripts/fleet-usage-gate.sh evaluate
```

Without it, feed a scrape (a throwaway-pane capture of the live `/usage` TUI,
environment-specific) to `capture` first:

```cron
*/5 * * * * cd /path/to/repo && <scrape-/usage> | scripts/fleet-usage-gate.sh capture && scripts/fleet-usage-gate.sh evaluate
```

Then at dispatch time a tower consults `scripts/fleet-usage-gate.sh admit
<model>` (a fast, audit-derived read — no scrape) to decide whether a unit of a
given tier may launch under the current rung.

**Transitions do not flap; a lost signal decays, it does not pin.** The rung
ladder applies **hysteresis** (Task 10, REQ-E1.10): a *climb* (more restrictive)
is immediate — restriction degrades capability only, so engaging it promptly is
always safe — but a *descend* (relaxing) is held until the rung has dwelt at
least `fleet_usage_rung_min_dwell_seconds` since its last transition, so a read
oscillating across a threshold cannot flap the ladder down-and-up
(fast-attack/slow-release). While the signal is **unavailable** the ladder
*holds* its last-known rung (a transient scrape failure must not relax
restriction), then **decays** to `normal` once `fleet_usage_unavailable_grace_seconds`
have elapsed since the last transition, so a persistently broken parse never
pins the fleet at a restrictive rung against a signal it can no longer read (the
reactive backstop remains the floor). Both windows measure from the
audit-derived last-transition timestamp (D-28), so a memoryless relaunch is
consistent, and the decay is edge-triggered and lock-serialized like any
transition.

**The rung VALUES and per-tier budget caps: `scripts/fleet-allocate.sh`.** The
gate above decides the *rung*; `fleet-allocate.sh resolve <task-type>
[--reserved]` decides what that rung *means* for a dispatch (Task 10, REQ-E1.9,
REQ-E1.10), reading the derived rung and the raw signal and emitting the
effective `admit / model / effort / command / concurrency / rung / reserved`.
At `downshift` and heavier it clamps a routine unit's model no more capable than
`fleet_downshift_model` and effort no higher than `fleet_downshift_effort`; at
`reduce-concurrency` and heavier it drops the worker limit from
`fleet_concurrency_normal` to `fleet_concurrency_reduced`. Independently,
**per-tier budget caps** (`fleet_cap_fable | fleet_cap_opus | fleet_cap_sonnet |
fleet_cap_haiku`) withdraw expensive tiers from **routine** units sooner: each
is a global-usage threshold (the more expensive a tier, the lower its threshold,
`opus < sonnet`), a stateless `≥` read against the more-restrictive available
window — never per-model accounting or a reservation ledger — and **inactive
when the signal is unavailable**. A unit dispatched **`--reserved`** (the
operator's "keep the most capable tier for the genuinely-hardest unit") is
exempt from `downshift`, `defer-heavy`, and the caps, but still yields at
`defer-all` and the reactive wall — a preference honored up to the
fleet-critical rung, not an inviolable floor; the shipped default reserves
nothing. Every degrade step degrades **capability only** — never below a full
session-grade worker, never relaxing the determinism floor (REQ-G1.2), never
engaging `--permission-mode auto` (REQ-E1.4); `fleet-allocate.sh guard <model>
[<permission-mode>]` is the explicit assertion of those invariants. When the
operator kill-switch (`fleet_daemon_pause`) is engaged, allocation reverts to the
un-degraded `normal` policy — the operator has assumed manual control, so the
ladder stops degrading rather than blocking dispatch. The whole path is
deterministic script logic with no LLM call.

**Adaptation: `scripts/allocation-adapt.sh`.** Everything above prices a unit by
its *type*. Nothing in it notices that a particular unit turned out harder than
the table assumed. `allocation-adapt.sh resolve <unit> --key <task-type>` is the
layer that does (model-allocation D-2, D-6, D-8): it derives the unit's current
tier from that unit's own append-only **allocation ledger**, moves it at most one
ladder step per triggering incident, then applies the clamps above and emits the
same `admit / model / effort / command / concurrency / rung / reserved` shape, so
fleet dispatch reads it as a drop-in. It **ships inert**:
`allocation_adaptation` defaults to `off`, and with it off the answer is
byte-identical to `fleet-allocate.sh`'s — pinned field by field in the tests
across every rung and with the signal both present and absent.

Turn it on and a tier moves only on **work-shaped** events, passed as `--event`:
a step failure or retry, a flailing classification, convergence-point
non-convergence, or a worker petition. The list is a closed allowlist —
infrastructure trouble (an audit write error, a config hard-fail, a backend
launch error) is *refused* rather than counted, because no model tier fixes it
and counting it would burn the unit's adjustment budget. Escalation raises effort
a level until `high`, then raises the model one alias **keeping effort `high`**.
Each event carries an idempotency identity (unit, step, attempt, incident), so a
failure and the retry it caused collapse to one step while independent incidents
stack one step each, and a crash replay re-derives instead of double-counting.
`allocation_adjustment_cap` bounds how far one unit may travel from its starting
tier — a net step count in *each* direction, refunded by reversals.

Three properties are worth knowing when reading a ledger. A **clamp is not a
de-escalation**: a proposal the rung or a cap cut down is recorded as *clamped*
and the unit's own ladder position is untouched, so the next boundary proposes
from where the ladder actually is. While the usage signal is **unavailable**,
escalation above the starting tier is denied but an already-escalated unit
**holds** — no claw-back. And a unit that *cannot* escalate (a denial, an
exhausted cap, the ladder top) gets no new stuck state: the existing crash-loop
backoff and disable threshold govern, and the ledger is what explains why
escalation was unavailable when that escalation reaches a human.

The ledger lives at `<fleet-home>/allocation/<unit>.tsv`, one file per unit, and
`scripts/allocation-ledger.sh` is its store: `rows` prints a unit's history,
`derive` recomputes its tier from records plus config, and `stats` reports size
and derivation cost (also folded into `fleet-stats.sh render`, which is where a
scan-cost problem shows up first). An unreadable or corrupt ledger does not block
a launch: the unit launches at its **last recorded tier** with adjustments
suspended and the degradation surfaced, never silently. Governance events —
an escalation, a denial, a binding clamp, an inheritance, a degraded read —
additionally mirror one row each into the shared audit trail under mechanism
`allocation`, so the fleet-wide view keeps a single surface; routine resolutions
stay in the per-unit ledger.

**Petitioning for a different tier: `scripts/allocation-petition.sh`.** Every
trigger above is a symptom of a unit going *badly*. Nothing tells the policy the
opposite — that the remaining steps are mechanical and the tier the table handed
out is more than the work needs — and nothing lets a worker say "this is harder
than it looked" before it has failed twice to prove it. The petition is that
channel (model-allocation D-7), and it is the only signal in the allocation path
a worker authors.

A worker writes one at a step boundary:

```sh
scripts/allocation-petition.sh write --worktree "$PWD" \
  --direction de-escalate --unit <spec>:task-<n> --step <step> --attempt <n> \
  --reason 'the remaining steps are mechanical'
```

**When to write one.** Petition to *escalate* when the work in front of you is
categorically harder than the unit's shape suggested — a subtle concurrency
contract, a domain the brief under-described, an interface whose semantics have
to be re-derived rather than read. Petition to *de-escalate* when the remaining
steps are mechanical: the design is settled and what is left is transcription,
formatting, or a rote sweep. Do not petition because a step failed — that is
already a trigger event, and spending a petition on it burns adjustment budget
the failure would have spent anyway. One petition is one ladder step; if the
next boundary still needs a different tier, write another.

**What it cannot do.** A petition is a *hint the policy weighs*, never an
authority. It takes the same single ladder step as any other trigger, spends the
same `allocation_adjustment_cap` budget, and meets the same clamps, so it can
never buy a tier the restriction rung or a per-tier cap would refuse. Weighing
**consumes** it: the artifact is gone afterwards, so signaling again costs a
fresh write, and a petition can never move a unit twice.

The artifact is untrusted input and is screened as such: a pinned five-line
grammar under `LC_ALL=C`, a 1 KiB cap, taken only as a contained regular file
(no symlink followed, no FIFO opened), and claimed by atomic rename before it is
validated, so two boundaries racing the same unit cannot both weigh it. Anything
out of grammar, hostile, stale, or filtered out by `allocation_petition` is
still consumed and lands an `ignored` ledger row — which is where an operator
sees what a worker said and why it did not count.

**Rungs with no worktree have no petition channel.** The channel is a file in
the worker's own worktree, so in-session work — the terminal rung, a
`/execute-task` step running in the operator's session — has nowhere to write
one. That is a documented degradation, not an error: those units still adapt on
the work-shaped events, they simply cannot volunteer the signal. It is also why
`allocation_petition` is subordinate to `allocation_adaptation`: with the master
knob off there is no ladder position to move, so the artifact is not read at all.

**The ledger feeds back into future drafting.** When a unit reaches a terminal
state, completion or crash-loop disable alike, the terminal-state owner runs
`scripts/allocation-feedback.sh evaluate <unit> --key <selection-key> --terminal
<completed|disabled> --scope <scope>`. Two commands own those transitions and
report them **when asked to**: each takes the identity as opt-in flags and runs
no evaluation without them. `/orchestrate`'s reconcile is what supplies them —
it is the one pass that observes both terminal states, a merged unit as it moves
to Completed and a dead worker before it parks the orphan — so that is where the
loop is driven from, and the invocations it runs are written out there. Each
reports the state it owns. `scripts/fleet-fence.sh` reports `completed` as it
retires a fence — from `gc`, the normal transition a tower runs on the unit it
just finished, and from `sweep`'s terminal branch, the backstop for a tower
that exited first; a unit that travels both routes still records once, because
the ledger mark is what bounds emission rather than the route.
`scripts/fleet-liveness.sh crash-record` reports `disabled` from the disable
branch. Both take the unit's identity from their caller, as all-or-none flags,
because none of it can be derived from what a terminal-state owner knows: the
ledger unit key (which the fence assembles from the spec and unit id it already
holds), the selection key, the observation scope, and — for `crash-record`,
which has no repo root to resolve one against — the observations store.

Neither call can cost the transition it hangs off: a recording failure is
surfaced and the disable still stands, the fence is still retired. That cuts
both ways, and the diagnostics say so. The fence is retired whatever the
evaluation returned, so a failed evaluation there loses that unit's
observation rather than deferring it; and because the two sit on opposite
sides of their transitions — the fence reports before retiring, the disable
after committing its audit and escalation — an audit or queue failure exits
before the disable ever reports.

`allocation-feedback.sh` replays that unit's ledger and, when the history says
the starting tier was wrong, records one observation fragment through the
shared helper, which is how chronic under-estimation reaches the next round of
`/spec-draft` seed mining. Two conditions fire it: the unit's
derived final **ladder position** ended above its configured starting tier, or
its count of applied escalations reached `allocation_feedback_threshold`
(default `2`). The second is the churn case the first cannot see, since a unit
that climbed and was talked back down ends where it started with its adjustment
cap refunded. Emission is once per unit, marked by a `feedback`/`recorded` row
in the unit's own ledger, so a re-evaluation never re-records; the mark is
inert to derivation and excluded from `last-tier`, because a ladder position is
not a tier a launch ran at. With `allocation_adaptation` off nothing escalates,
so the shipped posture records nothing.

**Credit-continuation defaults to decline-and-wait, never auto-spend.** The
rate-limit wall sometimes offers a *credit-continuation* prompt — "spend
credits / extra usage to continue past the limit".
`scripts/fleet-credit-continuation.sh decide`, invoked on the same captured wall
text the throttle reads, rides that reactive detection: it recognizes the
spend-to-continue offer (demanding both a spend-offer token and a continuation
token, so a plain wall or a garbled variant is never mistaken for one) and makes
a single deterministic
fleet policy decision. The shipped default is **decline and wait** for the
window to reset — the reactive backstop already gives "wait for reset" a
well-defined behavior to fall into, so declining costs no new mechanism, and
an unattended, unbounded money spend is exactly the irreversible act
planwright reserves for the operator (like merge). Spending credits to
continue requires explicit opt-in: set `fleet_credit_continuation_spend: true`.
The decision is a daemon action — kill-switch-gated (`fleet_daemon_pause`) and
audit-logged (`fleet-audit.sh`, mechanism `credit-continuation`, with only the
sanitized excerpt and the decline/spend decision recorded) — and, being a pure
recognizer-plus-config-read, it makes no session-launch decision and so can
never engage `auto` permission mode. An unrecognized wall variant is a clean
no-op that falls through to the plain reactive backstop above, so no accidental
spend is ever possible. This is a spend-*avoidance* default, distinct from a
dollar-spend accounting ceiling (out of scope): it neither meters nor caps
spend, it only refuses to incur it without opt-in.

**Workers never run in `auto` permission mode.** The
`config/worker-settings.json` allowlist — human-reviewed, passed by every
shipped dispatch seam with `--settings`, pinning a non-auto `defaultMode` — is
the sole permission-approval mechanism for dispatched workers (D-19,
REQ-E1.4). `scripts/fleet-dispatch-guard.sh`
is the dispatch-time lint: `check-launch <argv>` refuses any launch carrying
`--permission-mode auto` (either spelling) or a settings fragment pinning
auto, and — because absence of the flag proves nothing when an operator's own
user settings could set `defaultMode: "auto"` ambient — it also refuses a
launch with **no explicit non-auto mode source**. `check-inherited` covers
the in-process (subagent) shape, where a worker inherits the hosting
session's effective mode. A refusal is a dispatch stop condition, surfaced,
never bypassed.

**A worker issues `git` without a `cd`.** A dispatched worker already runs in
its own worktree, so it runs `git` and its reads there directly. The worker
guard approves a `cd` into that worktree, but Claude Code prompts on its own
for a command that changes directory before a `git` call, whatever a hook
decides: `cd <worktree> && git status` still stops the worker, and
`git status` does not. Write worker prompts and briefs the same way, with no
`cd` preamble.

**The tower runs under its own tested allow layer.** A tower's own
orchestration commands — tmux relay/observe, a `claude --worktree` hand-launch
the tower runs at the operator's request, planwright scripts by resolved
literal path — were being blocked
non-deterministically by the same `auto`-mode classifier, so the tower runs
under `config/tower-settings.json`, which wires `scripts/tower-command-guard.sh`
as a PreToolUse hook (D-8). It reuses the worker guard's pattern — allow-only,
fail-closed, no LLM in the decision path — but fronts a **distinct, tower-
oriented safe set**: it adds the tower-only shapes (tmux relay/observe, the
hand-launch, the front door's bare `mktemp` and temp-file `rm`) the worker
guard defers, and omits the worker-only shapes (`bats`,
`tests/` scripts, `fish -c` recursion) a tower never runs. Coverage is at the
tmux-subcommand granularity: the guard pre-approves the individual relay/observe
verbs (`load-buffer`, `paste-buffer`, `capture-pane`), and the relay's send,
`orchestrate-relay.sh deliver`, is covered as a planwright script called by
its literal path. This consciously
**re-opens** the worker-only scoping `worker-permission-ergonomics` chose for a
blast-radius reason: the tower's radius is broader (it launches workers and
drives tmux), so it gets its own tested layer rather than the worker guard
silently widened. Because the guard is allow-only with no default-deny, the
profile's **deny block is the security floor**, effective regardless of guard
output: it denies the shell guardrails (merge, every force-push spelling, amend
/ squash / rebase, `gh pr merge`), default-branch and local-`main` mutation
(`git push …:main`, `reset --hard`, `branch -f`, `update-ref`), every
branch-moving and stash-writing act in any checkout (`checkout`, `switch`,
every `reset`, a branch rename or copy, `worktree add -B`, a `symbolic-ref` write, a fetch into a
local branch, `gh pr checkout`, `gh repo sync`, and every `stash` form but
`list` and `show`; [the posture delta](tower-posture-delta.md) lists them), the equivalent
GitHub MCP tools (`merge_pull_request`, `update_pull_request`, `push_files` /
`create_or_update_file` / `delete_file` — denied wholesale by name because a
Bash-string guard cannot intercept an MCP call, and on every MCP server by a
tool-name glob, alongside the PR branch update and PR creation), and `gh pr ready`: a tower
**never** performs the draft→ready flip. The sanctioned flips (the spec-PR
flip `/spec-kickoff` performs, and the unit-PR flip `ready_flip_policy:
unit-owner` gives `/execute-task`; [Human Gates](../doctrine/human-gates.md)) run in kickoff or
worker sessions under different settings, not under this tower profile, so the
deny does not block them. The guard's hand-launch allow (`claude --worktree`)
also **pins** against launching a worker with its permission layer weakened:
any `--dangerously-*` or `--permission-*` flag, in any position, defers. The
tmux rung itself never launches through that shape: its worker starts in a
detached session `scripts/fleet-dispatch-worktree.sh` creates, a planwright
script the guard allows wholesale by literal path, so that script holds the
same pin itself, refusing any launch flag after its `--` that is off its own
allowlist.

**The profile is delivered only with `--settings`.** Launch the tower with
`--settings` naming `config/tower-settings.json` and with `CLAUDE_PLUGIN_ROOT`
exported, pointing at a planwright plugin root that holds the guards. Derive
that root at launch (the checkout the tower runs, or the install path Claude
Code records for the enabled plugin version) rather than hard-coding a
versioned install path, which a plugin update removes. Each hook names its
guard as `"$CLAUDE_PLUGIN_ROOT"/scripts/…`, which the shell expands from the
export: the braced `${CLAUDE_PLUGIN_ROOT}` the plugin's own `hooks/hooks.json`
uses substitutes empty under `--settings`, which carries no plugin context, so
a hook spelled that way never runs. When the policy guard does not run (the
root not exported, empty, or naming a directory without an executable guard,
an update that removed the exported root included), its hooks refuse every
Bash call, and the GitHub MCP ready-flip, with a reason naming the guard and
the remedy: export the root and relaunch. A running tower keeps the profile it
launched with and picks up a changed profile only on relaunch.

**Fleet launches pass the profiles themselves.** The three worker dispatch
seams (`fleet-dispatch-worktree.sh`'s tmux rung, `fleet-streamjson.sh launch`,
`fleet-dispatch-headless.sh launch`) launch every worker with `--settings`
naming `config/worker-settings.json`, and the watchdog's default relaunch and
`scripts/fleet-tower-launch.sh` launch a tower with `config/tower-settings.json`
(a custom `PLANWRIGHT_TOWER_LAUNCHER` passes its own, or none),
each with `PLANWRIGHT_MESSAGING_INBOUND=accept` exported beside it (the layer
the messaging probe reads, since a `--settings` profile is not one of the
settings files it parses). The mission-control launcher
(`scripts/mission-control-launch.sh`) starts other session kinds on the same
seams: `fleet-streamjson.sh launch --profile <kind>` and
`offload-dispatch.sh dispatch tmux --profile <kind>` pin the tower or
mission-control profile by kind, never by path, and a session under either
carries no worker identity. A stream-json worker launch (`fleet-streamjson.sh
launch`, or `mission-control-launch.sh launch` on the stream-json rung) can
opt in to editing its own worktree's mise task files with `--mise-task-edit`:
off by default, worker profile only, recorded so a recover keeps it, and never
read from config, the checkout or the environment. The launch then passes a
settings file generated for that worker from `config/worker-settings.json`
(`scripts/worker-settings-generate.sh`) and the session record carries
`mise_task_edit=1`; a launch without the flag passes the shipped profile
unchanged. What it opens and the residual risk are in
[the permission-matcher model](permission-matcher-model.md#the-mise-task-file-opt-in).
`--lefthook-edit` is the same opt-in for the worktree's lefthook config
(`lefthook.<ext>`, `lefthook/`), recorded as `lefthook_edit=1`; it composes with
the mise one and is described in
[the lefthook config opt-in](permission-matcher-model.md#the-lefthook-config-opt-in).
A worker, reviewer or ad-hoc launch never starts
in a primary checkout: the launcher has `fleet-dispatch-worktree.sh
--no-attach` create its worktree, or reuses the one holding its branch when
no live session runs there (`--help` has the rules). Each launch also names
its session with `--name`: the worker's registry handle,
`planwright-tower-<spec>` for a relaunch, and
`planwright-tower-<spec>-<epoch>-<pid>` for a handover, so the retiring tower
and its replacement never share a name, nor do two launches in one second.
Except on `offload-dispatch.sh`, which resolves the profile and pins the
wrapper to its own install root, the profile comes from the planwright root
the core root chain names (`PLANWRIGHT_ROOT` first), resolved by `scripts/fleet-launch-profile.sh`; a
profile that cannot be read refuses the launch, naming the file, rather than
starting a session under the operator's own settings. On Claude Code 2.1.303,
two `-p` launches given the same `--name` both start and both carry that name: the CLI neither renames
nor refuses, so a duplicate shows up only in the session listing.

**A repository's own check commands.** A worker may not edit the mise
configuration, so a repository whose tests run through their own runner
(`mix test`, `cargo test`, a `bin/check` script) would otherwise prompt on
every run. The routine test, lint and dependency commands of each stack the
builder detects (`mix test`, `mix deps.get`, `go test`, `npm test`, `npm ci`
and the like, `config/guard-catalog.yaml`'s `worker_checks`) are approved
with no setup, unless `worker_stack_checks` is `false`. Declare any other
command in `worker_check_commands` and the worker's command guard approves
it by shape the same way. A declaration is literal words plus the
placeholders `<word>` (a token with no `/`), `<int>` and `<path>` (a path
inside the worktree, never a hooks, git or tool configuration path, even
with a `:<line>` suffix), the last
one optionally suffixed `...` for one or more words; declarations are
separated by `;`. For a mix-based repository, in its
`.claude/planwright.yml` or the machine-local overlay:

```yaml
worker_check_commands: mix test <path>...; mix test --seed <int> <path>; mix format --check-formatted; mise exec -- mix credo --strict
```

That approves `mix test test/a_test.exs test/b_test.exs:12` and
`mise exec -- mix credo --strict`, and still prompts on `mix test --trace x`
(an undeclared flag), `mix test ../other` (a path outside the worktree),
`mise exec -- mix compile` (a runner prefix admits only its own declared
sequence), a run from inside the hooks or `.claude` directory, and any word
holding a metacharacter or an expansion. The `deny`
block is read first, so no declaration lifts it, and a malformed declaration
is dropped alone. A declared check command that names git, a file writer, a
wrapper or an interpreter (`git commit`, `rm`, `env`, `python`) still runs
alone, but never in the same command as a worker's own push or pull request
body edit. A command naming a planwright step script (`step-record.sh`,
`step-run.sh`) is never approved by a declaration at all: the step-script rules
judge it as if undeclared, so a hand-timed step record still prompts. The
launcher reads the knob at the primary checkout into the session record, so
an edit inside the worker's own worktree changes nothing and a change reaches
a worker only by relaunch. Running a declared command runs the repository's
own code, the trust the guard already gives its `scripts/`, except that a
declared markdownlint or `mise run` still passes the config-loader screen the
undeclared command does. The full rules are in
[the options reference](options-reference.md).

The launcher's `retire <name>` closes what it launched from its registry row.
A worker an orchestrator or tower mission control launched dispatches on the
stream-json rung has a row too: every stream-json session holds its own
handle as `PLANWRIGHT_SESSION_HANDLE`, so `/orchestrate`'s meta step finds
its session's row and runs `adopt <session> --scope <spec>:task-<id>`
around the launch. `--plan` names the worker as a worker launch of that
scope would be named and gives the program's mission control as its owner;
after the launch, the record writes the worker's row, once its runtime
directory records that session as its parent. The worker's prompts then
reach that mission control, and `list`, `wait`, `unwait`, `retire` and the
host-wide bound take it like a launch of the program's own. A session no
row names still dispatches, and its worker is registered with no owner,
said on stderr. Any other stream-json worker launched without the launcher
(by an older planwright, by a `/orchestrate` the operator runs, or by hand)
has no row, so `retire <worker>` takes it by its
handle instead: `fleet-streamjson.sh stop <worker> --final`, then its fleet
record and attention row, printing the same `retire` line over the classes
`process`, `registry` and `attention`. A name with neither a row nor a
stream-json runtime directory is exit 3, and the refusal names the headless
rung's `stop` and `tmux kill-window` as the closes that apply.

A session with a live `operator`, `ci` or `ready-flip` wait (set with
`wait <name> --on <why>`) is parked, not finished: `retire` refuses it with
exit 4 naming the wait, `fleet-streamjson.sh status` prints `parked` for it
(or for a turn that ended on a question) rather than `completed`, and no
idle bound, completed-grace retire or process reap (`fleet-cleanup.sh
process`, which also refuses a row whose wait it cannot read) touches it. `unwait`
restores the plain retire; `retire <name> --force-parked` retires it anyway.

The `/tower` front door runs under the same profile. The shapes its sessions
run routinely (the posture check's `jq` projections, and a flight petition's
`mktemp` files and their removal) and the deny entries added with them are
listed, with their limits, in [the front-door delta](tower-posture-delta.md).
A tower launched with an earlier copy of the profile lacks those appended deny
entries until it is relaunched: until then, the front door's bring-up posture
check finds them missing and holds back repo-mutating routes and relays, unless the
operator acknowledges running without them.

### The usage mirror

The gate needs a usage signal, and Claude Code's status line is the documented
surface that carries the rate-limit fields: `rate_limits.five_hour` and
`rate_limits.seven_day` for subscription accounts, and
`rate_limits.spend_limit` (a percentage and reset, behind a Claude apps
gateway). A host whose status line does not write the mirror has no signal:
the gate then logs `no usage signal` on every cadence and relies on the
reactive throttle.

Install by wrapping the status line you already have, in your own settings
file (planwright never edits it). `fleet-usage-mirror.sh statusline` writes the
mirror, then runs your command on the same input and passes its output and
exit status through, so your line is unchanged:

```json
"statusLine": {
  "type": "command",
  "command": "<plugin-root>/scripts/fleet-usage-mirror.sh statusline '<your current statusLine command>'",
  "refreshInterval": 60
}
```

The wrapped command is one argument: quote it for `sh`, and JSON-escape it if
it holds quotes. With no status line yet, use
`"command": "<plugin-root>/scripts/fleet-usage-mirror.sh statusline"`, which
writes the mirror and prints nothing. `refreshInterval` (seconds) re-runs
the command while the session is idle, so the mirror stays inside
`fleet_usage_signal_ttl_seconds`.

- Check: `scripts/fleet-usage-gate.sh mirror-path` names the file;
  `scripts/fleet-usage-gate.sh signal` prints the readings the gate uses.
- Opt out: set `PLANWRIGHT_USAGE_MIRROR` empty. The writer then writes nothing,
  and the gate skips the mirror.
- A payload with no `rate_limits` writes nothing, so the last good mirror ages
  out by the TTL rather than being replaced with nothing.
- Dollar budgets: `spend_limit` fills the weekly window when the account has
  no `seven_day` window. Its percentage is the same unit as the thresholds, so
  the ladder applies unchanged; over the limit it reads as 100. The dollar
  amounts are not used. Its period may be daily, weekly or monthly, and a reset
  up to 32 days ahead is accepted.
- Gap: a plain API-key account with no gateway gets no `rate_limits` at all, so
  the gate can only report `no usage signal`. `cost.total_cost_usd` is this
  session's estimated spend, not a budget, so it is not a substitute.
- Unverified: the docs list the events that run the status line but not
  whether a print-mode or stream-json session runs it. Check on a headless host
  that the mirror refreshes before relying on it there.

## What the fleet decides without you (and what it never does)

Unattended operation follows the
[autonomous-safe-decision policy](../doctrine/autonomous-safe-decision.md) —
the same act-then-review gate the review skills use, granted to towers with
nothing added:

- **May decide unattended:** Auto-applicable findings (tool-cited, mechanical,
  no observable change), Agent-resolvable findings (backed by a
  failing-then-passing regression test plus green CI), Needs-sign-off
  applications (the fix lands on the branch per the gate's commit discipline,
  its own commit for a behavior fix (or one green commit shared with findings it
  cannot be isolated from) or the loop iteration's batched prose
  commit for a prose-only one; your approval happens at PR review, where you
  leave the commit or reject with what its pending-sign-off checklist entry
  names), and pre-approved operational hygiene (reclaiming merged workers,
  answering a worker's routine *question to the tower*).
- **Must escalate:** anything in a hard-disqualifier zone (security-sensitive
  code, migrations/destructive ops, CI config, lockfiles, secrets), and any
  fork still irreducible after citation, research, and convention — design
  forks, spec drift, decisions you reserved. These arrive as decision-queue
  items, not as silent defaults.
- **Never, on any rung, at any tier:** a merge outside the merge policy you
  configured, or a flip from the tower tier
  ([the floor](../doctrine/human-gates.md#the-floor)). Merge authorization
  stays yours.

### Standing decisions

Tell a tower "always" or "from now on" and it records a **standing
decision**: your rule in your own words, what it covers, and when you said it.
It lives with your other captured requests (machine-local until the
action-item ledger ships), is never delivered to you as an item, and stays in
force until you tell the tower to drop it.

**What one may cover.** Two shapes, and they behave differently:

- **Worker commands**, given as literal command prefixes (`mise run check`,
  `git status`). This is the only shape that settles anything by itself: when
  a worker stops at a harness permission prompt, the tower records your rule as
  the answer, through the same channel your own answers use, only if the
  prompt's command starts with one of your prefixes exactly (compared as
  text, never as a pattern), is followed by a space or the end of the command
  (end your prefix with a space to allow any continuation), and continues with
  nothing but plain arguments — letters, digits, `._/@:=+-`, spaces, and
  quoted strings. A pipe, a redirect, a `;`, a substitution, or anything else
  outside that set sends the prompt to you instead. The answer names your rule,
  and the item closes only once that channel has accepted it.
- **Anything else**, in free text ("don't bother me about lint-only PRs").
  These never settle anything on their own. The tower brings the rule up
  beside an open item on the same subject and says which rule it is applying.

**What one may not cover.** A merge or pull, a ready-flip, a force-push, an
amend, a squash, a fixup, a rebase, a git or gh alias, a `gh api` call that
can write (GraphQL, a field or input, or any method but GET), or a push to
`main`, `master`, or a spec branch. Those stay yours on every
occasion: the tower refuses to record a rule that reaches one, and refuses
again at match time whatever a rule's wording claims.

A permission prompt outside every rule you wrote reaches you. The tower never
answers one on its own judgment, and mentioning a prompt in passing is not
you deciding it. Command text shown to you for approval is plain ASCII; any
other byte is shown as an escape with a warning, so you never approve text
that renders as something else.

## Another host over SSH: the channel and the remote's setup

`scripts/fleet-remote.sh --host <alias> <verb>` is the one near-side path to
another computer you reach by SSH (a LAN machine, a cloud workspace). The alias
is whatever your `~/.ssh/config` resolves; the script runs a fixed set of verbs
through the remote's own installed planwright and never runs a command you
supply. `--help` prints the verb list and exit codes. Beyond the worker verbs
(`launch`, `pending`, `answer`, `steer`, `status`, `retire`) and `compute`,
`version` and `capacity` are read-only probes that tell a placement or a
dispatch what the remote offers and can take, and `stop` closes a worker:

| Verb | Prints |
| --- | --- |
| `version` | `version <remote planwright version>`, then `verbs <the channel's verbs the remote's supervisor and launcher offer>`; `unavailable` or `none` where the remote cannot say. A host with no planwright root exits 3 instead, as for any verb that needs the root |
| `capacity` | one line, `load=<1-minute load> cores=<n> mem_free_mb=<n> idle_secs=<n>` |
| `stop <worker> [--grace <secs>]` | the remote supervisor's own close of that worker; `--grace` takes a whole number of seconds, at most four digits |

`capacity` reports only what the remote's platform offers. A field it cannot
read prints `unavailable`, never `0`, so a consumer cannot mistake a missing
reading for an idle or empty host. Free memory is Linux's available memory, or
macOS's free, inactive and speculative pages. Input idle time is read from
macOS's HID idle counter and is `unavailable` on Linux, where there is no
portable equivalent.

### Setting up the remote host

The channel installs nothing there; you set the host up once:

1. **Key-only SSH.** The alias must connect without a prompt: the channel runs
   SSH in batch mode with agent, X11 and port forwarding off, so a host that
   would ask for a password or a host key fails at once (exit 255).
2. **Planwright and `jq`.** Install planwright on the remote through its own
   plugin install. The channel finds the root from that host's installed-plugin
   record (which needs `jq` there); no option and no environment variable picks
   another copy. With no record, a verb that needs the root exits 3 and names
   the fix (`capacity`, `load` and `compute` never need it).
3. **The remote's own logins.** The Claude login (and, if the host should push
   its own branches, the hosting-remote login) is made on that host. The channel
   never carries a credential. On macOS an SSH session may find the keychain
   locked; the fallback is a long-lived token from `claude setup-token` in an
   owner-only file the environment file below loads, never in a tracked file.
   That file's contents are then readable by the code `compute` runs, so use
   the fallback only if you accept that (see step 4).
4. **The environment file (optional).** `~/.config/planwright/remote-env.sh` on
   the remote is sourced before every verb. It is the place for `PATH` (mise
   shims, Homebrew, the `claude` binary) and `CLAUDE_PLUGIN_DATA` (the remote's
   fleet home), because SSH runs a non-login shell that loads neither. A file
   whose sourcing returns nonzero fails the verb with exit 3; one that calls
   `exit` itself ends the verb with that status instead. Keep secrets out of it unless
   you accept that compute runs (below) can read them: it is sourced into the
   same shell that runs the shipped commit's code.
5. **A clone per repository (for `compute`).** The repository must be cloned at
   `~/dev/<origin repository name>` on the remote, with `git`, `perl` and `mise`
   (or `/bin/bash` for a single test file) installed.
6. **The worker opt-in (for `launch`).** Unless the account's own settings
   already pass mission control's posture check, the host refuses a worker launch
   from another host until the account holds this file, which you create there
   yourself; no planwright script writes it. The planwright installed there must
   know `launch --from-remote`; an older one refuses the launch as a usage error.

   ```sh
   mkdir -p ~/.config/planwright
   echo 'accept-remote-worker-launch 1' > ~/.config/planwright/accept-remote-launch
   chmod 600 ~/.config/planwright/accept-remote-launch
   ```

   It counts only as a regular file, not a symbolic link, owned by that account,
   writable by nobody else and holding exactly that line. To undo it, delete the
   file; the next launch is refused again.

### A remote worker's prompts

A prompt of a stream-json worker launched on another host wakes the mission
control that launched it. The launch is recorded here, in
`<fleet home>/mission-control/remote-workers`: host alias, worker, unit, branch
(`-` until the launcher reports one), dispatch time and program. Every
session-keeper pass then starts one read of each host that record names for its
program (`scripts/mc-remote.sh`), beside the pass and never waited for; a host
still being read is left to that read. Each request found is one
`pending-prompt` event, which names the host, the worker, the request and the
`fleet-remote.sh --host <alias> answer` command that settles it. With no worker
recorded, no connection is opened.

Unlike a local prompt, a remote one waits for the next keeper pass, is raised
once, and never becomes a `pending-prompt-overdue` event or an escalation.
Nothing says either that a remote worker has been silent for too long.

- **A host that does not answer** within 45 seconds
  (`PLANWRIGHT_MC_REMOTE_SECONDS`, 1 to 600), or cannot be reached, is one
  `keeper-sweep-failed` event saying that what waits there is unknown, said
  once until a read succeeds. A read that fails settles nothing: a request known
  to wait still counts as waiting, and its event is not pruned.
- **An incomplete answer** is said once the same way. When the host names a
  worker it cannot read, only that worker's requests stay as they were. In any
  other case, more than 50 requests on one host included, nothing is settled
  until a whole answer arrives.
- **A worker that died** with a request pending is one
  `stream-json-worker-dead` event: nobody can answer that request.
- **`stop` and `retire` drop the record** when they succeed. A worker closed on
  its own host stays recorded, and is asked about, until
  `mc-remote.sh drop --host <alias> --worker <worker>`.
- **A launch that cannot be recorded** keeps its output and exit code, with a
  warning on stderr.
  `mc-remote.sh track --program <program> --host <alias> --worker <worker>`
  records its worker by hand, or one launched before the record existed.

### What each host checks of a remote worker launch

The launching host runs mission control's own posture check
(`scripts/mc-posture.sh check`: its deny list and guard hooks in force) and
sends nothing unless it passes. The remote then checks the worker it is about to
start: its settings profile is the shipped worker profile, and that profile's
deny list and guard hooks are in force, before anything is reserved and again in
the worker's own worktree. Either check failing, or not running, refuses the
launch.

The remote **cannot verify** that the first check ran, and says so on every
launch it accepts because of the opt-in file. The file is your decision to accept
that; a shell on that account can already start a worker. It changes nothing for
a launch without `--from-remote`, whose caller is held to its own posture as
before.

`launch` never starts a mission control on another host, and a remote worker
takes neither `--mise-task-edit` nor `--lefthook-edit`.

`compute` runs the caller's committed code as the remote account, so whatever
that account can read, the code can too. Prefer an account with no hosting-remote
or model login for it, or accept that exposure deliberately.

## The knobs: capability in core, value in overlay

Every fleet preference splits on the capability-vs-style boundary: the
*mechanism* ships in core as a default-preserving knob; the *value* — which
backend, which channel, which numbers fit this machine — is yours, set through
the [overlay layers](overlays.md). Full resolution and malformed-value rules
are in the [options reference](options-reference.md).

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |
| `dispatch_backend` | Backend seam: contract, advertisement, autodetect-and-ask | Which backend this host runs (`dispatch_backend_per_spec` pins one spec's) | `full-session` — resolves to the richest session-grade rung the host advertises (unattended, the richest non-interactive one); a host advertising no *eligible* rung degrades to the pre-flip `subagent` behavior |
| `dispatch_isolation` | Per-step session isolation in `/execute-task` | Isolation mode for this machine | `per-step` — bounded context and uncontaminated reviews by construction |
| `context_budget_threshold` | Step-count monitor + continue-as-new handover | How long your towers run before handing over | `50` — hands over early; the handover is cheap and lossless, so early is the safe direction |
| `max_parallel_units` | Per-spec concurrency cap | Your per-spec load | `3` — bounded parallelism out of the box |
| `fleet_max_parallel_units` | Fleet-wide bound across all specs | Your total fleet load | `3` — enabling the meta-tower never multiplies load until you raise it |
| `notification_channel` | The notification seam (the decision queue itself is always on; this knob only selects what is pushed) | Which channel pushes at you (`none` / `tmux-popup` / `os-notify` / `editor-toast` / `statusline` / `push`) | `none` — pull-only, dependency-free, nothing fires until you opt in |
| `fleet_model_execution` / `fleet_model_bookkeeping` / `fleet_model_drain` | The task-type-keyed model/effort/command rule table (deprecated fallback behind the `allocation_model_*` family) | Which model each dispatch tier runs | `opus` / `sonnet` / `sonnet` — judgment-heavy work on the strong tier, mechanical work cheaper |
| `allocation_model_*` / `allocation_effort_*` / `allocation_command_*` | The general, surface-agnostic selection resolver | Which model, effort, and command each selection key resolves to; keyed for every launch point, and every launch point planwright ships now reads it (fleet dispatch by task type; single-spec dispatch, per-step sessions, and offload by surface), applying each dimension only as far as the launching backend's advertised `tier_control` allows and recording any inheritance | `unset` at the fleet task types (the `fleet_*` fallback stays in charge) and `inherit` at the three non-fleet surfaces — configure nothing, observe no change |
| `fleet_sweep_interval` | The periodic sweep's schedule: scan, dirty-tree pass, reconcile backstop, process reap | How often the watch loop runs a cycle | `10m` — often enough that a leak is caught within minutes, cheap enough to run all day |
| `fleet_sweep_reap` | The sweep's process reap, with an observing mode that records what it would close | Whether this machine's sweep terminates leaked workers | `observe` — kills nothing and records what it would have closed; only this machine's local overlay can switch it to `terminate` |
| `fleet_throttle_default_hold` | Reactive rate-limit throttling with a bounded degrade | The fallback hold when a reset time cannot be parsed | `300` — bounded and short; a real signal re-fires and re-engages if the limit still holds |
| `tower_quiet_interval` | Away detection per tower conversation: a knock or hand-over unanswered this long marks you away there, and the next delivery knocks again | How long you may leave a hand-over before a tower treats you as away | `10m` — a knock is never repeated on a schedule, so this only decides when the next one may come |
| `tower_lease_interval` | The delivery lease's backstop: it voids a hand-over nobody acknowledged so the item can be delivered again; release is otherwise by event (your answer, "later", settling), and an attended tower takes over sooner, once the holder has been quiet for `tower_quiet_interval` | How long an unacknowledged hand-over stands | `15m` — above the quiet interval, which it may never go below, so an attended conversation never loses the item it holds |
| `tower_reknock_age` | The away push's second and last reminder for a blocked item | How long a blocked worker waits before you are reminded once more | `30m` — one reminder per departure, never a schedule |
| `tower_shelve_return` | How long "later" parks an item | Your snooze length | `1h` — a shelved item always comes back; shelving never drops one |
| `tower_catchup_limit` | Retention: the closed items the queue keeps, and the settled ones the catch-up shows before a remainder count | How much history the catch-up carries | `20` — bounded (capped at 500); older history stays in the event log |
| `tower_tick_gap_max` | The scorecard's fleet-hours denominator: a gap between a tower's ticks longer than this is left out and reported | What counts as a tower being down rather than idle | `10m` — a stopped tower's silence is reported as a gap, never counted as fleet time |
| `tower_log_rotate_age` | Event-log rotation, floored at the report window | How long the log keeps its lines | `30d` — well past the report window, so the scorecard never reads a rotated-out stretch |
| `tower_report_window` | The window the scorecard reads | How far back the scorecard looks | `7d` — a week of sessions |
| `tower_hook_lock_wait` | The fleet-lock wait for every queue write and the reply hook's log line (the reads take no lock); at expiry the hook drops its log line rather than delay your prompt | How much a busy lock may cost your prompt | `2s` — bounded; the attention stamp is written without the lock, so a dropped log line never loses the attention stamp |
| `tower_picklist_window` | A question's picklist window, run from the item's birth when the asker set none; at its end the declared default is applied for your review, or the question parks | How long a short-list question waits for you before its default applies | `30m` — work moves on while you are away, and the default is shown to you for review when you are back |
| `tower_presence_ttl` | Presence from mission control's panel: a marker written within this long decides whether you are here; an older one falls back to `tower_quiet_interval` | How long a panel reading is trusted | `2m` — a panel that stops writing stops deciding, and the quiet-interval rule takes over |
| `tower_batch_max` | Batching by subject: the most items one hand-over carries when the top item names a worker, PR, branch, or topic | How many things about one subject arrive together | `3` — one conversation per subject without a wall of items |
| `messaging_discipline` | Cross-session messaging as the signal transport, with a fallback on every path ([messaging-transport doctrine](../doctrine/messaging-transport.md)) | Which model-composed messages your sessions send: `off`, `script`, `tiered`, or `open` | `tiered` — model-composed messages only on the doctrine's named paths, one value stricter toward workers; `off` sits outside the ladder as the per-fleet kill switch, every consumer then taking today's path |
| `messaging_cross_machine` | The harness's approval prompt on every cross-machine message (`isolatePeerMachines: true`, which both shipped profiles must carry) | Whether you have decided to relax that setting for a fleet | `false` — a cue, not a gate: with that setting in place, nothing leaves the machine without the harness asking |
| `messaging_heal_cadence_seconds` | The healing sweep, kept at every setting because messages are lossy | How often the tower-facing sweep runs where push is live | `300` — slow enough to cut store reads, and never past the watcher's liveness window |

Style values never gate capability: every knob's default keeps the full
pipeline functional, and raising richness (a richer backend, a push channel,
more parallelism) is always an explicit, reversible overlay edit.
