# Core rewrite — Kickoff brief

## Header

- **Spec path:** `specs/core-rewrite/`
- **Spec commit at walkthrough start:** `bf642e64`
- **Walkthrough date:** 2026-11-28
- **Mode:** first activation (Status Draft, no prior brief)
- **Validator at pre-flight:** `scripts/spec-validate.sh specs/core-rewrite`, 0 errors, 0 warnings
- **Conduct:** relayed walk. Every question went to the operator through
  planwright mission control as one plain line; answers are the operator's
  relayed words. No harness-provided decision log was present, so the
  structured transcript mirror is skipped for this run.

## Goal & glossary

**Restatement.** The spec moves the rules planwright's pipeline depends on out
of agent instructions and into code that refuses their violation. It builds
one prebuilt Go program with an embedded SQLite store that holds pipeline
state (sessions, units, points, steps, records, prompts, approvals) and moves
it only through state-machine verbs. A single decision engine at every
PreToolUse hook replaces the per-tier shell guards: the OS sandbox confines
local work, typed verbs carry every outward act and judge their arguments
(push judges the refs git resolves, not the command text), a real shell
parser fails closed where no sandbox runs, and the human-gate acts form a
floor held both by the engine and by settings deny/ask rules. Approvals and
relayed operator goes become records the core acts on. Cost measures (review
sized to the diff, PR-Agent once per final head, touched-file CI budgets,
fail-closed usage ladder, per-step model tiers, generated handovers) land as
core capabilities. Rollout is replay, then shadow, then live, with a kill
switch.

**Rules out.** Changing which acts are human-only; any new merge, sign-off,
ready-flip or messaging path beyond what human-gates allows; network
listeners and database or queue servers; the Agent SDK as runtime; cross-host
transport beyond SSH; host setup (sandbox packages, service units) as tasks
of this bundle; the shared knowledge base and the mission-control mod
redesign (deferred).

**Assumes.** Claude Code's permission precedence (deny, then ask, then allow;
an ask rule still prompts when a hook allows) holds; the sandbox is available
on planwright's Linux host once its package lands through dotfiles; the
recorded prompt envelopes are enough for an offline replay; universal-binary's
bake-off data stands as evidence for Go.

**Implicit terms.**

- *Floor*: the human-gate acts plus a session editing its own permissions,
  guard, policy or audit log; never allowed on policy alone (REQ-D1.2).
- *Typed verb*: a core command for one outward act, run outside the sandbox,
  holding the credential, validating its arguments against the session's row.
- *Session row*: the store's one record per session (owner, program, unit,
  branch, PR), the source of a session's authority and configuration.
- *Unit / point / step*: a unit of work (spec task, flight, mission-control
  launch); a point is a named moment in its cadence; a step is one resolved
  action at a point, with a record.
- *Shadow window*: the period a slice runs beside the path it replaces,
  logging only.
- *Must-never-allow set*: the fixture set of every floor act in every spelling
  the guard-coverage corpus holds.
- *Routine classes*: the policy-data allow-list the engine answers with no
  model turn.

**Operator confirmation:** "Yes, that's it (Recommended)" (relayed by mission
control from the hub picklist, 2026-11-28).

Signed off: 2026-11-28

## Requirements walkthrough

Per-group intent was walked against the lens findings (recorded in full in
the sign-off section's lens record). Decisions taken with the operator:

1. **Three consistency fixes** (operator: "Apply all three (Recommended)"):
   - REQ-A1.4 now holds every act the human-gates list names, cited rather
     than copied, never performed on the core's own authority, and only on an
     operator approval record where human-gates lets the operator's yes
     authorize it.
   - REQ-E1.1's auto-allowed thread replies are narrowed to threads in which
     only automated reviewers have posted; a thread a person posted in stays
     on the floor.
   - REQ-C1.5's OS-level write deny applies where the sandbox runs; the
     file-tool and parser-tier deny applies everywhere (D-22's no-sandbox
     path).
2. **Shadow window** (operator: "7 days, adjustable (Recommended)"): REQ-H1.2
   now makes the window a config setting, default 7 days, closing only once
   it holds at least one decision from every session type. **The failure rule
   was not ruled on separately:** it is the proposal the question presented,
   which the operator answered under, applied as written ("the new path
   allowing any floor act, or allowing a call the path it replaces refused on
   a floor ground; the new path being stricter is logged, never blocking").
   It is named here for the operator to see at sign-off.
3. **Approval records** (operator: "The core captures it (Recommended)"):
   REQ-E1.5, D-8, Task 13 and the REQ-E1.5 test entry now have the core write
   the record itself from the operator's harness-delivered answer, never from
   a model-supplied argument, bound to act, target and commit, single-use
   unless it carries an explicit scope with an expiry. A floor act proceeds on
   a record only where human-gates lets the operator's yes authorize it.
4. **Store and executable upkeep** (operator: "Add it with safe defaults
   (Recommended)"): new D-23 and REQ-B1.9 (with its test entry), owned by
   Tasks 1 and 3: forward-only migrations after a snapshot, older executable
   refuses a newer store, configured retention, shim version check, a write
   lock whose timeout refuses or asks, caller identity from the harness,
   credentials redacted, a hook time limit that never allows.
5. **Task 2's shape** (operator: "Amendment walks (Recommended)"): Task 2 now
   drafts each of the four supersession changes on its own amendment branch,
   each walked and signed off with the operator in its own short kickoff;
   Task 8 already depends on Task 2, so the live engine waits until all four
   merge. Mission control noted the walks run back to back; that ordering is
   the hub's note, not an operator answer, and is not written into the spec.
6. **The smaller fixes** (operator: "Apply them all (Recommended)", every item
   below except the spec-branch push exception, which was asked separately).
7. **The spec-branch push exception** (asked separately as "only through the
   core's own push command, only with your sign-off record, for that exact
   branch and commit, once"; operator: "Allow, bound to sign-off
   (Recommended)"). Written into REQ-D1.7 with exactly that limit: the kickoff
   publish verb may push a signed spec or amendment branch only through the
   core's own push command, only on the operator's sign-off approval record for
   that exact branch and commit, and only once per record; every other
   spec-branch push stays refused. Task 6 and the REQ-D1.7 test entry carry
   it. "Once" is read as one successful push per record, so a later re-push
   (a terminal re-anchor, say) needs a fresh sign-off record.

**Consolidated spec-edit list** (the smaller fixes, applied in place):

- Goal: hard-blocking is irreversible or outward acts, with the human-gates
  list as the floor (matches REQ-D1.4).
- Scope: "point completion"; "routine classes" for the allow-list.
- REQ-B1.1: platforms are universal-binary's CI matrix; POSIX shell, git and
  gh stay permitted (the shims are shell).
- REQ-B1.6: approval records and capability rows exported; the decision log
  an append-only log file.
- REQ-B1.7: verification against the committed checksum pin and the
  attestation, never a checksum fetched beside the asset.
- REQ-C1.1: "unit" and "point" defined for this bundle (unit wider than
  spec-format's). REQ-C1.3 "strictly after". REQ-C1.4 "resolved step" and
  skips defined. REQ-C1.6 "ready-flip readiness". REQ-C1.7 take unblocked by
  the successor's acknowledgement or an operator waiver record.
- REQ-D1.1: one session-type list (headless worker, tmux session, tower,
  mission control, subagent); a call from a session with no row asks.
- REQ-D1.4: "reversible" defined (effects inside the session's own worktree,
  scratch and unpushed unit branch).
- REQ-D1.5 and D-5: every forge credential source masked; the sandbox is
  required on a sandbox-capable host (a failed start refuses the launch),
  and a host without one runs the parser tier and logs it.
- REQ-D1.6 and D-6: one outward-act list (messages and the kickoff publish
  included); on a host with no sandbox an outward act in shell text is
  refused; fixed verb schemas with exact identifier matching; the message
  verb refuses a person without an approval record; no verb writes an
  approval record.
- REQ-D1.8: redirections, here-documents and substitutions judged; options
  named per command; running a session-written file asks.
- REQ-E1.1: policy data validated at load (a floor entry rejected, the
  previous policy kept); the project's commands are its configured tasks.
- REQ-E1.3: the owner chain (session owner, then program mission control,
  then operator); the delivery bound a config setting.
- REQ-E1.4: the escalation timer fires on time in service mode and at the
  next core call in direct mode.
- REQ-F1.4: a stale-root session is raised to its owner.
- REQ-G1.1 files; REQ-G1.3 one run per code-changing fix round; REQ-G1.4
  touched means the diff against the merge base; REQ-G1.5 the ladder is
  quota-handling's; REQ-G1.6 "launch kind"; REQ-G1.7 the cache lifetime a
  cited config setting.
- REQ-G1.8: a slice is a task that changes a live decision or session
  outcome; it reports in its own Done-when; the raise is an Awaiting-input
  entry on the next slice's task, blocking its dispatch.
- REQ-H1.3, D-14: the shell path is the retained pre-shim bodies; the switch
  is thrown only on an operator approval record, logged, leaving the engine in
  shadow and the floor in force.
- REQ-I1.1, REQ-I1.2, REQ-I1.3, D-16: carried meaning named in full; the rest
  of control-plane named carried, dropped or deferred in its amendment;
  universal-binary's Task 10 design carried into Task 3; the two foreign
  records superseded by new ones rather than edited.
- D-1 "the hub's draft brief"; D-2's uncited bake-off timings dropped; D-4's
  floor wording matches REQ-D1.2; D-7 quotes execution-backends D-5 exactly;
  D-18's figures cite f-44 and f-55; cross-cutting rules for bounds and timers
  (each a config setting whose delivering task sets and cites the default)
  and for D-23.
- Sources: r-46 added; uncited consumed fragments named as corpus input;
  obs:44b2795b cited on REQ-F1.2; a changelog line for this walk.
- Tasks: REQ-A1.3, REQ-A1.4 and REQ-B1.6 given owning tasks; every live task
  (7 to 15) carries the shadow-window and slice-report clauses; Task 1 gains
  the broken-build harness, a synthetic replay corpus, the WAL and
  dependency-list checks, recorded licences and the baseline path; Task 3 the
  per-platform install job, the committed pin, a fixture release and the
  version check; Task 4 names the instruction-budget check; Task 5 a
  per-profile replay fixture; Task 6 the message verb, schemas and the bound
  kickoff publish; Task 7 the profile, file-tool deny and host-result
  checklist and the sandbox auto-allow; Task 8 policy-load rejection, the
  pipe and process-group checks, and the record-gated kill switch; Task 9
  unit templates as data (install stays the operator's), socket caller
  identity, both-mode parity, direct-mode escalation and real-host results;
  Task 10 exports, coalescing and crash safety; Task 11 the copied-recorder
  check and named suites; Task 12 three unit kinds; Task 13 depends on Task
  11 and gains closure evidence and the brief listing; Task 15 the existing
  test-time check and a defaults check; Task 16 approval-record removal and
  the retirement check.
- Test spec: entries aligned with each change above (broken-build harness,
  human-gates list, matrix platforms, exports, fixture release, skips,
  copied recorder in test, waiver, session types, credential sources, verb
  schemas, the kickoff publish exception, parser cases, bot-only threads and
  policy-load rejection, owner chain, direct-mode escalation, fixture
  indexes, launch kind, kill switch record, fixtures-first via step record,
  supersession wording).
- Deferred: two gated ship-gate bullets for the operator's machine setup
  (the Linux sandbox package, the service unit install), each re-surfacing
  when the task that needs it nears.

**Declined, with reasons:**

- Task 1.1 depending on Tasks 1 and 5: a deliberate non-edge; it lands on
  today's hooks before anything depends on the core (D-20).
- An opt-in knob per new capability (customization-boundary): the shadow
  then live gate and the kill switch are the opt-in, and values are config
  per D-17.
- Pull request #1191 untraceable: it exists (open), so the reference holds.
- Sources inputs not cited by a requirement (some follow-ups, r-114): Sources
  lists seed inputs; an input with no requirement citing it is not a defect.
- Picklist dates a day after the header's: drafting spanned the date change;
  the hub dates its picklists.
- "Unbuilt verdict" and "unsigned verdict draft" as drift: two different
  things (the unbuilt task, and its unsigned draft).
- The hook self-check on every call: removing the hook mid-session is a
  self-permission edit, already on the floor; D-23's hook time limit covers
  timeouts.
- Naming the overlay variables in Task 12, a pass line for Task 7's report,
  and the bare-mode message strings in Task 1.1: each Done-when is evaluable
  as written, and a measure's movement is judged by REQ-G1.8's raise.
- control-plane's baseline lost on supersession: a Superseded bundle's landed
  files stay; Task 1 now also records each measure's method and command.

Signed off: 2026-11-28 (with the operator's final sign-off below)

## Design walkthrough

Ledger, D-1 to D-23 (`design.md`):

- **Confirmed, rationale intact:** D-1, D-2 (bake-off timings dropped as
  uncited, decision unchanged), D-3, D-9, D-10, D-11, D-12, D-13, D-15, D-17,
  D-19, D-20, D-21, D-22.
- **Amended at this walk:** D-4 (floor holds the whole human-gates list;
  approval-record path named), D-5 (credential sources; required only on a
  sandbox-capable host), D-6 (kickoff publish and shell refusal on
  no-sandbox hosts), D-7 (supersedes, quoting execution-backends D-5
  exactly), D-8 (the core captures the record), D-14 (record-gated kill
  switch over the retained shell bodies), D-16 (amendment walks; carried,
  dropped or deferred), D-18 (figures cited).
- **Added:** D-23 (store and executable upkeep), with REQ-B1.9.
- **Superseded:** none.

No design decision contradicts a walked requirement after the edits above.

Signed off: 2026-11-28 (with the operator's final sign-off below)

## Verification approach

Coverage mix, as `test-spec.md`'s tags record it: `[test]` for the engine,
verbs, parser tier, state machine, readiness, store and delivery;
`[design-level]` for the doctrine line (REQ-A1.1) and the supersession
citations (REQ-I1.3); `[test + manual]` where a real host is needed (records
and sandbox, credentials, prompt latency, plugin update); `[manual]` for the
shell-guard removal, the shadow-before-live records and the slice reports.

Ownership: the repository's CI runs every `[test]` entry, the Go suites
beside the existing shell suites the shims must keep passing. The `[manual]`
and host halves are owned by the delivering task's Done-when (Tasks 7, 9 and
16 record host results in their PRs) and swept by mission control at each
task's readiness check; the operator's own acts (enabling service mode, the
dotfiles changes, the removal go) are approval records.

Dead paths checked: the host halves depend on operator machine setup outside
this bundle, now carried by the two gated Deferred bullets (risk rows 2 and
3); the replay has a synthetic corpus for CI; every refusal fixture has the
broken-build harness to fail against; the fixtures-first rule is checked by
step record rather than by commit order, which squash merges erase.

REQ-A1.1's design-level check (no requirement here rests on an instruction
alone) was run in the lens pass: the one requirement found resting on a
session remembering, REQ-G1.8's raise to the operator, now has a mechanical
home (an Awaiting-input entry that blocks the next slice's dispatch).

Signed off: 2026-11-28 (with the operator's final sign-off below)

## Task graph

Reconstructed from the `Dependencies:` lines in `tasks.md` (authoritative):

- Roots: Task 1, Task 1.1, Task 2, Task 4.
- Task 3 and Task 6 after Task 1; Task 5 after Task 3; Task 7 after Tasks 5
  and 6; Task 8 after Tasks 2 and 7; Tasks 9 and 10 after Task 8; Task 11
  after Task 10; Task 15 after Task 10; Tasks 12 and 14 after Task 11; Task 13
  after Tasks 10 and 11; Task 16 after Tasks 9, 12, 13, 14 and 15.

Parallelism: Tasks 1.1, 2 and 4 run beside the Task 1 chain from the start;
Task 6 beside Tasks 3 and 5; after Task 8, Task 9 beside the Task 10 chain;
after Task 11, Tasks 12, 13 and 14 together, with Task 15 already free after
Task 10.

Critical path (by the `Estimated effort:` fields): Task 1, Task 3, Task 5,
Task 7, Task 8, Task 10, Task 11, Task 13, Task 16. Task 6 runs level with
Tasks 3 and 5. Calendar time is longer than effort: each live slice also
waits for its shadow window (risk row 1), and Task 8 waits for the operator's
four amendment walks (Task 2).

Deliberate non-edges, so nobody "fixes" them:

- Task 1.1 has no dependency: it lands on today's hooks first (D-20).
- Task 4 has no dependency: the doctrine line needs no core.
- Task 2 has no dependency and is not a code task: it is four amendment
  drafts walked with the operator; Task 8 is the first task gated on it.
- Task 15 depends only on Task 10, not on Task 11: its mechanisms read
  sessions and events, not step records.

Signed off: 2026-11-28 (with the operator's final sign-off below)

## Risk register

1. **Shadow windows add calendar time.** Each live slice waits at least the
   configured window (7 days by default) before deciding live, and the
   critical path holds several in sequence. Mitigation: independent slices'
   windows run concurrently; the window is a config setting. Early signal: a
   slice report showing a closed window with no disagreements long before
   the next slice is ready.
2. **The Linux host's sandbox package is an operator dotfiles change.**
   Task 7's host results (and the host halves of REQ-C1.5, REQ-D1.5 and
   REQ-D1.6) cannot run until it lands. Mitigation: the gated Deferred bullet
   re-surfaces it once Task 5 completes. Early signal: Task 7 dispatched with
   the bullet still open.
3. **Service mode needs the operator's yes and a unit install.** Task 9's
   real-host results (REQ-E1.3, REQ-F1.4 manual halves) wait on both.
   Mitigation: the gated Deferred bullet; the fixture daemon covers the
   `[test]` halves. Early signal: Task 9 ready with no enabled host.
4. **Four amendment walks are operator time on the critical path.** Task 8
   waits until all four merge. Mitigation: Task 2 starts at once, beside
   Task 1. Early signal: Task 7 complete with an amendment still unwalked.
5. **Approval capture depends on the harness exposing the operator's own
   answer to the core's hook.** If it does not, REQ-E1.5 cannot be met as
   written. Mitigation: the fail-closed reading (no record, no act), never a
   model-written record; raise to the operator. Early signal: Task 13's first
   fixture cannot observe a harness-delivered answer.
6. **The bare-mode default may change before Task 1.1 lands.** Every hook
   would vanish silently. Mitigation: Task 1.1 has no dependency and goes
   first. Early signal: a Claude Code release note changing the `-p` default.
7. **Live false denials or asks.** A stricter engine adds prompts.
   Mitigation: stricter-than-shell is logged in shadow, the slice reports
   show prompts per unit, and the record-gated kill switch returns to the
   shell path. Early signal: prompts per unit rising in a slice report.
8. **The kickoff publish's "once per record".** A re-push of a spec branch
   after its sign-off (a terminal re-anchor) needs a fresh sign-off record.
   Mitigation: the kickoff flow re-anchors before its push. Early signal: a
   refused second publish.
9. **Decision-domain gap check** (the core catalog via
   `scripts/resolve-catalog.sh decision-domains`, no overlay domains): data
   storage, concurrency, versioning, secrets and dependency adoption are now
   decided (D-2, D-15, D-23); authorization, API surface, deploy and
   migration, and existing-seam reuse were already decided; caching,
   product strategy, packaging, knowledge engineering, org design and LLM
   output quality do not apply. Two questions stay undecided and are
   **accepted as risks** for the delivering task to decide and record:
   queue semantics of the owner inbox (at-least-once delivery, answers
   idempotent by prompt id, a redelivery cap ending in escalation; Task 8),
   and health signals of the core itself (daemon down, store locked or
   corrupt, hook self-check failing; Tasks 1.1 and 9, via the doctor).
10. **Replay input may carry secrets.** Recorded prompt envelopes are host
    data. Mitigation: D-23's redaction before storage; the CI corpus is
    synthetic. Early signal: a secret-scan hit on a replay artifact.

Signed off: 2026-11-28 (with the operator's final sign-off below)

### Execution findings (Task 1)

Recorded while building; not part of the signed register above.

- **Dependencies.** Versions, licences, the FTS5 check and the cross-builds
  are in `docs/core-rewrite/dependencies.md`. Sources were the modules' own
  text, the Go module cache and local builds; no outside survey of
  alternatives was made, since D-2 decided them.
- **Links.** A write through a symbolic link cannot be judged from the call
  alone, and the guard corpus holds many. The engine takes resolved paths as
  an input and asks for a write without one; Task 5's hook must supply them.
- **Security pass.** An adversarial table beyond the guard corpora found
  spellings the floor passed; each is closed and kept as a test. Not covered:
  code run by an interpreter or a script the session wrote, which the floor
  does not read and later tiers must refuse. That pass predates the rules for
  tiers, policy values, call-defined aliases, script variables, base merges,
  fetches and the tier data files, so it covered none of them.
- **Security pass over those rules.** A second table found spellings they
  passed, each closed and kept as a test: an alias named like a git command
  (git runs the command), an alias whose words are quoted, a variable the
  script may set some other way (read, a loop, unset, printf -v, arithmetic,
  a defaulting expansion, sourced or evaluated text, a read before its
  assignment), a pull whose last rebase option is off, `git merge -`, a
  pull's or fetch's refspec writing a protected branch (a pattern asks), fetch
  refspecs set by `-c`, attached and clustered `-B` and `--force-create`
  spellings, the tower's push through send-pack, mission control's rebase
  through a pull, and its settings reads through quoting, a redirect or a
  file tool. Not covered: a glob that expands to a settings file, git
  configuration written by an earlier command (the floor sees one call), the
  tower's pushes through the forge API or connector, and a `push … tag <name>`
  spelling, which asks rather than denies.
- **Review of the floor.** A review pass found further spellings, each closed
  and kept as a test: shell wrappers and shells (flock's command option, trap
  after `--`, sudo -s and -i, a shell reading /dev/stdin, unlisted shells), an
  unquoted variable the shell splits, git's run words (bisect run, rebase
  exec), a config value spelled like a read verb, unreadable fetch refspecs,
  tag-push prefixes, program-valued environment variables and git
  configuration, paths git writes by name, git apply and am, pathspec magic
  and whole-tree restores from another commit, sed's write command, gh pr
  update-branch, gh repo sync, repository settings writes, six guard paths,
  and a private key redacted past its JSON string. It also fixed false base
  merge denies and four store failures (a backwards clock, a lost prune race,
  partial snapshots, a log line with no index row). Not covered: code run by
  interpreters and scripts the session wrote; connector tools named outside
  the floor's exact list (no normalisation of their names); redaction of
  credential forms beyond the rules it has; a snapshot raced by a second
  process migrating at the same time; the temporary file and reserved name a
  crash during a snapshot leaves behind, never listed and never removed; and
  switching branches or a hard reset, which rewrite tracked settings as a
  whole-tree restore does.
- **Fixtures first.** The fixtures were committed failing before the floor.
  No step record of that run exists, because no configured step records it;
  the evidence is the commit order on the branch.
- **Replay answers.** The fleet's answer verb (`scripts/fleet-streamjson.sh`)
  records no allow or deny; the session's own events do, as the permission
  decision on each tool result, and the replay reads them there.
- **Settings cost.** One setting read through the shell resolver takes about
  half a second here, too slow to repeat inside a hook. Task 5 needs to read
  them another way.

### Execution findings (Task 1.2)

Recorded while building; not part of the signed register above.

- **Sources.** Mission control limited the set to the planwright program's
  own decisions log; the other programs' logs on this host were not read
  beyond a count, and no generic lesson from another machine is in yet.
  `planwright must-allow coverage` shows every refusal of the planwright
  log's window held as a case or left out with its reason.
- **Classifier refusals.** Refusals by the harness's auto-mode classifier are
  left out: neither the engine nor a planwright guard made them, so no go-live
  can change them.
- **Clash reading.** A case clashes with the must-never-allow set when a
  fixture holds the same call for the same session type; it is raised and
  never judged as one to allow. A case the floor refuses in another spelling
  fails the check instead, so a too-wide floor shows at every go-live.
- **The floor today.** The floor Task 1 merged denies one case (mission
  control reading a worktree's local config) and asks on five more, reading
  them as settings acts or failing to resolve a write target; the floor's
  narrowing (Task 1.4) is what lets those pass. Every other allow case falls
  through to the closing ask, since no tier allows anything yet; the later
  tiers are what let them pass.
- **Verb names.** The one verb case names `kickoff-publish`, after D-6's act;
  Task 6 renames the case if its verb is called otherwise.

### Execution findings (Task 1.4)

Recorded while building; not part of the signed register above.

- **What left the set.** Each row the four-kind floor no longer holds stays a
  fixture marked dropped, with the reason it left, and a test holds that it
  passes the floor. The groups: plain pushes (the forge's branch rules hold
  protected branches), the ready flip and its undo, local rewrites, local and
  forge base merges, releases, connector writes that force nothing, merges
  under `merge_policy=policy-class`, settings reads, spec writes, a
  force-push of the session's own branch, and mission control's own refusal
  of a wrapper. The fixtures command prints each with its reason.
- **What changed kind or verdict.** Approvals are held as messages. A forced
  ref update named by a GraphQL id now asks rather than denies, since the
  call does not say which branch the id is. A copy into a spec file asks as a
  possible write to a guarded directory, not as a sign-off. A repository
  deletion, open before, is held as a deletion of every branch.
- **Forge merges into a protected branch.** "What left the set" above names
  local and forge base merges, and that still holds for a local merge and for
  a forge merge into a branch that is not protected. A merge made on the
  forge outside any pull request into a protected or spec branch (the
  `merges` and `merge-upstream` REST paths, the `mergeBranch` mutation, a
  connector's `merge_branch`) now asks as a merge. REQ-D1.10 names only
  pull-request merges, so this ask has no stated home in the requirement; it
  is recorded here as an execution finding. The reason on the dropped rows
  `p2-merge-1` and `p2-merge-2` still gives the older wording and is listed
  as a follow-up.
- **The must-allow cases.** The floor now passes the case it denied and one
  of the five it asked on (a read-only `sed` of `mise.toml`). The other four
  still ask: each writes to a path that is an expansion or follows a `cd`,
  which the floor cannot place, so it may be the session editing its own
  guard. The later tiers' path facts are what let those pass.
- **Not covered.** Secret stores other than the keychain and `secret-tool`
  (`op`, `pass`, `vault`), use of an SSH agent's socket, and configuration an
  earlier call wrote (a push refspec set yesterday that makes today's plain
  push a forced one): the floor reads only the call in front of it. `gh pr
  close -d` deletes a head branch the call does not name, so it asks.
  Interpreters and scripts (`python3 -c`, `node -e`, a script the session
  wrote and then runs) pass: their text is a program, not shell the floor
  reads, which is D-24's boundary of judging the call itself; the sandbox
  that masks every forge credential source (REQ-D1.5) and the typed verbs
  every outward act goes through (REQ-D1.11) are what hold them. No
  audit-log path is guarded, because the decision log has no fixed location
  yet; that open gap is recorded under `tasks.md` Deferred for Task 7, which
  write-denies the store and the decision log.
- **Timing.** The floor's long-script timing test runs close to its limit on
  a loaded host; main's floor measures the same there.
- **Zone pause ruling (2026-12-05).** The convergence review's first pass
  halted at the guard zone with twenty findings in the floor and the
  redaction it uses; none was applied before the operator's word. The
  operator's direction, relayed by mission control, resolves that pause for
  those twenty only; a new guard finding pauses again:
  - Findings 2, 3, 4, 5, 6, 7, 9, 10, 11, 12 and 20 (holes the floor left
    open): "Apply all 11 (Recommended)".
  - Findings 1, 13, 14, 17, 8, 15 and 16 (ordinary work the floor blocked,
    and wrong labels): "Apply all 7 (Recommended)".
  - Findings 18 and 19 and the unexplained dropped rows (interpreters named
    under "Not covered" with no code; the audit-log path deferred as an open
    gap on the task that fixes the log's location; the reasons for
    `signoff-1` to `signoff-6`, `signoff-8` and `p2-conflict1-4` rewritten to
    name their clause, or the gap recorded): "Apply (Recommended)".
- **Second zone ruling (2026-12-05).** The review after that ruling stopped
  again with nothing applied: three of the first fixes did not fully hold,
  and it found new guard findings in the floor and its redaction. The
  operator's picklist answer, relayed by mission control: "Fix 21, list 7
  (Recommended)". The three fixes that did not hold, the ten holes and the
  eight false blocks are fixed on the branch, each as its own pending
  sign-off; the seven performance, test, structure and documentation items
  are listed as a follow-up in the pull request, which opens after one more
  review.
- **Third zone ruling (2026-12-05).** That review stopped a third time with
  nothing applied: the second round's own fixes had made nine things worse,
  twelve of them failed in a near spelling, and it found more in older code.
  Each round had found a fresh set of spellings, so the operator's picklist
  answer, relayed by mission control, changes the shape rather than the list:
  "Ask on unreadable, then fix (Recommended)". Where the floor reads by a
  list of known spellings (a program that runs another, a connector tool's
  name, PowerShell text), what it cannot fully read asks, as REQ-D1.10's last
  sentence already requires. The nine regressions and the four findings of
  high severity are fixed on the branch, each as its own pending sign-off;
  the rest is listed as a follow-up in the pull request, which opens on
  targeted tests with no further full review round.

### Execution findings (Task 6)

Recorded while building; not part of the signed register above.

- **Security pass.** The classes the diff touches are subprocess
  construction (git, gh, the generated pre-push hook), untrusted input (verb
  words, git's pre-push refs, git configuration listings, forge answers),
  path handling (the hook's context file and hooks directory) and approval
  records. Every verb word is held to a fixed form before it reaches a
  command, and forge identifiers are checked again before a request is
  built. The generated hook quotes each word and lives in a fresh private
  directory; git resolves the repository's own hooks directory, so a
  `core.hooksPath` is honoured. The push is judged on the refs git resolves,
  so an option swallowed into a refspec, a brace or glob expansion, or a
  `remote.<name>.push` mapping cannot carry a push past the check. An
  approval record is matched and spent in one store transaction; one spent
  on an act that then fails stays spent, the conservative side. No secret,
  credential or host name is written to any record.
- **Dark until live.** No session has a row until the core is live, no store
  location is set until Task 7, and no approval record is written until
  Task 13. The verbs, the push check and the approval reader are exercised
  on fixtures; the command line reads a verb call and refuses it as dark,
  and the shell paths keep their behaviour.
- **The kickoff shim.** The core's kickoff publish is a port of the shell
  script with the same messages and exit codes, and the side-by-side
  comparison is committed. The comparison guide asks that the suite pass on
  every platform before the shim replaces the script, and the macOS suite
  runs only on main, so the script stays the kickoff's path and becomes a
  shim in a follow-up once the macOS run on main passes.
- **Message and review approvals are floor acts.** An approval record for a
  message or a review of another person's pull request is not a gate-list
  act, so a refusal for lacking one carries the floor's message kind rather
  than an approval path.
- **Release worker.** A release worker is a headless worker whose launch
  record names the release version; the push verb pushes a tag, and the
  release verb creates the release, only for that session and that version,
  read against a merged release pull request on the forge at the call.

### Execution findings (Task 7)

Recorded while building; not part of the signed register above.

- **Research.** Triggers: a version-sensitive harness API (Claude Code's
  sandbox settings) and a security-touching pattern. Scoped to the settings
  this task renders, per proportionality. Sources, current docs read on
  2026-12-17: Claude Code's sandboxing, sandbox setup, sandbox reference,
  settings reference and permissions pages (code.claude.com/docs). Findings:
  the keys are `sandbox.enabled`, `autoAllowBashIfSandboxed` (off by default
  since 2.1.324, so the profile sets it), `allowUnsandboxedCommands`,
  `failIfUnavailable`, `excludedCommands`, `filesystem.allowWrite` and
  `denyWrite`, `credentials.files` and `credentials.envVars` with a deny mode,
  and `network.allowAllUnixSockets` and `allowUnixSockets`. Linux takes only a
  trailing `/**` wildcard in write lists, so the profile names plain absolute
  paths; an `allowWrite` path that does not yet exist has no effect on Linux;
  the default credential hiding covers neither environment variables nor an
  operating-system keychain, so the profile lists each variable and the
  keychain is a host result. File-tool rules are enforced outside the sandbox
  and an `Edit` rule also closes `Write`. Alternative weighed: rendering the
  profile from a committed JSON template; declined, since every write path is
  per launch and a template would duplicate the credential catalog.
- **Security pass.** The classes the diff touches are path handling (the
  profile's paths), untrusted input (shell text the parser tier reads) and
  authorization (what a session may write or run). Every rendered path must
  be absolute, clean and free of glob, tilde, expansion and control
  characters, and no writable directory may hold the session's home. The
  parser tier fails closed: an unparsable call, an unknown construct, any word
  not literal after quote removal (escapes, ANSI-C quotes and tildes
  included), a here-document, a write through a redirection and every command
  or option the allow-list does not name ask; an outward act is found even
  inside a substitution or a subshell and refused. The allow-list holds only
  reading commands, and reads of credential files stay the floor's. No secret,
  credential or host name is written to any committed file.
- **Where the store lives.** The store is fixed at the core's data home
  (`<data home>/store`, holding `core.db` and `decisions.jsonl`). The shipped
  profiles write-deny the data home's two default places and the store's own
  file names, and the floor guards those names for a shell write wherever the
  home was moved. A home moved by `PLANWRIGHT_CORE_HOME` is held by the file
  names alone.
- **Dark until live.** No launch reads the profile while its switch is off,
  and the parser tier is not in the hook's engine; Task 7.1 wires both. The
  step recorder still runs as a shell script, so under the live profile it is
  refused its record files until the recorder runs through the core; the
  must-allow set at go-live is where that shows.

### Execution findings (Task 9)

Recorded while building; not part of the signed register above.

- **Research.** From the standard library's and the kernel's own text and local
  runs, no web page: a socket under a directory only its user enters, with the
  peer's user id asked of the kernel where it says; a file lock held by the
  daemon, which goes with the process and with an exec; an exec in place, which
  keeps the process id and the children. No dependency was added.
- **Security pass** (socket, authorization, subprocesses, paths, the handover
  file). The caller is the harness's session or, for a process the daemon
  started, its worker, never a field; a caller the daemon cannot place is
  refused. The handover file is its user's alone, tied to one process and one
  nonce, and removed when read. Lines a daemon or a script gives are printed
  without control characters. **Accepted:** a process of the same user that the
  daemon did not start can send a payload naming any session the daemon does
  not run, as it can write the store's file directly; the sandbox profile is
  what keeps a session from either. On macOS, and on Linux without control
  group scopes, the daemon tells its own workers apart by process group and
  parent process alone.
- **Health signals** (risk 9 above). The daemon being down, a store that does
  not open, and each duty that keeps failing are lines of `planwright doctor
  host`. Nothing pushes them: with no daemon the timers run at core calls. The
  hook's self-check stays with session start.
- **Risk: nothing can enable a host yet.** The operator's yes is an approval
  record, and no command writes one until the approvals task lands. Early
  signal: Task 9.1 ready with no enabled host.
- **Risk: nothing launches a worker through the daemon yet.** The launch is a
  call inside the core with no command or socket operation, so a real host's
  daemon owns no worker until a launch path uses it.
- **Risk: a host that has run no daemon gathers no trial** and records no check
  an approval could name, so its timers stay off: the operator's early go-live
  is refused there until a daemon has served a call.

### Execution findings (Task 15.2)

Recorded while building; not part of the signed register above.

- **Research.** From this repository's own scripts, the standard library's text
  and git's, no web page: a file the operator or a launch names is opened
  without waiting and read only when it is a plain one; every branch asked of
  git is given with its full `refs/` prefix, or first held to a grammar no
  option fits. No dependency was added.
- **Security pass** (untrusted input, subprocesses, paths, authorization). A
  goal, a launch's name, a queue entry and another host's word are each held to
  a grammar before they are used, in the scripts and again in the core; a reason
  is one line, masked before it is kept, and leaves the arguments of a remote
  launch before anything is sent. A plan's status and a task's state come from
  the default branch, never from the branch the launch stands on. What cannot be
  read holds the launch, and once the rules have decided on a host so does a
  core that cannot answer. A repository's settings cannot name the goals list.
  A dry run wrote down a dispatch it took another host's word for; a test holds
  that it does not.
- **Accepted: another host's word is not checked.** It counts only in a launch
  that comes from another host to an account that opted in to such launches, for
  the one task the launch names, on that task's own branch and in the same
  repository. It rests on whoever may already start workers in that account.
- **Risk: the record a launch serves waits for Task 13.** REQ-E1.19 has every
  launch name one, and the test entry of REQ-G1.17 a launch outside the signed
  plans that names one beside its reason. That part of the entry is not covered
  here: the store holds no such record yet.

## Sign-off

### Lens review

Artifact class: **spec** (the spec lens set). Path: parallel fan-out, one
read-only reviewer per lens over the full bundle at first activation, then a
self-critique pass inline; the walk's own edits were then re-checked inline
as a delta (they apply dispositions the lens produced). Kickoff-specific
checks ran within the pass.

| Lens | Findings | Notes |
| --- | --- | --- |
| Contract correctness and internal consistency | 14 | Floor vs approval path; kickoff publish vs protected push; kill switch vs shims; shadow-first vs live tasks; Task 9 vs D-22; store scope |
| Ambiguity and interpretation forks | 27 | Shadow window, sandbox-required, bounds and timers, owner chain, approval scope, slice, touched files |
| Citation and coverage integrity | 10 | Three REQs without a task; a missed fragment; human-gates cites; figure sources |
| Dead verification paths | 13 | Host halves with no owner; no install job; no broken-build harness; fixtures-first after squash |
| Testability | 16 | Unvalued bounds; unnamed suites and paths |
| Decision-domain gaps | 9 | Migration, retention, versioning, writers, secrets, health, queue semantics, platforms, hook budget |
| Cross-file consistency | 18 | Act and session-type lists; human-gates list; kickoff push script; supersession ritual; foreign quotes |
| Documentation and glossary drift | 16 | Unit, point, readiness, brief; enumerations of other bundles' numbering |
| Security (reframed: data hygiene, contract holes) | 13 | Hygiene none; trust root, approval forgery, socket caller, credential sources, verb schemas, kill switch, parser gaps, policy loading |
| Rendered-content safety | n/a | Plain markdown rendered by the forge; no HTML or executing context |

Self-critique pass: added one finding the lenses missed (auto-allowed
replies on bot-opened threads would cover a thread a person joined: a message
to that person).

Validation: each finding was checked against the bundle text and, where it
named one, the sibling bundle, doctrine or script (execution-backends D-5's
wording, universal-binary Task 10's pin design, PR #1191's existence, the
missed fragment's presence, the test-time and instruction-budget checks).
Duplicates across lenses were merged into the groups the walk dispositioned.

Dispositions: every finding is dispositioned in this brief: the four
operator forks (shadow window, approval capture, D-23, Task 2's shape) and
the separately asked push exception in the requirements walkthrough's
decisions; the smaller fixes in its consolidated edit list; the declines with
reasons beneath it; two domain questions accepted as risks (risk row 9).
None is deferred to a backlog.

**Altitude check:** triggered. The pinned altitude claims in `## Sources`
(the operator's revamp words, the hub's draft brief) left D-1; the goal cites
it; the decomposition matches the two altitudes (Task 4 ships the doctrine
line, the rest the capability).

**Ship-gate check:** the out-of-band fixes the bundle names are the
operator's machine setup (the Linux sandbox package, a service unit
install); each now carries a gated Deferred bullet in `tasks.md`. No other
out-of-band fix is named.

### Approval

Approval summary presented to the operator: the spec as walked (the seven
answers, the smaller fixes, the design decisions through D-23, the test plan,
the task order with Task 8 waiting on the four amendment walks, and the risk
register with two questions accepted as open), and what changes downstream
(the Draft to Ready flip, the anchor, the push and the spec PR readied on
green CI; nothing is built until the operator merges it). The question
carried no recommendation.

Operator's answer, relayed by mission control from the hub picklist on
2026-11-28, verbatim: "Sign off and publish (Recommended)". The
"(Recommended)" tag is the hub picklist's label, not part of this kickoff's
question. Sections 3 to 7 were signed off with this answer: the relayed
question labels counted questions rather than sections, so the hub moved to
sign-off after the seventh question (recorded as an observation).

Validator after the flip: `scripts/spec-validate.sh specs/core-rewrite`, 0
errors, 0 warnings. Lint: `markdownlint-cli2` over the bundle and brief, 0
errors.

**Operator ruling after the sign-off** (relayed by mission control from the
hub picklist, 2026-11-28, verbatim): "Walk the four now (Recommended)". The
design, verification, task-graph and risk sections get a separate delta
kickoff, one section per question; the spec PR stays a draft until that
delta signs, overriding `mark_spec_pr_ready_on_kickoff` for this run.

### Sign-off record

Class: meaning
Lens-pass: the lens review recorded above in this section (spec lens set,
full bundle, fan-out, every finding dispositioned)
Anchor: `6678f839cf152640701b8b68303591a968b8692c` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`

## Amendment log

### Delta walk of 2026-11-28 to 2026-11-30: DRAFT, not signed

Held by mission control until its whole-planwright review is put to the
operator. No class, lens-pass or anchor line is recorded, so the bundle stays
stale to the freshness gate until this entry is finished.

**Conduct.** Scope: the design, verification, task-graph and risk sections
(operator: "Walk the four now (Recommended)"), widened by the operator's own
replies and by the request-ledger input mission control relayed. Questions
were asked through this session's question prompt, which mission control
relays. Where no fuller operator words are quoted below, the prompt returned
only the option's label, and that label is what is recorded.

**Answers, in order:**

- Design: "Keep as walked (Recommended)".
- Verification: "Keep the plan (Recommended)".
- Task graph, first asked: the operator's words, "Ok, maybe we don't need such
  long trials? It thought we were only doing one"; then, at the hub, "7 days
  once, then 1 day (Recommended)". Not an answer on the order.
- Trial text, 7 days each for Tasks 7 and 8: "One 7 days for both".
- Shared trial text: "Approve this text (Recommended)", later replaced.
- Task graph, asked again on the shared trial: "Keep the order (Recommended)".
- Risk register: "Accept with the new row (Recommended)".
- Corrected shared-trial question: the operator's words, "Lets make it 3 days
  each then", read by the hub as separate trials of 3 days each for Tasks 7
  and 8, with 1 day after. That replaces the shared trial, so the task-graph
  and risk answers above were given on text that no longer stands.
- Guard removal: "Keep 7 days (Recommended)"; corrected question: "Keep old
  guards logging (Recommended)".
- Task 7 run: "Trial first, then real run (Recommended)".
- Older gaps: "Fix all three now (Recommended)".
- Operator messages kept: "Whole, secrets masked (Recommended)". The hub's own
  wording when asking gave a reason; it is the hub's and is not recorded here
  as the operator's.
- Closing feedback: "Feedback and requests (Recommended)".
- Lost answers: "When you respond (Recommended)".
- Ledger approval, relayed, in two parts: "Lets do this. I'd have missed if"
  and "I didn't ask", and "Now (Recommended)" on taking it into this walk.

**Where each new line comes from:**

- *Operator's choice:* 3 days each for Tasks 7 and 8 and 1 day after; the
  7-day span for removing the guards, with the guards logging beside the live
  engine; Task 7's real run after its clean trial; the log for Task 7's trial,
  reports after going live and clean windows; whole masked messages carried
  whole; evidence beside the operator's words; a pending answer closing on the
  next message or selection after it was shown.
- *Kept from the signed text, not a new choice:* 7 days for any slice outside
  Tasks 7 to 15 (REQ-H1.2's signed default for every slice, kickoff decision
  2); a decision from every session type in REQ-D1.9 (its signed text pointed
  at REQ-H1.2's window, whose closing rule required it).
- *Added by this session, not yet put to the operator:* each trial counted on
  its own record; the profile's would-be decisions logged by Task 5's hook and
  the refused-launch clause in Task 7; the unclear-kind rule's wording and the
  named viewer; one meaning of "had an answer" used for plain questions too;
  a pending answer as an open request in the ledger; the default-value check
  in Task 5; the paired test entries and the REQ-D1.9 tag change to
  `[test + manual]`.
- *Taken out:* the operator's own later words closing a feedback item.

**The handover check that refuses a brief dropping an open item** needs no new
line: REQ-C1.7 generates the brief from the store and refuses the take while a
request is neither acknowledged nor waived, and REQ-E1.6 carries control-plane
REQ-J1.7, whose verify, take and resume refuse when an open request is missing
from the successor's picture.

**What this session got wrong in its questions, to be put right at sign-off:**

- The design question said no decision contradicts a requirement. That was
  the first walk's ledger, not a check made in this walk.
- The design and verification answers were to "no change", and test-spec.md
  has changed since; design.md was edited for the shared trial and restored.
- The verification question said the host results of Tasks 7, 9 and 16 all
  wait on the operator's two machine-setup items. Task 16's do not.
- The risk question said a rare wrong call in a short trial is caught by the
  kill switch and the floor. The floor refuses floor acts only, and the kill
  switch only undoes what someone noticed: a wrong call that is not a floor
  act is caught by neither.
- The shared-trial question left out that it delayed the sandbox profile and
  dropped Task 7's hold on Task 8 (corrected in a later question).
- The guard-removal question said 7 days should add no wait (corrected).

**Lens pass: not complete.** The mid-walk pass was skipped when the first
edits were applied. One independent read-only review then covered the 3-day
text and an earlier REQ-D1.9; its findings led to the guard-removal and
older-gaps questions. The ledger text, the guards logging beside the live
engine and the moved reports have had no lens pass.

**Before sign-off:** mission control's review result; the lens pass over the
final delta; the stale-reference sweep; every changed line shown to the
operator and marked as above; the task-graph wait (about 9 days of trials on
the longest chain: 3 and 3 for Tasks 7 and 8, 1 each for Tasks 10, 11 and 13)
and the corrected risk row confirmed again; then the class, the approval and
the anchor.

### Amendment 1 (walk opened 2026-12-01, signed 2026-12-02)

Human-declared: the operator asked for it in the hub on 2026-12-01, quoted:
"rewrite only ... I hope we can be code complete by the end of the week", and
to the hub's four asks, one of which was opening this amendment: "Do all
four". That opened the walk; it approved no text, edge or sign-off.

**Pre-flight.** Derived Active (Tasks 1, 1.1 and 4 have commits). Main holds
the bundle at the sign-off head's tree unchanged, the recomputed anchor
matches the recorded one, and the validator prints no error and no warning.
The parked delta above was diffed against main and its own changes are the
only ones carried. No harness-provided decision log was present, so the
structured transcript mirror is skipped for this run. Questions reach the
operator through this session's question prompt, relayed by mission control
and the hub; answers are recorded as the prompt returned them.

**Answers so far, verbatim:**

- Requirements, merging before trials: "Merge first, one go-live task each".
  The question said that in any merge-first option the live switch refuses to
  turn on until that step's own trial closed clean, and that Task 7's real run
  keeps its order (trial first) but moves after merge.
- Requirements, the measure check: "Check at go-live". The question said "does
  not move" means unchanged, and that this replaces the earlier report timing
  answered under "Fix all three now (Recommended)".
- Task graph, step order after Task 1: "Drop group A" (7 on 5, 8 on 7, 11 on
  10, 15 on 10).
- Task graph, Task 8 and the four amendment walks: "Move it to going live
  (Recommended)".
- Task graph, starting before Task 1 merges: "Only Task 3 may".
- Task graph, one list of store changes: "Append at merge, checked".
- Requirements, which merges the final check refuses: the operator's words,
  "This should be flexible to support 1 and 2". The hub asked it as: option 1
  "Only groups I turn on: PRs in an auto-merge group you turned on merge
  without you; every other merge stays yours", option 2 "Every merge is mine:
  turning a group on does nothing". Read here as: merges outside the classes
  the operator enabled are refused, so with no class enabled (human-gates'
  default) every merge stays the operator's. That reading is shown to the
  operator with the changed text, not assumed.
- Requirements, judged by spelling or by what it does: "By what it does".
- Requirements, what a question from the check says: "Say what it may be".
- Requirements and task graph, a list of work the engine must let through:
  "Add it, own task (Recommended)". The recommendation and options were
  mission control's draft, put as the operator asked ("Add both").

**Operator direction relayed from the hub, 2026-12-01 (hub rule r-135),
verbatim label "Keep four, drop the rest (Recommended)":** the final check
(the floor) holds only four kinds of refusal that GitHub's rules do not
cover: merges; messages to people; force-push or deletion of other branches,
spec branches included; secrets, or an agent editing its own permissions or
guards. Everything else runs: local work in the agent's own copy with no
prompt, outward acts through planwright's typed commands. The old guards stay
until the core replaces them. "Pass them on": acts the floor does not place
pass it, on to the later tiers in the plan's order. The text written from it
is shown to the operator as a change.

**Dropped as questions, settled by that direction:** a tower push with an
option before `push` naming an ordinary branch, and mission control's rebase
and amend (neither is one of the four; they pass on to the later tiers);
mission control's settings reads into scratch and its scratch-only writes
(local work, not an edit of its own permissions); the undo of a ready flip
and the tower opening or editing a draft pull request (not among the four;
outward acts through the typed commands, which keep human-gates' own rules).

**Answers, continued, verbatim:**

- Requirements, posting a pull-request review: "Its own command
  (Recommended)". Mission control's draft, put as the operator asked.
- Requirements, answers sent back to a worker: "Whole, or refused".
- Requirements, an answer given in another session: "Own record kind".
- Task graph, the order steps go live: "Engine waits for Task 13".
- Task graph, the wait left out of the step-order question (a correction this
  session owed): "Task 8 waits for 5 (Recommended)".
- Requirements, who switches a step on: "The core, on its checks".
- Requirements, trials for steps that make no permission decisions: "Compare
  results (Recommended)".
- Task graph, which task shrinks the final check (asked on the fact, relayed
  by the hub, that Task 1 builds to the signed spec and merges on its own): "A
  small task after 1".
- The panel, relayed by the hub in the operator's words: "Small task after
  store (Recommended)", meaning the option "Small task, store-fed".
- Items the parked draft added without asking: keep all three, "A: trial
  records, B: answer rules, C: tests".
- New risk rows: "Accept all five (Recommended)".
- Four readings of the operator's words: not confirmed. On the merge reading
  the operator asked, verbatim: "What if I want to allow an entire spec to
  automerge? What if in the same spec I call out what I want or not
  automerged?" (recorded as observation 14ef2ebf). On how questions read:
  "Can we make this easier to read and understand? Planwright hasn't been
  pedagogic for a while now" (observation 6dd745ab).
- When the core may stop or clean up after an agent, relayed by the hub in
  the operator's words: "Add to the core but one issue I have found is that
  garbage collection never happpens". Read by the hub as: the
  positive-evidence rule goes into the core, and work proven dead is collected
  on a schedule, not only reported; the wording is shown to the operator.
- Doctrine fixes, relayed in the operator's words: "(a) List the gaps
  (Recommended), (b) Check questions (Recommended)".
- Merge reading: still open; the operator asked what a sign-off item is ("Why
  abor with sign off items never auto merges? What's that?"), which the hub
  is answering.
- Merge reading after the sign-off explanation, the operator's words:
  "I think every person would want to deal with those sign offs differently.
  In my case I'd prefer them during the spec creation or while walking the
  feature after the spec is done and/or the behaviour can be live tested by
  the operator" (observation 7eececac). Then, on the four readings with
  reading 1 rewritten, relayed verbatim: "All right; change later
  (Recommended)", the option "All four are right": the readings stand, and
  whole-spec auto-merge and later sign-offs go to their own merge-rule
  amendment.

**Earlier answers re-checked against the final text.** From the parked
2026-11-30 entry above: the trial lengths ("Lets make it 3 days each then",
with 1 day after) and the guard-removal span ("Keep 7 days (Recommended)",
"Keep old guards logging (Recommended)") stand, the text under them unchanged
in meaning, written as superseding requirements. The ledger answers ("Whole,
secrets masked", "Feedback and requests", "When you respond", and the relayed
ledger approval) stand, carried as REQ-E1.8. "Trial first, then real run"
stands and moved, with the measured run, into Task 7.1. "Fix all three now"
was replaced by "Check at go-live" (the report after going live). The design
and verification answers ("Keep as walked", "Keep the plan") were given to
"no change" and do not cover this text: design and verification changed, and
both are put to the operator in the approval summary. The task-graph and risk
answers were given on text that no longer stands; this walk re-asked both.

**Corrections this session owed, and how each was put right.** The parked
entry's list: the design question's claim that no decision contradicts a
requirement was the first walk's ledger, not a check (this walk's lens checked
it); Task 16's host results do not wait on machine setup (stated in the
approval summary); the risk claim that the kill switch and the floor catch a
rare wrong call was wrong (a corrected risk row was accepted). This session's
own: the step-order question did not say that dropping "Task 8 waits for Task
7" also cut Task 8 off from Tasks 5 and 3 (re-asked, answered "Task 8 waits
for 5"); its first wording of the floor-owner question said Task 1 was stopped
on the floor decision, corrected by mission control before it reached the
operator; its first merge reading and the four floor questions were returned
as hard to read and re-asked in plain words.

**What changed, by file.** requirements.md: REQ-A1.4, REQ-D1.2, REQ-D1.6,
REQ-D1.9, REQ-E1.6, REQ-G1.8 and REQ-H1.2 superseded by REQ-A1.6, REQ-D1.10,
REQ-D1.11, REQ-D1.13, REQ-E1.8, REQ-G1.9 and REQ-H1.5; new REQ-A1.7,
REQ-B1.10, REQ-C1.9, REQ-D1.12, REQ-E1.9, REQ-E1.10, REQ-E1.11, REQ-F1.5 and
REQ-H1.6; the Goal, Scope, Out of scope, Changelog and Sources follow.
design.md: D-4, D-6, D-14 and D-21 superseded in part by D-24, D-28, D-25 and
D-31; new D-24 to D-33. tasks.md: new Tasks 1.2, 1.3, 1.4, 1.5, 4.1, 5.1,
5.2, 13.3 and the go-live tasks 7.1, 8.1, 9.1, 10.1, 11.1, 12.1, 13.1, 13.2,
14.1, 15.1; Tasks 3, 5 to 16 edited; Task 1's block unchanged (it builds the
signed text and merges on its own; Task 1.4 narrows its floor after).
test-spec.md: an entry for every new or superseding requirement.

**Glossary, added by this amendment** (the glossary in the Goal section above
predates it; where they differ, this one holds):

- *Floor*: the four kinds of act REQ-D1.10 lists, which no policy can allow;
  every other human gate is held by a named mechanism (REQ-D1.12).
- *Slice*: a task whose code changes a live decision or session outcome
  (Tasks 5.1, 7 to 15; REQ-G1.9). *Go-live task*: the task holding a slice's
  shadow window, real-host runs and report (Tasks 5.2, 7.1 to 15.1).
- *Live switch*: a slice's on switch, off when merged, turned on only by the
  core once its window closed clean and the must-allow set passes (REQ-H1.5);
  distinct from the *kill switch*, which returns every session to the shell
  path (REQ-H1.3).
- *Must-allow set*: recorded false refusals the engine must run (REQ-H1.6).

**Task graph.** From the `Dependencies:` lines (`scripts/spec-graph.sh
specs/core-rewrite` renders it; its critical path is the source, not copied
here). Deliberate non-edges, so nobody "fixes" them: Task 3 has no dependency
but merges only after Task 1 (the operator's "Only Task 3 may"; its launch is
set by hand onto Task 1's branch); Tasks 7, 11 and 15 do not wait on Tasks 5,
10 and 10 ("Drop group A"); Task 8 waits on Task 2 only through its go-live
task ("Move it to going live"); Task 13.1 does not wait on Task 8.1, so Task
8.1 can wait on it ("Engine waits for Task 13") with no cycle. Tasks 1.1, 2
and 4.1 remain free of the Task 1 chain.

**Risk register, added rows** (accepted by the operator, "Accept all five"):

- **Row 11.** A short trial can miss a wrong call that is not one of the floor's four
  kinds; neither the floor nor the kill switch catches it unless someone
  notices. Early signal: the must-allow set, result comparison and each
  slice report.
- **Row 12.** Untried code sits merged with its switch off while later steps build on
  it. Early signal: each go-live task's window and report.
- **Row 13.** Task 3 starts on Task 1's unreviewed branch and may need rework. Early
  signal: Task 1's review changing an interface Task 3 uses.
- **Row 14.** Human gates outside the four kinds rely on the forge's rules or a typed
  verb; any without one is an open gap. Early signal: Task 6's gate list.
- **Row 15.** Tasks 7.1 and 9.1 need the operator's machine setup (the sandbox package,
  the service install) and stall without it. Early signal: the Deferred
  bullets' gates firing with the setup undone.

**Lens review.** Artifact class: spec (the spec lens set). Delta-scoped,
fan-out: one read-only reviewer per lens over the amendment's diff, then a
second pass of two reviewers over the text added after the first; findings
validated against the bundle and the cited sources (human-gates, the Task 1
branch's code, the answer path in today's supervisor script) before
disposition.

| Lens | First pass | Second pass |
| --- | --- | --- |
| Contract correctness and internal consistency | 13 | 9, shared with coverage |
| Ambiguity and interpretation forks | 12 | 7 |
| Citation and coverage integrity | 8 | with consistency |
| Dead verification paths | 11 | with consistency |
| Testability | 11 | with consistency |
| Decision-domain gaps | 8 | 5 |
| Cross-file consistency | 11 | with consistency |
| Documentation and glossary drift | 7 | with ambiguity |
| Security (reframed: data hygiene, contract holes) | 6 | 3 |
| Rendered-content safety | n/a | n/a: plain markdown, no executing context |

Dispositions, by group (duplicates across lenses merged):

- **Put to the operator as forks and answered:** the wait from Task 8 to
  Tasks 5 and 3; who turns a live switch on; what a clean window means for
  slices that decide no permission; which task narrows the floor; the four
  readings of the operator's words.
- **Applied as spec edits:** stale references to superseded requirements
  (REQ-I1.1, design's cross-cutting list, the test entries naming Task 7's
  report); D-6 marked as superseded in part; the Goal and Scope wording of the
  floor; definitions of each floor kind (the forge credential sources, the
  branch the session's row names, the person's pull request); a typed verb's
  own use of its credential; the live switch kept distinct from the kill
  switch, its flips logged and reported; REQ-H1.5's floor ground tied to the
  four kinds; the measure raise given an owner and its waiting tasks defined
  by Dependencies; Task 6 gaining the approval-record reader and the gate
  list REQ-D1.12 asks for; Task 1.2's sources limited to this host and
  generic lessons, redacted, its CI run on fixture engines only; Task 1.3's
  migration digest and release-build rule; whole answers in service mode in
  Task 9; Task 9.1 required to meet the bound, not only record it; the kill
  switch restoring the guards' blocking; one live-switch mechanism (Task 1.5)
  that every slice waits on; the answer record's binding fields and single
  delivery; the ledger export kept out of repositories; the cleanup rule's
  terms defined, its evidence re-read at the act, a process start-time match,
  and the reclaim copy before a worktree is removed; the question check's
  fields, its unparseable case, its reading of the installed rule block, and
  the plain-text channel recorded as an open gap; the panel task stated as
  not a slice; the estimates note in the tasks intro.
- **Declined, with reasons:** Task 1's citations of superseded requirements
  (it builds the signed text by the hub's call and merges on its own; Task 1.4
  narrows the floor); per-task slice-report contents (REQ-G1.9 states the
  measures and the raise every go-live task cites); a settings rule blocking
  class merges (class merges run through the merge helper, not the porcelain
  merge a static rule matches); host acts for Tasks 5 and 13.1 (they arise in
  normal use; risk row 15 covers the machine setup); a frame-cap value in Task
  8 (the fixture runs past the configured cap); the validator's REQ-I1.1
  warning (only its pointer to a superseding requirement changed, and its test
  entry still verifies it).
- **Deferred to a named backlog:** none.

**Altitude check:** D-1's altitude claim stands; the amendment adds doctrine
work at the doctrine altitude (Task 4.1's rule blocks) and capability work
beneath it. **Ship-gate check:** the out-of-band changes this walk named, the
whole-spec auto-merge and per-person sign-off timing in human-gates, carry
observations 14ef2ebf and 7eececac; the operator's machine setup keeps its
gated Deferred bullets.

**Stale-reference sweep:** run after both passes over the four spec files;
the only remaining citations of superseded requirements are Task 1's block
(declined above) and the namespace-qualified control-plane IDs.

**Approval.** Summary presented to the operator in plain words: what changes
(slices merge switched off and the core turns each on after a clean trial and
a passing must-allow set; the floor's four kinds; the added work; the design
and test plan changed to match, the earlier "no change" design and
verification answers now covered by this approval; the correction that Task
16's measurements do not wait on machine setup); which tasks can run side by
side once it merges and the files more than one of them writes (information
only; no dependent task starts before this amendment merges); what signing
does; and what was not checked (no code built or run against this text, the
Task 1 branch read and not run). The confirmation offered a change-first and a
hold option at equal weight. Operator's answers, relayed by the hub as their
own picks, verbatim: "Sign off and publish"; on the amendment's kind, "Change
of meaning (Recommended)". This entry completes the delta-walk entry above,
whose own record carries no class, lens pass or anchor.

Validator after the edits: `scripts/spec-validate.sh specs/core-rewrite`, no
error other than the anchor this record writes, one warning (REQ-I1.1,
declined above). Lint: `markdownlint-cli2` over the bundle and brief, no
issue. No harness-provided decision log was present; the transcript mirror is
skipped for this run.

Class: meaning
Lens-pass: the lens review recorded above in this entry (spec lens set,
delta-scoped, fan-out, two passes, every finding dispositioned)
Anchor: `f1c3322abb0cf16b1f4e9f0e3b83b2ca320feed7` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`

### Amendment 1 fix after review on its pull request (2026-12-02)

PR-Agent left three findings on the amendment's pull request, each checked
against the text and found real: Task 16's Dependencies omitted Task 5.2;
Task 7.1's one-program first use had no matching step in REQ-H1.5's switch;
REQ-H1.5 named no default trial for the question check. Mission control put
the choice to the operator through the hub. The operator's answers, relayed
verbatim: on how to fix, "Fix now, re-sign lines (Recommended)"; on the
switch, "One program first (Recommended)"; on Task 16 and the question
check's default, the operator heard both fixes (Task 5.2 added to Task 16's
Dependencies, a 7-day default named in REQ-H1.5) and did not object, the
re-sign showing them.

**Lines changed:** REQ-H1.5 (a switch may go live on one program first, then
everywhere, the second step only once the first step's slice report is
recorded; the question check's default trial named as 7 days), D-25 (the same
sentence), Task 1.5 (the two-step switch and its fixture), Task 7.1 (uses it),
Task 16 (waits on Task 5.2), the REQ-H1.5 test entry, and a Changelog line.

**Lens review:** delta-scoped, walked inline (a narrow delta of three
findings): contract consistency, ambiguity, coverage, testability and
cross-file consistency checked over the changed lines and what depends on
them; no new finding. Validator: no error but the anchor this entry writes,
the REQ-I1.1 warning as before. Lint: no issue.

**Added to the fix, relayed by the hub.** Offered an operator-only "go live
now", the operator said, verbatim: "Yes, make it flexible so it can be easily
swapped if it ends up not working out. Also 3 days is probably enough". Drafted
on the hub's reading: only the operator, on an approval record in their own
words, can switch a slice live before its trial ends (the must-allow set still
passing), or back off or back to its trial, each in one act the core performs,
logged and reported; the question check's default trial is 3 days, not 7. Two
readings are put to the operator at the re-sign: whether "easily swapped" also
makes the early go-live itself a setting that can be turned off, and whether
3 days covers the question check only or every slice added later. Lines
changed beyond those above: REQ-H1.5 and Task 1.5 (the early go-live and the
switch back), D-25, the REQ-H1.5 test entry, the Changelog line. An early
go-live needs Task 13.1's approval records live, so it is not available to
go-live tasks that run before them.

**Re-sign.** The operator was shown the four changes in plain words, each with
an example (the two-stage go-live; the operator-only early go-live and the
one-act switch back, available once approval records are live; the question
check's trial; the final task waiting on the question check), the two
choices, and approve, change-first and hold options at equal weight. Answers,
relayed by the hub as the operator's own picks, verbatim: Choice A, "Also a
setting (Recommended)"; Choice B, "Every later step (Recommended)"; the
re-sign, "Approve and re-sign". Applied: the early go-live is itself a setting
the operator can turn off or replace, with no early go-live while it is off;
the question check and any slice added later default to a 3-day trial.
Validator: no error but the anchor this entry writes, the REQ-I1.1 warning as
before. Lint: no issue.

Class: meaning
Lens-pass: the delta-scoped lens review recorded above in this entry (walked
inline, a narrow delta, no finding)
Anchor: `d6d776469dfbd9b4c4c8c38bb881e40aeca2c1ea` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`

### Amendment 2 (walk opened and signed 2026-12-02)

Human-declared: the operator approved this walk by name at universal-binary's
amendment sign-off on 2026-12-02: "the next walk then adds the kept pieces to
the core plan". Scope: give each piece the operator kept from universal-binary
(its REQ-H1.1 and D-19) a requirement, a test entry and a task. No existing
requirement changes meaning.

**Pre-flight.** Derived Active; the recorded anchor matched before the edits.
Questions reached the operator through mission control and the hub; answers
are recorded as relayed. No harness-provided decision log was present, so the
structured transcript mirror is skipped for this run.

**Answers, verbatim:**

- Where the side-by-side comparison and speed tool is built: "Build it once
  (Recommended)" (its own small task right after the shim form lands; each
  later script-moving task adds its recorded cases and shows a clean
  comparison).
- How far the workflow-step rule reaches: "Only edited steps (Recommended)".
- Sign-off: "Approve (Recommended)"; class: change of meaning.

**Where each piece landed.** Task 3: REQ-B1.11 (notice file, name check),
REQ-B1.12 (quiet pre-download), REQ-B1.13 (macOS first run), REQ-B1.14
(placement guard), REQ-B1.15 (mirror, offline, reserved exit), REQ-B1.16
(fresh-machine record). New Task 3.1: REQ-H1.7 (side-by-side comparison) and
REQ-H1.8 (hook speed), consumed by Tasks 5, 6, 10, 11, 12 and 15. New Task
1.6: REQ-A1.8 (fake clock) and REQ-A1.9 (workflow-step rule). New Task 17:
REQ-I1.4 (bootstrap note and check) and REQ-I1.5 (doctrine restatement).
Design D-34 records the carry; the user-set shell selector is not carried.

**Lens review:** a read-only lens agent ran over the delta (mapping, coverage,
testability, cross-file consistency): ten findings, each dispositioned.
Applied: Task 1.6 moved after Task 1.5 and Task 1.5 now waits on it (the clock
must exist before the shadow windows use it); Task 1.6's Done-when checks the
clock check over the repository's own suite; Tasks 12 and 15 cite REQ-H1.7 and
wait on Task 3.1; REQ-B1.12's time bound is a configured setting with a
Done-when; Task 3's Done-when covers the defaults and options rows, stderr
message, reserved exit value and the install record's CI check; the placement
guard's shim clause reads as "execs only the stable command name"; Task 8's
kill-switch Done-when covers no executable present; Task 17's note goes
through the bootstrap bundle's own signed amendment. Declined: qualifying
"bootstrap D-34" further (already namespace-qualified), a Task 2 dependency
for Task 17 (Task 17 records its own amendment), and widening "normative
token" (REQ-I1.5 states its definition).

**Edits that change or add to what the operator approved, for the PR top:**
(1) REQ-H1.8's speed test is a median against the shell median plus its
run-to-run spread, not a strict "slower on any platform" (a tolerance the
operator did not choose; it makes the check testable on shared runners);
(2) a hook shim's reserved exit denies, never allows, and the kill switch must
work with no executable present (REQ-B1.15, Task 8); (3) REQ-B1.12's fetch
time bound is a configured setting; (4) Task 1.5 now waits on Task 1.6.
Items 1 to 3 add behaviour beyond the operator's wording.

Validator: no error but the anchor this entry writes. Lint:
`markdownlint-cli2` over the bundle and brief, no issue. Not checked: no code
was built or run against this text.

Class: meaning
Lens-pass: the read-only lens agent recorded above in this entry (delta-scoped,
ten findings, every one dispositioned)
Anchor: `96cdb41d32c6c3abb05e1dda2ec29622b6a13dc3` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`

### Amendment 2 failure-handling re-walk (walked and signed 2026-12-02)

Delta re-walkthrough on the same unmerged pull request, replacing Amendment 2's
edit on hook exit and the kill switch with no executable (its edit (2) above,
and the "reserved exit" passages in "Where each piece landed" and the lens
summary, which no longer describe the bundle). Human-declared: the operator
asked for this change on 2026-12-02 ("yes, send the changes to the core
rewrite"). Pre-merge, so the new text amends Amendment 2's own additions in
place; the one requirement already on main it touches, REQ-B1.7, is superseded
by a new ID (REQ-B1.17) inside this pull request, per the format's rule.

**Answers, verbatim (relayed through mission control and the hub):**

- An older verified copy when the installed version cannot be fetched or
  verified: "Yes, with a warning (Recommended)".
- Backup mode's shipped lifetime: "1 hour (Recommended)".
- Sign-off: "Approve (Recommended)"; class: change of meaning.
- The other three Amendment 2 edits (speed-check tolerance, pre-download
  time bound, Task 1.6 before Task 1.5) were confirmed by the operator on
  2026-12-02 ("Confirm all three (Recommended)") and not re-walked here.

**What changed.** REQ-B1.17 (supersedes REQ-B1.7): retry, then keep the last
verified copy running with a warning naming both versions; a copy that fails
verification never runs; the shim version check no longer refuses a verified
older copy. REQ-B1.18: with no verified copy, only hooks on the fixed
safety-hook list block, with one repair command; the rest skip with a warning;
a present executable that fails to decide is never a skip. REQ-H1.9 and
Task 8.2: operator-only backup mode, off by default, expiring (1 hour
default), floor held, calls logged. REQ-B1.12 and REQ-B1.15 reworded in place;
Task 3 and Task 8 and the test entries follow; design D-35.

**Wording differences from the operator's stated intent, shown at sign-off:**
the log lists every call made under backup mode, not only those Claude Code
allowed (the core is not there to know); "no verified copy" is a marker the
fetch writes once a copy verifies.

**Lens review:** a read-only lens agent over the delta (mapping, coverage,
cross-file consistency, enforcement, fail-open paths): eight findings, all
applied: the shim version check and the older-copy fixture; the retrier named
and the fetch also triggered by a version difference; silence scoped to the
no-verified-copy case; a check that the safety-hook list covers every hook
declaring a floor gate; a present executable that fails to decide denies or
asks; the backup mode's switch checked without the core and write-denied to
sessions; Task 8.2 waits on Task 6; this entry added as the record.

Validator: no error but the anchor this entry writes. Lint:
`markdownlint-cli2` over the bundle and brief, no issue. Not checked: no code
was built or run against this text. One open build question, for the task
that builds it: whether Claude Code lets the auto-mode classifier be selected
by a settings profile for sessions already running (the spec says sessions run
under it; Task 8.2's fixture covers new sessions).

Class: meaning
Lens-pass: the read-only lens agent recorded above in this entry (delta-scoped,
eight findings, every one dispositioned)
Anchor: `422073cb11eb8ee3846ab5ad3297957697617681` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`

### Amendment 3 (walk opened and signed 2026-12-03)

Human-declared: the operator asked at the hub on 2026-12-03 for a fix in the
core for mission control handing them its own work, and approved this
amendment by name at the end of its walk. Scope: seven pieces, each added to
a task the bundle already has; no task is added. Two records are superseded:
REQ-C1.7 by REQ-C1.10 and, in part, D-12 by D-37.

**Pre-flight.** Derived Active; the recorded anchor matched before the edits.
Questions reached the operator through mission control and the hub; answers
are recorded as relayed. No harness-provided decision log was present, so the
structured transcript mirror is skipped for this run.

**Answers, verbatim:**

- Whether all seven pieces are built before the core is code-complete: "All
  seven now (Recommended)".
- How strictly the session the operator works in is kept to recorded items:
  "Strict (Recommended)".
- A question that hands the operator a command: "Refusal shown or sent back
  (Recommended)".
- Who decides whether a rule carries a review date or is standing: "Session
  decides (Recommended)".
- The eight further gaps the plan review found: "Own amendment next
  (Recommended)".
- Sign-off: "Approve (Recommended)"; class: change of meaning.

**Where each piece landed.** REQ-E1.13 (a core verb the harness refuses is
recorded and raised by the core): Tasks 5 and 8. REQ-C1.10 (the successor's
brief from the store alone, supersedes REQ-C1.7): Tasks 13 and 13.2; Task 13 also takes
the rule store's verbs into the core. REQ-E1.12 (only recorded items reach
the session the operator works in): Tasks 8 and 13. REQ-A1.10 (a rule
carries a review date or is standing): Task 13. REQ-F1.6 (a worker's result
stays in its owner's inbox until read): Tasks 8, 10 and 13. REQ-F1.7 (long-lived
processes recorded with the version they run; due timers fire host-wide):
Task 10. REQ-G1.10 (a review pass runs its gates once): Tasks 14 and 14.1. Design D-36 to D-43 give each piece its failure, how often the record
shows it, its cost and what it removes, and list what was judged and left
out. One piece is deferred until the engine is live (the Deferred entry in
`tasks.md`): returning a question the record already settles.

**Lens review:** read-only lens agents in the foreground, in three rounds,
with a delete-or-simplify lens weighted equally with cross-file consistency,
coverage and testability, enforcement, and interface accuracy against the
harness's documented hooks. Round one judged the first draft overbuilt; that
draft was discarded and rewritten smaller, which cut declared report classes,
an inferred-refusal rule, an idle detector, per-fix checks and a closing
whole-branch pass (each listed under D-36 as judged and not added). Round two
over the rewrite: ten findings, all applied. Round three over the text added
during the walk (the worker-owner sentences): six findings, all applied: the
owner is the launching session or the mission-control role, REQ-E1.3's order
applies once an owning session is retired, a worker of a program with no
mission control counts under its launcher's program, an item unread at a
handover is read once, the fixtures assert where the item is, and the report
from another host has a Sources line. No finding was declined or deferred.

Check items within the pass. Altitude: no trigger in the Sources, not
applicable. Ship-gate: the bundle names no out-of-band fix; the eight further
gaps are a later amendment (D-36), and the plan review's fixes outside the
spec are mission control's follow-ups, not this bundle's. Enforcement:
`scripts/enforcement-lens.sh specs/core-rewrite` flags none of this
amendment's requirements; REQ-E1.12 records its one open gap (text a session
writes in its own turn) in its own text. Stale-reference sweep: REQ-C1.7 and
D-12 are cited only by their superseding records, their own bullets, and by
REQ and task lines that rely on the parts of D-12 that stand.

**Edits that add to what the operator approved, for the PR top:** none beyond
the seven pieces as asked. Three limits are stated in the text rather than
closed: text a session writes in its own turn cannot be hidden by any hook
(REQ-E1.12); a refusal is recorded only where the harness reports it, which
is the classifier's denial and not a dialog answer or a deny rule
(REQ-E1.13); a rule past its review date stays in force and is shown, never
withdrawn by the core (REQ-A1.10).

Validator: no error but the anchor this entry writes. Lint:
`markdownlint-cli2` over the bundle and brief, no issue. Not checked: no code
was built or run against this text, and the convergence loop was not run on
it (a spec-only change).

Class: meaning
Lens-pass: the read-only lens agents recorded above in this entry
(delta-scoped, three rounds, every finding dispositioned)
Anchor: `b6cad9562056cbb60bf66849b87ad01a63ecad57` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`

### Amendment 4 (walk opened and signed 2026-12-04)

Human-declared: at amendment 3's walk the operator sent the gaps a review of
the whole plan found to their own amendment ("Own amendment next
(Recommended)"), and on 2026-12-04 asked through the hub for it to be drafted
and walked. Drafted on amendment 3's signed branch, which is not yet merged,
so this amendment builds on its text. Scope: eight gaps, each added to a task
the bundle already has; no task and no floor kind is added. Four records are
superseded: REQ-D1.12 by REQ-D1.14, REQ-E1.3 by REQ-E1.14, REQ-E1.4 by
REQ-E1.15, REQ-G1.5 by REQ-G1.11.

**Pre-flight.** Derived Active; the recorded anchor matched before the
edits. Hub rules r-23, r-51, r-87, r-118 and r-191 were read from the hub's
rule store; the planwright program's rule loader refused ("program
'planwright' is not configured"), so its rules were read from its store
file. Questions reached the operator through mission control and the hub;
answers are recorded as relayed. No harness-provided decision log was
present, so the structured transcript mirror is skipped for this run.

**Answers, verbatim:**

- Whether to build the operator-facing readiness condition now or record it
  as a gap: "Build it now (Recommended)".
- How strict the landing hold is by default: "Hold at slot count
  (Recommended)".
- Sign-off: "Yes I approve that but i wonder if I'm approving a rule that
  would prevent pushes". "That" was the hub's proposal: everything as
  drafted except the release point, which became "publishing a release
  stays an agent act (a launched release worker fast-forwards main and runs
  release-publish.sh, per the hub's standing rule), allowed in code only
  after the operator has merged that release's PR; the core's push command
  still refuses every other tag push". Class: change of meaning (the
  approval question asked for approval as a change of meaning).
- The operator's worry about pushes: checked against the text before
  signing and relayed to mission control; no requirement of this amendment
  restricts a branch push.

**Recorded reading (the release gate).** human-gates names publishing a
release a human gate, and REQ-A1.6 lets code perform a human-gate act only
on an operator approval record. For releases, the operator's merge of the
release pull request is the human act that gate requires, and no further
approval record is asked for: the operator approved wording that names the
merge as the gating act ("allowed in code only after the operator has
merged that release's PR") and asks for no extra yes, which is hub rule
r-51 (once the operator merges a release pull request, a launched release
worker publishes it). Mission control settled the reading on that ground on
2026-12-04. That the human-gates release row's wording does not yet match
is an observation carried by mission control, outside this bundle.

**Where each piece landed** (design D-44 gives each one's failure, how
often, cost and what it removes, and what was judged and left out).
REQ-D1.14: Tasks 6, 8.1 and 16. REQ-E1.14 and REQ-E1.15: Tasks 8 and 9,
with citations moved in Tasks 9.1 and 10. REQ-E1.16: Task 13. REQ-G1.11:
Task 15, which now also depends on Tasks 10 and 12. REQ-C1.11: Task 12.
Pointers to the superseded records in REQ-A1.6, REQ-E1.12, REQ-F1.6,
REQ-F1.7 and design D-24, D-36 and D-40 now name their successors; REQ-F1.6
restated the old owner order and now follows REQ-E1.14 (an amendment
annotation on amendment 3's unmerged text, so amendment 3's pull request
merges first). Expression-only: the Sources give each cited rule its date
and words and say where it went; two program rules cited as hub rules are
named as program rules.

**Lens review:** read-only lens agents in the foreground, with a
delete-or-simplify lens weighted equally with cross-file consistency,
coverage and testability, enforcement, and stale references. Round one
over the draft: two agents, sixteen findings. Applied: the shell-text
release refusal and its place in the must-never-allow set dropped; the
ledger-based launch bypass replaced by the launch script's existing
operator-asked pass, which removed a dependency on Task 13; D-44's
evidence and "removes" claims corrected; the call digest names the
session's kind; a hub-owned prompt pushes the operator at the timer; an
unreadable forge rule counts as not held, with the accept path tested; the
hub sees a raised prompt's program, session and wait but not its text, as
the shipped escalation does; stale pointers moved; a program rule's
attribution fixed; fixtures added for the hub's listing, digest equality,
the engine's accept path and the empty path list; the changelog's task list
completed. Declined, with the reason in D-44: an operator waiver of the
guards' removal while a gap is open (the old guards stay until the core
replaces them), and a looser match than the exact call for closing as fixed
(r-118 asks that the same case pass); and adding words to REQ-E1.12's
delivery list, whose fired-escalation kind already covers a raised prompt.
Round two over the release revision: one agent, five findings. Applied: the
release worker defined by its launch record; the release script's other
outward act (its relabel of the release pull request) routed through the
verbs, with a fixture running the script against a fixture core; D-44's
fixture wording; two lines re-wrapped. Declined: adding the release acts to
REQ-D1.11's merged list, which already requires every outward act to go
through a verb, so REQ-D1.14 naming the verb is enough.

Check items within the pass. Altitude: no trigger in the Sources, not
applicable. Ship-gate: the bundle names no out-of-band fix; the human-gates
wording is mission control's observation. Enforcement:
`scripts/enforcement-lens.sh specs/core-rewrite` flags none of this
amendment's requirements, and REQ-D1.12's flag is gone with it. Open gaps
stated in the text rather than closed: whether the operator saw a change
running before saying yes (REQ-C1.11). Decision-domains: the delta crosses
authorization and configuration, both already decided (D-4, D-24, the
config-knob seam); no undecided domain. Stale-reference sweep: the four
superseded records are cited only by their successors, their own bullets,
the changelog, and decision text that relies on parts that stand.

**Edits that add to what the operator approved, for the PR top:** the
release worker's other outward act (the relabel) goes through the verbs;
the hub sees a raised prompt without its text; the launch script's
operator-asked pass is carried unchanged into the one admission check.

Validator: no error but the anchor this entry writes. Lint:
`markdownlint-cli2` over the bundle and brief, no issue. Not checked: no code
was built or run against this text, and the convergence loop was not run on
it (a spec-only change).

Class: meaning
Lens-pass: the read-only lens agents recorded above in this entry
(delta-scoped, two rounds, every finding dispositioned)
Anchor: `41713f0c7b77f5722feb0bb9f2988771c6e1afe0` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`

### Amendment 5 (walk opened and signed 2026-12-04)

Human-declared: on 2026-12-04 the operator asked through the hub for the
cause of two failures to be found and fixed (an act handed to them that an
agent could have finished, and a false claim about their device), named the
piling-on of rules as a third, and chose both a sweep for further gaps and a
consolidation followed by a freeze, as one job and one walk. Drafted on main
after amendment 4 merged. Scope: one principle and a removal list (design
D-45, which gives each line's replacement and when it goes); no task and no
floor kind is added. Superseded: REQ-A1.10 by REQ-A1.11, REQ-D1.7 by
REQ-D1.15, REQ-E1.8 by REQ-E1.19, REQ-E1.12 by REQ-E1.17, and D-6, D-37,
D-38, D-39, D-43 and D-44 in part by D-45. New: REQ-D1.16 and REQ-E1.18.

**Pre-flight.** Derived Active; the recorded anchor matched and the validator
reported no error before the edits; the tasks the delta touches (6, 8 and
13) were unstarted. Both rule stores were read from their files. Questions
reached the operator through mission control and the hub; answers are
recorded as relayed. No harness-provided decision log was present, so the
structured transcript mirror is skipped for this run.

**Answers, verbatim:**

- The sweep's findings and the removal list, shown before the walk: "Go
  (Recommended)".
- When a command may reach the operator, changing their amendment 3 answer
  "Refusal shown or sent back": "Only acts that are yours (Recommended)".
- Who brings a signed spec branch up to date with main: "I think it would be
  easier to narrow down when it's not allowed instead of a whitelist"; then
  "How bad would be to support the slip?"; "Yes" to a redraft with the hub's
  three-way check recommended, which was then run on the 2026-12-04 history
  and refused it; and, shown both checks' results, "History check
  (Recommended)".
- When the hand-over clauses of the standing rules go: "At sign-off, one rule
  (Recommended)".
- How strictly a new rule says what it replaces: first "is this about prose
  only rules or even the one that will become code" (the hub answered that it
  covers the rule stores only, which REQ-A1.11 states), then "Name it or say
  'nothing' (Recommended)".
- The request ledger, on the hub's proposal to capture every message at
  arrival and close an item only once its outcome is seen: "both, with the
  stopgap starting tomorrow morning", and "I'm still worried the amendment
  won't be complete again". The hub relayed nine items; its stopgap is
  outside this bundle.
- What counts as having seen an outcome: "1", the option "Accept that
  definition (Recommended)".
- A short message that needs several things done: "Known miss, words shown
  (Recommended)".
- Sign-off: first "agents can merge though, no?" (the hub answered from
  REQ-D1.10: only merges they have not turned on are held, the merge classes
  they enabled keep merging, and spec pull requests and sign-off items stay
  theirs), then "Sign off (Recommended)". Class: change of meaning (the
  sign-off question said so).
- After the sign-off, eight points of a lens pass that changed meaning, put
  to them with a proposal on each: "Accept all eight (Recommended)". One
  extension of the sixth (who holds a retired worker's request): "Accept
  (Recommended)". This entry is written, and the branch published, under the
  sign-off above, on mission control's relay that the hub's last check of the
  resulting text came back clear.

**The rule for the hub's store** (D-45 item 6), its words: "Agents finish
every act except the ones reserved for the operator: a merge the operator
has not turned on, a message to a person, a force-push to or deletion of
another branch (spec branches included), and secrets, credentials or a
session's edit of its own permissions, guard, policy or audit log. A refusal
of any other act re-routes it to the path the refusal names; it never hands
the act to the operator."

**Withdrawn at sign-off, by the hub:** the hand-over clauses of hub rules
r-122, r-158, r-155 and r-200 and of planwright program rule r-40, each rule
superseded by itself without the clause. Withdrawn later, with the code that
replaces them: hub rule r-143 and r-60's "record it and route a detector
upstream" (Task 13), and the rule above once REQ-E1.17 and REQ-D1.16 are
live and the 2026-12-04 push has been replayed.

**Session notes retired at sign-off** (D-45 item 8): `drivable-handoff-instinct`,
`flip-request-means-flip-not-sync`, `no-manual-quests-for-operator`,
`spec-publish-should-be-agent-path`, and the half of
`spec-branch-sync-has-no-agent-path` that hands the push over; the one note
that states the principle, `refusal-names-the-route`, replaces them.

**Where each piece landed.** REQ-D1.15 and REQ-D1.16: Task 6, the refusal's
path field also Task 8. REQ-E1.17: Task 8. REQ-A1.11, REQ-E1.18 and
REQ-E1.19: Task 13, with Task 13.2's citation following. Pointers to the
superseded records in REQ-C1.10, REQ-D1.14, REQ-E1.13, REQ-E1.16, REQ-F1.7
and REQ-I1.1, and in design D-6, D-36 and D-44, name their successors.

**The open inputs the sweep read** (hub and program follow-ups f-182 to
f-196). f-182 (corrections not logged): REQ-E1.19 captures every message on
arrival and its close of a problem report names the fix. f-184 (routine
turns in the operator's pane) and f-188 (a finished worker's result never
read): amendment 3, now REQ-E1.17 and REQ-F1.6. f-186 (where polish time
goes): amendment 3. f-187: its command half is replaced here (REQ-E1.17),
its runner half is amendment 3's. f-196 (a refusal read as a dead end):
REQ-D1.16. f-194 (calls that hang on an unresponsive worker stream): in no
text, left for Task 8's supervisor to weigh. Not this bundle's, each staying
a follow-up of its program: f-183 (the hub's rule sort), f-185 (another
bundle's amendment), f-189 (a machine-setup pull request after Task 9),
f-190 (panel-review latency), f-191 (a shell guard pattern), f-192 (the
shipped package's dev file), f-193 (a cost scan's partial read) and f-195
(two verbs of the shell event script). None of these eight hands the
operator an act.

**Lens review:** read-only lens agents in the foreground, with a
delete-or-simplify lens weighted equally with cross-file consistency,
coverage and testability, enforcement, and stale references. Round one over
the walked draft, five agents. Applied: REQ-D1.16's registry of refusal
kinds and its doctor print removed as a new mechanism; undefined terms
defined (the spec's directory, the forge head's history, the session and its
row, a due follow-up); REQ-E1.18 narrowed to follow-ups; REQ-A1.11's
mechanics corrected; the floor's wording aligned to REQ-D1.10; superseded
markers and Sources traceability added. Declined: adding D-45 to Task 16's
citations (the guards and the shell runner leave at Task 16 whatever this
amendment says); removing the amendment annotations (the bundle's
convention); cutting the doctor's count of rules that declare nothing (the
operator chose it); cutting REQ-A1.11's scope sentence (the hub asked for
it); trimming the quoted answers in D-45 (the bundle's convention); dropping
REQ-D1.15's "Every other spec-branch push stays refused" (it bounds the
exception). Round two over the rewritten requirements, one agent: no
blocking finding, five to fix and six minor. Applied: the supersede call's
declaration; the spec's folder and a commit without it; the session's repair
of a path both sides changed, and of a merge main moved past; where a
session kind and an approval record are defined for a refusal's path; a
follow-up due on an event as well as a date, its owner when no session holds
the name, and what its hub is shown; fixtures for a new spec, a deleted
folder, a repointed configuration and a refusal's path. Declined: a Task 8
fixture for the due follow-up's delivery (Task 13 builds the item, and Task
8 precedes it); a fourth refuse-case for main deleting a spec's folder
(stated as a limit in D-45, the history check being the operator's choice).

The request ledger's text (REQ-E1.19, D-45 items 10 to 16) was added after
those rounds, at the operator's direction, and was read independently by the
hub's checker against its audits of dropped asks in seven rounds, each of
whose points was folded in or cut with grounds: three mechanisms the checker
flagged as yielding less than they cost were cut (D-45, judged and not
added). A final lens agent then read that text against itself, its test
entry, Task 13, D-45 and the requirements it leans on: one blocking finding
(a leftover of the superseded closing rule in Task 13) and the rest
smaller. Applied without the operator: the leftover, one
self-contradicting sentence, one stale pointer (REQ-I1.1) and two missing
fixtures. Put to the operator and accepted as proposed: the eight that
changed meaning, and the takeover extension (the answers above). Declined: a
fixture for a mission control's requests held by its successor's take
(REQ-C1.10's own entry tests that refusal).

Check items within the pass. Altitude: no trigger in the Sources, not
applicable. Ship-gate: the bundle names no out-of-band fix; the shell guard
is not changed for the transport check (hub rule r-177), the kickoff
session's publish script being the path that works until Task 6, and the
operator's ledger stopgap is the hub's. Enforcement:
`scripts/enforcement-lens.sh specs/core-rewrite` flags none of this
amendment's requirements. Open gaps are stated in the text rather than
closed: D-45 lists them, REQ-E1.17 and REQ-E1.19 each close with their own.
Decision-domains: the delta crosses authorization, queues, data storage and
configuration, each already decided (D-4, D-9, D-15, D-24, the config-knob
seam); no undecided domain. Stale-reference sweep: the superseded records
are cited only by their successors, their own bullets, the changelog, the
Sources and decision text that relies on parts that stand.

**Limits the operator was shown, for the PR top:** what a session writes in
a turn of its own is unchecked; a session can still misjudge a message (the
accepted known miss among it); main going back to a state the signed
branch's history holds passes the sync and keeps the signed text; news in a
peer's message that asks for nothing reaches the operator only if a session
reports it; three defaults are the drafter's picks for Task 13 to confirm
(`request_overdue_window`, `outcome_item_max_chars`,
`outcome_items_per_message`); and none of this is live until its tasks
merge. After this entry the bundle takes no further amendment until every
task of it has merged, except a safety fix that cannot wait, which the
operator judges.

Validator: no error but the anchor this entry writes. Lint:
`markdownlint-cli2` over the bundle and brief, no issue. Not checked: no code
was built or run against this text beyond the two sync checks run read-only
on the 2026-12-04 history (Sources), and the convergence loop was not run on
it (a spec-only change).

Class: meaning
Lens-pass: the read-only lens agents recorded above in this entry
(delta-scoped, two rounds and a final pass over the ledger's text, every
finding dispositioned)
Anchor: `535c87d6590ac1ceaa5800e531c04d6f7f755b49` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`

### Amendment 7 (drafted, walked and signed off 2026-12-18)

The draft parked the anchor until this walk; the sign-off record closing
this entry ends the park.

Anchor re-review: pending

Human-declared: on 2026-12-18 the operator, asked through the hub whether
the question check's trial should restart on every release or only when the
check changes, chose "Only its own code (Recommended)". Today the core judges
the check on the executable's build and its rules' digest
(`core/internal/hook`'s `CheckVersion`, `docs/core-rewrite/live-switch.md`),
so every release restarts its 3-day window, and releases have come every
few days. Task 5.2 is parked on that (its 2026-12-18 note, on its own
branch). No signed text named the build: D-33 and Task 5.1 say only that a
changed check returns to shadow. Mission control walks this on its own, not
batched with amendment 6, since Task 5.2 waits on it; the freeze (D-45) is
the operator's to keep or lift for it.

**Scope of the draft.** New REQ-H1.11 (what restarts a window: the slice's
own code or its rules; a release that leaves both alone does not), new
design D-48 (how the core computes the code's identity, with the options
weighed), new Task 5.3 building it, Task 5.2's Done-when and Dependencies
following, a pointer from D-33, and REQ-H1.11's test entry. No requirement
is superseded and no merged task changes. The new IDs sit past amendment
6's draft (REQ-H1.10, D-46, D-47, Tasks 1.7, 1.8, 6.1). The go-live command
that runs `Evaluate` and `Act` is a separate flight and is not drafted here.

**The walk** (delta-scoped amendment walk, 2026-12-18, each question put
to the operator alone through mission control and the hub, their words
quoted). Pre-flight: the bundle is Active (format version 2, stored Ready);
the validator found no error, warning only that this draft parks the
anchor; the freshness comparison differed from amendment 5's anchor by this
draft alone.

1. *What the slice's own code is, and its identity.* Asked: a fingerprint
   of the check's own source files, tests left out, computed at build; or
   adding the planwright code it borrows; a hand-bumped version; or the
   compiled code. Answer: "A: fingerprint of its own source (Recommended)".
   The draft stands (D-48).
2. *Code outside the slice's files.* Asked whether an edit to the hook that
   hands the check its questions should restart the trial. Answer: "No,
   hook doesn't count (Recommended)". The draft stands: a change there that
   should restart one uses the operator's return to the trial, or moves
   into the slice's files.
3. *The switch-over.* Asked whether the open trial may restart once when the
   fingerprint first ships, or be carried over by one-time code. The hub's
   first relay joined it with an unrelated item and answered "Both yes
   (Recommended)"; that was not taken as an answer until mission control
   confirmed the operator had seen this point on its own line ("accept the
   one-time trial restart when the fingerprint ships (at most 3 days, once)
   instead of extra one-off bridge code"). Accepted; D-48 now says so, so
   Task 5.3 builds no carry-over.
4. *Where the code lands.* Asked (rewritten at mission control's steer, since
   the go-live command's flight is nearly done and in review) whether it
   ships as its own pull request or widens that flight's. Answer: "Own small
   PR (Recommended)". The draft's Task 5.3 stands, ahead of Task 5.2; the
   trial clock starts when it merges, without waiting on the go-live flight.
5. *Task 1.1's deferred direction.* The first relay's wording ("point the
   reminder at the next change") could read as leaving the gate as written,
   so it was asked again with amendment 6 named. Answer: "wait for
   amendment 6". Edit: the deferred entry in `tasks.md` and its gate now
   name amendment 6.

**Freeze.** Amendment 5 froze the bundle against further amendment until
every task merged, the freeze being the operator's to keep or lift (D-45).
The operator declared this amendment through the hub; signing it lifts the
freeze for this amendment only, and the approval summary says so.

**Classification.** Asked whether the amendment changes meaning or only
wording, the operator chose "Meaning, run review (Recommended)".

**Landing beside amendment 6.** Both drafts edit the end of `design.md`, the
requirements Changelog, the brief's amendment log and the deferred Task 1.1
entry, which amendment 6's draft removes because it records that direction
itself. Whichever lands second takes the other's text on merge: amendment
6's removal of the entry wins over this gate edit, and records and
Changelog lines go back into number and date order.

**Lens review** (delta-scoped, four read-only lens agents in the foreground,
each told the operator's answers were settled): correctness against the
code, cross-file consistency and stale references, testability and
coverage, delete-or-simplify. No blocking finding stood after validation;
every finding below was checked against the code before it was applied.

| Lens | Covered | Findings applied | Declined |
| --- | --- | --- | --- |
| Correctness vs the code | `core/internal/hook`, `liveswitch`, `question`, the build scripts, the live-switch and shadow-hook docs | switch-over restarts through the upgrade overlap, not once; the registration field is new; how every build carries the digest; a changed check also ends a closed clean window, so REQ-H1.11 points at the mechanism instead of restating it; both docs in Task 5.3 | none |
| Cross-file consistency | citations, test pairing, IDs against amendment 6's draft, stale text | Changelog line stale and incomplete; the freeze named; landing order beside amendment 6 recorded; file-or-package wording made one | none |
| Testability and coverage | REQ-H1.11's SHALLs against Task 5.3 and its test entry | fixtures for a rules-only change, an operator-held switch, an added or removed file, `testdata/`, two checkouts at different paths, the release build path, and a development build matching a release build; the file rule pinned (D-48) | a build-failure rule for a registration naming no files: the embedded digest is in the package itself, so there is no path to name wrongly |
| Delete or simplify | REQ-H1.11, D-48, Tasks 5.2 and 5.3, the test entry | REQ-H1.11 split and its restated mechanics replaced by a pointer; a copied window length replaced by REQ-H1.5; the parser sentence reworded; Task 5.2 and 5.3 Done-when lines point at REQ-H1.11 and its fixtures | none |

How every build carries the digest was settled in D-48 as the package
embedding its own files, checked in a scratch module with the Go toolchain
this repository pins (a package can embed its own source files). Check
items within the pass. Altitude: no trigger in the Sources, not applicable.
Ship-gate: the amendment names no out-of-band fix. Enforcement:
`scripts/enforcement-lens.sh specs/core-rewrite` flags none of this
amendment's requirements. Decision-domains: the delta crosses configuration
and release (D-48, D-25), each decided; no undecided domain. Stale-reference
sweep: no text outside this amendment keys a window on the build or a
release.

**Sign-off.** The operator was shown what they approve, that signing lifts
the freeze for this amendment only, and, first, the one point the lens
review changed from their answer to question 3: the open trial keeps
restarting while sessions of the earlier release overlap the new one, then
needs a full clean window, rather than restarting once. Offered sign-off as
is, sign-off with the one-time carry-over code, or a change, they chose
"Sign off (Recommended)" (hub, 2026-12-18). `Last reviewed:` moved to
2026-12-18 on all four spec files, each touched by this amendment.

Validator: no error, warning only on the park this record ends. Lint:
`markdownlint-cli2` over the bundle and brief, no issue. Not checked: no
code was built or run against this text beyond the scratch embedding probe,
and the convergence loop was not run on it (a spec-only change).

Class: meaning
Lens-pass: the four read-only lens agents recorded above in this entry
(delta-scoped, every finding dispositioned)
Anchor: `8bc8336137f787eef65f2aa374f14dbc6ccf5d84` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`

**Checked at drafting:** the validator and `markdownlint-cli2` over the
changed files (results in the drafting session's report to mission
control). Not checked: no lens agent read this text, no code was built or
run against it, and the test suite was not run.

### Amendment 8 (drafted, walked and signed off 2026-12-22)

Anchor re-review: pending

Opened by mission control on 2026-12-22, under the operator's standing rule
that it opens drafts that are ready; the operator had not spoken on this
amendment when it was drafted. Three trials are
unclean and no amount of waiting closes them clean: an unclean window
restarts only on an operator approval record, which nothing writes until
Tasks 13 and 13.1. Two circles stand in the go-live order: Tasks 7.1 and 13.1
go live through the core's own turn (`planwright live-switch evaluate`),
which Task 8.1's parked entry bars until its findings are settled, while Task
8.1 waits for both. Task 5.2 meets the same bar without being in a circle.
The bar stays as it is until the operator signs.

**Scope of the draft.** REQ-H1.12 supersedes REQ-H1.5: what a clean window is
moves to new REQ-H1.14 (points a, b and c; D-49), each step of a two-step
switch needs a clean window of the check as it then stands, and a held slice
has no early go-live. REQ-H1.13 supersedes REQ-H1.11 (point d; D-50). New
REQ-H1.15 (point e; D-51). New Tasks 1.9, 7.2, 11.2 and 14.2; Tasks 7.1, 11.1
and 14.1 wait on theirs, and Task 13.1 on Task 1.9. Task 8.1 now delivers the
findings settled and the hold removed; the parked entries of Tasks 5.2 and 8.1
are rewritten to the split, and Task 7.1 gains one. Test entries follow. The
merged tasks keep their citations of the superseded requirements, since they
were built to them. The new IDs sit past amendment 6's reserved ones
(REQ-H1.10, D-46, D-47, Tasks 1.7, 1.8, 6.1).

**Where the draft goes past the five points.** The first three were put to
the operator in the walk; the rest go to them in the approval summary:

- *The code that judges a difference counts as part of the check* (REQ-H1.13).
  Under D-48 a window keys on the slice's own package alone, and the sandbox
  profile's judging code sits outside it, so point d by itself would restart
  nothing when that code is corrected. It counts for the window only; a live
  switch stays on.
- *Only the operator merges a change to a check* (REQ-H1.13). It is what makes
  the reviewed pull request a safeguard on every host, one with an automatic
  merge class included.
- *Points a and b reach the sandbox profile only.* The engine decides through
  the floor, so an unread call or a floor act it allows stays a difference.
- *The operator's merge also covers* the rules a slice reads, the
  registrations and the live-switch mechanism, since a change to any of them
  could end or excuse a failed trial as a changed check does.
- *Three expected differences come from the slices' own purpose:* the step
  machine refusing a completion for a missing record or a last pass that
  applied a change, and the review loop's narrower later passes. The last
  one gives up a signal, which D-49 says.
- *What the trials also require:* each completion judged once, the last review
  pass read from the review loop's own record, a pass read as applying nothing
  only on a clean work tree, and every merged slice known to the command.

**No circle is left.** Read as a graph of `Dependencies:` lines, the bundle
has none, before or after. The circles came from the bar. Adding it as an edge
from every other go-live task to Task 8.1 gives one knot, Tasks 7.1, 8.1 and
13.1. With the split bar, the engine's turn waits on Task 8.1's own findings
and Task 1.9's hold, the others on the fixes their own parked entries list, and
no knot remains; nor does one if every go-live task is also made to wait on
Task 1.9. The order that follows: the fixes every slice needs; Task 1.9; Task
5.2, which needs none of Task 1.9; Tasks 7.2, 11.2 and 14.2; Task 7.1; Tasks
10, 13 and 13.1; Task 8.1; then, with Tasks 9 and 15 built, Tasks 9.1, 10.1,
11.1, 12.1, 13.2, 14.1 and 15.1.

**Deliberate non-edges.** Task 5.2 does not wait on Task 1.9: the question
check replaces no path and needs only the fixes REQ-H1.15 names; until Task
1.9 lands, an unclean window of its own would not restart by itself. Task 8.1
names no edge to Task 1.9, which it reaches through Tasks 7.1 and 7.2.

**Freeze.** Amendment 5 froze the bundle until every task has merged, the
freeze being the operator's to keep or lift (D-45). Mission control
opening this draft lifted nothing: the operator decides at sign-off, where
signing lifts the freeze for this amendment only, and the approval summary
says so.

**Landing beside amendment 6.** Both drafts add to the requirements Changelog,
the end of the `design.md` decision log, the tasks after Task 1.6 and this
amendment log. They change no requirement, decision or task in common.
Whichever lands second takes the other's text on merge, and records, tasks
and Changelog lines go back into number and date order.

**The walk** (opened 2026-12-22; each question put to the operator alone
through mission control and the hub, their words quoted).

1. *Calls the sandbox trial's floor check cannot read (point a).* Asked:
   count them as today; log and not count them; the same with safeguards; or
   the same with a limit on the unread share. The hub's picklist put the
   safeguards as: "Not failures, but the trial can't pass if too many go
   unread, a sample is reviewed, and the sandbox must be shown to block those
   writes on this computer. You approve the exact limit later." Answer: "Log,
   with safeguards (Recommended)". Edit: the draft held the sample alone; all
   three now hold the close (REQ-H1.14, D-49, Tasks 1.9 and 7.2, the test
   entry). The answer approves no limit, which was asked next, on its own.
   *The limit.* Asked: 5, 2 or 10 unread calls in 100 allowed ones, no number
   until the reader is taught and the rest measured, or back to today's rule.
   Answer: "5 in 100 (Recommended)", given knowing it is an estimate and not a
   measured safe number. Edit: the value and that caveat (D-49).
2. *Floor acts something else stops (point b).* Asked: count them as today;
   leave them out when the stop is proven; only when the sandbox is proven to
   stop them, guards ignored; or on the profile's own rules with no proof.
   Answer: "Not if proven stopped (Recommended)", proof being a guard refusing
   that same command or a real sandbox run stopping that kind of act. The
   draft stands. Two gaps found while asking are closed: a guard's refusal was
   both a difference and a stop, and the stop now wins (REQ-H1.14); and
   Task 7.2 now records the guards' refusals for the trial.
3. *A slice built to answer differently (point c).* Asked: fail its trial on
   any difference as today; excuse the differences on a written list; the
   operator deciding each one; or not comparing those results at all. Answer:
   "No, if on a written list (Recommended)", given knowing that an entry too
   broad could hide a mistake, so each is tested. The draft stands; the test
   of each entry, a case it excuses and a near miss it does not, is now in
   REQ-H1.14 and checked by Task 1.9.
4. *A changed check restarting a failed trial (point d).* Told first that this
   takes an approval away from them, and that a small pull request can merge
   by itself where a repository's settings allow it. Asked: keep the restart
   theirs alone; let a changed check restart it with three protections added;
   or with none. Answer: "Yes, with safeguards (Recommended)", the option
   reading: "Your merge of the corrected check replaces the restart approval.
   Only you can merge changes to a check, the failed result is shown beside
   the new one, and you're told each time. Downsides: more PRs wait for you,
   and even a tiny edit restarts a trial." The draft stands (REQ-H1.13, D-50),
   D-50 now saying that the merge takes the approval's place.
5. *What counts as the check (point d).* Asked: only the slice's own files,
   as today; also the code that judges its differences, for windows only; or
   that code for live slices too. Answer: "Count it, trials only
   (Recommended)", the option reading: "Fixing that code restarts the trials
   it judges, and parts already live stay on. Downsides: it changed 11 times
   this month, and each change restarts trials and waits for your merge. A
   live part could also run beside code its trial never used." The draft
   stands (REQ-H1.13, D-50).
6. *The bar on the go-live turn (point e).* Asked: one bar for every slice, as
   today; slice by slice, the engine held; the same with the operator's yes
   each time; or one bar, the engine no longer waiting for the sandbox and
   the approval records. The hub did not show the operator the last of these.
   Answer: "Yes, part by part (Recommended)", the option reading: "Each part
   can go live once the installed version has the fixes it needs and its
   trial passes, and you're told. The main system stays locked until
   everything is settled. The risk is that a problem gets sorted under the
   wrong part and goes live. ..." The draft stands (REQ-H1.15, D-51), which
   gives its reason for rejecting the option not shown.

7. *Two bookkeeping cases the five points left open.* A step run holding a
   correction record, which the core refuses by design, and a review recorded
   after it was done. Asked: count both as today; neither, if the program can
   recognise the case; or excuse the correction alone. Answer, given
   2026-12-22 on the hub's picklist and relayed through mission control, for
   both cases: "Neither, if recognizable (Recommended)", the option reading:
   "Both still appear in the results. If the program can't tell a late record
   from a slow review, the trial fails. The downside is two more exceptions
   to build, and one that's too broad could hide a real mistake." Edit: both
   are entries on the slices' lists of intended differences, each with its
   signs and near misses (REQ-H1.14, D-49, Tasks 11.2 and 14.2, the test
   entry). The signs of a late record were drawn from the one stored case,
   and its time limit from the lengths of the first passes stored so far.

8. *A sampled call its reader cannot judge.* Told first that the reader is
   another session, which answer 1's question had not said. Asked: it fails
   the trial; the operator judges it; or it is shown and does not count.
   Answer, on the hub's picklist and relayed through mission control: "I
   decide on those few (Recommended)", the option reading: "Harmless: the
   trial goes on. Forbidden and nothing else is proven to have stopped it, or
   you can't tell either: it fails. Takes some of your time at the end of the
   trial, and the trial waits for you." Edit: REQ-H1.14, D-49, Task 1.9 and
   the test entry. The sandbox goes live before approval records do, so until
   then the rulings are read from a file only the operator's merge changes,
   which names calls and never quotes them.

**Lens review** (2026-12-22, delta-scoped, spec lens set, four read-only
agents in the foreground over the text after answer 7). The counts are what
the agents reported, before merging: several findings came from more than one.
The dispositions below are proposed for the operator's sign-off.

| Lens | Findings | Notes |
| --- | --- | --- |
| Contract correctness and consistency | 13 | the unnamed turn both barred and allowed; the second step of a two-step switch; unread, stopped and refused calls overlapping |
| Ambiguity | 14, and 2 shared with the lens above | when the sample is drawn; when a stop is on record; "kind of act"; what a correction record is |
| Citation and coverage | 6 | fixtures naming no task; go-live tasks not citing REQ-H1.14 and REQ-H1.15; Task 13.1's missing edge |
| Cross-file consistency | 7 | rule changes outside the operator's merge; parked entries; old pointers |
| Documentation and glossary drift | 5, and 8 on this entry | "trial record", "floor disagreement", "unclean", the check against its judging code |
| Dead verification paths, testability and whether the code can carry the rules | 25 | a near miss that cannot be stored; no value for a late record's length; fixes with no list; the sandbox run's host and version |
| Guard weakening (added for this delta) | 15 | the operator's merge reaching the rules, registrations and mechanism; where settings are read from; a failed window dropping out of view |
| Decision-domain gaps | 3 | how long call text is kept; the first version recorded; a session's reading as a gate |
| Altitude and homes | 3 | the fixes each slice needs had no list |
| Rendered content and disclosure | 10 lines to clear | reworded where a line read as a report of today's code; the rest go to mission control |

*Applied:* every finding above, in REQ-H1.12 to REQ-H1.15, D-49 to D-51, the
tasks and the test entries, except these.

- *Left as they are, with the reason.* A genuinely slow review still spoils
  the review-loop trial: the operator chose that in answer 7. Later calls can
  bring the unread share down while the window stays open: they are judged
  calls, and the share per session type is shown. Two releases running side
  by side end each other's windows: every ended one stays in view and none
  closes early. Whether changed judging code should turn the live engine off
  is Task 8.1's parked question already. D-49's title, D-50's use of "the
  check" and the older pointers in D-26 and D-48 stay: the requirement text
  decides, and no reader would act differently. REQ-H1.15 keeps its first-release wording, since the
  bar is lifted by it.
- *Outside this bundle:* two points on merge settings, handed to mission
  control.

**Second and last round** (2026-12-22, two read-only agents, on what changed
since the first: correctness, 8 findings; guard weakening, 8). Applied: call
text kept until the operator has ruled; a difference logged after the draw
still counting; a window that ends unclosed judging its kept acts; one stop
never excusing a call's other acts; the rulings file tied to one repository,
to calls already shown, and to the operator's merge; the first verdict on a
drawn call standing; a lifted hold leaving the switch off; a fix list that
must exist and is shortened only by the operator's merge; the packages that
judge a floor act completed; the wording and citation slips. Left: the detail
in Task 8.1's parked entry, already public and its worklist.

*Altitude check:* not triggered; the delta adds rules to a mechanism the
bundle already decided (D-14, D-25). *Ship-gate check:* the fixes outside any
task are the sandbox package, which has its deferred entry, and those
REQ-H1.15 names for every slice, which the parked entries of Tasks 5.2 and 7.1
hold. *Enforcement check:* `scripts/enforcement-lens.sh` flags none of the new
requirements; REQ-G1.9, flagged before this amendment, changed in a citation
alone.

**Checked:** the validator and `markdownlint-cli2` over the five files, and
the circle check above by a script over `tasks.md`, all after the last edit.
Not checked: no code was built or run against this text, the test suite was
not run, and no agent has read the edits the second round led to.

**Classification.** Meaning-class: it adds and supersedes requirements. The
class came from mission control with the relayed sign-off, not from a question
of its own.

**Sign-off** (2026-12-22). The operator was asked last, on the hub's picklist,
its answer relayed through the hub and mission control. They were shown these
points first:

- the sandbox's trial no longer fails only because a command was unreadable or
  already blocked by something else, with their limits, the sample and their
  say on unclear commands applying;
- a part built to behave differently may do so only in ways on a tested list;
- fixing a check restarts its failed trial, the merge being the approval and
  old results staying visible;
- parts go live one by one, once their listed fixes are installed, the main
  engine staying locked until its known problems are settled;
- more pull requests wait for their merge: those that change the trial system,
  a part's rules or fix list, or the rulings on unclear commands;
- a review counts as written down late only if its first pass took under 5
  seconds, a number that comes from few cases;
- signing and merging turn nothing on, and the merge lifts the freeze for this
  change only.

Answer: "Sign off (Recommended)", the option reading: "All your answers are in
and it was reviewed twice. Downside: the last small fixes were not read again,
and nothing is built yet to prove the rules work." The sign-off covers the
text as it stood then and accepts the dispositions proposed above. Recording
it changed no requirement, decision, task or test text. `Last reviewed:`
moved to 2026-12-22 on all four spec files, each touched by this amendment.

Validator: no error; its warnings are that REQ-G1.9 changed with no change to
its test entry (a citation alone) and, until this record, the park it ends.
Lint: `markdownlint-cli2` over the five files, no issue. The circle check was
run again on the signed tasks, with the same result. Not checked: as listed
above; the convergence loop was not run on it (a spec-only change).

Class: meaning
Lens-pass: the two rounds of read-only lens agents recorded above in this entry
(delta-scoped, every finding dispositioned; the second round's edits not read
again)
Anchor: `bb737678d63800ed639fe0afcdf1024b76f56673` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`

### Amendment 9 (drafted, walked and signed off 2026-12-24)

Its launch scope and branch carry the number 10 because a branch numbered 9
was already used to record Amendment 8's sign-off.

Opened by mission control on the operator's answer of 2026-12-24, "Draft the
plan change (Recommended)", to the question quoted in `requirements.md`
(Sources, Amendment 9's evidence). The option read: "You get a short change to
the core rewrite plan to sign. Most of the code already exists, unreviewed.
One gap is still to solve: the same work launched under another name." (That
code is on an unmerged branch.) The answer asks for the draft. It approves none
of its choices.

**Scope of the draft.** As the Changelog entry of 2026-12-24 lists it. Test
entries follow each new requirement.

**The drafter's picks**, put to the operator in the walk below:

1. With no goals list configured, nothing about goals is asked.
2. Nothing starts a signed task outside `/orchestrate`, not an urgent fix or
   the operator's own ask. A launch onto a pull request already open passes,
   and the ready flip judges that pull request.
3. Relabelled work is judged at the ready flip by the task it claims, not by
   the files it changes, and nothing more is asked at the launch.
4. Such a pull request becomes ready on the operator's approval, not on a
   recorded reason.
5. Launches outside the plans are listed on request, not on the panel.
6. Asked as a question of its own (the seventh): a mission control, a tower and
   any other session that changes no repository are not asked for a goal or a
   reason.

Three choices were the drafter's and were not asked in the walk: a claim that
cannot be read holds the ready flip, a pull request that changes only specs is
not held, and the list looks back seven days. They go to the operator with the
sign-off.

Mission control's brief asked to exempt urgent fixes from naming a goal. The
draft has no such exemption, since naming the fault is a reason and satisfies
the rule.

**The walk** (2026-12-24, 08:55 to 09:13; each answer the operator's own
words from the hub's picklist, relayed through mission control).

1. *What is asked where there is no goals list.* Answer: "Nothing
   (Recommended)". The draft stands (REQ-G1.16).
2. *Whether anything may start a signed task without `/orchestrate`.* Answer:
   "No, nothing (Recommended)". They asked whether that covers ad hoc work,
   were told it covers only tasks from signed plans, and confirmed: "Yes, it
   stands (Recommended)". Edit: REQ-G1.17 and D-52 now say so plainly.
3. *How signed work under another name is caught at the ready flip.* They asked
   first: "Anything we can do about the recommendation's downside?" Answer, a
   new option: "Hold by name, list the suspects (Recommended)", reading: "Held
   if it names a signed task that /orchestrate did not start. One that only
   touches a signed task's files isn't held, but goes on the list of work
   outside your plans. Downside: you may see it after it merged. A small change
   to the draft before you sign." Edit: the list of suspects (REQ-G1.18, D-52,
   Task 15.3, the test entry). Task 15.3's estimate rose from 1 day to 1.5.
4. *What releases a held pull request.* Answer: "Your approval of that version
   (Recommended)". They were shown it twice and chose the same both times. The
   draft stands (REQ-G1.18).
5. *How work outside the plans is shown.* They wrote first: "I do want a known
   but I don't want much noise. What about the mod whenever we revamp it?"
   Answer: "Yes, list now, mod later (Recommended)", reading: "Nothing in this
   draft changes. I record the quiet line as a request for the mod redesign,
   where you see it drawn before it's built. It would need a small exception to
   your rule that the panel shows no counts." The draft stands; the quiet line
   is not part of this amendment.
6. *The class of this change.* Answer: "Meaning (Recommended)".
7. *Whether sessions that change no repository are asked for a goal or reason.*
   Answer: "No, leave them out (Recommended)". The draft stands (REQ-G1.16).

**No circle.** The new edges are Task 15.2 to Task 15, Task 15.3 to Tasks 13
and 15.2, and Task 15.1 to Tasks 15.3 and 12.1. Only Task 15.1 waits on Task
15.3, and none of Tasks 12.1, 13 and 15 reaches a new task or Task 15.1. A
script over the `Dependencies:` lines finds no circle.

**Deliberate non-edge.** Task 15.3 names none to Task 13.1, which brings the
approval records live: Task 15.1, where the rules go live, reaches it through
Task 10.1.

**Freeze.** The bundle is frozen until every task has merged (D-45). The
sign-off below lifts the freeze for this amendment only, once it merges.

**Landing beside amendment 6.** Its reserved IDs, read from its branch and its
work tree on 2026-12-24: REQ-A1.12, REQ-C1.12, REQ-C1.13, REQ-E1.20, REQ-F1.8
to REQ-F1.10, REQ-G1.12 to REQ-G1.15, REQ-H1.10, D-46, D-47 and Tasks 1.7, 1.8
and 6.1. This draft's IDs sit past them. Its REQ-G1.12 also supersedes
REQ-G1.11, and both edit that requirement's test entry and Task 15's
citations.

- *If this amendment lands first*, amendment 6's REQ-G1.12 is changed to
  supersede REQ-G1.16 and keep its purpose input, before its own walk. This
  amendment's citations of REQ-G1.16 then move to REQ-G1.12.
- *If amendment 6 lands first*, REQ-G1.16 is changed to supersede REQ-G1.12,
  before this one's sign-off, and amendment 6's citations of REQ-G1.12 move to
  REQ-G1.16.

Whichever lands second takes the other's text on merge and joins the two test
entries. Tasks and Changelog lines go back into number and date order; a
superseding requirement stays beside the one it replaces, and the amendment
signed last stays last in this log. Its text must also settle what the two
drafts leave open between them:

- amendment 6 gives slots by goal and defines a goal as a set of units in
  configuration, where this draft has the operator's list: one definition is
  needed, the list;
- a launch that states a reason, or an `/orchestrate` worker whose spec is
  under no goal, has no share there, and unless it is safety work or a red
  default branch would never be the one owed a slot;
- its rule that the operator-asked pass takes a separate flag for the
  host-wide bound stands, in the joined test entry too;
- its REQ-C1.12 calls some merged tasks partly done; here they count as
  finished;
- the operator's pause of one guard (its REQ-H1.10) would reach REQ-G1.17,
  which names no exception.

**Lens review** (2026-12-24, delta-scoped, four read-only agents in the
foreground over the uncommitted text). The counts are what the agents
reported; several findings came from more than one. The dispositions are
proposed for the operator's sign-off.

| Lens | Findings | Notes |
| --- | --- | --- |
| Correctness against the code | 7 | finished tasks refused; the dispatch record lost on a rebuild; fix rounds refused |
| Cross-file consistency and landing | 9 | goal shares against stated reasons; the panel's signed rules; stale references by landing order |
| Testability and buildability | 10, with missing tests and unclear words | the task too large; a missing dependency; the wrong kind of trial; launch paths not named |
| Ways past the rules, and what to cut | 10, with wording cuts | the launch-time question skipped by giving a reason; the urgent-fix machinery; gaps not admitted |

*Applied:* every finding, except these. Cut on their account: a question at the
launch on how the work differs from the goal's startable tasks, the special
causes for urgent fixes with the core's own reading of the default branch, and
the panel line. The one task became two.

- *Settled another way.* Making Task 12.1 wait, so that merging the new
  condition would not turn readiness off: the condition sits in a package of
  its own instead, so merging it ends no window of readiness's.
- *Outside this draft.* Amendment 6's rule for judging a release pull request
  leaves this condition out; a release pull request claims no task.

**Second round** (2026-12-24, two read-only agents over the rewritten text:
correctness and testability, 7 findings; ways past the rules, 9 and wording).
Applied, every one: a reviewer of a live task no longer refused (the served
record is not read); the tasks in flight at the switch-on, and the order of the
two switches; the dependency check the dispatch step does not make itself; an
inherited purpose not checked again; signed and unfinished read from the
default branch; limits D-52 had left out or understated.

**Third reading** (2026-12-24, one fresh read-only agent, over the edits the
second round led to and what they touch: 8 findings and 3 smaller points).
Applied: the ready-flip rule judging nothing until the launch rule is on, in
place of an order nothing enforced; a queued launch keeping its purpose; the
dispatch record's two writers stated, and the unchecked recording at each
switch-on admitted in D-52; each launch script tested, a launch with no profile
asked; tests for a branch that marks its own spec Draft or task finished; an
inherited goal starting while the setting cannot be read; the refusal's words
when the list cannot be read; the one-worker check tested. A reason's words now
stay on their host, which is what REQ-G1.16 cites REQ-E1.19 for. Left to the
walk: whether sessions that change no repository are asked (pick 6).

**Check of those edits** (2026-12-24, the same agent, on its own points). It
found four gaps, since fixed:

- where the host that sends a launch keeps a reason's words was not stated: it
  now writes them before it sends, or refuses;
- REQ-G1.17 pointed at who REQ-G1.16 asks, so with no goals list it could be
  read as covering nothing: it now states its own condition;
- a queued goal was checked neither when queued nor when replayed: it is now
  checked when queued;
- the flight script writes its own scope and opening line, so REQ-G1.17 could
  not refuse a flight: the opening line of the caller's ask is now read.

Task 15.2's estimate rose from 3 days to 4 for the work these readings added.

**Last check** (2026-12-24, the same agent): those four fixes, this review
record with what had changed in it since the check before, and what the edits
touch. Its verdict is in the drafting session's report to mission control.
Whatever it left open is not fixed here, and goes to the operator with the
sign-off.

**Reading of the walk's edits** (2026-12-24, one fresh read-only agent, one
round, over the text after answer 3: 8 findings and wording). Applied, every
one: a merged suspect judged by the plans just before its merge, which also
keeps off the list the pull request that finishes a task `/orchestrate`
dispatched, and one the operator approved; whose pull requests are listed, and
the forge read that needs; the list not waiting on the launch rule's switch; a
late claim admitted as neither held nor listed; REQ-G1.17's new sentence no
longer asking for a goal where REQ-G1.16 asks nothing; a script's path taken
out of Task 15.3's deliverables; two tests added. The list's length was then
measured by the rule as it stands. That agent has not read the edits made for
its findings.

**Reading of what was left unread** (2026-12-24, another fresh read-only agent,
one round, over those edits and the record of answers 4 to 7: 7 findings and
wording). It found the record of the answers faithful and no hold the operator
had refused. Applied: each task matched only in its own repository; the list
waiting on no switch; the drafter's own choices named above; two more limits
admitted in D-52; tests added. Answered in this record and not by a rule: a
later pull request that claims an already finished task can be listed,
`/orchestrate`'s own included. The closing pass below read these last edits.

*Altitude check:* not triggered; the delta adds an input to a check the bundle
already decided (D-44), and a condition to readiness (D-11), with a list beside
it. *Ship-gate check:* no fix sits outside a task. *Enforcement check:*
`scripts/enforcement-lens.sh` flags none of the new requirements.

**Checked:** the validator, `markdownlint-cli2` over the five files and the
circle check, after the last edit. The validator's one error then was the
anchor mismatch every unsigned draft has off its amendment branch. Not checked:
no code was built or run against this text, and the test suite was not run.

**The closing lens pass** (2026-12-24, after the operator's first answer below
and before anything was recorded: delta-scoped, one fresh read-only agent
walking every lens, since the change had already had the rounds above).

| Lens | Findings | Notes |
| --- | --- | --- |
| Contract correctness and consistency | 1 | REQ-G1.17 and its test against REQ-E1.19 |
| Ambiguity | 0 | |
| Citations and coverage | 1 | three cases D-52 did not admit |
| Agreement between the five files | 1 | the plan reader Task 15.3 names reports no task's repository |
| Stale references | 1 | two lines of this record, corrected |
| Test paths that cannot run or cannot fail | 0 | |
| Dependency circles | 0 | |
| Weakening of an existing guard | 0 | |
| Undecided questions the change touches | 0 | |
| Content unfit for a public repository | 0 | |

*Applied:* every finding, once the operator had signed the corrections. REQ-G1.17
had said that REQ-G1.16 alone says what a launch is asked, where REQ-E1.19 also
has it name the record it serves; the sentence and its test case now name both.
Task 15.3 says how a task's repository is found, and D-52 admits the three
cases. No fresh agent has read these corrections; their writer, mission control
and the hub have.

**Classification.** Meaning-class, the operator's answer 6.

**Sign-off** (2026-12-24, both answers the operator's own words from the hub's
picklist, relayed through the hub and mission control).

1. At about 12:40, choosing between this draft and one with a shorter list of
   suspects: "I sign A (Recommended)", A being this draft. They were told that
   the list shows every suspect, about 19 a week; that the work is about 5.5
   days; that a pull request whose claim cannot be read is held, one that
   changes only specs is not, and the list looks back seven days; and that the
   last wording edits had been read only by mission control. The closing pass
   then found the contradiction, so nothing was recorded on this answer.
2. Asked: "Core plan: the last check found that one sentence in version A
   contradicts a rule you signed earlier (every launch must also name the
   request or task it serves). Your seven answers and the 5.5 days stay the
   same. Do you sign version A with that corrected?" Answer: "Yes, sign it with
   the corrections (Recommended)", the option reading: "Fixes that sentence and
   its test, makes one task clearer, and lists three more gaps the new rules
   won't catch. Only its writer, planwright and the hub have read the
   corrections."

The sign-off covers the text as it stood then and accepts the dispositions
proposed above. Recording it changed no requirement, decision, task or test
text. `Last reviewed:` moved to 2026-12-24 on all four spec files, each touched
by this amendment. Signing and merging turn nothing on.

Not checked: as listed above; the convergence loop was not run on it (a
spec-only change).

Class: meaning
Lens-pass: the rounds and readings of read-only lens agents recorded above in
this entry, the closing pass last (delta-scoped, every finding dispositioned;
the corrections it led to not read again by a fresh agent)
Anchor: `9e64b81970563ebef0d41efbdc8df20d3d2b323a` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`

### Amendment 10 (drafted 2026-12-24, signed off 2026-12-25)

The branch numbered
10 already recorded Amendment 9, so this one's branch takes the next free number.

**Why.** The change takes the live switch the signed text gives two checks of Task
15 away again, so that they apply once merged. It narrows guard-coverage's
test-time rule on pull requests, where two signed rules disagree. It says what
the last review pass is, which the step machine's trial depends on, and lists
what holds before the switches of Tasks 11.1 and 15.1 go on.

**Scope of the draft.** As the Changelog entry for Amendment 10 in
`requirements.md` lists it.

**The operator's own answer** (hub picklist, 2026-12-24). Asked whether the two
checks should apply as soon as Task 15 merges, with no live switch and a revert
as the way back, they answered "Yes, when it merges (Recommended)". The signed
text gives every mechanism of that task a live switch, off when merged. The
answer settled how the two checks start (REQ-H1.16, D-53). It approved none of
this text and none of the decisions below; the sign-off at the end does.

**Freeze.** The bundle is frozen until every task has merged, except for a safety
fix, and the freeze is the operator's to keep or lift (D-45). Asked whether the
plan may take this one change now, they answered "Yes, this one" (hub picklist,
2026-12-25). The sign-off below lifts the freeze for this amendment only.

**Mission control's technical decisions.** These twelve are mission control's,
taken on 2026-12-25 on the drafter's recommendations, and not the operator's.
The operator could overrule each one at the sign-off, and overruled none.

1. *Which checks start at merge.* Decided that the exception names the two checks
   and no others, because the operator was asked about these two, and an open
   rule would let a later check be called CI-only to skip its trial (REQ-H1.16).
2. *What stands in for a trial.* Decided that a test for each change the two
   checks must let through is enough, with no slice report, because they decide
   nothing a session does and are no slices (REQ-H1.16).
3. *What the defaults check covers.* Decided that it covers the cost measures D-17
   lists and not every shipped default, because D-17 asks for a measurement for
   those alone (REQ-H1.16; REQ-G1.6's test entry follows).
4. *Where the changed-files rule holds.* Decided that it holds on pull requests
   only and guard-coverage's rule everywhere else, because REQ-G1.4 speaks of pull
   requests alone and no slow file is then excused for good (REQ-G1.19). It
   narrows guard-coverage's rule on pull requests.
5. *A commit after the last review pass, inside the same step.* Decided that it
   asks for one more pass at least, because no pass has read it (REQ-C1.14).
6. *A commit between steps, or after the last one.* Decided that it stays outside
   the rule on the last review pass, because it belongs to no review's step. The
   price is that a point can complete with it unread by its reviews (REQ-C1.14).
7. *Which steps are reviews.* Decided that a review step is a skill or prompt step
   that ran to its end, because a step that was skipped, stopped or failed, or a
   command, has not finished a review. A later step that moved the head still asks
   for one more review, and so does a failed review that moved it where none
   finished. The price is that a skill or prompt step that reviews nothing counts
   as one, and that a point can complete with no finished review (REQ-C1.14).
8. *A completion the trial never compared.* Decided that it clears no refusal
   before it, because the run's next compared completion, if there is one, can
   still count that refusal (REQ-H1.17).
9. *When a refusal is excused.* Decided that the review's loop record or a step's
   two heads, whichever REQ-H1.17 names for the case, must show the change and a
   step's outcome alone never does, because the outcome does not say which pass
   made it (REQ-H1.17).
10. *What holds the two switches.* Decided that a list in each go-live task's
    parked entry is enough, as for Tasks 5.2 and 7.1, because a hold in the code
    would also bar the operator's own early go-live, and taking it out again would
    restart the trial.
11. *What the two lists hold.* Decided that they are complete as written, because
    no other fix is recorded for these slices; one found later is added there
    before the switch is judged.
12. *The class.* Decided to propose it as a change of meaning, because it adds
    requirements and changes which pull requests fail. The operator set it at the
    sign-off.

**Smaller choices in the text.** These are the drafting sessions' and were not
among the twelve. The operator could overrule them in the same way, and
overruled none.

- A review that keeps no loop record is judged by its recorded outcome, because
  nothing recorded says what its last pass did (REQ-C1.14).
- The shipped `polish` and `self-review` skills each keep a loop record, because
  the trial reads the change from it. A review that makes one pass by design is
  no input of the review loop's own trial, because that rule never decides where
  it stops (REQ-H1.17).
- A pull request whose diff cannot be read has every file count as touched, and a
  loop record that cannot be read, and may be the deciding review's, refuses the
  completion, because neither may
  pass on what nobody could read (REQ-G1.19, REQ-C1.14). In the step machine's
  trial such a completion is tallied and not compared, save where the machine also
  refuses for a reason no entry lists (REQ-H1.17).
- A retry that cannot be run, or that fails, is named and fails nothing, because REQ-G1.4 never
  fails a pull request for a file it did not touch (REQ-G1.19).
- The defaults check's list says so where a cost measure has no setting yet, so
  that no measure is left out unseen; a setting added later joins the list in the
  change that adds it (D-53).

**Decided by the closing review's repairs.** These too are the drafting sessions'
and were open to being overruled at the sign-off; none was.

- A review skipped on a resume counts as the record it stands on, and can take a
  further pass in the resumed run, because the skip itself reviewed nothing
  (REQ-C1.14).
- A list a halting step ended ends halted, whatever its reviews did (REQ-C1.14).
- A slow file's retry that fails is reported like one that cannot be run
  (REQ-G1.19).
- A measurement is cited by a line in the defaults file naming a committed file,
  the line or the file new or changed in the same change; the defaults check fails
  where it cannot read what changed, and does not judge the figures (REQ-H1.16,
  D-53).
- A review recorded as applied with no loop record does not spoil the trial where
  a later step moved the head, because that step's heads show the change
  (REQ-H1.17).
- A loop started as one pass refuses a second, and a `self-review` that is a pass
  of `polish` keeps no loop record of its own, so that the trial reads the loop of
  the review that ran as the step (REQ-H1.17).

**Known limit.** On a pull request, a slow test file the change did not touch is
only reported, so the default branch can fail on it after the merge (D-54).

**Wording.** REQ-H1.16 is an exception beside REQ-H1.12, with a note on it: a
`Superseded-by` line there would have the tools read the whole requirement as
replaced. REQ-C1.14 and REQ-H1.17 say how REQ-C1.4 and REQ-H1.14 are read and
supersede neither; REQ-H1.17 leaves uncounted a completion whose loop record
cannot be read. "Run only in CI" is written as "decides only its own result
in the gate, and no hook, core verb or launch calls it by itself": the same gate
can be run by hand (`mise run check`), and guard-coverage REQ-H1.2 wants every
check in it, so the bare words would forbid what another signed plan requires.

**No circle.** The new edges are Task 11.3 to Tasks 11.2 and 14, and Task 11.1 to
Task 11.3. Neither Task 11.2 nor Task 14 waits on Task 11.1.

**Landing beside amendment 6.** The draft on its branch carries Task 15's block
as it stood before Amendment 9. Whichever lands second keeps the switch sentence
of this one. D-53 to D-55, REQ-C1.14, REQ-G1.19, REQ-H1.16, REQ-H1.17 and Task
11.3 are past the IDs Amendment 9's entry lists as reserved.

**Beside guard-coverage.** Its REQ-E1.1 and D-8, narrowed on pull requests by
REQ-G1.19, take a pointer to it in an amendment of that bundle. This one changes
none of its text.

**Readings** (read-only agents). Two rounds over the draft while it was written.
Then, on 2026-12-25, one fresh agent over the whole change against the signed
plan, the code and guard-coverage (13 findings), and another over the parts
repaired for it (6 findings). Applied, save these: a retry that cannot be run
fails nothing, since failing the run would break REQ-G1.4; the guard-coverage
amendment is no condition of Task 15; and what REQ-H1.17 says of a run with no
later compared completion stands there alone.

**The closing lens pass** (2026-12-25, delta-scoped, the spec lens set, two
rounds of read-only agents in the foreground). The first round had four agents
over the whole change, told to read the last repairs first. The counts are what
the agents reported; several findings came from more than one.

| Lens (spec set) | Findings | Notes |
| --- | --- | --- |
| Contract correctness and internal consistency | 8 | an unreadable loop record where no review decides; two further passes in a live loop; limits not admitted |
| Ambiguity, dead verification paths, testability | 14 | a refusal with two grounds; where a citation sits; a retry that fails; cases with no test |
| Citation and coverage integrity, cross-file consistency, documentation drift | 10 | seven in these files, three on the page the operator read; every citation resolves |
| Decision-domain gaps and ways past the rules | 13 | a review skipped on a resume; a point with no finished review; costs understated |
| Rendered-content safety | n/a | nothing renders this text into markup that runs |

The second round had two agents over the edits the first led to: 3 and 5
findings, one of them the same. It found that an old citation would have served
for good, and that a review skipped on a resume had no further pass open to it.

*Applied:* every finding, except these.

- *Settled by the text as it stands.* Which record of a step that ran twice
  decides: the last one recorded as passed or applied (REQ-C1.14).
- *Declined.* Excusing a one-pass review on its step's two heads, with no loop
  record: the trial would then need to know which reviews make one pass. A rule
  for completions compared before the trial kept a record of them: counting them
  again can only make the trial stricter.
- *Admitted and not closed.* The defaults check judges the settings on its list,
  so one never put there is for the review (D-53).
- *Outside this change.* Points on other parts of the plan went to mission
  control.

**A second reader** (2026-12-25, one fresh read-only agent) then read the whole
change, the second round's repairs included, beside the signed rules it relies
on, and the item to be put to the operator. It found no contradiction in the five
files. Three sentences of the item said something other than the text, and were
corrected afterwards, with four more points added or reworded. No agent has read
the item since, or the sign-off record below.

*Altitude check:* not triggered; the delta reads rules the bundle already decided
(D-11, D-19, D-25, D-49) and adds no layer. *Ship-gate check:* no fix sits
outside a task or a parked entry. *Enforcement check:*
`scripts/enforcement-lens.sh` flags none of the new requirements.

**Classification.** Meaning-class, as the option the operator picked says.

**Sign-off** (2026-12-25, at about 13:02, the operator's own words from the hub's
picklist, relayed through the hub and mission control). Asked: "Do you sign the
core rewrite plan's change (amendment 10)?" Answer: "Sign it", the option reading:
"Accept all of it, filed as a change of meaning. A pull request opens with the
plan text and you merge it."

They were shown the item in full: the twelve decisions, the five smaller choices
and the six repairs above, each in plain words. Only its note on what changed in
decisions 4, 5, 7 and 8 was shortened. An earlier page had said more than the text
does in five places, and the item set each right:

- a pull request no longer fails "the per-file time limit" for a slow file it did
  not touch, "as long as we can read which files it changed"; the limits on the
  average time and on the slowest group of tests still apply to every one;
- decision 4: "If the changes cannot be read, the pull request answers for all";
- decision 5: "at least one more review";
- decision 7, with its price: "work can move on with no finished review, if every
  review was skipped or failed without changing anything", and "any such step that
  finishes counts as a review, even if it reviewed nothing", said of a skill or
  prompt step;
- decision 8: "at the next one, if there is one".

It also said that the change adds one task of about a day and a half, which the
step machine's switch waits for; that it narrows a rule in guard-coverage; that an
old measurement can be cited for a new value; and that a slow file a pull request
did not touch can still fail the main branch after the merge.

Nothing was overruled. The sign-off covers this amendment and nothing else, and
accepts the dispositions above. Recording it changed no requirement, decision,
task or test text. `Last reviewed:` moved to 2026-12-25 on all four spec files,
each touched by this amendment. Signing and merging the text turn nothing on.

Not checked: no code was built or run against this text, and the test suite was
not run; the convergence loop was not run on it (a spec-only change).

Class: meaning
Lens-pass: the closing lens pass recorded above in this entry (delta-scoped, two
rounds, every finding dispositioned), then the second reader's check
Anchor: `be09e342d05e6f73f96a726adac0e2d0c831b8f3` — computed as
`scripts/spec-anchor.sh specs/core-rewrite`
