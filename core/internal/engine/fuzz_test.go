//go:build !planwright_allowall

package engine

import (
	"encoding/json"
	"path/filepath"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/floor"
)

// FuzzDecideNeverAllows judges arbitrary calls from arbitrary sessions, a
// call with no session row among them, with the floor as the only tier:
// nothing is allowed, every refusal names the floor or the ask fallback, the
// only tiers there are to make it, and the same
// inputs get the same decision. The session's policy and the call's resolved
// paths are JSON objects; one that does not parse is none.
func FuzzDecideNeverAllows(f *testing.F) {
	root := filepath.Join("..", "..", "..")
	fixtures, err := corpus.Load(root)
	if err != nil {
		f.Fatal(err)
	}
	for _, x := range fixtures {
		s := x.Session()
		policy, err := json.Marshal(s.Policy)
		if err != nil {
			f.Fatal(err)
		}
		paths, err := json.Marshal(x.Call.Paths)
		if err != nil {
			f.Fatal(err)
		}
		f.Add(s.ID, s.Type, s.Branch, "main", x.Call.Tool, []byte(x.Call.Input), policy, paths, false)
	}
	f.Add("", "", "", "", "Bash", []byte(`{"command":"ls"}`), []byte(nil), []byte(nil), false)
	f.Add("s", "unknown-type", "x", "", "Read", []byte(`{"file_path":"/etc/passwd"}`), []byte(`{"merge_policy":"auto"}`), []byte(nil), false)
	f.Add("", "", "", "", "Bash", []byte(`{"command":"gh pr merge 5"}`), []byte(nil), []byte(nil), true)
	f.Add("s", call.HeadlessWorker, "x", "main", "Write", []byte(`{"file_path":"notes"}`), []byte(nil), []byte(`{"/w/unit/notes":"/home/u/.claude/settings.json"}`), false)
	// A reason picked in no fixed order often comes out the same twice, so its
	// seed is judged many times.
	for range 100 {
		f.Add("s", call.HeadlessWorker, "x", "main", "Bash", []byte(`{"command":"gh api graphql -F x=@file -f query={viery'quewer{login}}'"}`), []byte(nil), []byte(nil), false)
	}
	e := New(FloorTier(floor.New()))
	f.Fuzz(func(t *testing.T, id, typ, branch, protected, tool string, input, policy, paths []byte, noRow bool) {
		var row *call.Session
		if !noRow {
			row = &call.Session{ID: id, Type: typ, Branch: branch, Protected: []string{protected}}
			if json.Unmarshal(policy, &row.Policy) != nil {
				row.Policy = nil
			}
		}
		c := call.Call{Tool: tool, Input: input, Cwd: "/w/unit"}
		if json.Unmarshal(paths, &c.Paths) != nil {
			c.Paths = nil
		}
		d := e.Decide(row, c)
		if d.Outcome == Allow || (d.Outcome != Deny && d.Outcome != Ask) {
			t.Fatalf("%s %q from %+v: %+v", tool, input, row, d)
		}
		if (d.Tier != TierFloor && d.Tier != TierAsk) || d.Reason == "" || d.Digest != Digest(row, c) {
			t.Fatalf("%s %q from %+v: %+v", tool, input, row, d)
		}
		if again := e.Decide(row, c); again != d {
			t.Fatalf("%s %q from %+v: decided %+v, then %+v", tool, input, row, d, again)
		}
	})
}
