#!/bin/sh
# fleet-streamjson.sh — the stream-json-persistent supervisor primitive
# (execution-backends Task 4; D-4, D-5 · REQ-A1.3, REQ-A1.9, REQ-E1.1,
# REQ-E1.2, REQ-E1.3, REQ-E1.4, REQ-E1.5). The close verb and the single-
# initiator elections on `launch` and `recover` come from a later bundle
# (fleet-lifecycle-closure D-3, D-10 · REQ-B1.1–B1.4, REQ-B1.7), whose own
# REQ-A1.3 is a different requirement from the one cited above; qualify the
# bundle when citing either.
#
# WHAT THIS IS (D-5). A supervisor process owns a stream-json worker's stdio:
# it launches the worker (`claude -p --input-format stream-json
# --output-format stream-json --verbose --replay-user-messages
# --permission-prompt-tool stdio
# --settings <config/<profile>-settings.json> --name <worker>`, the profile
# worker by default, with PLANWRIGHT_MESSAGING_INBOUND=accept,
# PLANWRIGHT_SESSION_BACKEND=stream-json (the background-job guard's key) and, for a
# worker, the worker identity exported, so its hooks write attention rows and
# register its session name (fleet-messaging D-8, D-19), and the dispatcher's
# tower identity cleared once the dispatch is registered; a handle outside
# the relay's stream-json-persistent grammar, which names the session, is
# refused; non-`--bare` pinned per
# D-12/REQ-A1.5, and the settings fragment pinned per fleet-autonomy
# D-19/REQ-E1.4. Pinning means never passing `--bare`, always passing the
# fragment under the root the core root chain names (fleet-launch-profile.sh),
# and REFUSING a caller-supplied `--bare`,
# `--settings`, or `--name`. `launch --profile <kind>` picks another of the
# shipped fragments by kind (tower or mission-control, for the sessions
# scripts/mission-control-launch.sh starts), resolved the same way and
# recorded so a recover relaunches under it; a path is never accepted. The
# fragment is the mode source:
# Claude Code honors a `defaultMode` of auto from the operator's own user
# settings, so a worker launched without a readable fragment inherits the LLM
# approval classifier in place of the human-reviewed allowlist, and the stdio
# prompt tool never fires under it. A missing or unreadable fragment therefore
# refuses the launch instead of degrading.
#
# The supervisor captures every event line, and converts the one verified
# deadlock — a `can_use_tool` control_request pends forever if unanswered — into the
# existing attention-store discipline: every receipt writes a decision-queue
# item (an attention-store `decide` row; the store IS the queue, no new
# surface, per the kickoff resolution of D-5) plus a durable journal record a
# scan-based pending-age alarm reads. AskUserQuestion control_requests map
# 1:1 onto queue items with the same alarm coupling (REQ-E1.2; on the wire an
# AskUserQuestion surfaces as a can_use_tool control_request whose tool_name
# is AskUserQuestion — verified against CLI v2.1.218). NO code path here
# auto-answers a control_request: the only control_response writer is the
# `answer` subcommand, which requires an operator-recorded answer as input
# (D-5's rejected-alternative: no second approval engine in the supervisor).
#
# THE RUNTIME SURFACE. Per-worker state lives OUTSIDE every checkout, under
# the cross-spec fleet home (fleet-state.sh root; PLANWRIGHT_FLEET_STATE_DIR
# is the operator/test override): <home>/streamjson/<worker>/ holding
#   events.jsonl     the event-stream capture (append-only; worker-authored
#                    conversation content — sensitive by default)
#   stderr.log       worker stderr capture
#   session          the persisted session_id (from the system:init event)
#   journal          durable receipt journal, one tab-separated row per
#                    control_request: id kind received-epoch state [epoch]
#                    kind ∈ permission|question; state ∈ pending|answered|
#                    undeliverable (the REQ-E1.5 durable receipt)
#   req-<id>.json    the raw control_request envelope (answer composition)
#   in.fifo/out.fifo the stdio channels the supervisor owns
#   ratelimit        the newest rate-limit frame's readings, as
#                    scripts/claude-frames.sh persist stores them
#   result           the run outcome, one tab-separated row:
#                    result <subtype> <epoch> [is_error [cause]]
#                    | exit <rc> <epoch> [true <cause>]
#                    is_error ∈ true|false, absent on records written before
#                    the field existed (read as false). When it is true, cause
#                    is how the run died, as scripts/worker-death.sh read it
#                    from the stream: `limited=<vendor>` or `cause=<token>`;
#                    an exit row carries the pair only when the stream showed
#                    an API error, or as `true cause=hook-missing` or
#                    `true cause=plugin-missing` when the supervisor stopped a
#                    session running without planwright (hook-heartbeat below),
#                    or as `true cause=no-init` when neither of a launch's two
#                    attempts started (A START THAT HANGS below).
#                    Newline-terminated:
#                    the terminator is what says the writer finished, so a row
#                    without one is a write in flight, never a completion.
#   hook-heartbeat   touched by the session's planwright PreToolUse hook
#                    (scripts/hook-heartbeat.sh, told the path through
#                    PLANWRIGHT_HOOK_HEARTBEAT); absent at the session's first
#                    tool call, the run is stopped, its result row carrying
#                    cause=hook-missing. Cleared at each run's start.
#   supervisor.pid / worker.pid / recover.lock / journal.lock / launch.lock
#   supervisor.start / worker.start  when each recorded process began, so a
#                    pid the host reissued to another process reads dead
#   scope            the dispatch scope, when the launch supplied one
#   cwd              the directory a fresh launch started the worker in,
#                    where `relaunch` resumes it
#   tier_key / tier_unit  the allocation key and unit a launch's --tier-key
#                    and --tier-unit named, which `relaunch` resolves at
#   parent           the session a fresh launch was made from inside (its
#                    PLANWRIGHT_WORKER_HANDLE, else its
#                    PLANWRIGHT_SESSION_HANDLE), which mission control's
#                    keeper may route this session's prompts by and its
#                    launcher's `adopt` checks; absent otherwise, and kept
#                    by a recover
#   planwright-opt-in.<blob id>  the opt-ins a launch was given, one
#                    `<key>=<value>` line each (mise_task_edit=1 for
#                    --mise-task-edit, lefthook_edit=1 for --lefthook-edit,
#                    spec_branch=<branch> for --spec-branch,
#                    launcher=mission-control for --launcher), which a recover
#                    and a relaunch read back; absent when it was given none
#                    (see OPT_IN_PREFIX)
#   worker-settings.json  the per-launch settings profile of an opted-in
#                    worker (scripts/worker-settings-generate.sh), rewritten
#                    by every launch, recover and relaunch of it
#   tier_model / tier_effort / tier_reserved  a launch's per-launch tier
#                    choice, which `relaunch` hands back as an override
#   relaunch.lock    a relaunch's election, outside the release set
#   launch-record / launch-message / runs / kept/ / steers-read /
#   steers-settled / restart / restart.d/  what a session can be brought back
#                    by as it was launched (scripts/fleet-relaunch-lib.sh)
#   scratch-root     the scratch root the launch handed the worker as its
#                    TMPDIR: its own (scripts/fleet-scratch.sh), or for a
#                    worker launched before roots were per session the
#                    worktree's; only a final close removes it (scripts/
#                    fleet-stop-lib.sh, stop_scratch_root_release)
#   alarmed-<id>     the mark of a request whose overdue push has been made,
#                    until the journal no longer reads it pending
#   steers / steer-acks  the steer receipts, and `<epoch>\t<uuid>` per user
#                    frame the session replayed as read
#   replay-since     the epoch of the first supervisor whose session replays;
#                    older steers are never judged unread
#   steer-lost-<id>  the mark of a steer reported unread
#   steer-pushed-<id>  a refused report's push already made, until a retry
#                    lands the item
#   unregistered-announced  the session-keeper's claim that its one-time
#                    event about a worker with no launcher row was raised
#                    (scripts/mc-keeper.sh announce_once); `.claim.*` its
#                    staging temp
#   unowned-announced.<id>  the session-keeper's claim that request <id>
#                    was raised as unowned, while it stays pending
#   arrival.lock     the place of the one prompt arrival waiting for the
#                    program's arrivals lock (scripts/mc-keeper.sh arrival)
#   supervisor.log   the detached supervisor's own stderr, and that of the
#                    prompt arrivals it starts
#   .init.?????? / .frame.* / .journal.* / .session.* / .pid.* / .ratelimit.* /
#   .launch-args.* / .launch-record.* / .restart.*
#                    staging beside the target
#   .init.sending    the launch message is still being written into in.fifo;
#                    an answer or a steer waits for it. A worker launched
#                    before this record existed has none, which reads as written
#   .init.waiting    the session has not written its init event yet. Renamed to
#                    .init.started when it does, or to .init.expired when its
#                    time is up, until the attempt is retried or given up
#   .init.queue      the steers sent while .init.waiting stood, which a retry
#                    sends again after the launch message
#   failed-start.<epoch>-<attempt>.events.jsonl / .stderr.log  what an attempt
#                    that never started wrote, the newest few attempts kept
#   input-cut        a frame was cut short in in.fifo, so nothing more is
#                    written to this worker; cleared only where a launch,
#                    recover or relaunch gives the next process a fresh pipe
#   .frame.send.*.w  a frame is going out. Found by the next send, which holds
#                    the lock, it is a send killed outright: a cut frame too
#   deferred-<id>    a receipt the journal lock refused, until it is journaled
#   .deferred.*      its staging temp
#   undrained-<id>   a spooled receipt whose journal write failed, set aside
#                    until `recover` re-queues it
#   attention.dirty  the queue row may not match the journal; the tick re-syncs
#   attention.dirty.<pid>  a publish in flight, until its writer confirms it
#   *.lock#*         a lock break's claim, or an aside, a crashed caller left
#   *.broken.*       residue of the retired `mkdir` lock's own stale break
# Which of these a close releases is not a property of their order here: the
# release set is `release_classes` and the globs each class names, and the
# entries above are listed by what they hold, not by who removes them.
# Placing the capture under the fleet home is the strongest reading of the
# Task 4 "gitignored location outside committed paths" clause: it sits
# outside every checkout, so it cannot be committed even by force-add. The
# secret-scan surface (mise scan:secrets, committed files only) therefore
# definitionally excludes it; docs/fleet.md names the location and that
# exclusion explicitly (the "named in the secret-scan surface" clause).
#
# CRASH WINDOWS (REQ-E1.5). Receipt state is the on-disk journal, written
# BEFORE the attention upsert, so a supervisor kill loses no receipt; a receipt
# the journal lock refused is on disk as its spool until it is journaled. The
# pending-age alarm is scan-based over that journal (`alarm-scan`), so it is
# re-armed after `--resume` by construction — no in-memory timer to lose.
# Duplicate delivery of a request id (same run, or re-issued across the
# resume boundary) deduplicates on request identity: a journaled id is never
# journaled or queued twice. Recovery (`recover`) has a single initiator —
# an election on the shared lock primitive (scripts/lock-lib.sh), one atomic
# symlink create — and checks the orphaned worker's liveness
# before `--resume`; a failed resume surfaces as a halt of this unit
# (attention item + distinct exit code), never a silent loss. A
# `can_use_tool` arriving in the supervisor-down window is covered after
# recovery: the resumed session re-surfaces the pending ask and the new
# supervisor journals it (same id → dedup keeps the single item).
#
# ANSWER DELIVERY (REQ-E1.4). `answer` delivers the operator's recorded
# answer as the control_response to the pending control_request, serialized
# under the journal lock (one fifo writer at a time). An answer that can no
# longer be delivered — dead supervisor/worker channel, unknown or already-
# settled request — marks the journal row undeliverable and writes a visible
# attention item naming it: never a silent drop, never a silent re-apply to
# a different request. An answer whose frame fails frame_check writes nothing
# and leaves the request pending (exit 2), so a corrected answer can land. So
# does one whose worker is alive but whose input pipe no process holds open
# for reading: the open
# is given up after fleet_input_write_timeout_seconds, the lock released, exit
# 4, rather than blocking with the lock held and every later answer refused.
# Once open, the frame is written whole, in writes small enough for a macOS
# pipe to wake its reader (frame_copy), and gets 60 seconds past the open's
# bound. A worker that has not drained it by then has stopped reading: the
# send is ended, which may leave the frame half written, so the request reads
# undeliverable (exit 3), the lock is released, and nothing more is written to
# that worker (exit 4, nothing written) until a `stop` and a `recover` give it
# a fresh pipe. An answer sent while the launch message is still being written
# waits for it within fleet_input_write_timeout_seconds, then exits 4 with
# nothing written; the launch message itself has no bound of its own, since a
# worker may be slow to start, and its writer ends with the worker, or with an
# attempt that never starts (below). A signal to the
# verb's process group (^C, a terminal hangup, kill -- -PGID) during the send
# ends the verb with the signal's code only once what the frame did is
# recorded: before the frame begins, nothing is written and the request stays
# pending; mid-frame, the frame finishes and the request reads answered. A
# signal to the verb alone takes effect once the send settles, each part within
# its bound. The frame may still go out.
#
# A START THAT HANGS. A session writes its init event once it has read its
# first message. One given a launch message that has written none
# PLANWRIGHT_STREAMJSON_INIT_BOUND seconds after its start (default 600) is
# ended with the processes that descend from it, the message's writer and the
# tick, and nothing else. A process whose parent has already exited is not
# found, as with a stop. What it wrote is kept as failed-start.*, and the supervisor
# starts the session once more, itself: it stays up throughout, so a launch or
# a recover is refused meanwhile as over any live worker, and a stop ends the
# retry with it. The new session gets the launch message whole, then the steers
# sent during the wait; an answer or a steer sent while the attempt is being
# replaced is exit 4 with nothing written. A retry that writes no init event
# either, whether it hangs or ends by itself, or that cannot be started, ends
# the launch: the run's record reads cause=no-init, no pid file is left, and
# one attention item says where the logs are and whether a steer has to be sent
# again. An attempt that cannot be ended with all of those is not retried. A
# first attempt that ends by itself is an exit like any other. A resumed
# session is sent no message, so its init event is not waited for.
#
# THE CLOSE (`stop`). The release set is the runtime a worker acquires:
# its process tree, the locks it holds, its scratch temp, and its attention
# record. The tmux-window class is named here rather than left silently absent,
# per the floor's declare-every-class rule: it is not acquired by this rung at
# all — a stream-json worker is a detached supervisor/worker pair with no
# window. The dispatch registry record is written at launch and is NOT released
# here: it is fleet-wide inventory rather than this worker's runtime. The
# periodic sweep's registry reconcile retires it, marked closed, once the
# worker has positive death evidence (`scripts/fleet-registry-reconcile.sh`).
# The worktree, the branch, and the unit's fence are never touched: the
# release set is exactly the reproducible resources, and the worktree is the
# one holding work that cannot be recovered. No audit record is
# written either — the reap path that needs one owns it, so that an autonomous
# close writes exactly one record rather than two.
#
# Process matching keys on the worker's STATE-DIRECTORY path and on the pids
# that directory records, never on a process name or command pattern: an
# operator's own `claude` session shares this worker's command shape exactly,
# so a name match would kill it. The path match is anchored on the supervisor's
# own `_supervise <worker> <dir>` argv, not on a bare search for the directory,
# which would also match a sibling worker whose handle this one prefixes and
# any process merely naming the directory (the supervisor's own escalation
# tick, `_tick <worker> <dir> ...`, is one, and is reached only as the
# supervisor's child). SIGTERM first, SIGKILL after a bounded grace, because
# children do not reliably die with a parent SIGTERM.
#
# A release that cannot complete is reported as partial with the classes still
# held, never as success, so a tower can tell a closed worker from one that
# left residue. A process class that stays held ends the walk: breaking the
# locks and deleting the stdio fifos of a worker that is demonstrably still
# running would leave it alive with no channel to answer it on. Re-invocation
# is idempotent over the RELEASE SET rather than the invocation: a stop takes
# exactly the classes still held, so a repeat against a fully released worker
# reports `already-closed` and signals nothing, while a repeat after a partial
# close retries only what remains.
#
# COMPLETION / LIVENESS. This backend's completion/liveness source is the
# supervisor plus the event stream (the sibling of Task 3's completion
# signal): `status` reports completed from the captured result event, `ended`
# when that event flagged is_error (the turn completed, the run did not),
# `limited` when the error was a vendor limit (the unit is then held and the
# dispatch throttle engaged, scripts/worker-death.sh), and
# dead only on positive evidence (fleet-death-evidence.sh `process <pid>`
# verdicts for both recorded pids) — silence is never death.
#
# Launch input hygiene (REQ-A1.9): the prompt is read from a FILE and
# JSON-encoded by awk into the initial stream-json user message written to
# the worker's stdin — data on a pipe, never text interpolated into a shell
# command line. The claude argv is assembled as argv, never spliced.
#
# Usage:
#   fleet-streamjson.sh launch <worker> <scope> --prompt-file <file>
#       [--profile worker|tower|mission-control] [--mc-token <token>]
#       [--tier-key <key>] [--tier-unit <unit>]
#       [--tier-model <alias>] [--tier-effort <level>] [--tier-reserved]
#       [--cwd <dir>] [--mise-task-edit] [--lefthook-edit] [--spec-branch <branch>]
#       [--launcher mission-control] [--foreground] [-- <extra claude args>...]
#       Launch a worker under a supervisor, under the settings fragment of
#       --profile (default worker). --mise-task-edit (worker profile only,
#       off by default, recorded for a recover) opts the worker in to editing
#       the mise task files inside its own worktree: the launch passes a
#       profile generated for it (scripts/worker-settings-generate.sh) and the
#       session record carries mise_task_edit=1 for the command guard
#       (docs/permission-matcher-model.md, "The mise task-file opt-in").
#       --lefthook-edit is the same for the lefthook config names
#       (lefthook.<ext>, lefthook/): it records lefthook_edit=1 and
#       composes with --mise-task-edit ("The lefthook config opt-in").
#       --spec-branch (worker profile only, recorded for a recover) names the
#       spec PR branch the session record carries as spec_branch for the policy
#       guard (docs/permission-matcher-model.md, "The spec-branch launch
#       record"). --launcher mission-control (worker profile only, recorded
#       for a recover) names mission control as the launcher in the session
#       record, which the draft-branch rewrite needs.
#       --tier-key and --tier-unit record the
#       allocation key and unit the caller resolved the tier in the extra
#       args at, for `relaunch` to re-resolve it; --tier-model, --tier-effort and
#       --tier-reserved record a per-launch tier choice and reservation the
#       same way, which a relaunch hands back to the allocator as an override.
#       --mc-token is the mission-control
#       launcher's row token, exported into a mission-control session only;
#       none is taken from the environment. Detached by default (prints
#       `launched <worker> dir <dir>`, which says the supervisor is up, not
#       that the session started: see A START THAT HANGS); --foreground runs
#       the supervisor loop in this process (fixtures; returns the worker's
#       exit code). A
#       caller-supplied `--bare` (or `-b`) in the extra args is refused
#       (exit 2): the non-bare pin is structural. So are `--bare=…`,
#       `--safe-mode` (either spelling) and a true CLAUDE_CODE_SIMPLE or
#       CLAUDE_CODE_SAFE_MODE in the environment, through the dispatch-env
#       wrapper's --check, before anything registers. Single-initiator: a launch
#       already in flight for this worker, or any process this worker's state
#       still records as alive, is refused (exit 3) rather than allowed to
#       orphan the first one. That second arm covers a live worker under a
#       dead supervisor, which wants `recover` rather than a second `launch`.
#   fleet-streamjson.sh answer <worker> <request-id>
#       (--response-file <file> | --allow | --deny [--message <text>])
#       [--takeover]
#       Deliver the recorded answer for a pending request. --allow composes
#       behavior=allow with updatedInput sliced from the stored envelope;
#       --deny composes behavior=deny; its message is never empty (a bare
#       --deny, or a blank --message, sends a default reason, because the API
#       rejects an empty deny and the worker dies); --response-file
#       supplies the full response body (AskUserQuestion answers use this):
#       {"behavior":"allow","updatedInput":{...the tool input...}} or
#       {"behavior":"deny","message":"..."}, one JSON object on one line with
#       no raw control byte (TAB and DEL included, so escape them), 64 KiB at
#       most; a body whose top level has no behavior of allow or deny (a bare
#       tool input) is refused (exit 2); a deny body whose message
#       holds nothing but whitespace or control bytes, written raw or as
#       escapes, or that has no message, is refused. The worker's owner is the
#       session its launch registered (`pending` shows it); an answer from a
#       session whose $PLANWRIGHT_TOWER_ID differs is refused (exit 3, nothing
#       written, the request stays pending) unless --takeover is passed. A
#       caller with no identity, or a worker with no recorded owner, is not
#       refused. A worker whose input pipe nothing opens for reading within
#       fleet_input_write_timeout_seconds is exit 4, naming the
#       worker and "input pipe has no reader": nothing written, the journal
#       lock released, the request still pending. So is one whose launch
#       message is still being written past that bound, and one whose input
#       channel an earlier cut frame lost. A worker that stops reading
#       part-way through the answer is exit 3 about a minute later, the
#       request undeliverable, the message saying the frame may be half
#       written and naming the `stop` and `recover` that bring the worker back.
#   fleet-streamjson.sh steer <worker> --message-file <file> [--retask <reason>]
#       Deliver a tower-originated message to a LIVE worker as a user turn on
#       its own stdin: the file's text, under the fixed attribution header
#       `[planwright tower relay -> <worker>]`, JSON-encoded into one user
#       frame on the fifo. This is the steer-in-flight path for this rung
#       (doctrine/inter-orchestrator-coordination.md): a real submit that
#       needs no input box, so it does not depend on a paste landing at an
#       idle prompt, and it leaves a receipt — `<dir>/steers`, one
#       `<epoch>\t<bytes>\t<file>\t<id>\t<idle|busy>` row per delivery, <id>
#       the uuid the frame carries and the last field whether the worker was
#       idle when it was sent (a result on record, or a resumed session whose
#       capture still ends at its last result) — where a pane paste leaves
#       nothing. Written is not read: the CLI reads a frame that lands
#       mid-turn only once the tool call in flight returns or the turn ends,
#       so steer says on stderr that the message is queued whenever the worker
#       was not idle. The session's replay of the frame (the launch passes
#       --replay-user-messages) lands its uuid in `<dir>/steer-acks`; a steer
#       still unread a grace (PLANWRIGHT_STREAMJSON_STEER_GRACE, default 60s)
#       after a turn ended past it, or after it was sent to an idle worker,
#       is reported once by the tick or `alarm-scan` (steer_scan), a
#       high-priority attention item and push naming the file to re-send; so
#       is any unread steer sent before one so judged, the session reading
#       frames in order. A readerless input pipe, a launch message still being
#       written and a lost input channel are exit 4, as for `answer`,
#       with nothing written; a frame cut short is exit 3. It is NOT an answer: it never composes a
#       control_response and never touches the receipt journal, so it cannot
#       settle a pending permission request (the tower may not answer those).
#       The file is data (64 KiB cap, refused whole when over, non-empty); a
#       dead channel is exit 3, never a hang. Prints `steered <worker> <bytes>`.
#       A delivered steer retires the previous turn's `result`, so the worker
#       reads running again until the new turn records its own; one delivered
#       mid-turn cannot, since that turn's `result` lands after it, and the
#       session's replay of a frame read after that `result` retires it then.
#       Like every frame written to the fifo (see frame_check), the composed
#       frame is checked before the write; a refused one is exit 2 with
#       nothing written.
#       A message shaped like a new unit of work (scripts/retask-guard.sh
#       check: a launch brief, a skill command) is refused, exit 5 with
#       nothing written, unless the launcher registers the worker as a tower,
#       orchestrator or mission-control session: new scope and each new
#       review round go to a fresh worker. --retask <reason> delivers it
#       anyway, logged as an override once delivered, with a warning on
#       stderr; an override that could not be logged is refused first, exit
#       2 with nothing written.
#   fleet-streamjson.sh recover <worker> [--cwd <dir>] [--foreground] [-- <extra args>...]
#       Single-initiator crash recovery: refuse when a recovery is already
#       in flight (exit 3) or the worker/supervisor is still alive (exit 3),
#       then relaunch with `--resume <session_id>`, in --cwd when given and
#       otherwise in the caller's directory (a session resumes only from the
#       directory it started in). A missing session halts
#       with exit 4, a failed resume with exit 5 (a launch opt-in record the
#       resume cannot trust among them: launch the worker fresh) — both surfaced as
#       attention items (the Awaiting-input halt of the affected unit; the
#       tower and other workers continue). A launch opt-in record the resume
#       cannot trust refuses the recover with exit 7: launch the worker fresh.
#       So does a last run that ended cause=hook-missing or
#       cause=plugin-missing: the resume would run without planwright again.
#       Asked first, with nothing touched: bare or safe mode in the
#       environment or the extra args (exit 2), and a missing launch
#       wrapper (exit 8).
#   fleet-streamjson.sh relaunch <worker> [--grace <secs>]
#       Move a LIVE worker onto the profile and config installed now: a plain
#       `stop` (the scratch root stays), then `recover --cwd` with the
#       directory the launch recorded in <dir>/cwd, which passes the
#       installed profile and rewrites the session record from current
#       config. The tier is re-resolved from current allocation config
#       (allocation-apply.sh plan, in that directory, at the recorded
#       --tier-key/--tier-unit, else orchestrate_dispatch under the handle)
#       and passed as `-- --model <m> --effort <e>`, a dimension resolving
#       to inherit passing nothing; no other launch-time extra arg is
#       carried over, and a tier that does not resolve is refused (exit 3). Single-initiator on <dir>/relaunch.lock, which no stop
#       breaks. Refused before the stop, with the worker left running: bare
#       or safe mode asked for in the environment, or a next start that could
#       not be recorded (exit 2); a
#       relaunch already in flight, a worker that is not running (that is
#       `recover`'s case), a lock of the release set held by a live process
#       other than the worker's own, or no recorded launch directory (exit
#       3); no usable persisted session (exit 4); and every check the
#       resumed launch makes (exit 7, 8 or 9). A partial stop is exit 6 and
#       a failed resume after the stop exit 5, each naming the recover to
#       run; any other stop failure passes its exit code through. Prints
#       `relaunched <worker> session <id>` after the two verbs' own lines.
#   fleet-streamjson.sh relaunch <worker> --as-launched [--grace <secs>]
#       Bring a live session back once what launch-record compares is the same
#       as at its launch, with every instruction it had not read, or leave it
#       running (exit 3; 2 when the restart or its next start cannot be
#       recorded, or --grace or PLANWRIGHT_RESTART_READ_SECONDS is no whole
#       number in its range; or the code of a check the plain form shares).
#       After the resume it sends one fixed message and, once the conversation file
#       holds it, the unread steers again, whole and in order. Exit 5 after the
#       stop: something differs and every message is held for `release`, or the
#       restart stands half-way; 6 a partial stop. A stop that ended nothing
#       gives its own code, 6 among them, which stderr tells apart. While a restart is open, a
#       steer, launch, recover or relaunch of anyone else is exit 3 with nothing
#       written. docs/fleet.md, "Bringing a session back as it was launched",
#       says what is compared and what each end means. Prints `relaunched
#       <worker> session <id> as-launched sent-again=<n>`.
#   fleet-streamjson.sh release <worker>
#       Send what an as-launched relaunch holds back: the fixed message, then
#       each unread instruction once and in order. A person's call, so it is
#       refused (exit 3) inside a session or without a terminal, and when
#       nothing is held. Exit 5 when they could not all be delivered, the
#       restart then half-way or held as stderr says. Prints `released <worker> sent-again=<n>`.
#   fleet-streamjson.sh alarm-scan [--now <epoch>] [--threshold <secs>] [--once]
#       [--waiting <secs>]
#       Scan every worker journal for pending items older than the
#       threshold (default 900s; PLANWRIGHT_STREAMJSON_PENDING_AGE
#       overrides, the flag wins) and escalate each to a high-priority
#       attention item + notify push. The outcome is operator escalation on
#       the attention surface — never an auto-answer, never a worker kill.
#       Prints `alarm <worker> <id> <age>` per firing. Every runtime directory
#       is scanned, whatever planwright version launched its worker. --once
#       pushes each overdue request once (the periodic form; the supervisor
#       tick shares its mark) where a plain scan pushes on every call.
#       --waiting also prints `waiting <worker> <id> <age>` for each request
#       older than that and not yet past the threshold, escalating nothing; a
#       request asked again under its own id is that old from the second ask. A
#       worker positively dead (every recorded pid dead through
#       fleet-death-evidence.sh, or no pidfile left beside a complete result
#       record, the run's recorded end) is never escalated: nobody can
#       answer what it left, so its pending receipts are closed
#       undeliverable, as a stop closes them, its request row is cleared
#       from the queue, and the scan prints `dead <worker> <settled>`. Each
#       runtime directory's unread steers are reported too (see steer),
#       journal or none, dead or alive: `steer-lost <worker> <id>`.
#   fleet-streamjson.sh stop <worker> [--grace <secs>] [--observe] [--final]
#       Close the worker: terminate its process tree and release the locks,
#       scratch temp, and attention record it holds. Prints one of
#       `stop <worker> stopped released=<classes>`,
#       `stop <worker> already-closed`, or
#       `stop <worker> partial released=<classes> held=<classes>`, whose
#       released field reads `-` when nothing was released (the other two
#       forms cannot reach that case). <secs> is the SIGTERM-to-SIGKILL grace,
#       a whole number of seconds bounded by `grace_max` and defaulting to
#       `grace_default` (scripts/fleet-stop-lib.sh, the close this rung shares
#       with the headless one); passing an out-of-range value prints both. There is no
#       zero-grace form, since SIGTERM always goes first, and a fixed settling
#       wait follows the SIGKILL.
#       An unknown handle is exit 2, not `already-closed`, so a typo never
#       reads as a successful close, and a close asked for from inside the
#       worker's own process tree is refused with exit 3 rather than attempted.
#       --final also removes, once the close completes, the worker's own
#       scratch root the launch recorded in <dir>/scratch-root: the close no
#       recover follows, and the one a reap makes (scripts/fleet-cleanup.sh
#       process). An earlier-layout worktree root another worker's runtime
#       directory also records, or that holds a session's, is left to the
#       worktree reclaim. A plain close keeps it for the recover.
#       --observe runs the same checks and probes and releases nothing, printing
#       `stop <worker> would-release=<classes>` for what a close would take now,
#       or `stop <worker> already-closed`; the periodic sweep's observing mode
#       records its would-have close from this.
#   fleet-streamjson.sh status <worker>
#       Print `status <worker> <running|awaiting-input|parked|completed|ended|
#       limited|dead|unknown> <detail>` from the recorded pids, the receipt journal and
#       the captured event stream; an `ended` or `limited` detail names the
#       recorded cause. `awaiting-input` is a live worker with a pending
#       control_request: the detail carries `pending=<n> oldest=<age>s
#       supervisor=<pid> worker=<pid>` (`oldest=unknown` when no pending row
#       has a readable epoch; a spooled receipt counts as pending), so a worker
#       that cannot proceed never reads as a healthy `running`. It outranks a
#       recorded `result`, which a persistent worker writes at the end of every
#       turn and outlives, so an earlier turn's `completed` never hides a later
#       request. `parked` is a turn that ended without the session being done:
#       its registry row records a live operator, ci or ready-flip wait
#       (`parked wait=<why> result=<subtype>`), or the turn's final text ends
#       in a question to the operator (`parked question result=<subtype>`,
#       read from the event log's last line, so it needs that line to be the
#       result). A reaper keyed on `completed` therefore never closes it. A
#       live worker whose input channel is lost (input-cut) has ` input=lost`
#       at the end of its detail, whatever the verdict.
#   fleet-streamjson.sh pending [<worker>...]
#       Read-only view of the journaled requests `status` counts (a spooled
#       receipt is counted there but listed here only once it is journaled,
#       which is also when `answer` can reach it): for every request the
#       journal still reads `pending` (no args: every worker), oldest first,
#       print `== <worker> <request-id> <tool>` (the tool name suffixed
#       `:sanitized` when it had to be altered to fit the header), then the
#       tool input behind a `| ` prefix on every line. A Bash request shows
#       its command decoded, preceded by one `+ {...}` line carrying every
#       other input field but the description when there are any; any other
#       tool shows its input JSON. Input cut at `pending_show_max` bytes gets
#       a `-- truncated ...` line; an envelope that ends early (cut at
#       `pending_read_max` or still being written) gets a
#       `-- request envelope ends early ...` line; every such notice comes
#       before the content, so a piped `head` cannot drop it; a
#       missing, symlinked or malformed envelope prints
#       `-- request envelope unreadable` in place of the input. A worker
#       positively dead (as `alarm-scan` judges it) gets a `-- worker dead`
#       line under each header, since nobody can answer its requests. A live
#       worker whose input pipe nothing opens for reading within
#       fleet_input_write_timeout_seconds gets a `-- input pipe has no reader`
#       line under each header instead, since an answer cannot reach it; the
#       probe opens the pipe for writing and closes it with nothing written,
#       and only once the capture is newer than the supervisor's pid file;
#       every worker is probed at once, under one deadline. A live worker whose
#       input channel a cut frame lost gets a `-- input channel lost` line
#       naming the way back, or, with no request to list, a warning on stderr.
#       Request content is untrusted: control bytes are stripped and the
#       prefixes keep it from forging a header. A named worker with no runtime
#       dir is a warning on stderr, and a journal or worker dir that cannot be
#       read an error there; the rest are listed all the same, and the call
#       exits 2.
#       Answers, locks and re-queues nothing; writes only the probe's own
#       open marker (`.frame.open.*` scratch, removed after) in each probed
#       worker dir. A dir that takes no marker is left unprobed, with a
#       warning on stderr naming the worker.
#
# Exit codes: 0 success; 2 usage error, refused hostile input, a launch,
#   recover or relaunch asked for in bare or safe mode, or a
#   filesystem/lock error (fail closed); 3 a semantic refusal (recovery
#   already in flight / a launch already in flight or over a live supervisor /
#   not orphaned / a close asked for from inside the worker's own process tree /
#   the answer does not apply — the undeliverable-answer arms
#   exit 3 AFTER surfacing the attention item / a relaunch refused before its
#   stop / a verb refused while a restart of the worker is not over / a release
#   that is not a person's or finds nothing held); 4 recovery halt: no usable session to resume (for a relaunch, a
#   refusal before the stop with the worker left running; for an answer or a
#   steer, instead, a worker input that can take no frame now: no reader, a
#   launch message still being written, a start being retried, or a channel an
#   earlier cut frame lost,
#   nothing written and the request left pending); 5 recovery halt:
#   the `--resume` relaunch failed (for a relaunch, after the stop; for an
#   as-launched one or a release, also messages held or not delivered); for a
#   steer, 5 is instead a message shaped like a new unit of work, refused
#   with nothing written; 6 a
#   partial close: some class of the release set is still held; 7 the
#   settings fragment of the launch's profile is missing or unreadable, or a
#   recover finds its recorded profile unreadable, unknown, or (for a
#   mission-control launch) absent, or its last run stopped for running
#   without planwright (cause=hook-missing or cause=plugin-missing), or the
#   sandbox profile applies to the launch and its launch under it was
#   refused (scripts/sandbox-launch.sh); 8 the
#   dispatch-env wrapper the launch goes through is missing or unreadable; 9
#   the launch preflight could not prove the worker's auto-approve hook will
#   approve its opening plugin-script call, or, for an opted-in launch or
#   relaunch, that its file-tool hook judges the opted-in names (see LAUNCH
#   PREFLIGHT).
#
# LAUNCH PREFLIGHT. A dispatched worker's first move is fixed and predictable:
# /execute-task resolves its doctrine by calling scripts under the planwright
# root before any task work. Twice that call fell outside what the dispatch
# plumbing approved and the worker pended on its first tool call with nothing
# to say so (2026-09-12, format-grammar task 7: the guard trusted the root the
# LAUNCHER lives in, the skill called scripts under the root Claude Code
# INSTALLED the plugin at). So before spawning a worker-profile session,
# `launch` runs the hook the worker will run (scripts/worker-command-guard.sh
# under the CLAUDE_PLUGIN_ROOT the dispatch-env wrapper exports, through that
# wrapper and so with the
# environment the worker gets) against a synthetic PreToolUse payload for
# `<root>/scripts/resolve-rule-doc.sh spec-format`, once per root the worker
# could run scripts from: this launcher's own root, that plugin root, and every
# root the scripts/resolve-installed-roots.sh beside the hook names, the ones
# its symlink rule refuses included (the hook will not trust those, so a
# worker loading its skills from one would stall). A root the
# hook does not approve refuses the launch with exit 9, naming the root and the
# command, because the worker would otherwise stall on exactly that call; a
# hook that is missing or not executable, or a proof that could not run at
# all, refuses the same way. PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT is `refuse`
# by default; =warn downgrades every approval refusal to a warning (an operator
# who intends to answer every prompt by hand); =off skips that proof; any other
# value is a usage error (exit 2). A tower or mission-control profile wires
# the tower command guard instead, so its launch runs no preflight. A launch
# or relaunch given --mise-task-edit or --lefthook-edit also proves the
# file-tool hook under that root (edit_hook_preflight): it must refuse a write
# of each opted-in name outside a scratch worktree, each with exit 0 and its one
# line of hook JSON, and pass a plain file. That proof guards containment, so
# it refuses with exit 9 whatever the knob says. An exported plugin root that
# does not resolve refuses both proofs with exit 9 (warn softening only the
# approval one): none of the worker's hooks would run.
#
# ESCALATION TICK. The pending-age alarm used to be scan-only (`alarm-scan`),
# and nothing in the fleet ran the scan, so a worker parked on an unanswerable
# request stayed a `running` worker with one pending journal row for as long as
# nobody looked. The supervisor now runs the same journal scan itself, for its
# own worker, every PLANWRIGHT_STREAMJSON_ALARM_TICK seconds (default 60): a
# receipt pending longer than PLANWRIGHT_STREAMJSON_PENDING_AGE (default 900)
# is escalated to a high-priority queue item and pushed through the notify
# seam once, on the tick that crosses the threshold, unless `alarm-scan --once`
# pushed it first (they share one mark per request). Scan-based over the
# durable journal, so it holds the same crash-window properties `alarm-scan`
# has, and still never auto-answers and never kills the worker. The same tick
# reports a steer the session never read (see steer).
#
# PROMPT ARRIVAL. A request the supervisor has just recorded is told to the
# worker's mission-control program at once (scripts/mc-keeper.sh arrival, which
# raises the pending-prompt event and relays the wake), so the program need
# not wait for its keeper's next sweep to find it. The arrival reads its gate
# and program list from the config layers every checkout shares, so the
# checkout this supervisor runs in does not decide them. A worker no program
# owns is left to that sweep, which also raises whatever an arrival that
# failed, or was cut short, leaves.
#
# POSIX sh on the macOS + Linux support bar (bash 3.2 / BSD tooling): awk,
# mkfifo, mktemp, `date +%s`, a fractional `sleep`, and — for the close —
# `kill` and a `ps -A -o pid=,ppid=,args=` whose output format is load-bearing
# (`-ww` is probed and the narrow form accepted, since BSD ps truncates argv to
# terminal width and busybox ps rejects the flag). No eval, no jq
# (REQ-K1.5); all parsed content — event lines, request ids, prompt text —
# is data, never code. Pathname expansion is disabled (set -f).
set -uf

LC_ALL=C
export LC_ALL
unset CDPATH

# The record separator for the result file, needed to anchor a field match to a
# real field boundary rather than a name prefix.
TAB=$(printf '\t')
# The record TERMINATOR. The writers below end every record with it, so its
# presence is what distinguishes a record from a snapshot of one being written.
NL=$(printf '\nx')
NL=${NL%x}
me=fleet-streamjson

# The worker binary. Tests point this at a shim; the default is the
# installed CLI (D-4: the installed `claude` CLI is the only driver, never
# SDK-as-library).
cli=${PLANWRIGHT_STREAMJSON_CLI:-claude}

# --- grammars ---------------------------------------------------------------

# What a refused scope is told it should look like: the grammar has no slash,
# so a scope that names a spec names it by the identifier, never by a path
# (other scopes, such as a flight's, name no spec). Byte-identical
# in fleet-attention.sh, fleet-liveness.sh, fleet-streamjson.sh, and
# fleet-pane-detect.sh.
SCOPE_SHAPE='a field token with no slash, such as <spec>:<id> or <spec>:task-<ids> naming the spec by its bare identifier'

# Worker/scope handle grammar, byte-identical to the Task 9 field grammar
# fleet-attention.sh enforces (REQ-A1.6): no path separators, whitespace,
# control bytes, or shell metacharacters; bare dot-runs refused; <=128 chars.
valid_field() {
  case "$1" in
    '' | *[!A-Za-z0-9._=@:-]*) return 1 ;;
    . | ..) return 1 ;;
  esac
  [ "${#1}" -le 128 ]
}

# Request-id grammar. Request ids arrive on the WORKER's output stream
# (untrusted for path purposes) and become journal keys and `req-<id>.json`
# filenames: alnum/hyphen only, must start alnum, <=64 — a traversal token,
# a dot, or a metacharacter is refused before any path use. The observed CLI
# shape is a UUID; the grammar is deliberately wider so a CLI id-format
# change does not orphan receipts, and strictly narrower than a filename.
valid_reqid() {
  case "$1" in
    '' | [!A-Za-z0-9]*) return 1 ;;
    *[!A-Za-z0-9-]*) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

# A positive-integer token (epochs, thresholds, pids): digits only, bare
# zero refused (kill -0 0 probes the whole process group — a false-alive
# hazard), no leading zero (octal hazard), <=15 digits (the sibling
# overflow guard).
valid_posnum() {
  case "$1" in
    '' | *[!0-9]* | 0*) return 1 ;;
  esac
  [ "${#1}" -le 15 ]
}

usage() {
  {
    echo "usage: fleet-streamjson.sh launch <worker> <scope> --prompt-file <file> [--profile worker|tower|mission-control] [--mc-token <token>] [--tier-key <key>] [--tier-unit <unit>] [--tier-model <alias>] [--tier-effort <level>] [--tier-reserved] [--cwd <dir>] [--mise-task-edit] [--lefthook-edit] [--spec-branch <branch>] [--launcher mission-control] [--foreground] [-- <extra args>...]"
    echo "       fleet-streamjson.sh answer <worker> <request-id> (--response-file <file> | --allow | --deny [--message <text>]) [--takeover]"
    echo "         the --response-file body is {\"behavior\":\"allow\",\"updatedInput\":{...the tool input...}} or {\"behavior\":\"deny\",\"message\":\"...\"}, on one line"
    echo "       fleet-streamjson.sh steer <worker> --message-file <file> [--retask <reason>]"
    echo "       fleet-streamjson.sh recover <worker> [--cwd <dir>] [--foreground] [-- <extra args>...]"
    echo "       fleet-streamjson.sh relaunch <worker> [--as-launched] [--grace <secs>]"
    echo "       fleet-streamjson.sh release <worker>"
    echo "       fleet-streamjson.sh alarm-scan [--now <epoch>] [--threshold <secs>] [--once] [--waiting <secs>]"
    echo "       fleet-streamjson.sh stop <worker> [--grace <secs>] [--observe] [--final]"
    echo "       fleet-streamjson.sh status <worker>"
    echo "       fleet-streamjson.sh pending [<worker>...]"
    printf '%s\n' "  <scope> is $SCOPE_SHAPE"
  } >&2
  exit 2
}

# A bare or misspelled invocation is answered from argv alone, before any
# helper is located or sourced, so nothing the install or the host is doing
# can keep it from printing the usage at once. A verb added to the dispatch at
# the end of this file must be added here too, or it is refused as unknown.
case ${1:-} in
  launch | answer | steer | recover | relaunch | release | alarm-scan | _tick | _end-attempt | stop | status | pending | _supervise | _frame-check) ;;
  *) usage ;;
esac

script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
# Absolute path to this script, so the detached-supervisor re-exec survives a
# relative invocation followed by a `--cwd` chdir (a bare `$0` would resolve
# against the new cwd and silently fail to launch).
self="$script_dir/$(basename "$0")"

# The canonical echo-discipline sanitizer (doctrine/security-posture.md),
# required readable and fail-closed when absent: worker-authored strings
# (tool names, result subtypes) are sanitized before any operator-facing
# echo or attention write.
echo_safety="$script_dir/echo-safety.sh"
if [ ! -f "$echo_safety" ] || [ ! -r "$echo_safety" ]; then
  printf '%s\n' "$me: required helper echo-safety.sh missing or not readable" >&2
  exit 2
fi
# shellcheck source=scripts/echo-safety.sh
. "$echo_safety"

# The one advisory-lock primitive (universal-binary D-11), required readable
# and fail-closed when absent for the same reason the sanitizer is: every
# election and every journal mutation below runs under it, so a missing
# library is no mutual exclusion at all rather than a degraded kind.
lock_lib="$script_dir/lock-lib.sh"
if [ ! -r "$lock_lib" ]; then
  printf '%s\n' "$me: required helper $lock_lib missing or not readable" >&2
  exit 2
fi
# shellcheck source=scripts/lock-lib.sh
. "$lock_lib"
uuid_lib="$script_dir/uuid-lib.sh"
if [ ! -r "$uuid_lib" ]; then
  printf '%s\n' "$me: required helper $uuid_lib missing or not readable" >&2
  exit 2
fi
# shellcheck source=scripts/uuid-lib.sh
. "$uuid_lib"
# What a launch and a steer keep for a restart, and the as-launched relaunch.
relaunch_lib="$script_dir/fleet-relaunch-lib.sh"
if [ ! -r "$relaunch_lib" ]; then
  printf '%s\n' "$me: required helper $relaunch_lib missing or not readable" >&2
  exit 2
fi
# shellcheck source=scripts/fleet-relaunch-lib.sh
. "$relaunch_lib"

FS="$script_dir/fleet-state.sh"
FA="$script_dir/fleet-attention.sh"
FDE="$script_dir/fleet-death-evidence.sh"
FRAMES="$script_dir/claude-frames.sh"
WDEATH="$script_dir/worker-death.sh"

now_epoch() {
  ne_v=$(date +%s)
  case $ne_v in
    '' | *[!0-9]*)
      printf '%s\n' "$me: date +%s produced no epoch" >&2
      return 1
      ;;
  esac
  printf '%s' "$ne_v"
}

# The per-worker runtime dir under the cross-spec fleet home. The home
# resolution (and its trust chain) is fleet-state.sh's — consumed, never
# re-implemented (the Task 9 discipline).
worker_dir() {
  wd_root=$(/bin/sh "$FS" root) || {
    printf '%s\n' "$me: cannot resolve the fleet home (fleet-state.sh root failed)" >&2
    return 2
  }
  printf '%s/streamjson/%s' "$wd_root" "$1"
}

# --- single-initiator locks -------------------------------------------------

# Every lock this script takes goes through the shared primitive
# (scripts/lock-lib.sh): the lock IS an atomic symlink whose target names its
# holder, and STALE MEANS THE HOLDER'S PROCESS IS ABSENT, never an age. An age
# cannot tell a crash from a `--foreground` launch legitimately holding its lock
# for the whole run, so it would break live locks under load and leave dead
# ones standing for the whole threshold. The holder's process is the evidence
# instead, for every class alike.

# lock_take <lock-path> — take a single-initiator election. 0 taken, non-zero
# refused with the lock untouched.
#
# ONE attempt, never a spin. Both callers are elections whose entire answer to a
# live holder is "someone else is already doing this" (exit 3), so waiting here
# would turn an immediate refusal into a two-minute stall. The journal lock,
# whose callers do want to wait, spins in `journal_lock` instead.
lock_take() {
  pw_lock_try "$1"
}

# lock_drop <lock-path> — release a lock this process holds. The primitive
# verifies ownership, so a holder that outlived a break of its own lock finds a
# stranger's token at the path and leaves the successor's lock alone.
lock_drop() {
  pw_lock_release "$1"
}

# write_pidfile <path> <pid> — publish a pid file the way this script publishes
# every other piece of durable state: into a temp beside the target, then
# renamed over it.
#
# A bare redirect creates the file before the write lands, and every reader of
# these files treats an empty one as "no pid recorded". In that window a launch
# reports success over a supervisor that never registered itself, the next
# launch's liveness check calls a live worker dead and starts a second
# supervisor over it, and `recover` resumes a session that is still running.
# A rename has no such window: the file is absent or complete, and absent is
# what every reader already handles.
write_pidfile() {
  wp_tmp=$(mktemp -- "${1%/*}/.pid.XXXXXX") || return 1
  printf '%s\n' "$2" >"$wp_tmp" && mv -- "$wp_tmp" "$1" && return 0
  rm -f "$wp_tmp" 2>/dev/null || :
  return 1
}

# pid_live <pid> — true when the pid names a live process, INCLUDING one this
# user may not signal. `kill -0` conflates two answers: "no such process" and
# EPERM, which means the process is alive and owned by someone else. Reading
# the second as death is how a second launch proceeds over a running worker.
# `ps -p` answers existence regardless of ownership and is consulted only after
# `kill -0` has already said no, so the common path stays fork-free.
pid_live() {
  kill -0 "$1" 2>/dev/null && return 0
  ps -p "$1" >/dev/null 2>&1 && return 0
  # procfs only where ps has no -p: elsewhere /proc/<n> also resolves a thread.
  ! ps -p "$$" >/dev/null 2>&1 && [ -d "/proc/$1" ]
}

# worker_alive <dir> — true when a pid this worker's own state records is live.
worker_alive() {
  for wa_f in supervisor.pid worker.pid; do
    wa_p=$(cat "$1/$wa_f" 2>/dev/null) || wa_p=''
    if valid_posnum "${wa_p:-}" && pidfile_live "$1" "$wa_f"; then
      return 0
    fi
  done
  return 1
}

# record_start <dir> <pidfile-name> <pid> — record when the process began,
# beside its pid file (supervisor.pid -> supervisor.start). A pid names a
# process only until the host reissues it; the start tells the two apart. No
# readable start records nothing, and the pid is then read as it always was.
record_start() {
  rs_tok=$(/bin/sh "$FDE" start "$3" 2>/dev/null) || rs_tok=''
  [ -n "$rs_tok" ] || return 0
  write_pidfile "$1/${2%.pid}.start" "$rs_tok" || return 0
}

# pid_reused <dir> <pidfile-name> <pid> — true only when the start recorded
# beside the pid file differs from the start of the process now holding that
# pid, which makes the pid a stranger's: the recorded process is gone. No
# record, or a start that cannot be read now, is not reuse.
pid_reused() {
  pr_rec=$(head -n 1 "$1/${2%.pid}.start" 2>/dev/null) || pr_rec=''
  [ -n "$pr_rec" ] || return 1
  [ "$(/bin/sh "$FDE" process "$3" "$pr_rec" 2>/dev/null)" = dead ]
}

# pidfile_live <dir> <pidfile-name> — the pid the file records names a live
# process and not a stranger that reused its number.
pidfile_live() {
  pl_p=$(cat "$1/$2" 2>/dev/null) || pl_p=''
  valid_posnum "${pl_p:-}" && pid_live "$pl_p" && ! pid_reused "$1" "$2" "$pl_p"
}

# --- journal (the REQ-E1.5 durable receipt state) ---------------------------
# One tab-separated row per request id: id kind received-epoch state [epoch].
# Mutations run under the file's own lock, and the hold is short: no shell-out
# runs inside it, the queue projection included (attention_sync says why). A
# crashed writer's lock is reclaimed on the next attempt, because the primitive
# probes the holder's process, and a live writer's is never taken out from
# under it. A receipt that meets a busy lock anyway is spooled beside the
# journal and journaled once the lock frees (receipt_defer, receipt_drain).

# ~5s of waiting, the bound this lock has always had, expressed in the
# primitive's own 0.02s tick.
journal_lock_tries=250

# journal_lock <dir> [<tries>] — take the journal lock, waiting out a busy one
# for <tries> attempts (default the full budget). 1 when it stays busy for the
# whole budget, 2 when it cannot be taken at all; either is the caller's cue to
# leave the journal alone rather than write a row it cannot vouch for.
journal_lock() {
  # Armed before the acquire, and idempotent: the verbs that reach here have no
  # handler of their own, and the two that do (`launch`, `recover`) armed this
  # same one ahead of their own election.
  pw_lock_trap_install
  jl_dir="$1/journal.lock"
  pw_lock_acquire "$jl_dir" "${2:-$journal_lock_tries}"
  jl_rc=$?
  [ "$jl_rc" -eq 0 ] && return 0
  # A budget exhausted against a live holder is the only outcome this layer has
  # anything to add to; the primitive has already said its piece about the rest.
  # Busy and broken stay apart for the callers that answer them differently
  # (receipt_record); every other caller treats any non-zero as "leave it".
  if [ "$jl_rc" -eq 1 ]; then
    [ "${2:-}" = 1 ] || printf '%s\n' "$me: journal lock busy at $jl_dir" >&2
    return 1
  fi
  return 2
}

journal_unlock() {
  lock_drop "$1/journal.lock"
}

# journal_state <dir> <id> — print the id's state field, empty when the id
# is not journaled.
journal_state() {
  [ -f "$1/journal" ] || return 0
  awk -F'\t' -v id="$2" '$1 == id { print $4; exit }' "$1/journal"
}

# journal_append <dir> <id> <kind> <epoch> — append a pending row (caller
# holds the lock and has established the id is absent). Returns non-zero on a
# write failure so the caller never proceeds to queue a request whose durable
# receipt did not land (REQ-E1.5).
journal_append() {
  printf '%s\t%s\t%s\tpending\n' "$2" "$3" "$4" >>"$1/journal"
}

# journal_set_state <dir> <id> <state> <epoch> — rewrite the id's row
# atomically (temp + rename; caller holds the lock).
journal_set_state() {
  js_tmp=$(mktemp -- "$1/.journal.XXXXXX") || return 2
  awk -F'\t' -v OFS='\t' -v id="$2" -v st="$3" -v ep="$4" \
    '$1 == id { $4 = st; $5 = ep } { print }' "$1/journal" >"$js_tmp" || {
    rm -f "$js_tmp"
    return 2
  }
  mv -- "$js_tmp" "$1/journal"
}

# journal_oldest_pending <dir> — print `<id> <kind>` for the oldest pending
# row, empty when none.
journal_oldest_pending() {
  [ -f "$1/journal" ] || return 0
  awk -F'\t' '$4 == "pending" { print $3 "\t" $1 "\t" $2 }' "$1/journal" \
    | sort -n | awk -F'\t' 'NR == 1 { print $2, $3 }'
}

# journal_pending_ids <dir> — print the id of every pending row, oldest first.
# Non-zero when the journal exists but cannot be read whole, so a caller can
# tell "nothing pending" from "could not tell".
journal_pending_ids() {
  [ -e "$1/journal" ] || [ -L "$1/journal" ] || return 0
  [ -f "$1/journal" ] || return 2
  jp_rows=$(awk -F'\t' '$4 == "pending" { print $3 "\t" NR "\t" $1 }' "$1/journal") || return 2
  [ -n "$jp_rows" ] || return 0
  jp_rows=$(printf '%s\n' "$jp_rows" | sort -t "$TAB" -k1,1n -k2,2n) || return 2
  printf '%s\n' "$jp_rows" | awk -F'\t' '{ print $3 }'
}

# --- JSON helpers (awk, no jq per REQ-K1.5) ---------------------------------

# json_escape — print stdin as a JSON string body (no surrounding quotes):
# backslash, quote, tab, and CR escaped; newlines between lines become \n;
# remaining C0 control bytes and DEL are stripped (this text is data — a stray
# control byte is dropped, never smuggled, and never emitted raw, which would
# make the frame invalid JSON the worker's parser rejects).
# Bytes >= 0x80 are kept, so raw UTF-8 (accents, em-dash, CJK, emoji) reaches
# the worker intact — JSON strings carry UTF-8 verbatim. The strip is `tr`, not
# an awk class: BSD awk (macOS) does not honour `[\000-\037\177]` as a byte
# range and strips nothing, which left raw C0 bytes in the frame there.
# Every string body the supervisor emits goes through this one escaper, so the
# prompt path and the deny-message path cannot drift apart.
json_escape() {
  tr -d '\000-\010\013\014\016-\037\177' | awk '
    # Escapes are joined in, never written as a gsub replacement: busybox awk
    # strips the backslash from every escape in one (so \" came out as a bare
    # quote), and no single spelling means the same in every awk. `&&` (the
    # match twice) is the one replacement they all agree on.
    function joined(s, sep, with,   p, n, i, o) {
      n = split(s, p, sep)
      o = p[1]
      for (i = 2; i <= n; i++) o = o with p[i]
      return o
    }
    BEGIN { bs = "\\" }
    NR > 1 { printf "\\n" }
    {
      s = $0
      gsub(/\\/, "&&", s)
      s = joined(s, "\"", bs "\"")
      s = joined(s, "\t", bs "t")
      s = joined(s, "\r", bs "r")
      printf "%s", s
    }
  '
}

# json_escape_file <file> — json_escape over a file's content.
json_escape_file() {
  json_escape <"$1"
}

# json_field <line> <key> — print the string value of the FIRST
# `"key":"value"` occurrence in the line (JSON escapes left as-is), empty
# when absent.
json_field() {
  printf '%s\n' "$1" | awk -v k="$2" '
    {
      pat = "\"" k "\":\""
      i = index($0, pat)
      if (i == 0) exit
      rest = substr($0, i + length(pat))
      out = ""
      j = 1
      while (j <= length(rest)) {
        c = substr(rest, j, 1)
        if (c == "\\") { out = out c substr(rest, j + 1, 1); j += 2; continue }
        if (c == "\"") break
        out = out c
        j++
      }
      print out
      exit
    }'
}

# json_input_object <envelope-file> — print the balanced {...} object after
# the first `"input":` in the stored control_request envelope (string-aware:
# braces inside JSON strings do not count). Empty when absent. A raw DEL,
# which JSON allows in a string and the CLI emits unescaped, comes out as
# \u007f: the same character, in the form frame_check accepts.
json_input_object() {
  awk '
    BEGIN { del = sprintf("%c", 127) }
    NR == 1 {
      i = index($0, "\"input\":")
      if (i == 0) exit
      rest = substr($0, i + 8)
      j = 1
      while (j <= length(rest) && substr(rest, j, 1) == " ") j++
      if (substr(rest, j, 1) != "{") exit
      depth = 0; instr = 0; out = ""
      for (; j <= length(rest); j++) {
        c = substr(rest, j, 1)
        if (c == del) { out = out "\\u007f"; continue }
        out = out c
        if (instr) {
          if (c == "\\") { j++; out = out substr(rest, j, 1); continue }
          if (c == "\"") instr = 0
          continue
        }
        if (c == "\"") { instr = 1; continue }
        if (c == "{") depth++
        if (c == "}") { depth--; if (depth == 0) { print out; exit } }
      }
    }' "$1"
}

# --- the fifo write discipline ----------------------------------------------

# frame_check <file> — succeed when the file holds exactly one newline-
# terminated line that parses as a JSON object; otherwise print the reason and
# fail. The worker reads its stdin one line at a time, so a frame missing its
# newline runs into whatever the supervisor writes next and the worker dies on
# the merged line; an invalid frame kills it the same way.
#
# Stricter than JSON in one respect: no raw control byte besides the
# terminator, TAB and DEL included. Every string this script composes goes
# through json_escape, which never emits one, and json_input_object escapes
# the DEL a worker's own tool input may carry, so only a caller-supplied body
# (an `--response-file`) can hold one; the byte-range test stays in `tr`, the
# one tool that honours it portably.
#
# The parse is a reduction rather than a character walk, so its cost stays
# linear in the frame instead of in the frame times its string count: each
# string, number, and literal becomes one placeholder byte, which a leftover
# quote or backslash proves was not a well-formed string, then innermost
# arrays and objects collapse to a single value until the top object is one.
# The collapse stops after 512 passes, each taking one array and one object
# level, so nesting past that is refused rather than walked. The cap sits well
# above any tool input an `--allow` splices, since a refusal there leaves the
# worker unable to proceed, and it bounds a pathological 64 KiB body to a few
# seconds (without it, about 24s under mawk).
frame_check() {
  if [ ! -f "$1" ] || [ ! -r "$1" ]; then
    echo "missing or unreadable"
    return 1
  fi
  if [ "$(tail -c 1 <"$1" | wc -l | tr -d ' ')" != 1 ]; then
    echo "unterminated (no trailing newline)"
    return 1
  fi
  if [ "$(wc -l <"$1" | tr -d ' ')" != 1 ]; then
    echo "multi-line (one frame per write)"
    return 1
  fi
  if [ "$(tr -d '\000-\011\013-\037\177' <"$1" | wc -c | tr -d ' ')" != "$(wc -c <"$1" | tr -d ' ')" ]; then
    echo "raw control byte"
    return 1
  fi
  if ! awk '
    BEGIN {
      S = sprintf("%c", 1); N = sprintf("%c", 2); K = sprintf("%c", 3); C = sprintf("%c", 4)
      V = "[" S N K C "]"
      arr = "\\[(" V "(," V ")*)?\\]"
      obj = "\\{(" S ":" V "(," S ":" V ")*)?\\}"
    }
    { s = $0 }
    END {
      if (NR != 1) exit 1
      gsub(/"([^"\\]|\\["\\\/bfnrt]|\\u[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f])*"/, S, s)
      if (s ~ /["\\]/) exit 1
      gsub(/-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/, N, s)
      gsub(/true|false|null/, K, s)
      gsub(/ /, "", s)
      if (substr(s, 1, 1) != "{") exit 1
      for (d = 0; d < 512 && s != C; d++)
        if (gsub(arr, C, s) + gsub(obj, C, s) == 0) break
      exit (s == C) ? 0 : 1
    }' <"$1"; then
    echo "invalid JSON"
    return 1
  fi
}

# is_permission_result <body> — exit 0 when the body's own top level, not a
# nested object or quoted text, carries one `behavior` key, its value allow or
# deny, and no key spelled with an escape (which could decode to a second one).
# The parse is frame_check's reduction, but each escape pair becomes one byte
# first, so no string match can run past its own end. A body still nested after
# the last collapse is refused unread: a behavior inside it would look like a
# top-level one. frame_check still judges the JSON.
is_permission_result() {
  printf '%s\n' "$1" | awk '
    BEGIN {
      Q = sprintf("%c", 1); B = sprintf("%c", 2); A = sprintf("%c", 3)
      C = sprintf("%c", 4); E = sprintf("%c", 5)
    }
    { s = $0 }
    END {
      gsub(/\\./, E, s)
      gsub(/"[^"]*"/, Q "&", s)
      gsub(Q "\"behavior\"", B, s)
      gsub(Q "\"(allow|deny)\"", A, s)
      gsub(Q "\"[^\"" E "]*\"", C, s)
      gsub(Q "\"[^\"]*\"", E, s)
      gsub(/[ \t]/, "", s)
      if (substr(s, 1, 1) != "{") exit 1
      s = substr(s, 2)
      for (d = 0; d < 512; d++)
        if (gsub(/[{][^][{}]*[}]|[[][^][{}]*[]]/, C, s) == 0) break
      if (s ~ /[[{]/) exit 1
      if (s ~ ("(^|,)" E ":")) exit 1
      if (s !~ ("(^|,)" B ":" A "([,}]|$)")) exit 1
      exit (gsub(B ":", "", s) == 1) ? 0 : 1
    }'
}

# input_write_bound — fleet_input_write_timeout_seconds: how long the open of
# a worker's input pipe may take before it is given up. Resolved before the
# journal lock is taken, never under it: the resolver is a shell-out the lock
# must not wait on, and between frame_send's pipe check and its open it would
# widen the window in which a close replaces the pipe. Its warnings stay off
# the verb's stderr: any value it refuses reads as the default.
input_write_bound() {
  iw_v=$(/bin/sh "$script_dir/resolve-config-knob.sh" --key fleet_input_write_timeout_seconds \
    --type posint --fallback 10 </dev/null 2>/dev/null) || iw_v=''
  valid_posnum "$iw_v" || iw_v=10
  printf '%s\n' "$iw_v"
}

# How long a frame may take once begun, in seconds. Long, because giving up
# leaves part of the frame in the pipe and costs the worker its input, where a
# longer wait costs only time; a reader that is up drains a frame at once. The
# environment override is the suites'.
frame_bound=${PLANWRIGHT_STREAMJSON_FRAME_BOUND:-60}
valid_posnum "$frame_bound" || frame_bound=60

# How long a session given a launch message may take from its start to its init
# event, in seconds. Well past the slowest healthy start on record (docs/fleet.md
# has the figures), because ending a slow one costs more than waiting on a hung
# one.
init_bound=${PLANWRIGHT_STREAMJSON_INIT_BOUND:-600}
valid_posnum "$init_bound" || init_bound=600

# How many ended attempts' logs a worker directory keeps.
failed_start_keep=4

# frame_copy <file> — write the file to stdout in 4096-byte writes, the one way
# a frame goes into a worker's input. A macOS named pipe holds 8192 bytes, and
# a single write larger than its free space puts the first part in without
# waking a reader asleep in kqueue or poll, as the CLI is: the reader sleeps on,
# the pipe stays full, and the write never returns. A write that fits in the
# empty pipe always wakes it. Never `cat`, which writes a small file whole.
#
# On macOS `dd` takes back the SIGINT its caller ignores, so ^C would cut the
# frame. There, and only there, the system's awk writes it, a frame being one
# line of text (frame_check). Not on other hosts: busybox awk's fflush returns
# no usable status, so it cuts a large frame and misses a reader that has gone.
frame_copy() {
  [ "$(uname -s)" = Darwin ] || exec dd bs=4096 if="$1" 2>/dev/null
  exec /usr/bin/awk '{
    s = $0 "\n"
    n = length(s)
    for (i = 1; i <= n; i += 4096) {
      printf "%s", substr(s, i, 4096) >"/dev/stdout"
      if (fflush("/dev/stdout") != 0) exit 1
    }
  }' <"$1" 2>/dev/null
}

# fifo_send_bounded <fifo> <frame-file> <secs> — open the fifo for writing,
# giving up on the open after <secs>, then copy the frame through it; an empty
# <frame-file> writes nothing, the open alone being the probe. 0 done; 4 the
# open never completed, so nothing was written: no process reads the pipe; 3
# what opened is no longer a pipe (a close replaced it), or a close cleared
# the open marker while the open waited, nothing written; 2
# the open marker could not be made, nothing tried, the reason on stdout; 1
# the open failed, or the write failed, so part of the frame may be in the
# pipe; 5 the frame was begun and not finished within frame_bound, or its
# writer was killed: part of it may be in the pipe, so the channel takes no
# further frame (input-cut, see fifo_send_verdict); 129, 130, 131 or 143 a
# signal ended the send before the writer claimed the marker, nothing written.
# A signal after the claim ends it with the verdict instead (fifo_send_abort).
#
# Opening a fifo with no reader blocks, and the supervisor's own held write end
# is no reader, so a worker that stopped reading its stdin would otherwise hold
# the caller, and the journal lock it holds, forever. So would one that holds
# the pipe open and has stopped reading, once the pipe is full. The two bounds
# differ in what giving up costs: an open given up wrote nothing, while a write
# cut short leaves a frame missing its newline, which the next frame would run
# into, so the copy gets frame_bound more seconds, counted from the open's
# bound, and a cut one closes the channel. The writer runs in the background
# under a watchdog, and the two race to claim the marker by renaming it: the
# writer once its open
# returns, before it writes a byte, the watchdog at the bound, before it kills.
# Exactly one rename wins, and a watchdog claim means nothing was written. A
# marker a close clears leaves neither claim possible: the watchdog then kills
# a writer that has not left its exit flag, so it does not wait on the open
# forever (3, the channel gone). A close that also clears a claimed writer's
# `.w` mid-frame would be killed the same way and misread as 3: an accepted
# residual, since a close ends the channel anyway. The marker is the worker
# directory's own frame scratch, which a close clears.
fifo_send_bounded() {
  # A shell ignores SIGINT and SIGQUIT in its background jobs, so a ^C would end
  # the caller, release its lock and leave the writer to deliver the frame
  # afterwards, with the request still pending. Signalled, this kills a writer
  # that has not begun the frame and lets one that has finish it (see
  # fifo_send_abort). Where this runs as a background job itself (pending's
  # probes), dash ignores INT and QUIT there for good, and the traps for them
  # never fire. Callers run it in a subshell, so the traps set here touch none
  # of theirs. While the marker is made and the two jobs are spawned a
  # signal is only recorded: acting before the marker's name or both pids are
  # known would leak the one or orphan the other. It is acted on once they are.
  fb_w='' fb_d='' fb_sig='' fb_rc='' fb_stop=''
  signals_record fb_sig
  # A claim a killed send left is a cut frame (frame_send), a probe's is not,
  # and probes run outside the lock: the two are named apart.
  fb_kind=send
  [ -n "$2" ] || fb_kind=open
  fb_mark=$(mktemp -- "${1%/*}/.frame.$fb_kind.XXXXXX" 2>/dev/null) || {
    # bash 3.2 runs the substitution in a subshell of its own, which a signal
    # ends with a failing status after mktemp has made and named the marker.
    [ -z "$fb_mark" ] || rm -f "$fb_mark"
    [ -z "$fb_sig" ] || exit "$fb_sig"
    trap - INT HUP TERM QUIT
    printf '%s\n' 'the open marker could not be created in the worker directory'
    return 2
  }
  if [ -n "$fb_sig" ]; then
    rm -f "$fb_mark"
    exit "$fb_sig"
  fi
  fifo_send_writer "$1" "$2" "$fb_mark" "$3" </dev/null >/dev/null 2>&1 &
  fb_w=$!
  fifo_send_watchdog "$3" </dev/null >/dev/null 2>&1 &
  fb_d=$!
  trap 'fifo_send_abort 130' INT
  trap 'fifo_send_abort 129' HUP
  trap 'fifo_send_abort 143' TERM
  trap 'fifo_send_abort 131' QUIT
  [ -z "$fb_sig" ] || fifo_send_abort "$fb_sig"
  # dash reports a killed child on stderr as `Killed`; the verdict says it.
  wait "$fb_w" 2>/dev/null
  fb_rc=$?
  # The writer is reaped and its pid may be handed to another process, so the
  # signal path must not run again: what the writer did is settled, and the
  # caller, which records its own signals, acts on one once it has written
  # that down. Ignored from here until the subshell exits, and so by the
  # commands below too: one that killed the rm or the mv would leave a claim
  # that reads as a cut, or no record of a real one.
  trap '' INT HUP TERM QUIT
  fb_w=''
  kill -USR1 "$fb_d" 2>/dev/null
  wait "$fb_d" 2>/dev/null
  fb_d=''
  fifo_send_verdict
  fifo_send_clear
  return "$fb_out"
}

# fifo_send_watchdog <secs> — fifo_send_bounded's bound, run as a background
# job: past <secs> it ends a writer still waiting in the open, and hands one
# whose frame is begun to fifo_send_cutter. SIGUSR1 is how the send stops it,
# once the writer is done.
fifo_send_watchdog() {
  fd_s=''
  trap 'kill -KILL "${fd_s:-}" 2>/dev/null; exit 0' TERM USR1
  sleep "$1" &
  fd_s=$!
  wait "$fd_s" || exit 0
  fd_s=''
  # Past the bound a claim and its kill go together: stopped between the two,
  # this would leave a writer it claimed blocked in the open, which the
  # signal path, finding the claim taken, waits on rather than kills. A
  # hangup to the group reaches this job directly, as the signal path's stop
  # does, which is only recorded until the kill is done.
  trap '' HUP TERM
  trap 'fb_stop=1' USR1
  if mv "$fb_mark" "$fb_mark.t"; then
    kill -KILL "$fb_w"
  elif [ -e "$fb_mark.w" ]; then
    fifo_send_cutter
  elif [ ! -e "$fb_mark.x" ]; then
    kill -KILL "$fb_w"
  fi
}

# fifo_send_cutter — end the writer frame_bound seconds from now unless the
# send stops this first (SIGUSR1, or fb_stop where the stop came earlier). No
# other signal does: one to the caller's group mid-frame would otherwise leave
# the writer, which ignores it too, with no bound at all. Its sleep inherits
# the ignored signals, hence the KILL. Accepted residual, as for the
# watchdog's kill on a cleared marker: a writer that finishes in the instant
# before the kill may have been reaped by then.
fifo_send_cutter() {
  trap '' INT HUP TERM QUIT
  fc_s=''
  trap 'kill -KILL "${fc_s:-}" 2>/dev/null; exit 0' USR1
  [ -z "$fb_stop" ] || exit 0
  sleep "$frame_bound" &
  fc_s=$!
  wait "$fc_s"
  kill -KILL "$fb_w"
}

# fifo_send_verdict — fifo_send_bounded's exit code, in fb_out, from the
# writer's status (fb_rc) and the claims its marker carries. A writer killed
# after its claim leaves part of a frame in the pipe, so the worker directory
# is marked (input-cut) and frame_send writes nothing more there. Only
# supervise, which gives the next worker process a fresh pipe, clears the mark.
# The claim itself becomes the mark: a rename needs no room on a full disk, and
# replaces a link of that name rather than writing through it. A probe wrote
# nothing, so its killed writer cut nothing.
fifo_send_verdict() {
  fb_out=1
  if [ -e "$fb_mark.t" ]; then
    fb_out=4
    return 0
  fi
  case $fb_rc in
    0) fb_out=0 ;;
    3 | 5) fb_out=3 ;;
    *)
      [ "$fb_rc" -gt 128 ] || return 0
      if [ -e "$fb_mark.w" ]; then
        [ "$fb_kind" = send ] || return 0
        fb_out=5
        mv -f -- "$fb_mark.w" "${fb_mark%/*}/input-cut" 2>/dev/null
      elif [ ! -e "$fb_mark" ]; then
        # No claim on record, so a close cleared the scratch while the writer
        # waited on the open: the channel is gone and nothing was written.
        fb_out=3
      fi
      ;;
  esac
}

# fifo_send_clear — remove a settled send's marker. The claim of a cut one is
# input-cut by now; where that rename failed it stays, and frame_send reads it.
fifo_send_clear() {
  [ "$fb_out" = 5 ] || rm -f "$fb_mark.w"
  rm -f "$fb_mark" "$fb_mark.t" "$fb_mark.x"
}

# fifo_send_writer <fifo> <frame-file> <marker> <secs> — fifo_send_bounded's
# writer, run as a background job. It leaves the marker unclaimed only while it
# waits in the open: a failed open claims it too, and a lost claim waits for
# the kill (fifo_send_writer_lost), so the watchdog's kill, which follows a
# claim of its own, finds the writer alive. Its one kill without a claim, on a
# cleared marker, can still race a writer leaving its exit flag and exiting: a
# window of a few instructions, accepted.
#
# The pipe is opened by the group's redirection, which a failed open skips
# without ending the job; never `command exec`, after which bash 3.2 (macOS
# /bin/sh) spins forever on this job's `exit`.
#
# From its first line, signals to the caller's group no longer end it: only
# the watchdog's or the signal path's KILL does, each after a claim of its
# own, on a marker a close cleared, or once a begun frame outlasts its bound.
# Ended by a group signal between its claim and its first byte, it would have
# written nothing yet read as a frame cut short.
fifo_send_writer() {
  trap '' INT HUP TERM QUIT
  fw_opened=''
  {
    fw_opened=1
    mv -- "$3" "$3.w" || fifo_send_writer_lost "$3" "$4"
    [ -p /dev/fd/4 ] || exit 3
    [ -z "$2" ] || frame_copy "$2" >&4
  } 4>>"$1"
  [ -z "$fw_opened" ] || exit 0
  mv -- "$3" "$3.w" || fifo_send_writer_lost "$3" "$4"
  exit 1
}

# fifo_send_writer_lost <marker> <secs> — the writer lost the claim. Taken by
# the watchdog or the signal path (`.t`), a kill is on its way: the writer
# waits for it, so it lands on this process and never on a pid the system
# has reused. Gone with no claim (a close cleared the scratch), it leaves `.x`
# to say it exited, then exits 5 with nothing written.
fifo_send_writer_lost() {
  [ ! -e "$1.t" ] || exec sleep "$2"
  : >"$1.x"
  exit 5
}

# fifo_send_abort <code> — fifo_send_bounded's signal path. It stops the
# watchdog and waits for it first, so the watchdog's own claim and kill are
# whole before the marker is read. Then it claims the marker, as the watchdog
# does: on a win the writer, still waiting in the open, has written nothing; it
# is killed and the path exits <code>. A marker with no claim at all (a close
# cleared it) leaves a writer still in the open, killed the same way. Any claim
# on record means the writer has finished or will: `.w` a frame begun, which
# is let finish within frame_bound of the signal, since a frame cut short
# would run into the next; `.x` an exit with nothing written; `.t` the watchdog's kill. The path waits for it and
# exits with the verdict, so a delivered frame reads as delivered and the
# caller records it before acting on its own copy of the signal. It ends the
# shell whatever happens, so it hears no second signal: one would start it over
# with the writer reaped, and exit as if nothing had been written.
#
# Accepted residuals, each a window of a few instructions: a signal in the
# instant after fifo_send_bounded's wait returns and before its status is kept
# finds the writer already reaped, so the verdict reads a failed write (1,
# undeliverable, never a duplicate); and one that finds a writer reaped after
# the watchdog's kill on a cleared marker, with no claim to show for it, kills
# that reaped pid.
fifo_send_abort() {
  trap '' INT HUP TERM QUIT
  if [ -n "$fb_d" ]; then
    kill -USR1 "$fb_d" 2>/dev/null
    wait "$fb_d" 2>/dev/null
    fb_d=''
  fi
  if [ -n "$fb_w" ]; then
    if mv "$fb_mark" "$fb_mark.t" 2>/dev/null; then
      kill -KILL "$fb_w" 2>/dev/null
    elif [ ! -e "$fb_mark.w" ] && [ ! -e "$fb_mark.x" ] && [ ! -e "$fb_mark.t" ]; then
      kill -KILL "$fb_w" 2>/dev/null
    else
      fifo_send_cutter </dev/null >/dev/null 2>&1 &
      fb_d=$!
      wait "$fb_w" 2>/dev/null
      fa_rc=$?
      [ "$fa_rc" = 127 ] && [ -n "$fb_rc" ] || fb_rc=$fa_rc
      fb_w=''
      kill -USR1 "$fb_d" 2>/dev/null
      wait "$fb_d" 2>/dev/null
      fb_d=''
      fifo_send_verdict
      fifo_send_clear
      exit "$fb_out"
    fi
  fi
  rm -f "$fb_mark" "$fb_mark.w" "$fb_mark.t" "$fb_mark.x"
  exit "$1"
}

# signals_record <var> — from here INT, HUP, TERM and QUIT only set <var> to
# the exit code each would end the shell with, for the caller to act on.
# shellcheck disable=SC2064 # the name expands now, the assignment runs when signalled
signals_record() {
  trap "$1=130" INT
  trap "$1=129" HUP
  trap "$1=143" TERM
  trap "$1=131" QUIT
}

# channel_live <dir> — the worker's supervisor and the worker are alive and its
# input pipe is there.
channel_live() {
  cl_sup=$(cat "$1/supervisor.pid" 2>/dev/null) || cl_sup=''
  cl_wrk=$(cat "$1/worker.pid" 2>/dev/null) || cl_wrk=''
  valid_posnum "$cl_sup" && pidfile_live "$1" supervisor.pid || return 1
  valid_posnum "$cl_wrk" && pidfile_live "$1" worker.pid || return 1
  [ -p "$1/in.fifo" ]
}

# init_replacing <dir> — an attempt ran out of time and its supervisor is there
# to replace it. One killed meanwhile leaves the mark and replaces nothing.
init_replacing() {
  [ -e "$1/.init.expired" ] && pidfile_live "$1" supervisor.pid
}

# channel_down <dir> — frame_send's verdict on a channel that is not live: 6
# when the attempt it belonged to is being replaced, else 3.
channel_down() {
  ! init_replacing "$1" || return 6
  return 3
}

# frame_send <dir> <frame-file> <secs> — the one writer into a live worker's
# stdin, the open bounded at <secs> (input_write_bound, which the caller
# resolves before it takes the lock), for every frame composed after launch
# (build_initial_msg checks the launch frame). The caller holds the journal
# lock, so two writers never interleave; the launch message is written outside
# that lock, so while it is still going out (.init.sending, see supervise) this
# waits for it, up to <secs>. No such record means it is out: a supervisor
# from before the record never writes one. Exit 0 written; 2 the frame is
# refused, or the open marker could not be made, nothing written, the reason
# on stdout; 3 the channel is dead; 4 the pipe has no
# reader, nothing written; 1 the write itself failed; 5 the frame was cut
# short, part of it may be in the pipe; 6 the launch message is still going
# out, or the attempt it went to is being replaced (init_expire), nothing
# written; 7 an earlier frame was cut short, nothing written; 129,
# 130, 131 or 143 a signal ended the send, nothing written. Only 0, 1 and 5 can
# have written anything, but for fifo_send_bounded's accepted residual: a close
# clearing a claimed writer's scratch mid-frame reads as 3.
#
# A send killed outright mid-frame, its shell with it, records no cut, but its
# claim stays. No live send's can be there under the lock, so one found is that,
# or a send still going whose verb alone was killed: either way 7. Once that one
# finishes nothing shows it, and its request, still pending, can be answered
# again.
#
# The frame is judged first so the liveness probe sits next to the open it
# guards: a fifo with no reader blocks its opener, so a dead supervisor or
# worker must become a verdict, never a wait. A worker that dies between the
# probe and the open, or lives on with its stdin closed, meets the open's
# bound instead. The `-p` test is also what keeps `>>` from creating a regular
# file where a close just removed the fifo; a close landing between the test
# and the open still can, so the writer checks what it opened and refuses a
# regular file (3) before writing to it.
frame_send() {
  frame_check "$2" || return 2
  ! init_replacing "$1" || return 6
  channel_live "$1" || channel_down "$1" || return
  if [ -e "$1/.init.sending" ]; then
    fs_left=$(($3 * 5))
    while [ -e "$1/.init.sending" ]; do
      [ "$fs_left" -gt 0 ] && [ ! -e "$1/.init.expired" ] || return 6
      fs_left=$((fs_left - 1))
      sleep 0.2
    done
    channel_live "$1" || channel_down "$1" || return
  fi
  # Callers run this in a subshell, so globbing stays on in no shell but this.
  set +f
  for fs_claim in "$1"/.frame.send.*.w; do
    [ ! -e "$fs_claim" ] || mv -f -- "$fs_claim" "$1/input-cut" 2>/dev/null || return 7
  done
  set -f
  [ ! -e "$1/input-cut" ] || return 7
  fifo_send_bounded "$1/in.fifo" "$2" "$3"
  fs_rc=$?
  # A send that failed because its session was being ended went into a pipe the
  # retry throws away, so no session holds any part of it.
  case $fs_rc in
    1 | 3 | 4 | 5) ! init_replacing "$1" || return 6 ;;
  esac
  return "$fs_rc"
}

# way_back <worker> <dir> — how a worker whose input channel is lost comes back:
# the stop ends it with its pipe, and the recover resumes the same session on
# a fresh one, from the directory it was launched in. One whose name carries a
# byte sanitize_printable strips (a control byte, or part of some accented
# letters) is left out: it reaches a terminal and `pending`'s listing.
way_back() {
  wb_cwd=$(cat "$2/cwd" 2>/dev/null) || wb_cwd=''
  [ "$(sanitize_printable "$wb_cwd")" = "$wb_cwd" ] || wb_cwd=''
  case $wb_cwd in
    /*) wb_cwd="'$(printf '%s' "$wb_cwd" | sed "s/'/'\\\\''/g")'" ;;
    *) wb_cwd='<its worktree>' ;;
  esac
  printf 'stop it, then resume the same session: fleet-streamjson.sh stop %s, then fleet-streamjson.sh recover %s --cwd %s' \
    "$1" "$1" "$wb_cwd"
}

# input_unread <dir> <secs> — 0 when the worker and its supervisor are alive
# and nothing opens the worker's input pipe for reading within <secs>
# (input_write_bound, resolved once per `pending` run); 2 when the worker dir
# took no open marker, so nothing was probed; 1 otherwise. Probed only
# once the capture is newer than the supervisor's pid file: before the
# supervisor opens its own write end at startup, a probe's close would be the
# last writer's, and the worker would read end-of-file.
#
# Accepted residual: the gate compares wall-clock mtimes, so a clock stepped
# backwards across a relaunch, or a relaunch landing between the gate and the
# open, can still let a probe's close hand a starting worker end-of-file. Both
# need a relaunch inside one probe's window; closing them would take a marker
# the supervisor writes once it holds its write end.
input_unread() {
  pidfile_live "$1" supervisor.pid && pidfile_live "$1" worker.pid || return 1
  [ -p "$1/in.fifo" ] && [ "$1/events.jsonl" -nt "$1/supervisor.pid" ] || return 1
  (fifo_send_bounded "$1/in.fifo" '' "$2" >/dev/null)
  case $? in
    4) return 0 ;;
    2) return 2 ;;
  esac
  return 1
}

# --- attention coupling (D-5: the store IS the decision queue) --------------

# read_scope <dir> — the scope recorded at launch, degraded to a fixed
# placeholder when missing/hostile (the item must still surface).
read_scope() {
  rs_v=$(cat "$1/scope" 2>/dev/null) || rs_v=''
  if valid_field "$rs_v"; then
    printf '%s' "$rs_v"
  else
    printf 'unknown:0'
  fi
}

# The tail of every request row's question, and what dead_row_clear tells a
# request row by, so rewording it here keeps the two in step. Rows written
# by earlier versions carry the same text. scripts/fleet-attention.sh's
# queue --tally tells a permission request by it too (STREAMJSON_ANSWER_HINT),
# and by the request question's leading wording below, so reword neither
# without it.
ANSWER_HINT='answer via fleet-streamjson.sh answer'

# attention_upsert <worker> <dir> <id> <kind> [priority] — upsert the
# worker's decision-queue item for a pending request. Question text is
# built from fixed prose plus sanitized, length-bounded fragments only.
attention_upsert() {
  au_worker=$1
  au_dir=$2
  au_id=$3
  au_kind=$4
  au_prio=${5:-normal}
  au_scope=$(read_scope "$au_dir")
  au_tool=''
  if [ -f "$au_dir/req-$au_id.json" ]; then
    au_tool=$(json_field "$(head -c 4096 "$au_dir/req-$au_id.json")" tool_name)
  fi
  au_tool=$(sanitize_printable "$au_tool" tool | cut -c1-64)
  au_short=$(printf '%s' "$au_id" | cut -c1-8)
  if [ "$au_kind" = question ]; then
    au_q="worker question (AskUserQuestion) req $au_short - $ANSWER_HINT"
  else
    au_q="permission request tool $au_tool req $au_short - $ANSWER_HINT"
  fi
  if [ "$au_prio" = high ]; then
    au_q="OVERDUE $au_q"
  fi
  /bin/sh "$FA" decide "$au_worker" "$au_scope" "$au_q" deny "allow|deny" "$au_prio" \
    || printf '%s\n' "$me: attention decide failed for $au_worker req $au_short" >&2
}

# attention_publish <worker> <dir> <projection> — write the queue row a
# journal projection names: the `<id> <kind>` of the oldest pending request, or
# nothing, which clears the worker's row.
attention_publish() {
  if [ -n "$3" ]; then
    attention_upsert "$1" "$2" "${3%% *}" "${3#* }"
  else
    /bin/sh "$FA" clear "$1" || :
  fi
}

# attention_sync <worker> <dir> <projection> — publish the projection the
# caller read under the journal lock, then confirm it is still the one the
# journal implies, publishing again until it is. Called WITHOUT the lock.
#
# THE JOURNAL LOCK IS NEVER HELD ACROSS THE ATTENTION STORE. The store takes the
# fleet lock, so a journal lock held across it turns one stuck lock into two:
# every answer, steer and receipt for this worker waits on a fleet lock it has
# nothing to do with, and a receipt that cannot wait is lost. What the hold used
# to buy was that no `answer` could settle a request between the read and the
# publish and have its clear undone by a stale row. Publish-then-confirm buys
# the same without it: every writer that changes the journal publishes after
# its change and confirms after its publish, so whichever publish lands last is
# checked against the journal as it stands by then, and a stale one is replaced
# by the confirmation of the writer that published it. Every publish is
# confirmed, the last one included. A confirmation that cannot happen (the lock
# held past its budget, or a journal still moving after the bounded rounds)
# marks the row for the tick to re-sync rather than trusting it.
#
# The mark is raised BEFORE the first publish and cleared only by this call's
# own confirmation, so a process killed between a stale publish and its
# confirmation still leaves the row marked. Each process marks under its own
# name, so one writer's confirmation never clears another's mark.
attention_sync() {
  sy_proj=$3
  sy_round=0
  sy_mark="$2/attention.dirty.$$"
  : >"$sy_mark" 2>/dev/null || :
  while :; do
    attention_publish "$1" "$2" "$sy_proj"
    sy_round=$((sy_round + 1))
    if ! journal_lock "$2" 2>/dev/null; then
      attention_give_up "$2" "$sy_mark"
      return 0
    fi
    sy_now=$(journal_oldest_pending "$2")
    journal_unlock "$2"
    if [ "$sy_now" = "$sy_proj" ]; then
      rm -f "$sy_mark" 2>/dev/null || :
      return 0
    fi
    if [ "$sy_round" -ge 4 ]; then
      attention_give_up "$2" "$sy_mark"
      return 0
    fi
    sy_proj=$sy_now
  done
}

# attention_give_up <dir> <mark> — hand an unconfirmed row to the tick. The
# per-process mark exists only while its sync is in flight; a sync that stops
# without confirming turns it into the shared mark, which the tick acts on
# whoever raised it, since the writer (the supervisor, say) may well live on.
attention_give_up() {
  mv -f -- "$2" "$1/attention.dirty" 2>/dev/null || : >"$1/attention.dirty" 2>/dev/null || :
}

# attention_dirty <dir> — whether a re-sync mark is the tick's to act on: the
# shared mark a sync left when it gave up, or an in-flight mark whose writer is
# gone (killed mid-publish) or is this process. A live writer's in-flight mark
# is still its own to clear by confirming.
attention_dirty() {
  [ -f "$1/attention.dirty" ] && [ ! -L "$1/attention.dirty" ] && return 0
  set +f
  for ad_f in "$1"/attention.dirty.*; do
    [ -f "$ad_f" ] && [ ! -L "$ad_f" ] || continue
    ad_pid=${ad_f##*.}
    if [ "$ad_pid" = "$$" ] || ! valid_posnum "$ad_pid" || ! pid_live "$ad_pid"; then
      set -f
      return 0
    fi
  done
  set -f
  return 1
}

# attention_clear_marks <dir> [all] — remove the marks attention_dirty would
# act on, or every mark when the worker is being closed.
attention_clear_marks() {
  rm -f -- "$1/attention.dirty" 2>/dev/null || :
  set +f
  for ac_f in "$1"/attention.dirty.*; do
    [ -L "$ac_f" ] || [ -f "$ac_f" ] || continue
    ac_pid=${ac_f##*.}
    if [ "${2:-}" = all ] || [ "$ac_pid" = "$$" ] || ! valid_posnum "$ac_pid" || ! pid_live "$ac_pid"; then
      rm -f "$ac_f" 2>/dev/null
    fi
  done
  set -f
}

# attention_resync <worker> <dir> — the tick's half of attention_give_up:
# one non-waiting attempt to read the projection and publish it, confirmed as
# every publish is. A lock still busy leaves the marks for the next beat; once
# the projection is read, the marks it answers are cleared and the publish
# raises its own.
attention_resync() {
  attention_dirty "$2" || return 0
  journal_lock "$2" 1 2>/dev/null || return 0
  rs_proj=$(journal_oldest_pending "$2")
  journal_unlock "$2"
  attention_clear_marks "$2"
  attention_sync "$1" "$2" "$rs_proj"
}

# attention_failure <worker> <dir> <text> — a visible failure item
# (REQ-E1.4, REQ-E1.5: surfaced, never silent) and its push; 1 when the store
# refused the item, which is pushed all the same. Text is caller-fixed prose
# plus sanitized fragments.
attention_failure() {
  attention_item "$1" "$2" "$3"
  af_rc=$?
  /bin/sh "$FA" notify "$3" >/dev/null 2>&1 || :
  return "$af_rc"
}

# attention_item <worker> <dir> <text> — attention_failure's queue item alone,
# for a caller retrying one it has already pushed.
attention_item() {
  ai_scope=$(read_scope "$2")
  /bin/sh "$FA" decide "$1" "$ai_scope" "$3" acknowledge "acknowledge|investigate" high && return 0
  printf '%s\n' "$me: attention failure-item write failed for $1" >&2
  return 1
}

# --- the supervisor loop ----------------------------------------------------

# request_kind <line> — the receipt kind a control_request carries.
request_kind() {
  case $(json_field "$1" tool_name) in
    AskUserQuestion) printf 'question' ;;
    *) printf 'permission' ;;
  esac
}

# receipt_record <worker> <dir> <id> <kind> <epoch> <line> [<spool> [<tries>]]
# — journal one control_request and project it into the queue. 0 handled
# (recorded, a duplicate, or a failure already surfaced), 1 the journal lock
# is busy and nothing was written, 2 the journal lock cannot be taken at all.
#
# A <spool> is the deferred copy being drained, removed under the same lock
# hold that records it and only once the journal holds the receipt: a second
# drainer that read it too finds it gone under the lock and records nothing,
# so a drained receipt is recorded exactly once and never lost.
receipt_record() {
  rr_worker=$1
  rr_dir=$2
  rr_id=$3
  rr_kind=$4
  rr_now=$5
  rr_line=$6
  rr_spool=${7:-}
  journal_lock "$rr_dir" "${8:-}" || return $?
  rr_state=$(journal_state "$rr_dir" "$rr_id")
  if [ -n "$rr_spool" ]; then
    # Gone means another drainer recorded it under this same lock already.
    if [ ! -f "$rr_spool" ]; then
      journal_unlock "$rr_dir"
      return 0
    fi
    # The spool is the only durable copy until the journal holds the receipt,
    # so it is removed only once the journal write below has landed, or here
    # when the journal already accounts for it. A kill in between leaves a
    # spool the next drain finds already pending, and drops.
    # Against a settled row, a spool is a resume re-ask only if it was
    # received after the settle; one received before it is a duplicate of the
    # request the operator already answered, spooled while the answer held
    # the lock, and re-opening it would ask a settled question again.
    case $rr_state in
      answered | undeliverable)
        rr_settled=$(awk -F'\t' -v id="$rr_id" '$1 == id { print $5; exit }' "$rr_dir/journal" 2>/dev/null) || rr_settled=''
        if valid_posnum "${rr_settled:-}" && [ "$rr_now" -lt "$rr_settled" ]; then
          rm -f "$rr_spool" 2>/dev/null || :
          journal_unlock "$rr_dir"
          return 0
        fi
        ;;
      pending)
        rm -f "$rr_spool" "$rr_dir/undrained-$rr_id" 2>/dev/null || :
        ;;
    esac
  fi
  case $rr_state in
    pending)
      # A still-open request re-delivered: dedup on request identity — no
      # second journal row, no second queue item. This is the within-run
      # duplicate the CLI can emit and the resume-boundary re-delivery of
      # an unanswered request (REQ-E1.1, REQ-E1.2, REQ-E1.5).
      journal_unlock "$rr_dir"
      return 0
      ;;
    answered | undeliverable)
      # The same id re-surfaces in a terminal state. That legitimately
      # happens only across a `--resume`: the worker is asking AGAIN, so
      # the prior answer never took (a control_response written into a
      # buffer the killed worker never read, or an undeliverable verdict).
      # Re-OPEN the receipt to pending and re-queue it, so the resumed
      # ask is answerable — never silently swallowed (the no-pend-
      # unobserved invariant, and the "recover the worker and re-ask"
      # remedy this tool prints). The alarm re-arms on the new pending
      # row by construction.
      if ! journal_set_state "$rr_dir" "$rr_id" pending "$rr_now"; then
        # Fail closed: with the journal still terminal, an answerable
        # queue item would be a dead end (`answer` refuses on the
        # already-answered/undeliverable row). Surface the failed
        # re-open visibly instead (never silent, never misleading).
        receipt_quarantine "$rr_spool"
        journal_unlock "$rr_dir"
        attention_failure "$rr_worker" "$rr_dir" \
          "could not re-open request $(printf '%s' "$rr_id" | cut -c1-8) on resume for worker $rr_worker - the journal still reads terminal, investigate disk/store"
        return 0
      fi
      ;;
    *)
      # Durable receipt FIRST (a kill after this write loses nothing), then
      # the envelope (answer composition), then the queue item. A failed
      # journal append is surfaced rather than proceeding to queue a request
      # with no durable receipt (REQ-E1.5's receipt-first guarantee).
      if ! journal_append "$rr_dir" "$rr_id" "$rr_kind" "$rr_now"; then
        receipt_quarantine "$rr_spool"
        journal_unlock "$rr_dir"
        attention_failure "$rr_worker" "$rr_dir" \
          "receipt append failed for worker $rr_worker request $(printf '%s' "$rr_id" | cut -c1-8) - the receipt journal is not durable, investigate disk/store"
        return 0
      fi
      ;;
  esac
  [ -z "$rr_spool" ] || rm -f "$rr_spool" 2>/dev/null || :
  # Any earlier copy set aside after a failed write is answered by this row.
  rm -f "$rr_dir/undrained-$rr_id" 2>/dev/null || :
  printf '%s\n' "$rr_line" >"$rr_dir/req-$rr_id.json"
  # The projection is the OLDEST still-pending request, which the one just
  # recorded is not when an earlier one is still open. Read under the lock and
  # published after it, as attention_sync describes.
  rr_proj=$(journal_oldest_pending "$rr_dir")
  journal_unlock "$rr_dir"
  attention_sync "$rr_worker" "$rr_dir" "$rr_proj"
  prompt_arrival "$rr_worker" "$rr_dir"
  return 0
}

# prompt_arrival <worker> <dir> — the header's PROMPT ARRIVAL. Started and
# never waited for, so the capture loop does not stall behind it. It takes
# none of the caller's streams, since one holding the worker's stdin (fd 3)
# open would keep back the EOF that ends a finished worker, and it runs as no
# worker: the identity the launch exported names the session, not this
# supervisor, and the scripts that refuse a worker would refuse it. The bound
# outlasts the two lock waits the arrival may make in turn (the arrivals lock,
# then the relay's wake lock, each wait bounded by its script), so contention alone
# never cuts it off between storing an event and recording it announced.
ARRIVAL_BOUND=300
prompt_arrival() {
  [ -f "$script_dir/mc-keeper.sh" ] || return 0
  env -u PLANWRIGHT_WORKER_HANDLE -u PLANWRIGHT_WORKER_SCOPE -u PLANWRIGHT_WORKER_LAUNCH_TOKEN \
    -u PLANWRIGHT_SESSION_HANDLE -u PLANWRIGHT_MC_TOKEN \
    /bin/sh "$script_dir/bounded-run.sh" "$ARRIVAL_BOUND" /bin/bash "$script_dir/mc-keeper.sh" arrival --worker "$1" \
    </dev/null >/dev/null 2>>"$2/supervisor.log" 3>&- &
}

# receipt_quarantine [<spool>] — set aside a spool whose journal write failed.
# The failure is surfaced once by the caller; left where the drain looks, the
# tick would retry it and surface it again every beat. Kept, not removed: it
# is still the only copy of the request.
receipt_quarantine() {
  [ -n "${1:-}" ] || return 0
  mv -f -- "$1" "${1%/*}/undrained-${1##*/deferred-}" 2>/dev/null || :
}

# receipt_requeue <dir> — put set-aside spools back where the drain looks, once:
# `recover` is the operator's retry after fixing what failed the write.
receipt_requeue() {
  set +f
  for rq_f in "$1"/undrained-*; do
    [ -f "$rq_f" ] && [ ! -L "$rq_f" ] || continue
    rq_id=${rq_f##*/undrained-}
    valid_reqid "$rq_id" || continue
    [ -e "$1/deferred-$rq_id" ] || mv -f -- "$rq_f" "$1/deferred-$rq_id" 2>/dev/null || :
  done
  set -f
}

# receipt_defer <dir> <id> <epoch> <line> — spool a receipt the journal lock
# refused: its received epoch, then the request line. Staged beside the target
# and renamed, like every other durable write here, so a drain never reads half
# of one.
receipt_defer() {
  # A rename onto a link to a directory files the spool inside it and still
  # succeeds, where no drain would ever find it.
  if [ -L "$1/deferred-$2" ] || { [ -e "$1/deferred-$2" ] && [ ! -f "$1/deferred-$2" ]; }; then
    return 1
  fi
  rf_tmp=$(mktemp -- "$1/.deferred.XXXXXX") || return 1
  if printf '%s\n%s\n' "$3" "$4" >"$rf_tmp" && mv -- "$rf_tmp" "$1/deferred-$2"; then
    return 0
  fi
  rm -f "$rf_tmp" 2>/dev/null || :
  return 1
}

# receipt_drain <worker> <dir> [<tries>] — journal every spooled receipt the
# journal lock now admits, under its original received epoch, so the journal's
# oldest-first order is the order the requests arrived in. 0 nothing left
# spooled, otherwise receipt_record's code for the lock that refused (1 busy,
# 2 broken). The supervisor drains on every
# request, waiting out a busy lock; the tick on every beat, with one attempt.
# Both may race for one spool, and the spool is removed under the lock that
# records it, so the loser finds it gone or already journaled.
receipt_drain() {
  set +f
  for dr_f in "$2"/deferred-*; do
    set -f
    [ -f "$dr_f" ] && [ ! -L "$dr_f" ] || continue
    dr_id=${dr_f##*/deferred-}
    valid_reqid "$dr_id" || continue
    dr_epoch=$(head -n 1 "$dr_f" 2>/dev/null) || continue
    case $dr_epoch in
      '' | *[!0-9]*) continue ;;
    esac
    dr_line=$(tail -n +2 "$dr_f" 2>/dev/null) || continue
    dr_rc=0
    receipt_record "$1" "$2" "$dr_id" "$(request_kind "$dr_line")" "$dr_epoch" "$dr_line" \
      "$dr_f" "${3:-}" || dr_rc=$?
    if [ "$dr_rc" -ne 0 ]; then
      set -f
      return "$dr_rc"
    fi
  done
  set -f
  return 0
}

# death_cause <worker> <dir> <fallback> — classify how the run's last turn
# ended from the event stream (scripts/worker-death.sh, which also holds a
# rate-limited unit and engages the throttle) and print the record's cause
# field: `limited=<vendor>`, `cause=<token>`, or nothing for a clean turn. When
# the classifier cannot run, <fallback> is printed in its place. A scope
# without a task part (a flight) is not unique, so the worker names the unit.
death_cause() {
  dc_unit=$(read_scope "$2")
  case $dc_unit in
    *:*) ;;
    *) dc_unit="$dc_unit:$1" ;;
  esac
  dc_rc=0
  dc_out=$(/bin/sh "$WDEATH" record --unit "$dc_unit" --events "$2/events.jsonl" 2>>"$2/supervisor.log") || dc_rc=$?
  # The verdict still stands when an act failed (the run did die on the
  # limit); the missing hold or throttle goes to the operator instead.
  [ "$dc_rc" = 0 ] || attention_failure "$1" "$2" \
    "worker $1 died on an API error, but its classification, hold, or throttle did not complete (worker-death exit $dc_rc); see $2/supervisor.log and check scripts/fleet-throttle.sh check before dispatching"
  case $dc_out in
    limited"$TAB"*)
      dc_v=${dc_out#limited"$TAB"}
      printf 'limited=%s' "${dc_v%%"$TAB"*}"
      ;;
    failed"$TAB"*) printf 'cause=%s' "${dc_out#failed"$TAB"}" ;;
    clean) ;;
    *) printf '%s' "$3" ;;
  esac
}

# init_planwright <init-line> — what the init event says about planwright, two
# tab-separated lines:
#   plugin<TAB>absent|missing|present[<TAB><path>]
#   skills<TAB>absent|missing|present
# `absent` when the event carries no such list (a CLI that does not report
# it), `missing` when the list has no planwright@planwright plugin or no
# `planwright:` skill, `present` with the plugin's path otherwise. The lists
# are read string-aware, so key order and brackets inside strings do not
# matter; the plugin is matched on its source, never its name alone.
init_planwright() {
  printf '%s\n' "$1" | awk '
    function scan_plugins(rest,    j, c, depth, instr, obj, k, p) {
      depth = 0; instr = 0; obj = ""
      for (j = 1; j <= length(rest); j++) {
        c = substr(rest, j, 1)
        if (instr) {
          obj = obj c
          if (c == "\\") { j++; obj = obj substr(rest, j, 1); continue }
          if (c == "\"") instr = 0
          continue
        }
        if (c == "\"") { instr = 1; obj = obj c; continue }
        if (c == "{") { depth++; if (depth == 1) { obj = ""; continue } }
        if (c == "}") {
          depth--
          if (depth == 0) {
            if (index(obj, "\"source\":\"planwright@planwright\"")) {
              k = index(obj, "\"path\":\"")
              p = ""
              if (k) { p = substr(obj, k + 8); p = substr(p, 1, index(p, "\"") - 1) }
              return "present\t" p
            }
            continue
          }
        }
        if (c == "]" && depth == 0) return "missing"
        obj = obj c
      }
      return "missing"
    }
    function scan_skills(rest,    j, c, instr, tok) {
      instr = 0; tok = ""
      for (j = 1; j <= length(rest); j++) {
        c = substr(rest, j, 1)
        if (instr) {
          if (c == "\\") { j++; tok = tok "\\" substr(rest, j, 1); continue }
          if (c == "\"") {
            instr = 0
            if (index(tok, "planwright:") == 1) return "present"
            continue
          }
          tok = tok c
          continue
        }
        if (c == "\"") { instr = 1; tok = ""; continue }
        if (c == "]") return "missing"
      }
      return "missing"
    }
    {
      i = index($0, "\"plugins\":[")
      print "plugin\t" (i ? scan_plugins(substr($0, i + 11)) : "absent")
      i = index($0, "\"skills\":[")
      print "skills\t" (i ? scan_skills(substr($0, i + 10)) : "absent")
      exit
    }'
}

# planwright_install <dir> — 0 when <dir> holds a planwright install: its
# manifest names planwright, beside its hook registry and its launch wrapper.
# A stub that only borrows the name is not one.
planwright_install() {
  case $1 in
    /*) ;;
    *) return 1 ;;
  esac
  [ -f "$1/.claude-plugin/plugin.json" ] && [ -f "$1/hooks/hooks.json" ] \
    && [ -f "$1/scripts/fleet-dispatch-env.sh" ] \
    && grep -q '"name"[[:space:]]*:[[:space:]]*"planwright"' "$1/.claude-plugin/plugin.json" 2>/dev/null
}

# stop_bounded <pid> — TERM, then KILL once a bounded wait runs out. KILL
# cannot be caught or ignored, so the stop does not rest on the worker's
# cooperation. pid_live, not `kill -0`: an unsignalable worker reads as dead to
# the bare probe, which would end the poll early and skip the KILL.
stop_bounded() {
  kill "$1" 2>/dev/null || :
  sb_wait=0
  while pid_live "$1" && [ "$sb_wait" -lt 20 ]; do
    sb_wait=$((sb_wait + 1))
    sleep 0.1
  done
  if pid_live "$1"; then
    kill -9 "$1" 2>/dev/null || :
  fi
}

# retire_session <worker> <dir> <cause> <message> — stop the worker whose
# session runs without planwright, then say so. The verdict lives in sv_hook
# (and the cause in sv_stop_cause) for the rest of the run: handle_line reads
# nothing more from the stream, and the run's record is written from it.
retire_session() {
  [ "${sv_hook:-armed}" != missing ] || return 0
  sv_hook=missing
  sv_stop_cause=$3
  [ -z "${sv_pid:-}" ] || stop_bounded "$sv_pid"
  printf '%s\n' "$me: $4" >&2
  attention_failure "$1" "$2" "$4" || :
}

# hook_check <worker> <dir> — at a tool call, the session's planwright
# PreToolUse hook (scripts/hook-heartbeat.sh) must have run by now: a
# PreToolUse hook runs before the permission request and before the tool. 0
# to go on; 1 when the session has been stopped for its missing hook. The
# verdict is kept in sv_hook: armed until the first tool call settles it.
hook_check() {
  case ${sv_hook:-armed} in
    checked | disarmed) return 0 ;;
    missing) return 1 ;;
  esac
  if [ -f "$2/hook-heartbeat" ]; then
    sv_hook=checked
    return 0
  fi
  retire_session "$1" "$2" hook-missing "worker $1 made a tool call without the planwright PreToolUse hook (scripts/hook-heartbeat.sh, hooks/hooks.json) having run, so no planwright guard was active in its session; it was stopped. Bare mode, safe mode, disableAllHooks or a disabled planwright plugin each do this: relaunch it without them"
  return 1
}

# init_check <worker> <dir> <init-line> — the init event arrives before the
# session's first tool call: a session that did not load planwright@planwright,
# or loaded it without its skills, is retired here. A session loading a real
# planwright install that predates the heartbeat hook would read as hookless at
# its first tool call, so that check stands down for it instead.
init_check() {
  ic_rows=$(init_planwright "$3")
  ic_plugin=$(printf '%s\n' "$ic_rows" | sed -n "s/^plugin$TAB//p")
  ic_skills=$(printf '%s\n' "$ic_rows" | sed -n "s/^skills$TAB//p")
  ic_why=''
  case $ic_plugin in
    missing) ic_why="without the planwright@planwright plugin loaded" ;;
    present*) [ "$ic_skills" != missing ] || ic_why="with the planwright@planwright plugin but none of its skills loaded" ;;
    absent) [ "$ic_skills" != missing ] || ic_why="with none of the planwright@planwright plugin's skills loaded" ;;
  esac
  if [ -n "$ic_why" ]; then
    ic_cwd=$(pwd 2>/dev/null) || ic_cwd=unknown
    retire_session "$1" "$2" plugin-missing "worker $1 started $ic_why, so no planwright guard or skill was in its session; it was stopped before its first tool call. Its launch settings: --settings $(sanitize_printable "${sv_settings:-none}" unknown), in $(sanitize_printable "$ic_cwd" unknown); check that planwright@planwright is installed and enabled for them, then launch it fresh"
    return 0
  fi
  case $ic_plugin in
    present"$TAB"*) ic_path=${ic_plugin#present"$TAB"} ;;
    *) return 0 ;;
  esac
  if [ "${sv_hook:-armed}" = armed ] && [ ! -f "$ic_path/scripts/hook-heartbeat.sh" ] \
    && planwright_install "$ic_path"; then
    sv_hook=disarmed
    printf '%s\n' "$me: worker $1 loads a planwright plugin ($(sanitize_printable "$ic_path" unknown)) older than the PreToolUse hook self-check; its first tool call is not checked" >&2
  fi
}

# handle_line <worker> <dir> <line> — classify one captured event line and
# apply the D-5 coupling. NEVER writes to the worker's stdin (the
# no-auto-answer invariant: the only control_response writer is `answer`).
handle_line() {
  hl_worker=$1
  hl_dir=$2
  hl_line=$3
  # A session stopped for running without planwright is over: nothing it
  # writes after the stop (a request, a result) is acted on.
  [ "${sv_hook:-armed}" != missing ] || return 0
  case $hl_line in
    *'"type":"control_request"'*)
      case $hl_line in
        *'"subtype":"can_use_tool"'*) hook_check "$hl_worker" "$hl_dir" || return 0 ;;
      esac
      hl_id=$(json_field "$hl_line" request_id)
      if ! valid_reqid "$hl_id"; then
        printf '%s\n' "$me: refused a control_request with an out-of-grammar request_id" >&2
        return 0
      fi
      hl_now=$(now_epoch) || hl_now=0
      # Earlier receipts the journal lock refused go first; when it still
      # refuses, this one joins them rather than being dropped.
      hl_rc=0
      receipt_drain "$hl_worker" "$hl_dir" || hl_rc=$?
      if [ "$hl_rc" -eq 0 ]; then
        receipt_record "$hl_worker" "$hl_dir" "$hl_id" "$(request_kind "$hl_line")" "$hl_now" "$hl_line" \
          || hl_rc=$?
        [ "$hl_rc" -ne 0 ] || return 0
      fi
      # The receipt could not be journaled now. It must not pend unobserved
      # (the invariant this script exists for), and it must not be lost
      # either: spooled, it is journaled by the next receipt or the next
      # tick that finds the lock free, with nothing restarted.
      hl_spooled=0
      receipt_defer "$hl_dir" "$hl_id" "$hl_now" "$hl_line" && hl_spooled=1
      if [ "$hl_spooled" = 1 ] && [ "$hl_rc" -ne 2 ]; then
        attention_failure "$hl_worker" "$hl_dir" \
          "receipt for worker $hl_worker request $(printf '%s' "$hl_id" | cut -c1-8) deferred: the journal lock is busy; it is journaled once the lock frees"
      elif [ "$hl_spooled" = 1 ]; then
        attention_failure "$hl_worker" "$hl_dir" \
          "receipt for worker $hl_worker request $(printf '%s' "$hl_id" | cut -c1-8) deferred: the journal lock cannot be taken at all - investigate $hl_dir/journal.lock"
      else
        attention_failure "$hl_worker" "$hl_dir" \
          "receipt journaling failed for worker $hl_worker request $(printf '%s' "$hl_id" | cut -c1-8) - investigate the journal lock"
      fi
      ;;
    '{"type":"rate_limit_event",'*)
      # Claude's own usage reading, the claude-frames evidence kind's input. A
      # frame that cannot be stored leaves the previous reading, stamped with
      # its own receipt time, and never stops the capture.
      printf '%s\n' "$hl_line" | /bin/sh "$FRAMES" persist --dir "$hl_dir" >/dev/null 2>&1 || :
      ;;
    '{"type":"user",'*',"isReplay":true}')
      # The session read a user frame from stdin: the CLI writes the marker as
      # a user line's last key. Anchored at both ends because tool input is
      # raw JSON elsewhere in the stream (an assistant tool_use, a result's
      # permission_denials), whose keys can spell the marker; message text
      # cannot, every quote in a string being escaped.
      hl_uid=$(json_field "$hl_line" uuid)
      # Never through a link or into anything but a regular file: an append
      # opened on a fifo would stall this read loop, and the worker with it.
      if valid_reqid "$hl_uid"; then
        hl_now=$(now_epoch) || hl_now=0
        if [ -L "$hl_dir/steer-acks" ] \
          || { [ -e "$hl_dir/steer-acks" ] && [ ! -f "$hl_dir/steer-acks" ]; } \
          || ! printf '%s\t%s\n' "$hl_now" "$hl_uid" >>"$hl_dir/steer-acks"; then
          printf '%s\n' "$me: could not record that worker $hl_worker read frame $hl_uid; a steer-lost report for it would be false" >&2
        fi
      fi
      # A frame read while a result is on record opens the next turn, so that
      # result no longer speaks for the worker, as when a steer retires it.
      # After the read is recorded: a scan that saw the old result then finds
      # the read too.
      rm -f "$hl_dir/result"
      ;;
    '{"type":"user",'*'"isReplay":true'*)
      # Not taken as a replay, but said once: were the CLI to write the
      # marker elsewhere, every steer would read as unread with nothing to
      # say why.
      if [ -z "${hl_shape_said:-}" ]; then
        hl_shape_said=1
        printf '%s\n' "$me: worker $hl_worker wrote a replay line in an unexpected shape; steers it read may be reported unread" >&2
      fi
      ;;
    '{"type":"user",'*'"type":"tool_result"'*)
      # A tool that ran. An error result settles nothing: input validation
      # fails a call before any hook runs.
      case $hl_line in
        *'"is_error":true'*) ;;
        *) hook_check "$hl_worker" "$hl_dir" || : ;;
      esac
      ;;
    '{"type":"system","subtype":"init",'*)
      # Only the CLI's own event, which opens its line with these two keys: an
      # assistant line or a result can carry the same words, and a session id
      # of its choosing, inside a tool's input.
      hl_sid=$(json_field "$hl_line" session_id)
      # A session that cannot be recorded still gets its plugins checked.
      if valid_reqid "$hl_sid" && hl_tmp=$(mktemp "$hl_dir/.session.XXXXXX"); then
        printf '%s\n' "$hl_sid" >"$hl_tmp" && mv "$hl_tmp" "$hl_dir/session"
      fi
      run_versions "$hl_dir" "$hl_line"
      init_check "$hl_worker" "$hl_dir" "$hl_line"
      ;;
    '{"type":"system",'*'"subtype":"init"'*)
      # Not taken as the init event, but said once: were the CLI to order its
      # keys otherwise, no session would be recorded and no plugin checked,
      # with nothing to say why.
      if [ -z "${hl_init_said:-}" ]; then
        hl_init_said=1
        printf '%s\n' "$me: worker $hl_worker wrote an init event in an unexpected shape; its session is not recorded and its plugins are not checked" >&2
      fi
      ;;
    *'"type":"result"'*)
      hl_sub=$(json_field "$hl_line" subtype)
      hl_sub=$(sanitize_printable "$hl_sub" unknown | cut -c1-32)
      hl_now=$(now_epoch) || hl_now=0
      # A frame can claim success and carry is_error at once: an API error
      # reaches us as ordinary assistant text, so the TURN completed the
      # protocol while the RUN died. Recording only the subtype loses the half
      # that says so, and a reader then frees the slot on a worker that did
      # nothing. Matched on the raw line because json_field reads quoted
      # strings and this is a JSON boolean.
      case $hl_line in
        *'"is_error":true'*) hl_err=true ;;
        *) hl_err=false ;;
      esac
      # The death is classified before the record lands, so a reader that sees
      # the record also sees the hold and the throttle it engaged.
      if [ "$hl_err" = true ]; then
        hl_cause=$(death_cause "$hl_worker" "$hl_dir" cause=unclassified)
        [ -n "$hl_cause" ] || hl_cause=cause=is-error
        printf 'result\t%s\t%s\t%s\t%s\n' "$hl_sub" "$hl_now" "$hl_err" "$hl_cause" >"$hl_dir/result"
      else
        printf 'result\t%s\t%s\t%s\n' "$hl_sub" "$hl_now" "$hl_err" >"$hl_dir/result"
      fi
      ;;
  esac
}

# supervisor_tmpdir — give this process, and what it starts from here on, a
# TMPDIR that outlives the launching session: a supervisor inherits that
# session's scratch root, which goes with its final close while the worker
# runs on, and every prompt arrival's mktemp under it then fails. Called after
# the worker is spawned, whose own TMPDIR stays what the launch gave it.
supervisor_tmpdir() {
  if st_home=$(/bin/sh "$FS" root 2>/dev/null) && [ -n "$st_home" ] \
    && { [ -d "$st_home/tmp" ] || (umask 077 && mkdir -p -- "$st_home/tmp") 2>/dev/null || [ -d "$st_home/tmp" ]; } \
    && [ -w "$st_home/tmp" ]; then
    TMPDIR=$st_home/tmp
    export TMPDIR
  else
    unset TMPDIR
  fi
}

# --- a session that never starts --------------------------------------------
# A session given a launch message writes its init event once it has read it.
# One that hangs first would hold its supervisor, its ticker and the message's
# writer for good, with nothing to say so. While the init event is awaited
# `.init.waiting` stands. The supervisor renames it when the event arrives
# (init_watch) and the ticker when the time is up (init_expire): one rename
# wins, so a session is never both started and ended.

# init_expire <dir> — claim the wait as out of time and wake the supervisor's
# read loop, which ends the attempt, being the one that starts the next: no two
# processes decide what runs. The newline ends any
# line the session left unfinished, so the loop's read returns either way.
# Opened for reading too: a loop that ended meanwhile has closed its end, and
# an open for writing alone would then wait for a reader for good. Non-zero
# when the wake failed, for the next beat to try again.
init_expire() {
  mv -- "$1/.init.waiting" "$1/.init.expired" 2>/dev/null || [ -e "$1/.init.expired" ] || return 1
  [ ! -p "$1/out.fifo" ] || printf '\n' 1<>"$1/out.fifo"
}

# init_watch <dir> <line> — 0 while the attempt stands, 1 once its time ran
# out. The events only a started session writes end the wait too, so a CLI that
# changed its init event would not have every launch ended.
init_watch() {
  case $2 in
    '{"type":"system",'*'"subtype":"init"'* | '{"type":"assistant",'* | '{"type":"user",'* | \
      '{"type":"result",'* | '{"type":"control_request",'*)
      init_claim "$1" || return 1
      rm -f -- "$1/.init.queue"
      sv_waiting=0
      ;;
    *) [ ! -e "$1/.init.expired" ] ;;
  esac
}

# init_claim <dir> — end the wait for the supervisor; 1 when the ticker already
# claimed it. A rename that failed for a reason of its own must not leave the
# mark: the ticker would later expire a session that started.
init_claim() {
  mv -- "$1/.init.waiting" "$1/.init.started" 2>/dev/null || [ ! -e "$1/.init.expired" ] || return 1
  rm -f -- "$1/.init.started" "$1/.init.waiting"
  [ ! -e "$1/.init.expired" ]
}

# steer_keep <dir> <frame-file> — add a sent steer to .init.queue, whole or not
# at all: a part of one would run into the next and be sent with it.
steer_keep() {
  [ ! -L "$1/.init.queue" ] || rm -f -- "$1/.init.queue" || return 1
  sk_tmp=$(mktemp -- "$1/.init.XXXXXX") || return 1
  { ! steers_held "$1" || cat -- "$1/.init.queue"; } >"$sk_tmp" \
    && cat -- "$2" >>"$sk_tmp" && mv -f -- "$sk_tmp" "$1/.init.queue" && return 0
  rm -f "$sk_tmp"
  return 1
}

# steers_held <dir> — .init.queue holds something and is a regular file, the
# only kind steer_keep writes.
steers_held() {
  [ -f "$1/.init.queue" ] && [ ! -L "$1/.init.queue" ] && [ -s "$1/.init.queue" ]
}

# steers_kept <dir> — the ids of the steers in .init.queue.
steers_kept() {
  ! steers_held "$1" || sed -n 's/^{"type":"user","uuid":"\([0-9a-f-]*\)".*/\1/p' "$1/.init.queue"
}

# file_bytes <file> — its size, 0 when there is none.
file_bytes() {
  [ -f "$1" ] || {
    printf 0
    return 0
  }
  wc -c <"$1" | tr -d ' '
}

# failed_start_logs <dir> <attempt> <events-offset> <stderr-offset> — copy what
# this attempt added to the capture and to stderr.log beside them, under names
# no later launch writes, then drop all but the newest failed_start_keep
# attempts. Sets fl_name, the two names' common start. A copy: both logs are
# append-only and hold earlier runs.
failed_start_logs() {
  fl_dir=$1
  fl_now=$(now_epoch) || fl_now=0
  fl_name="failed-start.$fl_now-$2"
  { log_keep "$1/events.jsonl" "$3" "$1/$fl_name.events.jsonl" \
    && log_keep "$1/stderr.log" "$4" "$1/$fl_name.stderr.log"; } \
    || printf '%s\n' "$me: could not keep all of the ended attempt's logs in $1" >&2
  set +f
  # Oldest first: the names sort by their epoch, then by attempt. A clock that
  # stepped back sorts this attempt's among the oldest, and it stays.
  set -- "$1"/failed-start.*.events.jsonl
  set -f
  while [ $# -gt "$failed_start_keep" ]; do
    [ "$1" = "$fl_dir/$fl_name.events.jsonl" ] || rm -f -- "$1" "${1%.events.jsonl}.stderr.log"
    shift
  done
}

# log_keep <file> <offset> <target> — keep what the file holds past that many
# bytes as <target>, whole or not at all, in place of whatever stood there.
log_keep() {
  lk_tmp=$(mktemp -- "${3%/*}/.init.XXXXXX") || return 1
  log_tail "$1" "$2" >"$lk_tmp" && rm -f -- "$3" && mv -- "$lk_tmp" "$3" && return 0
  rm -f "$lk_tmp"
  return 1
}

# log_tail <file> <offset> — what the file holds past that many bytes; nothing
# when there is no file, a session that wrote nothing having made none.
log_tail() {
  [ ! -f "$1" ] || tail -c "+$(($2 + 1))" "$1"
}

# attempt_open <dir> <initial-msg-file> — fresh pipes for a fresh process: what
# an earlier frame left half written is gone with the old pipe. The launch
# message is on record as going out, and its init event as awaited, before any
# pid file makes this worker one that can be sent to. No message, no wait: a
# resumed session writes its init event only once a message reaches it.
attempt_open() {
  rm -f -- "$1/in.fifo" "$1/out.fifo"
  mkfifo "$1/in.fifo" "$1/out.fifo" || return 2
  set +f
  rm -f -- "$1/input-cut" "$1/.init.sending" "$1/.init.waiting" "$1/.init.expired" "$1"/.frame.send.*.w
  set -f
  sv_waiting=0
  if [ -s "$2" ]; then
    { printf '' >"$1/.init.sending" && printf '' >"$1/.init.waiting"; } || return 2
    sv_waiting=1
  fi
}

# attempt_retry <dir> <initial-msg-file> — attempt_open for the second attempt.
# Run under the journal lock, which every sender holds: a steer sent before it
# is in .init.queue and joins the launch message, one sent after it goes into
# the new pipe, and none does both. sv_steered keeps their ids, for the report
# of a retry that fails too. The record broker gets a fresh spool, as a launch
# gives it: the first attempt's mark would pass for the retry's, and its
# requests would be answered as the retry's.
attempt_retry() {
  if [ -n "${PLANWRIGHT_RECORD_SPOOL:-}" ]; then
    rm -rf -- "$PLANWRIGHT_RECORD_SPOOL"
    # not-a-lock: the spool was just removed, so a mkdir that fails cannot make it.
    (umask 077 && mkdir -- "$PLANWRIGHT_RECORD_SPOOL") || return 2
  fi
  if steers_held "$1"; then
    cat -- "$1/.init.queue" >>"$2" || return 2
  fi
  attempt_open "$1" "$2" || return 2
  run_record "$1" launch "$(sed -n "s/^field${TAB}planwright${TAB}//p" "$1/launch-record" 2>/dev/null)" || return 2
  sv_steered=$(steers_kept "$1")
  rm -f -- "$1/.init.queue"
}

# supervise <worker> <dir> <initial-msg-file> <claude-argv...> — run the
# worker owning both stdio ends; capture every stdout line; return the
# worker's exit code. Runs in the process that IS the supervisor (launch
# --foreground, or the re-exec'd detached process, so $$ is honest). A session
# that never writes its init event is ended and started once more, by this same
# process: its pid file stands throughout, so no launch or recover can start a
# second session meanwhile, and a stop that ends it ends the retry with it.
supervise() {
  sv_worker=$1
  sv_dir=$2
  sv_init=$3
  shift 3
  # The hook resolves only an absolute heartbeat path: one that cannot be
  # resolved would read every healthy session as hookless, so the launch fails.
  sv_hb_dir=$(cd -P -- "$sv_dir" 2>/dev/null && pwd -P) || sv_hb_dir=''
  case $sv_hb_dir in
    *"$NL"* | '' | [!/]*)
      printf '%s\n' "$me: cannot resolve an absolute path for worker $sv_worker's hook heartbeat; the launch is refused" >&2
      return 2
      ;;
  esac
  sv_hb=$sv_hb_dir/hook-heartbeat
  # Named in a retirement's attention item: the settings the session loaded.
  sv_settings=''
  sv_prev=''
  for sv_a in "$@"; do
    case $sv_prev in
      --settings) sv_settings=$sv_a ;;
    esac
    case $sv_a in
      --settings=*) sv_settings=${sv_a#--settings=} ;;
    esac
    sv_prev=$sv_a
  done
  rm -f "$sv_dir/.init.queue"
  attempt_open "$sv_dir" "$sv_init" || return 2
  # The start is recorded first: a reader that finds the pid file finds, or
  # never finds, a start that was already there.
  record_start "$sv_dir" supervisor.pid "$$"
  write_pidfile "$sv_dir/supervisor.pid" "$$" || return 2
  # Kept from the first launch that replays: a steer written before it, to a
  # session that never replayed, has no acknowledgement to miss. A record a
  # failed clock read left empty would switch the scan off for good, so only a
  # valid one is kept.
  sv_since=''
  if [ -f "$sv_dir/replay-since" ] && [ ! -L "$sv_dir/replay-since" ]; then
    sv_since=$(head -n 1 "$sv_dir/replay-since" 2>/dev/null) || sv_since=''
  fi
  if ! valid_posnum "$sv_since" && [ ! -L "$sv_dir/replay-since" ] \
    && { [ ! -e "$sv_dir/replay-since" ] || [ -f "$sv_dir/replay-since" ]; } \
    && sv_since=$(now_epoch) && valid_posnum "$sv_since"; then
    printf '%s\n' "$sv_since" >"$sv_dir/replay-since" 2>/dev/null \
      || printf '%s\n' "$me: could not write $sv_dir/replay-since; worker $sv_worker's unread steers will not be reported" >&2
  fi
  # The worker's own TMPDIR is the launch's; supervisor_tmpdir moves this
  # process off it, so a retry puts it back for the spawn.
  sv_tmpdir=${TMPDIR-}
  sv_why=''
  sv_steered=''
  attempt_run 1 "$@"
  case $? in
    0) ;;
    3)
      sv_logs=$fl_name
      sv_why='its one retry could not be started'
      printf '%s\n' "$me: worker $sv_worker wrote no init event within ${init_bound}s; that attempt was ended, its logs are $sv_dir/$fl_name.*, and it is retried once" >&2
      # Long enough to wait out a sender, whose hold on the lock has these two
      # bounds; the lock is tried 50 times a second.
      if journal_lock "$sv_dir" "$((($(input_write_bound) + frame_bound) * 50))"; then
        if attempt_retry "$sv_dir" "$sv_init"; then
          # An ignored SIGPIPE would be inherited by the session.
          trap - PIPE
          if [ -n "$sv_tmpdir" ]; then
            TMPDIR=$sv_tmpdir
            export TMPDIR
          else
            unset TMPDIR
          fi
          attempt_run 2 "$@"
          case $? in
            0) sv_why='' ;;
            3)
              sv_why='so was its one retry'
              sv_logs="$sv_logs.* and $fl_name"
              ;;
            5)
              sv_why='its one retry did not start either, and what that had started could not all be ended'
              sv_logs="$sv_logs.* and $fl_name"
              ;;
            4)
              sv_why='its one retry ended by itself before it started'
              sv_logs="$sv_logs.* and $fl_name"
              ;;
          esac
        else
          journal_unlock "$sv_dir"
        fi
      fi
      ;;
    5)
      sv_logs=$fl_name
      sv_why='it was not retried, since what it had started could not all be ended'
      ;;
    *) return 2 ;;
  esac
  if [ -n "$sv_why" ]; then
    [ "$sv_ec" != 0 ] || sv_ec=1
    # The senders of these were told their message is queued. Read under the
    # lock, so one whose frame went out has kept it by now, and marked as
    # reported, or steer_scan's own report would replace this one.
    sv_lost='' sv_marked=''
    journal_lock "$sv_dir" && sv_held=1 || sv_held=0
    for sv_id in $sv_steered $(steers_kept "$sv_dir"); do
      sv_lost=', and send again what was steered to it meanwhile'
      ! mark_claim "$sv_dir/steer-lost-$sv_id" || sv_marked="$sv_marked $sv_id"
    done
    [ "$sv_held" = 0 ] || journal_unlock "$sv_dir"
    sv_text="worker $sv_worker never started: its session was ended after ${init_bound}s with no init event, and $sv_why. Launch it again$sv_lost. Logs: $sv_logs.* in"
    # Recorded and reported before the pid files go, so no new launch can start
    # between them and have its own record overwritten.
    sv_now=$(now_epoch) || sv_now=0
    printf 'exit\t%s\t%s\ttrue\tcause=no-init\n' "$sv_ec" "$sv_now" >"$sv_dir/result"
    printf '%s\n' "$me: $sv_text $sv_dir" >&2
    # The store refuses a text past 512 bytes or with a control byte, and the
    # item matters more than the full path in it.
    sv_at=$sv_dir
    [ "$(sanitize_printable "$sv_at")" = "$sv_at" ] && [ "$((${#sv_text} + ${#sv_at}))" -le 510 ] \
      || sv_at="the worker's state directory"
    # A report the store refused gives its marks back, for a scan to raise.
    attention_failure "$sv_worker" "$sv_dir" "$sv_text $sv_at" \
      || for sv_id in $sv_marked; do rm -f "$sv_dir/steer-lost-$sv_id"; done
  fi
  rm -f "$sv_init" "$sv_dir/.init.sending" "$sv_dir/.init.waiting" "$sv_dir/.init.expired" "$sv_dir/.init.queue"
  rm -f "$sv_dir/worker.pid" "$sv_dir/supervisor.pid" "$sv_dir/worker.start" "$sv_dir/supervisor.start"
  if [ "$sv_hook" = missing ]; then
    # Retired (retire_session): whatever the stream said after, the run ended there.
    sv_now=$(now_epoch) || sv_now=0
    printf 'exit\t%s\t%s\ttrue\tcause=%s\n' "$sv_ec" "$sv_now" "$sv_stop_cause" >"$sv_dir/result"
  elif [ -z "$sv_why" ] && [ ! -f "$sv_dir/result" ]; then
    # The read loop ended with no `result` event: the worker exited without
    # completing the protocol. This is an END record, not a completion —
    # `cmd_status` renders a nonzero exit as `ended`, never `completed`, so a
    # crash or non-zero exit is not conflated with success.
    # A run can end on an API error with no result frame, the error only in
    # the stream, and still exit zero.
    sv_cause=$(death_cause "$sv_worker" "$sv_dir" '')
    sv_now=$(now_epoch) || sv_now=0
    if [ -n "$sv_cause" ]; then
      printf 'exit\t%s\t%s\ttrue\t%s\n' "$sv_ec" "$sv_now" "$sv_cause" >"$sv_dir/result"
    else
      printf 'exit\t%s\t%s\n' "$sv_ec" "$sv_now" >"$sv_dir/result"
    fi
  fi
  return "$sv_ec"
}

# attempt_run <attempt> <claude-argv...> — start the session on the pipes
# attempt_open made and read it to its end, its exit code in sv_ec. 0 it ended;
# 3 it wrote no init event in time and was ended; 5 the same, but some of what
# it started may still run; 4 it is the second attempt and ended by itself with
# no init event; 2 it could not be recorded, and was closed. 3, 4 and 5 keep
# its logs. The second attempt is started under the journal lock, given back
# once the session can be found.
attempt_run() {
  sv_try=$1
  shift
  sv_ev_from=$(file_bytes "$sv_dir/events.jsonl")
  sv_err_from=$(file_bytes "$sv_dir/stderr.log")
  # The hook self-check (hook_check, init_check): each run starts with no
  # heartbeat and no verdict.
  rm -f "$sv_dir/hook-heartbeat"
  sv_hook=armed
  sv_stop_cause=''
  PLANWRIGHT_HOOK_HEARTBEAT=$sv_hb "$@" <"$sv_dir/in.fifo" >"$sv_dir/out.fifo" 2>>"$sv_dir/stderr.log" &
  sv_pid=$!
  record_start "$sv_dir" worker.pid "$sv_pid"
  sv_wp=0
  write_pidfile "$sv_dir/worker.pid" "$sv_pid" || sv_wp=1
  [ "$sv_try" = 1 ] || journal_unlock "$sv_dir"
  if [ "$sv_wp" = 1 ]; then
    # Fatal, like its sibling in supervise, and for a sharper reason than
    # symmetry. `recover` decides a worker is orphaned by reading these pid
    # files; a worker running with no pid file published is invisible to that
    # check, so a resume would start a second session over a live one. The
    # worker is already spawned, so it is closed here rather than left behind
    # — a supervisor that cannot record its worker must not leave one running
    # that nothing can find.
    # Bounded, TERM then KILL. A plain `wait` here would hang forever on a
    # worker that ignores SIGTERM or is wedged, turning a pid-file failure
    # into a launch that never returns — a worse outcome than the leak this
    # close exists to prevent. KILL cannot be caught or ignored, so the reap
    # is bounded by the kernel rather than by the worker's cooperation — not
    # the same as prompt: a task wedged in uninterruptible I/O stays until
    # that I/O ends, and nothing in userspace shortens it. What this removes
    # is the unbounded wait on a worker that simply chooses not to exit.
    #
    # Reasoned, not measured, and the reason is worth recording: a test cannot
    # reliably make this worker ignore TERM. The signal is sent within a few
    # syscalls of the spawn, so the worker is usually killed before it has run
    # its first line, and the unbounded version therefore returns promptly too.
    # A case built on that race would pass for the wrong reason more often
    # than it caught anything.
    stop_bounded "$sv_pid"
    wait "$sv_pid" 2>/dev/null || :
    printf '%s\n' "$me: could not publish worker.pid for $sv_worker; the worker was closed rather than left unrecorded" >&2
    return 2
  fi
  # Only now: until its pid file is published the worker is invisible to
  # `recover`, so nothing slower comes between the two.
  supervisor_tmpdir
  # The ESCALATION TICK (see the header): a background scan of this worker's
  # own journal, so a receipt pending past the threshold surfaces within one
  # tick of crossing it whether or not anything else ever runs `alarm-scan`.
  # Started BEFORE the stdin fifo is opened on fd 3 below: a child holding
  # that fd would keep the worker's stdin open after the supervisor closed it,
  # and the EOF that ends a finished worker would never arrive. Re-exec'd
  # under its own `_tick` verb rather than forked as a subshell: a subshell
  # keeps this process's `_supervise <worker> <dir>` argv, and everything that
  # counts or closes supervisors matches on exactly that.
  /bin/sh "$self" _tick "$sv_worker" "$sv_dir" "$$" "$sv_pid" \
    >/dev/null 2>>"$sv_dir/supervisor.log" </dev/null &
  sv_ticker=$!
  # From here the supervisor writes into the worker's stdin fifo: a worker
  # that exits before reading turns the write into EPIPE, which must end the
  # run cleanly, not kill the supervisor. Set AFTER the spawn so the worker
  # does not inherit an ignored SIGPIPE through exec.
  trap '' PIPE
  # Hold the worker's stdin open for the whole run: `answer` writes
  # control_responses into the same fifo; EOF reaches the worker only when
  # the supervisor ends.
  exec 3>"$sv_dir/in.fifo"
  # Write the initial message in the BACKGROUND, then start the read loop.
  # The worker cannot finish opening its stdout fifo for write (and therefore
  # cannot drain its stdin) until this supervisor opens the read end below;
  # a synchronous init write larger than the pipe buffer would deadlock the
  # two opens against each other. Backgrounding the write lets the read loop
  # open the stdout end immediately, unblocking the worker so it drains the
  # init. The background writer holds its own dup of fd 3; the parent keeps
  # fd 3 open for the whole run, so the worker's stdin never sees a premature
  # EOF. sv_init is removed only once no attempt needs it. No bound of its own:
  # a worker slow to start reads nothing until it is up, and the writer ends
  # with the worker, whose exit fails the write, or with the attempt, whose
  # SIGTERM it passes on to the copy. The message is out when the record goes,
  # and frame_send waits for that.
  {
    wr_copy=''
    trap 'kill -KILL "$wr_copy"; exit 0' TERM
    frame_copy "$sv_init" >&3 &
    wr_copy=$!
    wait "$wr_copy"
    wr_copy=''
    rm -f "$sv_dir/.init.sending"
  } 2>/dev/null &
  sv_init_writer=$!
  sv_cut=0
  while IFS= read -r sv_line; do
    if [ "$sv_waiting" = 1 ] && ! init_watch "$sv_dir" "$sv_line"; then
      sv_cut=1
      [ -z "$sv_line" ] || printf '%s\n' "$sv_line" >>"$sv_dir/events.jsonl"
      break
    fi
    printf '%s\n' "$sv_line" >>"$sv_dir/events.jsonl"
    handle_line "$sv_worker" "$sv_dir" "$sv_line"
  done <"$sv_dir/out.fifo"
  sv_over=0
  if [ "$sv_waiting" = 1 ] && init_claim "$sv_dir"; then
    [ "$sv_try" = 1 ] || sv_over=4
  elif [ "$sv_waiting" = 1 ]; then
    sv_over=3
    if ! /bin/sh "$self" _end-attempt "$sv_worker" "$sv_dir" "$sv_pid" </dev/null >/dev/null 3>&-; then
      sv_over=5
      # A shell reaps a child that exits while it reads, so the pid may be a
      # stranger's by now.
      if [ "$sv_cut" = 0 ] && ! pid_live "$sv_pid"; then
        # Its output closed and it is gone: it ended by itself as its time ran
        # out, and left nothing holding the stream.
        sv_over=0
        [ "$sv_try" = 1 ] || sv_over=4
      elif ! pid_reused "$sv_dir" worker.pid "$sv_pid"; then
        stop_bounded "$sv_pid"
      fi
      rm -f "$sv_dir/worker.pid" "$sv_dir/worker.start"
    fi
    [ ! -e "$sv_dir/.init.sending" ] || kill "$sv_init_writer" 2>/dev/null || :
  fi
  kill "$sv_ticker" 2>/dev/null || :
  wait "$sv_ticker" 2>/dev/null || :
  wait "$sv_init_writer" 2>/dev/null || :
  exec 3>&-
  wait "$sv_pid" 2>/dev/null
  sv_ec=$?
  [ "$sv_over" = 0 ] || failed_start_logs "$sv_dir" "$sv_try" "$sv_ev_from" "$sv_err_from"
  return "$sv_over"
}

# build_initial_msg <prompt-file> <out-file> — the REQ-A1.9 data path: the
# prompt text is JSON-encoded from the file into the initial user message.
# The frame is checked here, before any worker exists, rather than in
# supervise: a refusal there would come after the dispatch was registered, and
# the detached launch's startup window would have to cover a second parse.
# Its id, in bi_id, is how the conversation file is known to hold it.
build_initial_msg() {
  bi_body=$(json_escape_file "$1") || return 2
  bi_id=$(uuid_v4) || {
    printf '%s\n' "$me: no id could be drawn for the launch message" >&2
    return 2
  }
  printf '{"type":"user","uuid":"%s","message":{"role":"user","content":[{"type":"text","text":"%s"}]}}\n' \
    "$bi_id" "$bi_body" >"$2" || return 2
  bi_why=$(frame_check "$2") || {
    printf '%s\n' "$me: launch frame refused: $bi_why" >&2
    return 2
  }
}

# refuse_bare <arg...> — the D-12 pin is structural: a caller-supplied
# `--bare` (or the `-b` short form) never reaches the launch argv. The
# dispatch-env wrapper, which the worker is exec'd through, owns the full
# bare- and safe-mode rule (the flags and the environment variables); it is
# asked here too so a refused launch registers nothing.
refuse_bare() {
  /bin/sh "$script_dir/fleet-dispatch-env.sh" --check "$cli" "$@" </dev/null >/dev/null || return 2
  for rb_a in "$@"; do
    case $rb_a in
      --bare | -b)
        printf '%s\n' "$me: refusing '--bare' in the launch argv - the non-bare pin is structural (execution-backends D-12, REQ-A1.5)" >&2
        return 2
        ;;
    esac
  done
}

# refuse_settings <arg...> — the permission posture is structural too: the
# launch pins the reviewed worker-settings fragment, and a caller-supplied
# `--settings` (either spelling) would let a second fragment override it.
refuse_settings() {
  for rs_a in "$@"; do
    case $rs_a in
      --settings | --settings=*)
        printf '%s\n' "$me: refusing '--settings' in the launch argv - the worker-settings pin is structural (fleet-autonomy D-19, REQ-E1.4)" >&2
        return 2
        ;;
      --name | --name=* | -n)
        printf '%s\n' "$me: refusing '--name' in the launch argv - the session is named after the worker handle (fleet-messaging D-8)" >&2
        return 2
        ;;
    esac
  done
}

# refuse_mode_overrides <arg...> — the settings pin is only structural if the
# caller cannot out-argue it. Each flag below either overrides the fragment's
# defaultMode or removes the allowlist from the approval path entirely, so a
# pinned fragment with `--permission-mode auto` appended after it is not a
# pinned posture at all. Refused for the same reason `--bare` is: the launch
# shape belongs to this script, not to a caller (fleet-autonomy D-19, REQ-E1.4).
refuse_mode_overrides() {
  for rm_a in "$@"; do
    case $rm_a in
      --dangerously-skip-permissions | --permission-mode | --permission-mode=*)
        printf '%s\n' "$me: refusing '$rm_a' in the launch argv - it would override the pinned worker-settings posture (fleet-autonomy D-19, REQ-E1.4)" >&2
        return 2
        ;;
    esac
  done
}

# profile_settings_path <kind> — print the reviewed permission fragment the
# launch pins: the <kind> profile under the root the core root chain names
# (fleet-launch-profile.sh), whose first arms are the roots the dispatch-env
# wrapper pins the worker to, so the profile and the hooks it names come from
# one install. Fails closed when it cannot be
# read: an unverifiable mode source is no mode source, and a worker launched
# without one inherits the operator's (see the header).
profile_settings_path() {
  # Resolved where the worker runs, as the wrapper resolves its hook root:
  # which install is current there can depend on a project-scoped record entry.
  if ! ws_path=$(
    [ -z "${run_cwd:-}" ] || cd -- "$run_cwd" 2>/dev/null || :
    /bin/sh "$script_dir/fleet-launch-profile.sh" "$1" </dev/null
  ); then
    printf '%s\n' "$me: refusing to launch: without its $1-settings fragment the session inherits the operator's permission mode (fleet-autonomy D-19, REQ-E1.4)" >&2
    return 7
  fi
  printf '%s\n' "$ws_path"
}

# dispatch_env_path — print the environment-hardening wrapper the worker is
# launched THROUGH. D-10/REQ-D1.1 say every fleet-launched session goes through
# it; this rung used to exec the CLI directly, so its workers got neither the
# ghost-text pin nor a resolvable planwright root — and without the root the
# worker-settings auto-approve hook cannot find its script, so the worker asks
# permission for commands the guard would have approved. Fails closed: a launch
# that cannot apply the pin is not the pinned launch shape.
dispatch_env_path() {
  de_dir=$(cd -- "$script_dir" 2>/dev/null && pwd -P) || de_dir="$script_dir"
  de_path="$de_dir/fleet-dispatch-env.sh"
  # Invoked directly (it heads the launch argv), so the exec bit is what the
  # launch depends on; a readable-but-not-executable wrapper would otherwise
  # surface much later as an opaque worker exit 126.
  if [ ! -x "$de_path" ]; then
    printf '%s\n' "$me: refusing to launch: dispatch-env wrapper $de_path missing or not executable - the worker would run without the ghost-text pin and without a resolvable planwright root (fleet-autonomy D-10, REQ-D1.1)" >&2
    return 8
  fi
  printf '%s\n' "$de_path"
}

# hook_root_of <dispatch-env> <cwd> — print the plugin root whose hooks gate a
# worker launched through that wrapper in that directory. The hook a worker
# runs is the one under the CLAUDE_PLUGIN_ROOT the wrapper exports
# (config/worker-settings.json names it through that variable): this
# launcher's root, unless the launcher itself was started with one already
# set, in which case another install's copy gates the worker. Read in the
# worker's directory: which install is current there can depend on a
# project-scoped record entry.
#   When the wrapper exports a root that does not resolve from the worker's
#   directory, the worker's hooks would not run at all: it prints that value
#   instead (control bytes stripped) and returns 1.
hook_root_of() {
  hr_dir=$(cd -- "$(dirname "$1")" 2>/dev/null && pwd -P) || hr_dir=$(dirname "$1")
  hr_launcher=$(cd -- "$hr_dir/.." 2>/dev/null && pwd -P) || hr_launcher=''
  hr_raw=$(
    cd -- "$2" 2>/dev/null || :
    "$1" --print 2>/dev/null | sed -n 's/^CLAUDE_PLUGIN_ROOT=//p' | head -n 1
  )
  [ -n "$hr_raw" ] || hr_raw=$hr_launcher
  hr_root=$(
    cd -- "$2" 2>/dev/null || :
    cd -- "$hr_raw" 2>/dev/null && pwd -P
  ) || {
    printf '%s\n' "$hr_raw" | tr -d '\000-\011\013-\037\177'
    return 1
  }
  printf '%s\n' "$hr_root"
}

# edit_hook_preflight <dispatch-env> <cwd> <set>... — for an opted-in launch
# (sets mise, lefthook): prove the file-tool hook under the worker's root
# refuses a write of each set's name outside a scratch worktree and lets a
# plain file there through. The opted-in profile drops those names' broad
# denies and leaves them to that hook, so a copy that does not judge them (one
# from before the opt-in ignores the argument) leaves them open in every other
# checkout. Unlike guard_preflight it guards containment, not approvals, so
# PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT does not soften it: any failure,
# a proof that could not run included, returns 9.
edit_hook_preflight() {
  ep_env=$1
  ep_cwd=$2
  shift 2
  ep_root=$(hook_root_of "$ep_env" "$ep_cwd") || {
    printf '%s\n' "$me: launch preflight: the plugin root the worker's hooks run from ($ep_root) does not resolve, so its file-tool hook would not run and the opted-in names would stay open; launch from a session whose CLAUDE_PLUGIN_ROOT is unset or names the installed root" >&2
    return 9
  }
  ep_hook="$ep_root/scripts/worker-mise-edit-guard.sh"
  # The arguments the generated profile wires: none for mise alone (the hook's
  # default), the sets otherwise.
  ep_args="$*"
  [ "$ep_args" != mise ] || ep_args=''
  ep_made=$(mktemp -d "${TMPDIR:-/tmp}/fleet-streamjson.XXXXXX") || ep_made=''
  ep_probe=''
  [ -z "$ep_made" ] || ep_probe=$(cd -P -- "$ep_made" 2>/dev/null && pwd -P) || ep_probe=''
  if [ -z "$ep_probe" ] || ! mkdir -p -- "$ep_probe/wt" "$ep_probe/out"; then
    [ -z "$ep_made" ] || rm -rf "$ep_made"
    printf '%s\n' "$me: launch preflight: cannot create a folder to prove the file-tool hook in (TMPDIR=${TMPDIR:-/tmp})" >&2
    return 9
  fi
  ep_wt_json=$(printf '%s' "$ep_probe/wt" | json_escape)
  ep_bad=''
  ep_control=0
  ep_norun=''
  ep_err=''
  # The plain file is the control: a hook that refuses it refuses by something
  # other than the names, so its refusal of the named files proves nothing.
  for ep_name in plain.txt "$@"; do
    case $ep_name in
      mise) ep_file=mise.toml ;;
      lefthook) ep_file=lefthook.yml ;;
      *) ep_file=$ep_name ;;
    esac
    ep_payload=$(printf '{"hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"%s"},"cwd":"%s"}' \
      "$(printf '%s' "$ep_probe/out/$ep_file" | json_escape)" "$ep_wt_json")
    ep_rc=0
    # shellcheck disable=SC2086 # a word list of the hook's own name sets
    ep_out=$(printf '%s\n' "$ep_payload" | "$ep_env" "$ep_hook" "$ep_probe/wt" $ep_args 2>"$ep_probe/err") || ep_rc=$?
    # Only the one line the hook emits counts as its refusal: Claude Code
    # ignores a decision it cannot parse as hook JSON.
    if [ "$ep_name" = plain.txt ]; then
      case $ep_rc:$ep_out in
        0:) ;;
        # Exit 2 with nothing on stdout is also what a shell error gives
        # under dash, so it reads as a broken hook, not a refusal.
        0:* | 2:?*) ep_control=1 ;;
        *)
          ep_norun=$ep_rc
          ep_err=$(head -n 1 "$ep_probe/err" 2>/dev/null | tr -d '\000-\037\177' | cut -c1-200) || ep_err=''
          ;;
      esac
      continue
    fi
    if [ "$ep_rc" -ne 0 ]; then
      ep_bad="$ep_bad $ep_name"
      continue
    fi
    case $ep_out in
      *"$NL"*) ep_bad="$ep_bad $ep_name" ;;
      '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny",'*'}}') ;;
      *) ep_bad="$ep_bad $ep_name" ;;
    esac
  done
  rm -rf "$ep_probe"
  if [ -n "$ep_norun" ]; then
    # Claude Code reads exit 2 as a block, so such a hook closes every write
    # rather than leaving the names open; any other failure blocks nothing.
    if [ "$ep_norun" = 2 ]; then
      ep_what="exited 2 on a plain file with nothing on stdout: a shell error, or a hook that blocks every write"
    else
      ep_what="did not run or is broken (exit $ep_norun on a plain file): missing, not executable or failing, so the opted-in names would stay open in every other checkout"
    fi
    printf '%s\n' "$me: launch preflight: the file-tool hook $ep_hook $ep_what${ep_err:+ (its stderr: $ep_err)}" >&2
    return 9
  fi
  if [ "$ep_control" = 1 ]; then
    printf '%s\n' "$me: launch preflight: the file-tool hook $ep_hook refused a plain file outside the worktree, so its refusals prove nothing about the opted-in names (a TMPDIR whose path holds an opted-in name, a hook that cannot read its payload: check jq)" >&2
    return 9
  fi
  [ -n "$ep_bad" ] || return 0
  printf '%s\n' "$me: launch preflight: the file-tool hook $ep_hook does not judge the opted-in names (failed:${ep_bad}); it must refuse each outside the worktree with its one line of hook JSON, or the opt-in leaves them open in every other checkout (an install from before the opt-in)" >&2
  return 9
}

# guard_preflight <dispatch-env> <cwd> — the LAUNCH PREFLIGHT (see the
# header): prove the wired hook approves a worker's opening plugin-script call
# under every root it could name, before anything is spawned. Prints nothing
# on success; on a refusal names each root that failed and returns 9 (or 0 with
# the same message when PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT=warn).
guard_preflight() {
  gp_env=$1
  gp_cwd=$2
  gp_mode=${PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT:-refuse}
  case $gp_mode in
    refuse | warn) ;;
    off) return 0 ;;
    *)
      printf '%s\n' "$me: invalid PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT '$gp_mode' (refuse|warn|off)" >&2
      return 2
      ;;
  esac
  gp_dir=$(cd -- "$(dirname "$gp_env")" 2>/dev/null && pwd -P) || gp_dir=$(dirname "$gp_env")
  gp_launcher=$(cd -- "$gp_dir/.." 2>/dev/null && pwd -P) || gp_launcher=''
  # Prove the hook under the root that gates the worker, and read the installed
  # roots through the resolver beside it, so the proof is of what the worker is
  # actually gated by.
  gp_hook_root=$(hook_root_of "$gp_env" "$gp_cwd") || {
    printf '%s\n' "$me: launch preflight: the plugin root the dispatch-env wrapper exports for the worker's hooks ($gp_hook_root) does not resolve, so none of them would run (its command guard and policy guard included); launch from a session whose CLAUDE_PLUGIN_ROOT is unset or names the installed root" >&2
    [ "$gp_mode" = warn ] && return 0
    return 9
  }
  # Warned before the refusals below, so warn mode reports it too: without it
  # a backgrounded command stalls the worker, and nothing else breaks.
  [ -x "$gp_hook_root/scripts/background-job-guard.sh" ] \
    || printf '%s\n' "$me: launch preflight: warning: the background-job guard $(printf '%s' "$gp_hook_root" | tr -d '\000-\037\177')/scripts/background-job-guard.sh is missing or not executable; a worker that backgrounds a command will stall" >&2
  gp_guard="$gp_hook_root/scripts/worker-command-guard.sh"
  # Executable, not merely readable: the wrapper execs it, and a guard that
  # cannot run would otherwise read as "does not approve" every root below.
  if [ ! -x "$gp_guard" ]; then
    printf '%s\n' "$me: launch preflight: the auto-approve hook $gp_guard is missing or not executable; the worker would prompt on every routine command" >&2
    [ "$gp_mode" = warn ] && return 0
    return 9
  fi
  # The worker profile leaves the base merge and the never-pushed rewrites to
  # the policy guard, so a hook root without it would leave them unrefused (a
  # hook that fails to run blocks nothing).
  if [ ! -x "$gp_hook_root/scripts/policy-guard.sh" ]; then
    printf '%s\n' "$me: launch preflight: the policy guard $gp_hook_root/scripts/policy-guard.sh is missing or not executable; the worker's merges and history rewrites would go unchecked" >&2
    [ "$gp_mode" = warn ] && return 0
    return 9
  fi
  gp_tmp=$(mktemp "${TMPDIR:-/tmp}/fleet-streamjson.XXXXXX") || {
    printf '%s\n' "$me: launch preflight: cannot create a temp file for the proof record (TMPDIR=${TMPDIR:-/tmp})" >&2
    [ "$gp_mode" = warn ] && return 0
    return 2
  }
  gp_nl=$(printf '\nx')
  gp_nl=${gp_nl%x}
  gp_seen=''
  # One line per root proved (`ok` or `failed <root>`), so the record tells
  # "nothing was proved" apart from "everything passed": a proof that could
  # not run must never read as a pass.
  {
    printf '%s\n' "$gp_launcher" "$gp_hook_root"
    /bin/sh "$gp_hook_root/scripts/resolve-installed-roots.sh" 2>/dev/null || :
    /bin/sh "$gp_hook_root/scripts/resolve-installed-roots.sh" --refused 2>/dev/null || :
  } | while IFS= read -r gp_root; do
    [ -n "$gp_root" ] || continue
    gp_root=$(cd -- "$gp_root" 2>/dev/null && pwd -P) || continue
    case "$gp_nl$gp_seen" in *"$gp_nl$gp_root$gp_nl"*) continue ;; esac
    gp_seen="$gp_seen$gp_root$gp_nl"
    gp_cmd="$gp_root/scripts/resolve-rule-doc.sh spec-format"
    gp_payload=$(printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"%s"},"cwd":"%s"}' \
      "$(printf '%s' "$gp_cmd" | json_escape)" "$(printf '%s' "$gp_cwd" | json_escape)")
    # Proved with no session record: the launcher's own, which the worker
    # never runs under, could leave a root that is a checkout trusting
    # nothing, and the worker's holds every root outside its worktree to
    # HEAD, as no record does.
    gp_out=$(printf '%s\n' "$gp_payload" | env -u PLANWRIGHT_WORKER_SESSION_RECORD "$gp_env" "$gp_guard" 2>/dev/null) || gp_out=''
    case $gp_out in
      *'"permissionDecision":"allow"'*) printf 'ok\n' ;;
      *) printf 'failed %s\n' "$gp_root" ;;
    esac
  done >"$gp_tmp" || {
    rm -f "$gp_tmp"
    printf '%s\n' "$me: launch preflight: could not record the proof (writing $gp_tmp failed)" >&2
    [ "$gp_mode" = warn ] && return 0
    return 2
  }
  gp_tested=$(awk 'END { print NR }' "$gp_tmp" 2>/dev/null) || gp_tested=0
  gp_failed=$(sed -n 's/^failed //p' "$gp_tmp" 2>/dev/null) || gp_failed=''
  rm -f "$gp_tmp"
  if [ "${gp_tested:-0}" -eq 0 ]; then
    printf '%s\n' "$me: launch preflight: proved nothing - no candidate root resolved (launcher $gp_launcher, hook root $gp_hook_root)" >&2
    [ "$gp_mode" = warn ] && return 0
    return 9
  fi
  [ -n "$gp_failed" ] || return 0
  printf '%s\n' "$gp_failed" | while IFS= read -r gp_root; do
    printf '%s\n' "$me: launch preflight: the auto-approve hook does not approve '$gp_root/scripts/resolve-rule-doc.sh spec-format' - a worker whose skill resolves to that root stalls on its first doctrine call (check jq is installed, that the hook resolves the root: PLANWRIGHT_ROOT / CLAUDE_PLUGIN_ROOT / scripts/resolve-installed-roots.sh, and, for a root that is a git checkout, that the script there is committed unchanged)" >&2
  done
  if [ "$gp_mode" = warn ]; then
    printf '%s\n' "$me: launch preflight: continuing anyway (PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT=warn)" >&2
    return 0
  fi
  printf '%s\n' "$me: refusing to launch: the worker would pend on its opening plugin-script call (exit 9; PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT=warn to launch regardless)" >&2
  return 9
}

# register_dispatch <worker> <scope> <dir> <checkout> [<pid>] — write the
# dispatch record through the one registration seam (fleet-lifecycle-closure
# Task 3; REQ-E1.1, REQ-E1.2).
#
# The SUPERVISOR pid is the death handle: it owns the fifos, the journal, and
# the worker's lifetime, so it is what a close verb acts on, and it is the pid
# this rung's own liveness already reads. The caller passes it directly on the
# foreground path (this process IS the supervisor); on the detached path it is
# read back from the pid file, which `supervise` writes with a plain redirect —
# so the file can EXIST while still empty, and a launcher that polled for its
# existence can read nothing. A short bounded re-read closes that window;
# failing that, the record lands with the column blank rather than with a pid
# that is wrong.
#
# <checkout> is the TOWER's checkout, passed explicitly because `cmd_launch` may
# already have cd'd into the worker's directory: a cwd-derived hash there would
# mint an owner token for a tower that exists nowhere, which is worse than the
# unknown-owner it would otherwise be.
#
# Best-effort by contract (REQ-E1.4): the exit is discarded so a registry
# failure never fails a launch whose supervisor is already up. stderr is left
# alone on purpose — an unregistered worker is the leak this closes. Readable,
# not executable: the call is `/bin/sh <path>`, so a dropped exec bit must not
# silently switch registration off with nothing on stderr.
register_dispatch() {
  rd_reg="$script_dir/fleet-register.sh"
  if [ ! -r "$rd_reg" ]; then
    printf '%s\n' "$me: cannot register $1: $rd_reg is missing or unreadable; this worker will not appear in the fleet inventory" >&2
    return 0
  fi
  rd_scope=$2
  # A resume relaunch carries no scope argument; the launch that created the
  # worker persisted it, so read it back rather than recording the unit as
  # scopeless on every recovery. Still nothing found means absent, which the
  # store spells `-`; inventing a word like `unknown` would read as data.
  [ -n "$rd_scope" ] || rd_scope=$(cat "$3/scope" 2>/dev/null) || rd_scope=''
  [ -n "$rd_scope" ] || rd_scope='-'
  rd_pid=${5:-}
  rd_tries=0
  while [ -z "$rd_pid" ] && [ "$rd_tries" -lt 20 ]; do
    rd_pid=$(cat "$3/supervisor.pid" 2>/dev/null) || rd_pid=''
    case $rd_pid in
      '' | 0* | *[!0-9]*) rd_pid='' ;;
      *) break ;;
    esac
    # The supervisor may also have finished already, in which case there is no
    # pid to wait for and a blank column is the honest record.
    [ -f "$3/result" ] && break
    rd_tries=$((rd_tries + 1))
    sleep 0.05
  done
  set -- --handle "$1" --scope "$rd_scope" \
    --backend stream-json-persistent --state-dir "$3" --checkout "$4"
  case $rd_pid in
    '' | 0* | *[!0-9]*) ;;
    *) set -- "$@" --death-handle "process $rd_pid" ;;
  esac
  /bin/sh "$rd_reg" "$@" >/dev/null </dev/null || true
}

# drop_tower_identity — clear the dispatcher's tower identity before any
# session starts. It is the owner the registration records, and a session that
# inherited it would read it as its own: its dispatches would be recorded under
# it and its sweeps would take a sibling's workers for its own.
drop_tower_identity() {
  unset PLANWRIGHT_TOWER_ID PLANWRIGHT_TOWER_SESSION_ID PLANWRIGHT_TOWER_PID PLANWRIGHT_TOWER_CHECKOUT
}

# --- the close (the release set) --------------------------------------------

# The classes a stop walks, in release order. Processes go first because a
# release that cannot complete aborts the walk: breaking the locks and deleting
# the stdio fifos of a worker still running would leave it alive with no
# channel to answer it on and no receipt lock to protect its journal.
release_classes='process locks scratch attention'

# The locks a stop releases. arrival.lock is not one: its arrival outlives the
# worker by a few minutes at most, and a dead one's place counts as free.
lock_classes='journal.lock recover.lock launch.lock'

# The pid files a worker dir records, which seed the process match alongside
# the supervisor's argv.
stop_pidfiles='supervisor.pid worker.pid'

# Scratch is the stdio fifos the supervisor owns, the staging files this
# script's writers create beside their targets, and the residue of a broken
# lock. Everything else in the state directory is the durable record a close
# keeps: the capture, the journal, the session, the stored envelopes, the
# result, and the rate-limit frame, whose reading outlives its worker. The
# worker's scratch root is not here: it belongs to the worktree, outlives a
# plain stop for the recover that may follow, and goes with a final close or
# the worktree's reclaim (scripts/worker-session-record.sh).
scratch_patterns='in.fifo out.fifo .init.* .frame.* .journal.* .session.* .pid.* .ratelimit.* .deferred.* .launch-args.* .launch-record.* .restart.* *.lock#* *.broken.*'

# stop_match <worker> <dir> — the argv the supervisor re-execs itself with.
# The handle and the directory together are what keep a sibling whose handle
# this one prefixes (`api` against `api2`) out of the match: the directory alone
# is a prefix of the sibling's, and the triple is not.
stop_match() {
  printf '_supervise %s %s' "$1" "$2"
}

# stop_process_closed <dir> — drop pid files that now record nothing live.
#
# `rm -rf`, for the reason `release_locks` uses it: the held-probe gates on mere
# existence, so anything at those paths that `rm -f` cannot remove — a directory
# the worker created there — would hold the class forever with no re-invocation
# able to make progress. `${1:?}` guards the recursive removal against an empty
# directory argument, and does so by ending the shell rather than the function,
# which is why the trailing `|| :` on that line does not make it non-fatal.
stop_process_closed() {
  for spc_f in $stop_pidfiles; do
    rm -rf -- "${1:?}/$spc_f" "${1:?}/${spc_f%.pid}.start" 2>/dev/null || :
  done
}

# `-L` BEFORE `-e`, and both: a held lock is a symlink whose target is a token
# rather than a file, so `-e` follows it and reads FALSE on exactly the shape
# this probe exists to see. `-e` still earns its place for everything else that
# can occupy the path — a regular file, or a directory left by the retired
# `mkdir` shape — because each of those blocks an acquire just as effectively,
# and a probe that missed them would leave the verb they block wedged with
# nothing able to clear it.
held_locks() {
  for hl_l in $lock_classes; do
    if [ -L "$1/$hl_l" ] || [ -e "$1/$hl_l" ]; then
      return 0
    fi
  done
  return 1
}

# clear_legacy_lock_dirs <dir> — clear a lock left as a DIRECTORY by the
# retired `mkdir` shape.
#
# The current primitive never creates one, so a directory at a lock path can
# only be residue of a fleet home that predates the migration. Nothing acquires
# over it: an acquire refuses a path occupied by something that is not a lock
# symlink rather than guessing, so one such directory wedges every verb for
# this worker until something removes it. That is what makes this the in-place
# upgrade path. The library's clear is what makes it safe: it takes a directory
# and only a directory, in one step, so a peer that wins the path in between
# keeps its live lock rather than having it deleted by a recovery.
#
# Only a directory whose recorded holder is gone is cleared. The retired shape
# wrote its holder's pid into `holder` just after taking the lock, so one whose
# holder still runs, or that recorded none yet, may be a launch or recovery from
# before the upgrade that is still going, and removing it would run this verb
# beside that one. It is contention (1), left standing. A failure to clear is
# surfaced rather than swallowed (2): neither caller may go on to report
# contention for a condition that will not clear.
clear_legacy_lock_dirs() {
  cl_rc=0
  for cl_l in $lock_classes; do
    [ -d "$1/$cl_l" ] && [ ! -L "$1/$cl_l" ] || continue
    cl_h=$(head -n 1 "$1/$cl_l/holder" 2>/dev/null) || cl_h=''
    valid_posnum "${cl_h:-}" || cl_h=''
    if [ -z "$cl_h" ] || pid_live "$cl_h"; then
      printf '%s\n' "$me: $1/$cl_l is a lock directory from before the upgrade whose holder (${cl_h:-not recorded}) may still be running; leaving it in place" >&2
      [ "$cl_rc" -eq 2 ] || cl_rc=1
      continue
    fi
    pw_lock_clear_legacy "$1/$cl_l" 2>/dev/null
    if [ "$?" -eq 2 ]; then
      printf '%s\n' "$me: cannot clear the legacy lock directory $1/$cl_l (parent unwritable or filesystem error)" >&2
      cl_rc=2
    fi
  done
  return "$cl_rc"
}

# `pw_lock_break_force` rather than a bare `rm`: it is the primitive's own
# unconditional clear, and it takes a lock left as a DIRECTORY by the retired
# `mkdir` shape as readily as a symlink — so the close is the second place a
# fleet home that predates the migration gets unwedged. The names are literals
# from `lock_classes` under a directory the caller has already validated.
release_locks() {
  rl_rc=0
  for rl_l in $lock_classes; do
    if [ ! -L "$1/$rl_l" ] && [ ! -e "$1/$rl_l" ]; then
      continue
    fi
    pw_lock_break_force "${1:?}/$rl_l" >/dev/null 2>&1 || :
    if [ -L "$1/$rl_l" ] || [ -e "$1/$rl_l" ]; then
      rl_rc=1
    fi
  done
  return "$rl_rc"
}

held_scratch() {
  stop_scratch_walk "$1" probe "$scratch_patterns"
}

release_scratch() {
  stop_scratch_release "$1" "$scratch_patterns"
}

# Clearing the row is half the release. The other half is the journal: a
# receipt left `pending` is what `alarm-scan` re-queues a decision item from,
# so a closed worker would keep re-arming the class this call just released,
# and an operator answering that item would write into a fifo the same close
# deleted. A close makes those receipts undeliverable by definition, and a
# later `--resume` re-opens any the resumed worker asks again.
release_attention() {
  journal_close "$2" || return 1
  /bin/sh "$FA" clear "$1" >/dev/null
}

journal_close() {
  # Spooled receipts were never journaled, and a close makes every receipt
  # undeliverable; left behind, a later supervisor would drain them into a
  # session that never asked. A resumed worker that still wants one asks again,
  # and is alarmed afresh, so the alarm marks go too.
  set +f
  for jc_f in "$1"/deferred-* "$1"/undrained-* "$1"/alarmed-*; do
    if [ -L "$jc_f" ] || [ -f "$jc_f" ]; then rm -f "$jc_f" 2>/dev/null; fi
  done
  set -f
  attention_clear_marks "$1" all
  [ -f "$1/journal" ] || return 0
  # Readable, not merely present. The exit-code reading below leans on awk
  # separating "no pending rows" (1) from "could not read" (something else),
  # and busybox awk does not make that separation — an unreadable journal
  # exits 1 there and would clear the attention row with every receipt still
  # pending. Checking first makes the distinction independent of which awk
  # this host ships.
  [ -r "$1/journal" ] || {
    printf '%s\n' "$me: the receipt journal is unreadable; the attention class is left held" >&2
    return 1
  }
  # Three outcomes, not two: awk exits 1 for "no pending rows" and something
  # else entirely when it could not read the journal. Folding the second into
  # the first would clear the attention row while every receipt stayed pending,
  # which is the re-arming this function exists to stop.
  awk -F'\t' '$4 == "pending" { found = 1 } END { exit found ? 0 : 1 }' "$1/journal"
  case $? in
    0) ;;
    1) return 0 ;;
    *)
      printf '%s\n' "$me: cannot read the receipt journal; the attention class is left held" >&2
      return 1
      ;;
  esac
  journal_lock "$1" || return 1
  jc_now=$(now_epoch) || jc_now=0
  jc_tmp=$(mktemp -- "$1/.journal.XXXXXX") || {
    journal_unlock "$1"
    return 1
  }
  jc_rc=0
  awk -F'\t' -v OFS='\t' -v ep="$jc_now" \
    '$4 == "pending" { $4 = "undeliverable"; $5 = ep } { print }' "$1/journal" >"$jc_tmp" \
    && mv -- "$jc_tmp" "$1/journal" || jc_rc=1
  [ "$jc_rc" = 0 ] || rm -f "$jc_tmp" 2>/dev/null
  journal_unlock "$1"
  return "$jc_rc"
}

# stop_held / stop_release <class> <dir> <worker> <attention-store> <grace>.
# The unknown-class arms are not defensive filler: a class added to
# `release_classes` without both arms would otherwise report itself
# permanently held, or silently released, with nothing on stderr.
stop_held() {
  case $1 in
    process) held_process "$2" "$(stop_match "$3" "$2")" "$stop_pidfiles" ;;
    locks) held_locks "$2" ;;
    scratch) held_scratch "$2" ;;
    attention) held_attention "$4" "$3" || held_receipts "$2" ;;
    *)
      printf '%s\n' "$me: no held-probe for release class '$1'" >&2
      return 0
      ;;
  esac
}

# held_receipts <dir> — a spooled receipt or a re-sync mark is part of the
# attention class: the close settles both, and either one left behind would be
# replayed into a later session by its tick.
held_receipts() {
  attention_dirty "$1" && return 0
  set +f
  for hr_f in "$1"/deferred-* "$1"/undrained-*; do
    if [ -L "$hr_f" ] || [ -f "$hr_f" ]; then
      set -f
      return 0
    fi
  done
  set -f
  return 1
}

stop_release() {
  case $1 in
    process) release_processes "$2" "$(stop_match "$3" "$2")" "$stop_pidfiles" "$5" ;;
    locks) release_locks "$2" ;;
    scratch) release_scratch "$2" ;;
    attention) release_attention "$3" "$2" ;;
    *)
      printf '%s\n' "$me: no release for class '$1'" >&2
      return 1
      ;;
  esac
}

# record_tier_field <dir> <name> <value> — write <dir>/<name> whole by rename,
# or remove it when <value> is empty.
record_tier_field() {
  if [ -n "$3" ]; then
    printf '%s\n' "$3" >"$1/$2.tmp" && mv -f -- "$1/$2.tmp" "$1/$2"
  else
    rm -f -- "$1/$2"
  fi
}

# recorded_profile <dir> <worker> <verb> — print the settings profile a
# launch recorded in <dir>/profile, for a recover or relaunch to resume under.
# A launch from before the record existed was a worker's, except a
# mission-control launch (its sessions are named mc-*), which always records
# one, so a missing record there is never read as the worker posture. An
# unusable record is refused, naming <verb>, with status 7.
recorded_profile() {
  if [ -e "$1/profile" ] || [ -L "$1/profile" ]; then
    rp_p=$(cat "$1/profile" 2>/dev/null) || rp_p=''
    case $rp_p in
      worker | tower | mission-control) ;;
      *)
        printf '%s\n' "$me: refusing to $3 $2: its recorded settings profile is unreadable or unknown" >&2
        return 7
        ;;
    esac
    printf '%s\n' "$rp_p"
    return 0
  fi
  case $2 in
    mc-*)
      printf '%s\n' "$me: refusing to $3 $2: a mission-control launch records its settings profile, and this one has none" >&2
      return 7
      ;;
  esac
  printf '%s\n' worker
}

# The opt-ins a launch was given (--mise-task-edit, --lefthook-edit,
# --spec-branch, --launcher), which a recover and a relaunch read back, are
# one file of `<key>=<value>` lines, named OPT_IN_PREFIX and the git blob id
# of its content. One rename writes the whole set, so a launch that fails part
# way leaves the earlier set or the new one, never a mix of the two. The name
# carries the id because the profile's path denies match case-sensitively and
# a default macOS filesystem does not:
# a worker could create the file through another spelling of a folder above it,
# which the deny of the name at any depth refuses, or through another spelling
# of the name itself, which leaves an entry find does not match exactly, or
# rewrite the file in place through that spelling, which breaks the id.
OPT_IN_PREFIX=planwright-opt-in.

# opt_in_id <dir> <lines> | opt_in_id <dir> --file <path>: the blob id of
# <lines> as the record stores them (each line newline-terminated), or of the
# bytes of <path>, hashed from <dir> so a launch and a recover started in
# different repositories name it alike.
opt_in_id() {
  if [ "$2" = --file ]; then
    oid_in=$3
  else
    oid_in=-
  fi
  {
    if [ "$oid_in" = - ]; then printf '%s\n' "$2"; else cat -- "$oid_in"; fi
  } | (
    cd -- "$1" || exit 1
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
    git hash-object --no-filters --stdin
  ) 2>/dev/null
}

# valid_spec_branch <branch>: the spec PR branch grammar --spec-branch accepts.
valid_spec_branch() {
  case $1 in
    planwright/flight/* | planwright/*/task-*) return 1 ;;
    planwright/[a-z0-9]*/[a-z0-9]*) ;;
    *) return 1 ;;
  esac
  case $1 in
    *[!a-z0-9/.-]* | */ | *//* | *..* | *.lock) return 1 ;;
  esac
  return 0
}

# opt_in_read <dir>: print the opt-in lines recorded in <dir>, nothing when it
# records none. Status 1 when the record is unusable: more than one, a name
# whose id the content does not hash to, a line outside the grammar or a key
# twice, or a marker of the one-file-per-opt-in layout this record replaced,
# which a worker could have written and so is never read, only refused. An old
# `launcher` file is ignored rather than refused, since every launch mission
# control made under that layout carries one, and ignoring it only withholds
# what it opened. The record is copied once to a private file, whose exact
# bytes are hashed and parsed, so nothing rewritten between the two is honoured.
opt_in_read() {
  [ -d "$1" ] || return 0
  [ -z "$(find "$1" -maxdepth 1 \( -name mise-task-edit -o -name lefthook-edit -o -name spec-branch \) -type f -print 2>/dev/null)" ] || return 1
  oi_f=$(find "$1" -maxdepth 1 -name "$OPT_IN_PREFIX*" -type f -print 2>/dev/null) || return 1
  [ -n "$oi_f" ] || return 0
  case $oi_f in
    *'
'*) return 1 ;;
  esac
  oi_id=${oi_f##*/"$OPT_IN_PREFIX"}
  case $oi_id in
    '' | *[!0-9a-f]*) return 1 ;;
  esac
  [ "${#oi_id}" -eq 40 ] || [ "${#oi_id}" -eq 64 ] || return 1
  oi_snap=$(mktemp "${TMPDIR:-/tmp}/planwright-opt-in-read.XXXXXX") || return 1
  if ! cp -- "$oi_f" "$oi_snap" || [ "$(opt_in_id "$1" --file "$oi_snap")" != "$oi_id" ] \
    || ! oi_body=$(cat -- "$oi_snap"); then
    rm -f -- "$oi_snap"
    return 1
  fi
  rm -f -- "$oi_snap"
  # The id covers the bytes; the lines must also be exactly what a write stores.
  [ -n "$oi_body" ] && [ "$(opt_in_id "$1" "$oi_body")" = "$oi_id" ] || return 1
  oi_seen=' '
  while IFS= read -r oi_line; do
    case $oi_line in
      mise_task_edit=1 | lefthook_edit=1 | launcher=mission-control) ;;
      spec_branch=*) valid_spec_branch "${oi_line#spec_branch=}" || return 1 ;;
      *) return 1 ;;
    esac
    case $oi_seen in
      *" ${oi_line%%=*} "*) return 1 ;;
    esac
    oi_seen="$oi_seen${oi_line%%=*} "
  done <<EOF
$oi_body
EOF
  printf '%s\n' "$oi_body"
}

# opt_in_write <dir> <lines>: record <lines> (empty: none) as the opt-in set,
# whole. A set that reads back unchanged is left alone with its session. A
# changed one retires that session first, then every record under any casing
# (on a case-insensitive filesystem a recased one is the name the new record
# would take) and the retired layout's markers, and renames the new record in
# last. Status 1 when it cannot: before the session is retired the earlier set
# stands; after, there is no session for a recover to resume under either set.
opt_in_write() {
  ow_old=$(opt_in_read "$1") || ow_old='unusable
'
  [ "$ow_old" != "$2" ] || return 0
  find "$1" -maxdepth 1 -name '.opt-in.*' -type f -exec rm -f -- {} + 2>/dev/null || :
  ow_tmp=''
  if [ -n "$2" ]; then
    ow_tmp=$(mktemp -- "$1/.opt-in.XXXXXX") || return 1
    if ! printf '%s\n' "$2" >"$ow_tmp" || ! ow_id=$(opt_in_id "$1" "$2") || [ -z "$ow_id" ]; then
      rm -f -- "$ow_tmp"
      return 1
    fi
  fi
  if ! rm -f -- "$1/session" \
    || ! find "$1" -maxdepth 1 \( -iname "$OPT_IN_PREFIX*" -o -name mise-task-edit -o -name lefthook-edit -o -name spec-branch -o -name launcher \) \
      -type f -exec rm -f -- {} + 2>/dev/null; then
    [ -z "$ow_tmp" ] || rm -f -- "$ow_tmp"
    return 1
  fi
  [ -n "$ow_tmp" ] || return 0
  # A directory or link left at the name would take the record inside it or
  # through it, where the read never looks.
  if [ ! -e "$1/$OPT_IN_PREFIX$ow_id" ] && [ ! -L "$1/$OPT_IN_PREFIX$ow_id" ]; then
    mv -f -- "$ow_tmp" "$1/$OPT_IN_PREFIX$ow_id" && return 0
  fi
  rm -f -- "$ow_tmp"
  return 1
}

# --- subcommands ------------------------------------------------------------

cmd_launch() {
  worker=''
  scope=''
  prompt_file=''
  run_cwd=''
  foreground=0
  resume_sid=''
  profile=''
  mc_token_arg=''
  tier_key=''
  tier_unit=''
  mise_edit=0
  lefthook_edit=0
  spec_branch=''
  launcher=''
  tier_model=''
  tier_effort=''
  tier_reserved=''
  while [ $# -gt 0 ]; do
    case $1 in
      --spec-branch)
        # A launch argument and nothing else, like --mise-task-edit; the
        # record writer holds the grammar and a refused one refuses the launch.
        [ $# -ge 2 ] && [ -z "$spec_branch" ] || usage
        valid_spec_branch "$2" || usage
        spec_branch=$2
        shift 2
        ;;
      --mise-task-edit)
        # The opt-in is a launch argument and nothing else (never config, the
        # checkout or the environment); a recover reads back what its launch
        # recorded.
        [ "$mise_edit" = 0 ] || usage
        mise_edit=1
        shift
        ;;
      --lefthook-edit)
        # Like --mise-task-edit: a launch argument and nothing else.
        [ "$lefthook_edit" = 0 ] || usage
        lefthook_edit=1
        shift
        ;;
      --launcher)
        # The launcher kind the session record names; mission-control-launch.sh
        # passes it for the workers it launches. Like --mise-task-edit: a
        # launch argument and nothing else.
        [ $# -ge 2 ] && [ -z "$launcher" ] && [ "$2" = mission-control ] || usage
        launcher=$2
        shift 2
        ;;
      --tier-model | --tier-effort)
        [ $# -ge 2 ] || usage
        # The closed enums allocation-select.sh keeps; allocation-adapt.sh
        # re-checks them when a relaunch hands them back.
        case $1:$2 in
          --tier-model:haiku | --tier-model:sonnet | --tier-model:opus | --tier-model:fable) tier_model=$2 ;;
          --tier-effort:low | --tier-effort:medium | --tier-effort:high) tier_effort=$2 ;;
          *) usage ;;
        esac
        shift 2
        ;;
      --tier-reserved)
        tier_reserved=yes
        shift
        ;;
      --tier-key)
        [ $# -ge 2 ] || usage
        # allocation-apply.sh's valid_key, so relaunch never meets a key it refuses.
        case $2 in
          '' | [!a-z]* | *[!a-z0-9_]*) usage ;;
        esac
        [ "${#2}" -le 64 ] || usage
        tier_key=$2
        shift 2
        ;;
      --tier-unit)
        [ $# -ge 2 ] || usage
        valid_field "$2" || usage
        tier_unit=$2
        shift 2
        ;;
      --mc-token)
        [ $# -ge 2 ] || usage
        case $2 in
          '' | *[!A-Za-z0-9._-]*) usage ;;
        esac
        mc_token_arg=$2
        shift 2
        ;;
      --prompt-file)
        [ $# -ge 2 ] || usage
        prompt_file=$2
        shift 2
        ;;
      --profile)
        [ $# -ge 2 ] || usage
        case $2 in
          worker | tower | mission-control) profile=$2 ;;
          *) usage ;;
        esac
        shift 2
        ;;
      --cwd)
        [ $# -ge 2 ] || usage
        run_cwd=$2
        shift 2
        ;;
      --foreground)
        foreground=1
        shift
        ;;
      --resume-session)
        # Internal: recover's relaunch arm.
        [ $# -ge 2 ] || usage
        resume_sid=$2
        shift 2
        ;;
      --)
        shift
        break
        ;;
      -*)
        usage
        ;;
      *)
        if [ -z "$worker" ]; then
          worker=$1
        elif [ -z "$scope" ]; then
          scope=$1
        else
          usage
        fi
        shift
        ;;
    esac
  done
  valid_field "${worker:-}" || {
    printf '%s\n' "$me: invalid worker handle" >&2
    exit 2
  }
  # The internal --resume-session seam gets the same ingress grammar as every
  # other input: cmd_recover validates the persisted sid before passing it,
  # but a direct invocation must not ride an out-of-grammar id into the argv.
  if [ -n "$resume_sid" ] && ! valid_reqid "$resume_sid"; then
    printf '%s\n' "$me: invalid --resume-session id" >&2
    exit 2
  fi
  # A resume reads its opt-ins from the record its launch wrote; one given here
  # would open the profile with no record for the next recover to keep.
  if [ -n "$resume_sid" ] && { [ "$mise_edit" = 1 ] || [ "$lefthook_edit" = 1 ] || [ -n "$launcher" ]; }; then
    printf '%s\n' "$me: --resume-session takes no opt-in (--mise-task-edit, --lefthook-edit, --launcher); a recover keeps the ones its launch recorded" >&2
    exit 2
  fi
  if [ -z "$resume_sid" ]; then
    valid_field "${scope:-}" || {
      printf '%s\n' "$me: invalid scope: $SCOPE_SHAPE" >&2
      exit 2
    }
    if [ -z "$prompt_file" ] || [ ! -r "$prompt_file" ]; then
      printf '%s\n' "$me: --prompt-file missing or unreadable" >&2
      exit 2
    fi
  fi
  refuse_bare "$@" || exit 2
  refuse_settings "$@" || exit 2
  refuse_mode_overrides "$@" || exit 2
  # The session is named after the handle (fleet-messaging D-8), so the handle
  # must also be a name the relay's grammar for this rung owns.
  if ! /bin/sh "$script_dir/orchestrate-relay.sh" validate-handle stream-json-persistent "$worker" 2>/dev/null; then
    printf '%s\n' "$me: refusing to launch: the worker handle is outside the relay's stream-json-persistent grammar (orchestrate-relay.sh validate-handle), which names the session" >&2
    exit 2
  fi
  # A recover relaunches under the fragment its launch recorded.
  if [ -n "$resume_sid" ] && [ -z "$profile" ]; then
    pf_dir=$(worker_dir "$worker") || exit 2
    profile=$(recorded_profile "$pf_dir" "$worker" recover) || exit 7
  fi
  [ -n "$profile" ] || profile=worker
  if [ "$mise_edit" = 1 ] && [ "$profile" != worker ]; then
    printf '%s\n' "$me: --mise-task-edit applies to the worker profile only" >&2
    exit 2
  fi
  if [ "$lefthook_edit" = 1 ] && [ "$profile" != worker ]; then
    printf '%s\n' "$me: --lefthook-edit applies to the worker profile only" >&2
    exit 2
  fi
  # A recover relaunches under the opt-ins its launch recorded.
  if [ -n "$resume_sid" ] && [ "$profile" = worker ]; then
    pf_dir=$(worker_dir "$worker") || exit 2
    pf_opt=$(opt_in_read "$pf_dir") || {
      printf '%s\n' "$me: refusing to recover $worker: its launch opt-in record cannot be trusted (more than one, content that does not hash to its name, a line outside the grammar, or a marker from before the record); launch it fresh to rewrite it" >&2
      exit 7
    }
    case $NL$pf_opt$NL in
      *"${NL}mise_task_edit=1$NL"*) mise_edit=1 ;;
    esac
    case $NL$pf_opt$NL in
      *"${NL}lefthook_edit=1$NL"*) lefthook_edit=1 ;;
    esac
    [ -n "$spec_branch" ] || spec_branch=$(printf '%s\n' "$pf_opt" | sed -n 's/^spec_branch=//p')
    case $NL$pf_opt$NL in
      *"${NL}launcher=mission-control$NL"*) launcher=mission-control ;;
    esac
  fi
  if [ -n "$spec_branch" ] && [ "$profile" != worker ]; then
    printf '%s\n' "$me: --spec-branch applies to the worker profile only" >&2
    exit 2
  fi
  if [ -n "$launcher" ] && [ "$profile" != worker ]; then
    printf '%s\n' "$me: --launcher applies to the worker profile only" >&2
    exit 2
  fi
  launch_settings=$(profile_settings_path "$profile") || exit 7
  dispatch_env=$(dispatch_env_path) || exit 8
  # The preflight proves the worker command guard, the hook only the worker
  # profile wires; the other profiles' approvals are pinned statically by
  # tests/test-launch-profiles.sh.
  gp_rc=0
  [ "$profile" != worker ] || guard_preflight "$dispatch_env" "${run_cwd:-$PWD}" || gp_rc=$?
  [ "$gp_rc" -eq 0 ] || exit "$gp_rc"
  gp_sets=''
  [ "$mise_edit" != 1 ] || gp_sets=mise
  [ "$lefthook_edit" != 1 ] || gp_sets="${gp_sets:+$gp_sets }lefthook"
  if [ -n "$gp_sets" ]; then
    # shellcheck disable=SC2086 # a word list of the hook's own name sets
    edit_hook_preflight "$dispatch_env" "${run_cwd:-$PWD}" $gp_sets || exit $?
  fi

  dir=$(worker_dir "$worker") || exit 2
  # The handle grammar blocks traversal tokens but not a symlink planted under
  # the fleet home, and this verb creates fifos and pid files inside whatever
  # it is handed. The close verb already refuses a symlinked state directory;
  # refusing it here too is what stops one being FOLLOWED in the first place,
  # which is the earlier and more useful of the two checks.
  [ ! -L "$dir" ] || {
    printf '%s\n' "$me: refusing to launch $worker: its state directory is a symlink" >&2
    exit 2
  }
  mkdir -p "$dir" || exit 2
  chmod 700 "$dir" 2>/dev/null || :
  # A lock left as a directory by the retired shape refuses every acquire, the
  # journal's included, so a relaunch clears it as `recover` does.
  clear_legacy_lock_dirs "$dir"
  case $? in
    0) ;;
    1)
      printf '%s\n' "$me: launch refused for $worker: a lock from before the upgrade may still be held" >&2
      exit 3
      ;;
    *) exit 2 ;;
  esac

  # Single launch initiator, on the same election `recover` uses. Two concurrent
  # launches for one worker otherwise both reach `supervise`, and the second
  # overwrites the first's pid files — orphaning a supervisor that nothing
  # records and nothing can close.
  #
  # The release is armed BEFORE the election, not after it: a signal landing in
  # the gap between a successful take and a later `trap` left the lock standing
  # with no holder. It covers the journal lock a `--foreground` launch goes on
  # to take in this same process, too.
  pw_lock_trap_install
  lock_take "$dir/launch.lock"
  lt_rc=$?
  if [ "$lt_rc" -eq 2 ]; then
    # A real error, not contention: something that is not a lock at the path,
    # or a parent this cannot write. The library has already said which.
    # Calling it "already in flight" would send an operator to look for a
    # launch that does not exist.
    printf '%s\n' "$me: cannot take the launch election for $worker (lock error)" >&2
    exit 2
  fi
  if [ "$lt_rc" -ne 0 ]; then
    printf '%s\n' "$me: a launch is already in flight for $worker (refused: single initiator)" >&2
    exit 3
  fi
  restart_gate "$dir" "$worker" launch || exit 3
  # The session's own: nothing it starts may pass for the restart.
  unset PLANWRIGHT_RESTART_TOKEN

  # The election ends when the first launch releases its lock, so a launch
  # arriving after that against a supervisor already up needs its own refusal:
  # it reaches the same double-supervisor outcome by the later route.
  if worker_alive "$dir"; then
    printf '%s\n' "$me: worker $worker is already running; launch refused" >&2
    exit 3
  fi

  if [ -n "$scope" ]; then
    printf '%s\n' "$scope" >"$dir/scope"
  fi
  # Written whole by rename, so a recover never reads a truncated record.
  if [ -z "$resume_sid" ]; then
    printf '%s\n' "$profile" >"$dir/profile.tmp" && mv -f "$dir/profile.tmp" "$dir/profile" || exit 2
    # The allocation key and unit the caller resolved this launch's tier at,
    # so a relaunch re-resolves at the same ones; a launch that names none
    # clears what a previous launch of this handle left.
    record_tier_field "$dir" tier_key "$tier_key" || exit 2
    record_tier_field "$dir" tier_unit "$tier_unit" || exit 2
    # A per-launch tier choice and reservation, so a relaunch keeps them.
    record_tier_field "$dir" tier_model "$tier_model" || exit 2
    record_tier_field "$dir" tier_effort "$tier_effort" || exit 2
    record_tier_field "$dir" tier_reserved "$tier_reserved" || exit 2
    # A session launched from inside another records it as its parent: a
    # worker's isolated step names the worker, a worker an orchestrator
    # dispatched names the orchestrator. The keeper routes its prompts by it
    # while the parent's own record names a program. The worker identity
    # wins, since only the rung that launched a worker sets it. Read before
    # this launch exports its own identity below.
    launch_parent=${PLANWRIGHT_WORKER_HANDLE:-${PLANWRIGHT_SESSION_HANDLE:-}}
    if ! valid_field "$launch_parent" || [ "$launch_parent" = "$worker" ]; then
      launch_parent=''
    fi
    record_tier_field "$dir" parent "$launch_parent" || exit 2
  fi
  # The worker identity its hooks key on (attention rows, liveness, and its
  # self-registration), and the inbound layer the messaging probe reads beside
  # the --settings profile (fleet-messaging D-8, D-17, D-19). A resume carries
  # no scope argument, so it reads back the one its launch persisted.
  id_scope=$scope
  [ -n "$id_scope" ] || id_scope=$(cat "$dir/scope" 2>/dev/null) || id_scope=''
  if ! valid_field "$id_scope"; then
    printf '%s\n' "$me: refusing to launch $worker: no worker scope (PLANWRIGHT_WORKER_SCOPE) to export; its launch recorded none" >&2
    exit 2
  fi
  # Only a worker carries the worker identity: the scripts that refuse a
  # worker (the force-push helper among them) must not refuse a tower or a
  # mission-control session.
  if [ "$profile" = worker ]; then
    PLANWRIGHT_WORKER_HANDLE=$worker
    PLANWRIGHT_WORKER_SCOPE=$id_scope
    export PLANWRIGHT_WORKER_HANDLE PLANWRIGHT_WORKER_SCOPE
  else
    unset PLANWRIGHT_WORKER_HANDLE PLANWRIGHT_WORKER_SCOPE PLANWRIGHT_WORKER_LAUNCH_TOKEN
  fi
  # Every session, whatever its profile, knows its own handle, so what it
  # launches can record it as the parent: the owner token is dropped below,
  # and an orchestrator's dispatches have no other way to name who sent them.
  PLANWRIGHT_SESSION_HANDLE=$worker
  export PLANWRIGHT_SESSION_HANDLE
  # The mission-control launcher's row token binds that session's decisions
  # to its registry row; no other session may inherit it. A recover is run by
  # whoever calls it, so the token comes from the recovered session's own row
  # (the field tower-queue.sh mc_token_ok reads), never from the caller.
  if [ "$profile" != mission-control ]; then
    unset PLANWRIGHT_MC_TOKEN
  elif [ -z "$resume_sid" ]; then
    # A fresh launch holds a token only as the launcher's explicit argument,
    # never one inherited from whoever runs it.
    if [ -n "$mc_token_arg" ]; then
      PLANWRIGHT_MC_TOKEN=$mc_token_arg
      export PLANWRIGHT_MC_TOKEN
    else
      unset PLANWRIGHT_MC_TOKEN
    fi
  else
    mc_tok=''
    if mc_root=$(/bin/sh "$FS" root 2>/dev/null </dev/null); then
      mc_tok=$(awk -F '\t' '$1 == "token" { print $2; exit }' "$mc_root/mission-control/sessions/$worker" 2>/dev/null) || mc_tok=''
    fi
    if [ -n "$mc_tok" ]; then
      PLANWRIGHT_MC_TOKEN=$mc_tok
      export PLANWRIGHT_MC_TOKEN
    else
      unset PLANWRIGHT_MC_TOKEN
    fi
  fi
  PLANWRIGHT_MESSAGING_INBOUND=accept
  export PLANWRIGHT_MESSAGING_INBOUND

  init_msg=$(mktemp "$dir/.init.XXXXXX") || exit 2
  if [ -n "$resume_sid" ]; then
    # Resume relaunch: no new prompt — the recovered session carries its
    # context; steering arrives later through the fifo.
    : >"$init_msg"
  else
    build_initial_msg "$prompt_file" "$init_msg" || {
      rm -f "$init_msg"
      exit 2
    }
  fi

  # An opted-in worker passes a profile generated for this launch from the
  # shipped one (scripts/worker-settings-generate.sh), written into its own
  # state folder, so every launch and recover of it reads the same shape; any
  # other launch passes the shipped profile itself. A profile the generator
  # cannot produce refuses the launch rather than falling back.
  if [ "$mise_edit" = 1 ] || [ "$lefthook_edit" = 1 ]; then
    gen_flags=''
    [ "$mise_edit" = 0 ] || gen_flags=--mise-task-edit
    [ "$lefthook_edit" = 0 ] || gen_flags="${gen_flags:+$gen_flags }--lefthook-edit"
    # shellcheck disable=SC2086 # a word list of the generator's own flags
    if ! gen_out=$(/bin/sh "$script_dir/worker-settings-generate.sh" $gen_flags "$launch_settings" "${run_cwd:-$PWD}" "$dir/worker-settings.json" </dev/null); then
      rm -f "$init_msg"
      printf '%s\n' "$me: refusing to launch $worker: cannot generate its per-launch settings profile for the opt-in ($gen_flags)" >&2
      exit 7
    fi
    launch_settings=$gen_out
  fi
  # Recorded after every refusal above, so a launch refused there leaves a
  # recover of the earlier session its own opt-in. A changed set retires that
  # session as it is written, so a failure after this (the cd below, a
  # supervisor that never starts) leaves no session to resume under either
  # set. A further opt-in joins these lines, so the set stays one write.
  if [ -z "$resume_sid" ]; then
    opt_lines=''
    [ "$mise_edit" = 0 ] || opt_lines='mise_task_edit=1'
    [ "$lefthook_edit" = 0 ] || opt_lines="${opt_lines:+$opt_lines
}lefthook_edit=1"
    [ -z "$spec_branch" ] || opt_lines="${opt_lines:+$opt_lines
}spec_branch=$spec_branch"
    [ -z "$launcher" ] || opt_lines="${opt_lines:+$opt_lines
}launcher=$launcher"
    opt_in_write "$dir" "$opt_lines" || {
      rm -f "$init_msg"
      printf '%s\n' "$me: refusing to launch $worker: cannot record its launch opt-ins" >&2
      exit 2
    }
  fi

  # The pinned launch shape (REQ-A1.3, D-12; fleet-autonomy D-10, D-19): the
  # environment-hardening wrapper in front (it execs the rest, so the fifos
  # below still attach to the CLI), then -p with stream-json both ways,
  # --verbose (required with -p stream-json output), the stdio permission
  # prompt tool (the receipt channel), the reviewed worker-settings fragment
  # (the mode source), and NEVER --bare.
  # A stream-json session never resumes on a background job's completion
  # notice. The wrapper turns this request into the session's
  # PLANWRIGHT_SESSION_BACKEND mark, which scripts/background-job-guard.sh
  # keys its refusal on, and drops any mark it inherits.
  PLANWRIGHT_LAUNCH_BACKEND=stream-json
  export PLANWRIGHT_LAUNCH_BACKEND
  # What the launch was given after `--`, for its record: the arguments are
  # wrapped from here on.
  lr_model='' lr_effort='' lr_prev=''
  for lr_a in "$@"; do
    case $lr_prev in
      --model) lr_model=$lr_a ;;
      --effort) lr_effort=$lr_a ;;
    esac
    case $lr_a in
      --model=*) lr_model=${lr_a#--model=} ;;
      --effort=*) lr_effort=${lr_a#--effort=} ;;
    esac
    lr_prev=$lr_a
  done
  lr_args=$dir/.launch-args.$$
  (umask 077 && /bin/sh "$LAUNCH_RECORD" encode "$@" >"$lr_args" </dev/null) || {
    rm -f "$init_msg" "$lr_args"
    printf '%s\n' "$me: refusing to launch $worker: its launch record cannot be written" >&2
    exit 2
  }
  # The worker has no pane: the starter's tmux context (a tower or mission
  # control running in tmux) would read, in its own per-step launches, as an
  # opt-in to tmux windows. Every start, recover and relaunch passes here.
  unset TMUX TMUX_PANE
  # --replay-user-messages: the CLI writes nothing to stdout for a user frame it
  # reads unless asked to, so without it a steer the session never read and
  # one it read look the same in the capture (see steer_scan).
  set -- "$dispatch_env" "$cli" -p --input-format stream-json --output-format stream-json \
    --verbose --replay-user-messages --permission-prompt-tool stdio --settings "$launch_settings" --name "$worker" "$@"
  if [ -n "$resume_sid" ]; then
    set -- "$@" --resume "$resume_sid"
  fi

  # Capture the TOWER's checkout before any cd: past this point the cwd is the
  # worker's, and an owner token hashed over that names a tower nobody
  # published (fleet-register.sh, "The CHECKOUT feeds the composite identity").
  tower_checkout=$(git rev-parse --show-toplevel 2>/dev/null) || tower_checkout=''
  [ -n "$tower_checkout" ] || tower_checkout=$(pwd)

  if [ -n "$run_cwd" ]; then
    cd "$run_cwd" || {
      rm -f "$init_msg" "$lr_args"
      printf '%s\n' "$me: --cwd not accessible" >&2
      exit 2
    }
  fi
  # The directory `relaunch` resumes in, since `--resume` finds a session only
  # from the directory it was started in.
  if [ -z "$resume_sid" ]; then
    { pwd -P >"$dir/cwd.tmp" && mv -f "$dir/cwd.tmp" "$dir/cwd"; } || {
      rm -f "$dir/cwd"
      printf '%s\n' "$me: cannot record the launch directory for $dir; relaunch will refuse this worker" >&2
    }
  fi

  # The spec root outside the work repository, which the worker's command
  # guard admits as its write zone (custom-spec-location D-15), computed once
  # here from the worker's own directory; an inherited value never stands in
  # for it.
  unset PLANWRIGHT_WORKER_SPEC_ROOT
  spec_zone=$(/bin/sh "$script_dir/worker-spec-root.sh" "$PWD" 2>/dev/null </dev/null) || spec_zone=''
  if [ -n "$spec_zone" ]; then
    PLANWRIGHT_WORKER_SPEC_ROOT=$spec_zone
    export PLANWRIGHT_WORKER_SPEC_ROOT
  fi

  # The session record the worker's command guard reads its self-approval
  # policy and unit identity from, rewritten from current config on every launch and recover; without one
  # the guard keeps to its read-only arm. An inherited path never stands in.
  # The record also names the worktree's scratch root, which every launch
  # and recover of the worker finds again; it becomes the worker's TMPDIR,
  # and only the worker's, so the supervisor keeps its temp files out of a
  # directory the worker may write to. The root is this worker's own, keyed by
  # worktree and handle (scripts/fleet-scratch.sh): every session mission
  # control launches from one checkout shares that worktree, and a final close
  # removes the root it recorded.
  unset PLANWRIGHT_WORKER_SESSION_RECORD
  mt_flag=''
  [ "$mise_edit" = 0 ] || mt_flag=--mise-task-edit
  lh_flag=''
  [ "$lefthook_edit" = 0 ] || lh_flag=--lefthook-edit
  session_record=$(/bin/sh "$script_dir/worker-session-record.sh" write "$PWD" --session "$worker" --scratch ${mt_flag:+"$mt_flag"} ${lh_flag:+"$lh_flag"} ${spec_branch:+--spec-branch "$spec_branch"} ${launcher:+--launcher "$launcher"} 2>/dev/null </dev/null) || session_record=''
  if [ -n "$session_record" ]; then
    PLANWRIGHT_WORKER_SESSION_RECORD=$session_record
    export PLANWRIGHT_WORKER_SESSION_RECORD
    scratch_root=$(sed -n 's/^scratch_root=//p' "$session_record" 2>/dev/null) || scratch_root=''
    if [ -n "$scratch_root" ]; then
      printf '%s\n' "$scratch_root" >"$dir/scratch-root" \
        || printf '%s\n' "$me: cannot record the scratch root for $dir; a final close will leave it to the worktree reclaim" >&2
      # A wrapper path holding `=` would read as one more assignment.
      case $1 in
        *=*) ;;
        *) set -- env "TMPDIR=$scratch_root" "$@" ;;
      esac
    fi
  fi

  # The sandbox profile (scripts/sandbox-launch.sh): off unless the
  # core_sandbox_launch setting and the profile's live switch are both on for
  # this launch. Under it the launch's settings are swapped for the merged
  # ones, and the session runs beside the record broker that writes the step
  # records its sandbox denies it. A spool inherited from a launching session
  # is never this one's.
  unset PLANWRIGHT_RECORD_SPOOL
  sbx_settings=''
  case $profile in
    worker | mission-control)
      sbx_rc=0
      sbx_out=$(/bin/sh "$script_dir/sandbox-launch.sh" --kind "$profile" --worktree "$PWD" --scratch "${scratch_root:-}" \
        --settings "$launch_settings" --state "$dir" </dev/null) || sbx_rc=$?
      case $sbx_rc in
        0)
          sbx_settings=$(printf '%s\n' "$sbx_out" | awk -F '\t' '$1 == "settings" { print $2; exit }')
          sbx_spool=$(printf '%s\n' "$sbx_out" | awk -F '\t' '$1 == "spool" { print $2; exit }')
          sbx_n=$# sbx_next=0
          for sbx_a in "$@"; do
            if [ "$sbx_next" = 1 ]; then
              sbx_a=$sbx_settings
              sbx_next=0
            fi
            [ "$sbx_a" != --settings ] || sbx_next=1
            set -- "$@" "$sbx_a"
          done
          shift "$sbx_n"
          PLANWRIGHT_RECORD_SPOOL=$sbx_spool
          export PLANWRIGHT_RECORD_SPOOL
          # The session's own process starts the broker as its child and then
          # execs the session, so worker.pid and the stop path's signals stay
          # the session's, and the broker ends when its parent does. The
          # broker holds none of the session's pipes, which would keep the
          # supervisor from seeing the session end.
          # shellcheck disable=SC2016 # expanded by the inner shell
          # It waits for the broker's ready mark first: a broker that did
          # not start ends the launch here, rather than every record call
          # waiting out its limit. A dead broker stays a zombie until reaped,
          # so the wait is bounded rather than keyed on its pid alone.
          set -- /bin/sh -c '"$1" record-broker --spool "$2" --worktree "$3" --scratch "$4" --session "$$" \
            </dev/null >>"$5" 2>&1 &
i=0
until [ -e "$2/.ready" ]; do
  if [ "$i" -ge 200 ]; then
    printf "%s\n" "fleet-streamjson: the record broker did not start; see $5" >&2
    exit 7
  fi
  sleep 0.05
  i=$((i + 1))
done
shift 5
exec "$@"' record-broker "$script_dir/../libexec/planwright" "$sbx_spool" "$PWD" "$scratch_root" \
            "$dir/record-broker.log" "$@"
          ;;
        3) ;;
        *)
          rm -f "$init_msg" "$lr_args"
          printf '%s\n' "$me: refusing to launch $worker: the sandbox profile applies to it and its launch under the profile was refused" >&2
          exit 7
          ;;
      esac
      ;;
  esac

  # What this start gives the session, which an as-launched relaunch resumes it
  # under or refuses by (scripts/fleet-relaunch-lib.sh). Written before the
  # session is there: one that ran without it could not be told apart from one
  # launched before the record existed.
  lr_root=$(hook_root_of "$dispatch_env" "$PWD") || lr_root=$script_dir/..
  lr_version=$(planwright_version "$lr_root")
  lr_owner=${PLANWRIGHT_TOWER_ID:-}
  case $lr_owner in *[!A-Za-z0-9._:-]*) lr_owner='' ;; esac
  lr_kind=launch
  [ -z "$resume_sid" ] || lr_kind=resume
  lr_rc=0
  /bin/sh "$LAUNCH_RECORD" write "$dir" --cwd "$PWD" --settings "$launch_settings" --root "$lr_root" \
    --policy "${session_record:-$dir/no-session-record}" --sandbox "$([ -n "$sbx_settings" ] && echo on || echo off)" \
    --sandbox-settings "$sbx_settings" --owner "$lr_owner" --model "$lr_model" --effort "$lr_effort" \
    --planwright "$lr_version" --args-file "$lr_args" </dev/null || lr_rc=$?
  rm -f "$lr_args"
  # What was kept of an earlier session goes last, after every refusal: until
  # then a recover can still bring that session back.
  if [ "$lr_rc" -eq 0 ] && [ -z "$resume_sid" ]; then
    { record_tier_field "$dir" launch-message "$bi_id" && kept_reset "$dir"; } || lr_rc=3
  fi
  if [ "$lr_rc" -ne 0 ] || ! run_record "$dir" "$lr_kind" "$lr_version"; then
    rm -f "$init_msg"
    printf '%s\n' "$me: refusing to launch $worker: its launch record cannot be written" >&2
    exit 2
  fi

  if [ "$foreground" = 1 ]; then
    # This process becomes the supervisor, so it is its own death handle; the
    # record has to land before supervise blocks.
    register_dispatch "$worker" "$scope" "$dir" "$tower_checkout" "$$"
    drop_tower_identity
    supervise "$worker" "$dir" "$init_msg" "$@"
    return $?
  fi
  # Detached: re-exec so the supervisor process records its OWN pid ($$ in a
  # backgrounded subshell would report this parent instead). Two visibility
  # guarantees the naive `>/dev/null 2>&1 &` form broke:
  #   1. The supervisor's stderr goes to a per-worker log, not /dev/null, so a
  #      startup failure (mkfifo, worker exec) is inspectable.
  #   2. `$self` (absolute) is used, not `$0`, so a relative invocation plus
  #      --cwd cannot silently fail to find the script.
  # Then confirm the supervisor actually came up before reporting success:
  # supervise writes supervisor.pid right after mkfifo, so its (re)appearance
  # is the "did the supervisor start" signal. A launch that never produces it
  # is surfaced as a failure with a non-zero exit, never an optimistic
  # `launched` over a dead supervisor.
  rm -f "$dir/supervisor.pid" "$dir/worker.pid" "$dir/supervisor.start" "$dir/worker.start" "$dir/result"
  # The drop runs before the `&`, never in an AND-list with it: bash would
  # background the whole list in a subshell that holds the caller's output
  # open for as long as the supervisor runs.
  (
    drop_tower_identity
    /bin/sh "$self" _supervise "$worker" "$dir" "$init_msg" "$@" \
      >/dev/null 2>>"$dir/supervisor.log" </dev/null &
  )
  # Confirm startup by a signal that survives a fast run: supervisor.pid
  # appears while the supervisor is live, and it removes that pid plus writes a
  # `result` on exit — so a run that already finished shows `result` even
  # though supervisor.pid is gone again. Either proves the supervisor came up;
  # a launch that produces neither within the window failed before mkfifo and
  # is surfaced, never reported as an optimistic `launched`.
  li=0
  while [ "$li" -lt 50 ]; do
    if [ -s "$dir/supervisor.pid" ] || [ -f "$dir/result" ]; then
      register_dispatch "$worker" "$scope" "$dir" "$tower_checkout"
      printf 'launched %s dir %s\n' "$worker" "$dir"
      return 0
    fi
    sleep 0.1
    li=$((li + 1))
  done
  printf '%s\n' "$me: detached supervisor for $worker did not start within 5s; see $dir/supervisor.log" >&2
  return 2
}

# worker_owner <worker> — print the session that launched the worker, read from
# the registry record the launch wrote, or nothing when no record names one.
# An unreadable registry names nobody too, as a worker with no recorded owner
# does: refusing every answer while the store cannot be read would leave each
# waiting worker stuck on its prompt.
worker_owner() {
  wo_reg=$(/bin/sh "$FS" registry 2>/dev/null) || return 0
  wo_tok=$(printf '%s\n' "$wo_reg" | awk -F'\t' -v w="$1" '($2 "") == (w "") { o = $4 } END { print o }') || return 0
  case $wo_tok in
    '' | - | unknown-owner | . | .. | *[!A-Za-z0-9._:-]*) return 0 ;;
  esac
  printf '%s\n' "$wo_tok"
}

# answer_owner_check <worker> — refuse (exit 3) an answer from a session that
# is not the worker's recorded owner. A caller with no identity of its own, or
# a worker with no recorded owner, is not refused: there is nobody to name.
answer_owner_check() {
  ao_owner=$(worker_owner "$1")
  [ -n "$ao_owner" ] || return 0
  ao_me=${PLANWRIGHT_TOWER_ID:-}
  case $ao_me in
    '' | *[!A-Za-z0-9._:-]*) return 0 ;;
  esac
  [ "$ao_me" != "$ao_owner" ] || return 0
  printf '%s\n' "$me: answer refused, nothing written: worker $1 is owned by $ao_owner and this session is $ao_me (pass --takeover to answer it anyway)" >&2
  exit 3
}

cmd_answer() {
  [ $# -ge 2 ] || usage
  worker=$1
  req=$2
  shift 2
  valid_field "$worker" || {
    printf '%s\n' "$me: invalid worker handle" >&2
    exit 2
  }
  valid_reqid "$req" || {
    printf '%s\n' "$me: invalid request id" >&2
    exit 2
  }
  mode=''
  resp_file=''
  deny_msg=''
  takeover=0
  while [ $# -gt 0 ]; do
    case $1 in
      --response-file)
        [ $# -ge 2 ] || usage
        mode='file'
        resp_file=$2
        shift 2
        ;;
      --allow)
        mode=allow
        shift
        ;;
      --deny)
        mode=deny
        shift
        ;;
      --message)
        [ $# -ge 2 ] || usage
        deny_msg=$2
        shift 2
        ;;
      --takeover)
        takeover=1
        shift
        ;;
      *)
        usage
        ;;
    esac
  done
  [ -n "$mode" ] || usage
  if [ "$mode" = 'file' ]; then
    if [ ! -r "$resp_file" ]; then
      printf '%s\n' "$me: --response-file missing or unreadable" >&2
      exit 2
    fi
    # Read one byte past the 64 KiB cap so an oversize body is REFUSED whole,
    # never silently truncated into a partial (invalid) JSON frame. (The
    # command substitution strips a trailing newline, so a cap-sized payload
    # plus its final newline still fits.)
    body=$(head -c 65537 <"$resp_file")
    if [ "$(printf '%s' "$body" | wc -c | tr -d ' ')" -gt 65536 ]; then
      printf '%s\n' "$me: --response-file exceeds the 64 KiB cap (refused, not truncated)" >&2
      exit 2
    fi
    # An empty body would emit '"response":' with no value — an invalid
    # frame on the worker's stdin. Refused fail-closed.
    if [ -z "$body" ]; then
      printf '%s\n' "$me: --response-file is empty" >&2
      exit 2
    fi
    # The response rides ONE line of the worker's stdin stream: an embedded
    # newline would inject extra frames into the protocol, so it is refused
    # (fail closed), never silently collapsed. (The command substitution
    # already stripped the trailing newline, so any count above zero is an
    # embedded one.)
    if [ "$(printf '%s' "$body" | wc -l | tr -d ' ')" != 0 ]; then
      printf '%s\n' "$me: --response-file must be single-line JSON (embedded newline refused)" >&2
      exit 2
    fi
    # Refused rather than wrapped: a bare tool input carries no verdict, and
    # guessing one could send an allow nobody meant.
    if ! is_permission_result "$body"; then
      printf '%s\n' "$me: --response-file refused: the body needs a top-level behavior of allow or deny, on one line: {\"behavior\":\"allow\",\"updatedInput\":{...the tool input...}} or {\"behavior\":\"deny\",\"message\":\"...\"}" >&2
      exit 2
    fi
    # A deny body with no message makes an error tool_result with empty
    # content, which the API rejects and which kills the worker. A text check,
    # not a parse (no jq here): it looks for a message holding something
    # besides whitespace and the escapes that decode to whitespace or a
    # control byte (\n \t \r \f \b, and a \u escape of 0000 through 0020 or
    # 007f), the same bytes the --deny path counts as blank, and refuses the
    # body whole.
    blank_esc='\\[ntrfb]|\\u00[01][0-9a-fA-F]|\\u0020|\\u007[fF]'
    real_esc='\\["\\/]|\\u([1-9a-fA-F][0-9a-fA-F]{3}|0[1-9a-fA-F][0-9a-fA-F]{2}|002[1-9a-fA-F]|00[3-689a-fA-F][0-9a-fA-F]|007[0-9a-eA-E])'
    if printf '%s' "$body" | grep -Eq '"behavior"[[:space:]]*:[[:space:]]*"deny"' \
      && ! printf '%s' "$body" | grep -Eq "\"message\"[[:space:]]*:[[:space:]]*\"($blank_esc|[[:space:]])*([^\"\\\\[:space:]]|$real_esc)"; then
      printf '%s\n' "$me: --response-file deny body needs a non-empty message (an empty deny kills the worker)" >&2
      exit 2
    fi
  fi
  dir=$(worker_dir "$worker") || exit 2
  [ -d "$dir" ] || {
    printf '%s\n' "$me: unknown worker $worker" >&2
    exit 2
  }
  [ "$takeover" = 1 ] || answer_owner_check "$worker"
  if [ "$mode" = 'file' ]; then
    # The body must be one object on its own, not merely yield a valid frame
    # once spliced in: `{...},"k":{...}` would close the response early and
    # add a key of its own to the envelope. Staged in the worker directory, as
    # scratch a close clears, since the body can carry tool input.
    resp_probe=$(mktemp "$dir/.frame.XXXXXX") || exit 2
    if ! printf '%s\n' "$body" >"$resp_probe"; then
      rm -f "$resp_probe"
      exit 2
    fi
    resp_why=$(frame_check "$resp_probe")
    resp_ok=$?
    rm -f "$resp_probe"
    if [ "$resp_ok" != 0 ]; then
      printf '%s\n' "$me: --response-file refused: $resp_why" >&2
      exit 2
    fi
  fi

  bound=$(input_write_bound)
  journal_lock "$dir" || exit 2
  state=$(journal_state "$dir" "$req")
  short=$(printf '%s' "$req" | cut -c1-8)
  now=$(now_epoch) || now=0
  case $state in
    '')
      journal_unlock "$dir"
      attention_failure "$worker" "$dir" \
        "undeliverable answer: request $short is not journaled for worker $worker (gone or never received) - answer NOT applied"
      exit 3
      ;;
    answered)
      journal_unlock "$dir"
      attention_failure "$worker" "$dir" \
        "undeliverable answer: request $short already answered for worker $worker - second answer NOT applied"
      exit 3
      ;;
    undeliverable)
      journal_unlock "$dir"
      attention_failure "$worker" "$dir" \
        "undeliverable answer: request $short already marked undeliverable for worker $worker"
      exit 3
      ;;
  esac

  case $mode in
    file)
      # $body was read and single-line-validated before the lock was taken.
      ;;
    allow)
      input_obj=$(json_input_object "$dir/req-$req.json" 2>/dev/null) || input_obj=''
      if [ -n "$input_obj" ]; then
        body=$(printf '{"behavior":"allow","updatedInput":%s}' "$input_obj")
      else
        body='{"behavior":"allow"}'
      fi
      ;;
    deny)
      # The API rejects an error tool_result with empty content (400) and the
      # worker dies, so a deny never carries a blank message: whitespace and
      # control bytes (which json_escape strips) count as blank, judged after
      # the cut so a long blank prefix cannot leave an empty remainder.
      deny_msg=$(printf '%s' "$deny_msg" | head -c 512)
      if [ -z "$(printf '%s' "$deny_msg" | tr -d '[:space:]\000-\037\177')" ]; then
        deny_msg='Denied by the supervisor; no reason given.'
      fi
      deny_esc=$(printf '%s' "$deny_msg" | json_escape)
      body=$(printf '{"behavior":"deny","message":"%s"}' "$deny_esc")
      ;;
  esac

  # A frame the check refuses writes nothing and leaves the request pending,
  # so a corrected answer can still land. A dead channel or a failed write is
  # a visible undeliverable verdict, never a silent drop.
  frame=$(mktemp "$dir/.frame.XXXXXX") || {
    journal_unlock "$dir"
    exit 2
  }
  if ! printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":%s}}\n' \
    "$req" "$body" >"$frame"; then
    rm -f "$frame"
    journal_unlock "$dir"
    exit 2
  fi
  # From the send until the request's state is written and reported, a signal
  # is only recorded, then the verb exits on it: acting mid-way would leave a
  # delivered answer pending, and a second answer would duplicate it.
  held_sig=''
  signals_record held_sig
  trap '' PIPE
  # The send runs in a subshell a signal recorded before it never reaches.
  if [ -n "$held_sig" ]; then
    rm -f "$frame"
    journal_unlock "$dir"
    printf '%s\n' "$me: answer interrupted, nothing written to worker $worker (request $short stays pending)" >&2
    exit "$held_sig"
  fi
  why=$(frame_send "$dir" "$frame" "$bound")
  sent=$?
  rm -f "$frame"
  case $sent in
    2)
      journal_unlock "$dir"
      printf '%s\n' "$me: answer refused, nothing written to worker $worker: $why (request $short stays pending)" >&2
      exit "${held_sig:-2}"
      ;;
    3)
      journal_set_state "$dir" "$req" undeliverable "$now"
      journal_unlock "$dir"
      attention_failure "$worker" "$dir" \
        "undeliverable answer: channel for worker $worker is dead (request $short) - recover the worker and re-ask"
      exit "${held_sig:-3}"
      ;;
    4)
      journal_unlock "$dir"
      printf '%s\n' "$me: answer not delivered to worker $worker: its input pipe has no reader (nothing opened it within fleet_input_write_timeout_seconds); nothing was written and request $short stays pending. The worker no longer reads its input: relaunch it (fleet-streamjson.sh relaunch $worker) and answer the request it asks again" >&2
      exit "${held_sig:-4}"
      ;;
    5)
      # Never answered again on this channel, whatever the worker made of it:
      # the frame has no end, so the next one would run into it.
      journal_set_state "$dir" "$req" undeliverable "$now"
      journal_unlock "$dir"
      printf '%s\n' "$me: undeliverable answer: worker $worker stopped reading its input part-way through the answer to request $short, so the frame may be half written and the channel is lost; $(way_back "$worker" "$dir"), and answer the request it asks again" >&2
      # The store refuses a text past 512 bytes, so the item carries no path.
      attention_failure "$worker" "$dir" \
        "undeliverable answer: worker $worker stopped reading part-way through the answer to request $short - the frame may be half written and the channel is lost: stop, then recover the worker, and answer the request it asks again"
      exit "${held_sig:-3}"
      ;;
    6)
      journal_unlock "$dir"
      printf '%s\n' "$me: answer not delivered to worker $worker: its launch message is still being written (not finished within fleet_input_write_timeout_seconds) or its start is being retried; nothing was written and request $short stays pending. Answer again once the worker has started" >&2
      exit "${held_sig:-4}"
      ;;
    7)
      journal_unlock "$dir"
      printf '%s\n' "$me: answer not delivered to worker $worker: its input channel is lost, an earlier frame having been cut short; nothing was written and request $short stays pending; $(way_back "$worker" "$dir"), and answer the request it asks again" >&2
      exit "${held_sig:-4}"
      ;;
    129 | 130 | 131 | 143)
      journal_unlock "$dir"
      printf '%s\n' "$me: answer interrupted, nothing written to worker $worker (request $short stays pending)" >&2
      exit "${held_sig:-$sent}"
      ;;
  esac
  if [ "$sent" = 0 ]; then
    # The answer reached the worker's stdin. If the state flip fails (disk
    # full, journal replaced), the row stays `pending` — which would let
    # alarm-scan fire a spurious escalation and a second `answer` re-deliver a
    # duplicate frame. Surface it rather than reporting a clean `answered`.
    if ! journal_set_state "$dir" "$req" answered "$now"; then
      journal_unlock "$dir"
      attention_failure "$worker" "$dir" \
        "answer for worker $worker request $short was delivered but the receipt could not be marked answered - the journal is stale, do not re-answer, investigate disk/store"
      exit "${held_sig:-2}"
    fi
    proj=$(journal_oldest_pending "$dir")
    journal_unlock "$dir"
    attention_sync "$worker" "$dir" "$proj"
    printf 'answered %s %s\n' "$worker" "$req"
    [ -z "$held_sig" ] || exit "$held_sig"
  else
    journal_set_state "$dir" "$req" undeliverable "$now"
    journal_unlock "$dir"
    attention_failure "$worker" "$dir" \
      "undeliverable answer: write to worker $worker stdin failed (request $short) - recover the worker and re-ask"
    exit "${held_sig:-3}"
  fi
}

# steer_scan <worker> <dir> <now> <grace> — report each steer the session never
# read. A frame the session reads comes back as a replay carrying its uuid
# (steer-acks). The CLI takes a waiting frame as the next turn the moment one
# ends, so a steer still unread <grace> seconds after a result or exit record
# written at or after it will not be read; nor will one written to an idle
# worker (its receipt row's last field), with no such record since, and
# unread <grace> seconds on, since no turn was running to delay it; nor,
# frames being read in order, any unread steer sent before one of those.
# Raised once per steer (its steer-lost-<id> mark) as a high-priority
# attention item with a push, printing `steer-lost <worker> <id>`. A runtime
# with no replay-since record predates the replay, and steers older than it
# are never judged, nor are those a restart answered for (steers-settled).
steer_scan() {
  ss_w=$1 ss_dir=$2 ss_now=$3 ss_grace=$4
  # Only regular files are read: opening a fifo would block the scan.
  [ -f "$ss_dir/steers" ] && [ ! -L "$ss_dir/steers" ] || return 0
  [ -f "$ss_dir/replay-since" ] && [ ! -L "$ss_dir/replay-since" ] || return 0
  # Readable too: an awk that cannot open it reads every steer as unread.
  if [ -e "$ss_dir/steer-acks" ] || [ -L "$ss_dir/steer-acks" ]; then
    [ -f "$ss_dir/steer-acks" ] && [ ! -L "$ss_dir/steer-acks" ] && [ -r "$ss_dir/steer-acks" ] || return 0
  fi
  ss_since=$(head -n 1 "$ss_dir/replay-since" 2>/dev/null) || return 0
  valid_posnum "${ss_since:-}" || return 0
  # The end epoch is the result record's third field, on either row kind.
  ss_end='' ss_kind=''
  if result_snapshot "$ss_dir"; then
    ss_kind=${rs_raw%%"$TAB"*}
    ss_end=${rs_raw#*"$TAB"*"$TAB"}
    ss_end=${ss_end%%"$NL"*}
    ss_end=${ss_end%%"$TAB"*}
    valid_posnum "${ss_end:-}" || ss_end=''
  fi
  # One line per unread steer: id, file, how it was judged (the record kind
  # that ended past it, result or exit; idle, on its own age; or later, when a
  # steer sent after it was judged unread, since the session reads frames in
  # order), and the age that judgement counts.
  ss_lost=$(awk -F'\t' -v acks="$ss_dir/steer-acks" -v settled="$ss_dir/steers-settled" -v since="$ss_since" -v end="$ss_end" \
    -v now="$ss_now" -v grace="$ss_grace" -v kind="$ss_kind" '
    BEGIN { while ((getline l < acks) > 0) { split(l, f, "\t"); seen[f[2]] = 1 }
      while ((getline l < settled) > 0) seen[l] = 1 }
    NF >= 4 && $1 ~ /^[0-9]+$/ && $1 + 0 >= since + 0 && !($4 in seen) {
      n++; id[n] = $4; file[n] = $3; sent[n] = $1 + 0; turn[n] = $5
    }
    # Ordered by send epoch, ties by row order (each row written under the
    # journal lock, one per send).
    END {
      last = -1; lastn = 0
      for (i = 1; i <= n; i++) {
        ended = end != "" && sent[i] <= end + 0
        if (ended && now - end >= grace + 0) { how[i] = kind; age[i] = now - end }
        else if (!ended && turn[i] == "idle" && now - sent[i] >= grace + 0) { how[i] = "idle"; age[i] = now - sent[i] }
        if (how[i] != "" && (sent[i] > last || (sent[i] == last && i > lastn))) { last = sent[i]; lastn = i }
      }
      for (i = 1; i <= n; i++) {
        if (how[i] == "" && (sent[i] < last || (sent[i] == last && i < lastn))) { how[i] = "later"; age[i] = now - sent[i] }
        if (how[i] != "") print id[i] "\t" file[i] "\t" how[i] "\t" age[i]
      }
    }
  ' "$ss_dir/steers" 2>/dev/null) || ss_lost=''
  while IFS="$TAB" read -r ss_id ss_file ss_how ss_age; do
    valid_reqid "${ss_id:-}" || continue
    mark_claim "$ss_dir/steer-lost-$ss_id" || continue
    # Cut from the front when long, marked, so the file name itself survives.
    ss_name=$(sanitize_printable "$ss_file" unnamed | awk '{ if (length($0) > 200) print "..." substr($0, length($0) - 196); else print }')
    case $ss_how in
      idle) ss_why="the worker was idle when it was sent ${ss_age}s ago and has not taken it" ;;
      exit) ss_why="the worker exited ${ss_age}s ago without taking it" ;;
      later) ss_why="it was sent ${ss_age}s ago and a steer sent after it was not taken either" ;;
      result) ss_why="its turn ended ${ss_age}s ago and the session did not take the message" ;;
      *) ss_why="it was not taken ${ss_age}s after its worker's last record" ;;
    esac
    ss_text="steer $(printf '%s' "$ss_id" | cut -c1-8) to worker $ss_w was never read: $ss_why - re-send $ss_name with fleet-streamjson.sh steer"
    # A report the store refused gives its mark back, so the next scan
    # retries; it was pushed once already, so the retry only writes the item.
    if [ -e "$ss_dir/steer-pushed-$ss_id" ] || [ -L "$ss_dir/steer-pushed-$ss_id" ]; then
      attention_item "$ss_w" "$ss_dir" "$ss_text"
    else
      attention_failure "$ss_w" "$ss_dir" "$ss_text"
    fi || {
      mark_claim "$ss_dir/steer-pushed-$ss_id" || :
      rm -f "$ss_dir/steer-lost-$ss_id" 2>/dev/null || :
      continue
    }
    rm -f "$ss_dir/steer-pushed-$ss_id" 2>/dev/null || :
    printf 'steer-lost %s %s\n' "$ss_w" "$ss_id"
  done <<SSLOST
$ss_lost
SSLOST
}

# steer_grace — the PLANWRIGHT_STREAMJSON_STEER_GRACE seconds steer_scan waits
# after a result or exit record, or after an idle steer is sent (default 60).
steer_grace() {
  sg_v=${PLANWRIGHT_STREAMJSON_STEER_GRACE:-60}
  valid_posnum "$sg_v" || {
    printf '%s\n' "$me: invalid PLANWRIGHT_STREAMJSON_STEER_GRACE '$(sanitize_printable "$sg_v" '?' | cut -c1-32)'; using 60" >&2
    sg_v=60
  }
  printf '%s\n' "$sg_v"
}

# steer <worker> --message-file <file> — see the header. Delivered through
# frame_send under the journal lock, as `answer` is, but the frame is a USER
# turn, and the only state it writes is its own receipt row.
cmd_steer() {
  [ $# -ge 1 ] || usage
  worker=$1
  shift
  valid_field "$worker" || {
    printf '%s\n' "$me: invalid worker handle" >&2
    exit 2
  }
  st_file=''
  st_retask=''
  while [ $# -gt 0 ]; do
    case $1 in
      --message-file)
        [ $# -ge 2 ] || usage
        st_file=$2
        shift 2
        ;;
      --retask)
        [ $# -ge 2 ] || usage
        case $2 in *[![:space:]]*) ;; *) usage ;; esac
        st_retask=$2
        shift 2
        ;;
      *) usage ;;
    esac
  done
  [ -n "$st_file" ] || usage
  if [ ! -f "$st_file" ] || [ ! -r "$st_file" ]; then
    printf '%s\n' "$me: --message-file missing or unreadable" >&2
    exit 2
  fi
  # One byte past the cap, so an oversize message is refused whole rather
  # than truncated into a message the worker reads as complete.
  st_bytes=$(head -c 65537 <"$st_file" | wc -c | tr -d ' ')
  if [ "$st_bytes" -gt 65536 ]; then
    printf '%s\n' "$me: --message-file exceeds the 64 KiB cap (refused, not truncated)" >&2
    exit 2
  fi
  if [ "$(tr -d '[:space:]' <"$st_file" | wc -c | tr -d ' ')" = 0 ]; then
    printf '%s\n' "$me: --message-file is empty" >&2
    exit 2
  fi
  dir=$(worker_dir "$worker") || exit 2
  [ -d "$dir" ] || {
    printf '%s\n' "$me: unknown worker $worker" >&2
    exit 2
  }
  # The receipt row carries the path, made absolute because an unread-steer
  # report names it to a reader in another directory; a tab or newline in it
  # would split the row, so such a path is refused rather than recorded
  # mangled.
  case $st_file in
    /*) st_row_file=$st_file ;;
    *) st_row_file="$PWD/$st_file" ;;
  esac
  case $st_row_file in
    *"$TAB"* | *"$NL"*)
      printf '%s\n' "$me: --message-file path may not contain a tab or newline" >&2
      exit 2
      ;;
  esac
  # The re-task check and the frame read one snapshot, so the file cannot
  # change between the verdict and the delivery.
  st_snap=$(mktemp "$dir/.steer.XXXXXX") || exit 2
  if ! cat -- "$st_file" >"$st_snap"; then
    rm -f "$st_snap"
    exit 2
  fi
  st_override=0
  /bin/sh "$script_dir/retask-guard.sh" check "$st_snap" --to "$worker" \
    --hint "nothing was written to worker $worker; pass --retask <reason> to override, which is logged" >/dev/null
  case $? in
    0) ;;
    5)
      if [ -z "$st_retask" ]; then
        rm -f "$st_snap"
        exit 5
      fi
      if ! /bin/sh "$script_dir/retask-guard.sh" log --check --via steer --to "$worker" --reason "$st_retask"; then
        rm -f "$st_snap"
        printf '%s\n' "$me: steer refused, nothing written to worker $worker: its re-task override could not be logged" >&2
        exit 2
      fi
      st_override=1
      ;;
    *)
      rm -f "$st_snap"
      printf '%s\n' "$me: steer refused, nothing written to worker $worker: the re-task check did not run" >&2
      exit 2
      ;;
  esac

  st_bound=$(input_write_bound)
  # Before the lock, whose hold is short: a conversation that grows meanwhile
  # only makes this place too early.
  st_from=$(steer_from "$dir")
  journal_lock "$dir" || {
    rm -f "$st_snap"
    exit 2
  }
  restart_gate "$dir" "$worker" steer || {
    rm -f "$st_snap"
    journal_unlock "$dir"
    exit 3
  }
  now=$(now_epoch) || now=0
  st_body=$(json_escape_file "$st_snap")
  st_esc=$?
  rm -f "$st_snap"
  [ "$st_esc" = 0 ] || {
    journal_unlock "$dir"
    exit 2
  }
  # A v4 uuid is the shape the CLI takes for a user frame's own uuid.
  st_id=$(uuid_v4) || {
    journal_unlock "$dir"
    printf '%s\n' "$me: steer refused, nothing written to worker $worker: no steer id could be drawn" >&2
    exit 2
  }
  st_frame=$(mktemp "$dir/.frame.XXXXXX") || {
    journal_unlock "$dir"
    exit 2
  }
  # The header is the buffer-paste relay's (scripts/orchestrate-relay.sh), so a
  # worker reads a tower message the same way on every rung. The uuid is the
  # one the session's replay carries back when it reads the frame.
  if ! printf '{"type":"user","uuid":"%s","message":{"role":"user","content":[{"type":"text","text":"[planwright tower relay -> %s]\\n%s"}]}}\n' \
    "$st_id" "$worker" "$st_body" >"$st_frame"; then
    rm -f "$st_frame"
    journal_unlock "$dir"
    exit 2
  fi
  # A steer opens a new turn, so the previous turn's result stops speaking for
  # the worker: left in place, status and the stuck detector read a worker
  # mid-turn as completed, and a reaper closes it. Set aside BEFORE the send,
  # since the new turn's own result can land the moment the frame does, and
  # put back with `ln` on a send that delivered nothing: it fails rather than
  # overwrite the end record a supervisor exiting meanwhile writes. From here
  # until the result and the receipt are settled, a signal is only recorded,
  # then the verb exits on it, as `answer` does.
  held_sig=''
  signals_record held_sig
  st_prev=''
  st_turn=busy
  # A resumed session waits for its first frame with no result on record (a
  # recover clears it) while its capture still ends at its last turn's result.
  if [ -f "$dir/events.jsonl" ] && [ ! -L "$dir/events.jsonl" ]; then
    case $(tail -n 1 "$dir/events.jsonl" 2>/dev/null) in
      *'"type":"result"'*) st_turn=idle ;;
    esac
  fi
  if [ -f "$dir/result" ]; then
    st_turn=idle
    st_prev="$dir/.result.steer"
    # A rename a signal ends after it landed still counts as set aside. Under
    # the lock any set-aside already there is a killed steer's, never ours.
    rm -f "$st_prev"
    mv -f "$dir/result" "$st_prev" 2>/dev/null \
      || { [ -e "$st_prev" ] && [ ! -e "$dir/result" ]; } || st_prev=''
  fi
  # The launch message is read first and opens a turn, whatever an earlier run
  # of this handle left at the end of the capture.
  [ ! -e "$dir/.init.waiting" ] || st_turn=busy
  trap '' PIPE
  # The send runs in a subshell a signal recorded before it never reaches.
  if [ -n "$held_sig" ]; then
    rm -f "$st_frame"
    if [ -n "$st_prev" ]; then
      ln "$st_prev" "$dir/result" 2>/dev/null || :
      rm -f "$st_prev"
    fi
    journal_unlock "$dir"
    printf '%s\n' "$me: steer interrupted, nothing written to worker $worker" >&2
    exit "$held_sig"
  fi
  # A frame sent before the session's init event is lost if that attempt ends,
  # so it is kept for the retry or the failure report, which read it under the
  # same lock. Judged before the send too: an attempt that ends by itself
  # takes the mark with it.
  st_wait=0
  [ ! -e "$dir/.init.waiting" ] || st_wait=1
  steer_store "$dir" "$st_id" "$st_frame" "$st_from" "$([ "$st_override" = 0 ] || printf '%s' "$st_retask")" \
    || printf '%s\n' "$me: this steer cannot be kept: unless a line below says otherwise, relaunch --as-launched will refuse worker $worker until its conversation shows the message as read" >&2
  st_why=$(frame_send "$dir" "$st_frame" "$st_bound")
  st_sent=$?
  [ "$st_sent" = 0 ] || steer_drop "$dir" "$st_id"
  if [ "$st_sent" = 0 ] && { [ "$st_wait" = 1 ] || [ -e "$dir/.init.waiting" ] || [ -e "$dir/.init.expired" ]; }; then
    steer_keep "$dir" "$st_frame" \
      || printf '%s\n' "$me: the steer was delivered, but it could not be kept for a retry: if worker $worker has to be started again, send it again" >&2
  fi
  rm -f "$st_frame"
  if [ -n "$st_prev" ]; then
    [ "$st_sent" = 0 ] || ln "$st_prev" "$dir/result" 2>/dev/null || :
    rm -f "$st_prev"
  fi
  case $st_sent in
    2)
      journal_unlock "$dir"
      printf '%s\n' "$me: steer refused, nothing written to worker $worker: $st_why" >&2
      exit "${held_sig:-2}"
      ;;
    3)
      journal_unlock "$dir"
      printf '%s\n' "$me: steer not delivered: channel for worker $worker is dead (recover the worker first)" >&2
      exit "${held_sig:-3}"
      ;;
    4)
      journal_unlock "$dir"
      printf '%s\n' "$me: steer not delivered to worker $worker: its input pipe has no reader (nothing opened it within fleet_input_write_timeout_seconds); nothing was written. Relaunch it first (fleet-streamjson.sh relaunch $worker)" >&2
      exit "${held_sig:-4}"
      ;;
    5)
      journal_unlock "$dir"
      printf '%s\n' "$me: steer not delivered: worker $worker stopped reading its input part-way through it, so the frame may be half written and the channel is lost; $(way_back "$worker" "$dir"), and send it again" >&2
      exit "${held_sig:-3}"
      ;;
    6)
      journal_unlock "$dir"
      printf '%s\n' "$me: steer not delivered to worker $worker: its launch message is still being written (not finished within fleet_input_write_timeout_seconds) or its start is being retried; nothing was written. Send it again once the worker has started" >&2
      exit "${held_sig:-4}"
      ;;
    7)
      journal_unlock "$dir"
      printf '%s\n' "$me: steer not delivered to worker $worker: its input channel is lost, an earlier frame having been cut short; nothing was written; $(way_back "$worker" "$dir"), and send it again" >&2
      exit "${held_sig:-4}"
      ;;
    129 | 130 | 131 | 143)
      journal_unlock "$dir"
      printf '%s\n' "$me: steer interrupted, nothing written to worker $worker" >&2
      exit "${held_sig:-$st_sent}"
      ;;
  esac
  if [ "$st_sent" = 0 ]; then
    if ! end_row "$dir/steers" \
      || ! printf '%s\t%s\t%s\t%s\t%s\n' "$now" "$st_bytes" "$st_row_file" "$st_id" "$st_turn" >>"$dir/steers"; then
      # Without kept/since an as-launched relaunch is certain of no steer.
      if rm -f -- "$dir/kept/since"; then
        st_then="relaunch --as-launched refuses worker $worker until it is launched afresh"
      else
        st_then="that could not be noted either: relaunch --as-launched may lose this message without naming it, so do not use it on worker $worker before its conversation shows the message as read"
      fi
      printf '%s\n' "$me: the steer was delivered, but its receipt could not be written, so it will not be reported if it goes unread; $st_then" >&2
    fi
    journal_unlock "$dir"
    [ "$st_override" = 0 ] || /bin/sh "$script_dir/retask-guard.sh" log --via steer --to "$worker" --reason "$st_retask" \
      || printf '%s\n' "$me: the steer was delivered, but its re-task override could not be logged" >&2
    # A worker that was not idle is running a turn: the CLI reads the frame
    # only once the tool call in flight returns or the turn ends.
    [ "$st_turn" = idle ] \
      || printf '%s\n' "$me: worker $worker is mid-turn: the message is queued, and the session reads it when its current tool call returns or its turn ends, so a long-running command delays it" >&2
    printf 'steered %s %s\n' "$worker" "$st_bytes"
    [ -z "$held_sig" ] || exit "$held_sig"
  else
    journal_unlock "$dir"
    printf '%s\n' "$me: steer not delivered: write to worker $worker stdin failed (recover the worker first)" >&2
    exit "${held_sig:-3}"
  fi
}

# _frame-check <file> — internal: the fifo write discipline's verdict on a
# frame file, printed as `frame ok` or `frame refused: <reason>`, for fixtures
# that need the check without a live channel.
cmd__frame_check() {
  [ $# -eq 1 ] || usage
  if fc_why=$(frame_check "$1"); then
    echo "frame ok"
  else
    printf '%s\n' "frame refused: $fc_why"
    exit 2
  fi
}

# recover_launcher_row <worker> <dir>: a mission-control launcher's worker
# never runs without its registry row, since the row is what the keeper and
# the escalate watcher key a program's workers on. A row that is there is left
# alone; one that is gone is restored, never replaced, from the copy the launch
# kept in the worker's directory (same file mode as the row, which carries the
# launch token); a worker the launcher's dispatch record names but no copy
# covers is refused, exit 3, since no row can be rebuilt without inventing a
# token. A worker the launcher never launched has nothing to restore, and
# neither has one a program's session dispatched whose adoption into the
# launcher's registry did not land: it records a parent and a tier unit other
# than mission-control:<worker>, the unit every launch of the launcher's own
# records.
recover_launcher_row() {
  rl_root=$(/bin/sh "$FS" root 2>/dev/null </dev/null) || return 0
  rl_row="$rl_root/mission-control/sessions/$1"
  if [ -e "$rl_row" ] || [ -L "$rl_row" ]; then
    return 0
  fi
  rl_copy="$2/launcher-row"
  if [ ! -f "$rl_copy" ] || [ -L "$rl_copy" ]; then
    if [ -s "$2/parent" ] && [ "$(cat "$2/tier_unit" 2>/dev/null)" != "mission-control:$1" ]; then
      return 0
    fi
    rl_owner=$(awk -F '\t' 'NR == 1 { print $3 }' "$rl_root/dispatch-markers/$1" 2>/dev/null) || rl_owner=''
    case $rl_owner in
      mission-control:*)
        printf '%s\n' "$me: recovery refused for $1: it was launched by mission-control but has no launcher registry row and no copy of one to restore" >&2
        exit 3
        ;;
    esac
    return 0
  fi
  rl_tmp="$rl_row.tmp.$$"
  if (umask 077 && mkdir -p "$rl_root/mission-control/sessions" && cp "$rl_copy" "$rl_tmp") 2>/dev/null \
    && { ln "$rl_tmp" "$rl_row" 2>/dev/null || [ -f "$rl_row" ]; }; then
    rm -f "$rl_tmp"
    return 0
  fi
  rm -f "$rl_tmp"
  printf '%s\n' "$me: recovery refused for $1: its launcher registry row is gone and could not be restored from its launch's copy" >&2
  exit 3
}

cmd_recover() {
  [ $# -ge 1 ] || usage
  worker=$1
  shift
  valid_field "$worker" || {
    printf '%s\n' "$me: invalid worker handle" >&2
    exit 2
  }
  foreground=''
  rc_cwd=''
  while [ $# -gt 0 ]; do
    case $1 in
      --foreground)
        foreground=--foreground
        shift
        ;;
      --cwd)
        [ $# -ge 2 ] || usage
        rc_cwd=$2
        # Checked here, not left to the launch: an empty one would be dropped
        # and resume in the caller's directory, and a missing one would read
        # as a failed resume and halt the unit.
        [ -n "$rc_cwd" ] && [ -d "$rc_cwd" ] || {
          printf '%s\n' "$me: recover --cwd must name an existing directory" >&2
          exit 2
        }
        shift 2
        ;;
      --)
        shift
        break
        ;;
      *)
        usage
        ;;
    esac
  done
  dir=$(worker_dir "$worker") || exit 2
  [ -d "$dir" ] || {
    printf '%s\n' "$me: unknown worker $worker" >&2
    exit 2
  }

  # The launch this ends in refuses bare and safe mode, in the environment or
  # the extra args; asked first, a refusal leaves the last run's record and
  # its receipts as they were. A missing wrapper is said first, as itself.
  dispatch_env_path >/dev/null || exit 8
  refuse_bare "$@" || exit 2
  restart_gate "$dir" "$worker" recover || exit 3

  # `recover` is the verb an operator reaches for when a worker is stuck, so it
  # is where a fleet home predating the symlink primitive gets its in-place
  # upgrade: one lock left as a directory by the retired shape refuses every
  # acquire for this worker, including the election below. A clear that fails
  # is fatal here rather than swallowed: the election would otherwise report
  # contention for a condition that will not clear.
  clear_legacy_lock_dirs "$dir"
  case $? in
    0) ;;
    1)
      printf '%s\n' "$me: recovery refused for $worker: a lock from before the upgrade may still be held" >&2
      exit 3
      ;;
    *) exit 2 ;;
  esac
  receipt_requeue "$dir"

  # Single recovery initiator (REQ-E1.5): the election refuses a concurrent
  # second attempt rather than racing it, and breaks a lock whose holder's
  # process is gone — without that break, one SIGKILL between the election and
  # the release wedges `recover` for this worker permanently. The release is
  # armed before the take for the same reason: a signal landing in the gap
  # would leave the lock standing with no holder.
  pw_lock_trap_install
  lock_take "$dir/recover.lock"
  lt_rc=$?
  if [ "$lt_rc" -eq 2 ]; then
    printf '%s\n' "$me: cannot take the recovery election for $worker (lock error)" >&2
    exit 2
  fi
  if [ "$lt_rc" -ne 0 ]; then
    printf '%s\n' "$me: recovery already in progress for $worker (refused: single initiator)" >&2
    exit 3
  fi
  restart_gate "$dir" "$worker" recover || exit 3

  # Orphan liveness BEFORE --resume (REQ-E1.5): a still-alive worker or
  # supervisor is not orphaned; resuming over it would fork the session.
  for pidfile in worker.pid supervisor.pid; do
    pid=$(cat "$dir/$pidfile" 2>/dev/null) || pid=''
    if valid_posnum "${pid:-}" && pidfile_live "$dir" "$pidfile"; then
      printf '%s\n' "$me: $pidfile ($pid) still alive for $worker - not orphaned, recovery refused" >&2
      exit 3
    fi
  done

  # A run retired for running without planwright is not retried: a resume
  # starts the same launch settings, which would be retired the same way.
  rc_last=$(head -n 1 "$dir/result" 2>/dev/null) || rc_last=''
  case $rc_last in
    *"${TAB}cause=hook-missing" | *"${TAB}cause=plugin-missing")
      printf '%s\n' "$me: recovery refused for $worker: its last run was stopped for running without planwright (${rc_last##*"$TAB"}), and a resume would start it the same way; launch it fresh once its launch settings load planwright@planwright with its hooks (no bare or safe mode, no disableAllHooks)" >&2
      exit 7
      ;;
  esac

  sid=$(cat "$dir/session" 2>/dev/null) || sid=''
  if ! valid_reqid "${sid:-}"; then
    attention_failure "$worker" "$dir" \
      "resume halt: worker $worker has no usable persisted session_id - unit halted awaiting operator direction"
    printf '%s\n' "$me: no usable session_id for $worker; halt (REQ-E1.5)" >&2
    exit 4
  fi

  recover_launcher_row "$worker" "$dir"

  rm -f "$dir/result"
  if [ $# -gt 0 ]; then
    set -- -- "$@"
  fi
  # `$self` (absolute), not `$0`. In detached mode `launch` now blocks until
  # the resumed supervisor writes supervisor.pid (or reports failure), so this
  # recover holds recover.lock until the new supervisor is actually up: a
  # second recover cannot slip into the old release-before-startup window and
  # fork the session, and a silently-failed detached resume now returns
  # non-zero here instead of a false `recovered`.
  if /bin/sh "$self" launch "$worker" --resume-session "$sid" ${rc_cwd:+--cwd "$rc_cwd"} ${foreground:+"$foreground"} "$@"; then
    printf 'recovered %s session %s\n' "$worker" "$sid"
  else
    ec=$?
    # The relaunch's own refusal (a launch already in flight, or a supervisor
    # that came up under someone else) is not a resume failure: halting the
    # unit on it would tell the operator to intervene while a perfectly good
    # launch is running. Pass the refusal through instead.
    if [ "$ec" = 3 ]; then
      printf '%s\n' "$me: relaunch for $worker refused; another launch holds this worker" >&2
      exit 3
    fi
    attention_failure "$worker" "$dir" \
      "resume halt: --resume relaunch for worker $worker failed (exit $ec) - unit halted awaiting operator direction"
    printf '%s\n' "$me: --resume relaunch failed for $worker (exit $ec); halt (REQ-E1.5)" >&2
    exit 5
  fi
}

# own_lock_holder <pid> <dir> — 0 when <pid> is one of the worker's own
# processes: its supervisor, the supervisor's tick child, or the process a
# `--foreground` launch or recover runs the supervisor under. Their locks are
# the worker itself rather than an operation in flight, and the stop ends them.
own_lock_holder() {
  oh_sup=$(cat "$2/supervisor.pid" 2>/dev/null) || return 1
  valid_posnum "${oh_sup:-}" || return 1
  [ "$1" != "$oh_sup" ] || return 0
  [ "$(ps -o ppid= -p "$1" 2>/dev/null | tr -d ' ')" != "$oh_sup" ] || return 0
  [ "$(ps -o ppid= -p "$oh_sup" 2>/dev/null | tr -d ' ')" != "$1" ] || return 0
  return 1
}

# A worker's settings profile is read at session start and its session record
# is resolved from config at launch, so a change reaches a running worker only
# through this verb. Everything the resume depends on is checked before the
# stop, so a worker this cannot resume is left running rather than closed.
cmd_relaunch() {
  [ $# -ge 1 ] || usage
  worker=$1
  shift
  valid_field "$worker" || {
    printf '%s\n' "$me: invalid worker handle" >&2
    exit 2
  }
  rx_grace=''
  rx_has_grace=0
  rx_as=0
  rx_opt=''
  while [ $# -gt 0 ]; do
    case $1 in
      --as-launched)
        rx_as=1
        shift
        ;;
      --grace)
        [ $# -ge 2 ] || usage
        rx_grace=$2
        rx_has_grace=1
        shift 2
        ;;
      *)
        usage
        ;;
    esac
  done
  # The stop refuses it too, but only once the restart has begun.
  if [ "$rx_as$rx_has_grace" = 11 ]; then
    load_stop_lib
    stop_grace_ok "$rx_grace" || {
      stop_grace_refusal
      exit 2
    }
  fi
  dir=$(worker_dir "$worker") || exit 2
  [ -d "$dir" ] || {
    printf '%s\n' "$me: unknown worker $worker" >&2
    exit 2
  }
  [ ! -L "$dir" ] || {
    printf '%s\n' "$me: refusing to relaunch $worker: its state directory is a symlink" >&2
    exit 2
  }
  # The recover this ends in refuses bare and safe mode; asked before the
  # stop, a refusal leaves the worker running. A missing wrapper is said
  # first, as itself.
  dispatch_env_path >/dev/null || exit 8
  refuse_bare || exit 2
  # Outside `lock_classes`, so neither the stop below nor any other stop
  # breaks it: a second relaunch cannot land its stop inside this one's recover.
  pw_lock_trap_install
  lock_take "$dir/relaunch.lock"
  case $? in
    0) ;;
    1)
      printf '%s\n' "$me: a relaunch is already in flight for $worker (refused: single initiator)" >&2
      exit 3
      ;;
    *)
      printf '%s\n' "$me: cannot take the relaunch election for $worker (lock error)" >&2
      exit 2
      ;;
  esac
  restart_gate "$dir" "$worker" relaunch || exit 3
  [ "$rx_as" = 0 ] || restart_begin "$dir"
  worker_alive "$dir" || {
    printf '%s\n' "$me: worker $worker is not running; relaunch refused (a stopped worker is resumed with recover)" >&2
    exit 3
  }
  clear_legacy_lock_dirs "$dir"
  case $? in
    0) ;;
    1)
      printf '%s\n' "$me: relaunch refused for $worker: a lock from before the upgrade may still be held" >&2
      exit 3
      ;;
    *) exit 2 ;;
  esac
  # A lock held by another live process is an operation in flight (an answer,
  # a steer, a recover) that the stop would cut short. Best effort: one taken
  # between this check and the stop is broken by it, as by any stop.
  for rx_l in $lock_classes; do
    [ -L "$dir/$rx_l" ] || continue
    rx_tok=$(pw_lock_owner "$dir/$rx_l")
    [ -n "$rx_tok" ] || continue
    pw_lock_owner_alive "$rx_tok" || continue
    own_lock_holder "${rx_tok%%-*}" "$dir" && continue
    printf '%s\n' "$me: $rx_l for $worker has a live holder (an operation in flight) that a stop would cut short; relaunch refused" >&2
    exit 3
  done
  sid=$(cat "$dir/session" 2>/dev/null) || sid=''
  valid_reqid "${sid:-}" || {
    printf '%s\n' "$me: worker $worker has no usable persisted session_id; relaunch refused" >&2
    exit 4
  }
  rx_cwd=$(cat "$dir/cwd" 2>/dev/null) || rx_cwd=''
  case $rx_cwd in
    /*) ;;
    *) rx_cwd='' ;;
  esac
  [ -n "$rx_cwd" ] && [ -d "$rx_cwd" ] || {
    printf '%s\n' "$me: $worker has no recorded launch directory that still exists; relaunch refused (stop it, then run recover --cwd <its worktree>)" >&2
    exit 3
  }
  # The checks the resumed launch makes, run now so a profile or wrapper the
  # new config broke refuses here with the worker still up.
  rx_profile=$(recorded_profile "$dir" "$worker" relaunch) || exit 7
  run_cwd=$rx_cwd
  profile_settings_path "$rx_profile" >/dev/null || exit 7
  rx_env=$(dispatch_env_path) || exit 8
  rx_gen_flags=''
  rx_sets=''
  if [ "$rx_profile" = worker ]; then
    rx_opt=$(opt_in_read "$dir") || {
      printf '%s\n' "$me: relaunch refused for $worker: its launch opt-in record cannot be trusted (more than one, content that does not hash to its name, a line outside the grammar, or a marker from before the record); stop it and launch it fresh to rewrite it" >&2
      exit 7
    }
    case $NL$rx_opt$NL in
      *"${NL}mise_task_edit=1$NL"*)
        rx_gen_flags=--mise-task-edit
        rx_sets=mise
        ;;
    esac
    case $NL$rx_opt$NL in
      *"${NL}lefthook_edit=1$NL"*)
        rx_gen_flags="${rx_gen_flags:+$rx_gen_flags }--lefthook-edit"
        rx_sets="${rx_sets:+$rx_sets }lefthook"
        ;;
    esac
  fi
  if [ -n "$rx_gen_flags" ]; then
    # shellcheck disable=SC2086 # a word list of the hook's own name sets
    edit_hook_preflight "$rx_env" "$rx_cwd" $rx_sets || exit $?
    rx_shipped=$(profile_settings_path worker) || exit 7
    # Generated aside, never over the profile the running worker reads: the
    # relaunch may still be refused below, and the resumed launch writes its own.
    rx_check=$(mktemp -d "${TMPDIR:-/tmp}/fleet-streamjson.XXXXXX") || {
      printf '%s\n' "$me: relaunch refused for $worker: no folder to check its per-launch settings profile in (TMPDIR=${TMPDIR:-/tmp})" >&2
      exit 7
    }
    # shellcheck disable=SC2086 # a word list of the generator's own flags
    /bin/sh "$script_dir/worker-settings-generate.sh" $rx_gen_flags "$rx_shipped" "$rx_cwd" "$rx_check/worker-settings.json" >/dev/null </dev/null || {
      rm -rf "$rx_check"
      printf '%s\n' "$me: relaunch refused for $worker: its per-launch settings profile cannot be generated now" >&2
      exit 7
    }
    rm -rf "$rx_check"
  fi
  rx_gp=0
  [ "$rx_profile" != worker ] || guard_preflight "$rx_env" "$rx_cwd" || rx_gp=$?
  [ "$rx_gp" -eq 0 ] || exit "$rx_gp"
  if [ "$rx_as" = 1 ]; then
    set --
    [ "$rx_has_grace" = 0 ] || set -- --grace "$rx_grace"
    relaunch_as_launched "$@"
    return
  fi
  start_recordable "$dir" || {
    printf '%s\n' "$me: relaunch refused for $worker, which was left running: its next start could not be recorded" >&2
    exit 2
  }
  # The tier is re-resolved from current allocation config at the key and unit
  # the launch recorded, else at the single-spec dispatch surface's key under
  # the worker's handle, and resolved in the launch directory, whose config the
  # worker runs under. Nothing else the launch carried after `--` survives.
  rx_key=$(cat "$dir/tier_key" 2>/dev/null) || rx_key=''
  rx_unit=$(cat "$dir/tier_unit" 2>/dev/null) || rx_unit=''
  [ -n "$rx_key" ] || rx_key=orchestrate_dispatch
  [ -n "$rx_unit" ] || rx_unit=$worker
  # A per-launch tier the launch recorded outlives the relaunch: it is handed
  # back as the same override, never re-derived from a knob.
  rx_model_ovr=$(cat "$dir/tier_model" 2>/dev/null) || rx_model_ovr=''
  rx_effort_ovr=$(cat "$dir/tier_effort" 2>/dev/null) || rx_effort_ovr=''
  rx_reserved_ovr=$(cat "$dir/tier_reserved" 2>/dev/null) || rx_reserved_ovr=''
  set --
  [ -z "$rx_model_ovr" ] || set -- "$@" --model "$rx_model_ovr"
  [ -z "$rx_effort_ovr" ] || set -- "$@" --effort "$rx_effort_ovr"
  [ "$rx_reserved_ovr" != yes ] || set -- "$@" --reserved
  rx_pr=0
  rx_plan=$(cd "$rx_cwd" && /bin/sh "$script_dir/allocation-apply.sh" plan --key "$rx_key" \
    --backend stream-json-persistent --unit "$rx_unit" "$@" </dev/null) || rx_pr=$?
  [ "$rx_pr" -eq 0 ] || {
    printf '%s\n' "$me: no launch tier resolves for $worker at the $rx_key key (allocation-apply exit $rx_pr); relaunch refused" >&2
    exit 3
  }
  rx_model=$(printf '%s\n' "$rx_plan" | awk -F '\t' '$1 == "model" { print $2 }')
  rx_effort=$(printf '%s\n' "$rx_plan" | awk -F '\t' '$1 == "effort" { print $2 }')
  [ -n "$rx_model" ] && [ -n "$rx_effort" ] || {
    printf '%s\n' "$me: the tier plan for $worker carries no model or effort row (broken install); relaunch refused" >&2
    exit 3
  }
  set --
  [ "$rx_model" = inherit ] || set -- "$@" --model "$rx_model"
  [ "$rx_effort" = inherit ] || set -- "$@" --effort "$rx_effort"
  [ $# -eq 0 ] || set -- -- "$@"

  rx_rc=0
  if [ "$rx_has_grace" = 1 ]; then
    /bin/sh "$self" stop "$worker" --grace "$rx_grace" || rx_rc=$?
  else
    /bin/sh "$self" stop "$worker" || rx_rc=$?
  fi
  case $rx_rc in
    0) ;;
    6)
      printf '%s\n' "$me: the stop of $worker was partial, so it was not resumed; check status, then run recover $worker --cwd $rx_cwd" >&2
      exit 6
      ;;
    *) exit "$rx_rc" ;;
  esac
  /bin/sh "$self" recover "$worker" --cwd "$rx_cwd" "$@" || {
    printf '%s\n' "$me: $worker is stopped but its resume failed (recover exit $?); run recover $worker --cwd $rx_cwd" >&2
    exit 5
  }
  printf 'relaunched %s session %s\n' "$worker" "$sid"
}

# load_stop_lib — the close this rung shares with the headless one, loaded by
# the verbs that need it so a missing library costs no other verb. Required
# rather than degraded: without it the close has no process match at all.
load_stop_lib() {
  if [ ! -r "$script_dir/fleet-stop-lib.sh" ]; then
    printf '%s\n' "$me: required helper $script_dir/fleet-stop-lib.sh missing or not readable" >&2
    exit 2
  fi
  # shellcheck source=scripts/fleet-stop-lib.sh
  . "$script_dir/fleet-stop-lib.sh"
}

# _end-attempt <worker> <dir> <pid> — internal: end the session <pid>, which
# <dir>/worker.pid must record, with what descends from it, the way a stop ends
# a worker's tree, and nothing else of the worker: its supervisor, which runs
# this, goes on to retry. Only that supervisor may, and only for an attempt out
# of time. Non-zero when the session could not be found or did not go.
cmd__end_attempt() {
  [ $# -eq 3 ] || usage
  valid_field "$1" || exit 2
  ea_dir=$(worker_dir "$1") || exit 2
  [ "$2" = "$ea_dir" ] && [ -d "$ea_dir" ] && [ ! -L "$ea_dir" ] || exit 2
  [ -e "$ea_dir/.init.expired" ] && [ "$(cat "$ea_dir/supervisor.pid" 2>/dev/null)" = "$PPID" ] || {
    printf '%s\n' "$me: _end-attempt is run by a worker's own supervisor, for an attempt out of time" >&2
    exit 2
  }
  load_stop_lib
  stop_pidfiles=worker.pid
  [ "$(stop_seeds "$ea_dir" "$stop_pidfiles")" = " $3" ] || exit 1
  # The session is the supervisor's child, which may reap it only once this
  # returns, so a zombie counts as gone here.
  stop_pid_live() {
    pid_live "$1" || return 1
    case $(stop_state "$1") in Z | X) return 1 ;; esac
    return 0
  }
  # One that ended by itself may have left children no walk from it can find.
  stop_pid_live "$3" || exit 1
  stop_tracked=''
  # The match is a newline, which no row of the process table holds: the pid
  # file is the only seed.
  release_processes "$ea_dir" "$NL" "$stop_pidfiles" 2
}

cmd_stop() {
  [ $# -ge 1 ] || usage
  load_stop_lib
  worker=$1
  shift
  valid_field "$worker" || {
    printf '%s\n' "$me: invalid worker handle" >&2
    exit 2
  }
  grace=$grace_default
  observe=0
  final=0
  while [ $# -gt 0 ]; do
    case $1 in
      --grace)
        [ $# -ge 2 ] || usage
        grace=$2
        shift 2
        ;;
      --observe)
        observe=1
        shift
        ;;
      --final)
        final=1
        shift
        ;;
      *)
        usage
        ;;
    esac
  done
  stop_grace_ok "$grace" || {
    stop_grace_refusal
    exit 2
  }
  dir=$(worker_dir "$worker") || exit 2
  # A close never removes the state directory, so its absence means this handle
  # names no worker — reported as such rather than as `already-closed`, which
  # would read a typo as a successful close.
  [ -d "$dir" ] || {
    printf '%s\n' "$me: unknown worker $worker" >&2
    exit 2
  }
  # The handle grammar blocks traversal tokens but not a symlink planted under
  # the fleet home, and this verb deletes inside whatever it is handed.
  [ ! -L "$dir" ] || {
    printf '%s\n' "$me: refusing to close $worker: its state directory is a symlink" >&2
    exit 2
  }
  stop_refuse_self_hosted "$dir" "$(stop_match "$worker" "$dir")" \
    "$stop_pidfiles" "$worker"
  st_root=$(/bin/sh "$FS" root) || exit 2
  if [ "$observe" = 1 ]; then
    stop_observe "$dir" "$worker" "$st_root/attention/state"
    return
  fi
  sw_rc=0
  stop_walk "$dir" "$worker" "$st_root/attention/state" "$grace" || sw_rc=$?
  if [ "$final" = 1 ] && [ "$sw_rc" = 0 ] && ! stop_scratch_root_release "$dir" "$st_root"; then
    printf '%s\n' "$me: closed $worker but could not remove its scratch root" >&2
  fi
  return "$sw_rc"
}

# cmd__tick <worker> <dir> <supervisor-pid> <worker-pid> — the escalation
# tick's own process (internal; spawned by supervise). Sleeps in one-second
# steps, leaving the instant either pid is gone so a closed worker never keeps
# a ticker behind (but a session awaited to start is awaited to its limit,
# where this ends the wait, init_expire), and every PLANWRIGHT_STREAMJSON_ALARM_TICK seconds (default
# 60) runs this worker's unread-steer scan (steer_scan), journal or none, then
# its pending-age scan against PLANWRIGHT_STREAMJSON_PENDING_AGE (default 900).
cmd__tick() {
  [ $# -eq 4 ] || usage
  tk_worker=$1
  tk_dir=$2
  tk_sup=$3
  tk_wrk=$4
  # Its stderr is the supervisor's log, the one place a ticker that never
  # started can be seen, so every refusal says what it refused.
  valid_field "$tk_worker" || {
    printf '%s\n' "$me: tick: invalid worker handle" >&2
    exit 2
  }
  if ! valid_posnum "$tk_sup" || ! valid_posnum "$tk_wrk"; then
    printf '%s\n' "$me: tick: supervisor and worker pids must be positive integers" >&2
    exit 2
  fi
  # The directory must be this worker's own state directory, resolved the way
  # every other verb resolves it, not a caller-chosen path to scan.
  tk_expect=$(worker_dir "$tk_worker") || exit 2
  if [ "$tk_dir" != "$tk_expect" ] || [ ! -d "$tk_dir" ]; then
    printf '%s\n' "$me: tick: $tk_dir is not the state directory of worker $tk_worker" >&2
    exit 2
  fi
  tk_tick=${PLANWRIGHT_STREAMJSON_ALARM_TICK:-60}
  valid_posnum "$tk_tick" || {
    printf '%s\n' "$me: tick: invalid PLANWRIGHT_STREAMJSON_ALARM_TICK '$tk_tick'; using 60" >&2
    tk_tick=60
  }
  tk_thr=${PLANWRIGHT_STREAMJSON_PENDING_AGE:-900}
  valid_posnum "$tk_thr" || {
    printf '%s\n' "$me: tick: invalid PLANWRIGHT_STREAMJSON_PENDING_AGE '$tk_thr'; using 900" >&2
    tk_thr=900
  }
  tk_grace=$(steer_grace)
  tk_i=0
  tk_age=0
  while :; do
    sleep 1
    pid_live "$tk_sup" || exit 0
    # A session gone before its init event, with a child still holding its
    # output, keeps the supervisor reading: its time runs out like any other's.
    pid_live "$tk_wrk" || [ -e "$tk_dir/.init.waiting" ] || [ -e "$tk_dir/.init.expired" ] || exit 0
    # Counted in beats, not read off the clock: a host that slept, or a clock
    # that stepped, must not end a healthy start.
    if [ -e "$tk_dir/.init.waiting" ] || [ -e "$tk_dir/.init.expired" ]; then
      tk_age=$((tk_age + 1))
      [ "$tk_age" -lt "$init_bound" ] || ! init_expire "$tk_dir" || exit 0
    fi
    # Every beat, not every tick: a receipt the journal lock refused is the
    # one thing here that someone is waiting on.
    receipt_drain "$tk_worker" "$tk_dir" 1 || :
    attention_resync "$tk_worker" "$tk_dir"
    tk_i=$((tk_i + 1))
    [ "$tk_i" -ge "$tk_tick" ] || continue
    tk_i=0
    if [ -f "$tk_dir/steers" ] && tk_now=$(now_epoch); then
      steer_scan "$tk_worker" "$tk_dir" "$tk_now" "$tk_grace" >/dev/null || :
      kept_prune "$tk_dir"
    fi
    [ -f "$tk_dir/journal" ] || continue
    alarm_scan_worker "$tk_worker" "$tk_dir" '' "$tk_thr" "$tk_tick" >/dev/null || :
  done
}

# streamjson_with <root> <awk program> <file>... — the workers the program
# prints a path of, reading the named files of every worker, in the order
# given, in as few awk runs as the argument list allows. Finished workers pile
# up by the thousand, and a process for each held a pass over them for minutes.
# Only regular, readable files are handed on: opening a fifo would block.
# Non-zero when a read failed, so the caller looks at every worker instead.
streamjson_with() {
  sw_root=$1 sw_prog=$2
  shift 2
  sw_out=$(
    set +f
    for sw_d in "$sw_root/streamjson"/*; do
      for sw_f in "$@"; do
        [ -f "$sw_d/$sw_f" ] && [ ! -L "$sw_d/$sw_f" ] && [ -r "$sw_d/$sw_f" ] || continue
        printf '%s\0' "$sw_d/$sw_f"
      done
    done | xargs -0 awk -F'\t' "$sw_prog"
  ) || return 1
  printf '%s\n' "$sw_out" | awk -F/ 'NF > 1 { print $(NF - 1) }'
}

# The programs: a journal with a request still pending, and a steer no
# acknowledgement names (steer_scan judges it; most workers have none).
# shellcheck disable=SC2016 # awk's own fields
journal_waits='$4 == "pending" && !(FILENAME in hit) { hit[FILENAME] = 1; print FILENAME }'
# shellcheck disable=SC2016 # awk's own fields
steers_unread='FNR == 1 { dir = FILENAME; sub(/[^\/]*$/, "", dir) }
  FILENAME ~ /\/steer-acks$/ { seen[dir $2] = 1; next }
  NF >= 4 && !((dir $4) in seen) && !(FILENAME in hit) { hit[FILENAME] = 1; print FILENAME }'

# listed_worker <newline-separated names> <worker>
listed_worker() {
  case "$NL$1$NL" in
    *"$NL$2$NL"*) return 0 ;;
  esac
  return 1
}

cmd_alarm_scan() {
  now=''
  threshold=${PLANWRIGHT_STREAMJSON_PENDING_AGE:-900}
  once=''
  waiting=''
  while [ $# -gt 0 ]; do
    case $1 in
      --once)
        once=1
        shift
        ;;
      --now)
        [ $# -ge 2 ] || usage
        now=$2
        shift 2
        ;;
      --threshold)
        [ $# -ge 2 ] || usage
        threshold=$2
        shift 2
        ;;
      --waiting)
        [ $# -ge 2 ] || usage
        waiting=$2
        shift 2
        ;;
      *)
        usage
        ;;
    esac
  done
  valid_posnum "$threshold" || {
    printf '%s\n' "$me: invalid threshold" >&2
    exit 2
  }
  [ -z "$waiting" ] || valid_posnum "$waiting" || {
    printf '%s\n' "$me: invalid --waiting" >&2
    exit 2
  }
  if [ -z "$now" ]; then
    now=$(now_epoch) || exit 2
  fi
  valid_posnum "$now" || {
    printf '%s\n' "$me: invalid --now" >&2
    exit 2
  }
  as_root=$(/bin/sh "$FS" root) || exit 2
  [ -d "$as_root/streamjson" ] || return 0
  as_grace=$(steer_grace)
  as_all=''
  as_waits=$(streamjson_with "$as_root" "$journal_waits" journal) || as_all=1
  as_steers=$(streamjson_with "$as_root" "$steers_unread" steer-acks steers) || as_all=1
  pw_lock_trap_install
  # An intentional glob, like cmd_pending's: enumerate worker dirs (pathname
  # expansion is otherwise disabled by set -f).
  set +f
  for as_dir in "$as_root/streamjson"/*; do
    # This verb rewrites journals and deletes marks inside what it is handed.
    [ -d "$as_dir" ] && [ ! -L "$as_dir" ] || continue
    as_worker=${as_dir##*/}
    valid_field "$as_worker" || continue
    # Before the journal check: a worker that died after a steer it never
    # read has no tick left to report it, and may have no journal at all.
    if [ -n "$as_all" ] || listed_worker "$as_steers" "$as_worker"; then
      steer_scan "$as_worker" "$as_dir" "$now" "$as_grace"
    fi
    # Readable, not merely present: an awk that cannot read it reads as
    # nothing pending, which would prune every mark.
    [ -f "$as_dir/journal" ] && [ -r "$as_dir/journal" ] || continue
    # The scan reads every runtime directory, whatever planwright version
    # launched it. Most hold only settled rows, and those want only their
    # marks dropped, judged by the journal as it reads now. A linked journal
    # was not in the bulk read, so it is looked at here.
    if [ -z "$as_all" ] && [ ! -L "$as_dir/journal" ] && ! listed_worker "$as_waits" "$as_worker"; then
      set +f
      for as_mark in "$as_dir"/alarmed-*; do
        [ -f "$as_mark" ] || break
        if as_ids=$(journal_pending_ids "$as_dir" 2>/dev/null); then
          alarm_marks_prune "$as_dir" "$as_ids"
        fi
        break
      done
      set -f
      continue
    fi
    as_ids=$(journal_pending_ids "$as_dir" 2>/dev/null) || continue
    if [ -z "$as_ids" ]; then
      alarm_marks_prune "$as_dir" ''
      continue
    fi
    # A worker whose supervisor died with it has no tick of its own: what it
    # left pending is settled here, not escalated.
    if worker_dead "$as_dir"; then
      dead_settle "$as_worker" "$as_dir"
      continue
    fi
    alarm_scan_worker "$as_worker" "$as_dir" "$now" "$threshold" '' "$once"
    [ -z "$waiting" ] || awk -F'\t' -v w="$as_worker" -v now="$now" -v from="$waiting" -v thr="$threshold" \
      '$4 == "pending" && now - $3 <= thr + 0 && $1 ~ /^[A-Za-z0-9-]+$/ {
        age = now - ($5 == "" ? $3 : $5)
        if (age > from + 0) print "waiting", w, $1, age
      }' \
      "$as_dir/journal" || :
  done
  set -f
}

# dead_settle <worker> <dir> — settle what a positively dead worker left
# pending. Nobody can answer it now (the fifo's reader is gone), so its
# receipts are closed undeliverable as a stop closes them, and the queue row
# they raised is cleared rather than re-posted as an overdue live prompt.
# Under the relaunch, recover and launch elections, taken in the order a
# relaunch reaches them, so a relaunch, recover or launch in flight is never
# raced, with the death proved again under them. A relaunch's own stop leaves
# the dead shape before its recover runs, and a settle holding the recover
# election then would refuse that recover. Prints `dead <worker> <settled>`; a
# settle that could not complete says so on stderr.
dead_settle() {
  lock_take "$2/relaunch.lock" || return 0
  if ! lock_take "$2/recover.lock"; then
    lock_drop "$2/relaunch.lock"
    return 0
  fi
  if ! lock_take "$2/launch.lock"; then
    lock_drop "$2/recover.lock"
    lock_drop "$2/relaunch.lock"
    return 0
  fi
  if worker_dead "$2"; then
    ds_n=$(awk -F'\t' '$4 == "pending" { n++ } END { print n + 0 }' "$2/journal" 2>/dev/null) || ds_n=0
    if journal_close "$2"; then
      dead_row_clear "$1"
      printf 'dead %s %s\n' "$1" "${ds_n:-0}"
    else
      printf '%s\n' "$me: worker $1 is dead but its receipts could not be closed; its requests stay pending" >&2
    fi
  fi
  lock_drop "$2/launch.lock"
  lock_drop "$2/recover.lock"
  lock_drop "$2/relaunch.lock"
}

# dead_row_clear <worker> — clear the worker's queue row when it is a request
# row this rung wrote, judged then cleared through `clear --if-row` so a row
# written since is kept. Any other row (a failure item, another rung's row
# under the same handle) is the operator's and stays.
dead_row_clear() {
  dc_root=$(/bin/sh "$FS" root) || return 0
  [ -f "$dc_root/attention/state" ] || return 0
  dc_row=$(awk -F'\t' -v w="$1" -v hint="$ANSWER_HINT" '($1 "") == (w "") && $3 == "awaiting-input" && index($6, hint) { print $2 "\t" $3 "\t" $4; exit }' \
    "$dc_root/attention/state" 2>/dev/null) || dc_row=''
  [ -n "$dc_row" ] || return 0
  dc_scope=${dc_row%%"$TAB"*}
  dc_rest=${dc_row#*"$TAB"}
  /bin/sh "$FA" clear "$1" --if-row "$dc_scope" "${dc_rest%%"$TAB"*}" "${dc_rest#*"$TAB"}" >/dev/null 2>&1 || :
}

# alarm_scan_worker <worker> <dir> <now> <threshold> <tick> [<once>] — one
# worker's pending-age scan, shared by `alarm-scan` (every worker) and the
# supervisor's escalation tick (its own worker, on a cadence). <now> empty
# means the clock. With <tick> and <once> both empty every overdue receipt is
# pushed through the notify seam on every call, the plain contract; a tick
# width pushes on the call whose window contains the crossing, and <once>
# (any non-empty value) on the first call to see it overdue, each only when
# it claims the request's mark (alarm_claim). The high-priority queue row is
# re-upserted on every call (idempotent, and the row is what an attention
# watch reacts to). Prints `alarm <worker> <id> <age>` per firing.
alarm_scan_worker() {
  aw_worker=$1
  aw_dir=$2
  aw_now=$3
  aw_thr=$4
  aw_tick=$5
  aw_once=${6:-}
  if [ -z "$aw_now" ]; then
    aw_now=$(now_epoch) || return 2
  fi
  # Candidate ids only. Everything the escalation acts on -- kind, received
  # epoch, state -- is re-read under the lock below, because this read is
  # unlocked and its values can be stale by the time the lock is taken.
  # Carrying them forward from here is what let a re-opened request be
  # escalated against the age this scan measured.
  # Read into a variable and looped in this shell, not piped: a pipeline runs
  # the loop in a subshell whose locks carry this shell's pid, held by a
  # process that can outlive or predecease the one the token names.
  aw_ids=$(awk -F'\t' -v now="$aw_now" -v thr="$aw_thr" \
    '$4 == "pending" && (now - $3) > thr { print $1 }' \
    "$aw_dir/journal") || aw_ids=''
  while read -r a_id; do
    valid_reqid "$a_id" || continue
    # Escalation only (the kickoff-pinned alarm outcome): the queue item
    # is re-upserted at high priority and the notify seam is pushed —
    # never an auto-answer, never a worker kill.
    #
    # Re-read under the lock before publishing, for the reason handle_line
    # and answer do. The awk above read this journal unlocked, so an answer
    # landing between that scan and this upsert would be undone by it,
    # re-posting a decision the operator just made — the same stale queue row
    # this projection prevents, arriving through the sweep.
    #
    # The whole ROW is re-read, not just the state. A request can be answered
    # and then re-opened by handle_line while this waits for the lock; a
    # state-only check sees `pending` again and escalates a request the
    # operator has just been asked afresh. The kind can change with it, so that
    # is taken from the same read, and the confirmation below compares the
    # settle epoch, the field a re-open moves.
    #
    # A lock this scan cannot take ends the worker, not the request: `continue`
    # would send every remaining row of a busy worker through the same retry
    # budget, turning one skip into seconds of spinning. The next pass retries
    # the whole worker.
    # The DECISION is made under one lock, from one read. The publish is not:
    # the attention store takes the fleet lock, and holding the journal across
    # it is how one stuck lock becomes two. So the publish is confirmed
    # afterwards instead, the way attention_sync confirms every other one: if
    # an answer settled the request while the row was being written, the
    # confirmation finds it no longer pending and republishes what the journal
    # implies now. Every skip path below unlocks before it leaves.
    if ! journal_lock "$aw_dir"; then
      break
    fi
    aw_row=$(awk -F'\t' -v id="$a_id" '$1 == id { print $2 "\t" $3 "\t" $4; exit }' \
      "$aw_dir/journal" 2>/dev/null) || aw_row=''
    # The settle epoch as well: a re-open keeps the received epoch and moves
    # only this field, so it is what tells the confirmation below that the
    # request was answered and asked again in the meantime.
    aw_set=$(awk -F'\t' -v id="$a_id" '$1 == id { print $5; exit }' \
      "$aw_dir/journal" 2>/dev/null) || aw_set=''
    aw_now_kind=${aw_row%%"$TAB"*}
    aw_rest=${aw_row#*"$TAB"}
    aw_recv=${aw_rest%%"$TAB"*}
    aw_state=${aw_rest#*"$TAB"}
    aw_fired=0
    if [ "$aw_state" = pending ] && valid_posnum "${aw_recv:-}"; then
      aw_age=$((aw_now - aw_recv))
      if [ "$aw_age" -gt "$aw_thr" ]; then
        aw_fired=1
      fi
    fi
    journal_unlock "$aw_dir"
    [ "$aw_fired" = 1 ] || continue
    attention_upsert "$aw_worker" "$aw_dir" "$a_id" "$aw_now_kind" high
    if journal_lock "$aw_dir" 2>/dev/null; then
      # The row again, as the decision read it: a request answered and then
      # re-opened meanwhile is pending once more, but its settle epoch has
      # moved, so it is not the overdue request this escalated.
      aw_still=$(awk -F'\t' -v id="$a_id" '$1 == id { print $3 "\t" $4 "\t" $5; exit }' \
        "$aw_dir/journal" 2>/dev/null) || aw_still=''
      aw_proj=$(journal_oldest_pending "$aw_dir")
      journal_unlock "$aw_dir"
      if [ "$aw_still" != "$aw_recv${TAB}pending${TAB}$aw_set" ]; then
        attention_sync "$aw_worker" "$aw_dir" "$aw_proj"
        continue
      fi
    fi
    aw_push=1
    if [ -n "$aw_tick" ]; then
      [ "$aw_age" -le $((aw_thr + aw_tick)) ] && alarm_claim "$aw_dir" "$a_id" || aw_push=0
    elif [ -n "$aw_once" ]; then
      alarm_claim "$aw_dir" "$a_id" || aw_push=0
    fi
    if [ "$aw_push" = 1 ]; then
      /bin/sh "$FA" notify \
        "stream-json worker $aw_worker: request $(printf '%s' "$a_id" | cut -c1-8) pending ${aw_age}s past threshold" \
        >/dev/null 2>&1 || :
    fi
    printf 'alarm %s %s %s\n' "$aw_worker" "$a_id" "$aw_age"
  done <<AWIDS
$aw_ids
AWIDS
  aw_pend=$(journal_pending_ids "$aw_dir") || return 0
  alarm_marks_prune "$aw_dir" "$aw_pend"
}

# alarm_marks_prune <dir> <pending ids> — drop the marks of requests the
# journal no longer reads pending, so one answered and asked again is pushed
# again. Judged by journal state alone, never by a caller's threshold: the
# tick and `--once` may run with different ones, and a prune by either's
# overdue set would hand the other a fresh claim on every call.
alarm_marks_prune() {
  set +f
  for am_m in "$1"/alarmed-*; do
    [ -f "$am_m" ] && [ ! -L "$am_m" ] || continue
    case "$NL$2$NL" in
      *"$NL${am_m##*/alarmed-}$NL"*) ;;
      *) rm -f "$am_m" 2>/dev/null || : ;;
    esac
  done
  set -f
}

# alarm_claim <dir> <id> — 0 when this call is the first to push the
# request's overdue alarm: the tick and `alarm-scan --once` share one mark per
# request, so a worker both watch is pushed once.
alarm_claim() {
  mark_claim "$1/alarmed-$2"
}

# mark_claim <path> — 0 when this call is the first to claim the once-only
# mark at <path>. Anything already there, a link included, claims nothing:
# noclobber refuses only an existing regular file and would open a link to a
# fifo or a device. The create is exclusive, so two callers never both claim.
# A mark that cannot be written at all still claims: a second push beats none.
mark_claim() {
  [ ! -e "$1" ] && [ ! -L "$1" ] || return 1
  (set -C && : >"$1") 2>/dev/null && return 0
  [ ! -e "$1" ] && [ ! -L "$1" ]
}

# result_snapshot <dir> — one read of the result record into rs_raw; 0 when
# that snapshot is a complete record (the terminator rule cmd_status explains).
# Only a regular file is read: opening a fifo would block the caller.
result_snapshot() {
  rs_raw=''
  [ -f "$1/result" ] || return 1
  rs_raw=$(
    head -c 4096 "$1/result" 2>/dev/null
    printf x
  )
  rs_raw=${rs_raw%x}
  case $rs_raw in
    result"$TAB"*"$NL"* | exit"$TAB"*"$NL"*) return 0 ;;
  esac
  return 1
}

# worker_dead <dir> — 0 only on positive evidence that the worker is gone:
# every pid it records (supervisor and worker) yields a dead verdict from
# fleet-death-evidence.sh, or its supervisor recorded the run's end (what
# `status` reports as completed, ended or limited): neither pidfile is left
# and a complete result record is. The supervisor removes its pidfiles only
# once its worker has exited, so that pair is a record, not silence. No
# readable pidfile without one, a pidfile that records no pid, or any verdict
# short of dead, is not death: silence is never evidence.
worker_dead() {
  if [ ! -e "$1/supervisor.pid" ] && [ ! -L "$1/supervisor.pid" ] \
    && [ ! -e "$1/worker.pid" ] && [ ! -L "$1/worker.pid" ] \
    && [ ! -L "$1/result" ] && result_snapshot "$1"; then
    return 0
  fi
  wd_checked=0
  for wd_f in supervisor.pid worker.pid; do
    [ -e "$1/$wd_f" ] || [ -L "$1/$wd_f" ] || continue
    wd_pid=$(cat "$1/$wd_f" 2>/dev/null) || wd_pid=''
    valid_posnum "${wd_pid:-}" || return 1
    wd_checked=$((wd_checked + 1))
    wd_start=$(head -n 1 "$1/${wd_f%.pid}.start" 2>/dev/null) || wd_start=''
    /bin/sh "$FDE" process "$wd_pid" ${wd_start:+"$wd_start"} >/dev/null 2>&1 || return 1
  done
  [ "$wd_checked" -gt 0 ]
}

# status_awaiting <worker> <dir> <sup-pid> <wrk-pid> — print the awaiting-input
# verdict, with cmd_status's st_lost at its end, and return 0 when the journal holds a pending receipt; return 1, with
# nothing printed, when it holds none.
status_awaiting() {
  # A live worker with a pending receipt is not making progress: it is
  # waiting on an answer nobody may be about to give. Say so, with the
  # count and the oldest age, rather than a `running` that reads as healthy.
  # One read of the journal for both figures, so the count and the age come
  # from the same generation of a file that is replaced by rename; a pending
  # row whose epoch is unreadable still counts, with the age reported as
  # unknown rather than the row dropped back to `running`.
  sa_pend=0
  sa_oldest=''
  if [ -f "$2/journal" ]; then
    sa_row=$(awk -F'\t' '$4 == "pending" { n++; if ($3 ~ /^[0-9]+$/ && (o == "" || $3 + 0 < o + 0)) o = $3 } END { print n + 0 "\t" o }' \
      "$2/journal" 2>/dev/null) || sa_row=''
    sa_pend=${sa_row%%"$TAB"*}
    sa_oldest=${sa_row#*"$TAB"}
    [ "$sa_oldest" != "$sa_row" ] || sa_oldest=''
  fi
  # A receipt spooled because the journal lock was busy, or set aside after a
  # failed write, is waiting on an answer just the same.
  set +f
  for sa_f in "$2"/deferred-* "$2"/undrained-*; do
    [ -f "$sa_f" ] && [ ! -L "$sa_f" ] || continue
    sa_pend=$((${sa_pend:-0} + 1))
    sa_e=$(head -n 1 "$sa_f" 2>/dev/null) || sa_e=''
    if valid_posnum "${sa_e:-}" && { [ -z "$sa_oldest" ] || [ "$sa_e" -lt "$sa_oldest" ]; }; then
      sa_oldest=$sa_e
    fi
  done
  set -f
  valid_posnum "${sa_pend:-}" || return 1
  sa_age=unknown
  if valid_posnum "${sa_oldest:-}" && sa_now=$(now_epoch); then
    sa_age=$((sa_now - sa_oldest))
    [ "$sa_age" -ge 0 ] || sa_age=0
    sa_age="${sa_age}s"
  fi
  printf 'status %s awaiting-input pending=%s oldest=%s supervisor=%s worker=%s%s\n' \
    "$1" "$sa_pend" "$sa_age" "$3" "$4" "$st_lost"
}

# parked_why <worker> <dir> — print `wait=<why>` when the worker's registry row
# records a live wait, or `question` when its last turn's final text ends in a
# question; nothing otherwise.
parked_why() {
  pk_root=${2%/streamjson/*}
  pk_row="$pk_root/mission-control/sessions/$1"
  if [ -n "$pk_root" ] && [ -f "$pk_row" ] && [ ! -L "$pk_row" ]; then
    pk_w=$(awk -F '\t' '$1 == "waiting" { print $2; exit }' "$pk_row" 2>/dev/null) || pk_w=''
    case $pk_w in
      operator | ci | ready-flip)
        printf 'wait=%s' "$pk_w"
        return 0
        ;;
    esac
  fi
  pk_ev=$(tail -n 1 "$2/events.jsonl" 2>/dev/null) || return 0
  case $pk_ev in *'"type":"result"'*) ;; *) return 0 ;; esac
  pk_t=$(json_field "$pk_ev" result)
  while :; do
    case $pk_t in
      *'\n' | *'\t' | *'\r') pk_t=${pk_t%??} ;;
      *' ') pk_t=${pk_t% } ;;
      *) break ;;
    esac
  done
  case $pk_t in *'?') printf 'question' ;; esac
  return 0
}

cmd_status() {
  [ $# -eq 1 ] || usage
  worker=$1
  valid_field "$worker" || {
    printf '%s\n' "$me: invalid worker handle" >&2
    exit 2
  }
  dir=$(worker_dir "$worker") || exit 2
  if [ ! -d "$dir" ]; then
    printf 'status %s unknown no-runtime-dir\n' "$worker"
    return 0
  fi
  sup_pid=$(cat "$dir/supervisor.pid" 2>/dev/null) || sup_pid=''
  wrk_pid=$(cat "$dir/worker.pid" 2>/dev/null) || wrk_pid=''
  st_live=0
  if valid_posnum "${sup_pid:-}" && pidfile_live "$dir" supervisor.pid \
    && valid_posnum "${wrk_pid:-}" && pidfile_live "$dir" worker.pid; then
    st_live=1
  fi
  # A live worker whose input took half a frame can be sent nothing more.
  st_lost=''
  [ "$st_live" = 0 ] || [ ! -e "$dir/input-cut" ] || st_lost=' input=lost'
  # ONE read, with every field parsed from that single snapshot. The writer
  # truncates and rewrites this file in place, so separate reads can straddle
  # the empty window and disagree with each other: four independent reads
  # returned `completed` 156 times in 400 against a file whose writer only ever
  # wrote an is_error record. That direction of failure is the one this record
  # exists to prevent, so the verdict must not be assembled from fields taken at
  # different instants. read_completion in fleet-stuck-detector.sh already takes
  # its snapshot in one read; this is the sibling catching up. It enforces the
  # same terminator rule below, so the two agree on a torn snapshot as well —
  # it reports the record malformed where this one falls through to liveness.
  #
  # A torn or empty snapshot is NOT evidence of completion. It falls through to
  # the liveness check below, which is the honest answer while a write is in
  # flight.
  # Completeness is the TERMINATOR, not the leading field: the writers emit a
  # record in one newline-ended printf, so an unterminated snapshot is one they
  # have not finished (a short write on a full disk leaves one on disk for
  # good). A prefix of an is_error record still opens `result<TAB>` and still
  # parses as subtype success, so stopping at the kind word calls a dead run
  # clean. Not the field count: a terminated two-field record is a shape
  # fleet-status.sh already renders completed.
  st_seen=0
  ! result_snapshot "$dir" || st_seen=1
  st_raw=$rs_raw
  st_line=${st_raw%%"$NL"*}
  if [ "$st_seen" = 1 ]; then
    # A persistent worker writes `result` at the end of every turn and stays
    # up for the next one, so the record says only that some turn ended. A
    # live worker with a pending request is waiting on a human whatever an
    # earlier turn recorded: a watcher keyed on this verdict must see it.
    if [ "$st_live" = 1 ]; then
      status_awaiting "$worker" "$dir" "$sup_pid" "$wrk_pid" && return 0
    fi
    st_kind=$(printf '%s\n' "$st_line" | awk -F'\t' 'NR == 1 { print $1 }')
    detail=$(printf '%s\n' "$st_line" | awk -F'\t' 'NR == 1 { print $1 "=" $2 }')
    # A `result` event is a completion unless the frame flagged is_error — the
    # turn completed the protocol while the run died — and an `exit` fallback
    # with a non-zero code is a worker that ended without completing it. Both
    # render `ended`, never conflated with `completed`.
    st_ec=$(printf '%s\n' "$st_line" | awk -F'\t' 'NR == 1 { print $2 }')
    st_err=$(printf '%s\n' "$st_line" | awk -F'\t' 'NR == 1 { print $4 }')
    st_cause=$(printf '%s\n' "$st_line" | awk -F'\t' 'NR == 1 { print $5 }')
    if [ "$st_err" = true ]; then
      # Name both halves: the contradiction is the diagnostic, so collapsing it
      # to either one alone hides why the run is being called ended.
      detail="$detail/is_error=true"
      case $st_cause in
        limited=* | cause=*) detail="$detail/$st_cause" ;;
      esac
    fi
    # Composed first, bounded once: truncating before the suffix is appended
    # can cut the suffix back off, leaving `ended` with nothing saying why.
    detail=$(sanitize_printable "$detail" unknown | cut -c1-64)
    if [ "$st_err" = true ] && [ "${st_cause#limited=}" != "$st_cause" ]; then
      printf 'status %s limited %s\n' "$worker" "$detail$st_lost"
    elif { [ "$st_kind" = exit ] && [ "$st_ec" != 0 ]; } || [ "$st_err" = true ]; then
      printf 'status %s ended %s\n' "$worker" "$detail$st_lost"
    else
      st_park=$(parked_why "$worker" "$dir")
      if [ -n "$st_park" ]; then
        printf 'status %s parked %s %s\n' "$worker" "$st_park" "$detail$st_lost"
      else
        printf 'status %s completed %s\n' "$worker" "$detail$st_lost"
      fi
    fi
    return 0
  fi
  if [ "$st_live" = 1 ]; then
    status_awaiting "$worker" "$dir" "$sup_pid" "$wrk_pid" && return 0
    printf 'status %s running supervisor=%s worker=%s%s\n' "$worker" "$sup_pid" "$wrk_pid" "$st_lost"
    return 0
  fi
  if worker_dead "$dir"; then
    printf 'status %s dead supervisor+worker\n' "$worker"
  else
    printf 'status %s unknown insufficient-evidence\n' "$worker"
  fi
}

# The display bound for one request's tool input, and the most of an envelope
# the renderer reads at all. A Write's content can be megabytes; the tower needs
# enough to recognise the request, not the whole payload. The read bound is also
# a time bound: busybox awk's substr costs grow with the offset, so a walk over
# 300 KiB there takes seconds where 64 KiB takes a fraction of one. An envelope
# cut by it still shows the start of its input, marked as ending early.
pending_show_max=4096
pending_read_max=65536

# pending_render — read a stored control_request envelope on stdin and print
# four things, one per line but the last: a header-safe tool-name token, a
# flag (`bad` for an envelope with no readable input or malformed JSON;
# otherwise 0 or 1 for a display-bound cut, led by `a` when `answer --allow`
# would splice another input and `e` when the envelope ends early), the Bash request's other input fields as one line of raw
# JSON members (empty otherwise), then the content. The content is the decoded
# top-level `command` of a request whose tool is named exactly Bash, otherwise
# the input object's JSON text. The walk follows the JSON structure rather than
# searching for a key name, so a string that merely contains `"input":` or
# `"command":` cannot pass for the real field, and a repeated key resolves to
# its last occurrence, the one the CLI itself acts on. Unicode escapes for
# printable ASCII, TAB and LF are decoded so the command reads as it will run;
# every other escape stays as visible escape text. Raw control bytes are the
# caller's to strip.
pending_render() {
  awk -v cap="$pending_show_max" '
    # A walk that runs off the end met an envelope cut short (the read bound,
    # or a read racing the write), which is shown marked as such; any other
    # failure is malformed JSON, which is not shown at all.
    function fail() {
      err = 1
      if (pos > n) eof = 1
    }
    function ws() {
      while (pos <= n && index(" \t\r\n", substr(s, pos, 1)) > 0) pos++
    }
    function pstr(   st, c) {
      st = ++pos
      while (pos <= n) {
        c = substr(s, pos, 1)
        if (c == "\\") { pos += 2; continue }
        if (c == "\"") { pos++; return substr(s, st, pos - 1 - st) }
        pos++
      }
      fail()
      return substr(s, st)
    }
    function hexv(h,   i, v, d) {
      v = 0
      for (i = 1; i <= 4; i++) {
        d = index("0123456789abcdef", tolower(substr(h, i, 1))) - 1
        if (d < 0) return -1
        v = v * 16 + d
      }
      return v
    }
    function dec(raw, lim,   out, i, m, c, e, v) {
      out = ""
      m = length(raw)
      for (i = 1; i <= m; i++) {
        if (lim && length(out) > lim) { trunc = 1; return substr(out, 1, lim) }
        c = substr(raw, i, 1)
        if (c != "\\") { out = out c; continue }
        e = substr(raw, ++i, 1)
        if (e == "n") out = out "\n"
        else if (e == "t") out = out "\t"
        else if (e == "\"" || e == "\\" || e == "/") out = out e
        else if (e == "u") {
          v = hexv(substr(raw, i + 1, 4))
          if (v == 9) out = out "\t"
          else if (v == 10) out = out "\n"
          else if (v >= 32 && v <= 126) out = out sprintf("%c", v)
          else out = out "\\u" substr(raw, i + 1, 4)
          i += 4
        } else out = out "\\" e
      }
      if (lim && length(out) > lim) { trunc = 1; return substr(out, 1, lim) }
      return out
    }
    function val(path, d,   c, k, str, kst) {
      if (d > 64) { fail(); return }
      ws()
      if (pos > n) { fail(); return }
      if (path == "/request") { tool = ""; ins = 0; ine = 0; hc = 0 }
      if (path == "/request/input") { ins = pos; ine = 0; hc = 0; extra = ""; xcut = 0 }
      if (path == "/request/input/command") hc = 0
      c = substr(s, pos, 1)
      if (c == "{" || c == "[") {
        pos++
        ws()
        if (substr(s, pos, 1) == (c == "{" ? "}" : "]")) pos++
        else while (1) {
          if (c == "{") {
            ws()
            if (substr(s, pos, 1) != "\"") { fail(); return }
            kst = pos
            # Bounded: decoding appends a byte at a time, quadratic in the key,
            # and no key the walk matches is anywhere near this long.
            k = dec(pstr(), 16)
            if (err) return
            ws()
            if (substr(s, pos, 1) != ":") { fail(); return }
            pos++
            # The path joins keys with a slash, so a slash inside one key would
            # let `"input/command"` spell a nested path it is not.
            gsub(/\//, "\001", k)
            val(path "/" k, d + 1)
            # What the command view would otherwise hide: every input field
            # but the command itself and the model-written description.
            if (!err && path == "/request/input" && k != "command" && k != "description" && !xcut) {
              extra = extra (extra == "" ? "" : ",") substr(s, kst, pos - kst)
              if (length(extra) > cap) { extra = substr(extra, 1, cap); xcut = 1 }
            }
          } else val(path "/[]", d + 1)
          if (err) return
          ws()
          if (pos > n) { fail(); return }
          k = substr(s, pos, 1)
          pos++
          if (k == ",") continue
          if (k == (c == "{" ? "}" : "]")) break
          fail()
          return
        }
      } else if (c == "\"") {
        str = pstr()
        if (path == "/request/tool_name") tool = str
        if (path == "/request/input/command") { cmd = str; hc = 1 }
        if (err) return
      } else {
        k = pos
        while (pos <= n && index(",]} \t\r\n", substr(s, pos, 1)) == 0) pos++
        if (pos == k || pos > n) { fail(); return }
        if (substr(s, k, pos - k) !~ /^(true|false|null|-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?)$/) { fail(); return }
      }
      if (path == "/request/input") ine = pos
    }
    NR == 1 {
      s = $0
      n = length(s)
      pos = 1
      val("", 0)
      if (!err) {
        ws()
        if (pos <= n) fail()
      }
    }
    END {
      trunc = 0
      name = dec(tool, 64)
      t = name
      gsub(/[^A-Za-z0-9_.:-]/, "", t)
      if (t == "") t = "unknown"
      else if (t != name || trunc) t = t ":sanitized"
      trunc = 0
      if (ins == 0 || (err && !eof)) { print t; print "bad"; exit }
      if (name == "Bash" && hc) {
        out = dec(cmd, cap)
        if (extra != "") extra = xcut extra
      } else {
        extra = ""
        out = ine ? substr(s, ins, ine - ins) : substr(s, ins)
        if (length(out) > cap) { out = substr(out, 1, cap); trunc = 1 }
      }
      # `answer --allow` splices the object json_input_object finds, the one
      # after the first literal `"input":`. Unless that is the object shown
      # here, the tower would approve something other than what it read.
      j = index(s, "\"input\":")
      if (j) { j += 8; while (substr(s, j, 1) == " ") j++ }
      print t
      print (j == ins ? "" : "a") (eof ? "e" : "") trunc
      print extra
      print out
    }'
}

# pending_show <worker> <dir> <id> [<dead> <owner> <unread> <lost>] — print one
# request (<dead>, <unread> and <lost> are 1 to add their notice): the header, then its
# `-- ` notices (unreadable, ambiguous, ends early, fields cut, content cut)
# and a Bash request's other fields on one `+ ` line, then every content line
# behind a `| ` prefix.
# Every notice precedes the content so a piped `head` cannot drop one. The prefix is what keeps the framing unforgeable: no content line
# can begin with `== `, `+ ` or `-- `, whatever the request carries, and the
# fields line is one line because the envelope it is sliced from is.
pending_show() {
  ps_env="$2/req-$3.json"
  if [ -L "$ps_env" ] || [ ! -f "$ps_env" ]; then
    ps_env=/dev/null
  fi
  ps_out=$(
    head -c "$pending_read_max" "$ps_env" 2>/dev/null | pending_render
    printf x
  )
  ps_out=${ps_out%x}
  ps_tool=${ps_out%%"$NL"*}
  ps_out=${ps_out#*"$NL"}
  ps_flag=${ps_out%%"$NL"*}
  ps_out=${ps_out#*"$NL"}
  ps_extra=${ps_out%%"$NL"*}
  ps_out=${ps_out#*"$NL"}
  printf '== %s %s %s\n' "$1" "$3" "${ps_tool:-unknown}"
  if [ -n "${5:-}" ]; then
    printf -- '-- owner %s: answer from that session, or pass --takeover to answer from another\n' "$5"
  fi
  if [ "${4:-0}" = 1 ]; then
    printf -- '-- worker dead: its processes are gone, so nobody can answer this request; alarm-scan settles it\n'
  fi
  if [ "${6:-0}" = 1 ]; then
    printf -- '-- input pipe has no reader: the worker is alive but no longer reads its input, so an answer cannot reach it; relaunch it (fleet-streamjson.sh relaunch %s) and answer the request it asks again\n' "$1"
  fi
  if [ "${7:-0}" = 1 ]; then
    printf -- '-- input channel lost: an earlier frame was cut short, so no answer can reach this worker; %s, and answer the request it asks again\n' "$(way_back "$1" "$2")"
  fi
  if [ "$ps_flag" = bad ] || [ -z "$ps_flag" ]; then
    echo '-- request envelope unreadable'
    return 0
  fi
  case $ps_flag in
    a*)
      echo '-- request envelope ambiguous: an answer --allow would not apply the input shown'
      ps_flag=${ps_flag#a}
      ;;
  esac
  # `answer --allow` splices from the whole file, so a field past the cut (a
  # later command, a sandbox bypass) would still apply.
  case $ps_flag in
    e*)
      printf -- '-- request envelope ends early (read bound %s bytes, or still being written): fields after the cut are not shown and an answer --allow may apply them\n' "$pending_read_max"
      ps_flag=${ps_flag#e}
      ;;
  esac
  # The fields line leads with its own cut flag, so a cut is marked on the line
  # it hides fields from rather than on the command's trailer.
  case $ps_extra in
    0*) printf '+ {%s}\n' "${ps_extra#0}" | tr -d '\000-\010\013-\037\177\200-\237' ;;
    1*)
      printf '+ {%s\n' "${ps_extra#1}" | tr -d '\000-\010\013-\037\177\200-\237'
      printf -- '-- fields truncated at %s bytes\n' "$pending_show_max"
      ;;
  esac
  if [ "$ps_flag" = 1 ]; then
    printf -- '-- truncated at %s bytes: the content below is cut short\n' "$pending_show_max"
  fi
  printf '%s' "${ps_out%"$NL"}" | tr -d '\000-\010\013-\037\177\200-\237' | awk '{ print "| " $0 } END { if (NR == 0) print "| " }'
}

# pending_worker <worker> <dir> — every request of one worker the journal still
# reads pending, driven by the journal rather than the envelope files, so a row
# whose envelope never landed is still listed. Read-only: no lock is taken,
# since the journal is replaced by rename and an unlocked read sees one whole
# generation of it.
pending_worker() {
  if [ ! -r "$2" ] || [ ! -x "$2" ] || { [ -e "$2/journal" ] && [ ! -r "$2/journal" ]; }; then
    printf '%s\n' "$me: cannot read the receipt journal of worker $1" >&2
    return 2
  fi
  pw_ids=$(journal_pending_ids "$2") || {
    printf '%s\n' "$me: cannot read the receipt journal of worker $1" >&2
    return 2
  }
  pw_lost=0
  # Live, not merely not known dead: a stopped worker leaves no such evidence.
  if [ -e "$2/input-cut" ] && channel_live "$2"; then pw_lost=1; fi
  if [ -z "$pw_ids" ]; then
    # Nothing to list, but the next request would meet the same channel.
    [ "$pw_lost" = 0 ] \
      || printf '%s\n' "$me: warning: worker $1: input channel lost, an earlier frame having been cut short; $(way_back "$1" "$2")" >&2
    return 0
  fi
  pw_dead=0
  ! worker_dead "$2" || pw_dead=1
  pw_unread=0
  if [ "$pw_dead" != 1 ]; then
    case ${pd_unread:-} in
      *" $1 "*) pw_unread=1 ;;
    esac
  fi
  pw_owner=$(worker_owner "$1")
  printf '%s\n' "$pw_ids" | while IFS= read -r pw_id; do
    valid_reqid "$pw_id" || continue
    pending_show "$1" "$2" "$pw_id" "$pw_dead" "$pw_owner" "$pw_unread" "$pw_lost"
  done
}

# pending_probe <root> <worker>... — probe the input pipe of every listed
# worker that has a pending request and is not dead, all at once, each probe
# bounded by what is left of one deadline the knob sets, so wedged workers cost
# one bound in all rather than one each. Sets pd_unread to the flagged names,
# space-delimited. A worker whose journal cannot be read is left unprobed for
# pending_worker to report. Accepted residual: the probes are background jobs,
# where dash ignores INT and QUIT for good, so a ^C on pending leaves them to
# run out their bound; they write nothing and clear their own markers.
pending_probe() {
  pp_root=$1
  shift
  pp_jobs='' pp_deadline=''
  pd_unread=' '
  for pp_w in "$@"; do
    pp_dir="$pp_root/streamjson/$pp_w"
    pp_ids=$(journal_pending_ids "$pp_dir" 2>/dev/null) || continue
    [ -n "$pp_ids" ] || continue
    ! worker_dead "$pp_dir" || continue
    if [ -z "$pp_deadline" ]; then
      pp_bound=$(input_write_bound)
      pp_deadline=$(now_epoch 2>/dev/null) || pp_deadline=0
      pp_deadline=$((pp_deadline + pp_bound))
    fi
    pp_left=$pp_bound
    if pp_now=$(now_epoch 2>/dev/null) && [ "$pp_deadline" -gt "$pp_bound" ]; then
      pp_left=$((pp_deadline - pp_now))
      [ "$pp_left" -ge 1 ] || pp_left=1
      # A clock stepped back between reads must not stretch a probe.
      [ "$pp_left" -le "$pp_bound" ] || pp_left=$pp_bound
    fi
    input_unread "$pp_dir" "$pp_left" &
    pp_jobs="$pp_jobs $!/$pp_w"
  done
  for pp_j in $pp_jobs; do
    wait "${pp_j%%/*}"
    case $? in
      0) pd_unread="$pd_unread${pp_j#*/} " ;;
      2) printf '%s\n' "$me: could not probe the input pipe of worker ${pp_j#*/}: its directory took no probe marker" >&2 ;;
    esac
  done
}

cmd_pending() {
  for pd_w in "$@"; do
    valid_field "$pd_w" || {
      printf '%s\n' "$me: invalid worker handle" >&2
      exit 2
    }
  done
  pd_root=$(/bin/sh "$FS" root) || exit 2
  # An unreadable worker fails the call, but only after the others are listed:
  # one broken dir must not hide every other worker's pending decisions.
  pd_rc=0
  if [ $# -eq 0 ]; then
    [ -d "$pd_root/streamjson" ] || return 0
    [ -r "$pd_root/streamjson" ] && [ -x "$pd_root/streamjson" ] || {
      printf '%s\n' "$me: cannot list the stream-json workers under $pd_root" >&2
      exit 2
    }
    # Only the workers something is waiting on, and those whose journal cannot
    # be read or whose input channel is lost, which pending_worker reports.
    pd_all=''
    pd_waits=$(streamjson_with "$pd_root" "$journal_waits" journal) || pd_all=1
    set +f
    for pd_dir in "$pd_root/streamjson"/*; do
      [ -d "$pd_dir" ] || continue
      pd_w=${pd_dir##*/}
      valid_field "$pd_w" || continue
      if [ -z "$pd_all" ] && [ -r "$pd_dir" ] && [ -x "$pd_dir" ] && [ ! -e "$pd_dir/input-cut" ] \
        && ! listed_worker "$pd_waits" "$pd_w"; then
        [ -e "$pd_dir/journal" ] || [ -L "$pd_dir/journal" ] || continue
        [ ! -f "$pd_dir/journal" ] || [ -L "$pd_dir/journal" ] || [ ! -r "$pd_dir/journal" ] || continue
      fi
      set -- "$@" "$pd_w"
    done
    set -f
  else
    # An unknown name is one worker's fault, said and skipped: a session not
    # registered yet, or already gone, must not hide the others' prompts.
    pd_i=$#
    while [ "$pd_i" -gt 0 ]; do
      pd_w=$1
      shift
      pd_i=$((pd_i - 1))
      if [ -d "$pd_root/streamjson/$pd_w" ]; then
        set -- "$@" "$pd_w"
      else
        printf '%s\n' "$me: warning: no stream-json worker $pd_w; skipped" >&2
        pd_rc=2
      fi
    done
  fi
  pending_probe "$pd_root" "$@"
  for pd_w in "$@"; do
    pending_worker "$pd_w" "$pd_root/streamjson/$pd_w" || pd_rc=2
  done
  exit "$pd_rc"
}

# --- dispatch ---------------------------------------------------------------

[ $# -ge 1 ] || usage
cmd=$1
shift
case $cmd in
  launch) cmd_launch "$@" ;;
  answer) cmd_answer "$@" ;;
  steer) cmd_steer "$@" ;;
  recover) cmd_recover "$@" ;;
  relaunch) cmd_relaunch "$@" ;;
  release) cmd_release "$@" ;;
  alarm-scan) cmd_alarm_scan "$@" ;;
  _tick) cmd__tick "$@" ;;
  _end-attempt) cmd__end_attempt "$@" ;;
  stop) cmd_stop "$@" ;;
  status) cmd_status "$@" ;;
  pending) cmd_pending "$@" ;;
  _supervise) supervise "$@" ;;
  _frame-check) cmd__frame_check "$@" ;;
  *) usage ;;
esac
