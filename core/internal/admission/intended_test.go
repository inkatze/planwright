package admission

import (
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

// REQ-H1.14, REQ-G1.16: a bound the core could not read for a session row the
// script passed over is excused, whatever is wrong with the row; one it could
// not read for any other reason is not.
func TestABoundUnreadableForASessionRowIsExcused(t *testing.T) {
	a := worker()
	a.Launched = 100
	compared := func(script State, r Reading) Comparison {
		r.Input = Bound
		return Compare(map[string]State{Usage: Clear, Bound: script}, []Reading{{Input: Usage, State: Clear}, r})
	}
	for what, put := range map[string]func(reg string) error{
		"an empty row": func(reg string) error { return os.WriteFile(filepath.Join(reg, "mc-beta-torn"), nil, 0o600) },
		"a link":       func(reg string) error { return os.Symlink("elsewhere", filepath.Join(reg, "mc-beta-torn")) },
		"a directory":  func(reg string) error { return os.Mkdir(filepath.Join(reg, "mc-beta-torn"), 0o700) },
	} {
		reg := t.TempDir()
		if err := put(reg); err != nil {
			t.Fatal(err)
		}
		r := boundAt(t, reg, "9", a)
		for _, script := range []State{Clear, Held} {
			c := compared(script, r)
			if got := excusing(c); got != "session-row" || !strings.Contains(c.Detail(), `"mc-beta-torn"`) {
				t.Errorf("%s, the script %s: excused by %q, detail %q", what, script, got, c.Detail())
			}
		}
		if got := excusing(compared(Off, r)); got != "" {
			t.Errorf("%s, a bound the script reads as off: excused by %q", what, got)
		}
		// The usage readings differ too, and nothing asks for that.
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
	usage := Compare(map[string]State{Usage: Clear}, []Reading{{Input: Usage, State: Unreadable, Row: "mc-beta-torn"}})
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
