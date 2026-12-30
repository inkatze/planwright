# Orchestration state: the derived-projection model

How planwright tracks which tasks are pending, in flight, or done when several
`/orchestrate` towers run concurrently — whether each owns its own checkout (the
primary topology; see [`per-tower-checkouts.md`](per-tower-checkouts.md)) or they
share one (the sanctioned fallback). The model below is the same either way. The
short version:
orchestration progress is **not** hand-maintained state that each tower edits.
It is a **derived projection** of observable git and GitHub evidence, recomputed
idempotently from ground truth. The committed `tasks.md` sections are a
discardable, rebuildable snapshot of that projection, never the source of truth.

This is the conceptual companion to [`conventions.md`](conventions.md), which
documents the operational surface (branch names, the `tasks-pr-sync` hook, the
commit trailer). Read this for the *why* and the model; read conventions for the
*what* a skill or hook touches.

> **Format-version scope.** The model below describes a **format-version 1**
> bundle, where the committed `tasks.md` still carries the derived placement
> sections (`## Forward plan` / `## In progress` / `## Completed`) as a
> rebuildable snapshot. A **format-version 2** bundle keeps the same derivation
> engine but removes the committed snapshot entirely (see
> [`doctrine/spec-format.md`](../doctrine/spec-format.md) for the v2 shape and
> the [Format-version 2](#format-version-2-no-committed-snapshot) section
> below); the machinery version-keys off the bundle's `Format-version:` line, so
> v1 bundles keep the behavior described here unchanged. A **format-version 3**
> bundle is version 2 with per-task repositories (see
> [Format-version 3](#format-version-3-per-task-repositories)).

## The problem it solves

Before this model, `tasks.md` doubled as the canonical orchestration record
(bootstrap D-2): each tower hand-edited section placement at dispatch. With one
tower that is fine. With several towers sharing a checkout, it corrupts shared
state three ways:

- the `tasks.md` ledger mis-sorts when two towers move blocks concurrently;
- dispatch metadata lands on the wrong block or duplicates (the `>1 Status line`
  signature);
- a worker branch cut from `main` inherits sibling or foreign-spec dispatch
  commits as ancestors, polluting the worker's PR diff.

The only repair was manual: merge intermediate PRs to flush unpushed local-`main`
bookkeeping, then hand-resort the ledger.

## The model (D-1)

`/orchestrate` writes **no** dispatch or progress state to `tasks.md`. Two
mechanisms replace the hand-maintained ledger:

1. **The dispatch record is the task branch plus the per-spec advisory lock.**
   The branch is created as the first durable act of dispatch. Because `main`
   carries no dispatch commit, a worker worktree cut from it inherits nothing
   foreign, so cross-task and cross-spec contamination is impossible **by
   construction**, not merely mitigated.
2. **Section placement is a read-model snapshot**, recomputed from authoritative
   evidence by a single level-triggered reconcile, off the worker's critical
   path.

The design borrows three pieces of well-proven prior art:

- **Event-sourcing read-model projections.** The snapshot is a cache derived
  from the log of events (commits, branches, PRs); it is discardable and rebuilds
  from truth, so a deleted or scrambled snapshot is not data loss.
- **Kubernetes level-triggered reconciliation.** The reconcile recomputes *full*
  placement from current observed state, not per-event deltas. A missed event
  self-heals on the next reconcile; a re-run against unchanged truth is a no-op.
- **Git's own reachability-derived notion of "merged".** "Done" is something you
  *observe* from the graph, not a flag someone sets.

It deliberately avoids the Terraform authoritative-mutable-state-file failure
mode, which had to bolt on state locking, drift detection, and refresh to make a
mutable shared state file safe.

## Authoritative evidence and precedence

`scripts/orchestrate-state.sh` is the derivation engine: for each task in a spec
it reads observable evidence and emits a tagged record (task id, derived state,
and the evidence that decided it). It checks **git ground truth before any `gh`
query**, so when signals disagree git wins. The completion signals, in the order
the engine applies them, are:

1. **Commit / branch merge-reachability** (via `git rev-list`: a
   `--count <base>..<branch>` ahead-count plus a `--first-parent`
   mainline-membership check).
2. **The `Planwright-Task` trailer** on a reachable base commit.
3. **PR / merge state** via `gh` (only when a remote is configured): the task
   branch's PR, merged into the base. When the base names no branch (`HEAD`,
   which a repository without `main` falls back to, a commit or a tag), a PR
   merged into any branch counts. A PR from a fork is not evidence in any
   state, since anyone can open one under a task's branch name. When the branch
   has had several PRs, the newest that is open or merged into the base decides;
   without one, a merge into another branch outranks a closed PR.
4. **A `Planwright-Task` line in a merged PR's body** via `gh` (evidence
   `pr-body`): a PR merged into the base from a branch of this repository, not
   a fork, whose body has the line at column 0 outside a fenced block. This
   covers a squash whose message dropped the trailer. A failed body search
   degrades like a failed PR query. One that returns a full page (GitHub's
   search ends there) could cut older declarations off unseen, so every merged
   PR's body is read instead.

If none of those marks the task done, the in-progress signals are, in order: a
**branch carrying commits**, an **open PR** (via `gh`), a **PR merged into a
branch other than the base** (evidence `pr-merged-elsewhere`: the base does not
have the work yet), a **fresh runtime dispatch marker** (covering the
pre-first-commit window), and finally the task branch's **`origin`
remote-tracking ref carrying commits** beyond the base and its remote
counterpart (work pushed from another checkout or machine).

One kind of branch with commits is not work in flight. When everything a task
branch changes against its merge base with the base is that task's own entry
under `## Awaiting input` in its own spec's `tasks.md`, new or reworded, the task
derives `parked` (evidence `awaiting-input`). The entry is the bullet
`- **Task <id>**`; a version 1 task block moved under that heading is another
change, and so is an entry below any `###` heading there.

- It holds no place under `max_parallel_units` or `fleet_max_parallel_units`,
  and it is not picked. A `dep-hold` record of class `parked` carries the
  entry's text, cut when it is long. The status render shows it unless the
  `tasks.md` it reads already parks the task. The selector shows it unless that
  file itself keeps the task from being picked, on version 1 by a block outside
  `## Forward plan`. Neither shows it on a run that a bundle-wide failed fetch
  stops (exit 3).
- Any other change on the branch keeps the task in progress: another file,
  another task's entry, or anything else in the same `tasks.md`. Only the
  Awaiting input section's blank lines and its `(none yet)` line, above any
  `###` heading, do not count. A branch that has no single merge base, or a copy
  that cannot be read or is a symbolic ref, never reads as parked.
- Where both a local branch and its `origin` copy carry commits, both must read
  this way, as of the last fetch, and the local entry's text is shown. With an
  open PR, or when the `gh` query failed, the `origin` copy must be here: work
  may have been pushed that this checkout has not seen. Without `gh` installed
  nothing can show an open PR, so a branch that only this checkout has still
  parks. A copy with commits under another remote parks nothing. A task whose PR
  was closed, or merged into another branch, stays in progress. Completion
  evidence and a fresh dispatch marker outrank it.
- The branch is measured against the base and against the base's copy of the same
  name on a remote: its upstream, or `origin/<base>` when it has none. A base
  that is the task's own branch parks nothing, and neither does `HEAD`, the base
  where there is no `main`.
- It ends as a held branch always did: work committed to the branch makes the
  task in progress, and once the branch is gone the task derives from its
  dependencies again.

The remote-tracking arm reads only refs the dispatch fetch already mapped, and
that fetch passes no `--prune`. Unless `fetch.prune` is set, a remote task branch
deleted on `origin` keeps holding its task until the stale ref goes. Prune with
the dispatch fetch's own refspec, since a plain `git fetch --prune origin` only
prunes what `remote.origin.fetch` covers and misses the task refs when that
setting is narrowed:

```sh
git fetch --prune origin '+refs/heads/*:refs/remotes/origin/*'
```

Because git ground truth is checked first, a closed-unmerged PR whose work is
nonetheless reachable in the base derives as **Completed** (reality wins over PR
metadata). And a git-confirmed completion (a reachable merged branch or trailer)
while `gh` still reports the PR open is **flagged** as a contradiction on the
derivation's output stream rather than silently resolved, so the corruption guard
(and a human) can see it.

The derived states map to sections like this (see the hook contract in
[conventions.md](conventions.md#the-tasks-pr-sync-hook-contract-req-k12-req-b11)
for the full table):

| Derived state | Section |
| --- | --- |
| `completed` | `## Completed` |
| `in-progress` | `## In progress` |
| `ready` / `blocked` / `parked` | `## Forward plan` |

The human-owned sections (`## Awaiting input`, `## Deferred`, `## Out of scope`)
are sticky: the derivation never relocates their blocks.

## The runtime dispatch marker (D-3)

A branch with zero commits is not yet evidence of work in flight (the derivation
counts a branch *with commits*). The runtime marker covers exactly that gap: the
window between branch-create and the branch acquiring its first commit. A fresh
marker also holds a task whose branch only parks it; once the marker is stale,
that task derives `parked`.

It is a durable, timestamped marker file, one per task, under the common git
directory of the repository holding the bundle
(`<git-common-dir>/planwright/orchestrate/<spec>/markers/<id>`; a bundle in no
repository uses its work repository's), so every worktree of the repository
counts it: a tower running from one worktree sees a marker another tower
dropped from a different worktree. Another clone has its own git directory and
sees none of them. The writer also drops a copy in the checkout-local
`<spec-dir>/.orchestrate/markers/<id>`, and readers consult that location too
(and, from a linked worktree, the primary checkout's), so a marker an older
planwright version wrote at the old location still counts from the same
checkout and, when it ran in the primary checkout, from every worktree. One it
wrote in another linked worktree is seen only there, and so is one in a primary
checkout whose `.git` is not its git dir (made with `--separate-git-dir`, or a
`.git` symlinked elsewhere), which git cannot name from a linked worktree.
`scripts/orchestrate-marker-home.sh` resolves both lists, the readers' a
superset of the writer's; the `PLANWRIGHT_ORCH_STATE_DIR` environment variable
replaces them with one directory, which is trusted as given (no symlink rule
and no checkout-local fallback apply to it). Otherwise, a shared home reached
through a symlink, or a symlink at a marker path in it, is neither written nor
read (checkout-local dirs keep their old symlink tolerance). The writer skips such a shared home,
and one it cannot create or write, with a warning rather than letting it cost
the checkout-local marker. The per-spec advisory lock lives at
`<spec-dir>/.orchestrate.lock`, not under the markers directory.

Branch-first ordering is also fail-safe: a dispatch that crashes after acquiring
the lock but before creating the branch leaves **neither** branch nor marker, so
the task derives **Ready** and is cleanly re-dispatched.

The marker is timestamped so it cannot wedge a task forever. A marker older than
the configured staleness threshold whose branch still carries no commits is
treated as **stale**: the derivation reverts the task to Ready. This closes the
crash-after-marker-before-first-commit wedge, and it is safe precisely because
dispatch writes no authoritative state, so re-dispatching costs nothing. The
threshold is the [`stale_marker_threshold`](options-reference.md) option.

## The commit trailer (D-2)

Commits carry a `Planwright-Task: <spec>/<id>` footer trailer, the same
mechanism as `Signed-off-by:`. It is the durable completion anchor for the cases
branch-reachability cannot prove done: it survives branch deletion, and it lets
solo work committed straight to `main` (with no task branch at all) still derive
as Completed. `/execute-task` stamps it automatically; for manual or solo
commits, add it yourself. The full convention, including the manual-commit forms,
is in [conventions.md](conventions.md#commit-trailer-d-2-req-c14).

## The single writer (D-1, REQ-B1.1)

`scripts/tasks-pr-sync.sh` (the reconcile) is the **sole writer** of `tasks.md`
section placement. No other skill, hook, or tower hand-edits which section a
derivable task block occupies. This is distinct from task-*definition* authoring
(creating and editing task blocks and the Forward plan), which remains the
authoring skills' role (`/spec-draft`, `/spec-kickoff`). `/execute-task` writes
the per-block `- **Last activity:**` annotation (excluded from the spec content
anchor, riding along with the block); it writes **no** `Status` line, and
`/orchestrate` writes no `tasks.md` state at all at dispatch (D-1). Neither moves
blocks between sections; the reconcile derives placement and preserves the
annotations untouched.

The reconcile is:

- **Level-triggered and idempotent.** A second run against unchanged truth is a
  byte-identical no-op; a scrambled, flattened, or conflict-marked snapshot
  reconciles to the same canonical placement.
- **Conflict-safe.** A git-conflicted `tasks.md` is regenerated from the
  derivation, never resolved by `ours` / `theirs` / `union`.
- **Atomic.** The rewrite is a same-directory temp file renamed into place, so no
  reader sees a torn `tasks.md` under concurrent reconcile.

It runs two ways: the `tasks-pr-sync` hook fires on `gh pr create` / `gh pr
merge` for a convention-named branch; the same script's direct form,
`tasks-pr-sync.sh reconcile <spec-dir>`, is what `/orchestrate --bookkeeping`
drives for events the hook dropped on a busy lock. A single advisory lock
(`scripts/orchestrate-lock.sh`) serializes both, so a busy lock is a clean no-op
that the next `--bookkeeping` pass reconciles.

Because the snapshot is intentionally allowed to lag live truth between
reconciles, the structural-corruption guard (`scripts/check-ledger.sh`) fails
only on signatures the reconcile would *never* produce (a block in a section its
own evidence contradicts, a mis-sort, a malformed or duplicated block, more than
one `Status` line on a block). A well-formed snapshot that merely lags an
in-flight task **passes**: freshness is the reconcile's job, not the guard's.

## No remote (solo and prototyping)

Working with no remote configured is a **first-class** path, not a degraded one.
With no `origin` and no PRs (or no `gh` on PATH at all), the derivation runs
end-to-end from local git plus the trailer plus the marker: the `gh` probe is
skipped silently, nothing errors on the missing remote, and the ledger stays
correct as a solo session drives a spec forward.

A remote that *is* configured, with `gh` on PATH, but whose `gh` query fails
(auth, network, rate-limit) degrades to the **same** git-only derivation and
surfaces a `degraded` record, rather than wedging a task or corrupting state. A
missing `gh` binary is not this degraded case: like a missing remote, it takes
the silent first-class path above and emits no `degraded` record.

## The squash / rebase-merge caveat (risk R2)

Branch merge-reachability is one of the completion signals, and a squash or
rebase merge defeats it: the merged commit is a new commit, so the original task
branch is no longer an ancestor of `main`.

- **With a remote**, the merged-PR signal via `gh` covers this **when the PR's
  head ref follows the `planwright/<spec>/task-<id>` convention** — that head ref
  is how the derivation maps a merged PR back to a task. Work merged from a
  differently-named branch (for instance, running `/execute-task` on your own
  feature branch) produces no head-ref match, so completion falls back to the
  trailer, exactly like the no-remote path below.
- **From the trailer** (the no-remote path, and the fallback whenever the `gh`
  head-ref mapping does not match), completion relies on the `Planwright-Task`
  trailer surviving the squash. The derivation scans the **whole** commit
  message, not only the footer, so a trailer is recognized wherever the squash
  places it: a squash concatenates the constituent commits' messages and can
  push a footer trailer mid-body, out of the last paragraph that git's own
  `%(trailers)` parser reads. **Presence anywhere in the squashed message is
  enough; footer position is not required.** If you squash-merge, just keep the
  `Planwright-Task` line in the resulting message (GitHub's squash UI lets you
  edit it; a local squash should carry it forward), or the task will not derive
  as Completed from git alone. Mission control's printed merge command passes
  the PR body's `Planwright-Task` lines as the squash body for you. Where `gh`
  is configured, the same line in the merged PR's body also counts (signal 4
  above), so a squash that dropped it still completes the task.
- **Across a stale local base.** A merged PR's trailer reaches the remote first;
  the local base ref (`main`) does not carry it until a fetch has
  fast-forwarded that branch. So the trailer scan reads the **union of the base
  and its remote-tracking counterpart** (`origin/main`, via the branch's
  configured upstream or the conventional `origin/<base>`): a trailer merged to
  `origin/main` is recognized even if `orchestrate` runs before the local `main`
  is updated. This reads only refs git has already fetched (no network), and a
  local-only repo with no origin counterpart simply scans the base alone. It
  does not paper over an *unfetched* remote — if `origin/main` itself lags the
  true remote tip, fetch first (this derivation script never fetches; when driven
  through `/orchestrate`, the reconcile sweep runs a best-effort `git fetch
  origin` for you, so `origin/main` is refreshed before the union scan reads it).
  The merge-reachability signals stay base-local, since they reason about local
  task branches. The remote-tracking in-progress arm excludes the same union, so
  a lagging local base does not make a remote task branch look ahead while the
  union finds the remote counterpart. A full-ref override such as
  `PLANWRIGHT_BASE_REF=refs/heads/main` finds none, so the arm then measures
  against the base alone and a lagging base can hold a task on `origin/main`'s
  newer commits.

A related failure (risk R1): solo work whose branch was deleted *and* whose
trailer is missing or mistyped derives as deps-met-but-no-evidence. The
corruption guard flags that case so it does not silently under-complete.

## Format-version 2: no committed snapshot

A **format-version 2** bundle (declared by its `Format-version: 2` header) takes
the derived-projection model one step further: it removes the committed snapshot
altogether. The reasoning is that if placement is fully derivable, committing it
buys nothing but churn — a commit per section move, annotation stamps, anchor
housekeeping, and the shared-checkout index races that forced
`commit_on_state_move: false` on a two-tower deployment. Under v2:

- **The committed `tasks.md` holds only what cannot be derived:** the task
  definition blocks in a single `## Tasks` section, plus the human-authored
  payload sections (`## Awaiting input`, `## Deferred`, `## Out of scope`). There
  are no `## Forward plan` / `## In progress` / `## Completed` placement sections
  and no per-block `Status` / `Last activity` / `Dispatch` annotations, so an
  execution-state change touches no committed file (and never moves the content
  anchor).
- **Execution status is read through the render**, not a file. The derivation
  engine (`scripts/orchestrate-state.sh`) is surfaced as an on-demand
  status-render command; a human reads *that*, machine logic (selection, gate
  evaluation) reads the engine directly. Nothing is committed and nothing is
  mirrored to the remote.
- **The stored `Status:` header shrinks to human declarations** — `Draft`,
  `Ready`, `Retired`, `Superseded`. `Active` and `Done` become derived facts the
  render computes; they are no longer stored (the reopen cycle flips `Ready` back
  to `Draft`).
- **The single writer no-ops.** `scripts/tasks-pr-sync.sh` and its hook detect a
  v2 bundle and perform no placement, annotation, or completion-stamp write; the
  structural guard (`scripts/check-ledger.sh`) drops to structural checks only.
  The v1 arms above stay intact for v1 bundles.

The switch is per bundle, keyed off the `Format-version:` line, so one repo can
hold live v1 and v2 bundles at once; a missing or unparseable version fails
closed (no write). The normative definition of the v2 `tasks.md` shape, the
pointer line, and the derivation-as-read-surface rule lives in
[`doctrine/spec-format.md`](../doctrine/spec-format.md).

## Format-version 3: per-task repositories

A **format-version 3** bundle is a version 2 bundle whose task blocks may carry
one optional `Repository:` field, naming the repository whose branches, pull
requests, and commit trailers carry that task's execution state. Everything in
the version 2 section holds; what changes is where the derivation looks for each
task's evidence.

- **The alias.** The field's value is a single alias in the spec identifier
  grammar, never a path, URL, or host name. A block without the field belongs to
  the bundle's work repository (`scripts/resolve-work-repo.sh`, its holder arm
  included). A task names one repository; work that spans repositories splits
  into tasks joined by `Dependencies:` edges, which may cross repositories.
- **Where the checkout comes from.** The alias resolves to a local checkout only
  through the machine-local work-repository registry `custom-spec-location`
  defines (`scripts/resolve-work-repo.sh <spec-dir> --repository <alias>`). That
  registry is the alias's only resolution source: nothing in the bundle names a
  checkout, so the same bundle derives on any machine whose registry maps the
  alias to its own clone. The registry serves only bundles under a
  marker-bearing spec root.
- **Per-task derivation.** `scripts/orchestrate-state.sh` derives each task from
  its own repository's branches, pull requests, and trailers, and reads each
  dependency's state from the repository that dependency names, so a same-named
  task branch in another repository is not evidence. Selection, gate
  evaluation, and the render all consume this per-task derivation, and the
  render shows the alias of every task that names one. The runtime dispatch
  markers stay in their per-bundle home.
- **The unresolved state.** A task whose alias does not resolve on the machine
  running the derivation (no live registry entry, a missing checkout, a spec
  root without a marker, a value outside the grammar, a second field in the
  block) derives `repository-unresolved`, naming the alias, and never falls back
  to the work repository. It is never selected, a dependency on it is unmet, a
  gate atom on it resolves unresolved, and the bundle never derives Done while
  one remains.
- **Transient failures are per repository.** When one repository's query fails,
  the tasks it hosts and their direct dependents are withheld and the render
  names the failing repository; tasks wholly in healthy repositories keep
  selecting.

The normative definition of the field, the alias grammar, and the extraction
rule lives in [`doctrine/spec-format.md`](../doctrine/spec-format.md).

## Configuration

The thresholds this model relies on, with safe defaults, are in the
[options reference](options-reference.md):

- `stale_marker_threshold`: when a runtime marker is treated as stale. A task
  whose branch has no commits then reverts to Ready, and one whose branch only
  parks it derives `parked`.

Every option in `config/defaults.yml` has a row there;
`scripts/check-options-reference.sh` fails CI on an undocumented option.
