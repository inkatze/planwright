# Fleet Autonomy — Test Spec

**Status:** Ready
**Last reviewed:** 2026-07-20
**Format-version:** 2
**Execution:** derived — see the status render

Coverage mix: predominantly `[test]`, since the no-LLM-daemon-mechanics floor (REQ-G1.2) makes
nearly every mechanism in this bundle deterministic script logic, which is straightforwardly
fixture-testable — including negative assertions that no LLM/API call fires during a daemon
mechanism's resolution. `[manual]` is reserved for the small set of behaviors whose real signal is
either inherently visual (the `statusLine` rendering), depends on a live integration this bundle
doesn't fully control (an actual host crash and Claude Code relaunch, live `/context` UI-text
parsing against a real session), or concerns an agent's judgment under a doctrine instruction
rather than a mechanism's output (the tower non-authoring boundary).

## REQ-A — Liveness & recovery

### REQ-A1.1 — Hook-pushed worker liveness [test]

A fixture worker session with stubbed hook registrations for `Stop`, `PermissionRequest`, the
`PostToolUse` following a pending `PermissionRequest`, `SessionEnd`, and `StopFailure` asserts the
shared state store updates within one event cycle of each stub firing, never waiting for a tower
poll cycle. A second fixture on a backend without hook-registration support asserts the mechanism
falls back to capture-pane observation rather than failing.

### REQ-A1.2 — Five-state classification [test]

Unit tests feed synthetic heartbeat/progress sequences and assert the classifier resolves exactly
one of `working`/`idle`/`hung`/`awaiting-human`/`flailing` per sequence, including the boundary
between `hung` (heartbeat stopped) and `flailing` (heartbeat continues, no forward progress).

### REQ-A1.3 — Flailing escalates, never auto-resolved [test] (superseded by REQ-A1.10)

A fixture sequence classified `flailing` asserts exactly one decision-queue entry is created and
asserts no restart or nudge call is issued by the classifier.

### REQ-A1.10 — Flailing escalates; only the frozen evidence restarts a live session [test]

Reuses the REQ-A1.3 fixture and adds: a worker classified `flailing` that then freezes, with its
"this task may be stuck" item open, is neither reminded nor restarted. A check of the callers asserts
that the frozen-session mechanism is the only automatic caller of `relaunch`.

### REQ-A1.4 — Crash-loop backoff and disable threshold [test]

A fixture injecting repeated worker crashes asserts the relaunch delay follows the configured
escalating schedule and asserts the worker is disabled (no further relaunch attempted) once the
configured consecutive-failure threshold is reached, with a decision-queue entry recording the
disable.

### REQ-A1.5 — Unattended tower-liveness watchdog [test + manual]

`[test]`: a fixture simulating a dead tower process plus ready work asserts the cron-triggered
check launches a fresh tower using only durable disk state (the snapshot test: the fixture asserts
no in-memory state is passed to the relaunch). `[manual]`: a periodic manual exercise confirms the
operator-scheduled cron/launchd entry actually fires the check on a live host, since real-world
scheduler timing is outside what a fixture can assert.

### REQ-A1.6 — Interactive tower crash-recovery signpost [test + manual]

`[test]`: a fixture simulating a `SessionStart` event with `source: "startup"` and an orphaned
interactive-tower marker asserts the surfaced message names the exact `claude --resume <id>`
command and asserts no auto-resume or auto-discard of the marker occurs. `[manual]`: a real crash
(killed terminal) followed by a real Claude Code startup confirms the human actually sees the
message as intended.

### REQ-A1.7 — Positive-evidence-of-death as the shared predicate [test] (superseded by REQ-A1.11)

A fixture reproducing the `2026-06-12` dead-tmux-socket/truncated-process-listing scenario asserts
the shared predicate refuses to report death from ambiguous or lost-observability signal alone,
and a second fixture with a clean, positive death signal asserts it correctly reports death.

### REQ-A1.11 — One exception to positive evidence of death [test]

Reuses the REQ-A1.7 fixtures and adds: the death predicate asked about a frozen stand-in answers
`alive`; the cleanup, retire and worktree-removal paths given a frozen stand-in leave it alone; and a
restart whose resume cannot work is refused before the stop, so no kill stands without its resume.

### REQ-A1.8 — Reconcile-from-ground-truth backstop for missed pushes [test]

A fixture that deliberately drops a push event (simulating a failed hook execution) asserts the
next periodic reconcile sweep (Task 4) corrects the resulting state drift without a second push.

### REQ-A1.9 — Tower crash-loop backoff and disable threshold [test]

A fixture injecting repeated tower-relaunch failures (the cron watchdog relaunches a fresh tower
that immediately dies again) asserts the relaunch delay follows the same escalating schedule as
REQ-A1.4 and asserts the cron check stops relaunching (disables) once the configured
consecutive-failure threshold is reached, with a decision-queue entry recording the disable.

## REQ-B — Cleanup & housekeeping

### REQ-B1.1 — Deterministic cleanup with a self-targeting guard [test]

A fixture reproducing the `anthropics/claude-code#29787` scenario (a cleanup mechanism's target
resolving to its own hosting session) asserts the mechanism refuses to act, and a fixture with a
genuinely stale, non-self-hosting target asserts it acts correctly.

### REQ-B1.2 — Worktree lifecycle via `WorktreeCreate`/`WorktreeRemove` [test]

A fixture creating and then removing a worktree on a hook-supporting backend asserts both events
are tracked without a disk scan; a fixture on a backend without hook support asserts the fallback
disk-scan path is used instead.

### REQ-B1.3 — Dirty-tree sweep across every tracked working tree [test]

A fixture injecting a stale uncommitted/unpushed diff on a simulated tower's own checkout (not
just a worker worktree) asserts the periodic sweep detects it and escalates it to the decision
queue rather than leaving it unflagged.

## REQ-C — Context-budget corroboration

### REQ-C1.1 — Peer-pane `/context` corroboration [test + manual]

`[test]`: a fixture asserts the capability gate correctly reports the mechanism unavailable on a
backend without peer-pane support, and falls back to the step-count proxy. `[manual]`: a periodic
manual check against a real, live `/context` rendering confirms the parser still matches Claude
Code's current output format, since it is explicitly an unstable UI-text contract rather than a
stable API.

### REQ-C1.2 — Idle-only, graceful parse-failure degradation [test]

A fixture attempting the check against a busy session asserts it is skipped, not attempted; a
fixture feeding a malformed/unexpected `/context` rendering asserts a warning is emitted and the
step-count proxy is used, with no opaque halt.

## REQ-D — Relay hygiene

### REQ-D1.1 — Ghost-text prevention via environment variable [test]

A fixture launching a worker and a fixture launching a tower under meta-tower observation both
assert `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false` is present in the launched process's
environment.

### REQ-D1.2 — Backspace-probe fallback stays documented, not required [design-level]

Verified by the existence of the Deferred entry (`tasks.md`) naming the gate condition and by
`docs/fleet.md` documenting the fallback; no required code path depends on it, checked by absence
of any non-test caller of the (unimplemented) probe.

## REQ-E — Resource governance

### REQ-E1.1 — Rule-based model/effort selection [test]

Fixtures across a representative set of task types assert the heuristic table resolves a
model/effort choice deterministically (same input, same output across repeated runs) and assert
no outbound LLM/API call occurs during resolution (a stubbed client asserts zero invocations).

### REQ-E1.2 — Rule-based command selection, disjoint from `review_sequence` [test]

A cross-check test asserts the heuristic's selectable command set and `resolve-review-sequence.sh`'s
nestable-skill set are disjoint, so the two mechanisms can never both claim the same skill.

### REQ-E1.3 — Reactive fleet-wide throttling [test] (superseded by REQ-E1.7)

A fixture simulating Claude Code's native rate-limit prompt/retry event asserts fleet-wide dispatch
pauses and asserts it resumes at the signaled reset time, with no dispatch attempted in between.
The mechanism is unchanged; verification now pins to REQ-E1.7 (reactive throttle as the hard
backstop), below.

### REQ-E1.4 — Auto-mode guard [test]

A fixture attempting to launch a worker with `--permission-mode auto` asserts the guard refuses
the launch; a fixture launching with the standard worker-settings-profile allowlist asserts it
succeeds.

### REQ-E1.5 — Proactive `/usage` read, shared-aware, graceful degradation [test + manual]

`[test]`: A fixture feeding a representative captured `/usage` render asserts the parser extracts
**both** window percentages (session and weekly) deterministically and by label (same input, same
output), with a stubbed client asserting zero LLM/API invocations. A fixture with only one window
rendered asserts the missing window is reported unavailable while the present one parses. A second
fixture feeding malformed/empty `/usage` output, a third feeding a parse that succeeds but yields an
out-of-range/implausible value, and a fourth with a cached signal older than its configured TTL, all
assert the affected window's signal is reported unavailable (not a fabricated number) and that no
per-orchestrator reservation state is written. An adversarial fixture feeding a render laced with
terminal control/escape sequences asserts they are stripped before parsing and cannot smuggle a
value past the plausibility/shape check. A fixture holding the signal unavailable across the
configured consecutive-cadence count asserts the required sustained-loss operator surface fires
(warning → Awaiting-input hold), distinct from the optional per-incidence escalation. An audit/log
assertion confirms only the extracted percentages and rung decision are recorded, never the raw
`/usage` render (which can carry account/plan identifiers). `[manual]`: because `/usage` is an
undocumented, version-fragile render (D-23), a manual check confirms the parser still matches Claude
Code's current `/usage` output format — the drift check the analogous `/context` parser (REQ-C1.1)
carries, since a frozen CI fixture cannot catch a live format change. The account-global /
shared-aware and point-in-time no-reset-modeling properties are design-level; the two-window parser,
plausibility, hygiene, and sustained-loss tests are the automatable core.

### REQ-E1.6 — Configurable proactive dispatch gate [test]

Fixtures assert the window→rung mapping across the ladder (`normal` → `downshift` →
`reduce-concurrency` → `defer-heavy` → `defer-all`): rising usage selects progressively heavier
rungs, and a cross-window fixture (session below, weekly above — and the reverse) asserts the **more
restrictive** window's rung governs. A session-cap fixture asserts the session window never selects
above `defer-heavy` however high it climbs, while the weekly window can select `defer-all`. A
`defer-heavy` fixture asserts heavy/opus units are withheld while cheaper units still dispatch. A
config fixture asserts the per-window rung thresholds resolve through the four-layer overlay (a
machine-local override wins via `config-get.sh`) and that non-monotonic thresholds are rejected. A
stubbed-client assertion confirms each rung decision is a deterministic comparison with no LLM call;
an audit-trail assertion confirms rung-transition rows are queryable and that the kill-switch pauses
the ladder.

### REQ-E1.7 — Reactive throttle retained as the hard backstop [test]

Reuses the REQ-E1.3 reactive-throttle fixture (native rate-limit prompt → fleet-wide pause →
resume at reset), plus a composition fixture asserting that when the proactive `/usage` signal is
unavailable (REQ-E1.5 degradation path), dispatch still proceeds under the reactive backstop rather
than blocking — proving the two mechanisms compose and the backstop is load-bearing.

### REQ-E1.8 — Overlay-configurable, default-preserving selection policy [test]

A fixture asserts an operator overlay retunes the per-task-type model/effort/command mapping and
that the resolver reads the tuned values; a companion fixture asserts that with no operator
configuration the shipped defaults reproduce today's REQ-E1.1/REQ-E1.2 selection exactly
(default-preserving). A stubbed-client assertion confirms resolution stays a deterministic rule
table with no LLM call and no cascade.

### REQ-E1.9 — Per-tier budget caps as global-usage thresholds [test]

A fixture configures per-tier caps (opus's global-usage threshold below sonnet's) and asserts that
as the stubbed account-global signal rises, opus is withdrawn from routine units at its lower
threshold while cheaper tiers still serve — enforced by deterministic comparison, stubbed-client
asserting zero LLM calls, and asserting no per-model accounting state is written. A fixture asserts a
pinned unit still receives its reserved tier past a cap that withdrew it from routine units (the
reservation is the REQ-E1.10 exemption, not a ledger). A fixture with the signal unavailable asserts
caps are inactive (allocation follows the REQ-E1.10 unavailable-signal behavior). A config fixture
asserts the caps resolve through the overlay (machine-local wins).

### REQ-E1.10 — Degrade ladder degrades capability, never safety [test]

A fixture driving usage tight asserts allocation climbs one rung (`downshift`, then
`reduce-concurrency`) and descends when budget recovers. A fixture driving the signal oscillating
across a rung threshold asserts allocation does not flap (the configured hysteresis band / minimum
dwell holds the rung). An unavailable-signal fixture asserts the ladder holds its last-known rung
(read back from the audit trail, so a fresh/relaunched process recovers it) within the grace window,
then decays to `normal` once the grace window elapses with the signal still unavailable. A
reservation fixture asserts a pinned unit (e.g. opus) is exempt from `downshift` and `defer-heavy` —
running at its reserved tier through those rungs — but is NOT exempt at `defer-all` (weekly-critical)
where even it yields; a companion asserts the shipped default reserves nothing. A guard fixture
asserts the degraded selection is still a full session-grade worker (never a lighter-weight script),
never relaxes the autonomous-safe-decision determinism floor (REQ-G1.2), and never selects
`--permission-mode auto` (REQ-E1.4); a stubbed-client assertion confirms the rung-transition logic is
deterministic with no LLM call; an audit assertion confirms each rung transition is logged and the
kill-switch reverts to the `normal` policy.

### REQ-E1.11 — Credit-continuation defaults to decline-and-wait [test]

A fixture feeding a representative credit-continuation prompt asserts the default (nothing
configured) response is decline-and-wait — no credits spent — with a stubbed client asserting zero
LLM/API calls in the decision path. A config fixture with the credit-spend opt-in set asserts
credits are permitted, and that a machine-local override resolves via `config-get.sh`. An
adversarial/garbled wall variant asserts the recognizer does not match and the fleet falls through
to the plain reactive backstop (no accidental spend). An audit assertion confirms the decision is
logged and the kill-switch is honored.

## REQ-F — Operator control & observability

### REQ-F1.1 — Derived, rendered fleet stats [test + design-level]

`[test]`: a fixture run of Tasks 2, 3, 4, and 7's mechanisms asserts the stats view's counters
reflect the real activity (including watchdog-trip count from Task 3 and throttle-engaged state
from Task 7). `[design-level]`: verified by absence of any new committed or shared-write file
introduced solely to hold stats (a repo-tree check).

### REQ-F1.2 — `statusline` notification channel [test + manual]

`[test]`: a fixture asserts `notification_channel: statusline` resolves through the overlay layers
and invokes the rendering function with the current stats. `[manual]`: a visual check confirms the
rendered line actually appears correctly at the bottom of a real Claude Code terminal.

### REQ-F1.3 — Operator kill-switch [test]

A fixture sets the kill-switch knob and asserts every daemon mechanism this bundle introduces
(Tasks 2–7, plus the proactive gate / degrade ladder / credit-continuation of Tasks 9, 10, 11, and
the frozen-session check, reminder and restart of Tasks 18 and 19)
short-circuits without acting — the ladder reverting to the `normal` policy; a fixture with the knob
unset asserts normal operation.

### REQ-F1.4 — Audit trail for autonomous daemon actions [test]

A fixture triggers a daemon action (a cleanup, a restart, a throttle engagement) and
asserts a corresponding audit-trail entry exists, naming the trigger and reasoning, queryable by
mechanism and time range.

## REQ-G — Fleet coordination floor

### REQ-G1.1 — Tower non-authoring boundary [design-level + manual]

`[design-level]`: verified by the existence of the doctrine statement (Task 1) citing this
requirement. `[manual]`: a drill session presents a tower with a loose "can we just tweak this"
request against a rationale-documented decision and confirms it routes the request as a
Needs-human-judgment fork or delegates it as a worker chore, rather than editing directly —
reproducing and closing the `2026-07-10` incident this requirement was mined from.

### REQ-G1.2 — No-LLM-daemon-mechanics invariant [test + design-level]

`[test]`: for each daemon mechanism this bundle introduces (Tasks 2–7, plus the proactive
gate/ladder and credit-continuation of Tasks 9, 10, 11, and the frozen-session mechanism of Tasks 16
to 19), a fixture stubs the Anthropic client and
asserts zero invocations during the mechanism's execution. `[design-level]`: verified by the
existence of the doctrine statement (Task 1).

### REQ-G1.3 — Multi-tower coordination via the existing lock [test]

A concurrency fixture with two simulated towers asserts their daemon actions serialize through
`orchestration-concurrency`'s existing advisory lock, and asserts no new lock file or primitive is
created.

### REQ-G1.4 — Session-per-tower isolation [test]

A fixture asserts a fresh tower launch creates its own session/isolation unit and does not create
a window inside a pre-existing, unrelated tmux session.

### REQ-G1.5 — Every new knob resolves through the existing overlay mechanism [test]

A parametrized test over every config knob this bundle introduces asserts each resolves through
`config-get.sh` with the same four-layer precedence and by-layer malformed-value policy
`review_sequence` already has, and asserts `check-options-reference.sh` passes for each.

## REQ-H — Restart of a frozen session

The stand-in session used below is a small program that speaks the stream-json frames, ticks like a
real session while healthy, and stops using processor time on command.

### REQ-H1.1 — All of the evidence, or nothing [test]

A frozen stand-in that meets every condition is restarted. One fixture per condition breaks that
condition alone and asserts no restart and discarded evidence. A further set breaks each condition
between the deciding check and the stop, and asserts that the reading under the lock catches it. A
stand-in that shows processor time after the reminder and then falls silent again in the same turn
is left running; one whose second span was void because the host slept is judged by a new span under
the same reminder. An idle stand-in whose stream ends in the harness's own events is not in a turn,
nor is one resumed after a freeze that has read nothing yet.
The classifier still returns one of its five states for the frozen stand-in.

### REQ-H1.2 — Covered sessions [test]

A table-driven fixture gives one frozen stand-in per row of D-37's table and asserts that only the
covered rows are ever reminded or restarted. A missing owner, start time, session id, directory or
launch setting, and an unreadable kind, each leave the session alone.

### REQ-H1.3 — The reminder and its receipt [test]

Asserts the exact fixed text, one sending per turn, no sending before the first span is complete,
and "unread" from the receipt of that message's id only: a receipt for another message does not
count as reading it, and another unread message does not replace it. With an input pipe too full for
the reminder nothing is written, the pipe stays usable, and the owner is told. A pass killed between
recording the reminder and sending it leaves the session alone for that turn, and the owner is told. A healthy stand-in
that reads the reminder with a question open asks the question again.

### REQ-H1.4 — Processor time [test + manual]

`[test]`: on Linux and macOS, a blocked process reads `none`; one that wakes once a second, one with
a working child, and one that started and collected a short child read `some`; a rise at a check in
the middle of the span voids it; a span set shorter than the floor is refused. `[manual]`: the Task
16 measurement on real sessions: waiting for a long answer, running a slow test, waiting for the
network, idle overnight.

### REQ-H1.5 — Void spans and a second silent session [test]

One fixture per void case (changed set, reused id, unreadable value, silent control, late check,
clock step, pause in between, stopped, traced and uninterruptible process) asserts `unknown` and no
act. The control is read from the tick process: a frozen stand-in whose supervisor is silent with it
still gives a valid span. Two stand-ins, frozen together or minutes apart, give one notice and no
reminder or restart, and both stay excluded; a third that freezes later, after the notice, is judged
by itself, and so is one beside a session that was silent long before or one that cannot be read.

### REQ-H1.6 — Never while waiting [test]

One fixture per wait, each on a stand-in that is otherwise frozen: a permission prompt, a question,
a request of a kind the script does not know, a spooled request, a question open in the core's store,
an answer sent and not yet taken in, one that store holds undelivered and one it delivered and does
not show as read, both also with an event of the session since, each recorded wait, a turn ended with
and without a question, an open decision-queue item, a
usage limit, an engaged throttle, a launch, a handover and a retire in progress, a foreground
command, a background command, a process that was not there at the start, one that a check saw and
whose parent has exited, an open subagent call, an open tool-server call, an unread message from
another session, messages held back after a restart, and a restart that is still open. Each asserts
no reminder and no restart, and so does each state made unreadable. With no core store on the host, a
frozen stand-in is still found.

### REQ-H1.7 — What is kept [test]

Before and after a restart the fixture compares the session id, the conversation file's beginning,
the head, the index, staged, unstaged and untracked files, the launch record and its owner. Each
difference injected between stop and resume is reported by name, changes nothing and holds back the
messages until the named command releases them; a refreshed index with the same entries is no
difference. The session id is read from the first event after the fixed message. An instruction with
a receipt but missing from the conversation file is sent again; one the file shows as read, without a
receipt, is not, nor is one the session reads between the last check and its end. A copy recorded
but not known to be sent is not sent again, nor is its original at a second restart, and the operator
is told of it once; no notice or audit line holds an instruction's text, only its id and the place the
text is kept. Each record that cannot be taken, a
file that lacks the launch message, and one that leaves it open whether it holds an instruction
refuse before the stop.

### REQ-H1.8 — One restart path, as launched [test + design-level]

`[test]`: profile, permission policy, sandbox, opt-ins, model, effort, further launch arguments and
the registered owner are the same after the restart, and a profile or policy with changed content, a
changed sandbox, a permission rule, default mode, hook, sandbox setting, plugin or tool server
changed in another Claude settings file or in the project's tool-server file, a hook, hook script,
tool server or tool approval changed in another enabled plugin, a changed planwright script that judges a permission or hook registry,
another Claude configuration folder or model address in the resuming program, or a launch argument
that was not recorded leaves the session running with a notice; the launch record holds no such
address or path in clear;
the fixed message comes first, then, once it was read, the unread instructions, whole, once each and
in order, without the reminder and with their overrides, and no unread report follows, not even when
the pass dies after the fixed message; a `steer`, launch, `recover` or `relaunch` from another caller
during the stop, the resume, the wait for that message or a half-way state is refused with nothing
written; the restarted stand-in still runs after the watch loop that restarted it was stopped; a
pending prompt is untouched; no commit,
branch, worktree or forge call is made. `[design-level]`: no other script stops and resumes a live
session.

### REQ-H1.9 — Logging only, the period, and who turns it on [test + manual]

`[test]`: the shipped default is `log`, which sends nothing and signals nothing; a record is
followed until it is wrong or undecided, and one with no end yet is shown as open; the period closes
only with its days, its sessions and its
test session, starts again on a wrong record or a changed check, and is raised at twice its length;
time with the setting `off`, the layer paused or no check running adds no day and starts nothing
again, and days without a check, unless the setting is `off`, still count toward the raise; an unreadable record is an open period;
`on` is refused from a repository's layer, and one set before the period closed or before the checks
changed stays `log` until it is set again, as does one read when a new Claude Code version is first
seen, with one notice naming the limits to check and the period still closed; every turn of the setting is recorded and reported.
`[manual]`: the real period of Task 20.

### REQ-H1.10 — Two in a row [test]

Two restarts with no finished turn give one notice at the second and no third reminder or restart,
whether the session froze again or a resume failed; a restarted stand-in that never reads the fixed
message gives one notice naming the unsent instructions, and no restart; a finished turn sets the
count to zero and withdraws the notice; a turn that ended on an error, or that only answered the
fixed message, does not; each restart is reported to the owner, or to the operator when the owner is
no longer live; a cleared count allows a restart; an
unreadable count prevents one; the crash count is unchanged, and a worker disabled by it is not
restarted.

### REQ-H1.11 — Races, half-way failure, pause and audit [test]

Two passes at once make one restart. A session that ends before the stop stays ended, and
its unread instructions are reported as unread. A stop that
ends only part of the session, a failed resume, a pass killed between stop and resume and one killed
between resume and fixed message each give one notice, naming the unsent instructions, and no retry; the
command it names finishes the restart from each of these states, as launched, and so it does for a
session that never read the fixed message, and after the command itself was cut off. A session that
read the message between the notice and the command is not ended. In none of them does the rung
report an instruction as
unread. With a profile changed after the stop the command ends nothing and names the difference and
the second command. That one is run in each of these states and while messages are held back: it
ends nothing, opens `steer` again, prints the unsent instructions, names apart one that a running
stand-in was sent and has not been seen to read, a settled receipt included; a later restart that
finds that one unread names it in its report, and no later pass or restart sends any of them. A stand-in that ends, loses its input
channel or fills it between the fixed message and the last instruction gives the same notice, and
finishing resumes it, with the fixed message anew, once it has ended, and an instruction the
conversation file holds from before is not sent again; on one that still runs it ends nothing and
sends the rest or, where it cannot, says why and names giving up. No pass sends the rest between the
notice and the finishing; after a finishing cut off behind the fixed message the next pass does. A
finishing killed during its stop or before its fixed message, one whose stop fails, and a stand-in that never reads the
message of a finishing, each give a new notice, once, and finishing works again after it. One that a
partial stop left suspended is continued, and giving up right after a finishing killed during its
stop leaves none suspended. What a stand-in changed itself after the fixed message is no difference
when finishing resumes it, nor when a first finishing was cut off before its fixed message and a
second one resumes it. With a pass killed before its stop and the supervisor ended by itself after
that, finishing restarts the frozen stand-in. A stand-in that a partial stop left
working, with an event since the record before the stop or, its supervisor ended, a new entry in the conversation file, is not ended by finishing, which names giving
up. Finishing, giving up and releasing, run a second time or
after the restart was finished or given up and the session resumed by hand, change nothing, and a
second finishing does not end the session the first one has just resumed; two of
them at once make one act. Each command a person runs refuses a call from inside
a session and from a pass. A pass killed before any process ended, before or after it settled the
receipts or while the stop had the processes suspended, leaves the session running, `steer` open and
the receipts put back, also with the layer paused since; when the stop had begun, as with a stop
that ended nothing, there is one notice and no second try in that turn; when it had not begun, a
later check restarts the session. One whose process ends right after it is continued, or by
itself before the next pass reads it, is told as half-way, while the end of one of the tick's short-lived helpers changes nothing. A pass killed after the
fixed message, or between two instructions, leaves the rest to the next pass, and each arrives once; so does one that is still
unread at a second restart. The pause switch set before the
reminder and before the stop prevents each; set after the stop, the resume, the checks and the
messages finish, and a half-way restart is told, with the setting turned to `off` as well. Each act,
refusal, finishing and giving up has its audit line, and a first line that cannot be written prevents the restart.

## Changelog

- 2026-07-14 — Initial draft.
- 2026-07-14 — Kickoff walkthrough: added the REQ-A1.9 entry (tower crash-loop backoff/disable).
- 2026-07-20 — Resource-governance extension: added verification entries for REQ-E1.5–REQ-E1.10
  (proactive `/usage` parse + degradation, configurable dispatch gate, reactive backstop
  composition, overlay-configurable/default-preserving selection policy, per-model caps/shares,
  capability-not-safety degrade ladder); marked the REQ-E1.3 entry superseded by REQ-E1.7 (same
  fixture, unchanged mechanism).
- 2026-07-20 — Extension-delta kickoff walkthrough: E1.5 now `[test + manual]` (two-window parse,
  adversarial control-byte fixture, sustained-loss surface, plus a manual `/usage` format-drift
  check like REQ-C1.1); E1.6 pins the window→rung ladder with the session cap; E1.9 reframed to
  per-tier global-usage thresholds; E1.10 pins hysteresis, the unavailable-hold→decay, the
  reservation exemption, and kill-switch revert; added a REQ-E1.11 entry (credit-continuation
  decline-by-default). Extended the REQ-F1.3 (kill-switch) and REQ-G1.2 (no-LLM) enumerations from
  "Tasks 2–7" to include Tasks 9, 10, 11.
- 2026-12-25 — Frozen-session restart extension: added entries for REQ-A1.10, REQ-A1.11 and REQ-H1.1
  to REQ-H1.11; marked the REQ-A1.3 and REQ-A1.7 entries superseded (their fixtures are reused);
  extended the REQ-F1.3 and REQ-G1.2 enumerations with the new tasks.
