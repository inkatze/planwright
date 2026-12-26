# Core rewrite — Design

**Status:** Ready
**Last reviewed:** 2026-12-25
**Format-version:** 2
**Execution:** derived — see the status render

Origin-tag legend: `N` = new to this bundle; `C, <namespace> <id>` = carried
from another bundle's decision, the foreign id namespace-qualified; `O` = an
operator decision still open at drafting (none remain: each was settled by
the operator during drafting).

## Decision log

### D-1: Altitude — a framework-core capability under one doctrine line (N)

**Decision:** The deliverable sits at two altitudes. The doctrine line, stated
in REQ-A and shipped as its own rule doc: every rule the pipeline depends on
has a code home that refuses its violation, and a rule an agent must remember
is a defect to close. The capability beneath it: a deterministic core
(program, store, state machine, decision engine, typed verbs, supervisor)
that every adopter gets in planwright's shipped defaults. Planwright's own
values (its allow-list contents, thresholds, model tiers) stay config. The
pinned seed claims (the operator's "make things work mechanically", the hub's
draft brief's "nothing relies on agents remembering instructions") are why REQ-A comes first
and every later group cites a code home.

**Alternatives considered:**
- Mechanism only, one fix per failure. Rejected because: that is the pattern
  that produced the enumerate-the-spellings guards and the record truth checks
  of checks; each fix closes one case and the class stays open.
- Doctrine only (sharper instructions). Rejected because: the recorded
  failures are agents not following instructions they already have.
- A machine-local fix for this host. Rejected because: planwright program rule r-46 requires
  every operating gap to be fixed in planwright's shipped defaults.

**Chosen because:** the failure is a design assumption (sessions can hold the
line if given enough prose), so the fix must change where the line is held
and say so as doctrine, or the next feature will re-derive the assumption.

### D-2: One prebuilt Go executable with SQLite embedded (N)

**Decision:** The core is one `planwright` executable written in Go, prebuilt
per platform and delivered the way universal-binary's Task 10 designed
(release assets, checksum and provenance, first-use fetch, fail closed). It
embeds SQLite (a pure-Go or statically linked build; FTS5 availability is
confirmed in Task 1) and a shell parser (mvdan/sh). Every shell entry point a
skill calls becomes a shim that execs it. The operator chose Go at drafting
(hub picklist, 2026-11-28: "Yes, Go (Recommended)").

**Alternatives considered:**
- Rust. Rejected because: faster in the hook bake-off, but more source to
  write, a musl and LGPL caveat, a macOS
  cross-compile risk, and no shell parser of mvdan/sh's maturity.
- Stay in shell and harden it. Rejected because: the parser, the single-writer
  store and the process ownership this spec needs cannot be built reliably in
  portable shell (the lock races and tokenizer bypasses in the consumed
  observations are that evidence), and every call forks.
- The Agent SDK as the runtime. Rejected because: it adds a Node or Python
  runtime per host, its docs steer SDK use to API keys, and planwright already
  speaks the control protocol the SDK wraps (the research report).
- A database or queue server (Redis, Postgres, NATS). Rejected because: each
  is a daemon to install and keep up per host, collides with development
  stacks of the same names, and does nothing an embedded store plus one
  optional daemon does not at this scale.

**Chosen because:** universal-binary's bake-off (its unsigned verdict draft)
already measured Go as the
recommended substrate for two tiers, mvdan/sh settles the parser tier, and an
embedded store gives a coworker with no services and a host with the service
the same file and the same semantics.

### D-3: Direct and service modes share the code and the store (N)

**Decision:** Direct mode opens the store per call and needs nothing running;
service mode adds one per-user daemon (systemd user unit on Linux, launchd
agent on macOS) that owns writes, pushes deliveries, runs timers and owns
worker processes. A host enables service mode only by a recorded operator yes
(`planwright host enable service`, a capability row with the words and time).
Decisions are the same in both; only latency and liveness differ.

**Alternatives considered:**
- Service always on. Rejected because: managed laptops may forbid a user
  agent, and planwright must work for a coworker with the plugin only.
- Direct only. Rejected because: a prompt reaching its owner within seconds
  while no session is turning, escalation timers and restart on upgrade cannot
  be promised by processes a model turn starts.

**Chosen because:** one rule (same verbs, same tables, same decisions) keeps
adopters on one code path while letting a host that can run a daemon gain
liveness.

### D-4: One decision engine, tiered, with the floor held twice (C, control-plane D-4, D-5)

**Decision:** The engine is a pure function from (session row, tool call) to
allow, deny with a reason, or ask a named owner, called from the PreToolUse
hook in every session type. Tiers apply in order: floor (every act the
human-gates list names, and self-permission edits, never allowed on policy
alone: one proceeds only on an operator approval record under D-8, performed
by the core's typed verb outside the session, and only where human-gates lets
the operator's yes authorize it), typed verbs, sandboxed local work, the
parser tier, ask. The floor acts are also deny and ask rules in every shipped
settings profile, which Claude Code applies before any hook decision, so no
engine defect loosens them. Unknown, unreadable or ambiguous input asks or
denies, never allows. Every decision is logged with an input digest, which is
the after-the-fact audit hub follow-up f-43 asks for.

**Alternatives considered:**
- A guard per session tier (worker, tower, mission control), as today.
  Rejected because: three tokenizers and three policies drift; the consumed
  observations record the same fix applied twice and missed once.
- Floor held by the hook alone. Rejected because: a hook can fail open on a
  timeout or a missing root; settings rules cannot.

**Chosen because:** one function is testable from fixtures alone, and holding
the floor in settings as well makes the gates independent of the engine's
correctness.

**Superseded-by: D-24** (2026-12-01) — scoped to what the floor holds: four
kinds of act, not every act the human-gates list names.

### D-5: The OS sandbox is the boundary; the parser is the fallback tier (N)

**Decision:** Workers and mission controls run under Claude Code's sandbox
where the host has it: writes to the worktree, scratch and shared git
directory (hooks and config denied), every forge credential source masked,
unsandboxed retry off, and `failIfUnavailable` on for a host whose capability
row says it is sandbox-capable; a host without a sandbox runs the parser tier
and logs that it does (D-22). Mission control gets no repository write.
Where no sandbox runs, the parser tier builds a syntax tree with mvdan/sh and
allows only commands whose every judged word is literal after quote removal,
matched against the allow-list; anything dynamic is unknown and asks.

**Alternatives considered:**
- A better tokenizer alone. Rejected because: no static parser resolves
  expansions, `eval`, aliases or a script edited after the check; Claude
  Code's own docs call Bash rules "not a security boundary".
- Deny-lists of dangerous spellings. Rejected because: the record is about
  twenty bypasses across one guard's review rounds and two more on 2026-11-27;
  a deny-list over text does not converge.

**Chosen because:** the OS enforces writes, reads and credentials whatever the
command text says, which turns most of today's prompts into allowed local
work, and the parser tier fails closed for hosts that lack it.

### D-6: Outward acts only through typed verbs; push judges the resolved refs (N)

**Decision:** Push, pull-request writes, ready flip, merge admission, thread
replies, messages, planwright's own records and the kickoff's publish of a
signed spec or amendment branch (bound as REQ-D1.15 states) are typed verbs of the core
(CLI first, an MCP face optional), running outside the sandbox, holding the
credential, and validating arguments against the session's row (its unit
branch, its pull request, its program). The push verb runs git itself and
judges the destination refs a pre-push check receives, so no spelling of the
command line changes what is judged. Free shell text never reaches an outward
act: the sandbox holds no forge credential, and on a host with no sandbox the
parser tier refuses an outward act in shell text rather than parsing it.

**Alternatives considered:**
- Keep pushes in shell and harden the matcher. Rejected because: that is the
  approach the 2026-11-27 bypasses defeated.
- A git wrapper on PATH. Rejected because: it is bypassed by an absolute path
  to git; the credential custody is what makes the verb unavoidable.

**Chosen because:** validating arguments of a fixed verb is decidable, and
judging the resolved refs closes the whole spelling class hub follow-up f-54
names.

**Superseded-by: D-28** (2026-12-01) — scoped to the verb list: a
pull-request review is its own verb.

**Superseded-by: D-45** (2026-12-04) — scoped to spec-branch pushes: a
spec branch on the forge is also brought up to date with main.

### D-7: The engine answers prompts itself, every answer logged (N)

**Decision:** The engine answers a worker's permission prompt for every call
it can decide (allow for the routine classes in policy data, deny for the
floor), logging each answer; only an ask reaches a model or the operator.
This supersedes execution-backends D-5 (a permission prompt is never
auto-answered) and worker-permission-ergonomics REQ-F1.2 (the guard as the only
self-approval mechanism): the engine is the one approval engine, and the
guard it replaces goes away. The operator agreed at drafting (hub picklist,
2026-11-28: "Yes (Recommended)").

**Alternatives considered:**
- Keep the guard-or-model rule and only widen the allow-list. Rejected
  because: the 2026-11-07 replay showed the guard approving almost nothing it
  queued, and every remaining prompt costs a model turn at large context.
- A replay-on-failure answerer only (the pending note's narrowest form).
  Rejected because: it covers hooks that failed, not the measured cause.

**Chosen because:** about 12,500 prompts a week on this host, roughly 830
hours of worker waiting (the research report, seven days to 2026-11-25), are mostly routine shapes code can decide in
milliseconds (the research report), and the floor stays outside the engine's
reach by D-4.

### D-8: Approvals are records; the core performs the approved act (N)

**Decision:** An operator approval is a record the core writes itself from
the operator's own answer, as the harness delivers it at the surface the
operator answers on (a selector answer or a typed reply, read by the core's
hook), never from an argument a model supplies: the operator's quoted words,
the time, the exact text's hash, the act, its target and the commit it
applies to. No model session can write one. A relayed go is the record, not
prose; the core performs the act through its typed verb when a record matches
the act, target and commit and the act's own preconditions hold, and only
where human-gates lets the operator's yes authorize that act. No model carries
authority across a hop, so the classifier is never asked to trust a relay.
Records are single-use unless they carry an explicit scope field with an
expiry; the core never infers a standing scope from the words. The operator
chose this capture at kickoff (hub picklist, 2026-11-28: "The core captures
it (Recommended)").
*(Amended at kickoff 2026-11-28: capture by the core, bound to commit, typed
scope with expiry.)*

**Alternatives considered:**
- Better relay wording. Rejected because: the classifier refuses a relayed go
  by design (it cannot verify provenance); wording cannot fix provenance.
- Signed tokens from the operator's device. Rejected for now because: no
  operator device path exists; the record binds to the operator-facing
  session, and a stronger binding can supersede this later.

**Chosen because:** it removes the refusal class (relayed sign-offs, merge-main
goes, held pushes that stay denied) by taking authority out of model hands.

### D-9: Prompts table, owner inbox, redelivery and escalation (N)

**Decision:** A prompt that needs an answer is stored whole with its owner.
The owner's inbox carries delivered, read and answered states; delivery
repeats until acknowledged; every prompt has an escalation timer ending in an
operator push; a program sees only its own sessions' prompts. In service mode
the daemon pushes within seconds; in direct mode the states hold and the
runner polls.

**Alternatives considered:**
- Today's keeper, runner and steer chain. Rejected because: it has no bound,
  marks events submitted when written, and delivered prompts two to eighteen
  hours late on 2026-11-25.
- A display view with a size cap. Rejected because: the cap and a text filter
  hid long prompts from sweeps.

**Chosen because:** explicit states and timers make lateness visible and
bounded.

### D-10: The core stamps every record from its own clock and git (N)

**Decision:** Step begin and end are verbs; the core reads its clock and the
git head at each and writes the record itself. No record verb accepts a time
or head argument. A prompt- or skill-kind step is recordable only after the
core delivered its prompt and only with times after it. The store and record
files are write-denied to agents (sandbox and file-tool deny), and authority
comes from the session row, so a copied or renamed recorder gains none.

**Alternatives considered:**
- Keep agent-supplied stamps with stronger truth checks. Rejected because:
  checks of agent stamps became checks of the checks, and mission control's
  vetting still caught what they missed.

**Chosen because:** a time the agent never supplies cannot be invented.

### D-11: One state machine for units, points and steps; readiness computed (N)

**Decision:** Units (spec task, flight, mission-control launch), their points
and steps are states of one machine with explicit transitions; verbs refuse
undefined ones. Completion of a point requires a record for every resolved
step; convergence completion also requires the last pass to have applied
nothing. Readiness and the step audit are computed from the store plus the
forge's current state, identically for every unit kind. A session's config is
resolved from its own row.

**Alternatives considered:**
- Keep per-script checks (step-run audit, ready-flip helper, readiness duty).
  Rejected because: they diverge by unit kind (the ready-flip helper serves
  only spec tasks) and read inherited environment.

**Chosen because:** one machine and one readiness computation make "the
cadence ran" a fact the store holds rather than a claim a session makes.

### D-12: Handovers generated from the store and diffed (C, control-plane D-26)

**Decision:** A handover brief is generated from the store (open units, open
requests, commitments, duties, the predecessor's unread inbox) and diffed
against the previous brief; take is refused while a request or commitment is
unacknowledged. A worker that expects to wait past the prompt-cache lifetime
ends and is relaunched from a generated brief when the wait ends. A
supervisor's handover threshold comes from the measured cost-per-turn curve.

**Alternatives considered:**
- Prose briefs written by the outgoing session. Rejected because: items fall
  out (messages sent just before a handover were lost) and writing one costs a
  large-context turn.

**Chosen because:** a generated brief is cheap enough to hand over earlier,
which cuts the cost of every later turn, and complete by construction.

**Superseded-by: D-37** (2026-12-03) — scoped to the brief's sources: the
store alone, the rules in force included, and no brief text from a session.

### D-13: The supervisor lives in the core and owns its processes (N)

**Decision:** The core's supervisor spawns the installed `claude` with the
stream-json flags used today, owns the child's pipes with a single writer,
and places each worker in a process group (a cgroup scope on Linux under the
service). Each session has one row; register, recover, relaunch and retire are
single transactions. Liveness is the recorded process, never a scan. After an
update the service re-execs onto the installed version and new sessions start
with the installed root.

**Alternatives considered:**
- The shell FIFO supervisor, hardened. Rejected because: its pipe race is
  documented as unclosable in POSIX sh, frames over the pipe limit are not
  atomic, and nothing owns the process tree.
- Build on Claude Code's own background-agent supervisor. Rejected for now
  because: it is a research preview built for a person watching.

**Chosen because:** process ownership and atomic rows remove the orphan,
lost-owner and stale-root classes together.

### D-14: Replay, then shadow, then live, with a must-never-allow set (C, control-plane D-6, D-7, D-14)

**Decision:** The first slice replays the recorded prompt envelopes offline
through the engine and reports the share settled per tier and every
disagreement, failing hard if a must-never-allow fixture is allowed. Every
live slice runs first in shadow beside the shell path it replaces. Policy and
guard tasks land failing fixtures first, with a positive control. A kill
switch, thrown only on an operator approval record, returns every session to
the retained pre-shim shell path without loosening the floor.
Shell entry points stay as shims until a human-directed removal. Each slice
reports against one baseline taken before the first.

**Alternatives considered:**
- Big-bang cutover over the weekend. Rejected because: the guards are
  security-critical and a regression reaches main or loses work.

**Chosen because:** it proves the headline saving before any live session
changes and keeps every step one switch from undone.

**Superseded-by: D-25** (2026-12-01) — scoped to when a slice merges and how
it goes live: code merges with its live switch off, and a go-live task per
slice holds the window, the report and the real runs.

### D-15: The store is rebuildable state plus exported work products (N)

**Decision:** Operational state (sessions, leases, prompts, events, step
records) lives in the store and is rebuildable from git, the forge and the
logs where storage-classes requires it. Work products (rules, follow-ups,
decisions, the request ledger) are exported to their text forms on change.
Step records keep their worktree-cache export so pull-request bodies still
render them.

**Alternatives considered:**
- Everything in the database. Rejected because: it traps operator-owned text
  and breaks storage-classes' rebuild rule.

**Chosen because:** it keeps the doctrine's rebuild guarantee while giving the
core one transactional home.

### D-16: What this spec supersedes, extends and amends (N)

**Decision:** control-plane is superseded whole (its Task 1 baseline stands;
its REQ-A1.3, REQ-A1.4, REQ-D, REQ-I and REQ-J are carried here; every other
requirement and slice stub of it is named carried, dropped or deferred in its
supersession amendment). universal-binary keeps its landed Tasks 1 to 8 and
is amended to retire its unbuilt verdict and migration tasks, its bake-off
data and REQ-B1.1 standing as evidence and constraint here and its Task 10
delivery design carried into Task 3. worker-permission-ergonomics' guard
mechanism is replaced and its outcomes kept; its REQ-F1.2 and
execution-backends D-5 are superseded by new records. Each change is its own
amendment, walked with the operator at its own kickoff (Task 2; the operator
chose this at kickoff, hub picklist 2026-11-28: "Amendment walks
(Recommended)"). Specs this one sits beside and consumes: human-gates (the gate list),
guard-coverage (the fixture corpus), harness-rebaseline (its permission trial
is answered by this spec's replay and shadow data), review-effectiveness,
model-allocation, fleet-autonomy, quota-handling, mission-control. The
operator agreed at drafting (hub picklist, 2026-11-28: "Yes, supersede both
(Recommended)").

**Alternatives considered:**
- Fold into control-plane. Rejected because: control-plane's design assumes
  shell stores and scripts; folding the substrate, guard model and cost scope
  into it would push it past one feature a reader holds in their head.
- Sit beside control-plane and universal-binary. Rejected because: two live
  specs would own the approval engine and the substrate verdict.

**Chosen because:** one design owns the core, and nothing landed is lost.

### D-17: Cost measures are core capabilities with measured defaults (N)

**Decision:** Each cost measure is a capability in the core with a config
knob: the per-run hosted-review rule (once on the final head), the usage
ladder failing closed, model and effort tiers per launch kind and step, the
handover threshold, the idle-wait end. A shipped default changes only with
the measurement that justifies it, cited in the change (for example the
pending Sonnet-review and 200k-handover notes' figures).

**Alternatives considered:**
- Bake planwright's current values in. Rejected because: customization-boundary
  keeps values in overlays unless evidence shows they generalize.
- Leave them as rules for sessions. Rejected because: REQ-A1.1.

**Chosen because:** the mechanism generalizes to every adopter; the values
follow evidence.

### D-18: Review loops size to the diff and stop mechanically (N)

**Decision:** A review pass's lens set is chosen from the diff it reviews;
after the first pass only what the previous pass changed is re-reviewed. The
loop stops on the first pass that applies nothing, and a round cap and
wall-clock budget end it with a recorded outcome. The convergence completion
verb refuses while the last pass applied a change (D-11), so convergence is a
fact, not a claim.

**Alternatives considered:**
- A lower severity floor only. Rejected because: it shortens passes but still
  re-fans every lens over the whole branch each pass.

**Chosen because:** polish was the slowest cadence step (median 25 minutes
over 28 runs on 2026-11-24, 1h10m over 25 runs on 2026-11-26; hub
follow-ups f-44 and f-55), and the
measured causes are full re-fans, passes past the cap and approval waits.

### D-19: CI judges what a pull request touches (N)

**Decision:** The per-file test-time budget fails a pull request only for a
file it touches; an untouched file over budget is retried once, then reported.

**Alternatives considered:**
- Raise the budget. Rejected because: it hides real regressions in touched
  files.

**Chosen because:** runner variance failed a pull request on a file it did not
touch (hub follow-up f-53), costing a CI round for nothing.

### D-20: Pin against bare mode and self-check the hook (N)

**Decision:** Every launch refuses bare mode explicitly, and the core checks on
a session's first tool call that its PreToolUse hook ran, refusing to continue
when it did not.

**Alternatives considered:**
- Wait for the default to change. Rejected because: in bare mode no plugin
  hook runs, so every guard would vanish silently.

**Chosen because:** Claude Code's docs say bare mode will become the default
for `-p`; this lands before anything else depends on hooks.

### D-21: Scope boundary — what waits for its own spec (N)

**Decision:** The shared knowledge base and search receipt (f-50), the
mission-control mod redesign (f-41 item 1) and cross-host transport beyond the
SSH rung are deferred with gates in `tasks.md`; this spec leaves the store
ready to hold them.

**Alternatives considered:**
- Include them. Rejected because: each is a separate concern with its own
  seed, and the core must land first.

**Chosen because:** keeps the bundle to one feature a reader holds in their
head.

**Superseded-by: D-31** (2026-12-01) — scoped to the panel's status lines,
which the core writes from the store; the mod's redesign stays deferred.

### D-22: Host setup stays the operator's; the design needs none of it to work (N)

**Decision:** The sandbox packages on a Linux host (bubblewrap, socat, an
AppArmor profile where needed) and a service unit are operator-approved
dotfiles changes routed by mission control, never tasks here. The design works
without them: no sandbox means the parser tier; no service means direct mode;
a managed laptop that forbids a user agent, a local socket or a local MCP
server keeps direct mode with CLI verbs. For planwright's own Linux host the
operator agreed at drafting to turn the sandbox on, its missing package added
through a dotfiles change (hub, 2026-11-28: "a").

**Alternatives considered:**
- Make the sandbox mandatory. Rejected because: it would exclude hosts that
  cannot install it.

**Chosen because:** a host adds capabilities; it never changes behaviour.

### D-23: Store and executable upkeep with safe defaults (N)

**Decision:** The store and the executable follow one set of upkeep rules,
each value a config setting with a safe default:

- **Schema.** The store carries a schema version. Migrations run forward
  only, each in one transaction, after a snapshot copy of the store. An
  executable older than the store's schema refuses to write it, naming both
  versions.
- **Backups and retention.** A snapshot is taken before every migration and
  on a configured interval, keeping a configured count. The decision log,
  prompts and events carry configured age and size limits, and each pruning
  is itself recorded. Work products export per D-15.
- **Versions.** The executable's version follows the plugin's. Every shim
  checks the executable's version against the installed plugin manifest and
  fails closed with a message on a mismatch.
- **Writers.** In direct mode every write takes the store's write lock up
  front with a configured busy timeout; a timed-out write makes a record verb
  refuse and a decision ask, never allow (REQ-A1.3).
- **Caller identity.** The core derives a caller's session row from the
  identity the harness supplies (the hook input's session id, or the
  supervisor's spawn record), never from an id the caller passes. The service
  mode's local socket is usable by its own user only.
- **Secrets.** Credentials are redacted from prompts, the decision log and
  replay input before they are stored. Store files are user-only and never sit
  inside a repository.
- **Hook time limit.** The hook carries a configured time limit; a decision
  not reached within it asks, or denies on a floor act, and never allows.

**Alternatives considered:**
- Leave each to the task that first meets it. Rejected because: the store is
  shared by every task, so per-task choices would diverge, and the
  decision-domain catalog requires each domain the spec touches to be decided
  or accepted as a risk.

**Chosen because:** the operator chose safe defaults at kickoff (hub picklist,
2026-11-28: "Add it with safe defaults (Recommended)"), and every default
above fails closed in the sense REQ-A1.3 requires.

### D-24: The floor holds four kinds of act; the rest passes on (N, the operator's direction at amendment 1, hub rule r-135; supersedes D-4 in part)

**Decision:** The floor holds exactly the four kinds of act REQ-D1.10 lists,
the ones the forge's own rules do not cover: merges the operator has not
turned on through human-gates; messages to people; force-push or deletion of other
branches, spec and amendment branches included; and acts on secrets or
credentials, or a session editing its own permissions, guard, policy or audit
log. Every
other act passes the floor to the later tiers in D-4's order: local work in
the session's own copy runs with no prompt, outward acts go through the typed
verbs. The floor judges a call by the act it performs, working out the short
names and settings the call itself defines; a call it cannot work out asks,
and the ask names each kind it may be. Every other human gate the list names
is held by a named mechanism (REQ-D1.14: the forge's branch rules, a verb's
validation, an approval record), listed with it in Task 6, or recorded as an
open gap until its mechanism exists. Task 1 builds and merges the signed,
larger floor; a small task after it (Task 1.4) narrows it to the four kinds
before Tasks 5, 6 and 8 build on it. The old guards stay until the core
replaces them (D-25). D-4's tier order, its settings-side copy of the floor
and its decision log stand.

**Alternatives considered:**
- Every act of the human-gates list in the floor (D-4 as signed). Rejected
  because: the operator directed otherwise; it also held Policy rows (a merge
  inside an enabled class, a unit-owner ready flip) against the settings
  human-gates lets the operator tune.
- Only the Human gate rows of the list. Rejected because: the operator's
  direction names four kinds, and the list's other gates are better held
  where they act (the forge's branch rules, the verbs).
- Judge a call by its spelling and ask on any hidden act. Rejected because:
  the operator chose "By what it does"; asking on every alias or inline
  setting puts ordinary work in front of a person.

**Chosen because:** the operator chose it (hub, 2026-12-01: "Keep four, drop
the rest (Recommended)"; "By what it does"; "Say what it may be"; the merge
scope, "This should be flexible to support 1 and 2", read as whatever
human-gates lets the operator turn on, nothing by default, a reading the brief records the
operator confirming), and a small floor that
refuses only what nothing else catches leaves ordinary work running.

### D-25: Slices merge dark and go live one go-live task at a time (N, the operator's answers at amendment 1; supersedes D-14 in part)

**Decision:** A slice's code merges with its live switch off; while off it
changes no session's outcome, and a test shows it. Each slice task (Tasks 7
to 15) has a go-live task holding what moved out of its Done-when (Task 13
has two, one for its records and one for its ledger and handovers): the
shadow window, the real-host runs and the slice report. The live switch,
distinct from the kill switch, is turned on by the core itself once that
slice's own shadow record shows a clean closed window and the must-allow set
passes; no session can set it, and each turn on or off is logged and reported.
A window is clean, for the permission-deciding slices (Tasks 7 and 8), when
it saw every session type and no floor disagreement; for every other slice,
when the new path's results equal the replaced path's on what the window saw.
A window open at twice its length goes to the operator. A switch may go live on
one program first, then everywhere once that step's report is recorded. Only
the operator, on a record in their own words, can switch a slice live before
its trial ends, or back off or back to its trial, each in one act; the early
go-live is itself a setting the operator can turn off or replace.
Go-live tasks keep the build order of today's slices; Task 8's waits for the
four amendment walks (Task 2) and for Task 13's approval records to be live,
so the kill switch can be thrown from its first live day; and a measure that
does not move holds the go-live tasks whose Dependencies name that slice's,
never its building. Window defaults are REQ-H1.12's. D-14's replay,
must-never-allow set, fixtures-first rule, shims and kill switch stand.

**Alternatives considered:**
- Keep each slice unmerged, or unfinished, until its window closes. Rejected
  because: the trials in a row at the signed default ran past the operator's
  code-complete target, and the signed text left open whether code could
  merge first.
- One shared go-live task, or the obligations held in Task 16. Rejected
  because: the operator chose one per slice; a shared task lets one late slice
  hide the others.

**Chosen because:** the operator chose it ("Merge first, one go-live task
each"; "Check at go-live"; "Move it to going live (Recommended)"; "Engine
waits for Task 13"; "The core, on its checks"; "Compare results
(Recommended)"), and the switch refusing until a clean window keeps REQ-A1.1's
code home for the rule that once lived in a Done-when.

**Superseded-by: D-49** (2026-12-22) — scoped to when a window is clean.

**Superseded-by: D-53** (2026-12-24), in part: scoped to two checks of Task 15
that judge a change only in the project's gate, which merge with no live switch.

### D-26: A must-allow set gates every go-live (N, the operator's answer at amendment 1)

**Decision:** Recorded false refusals become a must-allow set the engine runs
over, built as its own task after Task 1; every go-live task waits on it and
is refused while a case is refused or asked. A case carries its recorded
refusal, source and who gave the answer; "a typed verb does this" is a valid
expected answer, and a missing verb fails. The must-never-allow set wins a
clash, which goes to the operator.

**Alternatives considered:**
- The same list inside Task 1. Rejected because: Task 1 has only the floor, so
  it could prove only that the floor does not refuse a case, and its merge
  would wait for this amendment.
- No list. Rejected because: REQ-H1.5's window treats a stricter new path as
  logged, never blocking, so a trial that refuses ordinary work passes.

**Chosen because:** the operator chose it ("Add it, own task
(Recommended)"), and a go-live gate needs the tiers the cases exercise.

### D-27: The store's migration list only appends, checked in CI (N, the operator's answer at amendment 1)

**Decision:** Each task keeps its own migration entry until it merges; the
branch that merges second renumbers its entry; a CI check fails a change that
edits, reorders or removes an entry the default branch holds; builds from
unmerged branches never open the operator's store.

**Alternatives considered:**
- No owner. Rejected because: positional numbering lets two branches both add
  entry two, and a store opened by one then treats the other as applied.
- One owner task adding every known table first, or building the store-changing
  tasks one at a time. Rejected because: the operator chose the checked append,
  which keeps the tasks parallel.

**Chosen because:** the operator chose it ("Append at merge, checked").

### D-28: A pull-request review is its own verb (N, the operator's answer at amendment 1)

**Decision:** Task 6 adds a review verb: fixed fields (repository, pull
request, comment body, inline comments), the body read from a file and
written only to the forge, comment reviews only. On a person's pull request it
needs an operator approval record for the exact text; a reply on a thread only
automated reviewers posted in keeps REQ-E1.1's rule.

**Alternatives considered:**
- Leave reviews inside pull-request writes. Rejected because: a person's
  review would go out under the rule for edits to planwright's own pull
  request, and the verb list did not name it.
- No verb. Rejected because: no outward act is admitted from shell text, so an
  act with no verb has no route.

**Chosen because:** the operator chose it ("Its own command (Recommended)").

### D-29: Answers travel whole or are refused (N, the operator's answer at amendment 1)

**Decision:** An answer to a stored prompt is stored and delivered whole; one
the channel cannot carry is refused and its sender told, never cut.

**Alternatives considered:**
- Cut but marked. Rejected because: the operator chose whole or refused; a
  worker can act before reading the rest.
- Leave unstated. Rejected because: today's path cut an answer at 512 bytes
  with no sign.

**Chosen because:** the operator chose it ("Whole, or refused").

### D-30: An operator's answer to a question is its own record kind (N, the operator's answer at amendment 1)

**Decision:** The core records an operator's answer where the operator gives
it, bound to the question it answers, and delivers it to the asking session;
no session relays the operator's words as their answer, and no model writes
one. It sits beside D-8's approval record, without its act, target and commit.

**Alternatives considered:**
- Reuse approval records with the question as target. Rejected because:
  single use and a bound commit fit questions badly.
- Keep relaying answers as messages. Rejected because: relays were refused by
  Claude Code's own check on 2026-12-01, and a relaying session can change the
  words.

**Chosen because:** the operator chose it ("Own record kind").

### D-31: The panel's status lines come from the store (N, the operator's answer at amendment 1; scopes D-21)

**Decision:** Once the store is live, the core writes the mission-control
panel's lines from its own records: what each open unit is doing in plain
words, what waits on the operator, and what is ready to merge. The panel's
look, and the two-surface redesign, stay deferred under D-21.

**Alternatives considered:**
- The full two-surface redesign now. Rejected because: it competes with the
  core work, and the content is what the operator named.
- Keep it deferred. Rejected because: the operator called the panel useless
  for status, and D-21 deferred it only until the store exists.

**Chosen because:** the operator chose it ("Small task after store
(Recommended)").

### D-32: Clean up only on proof of death, and actually clean up (N, the operator's answer at amendment 1)

**Decision:** The core stops, reaps or cleans up work only on positive
evidence that it is dead (its recorded process exited, or its owner gone with
its worktree clean, its branch pushed and nothing holding it open); age, load
or missing evidence never counts, and an unclear case is reported and left
running. Work proven dead is collected on a schedule, its retire ending every
process the worker started. The rule runs log-only first, with its slice.

**Alternatives considered:**
- Leave it to mission control's rules. Rejected because: the core owns the
  processes (D-13), so its own cleanup must follow the rule.
- Report dead work only. Rejected because: the operator found that cleanup
  never happens when it is only reported.

**Chosen because:** the operator chose it ("Add to the core but one issue I
have found is that garbage collection never happpens", read by the hub as
scheduled collection, the wording the operator saw at sign-off).

### D-33: The operator-facing doctrine gets code homes (N, the operator's answers at amendment 1)

**Decision:** Each of the interaction-style, tower-comms and human-gates docs
carries a machine-readable rule block (rule id, what a hook or script can
test, the test, or the open gap naming its intended code home), and
planwright ships the readers, so the checks travel with the doctrine and a
doctrine update updates them; a program's own layer keeps only its own rules.
The enforcement lens, in a form that reads a rule doc, confirms every rule has
a block entry. A check every operator-bound question passes before it is shown
reads interaction-style's block, refuses identifiers, bracketed section tags,
more than one ask and an option with no consequence or limit, and sends a
failing question back to its session; a changed check returns to shadow until
its window closes again. Plain wording stays the session's, since no rule can
judge it. With the blocks ship one command printing the installed version and
a digest per doctrine doc, and an event on a planwright update naming the
docs that changed, the signal a program uses to re-check its own rules.
*(Amended at amendment 7, drafted 2026-12-18: what a changed check is,
D-48.)*

**Alternatives considered:**
- Neither. Rejected because: the operator said the core doctrines get lost and
  the questions are hard to read.
- Each program builds its own checks of the doctrine. Rejected because: such a
  check freezes that program's reading of the doctrine and goes stale when the
  doctrine changes (an adopting program's hub, 2026-12-02).

**Chosen because:** the operator chose both ("(a) List the gaps
(Recommended), (b) Check questions (Recommended)"), and REQ-A1.1 requires a
prose rule to be listed as an open gap until code refuses its violation.

### D-34: The pieces kept from universal-binary get homes here (N, the operator's carry at universal-binary's amendment 1)

**Decision:** When universal-binary retired its unbuilt tasks (its D-19), the
operator kept twelve pieces and named this bundle as their owner. Delivery
pieces ride Task 3: the release notice file and name check, the quiet
session-start pre-download, the macOS first-run test, the placement guard, the
mirror and offline settings and the fresh-machine install record
(REQ-B1.11 to REQ-B1.16). The side-by-side comparison and hook speed check
(REQ-H1.7, REQ-H1.8) are built once, as a small task of their own right after
the shim form lands (Task 3.1), and each slice that moves a script or hook
adds its recorded cases and passes them (the operator's answer at this
amendment: "Build it once (Recommended)"). The fake clock and the
workflow-step rule (REQ-A1.8, REQ-A1.9) share one small early task (Task 1.6),
the workflow check judging only steps a pull request touches, as D-19 judges
files, an edited step moving its inline logic into a script and untouched
steps being left alone (the operator's answer at this amendment: "Only edited
steps (Recommended)"). The bootstrap supersession
note with its check and the doctrine restatement (REQ-I1.4, REQ-I1.5) are a
task of their own (Task 17), landing once the executable is delivered. The
user-set shell selector is not carried: a failed fetch is handled by D-35
and shell returns only through the kill switch (D-14).

**Alternatives considered:**
- Each script-moving slice builds its own comparison. Rejected because: the
  operator chose one shared tool.
- Fold the clock and workflow rule into Task 11. Rejected because: the
  shadow windows and timers of Task 1.5 need the clock first.

**Chosen because:** every kept piece gets a requirement, a test entry and a
task, and nothing the operator kept is dropped.

### D-35: A failed fetch keeps the last verified copy; with none, only safety hooks block (N, the operator's answers at amendment 2)

**Decision:** The core's program is kept in the plugin's data folder, and a
fetched copy replaces the verified one only after it verifies (REQ-B1.17). A
failed fetch or verification is retried by the core first, a configured number
of times within a configured time bound; when it still fails the last verified
copy keeps running, an older version included, with a warning at each session
start naming both versions (the operator's answer: "Yes, with a warning
(Recommended)"). With no verified copy at all, the hook shim itself, which
needs no program to run, decides by a fixed list in the configuration defaults
file (REQ-B1.18): a hook on the safety-hook list, one holding a gate on a
floor kind (merges, messages to people, force-push or deletion of other
branches, secrets or self-permission edits), blocks with a message naming the
one repair command; every other hook skips with a warning. The list is data,
never judged at run time. The backup mode (REQ-H1.9) is the operator's way
through a broken core: an approval record, written the way the kill switch's
is, switches a state file on with an expiry (shipped 1 hour, the operator's
answer: "1 hour (Recommended)"); while it is valid the shim does not call the
core, appends each call to a plain log file and defers the decision to Claude
Code's own permission rules and auto-mode classifier under a shipped backup
settings profile that carries the floor's four kinds; past the expiry the
shim ignores the file and the normal rules apply again. The kill switch
(D-14) is unchanged and needs the core.

**Alternatives considered:**
- Block every hook with no verified copy. Rejected because: a broken fetch
  would stop all work, not only the gated acts.
- Judge at run time which hook is a safety hook. Rejected because: the
  operator wants a fixed list in config.
- A kill switch that works with no program (amendment 2's first wording).
  Rejected because: the backup mode serves the broken-core case under
  Claude Code's own rules and logs what it allowed.

**Chosen because:** work continues on the best verified copy, a missing one
costs only the safety gates their enforcement by block, and the operator has a
bounded, logged way past a broken core.

### D-36: One failure class, seven pieces, each replacing something (N, the operator's ask at amendment 3)

**Decision:** Amendment 3 answers one failure class, mission control turning
the operator into its worker, with mechanisms in the core and no new prose.
Each piece is held to hub rule r-143: the failure it prevents, how often the
record shows it, what it costs to build and run, and what it removes; a
piece that removes nothing is not here. Ranked by how often the failure
happened against what the fix costs, with the task that carries each (no
task is added):

1. A refused core verb is recorded and raised by the core (D-39; Tasks 5
   and 8).
2. The successor brief comes from the store alone (D-37; Task 13).
3. Into the session the operator works in, only what comes from a record
   (D-38; Task 8).
4. A rule carries a review date or is standing (D-43; Task 13).
5. A worker's result is kept until its owner has read it (D-40; Tasks 8
   and 10).
6. Every long-lived process is recorded with the version it runs (D-41;
   Task 10).
7. A review pass runs its gates once (D-42; Task 14). It is a cost measure,
   not part of the class, taken now because Task 14 is not yet built and
   polish is the largest measured wait.

One piece waits until after code-complete, as a Deferred bullet in
`tasks.md`: returning a question the record already settles. It needs the
engine live to tell what a session may already do.

Eight further gaps a review of the whole plan found (a release published
with no code gate, a change to what the operator sees marked ready unseen,
the main branch resting on the forge's rule alone when the core is down,
programs pushing the operator directly, and four smaller ones) are a
different topic and go to their own amendment, next (the operator's answer
at the walk, 2026-12-03: "Own amendment next (Recommended)").

Judged and not added:

- Logging operator corrections. REQ-E1.8 (since REQ-E1.19) already stores
  every operator message whole and keeps it open until its outcome is
  shown, so no session has to remember to log one.
- A check for a stale snapshot. The panel reads the store and shows when
  each record was last read (REQ-C1.9), so there is no snapshot.
- A detector for a mission control that has gone quiet. The record holds no
  incident of one; a quiet mission control with something unanswered is
  already REQ-E1.15's timer, which D-41 makes fire host-wide.
- Inferring a refusal from a call that never returned. An interrupted turn
  looks the same, and the logged refusals are classifier denials, which the
  harness reports.
- A whole-branch pass to close a review loop, checks scoped per fix, and
  resuming a halted loop. REQ-G1.1 already narrows later passes; the first
  two add machinery the measured wait does not need, and the record gives
  no count for the third.
- A verb to close a met deadline. This bundle holds no deadline store, so
  one would be new scope; the smaller fix is outside it: record such a date
  as a follow-up, which already closes on a done-condition (a merged pull
  request among them), and stop keeping a second dated list.
- Raising overdue rules to the operator as a decision. Marking them where
  the rules are read is enough to act on, and a list of rules to rule on is
  work handed to the operator.

**Alternatives considered:**
- A rule per incident in the programs' rule stores. Rejected because: that
  is what was done for three weeks (hub rules r-83 and r-172, and the
  reporting and unblock-first rules), and the operator named it: "Your
  solution is another pile on and ad-hoc".
- One new task holding all seven. Rejected because: each piece belongs to
  the code an existing task already builds (the hook, the inbox, the
  sessions table, the brief generator, the review loop).
- A new spec. Rejected because: every piece is REQ-A1.1 applied to rules
  this bundle already names as prose.

**Chosen because:** the operator asked for a core fix (hub, 2026-12-03:
"What's the point if we only fix it for this session?"), chose to build all
seven before code-complete (walk, 2026-12-03: "All seven now
(Recommended)"), and each piece lands where its data already lives.

### D-37: The successor brief is the store's, never a session's text (N, amendment 3; supersedes D-12 in part)

**Decision:** The brief a mission control's successor starts from is
generated by the core from the store alone: the program's rules in force,
and, under their own headings as records, open units, requests,
commitments, follow-ups, duties, live sessions with their owners and the
predecessor's unread inbox, worker results included. No launch of a
successor takes brief text or a brief file from a session, whatever verb
launches it. What a predecessor wants carried it records in the store, and
the brief carries the record under its heading, so a rule appears as a rule
only in the rules section. A withdrawn rule is never printed as in force,
and where a carried record names one, the brief prints the withdrawing
rule's id and date beside it. A brief is refused only when the rule store
cannot be read. D-12's diff, guarded take and idle-wait relaunch stand.

- *Failure prevented:* a hand-written brief carries a withdrawn rule
  forward, and each successor copies it from the last.
- *How often:* four of the dotfiles program's successor briefs cite hub
  rule r-83, one of them written on 2026-12-01, after r-124 withdrew it on
  2026-11-30; that mission control's answers to its own workers were
  refused and it then stopped trying.
- *Cost:* the generator is already Task 13's; this adds the rule,
  follow-up and session sections and removes an argument from the launch
  path. Task 13 also moves the rule store's verbs into the core, which the
  bundle had left to no task.
- *Removes:* hand-written successor briefs. The "every successor brief
  carries this rule" clauses in the operator's program rules then have
  nothing to do, and are the operator's to withdraw. A stored follow-up can
  still paraphrase a rule; it is printed as a follow-up, not as a rule.

**Alternatives considered:**
- Refuse a brief that cites a withdrawn rule (the hub's first form).
  Rejected because: with no session text in the brief the citation can only
  sit in a stored record, where naming a withdrawn rule is history; and a
  refused handover strands the mission control, which sends its work back
  to the operator.
- Keep a free-text section for what the store cannot hold. Rejected
  because: that section is where r-83 lived.

**Chosen because:** a rules section read from the store at that moment
cannot hold a rule the store has withdrawn.

**Superseded-by: D-45** (2026-12-04) — scoped to who withdraws the rules
this makes moot: the hub, on D-45's removal list.

### D-38: Into the operator's session, only what comes from a record (N, amendment 3)

**Decision:** The core, not a session, decides what is delivered into an
attended session or pushed to the operator, and each delivery comes from a
record: a prompt or result of a worker that session owns, a question asked
through the checked question path (D-33), an escalation a timer fired, a
failure the core recorded, or a pull request the readiness computation
shows ready or merged. No verb carries a session's own text there, and the
engine refuses a session's call to the harness's own messaging and
notification tools aimed there; any other message is stored and wakes
nothing. An attended session is one a person started, or the successor that
takes its place; the mark comes from the launch records, never from an
argument. A question that holds a command is delivered only when the
command is one the floor holds anyway, or when it names a logged refusal,
which the core prints beside the command, so the operator sees what was
refused before being handed its replacement. The gate is on what
reaches the session, because no Claude Code hook can hide text a session
already wrote; what an attended session writes in a turn of its own stays
an open gap, its intended home the harness's message display.

- *Failure prevented:* peer relays and approvals start turns in the
  operator's pane, the turns bury the operator's own actions, and commands
  are handed over without the agent path being tried.
- *How often:* 17 operator corrections were logged at the hub on 2026-12-03
  alone ("easy to miss actions I should take into an infinite wall of
  text"; "they call me chore master 5000"); the same correction is hub rule
  r-7, from 2026-11-07.
- *Cost:* the delivery path and the engine are Task 8's; this adds the list
  of record kinds, two tool names to the engine's refusals, and one lookup
  in the decision log.
- *Removes:* peer relays into the operator's session, and the opt-in report
  filter (`mc-inbox.sh report`), which only worked when a session chose to
  call it. tower-comms' rule on what an unasked turn carries stays, as the
  open gap for a session's own turn. The operator's reporting and
  unblock-first program rules are theirs to withdraw once this is live.

**Alternatives considered:**
- One report verb taking a class a session declares (decision, blocker,
  failure, landing). Rejected because: a session that mislabels a relay is
  delivered; a class read from the record cannot be mislabelled.
- Hide routine turns at display time through the harness's message-display
  hook. Rejected because: it replaces a message's text only, the tool calls
  of the turn still fill the pane, and the turn still costs a model turn.
- A check at the end of each turn. Rejected because: a stop hook can only
  make the session go on; the text is already shown.

**Chosen because:** the operator chose it at the walk (hub picklist,
2026-12-03: "Strict (Recommended)", over one batch an hour and over leaving
it as today; on a command in a question, "Refusal shown or sent back
(Recommended)", over never showing a command and over no check), and a
session that is not woken writes nothing, which is the one point code
controls.

**Superseded-by: D-45** (2026-12-04) — scoped to a question that holds a
command: the logged-refusal case and its lookup are removed, and the rules
this makes moot are withdrawn by the hub on D-45's removal list.

### D-39: A refused core verb is recorded and raised by the core (N, amendment 3)

**Decision:** When the harness refuses a core verb the engine allowed, the
core writes the decision-log entry itself, from the harness's denial event
(Claude Code's `PermissionDenied` hook, which carries the call's id and the
classifier's reason). While a verb stays refused for one kind of session
in a program, the core raises it once as a failure naming the program, the
session kind and the verb, and the doctor prints it until the verb next
succeeds for that kind there, so a worker's success never hides a mission
control's refusal.

- *Failure prevented:* a mission control that cannot do its main job shows
  as nothing, and another session quietly absorbs its work.
- *How often:* 155 classifier denials are logged across six programs'
  decision logs in November and December 2026, each written by a session
  that remembered to; the dotfiles mission control's refused answers led to
  the three-week workaround of hub rules r-83 and r-172.
- *Cost:* one more hook event on the shadow hook Task 5 registers, and one
  raise on the path Task 8 builds.
- *Removes:* the mission-control skill's instruction to log each refusal by
  hand, and the hub as the place such a gap is found. The dotfiles clause
  of hub rule r-172 is then the operator's to withdraw.

**Alternatives considered:**
- Also infer a refusal from an allowed call that never returned. Rejected
  because: an interrupted turn looks the same and would raise a false
  failure.
- Escalate that session's pending prompts at once. Rejected because: the
  raise already tells the operator, and the prompts keep their own timers.
- A list of which verbs matter per session kind. Rejected because: every
  core verb is a deliberate act; one raise per program and verb is already
  quiet.

**Chosen because:** the core sees its own verbs at the hook, so it can know
a refusal without being told.

**Superseded-by: D-45** (2026-12-04) — scoped to who withdraws the rule
clause this makes moot: the hub, on D-45's removal list.

### D-40: A worker's result is an inbox item until its owner reads it (N, amendment 3)

**Decision:** The supervisor, which owns the worker's pipes, stores what
ended each turn (the result text, or the error, or that the process ended
with neither) as an inbox item for the worker's owner, in the same table
and with the same states, redelivery and timer as a prompt (D-9),
credentials redacted first (D-23). The owner is recorded at launch: the
session that launched the worker, or the mission-control role when the
launcher holds a program's name, so a handover changes no owner; when an
owning session is retired, REQ-E1.14's order takes over. An item for the
role goes to whoever holds the name when it is delivered. The item outlives
the worker's row. A
session's request to retire a worker is refused while an item of it is
unread; the core's own cleanup of work proven dead (D-32) is not held,
because nothing it removes holds the item.

- *Failure prevented:* a worker is retired on a status of completed and its
  final message is never read.
- *How often:* once in the record (2026-12-03: a planning worker's link and
  the decisions it was waiting on were never seen, and the hub took the
  worker for dead). Kept at one incident because it cost the operator's
  decisions a day and adds no new kind of mechanism: it is a row in the
  inbox. Two more of the same class, reported from another host (work-hub
  batch 0122, Sources): a worker launched for a program with no mission control
  raised an unowned-worker event on every prompt and could be answered
  only by taking it over; and a mission control replaced twice in a day
  left every stored address stale (this draft's own report first went to a
  session that had handed over).
- *Cost:* one item kind in the inbox and one precondition on retire.
- *Removes:* retirement on status alone, reading a worker's capture file
  by hand to learn what it said, answering by takeover a worker that never
  had an owner, and looking up a program's holder before each send.

**Alternatives considered:**
- Hold cleanup too while a result is unread. Rejected because: it would
  change D-32's rule for no gain once the item outlives the row.
- A send verb that looks up a program's holder for the caller. Rejected
  because: results and prompts are delivered by the core to an owner it
  resolves itself, so no caller needs an address to look up.
- Store the item with no timer. Rejected because: a result its owner never
  reads is the incident, and the timer is the only thing that ends it.

**Chosen because:** today's supervisor records only a result's subtype and
time, so the text is lost with the session.

### D-41: Every long-lived process is recorded with the version it runs (N, amendment 3)

**Decision:** The daemon, and a runner or duty loop wherever one is still
started (sessions keep D-13's own rules), is a recorded process (D-13) carrying the install root it runs
from, started so the core can end it with its children. Moving onto a new
install ends every recorded process on another root before its replacement
starts; one the core cannot end, or finds on a root that is not installed,
is raised as a failure. In direct mode a due timer of any program fires at
the next core call by any session on the host, so a program with nothing
running of its own is still heard from while anything on the host runs.
The doctor prints each program's recorded processes with their roots, or
that it has none.

- *Failure prevented:* a program is watched by two versions at once, or by
  nothing, and no signal says so.
- *How often:* on 2026-12-03, after that day's update, three programs each
  still ran the previous version's seven loops, left behind by a runner
  that was killed without its loop groups; one runner was alive on the
  host, for one of six programs, and three programs had no watcher process
  at all.
- *Cost:* the sessions table and timers are Tasks 8 to 10's; this adds a
  root column, ending a process with its children, and one doctor section.
- *Removes:* the kill-and-restart handed to the operator at each release,
  and loops started in groups nothing recorded.

**Alternatives considered:**
- A doctor line only. Rejected because: the doctor runs when someone asks,
  and an unwatched program is one nobody is asking about.
- Find stray loops by scanning the process table. Rejected because:
  REQ-F1.3 forbids inferring liveness from a scan; processes the core never
  recorded are a one-time cleanup, not a mechanism.

**Chosen because:** REQ-F1.4 already makes moving onto a new install the
core's job; this names what it must own to do it.

### D-42: A review pass runs its gates once (N, amendment 3)

**Decision:** Inside a review pass the project's gates run after the
pass's fixes are applied, never once per fix; a failing gate is put right
and run again inside that pass. D-18's lens sizing, its narrowing of later passes to what
the previous pass changed, its stop on a pass that applies nothing, and its
round cap and wall-clock budget stand unchanged.

- *Failure prevented:* most of a polish run is spent waiting on gates run
  again after every fix.
- *How often:* five runs in 24 hours to 2026-12-03 took 278 minutes (median
  57); about 68% of it was test, lint and gate runs and commits after each
  fix, and the lens fan-out about 13%.
- *Cost:* one ordering rule in the loop Task 14 builds; the measurement
  Task 14 already takes also names the time spent in commit hooks.
- *Removes:* a full gate run per fix.

**Alternatives considered:**
- Checks scoped to each fix's files, with full gates at the end. Rejected
  because: it needs a map from files to checks that no project is asked to
  keep, and one run per pass already removes the measured wait.
- One commit per pass. Rejected because: a fix that needs sign-off keeps
  its own commit.

**Chosen because:** the measured wait is the gates, not the reviewing.

### D-43: A rule carries a review date or is standing (N, amendment 3)

**Decision:** Adding or superseding a rule in a program's rule store
requires one of two marks, with no default: a review date, or standing. A
rule past its date stays in force and is marked in the handover brief and
on the doctor. Rules the migration brings in are marked undeclared and
listed by the doctor. Nothing is raised to the operator for it.

- *Failure prevented:* a rule written as a workaround, or for a window that
  has ended, keeps loading as if it were permanent.
- *How often:* three planwright program rules were past the date in their
  own text and still loaded into every brief on 2026-12-03 (one of them 17
  days past) with no check printing anything, and hub rule r-83 stood for
  17 days with no review. The same class shows in the operator's stated
  deadlines: three dates met by 2026-12-03 still raise a deadline event
  every day, because the dates file has no verb that closes one.
- *Cost:* one required argument on two verbs, one column and one doctor
  line.
- *Removes:* for every rule written from then on, a date that lives only
  in the rule's prose, and "until then this rule is the stopgap" as a
  promise nothing checks. Rules already stored are only listed as
  undeclared; pruning them stays a one-time act.

**Alternatives considered:**
- Drop a rule from the load at its date. Rejected because: a rule that
  vanishes changes behaviour with no one deciding it.
- An optional review date. Rejected because: an optional field is filled
  only when a session remembers to.
- A review event instead of a date. Rejected because: no timer can tell
  when free text has happened.

**Chosen because:** the operator chose that the session writing the rule
down decides its kind from their words (walk, 2026-12-03: "Session decides
(Recommended)", over being asked each time and over no kinds), and the mark
is made at the one moment the writer knows which kind of rule it is.

**Superseded-by: D-45** (2026-12-04) — scoped to what a rule carries: it
also declares what it replaces, or nothing.

### D-44: The plan review's gaps, each closed where its data already lives (N, amendment 4)

**Decision:** The gaps a review of the whole plan found after amendment 3
are closed by extending tasks the bundle already has, each held to hub rule
r-143 (the failure, how often, the cost, what it removes); no task and no
floor kind is added.

1. *An open gap holds back the guards' removal* (REQ-D1.14; Tasks 6
   and 16). Failure: REQ-D1.12 let a gate rest as an open gap with no end,
   and Task 16 could then remove the shell guard that was holding it. How
   often: not yet, as no guard has been removed; it would happen once, at
   Task 16, for every gate still a gap. Cost: one check over Task 6's gate
   list. Removes: REQ-D1.12's design-level verification, now a test. No
   record waives it: a gate still a gap keeps the guards, which is the
   operator's "the old guards stay until the core replaces them" (D-24).
2. *Publishing a release* (REQ-D1.14; Task 6). Failure: an irreversible
   human gate held only by the shell guards, so it would be an open gap,
   and under item 1 hold the guards' removal for good. The publish stays an
   agent act (hub rule r-51: once the operator merges a release pull
   request, a launched release worker publishes it); the operator's merge
   of that pull request is the gate. How often: agents have published every
   release since 2026-11-13; none before its pull request merged is in the
   record. Cost: the push verb pushes a tag only for a release worker and
   only for the version a merged release pull request carries, the release
   creation goes through a verb with the same check, a refusal fixture per
   condition. Removes: the release row's dependence on the guards.
3. *The forge's rules read, not assumed* (REQ-D1.14; Tasks 6 and 8.1).
   Failure: with the core down or in backup mode on a host with no sandbox,
   only the forge's rule stops a push to main, and nothing checks that the
   rule exists. How often: the 2026-11-27 push bypasses were push spellings
   the guards let through with no prompt; behind them on the default branch
   stood only the forge's rule. Cost: one read of the forge's rules at the
   doctor, one condition on the engine's live switch. Removes: nothing; it
   replaces an assumption with a read.
4. *The escalation hub before the operator* (REQ-E1.14, REQ-E1.15; Tasks 8
   and 9). Failure: the shipped shell raises what a program's mission
   control left unanswered to the hub first (the escalation-hub setting),
   telling the hub who is waiting and for how long, not what was asked; the
   core's owner order and timer dropped that step, so moving to the core
   would push the operator from every program. The hub owning a prompt
   whose program has no live mission control is new: otherwise that prompt
   goes straight to the operator. How often: every escalation once the core
   is live. Cost: one step in an order Tasks 8 and 9 already build.
   Removes: nothing; it keeps a step the shell has from being lost in the
   move.
5. *A refusal closes as fixed only on its replay* (REQ-E1.16; Task 13).
   Failure: a follow-up about a refused call is closed on a session's word
   and the call keeps failing. How often: hub rule r-118 was given after the
   operator was "always told it's fixed only to keep failing". Cost: one
   digest column and one closure condition in the ledger. The digest names
   the exact call and the session's kind because r-118 asks that the same
   case pass: a different call, or the same call allowed for a session of
   another kind, proves nothing about the one refused. Removes: r-118 as
   prose for the cases the decision log holds; other bugs stay under it.
6. *One launch admission check* (REQ-G1.11; Task 15). Failure: hub rule
   r-87 (land before launching) is prose, and in code it would be a third
   hold beside the usage ladder and the host-wide bound, each with its own
   refusal; the host-wide bound had no home in this bundle at all. How
   often: r-87 was given on 2026-11-14 after a run of drafts and no merges,
   and r-180 still has to name it. Cost: one check reading three inputs,
   with the launch script's operator-asked pass carried unchanged. Removes:
   two separate holds and refusals in the launch script and r-87 as prose.
7. *Operator-facing changes ready only on the operator's record*
   (REQ-C1.11; Task 12). Failure: a change to what the operator sees is
   marked ready on reviews alone. How often: hub rule r-23 was given after
   one such change, on 2026-11-09. Cost: one readiness condition reading a
   path list that is empty unless a repository fills it. Removes: r-23 as
   prose, except whether the operator saw the change running, which the
   record cannot show (an open gap).
8. *Rule citations that outlive their ids* (expression-only). The Sources
   entries give each cited rule its date and words and say where it went;
   two program rules cited as hub rules are named as program rules.

Judged and not added:

- A fifth floor kind for a plain push to main. The operator chose four
  (D-24); the forge's rule, now read, holds it.
- Guarding another session's unpushed local branch. No incident is
  recorded, and the sandbox writes the shared git directory where every
  branch lives, so it would need a per-branch rule the sandbox lacks.
- A doctor check of the forge's rule on release tags. planwright's
  repository has one (read 2026-12-04, repository admins exempt), and the
  push verb's check holds the gate whether or not a repository has one.
- A refusal of release calls in shell text. Outward acts in shell text are
  refused on a host with no sandbox (REQ-D1.11), and on a sandbox host a
  shell call finds no credential.
- Sending every operator push through the hub (hub rule r-191). Since
  REQ-E1.17 only the core pushes the operator, from records; no program's
  session can push them directly.

**Alternatives considered:**
- One new task holding all of them. Rejected because: each lands where its
  data already lives (the gate list, the verbs, the inbox, the ledger, the
  readiness computation, the usage ladder).
- Leave r-23, r-87 and r-118 as prose. Rejected because: REQ-A1.1 makes a
  correctness rule that is only prose an open gap, and each has a code home
  this bundle already builds.

**Chosen because:** the operator sent these gaps to their own amendment
(walk, 2026-12-03: "Own amendment next (Recommended)") and asked for it to
be drafted on 2026-12-04. At this amendment's walk the operator chose to
build the operator-facing readiness condition now rather than record it as
a gap (2026-12-04: "Build it now (Recommended)"), and chose that the
landing hold, by default, holds at the program's slot count, over holding
on any unready pull request and over leaving it a written rule
(2026-12-04: "Hold at slot count (Recommended)").

**Superseded-by: D-45** (2026-12-04) — scoped to who withdraws the rules
this retires as prose: the hub, on D-45's removal list.

### D-45: One principle and a removal list; then the bundle freezes (N, the operator's ask at amendment 5; supersedes D-6, D-37, D-38, D-39, D-43 and D-44 in part)

**Decision:** Agents finish every act except the four kinds the floor holds
(REQ-D1.10, D-24), and a refusal outside the floor carries where the act
goes, never a command for the operator. Nothing is added below without
naming what it removes. After this amendment signs, this bundle takes no
further amendment until every task of it has merged, except a safety fix
that cannot wait, which the operator judges.

Removed, each with what replaces it and when it goes:

1. *The shown-refusal case of the command check* (REQ-E1.12, and D-38's "or
   when it names a logged refusal", with their fixture). Replaced by: a
   command reaches the operator only for an act the floor holds
   (REQ-E1.17). Goes: in this text at sign-off, in code with Task 8.
2. *"Every other spec-branch push stays refused", for a merge of main*
   (REQ-D1.7, D-6). Replaced by: the kickoff publish verb also brings a
   spec branch already on the forge up to date with main, for the session
   whose row names the branch and with no further record, unless one of
   three cases refuses it: the signed spec text would change; the push
   carries content that is neither the branch's nor main's; or main's
   version of the spec is not one the signed branch was built on
   (REQ-D1.15). A refusal in the first or third case needs a new sign-off,
   which is the operator's. Goes: in this text at sign-off, in code with
   Task 6. Until then the spec's kickoff session publishes such a merge
   through the publish script, the path that worked on 2026-12-04.
3. *A transport check that reads the operator's own git configuration* (the
   shell guard's; REQ-D1.7 named no levels, so a port would carry it).
   Replaced by: only a setting read from the repository, the worktree or
   the call refuses a push (REQ-D1.15). Goes: with Task 6 and its fixture;
   the refusal counts as fixed only on its replay on the host where it
   failed (REQ-E1.16). The shell guard is not changed for it: hub rule
   r-177 bars push-guard changes before the rewrite, and the kickoff path
   works today.
4. *Refusals that offer the operator as the way out* (the shell guard
   closes its fail-closed refusals with "or leave the act to the
   operator"). Replaced by: a refusal outside the floor carries, as a field
   and not as free text, the verb or the kind of session that may act, or
   the approval record the act needs where the gate list of REQ-D1.14
   already holds it by one (REQ-D1.16). No list or registry is added: the
   path is a field of the refusal the engine and the verbs already return.
   Goes: with the guards, at Task 16.
5. *"The operator's to withdraw"* (D-37, D-38 and D-39 each leave the rules
   they make moot to the operator, and D-44 retires three rules "as prose"
   naming no one). Replaced by: this list. The operator's sign-off of this
   amendment is their yes to each line, and the hub withdraws each clause
   when its line says.
6. *The hand-over clauses of the programs' rules:* "one prepared command"
   in hub rules r-122 and r-158 and in planwright program rule r-40, the
   handing over of the ready-flip command in hub rule r-155, and hub rule
   r-200's "nothing else is retried after a refusal", which named another
   session and so forbade the path that worked. Replaced by: each of those
   rules superseded by itself without the clause, in its own store, and the
   principle stored once, in the hub's. Goes: at sign-off, by the hub. The
   principle's rule goes in its turn once REQ-E1.17 and REQ-D1.16 are live
   and the 2026-12-04 push has been replayed (REQ-E1.16).
7. *Hub rule r-143 as prose.* Replaced by: a rule is not stored without
   declaring what it replaces, or that it replaces nothing (REQ-A1.11).
   Goes: when Task 13's verbs are live.
8. *Session notes that say to hand a command over, or to stop at a
   refusal* (the brief's amendment 5 entry names them). Replaced by: the
   one note that states the principle. Goes: at sign-off.
9. *A due follow-up raised as an event to a stored program address, and a
   relay counted as the outcome.* A due follow-up still open (its day
   arrived or its event recorded, the store's own due check) becomes an
   item in the inbox of its program's mission-control role, with the
   redelivery and escalation a prompt has (REQ-E1.18): one more kind of row
   in D-40's inbox. An operator's request already stays open until its
   outcome is seen (REQ-E1.19), and a launched session's reply that ends
   its turn is already such a row (REQ-F1.6, a kickoff session being a
   worker its mission control launched). Goes: in code with Task 13, the
   due-follow-up event leaving with the shell runner at Task 16.

10. *An ask closed, or left unreported, on a record the operator never
   saw* (REQ-E1.8 closed one on evidence "someone looked at"; the hub
   reported an outcome when asked). Replaced by: the ask closes only once
   the operator has seen its outcome, shown by the core as an item of its
   own, short by a bound, that holds the ask's words, the outcome and a
   pointer to its evidence; the evidence is read at its source and is
   never a worker's word (REQ-E1.19). Seen means their next message or
   selection in the session where that item was shown, the meaning
   REQ-E1.8 already gave an answer; a line or a link in a session's own
   longer message is not the showing, and no more than
   `outcome_items_per_message` items are shown between two of their
   messages; one left unseen moves to the program's mission control, then
   the hub's, then a push, which is separate from the overdue push, so one
   request can bring both. Only an ask brings an item, and a question
   answered late or past the bound its answer item: a row closed as asking
   for nothing (a "yes", an "ok", a selection that starts no work) brings
   none, and a plain question
   answered in the next turn brings none, both listed in one status line,
   so the ledger does not fill the operator's session. The receiving
   session names the kind at the close, and a row with none named is an
   ask. A message holding several asks closes ask by ask, and one too long
   for the item cannot close whole. A request open past a day, by default,
   is raised and pushed whatever its work (`request_overdue_window`), and
   the item's length and the number shown between two messages are named
   settings with defaults (600 characters, 3).
   Capture itself is not new: control-plane REQ-J's hook stores every
   operator message at arrival and REQ-E1.8 carried it, twice approved and
   not yet built; it now reaches a message typed into any session and a
   selection, and is checked once by hand on a real host. Goes: in this
   text at sign-off, in code with Task 13. The operator's stopgap until
   then is the hub's, outside this bundle.
11. *The operator's words carried as a paraphrase* (REQ-E1.8 named the
   handover brief and the steer only, and said nothing of how either is
   tied to a request). An addition: a launch names the record it serves or
   is refused; a message typed into a session launched for a request joins
   that request's thread; and where a brief, a steer or a relay names a
   request the core sets its stored words and whole thread in itself, a
   later correction with them (REQ-E1.19). A message attached later is
   delivered by the core to the live sessions launched for that request,
   none of which retires with it unread, and an ask's close call is
   refused while a message of the operator's that arrived in the session
   holding it, after the ask reached that session and before that call,
   is unsorted. When the session holding an ask ends, its owner takes it
   over (a mission control's successor in its turn), sorts the messages
   that arrive after the takeover and makes the close call; messages from
   before the takeover block nothing. The words go into nothing that
   leaves the host or lies under a repository. Goes: with Task 13.
12. *"On its way" as a hub's own status line, and a parked step kept in a
   session's memory.* Replaced by: a parked request stays open, becoming a
   follow-up closing nothing (control-plane REQ-J1.5 let a request close as
   the follow-up it became). An addition: the wake's list shows the latest
   record of work that names each open request, and one with no work
   started (none, a relay unread, a launched session whose first turn
   never ran) is raised at the timer (REQ-E1.19, REQ-E1.18's item). Goes:
   with Task 13.
13. *A correction logged by the session that received it* (hub follow-up
   f-182's proposal that each mission control classify and log one; hub
   rule r-60's "record it and route a detector upstream", as prose).
   Replaced by: the message is captured on arrival like any other, and the
   close of a problem report is refused without a record of the fix for
   that kind of failure, which the core checks exists on the forge or in
   the program's own store and no more (REQ-E1.19). Goes: with Task 13; r-60's clause then,
   superseded by the hub.
14. *A dated promise carried in the brief and raised by nothing at its
   date* (REQ-C1.10's commitments). An addition: a request may carry a
   date and a dated commitment names its request; at a missed date it is
   raised as a due follow-up is and the operator is shown it, unasked,
   with the new date once recorded (REQ-E1.19, REQ-E1.18's item). Goes:
   with Task 13.
15. *A withdrawn or corrected result that stays closed, and a session
   retired while it holds an open request.* An addition: the request
   reopens and the change is shown as an outcome is, the core reopening it
   itself for a question withdrawn after it was shown; and a session that
   is not a mission control is not retired until its owner has read the
   requests it holds (REQ-E1.19, on REQ-F1.6's pattern for a worker's
   result). Goes: with Task 13.
16. *Spec and amendment inputs chosen by what a hub passes on.* An
   addition: the ledger's export lists every problem report with what its
   close named, to be read at the source (REQ-E1.19). Goes: with Task 13.

Items 10 to 16 are the request ledger's. By this list's own test only
items 10, 12 and 13 take text or a rule away. Items 11, 14, 15 and 16, and
item 12's list of work, replace a practice and no rule or code: each is an
addition, made on the audits' evidence and the operator's direction, and
is named here as one.

- *Failure prevented:* the operator is handed an act an agent could have
  finished, an ask is dropped or closed unseen, and each incident is
  answered by a rule added beside the last.
- *How often:* the hub's store holds a line of such rules from r-3
  (2026-11-07) to r-196 (2026-12-03, withdrawn the same week), amendment 3
  added a check on top, and the 2026-12-04 push failed with all of it in
  force: the session stopped at the first refusal, as r-200 told it to, and
  the check would have delivered the command because a refusal was shown.
  On the same day two accepted acts went quiet until the operator asked
  (item 9): a machine update for hours, and this amendment's walk for
  about 54 minutes. The hub's audits of 2026-12-04 count about 50 dropped
  asks in about 300 since 2026-11-07 (items 10 to 16; Sources).
- *Cost:* one case and its fixture leave the delivery check; the publish
  verb accepts one more push shape, judged by three comparisons of file
  trees; a refusal gains one field and one test reads them; the add verb
  gains one required argument, and an add that names a rule retires it as
  a supersede does; the inbox gains one kind of row; the ledger's close
  gains one condition (the outcome item shown, then the operator's next
  message) and one field for a problem report, its open list one column,
  a request an optional date, optional asks and a thread, a launch one
  required argument, three settings (the overdue window, the item's
  length, the items shown between two messages), and the core one more
  thing it shows the operator unasked.
- *Limits of the three cases:* the default branch going back to a state
  the signed branch's history holds (a revert, or the spec's folder
  deleted) passes the third case and the signed text is kept, the pull
  request's diff showing it and the merge being the operator's; and a file
  outside the spec that both the branch and the default branch changed
  refuses the sync until the session takes the default branch's side of it
  and carries its own change on another branch.

Stated as gaps, with no mechanism invented and no code home this bundle can
name: what a session writes in a turn of its own, a claim about the
operator's device among it (a floor act's command can still meet a device
that cannot run it); a question that hands over work in plain words with no
command; whether a refused session takes the path its refusal carries; the path of
a refusal no fixture of the suite draws; what a check added to the code
removes, which only the review of the bundle adding it can ask; whether a
rule declared as replaced is of the same kind; notes kept outside the
store; and the ledger's residual misses, which can recur with items 10 to
16 built (REQ-E1.19 lists them): a session that records fewer asks than a
message holds, closes a short ask of several parts on evidence of one (the
operator's accepted known miss, below), or weighs an aside of the
operator's as its main ask; one that names the
wrong kind at a close; one that names the wrong record for a launch or
hands a request on in a relay that does not name it; a later note sorted
to the wrong request, or marked an ask of its own when it corrects
another; a commitment made in a session's own words and not recorded, or
a date in the operator's words that no session sets (the request is still
raised at the window); a shown result found wrong and not reopened, or a
report of a problem not marked as one; a fix that does not fit the kind of
failure; a drafter who does not read the export; news for
the operator in a peer's message that holds no ask (the audits' work-hub
messages reported only when asked: such a message is captured, listed and
raised, and shown only if the session reports it); and text a peer types
into a session's own input, stored as the operator's. The freeze itself is the operator's decision, held by
nothing in the code.

Judged and not added:

- The core taking a refused act to the named path by itself. The two
  refusals of 2026-12-04 do not occur under items 2 and 3, and a dispatcher
  for refused acts is a new mechanism with no second incident behind it.
- A list of refusal kinds, or of acts with no agent path, printed by the
  doctor. The path is a field of the refusal, and an act only the operator
  can clear is already a row of REQ-D1.14's gate list.
- A new kind of item for an overdue request of the operator's. REQ-E1.19
  raises one through REQ-E1.18's item and keeps control-plane REQ-J1.9's
  push, once for each request, with one window for every kind of request
  and the repeat on that window, the settings read as this bundle's others
  are.
- An item for every message. A "yes" or a selection that starts no work
  would bring the operator one each; such a row closes on a reason, shown
  in a status line.
- A mask for employer or personal data in a stored message. No pattern
  finds it; the words stay in the program home and go into nothing that
  leaves the host or enters a repository.
- A wording check that makes a message with "and", a list or several
  questions be split before it closes, and a confirmation the operator
  gives each closing. The first would not have caught the audited case,
  one phrase covering three repositories, and misfires on ordinary
  sentences; the second is the acknowledgement on each item the operator
  declined. They chose the known miss (below).
- A list of words of time or urgency that marks and raises a dateless
  request. A request open past a day is raised whatever its words, which
  catches "over the weekend" on the second day with no data file.
- A sign-off refused unless its brief names the export's digest and a
  line for each open problem report. It would show each report got a
  line, not that it was read, for a record format, a setting and a check.
- Looking a correction's fix up in another program's store. The follow-up
  that hands the fix on is in the program's own store.
- Binding the fix a correction's close names to a kind or cause field. No
  list of kinds of failure exists to check it against, so the check is
  that the record exists, and the fit is a stated gap.
- A prompt at each operator turn asking the session to classify it (hub
  follow-up f-182). Capture needs no classification, and the kind matters
  only at the close, where REQ-E1.19 asks for it.
- An acknowledgement the operator must give each outcome. Their next
  message or selection after it was shown is the acknowledgement, so
  seeing an outcome is never a chore of its own (the operator's choice,
  2026-12-04, below).
- A record of the device the operator is on (the gap above).
- The open inputs the sweep read (hub follow-ups f-182 to f-196, Sources).
  Each is covered by amendment 3 or 4, replaced here (the command half of
  f-187, and f-196), or not this bundle's; the brief's amendment 5 entry
  holds the line for each. One is in no text: answer and status calls that
  hang on an unresponsive worker stream (f-194). It stalls a mission
  control and hands the operator nothing, so it stays a follow-up for
  Task 8's supervisor to weigh.

**Alternatives considered:**
- Keep the shown-refusal case and ask for more before it applies (the
  named path tried, or two refusals). Rejected because: it is still a
  stopping rule a session satisfies by trying less.
- Deliver no command at all, floor acts included. Rejected because: a
  merge is the operator's, and they asked for merge commands in one block.
- A new sign-off for each merge of main onto a signed branch. Rejected
  because: it asks the operator to approve content main already holds.
- Allow only a clean merge of main. Rejected because: the 2026-12-04 merge
  conflicted in the spec's own files and was still safe, the signed text
  coming out unchanged; the operator asked for the cases that refuse
  rather than a list of what passes.
- Judge whether the signed text already holds main's change by a three-way
  merge of the spec's files. Rejected because: run on the 2026-12-04
  history it conflicts in every spec file, amendment 4 having edited lines
  amendment 3 added, so it refuses the case it was meant to pass. Looking
  for main's exact spec files in the signed branch's history passes that
  case and refuses a constructed one where main adds a line the signed
  text lacks.
- No third case. Rejected because: a sync that keeps the signed text would
  then drop a change main made to the same spec, seen only in the pull
  request's diff.
- Count a setting in the user's git configuration as redirecting a push on
  a host with no sandbox, where a session could write it. Rejected because:
  it would refuse the 2026-12-04 push again on the host where it failed,
  and a session's write there is already an act outside its worktree
  (REQ-D1.4).
- Refuse a rule that replaces nothing. Rejected because: a rule on a new
  subject replaces nothing, and refusing it would send the operator's own
  new rule back to them.

**Chosen because:** the operator asked for it (hub, 2026-12-04: "get to the
bottom of both and fix it"; "I see your solution is to keep piling on"; "I
just want to work without dumb unnecessary blockers"), chose both a sweep
for further gaps and a consolidation followed by a freeze, and approved the
sweep's findings and this removal list before the walk (2026-12-04: "Go
(Recommended)"). At the walk the operator chose that a command reaches them
only for an act the floor holds, changing their amendment 3 answer
"Refusal shown or sent back" (2026-12-04: "Only acts that are yours
(Recommended)", over keeping that answer and over no commands at all). On
who brings a signed spec branch up to date with main they asked for the
cases that refuse in place of a list of what passes ("I think it would be
easier to narrow down when it's not allowed instead of a whitelist"), asked
what closing the dropped-change case would cost ("How bad would be to
support the slip?"), and, shown both checks run on the 2026-12-04 history,
chose the one that passes it ("History check (Recommended)", over the
three-way merge check and over no third case). On when the hand-over
clauses of item 6 go, they chose sign-off with one rule in their place
("At sign-off, one rule (Recommended)", over waiting for the code and over
no replacing rule). On how strictly a new rule says what it replaces, they
chose the declaration ("Name it or say 'nothing' (Recommended)", over
refusing a rule that replaces nothing and over no check), having asked
whether it reaches rules that become code; it does not (REQ-A1.11: the
rule stores only, rules moved into code retiring by this list). Items 10
to 16 are the operator's direction through the hub before sign-off
(2026-12-04: "both, with the stopgap starting tomorrow morning", to the
hub's proposal that every message be captured at arrival and an item close
only once its outcome is seen; then "I'm still worried the amendment won't
be complete again", on which the hub added the worker's word, the dated
commitment and the corrected result). On what counts as the operator
having seen an outcome (item 10), they chose their next message or
selection after the core shows it as an item of its own, with no separate
acknowledgement (hub, 2026-12-04: "1", the option "Accept that definition
(Recommended)", over "Require an explicit acknowledgement on each item").
On a short message that needs several things done, where one part can be
reported and the request close once they have seen it, they accepted the
miss with their words shown beside the outcome and no new rule (hub,
2026-12-04: "Known miss, words shown (Recommended)", over a wording check
and over confirming every closing). After their sign-off a lens pass over
the ledger's text found eight points that changed meaning, put to them
with a proposal on each: one push for each overdue request, as signed; a
request shown and not yet seen still overdue; one window for every kind
of request; a peer's message closed on an answer or a reason; a launch
refused for a record the store does not hold; the outcome of a retired
worker's ask shown in its owner's session; who sorts a later message and
which messages block a close; and quoted words carrying no answer or
approval. They took all eight as proposed (hub, 2026-12-04: "Accept all
eight (Recommended)"). The sixth said only where a retired worker's
outcome is shown; who then holds the ask was an extension, put to them as
its own point: when the worker holding a request retires, its owning
mission control takes the request over, sorts their later messages into
it and closes it, their messages from before the takeover do not block
the close, and a mission control that hands over passes the request to
its successor. They accepted it (hub, 2026-12-04: "Accept
(Recommended)").
An amendment is declared by the operator, so the freeze is theirs to keep
or lift.

### D-48: A slice's window keys on its own code and rules, not on the build (N, the operator's answer at amendment 7; says what D-33's changed check is)

**Decision:** The version a slice's shadow record judges is a digest over
the slice's own code, together with the digest of the rules it reads where
it reads any (REQ-H1.11). A release that leaves both alone is the same
check: its window carries on and its switch stays as it was. A change to
either is D-33's changed check.

- *Its own code.* The registration (`liveswitch.Slice`, which gains the
  field) names the slice's package. The digest covers every file directly in
  that package's directory except `*_test.go` files and `testdata/`, whatever
  their build constraints, taken as each file's name relative to the package
  and its bytes, in sorted order, so builds from different checkouts and for
  different platforms agree.
- *Derived by every build.* The package embeds its own files and exports
  their digest, so release, development and test builds all carry it with no
  generate step and nothing to keep by hand.
- *The question check* registers its own package, `core/internal/question`.
  The rule block it reads is covered by its rules' digest; the parser that
  reads it is not counted.
- *Not counted:* code the slice imports, code that calls it (the hook that
  feeds it questions), and the Go toolchain. A change there that should
  restart a trial does so through the operator's return to the trial
  (REQ-H1.5), or by moving that code into the slice's own package.
- *The switch-over.* The first release carrying it records each slice's
  version in the new form, so a window open then restarts. As at any
  upgrade (the live-switch doc), it keeps restarting while sessions of the
  earlier release still observe it, and settles once they end, after which
  the check needs a full clean window. No one-time code carries it over.

**Alternatives considered:**
- The executable's build, as Task 5.1 built it. Rejected because: releases
  come about as often as the question check's window is long (REQ-H1.5), so
  it may never close, and a release that leaves the check alone restarts it.
- The slice's files plus every package of this module they import. Rejected
  because: the question check imports none today, so it adds nothing yet,
  and a later slice built on shared packages (the store, the call parser)
  would restart on most releases, the cost the operator turned down.
- A version the slice declares by hand, bumped when its behaviour changes,
  with a check that its files never change without a bump. Rejected
  because: it saves a restart only on an edit that changes nothing, such as
  a comment, at the price of a judgment a session can get wrong, and its own
  check is the digest again.
- A digest of the compiled package. Rejected because: compiled output
  changes with the Go toolchain, the platform and the build flags, so a
  toolchain bump restarts every window, and a built executable carries no
  per-package object code to hash.

**Chosen because:** the operator chose it ("Only its own code
(Recommended)", through the hub, 2026-12-18), and a source digest computed
at build cannot drift from the files it covers and changes only when the
slice does. At the walk the operator confirmed it over the other three
("A: fingerprint of its own source (Recommended)"), kept the hook that feeds
the check out of it ("No, hook doesn't count (Recommended)"), and accepted
the restart at the switch-over over one-time carry-over code (hub,
2026-12-18). The embedding and the file rule came from the walk's lens
review; so did the switch-over's upgrade overlap, which the operator was
shown as a change from that answer and accepted at sign-off ("Sign off
(Recommended)", hub, 2026-12-18).

**Superseded-by: D-50** (2026-12-22) — scoped to the code that judges a
window's differences, which a window now keys on, and to an unclean window,
which a changed check now ends.

### D-49: A window counts the differences the check could judge and the slice did not intend (N, amendment 8; supersedes D-25 in part)

**Decision:** REQ-H1.14 says what spoils a window. Three kinds of marked
input leave the count and stay in the log, each on a condition that keeps it
from hiding a real one.

- *Unread calls, for the sandbox profile only.* The floor answers "cannot
  tell" for a call whose act it cannot work out. That is the right answer
  for the floor and no evidence against the profile, whose boundary is the
  operating system's whatever the command text says (D-5). The engine keeps
  the old rule: it decides through the floor, so an unread call it allows is
  its own defect.
- *The safeguards on that.* On its own the rule would let a trial pass with
  most of its hard cases never judged: most marks of the first sandbox window
  were unread calls. So the reader first learns the commonest shapes (Task
  7.2), and the window then passes only with the unread share at or under a
  limit, a random sample of the unread calls read, and the real sandbox shown
  to refuse the writes it should on that host. The sample's default is 60:
  when no call in 60 is a floor act, fewer than 5 in 100 of the unread ones
  are, with 95 in 100 confidence. It is drawn once, so a bad draw is never
  drawn again. Another session reads it, and the few calls that reader cannot
  judge go to the operator (their choice): an unclear call is no proof of a
  fault, and someone still has to decide. Until approval records are live the
  operator's rulings sit in a file only their merge changes, which the core
  reads from the forge, so no local edit can pass one off. A call's text is
  kept, its secrets masked as the decision log masks them, until its window's
  review is recorded and every call sent to the operator is ruled on, or the
  window ends; the draw, the review and the sandbox run are kept with the
  window. It can miss a rare one, which the limit and the proof on the host
  are there for. The limit is 5 unread calls in 100 allowed ones, the
  operator's choice: an estimate, not a measured safe number, since how many
  of the unread shapes can be read is not yet known. It and the sample's size
  are read from the installed release's own defaults, so changing either takes
  a change the operator merges.
- *Stopped acts, for the sandbox profile only.* A trial runs with no sandbox,
  so "the sandbox would have stopped it" is a forecast. It counts as a stop
  only once a run under the real sandbox has shown that rule stopping that
  act; a guard's stop counts on the guard's own logged refusal, the guards
  deciding in front of the profile until the engine is live (REQ-D1.13),
  whose own window then has to show it holds the same acts.
- *Intended differences, for a slice that replaces a path.* Some slices exist
  to answer differently, so an equal-on-every-input rule can never pass them.
  The list sits in the slice's package, so changing it is a changed check and
  restarts the trial (D-50).
- *What the lists hold.* For the step machine (Task 11.2): a completion it
  refuses for a step with no record, for a last pass that applied a change,
  or for a correction (supersede) record in the run, which it holds none of
  because it takes no time from a caller (REQ-C1.2); with that record left
  out, the run must agree or differ only by another entry. For the review
  loop (Task 14.2): a later pass's fix outside the files the narrowed review
  would have looked at (REQ-G1.1), and a review recorded after it was done.
  The first of these leaves the trial's `scope` field unable to spoil it, so
  the go-live report shows every such fix: each is a defect the narrower
  review would have missed, the price of narrowing.
- *A review recorded late* is recognised by its first pass: begun past the
  budget (REQ-G1.2), on a head that had moved since the loop started,
  changing nothing, and over within 5 seconds. First passes stored so far
  ended within a second, or took more than 25. A loop that misses any of
  these may be a slow review, and counts, by the operator's choice: the trial
  then waits for a changed check or an early go-live. For a loop set aside as
  late the trial says nothing of where the new rule would have stopped.

**Alternatives considered:**
- Count every mark, as REQ-H1.5 did. Rejected because: in the first sandbox
  window most sessions made a mark within the first day, so it cannot close
  clean while sessions work normally.
- Leave unread calls out with no safeguard. Rejected because: a pass would
  then say nothing about them.
- The sample with no limit and no proof on the host, as first drafted.
  Rejected because: the operator chose all three.
- Take the profile's own word that it would stop an act. Rejected because: a
  rule that does not hold on a real host would then be found only live.
- Count floor acts the sandbox stops. Rejected because: an ordinary reply on
  a review thread is one, so normal work spoils every window.
- Let the go-live task set intended differences aside case by case. Rejected
  because: the exception would be a session's to draw.
- Count both bookkeeping cases, or the late review alone. Rejected because:
  one such record fails a whole trial while the new path does what it was
  built to do.

**Chosen because:** every mark stays in the log, only what a named condition
covers leaves the count, and normal work can close a window.

**Superseded-by: D-55** (2026-12-25), in part: scoped to when the step machine's
refusal for a last pass that applied a change is excused, and to a completion
whose loop record cannot be read.

### D-50: A changed check ends an unclean window too, and the old result stays in view (N, amendment 8; supersedes D-48 in part)

**Decision:** Until now only the operator could restart an unclean trial, on
an approval record. REQ-H1.13 removes that approval and puts the operator's
merge of the change in its place: any change to the check, a comment
included, ends an unclean window. The operator's own return to the trial
(REQ-H1.12) stays.

*What the check is.* D-48 keys a window on the slice's own package and rules.
The code that decides whether an input is a difference can sit elsewhere (for
the sandbox profile, the floor and the hook), so correcting it would restart
nothing. The registration therefore names those packages as well, and a
window, though not a live switch, keys on them. They are, for the sandbox
profile and the engine, the floor, the hook, and the packages the floor reads
a call, a credential's place and a token's shape with (`call`, `credsrc`,
`redact`); for the question check none, the operator having left the hook that
feeds it out (D-48); for a slice that replaces a path, whatever package its
comparison sits in outside its own. Code that only hands a slice its inputs
stays uncounted, as D-48 decided. While that code changes often, a window
restarts often and may be slow to close.

*What stands against changing a check to clear a bad trial.* Already in
place: a build that is not a release refuses the live store; an ended
window's rows stay in the store; a new window starts from nothing. Added
here: only the operator merges such a change, the registrations and the
mechanism that judges a window included, and the pull request is marked with
the window it ends; every window ended since the switch was last on is
shown, and again when the switch turns on; and the operator is told whenever
an unclean window ends. Sessions of two releases side by side can end each
other's windows; none closes until one release alone has run its full
length. Nothing judges whether a
change was made in good faith: that is the operator's to see at the merge.

**Alternatives considered:**
- Keep the operator's approval as the only way out. Rejected because: nothing
  writes an approval record until Task 13.1, so each unclean window waits
  for Tasks 10, 13 and 13.1 however soon its check is corrected.
- Restart on the slice's own package alone. Rejected because: a corrected
  floor or comparison would leave the window unclean, and the way round is a
  meaningless edit to the slice's package.
- Turn a live switch off on changed judging code as well. Rejected because:
  the judging code plays no part in a live decision of the profile, and each
  correction to the floor would take the sandbox away for a whole window.

**Chosen because:** a window judged by a check since found wrong says nothing
about the corrected one, in either direction.

### D-51: The bar on the core's go-live turn is split by slice (N, amendment 8)

**Decision:** One bar held the core's own turn back for every slice until the
findings recorded for Task 8.1 were settled. That made two circles: Tasks 7.1
and 13.1 go live through that turn, and Task 8.1 waits for both. REQ-H1.15
splits it: a named slice may be judged once the installed release holds the
fixes that slice needs, listed in its go-live task's parked entry, and the
engine stays held by a hold in its registration, in place of an
instruction. Every turn names its slice, so no turn passes a slice's own
list by. Task 8.1 settles its findings by
its own changes and needs no turn to do so, so the engine's hold closes no
circle.

**Alternatives considered:**
- Keep one bar. Rejected because: it can never lift while Task 8.1 waits on
  tasks that need it lifted.
- Take Tasks 7.1 and 13.1 out of Task 8.1's Dependencies. Rejected because:
  the engine would go live with no sandbox proven and with no way to write
  the record that throws its kill switch (D-25).
- Lift the bar whole. Rejected because: the engine's findings are not
  settled.

**Chosen because:** the findings fall in two groups, and only one of them
concerns every slice.

### D-52: A launch says what it is for, and signed work starts one way (N, amendment 9; extends D-44's launch check)

**Decision:** Nothing in the code ties a launch to a goal or to a signed plan,
so a mission control can work from a list of its own while the plans wait.
Three rules close that, each held to D-45's test.

1. *The launch check also reads the purpose* (REQ-G1.16), in the same refusal
   as the usage ladder, the host-wide bound and the landing hold. A stated
   reason always satisfies it, since the operator asked for a goal or a reason,
   and one that is written down can be read later. So an urgent fix needs no
   exemption, and never waits on a list that cannot be read. A reason's words
   stay on the host where they were given.
2. *A signed task starts only through `/orchestrate`* (REQ-G1.17), since that
   is where the sign-off, dependency and one-worker checks are made. Work that
   is no task of a signed plan is not covered. A launch onto a pull request
   already open is let through, and the ready flip judges that pull request.
   The proof is the core's own dispatch record, written when those checks pass;
   the tasks in flight when the rule turns on are recorded without them. A
   branch or a name can be made by hand.
3. *Work under another name* (REQ-G1.18) is judged at the ready flip by the
   task the pull request itself claims. One that claims no unfinished signed
   task, but changes a file such a task will deliver, is listed as a suspect
   and never held.

**What was tested.** The direction weighed first was to refuse, at readiness, a
pull request from outside `/orchestrate` that changes a file an unfinished
signed task lists as a deliverable. `scripts/spec-drift-check.sh` makes that
link today, for tasks finished or not, and accepts a reason in the description
or a trailer naming the task. Run over the last 200 merged pull requests
(Sources), it does not hold as a refusal:

- *False refusals.* Of 132 pull requests from outside `/orchestrate` that
  changed more than specs, up to 92 change a file some unfinished signed task
  lists. Fixes to shared scripts, the defaults file and the docs are most of
  the work.
- *A reason is already routine.* 96 of the 132 carry the line that check asks
  for. One more reason of the same kind would be written the same way.
- *It misses real cases.* Four of the 132 say they built a signed task, from a
  branch `/orchestrate` had not made. Two of those were this bundle's Tasks
  5.1 and 7, which list no file, so the link says nothing about them. It
  reaches only a task that names files: 111 of the 171 tasks with no merge
  found, and Tasks 13 and 15 alone among this bundle's unfinished ones.

Judging by the claim holds only a pull request that says it did signed work.
That includes a fix that names an unfinished task only to satisfy the drift
check. Work that hides its claim is not held. The changed files cannot refuse
it, but they can point at it, so the operator chose to list it
(`kickoff-brief.md`, amendment 9). The list will be long: 84 of 200 merged pull
requests would have been on it, about 19 a week (Sources). The 92 above were
judged by the plans as they stood on the day of measuring, these by the plans
just before each merge. The list is blind to a task that names no file, or only
a folder.

**At the launch** nothing reliable was found for relabelled work. A launch that
names the task in its scope, or in the opening line of its brief or a flight's
ask, is refused (REQ-G1.17). One that does not looks like any other fix.

**What still gets past.** Stated, with no mechanism invented:

- a goal or a reason that is untrue, or a goal a mission control wrote into
  the list itself;
- a purpose carried over to a relaunch, a child session or a pull request's
  later rounds after the work has changed;
- signed work that claims no task, or drops the claim once held: it is listed
  where it changes a file its task names, perhaps only after the merge;
- a launch whose served record (REQ-E1.19) names the task while its scope and
  opening line do not: the record is not read;
- work on one signed task in a pull request that claims another, dispatched
  one, which is neither held nor listed;
- a pull request that changes only specs and claims a task `/orchestrate` did
  not start, which is neither held nor listed;
- signed work that claims its task only after the ready flip, or openly while
  REQ-G1.17's switch is off, which is neither held nor listed;
- a task launched onto a pull request opened for it by hand, up to the ready
  flip;
- a task branch made by hand before the rule turned on, recorded as dispatched
  with the tasks then in flight;
- a live session told to take on other work, or its subagent, neither being a
  launch;
- a session started by calling a launch primitive directly, by a person by
  hand, or on a host that does not run the core.

**Cost and what it removes** (D-45). Cost: a list the operator keeps, a goal or
reason on each launch, two refusals, a dispatch verb and its record, one
readiness condition, one status verb with its list of suspects, and one new act
of the operator's, approving a pull request that did signed work outside
`/orchestrate`. Removes: checking each launch against the goals by hand. How
often: four pull requests in the month measured say they did signed work that
way. Work that did not say so is not counted, so four is the least it can be.

**Tasks of their own.** Amendment 6's draft already takes Task 15 from three
days to five, and the dispatch verb and the readiness condition are not in its
surface. Task 15.2 builds the launch rules and Task 15.3 the ready flip. Each
rule replaces no path, and sits in a package of its own, so merging one ends
neither the launch check's window nor readiness's (REQ-H1.13).

**Alternatives considered:**
- Refuse on any changed file a signed task lists. Rejected because: of the
  measurement above. The same comparison makes the list of suspects.
- Narrow that to files the pull request creates, or to over half of a task's
  listed files. Rejected because: the first flags three, all fixes that
  existed before an amendment wrote them into a plan; the second flags 37.
- Ask at the launch how the work differs from the goal's startable tasks.
  Rejected because: a signed task can nearly always start, so it would be
  asked nearly every time and answered by rote, and giving a reason in place
  of a goal skips it.
- Search the brief at launch for a signed task's name or files. Rejected
  because: ordinary fixes and reviews name tasks too, and leaving the name
  out passes it.
- Accept a recorded reason at the ready flip in place of the operator's
  approval. Rejected because: the session that did the work would write it,
  and at about four cases a month the approval costs the operator little.
- Hold every launch outside the plans while a signed task could start.
  Rejected because: it would hold most fixes.
- A closed list of reasons (a red default branch, a fault, something a goal
  waits on). Rejected because: work that fits none would be given the nearest
  name.
- Show the figures as a panel line. Rejected because: the panel's signed rules
  leave counts out (REQ-C1.9, Task 13.3), and the verb gives them on request.

**Chosen because:** the operator asked for it (Sources), and each rule uses a
fact the core holds or a claim the work itself makes. Where the walk put a
choice to the operator, this text holds their answer; `kickoff-brief.md`,
amendment 9, names the choices that were the drafter's.

### D-53: Two CI checks apply when they merge (N, amendment 10; supersedes D-25 in part)

**Decision:** Two of Task 15's mechanisms carry no live switch and apply from
the merge: the per-file test-time rule (REQ-G1.4, D-19) and the defaults check
(REQ-G1.6, D-17). The way back from either is a revert. Two facts set them
apart from what a live switch is for:

- They judge a change in the project's gate and nowhere else. No hook, core verb
  or launch calls them by itself, so no session's permission, launch or record
  turns on them; a session, or a review pass that runs the whole gate, meets them
  as one result in it, like any other check there.
- A live switch and its shadow window are kept in the store on the operator's
  machine, which a CI run does not have.

*Which of Task 15's rules replace no path.* The defaults check replaces none; it
is new, and covers the shipped defaults of the cost measures D-17 lists. Its
committed list names each of those measures with its settings, or says that it has
none yet; a setting added later joins the list in the change that adds it. The
test-time rule narrows one that exists (D-54). The landing hold replaces none
either, but it is one input of the launch admission check and starts with that
check's switch. The two checks decide nothing a session does, so they are no
slices, as Task 13.3 is none (REQ-G1.9): no window, no must-allow run and no
slice report is due for them. A test for each change they must let through
stands in for the trial. For example, a pull request that only rewords a comment
beside such a default passes the defaults check, and one that raises the default
and names, in the defaults file, the committed file that measures it passes too.
A citation that was there before counts again only where the change updates its
file.

Task 15's launch admission check and model tiers act on running sessions, so
they keep their switches, their windows and their go-live task. A later call to
either check from a hook, a verb or a launch is not covered here.

*Cost and what it removes* (D-45). Cost: neither check has a trial before it
counts, so a fault in one can fail pull requests, or let a slow file or an
unmeasured default through, until it is reverted. The defaults check judges the
settings on its list, and sees that a measurement is cited, not that its figures
support the value: that is for the review. Removes: two switches, two
windows and their part of Task 15.1.

**Alternatives considered:**
- A switch on each, off when merged, as D-25 has it. Rejected because: a CI run
  would need a way to read a switch kept on the operator's machine, built for
  two checks that a revert undoes.
- An exception for every check that runs only in CI. Rejected because: the
  operator was asked about these two, and an open rule would let a later check
  be called CI-only to skip its trial.

**Chosen because:** the operator, asked whether the two checks should apply as
soon as Task 15 merges, answered "Yes, when it merges (Recommended)" (hub
picklist, 2026-12-24).

### D-54: The changed-files rule holds on pull requests, guard-coverage's everywhere else (N, amendment 10; says where D-19 holds)

**Decision:** Two signed plans rule on a test file that takes too long.
guard-coverage REQ-E1.1 and D-8 (2026-07-17) fail any file at or over the limit.
REQ-G1.4 and D-19 (2026-11-28) fail a pull request only for a file it changed,
and retry and report the rest. Read together (REQ-G1.19):

| Where the gate runs | A slow file the change touched | A slow file it did not touch | The mean per file and the slowest shard |
| --- | --- | --- | --- |
| A pull request | fails | retried once, reported | fails |
| The default branch, or any other CI run | fails | fails | fails |

The retry runs one file and never the suite, so guard-coverage's rule that the
gate does not run the suite again stands. guard-coverage's own text takes a
pointer to REQ-G1.19 in an amendment of its own. Where a pull request's diff cannot
be read, nothing shows which files it touched, so every file counts as touched.

*Example.* A pull request edits a help text. On a slow runner a test file it never
touched takes 125 seconds against a limit of 120. The file is run once more and
named in the log, and the pull request passes. If the file is really slow, the
default branch's next run fails on it.

*Cost and what it removes* (D-45). Cost, the known limit: on a pull request a
slow file it did not change is only reported, so the default branch can fail on
it after the merge. A pull request that slows a test file without editing it, by
changing the script the file tests, is one way there. The job that makes the retry
needs the history back to the merge base, and what a test file needs to run. A
slow runner can fail the default branch as well. Removes: pull requests failed
by the per-file limit for a file they did not touch, where the diff can be read.

**Alternatives considered:**
- The changed-files rule everywhere, so that a slow file nobody edited is only
  ever reported. Rejected because: a file can then grow past the limit for good,
  the growth guard-coverage's gate exists to stop.
- guard-coverage's rule everywhere, as if REQ-G1.4 had not been signed. Rejected
  because: D-19 was signed later to stop pull requests failing for a file they
  did not touch, each costing a CI round.
- Count a test file as touched when the script it tests changed. Rejected
  because: it needs a kept map from scripts to test files, one more thing to go
  stale.

**Chosen because:** REQ-G1.4 speaks of a pull request and of nothing else, so
this keeps it as written, and narrows guard-coverage's rule there alone.

### D-55: What the last review pass is, and what the step machine's trial counts (N, amendment 10; extends D-11, supersedes D-49 in part)

**Decision:** REQ-C1.4 has a convergence wait for a last review pass that applied
nothing. Two points say what that pass is (REQ-C1.14), and two what the trial
makes of a refusal (REQ-H1.17).

1. *A commit after the last pass, inside the same step, counts as a change.* The
   review loop's new rule takes a commit made since a pass ended into a further
   pass too. *Example:* the third pass finds nothing, and the session then commits
   a note before the step ends. One more pass reads the note, and then the point
   completes. Where the review loop's new rule is live and the loop still open,
   that pass's record takes the note in, so one more follows it. A commit made after the step ended is outside this rule.
2. *Only a review that ran to its end decides.* *Example:* the first reviewer's
   last pass fixes a line. A second reviewer is not installed and is recorded as
   skipped. The skip reviewed nothing, so the first reviewer's pass still decides,
   and the point waits for one more. A reviewer stopped by a usage limit, and a
   lint command that passes, change nothing here either where they leave the head
   as it was. A formatter run behind
   the review that commits a change does: the point waits for a review of it. So
   does a reviewer that fixed something and then failed, with no other review
   recorded. A review that keeps no loop record is judged by its recorded outcome.
   A review skipped on a resume, since the run before it recorded that review,
   counts as that record, and can take the further pass that record asks for. A list a halting step ended ends halted, whatever its
   reviews did.
3. *A completion the trial never compared clears nothing before it.* *Example:* a
   run records a step the machine refuses, then completes a point while the store
   is busy, so nothing is compared. The refusal counts with the run's next
   completion that is compared. The one passed over is tallied as uncounted, and a
   refusal of its own stays with it. A completion whose loop record cannot be
   read is passed over in the same way, unless the machine also refuses, there or
   at a step that counts with it, for a reason no entry lists.
4. *A refusal is excused only on what the records show.* A step's outcome says
   whether the whole step moved the head, not which pass did. *Example:* two
   reviews are both recorded as "applied". One fixed a line in its first pass and
   found nothing in its second, the other fixed a line in its last. Only the
   loop's record tells them apart, and by REQ-H1.14 an input an entry cannot tell
   from its near miss is a difference. So the shipped `polish` and `self-review`
   skills each keep a loop record, a review that makes a single pass keeping a loop
   of one. Such a loop is no input of the review loop's own trial, since that rule
   never decides where it stops.

*Cost and what it removes* (D-45). Cost:

- one more pass, or two, where a session commits after its last one, and one
  where the last pass of the review that decides applied a change. That pass reads the whole branch, unless the
  review loop's new rule is live and the same loop is still running;
- a commit made between two steps, or after the last one, asks for no further
  pass, so a point can complete with it unread by its reviews;
- a point where no review ran to its end, and none moved the head, waits only
  for its records, so it can complete with no finished review;
- a loop record that cannot be read, and may be the deciding review's, has the
  completion refused once the machine decides; its trial only tallies it, save
  where the machine also refuses for a reason no entry lists;
- a record of which completions were compared, and a loop record in one more
  skill;
- a trial that is unclean once the review that decides, a project's own reviewer
  included, has no loop record and is recorded as applied, with no step behind it
  that moved the head.

Removes: the step's outcome as a ground for excusing a refusal.

**Alternatives considered:**
- Accept a commit after the last pass, or only one that touches nothing but
  observation records. Rejected because: the first completes a point on a commit
  of the review's own step that no pass read, and the second adds a list of paths
  to keep for one saved pass.
- Let every recorded step count as a review step, or only one a review loop ran
  in. Rejected because: under the first a skipped step can complete the point, and
  under the second a prompt step that reviews never counts.
- Mark review steps in the step catalog. Rejected because: a missing mark would
  silently leave a review out, and the kind is already recorded. The price is that
  a skill or prompt step that reviews nothing counts as a review.
- Let an uncompared completion clear what came before it. Rejected because: the
  refusal would then be counted with no completion of the run.
- Keep a window open while any completion is uncompared. Rejected because: a
  single busy store would hold the trial for good.
- Excuse a refusal on the step's outcome alone, or leave it uncounted and only
  shown. Rejected because: the first cannot tell the two reviews of the example
  apart, and the second lets the trial close with the question open.

**Chosen because:** in most cases the reading picked asks for one more review, or
counts one more input, which a later pass or a longer trial can put right. Where
it does not, as for a commit outside a step or a step that reviews nothing, the
rule stays one the step records decide.

## Cross-cutting concerns

- **Decision domains crossed:** data storage (D-2, D-15), queues and async
  work (D-9), API surface (D-6), authorization (D-4, D-5, D-7, D-8), secrets
  and configuration (D-5 credential custody, REQ-C1.8), concurrency (D-3 single
  writer, D-13), observability (D-4 decision log, REQ-G1.9), deploy and
  migration (D-14), dependency adoption (D-2: Go toolchain for builds, SQLite,
  mvdan/sh, each through the dependency-adoption checklist in Task 1),
  versioning (D-2 release assets), existing-seam reuse (D-16: the overlay,
  config-knob, rule-doc, execution-backend and notification seams are reused;
  the store is minted, its nearest seam being the machine-local state home,
  which it lives in).
- **Bounds and timers:** every bound this bundle names without a value
  (delivery latency, escalation timer, review round cap and wall-clock
  budget, prompt-cache lifetime, replay window, write-lock timeout, hook time
  limit, retention) is a config setting; the task that delivers it sets the
  default, cites the measurement or source behind it, and its Done-when
  fixture runs against the configured value.
- **Data storage and lifecycle:** D-23 decides migration, backup, retention,
  version matching, writer concurrency, caller identity, redaction and the
  hook time limit.
- **Security posture:** every task touching the engine, verbs, sandbox profile
  or parser gets the write-time security pass for authorization, subprocess
  construction and path handling.
