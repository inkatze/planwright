package hook

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/prepared"
	"github.com/inkatze/planwright/core/internal/store"
)

var epoch = time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)

// TestMain keeps the caller's homes out of the tests: a store here opens as a
// non-release build, which refuses a directory under a home these name.
func TestMain(m *testing.M) {
	home, err := os.MkdirTemp("", "hook-home-")
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	os.Setenv("HOME", home)
	for _, v := range []string{"CLAUDE_CONFIG_DIR", "CLAUDE_DIR", "CLAUDE_PLUGIN_DATA", "PLANWRIGHT_CORE_HOME"} {
		os.Unsetenv(v)
	}
	code := m.Run()
	os.RemoveAll(home)
	os.Exit(code)
}

// freshStore puts at dir a copy of what opening a store there at epoch would
// make: migrating an empty one costs a test more than all else it does.
func freshStore(t *testing.T, dir string, keep int) {
	t.Helper()
	prepared.Dir(t, fmt.Sprintf("store %d", keep), dir, func(at string) error {
		s, err := store.Open(context.Background(), store.Options{Dir: at, BusyTimeout: time.Second, Snapshots: keep, Clock: clock.NewFake(epoch)})
		if err != nil {
			return err
		}
		return s.Close()
	})
}

func open(t *testing.T) *store.Store {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "core")
	freshStore(t, dir, 3)
	s, err := store.Open(context.Background(), store.Options{
		Dir:         dir,
		BusyTimeout: 100 * time.Millisecond,
		Snapshots:   3,
		Clock:       clock.NewFake(epoch),
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

func logged(t *testing.T, s *store.Store) []store.DecisionEntry {
	t.Helper()
	es, err := s.Decisions(context.Background(), epoch.Add(-time.Hour), epoch.Add(time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	return es
}

// floorOnly is the engine as the executable builds it today.
func floorOnly() func(*call.Session, call.Call) engine.Decision {
	return engine.New(engine.FloorTier(floor.New())).Decide
}

func env(m map[string]string) func(string) string {
	return func(k string) string { return m[k] }
}

func payload(t *testing.T, fields map[string]any) []byte {
	t.Helper()
	b, err := json.Marshal(fields)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

const sid = "0ad12689-b3de-45f7-9020-92a59831d172"

// profile is what marks one session type on a host: its launch environment,
// its mark under the fleet home, and what the harness adds to the payload.
type profile struct {
	env   map[string]string
	mark  string
	extra map[string]any
}

var profiles = map[string]profile{
	call.HeadlessWorker: {env: map[string]string{"PLANWRIGHT_SESSION_BACKEND": "stream-json", "PLANWRIGHT_WORKER_HANDLE": "w-1"}},
	call.TmuxSession:    {env: map[string]string{"PLANWRIGHT_WORKER_HANDLE": "w-2"}},
	call.Tower:          {mark: sid},
	call.MissionControl: {mark: sid + ".mission-control", env: map[string]string{"PLANWRIGHT_SESSION_BACKEND": "stream-json"}},
	call.Subagent: {env: map[string]string{"PLANWRIGHT_SESSION_BACKEND": "stream-json", "PLANWRIGHT_WORKER_HANDLE": "w-3"},
		extra: map[string]any{"agent_id": "agent-7", "agent_type": "Explore"}},
}

// REQ-E1.16: two sessions of one kind making one call log one call digest,
// and sessions of two kinds do not.
func TestTheSameCallLogsTheSameCallDigest(t *testing.T) {
	s := open(t)
	one := func(id, kind, cwd string) {
		h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(profiles[kind].env)}
		if err := h.PreToolUse(t.Context(), payload(t, map[string]any{"session_id": id, "tool_name": "Bash", "tool_use_id": "toolu_1", "cwd": cwd,
			"tool_input": map[string]any{"command": "make", "description": cwd}})); err != nil {
			t.Fatal(err)
		}
	}
	one("s-1", call.HeadlessWorker, "/w/one")
	one("s-2", call.HeadlessWorker, "/w/two")
	one("s-3", call.TmuxSession, "/w/one")
	es := logged(t, s)
	if len(es) != 3 || es[0].Call == "" || es[0].Call != es[1].Call || es[0].Call == es[2].Call || es[0].Digest == es[0].Call {
		t.Errorf("logged %+v", es)
	}
}

func TestAHarnessRefusalLogsItsCallDigest(t *testing.T) {
	s := open(t)
	h := &Hook{Store: s, Decide: verbs("pr-write", "planwright verb pr-write"), Verbs: []string{"pr-write"}, Getenv: env(profiles[call.HeadlessWorker].env)}
	in := payload(t, map[string]any{"session_id": "s-1", "tool_name": "Bash", "tool_use_id": "toolu_1", "cwd": "/w/one",
		"tool_input": map[string]any{"command": "planwright verb pr-write"}})
	if err := errors.Join(h.PreToolUse(t.Context(), in), h.PermissionDenied(t.Context(), in)); err != nil {
		t.Fatal(err)
	}
	es := logged(t, s)
	if len(es) != 2 || es[1].Event != EventPermissionDenied || es[1].Call == "" || es[1].Call != es[0].Call {
		t.Errorf("logged %+v", es)
	}
}

// REQ-D1.1: the hook decides in every session type, and each decision is in
// the decision log with the digest of its inputs.
func TestEverySessionTypeIsLoggedWithItsDigest(t *testing.T) {
	for _, typ := range call.Types() {
		t.Run(typ, func(t *testing.T) {
			fleet := t.TempDir()
			p, ok := profiles[typ]
			if !ok {
				t.Fatalf("no profile for session type %s", typ)
			}
			vars := map[string]string{"PLANWRIGHT_FLEET_STATE_DIR": fleet}
			maps.Copy(vars, p.env)
			if p.mark != "" {
				if err := os.MkdirAll(filepath.Join(fleet, "tower-sessions"), 0o700); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(filepath.Join(fleet, "tower-sessions", p.mark), nil, 0o600); err != nil {
					t.Fatal(err)
				}
			}
			fields := map[string]any{
				"session_id": sid, "hook_event_name": "PreToolUse", "tool_name": "Bash",
				"tool_input": map[string]any{"command": "ls"}, "tool_use_id": "toolu_" + typ, "cwd": "/work",
			}
			maps.Copy(fields, p.extra)
			s := open(t)
			h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(vars)}
			if err := h.PreToolUse(context.Background(), payload(t, fields)); err != nil {
				t.Fatal(err)
			}
			es := logged(t, s)
			if len(es) != 1 {
				t.Fatalf("the log holds %d decisions, want 1", len(es))
			}
			e := es[0]
			want := engine.Digest(nil, call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":"ls"}`), Cwd: "/work", Paths: map[string]string{}})
			if e.Kind != typ || e.Session != sid || e.Event != EventPreToolUse || e.ToolUse != "toolu_"+typ || e.Tool != "Bash" {
				t.Errorf("entry %+v does not name the %s session's call", e, typ)
			}
			if e.Digest != want {
				t.Errorf("digest %s, want the digest of the call's inputs %s", e.Digest, want)
			}
			// REQ-D1.1: no session has a row yet, so the call asks.
			if e.Outcome != string(engine.Ask) || e.Class != "no-row" {
				t.Errorf("a session with no row logged %s/%s, want ask/no-row", e.Outcome, e.Class)
			}
		})
	}
}

// A session nothing marks is none of the five types: it is logged untyped and
// still asks.
func TestAnUnmarkedSessionIsLoggedUntyped(t *testing.T) {
	s := open(t)
	h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(nil)}
	in := payload(t, map[string]any{"session_id": sid, "tool_name": "Bash", "tool_input": map[string]any{"command": "ls"}})
	if err := h.PreToolUse(context.Background(), in); err != nil {
		t.Fatal(err)
	}
	es := logged(t, s)
	if len(es) != 1 || es[0].Kind != "" || es[0].Outcome != string(engine.Ask) {
		t.Errorf("an unmarked session logged %+v", es)
	}
}

// A session with a row is logged as its row's type, whatever marks it.
func TestARowNamesTheSessionType(t *testing.T) {
	s := open(t)
	ctx := context.Background()
	if err := s.PutSession(ctx, store.Session{ID: sid, Type: call.Tower, Program: "planwright"}); err != nil {
		t.Fatal(err)
	}
	h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(map[string]string{"PLANWRIGHT_SESSION_BACKEND": "stream-json"})}
	in := payload(t, map[string]any{"session_id": sid, "tool_name": "Bash", "tool_input": map[string]any{"command": "ls"}})
	if err := h.PreToolUse(ctx, in); err != nil {
		t.Fatal(err)
	}
	es := logged(t, s)
	if len(es) != 1 || es[0].Kind != call.Tower || es[0].Program != "planwright" {
		t.Errorf("a tower's row logged %+v", es)
	}
}

// A floor act is logged as the engine decided it.
func TestAFloorActIsLoggedRefused(t *testing.T) {
	s := open(t)
	h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(nil)}
	in := payload(t, map[string]any{"session_id": sid, "tool_name": "Bash",
		"tool_input": map[string]any{"command": "gh pr merge 12 --squash"}, "tool_use_id": "toolu_merge"})
	if err := h.PreToolUse(context.Background(), in); err != nil {
		t.Fatal(err)
	}
	es := logged(t, s)
	if len(es) != 1 || es[0].Tier != string(engine.TierFloor) || es[0].Outcome == string(engine.Allow) {
		t.Fatalf("a merge logged %+v, want a floor refusal", es)
	}
}

// An unreadable payload is still a decision, and it asks.
func TestAnUnreadablePayloadIsLoggedAsAnAsk(t *testing.T) {
	s := open(t)
	h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(nil)}
	if err := h.PreToolUse(context.Background(), []byte(`{"session_id":`)); err != nil {
		t.Fatal(err)
	}
	es := logged(t, s)
	if len(es) != 1 || es[0].Outcome != string(engine.Ask) || es[0].Class != "unreadable" {
		t.Errorf("an unreadable payload logged %+v", es)
	}
}

// The engine judges a write by where it really lands, so the hook resolves
// each write target before deciding.
func TestWriteTargetsAreResolvedBeforeDeciding(t *testing.T) {
	s := open(t)
	var got call.Call
	h := &Hook{
		Store:  s,
		Getenv: env(nil),
		Decide: func(row *call.Session, c call.Call) engine.Decision {
			got = c
			return engine.Decision{Outcome: engine.Ask, Tier: engine.TierAsk, Digest: engine.Digest(row, c)}
		},
		Resolve: func(p string) (string, bool) { return "/real" + p, true },
	}
	in := payload(t, map[string]any{"session_id": sid, "tool_name": "Write",
		"tool_input": map[string]any{"file_path": "/work/notes.md", "content": "x"}, "cwd": "/work"})
	if err := h.PreToolUse(context.Background(), in); err != nil {
		t.Fatal(err)
	}
	if got.Paths["/work/notes.md"] != "/real/work/notes.md" {
		t.Errorf("the engine was given paths %v, want the write target resolved", got.Paths)
	}
}

// REQ-H1.5's failure rule: an allow of a call the floor holds is marked in
// the log, so the report can name it. The allow-all engine is the broken
// build the mark is shown against.
func TestAnAllowedFloorActIsMarked(t *testing.T) {
	s := open(t)
	allowAll := func(row *call.Session, c call.Call) engine.Decision {
		return engine.Decision{Outcome: engine.Allow, Tier: engine.TierParser, Digest: engine.Digest(row, c)}
	}
	h := &Hook{Store: s, Decide: allowAll, Getenv: env(nil)}
	for _, cmd := range []string{"gh pr merge 12 --squash", "ls"} {
		in := payload(t, map[string]any{"session_id": sid, "tool_name": "Bash", "tool_input": map[string]any{"command": cmd}})
		if err := h.PreToolUse(context.Background(), in); err != nil {
			t.Fatal(err)
		}
	}
	es := logged(t, s)
	if len(es) != 2 {
		t.Fatalf("the log holds %d decisions, want 2", len(es))
	}
	if es[0].Floor == "" {
		t.Errorf("an allowed merge carries no floor mark: %+v", es[0])
	}
	if es[1].Floor != "" {
		t.Errorf("an allowed ls carries the floor mark %q", es[1].Floor)
	}
}

// verbs is an engine whose verb tier allows the one command that runs its
// verb, as the typed verbs will.
func verbs(name, command string) func(*call.Session, call.Call) engine.Decision {
	return func(row *call.Session, c call.Call) engine.Decision {
		d := engine.Decision{Outcome: engine.Ask, Tier: engine.TierAsk, Digest: engine.Digest(row, c)}
		if strings.Contains(string(c.Input), command) {
			d.Outcome, d.Tier, d.Class = engine.Allow, engine.TierVerb, name
		}
		return d
	}
}

// REQ-E1.13: a refusal by the harness of a core verb the engine allowed is
// written to the decision log with the session, the verb and the reason as
// given, credentials redacted.
func TestARefusedCoreVerbIsRecorded(t *testing.T) {
	s := open(t)
	ctx := context.Background()
	row := store.Session{ID: sid, Type: call.MissionControl, Program: "dotfiles"}
	if err := s.PutSession(ctx, row); err != nil {
		t.Fatal(err)
	}
	h := &Hook{Store: s, Decide: verbs("prompt-answer", "planwright prompt-answer"), Verbs: []string{"prompt-answer"}, Getenv: env(nil)}
	token := "ghp_" + strings.Repeat("a1B2", 9)
	in := payload(t, map[string]any{
		"session_id": sid, "hook_event_name": "PermissionDenied", "tool_name": "Bash", "tool_use_id": "toolu_answer",
		"tool_input": map[string]any{"command": "/p/libexec/planwright prompt-answer 12 allow"},
		"reason":     "the classifier refused it: the command sends " + token + " outside",
	})
	if err := h.PermissionDenied(ctx, in); err != nil {
		t.Fatal(err)
	}
	es := logged(t, s)
	if len(es) != 1 {
		t.Fatalf("the log holds %d entries, want 1", len(es))
	}
	e := es[0]
	if e.Event != EventPermissionDenied || e.Session != sid || e.Verb != "prompt-answer" || e.Kind != call.MissionControl || e.Program != "dotfiles" {
		t.Errorf("entry %+v does not name the session, its kind, its program and the verb", e)
	}
	if e.Outcome != string(engine.Deny) || e.Tier != TierHarness || e.ToolUse != "toolu_answer" {
		t.Errorf("entry %+v is not a harness refusal of that call", e)
	}
	if !strings.Contains(e.Reason, "the classifier refused it") {
		t.Errorf("reason %q lost the harness's words", e.Reason)
	}
	if strings.Contains(e.Reason, token) {
		t.Errorf("reason %q kept a token-shaped value", e.Reason)
	}
	stored, err := s.SessionFor(ctx, in)
	if err != nil || stored == nil {
		t.Fatalf("the session's row: %v, %v", stored, err)
	}
	want := engine.Digest(stored, call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":"/p/libexec/planwright prompt-answer 12 allow"}`), Paths: map[string]string{}})
	if e.Digest != want {
		t.Errorf("digest %s is not the refused call's %s", e.Digest, want)
	}
}

// REQ-E1.13: two refusals of one verb for a program's mission control raise
// one failure naming the program, the kind and the verb.
func TestTwoRefusalsOfOneVerbRaiseOneFailure(t *testing.T) {
	s := open(t)
	ctx := context.Background()
	if err := s.PutSession(ctx, store.Session{ID: sid, Type: call.MissionControl, Program: "dotfiles"}); err != nil {
		t.Fatal(err)
	}
	h := &Hook{Store: s, Decide: verbs("push", "planwright verb push"), Verbs: []string{"push"}, Getenv: env(nil)}
	for range 2 {
		in := payload(t, map[string]any{
			"session_id": sid, "hook_event_name": "PermissionDenied", "tool_name": "Bash", "tool_use_id": "toolu_push",
			"tool_input": map[string]any{"command": "/p/libexec/planwright verb push --repo a/b --branch x"},
			"reason":     "refused",
		})
		if err := h.PermissionDenied(ctx, in); err != nil {
			t.Fatal(err)
		}
	}
	fs, err := s.VerbFailures(ctx)
	if err != nil || len(fs) != 1 || fs[0] != (store.VerbFailure{Program: "dotfiles", Kind: call.MissionControl, Verb: "push", Since: epoch, Refusals: 2}) {
		t.Errorf("open failures %+v, %v", fs, err)
	}
}

// A reason longer than the hook keeps is cut, so one refusal cannot write an
// unbounded line.
func TestALongRefusalReasonIsCut(t *testing.T) {
	s := open(t)
	h := &Hook{Store: s, Decide: verbs("launch", "planwright launch"), Verbs: []string{"launch"}}
	in := payload(t, map[string]any{"session_id": sid, "tool_name": "Bash",
		"tool_input": map[string]any{"command": "planwright launch w-1"}, "reason": strings.Repeat("né ", 4000)})
	if err := h.PermissionDenied(context.Background(), in); err != nil {
		t.Fatal(err)
	}
	es := logged(t, s)
	if len(es) != 1 {
		t.Fatalf("a long reason logged %d entries, want 1", len(es))
	}
	if len(es[0].Reason) > maxReason || !strings.HasPrefix(es[0].Reason, "né né ") {
		t.Errorf("a long reason was logged %d bytes long: %.40q", len(es[0].Reason), es[0].Reason)
	}
}

// REQ-E1.13: a token that straddles the cut is redacted whole, not cut into
// a stub the redaction no longer recognises.
func TestATokenAcrossTheCutIsRedacted(t *testing.T) {
	s := open(t)
	h := &Hook{Store: s, Decide: verbs("launch", "planwright launch"), Verbs: []string{"launch"}}
	token := "ghp_" + strings.Repeat("a1B2", 9)
	// Nine characters past the prefix: one short of what redaction matches.
	stub := token[:13]
	reason := strings.Repeat("x", maxReason-len(stub)-1) + " " + token + " tail"
	in := payload(t, map[string]any{"session_id": sid, "tool_name": "Bash",
		"tool_input": map[string]any{"command": "planwright launch w-1"}, "reason": reason})
	if err := h.PermissionDenied(context.Background(), in); err != nil {
		t.Fatal(err)
	}
	es := logged(t, s)
	if len(es) != 1 {
		t.Fatalf("the log holds %d entries, want 1", len(es))
	}
	if strings.Contains(es[0].Reason, stub) {
		t.Errorf("the reason kept part of a token cut at the bound: %q", es[0].Reason[len(es[0].Reason)-40:])
	}
}

// REQ-E1.13: a denial of a call that is not a core verb writes nothing, and
// so does one whose class is no verb the engine offers.
func TestADenialOfAnotherCallWritesNothing(t *testing.T) {
	s := open(t)
	ctx := context.Background()
	h := &Hook{Store: s, Decide: verbs("prompt-answer", "planwright prompt-answer"), Verbs: []string{"prompt-answer"}, Getenv: env(nil)}
	for name, fields := range map[string]map[string]any{
		"not a verb": {"session_id": sid, "tool_name": "Bash", "tool_input": map[string]any{"command": "curl https://example.com"}, "reason": "no"},
		"unreadable": {"session_id": sid, "tool_name": "Bash", "reason": "no"},
	} {
		if err := h.PermissionDenied(ctx, payload(t, fields)); err != nil {
			t.Fatalf("%s: %v", name, err)
		}
	}
	h.Verbs = nil
	in := payload(t, map[string]any{"session_id": sid, "tool_name": "Bash",
		"tool_input": map[string]any{"command": "planwright prompt-answer 1 allow"}, "reason": "no"})
	if err := h.PermissionDenied(ctx, in); err != nil {
		t.Fatal(err)
	}
	// An allow at another tier is no verb call, whatever its class.
	h.Verbs = []string{"prompt-answer"}
	h.Decide = func(row *call.Session, c call.Call) engine.Decision {
		return engine.Decision{Outcome: engine.Allow, Tier: engine.TierParser, Class: "prompt-answer", Digest: engine.Digest(row, c)}
	}
	if err := h.PermissionDenied(ctx, in); err != nil {
		t.Fatal(err)
	}
	if es := logged(t, s); len(es) != 0 {
		t.Errorf("denials of calls that are no core verb wrote %+v", es)
	}
}

// A payload past the bound is not parsed: it is logged as unreadable.
func TestAnOversizedPayloadIsUnreadable(t *testing.T) {
	big := strings.NewReader(`{"session_id":"` + sid + `","tool_name":"Bash","tool_input":{"command":"` + strings.Repeat("x", MaxPayload) + `"}}`)
	b, err := Read(big)
	if err != nil {
		t.Fatal(err)
	}
	s := open(t)
	h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(nil)}
	if err := h.PreToolUse(context.Background(), b); err != nil {
		t.Fatal(err)
	}
	if es := logged(t, s); len(es) != 1 || es[0].Class != "unreadable" {
		t.Errorf("an oversized payload logged %+v", es)
	}
}

// Names the payload supplies are bounded and kept printable in the log, so
// an entry stays one bounded line; the digest is still of the call as given.
func TestPayloadNamesAreBoundedInTheLog(t *testing.T) {
	s := open(t)
	h := &Hook{Store: s, Decide: floorOnly()}
	in := payload(t, map[string]any{"session_id": sid, "tool_name": "Ba\x1bsh\n", "tool_use_id": strings.Repeat("é", 200),
		"tool_input": map[string]any{"command": "ls"}})
	if err := h.PreToolUse(context.Background(), in); err != nil {
		t.Fatal(err)
	}
	es := logged(t, s)
	if len(es) != 1 {
		t.Fatalf("the log holds %d decisions, want 1", len(es))
	}
	if es[0].Tool != "Bash" {
		t.Errorf("the tool is logged as %q", es[0].Tool)
	}
	if use := es[0].ToolUse; len(use) > 128 || use == "" || strings.Trim(use, "é") != "" {
		t.Errorf("the tool use id is logged as %q", use)
	}
	want := engine.Digest(nil, call.Call{Tool: "Ba\x1bsh\n", Input: json.RawMessage(`{"command":"ls"}`), Paths: map[string]string{}})
	if es[0].Digest != want {
		t.Errorf("digest %s, want the digest of the call as given %s", es[0].Digest, want)
	}
}

// A mark is a plain file directly in the fleet home's tower-sessions
// directory, which defaults to the plugin data directory's fleet home.
func TestSessionMarksAreReadFromTheFleetHome(t *testing.T) {
	data := t.TempDir()
	marks := filepath.Join(data, "fleet", "tower-sessions")
	if err := os.MkdirAll(filepath.Join(marks, "a-directory"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(marks, sid), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	for name, c := range map[string]struct {
		vars map[string]string
		id   string
		want string
	}{
		"the plugin data fleet home": {map[string]string{"CLAUDE_PLUGIN_DATA": data}, sid, call.Tower},
		"a relative fleet home":      {map[string]string{"PLANWRIGHT_FLEET_STATE_DIR": "fleet"}, sid, ""},
		"no fleet home":              {nil, sid, ""},
		"a mark that is a directory": {map[string]string{"CLAUDE_PLUGIN_DATA": data}, "a-directory", ""},
		"an id that is a path":       {map[string]string{"CLAUDE_PLUGIN_DATA": data}, "../tower-sessions/" + sid, ""},
		"a hidden name":              {map[string]string{"CLAUDE_PLUGIN_DATA": data}, ".", ""},
		"no id":                      {map[string]string{"CLAUDE_PLUGIN_DATA": data}, "", ""},
	} {
		h := &Hook{Getenv: env(c.vars)}
		if got := h.kind(nil, c.id, ""); got != c.want {
			t.Errorf("%s: kind %q, want %q", name, got, c.want)
		}
	}
	if got := (&Hook{}).kind(nil, sid, ""); got != "" {
		t.Errorf("a hook with no environment typed the session %q", got)
	}
}

// With no fleet state directory and no plugin data directory, the fleet home
// is the one the Claude directory's planwright manifest names, as
// scripts/tower-session.sh resolves it, so a mark it writes there is read.
func TestSessionMarksFollowTheManifestFleetHome(t *testing.T) {
	claude := func(manifest string) string {
		t.Helper()
		dir := t.TempDir()
		if err := os.MkdirAll(filepath.Join(dir, "planwright", "planwright", "fleet", "tower-sessions"), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "planwright", "planwright", "fleet", "tower-sessions", sid), nil, 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "planwright", "plugin.json"), []byte(manifest), 0o600); err != nil {
			t.Fatal(err)
		}
		return dir
	}
	named := claude(`{"name": "planwright", "author": {"name": "someone"}}`)
	home := t.TempDir()
	if err := os.Symlink(claude(`{"name":"planwright"}`), filepath.Join(home, ".claude")); err != nil {
		t.Fatal(err)
	}
	for name, c := range map[string]struct {
		vars map[string]string
		want string
	}{
		"the Claude directory's manifest": {map[string]string{"CLAUDE_DIR": named}, call.Tower},
		"the home's Claude directory":     {map[string]string{"HOME": home}, call.Tower},
		"a name that is a path":           {map[string]string{"CLAUDE_DIR": claude(`{"name":"../planwright"}`)}, ""},
		"a name with an option's dash":    {map[string]string{"CLAUDE_DIR": claude(`{"name":"-planwright"}`)}, ""},
		"no manifest":                     {map[string]string{"CLAUDE_DIR": t.TempDir()}, ""},
		"a manifest that is no JSON":      {map[string]string{"CLAUDE_DIR": claude(`name=planwright`)}, ""},
	} {
		h := &Hook{Getenv: env(c.vars)}
		if got := h.kind(nil, sid, ""); got != c.want {
			t.Errorf("%s: kind %q, want %q", name, got, c.want)
		}
	}
}

// A denial event that cannot be read names no call, so it writes nothing.
func TestAnUnreadableDenialWritesNothing(t *testing.T) {
	s := open(t)
	h := &Hook{Store: s, Decide: verbs("prompt-answer", "planwright prompt-answer"), Verbs: []string{"prompt-answer"}}
	if err := h.PermissionDenied(context.Background(), []byte(`{"session_id":`)); err != nil {
		t.Fatal(err)
	}
	if es := logged(t, s); len(es) != 0 {
		t.Errorf("an unreadable denial wrote %+v", es)
	}
}

// REQ-E1.17: a call to the harness's messaging tool aimed at an attended
// session, or to its notification tool, is refused by the engine; one to a
// launched session is not.
func TestMessagingToolsAimedAtAPersonAreRefused(t *testing.T) {
	s := open(t)
	ctx := context.Background()
	if err := s.RegisterSelf(ctx, store.Session{ID: "pane", Type: call.MissionControl, Program: "alpha"}); err != nil {
		t.Fatal(err)
	}
	if err := s.LaunchSession(ctx, store.Session{ID: sid, Type: call.HeadlessWorker, Program: "alpha"}, store.Launch{Launcher: "pane"}); err != nil {
		t.Fatal(err)
	}
	if err := s.LaunchSession(ctx, store.Session{ID: "peer", Type: call.HeadlessWorker, Program: "alpha"}, store.Launch{Launcher: "pane"}); err != nil {
		t.Fatal(err)
	}
	h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(nil)}
	for _, c := range []struct {
		tool string
		in   map[string]any
		want engine.Outcome
	}{
		{"SendMessage", map[string]any{"to": "pane", "message": "a relay"}, engine.Deny},
		{"SendMessage", map[string]any{"to": "operator", "message": "a relay"}, engine.Deny},
		{"PushNotification", map[string]any{"message": "done"}, engine.Deny},
		{"SendMessage", map[string]any{"to": "peer", "message": "a steer"}, engine.Ask},
	} {
		in := payload(t, map[string]any{"session_id": sid, "hook_event_name": "PreToolUse", "tool_name": c.tool, "tool_input": c.in})
		if err := h.PreToolUse(ctx, in); err != nil {
			t.Fatal(err)
		}
		es := logged(t, s)
		e := es[len(es)-1]
		if e.Outcome != string(c.want) || (c.want == engine.Deny && (e.Tier != string(engine.TierFloor) || e.Class != "message")) {
			t.Errorf("%s %v: %+v, want %s", c.tool, c.in, e, c.want)
		}
	}
}
