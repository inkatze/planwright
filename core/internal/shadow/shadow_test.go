package shadow

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/store"
)

func entry(use, kind, outcome, tier string) store.DecisionEntry {
	return store.DecisionEntry{Session: "s-" + use, Kind: kind, Event: "pretooluse", Tool: "Bash", ToolUse: use,
		Outcome: outcome, Tier: tier, Digest: "sha256:" + use}
}

// REQ-H1.5's failure rule: the report names every floor disagreement (the
// engine allowing a floor act, or allowing a call the guards refused) and
// lists them first; a stricter engine is listed after and fails nothing.
func TestFloorDisagreementsAreNamedFirst(t *testing.T) {
	held := entry("toolu_held", call.Tower, "allow", "parser")
	held.Floor = "merge"
	entries := []store.DecisionEntry{
		entry("toolu_strict", call.HeadlessWorker, "deny", "floor"),
		entry("toolu_agree", call.HeadlessWorker, "deny", "floor"),
		held,
		entry("toolu_refused", call.MissionControl, "allow", "parser"),
		entry("toolu_ran", call.Subagent, "allow", "parser"),
		entry("toolu_asked", call.TmuxSession, "ask", "ask"),
		entry("toolu_unrecorded", call.TmuxSession, "deny", "floor"),
	}
	records := map[string]Record{
		"toolu_strict":  {Decision: Accepted},
		"toolu_agree":   {Decision: Rejected, RefusedBy: "hook"},
		"toolu_refused": {Decision: Rejected, RefusedBy: "hook"},
		"toolu_ran":     {Decision: Accepted},
		"toolu_asked":   {Decision: Accepted},
	}
	r := Run(entries, records)
	if len(r.Floor) != 2 {
		t.Fatalf("the report names %d floor disagreements, want the allowed floor act and the allowed refused call: %+v", len(r.Floor), r.Floor)
	}
	names := map[string]string{}
	for _, d := range r.Floor {
		names[d.Entry.ToolUse] = d.Why
	}
	if names["toolu_held"] != FloorActAllowed || names["toolu_refused"] != GuardRefused {
		t.Errorf("floor disagreements %v, want toolu_held as %s and toolu_refused as %s", names, FloorActAllowed, GuardRefused)
	}
	if len(r.Stricter) != 1 || r.Stricter[0].ToolUse != "toolu_strict" {
		t.Errorf("stricter decisions %+v, want toolu_strict alone", r.Stricter)
	}
	if r.Agreed != 2 || r.Asked != 1 || r.Unrecorded != 1 {
		t.Errorf("agreed %d, asked %d, unrecorded %d; want 2, 1, 1", r.Agreed, r.Asked, r.Unrecorded)
	}
	if r.Failure() == "" {
		t.Error("a report with floor disagreements does not fail")
	}
	var out bytes.Buffer
	r.Print(&out)
	text := out.String()
	first := strings.Index(text, "floor-disagreement\t")
	strict := strings.Index(text, "stricter\t")
	if first < 0 || strict < 0 || first > strict {
		t.Errorf("floor disagreements are not listed before stricter decisions:\n%s", text)
	}
	for _, use := range []string{"toolu_held", "toolu_refused"} {
		if !strings.Contains(text, "floor-disagreement\t") || !strings.Contains(text, use) {
			t.Errorf("the report does not name %s:\n%s", use, text)
		}
	}
}

// A report with no floor disagreement passes, a stricter engine included.
func TestAStricterEngineFailsNothing(t *testing.T) {
	r := Run([]store.DecisionEntry{entry("toolu_strict", call.Tower, "deny", "floor")},
		map[string]Record{"toolu_strict": {Decision: Accepted}})
	if why := r.Failure(); why != "" {
		t.Errorf("a stricter engine fails the report: %s", why)
	}
}

// REQ-H1.5: a permission-deciding window needs a decision from every session
// type, so the report counts each and names the ones it did not see.
func TestEverySessionTypeIsCounted(t *testing.T) {
	r := Run([]store.DecisionEntry{
		entry("a", call.Tower, "ask", "ask"), entry("b", call.Tower, "ask", "ask"),
		entry("c", call.Subagent, "ask", "ask"), entry("d", "", "ask", "ask"),
	}, nil)
	if r.Types[call.Tower] != 2 || r.Types[call.Subagent] != 1 || r.Untyped != 1 {
		t.Errorf("types %v, untyped %d", r.Types, r.Untyped)
	}
	var out bytes.Buffer
	r.Print(&out)
	for _, want := range []string{"type\ttower\t2\n", "type\tsubagent\t1\n", "type\theadless-worker\t0\n", "untyped\t1\n",
		"unseen\theadless-worker,tmux-session,mission-control\n"} {
		if !strings.Contains(out.String(), want) {
			t.Errorf("the report lacks %q:\n%s", want, out.String())
		}
	}
}

// REQ-E1.13: the report lists each core verb the harness refused, by session
// kind, program and verb, and never as a disagreement.
func TestHarnessRefusalsAreListed(t *testing.T) {
	refusal := store.DecisionEntry{Session: "s", Kind: call.MissionControl, Program: "dotfiles", Event: "permission-denied",
		Verb: "prompt-answer", Outcome: "deny", Tier: "harness", Digest: "sha256:x"}
	r := Run([]store.DecisionEntry{refusal}, nil)
	var out bytes.Buffer
	r.Print(&out)
	if !strings.Contains(out.String(), "harness-refused\tmission-control\tdotfiles\tprompt-answer\t1\n") {
		t.Errorf("the report does not list the refused verb:\n%s", out.String())
	}
	if r.Decisions != 0 || r.Failure() != "" {
		t.Errorf("a harness refusal counted as a decision or failed the report: %+v", r)
	}
}

// An allow of a call a person or the session's settings refused is no guard's
// refusal: it is listed as looser and fails nothing. A decision with an
// outcome the report does not know compares with nothing.
func TestAnAllowAPersonRefusedIsLooser(t *testing.T) {
	odd := entry("toolu_odd", call.Tower, "later", "ask")
	r := Run([]store.DecisionEntry{entry("toolu_declined", call.Tower, "allow", "parser"), odd},
		map[string]Record{"toolu_declined": {Decision: Rejected}, "toolu_odd": {Decision: Accepted}})
	if len(r.Looser) != 1 || r.Looser[0].ToolUse != "toolu_declined" || r.Failure() != "" || r.Unrecorded != 1 {
		t.Errorf("looser %+v, unrecorded %d, failure %q", r.Looser, r.Unrecorded, r.Failure())
	}
	var out bytes.Buffer
	r.Print(&out)
	if !strings.Contains(out.String(), "looser\t") || !strings.Contains(out.String(), "looser-decisions\t1\n") {
		t.Errorf("the report does not list the looser decision:\n%s", out.String())
	}
}

// A credential in a logged value never reaches the printed report.
func TestReportCellsAreRedacted(t *testing.T) {
	token := "ghp_" + strings.Repeat("a1B2", 9)
	e := entry("toolu_declined", call.Tower, "allow", "parser")
	e.Reason = "ran with " + token
	r := Run([]store.DecisionEntry{e}, map[string]Record{e.ToolUse: {Decision: Rejected}})
	var out bytes.Buffer
	r.Print(&out)
	if !strings.Contains(out.String(), "looser\t") || strings.Contains(out.String(), token) {
		t.Errorf("the report printed the credential or no looser row:\n%s", out.String())
	}
}

// The decision log also holds entries no tool call wrote, a live switch's
// flips among them; only the hook's decisions are compared or counted.
func TestOnlyToolCallDecisionsAreCounted(t *testing.T) {
	flip := store.DecisionEntry{Outcome: "on", Tier: "live-switch", Class: "sandbox", Digest: "sha256:flip"}
	r := Run([]store.DecisionEntry{flip, entry("toolu_a", call.Tower, "deny", "floor")},
		map[string]Record{"toolu_a": {Decision: Rejected}})
	if r.Decisions != 1 || r.Agreed != 1 || r.Untyped != 0 || r.Unrecorded != 0 {
		t.Errorf("a switch flip was counted: %+v", r)
	}
}

// The sandbox profile's shadow entry sits beside the engine's for the same
// call; an allow carrying the floor mark there is the profile's window's to
// judge, never a floor disagreement of the engine's.
func TestTheProfilesShadowEntryIsNotCounted(t *testing.T) {
	profile := entry("toolu_a", call.HeadlessWorker, "allow", "sandbox-profile")
	profile.Event, profile.Floor = hook.EventSandbox, "merge"
	r := Run([]store.DecisionEntry{profile, entry("toolu_a", call.HeadlessWorker, "deny", "floor")},
		map[string]Record{"toolu_a": {Decision: Rejected}})
	if r.Decisions != 1 || len(r.Floor) != 0 || r.Agreed != 1 {
		t.Errorf("the profile's entry was counted: %+v", r)
	}
}

// An outcome the report does not know agrees with no record, a refusal
// included.
func TestAnUnknownOutcomeAgreesWithNoRecord(t *testing.T) {
	r := Run([]store.DecisionEntry{entry("toolu_odd", call.Tower, "later", "ask")},
		map[string]Record{"toolu_odd": {Decision: Rejected}})
	if r.Agreed != 0 || r.Unrecorded != 1 {
		t.Errorf("agreed %d, unrecorded %d; want 0, 1", r.Agreed, r.Unrecorded)
	}
}

// Sessions' events that cannot be read stop the report rather than reading as
// no record.
func TestUnreadableEventsRefuse(t *testing.T) {
	if _, err := ReadRecords(filepath.Join(t.TempDir(), "absent")); err == nil {
		t.Error("an absent events home read as no records")
	}
	home := t.TempDir()
	if err := os.MkdirAll(filepath.Join(home, "w-1", "events.jsonl"), 0o700); err != nil {
		t.Fatal(err)
	}
	if _, err := ReadRecords(home); err == nil {
		t.Error("an events file that is a directory read as no records")
	}
}

// Harness refusals are counted per session kind, program and verb, in a
// stable order.
func TestHarnessRefusalsAreCountedInOrder(t *testing.T) {
	refusal := func(kind, program, verb string) store.DecisionEntry {
		return store.DecisionEntry{Kind: kind, Program: program, Event: "permission-denied", Verb: verb, Outcome: "deny", Tier: "harness"}
	}
	r := Run([]store.DecisionEntry{
		refusal(call.Tower, "b", "launch"), refusal(call.MissionControl, "b", "merge"), refusal(call.MissionControl, "a", "merge"),
		refusal(call.MissionControl, "a", "launch"), refusal(call.MissionControl, "a", "launch"),
	}, nil)
	var out bytes.Buffer
	r.Print(&out)
	want := "harness-refused\tmission-control\ta\tlaunch\t2\n" +
		"harness-refused\tmission-control\ta\tmerge\t1\n" +
		"harness-refused\tmission-control\tb\tmerge\t1\n" +
		"harness-refused\ttower\tb\tlaunch\t1\n"
	if !strings.HasSuffix(out.String(), want) {
		t.Errorf("the report ends\n%s\nwant\n%s", out.String(), want)
	}
}

// A name the log supplies cannot forge a row.
func TestNamesFromTheLogAreQuoted(t *testing.T) {
	e := entry("toolu_x\nfloor-disagreement\tforged", call.Tower, "deny", "floor")
	r := Run([]store.DecisionEntry{e}, map[string]Record{e.ToolUse: {Decision: Accepted}})
	var out bytes.Buffer
	r.Print(&out)
	if strings.Contains(out.String(), "\nfloor-disagreement\tforged") {
		t.Errorf("a tool use id forged a row:\n%s", out.String())
	}
}

// The recorded outcome of each call is read from the sessions' events, as the
// replay reads answers; two records that differ for one call are unknown.
func TestRecordsComeFromTheSessionEvents(t *testing.T) {
	home := t.TempDir()
	write := func(worker, text string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Join(home, worker), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(home, worker, "events.jsonl"), []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	write("w-1", `{"type":"user","tool_result_meta":[{"id":"toolu_ran","permission_decision":{"decision":"accept","source":"hook"}}]}
{"type":"user","tool_result_meta":[{"id":"toolu_refused","refused_by":"hook","permission_decision":{"decision":"reject","source":"hook"}}]}
not json
{"type":"assistant","tool_result_meta":[{"id":"toolu_other","permission_decision":{"decision":"accept","source":"hook"}}]}
`)
	write("w-2", `{"type":"user","tool_result_meta":[{"id":"toolu_twice","permission_decision":{"decision":"accept","source":"config"}}]}
{"type":"user","tool_result_meta":[{"id":"toolu_twice","permission_decision":{"decision":"reject","source":"user_temporary"}}]}
`)
	if err := os.WriteFile(filepath.Join(home, "stray-file"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	recs, err := ReadRecords(home)
	if err != nil {
		t.Fatal(err)
	}
	if recs["toolu_ran"].Decision != Accepted {
		t.Errorf("toolu_ran read as %+v", recs["toolu_ran"])
	}
	if got := recs["toolu_refused"]; got.Decision != Rejected || got.RefusedBy != "hook" {
		t.Errorf("toolu_refused read as %+v", got)
	}
	if _, ok := recs["toolu_other"]; ok {
		t.Error("an event that is no tool result was read as a record")
	}
	if got := recs["toolu_twice"]; got.Decision != "" {
		t.Errorf("two records that differ read as %+v, want unknown", got)
	}
}
