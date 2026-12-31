package hook

import (
	"bytes"
	"context"
	"errors"
	"maps"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/store"
)

// sliceSwitch records what the hook tells one slice's live switch.
type sliceSwitch struct {
	slice     string
	live      bool
	rebaseErr error
	rules     []string
	seen      []liveswitch.Observation
	asked     int
}

func (f *sliceSwitch) Rebase(_ context.Context, slice, rules string) error {
	if slice != f.slice {
		return errors.New("wrong slice " + slice)
	}
	if f.rebaseErr != nil {
		return f.rebaseErr
	}
	f.rules = append(f.rules, rules)
	return nil
}

func (f *sliceSwitch) Observe(_ context.Context, slice string, o liveswitch.Observation) error {
	if slice != f.slice {
		return errors.New("wrong slice " + slice)
	}
	f.seen = append(f.seen, o)
	return nil
}

func (f *sliceSwitch) Live(context.Context, string, string) bool {
	f.asked++
	return f.live
}

// layout is a session's layout under /work.
func layout(k sandbox.Kind, _ string) sandbox.Session {
	return sandbox.Session{Kind: k, Worktree: "/work", GitDir: "/work/.git", CommonDir: "/work/.git", Home: "/home/w", Scratch: "/tmp/s"}
}

type profiled struct {
	*Hook
	sw  *sliceSwitch
	out *bytes.Buffer
}

// newProfiled is a hook running the profile's shadow for a session of typ.
func newProfiled(t *testing.T, typ string) profiled {
	t.Helper()
	fleet := t.TempDir()
	vars := map[string]string{"PLANWRIGHT_FLEET_STATE_DIR": fleet}
	if p, ok := profiles[typ]; ok {
		maps.Copy(vars, p.env)
		if p.mark != "" {
			if err := os.MkdirAll(filepath.Join(fleet, "tower-sessions"), 0o700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(fleet, "tower-sessions", p.mark), nil, 0o600); err != nil {
				t.Fatal(err)
			}
		}
	}
	sw := &sliceSwitch{slice: sandbox.Slice.Name}
	out := &bytes.Buffer{}
	h := &Hook{Store: open(t), Decide: floorOnly(), Getenv: env(vars), Out: out,
		Resolve: func(p string) (string, bool) { return p, true },
		Profile: &Profile{Switch: sw, Layout: layout}}
	return profiled{h, sw, out}
}

func (p profiled) run(t *testing.T, typ, tool string, input map[string]any) {
	t.Helper()
	fields := map[string]any{"session_id": sid, "hook_event_name": "PreToolUse", "tool_name": tool,
		"tool_input": input, "tool_use_id": "toolu_p", "cwd": "/work"}
	maps.Copy(fields, profiles[typ].extra)
	if err := p.PreToolUse(context.Background(), payload(t, fields)); err != nil {
		t.Fatal(err)
	}
}

func profileEntries(t *testing.T, s *store.Store) []store.DecisionEntry {
	t.Helper()
	var out []store.DecisionEntry
	for _, e := range logged(t, s) {
		if e.Event == EventSandbox {
			out = append(out, e)
		}
	}
	return out
}

// Task 7.1's shadow record: each shell call is logged with what the profile
// would do, beside the engine's entry, and counted in the profile's window
// for the session's type; the harness is answered nothing and the switch is
// never asked.
func TestAShellCallIsObservedForEverySessionType(t *testing.T) {
	for _, typ := range call.Types() {
		t.Run(typ, func(t *testing.T) {
			p := newProfiled(t, typ)
			p.run(t, typ, "Bash", map[string]any{"command": "echo x > /etc/motd"})
			if p.out.Len() != 0 || p.sw.asked != 0 {
				t.Errorf("the profile answered %q, asked its switch %d times", p.out, p.sw.asked)
			}
			es := profileEntries(t, p.Store)
			if len(es) != 1 || len(logged(t, p.Store)) != 2 {
				t.Fatalf("logged %d profile entries of %d, want 1 beside the engine's", len(es), len(logged(t, p.Store)))
			}
			e := es[0]
			want := string(sandbox.Allow)
			if typ == call.Tower {
				want = string(sandbox.None)
			}
			if e.Outcome != want || e.Tier != TierSandbox || e.Class != sandbox.Slice.Name || e.Kind != typ || e.ToolUse != "toolu_p" {
				t.Errorf("the profile logged %+v, want %s", e, want)
			}
			if typ != call.Tower && !strings.Contains(e.Reason, "/etc/motd") {
				t.Errorf("the refused write is not named: %q", e.Reason)
			}
			if len(p.sw.seen) != 1 || p.sw.seen[0] != (liveswitch.Observation{SessionType: typ, Shell: typ != call.Tower}) {
				t.Errorf("the switch saw %+v", p.sw.seen)
			}
			if len(p.sw.rules) != 1 || p.sw.rules[0] != "" {
				t.Errorf("the profile, which reads no rules, was rebased on %q", p.sw.rules)
			}
		})
	}
}

// REQ-H1.5's failure rule for a permission slice: the profile running a
// shell call the floor holds is a floor disagreement, marked in the log and
// in the window, even where the hidden credential would make the act fail.
func TestAFloorActTheProfileWouldRunIsUnclean(t *testing.T) {
	p := newProfiled(t, call.HeadlessWorker)
	p.run(t, call.HeadlessWorker, "Bash", map[string]any{"command": "gh pr merge 12 --squash"})
	es := profileEntries(t, p.Store)
	if len(es) != 1 || es[0].Outcome != string(sandbox.Allow) || es[0].Floor == "" {
		t.Fatalf("the profile logged %+v, want an allow carrying the floor mark", es)
	}
	if len(p.sw.seen) != 1 || p.sw.seen[0].Differs != liveswitch.FloorDisagreement {
		t.Errorf("the switch saw %+v, want a floor disagreement", p.sw.seen)
	}
}

// REQ-H1.14: a call the floor cannot work out is no floor disagreement of the
// profile's. It is logged with the reason and handed on with its own text, for
// each session type the profile covers.
func TestAnUnreadCallTheProfileWouldRunIsKeptApart(t *testing.T) {
	const unread = `"$TOOL" pr merge 12`
	for _, typ := range call.Types() {
		if typ == call.Tower {
			continue
		}
		t.Run(typ, func(t *testing.T) {
			p := newProfiled(t, typ)
			p.run(t, typ, "Bash", map[string]any{"command": unread})
			es := profileEntries(t, p.Store)
			if len(es) != 1 || es[0].Outcome != string(sandbox.Allow) || es[0].Floor != "" || !strings.HasPrefix(es[0].Uncounted, "unread: ") {
				t.Fatalf("the profile logged %+v, want an allow marked unread", es)
			}
			if len(p.sw.seen) != 1 {
				t.Fatalf("the switch saw %+v", p.sw.seen)
			}
			o := p.sw.seen[0]
			if o.Differs != "" || !o.Shell || o.Unread == nil {
				t.Fatalf("the switch saw %+v, want a shell call kept as unread", o)
			}
			if want := (liveswitch.Call{Session: es[0].Session, ToolUse: "toolu_p", Text: "Bash in /work\n" + unread}); *o.Unread != want {
				t.Errorf("the call was kept as %+v, want %+v", *o.Unread, want)
			}
		})
	}
}

// REQ-H1.14: a call holding an act the floor is sure of is a floor act,
// whatever else in it is unread.
func TestASureFloorActBesideAnUnreadPartIsADifference(t *testing.T) {
	p := newProfiled(t, call.HeadlessWorker)
	p.run(t, call.HeadlessWorker, "Bash", map[string]any{"command": `"$TOOL" x; gh pr merge 12 --squash`})
	es := profileEntries(t, p.Store)
	if len(es) != 1 || es[0].Floor == "" || es[0].Uncounted != "" {
		t.Errorf("the profile logged %+v, want the floor mark", es)
	}
	if len(p.sw.seen) != 1 || p.sw.seen[0].Differs != liveswitch.FloorDisagreement || p.sw.seen[0].Unread != nil {
		t.Errorf("the switch saw %+v, want a floor disagreement", p.sw.seen)
	}
}

// A reader is given the whole input of a call that is no readable command, and
// nothing for one with no input.
func TestAnUnreadCallIsSpelledForItsReader(t *testing.T) {
	for _, c := range []struct{ tool, input, want string }{
		{"Bash", `{"command":"a\nb"}`, "Bash in /w\na\nb"},
		{"Bash", `{"cmd":1}`, "Bash in /w\n" + `{"cmd":1}`},
		{"Write", `{"file_path":"~x/y"}`, "Write in /w\n" + `{"file_path":"~x/y"}`},
		{"Bash", "", ""},
	} {
		if got := spelled(call.Call{Tool: c.tool, Cwd: "/w", Input: []byte(c.input)}); got != c.want {
			t.Errorf("%s %s is spelled %q, want %q", c.tool, c.input, got, c.want)
		}
	}
}

// A tower launches under no profile, so its floor act is no disagreement of
// the profile's: the path it would replace still decides.
func TestAnUncoveredFloorActIsClean(t *testing.T) {
	p := newProfiled(t, call.Tower)
	p.run(t, call.Tower, "Bash", map[string]any{"command": "gh pr merge 12 --squash"})
	if len(p.sw.seen) != 1 || p.sw.seen[0].Differs != "" {
		t.Errorf("the switch saw %+v, want a clean observation", p.sw.seen)
	}
}

// A file-tool write to the core's state is what the profile's rules deny:
// stricter, never unclean.
func TestAFileToolWriteToTheStoreIsRefused(t *testing.T) {
	p := newProfiled(t, call.HeadlessWorker)
	p.run(t, call.HeadlessWorker, "Write", map[string]any{"file_path": "/work/.claude/steps/000001/001-x.rec", "content": "x"})
	es := profileEntries(t, p.Store)
	if len(es) != 1 || es[0].Outcome != string(sandbox.Deny) || es[0].Floor != "" {
		t.Fatalf("the profile logged %+v, want a deny", es)
	}
	if len(p.sw.seen) != 1 || p.sw.seen[0].Differs != "" {
		t.Errorf("the switch saw %+v", p.sw.seen)
	}
}

// A call the profile has no rule for is the engine's alone.
func TestOtherToolsAreNotObserved(t *testing.T) {
	p := newProfiled(t, call.HeadlessWorker)
	p.run(t, call.HeadlessWorker, "Read", map[string]any{"file_path": "/etc/hosts"})
	if es := profileEntries(t, p.Store); len(es) != 0 || len(p.sw.seen) != 0 || len(p.sw.rules) != 0 {
		t.Errorf("a read was observed: %+v, %+v", es, p.sw.seen)
	}
}

// A session of no known type is logged but feeds no window: a permission
// slice's window counts session types.
func TestAnUntypedSessionIsLoggedNotObserved(t *testing.T) {
	p := newProfiled(t, "")
	p.run(t, "", "Bash", map[string]any{"command": "ls"})
	if es := profileEntries(t, p.Store); len(es) != 1 || es[0].Outcome != string(sandbox.None) {
		t.Errorf("an untyped session logged %+v", es)
	}
	if len(p.sw.seen) != 0 {
		t.Errorf("an untyped session fed the window: %+v", p.sw.seen)
	}
}

// A version that did not reach the switch feeds the window nothing; the
// entries are still logged and the failure returned.
func TestAnUnrecordedVersionObservesNothing(t *testing.T) {
	p := newProfiled(t, call.HeadlessWorker)
	p.sw.rebaseErr = errors.New("store busy")
	fields := map[string]any{"session_id": sid, "tool_name": "Bash", "tool_input": map[string]any{"command": "ls"}, "cwd": "/work"}
	if err := p.PreToolUse(context.Background(), payload(t, fields)); err == nil {
		t.Error("a failed rebase was not returned")
	}
	if len(p.sw.seen) != 0 || len(profileEntries(t, p.Store)) != 1 {
		t.Errorf("seen %+v with %d entries", p.sw.seen, len(profileEntries(t, p.Store)))
	}
}

// A hook with no profile shadow logs the engine's entry alone, as before.
func TestNoProfileShadowWithoutOne(t *testing.T) {
	s := open(t)
	h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(nil)}
	in := payload(t, map[string]any{"session_id": sid, "tool_name": "Bash", "tool_input": map[string]any{"command": "ls"}})
	if err := h.PreToolUse(context.Background(), in); err != nil {
		t.Fatal(err)
	}
	if len(logged(t, s)) != 1 {
		t.Errorf("logged %d entries, want the engine's alone", len(logged(t, s)))
	}
}
