# Readiness

Whether a pull request may be marked ready is computed once, in the core
(`core/internal/readiness`), the same way for every kind of unit: a spec
task, a flight, and a mission-control launch. Its live switch is off when
it merges. Until it goes live, the shell paths still decide and the core
only keeps its shadow record.

## The verdict

`planwright readiness verdict --repo <owner/name> --pr <n>`, run from the
unit's checkout, prints the verdict and exits 0 when ready, 4 when not, 1
when it cannot compute one (no live session row for the checkout, say, or a
forge or store that cannot be read) and 2 on a usage error:

```
verdict<TAB>ready|not-ready<TAB><kind><TAB><head>
cond<TAB><name><TAB>pass|fail<TAB><detail>
defect<TAB><name><TAB><detail>
```

The kind (`spec-task`, `flight`, `mission-control` or `other`) is read from
the branch, and all it decides is which spec's `tasks.md` a unit parks in
(the **cadence** condition). The inputs are the forge's current state of
the pull request (its head, its changed files, every commit's checks and
files) and the store's records. Nothing a session says about its own work is
an input. The conditions, in order:

- **forge**: the state was read whole. A list cut short, or a head that moved
  between the reads, is not ready.
- **open**: the pull request is open and not merged.
- **ci**: the head's latest run of each check passed (success, neutral or
  skipped), with at least one success. A re-run supersedes the runs before
  it, but a check whose latest run in another suite failed (a push's run
  beside a pull request's, of one workflow), a cancelled or stale run
  included, is failing. The statuses
  planwright posts on the head it flips are left out, and so are the checks
  `ready_base_state_checks` names, since they describe the base.
- **cadence**: the newest run, in any worktree the branch was worked in, with
  a `convergence` completion on a head in the pull request has no halted or
  failed step at `convergence` or `post-pr`. Every commit after the head of
  its last completion at either point changes no file or is a park: it
  touches only the unit's own `tasks.md`, and changes its text, only in the
  `## Awaiting input` section as `ready-flip.sh` reads one: a commit that
  changes nothing but the file's mode is no park. The unit's own is
  `<spec root>/<spec>/tasks.md`: a spec task's is its own spec's, and any other
  unit's is one spec's, the same in every such commit. The file is read
  from the forge before and after the commit; one that is not there, or cannot
  be read, is no park. A merge commit always counts as changing code.
- **operator-approval**, only when the pull request changes a path
  `operator_facing_paths` lists: an operator approval record for this pull
  request's ready flip (act `ready-flip`, target `<owner/name>#<n>`, unexpired)
  names the current head. A record naming an earlier head does not count.

A **defect** is something done against a rule that the flip cannot undo. It
is reported and never holds the flip. The one defect today is the hosted-review
run rule: a check `hosted_review_checks` names (a reviewer billed per run) runs
once on the final head and once after each fix round that changes code. A run
followed by another run, or by the final head, with no code-changing commit
between is a defect. A commit whose files could not be read may have changed
code, so no defect is claimed across it.

## Settings

Both lists are globs over a whole path or check name: `*` spans `/`, `?` is
one character, and nothing else is special. Their defaults are empty, so with
neither set no pull request is judged differently.

- `operator_facing_paths`: the paths whose change waits on the operator's
  approval record.
- `hosted_review_checks`: the checks of a hosted reviewer billed per run,
  each glob matched against both a check's bare name and its
  `<workflow>/<check>` (a commit status by its context).

The two lists are read for the session's own program. A value on the session's row,
resolved at its launch, wins. Otherwise each list joins the core and adopter
layers with the repository layer (`.claude/planwright.yml`) as the
repository's default branch commits it, read from the forge at the commit
the branch's head names, so no tag of the same name answers for it. The pull
request's base is not used, since its author picks it and could pick a
branch committing relaxed settings. The judged worktree, its machine-local
file and any overlay variable the caller's environment carries are never
read: a session could otherwise drop its own approval requirement with an
uncommitted edit. A layer, or a default branch, that cannot be read is no
verdict, never an empty list, and the forge's not-found answer for the layer
counts as no layer only once that commit's top directory reads, since a
token that cannot read the repository's contents gets the same answer. A
checkout with no live session row is not judged in the shadow, and is not
ready once the switch is live. Neither is one whose row's repository or
branch is not the pull request's, or is not named, nor a pull request whose
head is in another repository (a fork's, which can share the branch's
name): a row is judged only for its own pull request.

`spec_root`, which says where a unit's `tasks.md` is, is read from the same
layers and never from the row. Unset, it is `specs`; a malformed adopter layer
counts as setting none. An absolute or home path, one that leaves the
repository, or a repository layer that cannot be read or holds a malformed one
names no `tasks.md`, and then no commit after the review is a park.

## Callers

- `scripts/ready-flip.sh evaluate|flip` asks `planwright readiness judge`
  after its own predicates, with its `review-converged` result as `cadence`
  and its rollup's as `ci`. A missing PR-Agent run is the shell's own rule, so
  it counts as `ci=pass` here. `--flight` serves a flight (a mission-control
  launch included): the same predicates, no ledger to reconcile or park.
- `scripts/mc-readiness.sh check --worktree <dir>` asks it from that worktree
  with the walk's check and cadence results. A walk whose own cadence check
  failed sends `cadence=fail`, as `ready-flip.sh` does. A spec-only head, a
  draft whose review is still due, or a cadence the walk could not audit
  (every cadence failure a `not audited:` line) sends no `cadence` result;
  one real gap beside such a line is `cadence=fail`.

Step records that cannot be read are no result on the cadence. They still
fail `ready-flip.sh`'s own predicate, which then sends no `cadence` field, and
they refuse `mc-readiness.sh`'s check before the core is asked.

A cadence whose one failure is the commits after the reviewed head is sent as
`cadence=moved@<reviewed head>..<head>`: a failed cadence, with the range the
[intended differences](#intended-differences) are matched on. `ready-flip.sh`
sends it for a flight. `mc-readiness.sh` sends it when the audit finds one gap,
a point completed only at that reviewed head, and an audit at that head finds
none.

The caller and the core read the checks moments apart, and a check that
finishes between the two reads is no difference between them. So each caller
offers a second reading (`--reread`). When the results differ on `ci`, `judge`
records nothing and prints `again<TAB>ci` under `switch<TAB>off`. The caller
then reads once more and calls again without the offer, with its first results
when that reading fails, and this second comparison is the one recorded.
`mc-readiness.sh` reads its whole evidence again. `ready-flip.sh` reads the
checks of the head it judged, and does not call again once the pull request is
on another one. A call that offers no second reading is recorded at once. The
second reading is for the trial alone: the caller's own answer stays the one
it gave first, and once the switch is live there is none.

A core released before the offer and the range refuses a call carrying either
as a usage error (exit 2), before it reads its switch. On that exit status the
caller asks once more, without the offer and with a moved cadence as
`cadence=fail`, and judges the answer as it would a first one, a live verdict
included. No other failing exit status is asked again.

While the switch is off, `judge` records whether the core agreed with the
shell on each field it was given, prints `switch<TAB>off` and changes
nothing. The callers never bar the launcher from fetching the core, whatever
`PLANWRIGHT_CORE_NO_FETCH` they inherited: it fetches only when no verified
core is on the host, the one case the store, and a live switch in it, could
not otherwise be read, so a call on such a host first waits on that fetch,
bounded by `core_fetch_time_bound`. With the core still missing or failing
and no mark, the caller goes on as before.

Once the switch is live, `judge` prints `switch<TAB>live` and the verdict;
one it cannot compute is not ready, with a single failing `core` condition
naming why. A `judge` call is bounded by a fixed deadline once the core is
running, in shadow too, and one that passes it is a computation that could
not run. Its first live answer leaves a mark at
`<git common dir>/planwright-core/readiness-live`. From then on, a call in
that checkout that cannot tell the switch's state (the store or the switch
cannot be read, the switch is on for one program and the session's row,
which names its program, cannot be read or is missing, or the core cannot
run) is a not-ready answer rather than a silent fallback. A switch read as
off for the session's program (off everywhere, or on for one program other
than the one its readable row names) is off, mark or none, so turning it
back off is honoured. The core and both callers
read any entry at the mark's path, a dangling link included, as the mark,
and a mark directory that cannot be searched as holding it.
The core creates it exclusively and never through a link, and warns when it
cannot. The callers then add the verdict to their own: `ready-flip.sh` as
the `core-readiness` predicate, its defects reported on stderr and never in
the record, `mc-readiness.sh` as `fail<TAB>core<TAB><why>` and `defect`
lines. Neither drops a check of its own.

## The live switch

The slice is `readiness`, of kind `replaces`, compared on the fields `ci` and
`cadence`, with its window's length in `core_shadow_window_after_engine`
([the live switch](live-switch.md)). Each comparison is recorded under the version of
the computation, and once on, a changed one turns the switch off before it
decides. Its go-live task turns it on after a clean closed window.

### Intended differences

An input that differs as an entry here describes is logged and tallied under
the entry's name, and leaves the window clean:

| Entry | The input | Asked for by |
| --- | --- | --- |
| `flight-park` | a flight or a mission-control launch with one or more parks after its reviewed head and nothing else, which the shell fails for those commits alone (`cadence=moved`), over the same range of commits as the core | REQ-C1.6 |

The shell fails a flight for any commit after its reviewed head, and the core
judges every unit kind the same way. The same flight counts as a difference
when the shell has another reason to fail it (a `limited` step on its head,
say), or judged another review or head than the core, or when a commit that
changes no file is among those since. So does a spec task.

## Known differences from the shell paths

These are the shell's own rules, which stay in the shell and are not
compared:

- the PR-Agent wait and cubic's exemption from it;
- `ready-flip.sh`'s Awaiting-input park;
- `mc-readiness.sh`'s gate conditions (screenshots, required steps, body
  text, threads, sign-offs, drift).

A `limited` step record ending on the head fails the shell's cadence and not
the core's. It is compared, so it counts as a difference on `cadence`.

The hosted-review rule does not require a run to exist. It only reports the
runs it disallows.
