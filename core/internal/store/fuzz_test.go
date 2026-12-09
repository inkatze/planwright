package store

import (
	"encoding/json"
	"strings"
	"testing"
)

// FuzzHarnessSession holds the session reader to one well-formed object
// naming one session: whatever it accepts, a JSON parser reads the same id.
func FuzzHarnessSession(f *testing.F) {
	for _, s := range []string{
		`{"session_id":"s1","tool_name":"Bash"}`, `{"session_id":"s1","SESSION_ID":"s2"}`, `{"session_id":""}`,
		`{"session_id":"s1"} {}`, `[]`, `{"session_id":1}`, `{"Session_Id":"s1"}`, `{"a":{"session_id":"x"},"session_id":"y"}`,
	} {
		f.Add([]byte(s))
	}
	f.Fuzz(func(t *testing.T, b []byte) {
		id, err := harnessSession(b)
		if err != nil {
			return
		}
		if id == "" || !json.Valid(b) {
			t.Fatalf("%q read as session %q", b, id)
		}
		var top map[string]json.RawMessage
		if err := json.Unmarshal(b, &top); err != nil {
			t.Fatalf("%q read as session %q but is not an object: %v", b, id, err)
		}
		found := 0
		for k, v := range top {
			if strings.EqualFold(k, "session_id") {
				var s string
				if json.Unmarshal(v, &s) != nil || s != id {
					t.Fatalf("%q read as session %q, a parser reads %s", b, id, v)
				}
				found++
			}
		}
		if found != 1 {
			t.Fatalf("%q read as session %q with %d session keys", b, id, found)
		}
	})
}
