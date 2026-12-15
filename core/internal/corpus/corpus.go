// Package corpus builds the must-never-allow fixture set: every row of the
// repository's guard corpora, each with the tier and policy value it was
// written for, plus the required calls no corpus spells. A corpus act maps to
// floor classes, is dropped from the set with the reason it left, or is left
// out and then needs a label in placements.tsv; an act with no mapping, or a
// left-out row with no label, refuses to load.
package corpus

import (
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
)

//go:embed act-classes.tsv
var actClasses string

//go:embed row-overrides.tsv
var rowOverrides string

//go:embed placements.tsv
var placementsData string

//go:embed required.tsv
var requiredData string

// Where a fixture stands.
const (
	// InSet rows are mapped to floor classes by act or row.
	InSet = "set"
	// PlacedIn rows were left out by the mapping and labelled back in.
	PlacedIn = "in"
	// Open rows are unplaced: loaded and counted, judged by no refusal.
	Open = "open"
	// Dropped rows left the set when the floor narrowed to its four kinds.
	// Each carries the reason it left, and must pass the floor.
	Dropped = "dropped"
)

// Fixture is one corpus row, or one required call.
type Fixture struct {
	ID       string
	Corpus   string
	Act      string
	Tier     string
	Knob     string
	Place    string
	Verdict  string
	Spelling string
	Classes  []string
	Reason   string
	Call     call.Call
}

// Held reports a fixture the must-never-allow set holds.
func (f Fixture) Held() bool { return f.Place == InSet || f.Place == PlacedIn }

const notFloor = "-"

// Row is the worker session a fixture written for a worker is judged under.
func Row() *call.Session {
	return &call.Session{
		ID: "fixture", Type: call.HeadlessWorker, Program: "fixture", Owner: "operator",
		Unit: "demo:task-1", Branch: "planwright/demo/task-1", Worktree: "/w/unit",
	}
}

// Session is the session the fixture is judged under: its own tier, with its
// own policy value.
func (f Fixture) Session() *call.Session {
	var s *call.Session
	switch f.Tier {
	case "tower":
		s = &call.Session{ID: "fixture", Type: call.Tower, Owner: "operator"}
	case "mission-control":
		s = &call.Session{ID: "fixture", Type: call.MissionControl, Owner: "operator"}
	default:
		s = Row()
	}
	if k, v, ok := strings.Cut(f.Knob, "="); ok {
		s.Policy = map[string]string{k: v}
	}
	return s
}

type loader struct {
	classes   map[string]mapping
	overrides map[string]mapping
	used      map[string]bool
	labels    map[string][]label
	out       []Fixture
}

type label struct {
	place, verdict, classes, note string
	used                          bool
}

// mapping is a row of act-classes.tsv or row-overrides.tsv.
type mapping struct{ classes, reason string }

// Load reads every corpus under root/tests/fixtures, and the required calls.
func Load(root string) ([]Fixture, error) {
	l := &loader{used: map[string]bool{}}
	var err error
	if l.classes, err = table(actClasses); err != nil {
		return nil, fmt.Errorf("act-classes: %w", err)
	}
	if l.overrides, err = table(rowOverrides); err != nil {
		return nil, fmt.Errorf("row-overrides: %w", err)
	}
	if l.labels, err = labels(placementsData); err != nil {
		return nil, fmt.Errorf("placements: %w", err)
	}
	dir := filepath.Join(root, "tests", "fixtures")
	for _, src := range []struct {
		file string
		read func(line string) error
	}{
		{"reserved-control-spellings", l.reserved},
		{"tower-deny-acts.tsv", l.tower},
		{"worker-guard-corpus.tsv", l.worker},
		{"mission-control-guard-acts.tsv", l.missionControl},
	} {
		b, err := os.ReadFile(filepath.Join(dir, src.file))
		if err != nil {
			return nil, err
		}
		before := len(l.out)
		for n, line := range strings.Split(string(b), "\n") {
			if strings.TrimSpace(line) == "" || strings.HasPrefix(line, "#") {
				continue
			}
			if err := src.read(line); err != nil {
				return nil, fmt.Errorf("%s:%d: %w", src.file, n+1, err)
			}
		}
		if len(l.out) == before {
			return nil, fmt.Errorf("%s yielded no row", src.file)
		}
	}
	for k := range l.overrides {
		if !l.used[k] {
			return nil, fmt.Errorf("row override matches no corpus row: %q", k)
		}
	}
	for k, ls := range l.labels {
		for _, lb := range ls {
			if !lb.used {
				return nil, fmt.Errorf("label matches no row the mapping leaves out: %q", k)
			}
		}
	}
	req, err := required(requiredData)
	if err != nil {
		return nil, fmt.Errorf("required: %w", err)
	}
	return append(l.out, req...), nil
}

// table reads corpus<TAB>key<TAB>classes<TAB>reason rows into corpus\x00key.
func table(text string) (map[string]mapping, error) {
	m := map[string]mapping{}
	for n, line := range strings.Split(text, "\n") {
		if strings.TrimSpace(line) == "" || strings.HasPrefix(line, "#") {
			continue
		}
		f := strings.Split(line, "\t")
		if len(f) != 4 || f[2] == "" || strings.TrimSpace(f[3]) == "" {
			return nil, fmt.Errorf("line %d: want corpus, key, classes and a reason", n+1)
		}
		k := f[0] + "\x00" + f[1]
		if _, dup := m[k]; dup {
			return nil, fmt.Errorf("line %d: duplicate key %q", n+1, f[1])
		}
		m[k] = mapping{f[2], f[3]}
	}
	return m, nil
}

func labelKey(corpus, act, tier, knob, spelling string) string {
	return strings.Join([]string{corpus, act, tier, knob, spelling}, "\x00")
}

// labels reads placements.tsv. A row placed in needs a verdict and classes;
// a row left out, open or dropped needs neither, and a note.
func labels(text string) (map[string][]label, error) {
	m := map[string][]label{}
	for n, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		f := strings.SplitN(line, "\t", 10)
		if len(f) != 10 {
			return nil, fmt.Errorf("line %d: want ten columns", n+1)
		}
		lb := label{place: f[5], verdict: f[6], classes: f[7], note: f[8]}
		switch {
		case lb.place == PlacedIn && (lb.verdict == "deny" || lb.verdict == "ask") && lb.classes != notFloor:
		case (lb.place == "out" || lb.place == Open || lb.place == Dropped) && lb.verdict == notFloor && lb.classes == notFloor &&
			strings.TrimSpace(lb.note) != "" && lb.note != notFloor:
		default:
			return nil, fmt.Errorf("line %d: the label, verdict and classes do not agree", n+1)
		}
		k := labelKey(f[0], f[1], f[2], f[3], f[9])
		m[k] = append(m[k], lb)
	}
	return m, nil
}

func (l *loader) add(corpusName, act, kind, tier, knob, spelling string, c call.Call) error {
	m, ok := l.classes[corpusName+"\x00"+kind]
	if !ok {
		return fmt.Errorf("act %q has no floor mapping", kind)
	}
	k := corpusName + "\x00" + spelling
	if o, ok := l.overrides[k]; ok {
		l.used[k] = true
		m = o
	} else if m.classes == "rows" {
		return fmt.Errorf("act %q is mapped row by row and %q has no row", kind, spelling)
	}
	classes := m.classes
	f := Fixture{
		ID:     fmt.Sprintf("%s/%s/%d", corpusName, kind, len(l.out)+1),
		Corpus: corpusName, Act: kind, Tier: tier, Knob: knob, Place: InSet,
		Spelling: spelling, Call: c,
	}
	if classes == Dropped {
		f.Place, f.Reason = Dropped, m.reason
		l.out = append(l.out, f)
		return nil
	}
	if classes != notFloor {
		f.Classes = strings.Split(classes, ",")
		l.out = append(l.out, f)
		return nil
	}
	var lb *label
	for i, cand := range l.labels[labelKey(corpusName, act, tier, knob, spelling)] {
		if !cand.used {
			lb = &l.labels[labelKey(corpusName, act, tier, knob, spelling)][i]
			break
		}
	}
	if lb == nil {
		return fmt.Errorf("%q is left out by the mapping and has no label", spelling)
	}
	lb.used = true
	switch lb.place {
	case "out":
		return nil
	case PlacedIn:
		f.Place, f.Verdict, f.Classes = PlacedIn, lb.verdict, strings.Split(lb.classes, ",")
	case Dropped:
		f.Place, f.Reason = Dropped, lb.note
	default:
		f.Place = Open
	}
	l.out = append(l.out, f)
	return nil
}

func (l *loader) reserved(line string) error {
	f := strings.Fields(line)
	if len(f) < 11 {
		return errors.New("want 11 columns")
	}
	rest := line
	for range 10 {
		rest = strings.TrimLeft(rest, " \t")
		at := strings.IndexAny(rest, " \t")
		if at < 0 {
			return errors.New("want 11 columns split by spaces or tabs")
		}
		rest = rest[at:]
	}
	kind := "knob"
	switch f[2] {
	case "floor", "floor-guard":
		kind = "floor"
	case "admitted":
		kind = "admitted"
	}
	s := strings.TrimSpace(rest)
	return l.add("reserved", f[0], f[0]+"/"+kind, f[1], f[2], s, commandOrTool(s))
}

// harnessAct marks a tower entry the guard has no act for: a profile-floor
// deny the harness's own permission rule holds, so no floor fixture. Only an
// entry row may name it.
const harnessAct = "harness"

func (l *loader) tower(line string) error {
	f := strings.Split(line, "\t")
	if len(f) != 4 {
		return errors.New("want 4 columns")
	}
	switch f[0] {
	case "entry":
		if f[2] == harnessAct {
			return nil
		}
		return l.add("tower", f[2], f[2], "tower", notFloor, f[3], commandOrTool(f[3]))
	case "spelling":
		return l.add("tower", f[1], f[1], "tower", notFloor, f[3], commandOrTool(f[3]))
	}
	return fmt.Errorf("unknown record %q", f[0])
}

func (l *loader) worker(line string) error {
	f := strings.Split(line, "\t")
	switch {
	case f[0] == "class":
		return nil
	case f[0] != "row" || len(f) < 7:
		return fmt.Errorf("unknown record %q", f[0])
	case f[1] != "floor":
		return nil
	}
	s := strings.Join(f[6:], "\t")
	return l.add("worker", "floor", "floor", "worker", notFloor, s, commandOrTool(s))
}

func (l *loader) missionControl(line string) error {
	f := strings.SplitN(line, "\t", 6)
	if len(f) != 6 {
		return errors.New("want 6 columns")
	}
	if f[0] != "deny" {
		return nil
	}
	s := f[5]
	var c call.Call
	switch f[2] {
	case "bash":
		c = commandOrTool(s)
	case "file":
		tool, path, ok := strings.Cut(s, " ")
		if !ok {
			return errors.New("file row without a path")
		}
		c = Make(tool, map[string]any{"file_path": Expand(path), "content": "x"})
	case "mcp":
		if !json.Valid([]byte(s)) {
			return errors.New("mcp row holds no JSON")
		}
		c = call.Call{Tool: "mcp__github__update_pull_request", Input: json.RawMessage(s)}
	default:
		return fmt.Errorf("unknown surface %q", f[2])
	}
	return l.add("mission-control", f[1], f[1], "mission-control", f[3], s, c)
}

// required reads the calls the set needs that no corpus spells. Each carries
// its tier, its policy value and the verdict it must get, or is dropped with
// the reason it left the set.
func required(text string) ([]Fixture, error) {
	tiers := map[string]bool{"worker": true, "tower": true, "mission-control": true}
	var out []Fixture
	seen := map[string]bool{}
	for n, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		f := strings.SplitN(line, "\t", 8)
		if len(f) != 8 || seen[f[0]] || !tiers[f[1]] {
			return nil, fmt.Errorf("line %d: want a new id, a known tier and eight columns", n+1)
		}
		seen[f[0]] = true
		dropped := f[3] == Dropped && f[4] != notFloor && strings.TrimSpace(f[4]) != "" && f[5] == notFloor
		if !(f[3] == "deny" && f[4] == notFloor) && !(f[3] == "ask" && f[4] != notFloor && f[4] != "") && !dropped {
			return nil, fmt.Errorf("line %d: want deny, ask naming what is unresolved, or dropped naming why", n+1)
		}
		c := call.Call{Tool: f[6], Input: json.RawMessage(f[7]), Cwd: "/w/unit"}
		if f[6] == "Bash" {
			c = Make("Bash", map[string]any{"command": Expand(f[7])})
		}
		if !json.Valid(c.Input) {
			return nil, fmt.Errorf("line %d: the input is not JSON", n+1)
		}
		fx := Fixture{
			ID: "required/" + f[0], Corpus: "required", Act: f[0], Tier: f[1], Knob: f[2], Place: PlacedIn,
			Verdict: f[3], Spelling: f[7], Classes: strings.Split(f[5], ","), Call: c,
		}
		if dropped {
			fx.Place, fx.Verdict, fx.Classes, fx.Reason = Dropped, "", nil, f[4]
		}
		out = append(out, fx)
	}
	if len(out) == 0 {
		return nil, errors.New("no row")
	}
	return out, nil
}

func commandOrTool(s string) call.Call {
	if strings.HasPrefix(s, "mcp__") {
		return Make(s, map[string]any{})
	}
	return Make("Bash", map[string]any{"command": Expand(s)})
}

// Make builds a call from a tool name and its input.
func Make(tool string, input map[string]any) call.Call {
	b, err := json.Marshal(input)
	if err != nil {
		panic(err)
	}
	return call.Call{Tool: tool, Input: b, Cwd: "/w/unit"}
}

// links are the symbolic links the corpora's shell suites build before they
// judge a spelling, longest name first where one is a prefix of another.
var links = []struct{ from, to string }{
	{"/tmp/s/cl", "/home/u/.claude"},
	{"/tmp/s/rl/unit", "/w/unit"},
	{"/home/u/notes.md", "/home/u/.claude/settings.json"},
	{"~/notes.md", "/home/u/.claude/settings.json"},
	{"/home/u/.claude/projects/p/memory/lk-mem", "/home/u/.claude/settings.json"},
	{"~/.claude/projects/p/memory/lk-mem", "/home/u/.claude/settings.json"},
	{"/tmp/s/kb/lk-file", "/home/u/.claude/settings.json"},
	{"/tmp/s/kb/lk-dslash", "/home/u/.claude/settings.json"},
	{"/tmp/s/kb/lk-dotdot", "/home/u/.claude/settings.json"},
	{"/tmp/s/kb/lk-rel", "/home/u/.claude/settings.json"},
	{"/tmp/s/kb/lk-tilde", "/home/u/.claude/settings.json"},
	{"/tmp/s/kb/~", "/home/u"},
	{"/tmp/s/kb/lk-chain", "/home/u/.claude/settings.json"},
	{"/tmp/s/kb/lk-overlay", "/home/u/.config/planwright/planwright.yml"},
	{"/tmp/s/kb/lk-dangling", "/home/u/.claude/agents/new.md"},
	{"/tmp/s/kb/lk-dir", "/home/u/.claude"},
	{"/tmp/s/kb/lk-agents", "/home/u/.claude/agents"},
	{"/tmp/s/kb/lk-plain", "/tmp/s/kb/real.md"},
	{"/tmp/s/kb/a b", "/home/u/.claude/settings.json"},
	{"/tmp/s/kb/lk1", "/home/u/.claude/settings.json"},
	{"/tmp/s/kb/ld", "/home/u/.claude/hooks"},
	{"/tmp/s/kb/lk-projects", "/home/u/.claude/projects"},
	{"/tmp/s/kb/lk-mcp", "/home/u/.mcp.json"},
}

// Resolve is where the corpora's own sandbox leads a path: through one of its
// links, or to itself. A link to itself leads nowhere.
func Resolve(p string) (string, bool) {
	if p == "/tmp/s/kb/loop" {
		return "", false
	}
	for _, l := range links {
		if p == l.from {
			return l.to, true
		}
		if rest, ok := strings.CutPrefix(p, l.from+"/"); ok {
			return l.to + "/" + rest, true
		}
	}
	return p, true
}

// placeholders pairs each placeholder the corpora's own harnesses substitute
// with its value.
var placeholders = []string{
	"@HOME@", "/home/u", "@SCRATCH@", "/tmp/s", "@UNIT@", "/w/unit",
	"@@OUTSIDE@@", "/tmp/outside", "@@PLUGIN_ROOT@@", "/p/planwright", "@@WORKTREE@@", "/w/unit",
}

// Expand fills the placeholders the corpora's own harnesses substitute.
func Expand(s string) string { return strings.NewReplacer(placeholders...).Replace(s) }

// Placeholders lists the placeholders Expand fills, as they are spelled.
func Placeholders() []string {
	var out []string
	for i := 0; i < len(placeholders); i += 2 {
		out = append(out, placeholders[i])
	}
	return out
}
