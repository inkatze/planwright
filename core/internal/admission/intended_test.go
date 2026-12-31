package admission

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/liveswitch"
)

func excusing(c Comparison) string {
	var names []string
	for _, d := range Slice.Intended {
		if d.Excuses(c) {
			names = append(names, d.Name)
		}
	}
	return strings.Join(names, " ")
}

func TestTheDifferingInputIsNamed(t *testing.T) {
	lets := func(input string) Reading { return Reading{Input: input, State: Clear} }
	holds := func(input string) Reading { return Reading{Input: input, State: Held, Why: "x"} }
	both := map[string]State{Usage: Clear, Bound: Clear}
	for what, tc := range map[string]struct {
		script map[string]State
		core   []Reading
		want   string
	}{
		"the same":                        {both, []Reading{lets(Usage), lets(Bound)}, ""},
		"one input":                       {both, []Reading{lets(Usage), holds(Bound)}, Bound},
		"two inputs, the first named":     {both, []Reading{holds(Usage), holds(Bound)}, Usage},
		"one the script did not read":     {map[string]State{Usage: Clear}, []Reading{lets(Usage), holds(Bound)}, ""},
		"a landing hold that is clear":    {both, []Reading{lets(Usage), lets(Bound), lets(Landing)}, ""},
		"a landing hold that is off":      {both, []Reading{lets(Usage), lets(Bound), {Input: Landing, State: Off}}, ""},
		"a landing hold that refuses":     {both, []Reading{lets(Usage), lets(Bound), holds(Landing)}, Landing},
		"a landing hold beside the bound": {both, []Reading{lets(Usage), holds(Bound), holds(Landing)}, Bound},
	} {
		c := Compare(tc.script, tc.core)
		if c.Differs != tc.want {
			t.Errorf("%s: differs on %q, want %q", what, c.Differs, tc.want)
		}
		if c.Differs != "" && (c.Core.Input != tc.want || c.Script != tc.script[tc.want]) {
			t.Errorf("%s: the differing readings are %q and %+v", what, c.Script, c.Core)
		}
	}
}

// REQ-H1.14: a difference stands only where both sides, read again, repeat it,
// and a launch that could not be compared says why.
func TestOnlyALastingDifferenceIsCompared(t *testing.T) {
	bound := func(s State) []Reading { return []Reading{{Input: Usage, State: Clear}, {Input: Bound, State: s}} }
	rest := func(s State) []Reading {
		return []Reading{{Input: Usage, State: Clear}, {Input: Bound, State: Unreadable, Row: "mc-beta-torn", Rest: s}}
	}
	said := func(s State) map[string]State { return map[string]State{Usage: Clear, Bound: s} }
	torn := errors.New("torn")
	same, lasting := &liveswitch.Observation{}, &liveswitch.Observation{Differs: Bound}
	silent, moved := &liveswitch.Observation{Skipped: NoReading}, &liveswitch.Observation{Skipped: HoldsMoved}
	for what, tc := range map[string]struct {
		core     [][]Reading
		again    map[string]State
		againErr error
		want     *liveswitch.Observation
		fails    bool
	}{
		"the same":                       {core: [][]Reading{bound(Clear)}, want: same},
		"nothing the core reads":         {core: [][]Reading{nil}},
		"a lasting one":                  {core: [][]Reading{bound(Held), bound(Held)}, again: said(Clear), want: lasting},
		"gone when read again":           {core: [][]Reading{bound(Held), bound(Held)}, again: said(Held), want: same},
		"the script moved":               {core: [][]Reading{bound(Held), bound(Held)}, again: said(Unreadable), want: moved},
		"the core moved":                 {core: [][]Reading{bound(Held), bound(Off)}, again: said(Clear), want: moved},
		"a row torn meanwhile":           {core: [][]Reading{bound(Held), rest(Held)}, again: said(Clear), want: lasting},
		"a row torn, the rest moved":     {core: [][]Reading{bound(Held), rest(Clear)}, again: said(Clear), want: moved},
		"the script cannot be read":      {core: [][]Reading{bound(Held)}, againErr: torn, want: silent, fails: true},
		"the script reads one input now": {core: [][]Reading{bound(Held)}, again: map[string]State{Bound: Clear}, want: silent},
		"the core cannot be read":        {core: [][]Reading{}, want: silent, fails: true},
		"the core cannot be read twice":  {core: [][]Reading{bound(Held)}, again: said(Clear), want: silent, fails: true},
		"another input differs by then": {
			core:  [][]Reading{bound(Held), {{Input: Usage, State: Held}, {Input: Bound, State: Clear}}},
			again: said(Clear), want: moved,
		},
	} {
		read := func(context.Context) ([]Reading, error) {
			if len(tc.core) == 0 {
				return nil, torn
			}
			next := tc.core[0]
			tc.core = tc.core[1:]
			return next, nil
		}
		again := func(context.Context) (map[string]State, error) { return tc.again, tc.againErr }
		got, counted, err := CompareSettled(t.Context(), said(Clear), read, again)
		if counted != (tc.want != nil) || (err != nil) != tc.fails {
			t.Errorf("%s: %+v, counted %v, %v", what, got, counted, err)
			continue
		}
		if counted && (got.Differs != tc.want.Differs || got.Skipped != tc.want.Skipped) {
			t.Errorf("%s: differs on %q, left out for %q", what, got.Differs, got.Skipped)
		}
	}
}

// REQ-H1.14, REQ-G1.16: a bound the core could not read for a session row is
// excused where the two sides agree on every other row. One they disagree on
// besides, and one not read for any other reason, are not.
func TestABoundUnreadableForASessionRowIsExcused(t *testing.T) {
	a := worker()
	a.Launched, a.Seq = 100, 5
	compared := func(script State, r Reading) Comparison {
		r.Input = Bound
		return Compare(map[string]State{Usage: Clear, Bound: script}, []Reading{{Input: Usage, State: Clear}, r})
	}
	written := func(fields ...string) func(string) error {
		return func(reg string) error {
			row(t, reg, "mc-beta-torn", fields...)
			return nil
		}
	}
	const huge = "99999999999999999999"
	for what, tc := range map[string]struct {
		put func(reg string) error
		// counts says that the row still names a session at work before a.
		counts bool
	}{
		"an empty row":              {written(), false},
		"a link":                    {func(reg string) error { return os.Symlink("elsewhere", filepath.Join(reg, "mc-beta-torn")) }, false},
		"a directory":               {func(reg string) error { return os.Mkdir(filepath.Join(reg, "mc-beta-torn"), 0o700) }, false},
		"another form":              {written("format=2", "program=beta", "kind=worker", "launched=1", "seq=1"), false},
		"no program":                {written("format=1", "kind=worker", "launched=1", "seq=1"), false},
		"no kind":                   {written("format=1", "program=beta", "launched=1", "seq=1"), true},
		"no kind, launched later":   {written("format=1", "program=beta", "launched=1", "seq=9"), false},
		"a sequence out of size":    {written("format=1", "program=beta", "kind=worker", "launched=1", "seq="+huge), false},
		"a launch time out of size": {written("format=1", "program=beta", "kind=worker", "launched="+huge, "seq=1"), true},
		"no kind, waiting":          {written("format=1", "program=beta", "launched=1", "seq=1", "waiting=x"), false},
		"two rows, the first named": {func(reg string) error {
			row(t, reg, "mc-beta-torn", "format=2")
			row(t, reg, "mc-beta-torn-too", "format=1", "program=beta", "launched=1", "seq=1")
			return nil
		}, true},
		"only a time, out of size": {written("format=1", "program=beta", "kind=worker", "launched="+huge), false},
	} {
		reg := t.TempDir()
		if err := tc.put(reg); err != nil {
			t.Fatal(err)
		}
		row(t, reg, "mc-beta-a", "format=1", "program=beta", "kind=worker", "launched=1", "seq=1")
		row(t, reg, "mc-beta-z", "format=1", "program=beta", "kind=worker", "launched=1", "seq=2")
		// With a limit of three the row itself decides, where it still counts.
		three := Clear
		if tc.counts {
			three = Held
		}
		for limit, agrees := range map[string]State{"2": Held, "3": three, "4": Clear} {
			r := boundAt(t, reg, limit, a)
			for _, script := range []State{Clear, Held, Off, Unreadable} {
				want := ""
				if script == agrees {
					want = "session-row"
				}
				c := compared(script, r)
				if got := excusing(c); got != want || !strings.Contains(c.Detail(), `"mc-beta-torn"`) {
					t.Errorf("%s, limit %s, the script %s: excused by %q, want %q, detail %q", what, limit, script, got, want, c.Detail())
				}
			}
		}
		// The usage readings differ too, and nothing asks for that.
		r := boundAt(t, reg, "4", a)
		r.Input = Bound
		c := Compare(map[string]State{Usage: Clear, Bound: Clear}, []Reading{{Input: Usage, State: Held}, r})
		if got := excusing(c); c.Differs != Usage || got != "" || c.Detail() != "" {
			t.Errorf("%s, usage differing too: %q excused by %q, detail %q", what, c.Differs, got, c.Detail())
		}
	}
	file := filepath.Join(t.TempDir(), "registry")
	if err := os.WriteFile(file, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	for what, r := range map[string]Reading{
		"a registry that is no directory": boundAt(t, file, "9", a),
		"a limit that does not parse":     boundAt(t, t.TempDir(), "many", a),
		"a bound that holds":              held("this host already runs 9 working sessions"),
	} {
		if got := excusing(compared(Clear, r)); got != "" {
			t.Errorf("%s: excused by %q", what, got)
		}
	}
	usage := Compare(map[string]State{Usage: Clear}, []Reading{{Input: Usage, State: Unreadable, Row: "mc-beta-torn", Rest: Clear}})
	if got := excusing(usage); got != "" {
		t.Errorf("another input: excused by %q", got)
	}
}

// REQ-H1.14, REQ-G1.16: a refusal of the landing hold, which the script does
// not have, is excused only where it is the one difference.
func TestALandingRefusalIsExcused(t *testing.T) {
	script := map[string]State{Usage: Clear, Bound: Clear}
	l := landing()
	refused := l.landing()(t.Context(), worker())
	l.limit = "many"
	unread := l.landing()(t.Context(), worker())
	if refused.State != Held || unread.State != Unreadable {
		t.Fatalf("the fixtures read %+v and %+v", refused, unread)
	}
	for _, r := range []Reading{refused, unread} {
		r.Input = Landing
		core := []Reading{{Input: Usage, State: Clear}, {Input: Bound, State: Clear}, r}
		if got := excusing(Compare(script, core)); got != "landing-hold" {
			t.Errorf("%+v: excused by %q", r, got)
		}
		core[1].State = Held
		if got := excusing(Compare(script, core)); got != "" {
			t.Errorf("%+v beside a bound that differs: excused by %q", r, got)
		}
	}
}

func TestTheListedDifferencesHold(t *testing.T) {
	var names []string
	for _, d := range Slice.Intended {
		names = append(names, d.Name)
		if d.Requirement != "REQ-G1.16" {
			t.Errorf("%s names %s", d.Name, d.Requirement)
		}
		if err := d.Check(func(r string) bool { return r == "REQ-G1.16" }); err != nil {
			t.Error(err)
		}
		if d.Excuses(nil) || d.Excuses(Landing) || d.Excuses(Comparison{}) {
			t.Errorf("%s excuses what is no difference", d.Name)
		}
	}
	if got := strings.Join(names, " "); got != "session-row landing-hold" {
		t.Errorf("the list holds %q", got)
	}
	if Slice.Kind != liveswitch.Replaces {
		t.Errorf("the slice is of kind %v, which has no intended differences", Slice.Kind)
	}
}
