# Core rewrite — Requirements

**Status:** Ready
**Last reviewed:** 2026-12-25
**Format-version:** 2
**Execution:** derived — see the status render

## Goal

planwright's pipeline works only as well as its agents remember their
instructions. Pipeline state, gates, the verification cadence, step records,
readiness and handovers are kept by sessions following prose, and the shell
guards meant to hold the line try to prove a raw command string safe by
enumerating its spellings. At today's scale that design fails the same few
ways over and over. Workers record steps they did not run and times they did
not observe, and only mission control's vetting catches it: seven records on
one pull request were sent back for it. A guard closes one spelling and the
next review round finds another: about twenty push-guard bypasses across one
guard's review rounds, and two more on 2026-11-27 that reached main without a
prompt. Every command a guard cannot prove becomes a permission prompt that a
model session answers between its other work, which made approval waits the
largest single bottleneck on 2026-11-26. The operator named the cause: the
revamp is "rewriting the core and actually make things work mechanically"
(Sources).

This spec rewrites the core so that the pipeline's mechanics are **enforced by
code, not by instructions**. A deterministic core holds the pipeline state in
a store of its own and moves it only through a state machine whose verbs
refuse a wrong transition. A worker cannot record a step it did not run, a
time it did not observe, a convergence that did not converge, or a readiness
the store does not show. The guard model stops deciding safety from command
text: the operating system confines local work, a small set of typed verbs
carries every outward act and validates it on its arguments, a real shell
parser fails closed on anything it cannot read literally, and only
irreversible or outward acts are hard-blocked, four kinds of act forming a
floor no policy can allow and every other human gate held by a named
mechanism.
Approvals become records and decisions made in code. A prompt that still needs
a person reaches its owner within seconds, and a relayed operator go is a
record the core acts on, not prose a model must carry past the classifier.
The cost and throughput measures the operator asked for (review sized to the
diff, PR-Agent spend, fewer CI rounds, fewer handovers, the usage ladder and
model tiers) land as mechanisms of the same core rather than as more rules.

The deliverable is a framework-core capability with one doctrine line beneath
it (D-1): every rule the pipeline depends on has a code home that refuses its
violation, and a rule an agent must remember is a defect to close. It lands in
slices, each run in shadow beside today's shell path before it decides
anything live, with the human gates fixed as a must-never-allow set from the
first slice (D-14). It supersedes the control-plane spec and universal-binary's
unbuilt verdict and migration tasks, and replaces worker-permission-ergonomics'
guard mechanism while keeping its outcomes (D-16).

## Scope

### In scope

- The core program: one prebuilt `planwright` executable with an embedded
  store, its delivery to adopters with no toolchain, the shims that keep every
  shell entry point a skill calls, and a direct mode that needs no service
  alongside an opt-in service mode.
- The pipeline state machine: units, points, steps and their records, stamped
  by the core's own clock and git reads; readiness and the step audit computed
  from the store; point completion refused while a step lacks its record;
  handovers generated from the store.
- The guard model: the decision engine at the PreToolUse hook in every session
  type, the OS sandbox profile for workers and mission control, typed verbs
  for outward acts, the fail-closed parser tier, the floor's acts as settings
  deny and ask rules, and retirement of the enumerate-the-spellings shell
  guards once the replacement has held in shadow.
- The approval flow: the routine classes (read-only and own-branch work) as
  policy data,
  prompts stored whole and delivered to their owner with redelivery and an
  escalation timer, approvals and relayed operator goes as records, and the
  request ledger and event dedupe carried from control-plane.
- Process lifecycle in the core: one sessions table, a supervisor that owns
  each worker's pipes and process group, reaping, restart onto a new install,
  and recovery that keeps a worker's owner.
- What keeps mission control from turning the operator into its worker: a
  successor brief built from the store alone, peer traffic that never wakes
  the session the operator works in, a worker's result kept until its owner
  has read it, a refused core verb recorded and raised by the core, every
  long-lived process recorded with the version it runs, and rules that carry
  a review date.
- Cost and throughput mechanisms: review passes sized to the diff and stopped
  mechanically, PR-Agent once per final head, CI rounds cut by judging only
  what a pull request touches, fewer and cheaper handovers, the usage ladder
  failing closed, and model tiers resolved per step.
- The supersession bookkeeping for the bundles this spec replaces or amends.

### Out of scope

- Changing what the human gates are. The list stays human-gates' own; this
  spec only makes it mechanical.
- Merging, signing off, marking a pull request ready by any path other than
  the ones human-gates already allows, or sending a message to a person
  without the operator's yes.
- The shared knowledge base and search receipt (hub follow-up f-50) and the
  two-surface mission-control mod redesign (f-41, item 1): separate concerns
  with their own seeds, deferred in `tasks.md`. The panel's status lines,
  written from the store (REQ-C1.9), are in scope; its look is not.
- A network listener on any host, a queue or database server (Redis,
  Postgres, NATS), and the Agent SDK as a runtime (D-2, D-13).
- Cross-host transport beyond today's SSH rung (deferred, D-21).
- Machine setup on any host (the sandbox packages, a service unit): those are
  operator-approved dotfiles changes routed by mission control, never a task
  of this bundle (D-22).
- Employer data of any kind: only generic lessons reach this bundle.

## REQ-A — Mechanical enforcement

- **REQ-A1.1** Every rule the pipeline depends on for correctness (an order of
  steps, a gate, a record's truth, a readiness condition, a lifecycle
  transition, a limit) SHALL have a code home that refuses its violation, and
  no such rule SHALL depend on an agent remembering an instruction. A rule
  that is still prose SHALL be recorded as an open gap naming its intended
  code home, never treated as enforced.
  *(Cites: D-1; the operator's revamp words (Sources).)*
- **REQ-A1.2** A prose rule SHALL retire only when its code home's tests have
  landed and a fixture proves the code refuses what the rule forbade; until
  then the prose rule stands beside the code.
  *(Cites: D-1, D-16; control-plane REQ-A1.4 (Sources).)*
- **REQ-A1.3** Failure SHALL be asymmetric: an unreadable, unknown-format or
  ambiguous input to an allow, admission, record or readiness decision SHALL
  refuse or defer it, never allow it, and an unreadable input to an event
  dedupe SHALL deliver the event, never drop it.
  *(Cites: D-4; control-plane REQ-A1.3 (Sources).)*
- **REQ-A1.4** The human gates SHALL stay human: no code in this spec
  performs an act the human-gates list names as a human gate, or a ready flip
  or merge outside the policy human-gates sets for it, on its own authority.
  Such an act proceeds only on an operator approval record (REQ-E1.5), and
  only where human-gates lets the operator's yes authorize it. The decision
  engine's floor (REQ-D1.2) holds every act of that list, read from
  human-gates rather than copied, so that no policy layer can allow one.
  *(Cites: D-4; human-gates REQ-A1.1, REQ-A1.2, REQ-C1.1 (Sources).)*
  *(Amended at kickoff 2026-11-28: the floor cites the whole human-gates list,
  and the approval-record path is named.)*
  **Superseded-by: REQ-A1.6** (2026-12-01) — the floor holds four kinds of
  act, not every act of the human-gates list.
- **REQ-A1.6** (supersedes REQ-A1.4) The human gates SHALL stay human: no
  code in this spec performs an act the human-gates list names as a human
  gate, or a ready flip or merge outside the policy human-gates sets for it,
  on its own authority. Such an act proceeds only on an operator approval
  record (REQ-E1.5), and only where human-gates lets the operator's yes
  authorize it. The decision engine's floor (REQ-D1.10) holds the four kinds
  of act no policy layer can allow; every other human gate is held by a named
  mechanism (REQ-D1.14), never by an agent's instruction.
  *(Cites: D-24; human-gates REQ-A1.1, REQ-A1.2, REQ-C1.1 (Sources); the
  operator's direction, hub rule r-135 (Sources).)*
- **REQ-A1.5** planwright's doctrine SHALL carry the mechanical-enforcement
  line as a rule doc of its own, and the spec-draft design phase and the
  kickoff lens pass SHALL flag a requirement whose only enforcement is an
  instruction.
  *(Cites: D-1.)*
- **REQ-A1.7** Every rule of planwright's operator-facing doctrine (the
  interaction-style, tower-comms and human-gates rule docs) SHALL be listed
  with its code home or, where it has none, as an open gap naming its intended
  code home, by the enforcement lens or a form of it that reads a rule doc.
  *(Cites: D-33; REQ-A1.1.)*
- **REQ-A1.8** Tests of time-dependent behaviour SHALL read time from a fake,
  settable clock the core's code takes as its time source, and a check SHALL
  fail any test that reads the real clock.
  *(Cites: D-34, D-10.)*
- **REQ-A1.9** A CI workflow step's command block SHALL call a script under
  `scripts/` and hold no `if`, `case`, `for` or `while`, and a check SHALL fail
  a step the pull request touches that does.
  *(Cites: D-34, D-19.)*
- **REQ-A1.10** A rule added to a program's rule store, or superseding one
  there, SHALL carry either a review date or the mark standing, and the
  verbs that add or supersede a rule SHALL refuse one with neither; there is
  no default. The mark and the date SHALL be part of the rule's text export
  (REQ-B1.6). A rule past its review date SHALL stay in force, SHALL be
  marked as past it in the handover brief (REQ-C1.10) and SHALL be printed
  by the doctor. A rule the store's migration brings in with neither SHALL
  be marked undeclared by the migration and printed by the doctor as such.
  *(Cites: D-43; REQ-A1.1; hub rules r-83 and r-143 (Sources).)*
  **Superseded-by: REQ-A1.11** (2026-12-04) — a rule also says what it
  replaces, or that it replaces nothing.
- **REQ-A1.11** (supersedes REQ-A1.10) A rule added to a program's rule
  store, or superseding one there, SHALL carry either a review date or the
  mark standing, and SHALL declare what it replaces: the id of a rule in
  force in that store, which the call thereby retires, or the word nothing.
  A superseding rule's declaration is the rule it supersedes, and it takes
  no other. The verbs that add or supersede a rule SHALL refuse one with
  neither a date nor standing, an added one with no declaration, and one
  declaring a rule that is not in force in that store; there is no default
  for either. The mark,
  the date and the declaration SHALL be part of the rule's text export
  (REQ-B1.6). A rule past its review date SHALL stay in force, SHALL be
  marked as past it in the handover brief (REQ-C1.10) and SHALL be printed
  by the doctor, which SHALL also print how many rules in force declare
  nothing. A rule the store's migration brings in SHALL be marked
  undeclared for whichever of the two it lacks, its earlier replaces field
  not counting as a declaration, SHALL be printed by the doctor as such and
  SHALL NOT be counted as declaring nothing.
  This covers the rules in the programs' rule stores only: a rule this
  bundle moves into code is retired by the removal list that names it
  (D-45). What a check added to the code removes, whether a declared rule
  is of the same kind as the one replacing it, and a note a session keeps
  outside the store, are outside what the verbs can judge (open gaps,
  D-45).
  *(Cites: D-45, D-43; REQ-A1.1; hub rules r-83 and r-143 (Sources).)*

## REQ-B — The core program and store

- **REQ-B1.1** The core SHALL ship as one prebuilt `planwright` executable for
  every platform of universal-binary's CI platform matrix, and installing or
  running planwright SHALL NOT require a compiler, interpreter or package
  manager on the adopter's machine beyond the POSIX shell, git and gh that
  universal-binary REQ-B1.1 already permits (the shims are POSIX shell).
  *(Cites: D-2; universal-binary REQ-B1.1 (Sources).)*
- **REQ-B1.2** The executable SHALL embed its store (SQLite in write-ahead-log
  mode) and SHALL NOT depend on a database, queue or message server.
  *(Cites: D-2; the core-substrate research report (Sources).)*
- **REQ-B1.3** The same executable and the same store SHALL run in two modes:
  direct (no service; each call opens the store) and service (a per-user
  daemon). Decisions SHALL be identical in both; a mode changes only liveness
  (delivery latency, restart, timers).
  *(Cites: D-3.)*
- **REQ-B1.4** Service mode SHALL be switched on per host only by a recorded
  operator yes (a capability row with the operator's words and time), and the
  doctor SHALL print each host's capabilities and what it lacks. Nothing SHALL
  install or enable itself.
  *(Cites: D-3, D-22.)*
- **REQ-B1.5** Every `scripts/<name>.sh` entry point a skill, hook or adopter
  calls by path SHALL keep working as a thin shim onto the executable until a
  human-directed removal, and a skill SHALL reach the core by one stable
  command name, never a versioned path.
  *(Cites: D-2, D-14; the work-machine lessons (Sources).)*
- **REQ-B1.6** The store SHALL hold only state that is rebuildable or exported:
  work products (rules, follow-ups, decisions, the request ledger, approval
  records and host capability rows) SHALL be exported to their text forms on
  change, and the decision log SHALL be written as an append-only log file
  the store indexes, so nothing is trapped in the database.
  *(Cites: D-15; storage-classes doctrine (Sources).)*
- **REQ-B1.7** The delivered executable SHALL be verified before first use
  against the checksum pin committed in the repository and the release's
  provenance attestation, never against a checksum fetched beside the asset, and a failed verification SHALL refuse to run
  rather than fall back to an unverified copy.
  *(Cites: D-2; universal-binary Task 10 (Sources).)*
  **Superseded-by: REQ-B1.17** (2026-12-02) — a failed fetch or verification
  keeps the last verified copy running instead of refusing outright.
- **REQ-B1.17** (supersedes REQ-B1.7) The delivered executable SHALL be
  verified before first use against the checksum pin committed in the
  repository and the release's provenance attestation, never against a
  checksum fetched beside the asset, and a copy that fails verification SHALL
  never run. A fetch or verification that fails SHALL first be retried by the
  session-start fetch step itself (the shim's script, which needs no program),
  a configured number of times within a configured time bound,
  and when it still fails the last verified copy on the machine SHALL keep
  running, an older version included, with a warning at each session start
  naming the installed plugin's version and the running copy's. A newly
  fetched copy SHALL replace the verified one only after it verifies, so a
  failed update never removes the copy in use. REQ-B1.9's shim version check SHALL
  refuse an executable that is unverified or that the store's version rules
  refuse (an older executable never writes a newer store), and SHALL NOT
  refuse a verified copy for being older than the plugin.
  *(Cites: D-2, D-35; the operator's answers at amendment 2, 2026-12-02.)*
- **REQ-B1.18** With no verified copy of the executable on the machine, a hook
  SHALL block only when it is on the safety-hook list, a fixed list in the
  configuration defaults file naming the hooks that hold a gate on one of the
  floor's four kinds of act (REQ-D1.10); every other hook SHALL skip with a
  warning and let the call proceed. Whether a hook holds a safety gate SHALL
  be read from that list and never judged at run time, and a check SHALL fail
  when a hook that declares a floor-kind gate is missing from the list. "No
  verified copy" SHALL mean no executable carrying the marker the fetch writes
  once a copy verifies; an executable that carries it but fails to yield a
  decision (it crashes, cannot exec, or runs past its time limit) is
  REQ-B1.9's case, never a skip. The settings floor's deny and ask rules
  (REQ-D1.3) stay in force whenever a hook skips. A blocking message
  SHALL name one repair command, the one that fetches and verifies the
  executable again, and no other advice.
  *(Cites: D-35, D-4; the operator's answers at amendment 2, 2026-12-02.)*
- **REQ-B1.8** Every worker launch SHALL refuse bare mode explicitly, and every
  session the core starts SHALL check on its first tool call that the
  planwright PreToolUse hook ran, refusing to continue when it did not.
  *(Cites: D-20; the core-substrate research report (Sources).)*
- **REQ-B1.9** The store and executable SHALL follow D-23's upkeep rules:
  forward-only migrations after a snapshot, an older executable refusing to
  write a newer store, configured retention with each pruning recorded, a
  shim version check that fails closed, a direct-mode write lock whose timeout
  refuses or asks, caller identity taken from the harness, credentials
  redacted before storage, and a hook time limit that never allows.
  *(Cites: D-23.)*
  *(Added at kickoff 2026-11-28.)*
- **REQ-B1.10** The store's migration list SHALL change only by appending
  on the default branch: a check in the repository's CI SHALL fail a change
  that edits, reorders or removes a migration the default branch already
  holds; the store SHALL record a digest of every migration it applied and
  refuse to open under an executable whose migration at that position
  differs; and a build that is not a release build SHALL never open the
  operator's store, so two branches that each add a migration cannot leave a
  store with one of them skipped.
  *(Cites: D-27.)*
- **REQ-B1.11** Every release SHALL attach a license-notice file generated
  from the executable's dependency list, and SHALL use a release name checked
  for trademark collision; a release whose check finds a clash SHALL stop
  before anything is published.
  *(Cites: D-34; universal-binary REQ-H1.1 (Sources).)*
- **REQ-B1.12** A session start SHALL begin fetching the executable for the
  running platform when it is absent or differs in version from the installed
  plugin, quietly and without blocking: the session
  starts at once, the fetch ends at a configured time bound, and a failure is silent at
  that moment when no verified copy exists, the failure surfacing only at
  first use by REQ-B1.18's rules; the warning of REQ-B1.17, where an older
  verified copy runs, is the one exception.
  *(Cites: D-34, D-2.)*
  *(Amended at amendment 2 failure-handling re-walk 2026-12-02: failure
  surfaces by REQ-B1.18.)*
- **REQ-B1.13** The macOS CI job SHALL run a fetched executable for the first
  time with the quarantine attribute set on it, on Apple silicon, and SHALL
  fail when the program does not start within a time the job names.
  *(Cites: D-34.)*
- **REQ-B1.14** A repository check SHALL fail when the plugin carries a
  top-level `bin/` directory, when a shim is called by a relative path rather
  than a resolved literal absolute path, when a shim execs anything but the stable
  command name (REQ-B1.5), which resolves to the one executable in the
  plugin's data folder, or
  when the release workflow lacks its signing step or its notice step
  (REQ-B1.11).
  *(Cites: D-34.)*
- **REQ-B1.15** The mirror address the executable is fetched from and an
  offline switch SHALL be named settings with safe defaults in the
  configuration defaults file, each with a row in the options reference that
  also records the retry count and time bound (REQ-B1.17), the safety-hook
  list (REQ-B1.18) and the repair command; the offline switch SHALL suppress
  the fetch, and a fetch refused or suppressed SHALL follow REQ-B1.17 and
  REQ-B1.18, never falling back to shell by itself: shell returns only through
  the kill switch (REQ-H1.3).
  *(Cites: D-34, D-14, D-35.)*
  *(Amended at amendment 2 failure-handling re-walk 2026-12-02: the reserved
  exit and the no-executable kill switch are replaced by REQ-B1.17, REQ-B1.18
  and REQ-H1.9.)*
- **REQ-B1.16** A fresh-machine install record, naming the machine and the
  date, SHALL be committed under `docs/`, showing a plain install fetching,
  verifying and running the executable; it is the manual check the CI install
  job cannot replace.
  *(Cites: D-34.)*

## REQ-C — The pipeline state machine

- **REQ-C1.1** Units, points, steps and their outcomes SHALL be states of one
  state machine in the core, moved only by its verbs, and a verb SHALL refuse
  any transition the machine does not define. A unit here is a spec task (or
  cohesion bundle), a flight or a mission-control launch, wider than
  spec-format's unit; a point is a named moment in a unit's cadence at which
  steps resolve.
  *(Cites: D-11.)*
- **REQ-C1.2** A step record's start and end times SHALL be taken by the core
  from its own clock when the step's begin and end verbs run, and its heads
  SHALL be read by the core from git; a record carrying an agent-supplied time
  or head SHALL be refused.
  *(Cites: D-10; hub follow-ups f-48 and f-56 (Sources).)*
- **REQ-C1.3** A prompt-kind or skill-kind step SHALL be recordable only after
  the core delivered its prompt (the resolve of its point) and only with times
  strictly after that delivery.
  *(Cites: D-10; hub follow-up f-56 (Sources); obs:e596d787.)*
- **REQ-C1.4** A point's completion SHALL be refused while any resolved step of
  it (a step its resolve returned) lacks a record, a skipped step recording
  its skip as its outcome, and a convergence completion SHALL be refused while
  the last review pass applied a change.
  *(Cites: D-11, D-18; obs:77e09e51, obs:a724c17f.)*
- **REQ-C1.14** The last review pass REQ-C1.4 names SHALL be read this way:
  - *Which step.* A review step is a skill- or prompt-kind step of the
    convergence point recorded as passed or applied, and the last one recorded
    decides. A step recorded as skipped, limited, halted or failed, and a command
    step, SHALL NOT stand in for it, save that a step skipped on a resume is read
    as the record it stands on and may take a further pass in the resumed run. Any step recorded behind it that moved the head
    counts as a pass that applied a change. With no review step recorded, a
    skill or prompt step that moved the head counts as such a pass too; where none
    did, the point has no last review pass, and REQ-C1.4's rule on records alone
    holds it.
  - *No loop record.* Where the deciding step has no loop record, or one holding
    no pass, its recorded outcome says whether its last pass applied a change. A
    loop record that cannot be read, and that may be the deciding step's, SHALL
    refuse the completion.
  - *A commit after the pass.* A commit made after that step's last pass ended,
    inside the same step, SHALL count as a change the pass applied, so the point
    completes only after a further pass that applies nothing. A pass whose own
    record takes that commit in is one that applied a change. This rule reads the
    commits of a step; one made between two steps, or between the last step and
    the completion, is outside it.
  - *A halted list.* None of this reaches a list a halting step ended: its point
    ends halted.

  *(Cites: D-55, D-11, D-18; REQ-C1.4.)*
- **REQ-C1.5** A record SHALL be written only through the core's verbs; the
  store and the record files SHALL be write-denied to agents at the OS level
  where the sandbox runs and at the file-tool and parser-tier level
  everywhere, and a copied, wrapped or renamed recorder SHALL gain no
  authority.
  *(Cites: D-5, D-10, D-22; obs:8f0c4892, obs:ff4e3890.)*
  *(Amended at kickoff 2026-11-28: the OS-level deny applies where the sandbox
  runs.)*
- **REQ-C1.6** Ready-flip readiness and the step audit SHALL be computed by the core from
  the store and the forge's current state, never from a session's account of
  them, and SHALL be the same computation for every unit kind (spec task,
  flight, mission-control launch).
  *(Cites: D-11; obs:38178048, obs:201699a6.)*
- **REQ-C1.7** A handover brief SHALL be generated from the store (open units,
  open requests, commitments, duties) and diffed against the previous one, and
  a successor's take SHALL be refused while a request or commitment is
  neither acknowledged by the successor nor waived by an operator approval
  record.
  *(Cites: D-12; obs:28d0df97, obs:e97aa5bb.)*
  **Superseded-by: REQ-C1.10** (2026-12-03) — the brief comes from the store
  alone, the rules in force included, and no launch of a successor takes
  brief text from a session.
- **REQ-C1.10** (supersedes REQ-C1.7) A handover brief SHALL be generated by
  the core from the store alone and diffed against the previous one. It
  SHALL hold the program's rules in force, each marked where REQ-A1.11 marks
  it, and, under their own headings as records, open units, open requests,
  commitments, open follow-ups, duties, live sessions with their owners, and
  the predecessor's unread inbox, worker results included (REQ-F1.6). No
  launch of a mission control's successor SHALL take brief text or a brief
  file from a session, by any verb: what a predecessor wants carried it
  records in the store, and the brief carries the record. A withdrawn rule
  SHALL never be printed as in force; where a carried record's text names a
  withdrawn rule (an id of the program's own rule store, or of another
  program's when the text names that program), the brief SHALL print the
  withdrawing rule's id and date beside the name, and nothing else of the
  other program. When the rule store cannot be read the brief SHALL be
  refused and the failure raised (REQ-E1.17), never generated without its
  rules. A successor's take SHALL be refused while a request or commitment
  is neither acknowledged by the successor nor waived by an operator
  approval record.
  *(Cites: D-37, D-12; REQ-A1.3; hub rules r-83 and r-124 (Sources).)*
  *(Amended at amendment 5 2026-12-04: the rule marks are REQ-A1.11's and
  the raise REQ-E1.17's, which supersede REQ-A1.10 and REQ-E1.12.)*
- **REQ-C1.11** Readiness (REQ-C1.6) SHALL show a pull request not ready
  while its diff touches a path the repository's configuration lists as
  operator-facing (`operator_facing_paths`, shipped empty) and no operator
  approval record (REQ-E1.5) for its ready flip names its current head.
  Whether the operator saw the change running before answering is outside
  what the record shows: an open gap whose intended home is the question
  check (REQ-E1.11).
  *(Cites: D-44, D-11; REQ-A1.1; hub rule r-23 (Sources).)*
- **REQ-C1.8** The core SHALL resolve a session's configuration from that
  session's own row, never from inherited environment, so a session can never
  read another program's configuration.
  *(Cites: D-11; hub follow-up f-48 (Sources).)*
- **REQ-C1.9** The core SHALL write the mission-control panel's status lines
  from its own records: one plain-language line per open unit saying what it
  is doing, every item waiting on the operator, and every pull request ready
  to merge, each line showing when its record was last read, and nothing the
  operator cannot act on or does not need to follow.
  *(Cites: D-31; hub follow-up f-41 (Sources).)*

## REQ-D — The guard model

- **REQ-D1.1** One decision engine, a pure function from (session row, tool
  call) to allow, deny with a reason, or ask a named owner, SHALL decide every
  tool call at the PreToolUse hook in every session type (headless worker,
  tmux session, tower, mission control, subagent), and every decision SHALL
  be logged with a digest of its inputs. A call from a session with no row
  SHALL ask (REQ-A1.3).
  *(Cites: D-4.)*
- **REQ-D1.2** The engine's tiers SHALL apply in this order: the floor (the
  human-gate acts, and a session editing its own permissions, guard, policy or
  audit log), which the engine never allows on policy alone (a floor act
  proceeds only on an operator approval record under REQ-E1.5, and only where
  human-gates lets the operator's yes authorize it); typed verbs, validated on their
  arguments against the session's row; sandboxed local work, allowed and
  logged; the parser tier where no sandbox runs; and ask.
  *(Cites: D-4, D-5, D-6.)*
  **Superseded-by: REQ-D1.10** (2026-12-01) — the floor holds four kinds of
  act, and acts it does not hold pass on to the later tiers.
- **REQ-D1.10** (supersedes REQ-D1.2) The engine's tiers SHALL apply in this
  order: the floor; typed verbs, validated on their arguments against the
  session's row; sandboxed local work, allowed and logged; the parser tier
  where no sandbox runs; and ask. The floor holds exactly four kinds of act,
  which the engine never allows on policy alone (one proceeds only on an
  operator approval record under REQ-E1.5, and only where human-gates lets
  the operator's yes authorize it):
  - a pull-request merge the operator has not turned on through human-gates'
    merge settings (today a pull-request kind or a declared policy class, and
    any per-spec or per-person setting human-gates adds), so that with
    nothing turned on (its default) every merge is held; whether a pull
    request carrying sign-off items may merge without the operator is
    human-gates' to say, never the floor's;
  - a message to a person;
  - a force-push, or a deletion on the forge, of any branch other than the
    unit branch the session's row names; a spec or amendment branch always
    counts, the session's own included;
  - an act that reads, writes or sends a secret or credential (the forge
    credential sources REQ-D1.5 names and any token-shaped value), other than
    a typed verb's own use of the credential it holds, and a session editing
    its own permissions, guard, policy or audit log.

  An act the floor does not hold passes it, on to the later tiers in this
  order. The floor SHALL judge a call by the act it performs, working out the
  short names and settings the call itself defines, never by its spelling
  alone; a call whose act it cannot work out SHALL ask, and the ask SHALL name
  each of the four kinds the call may be.
  *(Cites: D-24, D-5, D-6; the operator's direction, hub rule r-135
  (Sources).)*
- **REQ-D1.3** The floor acts SHALL also be deny or ask rules in every shipped
  settings profile, so that no hook defect can loosen them.
  *(Cites: D-4; Claude Code permission precedence (Sources).)*
- **REQ-D1.4** Outside the floor, the guard SHALL hard-block only acts that are
  irreversible or reach outside the machine; reversible local acts SHALL run
  without a prompt and be audited after the fact from the decision log. An act
  is reversible when its effects stay inside the session's own worktree,
  scratch directory and unpushed unit branch.
  *(Cites: D-4; hub follow-up f-43 (Sources); obs:665b36dd.)*
- **REQ-D1.5** Workers and mission controls SHALL run under the OS sandbox
  where the host has it: writes limited to the session's own worktree, its
  scratch directory and the shared git directory (its hooks and config
  excluded), every forge credential source the host has (config files, agent
  sockets, credential helpers, token environment variables) denied inside the
  sandbox, unsandboxed retry off, and the sandbox required rather than
  silently skipped: on a host whose capability row says it is
  sandbox-capable, a launch whose sandbox fails to start SHALL be refused,
  and a host without one runs the parser tier and logs that it does. Mission
  control SHALL have no repository write at the OS level.
  *(Cites: D-5, D-22; hub follow-up f-43 (Sources).)*
- **REQ-D1.6** Every outward act (push, pull-request write, ready flip, merge
  admission, thread reply, message, planwright's own records, the kickoff's
  publish of a signed spec branch) SHALL go
  through a typed verb that runs outside the sandbox, holds the credential and
  validates its arguments against the session's row; no outward act SHALL be
  admitted from free shell text, and on a host with no sandbox an outward act
  in shell text SHALL be refused, not parsed. Each verb SHALL take a fixed
  argument schema whose every identifier (repository, ref, pull request,
  thread) matches the row exactly; the message verb SHALL refuse a person as
  recipient without an operator approval record; no verb SHALL write an
  approval record.
  *(Cites: D-6; hub follow-up f-57 (Sources).)*
  **Superseded-by: REQ-D1.11** (2026-12-01) — a pull-request review becomes
  its own verb.
- **REQ-D1.11** (supersedes REQ-D1.6) Every outward act (push, pull-request
  write, pull-request review, ready flip, merge admission, thread reply,
  message, planwright's own records, the kickoff's publish of a signed spec
  branch) SHALL go through a typed verb that runs outside the sandbox, holds
  the credential and validates its arguments against the session's row; no
  outward act SHALL be admitted from free shell text, and on a host with no
  sandbox an outward act in shell text SHALL be refused, not parsed. Each verb
  SHALL take a fixed argument schema whose every identifier (repository, ref,
  pull request, thread) matches the row exactly; the message verb SHALL
  refuse a person as recipient without an operator approval record; no verb
  SHALL write an approval record. The review verb SHALL post comment reviews
  only (approving or requesting changes stays the operator's), SHALL read its
  body from a file and write it only to the forge, so reading the body is
  never judged a repository write, and on a person's pull request SHALL
  require an operator approval record for that exact text; a reply on a
  thread only automated reviewers have posted in keeps REQ-E1.1's rule.
  *(Cites: D-6, D-28; hub follow-up f-57 (Sources).)*
- **REQ-D1.12** Every human gate the floor does not hold (REQ-D1.10) SHALL be
  held by a named mechanism, never by an instruction: the forge's branch rules
  where they cover the act, a typed verb's validation (REQ-D1.11, REQ-D1.7),
  or an operator approval record (REQ-E1.5). A gate with no such mechanism
  SHALL be recorded as an open gap under REQ-A1.1, naming its intended home.
  *(Cites: D-24; REQ-A1.1.)*
  **Superseded-by: REQ-D1.14** (2026-12-04) — an open gap holds back the
  shell guards' removal, the forge's rules are read rather than assumed, and
  publishing a release gets its named mechanism, a release worker's publish
  after its pull request merged.
- **REQ-D1.14** (supersedes REQ-D1.12) Every human gate the floor does not
  hold (REQ-D1.10) SHALL be held by a named mechanism, never by an
  instruction: the forge's rules where they cover the act, a typed verb's
  validation (REQ-D1.11, REQ-D1.15), or an operator approval record
  (REQ-E1.5). A gate with no such mechanism SHALL be recorded as an open gap
  under REQ-A1.1, naming its intended home, and the shell guards SHALL NOT
  be removed (REQ-D1.13) while any gate is so recorded. The forge's rules
  SHALL be read from the forge, never assumed: the doctor SHALL print each
  repository whose default branch the forge does not hold against a direct
  push, a force-push and a deletion, a rule that cannot be read counting as
  not held, and the engine SHALL NOT go live for such a repository unless
  an operator approval record accepts it.
  Publishing a release stays an agent act: a launched release worker
  fast-forwards main and runs the release script. The core SHALL allow it
  only once the forge shows that release's pull request merged: the push
  verb SHALL push a release's version tag, and the verb that creates the
  forge's release SHALL create it, only for a release worker's session (a
  session whose launch record names the release it publishes) and only for
  the version
  that merged pull request carries, and the push verb SHALL refuse every
  other tag push.
  *(Cites: D-44, D-24; REQ-A1.1; human-gates and hub rule r-51 (Sources).)*
  *(Amended at amendment 5 2026-12-04: the push verb's validation is
  REQ-D1.15's, which supersedes REQ-D1.7.)*
- **REQ-D1.7** The push verb SHALL judge the destination git itself resolves
  (the refs a pre-push check receives), never the command's spelling, so that
  option swallowing, brace or glob expansion, ordering, config redirection or
  ref shorthand cannot change what is judged. A push to a protected branch
  (`planwright/*/spec` included) SHALL be refused, with one exception: the
  kickoff publish verb MAY push a signed spec or amendment branch only through
  the core's own push command, only on the operator's sign-off approval record
  for that exact branch and commit, and only once per record. Every other
  spec-branch push stays refused.
  *(Amended at kickoff 2026-11-28: the operator's bound exception for the
  kickoff publish.)*
  *(Cites: D-6; hub follow-up f-54 and the 2026-11-27 push bypasses (Sources);
  obs:5408541c.)*
  **Superseded-by: REQ-D1.15** (2026-12-04) — a published spec branch is
  also brought up to date with main by an agent, and the operator's own git
  configuration refuses no push.
- **REQ-D1.15** (supersedes REQ-D1.7) The push verb SHALL judge the
  destination git itself resolves (the refs a pre-push check receives),
  never the command's spelling, so that option swallowing, brace or glob
  expansion, ordering, config redirection or ref shorthand cannot change
  what is judged. A push to a protected branch (`planwright/*/spec`
  included) SHALL be refused, with two exceptions, each only through the
  core's own push command. The kickoff publish verb MAY push a signed spec
  or amendment branch on the operator's sign-off approval record for that
  exact branch and commit, once per record. It MAY also push, for the
  session whose row names that branch (REQ-D1.11) and onto a spec or
  amendment branch already on the forge, a fast-forward of its head there
  that brings in the default branch's tip as the forge reports it, with no
  further record, unless one of three cases holds, each of which SHALL
  refuse it. The spec's directory is every file under the folder of the
  spec the branch names, the kickoff brief included, compared as one
  whole; a commit with no such folder holds an empty one, a state like any
  other. First: the
  spec's directory under the pushed head differs from the one under the
  head on the forge. Second: a path outside the spec's directory differs,
  under the pushed head, from that path both under the head on the forge
  and under the default branch's tip. Third: the default branch's tip holds
  a spec's directory equal to the one at no commit reachable from the head
  on the forge, so the signed text was not built on it and keeping the
  signed text would drop what the default branch holds. A push refused in
  the first or third case needs a new sign-off record, the operator's at a
  walk; one refused in the second, or because the default branch moved
  after the merge, is the session's to repair (where both the branch and
  the default branch changed a path outside the spec's directory, by
  taking the default branch's side of it and carrying its own change on
  another branch). Every other spec-branch push stays refused.
  The verb SHALL refuse a push whose transport a git setting redirects (a
  second or rewritten URL, a remote helper, a replaced ssh or proxy
  command) only when the file or place that setting is read from is the
  repository's or the worktree's configuration or the call itself, its
  arguments and environment, an environment that repoints the user's or
  the system's configuration included; a setting read from the user's or
  the system's own configuration SHALL refuse no push on those grounds. A
  session's own write to that configuration is an act outside its worktree
  and is judged as one (REQ-D1.4).
  *(Cites: D-45, D-6; hub follow-up f-54, the 2026-11-27 push bypasses and
  the 2026-12-04 sync push (Sources); obs:5408541c.)*
- **REQ-D1.16** Every refusal the engine returns for a call, and every
  refusal a typed verb returns (REQ-D1.11), of an act the floor does not
  hold (REQ-D1.10), SHALL carry a path, as a field of the refusal and not
  as free text: the verb, or the kind of session (one of the kinds the
  core's session rows carry, REQ-E1.16), that may perform the act, or the
  operator approval record the act needs where REQ-D1.14's gate list or
  REQ-D1.15 holds it by one. No refusal SHALL offer the
  operator's running of a command as its path. A check SHALL fail a
  refusal that carries no path, and one whose path names a verb or a kind
  of session the core does not have.
  *(Cites: D-45; REQ-A1.1; hub follow-up f-196 and the 2026-12-04 sync push
  (Sources).)*
- **REQ-D1.8** Where the parser tier decides, it SHALL parse the command into
  a syntax tree with a real shell parser and SHALL treat as unknown (ask, never
  allow) any word that is not literal after quote removal (a parameter,
  command or arithmetic expansion, a brace or glob pattern, `eval`, `source`,
  an alias or a function) in a command position or in any argument the tier
  judges. Redirection targets, here-documents and substitutions SHALL be
  judged as arguments, the allow-list SHALL name each command's permitted
  options, and running a file the session wrote SHALL ask.
  *(Cites: D-5; obs:66e65bab, obs:88a46da1, obs:34b06157.)*
- **REQ-D1.9** The enumerate-the-spellings shell guards SHALL be removed only
  by a human-directed removal after the engine has run in shadow beside them
  with no floor disagreement over the shadow window.
  *(Cites: D-14.)*
  **Superseded-by: REQ-D1.13** (2026-12-01) — a span of at least 7 clean days
  in a row, live days counted, the guards logging beside the live engine.
- **REQ-D1.13** (supersedes REQ-D1.9) The enumerate-the-spellings shell
  guards SHALL be removed only by a human-directed removal after the engine
  and the guards have run beside each other, in shadow or live, for at least
  7 days in a row with no floor disagreement and with at least one logged
  decision from every session type. The count starts no earlier than the
  first decision Task 5's hook logs, and the guards SHALL keep running beside
  the live engine, logging only, until they are removed.
  *(Cites: D-14, D-25.)*

## REQ-E — The approval flow

- **REQ-E1.1** Routine classes (read-only git and gh, the worker's own scratch
  and worktree writes, planwright's own record and audit verbs, the project's
  tests, lint and format inside its own worktree, replies on threads in which
  only automated reviewers have posted) SHALL be policy data the engine
  allows with no model turn, and an operator SHALL tune them without editing
  code. A thread any person has posted in is a message to that person, and
  its reply stays on the floor. Policy data SHALL be validated at load: an
  entry matching a floor act SHALL be rejected, and a failed load SHALL keep
  the previous policy. The project's tests, lint and format are the commands
  its configured tasks name.
  *(Cites: D-7; hub rule r-111 (Sources); obs:3096a22b, obs:79cabf07.)*
  *(Amended at kickoff 2026-11-28: bot-thread replies narrowed to threads
  only bots have posted in.)*
- **REQ-E1.2** The engine SHALL answer a worker's permission prompt itself for
  every call it can decide, logging each answer; only an ask SHALL reach a
  model or the operator.
  *(Cites: D-7.)*
- **REQ-E1.3** A prompt that still needs an answer SHALL be stored whole (no
  display truncation) with its owner, and SHALL reach that owner's inbox with
  delivered, read and answered states and redelivery until acknowledged; in
  service mode delivery SHALL take seconds, not a wake cycle (the bound a
  config setting). A prompt's owner is the asking session's owner, else its
  program's mission control, else the operator.
  *(Cites: D-9; hub follow-ups f-45 and f-48 (Sources).)*
  **Superseded-by: REQ-E1.14** (2026-12-04) — the escalation hub's mission
  control comes before the operator.
- **REQ-E1.14** (supersedes REQ-E1.3) A prompt that still needs an answer
  SHALL be stored whole (no display truncation) with its owner, and SHALL
  reach that owner's inbox with delivered, read and answered states and
  redelivery until acknowledged; in service mode delivery SHALL take
  seconds, not a wake cycle (the bound a config setting). A prompt's owner
  is the asking session's owner, else its program's mission control, else
  the escalation hub's mission control, else the operator. The escalation
  hub is the program the `mission_control_escalation_hub` setting names,
  counted only while its mission control is live and when it is not the
  asking session's own program.
  *(Cites: D-44, D-9; hub follow-ups f-45 and f-48 and the escalation-hub
  setting (Sources).)*
- **REQ-E1.4** Every pending prompt SHALL carry an escalation timer whoever
  owns it, ending in an operator push, and a program SHALL see only its own
  sessions' prompts. The timer is recorded in both modes; it fires on time in
  service mode and at the next core call in direct mode.
  *(Cites: D-9; obs:ef47a4ed.)*
  **Superseded-by: REQ-E1.15** (2026-12-04) — a prompt is raised to the
  escalation hub before it reaches the operator, and the hub sees what is
  raised to it.
- **REQ-E1.15** (supersedes REQ-E1.4) Every pending prompt SHALL carry an
  escalation timer whoever owns it. At the timer it SHALL be raised to the
  escalation hub's mission control (REQ-E1.14) when that is not its owner,
  and it SHALL end in an operator push at twice the timer; with no
  escalation hub, or with the hub's mission control as its owner, the push
  comes at the timer. A program SHALL see only its own sessions' prompts,
  save that the escalation hub's mission control sees a prompt it owns, and
  of a prompt raised to it only the program, the asking session and how
  long it has waited, never its text. The timer is recorded in both modes;
  it fires on time in service mode and at the next core call in direct
  mode.
  *(Cites: D-44, D-9; obs:ef47a4ed; the escalation-hub setting (Sources).)*
- **REQ-E1.5** An operator approval SHALL be a record the core writes itself
  from the operator's own answer (a selector answer or typed reply the harness
  delivers, never an argument a model supplies), carrying the operator's
  quoted words, the time, the exact text's hash, the act, its target and the
  commit it applies to. No model session SHALL be able to write one. A record
  SHALL be single-use unless it carries an explicit scope with an expiry, and
  the core SHALL perform an approved act only on a record matching its act,
  target and commit, so that no model carries the authority across a relay.
  *(Cites: D-8; hub follow-up f-42 (Sources).)*
  *(Amended at kickoff 2026-11-28: the core captures the record from the
  operator's own answer, bound to act, target and commit.)*
- **REQ-E1.6** The request ledger (capture on arrival, closure with cited
  evidence, the handover check, the re-read at every wake) SHALL be carried
  into the core with control-plane REQ-J's meaning.
  *(Cites: D-16; control-plane REQ-J (Sources).)*
  **Superseded-by: REQ-E1.8** (2026-12-01) — whole masked operator messages,
  closure on outcome evidence, and answers pending at a handover kept open.
- **REQ-E1.8** (supersedes REQ-E1.6) The request ledger (capture on arrival,
  closure with cited evidence, the handover check, the re-read at every wake)
  SHALL be carried into the core with control-plane REQ-J's meaning, with
  these changes:
  - Every operator message SHALL be stored whole with its time, only
    token-shaped values, email addresses and phone numbers masked; unmasked
    text is never stored. A handover brief or a steer that carries an operator
    message SHALL carry that whole text, never a paraphrase alone.
  - An operator message that asks for a change or reports a problem, or whose
    kind is unclear, SHALL stay open until evidence of the outcome is recorded
    beside the operator's words: for anything that can be seen, an image
    someone looked at, the record naming who. A merged pull request, a reply
    or a passing check alone SHALL never close one. A plain question closes
    once the operator has had its answer.
  - The operator has had an answer once their next message or selection comes
    after they were shown it. An answer to the operator still pending when a
    session hands over SHALL be an open request in the ledger, carried whole
    to the successor and shown again, and SHALL close only then, so a message
    typed before the successor shows it does not close it.
  - The ledger and its text export SHALL live in the program home, never in
    a repository, as control-plane REQ-J1.4 requires.
  *(Cites: D-16; control-plane REQ-J (Sources); delta walk 2026-11-30.)*
  **Superseded-by: REQ-E1.19** (2026-12-04) — an ask closes only once the
  operator has seen its outcome, never on a worker's word, and a parked
  step, a missed date and a corrected result each stay on the ledger.
- **REQ-E1.19** (supersedes REQ-E1.8) The request ledger (capture on
  arrival, closure with cited evidence, the handover check, the re-read at
  every wake) SHALL be carried into the core with control-plane REQ-J's
  meaning, with these changes:
  - Every operator message typed into a session that has a row, a worker's
    included, SHALL be stored whole with its time by the hook that receives
    it, before the receiving turn acts on it and with no session asked to
    log it, only token-shaped values, email addresses and phone numbers
    masked; unmasked text is never stored. A selection, or a typed answer
    to a question a session asked, is one row: the answer record the core
    writes (REQ-E1.10) is its arrival, holding the question and the chosen
    option's whole text, never a second capture. A message from another
    session or host is captured as control-plane REQ-J1.1 has it and held
    to the same list and raise below; it closes as control-plane REQ-J1.5
    has it (an answer to its sender, or, where it asks for nothing, a
    stated reason), never on an
    outcome item, and what in it needs the operator reaches them as a
    question (REQ-E1.11).
  - Stored words can hold what no mask catches (pasted data of an employer
    or of a person). They SHALL stay in the program home, and the core
    SHALL set them into nothing that leaves the host or lies under a
    repository, where a request's id alone is carried.
  - A launch by a session SHALL name the record of the store it serves (a
    request, a follow-up, a spec or a unit of one, a duty, a release, or
    the program whose mission control it starts) and SHALL be refused
    naming none, or one the store does not hold. An operator message typed
    into a session launched for a request SHALL be attached by the core to
    that request's thread, and a
    session MAY attach a later message to an earlier request; an attached
    message stays a row of its own, and the core SHALL deliver it, its
    stored words in an inbox item, to every live session launched for that
    request. Where a launch brief, a handover brief,
    a steer or a relay names a request, the core SHALL itself set that
    request's stored words and its whole thread into it, quoted; none SHALL
    carry a paraphrase alone. Words so set are a quotation: they carry no
    answer and no approval (REQ-E1.10, REQ-E1.5).
  - A session MAY record the asks a message holds, each a quoted span of
    its stored words; each ask then has its own outcome item and its own
    close citing evidence for that ask, an evidence record cited for one
    ask closing no other, and the message closes only when each has. A
    message with no asks recorded is one ask.
  - The receiving session names a row's kind at its close, and a row with
    no kind named is an ask. A row that asks for nothing (an
    acknowledgement, or an answer that starts no work) closes on a stated
    reason, with no item shown. A plain question closes on the reply that
    answers it, once the operator's next message or selection in that
    session comes after that reply; where the reply is not the turn that
    follows the question, or passes the item's bound, the core SHALL show
    the answer as an item of its own (the question's words and a pointer to
    the reply) and the question closes as an ask's outcome is seen. Closes
    of these two kinds SHALL be listed in one line of the receiving
    session's next status, a count and each one's first words (control-plane
    REQ-J1.5), so a change closed as a question or as nothing is in front
    of the operator; these two kinds bring the operator nothing beyond
    that line and the answer item.
  - An ask (a row that asks for a change or reports a problem, or whose
    kind is unclear) SHALL stay open until evidence of its outcome is
    recorded beside the operator's words and the operator has seen that
    outcome. The evidence is what the ask names (a check, a pull request's
    state, an artifact; for anything that can be seen, an image), read by
    the core from its source: a session's or a worker's word that it is
    done SHALL never be it, and neither a merged pull request, a reply nor
    a passing check SHALL close an ask whose outcome the operator has not
    seen. The core SHALL show the outcome to the operator as an item of its
    own (REQ-E1.17), in the session that received the ask, the one holding
    its name now, or, where that session has ended, its owner under
    REQ-E1.14's order, holding the ask's words, the outcome and a
    pointer to its evidence and nothing else, within a length bound
    (`outcome_item_max_chars`, 600 by default); an ask whose words pass
    that bound SHALL NOT close whole, its asks being recorded first. The
    call that records an ask's evidence (its close call) SHALL also be
    refused while an operator message that arrived in the session that
    holds the ask, after the ask reached that session and before that
    call, is neither attached to a request, closed, nor marked as an ask
    of its own by that session (the verb that attaches), so a later
    correction is sorted before the work it corrects is called done. Where
    the session that holds an ask ends, its owner under REQ-E1.14's order
    takes it over, each time that happens, and a mission control's
    successor takes what it held: that session sorts the operator's
    messages that arrive there after the takeover and makes the close
    call, and a message that arrived there before the takeover is a row of
    its own and blocks nothing, one stamped at the moment of takeover
    counting as after it. A close call from a session that no longer holds
    the ask SHALL be refused. The operator has seen it once their next message or selection in that
    session comes after the item was shown there, and no more items than
    `outcome_items_per_message` (3 by default) SHALL be shown between two
    of the operator's messages, the rest waiting for the next. An item not seen when REQ-E1.15's timer
    passes SHALL be shown in the next session of REQ-E1.14's order (the
    program's mission control, then the escalation hub's, the item whole
    there), where the operator's next message counts the same, and SHALL
    end in a push to the operator as a prompt does. What a session writes
    of an outcome in a turn of its own, a link inside a longer message
    among it, is never the showing.
  - A request that is parked, or put after another step, stays open:
    becoming a follow-up SHALL NOT close it, and the follow-up is raised
    when due (REQ-E1.18).
  - The list of open requests a wake carries SHALL show, for each, the
    latest record of work that names it, read from the store: none, a relay
    not yet read, a relay read, a session launched with whether its first
    turn has run, or a pull request. An open request SHALL be raised, as
    REQ-E1.18 raises a follow-up, when REQ-E1.15's timer passes while that
    record is none, a relay not yet read or a launched session whose first
    turn has not run. Whatever its work, one whose outcome item is shown
    and not yet seen included, a request open past the
    `request_overdue_window` setting (one day by default, one window for
    every kind of request) SHALL be raised the same way and pushed to the
    operator once, and while any stays
    overdue one combined push per program SHALL follow each further
    window, naming how many are open and the oldest. The overdue push is
    separate from the push an unseen outcome item ends in: one request can
    bring the operator both. Task 13 confirms this
    default and the two above against the ledger's shadow record.
  - The close of a request that reports a problem SHALL also name the
    record that carries the fix for that kind of failure (a pull request,
    or a rule or a follow-up of this program's store, the follow-up that
    hands it on where another program owns the fix) and SHALL be refused
    without it, or when the core does not find that record on the forge or
    in this program's store. The core checks that the record exists, and
    no more.
  - A request MAY carry a date, and a commitment to the operator that
    carries one (REQ-C1.10's commitments) SHALL name the request it serves.
    If the request is still open when either date arrives, it SHALL be
    raised as REQ-E1.18 raises a follow-up, and the core SHALL show the
    operator, unasked, that the date was missed, and the new date once one
    is recorded; the raised item closes only on a new date or the request's
    close.
  - A closed request SHALL reopen, by a verb that names what changed, when
    something shown to the operator under it is withdrawn or found wrong; a
    question withdrawn after it was shown SHALL be reopened by the core
    itself. The change SHALL be shown as an outcome is shown, and the
    request closes again only as above.
  - A request to retire a session that is not a mission control SHALL be
    refused, naming each, while a request that session received is open and
    the session's owner (REQ-E1.14's order) has not read the inbox item
    that carries it, or while a thread message delivered to that session
    is unread by it; when such a session's process ends by itself the core
    SHALL make those items. A mission control's are held by its successor's
    take (REQ-C1.10).
  - The operator has had an answer once their next message or selection
    comes after they were shown it. An answer to the operator still pending
    when a session hands over SHALL be an open request in the ledger,
    carried whole to the successor and shown again, and SHALL close only
    then, so a message typed before the successor shows it does not close
    it.
  - The ledger and its text export SHALL live in the program home, never in
    a repository, as control-plane REQ-J1.4 requires. The export SHALL list
    the requests that report a problem, open and closed, each with what its
    close named, so a spec's draft or amendment reads them at the source.

  These failures can still recur, being outside what code can judge (open
  gaps, D-45): a session that records fewer asks than a message holds,
  closes a short ask of several parts on evidence of one part (a miss the
  operator accepted at the walk: the item sets the ask's words beside the
  outcome, and their reply that it is incomplete is a new open request),
  or weighs an aside of the
  operator's as its main ask; one that names the wrong kind at a close (the
  status line shows it); one that names the wrong record for a launch, or
  hands a request on in a relay that does not name it (the request then
  shows no work and is raised); a later note on a request's topic sorted
  to the wrong request, or marked an ask of its own when it corrects
  another; a commitment a session makes in its own words and does not
  record, or a date in the operator's words that a session does not set
  (the request is still raised at the window); a session that does not call
  the reopen verb when it finds a shown result wrong, or does not mark a
  report of a problem as one; a fix that does not fit the kind of failure
  its close names; a drafter who does not read the export; news for the operator in a peer's message that holds no ask, which
  reaches them only if the session reports it; and text a peer types into
  a session's own input, stored as the operator's.
  *(Cites: D-45, D-16; REQ-A1.1; control-plane REQ-J (Sources); delta walk
  2026-11-30; the 2026-12-04 audits of dropped asks and their coverage
  checks (Sources).)*
- **REQ-E1.7** Event dedupe at the source (repeat, stale and off-order events
  dropped before they wake a session, routine events coalesced, drops counted)
  SHALL be carried into the core with control-plane REQ-D's meaning.
  *(Cites: D-16; control-plane REQ-D (Sources).)*
- **REQ-E1.9** An answer to a stored prompt SHALL be stored and delivered
  whole, in direct and service mode alike; an answer the delivery channel
  cannot carry whole SHALL be refused with the sender told, never cut.
  *(Cites: D-29.)*
- **REQ-E1.10** An operator's answer to a question a session asked (a
  kickoff question, a selector, a relayed ask) SHALL be a record of its own
  kind that the core writes from the operator's own answer as the harness
  delivers it where the operator gives it (a selector answer or typed reply,
  never an argument a model supplies), carrying the operator's quoted words,
  the time, the question's id, the asking session and the text's hash, and
  delivers once to that asking session itself; a record delivered to another
  session or a second time SHALL be refused. No session SHALL carry the
  operator's words to another as their answer, and no model session SHALL be
  able to write one.
  *(Cites: D-30; REQ-E1.5.)*
- **REQ-E1.11** Every question a session puts to the operator, through a
  selector or a relay, SHALL pass a check before it is shown: no requirement,
  decision or task identifier and no bracketed section label in its question
  text, option labels or option descriptions, one ask, and every option
  carrying its consequence and what it does not protect against. A question
  that fails, or that the check cannot parse, SHALL be returned to its session
  to rewrite, never shown. The check SHALL read its rules from the installed
  interaction-style rule block (REQ-A1.7), never a working copy. Whether its
  words are plain is outside what the check can judge, and stays the asking
  session's; a question asked in plain session text, which no hook sees, is an
  open gap whose intended home is the harness's question surface.
  *(Cites: D-33; REQ-A1.1; interaction-style (Sources).)*
- **REQ-E1.12** An attended session is one a person started (it registers
  from its own hook call, with no launch record of the core) or the
  successor that takes such a session's place at a handover; the mark comes
  from those records, never from an argument. Into an attended session, and
  as a push to the operator, the core SHALL deliver only what comes from one
  of these records: a prompt or a result whose owner under REQ-E1.14 is that
  session (REQ-F1.6); a question put to the operator through the selector
  or relay that REQ-E1.11 governs, and the answer record to a question that
  session asked (REQ-E1.10); an escalation REQ-E1.15's timer fires; a failure
  the core itself recorded (a step record whose outcome is failed,
  REQ-C1.10, REQ-E1.13, REQ-F1.7); and a pull request the readiness
  computation shows ready to merge or merged (REQ-C1.6). No verb SHALL let a
  session deliver text of its own into an attended session or push it to
  the operator, and the engine SHALL refuse a session's call to the
  harness's own messaging or notification tools aimed at either. Any other
  message addressed to an attended session SHALL be stored, listed there
  when that session asks for it, and SHALL start no turn and raise no push;
  one the core cannot place SHALL be refused with its sender told. A
  question whose text holds a command (a fenced code block, or a code span
  the shell parser reads as a command with an argument) SHALL be delivered
  only when the engine itself would hold that command on the floor for the
  asking session, or when the question names a decision-log entry recording
  a refusal for that session or a session it owns; the core SHALL print
  that entry's refused call and reason beside the command, so a command
  reaches the operator only with the refusal that made it theirs. What an
  attended session writes in a turn of its own is outside what a hook can
  stop: it is an open gap whose intended home is the harness's message
  display.
  *(Cites: D-38; REQ-A1.1, REQ-E1.7; hub follow-ups f-184 and f-187
  (Sources).)*
  *(Amended at amendment 4 2026-12-04: the owner and the timer are
  REQ-E1.14's and REQ-E1.15's, which supersede REQ-E1.3 and REQ-E1.4.)*
  **Superseded-by: REQ-E1.17** (2026-12-04) — a command reaches the
  operator only for an act the floor holds; a shown refusal no longer makes
  one theirs.
- **REQ-E1.17** (supersedes REQ-E1.12) An attended session is one a person
  started (it registers from its own hook call, with no launch record of
  the core) or the successor that takes such a session's place at a
  handover; the mark comes from those records, never from an argument. Into
  an attended session, and as a push to the operator, the core SHALL
  deliver only what comes from one of these records: a prompt or a result
  whose owner under REQ-E1.14 is that session (REQ-F1.6), and a due
  follow-up that it owns (REQ-E1.18); the outcome of a request of the
  operator's, its reopening, a missed date of it and its raise to that
  session (REQ-E1.19); a
  question put to
  the operator through the selector or relay that REQ-E1.11 governs, and
  the answer record to a question that session asked (REQ-E1.10); an
  escalation REQ-E1.15's timer fires; a failure the core itself recorded (a
  step record whose outcome is failed, REQ-C1.10, REQ-E1.13, REQ-F1.7); and
  a pull request the readiness computation shows ready to merge or merged
  (REQ-C1.6). No verb SHALL let a session deliver text of its own into an
  attended session or push it to the operator, and the engine SHALL refuse
  a session's call to the harness's own messaging or notification tools
  aimed at either. Any other message addressed to an attended session SHALL
  be stored, listed there when that session asks for it, and SHALL start no
  turn and raise no push; one the core cannot place SHALL be refused with
  its sender told. A question whose text holds a command (a fenced code
  block, or a code span the shell parser reads as a command with an
  argument) SHALL be delivered only when the engine itself would hold that
  command on the floor for the asking session (REQ-D1.10); any other, one
  whose act the floor cannot work out among them, SHALL be returned to its
  session, never shown, whatever refusal it names. What
  an attended session writes in a turn of its own (a command, or a claim
  about the operator's device or setup, among it), and a question that
  hands the operator work in plain words with no command, are outside what
  a hook can stop: open gaps whose intended home is the harness's message
  display.
  *(Cites: D-45, D-38; REQ-A1.1, REQ-E1.7; hub follow-ups f-184 and f-187
  and the 2026-12-04 sync push (Sources).)*
- **REQ-E1.13** The core SHALL record every refusal by the harness of one of
  the core's own verbs after the engine allowed the call, from the harness's
  denial event (Claude Code's `PermissionDenied` hook, which fires when its
  auto-mode classifier denies a call), as a decision-log entry naming the
  session, the verb and the reason as given, credentials redacted; no
  session SHALL be asked to log one. While a verb stays refused for one
  kind of session in a program (from its first such entry until that verb
  next succeeds for a session of that kind there), the core SHALL raise it
  once as a failure naming the program, the session kind and the verb
  (REQ-E1.17), and the doctor SHALL print it.
  *(Cites: D-39; hub rules r-83 and r-172 (Sources).)*
  *(Amended at amendment 5 2026-12-04: the raise is REQ-E1.17's, which
  supersedes REQ-E1.12.)*
- **REQ-E1.16** The decision log SHALL record, beside each entry's input
  digest (REQ-D1.1), a call digest: a digest of the session's kind, the
  tool and the input fields the engine judges, without the rest of the
  session row. A request or follow-up
  opened over a decision-log entry recording a refusal (the engine's, or the
  harness's under REQ-E1.13) SHALL carry that entry's call digest, and SHALL
  close as fixed only on a later entry in the same host's decision log with
  the same call digest, an allowing outcome and no harness refusal recorded
  for it, cited in the closure, or on an operator approval record. One
  opened over no entry closes as REQ-E1.19 says.
  *(Cites: D-44, D-16; REQ-A1.1; hub rule r-118 (Sources).)*
  *(Amended at amendment 5 2026-12-04: the ledger's close is REQ-E1.19's,
  which supersedes REQ-E1.8.)*
- **REQ-E1.18** A follow-up in a program's store that is open and due (the
  day its trigger names has arrived, or the event it names has been
  recorded, as the store's own due check reports) SHALL be an inbox item,
  one per follow-up and trigger, with the states, the redelivery and the
  escalation REQ-E1.14 and REQ-E1.15 give a prompt, the timer running from
  when it fell due and the escalation hub shown of it only its program and
  how long it has waited. Its owner is that program's mission-control
  role, whoever holds the name at the moment of delivery, never a stored
  session address (REQ-F1.6), and with no session holding the name, the
  next in REQ-E1.14's order. The item SHALL close when the follow-up
  closes or its trigger is changed to one not yet met; relaying a
  follow-up to another session or program SHALL neither close it nor
  change its trigger.
  *(Cites: D-45, D-40, D-9; REQ-A1.1; the 2026-12-04 stalls (Sources).)*

## REQ-F — Process lifecycle

- **REQ-F1.1** Every session SHALL have exactly one row in the store, and
  register, recover, relaunch and retire SHALL each be one transaction, so a
  recovered or relaunched worker keeps its owner and a completed row is never
  swept while its process lives.
  *(Cites: D-13; hub follow-up f-46 (Sources); obs:50d47869.)*
- **REQ-F1.2** The core's supervisor SHALL spawn the installed `claude`
  executable, own the child's pipes with a single writer, and keep each worker
  in a process group (a cgroup scope where the host has one) that retire and
  stop end whole.
  *(Cites: D-13; obs:c22c2e08, obs:47e24470, obs:44b2795b.)*
- **REQ-F1.3** Liveness SHALL be read from the process the core recorded at
  spawn, never inferred by scanning the process table.
  *(Cites: D-13; obs:3bf031b9, obs:5610ccff.)*
- **REQ-F1.4** After a plugin update, the core SHALL move its long-lived
  processes onto the installed version itself and launch every new session
  with the installed root; a session found on a superseded root SHALL be
  raised to its owner, not left running silently.
  *(Cites: D-13; obs:b45f1311, obs:3aac06ec.)*
- **REQ-F1.5** The core SHALL stop, reap or clean up a session's processes,
  worktree or row only on positive evidence that its work is dead: its
  recorded process has exited (matched by the start time recorded at spawn,
  so a reused process id is never taken for it), or its owner is gone (the
  owner's row retired or its recorded process exited) and its worktree is
  clean (no uncommitted change), its branch pushed (the remote tip equals the
  local head) and nothing holds it open (no live process has its working
  directory or an open file inside it). Age, load or missing evidence SHALL
  never count, the evidence SHALL be read again at the moment of acting, and a
  candidate whose evidence is unclear SHALL be reported to its owner and left
  running, raised again when it stays unclear for a configured number of
  intervals. Work proven dead SHALL be collected on a schedule (a config
  interval), not only reported: its retire ends the worker's whole process
  group and every process the worker started, and names any it could not
  stop; before a worktree is removed its untracked and ignored files are
  copied to the program home's reclaim folder. Each collection and each
  candidate left running SHALL be logged.
  *(Cites: D-32; REQ-F1.1, REQ-F1.3.)*
- **REQ-F1.6** When a worker's turn ends, the supervisor SHALL store what
  ended it (the final result text; where the harness gave none, the error it
  gave; or that the process ended with neither), redacted as REQ-B1.9
  requires and otherwise whole, as an inbox item for the worker's owner,
  with the delivered and read states, the redelivery and the escalation
  timer REQ-E1.14 and REQ-E1.15 give a prompt. A worker's owner is recorded in
  its row at launch: the session that launched it, or, when the launcher
  holds a program's mission-control name, that role, whoever holds the name.
  A worker launched for a program with no mission control is so owned by
  its launcher and counts as a session of its launcher's program (REQ-E1.15).
  When an owning session's row is retired, REQ-E1.14's order applies (the
  program's mission control, else the escalation hub's, else the operator).
  An item owned by the
  mission-control role SHALL be delivered to whichever session holds that
  program's name at the moment of delivery, never to a stored session
  address; one already delivered and unread at a handover is the same item
  in the successor's brief (REQ-C1.10), read once. The item SHALL outlive the
  worker's row. A session's request to retire a worker SHALL be refused
  while an item of that worker is unread, naming it; a status of completed
  SHALL never by itself be grounds to retire. The core's own collection of
  work proven dead (REQ-F1.5) is not held by it.
  *(Cites: D-40, D-9; hub follow-up f-188 (Sources).)*
  *(Amended at amendment 4 2026-12-04: the owner order is REQ-E1.14's and
  the timer REQ-E1.15's, which supersede REQ-E1.3 and REQ-E1.4.)*
- **REQ-F1.7** Every long-lived process planwright starts other than a
  session (the daemon, and a runner or a duty's loop wherever one is still
  started) SHALL be a recorded
  process (REQ-F1.3) carrying the install root it runs from, started so the
  core can end it with its children (a process group; a cgroup scope where
  the host has one). Moving onto a new install (REQ-F1.4) SHALL end every
  recorded process on another root, its children included, before its
  replacement starts, so two versions never watch one program; one the core
  cannot end, and one found running from a root that is not the installed
  one, SHALL be raised as a failure (REQ-E1.17). In direct mode a due timer
  of any program (REQ-E1.15) SHALL fire at the next core call by any session
  on the host, whatever its program, that session being shown nothing of the
  other program; with no session calling nothing fires, which is the
  liveness only service mode adds (REQ-B1.3). The doctor SHALL print, per
  program, its recorded long-lived processes with their roots, or that it
  has none.
  *(Cites: D-41, D-13; REQ-F1.3, REQ-F1.4; hub follow-up f-187 (Sources).)*
  *(Amended at amendment 4 2026-12-04: the timer is REQ-E1.15's, which
  supersedes REQ-E1.4.)*
  *(Amended at amendment 5 2026-12-04: the raise is REQ-E1.17's, which
  supersedes REQ-E1.12.)*

## REQ-G — Cost and throughput

- **REQ-G1.1** A review pass's lens set SHALL be sized from the diff it reviews
  (after the first pass, only the files the previous pass changed), and the loop
  SHALL stop on the first pass that applies nothing.
  *(Cites: D-18; hub follow-ups f-44 and f-55 (Sources); obs:d29ab51b.)*
- **REQ-G1.2** A review loop SHALL carry a round cap and a wall-clock budget as
  config, and reaching either SHALL end the loop with a recorded outcome rather
  than another pass.
  *(Cites: D-18; obs:caefb6a1.)*
- **REQ-G1.3** A hosted reviewer that bills per run (PR-Agent today) SHALL run
  once per pull request, on the final head before the ready flip, plus once
  after each fix round that changes code, and the readiness computation SHALL
  report any other run as a defect.
  *(Cites: D-17; planwright program rule r-59 (Sources).)*
- **REQ-G1.4** A per-file test-time budget SHALL fail a pull request only for a
  file its diff against the merge base touches; an untouched file over budget SHALL be
  retried once and then reported, not failed.
  *(Cites: D-19; hub follow-up f-53 (Sources).)*
- **REQ-G1.19** REQ-G1.4 SHALL govern the per-file test-time limit on a pull
  request's run, and nothing else. On every other CI run of the gate, the
  default branch's among them, a file at or over the limit SHALL fail the run,
  whoever changed it, as guard-coverage REQ-E1.1 has it. The limits on the mean
  time per file and on the slowest shard SHALL fail a pull request whatever
  files it touches. The one retry REQ-G1.4 gives an untouched file SHALL run
  that file alone, never the suite again; a retry that cannot be run, or
  that fails, is named in the report and fails nothing. Where a pull request's diff against the merge
  base cannot be read, every file SHALL count as touched. A local run still only
  warns, whatever it finds over a limit.
  *(Cites: D-54, D-19; REQ-G1.4; guard-coverage REQ-E1.1, REQ-H1.3, D-8
  (Sources).)*
- **REQ-G1.5** The usage ladder (quota-handling's) SHALL live in the core and
  fail closed: an
  unreadable or refused usage or load read SHALL hold launches and raise an
  event, never read as zero.
  *(Cites: D-17; obs:281716e8, obs:f8cb8d43.)*
  **Superseded-by: REQ-G1.11** (2026-12-04) — the usage ladder becomes one
  input to a single launch admission check.
- **REQ-G1.11** (supersedes REQ-G1.5) Every launch SHALL pass one admission
  check in the core, which reads together the usage ladder
  (quota-handling's), the host-wide bound on live working sessions
  (`fleet_host_max_live_workers`) and the program's landing hold, and
  refuses with one message naming each input that held. The ladder and the
  bound SHALL hold the launch kinds `scripts/mission-control-launch.sh`
  holds with them, carried by its side-by-side comparison (REQ-H1.7). The
  landing hold SHALL refuse a launch that would open a new pull request
  while the program's open pull requests that readiness (REQ-C1.6) shows
  not ready to merge number at least the `launch_landing_hold` setting,
  shipped as the program's `fleet_max_parallel_units`; a launch onto an
  existing pull request is never held by it. The check SHALL fail closed:
  an unreadable or refused input holds the launch and raises an event,
  never read as zero or as clear. The launch script's operator-asked pass,
  recorded before the launch, SHALL pass the ladder, the bound and the
  landing hold, never an unreadable input.
  *(Cites: D-44, D-17; REQ-A1.3; obs:281716e8, obs:f8cb8d43; hub rule r-87
  (Sources).)*
  **Superseded-by: REQ-G1.16** (2026-12-24) — the check also reads what the
  launch is for.
- **REQ-G1.16** (supersedes REQ-G1.11) REQ-G1.11 holds, and the check it
  defines SHALL read one more input, the launch's purpose. A launch whose
  settings profile may change a repository, or that has no profile, SHALL name
  the goal it moves, one on the operator's goals list, or state in words the
  reason it serves none.
  - *The list* is a file of the operator's, named by a setting that no
    repository's own settings can give. It names each goal and the specs that
    serve it, each with its repository. The core reads it and never writes it.
  - *Refusal.* A launch that states no reason and names no goal on the list
    SHALL be refused in the check's one message, beside every other input that
    held, naming the goals on the list or saying that it cannot be read. The
    operator-asked pass SHALL NOT pass this input: the operator's ask is a
    reason, and the launch states it.
  - *Not asked.* A mission control, a tower and any other session whose
    profile changes no repository. An urgent fix (a red default branch, a
    security or money fault) is asked, and naming the fault is its reason.
  - *Record.* The goal or reason SHALL be written on the session's row before
    the session starts, and a launch whose record cannot be written SHALL be
    refused. Unless it names its own, a relaunch or a launch onto a pull
    request already open takes the one recorded for that work, a session
    started by another session its starter's, and a worker `/orchestrate`
    dispatches the goal its spec is listed under or, with none or where the
    list or its setting cannot be read, that signed spec as its reason. A
    purpose so taken is not checked again, against the list or its setting.
  - *Queue.* A launch put in a queue SHALL be checked for its purpose then, and
    not queued where a launch would be refused for it. It is replayed with the
    goal or reason it was queued with, and is not checked for one again.
  - *Another host.* A reason's words SHALL stay on the host where they were
    given, since they can quote the operator (REQ-E1.19). That host SHALL write
    them to its own record before it sends the launch, and refuse the launch if
    it cannot. A launch sent to another host SHALL carry its goal, or only the
    fact that a reason was given and which launch holds it. That fact is the
    recorded purpose there, for a relaunch, a queued launch or a child on that
    host too.
  - *No list, or an unreadable one.* With none configured, as shipped, nothing
    is asked, what is given is recorded, and the doctor says no list is
    configured. A list that cannot be read is an unreadable input to a launch
    that names a goal. A setting that cannot be read is one to every launch
    asked, save one that states a reason or takes a recorded purpose: either
    satisfies this input whatever the list holds, so the list is no input to
    that launch.

  Whether a goal or a reason is true is outside what code can judge (D-52).
  *(Cites: D-52, D-44, D-17; REQ-A1.3, REQ-E1.19.)*
- **REQ-G1.17** An unfinished task of a signed spec (one Ready or Active) SHALL
  be started only through `/orchestrate`. The core SHALL refuse any other
  launch that would start one, whether or not a goals list is configured,
  naming the `/orchestrate` step that starts it, and neither a reason nor the
  operator-asked pass SHALL let it through. This rule covers tasks of signed
  specs only: work that is no such task is not held by it. What purpose its
  launch is asked is REQ-G1.16's to say, beside the record REQ-E1.19 has it
  name.
  - *A launch would start a task* when its profile may change a repository, or
    it has none, and its scope (in the launcher's task form) or the
    `/execute-task` line that opens its brief or, for a flight, the caller's
    ask names an unfinished task that has no dispatch record for the launch's
    branch. A launch onto a pull request already open is not refused here;
    REQ-G1.18 judges that pull request.
  - *The dispatch record* SHALL be written only by the core, and kept in the
    decision log (REQ-B1.6): by its own dispatch verb, once the checks
    `/orchestrate` makes before a dispatch have passed, and, each time this
    rule's switch turns on, once for each task then in flight. Apart from that
    recording, a branch, a marker or a session's name SHALL never stand for it.
    A launch that fails after it ends it, and a dispatch sent to another host
    carries it there.
  - *Signed and unfinished* are read from the default branch, never from the
    launch's or the pull request's own. A task whose work has merged is
    finished here. A spec whose status cannot be read counts as signed, and a
    task whose state cannot be read as unfinished.

  *(Cites: D-52; REQ-A1.1, REQ-A1.3, REQ-B1.6.)*
- **REQ-G1.18** Signed work done under another name SHALL be met at the ready
  flip, and work outside the signed plans SHALL be listed.
  - *At the ready flip.* Readiness (REQ-C1.6) SHALL show a pull request not
    ready while it claims an unfinished task of a signed spec that has no
    dispatch record for its branch, unless an operator approval record
    (REQ-E1.5) for its ready flip names its current head. A claim is one of
    three things: a commit's `Planwright-Task` trailer, that line in the
    description, or a task branch's name. A claim that cannot be read holds the
    flip. A pull request that changes only specs is not held: a task may itself
    deliver plan amendments. No claim is judged for a ready flip while
    REQ-G1.17's switch is off, so this rule's shadow window opens only once
    that switch is on and the tasks in flight have their records.
  - *Listed.* A status verb SHALL list a program's launches of the last seven
    days under signed tasks, goals outside them, stated reasons, and none
    given, each with its recorded words or, for a reason held on another host,
    the launch that holds it.
  - *Suspects.* The same list SHALL show each pull request of the program's
    repositories, open now or merged in those seven days, that claims no
    unfinished task of a signed spec but changes a file such a task will
    deliver, with the files and the tasks. An open one is judged by the plans
    on their own default branch when the list is read, a merged one by those
    there just before its merge. Being on the list SHALL never hold a ready
    flip, so the operator may see a suspect only after it has merged. What a
    task will deliver is each path in backquotes in its Deliverables, compared
    whole and only with changes to the repository the task belongs to; a task
    that names no path matches nothing. A plan that cannot be read, or a pull
    request whose claim or changed files cannot be, SHALL be a line of its own
    on the list, saying so. The list waits on no switch.

  *(Cites: D-52, D-11; REQ-A1.1, REQ-C1.6, REQ-E1.5.)*
- **REQ-G1.6** Model and effort tiers SHALL be resolved by the core per launch
  kind and per step, and a shipped default SHALL change only with the
  measured cost and catch data that justify it, cited in the change.
  *(Cites: D-17; model-allocation (Sources).)*
- **REQ-G1.7** A worker expecting to wait past the prompt-cache lifetime (a
  config setting citing its source) SHALL
  end and be relaunched from a generated handover when its wait ends, and a
  supervisor's handover threshold SHALL be derived from the measured
  cost-per-turn curve.
  *(Cites: D-12, D-17; obs:b96eef36, obs:3b1fad05.)*
- **REQ-G1.8** Each slice SHALL report its effect against a baseline taken
  before the first slice (prompts per unit, prompt wait, mission-control turns,
  review time, CI rounds per pull request, handovers per day), and a slice
  whose measure does not move SHALL be raised to the operator before the next
  slice starts. A slice is a task that changes a live decision or session
  outcome; it reports in its own Done-when, and the raise is an Awaiting-input
  entry on the next slice's task, which blocks that task's dispatch until the
  operator answers.
  *(Cites: D-14; control-plane Task 1's baseline (Sources).)*
  **Superseded-by: REQ-G1.9** (2026-12-01) — a slice reports after it goes
  live, and a measure that does not move holds the going live of the slices
  waiting on it.
- **REQ-G1.9** (supersedes REQ-G1.8) Each slice SHALL report its effect
  against a baseline taken before the first slice (prompts per unit, prompt
  wait, mission-control turns, review time, CI rounds per pull request,
  handovers per day). A slice is a task that changes a live decision or
  session outcome. Its report is due in its go-live task (REQ-H1.12), after it
  decides live. A measure that does not move (unchanged; a measure that got
  worse has moved) SHALL be raised to the operator, by the go-live task that
  records the report, as an Awaiting-input entry on each go-live task whose
  Dependencies line names it, which blocks that task's dispatch until the
  operator answers; building a later slice is never held by it.
  *(Cites: D-25; control-plane Task 1's baseline (Sources).)*
- **REQ-G1.10** Within a review pass the project's gates SHALL run after
  the pass's fixes are applied, never once per fix; a gate that fails SHALL
  be put right and run again inside that pass.
  *(Cites: D-42, D-18; hub follow-up f-186 (Sources).)*

## REQ-H — Migration and safety

- **REQ-H1.1** The first slice SHALL be an offline replay of recorded prompt
  envelopes through the decision engine, reporting the share settled per tier
  and every disagreement with what was actually answered, and SHALL fail hard
  if any must-never-allow fixture is allowed.
  *(Cites: D-14; the core-substrate research report (Sources).)*
- **REQ-H1.2** Every slice that decides live SHALL first run in shadow beside
  the path it replaces, logging only, and SHALL go live only after its shadow
  window shows no floor disagreement. The window is a config setting whose
  default is 7 days, and it closes only once it also holds at least one
  logged decision from every session type. A floor disagreement is the new
  path allowing any floor act, or allowing a call the path it replaces
  refused on a floor ground; the new path being stricter is logged, never
  blocking.
  *(Cites: D-14.)*
  *(Amended at kickoff 2026-11-28: the window's default, closing rule and
  failure rule decided.)*
  **Superseded-by: REQ-H1.5** (2026-12-01) — code merges with the live switch
  off, each slice goes live through its own go-live task, and the window
  defaults are set per slice.
- **REQ-H1.5** (supersedes REQ-H1.2) A slice's code SHALL merge with its live
  switch off, changing no session's outcome while off, and SHALL go live only
  through its own go-live task once its shadow window, run beside the path it
  replaces and logging only, has closed clean. The live switch, distinct from
  the kill switch (REQ-H1.3), SHALL be turned on by the core itself once that
  slice's own shadow record shows a clean closed window and the must-allow set
  passes (REQ-H1.6), and never before save on the operator's early go-live
  below; no session SHALL be able to set it, and
  every turn on or off SHALL be logged in the decision log and reported to
  the operator. The window is a config setting whose default is 3 days for
  the sandbox-profile slice (Task 7) and 3 days for the decision-engine slice
  (Task 8), each counted on its own record, 1 day for the slices of Tasks 9 to
  15, and 3 days for the question-check slice (Task 5.1) and for any slice
  added later. For Tasks 7 and 8, which decide
  permissions, a window closes only once it also holds at least one logged
  decision from every session type, and is clean when it closes with no floor
  disagreement: the new path allowing any floor act, or allowing a call the
  path it replaces refused on one of REQ-D1.10's four grounds; the new path
  being stricter is logged, never blocking a window, and is judged by the
  must-allow set instead (REQ-H1.6). For every other slice that replaces a
  path, the window is clean when the new path's result equals the replaced
  path's, on the fields its code task names, for every input the window saw;
  a slice that replaces no path (the question check) is clean when nothing it
  would have refused is in the must-allow set. A window still open at twice
  its configured length SHALL be raised to the operator as an Awaiting-input
  entry on its go-live task. A switch MAY go live in two steps its go-live
  task names, on one program first and then everywhere; the core turns on
  each step only on the same clean window and passing must-allow set, and the
  second only once the first step's slice report is recorded. The operator
  alone MAY switch a slice live before its window closes, by an operator
  approval record naming the slice (REQ-E1.5); the must-allow set still has
  to pass, the core performs the switch, and it is logged and reported; no
  session can do it on its own. Switching a slice back off, or back to its
  trial, is one operator act the core performs the same way. The early
  go-live is itself a setting the operator can turn off or replace; while it
  is off, no slice goes live before its window closes. One live-switch
  mechanism (Task 1.5) serves every
  slice.
  *(Cites: D-25, D-14; delta walk 2026-11-30.)*
  **Superseded-by: REQ-H1.12** (2026-12-22) — what spoils a window moves to
  REQ-H1.14, which counts only differences the check could judge and the
  slice did not intend.
- **REQ-H1.12** (supersedes REQ-H1.5) A slice's code SHALL merge with its live
  switch off, changing no session's outcome while off, and SHALL go live only
  through its own go-live task once its shadow window, run beside the path it
  replaces and logging only, has closed clean (REQ-H1.14). The live switch,
  distinct from the kill switch (REQ-H1.3), SHALL be turned on by the core
  itself once that slice's own shadow record shows a clean closed window and
  the must-allow set passes (REQ-H1.6), and never before save on the
  operator's early go-live below; no session SHALL be able to set it, and
  every turn on or off SHALL be logged in the decision log and reported to
  the operator. The window is a config setting whose default is 3 days for
  the sandbox-profile slice (Task 7) and 3 days for the decision-engine slice
  (Task 8), each counted on its own record, 1 day for the slices of Tasks 9 to
  15, and 3 days for the question-check slice (Task 5.1) and for any slice
  added later. For Tasks 7 and 8, which decide permissions, a window closes
  only once it also holds at least one logged decision from every session
  type. A window still open at twice its configured length SHALL be raised to
  the operator as an Awaiting-input entry on its go-live task. A switch MAY go
  live in two steps its go-live task names, on one program first and then
  everywhere; the core turns on each step only on a clean closed window of the
  check as it then stands and a passing must-allow set, and the second only
  once the first step's slice report is recorded. The operator alone MAY
  switch a slice live before its window closes, save one held under
  REQ-H1.15, by an operator approval record naming the slice (REQ-E1.5);
  the must-allow set still has to pass, the core performs the switch, and it
  is logged and reported; no session can do it on its own. Switching a slice
  back off, or back to its trial, is one operator act the core performs the
  same way. The early go-live is itself a setting the operator can turn off
  or replace; while it is off, no slice goes live before its window closes.
  One live-switch mechanism (Task 1.5) serves every slice.
  *(Cites: D-49, D-25, D-14.)*
  *(Amended at amendment 10 2026-12-25: two checks of Task 15 that
  judge a change only in the project's gate carry no live switch and apply once
  merged, REQ-H1.16.)*
- **REQ-H1.16** REQ-H1.12 holds, save that two checks of Task 15 SHALL merge with
  no live switch, shadow window or go-live step, and SHALL apply from the merge:
  the per-file test-time rule (REQ-G1.4, REQ-G1.19), and the defaults check
  (REQ-G1.6), which fails a change to a shipped default of a cost measure D-17
  lists that cites no measurement. The citation is a line in the defaults file
  naming the committed file that measures the setting, that line or that file new
  or changed in the same change, and the check SHALL fail
  where it cannot read what changed. Each SHALL decide only its own result in the
  project's gate, and no hook, core verb or launch SHALL call it by itself. A run
  of the project's whole gate, by a session or a review pass, is no such call. The
  way back from either is a revert of its change. REQ-H1.12 holds for every other
  mechanism, that task's launch admission check and model tiers included.
  Neither check is a slice (REQ-G1.9), so REQ-H1.14's rule for a slice that
  replaces no path, REQ-H1.6's must-allow gate and the slice report do not reach
  them. In their place the task's tests SHALL show each check passing the changes
  it must let through, as well as failing the ones it must stop.
  *(Cites: D-53, D-25, D-17; REQ-G1.4, REQ-G1.6, REQ-G1.9, REQ-G1.19.)*
- **REQ-H1.14** A shadow window is clean when it closes holding no difference,
  and unclean from the first one it holds. An input this requirement leaves
  uncounted SHALL be logged with the reason, tallied in the window apart from
  the differences, and shown with them when the window closes.
  - *A slice that decides permissions* (Tasks 7 and 8) differs, a floor
    disagreement in REQ-D1.13's words, when it allows a floor act
    (REQ-D1.10), or a call the path it replaces refused on one of the floor's
    four grounds, save a stopped act below. A call holding an act the floor
    is sure of is a floor act, whatever else in it is unread. The new path
    being stricter is no difference; the must-allow set judges it
    (REQ-H1.6).
  - *An unread call* is one whose act the floor cannot work out. The engine
    allowing one breaks REQ-D1.10 and is a difference. The sandbox profile
    allowing one is logged as unread and is not, but its window SHALL NOT
    close until all three of these hold:
    - the unread share, the unread calls among all the shell calls the profile
      allowed in the window, is at or under the limit the operator approved
      (D-49);
    - a sample of the unread calls has been reviewed. The core draws it at
      random and once, when every other condition of the close holds, from the
      unread calls logged by then; a later unread call joins neither the
      sample nor the share, and any difference logged before the close still
      spoils the window. A session other than the one running the go-live task
      reads each drawn call, and its record names it. One the reader cannot
      judge goes to the operator, the window staying open until they rule, and
      counts as they rule. A drawn call that is a floor act, that the operator
      cannot judge either, or whose text can no longer be read, is a
      difference unless it is a stopped act. The operator's rulings SHALL be
      counted only from an approval record (REQ-E1.5) or, until those are
      written live, from a rulings file that names each call by its id and
      never its text. The core SHALL read that file from the forge, on the
      default branch of the repository the installed release names, never one
      a caller or a checkout names, and count a ruling only on a drawn call
      its reader had recorded as one it could not judge, merged by the
      operator after the core showed them that call. The first verdict
      recorded on a drawn call stands, whatever becomes of its review;
    - a run the core recorded, on the host the window ran on and for the
      profile version it judges, has shown the real sandbox refusing the
      writes the profile denies.

    The limit and the sample's size SHALL be read from the installed release's
    own defaults, never from another settings layer or a root a caller names.
    The unread share SHALL be shown when the window closes, by session type as
    well, and in the slice report.
  - *A stopped act* is a floor act, or a call a guard refused on a floor
    ground, that the sandbox profile allows and something else stops, an
    unread call so stopped included. It is kept by its session and tool-use id
    and judged when the window closes or ends: it is logged as stopped and is
    not a difference only where the stop is on record by then. A guard in
    front counts by its logged denial of that one call. The sandbox counts by
    a rule of the profile (a write it denies, a credential it hides that the
    act cannot do without) that a run recorded as above has shown stopping the
    same act by the same tool and the same path or credential, matched by
    code; it stops a call only when it stops every floor act in it, and never
    one with a part still unread.
  - *A slice that replaces a path* differs when its result is not the replaced
    path's, on the fields its code task names, for any input the window saw,
    save an intended difference. An intended difference is one the slice's
    package lists, each entry naming the requirement that asks for it, tested
    with a case it excuses and a near miss it does not, and matched by code on
    the compared results and the records and heads the comparison reads,
    never on a session's word. An input an entry cannot tell from its near
    miss is a difference.
  - *A slice that replaces no path* (the question check) differs when it would
    have refused a call the must-allow set holds.

  *(Cites: D-49, D-25; REQ-D1.10, REQ-H1.6.)*
- **REQ-H1.17** In the step machine's trial, beside what REQ-H1.14 asks:
  - *A completion the trial never compared* SHALL NOT clear a refusal the machine
    made earlier in that run. The refusal counts with the next completion of the
    run that is compared. The completion passed over is itself one uncounted input
    (REQ-H1.14), logged and tallied by then at the latest, its reason "not
    compared" where no other was kept; a refusal of that completion is part of it
    and is not carried on. Where the run has no later completion that is compared,
    this asks nothing.
  - *A refusal for a last pass that applied a change* (REQ-C1.4, REQ-C1.14) SHALL
    be excused as an intended difference only where the records show the change:
    the deciding review's own loop record for a change its last pass applied, that
    record and the step's end head for a commit after the pass, and the two heads
    of any other step REQ-C1.14 counts as such a pass. Where the deciding review
    has no loop record, or one holding no pass, its recorded outcome says a
    change was applied and no step behind it moved the head, the refusal is a
    difference. A completion whose loop
    record cannot be read is not compared, save where the machine also refuses it,
    or a step whose refusal counts with it, for a reason no entry lists.
  - *The loop records it reads.* The shipped `polish` and `self-review` skills
    SHALL each keep a loop record where they run as a step; a self-review that is
    itself a pass of `polish` keeps none. The loop of a review that makes one pass
    by design SHALL be started as such, refuse a second pass, and be no input of
    the review loop's own trial.

  *(Cites: D-55, D-49; REQ-C1.4, REQ-C1.14, REQ-H1.14.)*
- **REQ-H1.11** The version of a slice's check its shadow record judges SHALL
  be the digest of the slice's own code together with, for a slice that reads
  rules, the digest of those rules, and never the executable's build. A
  slice's own code is the files of the package its live-switch registration
  names, test files left out, and its digest SHALL be derived from those files
  by every build, never kept by hand.

  A different version is a changed check, with the consequences D-33 and the
  live-switch mechanism give it (Task 1.5). A release that changes neither the
  slice's code nor its rules SHALL leave its window, open or closed, and its
  switch as they were, whichever release's sessions observe it, except the
  first release recording versions in this form (D-48).
  *(Cites: D-48, D-25, D-33.)*
  **Superseded-by: REQ-H1.13** (2026-12-22) — a changed check also ends an
  unclean window, and a window keys on the code that judges its differences
  too.
- **REQ-H1.13** (supersedes REQ-H1.11) The version of a slice's check its
  shadow record judges SHALL be the digest of the slice's own code together
  with, for a slice that reads rules, the digest of those rules, and never the
  executable's build. A slice's own code is the files of the package its
  live-switch registration names, test files left out. Where the code that
  judges whether an input is a difference (REQ-H1.14) lies outside that
  package, the registration SHALL name each package of it too (D-50 lists
  them), and a window SHALL key on their digest as well. Each digest SHALL be
  derived from the files by every build, never kept by hand.

  A change to any of them SHALL end the slice's window, open or closed, clean
  or unclean, and so SHALL the first record of a version or a judging digest
  the window held none of. A new window, opening with the slice's next input,
  SHALL run its whole configured length with nothing carried over; a slice
  live everywhere opens none. A changed version SHALL also turn a live switch
  off; changed judging code alone SHALL leave it on. A switch the operator
  turned off stays off. A release that changes none of them SHALL leave the
  window and the switch as they were, whichever release's sessions observe it.

  An ended window SHALL be kept, with its dates, what it counted and the
  digests it recorded, and every one ended since the slice's switch was last
  on SHALL be shown wherever the present one's state is printed and when the
  switch is turned on. The ending of an unclean window SHALL be reported to
  the operator, naming what it was unclean on and which digest changed. A pull
  request that changes a package a registration names, test files included,
  the rules a slice reads, the registrations, the live-switch mechanism or the
  rulings file (REQ-H1.14) SHALL be merged only by the operator, every
  automatic merge class refusing it, and a check SHALL mark on it each slice
  whose window its merge ends.
  *(Cites: D-50, D-48, D-25, D-33.)*
- **REQ-H1.15** The core's own turn (`planwright live-switch evaluate`) SHALL
  name one slice, a turn naming none being refused, and SHALL be run only on
  an installed release that turns the slice's switch on for no version of the
  check but the one its window judged and, for the engine, the must-allow set
  judged, and that counts no trial input under a version other than the one
  that judged it; that writes each log entry before the shadow record made
  from it; and that holds every other fix listed for the slice in its go-live
  task's parked entry (`tasks.md`, Awaiting input). A fix found to be needed
  SHALL be listed there before the turn is run, an entry with none SHALL say
  so, and a slice with no entry SHALL NOT be judged; a fix leaves the list
  only in a change the operator merges, which the go-live record cites. The
  engine's switch SHALL NOT be turned on by any act until the findings
  recorded for Task 8.1 are settled: its registration SHALL carry a hold that
  every turn, and every act that would turn the switch on, refuses on and
  names, and under which the switch reads as off, removed by the change that
  settles the last of them; its removal SHALL leave the switch off until a
  later turn or act turns it on. Until the installed release refuses a turn
  naming no slice, none SHALL be run.
  *(Cites: D-51, D-25; REQ-H1.6.)*
- **REQ-H1.3** The core SHALL ship a kill switch that returns every session to
  the shell path in one act, and the kill switch SHALL never loosen the floor.
  The shell path is the retained pre-shim script bodies the switch selects;
  the switch SHALL be thrown only on an operator approval record, SHALL be
  logged, and SHALL leave the engine running in shadow and the settings floor
  in force.
  *(Cites: D-14; control-plane REQ-I (Sources).)*
- **REQ-H1.4** Every policy and guard task SHALL land its failing fixtures
  first: the must-never-allow set (every floor act in every spelling the
  guard-coverage corpus holds) and a positive control that proves the harness
  can fail.
  *(Cites: D-14; guard-coverage (Sources); obs:e9f5cc37.)*
- **REQ-H1.6** A must-allow set of recorded false refusals (calls the engine
  or today's guards refused or asked about that should have run) SHALL gate
  every go-live task: the go-live is refused while any case in the set is
  refused or asked. Each case SHALL carry its recorded refusal, its source and
  who gave its expected answer, marked when only planwright asserted it; where
  the expected answer is that a typed verb performs the act, a missing verb is
  a failing case, never a dropped one. Where a case and the must-never-allow
  set (REQ-H1.4) disagree, the must-never-allow set wins and the case is
  raised to the operator.
  *(Cites: D-26.)*
- **REQ-H1.7** A slice that moves a shell script's body into the core SHALL
  commit a side-by-side comparison of the moved script against its shell
  original over recorded cases (arguments, output, error kind and exit code),
  and the comparison SHALL pass before the shim replaces the body; removing a
  shell original stays human-directed (REQ-B1.5).
  *(Cites: D-34, D-14.)*
- **REQ-H1.8** A slice that moves a hook's work into the core SHALL pass a
  per-call speed check, measured on the same runner in the same run, that
  fails CI when the core's median call over a fixed run count exceeds the shell
  median by more than the shell measurement's own run-to-run spread, on any
  platform of the CI matrix.
  *(Cites: D-34, D-14.)*

- **REQ-H1.9** The core SHALL ship an operator-only backup mode, off by
  default, for a broken core: it SHALL be turned on only by an operator
  approval record (as REQ-H1.3's kill switch is) that the shim checks without
  the core, its state file and the expiry setting being files a session can
  neither write nor edit (the floor's fourth kind), and while on, sessions SHALL
  run under Claude Code's own permission rules and its auto-mode classifier
  instead of the core's engine, with the settings floor (REQ-D1.3) still
  holding the four kinds of act. The mode SHALL expire on its own after a
  configured time, shipped as 1 hour and changeable in the configuration
  defaults file, SHALL work with no executable present, and SHALL log every
  call made while it is on, to a file the log does not need the core to
  write.
  *(Cites: D-35, D-14; the operator's answers at amendment 2, 2026-12-02.)*

## REQ-I — Supersession

- **REQ-I1.1** Once this spec is signed off, control-plane SHALL be marked
  Superseded with a pointer to this bundle; its landed baseline (Task 1)
  stands; its fail-closed, prose-retirement, policy-as-data, dedupe, safety
  and request-ledger meaning SHALL be carried by REQ-A1.2, REQ-A1.3,
  REQ-E1.1, REQ-E1.19, REQ-E1.7 and REQ-H1.3; and every other requirement and
  stub task of it SHALL be named as carried, dropped or deferred in its
  supersession amendment (Task 2).
  *(Cites: D-16.)*
  *(Amended at amendment 5 2026-12-04: the ledger's meaning is carried by
  REQ-E1.19, which supersedes REQ-E1.8.)*
- **REQ-I1.2** universal-binary's unbuilt verdict and migration tasks (Tasks 9
  to 14 at this sign-off) SHALL be retired by an amendment of that bundle
  citing this one, its landed baselines and bake-off data standing as this
  spec's evidence and its Task 10 delivery design carried into this bundle's
  Task 3.
  *(Cites: D-2, D-16.)*
- **REQ-I1.3** worker-permission-ergonomics' guard mechanism SHALL be replaced
  by REQ-D, keeping its outcomes (no model in the routine approval path, the
  deny floor), and execution-backends D-5 and worker-permission-ergonomics
  REQ-F1.2 SHALL each be superseded by a new record in its bundle so the
  engine may answer prompts.
  *(Cites: D-7, D-16.)*
- **REQ-I1.4** The bootstrap bundle's decision that the validator, hooks and
  writer scripts are portable shell SHALL carry a superseded-by note naming the
  Go decision (D-2), recorded by the amendment ritual, and a check SHALL fail
  when the note is missing or the old decision's wording changes.
  *(Cites: D-34, D-2; bootstrap D-34.)*
- **REQ-I1.5** The security-posture line that scripts are plain portable shell,
  small enough to read and gated by the self-hosting guards SHALL be reworded
  as language-neutral auditability criteria (source in the repository, a
  reproducible build, a pinned checksum, invocation by a resolved literal
  absolute path, and lint plus secret scan for the language under the check
  aggregate), with a docs page, preserving every normative token the original
  carried (each modal verb with the duty it attaches to).
  *(Cites: D-34, D-2.)*

## Changelog

- 2026-11-27: Drafted by `/spec-draft` from the hub's revamp follow-ups, the
  core-substrate research report, the work-machine lessons, the pending notes
  and the observations accumulator (Sources).
- 2026-11-28: Edited in place during the `/spec-kickoff` walk with the
  operator; the decisions and the full fix list are in `kickoff-brief.md`.
- 2026-12-01: Amendment 1, walked with the operator; the record is in
  `kickoff-brief.md`'s amendment log. Slice code merges with its live switch
  off and each slice goes live through its own go-live task (REQ-H1.2
  superseded by REQ-H1.5, REQ-G1.8 by REQ-G1.9); the floor holds four kinds
  of act and the rest passes on (REQ-A1.4 by REQ-A1.6, REQ-D1.2 by
  REQ-D1.10); a pull-request review is its own verb (REQ-D1.6 by REQ-D1.11);
  the guard-removal span (REQ-D1.9 by REQ-D1.13) and the request-ledger
  changes (REQ-E1.6 by REQ-E1.8) from the 2026-11-30 delta walk; new
  REQ-A1.7, REQ-B1.10, REQ-C1.9, REQ-D1.12, REQ-E1.9, REQ-E1.10, REQ-E1.11,
  REQ-F1.5 and REQ-H1.6.
- 2026-12-02: Amendment 1 fix after review on its pull request (the record
  is in `kickoff-brief.md`): REQ-H1.5 lets a switch go live on one program
  first, then everywhere, lets the operator alone switch a slice live early
  or back (itself a setting the operator can turn off), and gives the
  question check and any slice added later a 3-day default trial;
  Task 1.5 builds the two-step switch; Task 7.1 uses it; Task 16 waits on
  Task 5.2.
- 2026-12-02: Amendment 2, walked with the operator; the record is in
  `kickoff-brief.md`'s amendment log. Gives each piece the operator kept from
  universal-binary's retirement (its REQ-H1.1) a home here: new REQ-B1.11 to
  REQ-B1.16 (release notice and name check, quiet pre-download, macOS
  first-run test, placement guard, mirror and offline settings, fresh-machine
  record), REQ-A1.8 and REQ-A1.9 (fake clock, workflow-step rule), REQ-H1.7
  and REQ-H1.8 (side-by-side comparison, hook speed check), REQ-I1.4 and
  REQ-I1.5 (bootstrap note and check, doctrine restatement). No existing
  requirement changes meaning.
- 2026-12-02: Amendment 2 failure-handling re-walk on the same pull request
  (the record is in `kickoff-brief.md`). REQ-B1.17 supersedes REQ-B1.7: a
  failed fetch or verification retries, then keeps the last verified copy
  running with a warning, instead of refusing outright. New REQ-B1.18 (with
  no verified copy only the listed safety hooks block, naming one repair
  command; every other hook skips with a warning) and REQ-H1.9 (operator-only
  backup mode). REQ-B1.12 and REQ-B1.15 reworded in place: amendment 2's
  reserved exit and no-executable kill switch are dropped.
- 2026-12-03: Amendment 3, drafted for its walk with the operator (the
  record goes in `kickoff-brief.md`'s amendment log at sign-off). One
  failure class, mission control turning the operator into its worker:
  REQ-C1.10 supersedes REQ-C1.7 (the brief from the store alone, no brief
  text from a session); new REQ-E1.12 (into the session the operator works
  in, only what comes from a record), REQ-E1.13 (a refused core verb
  recorded and raised by the core), REQ-F1.6 (a worker's result kept as an
  inbox item until read), REQ-F1.7 (every long-lived process recorded with
  its install root, timers firing host-wide in direct mode) and REQ-A1.10 (a
  rule carries a review date or is standing). New REQ-G1.10 (a review
  pass's gates run once). Tasks 5, 8, 10, 13, 13.2, 14, 14.1 and 16 carry
  them; no task is added.
- 2026-12-04: Amendment 4, drafted for its walk with the operator (the
  record goes in `kickoff-brief.md`'s amendment log at sign-off). The gaps a
  review of the whole plan found: REQ-D1.14 supersedes REQ-D1.12 (an open
  gap holds back the guards' removal, the forge's rules read, a release
  published by a release worker only after its pull request merged);
  REQ-E1.14 and REQ-E1.15 supersede REQ-E1.3 and REQ-E1.4 (the escalation
  hub before the operator); REQ-G1.11 supersedes
  REQ-G1.5 (one launch admission check with a landing hold); new REQ-C1.11
  (operator-facing changes ready only on the operator's record) and
  REQ-E1.16 (a refusal closes as fixed only on its replay). REQ-F1.6's
  restatement of the owner order now follows REQ-E1.14. Expression-only:
  pointers to the superseded requirements in REQ-A1.6, REQ-E1.12, REQ-F1.6,
  REQ-F1.7 and design D-24, D-36 and D-40 name their successors; the
  Sources entries for hub rules carry each rule's date and words and say
  where it went; REQ-G1.3 and design D-1's alternatives name the program
  rule they cite as one. Tasks 6, 8, 8.1, 9, 9.1, 10, 12, 13, 15 and 16
  carry them; no task is added.
- 2026-12-04: Amendment 5, drafted for its walk with the operator (the
  record goes in `kickoff-brief.md`'s amendment log at sign-off). One
  principle, agents finish every act but the ones the floor holds and a
  refusal names where the act goes, and a removal list (D-45): REQ-E1.17
  supersedes REQ-E1.12 (a command reaches the operator only for an act the
  floor holds; the shown-refusal case is removed); REQ-D1.15 supersedes
  REQ-D1.7 (an agent brings a published spec branch up to date with main,
  and the operator's own git configuration refuses no push); REQ-A1.11
  supersedes REQ-A1.10 (a rule says what it replaces, or nothing);
  REQ-E1.19 supersedes REQ-E1.8 (an ask closes only once the operator has
  seen its outcome, never on a worker's word, and a parked step, a missed
  date and a corrected result stay on the ledger); new
  REQ-D1.16 (a refusal carries the path, never a command for the operator)
  and REQ-E1.18 (a due follow-up still open is an inbox item with an
  owner and the escalation timer); new design D-45, which supersedes D-6,
  D-37, D-38, D-39, D-43 and D-44 in part. Expression-only:
  pointers to the superseded requirements in REQ-C1.10, REQ-D1.14, REQ-E1.13,
  REQ-E1.16, REQ-F1.7 and REQ-I1.1, and in design D-6, D-36 and D-44, name
  their successors.
  Tasks 6, 8 and 13 carry them, Task 13.2's citation following; no task is
  added. After this amendment signs, this
  bundle takes no further amendment until every task of it has merged,
  except a safety fix that cannot wait, which the operator judges (D-45).
- 2026-12-18: Amendment 7, declared by the operator under D-45's freeze,
  walked and signed off (the record is in `kickoff-brief.md`'s amendment
  log; signing lifts the freeze for this amendment only).
  New REQ-H1.11 (a slice's shadow window restarts when its own code or its
  rules change, not on a release that leaves both alone) and design D-48,
  with a pointer from D-33; new Task 5.3 builds it, and Task 5.2 waits on
  it. The deferred Task 1.1 entry's gate now names amendment 6. No
  requirement is superseded.
- 2026-12-22: Amendment 8, opened by mission control and drafted for its walk
  with the operator, whose sign-off decides whether D-45's freeze lifts for it
  (the record is in `kickoff-brief.md`'s amendment log). REQ-H1.12 supersedes
  REQ-H1.5: each step of a two-step switch needs a clean window of the check
  as it then stands, a held slice has no early go-live, and its rule for a
  clean window moves to new REQ-H1.14 (an unread call, a stopped act and an
  intended difference are logged and not counted, each under conditions;
  design D-49); REQ-H1.13 supersedes REQ-H1.11 (a changed check also ends an
  unclean window; design D-50); new REQ-H1.15 splits the bar on the core's
  go-live turn by slice (design D-51). New Tasks 1.9, 7.2, 11.2 and 14.2 build
  them; Tasks 7.1, 11.1 and 14.1 wait on theirs, and the parked entries of
  Tasks 5.2 and 8.1 follow the split. Expression-only: REQ-G1.9, D-25's window
  defaults and the unmerged tasks that cited REQ-H1.5 or REQ-H1.11 name the
  successors.
- 2026-12-24: Amendment 9, drafted at the operator's ask for a walk with them,
  whose sign-off decides whether D-45's freeze lifts for it (the record is in
  `kickoff-brief.md`'s amendment log). REQ-G1.16 supersedes REQ-G1.11: the
  launch check also reads what a launch is for, a goal on the operator's list
  or a stated reason. New REQ-G1.17 (a signed task starts only through
  `/orchestrate`) and REQ-G1.18 (signed work under another name is held at the
  ready flip, and work outside the plans is listed); design D-52. New Tasks
  15.2 and 15.3 build them, and Task 15.1 waits on Tasks 15.3 and 12.1.
  Expression-only: Task 15's citation names the successor.
- 2026-12-25: Amendment 10 (its sign-off record is in `kickoff-brief.md`'s
  amendment log; signing it lifts D-45's freeze for this amendment only). New
  REQ-H1.16, an exception to REQ-H1.12 (noted there and in its test entry), and
  design D-53, which supersedes D-25
  in part: Task 15's per-file test-time rule and its defaults check judge a
  change only in the project's gate, so they apply once merged, with no live
  switch, and a revert is the way back. New REQ-G1.19 (where the per-file
  test-time rule holds beside guard-coverage's; design D-54); new REQ-C1.14
  (what the last review pass is) and REQ-H1.17 (what the step machine's trial
  counts), design D-55, which supersedes D-49 in part. New Task 11.3 builds the
  last two, and Task 11.1 waits on it. Tasks 15 and 15.1 and the tasks
  introduction follow, Task 15 listing its two slices' intended differences;
  Tasks 11.1 and 15.1 gain the parked entries REQ-H1.15 asks for; and REQ-G1.6's
  test entry names the cost measures' defaults.

## Sources

- **The operator's revamp words (pinned altitude claim).** 2026-11-24, hub
  rule r-110: "for the revamp I thought we were rewriting the core and
  actually make things work mechanically and add all cost-saving measures,
  approval issues, etc"; 2026-11-27, hub picklist: "Start now but will it
  include the revamped deterministic core?" (answered yes: the deterministic
  core is the centre of this spec).
- **The operator's drafting answers** (hub picklist, 2026-11-28): Go for the
  core (D-2); the engine may answer prompts outside the floor (D-7);
  supersede control-plane and universal-binary's unbuilt tasks (D-16); turn
  on the OS sandbox for workers on planwright's Linux host, its missing
  package added through dotfiles (D-22).
- **The hub's draft brief (pinned altitude claim).** 2026-11-27: "Nothing
  relies on agents remembering instructions. A worker cannot record a step it
  did not run, and cannot record a time it did not observe."
- **Hub follow-ups f-41 to f-59** (mission-control hub knowledge base), the
  weekend-revamp inputs: f-42 approval flow; f-43 guard model (pinned claim:
  "hard-block only irreversible or outward acts"); f-44 and f-55 polish time;
  f-45 prompt delivery; f-46 lost owner rows; f-47 the other machine's gap
  batches; f-48 record stamps, launch scope and config resolution; f-49 the
  substrate research ask; f-52 hook edits, record end heads and posture
  diagnostics; f-53 test-time budget; f-54 push-guard convergence; f-56
  prompt-record times; f-57 the kickoff publish path; f-58 approval waits;
  f-59 the human-gates follow-up build.
- **The core-substrate research report** (research session, hub knowledge
  base, 2026-11-26): the one-binary-plus-SQLite recommendation, the decision
  engine tiers, the sandbox and typed-verb findings, the bare-mode risk, the
  measured prompt and wait figures for this host, and the migration order.
- **The work-machine lessons** (hub knowledge base), generic lessons only:
  version-pinned allow rules, self-modification refusals, literal allow
  matching, per-prompt approval cost, fixing at the root in the plugin, held
  pushes that stay denied, guards refusing plain reads beside a pipe, stacked
  pull requests with no agent path, and frame writes that hang.
- **The 2026-11-27 push bypasses:** an `--end-of-options` option swallow and
  brace or glob expansion of push option words, both reaching main with no
  prompt (planwright pull request #1191).
- **planwright program rules** (the planwright program's rule store, not
  the hub's): r-46 (2026-11-07: every gap found in operating planwright is
  fixed in planwright's shipped defaults, scripts, duties and docs), r-59
  (2026-11-17: PR-Agent runs once per pull request, on its final head).
- **Hub rules**, each standing on its date and words: r-104 (2026-11-23:
  the freeze this spec ends; replaced by r-119 on 2026-11-30), r-111
  (2026-11-24: the narrow worker allow-list exception; retired with the
  freeze on 2026-12-03), r-114 (2026-11-26: the panel-review cap; carried
  as r-199 on 2026-12-03).
- **Pending notes** (read, not consumed: each stays with its owning bundle):
  `deterministic-worker-approvals.md`, `worker-permission-ergonomics-amendment.md`,
  `isolated-remote-workers.md`, `review-effectiveness-research.md`,
  `mission-control-handover-200k-amendment.md`, `fleet-idle-worker-end-amendment.md`,
  `model-allocation-review-sonnet-amendment.md`, `supervisor-cost-tiering-amendment.md`,
  `custom-steps-heavy-run-bound-amendment.md`, `selector-cross-spec-edges.md`.
- **Prior bundles:** control-plane (superseded here: REQ-A1.3, REQ-A1.4,
  REQ-D, REQ-I, REQ-J and Task 1's baseline); universal-binary (REQ-B1.1, the
  landed Tasks 1 to 8, Task 10's delivery design, and the unsigned verdict
  draft); worker-permission-ergonomics; execution-backends D-5; human-gates
  REQ-A1.1; guard-coverage's fixture corpus and its REQ-E1.1,
  REQ-H1.3 and D-8; harness-rebaseline's permission
  trial; review-effectiveness; model-allocation; fleet-autonomy;
  quota-handling; mission-control.
- **The operator's amendment 1 direction** (hub rule r-135, 2026-12-01,
  "Keep four, drop the rest (Recommended)"): the floor holds only merges,
  messages to people, force-push or deletion of other branches (spec branches
  included), and secrets or an agent editing its own permissions or guards;
  everything else runs, local work with no prompt and outward acts through
  the typed verbs; the old guards stay until the core replaces them. The
  rule was merged into hub rule r-177 on 2026-12-03; the words and date
  above stand without its id.
- **The operator's amendment 3 ask** (hub, 2026-12-03, the hub's decision
  log, entries decisions-202612-99 to decisions-202612-102): "what is any
  hub good for if they are never able to correctly handle their workers";
  "you made me your main worker absorbing the brunt of the cognitive load";
  "What's the point if we only fix it for this session?". Hub rule r-143 (no
  pile-up) is the bar each piece is held to: the failure it prevents, how
  often it happened, what it costs, what it removes (D-36).
- **Amendment 3's evidence** (this host, read 2026-12-03): hub rule r-83
  (the hub answers a blocked mission control's prompts, 2026-11-13),
  withdrawn by r-124 on 2026-11-30 and still cited as in force by the
  dotfiles program's hand-written successor brief of 2026-12-01; r-172,
  whose dotfiles clause is the standing workaround; the classifier refusals
  in the programs' decision logs; the planwright program's follow-ups f-182
  (corrections not logged), f-184 (routine turns in the operator's pane),
  f-186 (where polish time goes), f-187 (commands handed to the operator, a
  runner that does not move itself onto a new version) and f-188 (a
  finished worker's result never read); two generic gaps reported from
  another host in work-hub batch 0122 (a worker with no owner answerable
  only by takeover; a mission-control address stale within the hour); the
  previous version's watcher
  loops found running beside the new runner on three programs; planwright
  program rules r-57, r-59 and r-60, each past the date in its own text and
  still loaded into the 2026-12-03 briefs with no check printing anything;
  three operator-stated deadlines in the planwright program's dates file,
  met by 2026-12-03 and still raising a deadline event each day, the
  deadline script having no verb that closes a date.
- **Amendment 4's evidence** (this host, read 2026-12-04): a review of the
  whole plan after amendment 3 found eight gaps, which the operator sent to
  their own amendment (D-36). Hub rules: r-23 (2026-11-09: a change to what
  the operator sees stays a draft until they have seen it running and said
  yes), r-87 (2026-11-14: landing comes before launching, no new draft
  while the program's open pull requests are red, unreviewed or waiting on
  CI; still named by r-180 on 2026-12-03), r-118 (2026-11-30: nothing is
  called fixed until the case that failed passes on the machine where it
  failed, on the installed version; "I'm always told it's fixed only to
  keep failing"), r-191 (2026-12-03: other programs bring operator-bound
  asks to the hub, which alone pushes the operator), r-51 (2026-11-13:
  publishing a planwright release is the hub's, never the operator's; once
  the operator merges a release pull request, a launched release worker
  fast-forwards main and runs the release script; "You were publishing for
  me all this time, what happened?"). The forge's rules on planwright's
  repository, read 2026-12-04: one on the default branch (pull request
  required, no force-push, no deletion) and one on `v*` tags (no creation,
  update or deletion, repository admins exempt). The operator's answer at
  the approval, 2026-12-04: "Yes I approve that but i wonder if I'm
  approving a rule that would prevent pushes", the hub having proposed the
  release worker's publish in place of a refusal. The escalation-hub
  setting: `mission_control_escalation_hub` in the configuration defaults
  file, read by the shell escalation script, which raises what a program's
  mission control left unanswered to the hub first and to the operator at
  twice the window. The launch script's two holds (usage and host-wide
  bound), each with its own refusal (`scripts/mission-control-launch.sh`).
- **Claude Code hooks reference** (official documentation, read 2026-12-03):
  a `PermissionDenied` event fires when the auto-mode classifier denies a
  call, carrying the tool name, input, call id and reason, and does not
  fire for a denied permission dialog or a deny rule; no hook hides text a
  session already produced; a `MessageDisplay` event can replace what is
  shown.
- **Doctrine:** storage-classes, human-gates, autopilot-reflex,
  customization-boundary.
- **Claude Code permission precedence** (official permissions and sandboxing
  documentation, as read by the research report on 2026-11-26): deny, then
  ask, then allow; an ask rule still prompts when a hook allows.
- **Observations consumed:** the fragments archived with this bundle under
  `specs/_observations/archive/`, each carrying
  `Consumed-by: specs/core-rewrite`, cited as `obs:<uid>` where a requirement
  or decision uses one directly; the rest are consumed as corpus input to the
  must-never-allow fixtures (REQ-H1.4) and the replay (REQ-H1.1).
- **Amendment 5's evidence** (this host, read 2026-12-04). The operator's
  ask at the hub (the hub's decision log, 2026-12-03 and 2026-12-04): "they
  call me chore master 5000"; "you were quick to give up and ALWAYS default
  to give me chores; i told you the command won't work ... I need you to
  get to the bottom of both and fix it";
  "I see your solution is to keep piling on. Add that as another big failure
  that need fixing"; "I just want to work without dumb unnecessary
  blockers", and, offered a consolidation followed by a freeze or a sweep
  for more gaps, "Should we do the first two?". **The 2026-12-04 sync
  push:** a worker's push of a merge of main onto amendment 4's published
  branch was refused. The merge had conflicted in the spec's own files (main
  held amendment 3 as one squashed commit), and the worker resolved it by
  keeping the signed side: the pushed result left the spec folder identical
  to the signed commit and everything else identical to main. The refusal
  came first from the shell guard's transport check
  (`signoff_transport_stock` in `scripts/policy-guard.sh`), which reads git
  settings at every level, this host setting `core.sshcommand` in the
  operator's own global configuration; mission control's own push was
  refused, as it changes no repository; the hub then handed the operator a
  command and claimed their device could run it, which it could not; the
  path the first refusal had named, that spec's kickoff session running the
  publish script, was tried only after a second complaint, and worked. Two
  checks were run on that history at the walk, read-only: a three-way merge
  of the spec's files conflicts in each of them (amendment 4 had edited
  lines amendment 3 added), while main's spec directory is identical to
  the one at an earlier commit of the signed branch, amendment 3's
  sign-off; in a constructed case where main adds a line the signed text
  lacks, main's directory matches no commit of the branch. The
  hub's rules read that day: the line of rules on handing work over runs
  from r-3 (2026-11-07) to r-196 (2026-12-03, since withdrawn); r-122,
  r-155 and r-158 each carried a clause
  handing the operator a prepared command, as did planwright program rule
  r-40; r-200 (2026-12-03) said nothing is retried after a refusal, by
  another session included; r-143 (2026-12-03: every proposed solution says
  what it removes or replaces) named its own enforcement as an input to
  this bundle; r-177 (2026-12-03) bars push-guard changes before the
  rewrite. Hub follow-ups f-182 to f-196, the open inputs the sweep read,
  f-194 (answer and status calls that hang on an unresponsive worker
  stream) and f-196 (work-hub batch 0122: a guard's refusal read as a dead
  end) among them. The operator's earlier rule that merge commands come as
  one block (hub rule r-170, 2026-12-03). **The 2026-12-04 stalls** (the hub's report at the walk;
  the operator: "why did you wait until I prompted you?"): a machine update
  the operator had asked for did not run for hours, its follow-up's due
  event having gone to a program whose mission control was being replaced,
  while the hub counted the event's relay as the outcome; and this
  amendment's own walk sat for about 54 minutes on an asked question,
  because the asking session's reply ended its turn, was no pending prompt,
  and nothing raised it past the mission control that missed it. On the
  rule check, the operator asked before answering whether it covers rules
  that become code ("is this about prose only rules or even the one that
  will become code"); the hub answered that it covers the rule stores only.
  **The 2026-12-04 audits of dropped asks** (the hub's, read whole at the
  walk; kept in the hub's program home, never in a repository): about 50
  misses in about 300 asks since 2026-11-07, by cause, most first: lost
  across a handover or recorded and not recalled; not reported unless
  asked; work handed to the operator; a worker's "done" accepted unchecked;
  a dated commitment slipped with no new plan; no ledger entry for the ask;
  a delegated act reported as on its way that had not started; a direct
  question or correction skipped; words paraphrased or buried; a step put
  "after" another with no item; a result withdrawn with the operator never
  told. A request ledger had been approved twice (hub decisions of
  2026-11-19 and 2026-11-30) and not built. The operator on the hub's
  proposal to capture every message at arrival and close an item only once
  its outcome is seen: "would that really fix the root cause?", "why did I
  have to push you for the actual fix?", then "both, with the stopgap
  starting tomorrow morning" (the stopgap is the hub's, outside this
  bundle); and "I'm still worried the amendment won't be complete again".
  The hub's independent coverage check of the draft against those audits
  (2026-12-04) held the sign-off on ten gaps, each folded into REQ-E1.19
  and D-45: a message holding several asks closed as one; no raise for an
  ask nobody works; what "seen" is bound to; a session retired holding an
  open request; what the fix record of a correction is checked for; a
  brief's link to its request; three items left as prose; selections; a
  real-host check of the capture hook; and which removal-list lines replace
  a practice. On what counts as seen the operator chose "Accept that
  definition (Recommended)" over an acknowledgement on each item. A second
  round held it on eleven points, folded in the same way: later notes on
  one request; a dateless urgent request; the overdue window's setting;
  a selection as one row; a peer's message; who names a row's kind; the
  operator's load from an item per message; an item never seen; each open
  problem report addressed at a sign-off; what stored words may hold; and
  a short ask of several parts. A third round held it on a correction
  typed after a launch and on unnamed settings, and flagged three
  mechanisms as more than they yield (a word list for dateless requests,
  a sign-off check on the export, a fix looked up in another program's
  store), each then cut (D-45, judged and not added).
- **Amendment 9's evidence** (this host, read 2026-12-24). The operator's ask,
  put to them by the hub: "Nothing stops a mission control from running its own
  hand-made list instead of your signed plans, and no planned task fixes that.
  Should I have a plan change drafted so that every launch must name its goal
  or give a reason, and work on a signed task has to go through /orchestrate?"
  Their answer: "Draft the plan change (Recommended)". The measurement D-52
  cites: this repository's last 200 merged pull requests (2026-11-21 to
  2026-12-24), each one's changed files, commit trailers, added test labels and
  description read against the task deliverables of every Ready bundle as main
  held them that day. A task counted as finished from its task branch's merge
  or a merged commit's trailer, so one finished another way counted as
  unfinished. A pull request counted as `/orchestrate`'s when its branch had a
  task branch's name, so one made by hand under such a name is not among the
  four D-52 counts. The suspects D-52 counts were measured separately, over the
  200 merged from 2026-11-23 to 2026-12-24, each against the plans as they
  stood just before its merge.
