package reviewloop

import (
	"errors"
	"slices"
	"testing"
	"time"
)

var epoch = time.Date(2026, 12, 18, 9, 0, 0, 0, time.UTC)

var cfg = Config{Cap: 4, Budget: time.Hour}

// run walks a loop through its passes on a clock the test moves.
type run struct {
	t   *testing.T
	l   *Loop
	now time.Time
}

func start(t *testing.T, live bool) *run {
	t.Helper()
	return &run{t: t, l: &Loop{Base: "base", Live: live, Started: epoch}, now: epoch}
}

// begin asks for the next pass at head, files being the diff of the range
// Scope names.
func (r *run) begin(head string, files ...string) Decision {
	r.t.Helper()
	d, err := Begin(r.l, cfg, r.now, head, files)
	if err != nil {
		r.t.Fatalf("begin at %s: %v", head, err)
	}
	return d
}

// end closes the pass under way at head with no gate due, reporting the new
// dispositions the replaced rule counts and the files the pass changed.
func (r *run) end(head string, newFound int, changed ...string) {
	r.t.Helper()
	r.leave(Tree{Clean: true}, head, newFound, changed...)
}

// leave is end with the work tree the pass leaves.
func (r *run) leave(left Tree, head string, newFound int, changed ...string) {
	r.t.Helper()
	a, err := Next(r.l, head)
	if err != nil {
		r.t.Fatalf("end at %s: %v", head, err)
	}
	if a != Close {
		r.t.Fatalf("end at %s: action %v, want close", head, a)
	}
	if err := End(r.l, r.now, head, newFound, changed, left); err != nil {
		r.t.Fatalf("end at %s: %v", head, err)
	}
}

// REQ-G1.1: the loop stops on the first pass that applies nothing, and no
// further pass begins.
func TestTheLoopStopsOnTheFirstPassThatAppliesNothing(t *testing.T) {
	r := start(t, true)
	if d := r.begin("h0", "a.go"); d.Stop || d.Pass != 1 {
		t.Fatalf("the first pass: %+v", d)
	}
	r.end("h1", 2, "a.go")
	if d := r.begin("h1", "a.go"); d.Stop || d.Pass != 2 {
		t.Fatalf("a pass after one that applied: %+v", d)
	}
	r.end("h1", 1)
	d := r.begin("h1")
	if !d.Stop || d.Outcome != OutcomeConverged {
		t.Fatalf("after a pass that applied nothing: %+v, want stop converged", d)
	}
	if r.l.Outcome != OutcomeConverged || len(r.l.Passes) != 2 {
		t.Errorf("the loop records %q over %d passes", r.l.Outcome, len(r.l.Passes))
	}
	if _, err := Begin(r.l, cfg, r.now, "h1", nil); !errors.Is(err, ErrRefused) {
		t.Errorf("a pass after the loop ended: %v", err)
	}
}

// REQ-G1.1, REQ-H1.14: a pass that ends with uncommitted changes, or on a work
// tree the core could not read, ends no loop as converged: another pass runs,
// over the files left uncommitted, until one ends clean or the cap is reached.
func TestAPassEndingWithUncommittedChangesConvergesNoLoop(t *testing.T) {
	for name, left := range map[string]Tree{"uncommitted": {Uncommitted: []string{"b.go", "new.md"}}, "unread": {}} {
		r := start(t, true)
		r.begin("h0", "a.go", "b.go")
		r.leave(left, "h0", 0)
		d := r.begin("h0")
		if d.Stop || d.Pass != 2 || !slices.Equal(d.Files, left.Uncommitted) {
			t.Fatalf("%s: after a pass that moved no head: %+v, want a pass over %v", name, d, left.Uncommitted)
		}
		r.end("h0", 0)
		if d := r.begin("h0"); !d.Stop || d.Outcome != OutcomeConverged {
			t.Errorf("%s: after a clean pass that applied nothing: %+v", name, d)
		}

		// Commits that cancel out leave no file to review, and still no
		// converged loop over a tree that is not clean.
		q := start(t, true)
		q.begin("h0", "a.go")
		q.leave(left, "h1", 0)
		if d := q.begin("h1"); d.Stop {
			t.Errorf("%s: after commits that cancel out: %+v", name, d)
		}

		capped := start(t, true)
		for range cfg.Cap {
			capped.begin("h0", "a.go")
			capped.leave(left, "h0", 0)
		}
		if d := capped.begin("h0"); !d.Stop || d.Outcome != OutcomeCap {
			t.Errorf("%s: at the cap: %+v", name, d)
		}

		// The replaced rule counts new dispositions alone, as before.
		old := start(t, false)
		old.begin("h0", "a.go")
		old.leave(left, "h0", 0)
		if d := old.begin("h0", "a.go"); !d.Stop || d.Outcome != OutcomeConverged {
			t.Errorf("%s: under the replaced rule: %+v", name, d)
		}
	}
}

// REQ-H1.14: the comparison reads a pass that ended with uncommitted changes
// as one that applied something: the fix the next pass commits is one the new
// rule would have reached, in a file it would have reviewed.
func TestTheShadowReadsUncommittedChangesAsApplied(t *testing.T) {
	loop := func(left Tree) Loop {
		r := start(t, false)
		r.begin("h0", "a.go", "b.go")
		r.leave(left, "h0", 1)
		r.begin("h0", "a.go", "b.go")
		r.end("h1", 1, "b.go")
		r.begin("h1", "a.go", "b.go")
		r.end("h1", 0)
		r.begin("h1", "a.go", "b.go")
		return *r.l
	}
	if c, judged := Shadow(loop(Tree{Uncommitted: []string{"b.go"}}), cfg); !judged || c.Differs != "" {
		t.Errorf("a fix committed a pass later: %q, %v", c.Differs, judged)
	}
	if c, judged := Shadow(loop(Tree{Uncommitted: []string{"c.go"}}), cfg); !judged || c.Differs != FieldScope {
		t.Errorf("a fix outside the uncommitted files: %q, %v", c.Differs, judged)
	}
	if c, judged := Shadow(loop(Tree{Clean: true}), cfg); !judged || c.Differs != FieldEndHead {
		t.Errorf("a fix after a clean pass that applied nothing: %q, %v", c.Differs, judged)
	}
	// Live, the rule would have gone on over a tree it could not read, with no
	// file to review.
	unread := loop(Tree{})
	unread.StartHead = "h0"
	if c, judged := Shadow(unread, cfg); !judged || c.Differs != FieldScope {
		t.Errorf("a fix after a pass whose tree was not read: %q, %v", c.Differs, judged)
	}
	// A loop stored before trees were read had none to fail on, and takes the
	// reading that hides no difference.
	if c, judged := Shadow(loop(Tree{}), cfg); !judged || c.Differs != FieldEndHead {
		t.Errorf("the same in a loop stored before trees were read: %q, %v", c.Differs, judged)
	}
}

// REQ-G1.1: the first pass reviews the branch; a later pass only what the
// previous pass changed, its lens sets chosen from those files alone.
func TestALaterPassReviewsOnlyWhatThePreviousPassChanged(t *testing.T) {
	r := start(t, true)
	if from, to := Scope(r.l, "h0"); from != "base" || to != "h0" {
		t.Errorf("the first pass's scope %s..%s, want base..h0", from, to)
	}
	d := r.begin("h0", "a.go", "doc/guide.md")
	if !slices.Equal(d.Classes, []string{ClassCode, ClassSpec}) {
		t.Errorf("the first pass's lens sets %v", d.Classes)
	}
	r.end("h1", 1, "doc/guide.md")
	if from, to := Scope(r.l, "h1"); from != "h0" || to != "h1" {
		t.Errorf("the second pass's scope %s..%s, want h0..h1", from, to)
	}
	d = r.begin("h1", "doc/guide.md")
	if !slices.Equal(d.Files, []string{"doc/guide.md"}) || !slices.Equal(d.Classes, []string{ClassSpec}) {
		t.Errorf("the second pass reviews %v under %v, want doc/guide.md under spec", d.Files, d.Classes)
	}
}

// REQ-G1.1, REQ-G1.10: a commit made between passes belongs to the next
// pass: its files are reviewed there, its gate covers it, and the loop does
// not converge over it.
func TestACommitBetweenPassesBelongsToTheNextPass(t *testing.T) {
	r := start(t, true)
	r.l.Gate = "make check"
	r.begin("h0", "a.go")
	r.end("h0", 0)
	if from, to := Scope(r.l, "h1"); from != "h0" || to != "h1" {
		t.Errorf("the next pass's scope %s..%s, want h0..h1", from, to)
	}
	if d := r.begin("h1", "b.go"); d.Stop || d.Pass != 2 || !slices.Equal(d.Files, []string{"b.go"}) {
		t.Fatalf("a pass after a commit between passes: %+v", d)
	}
	if p := r.l.Passes[1]; p.StartHead != "h0" {
		t.Errorf("the pass starts at %s, want h0 where the last one ended", p.StartHead)
	}
	if a, err := Next(r.l, "h1"); err != nil || a != RunGates {
		t.Errorf("ending over the commit between passes: %v, %v; want the gates run", a, err)
	}

	// A commit back to a tree already reviewed changes no file, yet its head
	// was never gated, so the loop does not converge over it.
	q := start(t, true)
	q.l.Gate = "make check"
	q.begin("h0", "a.go")
	q.l.Passes[0].Gates = []GateRun{{Head: "h1"}}
	q.end("h1", 1, "a.go")
	if d := q.begin("h2"); d.Stop {
		t.Fatalf("after a revert between passes: %+v, want a pass", d)
	}
	if a, err := Next(q.l, "h2"); err != nil || a != RunGates {
		t.Errorf("ending over the revert: %v, %v; want the gates run", a, err)
	}
}

// REQ-G1.1: the lens sets are sized from the files: prose selects the spec
// set, anything else the code set, a mix both, nothing none.
func TestTheLensSetsComeFromTheFiles(t *testing.T) {
	for _, c := range []struct {
		files []string
		want  []string
	}{
		{nil, nil},
		{[]string{"core/x.go"}, []string{ClassCode}},
		{[]string{"README.md", "specs/a/design.md"}, []string{ClassSpec}},
		{[]string{"notes.md", "scripts/a.sh"}, []string{ClassCode, ClassSpec}},
		// A .txt file may be a build input, so it keeps the code set.
		{[]string{"requirements.txt", "CMakeLists.txt"}, []string{ClassCode}},
		{[]string{"config/defaults.yml"}, []string{ClassCode}},
		{[]string{"docs/GUIDE.MD"}, []string{ClassSpec}},
	} {
		if got := Classes(c.files); !slices.Equal(got, c.want) {
			t.Errorf("Classes(%v) = %v, want %v", c.files, got, c.want)
		}
	}
}

// REQ-G1.10: a pass that applied three fixes runs its gates once, after the
// third; a gate that fails is run again after its fix, before the pass ends.
func TestAPassRunsItsGatesOnceAfterItsFixes(t *testing.T) {
	r := start(t, true)
	r.l.Gate = "make check"
	r.begin("h0", "a.go")
	// Three fixes land as h1, h2 and h3; nothing asks for a gate between.
	a, err := Next(r.l, "h3")
	if err != nil || a != RunGates {
		t.Fatalf("ending after three fixes: %v, %v; want the gates run", a, err)
	}
	if err := RecordGate(r.l, GateRun{Head: "h3", Exit: 1, Began: r.now, Ended: r.now}); err != nil {
		t.Fatal(err)
	}
	if _, err := Next(r.l, "h3"); !errors.Is(err, ErrGateFailed) {
		t.Errorf("ending on the head its gate failed at: %v", err)
	}
	if err := End(r.l, r.now, "h3", 1, []string{"a.go"}, Tree{Clean: true}); !errors.Is(err, ErrGateFailed) {
		t.Errorf("closing over a failed gate: %v", err)
	}
	a, err = Next(r.l, "h4")
	if err != nil || a != RunGates {
		t.Fatalf("ending after the gate's fix: %v, %v; want the gates run again", a, err)
	}
	if err := RecordGate(r.l, GateRun{Head: "h4", Exit: 0, Began: r.now, Ended: r.now}); err != nil {
		t.Fatal(err)
	}
	if a, err = Next(r.l, "h4"); err != nil || a != Close {
		t.Fatalf("ending once the gate passed: %v, %v", a, err)
	}
	if err := End(r.l, r.now, "h4", 1, []string{"a.go"}, Tree{Clean: true}); err != nil {
		t.Fatal(err)
	}
	p := r.l.Passes[0]
	if len(p.Gates) != 2 || p.Gates[0].Head != "h3" || p.Gates[1].Head != "h4" || p.EndHead != "h4" {
		t.Errorf("the pass's gates %+v, end %s", p.Gates, p.EndHead)
	}
	// A pass that applied nothing runs no gate, and takes none.
	r.begin("h4", "a.go")
	if a, err := Next(r.l, "h4"); err != nil || a != Close {
		t.Errorf("a pass that applied nothing: %v, %v", a, err)
	}
	if err := RecordGate(r.l, GateRun{Head: "h4"}); !errors.Is(err, ErrRefused) {
		t.Errorf("a gate with nothing due: %v", err)
	}
}

// A loop with no gate configured ends a pass on its fixes alone.
func TestALoopWithNoGateEndsOnItsFixes(t *testing.T) {
	r := start(t, true)
	r.begin("h0", "a.go")
	if a, err := Next(r.l, "h3"); err != nil || a != Close {
		t.Errorf("no gate configured: %v, %v", a, err)
	}
}

// REQ-G1.2: the round cap ends the loop with its outcome recorded, and no
// further pass runs.
func TestTheRoundCapEndsTheLoop(t *testing.T) {
	r := start(t, true)
	heads := []string{"h0", "h1", "h2", "h3", "h4"}
	for i := range cfg.Cap {
		if d := r.begin(heads[i], "a.go"); d.Stop {
			t.Fatalf("pass %d stopped: %+v", i+1, d)
		}
		r.end(heads[i+1], 1, "a.go")
	}
	d := r.begin(heads[cfg.Cap], "a.go")
	if !d.Stop || d.Outcome != OutcomeCap || r.l.Outcome != OutcomeCap || len(r.l.Passes) != cfg.Cap {
		t.Fatalf("at the cap: %+v, loop %q over %d passes", d, r.l.Outcome, len(r.l.Passes))
	}
	if _, err := Begin(r.l, cfg, r.now, heads[cfg.Cap], []string{"a.go"}); !errors.Is(err, ErrRefused) {
		t.Errorf("a pass past the cap: %v", err)
	}
}

// REQ-G1.2: the wall-clock budget, counted on the core's clock from the
// loop's start, ends the loop the same way.
func TestTheBudgetEndsTheLoop(t *testing.T) {
	r := start(t, true)
	r.begin("h0", "a.go")
	r.now = epoch.Add(cfg.Budget - time.Second)
	r.end("h1", 1, "a.go")
	r.now = epoch.Add(cfg.Budget)
	d := r.begin("h1", "a.go")
	if !d.Stop || d.Outcome != OutcomeBudget || r.l.Outcome != OutcomeBudget || !r.l.Ended.Equal(r.now) {
		t.Fatalf("at the budget: %+v, loop %q ended %v", d, r.l.Outcome, r.l.Ended)
	}
}

// A pass begins only once the one before it ended, and ends only while one
// is under way.
func TestPassesDoNotOverlap(t *testing.T) {
	r := start(t, true)
	if _, err := Next(r.l, "h0"); !errors.Is(err, ErrRefused) {
		t.Errorf("an end with no pass under way: %v", err)
	}
	r.begin("h0", "a.go")
	if _, err := Begin(r.l, cfg, r.now, "h0", []string{"a.go"}); !errors.Is(err, ErrRefused) {
		t.Errorf("a pass begun over one under way: %v", err)
	}
}

// REQ-H1.5: a loop the replaced rule decides (the switch off) runs as the
// polish skill does: the whole branch every pass, a stop on a pass with no
// new disposition, its own cap of ten whatever the setting, no budget, and
// no gate run by the core.
func TestTheReplacedRuleDecidesAsTheSkillDoes(t *testing.T) {
	r := start(t, false)
	r.l.Gate = "make check"
	small := Config{Cap: 1, Budget: time.Second}
	for i := range ReplacedCap {
		head := string(rune('a' + i))
		if from, to := Scope(r.l, head); from != "base" || to != head {
			t.Fatalf("pass %d's scope %s..%s, want the branch", i+1, from, to)
		}
		at := epoch.Add(time.Duration(i) * time.Hour)
		d, err := Begin(r.l, small, at, head, []string{"a.go", "b.md"})
		if err != nil || d.Stop {
			t.Fatalf("pass %d: %+v, %v", i+1, d, err)
		}
		if a, err := Next(r.l, head+"x"); err != nil || a != Close {
			t.Fatalf("pass %d's end: %v, %v; the replaced rule runs no gate", i+1, a, err)
		}
		// A pass that declines without applying still goes on.
		if err := End(r.l, at, head, 1, nil, Tree{Clean: true}); err != nil {
			t.Fatal(err)
		}
	}
	d, err := Begin(r.l, small, epoch.Add(20*time.Hour), "j", []string{"a.go"})
	if err != nil || !d.Stop || d.Outcome != OutcomeCap {
		t.Fatalf("after ten passes: %+v, %v", d, err)
	}

	q := start(t, false)
	q.begin("h0", "a.go")
	q.end("h1", 2, "a.go")
	q.begin("h1", "a.go")
	q.end("h1", 0)
	if d := q.begin("h1", "a.go"); !d.Stop || d.Outcome != OutcomeConverged {
		t.Errorf("after a pass with no new disposition: %+v", d)
	}
}

// REQ-H1.5: a loop the replaced rule ran is judged against where the new
// rule would have ended it: on the head, and on whether every later fix lay
// in the files the previous pass changed.
func TestTheShadowJudgesWhereTheNewRuleWouldHaveStopped(t *testing.T) {
	same := start(t, false)
	same.begin("h0", "a.go")
	same.end("h1", 2, "a.go")
	same.begin("h1", "a.go")
	same.end("h2", 1, "a.go")
	same.begin("h2", "a.go")
	same.end("h2", 1) // declines only: the new rule stops here
	same.begin("h2", "a.go")
	same.end("h2", 0)
	same.begin("h2", "a.go")
	if c, judged := Shadow(*same.l, cfg); !judged || c.Differs != "" {
		t.Errorf("a loop whose extra passes applied nothing: %q, %v", c.Differs, judged)
	}

	lost := start(t, false)
	lost.begin("h0", "a.go")
	lost.end("h0", 1) // declines only
	lost.begin("h0", "a.go")
	lost.end("h1", 1, "a.go") // a fix the new rule would not have reached
	lost.begin("h1", "a.go")
	lost.end("h1", 0)
	lost.begin("h1", "a.go")
	if c, judged := Shadow(*lost.l, cfg); !judged || c.Differs != FieldEndHead {
		t.Errorf("a loop that applied after a pass applying nothing: %q, %v", c.Differs, judged)
	}

	wide := start(t, false)
	wide.begin("h0", "a.go", "b.go")
	wide.end("h1", 1, "a.go")
	wide.begin("h1", "a.go", "b.go")
	wide.end("h2", 1, "b.go") // outside what the previous pass changed
	wide.begin("h2", "a.go", "b.go")
	wide.end("h2", 0)
	wide.begin("h2", "a.go", "b.go")
	if c, judged := Shadow(*wide.l, cfg); !judged || c.Differs != FieldScope {
		t.Errorf("a later fix outside the previous pass's files: %q, %v", c.Differs, judged)
	}

	capped := start(t, false)
	for i, h := range []string{"h0", "h1", "h2", "h3", "h4"} {
		capped.begin(h, "a.go")
		capped.end([]string{"h1", "h2", "h3", "h4", "h5"}[i], 1, "a.go")
	}
	capped.begin("h5", "a.go")
	if err := Finish(capped.l, capped.now, "h5", "self-regression", nil, Tree{Clean: true}); err != nil {
		t.Fatal(err)
	}
	if c, judged := Shadow(*capped.l, cfg); !judged || c.Differs != FieldEndHead {
		t.Errorf("a loop that ran past the cap the new rule holds: %q, %v", c.Differs, judged)
	}

	late := start(t, false)
	late.begin("h0", "a.go")
	late.end("h1", 1, "a.go")
	late.now = epoch.Add(cfg.Budget)
	late.begin("h1", "a.go")
	late.end("h2", 1, "a.go") // a fix past the budget the new rule holds
	late.begin("h2", "a.go")
	late.end("h2", 0)
	late.begin("h2", "a.go")
	if c, judged := Shadow(*late.l, cfg); !judged || c.Differs != FieldEndHead {
		t.Errorf("a loop that applied past the budget: %q, %v", c.Differs, judged)
	}

	blind := start(t, false)
	blind.begin("h0", "a.go")
	blind.end("h1", 1) // moved the head yet changed no file
	blind.begin("h1", "a.go")
	blind.end("h2", 1, "a.go") // the new rule would have had nothing to review
	blind.begin("h2", "a.go")
	blind.end("h2", 0)
	blind.begin("h2", "a.go")
	if c, judged := Shadow(*blind.l, cfg); !judged || c.Differs != FieldEndHead {
		t.Errorf("a loop that applied after a pass changing no file: %q, %v", c.Differs, judged)
	}

	// A commit between passes is the next pass's under the new rule, so a
	// loop that fixed it there agrees, and one that converged over it does not
	// stop early.
	between := start(t, false)
	between.begin("h0", "a.go")
	between.end("h0", 2) // declines only
	between.begin("h1", "a.go", "obs.md")
	between.l.Passes[1].Between = []string{"obs.md"}
	between.end("h1", 0)
	between.begin("h1", "a.go", "obs.md")
	if c, judged := Shadow(*between.l, cfg); !judged || c.Differs != "" {
		t.Errorf("a loop with a commit between a no-op pass and the next: %q, %v", c.Differs, judged)
	}
	fixed := start(t, false)
	fixed.begin("h0", "a.go")
	fixed.end("h1", 1, "a.go")
	fixed.begin("h2", "a.go", "b.go")
	fixed.l.Passes[1].Between = []string{"b.go"}
	fixed.end("h3", 1, "b.go") // a fix in the commit made between passes
	fixed.begin("h3", "a.go", "b.go")
	fixed.end("h3", 0)
	fixed.begin("h3", "a.go", "b.go")
	if c, judged := Shadow(*fixed.l, cfg); !judged || c.Differs != "" {
		t.Errorf("a later fix in a commit made between passes: %q, %v", c.Differs, judged)
	}
	// The new rule starts a pass where the one before ended, so a pass
	// following a commit between passes moved the head even when it applied
	// nothing, and the pass after it still reviews that commit's files.
	after := start(t, false)
	after.begin("h0", "a.go")
	after.end("h1", 1, "a.go")
	after.begin("h2", "a.go", "b.go")
	after.l.Passes[1].Between = []string{"b.go"}
	after.end("h2", 3) // declines only
	after.begin("h2", "a.go", "b.go")
	after.end("h3", 1, "b.go") // a fix in the commit made between passes
	after.begin("h3", "a.go", "b.go")
	after.end("h3", 0)
	after.begin("h3", "a.go", "b.go")
	if c, judged := Shadow(*after.l, cfg); !judged || c.Differs != "" {
		t.Errorf("a fix a pass after the commit made between passes: %q, %v", c.Differs, judged)
	}

	open := start(t, false)
	open.begin("h0", "a.go")
	if _, judged := Shadow(*open.l, cfg); judged {
		t.Error("a loop still running was judged")
	}
	live := start(t, true)
	live.begin("h0", "a.go")
	live.end("h0", 0)
	live.begin("h0", "a.go")
	if _, judged := Shadow(*live.l, cfg); judged {
		t.Error("a loop the new rule decided was judged against itself")
	}
}

// The skill's own stop (a safety condition) ends the loop with its word, a
// pass under way included, and nothing runs after it.
func TestFinishRecordsTheSkillsOwnStop(t *testing.T) {
	r := start(t, true)
	r.begin("h0", "a.go")
	if err := Finish(r.l, r.now, "h1", "loop-detection", []string{"b.go"}, Tree{Clean: true}); err != nil {
		t.Fatal(err)
	}
	if p := r.l.Passes[0]; r.l.Outcome != "loop-detection" || p.EndHead != "h1" || p.Ended.IsZero() || !slices.Equal(p.Changed, []string{"b.go"}) {
		t.Errorf("finished: %q, pass %+v", r.l.Outcome, p)
	}
	if err := Finish(r.l, r.now, "h1", "again", nil, Tree{Clean: true}); !errors.Is(err, ErrRefused) {
		t.Errorf("a second finish: %v", err)
	}
	q := start(t, true)
	for _, w := range []string{"Not a word", "", "-x", OutcomeConverged} {
		if err := Finish(q.l, q.now, "h0", w, nil, Tree{Clean: true}); !errors.Is(err, ErrRefused) {
			t.Errorf("finishing with %q: %v", w, err)
		}
	}
}
