package recorder

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/reviewloop"
	"github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/store"
)

// The times a trial's step records claim, the end the fake clock's first now.
const (
	stepStart = "2026-01-05T11:00:13Z"
	stepEnd   = "2026-01-05T12:00:07Z"
)

// step records a step as a caller does today, at the times every trial uses.
func (f *fixture) step(run, point, id, outcome string) {
	f.t.Helper()
	f.must(StepRecord, write(run, point, id, outcome, "--start", stepStart, "--end", stepEnd)...)
}

func (f *fixture) complete(run, point string) {
	f.t.Helper()
	f.must(StepRecord, "write", "--completion", "--run", run, "--point", point)
}

// correction puts a supersede record beside a run's others, as the body
// stores one.
func (f *fixture) correction(run, point string, seq int) {
	f.t.Helper()
	body := fmt.Sprintf("type\tsupersede\nrun\t%s\nseq\t%03d\npoint\t%s\nsupersedes\t%s:%s:001\nstart\t2026-01-05T11:00:10Z\nsource\tevent-line:1\n",
		run, seq, point, run, point)
	name := filepath.Join(f.runDir(run), fmt.Sprintf("%03d-fix-%s.rec", seq, point))
	if err := os.WriteFile(name, []byte(body), 0o600); err != nil {
		f.t.Fatal(err)
	}
}

// loop stores a review loop of a work tree that ran between two times, each
// of its passes applying a change or not.
func (f *fixture) loop(worktree string, began, ended time.Time, applied ...bool) {
	f.t.Helper()
	l := reviewloop.Loop{Base: "b", Started: began, Ended: ended, Outcome: reviewloop.OutcomeConverged}
	for i, a := range applied {
		p := reviewloop.Pass{StartHead: fmt.Sprint("h", i), EndHead: fmt.Sprint("h", i), Began: began, Ended: ended}
		if a {
			p.EndHead += "+"
		}
		l.Passes = append(l.Passes, p)
	}
	body, err := json.Marshal(l)
	if err != nil {
		f.t.Fatal(err)
	}
	if _, err := f.st.NewReviewLoop(f.t.Context(), worktree, string(body)); err != nil {
		f.t.Fatal(err)
	}
}

// trial is what a window holds: how many completions it counted, and what its
// closing turn says of it.
func (f *fixture) trial() (compared int64, says string, on bool) {
	f.t.Helper()
	sw, err := f.st.ReadSwitch(f.t.Context(), steps.Slice.Name)
	if err != nil {
		f.t.Fatal(err)
	}
	if sw.Window != nil {
		for _, t := range sw.Window.Tallies {
			if t.Uncounted == "" {
				compared += t.Seen
			}
		}
	}
	f.clk.Advance(day + time.Hour)
	out, err := f.mech.Evaluate(f.t.Context(), steps.Slice.Name)
	if err != nil {
		f.t.Fatal(err)
	}
	var said []string
	for _, fl := range out.Flips {
		said = append(said, fl.Cause)
	}
	for _, w := range out.Waiting {
		said = append(said, w.Why)
	}
	return compared, strings.Join(said, "; "), len(out.Flips) == 1
}

// REQ-H1.14: each difference the machine is built to make is logged and
// tallied under its entry and leaves the window clean, and one a field away
// spoils it.
func TestTheMachinesIntendedDifferences(t *testing.T) {
	t.Parallel()
	root := repoRoot(t)
	conv := steps.Convergence
	for _, tc := range []struct {
		name  string
		run   func(f *fixture, run string)
		tally string
	}{
		{"a step with no record", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"), row("pre-ci", "vet"))
			f.step(run, "pre-ci", "lint", "passed")
			f.complete(run, "pre-ci")
		}, "intended no-record 1"},
		{"a step with no record beside one the resolve never returned", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"), row("pre-ci", "vet"))
			f.step(run, "pre-ci", "other", "passed")
			f.complete(run, "pre-ci")
		}, ""},
		{"a last pass that applied a change", func(f *fixture, run string) {
			f.rows(run, conv, row(conv, "polish"))
			f.step(run, conv, "polish", "applied")
			f.complete(run, conv)
		}, "intended last-pass-applied 1"},
		{"a last pass that applied a change, its step skipped before", func(f *fixture, run string) {
			f.rows(run, conv, row(conv, "polish"))
			f.must(StepRecord, write(run, conv, "polish", "skipped", "--start", stepStart, "--skip-code", "missing")...)
			f.step(run, conv, "polish", "applied")
			f.complete(run, conv)
		}, ""},
		{"a correction", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.step(run, "pre-ci", "lint", "passed")
			f.correction(run, "pre-ci", 2)
			f.complete(run, "pre-ci")
		}, "intended correction 1"},
		{"a correction beside another listed difference", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"), row("pre-ci", "vet"))
			f.step(run, "pre-ci", "lint", "passed")
			f.correction(run, "pre-ci", 2)
			f.complete(run, "pre-ci")
		}, "intended "},
		{"a correction beside a difference no entry lists", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.step(run, "pre-ci", "lint", "passed")
			f.correction(run, "pre-ci", 2)
			f.step(run, "pre-ci", "other", "passed")
			f.complete(run, "pre-ci")
		}, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			f := build(t, root)
			tc.run(f, f.must(StepRecord, "new-run"))
			log, err := f.st.Decisions(t.Context(), time.Time{}, f.clk.Now().Add(day))
			if err != nil {
				t.Fatal(err)
			}
			logged := 0
			for _, e := range log {
				if strings.HasPrefix(e.Uncounted, "intended ") {
					logged++
				}
			}
			_, says, on := f.trial()
			if tc.tally == "" {
				if on || logged != 0 || !strings.Contains(says, "unclean") {
					t.Errorf("the window closed clean or an entry excused it: on %v, %d logged, %q", on, logged, says)
				}
				return
			}
			if !on || logged != 1 || !strings.Contains(says, tc.tally) {
				t.Errorf("on %v, %d logged, %q; want the window clean and %q", on, logged, says, tc.tally)
			}
		})
	}
}

// REQ-H1.14: a completion is judged once, when it is written: one compared
// again at a later point of its run adds nothing, whether it differed or not,
// and the later one is judged on its own.
func TestACompletionIsJudgedOnce(t *testing.T) {
	t.Parallel()
	root := repoRoot(t)
	f := build(t, root)
	run := f.must(StepRecord, "new-run")
	f.rows(run, "pre-ci", row("pre-ci", "lint"))
	f.step(run, "pre-ci", "other", "passed")
	f.complete(run, "pre-ci")
	for _, point := range []string{"pre-pr", "post-pr"} {
		f.rows(run, point, row(point, "lint"))
		f.step(run, point, "lint", "passed")
		f.complete(run, point)
	}
	sw, err := f.st.ReadSwitch(t.Context(), steps.Slice.Name)
	if err != nil || sw.Window == nil {
		t.Fatalf("no window: %v", err)
	}
	seen := map[string]int64{}
	for _, tally := range sw.Window.Tallies {
		seen[tally.Differs] += tally.Seen
	}
	if seen[steps.Verdict] != 1 || seen[""] != 2 {
		t.Errorf("counted %v, want the one that differed once and the two after it as agreeing", seen)
	}
}

// REQ-H1.14, REQ-C1.4: a completion the body accepted is compared on what the
// loop's last pass did, whatever outcome the whole step recorded.
func TestTheTrialReadsTheLastPassFromItsLoop(t *testing.T) {
	t.Parallel()
	root := repoRoot(t)
	for _, tc := range []struct {
		outcome string
		last    bool
	}{{"applied", false}, {"passed", true}} {
		t.Run(tc.outcome, func(t *testing.T) {
			t.Parallel()
			f := build(t, root)
			run := f.must(StepRecord, "new-run")
			f.rows(run, steps.Convergence, row(steps.Convergence, "polish"))
			f.step(run, steps.Convergence, "polish", tc.outcome)
			f.loop(f.wt, epoch.Add(-30*time.Minute), epoch.Add(-time.Minute), !tc.last, tc.last)
			f.loop(f.wt+"-other", epoch.Add(-30*time.Minute), epoch.Add(-time.Minute), !tc.last)
			f.complete(run, steps.Convergence)
			compared, says, on := f.trial()
			if !on || strings.Contains(says, "last-pass-applied") != tc.last || (compared == 1) == tc.last {
				t.Errorf("on %v, %d compared, %q; want it read as applied: %v", on, compared, says, tc.last)
			}
		})
	}
}

// REQ-H1.14: the loop read is the last one that started and ended inside the
// step's recorded times, to the second a record keeps.
func TestTheLoopReadRanInsideTheStep(t *testing.T) {
	t.Parallel()
	start, err := time.Parse(stamp, stepStart)
	if err != nil {
		t.Fatal(err)
	}
	loop := func(began, ended time.Time, applied ...bool) reviewloop.Loop {
		l := reviewloop.Loop{Started: began, Ended: ended}
		for _, a := range applied {
			p := reviewloop.Pass{StartHead: "h", EndHead: "h"}
			if a {
				p.EndHead = "i"
			}
			l.Passes = append(l.Passes, p)
		}
		return l
	}
	in, out := start.Add(time.Minute), epoch.Add(-time.Minute)
	body := "start\t" + stepStart + "\nend\t" + stepEnd + "\n"
	for _, tc := range []struct {
		name           string
		body           string
		loops          []reviewloop.Loop
		applied, known bool
	}{
		{"its last pass applied nothing", body, []reviewloop.Loop{loop(in, out, true, false)}, false, true},
		{"its last pass applied a change", body, []reviewloop.Loop{loop(in, out, false, true)}, true, true},
		{"the last of two", body, []reviewloop.Loop{loop(in, in, false), loop(in, out, true)}, true, true},
		{"the last inside, a later one outside", body, []reviewloop.Loop{loop(in, out, true), loop(in, epoch.Add(time.Hour), false)}, true, true},
		{"filling the step's times to the second", body, []reviewloop.Loop{loop(start, epoch.Add(900*time.Millisecond), true)}, true, true},
		{"none", body, nil, false, false},
		{"begun a second before the step", body, []reviewloop.Loop{loop(start.Add(-time.Second), out, true)}, false, false},
		{"ended a second after it", body, []reviewloop.Loop{loop(in, epoch.Add(time.Second), true)}, false, false},
		{"not ended", body, []reviewloop.Loop{loop(in, time.Time{}, true)}, false, false},
		{"no pass", body, []reviewloop.Loop{loop(in, out)}, false, false},
		{"a record with no end", "start\t" + stepStart + "\n", []reviewloop.Loop{loop(in, out, true)}, false, false},
		{"a record whose end is no time", "start\t" + stepStart + "\nend\tnoon\n", []reviewloop.Loop{loop(in, out, true)}, false, false},
	} {
		if applied, known := passIn(tc.loops, store.StepRecord{Body: []byte(tc.body)}); applied != tc.applied || known != tc.known {
			t.Errorf("%s: applied %v, known %v; want %v, %v", tc.name, applied, known, tc.applied, tc.known)
		}
	}
}

// A loop the comparison cannot read leaves the completion unjudged, as a run
// it cannot read does.
func TestAnUnreadableLoopJudgesNothing(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	run := f.must(StepRecord, "new-run")
	f.rows(run, steps.Convergence, row(steps.Convergence, "polish"))
	f.step(run, steps.Convergence, "polish", "applied")
	if _, err := f.st.NewReviewLoop(t.Context(), f.wt, "{"); err != nil {
		t.Fatal(err)
	}
	f.complete(run, steps.Convergence)
	if sw, err := f.st.ReadSwitch(t.Context(), steps.Slice.Name); err != nil || sw.Window != nil {
		t.Errorf("a window opened on a completion that could not be judged: %+v, %v", sw.Window, err)
	}
}

// REQ-C1.4: live, the machine reads the last pass as its trial does, so what
// the trial found agreeing is not refused once the switch is on.
func TestTheLiveMachineReadsTheLoopItsTrialRead(t *testing.T) {
	t.Parallel()
	for _, last := range []bool{false, true} {
		f, run := live(t)
		f.resolve(run, steps.Convergence, command("polish"))
		f.must(StepRecord, "begin", "--run", run, "--point", steps.Convergence, "--step", "polish")
		f.clk.Advance(time.Minute)
		began := f.clk.Now()
		f.clk.Advance(time.Minute)
		f.loop(f.wt, began, f.clk.Now(), true, last)
		f.clk.Advance(time.Minute)
		f.must(StepRecord, write(run, steps.Convergence, "polish", "applied")...)
		done := []string{"write", "--completion", "--run", run, "--point", steps.Convergence}
		if last {
			f.refused([]string{"applied a change"}, StepRecord, done...)
		} else {
			f.must(StepRecord, done...)
		}
	}
}
