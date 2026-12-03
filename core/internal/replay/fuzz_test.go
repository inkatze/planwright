package replay

import (
	"encoding/json"
	"strings"
	"testing"
	"unicode"
	"unicode/utf8"

	"github.com/inkatze/planwright/core/internal/redact"
)

// FuzzJournalRows holds every journal row to an id that names only its own
// request file, and counts each permission row once.
func FuzzJournalRows(f *testing.F) {
	for _, s := range []string{
		"r1\tpermission\t1700000000\tanswered\n", "r1\tpermission\tx\tanswered", "../x\tpermission\t1\tanswered",
		"r1\tpermission\t1", "r1\tstarted\t1\t-\nr2\tpermission\t2\tpending\n", "\tpermission\t-1\t\t\t", "",
	} {
		f.Add([]byte(s))
	}
	f.Fuzz(func(t *testing.T, b []byte) {
		rows := journalRows(b)
		want := 0
		for line := range strings.SplitSeq(string(b), "\n") {
			if cols := strings.SplitN(line, "\t", 3); len(cols) >= 2 && cols[1] == "permission" {
				want++
			}
		}
		if len(rows) != want {
			t.Fatalf("%q: %d rows for %d permission lines", b, len(rows), want)
		}
		for _, r := range rows {
			if !r.malformed && strings.ContainsAny(r.id, "/\x00") {
				t.Fatalf("%q: row id %q can name another file", b, r.id)
			}
		}
	})
}

// FuzzParseRequest holds a readable request to the prompt it was recorded
// for, its input to JSON when the record's was, and its credentials redacted.
func FuzzParseRequest(f *testing.F) {
	f.Add([]byte(`{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash",`+
		`"input":{"command":"git push"},"tool_use_id":"u1"}}`), "r1")
	f.Add([]byte(`{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","input":"ghp_abcdefghijklmnop"}}`), "r1")
	f.Add([]byte(`{"type":"control_request","request_id":"r2"}`), "r1")
	f.Add([]byte(`null`), "")
	f.Fuzz(func(t *testing.T, b []byte, id string) {
		c, use, ok := parseRequest(b, id)
		if !ok {
			if c.Tool != "" || c.Input != nil || use != "" {
				t.Fatalf("%q: an unreadable request returned %+v %q", b, c, use)
			}
			return
		}
		var r struct {
			ID      string `json:"request_id"`
			Request struct {
				Tool  string          `json:"tool_name"`
				Input json.RawMessage `json:"input"`
				Use   string          `json:"tool_use_id"`
			} `json:"request"`
		}
		if err := json.Unmarshal(b, &r); err != nil || r.ID != id {
			t.Fatalf("%q was read for prompt %q", b, id)
		}
		if c.Tool != r.Request.Tool || use != r.Request.Use {
			t.Fatalf("%q read as tool %q and use %q", b, c.Tool, use)
		}
		if string(c.Input) != redact.Text(string(r.Request.Input)) {
			t.Fatalf("%q: the input was not read redacted: %s", b, c.Input)
		}
		if len(r.Request.Input) > 0 && !json.Valid(c.Input) {
			t.Fatalf("%q: redaction left input that is not JSON: %s", b, c.Input)
		}
	})
}

// FuzzAnswers holds each answer to the person's own decisions: allow or deny
// only from a user source, and unknown for every use the events never settle.
func FuzzAnswers(f *testing.F) {
	ev := func(id, decision, source string) string {
		return `{"type":"user","tool_result_meta":[{"id":"` + id + `","permission_decision":{"decision":"` + decision +
			`","source":"` + source + `"}}]}` + "\n"
	}
	f.Add([]byte(ev("u1", "accept", "user_temporary")), "u1")
	f.Add([]byte(ev("u1", "accept", "user_temporary")+ev("u1", "reject", "user_permanent")), "u1")
	f.Add([]byte(ev("u1", "accept", "config")), "u1")
	f.Add([]byte("not json\n"+ev("u2", "reject", "user_x")), "u2")
	f.Fuzz(func(t *testing.T, b []byte, use string) {
		got, err := answers(strings.NewReader(string(b)), map[string][]int{use: {0}})
		if err != nil {
			t.Fatal(err)
		}
		if len(got) != 1 {
			t.Fatalf("%q: answers for %d uses, want 1", b, len(got))
		}
		a := got[use]
		if a != Unknown && !strings.Contains(string(b), "user_") {
			t.Fatalf("%q: %s with no user decision", b, a)
		}
		if a != Allowed && a != Denied && a != Unknown {
			t.Fatalf("%q: answer %q", b, a)
		}
	})
}

// FuzzField holds every printed name to one cell: printable, valid UTF-8 and
// free of the separators a row is made of.
func FuzzField(f *testing.F) {
	for _, s := range []string{"w1", "a\tb", "a\nb", "\x1b[31m", "\xff", "ghp_abcdefghijklmnopqrstuvwxyz", ""} {
		f.Add(s)
	}
	f.Fuzz(func(t *testing.T, s string) {
		out := field(s)
		if !utf8.ValidString(out) || strings.IndexFunc(out, func(r rune) bool { return !unicode.IsPrint(r) }) >= 0 {
			t.Fatalf("%q printed as %q", s, out)
		}
	})
}
