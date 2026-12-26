# Fleet Autonomy — Design

**Status:** Ready
**Last reviewed:** 2026-07-20
**Format-version:** 2
**Execution:** derived — see the status render

Origin-tag legend: **N** — new to this bundle. **C, `<spec> D-<n>`** — carried: this bundle
reuses an existing decision from the named sibling spec rather than inventing a parallel one.

## Decision log

### D-1: Push-first liveness, periodic reconcile as the correctness backstop (N)

**Decision:** Worker state transitions are pushed via native Claude Code hook events the instant
they occur — `Stop` (working→idle), `PermissionRequest` (working→awaiting-human), the next
`PostToolUse` after a pending `PermissionRequest` (awaiting-human→working, inferred), `SessionEnd`
(session termination), and `StopFailure` (turn ended on an API error) — wherever the dispatch
backend supports hook registration. *(Amended at kickoff walkthrough 2026-07-14: "idle/done"
reworded to "idle" — "done" was shorthand for the existing merged-and-idle cleanup case, not a
distinct liveness state.)* The health watchdog's periodic sweep is retained regardless,
reconciling state from ground truth (git, process, heartbeat-file evidence) so a missed hook fire,
a failed write, or a dropped event self-heals on the next sweep rather than silently persisting.

**Alternatives considered:**
- Tower-side polling only (the status quo: the tower calls `fleet-attention.sh heartbeat` itself
  after observing a worker). Rejected because: this is poll-then-record, not push — it still costs
  a tower's attention every step, which is exactly the mechanical load this bundle exists to
  eliminate.
- Push-only, no reconcile backstop. Rejected because: Anthropic's API fails transiently, hook
  scripts can themselves error, and a write can be lost — a push-only design has no self-healing
  path for a missed event. This mirrors systemd's own posture (`Type=notify`/`WatchdogSec`): even
  a push-based liveness mechanism needs a passive timeout as the correctness floor.
- A permission-resolution hook for the awaiting-human→working transition. Rejected because: no
  such hook exists (confirmed against `hooks.md`'s full event list and cross-checked by an
  independent fetch) — `PermissionDenied` fires only for the auto-mode classifier, never for a
  human's response. The next `PostToolUse` firing after a pending `PermissionRequest` is the best
  available inference, documented as inference rather than a direct signal.

**Chosen because:** push is strictly better latency than poll wherever a real hook event exists,
and the reconcile-from-ground-truth backstop is the same level-triggered pattern
`orchestration-concurrency` already uses for `tasks.md` state — pairing push for speed with
reconcile for correctness, never trusting either alone.

### D-2: Idle / hung / awaiting-human / flailing as four distinct states (N)

**Decision:** A worker's state is exactly one of `working`, `idle`, `hung`, `awaiting-human`, or
`flailing`. `flailing` is new: heartbeating (harness responsive) with no forward progress (no new
commit, no state change) across a configured threshold — distinct from `hung` (heartbeat stopped
entirely). A `flailing` classification escalates to a human decision; it is never resolved by an
automatic nudge or restart.

**Alternatives considered:**
- Collapse `flailing` into `hung`. Rejected because: a process that is alive and responsive but
  looping unproductively (the same failing test, no commits) needs a different response than a
  genuinely dead process — restarting a flailing worker just restarts the same loop, while a
  design fork ("this task may be stuck") is what actually resolves it.
- Nudge a flailing worker automatically before escalating. Rejected because: a nudge risks
  becoming injected chatter into the worker's context to check aliveness, which is the exact
  clutter this bundle's actionable-to-towers-not-workers principle rules out; re-verifying via
  capture-pane is the only pre-escalation action taken.

**Chosen because:** the failure modes are genuinely different (dead process vs. unproductive
cognition), and conflating them would either restart-loop a stuck worker pointlessly or delay
escalating a genuinely dead one.

**Superseded-by: D-34** (2026-12-25), in part: the five states and the rule for `flailing` stand.
D-34 adds a finding beside them, a frozen session, and one fixed reminder that goes only to a
session that used no processor time.

### D-3: Escalating crash-loop backoff with a disable threshold (N)

**Decision:** A worker that crashes and is relaunched repeatedly backs off on an escalating
schedule and is disabled after a configured consecutive-failure threshold, escalating to a human
decision rather than restart-looping indefinitely.

**Alternatives considered:**
- Instant restart on every crash, no backoff. Rejected because: this is the exact hot-loop failure
  mode PM2's `min_uptime`/`exp-backoff-restart-delay` and supervisord's `startretries` both exist
  to prevent — a transient failure that instantly re-triggers can pin a host in a crash loop.
- No disable threshold (back off forever). Rejected because: an unbounded backoff never surfaces a
  genuinely broken task to a human; it just gets quieter about failing.

**Chosen because:** this is a directly-precedented pattern (PM2, supervisord, and
`claude_code_agent_farm`'s own 3-consecutive-error disable threshold all converge on the same
shape) — proportionate, well-understood, and cheap to implement as deterministic backoff logic.

### D-4: Mode-aware tower-liveness recovery (N)

**Decision:** Ungraceful tower death is recovered differently depending on whether the tower was
running unattended or interactively-led. For an **unattended** tower (`--watch`), an external,
cron-scheduled check (never another Claude Code tower) verifies a live process exists whenever
ready work exists, and on positive evidence of death launches a fresh, memoryless tower via the
existing `continue-as-new` auto-heal handover. For an **interactively-led** tower, a `SessionStart`
hook (`source: "startup"`) detects an orphaned tower marker and surfaces the exact
`claude --resume <session-id>` command to the human — never auto-resuming, never auto-discarding.

**Alternatives considered:**
- One recovery path for both modes (always cold-restart a fresh tower). Rejected because: an
  unattended tower never held meaningful undisclosed intent, so a memoryless rebuild is lossless —
  but an interactively-led tower's actual conversation (the human's in-progress reasoning) is not
  recoverable from `tasks.md`/git state at all. Confirmed via Claude Code's own documentation that
  `--resume`/`--continue` restore the full transcript even after a hard crash, which a disk-only
  rebuild discards for no reason when the mode is interactive.
- Have another tower watch the tower (recursive watchdog). Rejected because: this is unbounded
  regress — who watches the watcher's watcher? The dead-man's-switch pattern from process
  supervision (systemd's watchdog, healthchecks.io-style external heartbeat monitors) resolves this
  by making the outermost check a dumb, external, always-firing mechanism, never another instance
  of the thing being watched.
- Auto-resume the interactive session on the daemon's own initiative. Rejected because: no cron or
  daemon can resume a human's conversation — only the human can meaningfully continue it; silently
  resuming into an unknown state without the human present is worse than surfacing the exact
  command and letting them choose.
- Detect "clean exit vs. crash" from Claude Code's own session metadata. Rejected because: no such
  signal is documented or exposed (confirmed directly against `hooks.md`/`sessions.md`) — the only
  reliable signal is tracking the wrapping OS process externally (a PID/heartbeat marker), which is
  what this decision actually does.

**Chosen because:** the two failure classes have genuinely different correct answers, and Claude
Code's own real, documented capabilities (`--resume`, the `SessionStart` `source` field) map onto
them cleanly without inventing anything fragile.

*(Amended at kickoff walkthrough 2026-07-14: the unattended-tower relaunch path now backs off and
disables on repeated failure, per REQ-A1.9 — see the added alternative below.)*

**Alternatives considered (added at kickoff):**
- No backoff on relaunch — the cron check simply relaunches on every tick it finds the tower dead.
  Rejected because: this was an oversight surfaced during the kickoff requirements walkthrough, not
  a considered choice — a tower that crash-loops (a bad config, a broken environment) would
  otherwise be relaunched forever with no human escalation, exactly the failure mode D-3 already
  exists to prevent for workers. REQ-A1.9 extends D-3's escalating-backoff-then-disable pattern to
  the tower-relaunch path instead of leaving an unexplained asymmetry between worker and tower
  crash handling.

### D-5: Positive-evidence-of-death as the shared kill/cleanup/restart predicate (C, orchestration-fleet D-2)

**Decision:** Every mechanism in this spec that kills, cleans up, or restarts a resource reuses
`orchestration-fleet`'s existing `positive-evidence-of-death` capability predicate rather than
inventing a parallel staleness check per mechanism.

**Alternatives considered:**
- A per-mechanism timeout heuristic (each of idle-cleanup, stale-window-cleanup, and the
  tower-liveness watchdog invents its own "stale after N minutes" rule). Rejected because: this is
  the exact class of mistake the fleet has already made once — the `2026-06-12` incident where a
  dead tmux socket plus a truncated process listing mimicked dead workers that were in fact alive,
  because the sweep didn't distinguish lost observability from observed death.
- Let the LLM classify aliveness from ambiguous signals. Rejected because: this is precisely the
  no-LLM-daemon-mechanics floor (D-18) this bundle carries — a destructive action needs a
  deterministic, positive signal, not a judgment call.

**Chosen because:** one predicate, reused everywhere destructive action is possible, is both
safer (the lesson is only learned once) and cheaper (no parallel implementation to drift).

**Superseded-by: D-34** (2026-12-25), in part: the predicate stays the only evidence for every kill,
cleanup and restart except the restart of a frozen session, which has its own evidence.

### D-6: Deterministic-script-only cleanup, self-targeting-guarded (N)

**Decision:** Stale window/pane/worktree cleanup runs as deterministic script logic, never
in-context model judgment, and explicitly refuses to target the process's own hosting session.

**Alternatives considered:**
- Let the tower's own LLM reasoning decide what to clean up (the historical pattern this spec
  displaces). Rejected because: a real, documented postmortem
  (`anthropics/claude-code#29787`) shows an LLM-driven cleanup non-deterministically issuing
  `tmux kill-session` against its own hosting pane, destroying the entire session. Cleanup
  decided by model judgment is not hypothetically risky; it has already happened.

**Chosen because:** deterministic code with an explicit self-targeting guard closes the exact
documented failure mode rather than trusting a model not to repeat it.

### D-7: `WorktreeCreate`/`WorktreeRemove` hook-driven worktree lifecycle tracking (N)

**Decision:** Worktree lifecycle is tracked via the `WorktreeCreate` and `WorktreeRemove` hook
events (creation via `--worktree`/`isolation: "worktree"`; removal at session exit or subagent
finish) rather than periodic disk scanning, wherever the backend supports hook registration.

**Alternatives considered:**
- Periodic filesystem scan for orphaned worktree directories (the only option before this hook
  pair was confirmed to exist). Rejected because: a scan can only ever notice staleness after the
  fact, on whatever cadence it runs; a hook fires exactly when the lifecycle event happens.

**Chosen because:** this closes a gap discovered mid-design (the hook pair wasn't part of the
original facet list) at zero additional mechanism cost — it's the same push-first principle as
D-1, applied to a resource this bundle already needs to track.

### D-8: Dirty-tree sweep scope — every tracked working tree, including the tower's own checkout (N)

**Decision:** The periodic sweep for stale uncommitted/unpushed diffs covers every worker
worktree *and* the tower's own checkout, on whatever branch it is currently on — not just worker
worktrees.

**Alternatives considered:**
- Worker worktrees only (workers already have a documented post-merge self-sync ritual).
  Rejected because: the motivating incident (a tower directly editing a config file and opening
  its own PR, per the doctrine-gap(tower-role) observation) happened on the *tower's* checkout, not
  a worker's — narrowing the sweep to workers would miss the exact case that prompted this
  requirement.
- No sweep at all; rely on the tower non-authoring boundary (D-17) to prevent the problem instead
  of catching it. Rejected because: a policy floor and a safety net are complementary, not
  redundant — D-17 reduces how often a tower edits directly; this sweep catches it when it happens
  anyway (including the graceful-handoff blind spot where a retiring tower's in-flight edit was
  never committed before it handed off).

**Chosen because:** the auto-heal handover's "rebuild from disk" model assumes disk state is
clean and attributable; this sweep is what makes that assumption actually checked, not just
assumed.

### D-9: Context-budget corroboration via peer-pane `/context` capture, capability-gated (N)

**Decision:** A peer pane running `/context`, capture-paned, offers a corroborating direct
context-budget signal alongside the existing completed-step-count proxy. It runs only against an
idle session, is capability-gated to backends that support a peer observation pane, and its
parsed output is treated as UI text (an unstable contract) — a parse failure degrades to the
step-count proxy with a warning, never an opaque halt.

**Alternatives considered:**
- Replace the step-count proxy entirely with the `/context` signal. Rejected because: `/context`'s
  output is documented as interactive-only, human-oriented UI text with no stability guarantee
  across Claude Code releases — it is a corroborating signal, not a replacement for the portable,
  version-stable proxy `context-budget-autoheal.md` already ships.
- Parse Claude Code's internal session transcript for real token counts instead. Rejected because:
  `context-budget-autoheal.md` already rejected this explicitly — the transcript schema is
  documented as internal and version-unstable, and a monitor that silently breaks on a release is
  exactly the failure this doctrine exists to prevent. The same reasoning applies here.

**Chosen because:** this closes the honest gap `context-budget-autoheal.md` already names ("no
supported way for a session to read its own context-window usage") without repeating either of
the approaches that doctrine already rejected, and it was an unconsumed observation
(`2026-07-09 context-budget premise challenge`) sitting unresolved in the fleet's own log.

### D-10: Ghost-text prevention via environment variable at dispatch, not runtime detection (N)

**Decision:** Every fleet-launched Claude Code session that another session reads via pane
capture (a dispatched worker, and any tower a meta-tower observes) is launched with
`CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false` set in its environment. A backspace-probe
disambiguation check may exist as a documented defense-in-depth fallback, but is never the
primary or required mechanism.

**Alternatives considered:**
- Runtime detection via a backspace probe (send a backspace, diff the pane before/after).
  Rejected as the primary mechanism because: it is a workaround for a problem that has an
  official prevention switch — confirmed via Claude Code's own documentation
  (`interactive-mode.md`) that `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false` disables the behavior
  entirely, and the tower already controls the launch environment of every session it dispatches.
- Runtime detection via a typed sentinel/probe token (the folklore method originally logged in
  the ghost-text-disambiguation observation). Rejected as the primary mechanism for the same
  reason — both detection methods are strictly worse than prevention when prevention is available
  and free.

**Chosen because:** an official disable switch, applied at launch, eliminates the ambiguity at
the source rather than detecting and working around it every time — a general principle worth
recording: prefer an official disable switch over a detection heuristic whenever the harness
exposes one.

### D-11: Rule-based (not confidence-calibrated-cascade) model/effort/command selection (N)

**Decision:** Per-task selection of model, reasoning effort, and which slash command(s) a
dispatched unit runs is resolved by a deterministic, task-type-keyed rule table, not a
confidence-calibrated model cascade.

**Alternatives considered:**
- A confidence-calibrated cascade (cheap model first, escalate on low confidence — the
  OpenRouter/LiteLLM/academic pattern surveyed). Rejected because: the survey found calibrating
  the escalation threshold correctly is an open, hard problem even in the literature ("the hard
  problem is calibrating the escalation threshold so it fires exactly when the cheap model is
  wrong, not merely uncertain") — disproportionate machinery for this bundle's actual need, per
  the proportionality doctrine.

**Chosen because:** a rule table is deterministic (no LLM judgment, per D-18), auditable, and
sufficient for the actual ask (routing routine vs. judgment-heavy work to an appropriate
model/effort tier) without taking on a genuinely unsolved calibration problem.

### D-12: Reactive fleet-wide throttling off Claude Code's native rate-limit signal (N)

**Decision:** Fleet-wide dispatch throttling is triggered reactively by detecting Claude Code's
own native rate-limit signal (its rate-limit prompt/retry event) and pausing dispatch until the
signaled reset time.

**Alternatives considered:**
- Proactive polling of a usage/quota API. Rejected because: confirmed via three Claude Code GitHub
  issues (#38380, #40793, #33820, all closed not-planned or unshipped) that no supported,
  machine-readable way exists to read Claude Code's own account-level usage or rate-limit state.
  The raw Anthropic API exposes `anthropic-ratelimit-*` response headers, but Claude Code CLI does
  not surface them to the invoking process.
- Local-transcript usage estimation (the `ccusage`-style community tool). Rejected as the primary
  mechanism because: it reconstructs *past* consumption from local JSONL files, not *remaining*
  server-side quota — useful as a corroborating estimate, not a throttling trigger.

**Chosen because:** this is the one concrete, already-working precedent found in the fleet-tooling
survey (`amux`'s fleet-wide rate-limit recovery: detect the shared rate-limit prompt across all
sessions on one account, parse the reset time, resume all parked sessions) — it reacts to Claude
Code's own authoritative signal rather than guessing at a number Claude Code doesn't expose.

**Superseded-by: D-23** (2026-07-20) — this decision's second alternative ("Proactive polling of a
usage/quota API," rejected because "no supported, machine-readable way exists to read Claude Code's
own account-level usage") rested on a premise now falsified: the `/usage` command output is
capturable and parseable. D-23 adds the proactive read and gate; the reactive mechanism this
decision describes is retained as the hard backstop (REQ-E1.7), not removed.

### D-13: Fleet stats as a derived, rendered view (N)

**Decision:** Fleet health/activity statistics are derived and rendered on demand from existing
per-worker/per-daemon state, never captured into a new shared-write accumulator file.

**Alternatives considered:**
- A new append-only stats log, written by every daemon action. Rejected because: this reopens the
  exact concurrent-write-conflict class `observation-recording` had to solve for the shared
  `opportunities.md` log (GitHub ignores `.gitattributes merge=union` on PR merges; no merge-time
  rule reconciles a shared file multiple PRs both append to and prune). A stats log with the same
  shape would hit the same wall for no reason, since nothing here needs to be committed.

**Chosen because:** `fleet-attention.sh`'s `render`/`queue` functions already prove the
derived-view pattern works for this exact class of data (per-worker current state, rendered on
demand); stats are the same shape, just aggregated counters instead of per-worker state.

### D-14: `statusline` value on the existing `notification_channel` knob (N)

**Decision:** A `statusline` value is added to the existing `notification_channel` overlay
knob's enum, rendering the fleet stats (D-13) natively inside the operator's own Claude Code
terminal via the `statusLine` feature, composing with `fleet-attention.sh`'s existing
render/queue functions.

**Alternatives considered:**
- A GUI/web dashboard. Rejected because: `orchestration-fleet` already deferred this explicitly,
  gated on "the terminal/editor-legible decision queue proving insufficient in practice" — a gate
  that has not fired, and building a separate app would duplicate the attention capability's
  existing render logic for no new information.
- A new, separate notification channel outside the existing enum. Rejected because: `statusLine`
  is confirmed a real, plugin-drivable, native Claude Code surface — it fits the existing
  `notification_channel` capability-vs-style split (the seam is core, the channel is overlay-owned)
  precisely, needing only a new enum value, not a new seam.

**Chosen because:** this is the one native, plugin-drivable, always-visible-in-terminal surface
Claude Code actually offers (confirmed against `statusline.md`), and it resolves the "dashboard,
visible in Claude Code" ask without reopening the GUI/web dashboard call.

### D-15: Operator kill-switch for the autonomous daemon layer (N)

**Decision:** A config knob pauses every autonomous daemon action this spec introduces (cleanup,
restart, throttle) without disabling fleet operation entirely.

**Alternatives considered:**
- No kill-switch; rely on the per-mechanism config knobs (e.g. `context_budget_threshold: off`) to
  disable individual daemons one at a time. Rejected because: an operator debugging something
  unusual needs one lever, not N separate ones to remember and re-enable correctly afterward.

**Chosen because:** cheap to build (one flag every daemon mechanism checks), and the failure mode
it prevents (an operator fighting their own automation mid-debug) is real and easy to hit.

### D-16: Audit trail for autonomous daemon actions (N)

**Decision:** Every autonomous daemon action this spec introduces logs its trigger and reasoning
to an audit trail available for human review.

**Alternatives considered:**
- No audit trail; rely on the decision queue for escalations only. Rejected because: the decision
  queue only surfaces items needing a human decision — an autonomous action that succeeded (a
  cleanup that ran, a throttle that engaged) leaves no trace at all without this, and "did things go
  out of whack" (the original motivating question) is unanswerable without a record of what
  actually happened.

**Chosen because:** this is the same audit-then-review discipline the rest of the fleet's
autonomy gate already applies to findings; extending it to daemon actions is consistent, not new
machinery.

### D-17: Tower non-authoring boundary (N)

**Decision:** A tower dispatches, monitors, and reconciles; it does not author repo, config, or
content changes itself except as a narrow, explicitly-flagged exception surfaced as a
Needs-human-judgment fork — never the default response to a "quick change" request.

**Alternatives considered:**
- Leave this implicit (the status quo). Rejected because: this is precisely the gap the
  doctrine-gap(tower-role) observation names — a tower, on a loose request, directly reversed a
  rationale-documented decision (disabling a markdownlint rule) and opened its own PR, instead of
  treating a decision-reversal as a fork or routing it as a worker chore. The doctrine never said
  this wasn't allowed, so nothing stopped it.

**Chosen because:** mining a real, already-logged incident into an explicit boundary closes the
gap at its source rather than leaving it as a recurring rationalization risk ("just a quick
config tweak"). This is the altitude decision for the doctrine-gap(tower-role) trigger
(`autopilot-reflex.md` — Seed claims): the observation named an unstated doctrine floor, not a
one-repo mechanism, so the fix lands as a doctrine statement (Task 1), not a per-repo script.
*(Amended at kickoff walkthrough 2026-07-14: recorded as the altitude D-ID for this trigger, cited
from the Goal.)*

### D-18: No-LLM-daemon-mechanics invariant (N)

**Decision:** No daemon, hook, or cron mechanism this spec introduces invokes an LLM to make a
routine mechanical decision. Every such mechanism is deterministic script logic operating on
structured signals (files, process IDs, git state, pattern-matched known text); LLM invocation
stays reserved for the tower and worker sessions doing the actual task work.

**Alternatives considered:**
- Use a cheap/fast LLM call to classify ambiguous cases (e.g. "is this worker stuck?"). Rejected
  because: every fleet-mechanics decision that requires an LLM call to work becomes itself subject
  to the exact rate-limit/cost-throttling problem this spec exists to manage (REQ-E1.3) — a
  bootstrapping absurdity. It also reintroduces the deterministic-vs-model-judgment risk D-6
  already closed for cleanup specifically, generalized to every daemon mechanism.

**Chosen because:** an audit of all 16 original facets found every one of them already
implementable deterministically once designed carefully — this decision just makes that a
binding constraint rather than an accident of how the design happened to land.

### D-19: Reject `auto` permission mode for fleet dispatch (N)

**Decision:** Fleet dispatch does not use Claude Code's `auto` permission mode for worker
sessions. The existing human-reviewed, human-installed static `config/worker-settings.json`
allowlist remains the sole permission-approval mechanism for dispatched workers.

**Alternatives considered:**
- Launch workers in `auto` mode to reduce permission-prompt blocking. Rejected because two
  independent reasons converge: (1) `auto` mode's classifier is LLM-based and judgment-driven,
  directly contradicting D-18's no-LLM-daemon-mechanics floor for the single most
  security-sensitive decision a dispatched session makes — Claude Code's own documentation
  cautions it is not for "security-critical code without human review," which is exactly what
  worker dispatch is; (2) it is mechanically incompatible with the existing delivery channel —
  `defaultMode: "auto"` is settable only in a user's own `~/.claude/settings.json`, and Claude Code
  deliberately ignores it in project `.claude/settings.json` as a security guard, so it cannot be
  shipped through the same human-reviewed, project-scoped `worker-settings.json` channel the
  existing allowlist uses.

**Chosen because:** the actual goal (workers not blocking on routine prompts) is already served,
more safely and more auditably, by the existing static allowlist plus this bundle's own
`PermissionRequest` push (REQ-A1.1) — `auto` mode buys nothing the current design doesn't already
get, at a real cost to both auditability and mechanical compatibility.

### D-20: Multi-tower coordination reuses the existing advisory lock (C, orchestration-concurrency D-4)

**Decision:** Coordination among multiple concurrently-running towers' daemon actions serializes
through `orchestration-concurrency`'s existing per-spec advisory lock; this bundle introduces no
second lock primitive.

**Alternatives considered:**
- A separate lock for daemon-layer coordination. Rejected because: `orchestration-concurrency`'s
  lock already exists specifically to guard state moves against concurrent towers; a second
  primitive would need its own stale-break logic and its own correctness argument for no benefit
  over reusing the first.

**Chosen because:** one lock primitive, reused everywhere concurrent coordination is needed, is
strictly simpler to reason about than two.

### D-21: Session-per-tower tmux isolation (N)

**Decision:** Fleet-launched sessions are structured session-per-tower (or an equivalent isolation
unit), so fleet activity does not land in a resident tmux operator's own windows or session.

**Alternatives considered:**
- Launch fleet windows directly inside whatever tmux session the operator happens to already be
  attached to. Rejected because: this clutters the operator's own working windows with fleet
  infrastructure they didn't ask to see in that session, and risks a fleet-driven action
  (cleanup, relay) touching a pane the operator is actively using for unrelated work.

**Chosen because:** isolating fleet activity into its own session (or equivalent unit) keeps a
tmux poweruser's existing workflow undisturbed while still keeping everything addressable and
attachable when they want to look.

### D-22: Every new knob resolves through the existing overlay mechanism (C, customization-overlay D-1)

**Decision:** Every configuration knob this spec introduces resolves through the existing
four-layer overlay mechanism (`config-get.sh` and the `resolve-*.sh` pattern), never a second
config-resolution path.

**Alternatives considered:**
- A bespoke config mechanism for this bundle's new knobs. Rejected because:
  `customization-overlay` already ships exactly this capability, and `review_sequence`'s resolver
  is a proven, working template (`resolve-review-sequence.sh`) for exactly this shape of problem —
  reinventing it here would fragment where an operator has to look to understand their own
  configuration.

**Chosen because:** consistency with the framework's one established configuration contract is
strictly better than a bundle-local variant, and it directly answers the operator's own question
("we need to make as much of this as configurable as possible") using infrastructure that already
exists rather than new infrastructure that would need its own review.

### D-23: Proactive account-usage read via capturable `/usage`, gating dispatch ahead of the wall (N, supersedes D-12's premise)

**Decision:** The fleet reads real account-level usage by capturing and parsing Claude Code's own
`/usage` command output into a machine-readable signal, and gates heavy/opus dispatch proactively
on configurable budget thresholds evaluated against it (REQ-E1.5, REQ-E1.6). The read covers **both**
windows `/usage` renders — the session (~5-hour rolling) and the weekly — each parsed explicitly,
because they carry different consequences: the session window burns fast but recovers in hours
(drives lighter, reversible downshift/concurrency responses), while the weekly window is the more
sensitive metric (hitting it can halt all work for days, so it warns earlier and harder). The
effective response is the more conservative across both windows, and the read is point-in-time (the
weekly window may reset unpredictably; the mechanism never models reset timing, it re-reads and
relaxes). The reactive rate-limit throttle (D-12) is retained as the hard backstop (REQ-E1.7), not
replaced. No per-orchestrator usage reservation is kept: because `/usage` is account-global it is
inherently shared-aware, so the shared figure is ground truth.

**Alternatives considered:**
- Keep reactive-only throttling (D-12 as-is). Rejected because: its founding premise — "no
  supported machine-readable way exists to proactively query account-level usage" (Claude Code
  issues #38380, #40793, #33820) — is now stale; `/usage` output is capturable and parseable (the
  tower did exactly this in-run via a throwaway pane). Reactive-only means the fleet always reaches
  the wall before governance reacts, and it is blind to concurrent towers and unrelated
  same-account work until the shared limit is already hit.
- Per-orchestrator usage reservation/accounting (each tower tracks its own budget share). Rejected
  because: `/usage` is account-global ground truth that already reflects every concurrent tower,
  all workers, and non-planwright work; a reservation ledger would be redundant, drift-prone, and
  reintroduce the shared-write-conflict class D-13 deliberately avoided.
- Local-transcript (`ccusage`-style) estimation as the proactive trigger. Rejected as the trigger
  (same reasoning as D-12): it reconstructs *past* consumption from local JSONL, not *remaining*
  server-side quota — it stays a Deferred corroborating estimate, not the gate input.

**Chosen because:** `/usage` is the one account-global, server-authoritative signal now reachable,
and gating on it proactively closes the exact cross-orchestrator blind spot the operator flagged
(orchestrators not keeping tabs on usage while other towers and unrelated work run) without any new
accumulator or reservation bookkeeping. **Research-rigor note (version-sensitive/undocumented
interface):** `/usage` output is an undocumented CLI surface with no stability guarantee — the same
three closed issues confirm Anthropic exposes no supported machine-readable usage API, so the
capture is a text-parse of a human-facing render and is inherently fragile across Claude Code
versions. The mechanism therefore MUST degrade gracefully (REQ-E1.5): an uncapturable or
unparseable `/usage` reports the signal unavailable and governance falls back to the reactive
backstop (D-12/REQ-E1.7) rather than blocking dispatch or guessing a number — the reactive throttle
is exactly the safety net that makes a best-effort proactive read safe to depend on.

### D-24: Configurable, budget-aware model/effort/command allocation (N, extends D-11)

**Decision:** The D-11 rule table (per-task model/effort/command selection) becomes
operator-configurable through the four-layer overlay mechanism (REQ-E1.8), with shipped defaults
preserving current behavior, and gains per-tier budget caps (REQ-E1.9). A cap is a **global-usage
threshold per tier** — expensive tiers withdraw from routine units at a lower account-global
percentage than cheap tiers — not per-model budget accounting, which the account-global `/usage`
signal cannot provide and E1.5 forbids; the "reserve opus for the hardest unit" outcome is realized
by the REQ-E1.10 pinned-unit exemption, not a reservation ledger. It remains a deterministic rule
table; D-11's rejection of a confidence-calibrated cascade stands unchanged.

**Alternatives considered:**
- Keep the hard-coded D-11 table. Rejected because: it cannot express the budget-aware allocation
  the operator applies by hand today (cheap model for mechanical/doc work, the most capable model
  reserved for the single foundational/hardest unit per wave) and cannot be tuned per repo/machine
  without code edits.
- A confidence-calibrated model cascade. Still rejected — D-11's reasoning holds: calibrating the
  escalation threshold is an open, hard problem, disproportionate to this bundle's need.
- An LLM deciding allocation per task. Rejected: violates the no-LLM-daemon-mechanics floor (D-18,
  REQ-G1.2); allocation stays deterministic script logic over structured inputs.

**Chosen because:** overlay-configurable knobs are planwright's one established configuration
contract (D-22, `customization-overlay` D-1), so the *capability* (config-driven, budget-aware
allocation) lands in core as opt-in and default-preserving while the specific *policy values*
(which model for which task type, the cap percentages) live in adopter/repo/machine-local overlays
— the `customization-boundary` capability-vs-style split. This lets an operator encode the manual
"reserve the most capable tier for the hardest unit per wave" heuristic as configuration without
taking on the calibration problem D-11 rejected or the determinism risk D-18 forbids.

### D-25: One restriction ladder (throttle, not two mechanisms); degrades capability, never safety (N)

**Decision:** Proactive governance is a single monotone **restriction ladder** rather than a
separate "pause gate" and "degrade ladder": `normal` → `downshift` (cheaper model/effort) →
`reduce-concurrency` (fewer workers) → `defer-heavy` (only cheap units admitted) → `defer-all`
(REQ-E1.6, REQ-E1.10). "Pause heavy dispatch" is just the `defer-heavy` rung — the same burn-reduction
axis as downshift, expressed harder — so the two never need a precedence rule. Each window maps its
usage to a target rung and the effective rung is the more restrictive of the two; the session window
is capped at `defer-heavy` (fast recovery — never proactively halt on it) while only the weekly
window may reach `defer-all`. The `downshift`/`reduce-concurrency` rungs degrade **capability only**
and never a carried safety floor: never below a full session-grade worker, never relaxing the
determinism floor (REQ-G1.2), never engaging `auto` (REQ-E1.4). Transitions apply hysteresis so the
ladder does not flap. A per-model reservation (REQ-E1.9, e.g. opus held for the hardest unit) is
exempt from `downshift` and `defer-heavy` but not from `defer-all` or the reactive wall — a
preference honored up to the fleet-critical rung, not an inviolable floor.

**Alternatives considered:**
- Two separate mechanisms (a pause gate and a degrade ladder) with a precedence rule deciding which
  fires. Rejected because: pause and downshift are two strengths on one burn-reduction axis, so a
  precedence rule is a symptom of the wrong model; unifying them into one rung ladder removes the
  ambiguity ("which fires at the threshold") entirely and makes the pinned-unit and both-windows
  cases fall out cleanly.
- Binary pause-all on tight budget (no ladder). Rejected because: it throws away capacity the
  cheaper rungs could still use for forward progress; the reactive throttle (REQ-E1.7) already
  handles the genuine hard wall, so the proactive layer should throttle, not stop, until budget is
  fleet-critical.
- Degrade by reducing worker count **only**. Rejected as the *sole* lever: it does not address
  per-unit cost, and one expensive unit can still exhaust budget while fewer-but-still-expensive
  workers run — so `reduce-concurrency` is *one rung* between `downshift` and `defer-heavy`, not the
  whole mechanism.
- Degrade safety to save tokens (swap session-grade workers for lighter scripts, or loosen the
  safe-decision floor). Rejected because: it violates fleet-autonomy's session-grade worker floor
  (Out of scope, carried) and the D-6/D-18 determinism floors — cost pressure never licenses weaker
  safety.

**Chosen because:** one ladder dissolves the E1.6/E1.10 precedence bug, and its shape yields three
properties the operator wanted: forward progress is preserved under pressure (throttle, don't stop);
the reserved hardest unit keeps its tier through normal-and-high pressure yet still yields at the
fleet-critical rung; and — because the *common* proactive range only throttles down to `defer-heavy`
— a wrong or unavailable `/usage` read can at worst mis-throttle, never halt the fleet, leaving
authoritative full-stop to the reactive backstop. Capability-only degradation keeps every safety
floor intact (the operator's "degrade capability, never safety"); the rungs, thresholds, and
tier/concurrency values are overlay values (D-24) while the invariants — capability-only, session
capped at `defer-heavy`, reservation-yields-at-`defer-all` — are normative in the REQs.

### D-26: This extension lands as configurable mechanism, not new doctrine (altitude, N)

**Decision:** The resource-governance extension is scoped as opt-in, default-preserving
configuration knobs plus deterministic script logic **within** this mechanism-primary bundle — not
as a new doctrine document or a first-class cross-cutting principle.

**Alternatives considered:**
- Mint budget governance as new doctrine (a standalone principle document). Rejected because: the
  seed's framing ("first-class governance concern", "we do this model-selection manually today")
  fires an altitude trigger, but the deliverable that resolves it is mechanism — config-driven
  allocation and a proactive gate — and the one genuinely doctrine-shaped invariant it relies on
  ("degrade capability, never safety") is an *application* of floors this bundle already carries
  (session-grade workers, D-6/D-18 determinism), not a new principle needing its own home.

**Chosen because:** per `autopilot-reflex`, an altitude trigger fired (a codified-manual-practice
claim) and must be reconciled with an explicit record rather than pencil-whipped; per
`proportionality` and `customization-boundary`, the resolution is a core *capability* with overlay
*values*, which fleet-autonomy's existing REQ-E/D-22 shape already accommodates. Recorded as the
trigger-scoped altitude D-ID (`autopilot-reflex` REQ-H1.1), cited from the Goal's
resource-governance-extension paragraph, so the `autopilot-reflex` REQ-H1.3 kickoff check reads it
from the bundle.

### D-27: Credit-continuation defaults to decline-and-wait, never auto-spend (N)

**Decision:** When Claude Code's wall offers a credit-continuation prompt (spend credits / extra
paid usage to keep going past the limit), the fleet's default response is to decline and wait for
the window to reset (REQ-E1.11); spending credits requires explicit operator opt-in through the
overlay. Auto-spend is never the shipped default.

**Alternatives considered:**
- Auto-accept credits to keep the fleet moving. Rejected because: it converts a rate-limit pause
  into unbounded, unattended money spend — an irreversible cost action taken with no human in the
  loop, exactly the class of act planwright reserves for the operator; a runaway loop could spend
  without limit.
- Say nothing (let each worker session answer the prompt however it happens to). Rejected because:
  non-deterministic per-session handling of a spend prompt is both a determinism-floor violation
  (REQ-G1.2) and a silent-spend risk; the response must be a single deterministic fleet policy.
- Build a dollar-spend ceiling to bound credit use. Rejected here as out of scope: the parked
  dollar-ceiling seed is a spend-*accounting* mechanism; this decision is spend-*avoidance* by
  default and needs no meter, so it ships without reopening that parked work.

**Chosen because:** declining by default keeps cost strictly opt-in — the safe, reversible choice
that matches planwright's treatment of irreversible/outward-facing actions as human-reserved, while
still letting an operator who genuinely wants to trade credits for continuity configure it. The
reactive backstop (REQ-E1.7) already gives "wait for reset" a well-defined behavior to fall into, so
decline-and-wait costs no new mechanism.

### D-28: Restriction-ladder state is derived from the shared audit trail, not stored (N)

**Decision:** The ladder's runtime state — the current rung and the timestamp of the last rung
transition (the input to hysteresis dwell) — is **derived from the shared audit trail** (Task 1's
audit helper, REQ-F1.4), not held in tower memory or a separate rung-state file. A tower reconstructs
the current fleet rung by reading the last rung-transition entry; a transition is taken under the
existing advisory lock (REQ-G1.3) and logged only on an actual rung change (edge-triggered).

**Alternatives considered:**
- In-memory per-tower rung + dwell clock. Rejected because: fleet-autonomy's towers are memoryless
  and cron-relaunched (REQ-A1.5/D-4), so a relaunch loses the state and the ladder re-evaluates from
  scratch — re-degrading/re-restoring, the exact flap REQ-E1.10's hysteresis forbids; and per-tower
  clocks make the anti-flap guarantee hold only within one tower's lifetime, not across the fleet
  sharing one account budget.
- A dedicated shared rung-state file each tower writes. Rejected because: it reintroduces the
  concurrent-shared-write-conflict class D-13 deliberately avoided (torn reads, lock discipline on a
  new artifact), for state that is already recoverable from the audit trail the ladder writes anyway.
- Level-triggered logging (log the rung on every per-dispatch evaluation). Rejected because: under
  multiple towers plus per-dispatch evaluation it floods the trail and makes "last transition"
  unrecoverable; edge-triggered logging keeps the trail the clean derivation source.

**Chosen because:** deriving state from the append-only audit trail the ladder already writes is
planwright's established "derive, never a shared-write accumulator" pattern (D-2, D-13): it costs no
new store, survives the memoryless relaunch by construction, and — because the trail is shared and
the `/usage` signal is account-global — yields one fleet-coherent rung rather than N drifting
per-tower clocks. The advisory lock (REQ-G1.3) already serializes daemon actions, so transition
writes inherit its ordering with no new concurrency machinery.

### D-34: A frozen session is its own finding, neither dead nor flailing (N, supersedes D-2 and D-5 in part)

**Decision:** A session is **frozen** when it is alive, in the middle of a turn, has used no
processor time over two spans, has left the mechanism's reminder unread through the second, and
waits for nobody (REQ-H1.1). This finding authorizes one act, the restart that keeps the session
(REQ-H1.8). It is not a sixth worker state, and the death predicate never reports it: a separate
reader answers "used none / used some / cannot tell", in its own words and with exit codes no caller
of `scripts/fleet-death-evidence.sh` can take for "dead". "In the middle of a turn" means the event
stream shows a user, assistant or tool event after both the last turn end and the latest start or
resume, and no turn result stands; the events the harness writes on its own after a turn has ended
do not count. Each launch and resume records the length of the stream at that moment, because a
resumed session writes its own start event only once a message reaches it, and until then the
stream still ends in the frozen turn. The fixed message of a restart opens a new turn once the
session has read it, so a session that freezes again can get its own reminder and its second restart; one that freezes before
reading it is reported to a person and not restarted. An idle session that never read a message is
not covered either; a person hears of it as today.

**Alternatives considered:**
- Treat a frozen session as dead and let the existing predicate say so. Rejected because: every
  cleanup, retire and worktree removal trusts that word, and a frozen session still holds a
  conversation and unsaved files.
- Restart a `flailing` or a `hung` session. Rejected because: `flailing` is a session that works
  without progress, where a restart repeats the loop (D-2), and `hung` rests on the age of a
  heartbeat, which is a timeout and not evidence (D-5).
- Keep both rules as they were and leave every frozen session to a person. Rejected because: the
  operator chose the restart, with limits (Sources).

**Chosen because:** D-5's lesson is that lost sight of a process must never pass for its death. This
evidence is the opposite of lost sight: the process is found, its counters are read twice, and they
did not move, while the reading itself is shown to work (D-35).

### D-35: No processor time means exactly zero, proved by a reading that works (N)

**Decision:** The mechanism compares, process by process, the user and system time of the session
and everything descended from it, at the finest unit the system gives: clock ticks from
`/proc/<pid>/stat` on Linux (own and waited-for children; `ps` there shows whole seconds only) and
hundredths of a second from `ps` on macOS (own time; a short-lived child shows only through the time
its parent spent starting it). Any rise voids the span. Each span lasts at least 15 minutes. The
tick process that the session's supervisor runs beside it is the control: it wakes every second
whether or not the session is silent, so if it shows no time either, the host slept, was paused, or
the reading failed. The supervisor itself cannot serve, because it waits for the session's output
and is silent when the session is. Only the tick's own time is read, not the short-lived helpers it
starts.

What can look alike, and how each is told apart:

| Case | What the reading shows | Told apart by |
| --- | --- | --- |
| A long model answer, or a slow or retried network request | A small steady rise: the program's own timers run (Sources) | The rise voids the span; the span outlasts the longest request |
| A slow test or build that works | Its own time rises | The rise |
| A command that waits silently (a remote build, a sleep) | The command shows none, the session's program a small rise | The rise, and a running command counts as waiting (REQ-H1.6) |
| A permission prompt, a question, a parked session, a wait for CI | A small rise | The rise, and the wait itself (REQ-H1.6) |
| A host that slept, was paused or suspended | None anywhere | The control, and the distance between checks |
| A session a person suspended or runs under a debugger | None | The process state |
| A session blocked on a disk or a network drive | None | The process state when the wait is uninterruptible; otherwise not possible |
| A host so loaded that the session gets no turn | None | The control and the rule for a second silent session; not fully possible |
| A subagent or a tool server at work | A rise when it works in the session's own processes, a small one when it works elsewhere | The rise, and an open call counts as waiting (REQ-H1.6) |
| A session that would have woken by itself later | None | Not possible. The log-only period counts how often it happens |

Four limits follow. A session whose program still ticks while its request is lost is not found,
because it uses some processor time. A session in planwright's sandbox is not found either: its
record broker runs as the session's child and looks for work several times a second. The sandbox is
off as shipped; the operator accepted this for now (2026-12-25, Sources), and a later change can fix
it (`tasks.md`, Deferred). A command that was detached from the session between two checks is not seen, since
its parent is gone; a restart does not end such a command. And the least rise measured on macOS,
about 0.04 seconds a minute, gives 0.6 seconds over a span, sixty times the unit; a later Claude Code that idles more
quietly would shrink that distance, so Task 16 measures it on both systems, the log-only period
watches it, and a new Claude Code version puts the restart back to logging only (D-39).

**Alternatives considered:**
- A small threshold above zero, to catch a program that ticks while its request is lost. Rejected
  because: it is wider than the operator's words, and the measured rise of a healthy waiting session
  overlaps it.
- Checks one or two minutes apart. Rejected because: a healthy session's rise would be only a few
  units of the clock, and one request may take longer than that.
- The time since the last event. Rejected because: that is a timeout, which D-5 rules out and which
  a long answer or a slow test exceeds.
- Processor time of the session's process alone. Rejected because: a child that works would not be
  seen.

**Chosen because:** zero is the operator's word, it needs no tuning, and every known healthy case
moves the counter.

### D-36: The reminder is the mechanism's own fixed text, and only its receipt counts (N)

**Decision:** The session keeper sends one fixed reminder by `steer`, after the first span. The rung
gives each message an id and the session returns it when it reads the message; the reminder is
unread while that receipt is missing. The text asks for nothing new and says that an open question
is to be asked again, so a healthy session that reads it loses nothing. A session that is silent
does not empty its input pipe, and a message cut off in a full pipe closes that channel until the
session is resumed, so the reminder goes out only when it is sure to fit. A reading taken before the
sending opens the second span, so a session that wakes to read the reminder shows a rise and is left
alone for the rest of that turn. If the host slept in between, the span is measured again under the
same unread reminder, since a second one is never sent in the same turn. The daemon action types
stay cleanup, restart and throttle: the reminder is the restart's first step.

**Alternatives considered:**
- Count any unread message, such as an instruction from mission control. Rejected because: a message
  sent in the middle of a turn is normally read only when the running step ends, and nobody chose
  its moment or its text as a test.
- Let mission control write the reminder. Rejected because: that is a model in a daemon decision
  (D-18), and a mission control that is away would stop the mechanism.
- Send the reminder first and measure afterwards. Rejected because: healthy sessions would then get
  automatic messages, the chatter D-2 rules out.

**Chosen because:** the first span keeps the reminder away from every session that shows life, and
one known message with a receipt makes "unread" a fact instead of a guess.

### D-37: Which sessions are covered (N)

**Decision:** Covered are the sessions planwright launched on the stream-json rung on this host to
do bounded work: workers, reviewers, ad-hoc sessions, and plan-step sessions. Every other session is
left to a person or to its own mechanism (REQ-H1.2).

| Session | Covered | Why |
| --- | --- | --- |
| Worker, reviewer, ad-hoc | yes | Launched and recorded by planwright, one bounded job, an owner to tell |
| Plan-step session | yes, when its record names its owner | The same rung and record; the unit that waits for it keeps the same handle |
| Mission control | no | It has its own handover, holds the program's name, and speaks with the operator |
| The hub | no | It serves every program; a wrong restart reaches all of them |
| Tower, orchestrator | no | D-4 governs their recovery; an attended one is never resumed for the operator (REQ-A1.6) |
| Kickoff relay | no | It waits for the operator by design |
| A session a person started or attends, or on `tmux` | no | It gives no read receipt, and a person may be typing in it |
| A session on another host | no | Its processes cannot be read |
| A session the core's supervisor started | no | core-rewrite REQ-F1.5 governs it until that bundle says otherwise |

**Alternatives considered:**
- Cover mission controls too. Rejected for this change because: the operator's words do not name
  them, and a mission control that stops is already visible to its operator. It can be added by its
  own amendment once the log-only period has shown the reading to be sound.
- Cover `tmux` sessions by watching the pane. Rejected because: a pane gives no receipt, so "unread"
  would be inferred.

**Chosen because:** these are the sessions where a receipt exists, nobody is typing, and an owner
hears of the restart.

### D-38: One restart path, which keeps the session as it was launched (N)

**Decision:** The existing part that restarts a live session is `scripts/fleet-streamjson.sh
relaunch` (stop, then resume by session id). This mechanism calls it from the session keeper's watch
pass (`scripts/mc-keeper.sh`), which already re-reads its verdict at the moment of acting. The
caller has to be outside the session, because `stop` refuses to run from inside the tree it ends.
The resumed session has to outlive that pass: the loop behind it ends its whole process group when it
is stopped, as at an update, so the session is resumed outside that group.
Three things are added to that path, not beside it:

- An **as-launched** form that keeps the permission profile, the permission policy, the sandbox,
  opt-ins, model, effort, other launch arguments and owner. Without it `relaunch` moves the worker
  onto the settings installed now, its purpose when a person calls it, writes the policy in its
  session record again from today's config, decides the sandbox again, carries over no other launch
  argument, and registers the session again under its caller. The launch therefore records all of
  these, the profile and the policy by a digest of their content; a session launched before that
  record existed is not covered. If they can no longer be given unchanged, the session stays running
  and the operator is told. The same holds for the parts of the user's and the project's own Claude
  settings that decide what a session may do, which a resume reads again, for the project's
  tool-server file, for the hooks, with the scripts they run, the tool servers, and the tool
  approvals in skills and commands that other enabled plugins bring, since a resume loads the version installed now, and for planwright's own scripts that approve or refuse a command and
  the hook registry that wires them: a rule added in any of these since the launch would widen what
  the session may do. A session launched before an update
  that touches those is therefore not
  restarted. The resumed session takes its environment from the
  program that resumes it, the session keeper or a person's shell, not from the first launch. Most of
  that is harmless, but another Claude configuration folder holds other settings and no such
  conversation, and another model address sends the conversation elsewhere, so a difference in one
  of these means no restart, and the operator is told: their choice of 2026-12-25 (Sources). Both
  are recorded as digests, because an address can hold a credential.
  Apart from that, the installed Claude Code and planwright may be newer than those that started the
  session; that is recorded, not prevented. An approval a person gave for the length of the session is not carried over, so the session may ask
  again.
- The **text of each instruction kept until the conversation file holds it**, with the override it
  was sent under, so the unread ones can be sent again in order. A receipt is not enough to drop the
  text, since a session can freeze between the receipt and the saving; and where the file shows a
  message as read, a missing receipt does not send it again. Each sending draws a new id, so a copy
  is recorded with its original before it goes out; if a pass dies between the two, nobody can tell
  whether it went, so it is not sent again and a person is told. The session can wake and read a
  message in the moment before the stop, so which ones are unread is read once more when it has
  ended. The first receipts are settled right before the
  stop, or the rung would report them as unread and someone would send them twice. For the same
  reason a `steer` from anyone else is refused while a restart runs, and so are a launch, `recover`
  and `relaunch`, which would bring the session back under today's settings. A message that
  came by another channel, such as one from another session, is not kept here; an unread one counts
  as waiting, and Task 17 finds out how it is seen. The operator's answer to a question kept in the
  core's store is one too: the core delivers it once, so a restart could not bring it back.
- The **checks before and after** (REQ-H1.7), and the fixed message after them, needed because a
  resumed session waits for its first message. It also names its session id only then, so the id is
  checked on its first event, and the unread instructions follow once it is right.

What is lost is the answer the model was writing when the session froze. Everything already recorded
in the conversation stays. A session with a command still running is not restarted at all: the
restart would cut the command off half-way, which the operator's words do not mention. The same
holds for a session with a subagent or a tool server at work. A command that had ended, but whose
outcome the session never read, is named in the fixed message as something to check before
repeating.

A failure after the stop leaves a stopped session with its conversation, files and record whole. It
is reported once and never retried automatically. A stop that ends only part of the session, a pass
that dies half-way, and a restarted session that never reads the fixed message are reported the same
way. Each report names one command that finishes the restart from where it stands. The rung's own
`recover` cannot serve for it: it refuses a session that runs, resumes under today's settings and
sends nothing. The session may have read the fixed message by the time a person acts, so the command
looks first and never ends a session that has. A second command gives the restart up in any of these
states, not only when the settings changed after the stop and the session cannot come back as
launched: a person must always have a way out that sends nothing twice. Both refuse a caller that is
itself a session or an automatic pass, because the retry they make is the one the mechanism may not
make, and both do nothing on a restart that is already finished or given up, so an old notice does
no harm. A session that ends, or stops taking input, after the fixed message and before its last
instruction is half-way too. Once a person was told, no pass sends the rest, or it could arrive while
the person acts on the notice. Finishing opens the restart again, so the passes go on and a new
failure is told anew. It resumes a session that has ended, and each resume sends the fixed message
anew, because the new process has read nothing yet. To a running session that read the message it
only sends the rest, and where that is not possible it says why and names giving up. One that a
partial stop left working, without having read the message, is neither ended nor sent anything, since
it may still hold the first copies: finishing says why and names giving up. The conversation file
shows that it works even when the supervisor that writes the event stream has ended. A finishing that
fails or is cut off before its fixed message leaves the restart half-way again, and never as it was,
because the instructions are not in the resumed process. After giving up, a session that still runs may yet read an instruction it
was sent before, so those are named apart and nobody sends them twice unaware.

The stop suspends the whole tree before it ends it, so whatever a stop left suspended is continued
first, in every case, by the next pass or by the command a person runs before it. If no process ended, nothing is half-way: the receipts are put back and the
session is left as it was. An end signal can still be waiting in a suspended process, so the session
is read once more before that is said. A process that has ended by then makes the restart half-way,
also when it ended by itself, because the receipts are settled and somebody has to be told.

**Alternatives considered:**
- A restart of its own, or a kill followed by a fresh launch. Rejected because: a second path would
  drift from the first, and a fresh session loses the conversation.
- Restart a session with a running command and tell it the command was cut off. Rejected because: a
  half-finished deployment or history edit is worse than a session that waits for a person.
- Resume without a message. Rejected because: the session would sit idle with its work unfinished.
- Restore files that changed during the restart. Rejected because: writing to the worktree is the
  one thing sure to destroy what the check protects.

**Chosen because:** the path exists, is single-initiator, refuses before the stop when a resume
could not work, and keeps the conversation and the worktree; only the promise "as it was launched"
is new.

### D-39: Logging only first, closed by a clean period, turned on by the operator (N)

**Decision:** A setting, `fleet_frozen_restart`, takes `off`, `log` or `on`, and ships as `log`. In
`log` nothing is sent and nothing is stopped: the mechanism records "would remind", and after the
second span "would restart, reminder not sent". That is a stricter trial than the real thing, since
the reminder could only have taken cases away. Each record is followed to its end, and one that
turns out wrong starts the period again (REQ-H1.9). The period is per host, at least 7 days. The
test session is a stand-in program that stops using processor time on purpose, because a suspended
one is excluded by its process state. When the period closes, the operator gets one item with the
counts, the undecided ones among them, and turns the restart on or does not. `on` is honored only
from the machine-local layer and only when it was set after the current period closed, so neither
the end of a period nor a change to the checks ever turns the restart on by itself. A file does not
say when it was changed by whom, so the checks decide it: an `on` they already read at the check
that closes the period is early. The operator then sets `log`, lets one check read it, and sets
`on` again; the notice about the early `on` says so.

A new version of the installed Claude Code puts the restart back to logging only in the same way: an
`on` the checks read when they first see that version is early. The operator chose this on 2026-12-25
(Sources). The notice names the limits to check
for that version, the longest model request and the longest foreground command, because a span has to
outlast both. The closed period stands, because
Claude Code updates itself often and a new period each time would never close; the operator judges by
the least rise and the versions shown in the record. The 7 days count only the time in which the checks
ran, so a week in which the setting was off, the layer paused or the session keeper stopped proves
nothing; that too is the operator's choice of 2026-12-25. The raise of a period that stays open does
count the days without a check, unless the setting is `off`, or a keeper that seldom runs would never be noticed.

This follows the core's live-switch rules where they fit: record beside real use first, start again
when a check changes, a period that saw nothing never closes, raise one that stays open, report
every turn. Two points differ. The core turns its own switches on after comparing with an existing
guard; here there is nothing to compare with, so a person decides. And the period is 7 days instead
of the core's 1 to 3, because a frozen session is rare.

**Alternatives considered:**
- Turn the restart on automatically after a clean period. Rejected because: clean means only that
  nothing wrong was seen in a week, and the act stops a live session.
- Send the reminder during the period too. Rejected because: the operator chose a log-only period,
  and a message to a session is an act.
- Make it a slice of the core's live switch. Rejected because: those slices are checks inside the
  core, and this mechanism is not part of the core.
- Leave the restart on across a new Claude Code version, or start the period again with each one.
  Rejected because: the first trusts a measurement of another program, and the second never ends.
- Go back to logging only when the least rise measured under the new version is lower than before.
  Rejected because: the restart stays on while that is being measured, so a healthy session could be
  restarted in that time. Its gain is real: new versions come every few days, and with the chosen rule
  the restart is off after each one until the operator turns it on again.

**Chosen because:** the only proof that healthy sessions are left alone is a record of healthy
sessions being left alone, on the operator's own machine.

### D-40: Two restarts in a row, then a person (N)

**Decision:** The count is kept per session and goes back to zero when the session finishes a turn.
The second restart in a row still happens, tells the operator at once, and is the last until a turn
is finished or a person clears the count (REQ-H1.10). If the session then finishes a turn, the
notice is withdrawn. A turn that only answers the mechanism's own message, with no tool use, is not
a finished turn, so a polite reply cannot keep the restarts going unseen. The owner hears of every
restart, the first one included. Other sessions are not affected.

**Alternatives considered:**
- Tell the operator only when the session freezes a third time. Rejected because: the operator asked
  to hear after two, and a third freeze needs another half hour to prove.
- Reuse the crash count of REQ-A1.4. Rejected because: that count allows more attempts and waits
  between them; a frozen session is not a crashed one, and mixing them would blur both limits.

**Chosen because:** it is the operator's own limit, counted by the one event that proves the session
works again.

### D-41: The frozen-session restart is configurable mechanism, not new doctrine (altitude, N)

**Decision:** The change turns something the operator does by hand into software, so the altitude
question is answered here: it stays one mechanism in this bundle, with its values in settings. The
doctrine statement that destructive actions need deterministic evidence is kept and applied; only
its pointer to the death predicate gains the one exception (Task 18).

**Alternatives considered:**
- A doctrine rule on when any live session may be restarted. Rejected because: there is one such
  mechanism, on one rung, and it has not run yet.
- An amendment to core-rewrite or mission-control instead. Rejected because: both rules that exclude
  the restart, the pause switch, the audit trail and the lock rule are this bundle's.

**Chosen because:** per `proportionality`, one mechanism with an operator setting needs no rule
above it. Recorded as the trigger-scoped altitude D-ID (`autopilot-reflex` REQ-H1.1) and cited from
the Goal's frozen-session paragraph.

## Changelog

- 2026-07-14 — Initial draft.
- 2026-07-14 — Kickoff walkthrough: amended D-1's wording (idle/done → idle) and D-4 (added the
  tower crash-loop backoff/disable alternative, citing new REQ-A1.9). Amended D-17: recorded as
  the altitude D-ID for the doctrine-gap(tower-role) trigger, per the kickoff sign-off lens pass's
  altitude check (`autopilot-reflex` REQ-H1.3).
- 2026-07-20 — Resource-governance extension (`/spec-draft` extend mode, Draft delta). Marked D-12
  `Superseded-by D-23` (premise "no machine-readable usage query" falsified by capturable
  `/usage`; body unchanged). Added D-23 (proactive `/usage` read + configurable dispatch gate,
  reactive throttle retained as backstop; carries the research-rigor fragility/degradation note for
  parsing an undocumented CLI surface), D-24 (configurable, budget-aware allocation extending D-11;
  capability-in-core / values-in-overlay per `customization-boundary`), D-25 (degrade ladder:
  capability only, never a carried safety floor), and D-26 (altitude record: this extension is
  configurable mechanism, not new doctrine, cited from the Goal per `autopilot-reflex` REQ-H1.1).
- 2026-07-20 — Extension-delta kickoff walkthrough. D-23 now reads both `/usage` windows
  (session + weekly) as a consequence-aware, point-in-time signal. D-25 recast as one **restriction
  ladder** (throttle, not two mechanisms): `normal`→`downshift`→`reduce-concurrency`→`defer-heavy`→
  `defer-all`, session capped at `defer-heavy`, reservation-yields-at-`defer-all`, and the safety
  property that the common proactive range can only mis-throttle, never halt. D-24 reframed caps as
  per-tier global-usage thresholds (not per-model accounting). Added D-27 (credit-continuation
  defaults to decline-and-wait, never auto-spend) and D-28 (ladder state derived from the shared
  audit trail, not stored — fleet-coherent, survives the memoryless relaunch, transitions under the
  advisory lock and edge-triggered). Fixed D-26's unqualified `REQ-H` refs to `autopilot-reflex`.

- 2026-12-25 — Frozen-session restart extension (meaning-class delta, drafted for the operator's
  signature). Added D-34 (a frozen session is its own finding), D-35 (exact zero, the control
  reading, the look-alike table), D-36 (the fixed reminder and its receipt), D-37 (coverage), D-38
  (one restart path, as launched), D-39 (the log-only period and who turns it on), D-40 (two in a
  row) and D-41 (altitude record). Marked D-2 and D-5 `Superseded-by D-34` in part, bodies unchanged.
  D-29 to D-33 are left free for the usage-signal amendment on this bundle's other open branch.

## Sources

See `requirements.md`'s `## Sources` section; this file's decisions cite the same seeds and
sibling specs.
