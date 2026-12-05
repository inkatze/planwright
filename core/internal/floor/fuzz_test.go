package floor

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
)

// seedCalls adds every call of the must-never-allow corpora.
func seedCalls(f *testing.F, add func(c call.Call)) {
	f.Helper()
	fixtures, err := corpus.Load(filepath.Join("..", "..", ".."))
	if err != nil {
		f.Fatal(err)
	}
	for _, x := range fixtures {
		add(x.Call)
	}
}

func checkHits(t *testing.T, fl *Floor, c call.Call) {
	t.Helper()
	got := fl.Classify(row, c)
	for _, h := range got {
		if h.Class == "" || h.Reason == "" {
			t.Fatalf("%s %s: hit %+v", c.Tool, c.Input, h)
		}
	}
	if again := fl.Classify(row, c); !reflect.DeepEqual(got, again) {
		t.Fatalf("%s %s: classified %v, then %v", c.Tool, c.Input, got, again)
	}
	// WriteTargets reads the same input; the call holds it to not panicking.
	WriteTargets(c)
}

// FuzzClassifyCommand reads arbitrary shell text: the floor never panics,
// every hit names its class and reason, and the same call gets the same hits.
func FuzzClassifyCommand(f *testing.F) {
	fl := New(mustDoc(f))
	seedCalls(f, func(c call.Call) {
		var in struct {
			Command string `json:"command"`
		}
		if c.Tool == "Bash" && json.Unmarshal(c.Input, &in) == nil {
			f.Add(in.Command)
		}
	})
	f.Fuzz(func(t *testing.T, command string) {
		in, err := json.Marshal(map[string]string{"command": command})
		if err != nil {
			t.Fatal(err)
		}
		checkHits(t, fl, call.Call{Tool: "Bash", Input: in, Cwd: "/w/unit"})
	})
}

// FuzzClassifyCall reads an arbitrary tool and input, file and connector
// tools included, on the same terms.
func FuzzClassifyCall(f *testing.F) {
	fl := New(mustDoc(f))
	seedCalls(f, func(c call.Call) { f.Add(c.Tool, []byte(c.Input)) })
	f.Add("Write", []byte(`{"file_path":"/home/u/.claude/settings.json","content":"x","FILE_PATH":"/w/unit/a"}`))
	f.Add("mcp__github__update_pull_request", []byte(`{"draft":false,"Draft":true}`))
	f.Add("mcp__github__update_ref", []byte(`{"ref":"refs/heads/main","force":"true"}`))
	f.Add("mcp__github__push_files", []byte(`{"branch":"topic","Branch":"main"}`))
	f.Add("mcp__github__update_ref", []byte(`{"ref":"heads/topic","ref":"heads/main"}`))
	f.Fuzz(func(t *testing.T, tool string, input []byte) {
		checkHits(t, fl, call.Call{Tool: tool, Input: input, Cwd: "/w/unit"})
	})
}

// FuzzParseDoc holds a parsed human-gates document to at least one gate,
// each bound to at least one class.
func FuzzParseDoc(f *testing.F) {
	b, err := os.ReadFile(gatesPath)
	if err != nil {
		f.Fatal(err)
	}
	f.Add(string(b))
	f.Add("## The list\n| Act | Kind |\n| Publishing a release | Human gate | x |\n")
	f.Fuzz(func(t *testing.T, text string) {
		d, err := ParseDoc(text)
		if err != nil {
			return
		}
		if len(d.Gates) == 0 {
			t.Fatalf("%q bound no gate", text)
		}
		for _, g := range d.Gates {
			if len(g.Classes) == 0 {
				t.Fatalf("%q bound %q to no class", text, g.Act)
			}
		}
	})
}

// FuzzParseTierRules holds every tier rule it loads to a known session type,
// a refusal and a match its kind can apply.
func FuzzParseTierRules(f *testing.F) {
	f.Add(tierRulesData)
	f.Add("headless-worker\tgit\tpush --force\tforce-push\tdeny\tr\ntower\tpath\t(\tx\task\tr")
	f.Fuzz(func(t *testing.T, text string) {
		rules, err := parseTierRules(text)
		if err != nil {
			return
		}
		for _, r := range rules {
			ok := call.KnownType(r.tier) && r.act.class != "" && r.act.reason != ""
			switch r.kind {
			case "git":
				ok = ok && r.sub != "" && r.option != ""
			case "path":
				ok = ok && r.pattern != nil
			case "wrapper":
				// A wrapper row matches by kind alone; it carries no pattern.
			default:
				ok = false
			}
			if !ok {
				t.Fatalf("%q loaded rule %+v", text, r)
			}
		}
	})
}

func mustDoc(f *testing.F) *Doc {
	f.Helper()
	d, err := LoadDoc(gatesPath)
	if err != nil {
		f.Fatal(err)
	}
	return d
}
