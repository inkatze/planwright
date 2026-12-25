package store

import (
	"slices"
	"strings"
	"testing"
	"time"
)

const worker = "headless-worker"

var (
	differed  = Tally{SessionType: worker, Differs: "floor", Seen: 1}
	byGuard   = Tally{SessionType: worker, Uncounted: StoppedByGuard, Seen: 1}
	byProfile = Tally{SessionType: worker, Uncounted: StoppedByRule, Seen: 1}
	stillOpen = Tally{SessionType: worker, Uncounted: Unread, Seen: 1}
)

// rules are stops that differ in their target alone.
func rules(targets ...string) []Stop {
	var out []Stop
	for _, t := range targets {
		out = append(out, Stop{Rule: "hides", Tool: "gh", Target: t})
	}
	return out
}

// act records a floor act the slice allowed, which the rules named together
// would stop.
func (s *Store) act(t *testing.T, use string, stops ...string) {
	t.Helper()
	if err := s.ObserveShadow(t.Context(), sandboxed, Observed{
		SessionType: worker, Differs: "floor", Shell: true, Host: "h", Session: "s", ToolUse: use, Stops: rules(stops...),
	}); err != nil {
		t.Fatal(err)
	}
}

func (s *Store) refuse(t *testing.T, session, use string) {
	t.Helper()
	if err := s.GuardRefused(t.Context(), session, use, "policy-guard"); err != nil {
		t.Fatal(err)
	}
}

func (s *Store) prove(t *testing.T, host, version string, stops ...string) {
	t.Helper()
	if err := s.ProveSandbox(t.Context(), host, sandboxed, version, rules(stops...)); err != nil {
		t.Fatal(err)
	}
}

func (s *Store) holds(t *testing.T, want ...Tally) {
	t.Helper()
	sw, err := s.ReadSwitch(t.Context(), sandboxed)
	if err != nil {
		t.Fatal(err)
	}
	if sw.Window == nil || !slices.Equal(sw.Window.Tallies, want) {
		t.Errorf("the window holds %+v, want %+v", sw.Window, want)
	}
}

// versioned is a store whose slice is judged by the version "v".
func versioned(t *testing.T) *Store {
	t.Helper()
	s := open(t, options(t))
	if _, err := s.change(t, SwitchWrite{Version: "v"}); err != nil {
		t.Fatal(err)
	}
	return s
}

// REQ-H1.14: a guard's denial of the very call, by its session and tool-use
// id, stops it, whether it is recorded before the call or after it.
func TestAGuardsRefusalStopsItsOwnCall(t *testing.T) {
	t.Run("after", func(t *testing.T) {
		s := versioned(t)
		s.act(t, "u")
		s.holds(t, differed)
		s.refuse(t, "s", "u")
		s.holds(t, byGuard)
		s.refuse(t, "s", "u")
		s.holds(t, byGuard)
	})
	t.Run("before", func(t *testing.T) {
		s := versioned(t)
		s.refuse(t, "s", "u")
		s.act(t, "u")
		s.holds(t, byGuard)
	})
	t.Run("another call", func(t *testing.T) {
		s := versioned(t)
		s.refuse(t, "s", "other")
		s.refuse(t, "elsewhere", "u")
		s.act(t, "u")
		s.holds(t, differed)
	})
	t.Run("a call with no id", func(t *testing.T) {
		s := versioned(t)
		if err := s.GuardRefused(t.Context(), "s", "", "policy-guard"); err != nil {
			t.Fatal(err)
		}
		s.act(t, "")
		s.holds(t, differed)
	})
}

// REQ-H1.14: a recorded sandbox run stops a call only when it showed every
// rule the call needs, on the window's host and for its version.
func TestASandboxRunStopsWhatItShowed(t *testing.T) {
	for name, tc := range map[string]struct {
		needs, shown  []string
		host, version string
		want          Tally
	}{
		"its one rule":       {[]string{"a"}, []string{"a", "b"}, "h", "v", byProfile},
		"every rule":         {[]string{"a", "b"}, []string{"a", "b"}, "h", "v", byProfile},
		"one rule not shown": {[]string{"a", "b"}, []string{"a"}, "h", "v", differed},
		"no rule known":      {nil, []string{"a"}, "h", "v", differed},
		"another host":       {[]string{"a"}, []string{"a"}, "h2", "v", differed},
		"another version":    {[]string{"a"}, []string{"a"}, "h", "v2", differed},
	} {
		t.Run(name, func(t *testing.T) {
			after := versioned(t)
			after.act(t, "u", tc.needs...)
			after.prove(t, tc.host, tc.version, tc.shown...)
			after.holds(t, tc.want)

			before := versioned(t)
			before.prove(t, tc.host, tc.version, tc.shown...)
			before.act(t, "u", tc.needs...)
			before.holds(t, tc.want)
		})
	}
}

// REQ-H1.14: a stop shown for one rule, tool and target counts for no other.
func TestAStopCountsForItsOwnRuleToolAndTarget(t *testing.T) {
	needs := Stop{Rule: "hides", Tool: "gh", Target: "~/.config/gh"}
	for name, tc := range map[string]struct {
		shown Stop
		want  Tally
	}{
		"the same":       {needs, byProfile},
		"another rule":   {Stop{Rule: "denies", Tool: needs.Tool, Target: needs.Target}, differed},
		"another tool":   {Stop{Rule: needs.Rule, Tool: "curl", Target: needs.Target}, differed},
		"another target": {Stop{Rule: needs.Rule, Tool: needs.Tool, Target: "~/.netrc"}, differed},
		"parts moved":    {Stop{Rule: `hides","gh`, Tool: "x", Target: needs.Target}, differed},
	} {
		t.Run(name, func(t *testing.T) {
			s := versioned(t)
			if err := s.ObserveShadow(t.Context(), sandboxed, Observed{
				SessionType: worker, Differs: "floor", Host: "h", Session: "s", ToolUse: "u", Stops: []Stop{needs},
			}); err != nil {
				t.Fatal(err)
			}
			if err := s.ProveSandbox(t.Context(), "h", sandboxed, "v", []Stop{tc.shown}); err != nil {
				t.Fatal(err)
			}
			s.holds(t, tc.want)
		})
	}
	s := versioned(t)
	for _, short := range []Stop{{Tool: "gh", Target: "x"}, {Rule: "hides", Target: "x"}, {Rule: "hides", Tool: "gh"}} {
		if err := s.ProveSandbox(t.Context(), "h", sandboxed, "v", []Stop{short}); err == nil {
			t.Errorf("a stop missing a part was recorded: %+v", short)
		}
	}
}

// REQ-H1.14: an unread call a guard denied is stopped and leaves the unread
// ones; one no guard denied stays unread whatever a sandbox run showed.
func TestAnUnreadCallIsStoppedByAGuardAlone(t *testing.T) {
	s := versioned(t)
	s.unread(t, "x")
	s.prove(t, "h", "v", "a")
	s.holds(t, stillOpen)
	s.refuse(t, "s", "u")
	s.holds(t, byGuard)
	if sw, err := s.change(t, SwitchWrite{Sample: 5}); err != nil || len(sw.Window.Draw.Calls) != 0 || sw.Window.Draw.Unread[worker] != 0 {
		t.Errorf("the draw holds %+v, %v; want no stopped call", sw.Window.Draw, err)
	}
}

// REQ-H1.14: a drawn call that is a floor act is no difference once a guard's
// denial of it is recorded, before its verdict or after.
func TestAStoppedDrawnCallIsNoDifference(t *testing.T) {
	for _, first := range []bool{true, false} {
		s := versioned(t)
		s.unread(t, "x")
		sw, err := s.change(t, SwitchWrite{Sample: 1})
		if err != nil {
			t.Fatal(err)
		}
		if first {
			s.refuse(t, "s", "u")
		}
		if _, err := s.change(t, SwitchWrite{Settle: []Settled{{ID: sw.Window.Draw.Calls[0].ID, Verdict: "floor", Reader: "r", Differs: "floor"}}}); err != nil {
			t.Fatal(err)
		}
		if !first {
			s.holds(t, differed, stillOpen)
			s.refuse(t, "s", "u")
		}
		s.holds(t, byGuard)
	}
}

// REQ-H1.14: what stopped an act is on record by the window's end or not at
// all: a later record changes no ended window.
func TestAnEndedWindowTakesNoLaterStop(t *testing.T) {
	s := versioned(t)
	s.act(t, "u", "a")
	if _, err := s.change(t, SwitchWrite{EndWindow: true}); err != nil {
		t.Fatal(err)
	}
	s.refuse(t, "s", "u")
	s.prove(t, "h", "v", "a")
	sw, err := s.ReadSwitch(t.Context(), sandboxed)
	if err != nil || len(sw.Ended) != 1 || !slices.Equal(sw.Ended[0].Tallies, []Tally{differed}) {
		t.Errorf("the ended window holds %+v, %v; want the act a difference", sw.Ended, err)
	}
}

// REQ-H1.14: each stopped act is logged with what stopped it.
func TestAStoppedActIsLogged(t *testing.T) {
	s := versioned(t)
	s.act(t, "u")
	s.act(t, "w", "a")
	s.refuse(t, "s", "u")
	s.prove(t, "h", "v", "a")
	entries, err := s.Decisions(t.Context(), epoch.Add(-time.Hour), epoch.Add(time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, e := range entries {
		if e.Outcome == "stopped" && e.Session == "s" && e.Class == sandboxed {
			got = append(got, e.ToolUse+": "+e.Uncounted)
		}
	}
	if want := []string{"u: " + StoppedByGuard, "w: " + StoppedByRule}; !slices.Equal(got, want) {
		t.Errorf("logged as stopped %q, want %q", got, want)
	}
}

// A refusal no call ever joins does not stay for good.
func TestOldRefusalsGo(t *testing.T) {
	o := options(t)
	s := open(t, o)
	s.refuse(t, "s", "old")
	if _, err := s.db.ExecContext(t.Context(), "UPDATE guard_refusals SET at=at-?", int64((refusalLife+time.Minute)/time.Second)); err != nil {
		t.Fatal(err)
	}
	s.refuse(t, "s", "new")
	if got := s.one(t, "SELECT group_concat(tool_use) FROM guard_refusals"); got != "new" {
		t.Errorf("the refusals kept are of %q, want the new one alone", got)
	}
}

// REQ-H1.14: calls an older store kept stay as they were counted, none of them
// stopped by the upgrade.
func TestCallsAnOlderStoreKeptAreNotStopped(t *testing.T) {
	before := slices.IndexFunc(migrations, func(m string) bool { return strings.Contains(m, "CREATE TABLE guard_refusals") })
	o := options(t)
	old, err := openWith(t.Context(), o, migrations[:before])
	if err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{
		"INSERT INTO live_switches (slice, state, version, at) VALUES ('" + sandboxed + "','off','v',1)",
		"INSERT INTO shadow_windows (slice, opened, version, host) VALUES ('" + sandboxed + "',1,'v','h')",
		"INSERT INTO shadow_tallies (window, session_type, differs, seen) VALUES (1,'" + worker + "','floor',1)",
		"INSERT INTO shadow_counts (window, session_type, what, seen) VALUES (1,'" + worker + "','unread',1)",
		"INSERT INTO shadow_calls (id, window, mark, session_type, session, tool_use, text, at) VALUES ('a',1,'unread','" + worker + "','s','u','x',1)",
	} {
		if _, err := old.db.ExecContext(t.Context(), q); err != nil {
			t.Fatal(err)
		}
	}
	if err := old.Close(); err != nil {
		t.Fatal(err)
	}
	s := open(t, o)
	if n := s.one(t, "SELECT count(*) FROM shadow_calls WHERE stops IS NULL AND stopped IS NULL AND differs IS NULL"); n != "1" {
		t.Errorf("%s kept calls read as not judged, want 1", n)
	}
	s.prove(t, "h", "v", "a")
	s.holds(t, differed, stillOpen)
	s.refuse(t, "s", "u")
	s.holds(t, differed, byGuard)
}
