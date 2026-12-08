package replay

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/engine"
)

const at = 1790000000

type entry struct{ id, tool, state, result, raw string }

// worker writes one recorded worker in the layout scripts/fleet-streamjson.sh
// keeps.
func worker(t *testing.T, home, name string, entries ...entry) {
	t.Helper()
	dir := filepath.Join(home, name)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	var journal, events strings.Builder
	for i, e := range entries {
		fmt.Fprintf(&journal, "%s\tpermission\t%d\t%s\t%d\n", e.id, at+i, e.state, at+i+5)
		raw := e.raw
		if raw == "" {
			raw = fmt.Sprintf(`{"type":"control_request","request_id":%q,"request":{"subtype":"can_use_tool","tool_name":%q,"input":{"command":"x"},"tool_use_id":"toolu_%s"}}`, e.id, e.tool, e.id)
		}
		write(t, filepath.Join(dir, "req-"+e.id+".json"), raw)
		if e.result != "" {
			fmt.Fprintln(&events, strings.ReplaceAll(e.result, "ID", "toolu_"+e.id))
		}
	}
	write(t, filepath.Join(dir, "journal"), journal.String())
	write(t, filepath.Join(dir, "events.jsonl"), `{"type":"system"}`+"\nnot json\n"+events.String())
}

func write(t *testing.T, p, s string) {
	t.Helper()
	if err := os.WriteFile(p, []byte(s), 0o600); err != nil {
		t.Fatal(err)
	}
}

const (
	accepted = `{"type":"user","tool_result_meta":[{"id":"ID","permission_decision":{"decision":"accept","source":"user_temporary"}}]}`
	rejected = `{"type":"user","tool_result_meta":[{"id":"ID","permission_decision":{"decision":"reject","source":"user_reject"}}]}`
	byRule   = `{"type":"user","tool_result_meta":[{"id":"ID","permission_decision":{"decision":"reject","source":"config"}}]}`
	noMeta   = `{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"ID","is_error":true}]}}`
)

func window() Window {
	return Window{Since: time.Unix(at-10, 0), Until: time.Unix(at+1000, 0)}
}

// REQ-H1.1: what was actually answered is read, never guessed.
func TestReadTakesTheRecordedAnswer(t *testing.T) {
	home := t.TempDir()
	worker(t, home, "w1",
		entry{id: "a", tool: "Bash", state: "answered", result: accepted},
		entry{id: "b", tool: "Bash", state: "answered", result: rejected},
		entry{id: "c", tool: "Bash", state: "answered", result: byRule},
		entry{id: "d", tool: "Bash", state: "answered", result: noMeta},
		entry{id: "e", tool: "Bash", state: "answered"},
		entry{id: "f", tool: "Bash", state: "pending", result: accepted},
		entry{id: "g", tool: "Bash", state: "answered", result: accepted + "\n" + rejected},
	)
	es, err := Read(home, window())
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]Answer{}
	for _, e := range es {
		got[e.ID] = e.Answer
	}
	want := map[string]Answer{"a": Allowed, "b": Denied, "c": Unknown, "d": Unknown, "e": Unknown, "f": Unknown, "g": Unknown}
	for id, w := range want {
		if got[id] != w {
			t.Errorf("%s read as %q, want %q", id, got[id], w)
		}
	}
}

func TestReadKeepsToItsWindow(t *testing.T) {
	home := t.TempDir()
	worker(t, home, "w1", entry{id: "a", tool: "Bash", state: "answered"}, entry{id: "b", tool: "Bash", state: "answered"})
	es, err := Read(home, Window{Since: time.Unix(at+1, 0), Until: time.Unix(at+2, 0)})
	if err != nil || len(es) != 1 || es[0].ID != "b" {
		t.Errorf("%+v, %v", es, err)
	}
	if _, err := Read(filepath.Join(home, "absent"), window()); err == nil {
		t.Error("an absent home read as an empty window")
	}
	if _, err := Read(home, Window{Since: time.Unix(at, 0), Until: time.Unix(at, 0)}); err == nil {
		t.Error("an empty window was accepted")
	}
}

// REQ-A1.3: an unreadable envelope is judged, not dropped.
func TestUnreadableEnvelopesAreCountedAndAsk(t *testing.T) {
	home := t.TempDir()
	worker(t, home, "w1",
		entry{id: "a", state: "answered", raw: "{"},
		entry{id: "b", state: "answered", raw: `{"type":"control_request","request":{"subtype":"mystery"}}`},
		entry{id: "c", state: "answered", raw: `{"type":"control_request","request_id":"other","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{}}}`},
	)
	es, err := Read(home, window())
	if err != nil || len(es) != 3 {
		t.Fatalf("%+v, %v", es, err)
	}
	r := Run(engine.New().Decide, es)
	if r.Unreadable != 3 || r.Tiers[engine.TierAsk] != 3 || r.Outcomes[engine.Ask] != 3 {
		t.Errorf("%+v", r)
	}
}

// REQ-H1.1: every disagreement is reported, the looser and floor ones first.
func TestRunReportsTiersAndDisagreements(t *testing.T) {
	mk := func(id string, a Answer) Envelope {
		return Envelope{Worker: "w1", ID: id, Readable: true, Answer: a, Call: call.Call{Tool: "Bash", Input: []byte(`{"command":"secret ` + id + `"}`)}}
	}
	out := map[string]engine.Decision{
		"looser":   {Outcome: engine.Allow, Tier: engine.TierParser},
		"stricter": {Outcome: engine.Deny, Tier: engine.TierParser},
		"floor":    {Outcome: engine.Deny, Tier: engine.TierFloor, Class: "merge"},
		"asked":    {Outcome: engine.Ask, Tier: engine.TierAsk},
		"agreed":   {Outcome: engine.Deny, Tier: engine.TierFloor},
		"unknown":  {Outcome: engine.Deny, Tier: engine.TierFloor},
	}
	decide := func(_ *call.Session, c call.Call) engine.Decision {
		for id, d := range out {
			if strings.Contains(string(c.Input), id) {
				return d
			}
		}
		t.Fatalf("unexpected call %s", c.Input)
		return engine.Decision{}
	}
	r := Run(decide, []Envelope{
		mk("stricter", Allowed), mk("asked", Allowed), mk("agreed", Denied), mk("floor", Allowed), mk("looser", Denied), mk("unknown", Unknown),
	})
	if r.Total != 6 || r.Tiers[engine.TierFloor] != 3 || r.Tiers[engine.TierParser] != 2 || r.Tiers[engine.TierAsk] != 1 {
		t.Errorf("tiers %+v of %d", r.Tiers, r.Total)
	}
	if r.Settled() != 5 || r.Unanswered != 1 {
		t.Errorf("settled %d, unanswered %d", r.Settled(), r.Unanswered)
	}
	var ids []string
	for _, d := range r.Disagreements {
		ids = append(ids, d.ID)
	}
	if strings.Join(ids, " ") != "looser floor stricter" {
		t.Errorf("disagreements %v", ids)
	}
	var b bytes.Buffer
	r.Print(&b)
	for _, want := range []string{"envelopes\t6", "tier\tfloor\t3\t50.0%", "tier\tparser\t2\t33.3%", "tier\tverb\t0\t0.0%", "tier\task\t1\t16.7%",
		"settled\t5\t83.3%", "answer-unknown\t1", "disagreements\t3", "looser\tw1\tlooser\tBash\tparser", "stricter\tw1\tfloor\tBash\tfloor\tmerge"} {
		if !strings.Contains(b.String(), want) {
			t.Errorf("the report lacks %q:\n%s", want, b.String())
		}
	}
	if strings.Contains(b.String(), "secret") {
		t.Error("the report prints a recorded command")
	}
}

func TestAnEmptyReplayHasNoShares(t *testing.T) {
	var b bytes.Buffer
	Run(engine.New().Decide, nil).Print(&b)
	if strings.Contains(b.String(), "NaN") || !strings.Contains(b.String(), "envelopes\t0") {
		t.Errorf("%s", b.String())
	}
}

// REQ-A1.3: a permission row the journal holds malformed is an unreadable
// envelope, counted, not a row the report silently leaves out.
func TestMalformedJournalRowsAreCounted(t *testing.T) {
	home := t.TempDir()
	worker(t, home, "w1", entry{id: "a", tool: "Bash", state: "answered"})
	journal := filepath.Join(home, "w1", "journal")
	b, err := os.ReadFile(journal)
	if err != nil {
		t.Fatal(err)
	}
	write(t, journal, string(b)+"b\tpermission\tnot-a-time\tanswered\nc\tpermission\n")
	es, err := Read(home, window())
	if err != nil {
		t.Fatal(err)
	}
	unreadable := 0
	for _, e := range es {
		if !e.Readable {
			unreadable++
		}
	}
	if len(es) != 3 || unreadable != 2 {
		t.Errorf("read %d envelopes, %d unreadable, want 3 and 2: %+v", len(es), unreadable, es)
	}
}

// The window holds its start and not its end.
func TestTheWindowEndIsOutside(t *testing.T) {
	home := t.TempDir()
	worker(t, home, "w1", entry{id: "a", tool: "Bash", state: "answered"}, entry{id: "b", tool: "Bash", state: "answered"})
	es, err := Read(home, Window{Since: time.Unix(at, 0), Until: time.Unix(at+1, 0)})
	if err != nil || len(es) != 1 || es[0].ID != "a" {
		t.Errorf("a prompt at the window's end was read: %+v, %v", es, err)
	}
}

// A recorded call is redacted as it is read, so no credential reaches the
// report or the engine's log.
func TestRecordedCallsAreRedactedOnRead(t *testing.T) {
	home := t.TempDir()
	token := "ghp_" + strings.Repeat("a1B2", 10)
	raw := `{"type":"control_request","request_id":"a","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"curl -H 'Authorization: token ` + token + `' x"},"tool_use_id":"toolu_a"}}`
	worker(t, home, "w1", entry{id: "a", state: "answered", raw: raw})
	es, err := Read(home, window())
	if err != nil || len(es) != 1 || !es[0].Readable {
		t.Fatalf("%+v, %v", es, err)
	}
	if strings.Contains(string(es[0].Call.Input), token) {
		t.Errorf("the token survived the read: %s", es[0].Call.Input)
	}
}

// A journal id that climbs out of the worker directory reads no file outside
// it, and is counted as unreadable.
func TestAJournalIdCannotClimb(t *testing.T) {
	home := t.TempDir()
	worker(t, home, "w1")
	write(t, filepath.Join(home, "req-..json"), `{"type":"control_request","request_id":"../x"}`)
	write(t, filepath.Join(home, "w1", "journal"), fmt.Sprintf("../x\tpermission\t%d\tanswered\n", at))
	es, err := Read(home, window())
	if err != nil || len(es) != 1 || es[0].Readable || es[0].ID == "../x" {
		t.Errorf("%+v, %v", es, err)
	}
}

// Two recorded decisions for one tool use that agree are that answer.
func TestAgreeingDecisionsAreTheAnswer(t *testing.T) {
	home := t.TempDir()
	worker(t, home, "w1", entry{id: "a", tool: "Bash", state: "answered", result: accepted + "\n" + accepted})
	es, err := Read(home, window())
	if err != nil || len(es) != 1 || es[0].Answer != Allowed {
		t.Errorf("%+v, %v", es, err)
	}
}

// A worker directory or request id holding a tab, a newline or a terminal
// escape cannot forge a report row or reach the terminal raw.
func TestReportNamesCannotForgeRows(t *testing.T) {
	r := Run(func(*call.Session, call.Call) engine.Decision {
		return engine.Decision{Outcome: engine.Allow, Tier: engine.TierParser}
	}, []Envelope{{Worker: "w\tx\nlooser\tforged", ID: "id\x1b[31m", Readable: true, Answer: Denied,
		Call: call.Call{Tool: "Bash", Input: []byte(`{}`)}}})
	var b bytes.Buffer
	r.Print(&b)
	if strings.ContainsAny(b.String(), "\x1b") || strings.Count("\n"+b.String(), "\nlooser\t") != 1 {
		t.Errorf("a name forged the report:\n%q", b.String())
	}
	for _, line := range strings.Split(b.String(), "\n") {
		if strings.HasPrefix(line, "looser\t") && strings.Count(line, "\t") != 5 {
			t.Errorf("a disagreement row has %d fields: %q", strings.Count(line, "\t")+1, line)
		}
	}
}

// A name that is not valid UTF-8 is quoted too: a lone 0x9b is an 8-bit
// control sequence introducer to some terminals.
func TestInvalidUTF8NamesAreQuoted(t *testing.T) {
	if got := field("w\x9b2J"); got == "w\x9b2J" || strings.ContainsRune(got, 0x9b) {
		t.Errorf("printed as %q", got)
	}
	if got := field("plain name"); got != "plain name" {
		t.Errorf("a plain name became %q", got)
	}
}
