# The review loop

The polish skill's loop is decided by the core: `scripts/review-loop.sh`
hands each call to `planwright review-loop`, which keeps the loop in the
store (core-rewrite REQ-G1.1, REQ-G1.2, REQ-G1.10).

## The rule

- **Lens sets from the diff.** The first pass reviews the branch: the files
  that differ between the branch's merge base and its head. Each later pass
  reviews only the files the pass before it changed, those it left
  uncommitted included, and any commit made
  since that pass ended, which it starts from and so gates. A pass's lens
  sets come from its files: prose (`.md`, `.markdown`, `.mdx`, `.rst`,
  `.adoc`) takes the spec set, anything else the code set (`.txt` included,
  since build inputs use it), a mix both
  ([artifact lenses](../../doctrine/artifact-lenses.md)). The extension
  names only those two of that doc's classes; an inception bundle or
  human-facing output still takes the set the doc selects for it.
- **Stop on a pass that applies nothing.** A pass applied something when the
  head moved over it, or when it ended with uncommitted changes, an untracked
  file that is not ignored included (an edit inside a submodule is not looked
  at); a work tree git could not read then is not
  taken as clean. The next `begin` after one that did not prints `stop
  converged`, and so does one with no file left to review, in both cases
  only while that pass left a clean work tree and no commit has been made
  since it ended (a commit since
  is gated by another pass, even one restoring a tree reviewed before).
- **The cap and the budget.** `review_loop_round_cap` passes at most, and no
  pass begins once `review_loop_budget` has passed since the loop started, on
  the core's clock: `begin` prints `stop cap` or `stop budget` and records
  it, and no later call starts a pass.
- **Gates once per pass.** The loop's gate command (`start --gate-file`,
  which `start` refuses to go without under `rule live`) runs at `end`,
  once, and only when the pass moved the head. A failing gate
  prints `gate failed <exit>` and leaves the pass open; `end` is refused on
  the head it failed at, and runs the gate again once a fix moves the head.
- **The skill's own stops.** A safety condition the skill detects (loop
  detection, a self-regression) ends the loop through `finish --outcome
  <word>`; the core's own outcomes (`converged`, `cap`, `budget`) cannot be
  named there.

A loop is worked only from the work tree it started in.

## While the switch is off

The slice is `review-loop`, a `replaces` slice compared on `end-head` and
`scope`, its window `core_shadow_window_after_engine`, its go-live
core-rewrite Task 14.1. Which rule decides a loop is fixed when it starts,
and `start` prints it: `rule live` or `rule replaced`.

Under `rule replaced` the loop runs as the polish skill did before the core:
every pass reviews the branch, the loop stops after a pass the session
reports (`end --new <count>`) as finding nothing new, ten passes at most
whatever the cap setting says, no budget, and the core runs no gate. The core
still reads the work tree as each pass ends and keeps it with the pass, for
the comparison alone. Each
loop that ends is then compared with where the new rule would have ended it:

- `end-head`: the head the new rule would have stopped at, under the
  current cap and budget, differs from the head the loop ended on (a fix the
  new rule would not have reached);
- `scope`: before that stop, a pass's fixes touched a file outside those the
  pass before it changed or left uncommitted and those of commits made before
  either of the two
  since the pass ahead of them ended (a fix the narrowed lens set would not
  have looked at).

A loop with neither goes into the window as agreeing. A work tree that could
not be read as a pass ended is not clean here either: live, the new rule would
have gone on, so the comparison does. In a loop started before the core read
work trees, a pass with no reading is taken as leaving its tree clean. Each
comparison is recorded under the version of the rule that judged it.

### Intended differences

The new rule is built to differ from the skill's in two ways. A loop that
differs in one of them is logged and tallied under its entry and leaves the
window clean:

| Entry | The loop | Asked for by |
| --- | --- | --- |
| `scope` | ends on the head the new rule would have ended it on, and differs on `scope` alone | REQ-G1.1 |
| `late-record` | was recorded after its review was done, so the budget would have stopped it before its first pass | REQ-G1.2 |

Each `scope` fix is one the narrowed review would have missed, so its pass and
files are logged and `planwright live-switch report review-loop` prints them.
A loop that also ends on another head counts as a difference.

A late record is known by its first pass, which has every one of these signs:
it began past the budget, on a head other than the one the loop started on
(which `start` keeps with the loop), left that head where it was and the work
tree clean, and was over within five seconds. A loop missing any of them, one
stored with no start head included, may be a slow review and counts. A pass
begun exactly as the budget is reached is not past it.

## Where review time went, before the rule

`scripts/review-time.sh` (`mise run eval:review-time`) measures each polish
run's wall-clock time in the project's gates, commit hooks, the lens
fan-out, other tool calls and the model's own time; its header gives the run
boundaries and the buckets. A bucket is the union of its own calls' spans,
so calls of different kinds running at once count in each, and the shares
can sum past 100%. Task 14.1 records the same measurement after the
rule goes live, as the slice's report.

Measured on 2026-12-18 over this repository's transcripts since 2026-11-20:
405 polish runs, median 50.5 minutes (quartiles 22.2 and 116.0; 90th
percentile 262.0).

| Bucket | Minutes | Share |
| --- | --- | --- |
| Lens fan-out (sub-agents) | 17172.5 | 35.0% |
| Other tool calls | 16684.4 | 34.1% |
| Gates (tests, lint, checks) | 7649.3 | 15.6% |
| The model's own time | 6602.5 | 13.5% |
| Commit hooks (`git commit`) | 1906.0 | 3.9% |

Gates run inside lens sub-agents count as lens time, and a permission
prompt's wait counts toward the call it held, so the gate share is a floor.
The budget default, two hours, sits just above the measured third quartile.
