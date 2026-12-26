package readiness

import (
	"errors"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/store"
)

const (
	demoLedger = "specs/demo/tasks.md"
	headE      = "e000000000000000000000000000000000000000"
)

func ledger(task, awaiting string) []byte {
	return []byte("# Demo\n\n## Tasks\n\n" + task + "\n\n## Awaiting input\n\n" + awaiting + "\n\n## Deferred\n")
}

// ledgerCommits gives a unit that converged on headC one commit after it for
// each version of its ledger, the first version being the one headC holds.
func ledgerCommits(f *forgeFixture, versions ...[]byte) {
	f.files = map[string][]byte{headC + ":" + demoLedger: versions[0]}
	for i, b := range versions[1:] {
		sha := string(rune('d'+i)) + headD[1:]
		f.state.Commits = append(f.state.Commits, forge.CommitState{SHA: sha, Checks: green("lint", "test")})
		f.state.HeadSHA = sha
		f.paths[sha] = []string{demoLedger}
		f.files[sha+":"+demoLedger] = b
	}
}

// core-rewrite REQ-C1.6, REQ-A1.3: a commit after the review leaves it
// standing only when it is a park, which the ledger itself says: the same
// before and after outside its Awaiting-input section. The unit kind decides
// nothing, and a ledger that is not there or cannot be read is no park.
func TestOnlyAParkLeavesAReviewStanding(t *testing.T) {
	was := ledger("one", "(none yet)")
	for name, c := range map[string]struct {
		versions [][]byte
		mutate   func(*forgeFixture)
		ok       bool
		says     string
	}{
		"a park":                  {[][]byte{was, ledger("one", "- a question")}, nil, true, "1 bookkeeping"},
		"a park and its unpark":   {[][]byte{was, ledger("one", "- a question"), was}, nil, true, "2 bookkeeping"},
		"another section changed": {[][]byte{was, ledger("two", "(none yet)")}, nil, false, "outside its Awaiting-input section"},
		"a park with another section changed": {[][]byte{was, ledger("two", "- a question")}, nil, false,
			"outside its Awaiting-input section"},
		"a change taken back by a later commit": {[][]byte{was, ledger("two", "(none yet)"), was}, nil, false,
			"outside its Awaiting-input section"},
		"a section after it changed": {[][]byte{was, append(ledger("one", "(none yet)"), "\nmore\n"...)}, nil, false,
			"outside its Awaiting-input section"},
		"the heading taken away": {[][]byte{was, []byte(strings.ReplaceAll(string(was), "## Awaiting input\n", ""))}, nil, false,
			"outside its Awaiting-input section"},
		"a ledger the commit adds":    {[][]byte{nil, was}, nil, false, "outside its Awaiting-input section"},
		"a ledger the commit deletes": {[][]byte{was, nil}, nil, false, "outside its Awaiting-input section"},
		"a ledger that cannot be read": {[][]byte{was, was}, func(f *forgeFixture) {
			delete(f.files, headC+":"+demoLedger)
		}, false, "could not be read"},
		"a second ledger changed elsewhere": {[][]byte{was, ledger("one", "- a question")}, func(f *forgeFixture) {
			f.paths[headD] = append(f.paths[headD], "specs/other/tasks.md")
			f.files[headC+":specs/other/tasks.md"] = was
			f.files[headD+":specs/other/tasks.md"] = ledger("two", "(none yet)")
		}, false, "outside its Awaiting-input section"},
	} {
		for _, branch := range []string{"planwright/demo/task-1", "planwright/flight/fix-x", "planwright/flight/mc-planwright-worker-1"} {
			f, _, _, j := fixtures(branch)
			ledgerCommits(f, c.versions...)
			if c.mutate != nil {
				c.mutate(f)
			}
			v, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7")
			if err != nil || v.failed("cadence") == c.ok || !strings.Contains(v.condition("cadence").Detail, c.says) {
				t.Errorf("%s, on %s: %+v, %v", name, branch, v, err)
			}
		}
	}
}

// core-rewrite REQ-H1.14: every listed difference names its requirement and
// holds on its own cases, and none excuses what is no comparison.
func TestTheListedDifferencesHold(t *testing.T) {
	asks := map[string]string{"flight-park": "REQ-C1.6"}
	if len(Slice.Intended) != len(asks) {
		t.Fatalf("%d differences are listed, want %d", len(Slice.Intended), len(asks))
	}
	for _, d := range Slice.Intended {
		if d.Requirement != asks[d.Name] {
			t.Errorf("%s names %s", d.Name, d.Requirement)
		}
		if err := d.Check(func(r string) bool { return r == asks[d.Name] }); err != nil {
			t.Error(err)
		}
		if d.Excuses(nil) || d.Excuses("cadence") {
			t.Errorf("%s excuses what is no comparison", d.Name)
		}
	}
}

// core-rewrite REQ-H1.14, through the judge and the switch itself: a flight
// parked after its review is tallied under its entry and leaves the window
// clean, so the slice goes live; each near miss is a difference on cadence.
func TestAParkedFlightLeavesTheWindowClean(t *testing.T) {
	park := [][]byte{ledger("one", "(none yet)"), ledger("one", "- a question")}
	const flight, launch, task = "planwright/flight/fix-x", "planwright/flight/mc-planwright-worker-1", "planwright/demo/task-1"
	for name, c := range map[string]struct {
		branch string
		// moved is the reviewed head the shell names, judged the head it does.
		moved  string
		judged string
		mutate func(*forgeFixture)
		clean  bool
	}{
		"a parked flight":                        {flight, headC, headD, nil, true},
		"a parked launch":                        {launch, headC, headD, nil, true},
		"one the shell fails for more than that": {flight, "", "", nil, false},
		"a parked spec task":                     {task, headC, headD, nil, false},
		"a flight with nothing after its review": {flight, headC, headC, func(f *forgeFixture) { f.state.Commits = f.state.Commits[:3]; f.state.HeadSHA = headC }, false},
		"a flight with an empty commit beside it": {flight, headC, headE, func(f *forgeFixture) {
			f.state.Commits = append(f.state.Commits, forge.CommitState{SHA: headE, Checks: green("lint", "test")})
			f.state.HeadSHA, f.paths[headE] = headE, nil
		}, false},
		"one whose empty commit is all there is":        {flight, headC, headD, func(f *forgeFixture) { f.paths[headD] = nil }, false},
		"one the shell judged at another head":          {flight, headC, headE, nil, false},
		"one the shell saw reviewed on an earlier head": {flight, headB, headD, nil, false},
	} {
		m, st, clk := mechanism(t)
		f, _, _, j := fixtures(c.branch)
		ledgerCommits(f, park...)
		if c.mutate != nil {
			c.mutate(f)
		}
		j.Switch = m
		if c.moved != "" {
			j.Moved = c.moved + ".." + c.judged
		}
		if live, _, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", map[string]bool{"ci": true, "cadence": false}); err != nil || live != SwitchOff {
			t.Fatalf("%s: live %v, %v", name, live, err)
		}
		sw, err := st.ReadSwitch(t.Context(), Slice.Name)
		if err != nil || sw.Window == nil || len(sw.Window.Tallies) != 1 {
			t.Fatalf("%s: %+v, %v", name, sw, err)
		}
		got := sw.Window.Tallies[0]
		if excused := got.Differs == "" && strings.HasSuffix(got.Uncounted, "flight-park"); excused != c.clean || !c.clean && got.Differs != "cadence" {
			t.Errorf("%s: tallied %+v", name, got)
		}
		clk.Advance(25 * time.Hour)
		if _, err := m.Evaluate(t.Context(), Slice.Name); err != nil {
			t.Fatal(err)
		}
		if live := m.Live(t.Context(), Slice.Name, "planwright"); live != c.clean {
			t.Errorf("%s: live %v once the window closed", name, live)
		}
	}
}

// core-rewrite REQ-H1.14, REQ-C1.6: the shell's read of the checks and the
// core's are moments apart, so a caller that offers a second reading is asked
// for it on a difference in ci, and only that reading counts. One that offers
// none, or a second reading that still differs, is a difference; a difference
// on cadence is never read again, nor is anything once the switch is live.
func TestADifferenceOnCIIsReadAgain(t *testing.T) {
	agree := liveswitch.Observation{SessionType: call.HeadlessWorker}
	for name, c := range map[string]struct {
		first, second map[string]bool
		want          liveswitch.Observation
	}{
		"a check that finished between the reads": {map[string]bool{"ci": false, "cadence": true}, map[string]bool{"ci": true, "cadence": true}, agree},
		"a difference that stays": {map[string]bool{"ci": false}, map[string]bool{"ci": false},
			liveswitch.Observation{SessionType: call.HeadlessWorker, Differs: "ci", Case: Comparison{Differs: "ci", Kind: Flight, Since: headC + ".." + headC}}},
	} {
		_, _, sw, j := fixtures("planwright/flight/fix-x")
		j.Reread = true
		if live, _, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", c.first); !errors.Is(err, ErrReadAgain) || live != SwitchOff || len(sw.observed) != 0 {
			t.Errorf("%s, first: live %v, %v, observed %+v", name, live, err, sw.observed)
		}
		j.Reread = false
		if _, _, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", c.second); err != nil || !reflect.DeepEqual(sw.observed, []liveswitch.Observation{c.want}) {
			t.Errorf("%s, second: %v, observed %+v", name, err, sw.observed)
		}
	}
	_, _, sw, j := fixtures("planwright/flight/fix-x")
	j.Reread = true
	if _, _, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", map[string]bool{"ci": true, "cadence": false}); err != nil ||
		!slices.ContainsFunc(sw.observed, func(o liveswitch.Observation) bool { return o.Differs == "cadence" }) {
		t.Errorf("a difference on cadence: %v, observed %+v", err, sw.observed)
	}
	sw.live = true
	if live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", map[string]bool{"ci": false}); err != nil || live != SwitchLive || !v.Ready {
		t.Errorf("live: %v, %+v, %v", live, v, err)
	}
}

// A step recorded limited on the head is one the shell refuses on and the core
// passes; no entry excuses it, on a parked flight either, so it is a
// difference.
func TestALimitedStepIsNoListedDifference(t *testing.T) {
	f, s, sw, j := fixtures("planwright/flight/fix-x")
	ledgerCommits(f, ledger("one", "(none yet)"), ledger("one", "- a question"))
	r := converged("000001", headC)
	r.Records = append(r.Records, store.StepRecord{Seq: 3, Point: "post-pr", Step: "bot-review", Outcome: "limited",
		Body: rec("step", "post-pr", "bot-review", "limited", headD)})
	s.runs["planwright/flight/fix-x"] = []store.StepRun{r}
	if _, _, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", map[string]bool{"cadence": false}); err != nil || len(sw.observed) != 1 {
		t.Fatalf("%v, observed %+v", err, sw.observed)
	}
	o := sw.observed[0]
	if c, ok := o.Case.(Comparison); !ok || c.Parked != 1 || o.Differs != "cadence" || slices.ContainsFunc(Slice.Intended, func(d liveswitch.Intended) bool { return d.Excuses(o.Case) }) {
		t.Errorf("observed %+v", o)
	}
}
