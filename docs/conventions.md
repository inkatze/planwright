# Branch-naming & worktree-placement conventions

The operational conventions every planwright skill and hook agrees on
(REQ-K1.4; D-36, D-37, D-44). The `tasks-pr-sync` hook parses these; the
dispatch layer creates worktrees by them; an operator's hand-launch,
`claude --worktree <name>`, finds the result.

## Branch naming (D-36)

Orchestrator-created task branches:

```text
planwright/<spec>/task-<id-or-ids>
```

- `<spec>` is the spec's directory name under the spec root (`specs/` by
  default; see [Spec location](spec-location.md)), matching the
  REQ-A1.8 identifier charset: `^[a-z0-9][a-z0-9-]*$`, 64 characters max,
  and never the reserved `flight` (see Flight branches below).
- `<id-or-ids>` matches the task-id grammar
  `^[0-9]+(\.[0-9]+)?(-[0-9]+(\.[0-9]+)?)?$`: a single task (`3`), a dotted
  task (`3.5`), or a cohesion bundle of two (`3-4`, `3.5-4`).

Examples: `planwright/bootstrap/task-6`, `planwright/checkout/task-3.5`,
`planwright/checkout/task-3-4`.

### Reserved spec-authoring namespace (D-44)

```text
planwright/<spec>/spec
```

carries spec authoring (`/spec-draft` creates it; `/spec-kickoff` pushes it
and opens the spec's draft PR). It is not a task branch: the `tasks-pr-sync`
hook no-ops on it by name.

An amendment kickoff changes a spec that has merged and runs on
`planwright/<spec>/amendment-<n>`, `<n>` digits only; the kickoff push script
and the policy guard accept that form and no other suffix, and neither reads
the spec's status.

### Flight branches (tower-front-door D-11)

```text
planwright/flight/<flight-id>
```

carries a visual flight: a specless unit the tower dispatches straight from
the conversation, where instrument flight is the spec pipeline. The names are
the aviation analogy: visual rules when conditions are clear enough to fly by
what you can see, instrument rules when you file a plan and trust the gauges.
`flight` is a **reserved segment**: no spec may be named
`flight` (the validator refuses the bundle, and every script that checks a
spec identifier refuses the word), so a `planwright/` branch whose second
segment is `flight` is always a flight, never a spec. The `tasks-pr-sync`
hook recognizes it as one and no-ops (there is no `tasks.md` to reconcile).

`<flight-id>` is `<slug>-<uid>`: a kebab slug in the spec-identifier charset
plus an eight-character lowercase-hex uid, 64 characters at most. Mint it with
`scripts/flight-id.sh new <slug>`. The uid is random, which is what keeps two
flights minted at the same moment apart (the mint reserves nothing: creating
the branch is the claim, and it fails when the ref exists), and the helper
never reuses an id while a branch (local or remote-tracking), a record file
`_flights/<flight-id>.md` under the spec root (`specs/_flights/` by default) in
the working tree or on the default branch, or a placed worktree still carries
it. That evidence is as fresh as the last
fetch, and a flight recorded in its PR body leaves no record file, so once its
branch and worktree are gone only the random uid keeps its id apart. Examples:
`planwright/flight/fix-typo-3f9a1c2e`, `planwright/flight/add-lint-0b7e44d1`.

### The `tasks-pr-sync` hook contract (REQ-K1.2, REQ-B1.1)

On `gh pr create` / `gh pr merge` for a convention-named branch, the hook
triggers a **level-triggered reconcile** of that spec's `tasks.md`: it is the
**sole writer of section placement** and recomputes the placement of every task
block from the derivation engine (`scripts/orchestrate-state.sh`), not just the
one task named by the PR event. Each `### Task <id>` block is relocated by its
derived state:

| Derived state | Target section |
| --- | --- |
| `completed` (merged PR, merge-reachable branch, a `Planwright-Task` trailer, or that line in a merged PR's body) | `## Completed` |
| `in-progress` (open PR or unmerged branch with commits, locally or on its `origin` remote-tracking ref, unless `parked`; or a fresh dispatch marker) | `## In progress` |
| `ready` / `blocked` (by dependency state), `parked` (a branch whose only change is its task's own `## Awaiting input` entry) | `## Forward plan` |

The human-owned sections (`## Awaiting input`, `## Deferred`, `## Out of scope`)
are **sticky**: their bodies are preserved without data loss and their blocks are
never relocated by the derivation. "Without data loss" is not byte-for-byte:
blank-line whitespace is normalized to the canonical form (leading/trailing
blanks trimmed, blank runs collapsed) so the snapshot stays idempotent; the
content lines themselves are kept intact. The reconcile writes **placement
only** — the
per-block `Status` / `Last activity` annotations ride along untouched (those are
`/execute-task`'s to write, and are excluded from the content anchor), so a
reconcile never changes the spec's content anchor (REQ-F1.9). It is
**idempotent**: a second run against unchanged truth is a byte-identical no-op,
and a scrambled, flattened, or conflict-marked snapshot reconciles to the same
canonical placement (a git-conflicted `tasks.md` is regenerated from the
derivation, never resolved by `ours`/`theirs`/`union`). The rewrite is atomic
(a same-directory temp renamed into place).

**Format-version scope.** The reconcile above is the **format-version 1**
contract. On a **format-version 2** bundle the hook is version-keyed: it detects
`Format-version: 2` and **no-ops** — it writes no placement, no annotation, and
no completion stamp, because a v2 bundle commits no derived execution state at
all (there are no placement sections to relocate a block into). Execution status
for a v2 bundle is read through the on-demand status render backed by the same
derivation engine, never a committed snapshot; see the
[derived-projection model](orchestration-state.md#format-version-2-no-committed-snapshot)
and the normative v2 shape in
[`doctrine/spec-format.md`](../doctrine/spec-format.md). A missing or unparseable
`Format-version:` fails closed (no write). v1 bundles keep the reconcile behavior
described above.

The same script also exposes a direct form, `tasks-pr-sync.sh reconcile
<spec-dir>`, that `/orchestrate --bookkeeping` and the tests drive. Worker
sessions inside worktrees reconcile the canonical `tasks.md` in the primary
checkout, under the spec's advisory lock (the one shared
`scripts/orchestrate-lock.sh` primitive); a busy lock is a clean no-op that
`/orchestrate --bookkeeping` reconciles. The parsed `<spec>` / `<id>` segments
are validated against the grammars above (a `flight` second segment is a
flight branch, a silent no-op) and the resolved path is
containment-checked under the spec root's primary view (`resolve-root.sh spec
--primary`) before any write — a branch that fails validation (wrong charset,
`..`, extra path separators, metacharacters) is a clean no-op and never
reaches a filesystem path.

## Worktree placement (D-37)

Worktrees always land at:

```text
<repo>/.claude/worktrees/<branch-suffix>
```

where `<branch-suffix>` is `<spec>-task-<id>` for a task worktree
(`tower-comms-task-6`), `flight-<flight-id>` for a flight worktree
(`flight-fix-typo-3f9a1c2e`, the branch's two segments flattened into one),
and `<spec>-spec` for a spec worktree (the bare final segment `spec` would
collide across specs), which also holds that spec's amendment branches.
A task worktree carries the spec because `.claude/worktrees/` is one flat
namespace: two specs numbering a task the same way would otherwise resolve to
one directory, and the second dispatch would fail on the first one's.
Branch names are unaffected — a task branch stays
`planwright/<spec>/task-<id>`, which is how a merged branch maps back to its
task. The placement convention is the contract; the launch mechanism is
incidental — an operator can open any worktree placed there by hand-launch,
`claude --worktree <name>`, whichever backend created it.

On the tmux and headless rungs and for a visual flight, the worktree is created
by `scripts/fleet-dispatch-worktree.sh`, the one sanctioned `git worktree add` in a work repository
(fleet-hardening D-7); on the tmux rung that script then starts the worker in
a detached tmux session of its own, never attaching or switching a client
(fleet-hardening D-10). A spec worktree in a holder repository, which the
native mechanisms cannot reach, is opened by `scripts/spec-store-worktree.sh`
([Spec location](spec-location.md)). Other worktrees, a subagent unit's
included, go through Claude Code's native mechanisms (`EnterWorktree`, the
Agent tool's worktree isolation, or the hand-launch above).
`.claude/worktrees/` is gitignored in a work repository (working copies, not
source).

## Commit trailer (D-2, REQ-C1.4)

The rule's normative home is `doctrine/spec-format.md`, under *Branch,
worktree, and task-id grammar*, where it binds `/execute-task`, the skill that
loads that doc. This section is the worked explanation, and it extends the same
convention to commits nothing enforces it on: manual and solo ones.

Every planwright-related commit carries a `Planwright-Task: <spec>/<id>`
trailer in the message footer:

```text
feat(orchestrate): unify the advisory-lock primitive

Body paragraphs as usual.

Planwright-Task: orchestration-concurrency/6
```

- `<spec>` is the spec directory name (`^[a-z0-9][a-z0-9-]*$`, ≤64, never
  `flight`); `<id>`
  is the task id (`^[0-9]+(\.[0-9]+)?$`). A commit that lands a **bundle**
  carries one trailer line per task.
- Stamp it in the message footer (never the subject line), the same position
  as `Signed-off-by:`; `/execute-task` emits it there automatically. The
  orchestration-state derivation does **not** depend on footer position when
  *reading*, though: it scans the whole commit message for `Planwright-Task:`
  lines, so a trailer that a squash or rebase merge relocates mid-body is still
  recognized (git's own `%(trailers)` parser reads only the last paragraph and
  would miss it). As a completion anchor it covers the cases branch-reachability
  can no longer prove done: it **survives branch deletion**, and it lets solo
  work committed straight to `main` — with no task branch at all — still be
  seen as done. (See the risk-R2 caveat with
  [the derived-state model](orchestration-state.md#the-squash--rebase-merge-caveat-risk-r2)
  for how this interacts with squash/rebase merges and the `gh` head-ref
  mapping.)

`/execute-task` stamps the trailer automatically. For **manual or solo
commits**, add it yourself in two commands. The shared helper checks the form
of each ref and prints one trailer line per task (in a terminal, end its empty
input with Ctrl-D):

```sh
scripts/planwright-commit-trailers.sh orchestration-concurrency/6
```

Then commit with each printed line written out in its own `--trailer`:

```sh
git commit -m "fix(lock): release the spec lock on SIGTERM" \
  --trailer "Planwright-Task: orchestration-concurrency/6"
```

The trailer is additive: it introduces no Claude or co-author attribution, so
the project's no-attribution commit rule is unaffected.

## Instruction-authoring hygiene (prompt-hygiene D-10)

The skills and doctrine docs here are runtime artifacts, so they carry an
authoring convention of their own: flow lives in skills, law lives in rule
docs referenced one level deep, each skill declares a doctrine manifest
(run-start vs point-of-use), and every file stays within a measured word
budget. The full law is [instruction-hygiene.md](../doctrine/instruction-hygiene.md);
the size guard that enforces it is
[`scripts/check-instructions.sh`](../scripts/check-instructions.sh), wired into
`mise run check` (with `--closeout` so no transitional `pending-diet` allowance
lingers past a diet). The builder recommends this dimension to adopters through
the `instruction-hygiene` [guard-catalog entry](../doctrine/guard-catalog.md#instruction-hygiene).
