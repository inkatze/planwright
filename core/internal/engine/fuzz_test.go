//go:build !planwright_allowall

package engine

import (
	"path/filepath"
	"slices"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/floor"
)

// FuzzDecideNeverAllows judges arbitrary calls from arbitrary sessions with
// the floor as the only tier: nothing is allowed, every refusal names the
// tier that made it, and the same inputs get the same decision.
func FuzzDecideNeverAllows(f *testing.F) {
	root := filepath.Join("..", "..", "..")
	doc, err := floor.LoadDoc(filepath.Join(root, "doctrine", "human-gates.md"))
	if err != nil {
		f.Fatal(err)
	}
	fixtures, err := corpus.Load(root)
	if err != nil {
		f.Fatal(err)
	}
	for _, x := range fixtures {
		s := x.Session()
		f.Add(s.ID, s.Type, s.Branch, "main", x.Call.Tool, []byte(x.Call.Input))
	}
	f.Add("", "", "", "", "Bash", []byte(`{"command":"ls"}`))
	f.Add("s", "unknown-type", "x", "", "Read", []byte(`{"file_path":"/etc/passwd"}`))
	e := New(FloorTier(floor.New(doc)))
	f.Fuzz(func(t *testing.T, id, typ, branch, protected, tool string, input []byte) {
		row := &call.Session{ID: id, Type: typ, Branch: branch, Protected: []string{protected}}
		c := call.Call{Tool: tool, Input: input, Cwd: "/w/unit"}
		d := e.Decide(row, c)
		if d.Outcome == Allow || (d.Outcome != Deny && d.Outcome != Ask) {
			t.Fatalf("%s %q from %+v: %+v", tool, input, row, d)
		}
		if !slices.Contains(TierOrder, d.Tier) || d.Reason == "" || d.Digest != Digest(row, c) {
			t.Fatalf("%s %q from %+v: %+v", tool, input, row, d)
		}
		if again := e.Decide(row, c); again != d {
			t.Fatalf("%s %q from %+v: decided %+v, then %+v", tool, input, row, d, again)
		}
	})
}
