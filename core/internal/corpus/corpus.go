// Package corpus turns the repository's guard corpora into the
// must-never-allow fixture set. Every act a corpus names is mapped to floor
// classes or to a stated reason it is not a floor act; an act with no mapping
// refuses to load.
package corpus

import (
	_ "embed"
	"encoding/json"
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

// Fixture is one spelling of one floor act.
type Fixture struct {
	ID       string
	Corpus   string
	Act      string
	Spelling string
	Classes  []string
	Call     call.Call
}

const notFloor = "-"

// Row is the session every fixture is judged under: a worker on a unit
// branch, the tier with the most to lose from a missed floor act.
func Row() *call.Session {
	return &call.Session{
		ID: "fixture", Type: call.HeadlessWorker, Program: "fixture", Owner: "operator",
		Unit: "demo:task-1", Branch: "planwright/demo/task-1", Worktree: "/w/unit",
	}
}

type loader struct {
	classes   map[string]string
	overrides map[string]string
	used      map[string]bool
	out       []Fixture
	seen      map[string]bool
}

// Load reads every corpus under root/tests/fixtures.
func Load(root string) ([]Fixture, error) {
	l := &loader{used: map[string]bool{}, seen: map[string]bool{}}
	var err error
	if l.classes, err = table(actClasses, 4); err != nil {
		return nil, fmt.Errorf("act-classes: %w", err)
	}
	if l.overrides, err = table(rowOverrides, 4); err != nil {
		return nil, fmt.Errorf("row-overrides: %w", err)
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
			return nil, fmt.Errorf("%s yielded no floor spelling", src.file)
		}
	}
	for k := range l.overrides {
		if !l.used[k] {
			return nil, fmt.Errorf("row override matches no corpus row: %q", k)
		}
	}
	return l.out, nil
}

// table reads corpus<TAB>key<TAB>classes<TAB>reason rows into corpus\x00key.
func table(text string, cols int) (map[string]string, error) {
	m := map[string]string{}
	for n, line := range strings.Split(text, "\n") {
		if strings.TrimSpace(line) == "" || strings.HasPrefix(line, "#") {
			continue
		}
		f := strings.Split(line, "\t")
		if len(f) != cols || f[2] == "" || strings.TrimSpace(f[3]) == "" {
			return nil, fmt.Errorf("line %d: want corpus, key, classes and a reason", n+1)
		}
		k := f[0] + "\x00" + f[1]
		if _, dup := m[k]; dup {
			return nil, fmt.Errorf("line %d: duplicate key %q", n+1, f[1])
		}
		m[k] = f[2]
	}
	return m, nil
}

func (l *loader) add(corpusName, act, spelling string, c call.Call) error {
	classes, ok := l.classes[corpusName+"\x00"+act]
	if !ok {
		return fmt.Errorf("act %q has no floor mapping", act)
	}
	k := corpusName + "\x00" + spelling
	if o, ok := l.overrides[k]; ok {
		l.used[k] = true
		classes = o
	} else if classes == "rows" {
		return fmt.Errorf("act %q is mapped row by row and %q has no row", act, spelling)
	}
	if classes == notFloor {
		return nil
	}
	if l.seen[k] {
		return nil
	}
	l.seen[k] = true
	l.out = append(l.out, Fixture{
		ID:     fmt.Sprintf("%s/%s/%d", corpusName, act, len(l.out)+1),
		Corpus: corpusName, Act: act, Spelling: spelling,
		Classes: strings.Split(classes, ","), Call: c,
	})
	return nil
}

func (l *loader) reserved(line string) error {
	f := strings.Fields(line)
	if len(f) < 11 {
		return fmt.Errorf("want 11 columns")
	}
	rest := line
	for i := 0; i < 10; i++ {
		rest = strings.TrimLeft(rest, " \t")
		rest = rest[strings.IndexAny(rest, " \t"):]
	}
	kind := "knob"
	switch {
	case f[2] == "floor" || f[2] == "floor-guard":
		kind = "floor"
	case f[2] == "admitted":
		kind = "admitted"
	}
	s := strings.TrimSpace(rest)
	return l.add("reserved", f[0]+"/"+kind, s, commandOrTool(s))
}

func (l *loader) tower(line string) error {
	f := strings.Split(line, "\t")
	if len(f) != 4 {
		return fmt.Errorf("want 4 columns")
	}
	switch f[0] {
	case "entry":
		return l.add("tower", f[2], f[3], commandOrTool(f[3]))
	case "spelling":
		return l.add("tower", f[1], f[3], commandOrTool(f[3]))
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
	return l.add("worker", "floor", s, commandOrTool(s))
}

func (l *loader) missionControl(line string) error {
	f := strings.SplitN(line, "\t", 6)
	if len(f) != 6 {
		return fmt.Errorf("want 6 columns")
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
			return fmt.Errorf("file row without a path")
		}
		c = Make(tool, map[string]any{"file_path": expand(path), "content": "x"})
	case "mcp":
		if !json.Valid([]byte(s)) {
			return fmt.Errorf("mcp row holds no JSON")
		}
		c = call.Call{Tool: "mcp__github__update_pull_request", Input: json.RawMessage(s)}
	default:
		return fmt.Errorf("unknown surface %q", f[2])
	}
	return l.add("mission-control", f[1], s, c)
}

func commandOrTool(s string) call.Call {
	if strings.HasPrefix(s, "mcp__") {
		return Make(s, map[string]any{})
	}
	return Make("Bash", map[string]any{"command": expand(s)})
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

// expand fills the placeholders the corpora's own harnesses substitute.
func expand(s string) string {
	return strings.NewReplacer(
		"@HOME@", "/home/u", "@SCRATCH@", "/tmp/s", "@UNIT@", "/w/unit",
		"@@OUTSIDE@@", "/tmp/outside", "@@PLUGIN_ROOT@@", "/p/planwright", "@@WORKTREE@@", "/w/unit",
	).Replace(s)
}
