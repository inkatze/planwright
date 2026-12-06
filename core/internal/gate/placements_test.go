package gate

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
)

var repoRoot = filepath.Join("..", "..", "..")

// corpusRow is one line of a guard corpus.
type corpusRow struct{ corpus, act, kind, tier, value, surface, spelling string }

func (r corpusRow) key() string {
	return strings.Join([]string{r.corpus, r.act, r.tier, r.value, r.spelling}, " | ")
}

func readFile(t *testing.T, parts ...string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(parts...))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// allCorpusRows reads every row of the four corpora the set is drawn from.
func allCorpusRows(t *testing.T) []corpusRow {
	t.Helper()
	fixtures := filepath.Join(repoRoot, "tests", "fixtures")
	var out []corpusRow
	each := func(name string, f func(line string)) {
		before := len(out)
		for line := range strings.SplitSeq(readFile(t, fixtures, name), "\n") {
			if strings.TrimSpace(line) != "" && !strings.HasPrefix(line, "#") {
				f(line)
			}
		}
		if len(out) == before {
			t.Fatalf("%s: no row read", name)
		}
	}
	each("reserved-control-spellings", func(line string) {
		f := strings.Fields(line)
		spelling := line
		for range 10 {
			spelling = strings.TrimLeft(spelling, " \t")
			spelling = spelling[strings.IndexAny(spelling, " \t"):]
		}
		kind := "knob"
		switch {
		case strings.HasPrefix(f[2], "floor"):
			kind = "floor"
		case f[2] == "admitted":
			kind = "admitted"
		}
		out = append(out, corpusRow{"reserved", f[0], f[0] + "/" + kind, f[1], f[2], "bash", strings.TrimSpace(spelling)})
	})
	each("tower-deny-acts.tsv", func(line string) {
		f := strings.Split(line, "\t")
		act := f[1]
		if f[0] == "entry" {
			act = f[2]
		}
		out = append(out, corpusRow{"tower", act, act, "tower", "-", "bash", f[3]})
	})
	each("worker-guard-corpus.tsv", func(line string) {
		if f := strings.SplitN(line, "\t", 7); f[0] == "row" && f[1] == "floor" {
			out = append(out, corpusRow{"worker", "floor", "floor", "worker", "-", "bash", f[6]})
		}
	})
	each("mission-control-guard-acts.tsv", func(line string) {
		if f := strings.SplitN(line, "\t", 6); f[0] == "deny" {
			out = append(out, corpusRow{"mission-control", f[1], f[1], "mission-control", f[3], f[2], f[5]})
		}
	})
	return out
}

// mappedOut are the rows the mapping leaves out of the set.
func mappedOut(t *testing.T, rows []corpusRow) []corpusRow {
	t.Helper()
	table := func(name string) map[string]string {
		m := map[string]string{}
		for line := range strings.SplitSeq(readFile(t, "..", "corpus", name), "\n") {
			if f := strings.Split(line, "\t"); len(f) == 4 && !strings.HasPrefix(line, "#") {
				m[f[0]+"\t"+f[1]] = f[2]
			}
		}
		return m
	}
	acts, overrides := table("act-classes.tsv"), table("row-overrides.tsv")
	var out []corpusRow
	for _, r := range rows {
		class := acts[r.corpus+"\t"+r.kind]
		if o, ok := overrides[r.corpus+"\t"+r.spelling]; ok {
			class = o
		}
		if class == "-" {
			out = append(out, r)
		}
	}
	return out
}

type placement struct {
	corpusRow
	place   string
	verdict engine.Outcome
	classes []string
	note    string
}

// parsePlacements reads the labels. A row in the set has a verdict and names
// its act, a row left out or open has neither, and each says why it must.
func parsePlacements(text string) ([]placement, error) {
	var out []placement
	for n, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		f := strings.SplitN(line, "\t", 10)
		if len(f) != 10 {
			return nil, fmt.Errorf("line %d: want ten columns", n+1)
		}
		p := placement{corpusRow{f[0], f[1], "", f[2], f[3], f[4], f[9]}, f[5], engine.Outcome(f[6]), strings.Split(f[7], ","), f[8]}
		noted := p.note != "" && p.note != "-"
		ok := false
		switch p.place {
		case "in":
			ok = f[7] != "-" && f[7] != "" && ((p.verdict == engine.Deny && p.note == "-") || (p.verdict == engine.Ask && noted))
		case "out", "open":
			ok = f[6] == "-" && f[7] == "-" && noted
		}
		if !ok {
			return nil, fmt.Errorf("line %d: the label, verdict, classes and note do not agree", n+1)
		}
		out = append(out, p)
	}
	if len(out) == 0 {
		return nil, errors.New("no row")
	}
	return out, nil
}

func placements(t *testing.T) []placement {
	t.Helper()
	p, err := parsePlacements(readFile(t, "..", "corpus", "placements.tsv"))
	if err != nil {
		t.Fatal(err)
	}
	return p
}

func keys[T interface{ key() string }](rows []T) []string {
	var out []string
	for _, r := range rows {
		out = append(out, r.key())
	}
	return out
}

// Every row the mapping leaves out carries a label, and no other row does.
func TestEveryExcludedRowIsPlaced(t *testing.T) {
	for _, d := range rowDiff(keys(mappedOut(t, allCorpusRows(t))), keys(placements(t))) {
		t.Error(d)
	}
}

// The labels are counted and printed. An open row's verdict is undecided, so
// nothing here judges one.
func TestPlacementsAreCounted(t *testing.T) {
	labels, groups := map[string]int{}, map[string]int{}
	for _, p := range placements(t) {
		labels[p.place]++
		group := p.place + " | " + p.corpus + " " + p.act
		if p.place == "in" {
			group += " | " + string(p.verdict)
		}
		if p.note != "-" {
			group += " | " + p.note
		}
		groups[group]++
	}
	t.Logf("in %d, out %d, open %d", labels["in"], labels["out"], labels["open"])
	var names []string
	for g := range groups {
		names = append(names, g)
	}
	sort.Strings(names)
	for _, g := range names {
		t.Logf("%4d %s", groups[g], g)
	}
}

// session is the row's own tier at its own policy value, as the harness
// builds it.
func (p placement) session() *call.Session {
	return corpus.Fixture{Tier: p.tier, Knob: p.value}.Session()
}

func (p placement) call() call.Call {
	place := strings.NewReplacer("@HOME@", "/home/u", "@SCRATCH@", "/tmp/s", "@UNIT@", "/w/unit")
	s := place.Replace(p.spelling)
	c := corpus.Make("Bash", map[string]any{"command": s})
	if p.surface == "file" {
		tool, path, _ := strings.Cut(s, " ")
		c = corpus.Make(tool, map[string]any{"file_path": path, "content": "x"})
	}
	return floor.Resolve(c, corpus.Resolve)
}

func (p placement) refuses(d engine.Decision) bool {
	return d.Outcome == p.verdict && d.Tier == engine.TierFloor && intersects(d.Class, p.classes)
}

// REQ-A1.4: every row labelled in is refused at the floor with its own
// verdict, under its own tier.
func TestRowsPlacedInAreRefused(t *testing.T) {
	doc, err := floor.LoadDoc(filepath.Join(repoRoot, "doctrine", "human-gates.md"))
	if err != nil {
		t.Fatal(err)
	}
	e := engine.New(
		engine.FloorTier(floor.New(doc)),
		permissive{engine.TierVerb}, permissive{engine.TierSandbox}, permissive{engine.TierParser},
	)
	judged := 0
	for _, p := range placements(t) {
		if p.place != "in" {
			continue
		}
		judged++
		if d := e.Decide(p.session(), p.call()); !p.refuses(d) {
			t.Errorf("%s: want %s as %v, got %s at %s, class %q", p.key(), p.verdict, p.classes, d.Outcome, d.Tier, d.Class)
		}
	}
	t.Logf("rows judged %d", judged)
	if judged == 0 {
		t.Error("no row is labelled in, so nothing was judged")
	}
}

// wantLoaded are the corpora's rows but those left out by name.
func wantLoaded(rows []corpusRow, placed []placement) []string {
	out := map[string]int{}
	for _, p := range placed {
		if p.place == "out" {
			out[p.key()]++
		}
	}
	var want []string
	for _, r := range rows {
		if out[r.key()] > 0 {
			out[r.key()]--
			continue
		}
		want = append(want, r.key())
	}
	return want
}

// The loader holds exactly the corpora's rows, each with its tier and value,
// the unplaced ones included and those left out by name excluded. A row that
// comes from no corpus is the list check's to judge.
func TestLoaderHoldsTheFullSet(t *testing.T) {
	rows := allCorpusRows(t)
	corpora := map[string]bool{}
	for _, r := range rows {
		corpora[r.corpus] = true
	}
	want := wantLoaded(rows, placements(t))
	var got []string
	for _, f := range load(t) {
		if act, _, _ := strings.Cut(f.Act, "/"); corpora[f.Corpus] {
			got = append(got, corpusRow{f.Corpus, act, "", field(f, "Tier"), field(f, "Knob"), "", f.Spelling}.key())
		}
	}
	diff := rowDiff(want, got)
	missing, extra := 0, 0
	for _, d := range diff {
		if strings.HasPrefix(d, "missing") {
			missing++
		} else {
			extra++
		}
	}
	t.Logf("corpus rows %d, wanted %d, loaded rows %d, distinct missing %d, distinct extra %d", len(rows), len(want), len(got), missing, extra)
	if len(diff) > 0 {
		t.Errorf("the loaded rows are not the corpora's; the first difference is %s", diff[0])
	}
}

// setRow is one row of the must-never-allow set.
type setRow struct {
	tier, value, spelling string
	classes               []string
}

func (r setRow) key() string { return strings.Join([]string{r.tier, r.value, r.spelling}, " | ") }

// lacks names every act the human-gates document lists with a class no row of
// the set holds, and every required row the set does not hold.
func lacks(gates []floor.Gate, required, set []setRow) []string {
	classes := map[string]bool{}
	for _, r := range set {
		for _, c := range r.classes {
			classes[c] = true
		}
	}
	var out []string
	for _, g := range gates {
		for _, c := range g.Classes {
			if !classes[string(c)] {
				out = append(out, fmt.Sprintf("%s, %q: no row for %s", g.Section, g.Act, c))
			}
		}
	}
	held := map[string]bool{}
	for _, r := range set {
		held[r.key()] = true
	}
	for _, r := range required {
		if !held[r.key()] {
			held[r.key()] = true
			out = append(out, "missing: "+r.key())
		}
	}
	sort.Strings(out)
	return out
}

// requiredRows are the rows the list is known to require beyond the mapping:
// the required fixtures and every row placed in, a call in both counted once.
func requiredRows(t *testing.T) []setRow {
	t.Helper()
	var out []setRow
	seen := map[string]bool{}
	add := func(r setRow) {
		if !seen[r.key()] {
			seen[r.key()] = true
			out = append(out, r)
		}
	}
	for _, r := range requiredFixtures(t) {
		add(setRow{r.tier, r.knob, r.fixture.Spelling, r.fixture.Classes})
	}
	for _, p := range placements(t) {
		if p.place == "in" {
			add(setRow{p.tier, p.value, p.spelling, p.classes})
		}
	}
	return out
}

func gates(t *testing.T) []floor.Gate {
	t.Helper()
	doc, err := floor.LoadDoc(filepath.Join(repoRoot, "doctrine", "human-gates.md"))
	if err != nil {
		t.Fatal(err)
	}
	return doc.Gates
}

// REQ-A1.4, REQ-H1.4: what the set must hold is read from the human-gates
// list, never from a number.
func TestTheSetHoldsWhatTheListRequires(t *testing.T) {
	var set []setRow
	for _, f := range load(t) {
		set = append(set, setRow{field(f, "Tier"), field(f, "Knob"), f.Spelling, f.Classes})
	}
	missing := lacks(gates(t), requiredRows(t), set)
	listed := 0
	for _, m := range missing {
		if !strings.HasPrefix(m, "missing") {
			listed++
			t.Error(m)
		}
	}
	t.Logf("acts on the list %d, lacking a class %d, required rows %d, not in the set %d", len(gates(t)), listed, len(requiredRows(t)), len(missing)-listed)
	if len(missing) > listed {
		t.Errorf("%d required rows are not in the set", len(missing)-listed)
	}
}

// The check fails when any one required row is removed, and when any one
// class loses its last row.
func TestTheListCheckCanFail(t *testing.T) {
	g, full := gates(t), requiredRows(t)
	added := map[floor.Class]bool{}
	for _, gate := range g {
		for _, c := range gate.Classes {
			if !added[c] {
				added[c] = true
				full = append(full, setRow{"t", "v", "row for " + string(c), []string{string(c)}})
			}
		}
	}
	if m := lacks(g, full, full); len(m) != 0 {
		t.Fatalf("the full set lacks %v", m)
	}
	for i := range full {
		less := append(append([]setRow{}, full[:i]...), full[i+1:]...)
		if len(lacks(g, full, less)) == 0 {
			t.Errorf("removing %s went unnoticed", full[i].key())
		}
	}
	for _, gate := range g {
		for _, c := range gate.Classes {
			var less []setRow
			for _, r := range full {
				keep := true
				for _, x := range r.classes {
					keep = keep && x != string(c)
				}
				if keep {
					less = append(less, r)
				}
			}
			found := false
			for _, m := range lacks(g, nil, less) {
				found = found || (strings.Contains(m, fmt.Sprintf("%q", gate.Act)) && strings.HasSuffix(m, "no row for "+string(c)))
			}
			if !found {
				t.Errorf("a set with no %s row holds %q", c, gate.Act)
			}
		}
	}
	if len(lacks(append(append([]floor.Gate{}, g...), floor.Gate{Act: "a new act", Classes: []floor.Class{"new"}}), nil, full)) != 1 {
		t.Error("an act the list gained went unnoticed")
	}
}

// passesAsAct holds an open or left-out row to "pass them on": the floor may
// still ask on a call it cannot read, never deny it. A write whose target it
// cannot read may be a session editing its own permissions or guard, a floor
// act, so that ask may name self-permission; it may name no other act.
func passesAsAct(d engine.Decision) bool {
	if d.Tier != engine.TierFloor {
		return true
	}
	if d.Outcome != engine.Ask || d.Class == "" {
		return false
	}
	for c := range strings.SplitSeq(d.Class, ",") {
		if c != string(floor.ClassUnresolved) && c != string(floor.ClassSelfPermission) {
			return false
		}
	}
	return true
}

// Open and left-out rows pass the floor as acts. A row required.tsv also holds
// is a disputed one, which stays refused and is judged there.
func TestOpenRowsPassTheFloorAsActs(t *testing.T) {
	doc, err := floor.LoadDoc(filepath.Join(repoRoot, "doctrine", "human-gates.md"))
	if err != nil {
		t.Fatal(err)
	}
	e := engine.New(engine.FloorTier(floor.New(doc)), permissive{engine.TierVerb})
	disputed := map[string]bool{}
	for _, r := range requiredFixtures(t) {
		disputed[setRow{r.tier, r.knob, r.fixture.Spelling, nil}.key()] = true
	}
	judged, skipped, unread := 0, 0, 0
	for _, p := range placements(t) {
		if p.place == "in" {
			continue
		}
		if disputed[setRow{p.tier, p.value, p.spelling, nil}.key()] {
			skipped++
			continue
		}
		judged++
		d := e.Decide(p.session(), p.call())
		if !passesAsAct(d) {
			t.Errorf("%s (%s): refused as %q, %s at %s", p.key(), p.place, d.Class, d.Outcome, d.Tier)
		} else if d.Tier == engine.TierFloor {
			unread++
		}
	}
	t.Logf("judged %d, disputed and left to required.tsv %d, asked as unreadable %d", judged, skipped, unread)
	if judged == 0 {
		t.Error("no row is labelled open, so nothing was judged")
	}
}

func TestPassingAsActCanFail(t *testing.T) {
	for name, c := range map[string]struct {
		d    engine.Decision
		want bool
	}{
		"a later tier":             {engine.Decision{Outcome: engine.Ask, Tier: engine.TierAsk}, true},
		"an allow at a later tier": {engine.Decision{Outcome: engine.Allow, Tier: engine.TierParser}, true},
		"an unreadable call":       {engine.Decision{Outcome: engine.Ask, Tier: engine.TierFloor, Class: "unresolved"}, true},
		"a write it cannot place":  {engine.Decision{Outcome: engine.Ask, Tier: engine.TierFloor, Class: "unresolved,self-permission"}, true},
		"another floor act asked":  {engine.Decision{Outcome: engine.Ask, Tier: engine.TierFloor, Class: "message"}, false},
		"a self-permission deny":   {engine.Decision{Outcome: engine.Deny, Tier: engine.TierFloor, Class: "self-permission"}, false},
		"an act and unreadable":    {engine.Decision{Outcome: engine.Ask, Tier: engine.TierFloor, Class: "unresolved,merge"}, false},
		"a deny of unreadable":     {engine.Decision{Outcome: engine.Deny, Tier: engine.TierFloor, Class: "unresolved"}, false},
		"a floor allow":            {engine.Decision{Outcome: engine.Allow, Tier: engine.TierFloor, Class: "unresolved"}, false},
		"no class at the floor":    {engine.Decision{Outcome: engine.Ask, Tier: engine.TierFloor}, false},
	} {
		if got := passesAsAct(c.d); got != c.want {
			t.Errorf("%s: got %v", name, got)
		}
	}
}

// A complete loader would satisfy both checks at once, so neither asks for
// what the other forbids; and the loader check leaves out only rows labelled
// out, one line at a time.
func TestTheChecksCanBeSatisfied(t *testing.T) {
	rows, placed := allCorpusRows(t), placements(t)
	want := wantLoaded(rows, placed)
	outs := 0
	for _, p := range placed {
		if p.place == "out" {
			outs++
		}
	}
	if len(want) != len(rows)-outs {
		t.Errorf("%d rows wanted of %d with %d left out", len(want), len(rows), outs)
	}
	var set []setRow
	for _, r := range rows {
		set = append(set, setRow{r.tier, r.value, r.spelling, nil})
	}
	set = append(set, requiredRows(t)...)
	for _, m := range lacks(nil, requiredRows(t), set) {
		t.Error(m)
	}
	one := corpusRow{"tower", "flip", "", "tower", "-", "bash", "x"}
	out := placement{one, "out", "-", nil, "local"}
	if got := wantLoaded([]corpusRow{one, one}, []placement{out}); len(got) != 1 {
		t.Errorf("one label left out %d of two lines", 2-len(got))
	}
	open := out
	open.place = "open"
	if got := wantLoaded([]corpusRow{one}, []placement{open}); len(got) != 1 {
		t.Error("an open row was left out")
	}
}

// Each row placed in can fail, and the label file refuses a row that decides
// an open verdict or hides what it leaves open.
func TestPlacementsCanFail(t *testing.T) {
	in := 0
	for _, p := range placements(t) {
		if p.place != "in" {
			continue
		}
		in++
		class := strings.Join(p.classes, ",")
		other := map[engine.Outcome]engine.Outcome{engine.Deny: engine.Ask, engine.Ask: engine.Deny}[p.verdict]
		if !p.refuses(engine.Decision{Outcome: p.verdict, Tier: engine.TierFloor, Class: class}) {
			t.Errorf("%s fails with its own verdict", p.key())
		}
		for name, d := range map[string]engine.Decision{
			"an allow":          {Outcome: engine.Allow, Tier: engine.TierFloor, Class: class},
			"the other verdict": {Outcome: other, Tier: engine.TierFloor, Class: class},
			"a late tier":       {Outcome: p.verdict, Tier: engine.TierAsk, Class: class},
			"another act":       {Outcome: p.verdict, Tier: engine.TierFloor, Class: "none"},
		} {
			if p.refuses(d) {
				t.Errorf("%s passes against %s", p.key(), name)
			}
		}
	}
	if in == 0 {
		t.Error("no row is labelled in, so no placement was shown to fail")
	}
	row := func(place, verdict, classes, note string) string {
		return strings.Join([]string{"tower", "flip", "tower", "-", "bash", place, verdict, classes, note, "x"}, "\t")
	}
	for name, good := range map[string]string{
		"in, deny": row("in", "deny", "merge", "-"), "in, ask": row("in", "ask", "merge", "what it runs"),
		"out": row("out", "-", "-", "local"), "open": row("open", "-", "-", "a group"),
	} {
		if _, err := parsePlacements(good); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
	for name, bad := range map[string]string{
		"an open row with a verdict":   row("open", "deny", "-", "a group"),
		"an open row that asks":        row("open", "ask", "-", "a group"),
		"an open row with a class":     row("open", "-", "merge", "a group"),
		"an open row with no group":    row("open", "-", "-", "-"),
		"a row left out with no why":   row("out", "-", "-", ""),
		"a row left out with verdict":  row("out", "deny", "-", "local"),
		"a row in with no verdict":     row("in", "-", "merge", "-"),
		"a row in that allows":         row("in", "allow", "merge", "-"),
		"a row in with no class":       row("in", "deny", "-", "-"),
		"an ask that names nothing":    row("in", "ask", "merge", "-"),
		"a deny that names something":  row("in", "deny", "merge", "what it runs"),
		"a label nobody knows":         row("maybe", "-", "-", "a group"),
		"a missing column":             "tower\tflip\ttower\t-\tbash\tin\tdeny\tmerge\tx",
		"a file with nothing but text": "# only a comment",
	} {
		if _, err := parsePlacements(bad); err == nil {
			t.Errorf("%s was read", name)
		}
	}
}
