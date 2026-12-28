package launchrules

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
)

const twoGoals = "fast-ci acme/widgets:demo\ncore-live\n"

const listed = "goals on the list: fast-ci, core-live"

func listOf(t *testing.T, text string) Listing {
	t.Helper()
	l, err := ParseList([]byte(text))
	if err != nil {
		t.Fatalf("the list %q: %v", text, err)
	}
	return Listing{State: ListRead, List: l}
}

// desk judges launches over readers that answer from values and count their
// calls.
type desk struct {
	listing  Listing
	taken    Purpose
	takenErr error
	reads    int
}

func (d *desk) judge(t *testing.T, a Ask) Judgement {
	t.Helper()
	return Judge(t.Context(), a, Reads{
		List:  func(context.Context) Listing { d.reads++; return d.listing },
		Taken: func(context.Context) (Purpose, error) { return d.taken, d.takenErr },
	})
}

func worker(p Purpose) Ask { return Ask{Kind: "worker", Given: p} }

func said(j Judgement) string {
	var lines []string
	for _, h := range j.Holds {
		lines = append(lines, h.String())
	}
	return strings.Join(lines, "; ")
}

// core-rewrite REQ-G1.16.
func TestALaunchWithNoPurposeIsRefusedNamingTheGoals(t *testing.T) {
	d := &desk{listing: listOf(t, twoGoals)}
	for _, tc := range []struct {
		given Purpose
		want  string
	}{
		{Purpose{}, "purpose: it names no goal and states no reason; " + listed},
		{Purpose{Reason: " \u00a0"}, "purpose: it names no goal and states no reason; " + listed},
		{Purpose{Reason: "?!"}, "purpose: it names no goal and states no reason; " + listed},
		{Purpose{Reason: "\u3164\u2800"}, "purpose: it names no goal and states no reason; " + listed},
		{Purpose{Goal: "speed"}, `purpose: goal "speed" is not on the list; ` + listed},
	} {
		if j := d.judge(t, worker(tc.given)); said(j) != tc.want {
			t.Errorf("%+v: %q, want %q", tc.given, said(j), tc.want)
		}
	}
	d.listing = listOf(t, "")
	if j := d.judge(t, worker(Purpose{Goal: "fast-ci"})); said(j) != `purpose: goal "fast-ci" is not on the list; the list holds no goals` {
		t.Errorf("an empty list: %q", said(j))
	}
}

func TestAListedGoalAndAStatedReasonEachSatisfyIt(t *testing.T) {
	for _, given := range []Purpose{{Goal: "fast-ci"}, {Reason: "a typo"}, {Goal: "fast-ci", Reason: "a typo"}, {HeldBy: "mc-alpha-worker-1"}} {
		d := &desk{listing: listOf(t, twoGoals)}
		if j := d.judge(t, worker(given)); len(j.Holds) > 0 || j.Purpose != given {
			t.Errorf("%+v: %q, recorded %+v", given, said(j), j.Purpose)
		}
	}
}

// core-rewrite REQ-G1.16: what is recorded is a goal from the list.
func TestAGoalNotAskedForIsKeptOnlyFromTheList(t *testing.T) {
	list, none, gone := listOf(t, twoGoals), Listing{State: NoList}, Listing{State: ListUnreadable, Why: "gone"}
	for _, tc := range []struct {
		kind  string
		given Purpose
		list  Listing
		kept  bool
	}{
		{"worker", Purpose{Goal: "fast-ci", Reason: "a typo"}, list, true},
		{"worker", Purpose{Goal: "speed", Reason: "a typo"}, list, false},
		{"worker", Purpose{Goal: "speed", HeldBy: "mc-alpha-worker-1"}, list, false},
		{"worker", Purpose{Goal: "speed", Reason: "a typo"}, none, true},
		{"worker", Purpose{Goal: "fast-ci", Reason: "a typo"}, gone, false},
		{"tower", Purpose{Goal: "fast-ci"}, list, true},
		{"tower", Purpose{Goal: "speed"}, list, false},
		{"tower", Purpose{Goal: "speed"}, none, true},
	} {
		want := tc.given
		if !tc.kept {
			want.Goal = ""
		}
		d := &desk{listing: tc.list}
		if j := d.judge(t, Ask{Kind: tc.kind, Given: tc.given}); len(j.Holds) > 0 || j.Purpose != want {
			t.Errorf("%s, %+v, list %s: %q, recorded %+v", tc.kind, tc.given, tc.list.State, said(j), j.Purpose)
		}
	}
}

func TestAReasonHoldsALetterOrADigit(t *testing.T) {
	for reason, words := range map[string]bool{
		"": false, "  ": false, "...": false, "\u3164": false, "\u115f\u1160\uffa0": false, "\u2800": false,
		"42": true, "a typo": true, "修理": true, "… a": true,
	} {
		if got := (Purpose{Goal: "g", Reason: reason}).Worded(); got.Goal != "g" || (got.Reason == reason) != (words || reason == "") || (got.Reason == "") == words {
			t.Errorf("%q is kept as %+v", reason, got)
		}
	}
}

func TestOnlyALaunchThatMayChangeARepositoryIsAsked(t *testing.T) {
	for kind, asked := range map[string]bool{
		"worker": true, "reviewer": true, "ad-hoc": true, "": true, "helper": true,
		"mission-control": false, "tower": false, "orchestrator": false,
	} {
		d := &desk{listing: listOf(t, twoGoals)}
		if j := d.judge(t, Ask{Kind: kind}); (len(j.Holds) > 0) != asked {
			t.Errorf("%q: %q", kind, said(j))
		}
	}
	// A repair is asked like any other, and naming the fault answers.
	for _, state := range []Listing{listOf(t, twoGoals), {State: ListUnreadable, Why: "gone"}, {State: SettingUnreadable, Why: "torn"}} {
		d := &desk{listing: state}
		if j := d.judge(t, worker(Purpose{Reason: "the default branch is red"})); len(j.Holds) > 0 || d.reads > 0 {
			t.Errorf("%s: %q after %d reads", state.State, said(j), d.reads)
		}
	}
}

func TestATakenPurposeIsNotCheckedAgain(t *testing.T) {
	old := Purpose{Goal: "old"}
	for _, state := range []Listing{listOf(t, twoGoals), {State: ListUnreadable, Why: "gone"}, {State: SettingUnreadable, Why: "torn"}} {
		d := &desk{listing: state, taken: old}
		if j := d.judge(t, worker(Purpose{})); len(j.Holds) > 0 || j.Purpose != old || !j.Taken || d.reads > 0 {
			t.Errorf("%s: %q, took %+v after %d reads", state.State, said(j), j.Purpose, d.reads)
		}
		own := Purpose{Reason: "mine"}
		if j := d.judge(t, worker(own)); len(j.Holds) > 0 || j.Purpose != own || j.Taken {
			t.Errorf("%s, naming its own: %q, %+v", state.State, said(j), j.Purpose)
		}
	}
	d := &desk{listing: listOf(t, twoGoals), takenErr: errors.New("the starter's row is torn")}
	if j := d.judge(t, worker(Purpose{})); said(j) != "purpose could not be read: the starter's row is torn" || !j.Holds[0].Unreadable {
		t.Errorf("a starter that cannot be read: %q", said(j))
	}
}

func TestAReplayedLaunchIsNotCheckedAgain(t *testing.T) {
	for _, given := range []Purpose{{}, {Goal: "old"}} {
		d := &desk{listing: listOf(t, twoGoals)}
		if j := d.judge(t, Ask{Kind: "worker", Given: given, Queued: true}); len(j.Holds) > 0 || j.Purpose != given {
			t.Errorf("%+v: %q", given, said(j))
		}
	}
}

func TestWithNoListNothingIsAskedAndWhatIsGivenIsKept(t *testing.T) {
	d := &desk{listing: Listing{State: NoList}}
	if j := d.judge(t, worker(Purpose{Reason: " "})); len(j.Holds) > 0 || !j.Purpose.None() {
		t.Errorf("a blank reason: %q, recorded %+v", said(j), j.Purpose)
	}
	for _, given := range []Purpose{{}, {Goal: "speed"}, {Reason: "a typo"}} {
		d := &desk{listing: Listing{State: NoList}, takenErr: errors.New("torn")}
		if j := d.judge(t, worker(given)); len(j.Holds) > 0 || j.Purpose != given {
			t.Errorf("%+v: %q, recorded %+v", given, said(j), j.Purpose)
		}
	}
}

// core-rewrite REQ-G1.16: a list that cannot be read is an unreadable input
// only to a launch naming a goal, a setting that cannot be read one to every
// launch asked.
func TestAnUnreadableListOrSettingHoldsTheLaunch(t *testing.T) {
	for _, tc := range []struct {
		state      ListState
		given      Purpose
		want       string
		unreadable bool
	}{
		{ListUnreadable, Purpose{Goal: "fast-ci"}, "purpose could not be read: gone", true},
		{ListUnreadable, Purpose{}, "purpose: it names no goal and states no reason, and the goals list cannot be read", false},
		{SettingUnreadable, Purpose{Goal: "fast-ci"}, "purpose could not be read: gone", true},
		{SettingUnreadable, Purpose{}, "purpose could not be read: gone", true},
		{"", Purpose{Goal: "fast-ci"}, "purpose could not be read: gone", true},
	} {
		d := &desk{listing: Listing{State: tc.state, Why: "gone"}}
		j := d.judge(t, worker(tc.given))
		if said(j) != tc.want || j.Holds[0].Unreadable != tc.unreadable || d.reads != 1 {
			t.Errorf("%q, %+v: %q after %d reads, want %q", tc.state, tc.given, said(j), d.reads, tc.want)
		}
	}
}

func TestTheDocumentedListIsRead(t *testing.T) {
	page, err := os.ReadFile(filepath.Join("..", "..", "..", "docs", "core-rewrite", "launch-rules.md"))
	if err != nil {
		t.Fatal(err)
	}
	m := regexp.MustCompile("(?s)```text\n(.*?)```").FindSubmatch(page)
	if m == nil {
		t.Fatal("the page shows no list")
	}
	l, err := ParseList(m[1])
	if err != nil {
		t.Fatal(err)
	}
	if got := l.Names(); !slices.Equal(got, []string{"fast-ci", "core-live", "tidy-docs"}) {
		t.Errorf("goals %q", got)
	}
	for _, tc := range []struct{ repo, spec, goal string }{
		{"acme/widgets", "quick-tests", "fast-ci"}, {"Acme/Widgets", "test-budget", "fast-ci"},
		{"acme/tools", "quick-tests", "core-live"}, {"acme/tools", "test-budget", ""}, {"", "quick-tests", ""},
	} {
		if got, ok := l.Serving(tc.repo, tc.spec); got != tc.goal || ok != (tc.goal != "") {
			t.Errorf("%s:%s is under %q", tc.repo, tc.spec, got)
		}
	}
}

func TestASpecUnderTwoGoalsServesTheFirst(t *testing.T) {
	l, err := ParseList([]byte("one acme/widgets:demo\ntwo acme/widgets:demo\n"))
	if err != nil {
		t.Fatal(err)
	}
	if got, _ := l.Serving("acme/widgets", "demo"); got != "one" {
		t.Errorf("under %q", got)
	}
}

func TestAListWithOneBadLineIsNoList(t *testing.T) {
	for _, line := range []string{
		"Fast", "two goals", "goal acme:demo", "goal acme/widgets", "goal acme/widgets:De mo", "goal ../x:demo", "goal acme/..:demo",
		"goal a/b/c:demo", "goal acme/widgets:demo:x", "goal\x1b", "goal\r", "goal acme/widgets:demo\x00", "goal \xff/b:demo",
		"fast-ci", strings.Repeat("g", 65), "goal\u0085",
	} {
		if l, err := ParseList([]byte(twoGoals + line + "\n")); err == nil || len(l.Goals) > 0 {
			t.Errorf("%q was read as %+v", line, l)
		} else if strings.ContainsAny(err.Error(), "\x1b\r\x00") {
			t.Errorf("%q: the error repeats it: %q", line, err)
		}
	}
	if l, err := ParseList([]byte(twoGoals + strings.Repeat("\n", ListLimit))); err == nil || len(l.Goals) > 0 {
		t.Errorf("a list over the limit was read as %+v", l)
	}
	l, err := ParseList([]byte("# goals\n\n  \nfast-ci\tacme/widgets:demo\n  core-live"))
	if err != nil || !slices.Equal(l.Names(), []string{"fast-ci", "core-live"}) {
		t.Errorf("comments, blank lines and tabs: %+v, %v", l, err)
	}
}

func TestAPurposeThatCannotStandOnALineIsRefused(t *testing.T) {
	for _, p := range []Purpose{
		{Goal: "Fast"}, {Goal: "a b"}, {Goal: "-x"}, {Reason: "a\tb"}, {Reason: "a\nstate\tlaunched"}, {Reason: "a\x1b[2J"},
		{Reason: "\xff"}, {Reason: strings.Repeat("r", ReasonLimit+1)}, {HeldBy: "x y"}, {HeldBy: "a\nb"}, {Reason: "a\u2028b"}, {Reason: "-"},
	} {
		if p.Check() == nil {
			t.Errorf("%+v passes", p)
		}
	}
	for _, p := range []Purpose{{}, {Goal: "fast-ci", Reason: "the operator's word: go"}, {HeldBy: "mc-alpha-worker-0123456789"}} {
		if err := p.Check(); err != nil {
			t.Errorf("%+v: %v", p, err)
		}
	}
}

func TestEveryLaunchTheRulesLetThroughPasses(t *testing.T) {
	if err := CheckMustAllow(MustAllow); err != nil {
		t.Error(err)
	}
	if len(MustAllow) == 0 || CheckMustAllow(nil) == nil {
		t.Error("an empty set passes")
	}
	refused := Case{"a launch with no purpose", Facts{Asked: true, List: ListRead, Purpose: Without}}
	if err := CheckMustAllow(append(slices.Clone(MustAllow), refused)); err == nil || !strings.Contains(err.Error(), refused.Name) {
		t.Errorf("a refused case: %v", err)
	}
	if !Holds(MustAllow, MustAllow[0].Facts) || Holds(MustAllow, refused.Facts) {
		t.Error("a launch is not found by what it was judged on")
	}
}
