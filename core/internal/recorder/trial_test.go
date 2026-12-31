package recorder

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"maps"
	"net/url"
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

// correction puts a supersede record of pre-ci beside a run's others, as the
// body stores one.
func (f *fixture) correction(run string, seq int) {
	f.t.Helper()
	f.file(run, "fix-pre-ci", "supersede", "pre-ci", seq)
}

// file puts a record of a type and a point in a run under a name of its own.
func (f *fixture) file(run, name, kind, point string, seq int) {
	f.t.Helper()
	body := fmt.Sprintf("type\t%s\nrun\t%s\nseq\t%03d\npoint\t%s\nsupersedes\t%s:%s:001\nstart\t2026-01-05T11:00:10Z\nend\t%s\nfrom-start\t%s\nfrom-end\t%s\nsource\tevent-line:1\n",
		kind, run, seq, point, run, point, stepEnd, stepStart, stepEnd)
	path := filepath.Join(f.runDir(run), fmt.Sprintf("%03d-%s.rec", seq, name))
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		f.t.Fatal(err)
	}
}

// withoutLoops takes the review loops' table away, so that the store answers
// everything but a query for them.
func (f *fixture) withoutLoops() {
	f.t.Helper()
	u := url.URL{Scheme: "file", Path: filepath.Join(filepath.Dir(f.wt), "core", "core.db"), RawQuery: "_pragma=busy_timeout(1000)"}
	db, err := sql.Open("sqlite", u.String())
	if err != nil {
		f.t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.ExecContext(f.t.Context(), "ALTER TABLE review_loops RENAME TO away"); err != nil {
		f.t.Fatal(err)
	}
}

// tallies is what the open window counted, by the field that differed or the
// entry that left it uncounted; an agreeing completion is counted under "".
func (f *fixture) tallies() map[string]int64 {
	f.t.Helper()
	sw, err := f.st.ReadSwitch(f.t.Context(), steps.Slice.Name)
	if err != nil {
		f.t.Fatal(err)
	}
	seen := map[string]int64{}
	if sw.Window != nil {
		for _, t := range sw.Window.Tallies {
			seen[t.Differs+t.Uncounted] += t.Seen
		}
	}
	return seen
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
			f.must(StepRecord, write(run, conv, "polish", "skipped", "--start", stepStart, "--end", stepEnd, "--skip-code", "missing")...)
			f.step(run, conv, "polish", "applied")
			f.complete(run, conv)
		}, ""},
		{"a correction", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.step(run, "pre-ci", "lint", "passed")
			f.correction(run, 2)
			f.complete(run, "pre-ci")
		}, "intended correction 1"},
		{"a correction beside another listed difference", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"), row("pre-ci", "vet"))
			f.step(run, "pre-ci", "lint", "passed")
			f.correction(run, 2)
			f.complete(run, "pre-ci")
		}, "intended no-record 1"},
		{"a last pass that applied a change beside a step with no record", func(f *fixture, run string) {
			f.rows(run, conv, row(conv, "polish"), row(conv, "panel"))
			f.step(run, conv, "polish", "applied")
			f.complete(run, conv)
		}, "intended no-record 1"},
		{"a correction beside a last pass that applied a change", func(f *fixture, run string) {
			f.rows(run, conv, row(conv, "polish"))
			f.step(run, conv, "polish", "applied")
			f.file(run, "fix-"+conv, "supersede", conv, 2)
			f.complete(run, conv)
		}, "intended last-pass-applied 1"},
		{"a correction beside a difference no entry lists", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.step(run, "pre-ci", "lint", "passed")
			f.correction(run, 2)
			f.step(run, "pre-ci", "other", "passed")
			f.complete(run, "pre-ci")
		}, ""},
		{"a correction under a step record's name", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.step(run, "pre-ci", "lint", "passed")
			f.file(run, "step-pre-ci", "supersede", "pre-ci", 2)
			f.complete(run, "pre-ci")
		}, ""},
		{"a correction of another point than its name's", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.step(run, "pre-ci", "lint", "passed")
			f.file(run, "fix-pre-pr", "supersede", "pre-ci", 2)
			f.complete(run, "pre-ci")
		}, ""},
		{"a full-suite record under a correction's name", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.step(run, "pre-ci", "lint", "passed")
			f.file(run, "fix-pre-ci", "full-suite", "pre-ci", 2)
			f.complete(run, "pre-ci")
		}, ""},
		{"a completion under the name of a step record of another point, which never resolved", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.step(run, "pre-ci", "lint", "passed")
			f.file(run, "step-pre-ci", "completion", "pre-pr", 2)
			f.complete(run, "pre-ci")
		}, ""},
		{"a step the resolve never returned, before a loop that cannot be read", func(f *fixture, run string) {
			f.rows(run, conv, row(conv, "polish"))
			f.step(run, conv, "other", "passed")
			f.step(run, conv, "polish", "passed")
			if _, err := f.st.NewReviewLoop(f.t.Context(), f.wt, "{"); err != nil {
				f.t.Fatal(err)
			}
			f.complete(run, conv)
		}, ""},
		{"a completion under a step record's name, before a difference no entry lists", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.file(run, "step-pre-ci", "completion", "pre-ci", 1)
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
// again at a later point of its run adds nothing, whether it differed, was
// excused or agreed, and the later one is judged on its own.
func TestACompletionIsJudgedOnce(t *testing.T) {
	t.Parallel()
	root := repoRoot(t)
	conv := steps.Convergence
	for _, tc := range []struct {
		name string
		run  func(f *fixture, run string)
		want map[string]int64
	}{
		{"one that differs", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.step(run, "pre-ci", "other", "passed")
			f.complete(run, "pre-ci")
		}, map[string]int64{steps.Verdict: 1, "": 2}},
		{"one an entry excuses", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"), row("pre-ci", "vet"))
			f.step(run, "pre-ci", "lint", "passed")
			f.complete(run, "pre-ci")
		}, map[string]int64{"intended no-record": 1, "": 2}},
		{"one before a correction", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.step(run, "pre-ci", "lint", "passed")
			f.complete(run, "pre-ci")
			f.correction(run, 3)
		}, map[string]int64{"": 1, "intended correction": 2}},
		// The step the machine refuses at one point counts with the completion
		// after it; its own point's is judged on the record the shell kept.
		{"one after another point's refused step", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.rows(run, conv, row(conv, "polish"))
			f.must(StepRecord, write(run, conv, "polish", "skipped", "--start", stepStart, "--end", stepEnd, "--skip-code", "missing")...)
			f.step(run, conv, "polish", "applied")
			f.step(run, "pre-ci", "lint", "passed")
			f.complete(run, "pre-ci")
			f.complete(run, conv)
		}, map[string]int64{steps.Verdict: 1, "intended last-pass-applied": 1, "": 2}},
		{"one after its own refused step, whose loop ended on a pass that applied nothing", func(f *fixture, run string) {
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			f.rows(run, conv, row(conv, "polish"))
			f.must(StepRecord, write(run, conv, "polish", "skipped", "--start", stepStart, "--end", stepEnd, "--skip-code", "missing")...)
			f.step(run, conv, "polish", "applied")
			f.loop(f.wt, epoch.Add(-30*time.Minute), epoch.Add(-time.Minute), true, false)
			f.step(run, "pre-ci", "lint", "passed")
			f.complete(run, "pre-ci")
			f.complete(run, conv)
		}, map[string]int64{steps.Verdict: 1, "": 3}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			f := build(t, root)
			run := f.must(StepRecord, "new-run")
			tc.run(f, run)
			for _, point := range []string{"pre-pr", "post-pr"} {
				f.rows(run, point, row(point, "lint"))
				f.step(run, point, "lint", "passed")
				f.complete(run, point)
			}
			if got := f.tallies(); !maps.Equal(got, tc.want) {
				t.Errorf("counted %v, want %v", got, tc.want)
			}
		})
	}
}

// REQ-H1.12: a completion answers as the body alone does, whether its
// comparison agrees, differs, is excused or cannot be made.
func TestAComparedCompletionAnswersAsTheBody(t *testing.T) {
	t.Parallel()
	root := repoRoot(t)
	conv := steps.Convergence
	for _, tc := range []struct {
		name, step, outcome, loop string
		want                      map[string]int64
	}{
		{"agrees", "polish", "passed", "", map[string]int64{"": 1}},
		{"differs", "other", "passed", "", map[string]int64{steps.Verdict: 1}},
		{"is excused", "polish", "applied", "", map[string]int64{"intended last-pass-applied": 1}},
		{"cannot be made", "polish", "passed", "{", map[string]int64{}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			shim, direct := build(t, root), build(t, root)
			for _, f := range []*fixture{shim, direct} {
				run := f.must(StepRecord, "new-run")
				f.rows(run, conv, row(conv, "polish"))
				f.step(run, conv, tc.step, tc.outcome)
				if tc.loop != "" {
					if _, err := f.st.NewReviewLoop(t.Context(), f.wt, tc.loop); err != nil {
						t.Fatal(err)
					}
				}
			}
			args := []string{"write", "--completion", "--run", "000001", "--point", conv}
			rc, out, errw := shim.run(StepRecord, args...)
			wantRC, want := direct.body(args...)
			if got := strings.ReplaceAll(out+errw, shim.wt, direct.wt); rc != wantRC || got != want {
				t.Errorf("exit %d, %q; the body alone: exit %d, %q", rc, got, wantRC, want)
			}
			if got := shim.tallies(); !maps.Equal(got, tc.want) {
				t.Errorf("counted %v, want %v", got, tc.want)
			}
		})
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
		{"no pass, after one that applied a change", body, []reviewloop.Loop{loop(in, in, true), loop(in, out)}, false, false},
		{"a record with no start", "end\t" + stepEnd + "\n", []reviewloop.Loop{loop(in, out, true)}, false, false},
		{"a record whose start is no time", "start\tnoon\nend\t" + stepEnd + "\n", []reviewloop.Loop{loop(in, out, true)}, false, false},
		{"a record with no end", "start\t" + stepStart + "\n", []reviewloop.Loop{loop(in, out, true)}, false, false},
		{"a record whose end is no time", "start\t" + stepStart + "\nend\tnoon\n", []reviewloop.Loop{loop(in, out, true)}, false, false},
	} {
		var loops []string
		for _, l := range tc.loops {
			b, err := json.Marshal(l)
			if err != nil {
				t.Fatal(err)
			}
			loops = append(loops, string(b))
		}
		applied, known, err := passIn(loops, store.StepRecord{Body: []byte(tc.body)})
		if err != nil || applied != tc.applied || known != tc.known {
			t.Errorf("%s: applied %v, known %v, %v; want %v, %v", tc.name, applied, known, err, tc.applied, tc.known)
		}
	}
}

// A step record with no end asks nothing of the loops, readable or not.
func TestARecordWithNoEndReadsNoLoop(t *testing.T) {
	t.Parallel()
	rec := store.StepRecord{Body: []byte("start\t" + stepStart + "\n")}
	if applied, known, err := passIn([]string{"{"}, rec); applied || known || err != nil {
		t.Errorf("applied %v, known %v, %v", applied, known, err)
	}
}

// A loop the comparison cannot read, where it may be the one to read, leaves
// that completion unjudged, as a run it cannot read does; one begun before the
// step, or a completion of another point, asks nothing of it.
func TestAnUnreadableLoopJudgesNothing(t *testing.T) {
	t.Parallel()
	root := repoRoot(t)
	conv := steps.Convergence
	for _, tc := range []struct {
		name  string
		point string
		loops func(f *fixture)
		want  map[string]int64
	}{
		{"at convergence", conv, func(*fixture) {}, map[string]int64{}},
		{"at another point", "pre-ci", func(*fixture) {}, map[string]int64{"": 1}},
		{"at convergence, a step with no record beside it", conv, func(f *fixture) {
			f.rows("000001", conv, row(conv, "polish"), row(conv, "panel"))
		}, map[string]int64{}},
		{"before the loop read", conv, func(f *fixture) {
			f.loop(f.wt, epoch.Add(-30*time.Minute), epoch.Add(-time.Minute), false)
		}, map[string]int64{"": 1}},
		{"before a loop older than the step", conv, func(f *fixture) {
			f.loop(f.wt, epoch.Add(-3*time.Hour), epoch.Add(-2*time.Hour), true)
		}, map[string]int64{"": 1}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			f := build(t, root)
			run := f.must(StepRecord, "new-run")
			f.rows(run, tc.point, row(tc.point, "polish"))
			f.step(run, tc.point, "polish", "passed")
			if _, err := f.st.NewReviewLoop(t.Context(), f.wt, "{"); err != nil {
				t.Fatal(err)
			}
			tc.loops(f)
			f.complete(run, tc.point)
			if got := f.tallies(); !maps.Equal(got, tc.want) {
				t.Errorf("counted %v, want %v", got, tc.want)
			}
		})
	}
}

// When the store's query for the loops fails, a completion the machine refuses
// for a reason no entry lists still counts as a difference, and one whose
// verdict needs the loops is not judged.
func TestAFailedLoopQueryKeepsAnUnlistedDifference(t *testing.T) {
	t.Parallel()
	root := repoRoot(t)
	conv := steps.Convergence
	for _, tc := range []struct {
		name string
		run  func(f *fixture, run string)
		want map[string]int64
	}{
		{"a step the resolve never returned", func(f *fixture, run string) {
			f.step(run, conv, "other", "passed")
			f.step(run, conv, "polish", "passed")
		}, map[string]int64{steps.Verdict: 1}},
		{"a verdict that needs the loops", func(f *fixture, run string) {
			f.step(run, conv, "polish", "passed")
		}, map[string]int64{}},
		{"a list a step halted", func(f *fixture, run string) {
			f.step(run, conv, "polish", "halted")
		}, map[string]int64{"": 1}},
		{"no step recorded at all", func(*fixture, string) {}, map[string]int64{"intended no-record": 1}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			f := build(t, root)
			run := f.must(StepRecord, "new-run")
			f.rows(run, conv, row(conv, "polish"))
			tc.run(f, run)
			f.withoutLoops()
			f.complete(run, conv)
			if got := f.tallies(); !maps.Equal(got, tc.want) {
				t.Errorf("counted %v, want %v", got, tc.want)
			}
		})
	}
}

// Live, a loop that may be the one to read and cannot be read, or gives no
// start to place it by, refuses the completion, and stores none.
func TestAnUnreadableLoopRefusesTheLiveCompletion(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	f.resolve(run, steps.Convergence, command("polish"))
	f.must(StepRecord, "begin", "--run", run, "--point", steps.Convergence, "--step", "polish")
	f.clk.Advance(time.Minute)
	f.must(StepRecord, write(run, steps.Convergence, "polish", "passed")...)
	for _, body := range []string{"{", "{}"} {
		if _, err := f.st.NewReviewLoop(t.Context(), f.wt, body); err != nil {
			t.Fatal(err)
		}
		f.refused([]string{"review loop"}, StepRecord, "write", "--completion", "--run", run, "--point", steps.Convergence)
	}
	sr, err := f.st.StepRun(t.Context(), f.wt, run)
	if err != nil || len(sr.Records) != 1 {
		t.Errorf("the store holds %+v, %v; want the step's record alone", sr, err)
	}
}

// A completion whose record the run does not hold is not judged.
func TestAnAbsentCompletionIsNotJudged(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	run := f.must(StepRecord, "new-run")
	f.rows(run, "pre-ci", row("pre-ci", "lint"))
	f.step(run, "pre-ci", "lint", "passed")
	r, err := os.OpenRoot(filepath.Dir(f.runDir(run)))
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	if refused, judged := replay(r, run, "pre-ci", nil); judged || refused != nil {
		t.Errorf("judged %v, refused for %q", judged, refused)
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
		outcome := "applied"
		if last {
			outcome = "passed"
		}
		f.must(StepRecord, write(run, steps.Convergence, "polish", outcome)...)
		done := []string{"write", "--completion", "--run", run, "--point", steps.Convergence}
		if last {
			f.refused([]string{"applied a change"}, StepRecord, done...)
		} else {
			f.must(StepRecord, done...)
		}
	}
}
