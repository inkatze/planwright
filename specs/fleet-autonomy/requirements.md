# Fleet Autonomy — Requirements

**Status:** Ready
**Last reviewed:** 2026-12-26
**Format-version:** 2
**Execution:** derived — see the status render

## Goal

planwright's fleet mechanisms today are all tower-loop-invoked: `fleet-attention.sh`,
`context-budget-monitor.sh`, and the relay protocol run only when a tower's own `--watch` step
remembers to call them, and routine liveness checks still poll worker panes via `capture-pane`.
Nothing watches whether the fleet's own housekeeping — or a tower's own working tree, or the tower
process itself — has quietly drifted out of whack, and a full ungraceful crash (a host reboot, a
killed terminal) leaves no path back to an actively-led session's actual context, only to
re-derived ledger state.

This spec moves that mechanical load into software: independent, hook- and heartbeat-driven
self-maintenance, so towers and workers spend their attention on task work, not clerical upkeep.
Three floors hold throughout: workers remain full session-grade Claude Code sessions the tower
drives, never downgraded to lighter-weight scripts; every autonomous cleanup, kill, or
restart decision is deterministic script logic bound by the existing autonomous-safe-decision
policy, never in-context model judgment; and towers dispatch, monitor, and reconcile, but do not
author repo/config/content changes themselves except as a narrow, explicitly-flagged exception
(D-17).

It builds on `orchestration-fleet`'s execution/attention seams and `orchestration-concurrency`'s
state-safety as consumed, authoritative contracts, and is informed by prior art surveyed across
process supervision (systemd, Kubernetes, CI-runner fleets), the young Claude-Code-fleet-tooling
ecosystem, and LLM cost-governance practice — three areas surveyed and found thin, without a
mature precedent this spec can simply defer to wholesale.

**Resource-governance extension (2026-07-20).** This bundle's `REQ-E — Resource governance` group
is extended to close two coupled gaps that surfaced in fleet operation after the original bundle
shipped. First, the fleet's usage governance is **reactive only**: `REQ-E1.3`/D-12's throttle
waits until a session *hits* the wall and renders the retry text before pausing, on the premise
that "no supported machine-readable way exists to proactively query account-level usage." That
premise is now stale — the `/usage` command output is capturable and parseable, and because
`/usage` is **account-global** it is inherently shared-aware (it reflects every concurrent tower,
all workers, and unrelated non-planwright work on the same account), which is exactly the
cross-orchestrator blind spot the reactive-only model cannot see. Second, the `REQ-E1.1`/D-11
model/effort/command selection table is deterministic but not operator-configurable for **smart,
budget-aware allocation** (per-task model by complexity, per-model budget caps/shares of the
shared limit, a degrade-to-cheaper ladder when budget is tight). The two are coupled: budget-aware
allocation needs the proactive usage read to decide *when* to downshift. The extension lands as
opt-in, default-preserving configuration knobs and deterministic script logic within this
mechanism-primary bundle — a capability in core, its policy values in overlays — not as new
doctrine (the altitude call, D-26).

**Frozen-session restart extension (2026-12-25).** Until this extension the fleet restarted a
session only on positive evidence that it had died. A session can also stay alive and stop: its
process exists, uses no processor time, reads nothing, and waits for nobody. The operator chose to let
planwright restart such a session, with limits, in these words: "Only if a reminder stays unread
and it used no processor time between two checks, and never while it waits for an answer. It keeps
its conversation and unsaved files, starts with a log-only period, and tells you after two restarts
in a row with no finished turn." `REQ-H` makes those words exact and adds only narrower conditions.
REQ-A1.10 and REQ-A1.11 replace the two rules that excluded it. The extension is one more
deterministic, pausable, audited restart inside this bundle, not new doctrine (the altitude call,
D-41).

## Scope

### In scope

- Heartbeat-based worker liveness, pushed via native Claude Code hooks wherever a real event
  exists, replacing routine `capture-pane` polling; graceful across every dispatch backend
  (`subagent`, `tmux`, `print`, `in-session`).
- A three-way idle / hung / awaiting-human classification, plus a fourth, distinct **flailing**
  state (heartbeating, no forward progress) and escalating crash-loop backoff for stuck or
  repeatedly-failing workers.
- A tower-liveness watchdog covering ungraceful tower death, mode-aware: an external
  cron-scheduled check for unattended towers (relaunching a fresh, memoryless tower — never
  another tower watching a tower), and a `SessionStart` hook signposting the exact native
  `--resume` command for an interactively-led tower that died unexpectedly.
- Stale window/pane/worktree cleanup beyond the existing merged-and-idle case, and a sweep for
  stale uncommitted/unpushed diffs across every working tree the fleet tracks — including a
  tower's own checkout, on whatever branch it is on — all deterministic and
  positive-evidence-of-death gated.
- A corroborating direct context-budget signal (a peer pane running `/context`, capture-paned),
  capability-gated, with the existing step-count proxy retained as the portable fallback.
- Ghost-text prevention at dispatch, not detection at runtime, for every fleet-launched session
  read via pane capture.
- Rule-based per-task selection of model, reasoning effort, and which slash command(s) (generic
  or custom) a dispatched unit runs.
- Reactive fleet-wide dispatch throttling keyed off Claude Code's own native rate-limit signal,
  retained as the hard backstop beneath the proactive gate below.
- A proactive, shared-aware usage gate: reading real account-level usage from the capturable
  `/usage` command output — both the session (~5-hour) and weekly windows — and gating heavy/opus
  dispatch on configurable per-window budget thresholds (a consequence-aware default: the weekly
  window is the more sensitive metric), warning earlier, ahead of the reactive wall.
- Credit-continuation recovery: when the wall offers to spend credits to continue, declining and
  waiting for reset by default (never auto-spending), with credit-spend gated behind explicit
  operator opt-in.
- Operator-configurable, budget-aware model/effort/command allocation: the selection policy tunable
  through the overlay layers, per-model budget caps/shares of the shared limit, and a
  degrade-to-cheaper-tier ladder driven by the proactive gate — degrading capability, never any
  carried safety floor.
- An operator kill-switch pausing the autonomous daemon layer without disabling the fleet, and an
  audit trail for every autonomous daemon action.
- Lightweight fleet stats, derived and rendered on demand (never a new shared-write accumulator),
  surfaced through a new `statusline` value on the existing `notification_channel` overlay knob —
  a native-in-terminal surface, not a GUI/web dashboard.
- A restart of a **frozen** session (alive, in the middle of a turn, no processor time, a reminder
  unread, waiting for nobody) through the existing stream-json `relaunch`. It keeps the conversation
  and the unsaved files, ships logging only, and gives up after two restarts in a row with no
  finished turn (`REQ-H`).
- A tower non-authoring boundary, a blanket no-LLM-daemon-mechanics invariant, and an explicit
  rejection of Claude Code's `auto` permission mode for fleet dispatch, all as carried floors.
- Every knob this spec introduces resolving through the existing four-layer overlay mechanism.

### Out of scope

- Auto-merge at any tier (permanent floor, carried unchanged).
- Replacing a worker's Claude Code session with a lighter-weight script or non-agentic subprocess.
- A GUI/web fleet dashboard (`orchestration-fleet`'s existing `Deferred` call stands; the
  `statusline` channel meets the "visible in Claude Code" need without reopening it).
- A second-multiplexer adapter (still gated on a concrete adopter need, per `orchestration-fleet`).
- `orchestration-concurrency`'s state-safety internals (consumed as authoritative, never
  redefined here).
- A parallel autonomy taxonomy (the existing finding-categorization mapping is reused, not
  replaced).
- New AI/agent frameworks (Claude Code primitives only).
- A confidence-calibrated model-routing cascade (a rule-based heuristic is in scope; the
  calibration problem the cascade literature flags as hard is not).
- A self-imposed **dollar-spend** ceiling, distinct from both the reactive rate-limit throttle and
  the proactive usage gate this bundle adds (parked as a pending seed; no framework surveyed has a
  mature precedent to build on). The proactive gate added here reads the account's own usage
  percentage against its rate-limit window — it is not a currency-denominated budget. REQ-E1.11's
  default refusal to spend credits at the wall is spend-*avoidance*, not spend *accounting*: it
  neither meters nor caps dollars, so it does not reopen this parked ceiling.
- Extending the `review_sequence` knob to chain post-PR autonomous-loop skills
  (`/panel-pairing`, `/copilot-pairing`) or introducing task-PR-ready-marking automation (parked
  as the `review-gauntlet` pending seed — a different decision domain, task-execution convergence
  architecture rather than fleet/worker/tower orchestration).
- Restarting a session that still uses processor time, however little, including one whose program
  runs while its request is lost and one in planwright's sandbox, whose record broker keeps ticking
  inside it; and any automatic restart of the hub, a mission control, a tower or a session a person
  attends (D-35, D-37).

## REQ-A — Liveness & recovery

- **REQ-A1.1** Worker state transitions SHALL be pushed via native Claude Code hook events at the
  instant they occur, wherever a real event exists, rather than discovered by a tower polling a
  worker's pane: `Stop` for working→idle, `PermissionRequest` for working→awaiting-human,
  the next `PostToolUse` after a pending `PermissionRequest` for awaiting-human→working,
  `SessionEnd` for session termination, and `StopFailure` for a turn ending on an API error. This
  mechanism SHALL degrade gracefully on a backend that cannot register hooks on a dispatched
  session, falling back to the existing capture-pane observation.
  *(Cites: D-1.)*
- **REQ-A1.2** A worker's state SHALL be classified as exactly one of: `working`, `idle`,
  `hung`, `awaiting-human`, or `flailing`. `flailing` SHALL be distinguished from `hung`: a
  `flailing` worker is heartbeating (harness responsive) but shows no forward progress (no new
  commit, no state change) across a configured threshold of heartbeats; a `hung` worker has
  stopped heartbeating entirely. Neither state SHALL be inferred from a timeout alone where a
  positive-evidence check (REQ-A1.7) is available.
  *(Cites: D-2.)*
- **REQ-A1.3** A `flailing` classification SHALL escalate to a human decision (the fork "this
  task may be stuck") and SHALL NOT be resolved by an automatic nudge or restart.
  *(Cites: D-2.)*
  **Superseded-by: REQ-A1.10** (2026-12-25): the rule for a `flailing` worker stands; the new text
  separates it from a frozen session, which `REQ-H` governs.
- **REQ-A1.10** (supersedes REQ-A1.3) A `flailing` classification SHALL escalate to a human decision
  (the fork "this task may be stuck") and SHALL NOT, by itself or together with any other
  classification, cause an automatic reminder or restart. While that decision is open the session
  counts as waiting for an answer (REQ-H1.6). The only automatic reminder and the only automatic
  restart of a live session that has started are those of `REQ-H`, on that group's own evidence;
  the stream-json launch's one retry of a session that never started, and the resume of a session
  that ended on a usage limit, stay as they are.
  *(Cites: D-2, D-34.)*
- **REQ-A1.4** A worker that crashes and is relaunched repeatedly SHALL back off on an escalating
  schedule and SHALL be disabled after a configured consecutive-failure threshold, escalating to
  a human decision rather than restart-looping indefinitely.
  *(Cites: D-3.)*
- **REQ-A1.5** An external, cron-scheduled check (never another Claude Code tower session) SHALL
  periodically verify, per spec, that a live tower process exists whenever ready work exists; on
  positive evidence of tower death (REQ-A1.7) with no live process, it SHALL launch a fresh,
  memoryless tower per the existing `continue-as-new` auto-heal handover — the same disk-rebuild
  model the graceful context-budget handoff already uses. This check SHALL apply only to towers
  known to be running in unattended (`--watch`) mode.
  *(Cites: D-4; orchestration-fleet REQ-C1.1, REQ-C1.2 (Sources).)*
- **REQ-A1.6** For a tower known to have been running in interactively-led mode, a `SessionStart`
  hook with `source: "startup"` SHALL detect an orphaned tower marker for the current
  repo/worktree and surface the exact recovery command (`claude --resume <session-id>`) to the
  human. This mechanism SHALL NOT auto-resume the session and SHALL NOT auto-discard the marker;
  the human chooses.
  *(Cites: D-4.)*
- **REQ-A1.7** Every mechanism in this spec that kills, cleans up, or restarts a resource SHALL
  act only on positive evidence of death or staleness (reusing the backend capability contract's
  existing `positive-evidence-of-death` predicate), never on a timeout or ambiguous/lost
  observability alone.
  *(Cites: D-5; orchestration-fleet's backend capability contract (Sources).)*
  **Superseded-by: REQ-A1.11** (2026-12-25): one exception is added, the restart of a frozen session.
- **REQ-A1.11** (supersedes REQ-A1.7) Every mechanism in this spec that kills, cleans up, or restarts
  a resource SHALL act only on positive evidence of death or staleness (reusing the backend
  capability contract's existing `positive-evidence-of-death` predicate), never on a timeout or
  ambiguous/lost observability alone. The one exception is the restart of a frozen session, which
  SHALL act only on the whole evidence of REQ-H1.1. That evidence SHALL NOT be reported as death by
  the predicate, and SHALL NOT authorize a cleanup, a retire, a worktree removal, or a kill that is
  not followed by the resume of the same session.
  *(Cites: D-5, D-34; orchestration-fleet's backend capability contract (Sources).)*
- **REQ-A1.8** The push mechanisms in REQ-A1.1 SHALL be treated as a latency optimization, not
  the sole source of correctness: the health watchdog (REQ-B1.3, REQ-F1.1) SHALL periodically
  reconcile state from ground truth (git, process, heartbeat-file evidence) regardless of whether
  pushes appear to be arriving, self-healing a missed hook fire, a failed write, or a dropped
  event on its next sweep.
  *(Cites: D-1.)*
- **REQ-A1.9** A tower relaunched repeatedly by the REQ-A1.5 cron watchdog SHALL back off on the
  same escalating schedule as REQ-A1.4 and SHALL be disabled — the cron check stops relaunching —
  after a configured consecutive-failure threshold, escalating to a human decision rather than
  relaunching indefinitely on every cron tick.
  *(Cites: D-4; kickoff §3 REQ-A (2026-07-14).)*

## REQ-B — Cleanup & housekeeping

- **REQ-B1.1** Stale window, pane, and worktree cleanup beyond the existing merged-and-idle case
  SHALL run as deterministic script logic, never in-context model judgment, and SHALL refuse to
  target the process's own hosting session (a self-targeting guard).
  *(Cites: D-6; the anthropics/claude-code#29787 self-termination postmortem (Sources).)*
- **REQ-B1.2** Worktree lifecycle tracking SHALL be pushed via the `WorktreeCreate` and
  `WorktreeRemove` hook events at creation and removal, rather than discovered by periodic disk
  scanning, wherever the dispatch backend supports hook registration. This mechanism SHALL degrade
  gracefully on a backend that cannot register the hook pair, falling back to periodic disk
  scanning.
  *(Cites: D-7.)*
- **REQ-B1.3** A periodic sweep SHALL check every working tree the fleet is tracking — every
  worker worktree and the tower's own checkout, on whatever branch it is currently on — for
  uncommitted or unpushed diffs sitting stale past a configured threshold, and SHALL escalate any
  such finding to the decision queue rather than leaving it to silently persist through a
  handover or a crash.
  *(Cites: D-8.)*

## REQ-C — Context-budget corroboration

- **REQ-C1.1** A corroborating, direct context-budget signal SHALL be available: a peer pane
  running `/context`, capture-paned, offered alongside the existing completed-step-count proxy.
  This signal is capability-gated (available only where the dispatch backend supports a peer
  observation pane) and the step-count proxy SHALL remain the portable fallback in every case.
  *(Cites: D-9; the context-budget premise-challenge observation (Sources).)*
- **REQ-C1.2** The peer-pane `/context` check SHALL only be attempted while the observed session
  is idle; it SHALL NOT run against a busy session, and its parsed output SHALL be treated as
  UI text (an unstable contract), never a stable API — a parse failure SHALL degrade to the
  step-count proxy with a warning, never halt opaquely.
  *(Cites: D-9.)*

## REQ-D — Relay hygiene

- **REQ-D1.1** Every fleet-launched Claude Code session that another session reads via pane
  capture (a dispatched worker, and any tower a meta-tower observes) SHALL be launched with
  `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false` set in its environment, preventing input-line
  ghost-text ambiguity at the source rather than detecting it at runtime.
  *(Cites: D-10.)*
- **REQ-D1.2** A backspace-probe disambiguation check MAY be implemented as a documented
  defense-in-depth fallback for the case where REQ-D1.1's environment variable was not applied
  (e.g. a future Claude Code surface renders suggestions somewhere this does not cover), but
  SHALL NOT be the primary or required mechanism.
  *(Cites: D-10; the ghost-text-disambiguation observation (Sources).)*

## REQ-E — Resource governance

- **REQ-E1.1** Per-task model and reasoning-effort selection SHALL be resolved by a rule-based,
  task-type-keyed heuristic table (a deterministic mapping), not a confidence-calibrated model
  cascade.
  *(Cites: D-11.)*
- **REQ-E1.2** Selection of which slash command(s) — generic or custom — a dispatched unit
  invokes SHALL be resolved by the same rule-based heuristic mechanism as REQ-E1.1, distinct from
  and never overlapping the existing `review_sequence` knob's convergence-phase scope.
  *(Cites: D-11.)*
- **REQ-E1.3** Fleet-wide dispatch throttling SHALL be reactive, triggered by detecting Claude
  Code's own native rate-limit signal (its rate-limit prompt/retry event) fleet-wide and pausing
  dispatch until the signaled reset time, since no supported machine-readable way exists to
  proactively query Claude Code's own account-level usage or rate-limit state.
  *(Cites: D-12.)*
  **Superseded-by: REQ-E1.7** (2026-07-20) — the "no machine-readable usage query" premise is
  stale (`/usage` is now capturable, D-23); reactive throttling is retained as the hard backstop
  but is no longer the sole governance mechanism.
- **REQ-E1.4** Fleet dispatch SHALL NOT use Claude Code's `auto` permission mode for worker
  sessions. The existing human-reviewed, human-installed static worker-settings-profile allowlist
  (`config/worker-settings.json`) SHALL remain the sole permission-approval mechanism for
  dispatched workers.
  *(Cites: D-19.)*
- **REQ-E1.5** A proactive account-usage read SHALL capture and parse Claude Code's own `/usage`
  command output into a machine-readable usage signal covering **both** concurrently-active windows
  it renders — the **session** (~5-hour rolling) window and the **weekly** window — each identified
  explicitly (by label, never by position) with its consumed percentage and, where the render shows
  it, its reset time. If an expected window is absent or unparseable, that window's signal SHALL be
  reported unavailable rather than guessed. The read is a **point-in-time** truth: the weekly window
  may reset unpredictably (Anthropic may reset it mid-week, unobservably to the fleet), and the
  mechanism SHALL NOT predict or model reset timing — it acts on the current reading and relaxes as
  soon as a fresh read shows lower usage. Because `/usage` is account-global, the read SHALL be
  treated as inherently shared-aware — reflecting every concurrent tower, all workers, and unrelated
  non-planwright work on the same account — and the mechanism SHALL NOT maintain any
  per-orchestrator usage reservation or accounting (the shared `/usage` figure is ground truth).
  Because the capture is expensive, the signal SHALL be cached and refreshed on an
  overlay-configurable cadence off the dispatch hot path (never a synchronous per-dispatch scrape),
  with a conservative shipped default cadence; the refresh cadence SHALL be shorter than the TTL
  (validated), and a cached value staler than its TTL SHALL be treated as unavailable. The cache is
  per-tower and local (each tower reads `/usage` independently; there is no shared cache file, so no
  cross-tower write hazard). The captured render is **untrusted terminal output**: control and escape
  bytes SHALL be stripped before parsing (security-posture echo-discipline), and any intermediate
  capture artifact SHALL be access-restricted and removed after parse. Only the extracted signal and
  the resulting rung decision SHALL be recorded in logs, the audit trail, and any operator-facing
  surface (warnings, escalation holds) — never the raw `/usage` render, which can carry account or
  plan identifiers (security-posture artifact-hygiene). The read SHALL apply a plausibility check —
  the parsed value within 0–100 and consistent with the render's expected shape — and a parse that
  succeeds but yields an implausible value SHALL be treated as unavailable, never acted on. The read
  SHALL degrade gracefully: when a window's `/usage` value cannot be captured, cannot be parsed, is
  implausible, or is stale beyond its configured TTL, that window's signal SHALL be reported
  unavailable, and where no window signal is available governance SHALL fall back to the reactive
  backstop (REQ-E1.7) — the deterministic floor, so
  the fleet never hard-blocks on a missing signal — and MAY additionally escalate to the operator
  (an Awaiting-input hold, where the operator may choose a model, wait, or proceed) rather than
  silently continuing. The mechanism SHALL never block or guess a number on an unavailable signal.
  Whereas that per-incidence escalation is optional, **sustained** unavailability (the signal
  unavailable across an overlay-configurable number of consecutive read cadences) SHALL raise a
  **required** operator-facing surface — a warning escalating to an Awaiting-input hold — so a
  permanently broken `/usage` parse (the D-23 version-drift fragility) is never silent. An
  outstanding operator hold SHALL be cleared when the kill-switch is engaged (the operator has
  assumed control; the hold no longer applies).
  *(Cites: D-23; obs:5d6d206c.)*
- **REQ-E1.6** Proactive governance SHALL express dispatch gating and allocation degrade as a
  single monotone **restriction ladder**, not two competing mechanisms. The rungs, lightest to
  heaviest, are: `normal` → `downshift` (cheaper model/effort tier, REQ-E1.10) → `reduce-concurrency`
  (fewer simultaneous workers) → `defer-heavy` (admit only cheaper units; heavy/opus units wait) →
  `defer-all` (admit no new dispatch). "Pause heavy dispatch" is the `defer-heavy` rung, not a
  separate action. Each window (session and weekly) SHALL carry overlay-resolved thresholds mapping
  its usage percentage to a target rung, and the **effective rung SHALL be the more restrictive** of
  the two windows' targets. The shipped default SHALL be **consequence-aware**: the **session**
  (~5-hour) window — fast-burning but short to recover — SHALL be **capped at `defer-heavy`** (a
  session spike never proactively halts the fleet; the reactive backstop catches a genuine session
  wall), while the **weekly** window MAY reach `defer-all` (hitting it can halt work for days, so it
  escalates harder and earlier). Because the proactive layer's common range only throttles (down to
  `defer-heavy`), a wrong or unavailable read can at worst mis-throttle, never fully halt the fleet —
  authoritative full-stop remains the reactive backstop (REQ-E1.7). Comparisons SHALL be
  deterministic (≥ at the configured percentage), never an LLM judgment (REQ-G1.2); thresholds SHALL
  resolve through the four-layer overlay mechanism (REQ-G1.5); each window's rung thresholds SHALL be
  monotonically ordered (validated). Each rung transition is a throttle-family daemon action —
  audited and kill-switchable on the same footing as the reactive throttle (REQ-F1.3, REQ-F1.4) — and
  introduces no new daemon-action type.
  *(Cites: D-23; obs:5d6d206c.)*
- **REQ-E1.7** Reactive fleet-wide dispatch throttling (the REQ-E1.3 mechanism: detect Claude
  Code's native rate-limit signal, pause fleet-wide, resume at the signaled reset time) SHALL be
  retained as the hard backstop beneath the proactive gate (REQ-E1.6). The two SHALL compose: the
  proactive gate aims to keep the fleet from reaching the wall, and the reactive throttle catches
  the case where it does anyway (including load the proactive read cannot see between reads). This
  requirement carries no premise about the (un)availability of a machine-readable usage query. When
  the operator kill-switch (REQ-F1.3) pauses the daemon layer, the proactive gate and this reactive
  throttle are paused with it — the operator has assumed manual control, so under the kill-switch the
  governing floor is the operator by design, not an always-on software backstop; absent the
  kill-switch, this reactive throttle is the authoritative full-stop.
  *(Cites: D-12, D-23; supersedes REQ-E1.3.)*
- **REQ-E1.8** The per-task model/effort/command selection policy (the REQ-E1.1/REQ-E1.2 rule
  table) SHALL be operator-configurable through the four-layer overlay mechanism (REQ-G1.5), so an
  operator can tune per-task-type model and effort without code changes. The shipped defaults SHALL
  preserve the current selection behavior (opt-in, default-preserving): an operator who configures
  nothing gets today's mapping. The policy SHALL remain a deterministic rule table (REQ-E1.1's
  no-cascade, no-LLM property is preserved, REQ-G1.2).
  *(Cites: D-24; obs:9af1f82f.)*
- **REQ-E1.9** The allocation config SHALL support per-tier budget caps expressed as **global-usage
  thresholds**: the more expensive a tier (e.g. opus), the lower the account-global usage percentage
  at which it is withdrawn from **routine** units — so as budget tightens, expensive tiers drop out
  for routine work before cheaper tiers do. Because the REQ-E1.5 signal is account-global with no
  per-model breakdown (and E1.5 forbids per-model accounting), a cap is a per-tier threshold on that
  global signal, never per-model budget accounting or a reservation ledger; the "reserve the most
  capable tier for the genuinely-hardest unit" outcome is realized through the REQ-E1.10 pinned-unit
  exemption (the pinned unit keeps its tier while routine units withdraw from it), not a ledger.
  Caps SHALL resolve through the overlay mechanism (REQ-G1.5), SHALL be enforced by deterministic
  comparison against the signal, never an LLM judgment (REQ-G1.2), and SHALL be inactive when the
  signal is unavailable (allocation then follows the REQ-E1.10 unavailable-signal behavior).
  *(Cites: D-24; obs:9af1f82f.)*
- **REQ-E1.10** The `downshift` and `reduce-concurrency` rungs of the restriction ladder (REQ-E1.6)
  SHALL degrade **capability only** and SHALL NEVER weaken a carried safety floor: they SHALL NOT
  downgrade a worker below a full session-grade Claude Code session (Out of scope:
  lighter-weight-script workers), SHALL NOT relax the autonomous-safe-decision determinism floor
  (REQ-G1.2), and SHALL NOT engage Claude Code's `auto` permission mode (REQ-E1.4). The ladder — its
  rungs, per-window thresholds, and tier/concurrency values — SHALL resolve through the overlay
  mechanism (REQ-G1.5); each rung transition SHALL be an audited daemon action subject to the
  kill-switch (REQ-F1.3, REQ-F1.4) — engaging the kill-switch returns allocation to the default
  (un-degraded `normal`) policy. Rung transitions (climb and descend) SHALL apply hysteresis — a
  descend threshold below the climb threshold, and/or a minimum dwell at a rung before the next
  transition — resolved through the overlay (REQ-G1.5), so the ladder does not flap on a noisy read.
  A per-model reservation (REQ-E1.9) is honored thus: the reserved unit (e.g. opus pinned for the
  genuinely-hardest unit) SHALL be exempt from the `downshift` and `defer-heavy` rungs — running at
  its reserved tier through normal-and-high pressure — but SHALL NOT be exempt from `defer-all` or
  the reactive wall. A reservation is therefore a preference honored up to the fleet-critical rung,
  not an inviolable floor; the shipped default reserves nothing (every unit follows the ladder).
  When the usage signal is **unavailable** (REQ-E1.5), the ladder SHALL hold its last-known rung —
  read from the audit trail (REQ-F1.4), not in-memory tower state, so a relaunched memoryless tower
  recovers it — for a bounded, overlay-configurable grace window measured from the last transition's
  timestamp, then decay to the `normal` (un-degraded) policy if the signal is still unavailable; the
  reactive backstop (REQ-E1.7) remains the floor throughout. Ladder state (current rung, last
  transition) SHALL be derived from the shared audit trail rather than stored (D-28), so it is
  fleet-coherent and survives a memoryless relaunch; each rung transition SHALL be taken under the
  existing advisory lock (REQ-G1.3) and logged **edge-triggered** (only on an actual rung change,
  never per evaluation).
  *(Cites: D-25, D-28; obs:9af1f82f, obs:5d6d206c.)*
- **REQ-E1.11** When Claude Code's rate-limit wall presents a **credit-continuation prompt**
  (offering to spend credits or extra paid usage to continue past the limit), fleet governance
  SHALL by default **decline and wait** for the window to reset (the REQ-E1.7 reactive-backstop
  behavior) and SHALL NEVER automatically spend credits. Spending credits to continue SHALL require
  explicit operator opt-in through the overlay mechanism (REQ-G1.5); auto-spend SHALL NEVER be the
  shipped default. The response SHALL be a deterministic reaction to the detected prompt (REQ-G1.2),
  audited and subject to the kill-switch (REQ-F1.3, REQ-F1.4). This is a spend-**avoidance** default,
  distinct from a dollar-spend accounting ceiling (which remains Out of scope): it neither meters nor
  caps spend, it only refuses to incur it without opt-in.
  *(Cites: D-27; obs:5d6d206c.)*

## REQ-F — Operator control & observability

- **REQ-F1.1** Fleet health/activity statistics (last-cleanup time, watchdog-trip
  count, throttle-engaged state, and similar counters) SHALL be derived and rendered on demand
  from existing per-worker/per-daemon state, never captured into a new shared-write accumulator
  file.
  *(Cites: D-13.)*
- **REQ-F1.2** A `statusline` value SHALL be added to the existing `notification_channel` overlay
  knob's enum, rendering the REQ-F1.1 stats natively inside the operator's own Claude Code
  terminal via the `statusLine` mechanism, composing with the existing
  `fleet-attention.sh` render/queue functions rather than introducing a new surface.
  *(Cites: D-14.)*
- **REQ-F1.3** An operator-facing kill-switch config knob SHALL pause every autonomous daemon
  action (cleanup, restart, throttle) this spec introduces, without disabling fleet
  operation entirely.
  *(Cites: D-15.)*
- **REQ-F1.4** Every autonomous daemon action this spec introduces (a cleanup, a
  restart, a throttle engagement) SHALL log its trigger and reasoning to an audit trail available
  for human review.
  *(Cites: D-16.)*

## REQ-G — Fleet coordination floor

- **REQ-G1.1** A tower SHALL dispatch, monitor, and reconcile; it SHALL NOT author repo, config,
  or content changes itself except as a narrow, explicitly-flagged exception surfaced as a
  Needs-human-judgment fork — never as the default response to a "quick change" request.
  *(Cites: D-17; the doctrine-gap(tower-role) observation (Sources).)*
- **REQ-G1.2** No daemon, hook, or cron mechanism this spec introduces SHALL invoke an LLM to
  make a routine mechanical decision (a liveness check, a cleanup, a throttle decision).
  Every such mechanism SHALL be deterministic script logic operating on structured signals
  (files, process IDs, git state, pattern-matched known text); LLM invocation stays reserved for
  the tower and worker sessions doing the actual task work.
  *(Cites: D-18.)*
- **REQ-G1.3** Coordination among multiple concurrently-running towers' daemon actions SHALL
  serialize through `orchestration-concurrency`'s existing per-spec advisory lock; this spec SHALL
  NOT introduce a second lock primitive.
  *(Cites: D-20; orchestration-concurrency's advisory lock (Sources).)*
- **REQ-G1.4** Fleet-launched sessions SHALL be structured session-per-tower (or an equivalent
  isolation unit), so fleet activity does not land in a resident tmux operator's own windows or
  session.
  *(Cites: D-21.)*
- **REQ-G1.5** Every configuration knob this spec introduces SHALL resolve through the existing
  four-layer overlay mechanism (`config-get.sh` and the `resolve-*.sh` pattern), never a second
  config-resolution path.
  *(Cites: D-22; customization-overlay's overlay mechanism (Sources).)*

## REQ-H — Restart of a frozen session

- **REQ-H1.1** A session SHALL be restarted automatically only when all of the following hold, each
  read by deterministic script logic: it is covered (REQ-H1.2); it is in the middle of a turn, which
  means that its event stream holds a user, assistant or tool event after both its last turn end and
  its latest start or resume (the place in the stream each launch and resume records, never the
  session's own start event), and no turn result stands; it used no processor time over a first span
  between two checks (REQ-H1.4); the mechanism then sent its reminder, and that reminder is unread
  (REQ-H1.3); it used no processor time over a second span, begun with a reading taken before the
  reminder is sent and ended at the check that decides; its event stream did not change over either
  span; and it waits for nobody (REQ-H1.6). Any processor time, event or receipt after the reminder
  SHALL end the matter for that turn. A second span that is void for a cause outside the session
  (REQ-H1.5: the control showed no time, the checks lay too far apart, the clock stepped, or the
  automatic layer was paused) MAY be begun again under the same unread reminder, provided the
  session's own readings never rose since. For all of this a new turn also begins when a resumed session reads the fixed
  message of REQ-H1.8. Every condition SHALL be read again, under the lock, at the moment of acting.
  Except for such a void second span and for the evidence REQ-H1.11 keeps, a condition that fails or cannot be read SHALL leave the
  session alone and discard the evidence gathered so far. `Frozen` names this finding only; it SHALL
  NOT become a sixth worker state (REQ-A1.2).
  *(Cites: D-34, D-36.)*
- **REQ-H1.2** The restart SHALL cover only a session planwright launched on the stream-json rung,
  on the host that runs the check, as a worker, a reviewer, an ad-hoc session or a plan-step
  session, with a live launch record that names its owner, its process and that process's start, its
  session id, its directory and its launch settings. It SHALL NOT cover the hub, a mission control,
  a tower or orchestrator, a kickoff relay, a session a person started or attends, a session on any
  other rung or host, or a session the core's own supervisor started (core-rewrite REQ-F1.5). A
  session whose kind cannot be read SHALL NOT be covered.
  *(Cites: D-37; core-rewrite REQ-F1.5 (Sources).)*
- **REQ-H1.3** The reminder SHALL be one fixed text, the same for every session, sent by the
  mechanism itself through the rung's `steer` and never composed by a model. It SHALL say that it
  asks for nothing new and that a question still open is to be asked again. It SHALL be sent only
  after the first span of REQ-H1.1, at most once per turn. "Unread" SHALL mean that the session has
  not returned the read receipt for that message's own id. No other message SHALL count as the
  reminder, and an unread message alone SHALL NOT count as evidence. The reminder SHALL be sent only
  when it is sure to fit in the session's input beside everything unread there, and its id SHALL be
  recorded before it is sent. When it does not fit, when its sending fails, or when it is recorded
  but not known to be sent, the session SHALL be left alone and its owner told once for that turn.
  *(Cites: D-36.)*
- **REQ-H1.4** Processor time SHALL be read as the user and system time of the session's process and
  of every process descended from it, each identified by process id and start time. On Linux it
  SHALL be read from `/proc/<pid>/stat` (own and waited-for children's time, in clock ticks); on
  macOS from `ps` (own time, in hundredths of a second). "No processor time" SHALL mean that the
  same set of processes shows exactly the same value for each process at both ends of the span and
  at every check in between; any rise, however small, SHALL void the span. A span SHALL last at
  least 15 minutes and longer than the longest time the installed Claude Code allows one model
  request or one foreground command, and its length SHALL be configurable upward only.
  *(Cites: D-35.)*
- **REQ-H1.5** A span SHALL be void when the zero can have another cause that the mechanism can see:
  the set of processes changed or a value could not be read; the tick process that the session's
  supervisor runs beside it, read over the same span, shows no processor time either (the host
  slept, was paused, or the reading failed); two checks lie further apart than twice the check
  interval then in force, or the clock stepped; the automatic layer was paused in between; or a process of the
  session is stopped, traced, or in an uninterruptible wait. When another stream-json session on the
  host fell silent within the same two spans, none of them SHALL be reminded or restarted, and the
  operator SHALL be told once. Each of them stays excluded until it shows processor time or a person
  clears it, and is not counted against any other session after the operator was told. Another session
  whose processor time cannot be read does not count as silent.
  *(Cites: D-35.)*
- **REQ-H1.6** A session SHALL NOT be reminded or restarted while it waits for an answer or for
  anything else outside itself. These SHALL count as waiting: a request the session raised that has
  no answer, whatever its kind (a permission prompt, a question, a spooled or deferred one, a
  question open in the core's store); an answer the core's store holds for the session and has not
  delivered, or has put in its inbox and does not show as read, whatever the session has shown since;
  an answer that was sent and after which the session has shown no event; a recorded wait (`operator`,
  `ci`, `ready-flip`); a turn that has ended, with or without a question; an open decision-queue
  item about the session; a usage limit or an engaged throttle; a launch, handover or retire in
  progress; a command, foreground or background, or any other process that was not there when the
  session finished starting and still runs, one a check once saw below the session and whose parent
  has since exited included; an open call to a subagent or to a tool server; an
  unread message from a channel whose messages the restart cannot keep; messages held back under
  REQ-H1.7; and a restart that is still open: neither finished nor given up, and the session not left
  as it was (REQ-H1.11). A state that cannot be
  read SHALL count as waiting; a host with no core store has no question or answer there to read.
  *(Cites: D-37, D-38; core-rewrite's operator answers (Sources).)*
- **REQ-H1.7** A restart SHALL keep the conversation, the unsaved files, the branch, the worktree,
  the launch record with its owner, and every instruction the session had not read. Before the stop
  the mechanism SHALL record the session id, the process id and start time of the supervisor, of the
  tick process beside the session and of every process of the session (the tick's short-lived helpers
  are left out), the length and digest of the conversation file, the worktree's head, the entries of its index, and a digest of every changed or untracked file git
  does not ignore; if any of these cannot be recorded the session SHALL NOT be stopped. An
  instruction whose receipt came back but which the conversation file does not hold SHALL be treated
  as unread, and one the file holds as read by the session SHALL NOT be sent again, whatever its
  receipt says; when the file does not show which of the two holds, or when it lacks the launch
  message itself, the session SHALL NOT be stopped and the operator SHALL be told. An instruction and
  every copy of it a restart sent SHALL count as one: the id of a copy SHALL be recorded before the
  copy is sent, and a copy sent to the session now running SHALL NOT be sent again while that session
  runs. A copy that is recorded but not known to be sent SHALL count as sent, and the operator SHALL
  be told of it once; from then on no restart SHALL send it or its original. No notice and no audit
  line under `REQ-H` SHALL hold the text of an instruction: each names it by its id and the place its
  text is kept, and only a command a person runs prints it. Once the
  session has ended, and before the resume, the
  mechanism SHALL read again from the conversation file which instructions are unread, because the
  session can read one up to its end; one the file then leaves open counts as a difference below.
  After the resume, and before any message is sent, it SHALL check that the conversation file
  still begins with the recorded content, and that the head, the index and the files are unchanged. A
  resumed session names its id only once a message has reached it, so the id SHALL be checked on the
  first event after the fixed message of REQ-H1.8. A difference SHALL be reported to the operator by
  name, SHALL NOT be repaired, and SHALL hold back every message to the session until a person
  releases them; the report SHALL name the held messages and the command that sends them.
  *(Cites: D-38.)*
- **REQ-H1.8** The restart SHALL be the stream-json rung's existing `relaunch`; no second way to
  stop and resume a live session SHALL be introduced. It SHALL resume under the permission profile
  (by content, not by name), the permission policy of its session record, the sandbox it ran in or
  the lack of one, opt-ins, model, effort and every other launch argument the session was started
  with, and under its recorded owner; when one of these was not recorded at launch or can no longer
  be given unchanged, it SHALL leave the session running and tell the operator. The same SHALL hold
  for the permission rules, the default mode, the hooks, the sandbox settings, the enabled plugins
  and the tool servers in every other settings file Claude Code reads for that session, the project's
  tool-server file included, for the hooks, with the scripts they run, the
  tool servers, and the tool approvals in skills and commands that every other enabled plugin brings,
  and for the planwright scripts that judge a permission and the hook registry that wires them, each
  compared by a digest. The versions of Claude Code and planwright SHALL be recorded at the launch and at each restart. The resumed session takes its environment from the
  program that resumes it, not from the first launch; the launch SHALL record a digest of the Claude
  configuration folder's path and of the address and provider the model is reached at, never their
  values, and when one of them differs in that program the session SHALL NOT be restarted and the
  operator SHALL be told. From the moment the
  restart takes its lock until the session has read the fixed message below and the last instruction
  is sent, or until it leaves the session alone or is
  given up (REQ-H1.11), a `steer`, launch, `recover` or `relaunch` from anyone else SHALL be refused
  with nothing written, so the sender of a message still holds it. Right before the stop the restart SHALL settle the first receipts of the
  unread instructions and of the reminder, so that none is reported as unread later, a restart that
  fails half-way included. After the checks of REQ-H1.7 it SHALL send one fixed message: the session
  was restarted, no new work is asked, a last action whose outcome is unknown is to be checked before
  it is repeated, and an open question is to be asked again. Once the session has read that message
  and shown the same id, it SHALL send the unread instructions again, whole and in their order, its
  own reminder excepted, each under the override it was first sent with. A restart SHALL NOT answer a
  prompt, grant or widen a permission, drop or alter an instruction, start or assign work, or write
  to the worktree, a branch or the forge.
  *(Cites: D-38, D-18.)*
- **REQ-H1.9** The mechanism SHALL ship logging only. In that mode it SHALL send no reminder and
  stop no session; it SHALL record each reminder and each restart it would have made with the
  evidence, and SHALL follow each to its end: a session that later shows an event or processor time
  without having been restarted makes the record wrong, and one that ends or is stopped first leaves
  it undecided. The period SHALL be kept per host and SHALL close only after at least 7 days in a
  row with no wrong record, at least 10 different sessions in the middle of a turn whose processor
  time was read at both ends of a span's length, whatever the reading showed, and one deliberately
  frozen test session found. The checks SHALL carry a version of their own, raised when a condition
  of REQ-H1.1 to REQ-H1.6 or the way it is read changes, and for no other change to the same files.
  A wrong record or a new version of the checks SHALL start the period again. Time in which the
  setting is off, the automatic layer is paused, or no check runs (two checks further apart than
  twice the check interval then in force) SHALL NOT count toward the 7 days, and does not start the period again. A
  period still open after twice its length SHALL be raised to the operator; for this the days on
  which no check ran count, those with the setting off do not. A record of the period that cannot be read SHALL count as an open period. Only the
  operator SHALL turn the real
  restart on, in the machine-local layer; the setting SHALL be refused from any layer a repository
  can carry, and SHALL count only when the operator set it after the current period closed: one set
  earlier, or before the checks changed, stays logging only until the operator sets it again. When
  the installed Claude Code has another version than when the operator last turned the restart on, it
  SHALL go back to logging only until the operator turns it on again, and the operator SHALL be told
  once for that version; the notice SHALL name the limits of REQ-H1.4 (the longest model request and
  the longest foreground command) as to be checked for it. The closed period stays closed. The operator can turn it off or back to logging at any time, and each such turn SHALL be
  recorded and reported.
  *(Cites: D-39, D-22; core-rewrite's live-switch rules (Sources).)*
- **REQ-H1.10** The mechanism SHALL count, per session, its restarts since the session last finished
  a turn. A finished turn is a turn end the event stream reports without an error; one that follows
  the mechanism's own message with no tool use in between does not count as finished. A restart
  whose resume failed counts. Every restart SHALL be reported to the session's owner; what an owner
  that is no longer live would be told under `REQ-H` SHALL go to the operator. At the second
  restart in a row the mechanism SHALL tell the operator at once, and SHALL NOT remind that session or
  restart it a third time until the session finishes a turn, which withdraws the notice, or a person
  clears the count. A restarted session that has not read the fixed message within one span's length
  of its sending SHALL NOT be restarted; the operator SHALL be told once, naming the instructions still unsent and the
  two commands of REQ-H1.11. A count that cannot be read SHALL be taken as two. The count SHALL be kept
  apart from the crash count of REQ-A1.4, and a worker REQ-A1.4 disabled SHALL NOT be restarted.
  *(Cites: D-40, D-3.)*
- **REQ-H1.11** Reminders and restarts SHALL serialize under the existing lock primitive (REQ-G1.3),
  so a second watcher does nothing. A session found ended at the moment of acting SHALL be left as
  it is, with the receipts the restart had settled for unread instructions taken back. After a pass that died before the
  fixed message was known to be sent, or a stop that failed, the same or the next pass SHALL first continue
  every process the stop left suspended, whether or not another one has ended. When none of the
  processes recorded before the stop (REQ-H1.7) has ended, it SHALL read them again one check later
  and, when all still run, leave the session as it was: take back every receipt it settled and open
  `steer` again. When one has ended at either reading, whatever ended it, the restart is half-way. A
  session left as it was SHALL NOT be restarted in that turn when the stop had begun, and the operator
  SHALL be told once; when the stop had not begun, a later check SHALL judge it again on the evidence
  gathered before, which the open restart does not discard. A restart whose stop ended any process and that then failed, or whose pass died before the fixed message was known to be sent,
  is half-way. It SHALL NOT be retried; the operator SHALL be told once, naming the instructions still
  unsent, one command that finishes the restart from where it stands, and one that gives it up. A
  restart is half-way too when the session has not read the fixed message in time (REQ-H1.10), or
  when an instruction cannot be sent after that message was read, because the session ended, its
  input channel is lost, or the instruction does not fit within one span's length. Once the operator
  was told that a restart is half-way, no pass SHALL send the rest until a person finishes it.
  Finishing, unless it is refused or finds a running session it cannot send to, opens the restart
  again before it acts: later passes send what it has not sent yet, and when the restart is half-way
  once more the operator SHALL be told anew, once. When a finishing fails or is
  cut off, the next pass SHALL continue what it left suspended, and the session is never left as it
  was: the restart is half-way again from that moment, unless the fixed message of the finishing's own
  resume is known to be sent or the finishing only had the rest to send; in these two cases later
  passes send what is left. Every resume sends the fixed message anew, and that message counts as read only when the session
  read it after its latest resume; for the instructions REQ-H1.7 decides. Finishing SHALL work on a session that
  was partly stopped, one that was stopped and not resumed, one that was resumed and has not read the
  fixed message, and one that read it, whether it has ended or still runs, and again when the command
  itself was cut off. It SHALL never end a running session that has read the fixed message, or that
  works. A session works when, since the record taken before the stop (REQ-H1.7) or its latest
  resume, whichever is later, it has shown a
  user, assistant or tool event or its conversation file has gained such an entry; when this cannot be
  read, it counts as working. To one that read the message it SHALL send the rest; when that cannot be
  done, or when the session works without having read the message, it SHALL say why and name giving up. For every other session it SHALL first check that it can be
  resumed as launched (REQ-H1.8); when it cannot, it SHALL end nothing, say what differs and name
  giving up. Otherwise it SHALL end what is left of the session, resume it, make the checks of
  REQ-H1.7 (against the latest record; one is taken anew right before this resume when the session had
  read the fixed message or was seen to work, since its own work is no difference), and send what is still to be sent. A session
  whose messages are held back (REQ-H1.7) waits for their release instead. Finishing and giving up
  SHALL each first continue what a stop left suspended. Giving up SHALL work in every half-way state and while messages are held back. It SHALL end nothing, open
  `steer` again, and hand over the unsent instructions with their text, naming apart those that a
  session still running was sent and has not been seen to read, because it may still read them (a
  receipt the restart settled shows nothing); from then on nothing SHALL send any of them, a later restart
  included, which SHALL name in its report each one it finds still unread.
  Finishing, giving up and releasing SHALL each take the restart's lock, read its state again, and
  act only on the restart the notice names; on one that is finished or given up they SHALL change
  nothing and say so, and so SHALL finishing on one that is not half-way at that moment. Only a person runs them, and the commands that clear a count or an exclusion;
  each SHALL refuse a call from inside a session or from an automatic pass, as far as the call shows
  it. Once the fixed message is sent, a later pass SHALL send the instructions that follow it, each
  once and under the conditions of REQ-H1.8. The pause switch (REQ-F1.3) SHALL be read before the
  reminder and again right before the stop. Whatever that switch or the setting says later, a restart
  past its stop SHALL finish the resume, its checks and its messages, what a stop left suspended SHALL
  be continued, one that ended nothing SHALL be put back, and a half-way one SHALL be told to the operator, because a paused layer must not leave a
  session stopped unseen. An audit line (REQ-F1.4)
  SHALL be written for each reminder, each would-be act, each refusal at the moment of acting, each
  finishing and each giving up by a person, and before and after each restart; a restart whose first
  line cannot be written SHALL NOT begin.
  *(Cites: D-38, D-40, D-15, D-16, D-20.)*

## Changelog

- 2026-07-14 — Initial draft.
- 2026-07-14 — Kickoff walkthrough: reworded REQ-A1.1's "working→idle/done" to "working→idle"
  (expression-only; "done" was shorthand for the existing merged-and-idle cleanup case, REQ-B1.1,
  not a distinct liveness state — confirmed with the human at kickoff). Added REQ-A1.9 (tower
  crash-loop backoff/disable, extending REQ-A1.4's pattern to REQ-A1.5's cron watchdog — a gap
  surfaced during the kickoff requirements walkthrough; `tasks.md` Task 3's Deliverables/Done-when
  updated to match). Added an explicit disk-scan-fallback
  clause to REQ-B1.2 (expression-only; test-spec.md and D-7 already assumed it, the REQ text did
  not state it). Cited D-17 inline from the Goal's tower-non-authoring sentence
  (expression-only), recording D-17 as the altitude D-ID for the doctrine-gap(tower-role)
  seed-claim trigger per `autopilot-reflex.md`. (Meaning-class) Added Task 7 to Task 8's
  `Dependencies:` in `tasks.md`: Task 8's own deliverables render Task 7's throttle-engaged state,
  which its dependency list had omitted — a task-graph gap surfaced during the kickoff task-graph
  walkthrough; `tasks.md`'s intro prose corrected to match (Task 6's no-dependency-on-Task-1
  non-edge stated explicitly; the prior "every other task consumes its shared helpers" claim
  contradicted it). Fixed a second staleness gap in the same area, surfaced by the sign-off lens
  pass: Task 8's own `Done when` in `tasks.md` still omitted Task 3 (source of "watchdog-trip
  count," one of Task 8's own rendered stats) after the Task 7 fix, and `test-spec.md`'s REQ-F1.1
  entry was never updated at all — both now read "Tasks 2, 3, 4, and 7." Namespace-qualified the
  "REQ-H1.3" citation in `design.md`'s D-17 amendment and this bundle's `kickoff-brief.md` to
  `autopilot-reflex REQ-H1.3` (confirmed via `specs/autopilot-reflex/requirements.md`; it
  referenced a foreign spec's requirement, unqualified). Added a
  `## Sources` entry for the `anthropics/claude-code#29787` postmortem REQ-B1.1 already cited
  (pre-existing gap, not introduced this session). Struck "nudge" from every enumeration of daemon
  action types (Goal, D-15, D-16, REQ-F1.1, REQ-F1.3, REQ-F1.4, REQ-G1.2, Task 8's Deliverables,
  test-spec.md's REQ-F1.4 entry) — surfaced by the sign-off lens pass: nudge was never defined by
  any REQ or task, and the one place it was discussed concretely (D-2) explicitly rejected
  automatic nudging. Cleanup, restart, and throttle remain as the three real daemon-action types
  throughout; REQ-A1.3's and D-2's own "SHALL NOT be resolved by an automatic nudge" language
  stays, since it explains a rejected alternative rather than asserting a shipped mechanism.
- 2026-07-15 — Post-PR CI fix: `design.md`'s pre-existing origin-tag legend had a placeholder
  split across two code spans, leaving part of it bare and tripping markdownlint's
  `MD033/no-inline-html` rule (the bare part read as an HTML-like tag). Fixed by widening the code
  span to cover the whole placeholder in one span, matching the safe pattern already used in
  `kickoff-lifecycle/design.md`.
  Pre-existing from the original draft, not introduced by the kickoff walkthrough; caught by CI
  after the PR was opened, not by the sign-off lens pass (which reviews doctrine/content, not
  markdownlint rules).
- 2026-07-17 — Task 7 implementation (expression-only): extended Task 7's `Done when` in
  `tasks.md` with the throttle-audit acceptance criterion ("throttle-engagement events log through
  Task 1's audit-trail helper") and added D-16 · REQ-F1.4 to its `Citations:` — the gap-fill the
  signed-off kickoff risk row 30 explicitly directs the implementation to make ("an accepted risk
  with no acceptance criterion can silently ship unmitigated"), consistent with Tasks 2–4's
  existing audit-trail Done-when pattern; no accepted decision contradicted, no REQ meaning
  altered.

- 2026-07-15 — Migrated to format-version 2 (invariant-tasks D-10, REQ-D1.3;
  one-shot `scripts/migrate-format-version.sh` run): placement sections
  collapsed into a single `## Tasks` section, state annotation bullets
  stripped, stored header restricted to the human-gated set, the
  `**Execution:**` pointer line added, `Format-version:` bumped to 2 on
  all four files. Task definition lines are preserved byte-for-byte (the
  canonical `tasks.md` extraction digest is unchanged), so the required
  re-anchor rides as expression-only: the kickoff brief's self-re-anchor
  entry cites this entry.

- 2026-07-17 — Task 3 execution (expression-only, riding the Task 3 PR):
  extended `tasks.md` Task 3's `Done when` with the overlapping-invocation
  guard criterion (relaunch serializes on the existing per-spec advisory
  lock D-20 and re-verifies positive evidence of death under it before
  acting). This is the gap-fill the kickoff risk register's row 1 sign-off
  note explicitly directed ("Task 3's implementation should extend its own
  Done-when to cover it") — an accepted-risk mitigation already decided at
  sign-off, given an acceptance criterion so it cannot silently ship
  unmitigated; no requirement, design decision, or test semantics changed.

- 2026-07-17 — Delta re-walkthrough reconciling re-anchor (expression-only):
  reconciled the kickoff brief's content anchor after Tasks 3 and 7's parallel
  task-PR merges (#217 and #213) left the amendment log's file-last anchor entry
  (Task 7's) computed on a branch that predated Task 3's merged changes, staling
  the freshness gate against combined main. No new content change: the
  underlying edits (Task 3's `Done when` overlapping-invocation guard and the
  D-4/REQ-G1.2-aligning scheduling reword from "Claude Code scheduled-agent
  primitive" to a deterministic operator-scheduled cron/launchd script) already
  merged and are recorded above. This entry re-anchors the brief to current main
  so dispatch of the next ready task (Task 8) is unblocked; no accepted decision
  contradicted, no REQ meaning altered.

- 2026-07-20 — Resource-governance extension (`/spec-draft` extend mode, delta at Status Draft;
  reopen cycle REQ-A3.1 flips stored Ready → Draft on all four headers). Two coupled dimensions
  added to `REQ-E`: (1) a proactive, shared-aware usage gate — REQ-E1.5 (parse `/usage`), REQ-E1.6
  (configurable budget-threshold dispatch gate), superseding REQ-E1.3 with REQ-E1.7 (reactive
  throttle retained as the hard backstop, premise dropped); (2) configurable budget-aware model
  allocation — REQ-E1.8 (overlay-configurable, default-preserving selection policy), REQ-E1.9
  (per-model budget caps/shares), REQ-E1.10 (capability-not-safety degrade ladder). Design adds
  D-23 (proactive `/usage` read, superseding D-12), D-24 (configurable budget-aware allocation,
  extending D-11), D-25 (degrade-capability-not-safety ladder), and D-26 (the altitude record:
  this extension lands as configurable mechanism, not new doctrine, cited from the Goal). Tasks 9
  and 10 appended; test-spec pins REQ-E1.5–E1.10; the `ccusage` Deferred entry updated to note the
  proactive gate now covers its "reactive fires too late" gate. The proactive gate is framed as a
  throttle-family daemon action (a proactive dispatch pause) and each degrade step as an audited,
  kill-switchable daemon action, so REQ-F1.3/REQ-F1.4's universal "every daemon action this spec
  introduces" coverage extends to both without minting a fourth daemon-action *type* — the
  "cleanup, restart, throttle" set established on 2026-07-15 stands. Seeds: obs:5d6d206c
  (proactive-shared-usage-governance) and obs:9af1f82f (configurable-model-allocation).

- 2026-07-20 — Extension-delta kickoff walkthrough (reopened-bundle delta; edits landed in place at
  Status Draft, then Draft→Ready at sign-off). Resolved four design forks surfaced by the sign-off
  lens pass and added two behaviors the operator raised. **Windows (Fork 1):** REQ-E1.5 now parses
  **both** `/usage` windows (session ~5h + weekly), each by label, as a point-in-time read that never
  models reset timing; REQ-E1.6 gates per-window with a consequence-aware default (weekly the more
  sensitive metric), the more-restrictive window governing. **Unified ladder (Fork 2):** REQ-E1.6/
  REQ-E1.10 recast dispatch-gating and allocation-degrade as one monotone restriction ladder
  (`normal`→`downshift`→`reduce-concurrency`→`defer-heavy`→`defer-all`); "pause" is the `defer-heavy`
  rung, session capped at `defer-heavy`, only weekly reaching `defer-all`; the pinned hardest unit is
  exempt from `downshift`/`defer-heavy` but not `defer-all`; a wrong/unavailable read can at worst
  mis-throttle, never halt (reactive backstop owns full-stop). **Unavailable-signal + caps (Fork
  3):** REQ-E1.10 holds the last-known rung within a grace window then decays to `normal`; REQ-E1.5
  raises a required sustained-loss operator surface; REQ-E1.9 reframed — caps are per-tier
  global-usage thresholds, not per-model accounting (the reservation is the E1.10 exemption).
  **Ladder state (Fork 4):** new D-28 — rung state is derived from the shared audit trail (not stored
  / in-memory), fleet-coherent, transitions under the advisory lock (REQ-G1.3) and edge-triggered,
  surviving the memoryless relaunch. **New behavior:** REQ-E1.11 + D-27 + Task 11 — credit-continuation
  at the wall defaults to decline-and-wait, never auto-spend, credit-spend behind explicit opt-in
  (spend-avoidance, distinct from the parked dollar-ceiling). Batch tightenings (lens clusters 5–10):
  cache `SHALL` + safe default + off-hot-path + cadence<TTL + per-tower; strip control bytes / scrub
  the intermediate capture artifact / hygiene extended to operator surfaces; kill-switch floor wording
  and coverage (F1.3 test + Task 10 cite) extended to Tasks 9–11; `[manual]` `/usage` drift check;
  "per wave" removed; D-26 foreign refs qualified.

- 2026-12-25 — Frozen-session restart extension (meaning-class delta, drafted for the operator's
  signature; the walk and its sign-off are the kickoff brief's to record). REQ-A1.3 superseded by
  REQ-A1.10 (a `flailing` worker still only escalates; the frozen session is named apart); REQ-A1.7
  superseded by REQ-A1.11 (one exception to positive evidence of death, on REQ-H1.1's evidence). New
  group `REQ-H`, REQ-H1.1 to REQ-H1.11: the evidence, the covered sessions, the reminder, the
  processor-time reading, the waits, what is kept, the one restart path, the log-only period, the
  give-up, and races, pause and audit. Goal paragraph, one In-scope and one Out-of-scope bullet, and
  six Sources added, the operator's four answers of 2026-12-25 among them. Design adds D-34 to D-41;
  Tasks 16 to 20 appended; test-spec pins REQ-A1.10, REQ-A1.11 and `REQ-H`. The reminder is the first step of the restart action, so the daemon action
  types stay cleanup, restart and throttle. REQ-E1.12 to REQ-E1.15, D-29 to D-33 and Tasks 12 to 15
  are left free for the usage-signal amendment on this bundle's other open branch.

## Sources

- **The `fleet-autonomy` drafting session** (2026-07-14) — the full elicitation: the original
  free-form idea, the fold-detection pass against `orchestration-fleet`/`orchestration-concurrency`
  (both Done), the multi-agent prior-art research (process supervision, the Claude-Code-fleet-
  tooling ecosystem, LLM cost governance), and the live spikes/verifications against Claude Code's
  own documentation (`--resume`/`--continue`, the `SessionStart` hook `source` field, the full
  hook-event list, `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION`, the `statusLine` feature, and the
  `auto` permission mode).
- **The ghost-text-disambiguation observation** — `specs/_observations/opportunities.md`, the
  2026-07-09 entry "fleet-relay gap (ghost text)" (consumed): an orchestrator reading a worker
  window cannot distinguish real typed input from Claude Code ghost suggestions without a positive
  disambiguation protocol. Superseded in this bundle's design by prevention-at-dispatch
  (REQ-D1.1) rather than the entry's own proposed detection protocol.
- **The context-budget premise-challenge observation** — `specs/_observations/opportunities.md`,
  the 2026-07-09 entry "context-budget premise challenge" (consumed): a peer window running
  `/context` and capture-paning the output offers direct measurement, capability-gated, with the
  step-count proxy retained as the portable fallback.
- **The doctrine-gap(tower-role) observation** — `specs/_observations/opportunities.md`, the
  2026-07-10 entry (consumed): the orchestrate/fleet doctrine never states that a tower does not
  author repo/config/content changes itself, surfaced when a tower directly reversed a
  rationale-documented decision instead of routing it as a fork.
- **orchestration-fleet** (Done) — the backend capability contract, the context-budget monitor
  and auto-heal handover, the attention/notification capability, meta-orchestration, and the
  inter-orchestrator relay protocol, consumed as authoritative and extended, not redefined.
- **orchestration-concurrency** (Done) — the derived-projection state model and the per-spec
  advisory lock, consumed as authoritative.
- **customization-overlay** (Done) — the four-layer overlay mechanism every knob in this bundle
  resolves through.
- **The `review-gauntlet` pending seed** — `specs/_pending/review-gauntlet.md`, written during
  this drafting session (2026-07-14): the post-PR review-gauntlet chaining and task-PR-ready-
  marking concerns scoped out of this bundle as a different decision domain.
- **The `anthropics/claude-code#29787` self-termination postmortem** — a real, documented incident
  where LLM-driven cleanup reasoning non-deterministically issued `tmux kill-session` against its
  own hosting pane, destroying the entire session. Consumed as the motivating precedent for
  REQ-B1.1's self-targeting guard and D-6's deterministic-script-only cleanup decision.
- **The proactive-shared-usage-governance observation** — `obs:5d6d206c`
  (`2026-07-20-proactive-shared-usage-governance-5d6d206c`): planwright's usage governance is
  reactive only; `fleet-throttle.sh` (D-12) waits until a session hits the rate limit before
  pausing, on a "no machine-readable usage query" premise that is now stale because `/usage` is
  capturable and parseable. Because `/usage` is account-global the read is inherently shared-aware.
  Frames REQ-E1.5–E1.7 and D-23. Recorded on the chore branch of PR #275 (not yet merged to
  `main`); the fragment's archive-move consumption is therefore deferred until #275 lands, at which
  point it should be consumed to this spec via `scripts/obs-consume.sh --uid 5d6d206c --spec
  fleet-autonomy` (the `obs:` citation is stable across the move).
- **The configurable-model-allocation observation** — `obs:9af1f82f`
  (`2026-07-20-configurable-model-allocation-9af1f82f`): `fleet-resource-select.sh` resolves a
  unit's model/effort but the policy is not operator-configurable for smart, budget-aware
  allocation; the operator wants per-task model by complexity, per-model budget caps/shares, and a
  degrade-to-cheaper ladder driven by the proactive usage gate, all configurable through the config
  layers, degrading capability never safety. Frames REQ-E1.8–E1.10 and D-24/D-25. Also recorded on
  PR #275 (not yet merged); consumption deferred identically, via `scripts/obs-consume.sh --uid
  9af1f82f --spec fleet-autonomy` once #275 lands.
- **The operator's frozen-session choice** (2026-12-24): "Yes, with limits (Recommended)", chosen
  among options, with the limits quoted in the Goal. Frames `REQ-H` and D-34 to D-41.
- **The operator's four answers** (2026-12-25), chosen from the page that describes this extension,
  each as the page proposed it. With a new Claude Code version the restart goes back to only writing
  down until they turn it on again (D-39, REQ-H1.9). Time in which the setting is off, planwright is
  paused or nothing watches does not count toward the seven days (D-39, REQ-H1.9). Sessions in the
  sandbox cannot be found frozen, accepted for now (D-35). With another settings folder or model
  address there is no restart and they are told (D-38, REQ-H1.8). These settle the four choices and
  are not the sign-off.
- **The processor-time measurement** (2026-12-25, macOS): 19 live background sessions read once a
  minute for five minutes. Every one used processor time in every minute, the ones waiting for a
  model answer and the ones idle for many hours included; the least was about 0.04 seconds a minute.
  Not yet measured on Linux. Grounds D-35.
- **core-rewrite's live-switch rules** (core-rewrite REQ-H1.12 to REQ-H1.15,
  `docs/core-rewrite/live-switch.md`): a new check first records beside real use, a changed check
  starts its window again, and a window that never closes is raised. Followed where they fit (D-39).
- **core-rewrite's operator answers** (`docs/core-rewrite/shadow-hook.md`, The operator's answers): the
  core's store keeps the questions put to the operator and their answers, and delivers an answer once,
  to the session that asked. Its switch is off as merged. Consumed by REQ-H1.6.
- **core-rewrite REQ-F1.5**: the core stops or cleans up a session's processes only on positive
  evidence that its work is dead. Consumed as authoritative for sessions the core's supervisor
  starts, which `REQ-H` therefore leaves out.
