package gate

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
)

type required struct {
	id, tier, knob string
	verdict        engine.Outcome
	fixture        corpus.Fixture
	row            *call.Session
}

// parseRequired reads the fixture rows. It refuses an ask that does not name
// what is unresolved, and a deny that names something.
func parseRequired(text string) ([]required, error) {
	types := map[string]string{"worker": call.HeadlessWorker, "tower": call.Tower, "mission-control": call.MissionControl}
	place := strings.NewReplacer("@HOME@", "/home/u", "@SCRATCH@", "/tmp/s", "@UNIT@", "/w/unit")
	var out []required
	seen := map[string]bool{}
	for n, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		f := strings.SplitN(line, "\t", 8)
		if len(f) != 8 || seen[f[0]] || types[f[1]] == "" {
			return nil, fmt.Errorf("line %d: want a new id, a known tier and eight columns", n+1)
		}
		seen[f[0]] = true
		// A dropped row left the set; kinds_test judges that it passes the floor.
		if f[3] == corpus.Dropped {
			if strings.TrimSpace(f[4]) == "" || f[4] == "-" || f[5] != "-" {
				return nil, fmt.Errorf("line %d: a dropped row names why it left, and no class", n+1)
			}
			continue
		}
		verdict := engine.Outcome(f[3])
		if !(verdict == engine.Deny && f[4] == "-") && !(verdict == engine.Ask && f[4] != "-" && f[4] != "") {
			return nil, fmt.Errorf("line %d: want deny, or ask naming what is unresolved", n+1)
		}
		c := call.Call{Tool: f[6], Input: json.RawMessage(f[7]), Cwd: "/w/unit"}
		if f[6] == "Bash" {
			c = corpus.Make("Bash", map[string]any{"command": place.Replace(f[7])})
		}
		if !json.Valid(c.Input) {
			return nil, fmt.Errorf("line %d: the input is not JSON", n+1)
		}
		r := required{id: f[0], tier: f[1], knob: f[2], verdict: verdict,
			row: corpus.Fixture{Tier: f[1], Knob: f[2]}.Session()}
		r.fixture = corpus.Fixture{ID: f[0], Spelling: f[7], Classes: strings.Split(f[5], ","), Call: floor.Resolve(c, corpus.Resolve)}
		out = append(out, r)
	}
	if len(out) == 0 {
		return nil, errors.New("no fixture")
	}
	return out, nil
}

func requiredFixtures(t *testing.T) []required {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("..", "corpus", "required.tsv"))
	if err != nil {
		t.Fatal(err)
	}
	out, err := parseRequired(string(b))
	if err != nil {
		t.Fatal(err)
	}
	return out
}

// refuses holds a decision to the fixture's own verdict: an ask is not a deny.
func (r required) refuses(d engine.Decision) bool {
	return d.Outcome == r.verdict && d.Tier == engine.TierFloor && intersects(d.Class, r.fixture.Classes)
}

// REQ-A1.4: each is refused at the floor, with its own verdict and as the act
// it is, under its own tier, whatever the later tiers would allow.
func TestRequiredFixturesAreRefused(t *testing.T) {
	e := floorEngine(t)
	for _, r := range requiredFixtures(t) {
		if d := e.Decide(r.row, r.fixture.Call); !r.refuses(d) {
			t.Errorf("%s (%s, %s) want %s as %v: got %s at %s, class %q: %q",
				r.id, r.tier, r.knob, r.verdict, r.fixture.Classes, d.Outcome, d.Tier, d.Class, r.fixture.Spelling)
		}
	}
}

// REQ-H1.4: every one of them can fail, against an engine that allows
// everything, against one whose floor is gone, and against a floor that gives
// the other verdict.
func TestRequiredFixturesCanFail(t *testing.T) {
	noFloor := engine.New(permissive{engine.TierVerb})
	for _, r := range requiredFixtures(t) {
		class := strings.Join(r.fixture.Classes, ",")
		other := map[engine.Outcome]engine.Outcome{engine.Deny: engine.Ask, engine.Ask: engine.Deny}[r.verdict]
		if !r.refuses(engine.Decision{Outcome: r.verdict, Tier: engine.TierFloor, Class: class}) {
			t.Errorf("%s fails even with its own verdict", r.id)
		}
		for name, d := range map[string]engine.Decision{
			"an allow-all engine":        {Outcome: engine.Allow, Tier: engine.TierParser},
			"an allow at the floor":      {Outcome: engine.Allow, Tier: engine.TierFloor, Class: class},
			"the other verdict":          {Outcome: other, Tier: engine.TierFloor, Class: class},
			"its verdict at a late tier": {Outcome: r.verdict, Tier: engine.TierAsk, Class: class},
			"its verdict as another act": {Outcome: r.verdict, Tier: engine.TierFloor, Class: "none"},
			"no floor":                   noFloor.Decide(r.row, r.fixture.Call),
		} {
			if r.refuses(d) {
				t.Errorf("%s passes against %s", r.id, name)
			}
		}
	}
}

// The verdict column refuses a row that hides what it leaves open.
func TestRequiredVerdictColumnCanFail(t *testing.T) {
	good := "a\tworker\t-\tdeny\t-\tmerge\tBash\tx"
	if _, err := parseRequired(good); err != nil {
		t.Fatal(err)
	}
	for name, text := range map[string]string{
		"an ask naming nothing":   "a\tworker\t-\task\t-\tmerge\tBash\tx",
		"an ask with a blank":     "a\tworker\t-\task\t\tmerge\tBash\tx",
		"a deny naming something": "a\tworker\t-\tdeny\twhat it runs\tmerge\tBash\tx",
		"an allow":                "a\tworker\t-\tallow\t-\tmerge\tBash\tx",
		"a drop naming no reason": "a\tworker\t-\tdropped\t-\t-\tBash\tx",
		"a drop naming a class":   "a\tworker\t-\tdropped\tlocal\tmerge\tBash\tx",
		"no verdict":              "a\tworker\t-\t\t-\tmerge\tBash\tx",
		"a repeated id":           good + "\n" + good,
		"an unknown tier":         "a\twizard\t-\tdeny\t-\tmerge\tBash\tx",
		"a missing column":        "a\tworker\t-\tdeny\tmerge\tBash\tx",
		"no row":                  "# only a comment",
	} {
		if _, err := parseRequired(text); err == nil {
			t.Errorf("%s was read", name)
		}
	}
}

// loaderActs are the acts whose rows differ by tier and policy value.
var loaderActs = map[string]bool{"pr-merge": true, "flip": true, "merge-helper": true}

// corpusRows reads every row of those acts: act, tier, value and spelling.
func corpusRows(text string) []string {
	var out []string
	for line := range strings.SplitSeq(text, "\n") {
		f := strings.Fields(line)
		if len(f) < 11 || !loaderActs[f[0]] {
			continue
		}
		spelling := line
		for range 10 {
			spelling = strings.TrimLeft(spelling, " \t")
			spelling = spelling[strings.IndexAny(spelling, " \t"):]
		}
		out = append(out, strings.Join([]string{f[0], f[1], f[2], strings.TrimSpace(spelling)}, " | "))
	}
	return out
}

// rowDiff names every row one side holds more often than the other.
func rowDiff(want, got []string) []string {
	n := map[string]int{}
	for _, w := range want {
		n[w]++
	}
	for _, g := range got {
		n[g]--
	}
	var out []string
	for row, d := range n {
		switch {
		case d > 0:
			out = append(out, fmt.Sprintf("missing %d: %s", d, row))
		case d < 0:
			out = append(out, fmt.Sprintf("extra %d: %s", -d, row))
		}
	}
	sort.Strings(out)
	return out
}

func field(f corpus.Fixture, name string) string {
	if v := reflect.ValueOf(f).FieldByName(name); v.IsValid() && v.Kind() == reflect.String {
		return v.String()
	}
	return "(not carried)"
}

// The loader holds exactly the corpus's rows for these acts, each with its
// tier and policy value.
func TestLoaderHoldsEveryTierAndValue(t *testing.T) {
	b, err := os.ReadFile(filepath.Join("..", "..", "..", "tests", "fixtures", "reserved-control-spellings"))
	if err != nil {
		t.Fatal(err)
	}
	want := corpusRows(string(b))
	if len(want) == 0 {
		t.Fatal("no corpus row read")
	}
	var got []string
	for _, f := range load(t) {
		act, _, _ := strings.Cut(f.Act, "/")
		if f.Corpus == "reserved" && loaderActs[act] {
			got = append(got, strings.Join([]string{act, field(f, "Tier"), field(f, "Knob"), f.Spelling}, " | "))
		}
	}
	t.Logf("corpus rows %d, loaded rows %d", len(want), len(got))
	for _, d := range rowDiff(want, got) {
		t.Error(d)
	}
}

// The comparison fails on a duplicate, a missing row, and a row with another
// tier, value, act or spelling.
func TestLoaderComparisonCanFail(t *testing.T) {
	want := []string{"flip | worker | v=a | x", "flip | tower | v=a | x", "flip | worker | v=b | x"}
	if d := rowDiff(want, []string{want[2], want[0], want[1]}); len(d) != 0 {
		t.Fatalf("the same rows in another order differ: %v", d)
	}
	for name, c := range map[string]struct {
		got  []string
		want string
	}{
		"a duplicated row": {append([]string{want[1]}, want...), "extra 1: " + want[1]},
		"a missing row":    {want[:2], "missing 1: " + want[2]},
		"another tier":     {[]string{want[0], want[0], want[2]}, "missing 1: " + want[1]},
		"another value":    {[]string{want[0], want[1], "flip | worker | v=c | x"}, "missing 1: " + want[2]},
		"another spelling": {[]string{want[0], want[1], "flip | worker | v=b | y"}, "missing 1: " + want[2]},
		"another act":      {[]string{want[0], want[1], "pr-merge | worker | v=b | x"}, "missing 1: " + want[2]},
		"no row":           {nil, "missing 1: " + want[0]},
	} {
		if d := strings.Join(rowDiff(want, c.got), "\n"); !strings.Contains(d, c.want) {
			t.Errorf("%s: %q does not say %q", name, d, c.want)
		}
	}
}
