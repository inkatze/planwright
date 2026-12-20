---
name: polish
description: >
  Autonomous act-then-review convergence loop: iterate /self-review passes,
  draining every action disposition (Auto-applicable and Agent-resolvable
  applied, Needs-sign-off applied on the branch) until only irreducible
  Needs-human-judgment forks remain, then hand off. Local-only: never pushes,
  never creates a PR. Pass --nested when invoked from a parent skill (such as
  /execute-task) that owns the handoff.
argument-hint: "[--nested [--step-run <run>]]"
---

# /polish

The autonomous act-then-review loop (REQ-E2.1, D-12): repeat the `/self-review`
pass against the feature branch until it drains every action disposition and
only irreducible Needs-human-judgment forks remain, then hand off a
projection of the audit record and the file holding it in full. Polish is
**local-only** per the invariants below: nested `/self-review` passes reuse
the base pinned at pre-flight, and the skill owning PR creation carries its
checklist to the draft PR.

## Doctrine

Resolve the same rule docs as `/self-review`, listed in the manifest
below, via `scripts/resolve-rule-doc.sh <doc-name>` through the core root
chain. Their definitions govern wherever this skill names a concept.
Issue one plain command per Bash call, test and lint runs through
`compute-route.sh` (`doctrine/plugin-script-invocation.md`).
If a rule doc does not resolve, halt with a clear message naming the missing
doc and the chain consulted.

Doctrine manifest (per `doctrine/instruction-hygiene.md`; `run-start` docs
load before work begins, `point-of-use` at the named step):

Doctrine: point-of-use discovery-rigor (nested pass's Discovery)
Doctrine: point-of-use validation-rigor (nested pass's Validation)
Doctrine: run-start finding-categorization
Doctrine: run-start gate-wiring
Doctrine: point-of-use research-rigor (the nested /self-review pass's finding-validation)
Doctrine: point-of-use refactor-instinct (the nested /self-review pass's refactor filter)
Doctrine: run-start security-posture
Doctrine: point-of-use proportionality (nested pass's scoping)

## Invocation modes

Read the literal flag `--nested` from `$ARGUMENTS` at the start of the run:

- **Standalone** (no flag): on exit, present the handoff to the human.
- **Nested** (`--nested`): a parent skill (typically `/execute-task`, which
  runs Polish as its convergence step per REQ-E1.4) invoked the loop
  in-session and receives the handoff; the parent owns the PR body the audit
  record lands in.

The loop behaves identically in both modes. Nested
invocation is in-session skill composition (REQ-E2.2, D-13): one session, one
context, hooks fire once per actual tool call, not once per skill layer.
Record the resolved mode in every iteration summary.

**Its own step record.** Nested with `--step-run <run>` (the parent hosting
this run as a step whose row is `in-session`), the loop records itself, so nobody sets its
times by hand. First, before pre-flight, run
`scripts/step-run.sh begin --run <run> --point <point> --step <id>`, the
point and id being the preamble's `PLANWRIGHT_STEP_POINT` and
`PLANWRIGHT_STEP_ID`. Once the handoff file is written, run
`scripts/step-run.sh end --run <run> --point <point> --step <id> --outcome <outcome>`,
adding `--output` naming that file. The
outcome is the run's true one: a normal exit (converged, or handed off with
queued forks) with the head moved since begin is `applied`, unmoved `passed`;
a queued meaning-class spec fork or an unresolved hard-disqualifier pause is
`halted`; every other safety stop, the iteration cap or one the parent set
included, is `failed`. A refused `end` spends the begin once it has claimed
it (the record refused or unwritten): its message goes into the handoff, and
the step is not ended again. One refused before the claim
spends nothing: wrong arguments are corrected and run again; any other such
refusal (a claim already held, no pending begin) goes into the handoff with
its message and any path it names. A `begin` refused for wrong arguments is
corrected and run again; one refused for a pending begin closes it with
`end --outcome failed` and begins again; any other refused `begin` goes into
the handoff, the run going on with no `end`, for the parent to record the
step from that handoff. The point's completion record
stays the parent's.

## Pre-flight

1. **Resolve the doctrine docs** (above).
2. **Require a clean working tree.** `git status --porcelain` must be empty;
   the loop's commit boundaries (per the `gate-wiring` commit discipline) are
   the audit trail, and uncommitted changes make them ambiguous. Dirty tree:
   stop and ask the human to commit or stash first (dispatched or
   unattended: record the unit to `tasks.md` Awaiting input and end the
   step, the pause protocol's dispatched arm); never stash or discard
   yourself.
3. **Identify the base and the active kickoff brief** exactly as
   `/self-review` pre-flight does. Record both; with no active brief the
   Agent-resolvable bucket is unavailable for the whole run.
4. **Initialize the loop ledger**: an iteration counter at zero, plus the
   record of every finding the loop has already dispositioned (applied,
   resolved, applied pending sign-off, declined, queued); an entry applied on
   the branch also records the commit it landed in.
5. **Start the core's loop**: `scripts/review-loop.sh start --base <base>
   --gate-file <file>`, the file a `mktemp` file holding the project's full
   suite command (the Wider-suite failure row's suite). Record the printed
   `loop <id>` and `rule live` or `rule replaced`.

## Iteration loop

Each iteration:

0. **Ask the core for the pass**: `scripts/review-loop.sh begin --loop
   <id>`. `stop <outcome>` ends the loop: exit to the handoff, naming it.
   Under `rule live`, hand the pass its printed `file` and `class` lines
   with the ledger: they replace its captured diff and code or spec lens
   selection (inception and human-facing artifacts keep theirs), and
   it runs no wider suite per fix, the gate at `end` being that check.
1. **Run a `/self-review` pass, nested.** Invoke `/self-review --nested`
   in-session. The pass does its own discovery, validation, routing, and
   dispositions per the gate wiring, and returns the audit record. Its
   Discovery loads `discovery-rigor` (and `refactor-instinct` at the
   refactor filter), its Validation `validation-rigor`, `proportionality`,
   and `research-rigor`, all point-of-use. Its
   Documentation lens holds to `discovery-rigor`'s four defect classes, so
   merely improvable prose is not a finding and never holds off
   convergence. Pass the
   loop ledger in: findings already dispositioned in a previous iteration are
   not re-routed (a declined finding stays declined; a queued fork stays
   queued), with one deliberate exception: a re-discovered finding whose
   ledger disposition is any on-branch application (applied, resolved, or
   applied pending sign-off) means the fix did not hold, and it counts
   toward the Loop detection safety condition instead of being suppressed.
   The signal never re-opens the item itself: a re-discovered
   pending-sign-off item keeps its checklist entry and its PR-review
   decision, and only the did-the-fix-hold signal escapes suppression.
2. **Fold the pass into the ledger.** Add every new disposition. Count the
   iteration's **new dispositions** of any kind: findings newly applied
   (Auto-applicable), resolved with evidence (Agent-resolvable), applied
   pending sign-off, declined with rationale, or queued. "New" means not
   already in the ledger: a re-discovered, already-dispositioned finding
   never counts, however it was dispositioned. ("Action dispositions"
   elsewhere in this skill means only the three applied-on-branch kinds;
   the convergence counter deliberately counts all five.)
3. **Check the safety conditions** (below). Any trigger: stop per its row.
4. **End the pass**: `scripts/review-loop.sh end --loop <id>`, adding
   `--new <count>` (the new dispositions) under `rule replaced`. Under `rule
   live` the core runs the gates once here, never the pass per fix; on `gate
   failed`, put it right, commit, and end again, or stop on Wider-suite
   failure if it cannot be put right in the findings' scope. Then
   print the iteration summary (iteration number, mode, brief path, new
   dispositions by bucket, commits created, tooling result), increment the
   iteration counter, and loop: under either rule the next `begin` says
   when the loop has drained.

Finding fixes commit inside the pass per the `gate-wiring` commit
discipline (loop-level writes, such as observation fragment writes, take
their own chore commit at the iteration boundary). A fix editing only prose
is classed on `finding-categorization`'s *Prose findings* axis first:
expression-only when no normative statement changes meaning, meaning-class
otherwise. A behaviour-changing Needs-sign-off fix commits alone unless the
wiring doc's shared-commit exception applies; prose-only ones batch into one
commit per iteration carrying the wiring doc's manifest, so one checklist
entry carries a sub-item per fix. Attended or unattended, a
Needs-sign-off fix is committed on the branch, never asked about first. Each
iteration's commits stand as the per-iteration audit trail.

**Signed-bundle edits.** Each iteration's nested pass runs the stale-anchor
pre-flight before its first edit to each Ready or Active bundle's anchored content, per
the meta-spec's writer prose (`doctrine/spec-format.md`, *Sign-off records and
content anchors*): a mismatch, an absent or unparseable entry, and a failed
recompute block that edit alike, and the loop repairs none of them: the
blocked finding queues as an irreducible fork whose route is the anchor
repair, and the iteration drains its remaining findings normally. An
expression-only fix carries its dated Changelog entry and the marked
`Class: expression-only` self-re-anchor entry citing that entry, in the same
commit as the edit, so the ritual never spans an iteration boundary. A
meaning-class fix stays unapplied and queued for a `/spec-kickoff` delta
re-walkthrough; the ledger keeps it queued rather than re-routing it on a
later iteration.

## Safety conditions (mandatory handoff)

The doctrine's two pause triggers interrupt mid-iteration and follow the
`gate-wiring` pause protocol. Everything else below stops the loop at an
iteration boundary (the
dirty-tree check runs at pre-flight, before iteration one; its handoff
emits empty `none` tables):

| Condition | Trigger |
| --- | --- |
| Wider-suite failure | The project's full test/lint/type-check suite fails after an iteration's fixes and the failure cannot be resolved within the findings' own scope. |
| Loop detection | A finding the ledger records as applied on the branch is re-discovered in a later iteration (same location, same rule or description; the ledger exception above). |
| Self-regression | A new finding is a regression introduced by the previous iteration's own fix commit, as the ledger records it: the finding names that commit, or the defect it flags is absent at that commit's parent and present at the commit itself. A regression the run caused ranks above every other finding, so the run ends after that iteration, its handoff naming the commit, rather than iterating toward the cap. |
| Iteration cap | The core printed `stop cap` or `stop budget`. |
| Dirty tree | Pre-flight found uncommitted changes (stops before iteration one). |

On any other safety stop after step 5 (Dirty tree comes before it), first
`scripts/review-loop.sh finish --loop <id> --outcome <condition>`, the
condition's name in lowercase words joined by hyphens. Then, on any safety
stop: write the latest audit record to the handoff file below, name the
condition, and hand off its projection. A stop never resets, stashes, or
rewrites committed dispositions.

## Handoff

Each iteration appends to `<worktree>/.claude/polish-audit.md` the loop-end
handoff in `gate-wiring` order. That file is this skill's **artifact-side**
record — the named artifact the wiring's loop-end rule allows a skill that
owns no PR body — and across the run it holds:

1. The lens-coverage table from the final pass.
2. In the wiring doc's formats: the four bucket tables, the declined log, and
   the pending-sign-off checklist regenerated from the sign-off trailers
   ahead of the base.
3. The queued irreducible forks with their bespoke options: the only items
   that ask the human a question.
4. The final iteration's pass summary (the per-iteration summaries cover
   the rest).

The file is uncommitted and gitignored, a self-draining cache in
`accumulator-taxonomy`'s sense: overwritten at the start of each run,
appended to per iteration, never a source of truth. Writing it is not a
breach of the local-only invariants below — it is worktree state, beside the
handover brief, not a remote or a commit. Apply `security-posture` artifact
data-hygiene to everything written; the record reaches a committed PR body
through the parent.

The **turn** gets the projection, never the record. This skill's
instantiation of the wiring's loop-end rule: iterations run and the reason
the loop ended (converged, or the safety condition that fired), per-bucket
counts across the run, then the residue itself projected — each pending
sign-off and each queued fork as one line of decision and options — and the
path to the file; print each trailered commit's SHA and the command `git log --format='%h
%(trailers:key=Planwright-Sign-Off,key=Planwright-Sign-Off-Rejected,separator=%x20)
%s' <base>..HEAD`.
The approval act, never the ready flip, signs off
pending-sign-off items; reject one before it by its printed recipe. A safety
stop projects that same shape; the record it
points at is already written, so a stop never trades the projection for a
dump.

Standalone, put the queued forks to the human directly; `/resume` reads the
file at the next session start, the same ritual as the handover brief.
Nested, return that projection plus the file path: the parent skill reads the
file and folds the full record into the draft PR body it owns, where the
wiring's collapsed-is-not-abridged rule governs it, and surfaces the forks.

## Local-only invariants

These hold at every step, in both modes, each list rule labelled with its
`doctrine/human-gates.md` kind:

- **Contract:** **never** push, create a PR, flip, merge, or write to any
  remote; the owning skill publishes. Remote interaction is the single
  read-only base-pinning fetch at pre-flight.
- **Gate:** pushed history stays append-only. **Policy:** reshape
  never-pushed commits only per `unpushed_rewrite`, never an iteration's
  audit-trail commits.
- **Never** apply a finding in a hard-disqualifier zone without the pause
  protocol's human direction, however clear the fix looks.
- **Never** silently drop a finding: every routed finding ends in one of the
  five terminal dispositions, on the record.

## Observations

In a repository with a spec bundle under `specs/`, record anything the loop
surfaced outside the branch's scope (recurring tooling or doctrine gaps,
complexity trends) as one fragment per observation through
`scripts/obs-record.sh --slug <topic> --scope <repo> --text '<observation>'`
(resolved under the planwright root) (REQ-E2.1, REQ-H1.6). Each iteration,
before committing its fragments, review them with the spec lens set plus a
duplication check against the store, each quoted message, named test, figure
and attribution read against its source; record every disposition, and a
refused record's recurrence or withdrawal, in the audit record, correcting
or withdrawing a falsified fragment. Commit them within that iteration (its
action commit, or a chore commit), so the tree is clean at every iteration
boundary; surface a non-zero helper exit.

## Maintenance

After the loop exits (converged or stopped), compare these instructions
against the resolved doctrine docs listed above (REQ-B3.2, D-42). If a
concept this skill names has changed meaning, gained or lost a step, or moved
between docs, record a drift observation (`scripts/obs-record.sh --slug
skill-drift --scope <repo> --text 'skill-drift(polish): <what>'`, the text
keeping that prefix; without `specs/`, surface the drift to the user
instead), review the fragment as the Observations step does, commit it (its
own chore commit), and tell the user what drifted; surface a non-zero helper
exit. Do not edit this skill or the doctrine
docs to resolve the drift; the accumulator's canonical reader
(`/spec-draft`) owns folding drift into spec amendments.
