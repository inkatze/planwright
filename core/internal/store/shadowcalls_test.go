package store

import (
	"slices"
	"strings"
	"testing"
	"time"
)

const sandboxed = "sandbox-profile"

// unread counts an unread shell call in the slice's window.
func (s *Store) unread(t *testing.T, text string) {
	t.Helper()
	if err := s.ObserveShadow(t.Context(), sandboxed, Observed{
		SessionType: "headless-worker", Uncounted: Unread, Shell: true, Host: "h", Session: "s", ToolUse: "u", Text: text,
	}); err != nil {
		t.Fatal(err)
	}
}

// change writes one change to the slice's switch and gives the switch after it.
func (s *Store) change(t *testing.T, w SwitchWrite) (Switch, error) {
	t.Helper()
	w.State = SwitchOff
	err := s.UpdateSwitch(t.Context(), sandboxed, nil, func(Switch, time.Time) (*SwitchWrite, error) { return &w, nil })
	sw, rerr := s.ReadSwitch(t.Context(), sandboxed)
	if rerr != nil {
		t.Fatal(rerr)
	}
	return sw, err
}

// REQ-H1.14: an unread call is tallied apart from the differences, and kept
// with its credentials masked until its window forgets it.
func TestAnUnreadCallIsKeptMasked(t *testing.T) {
	s := open(t, options(t))
	token := "ghp_" + strings.Repeat("a", 36)
	s.unread(t, "x=$(fetch "+token+")")
	sw, err := s.change(t, SwitchWrite{Sample: 5})
	if err != nil {
		t.Fatal(err)
	}
	w := sw.Window
	if want := []Tally{{SessionType: "headless-worker", Uncounted: Unread, Seen: 1}}; !slices.Equal(w.Tallies, want) {
		t.Errorf("tallies %+v, want %+v", w.Tallies, want)
	}
	if w.Shell["headless-worker"] != 1 || w.Unread()["headless-worker"] != 1 || w.Host != "h" {
		t.Errorf("shell %v, unread %v, host %q", w.Shell, w.Unread(), w.Host)
	}
	if len(w.Draw.Calls) != 1 || strings.Contains(w.Draw.Calls[0].Text, token) || !strings.Contains(w.Draw.Calls[0].Text, "x=$(fetch ") {
		t.Fatalf("drew %+v; want the one call, its token masked", w.Draw.Calls)
	}
	if sw, err = s.change(t, SwitchWrite{Forget: true}); err != nil || sw.Window.Draw.Calls[0].Text != "" {
		t.Errorf("forgotten, the call still says %q, %v", sw.Window.Draw.Calls[0].Text, err)
	}
}

// REQ-H1.14: the end of a window removes the text of every call it kept.
func TestAnEndedWindowKeepsNoText(t *testing.T) {
	s := open(t, options(t))
	s.unread(t, "one")
	s.unread(t, "two")
	if _, err := s.change(t, SwitchWrite{EndWindow: true}); err != nil {
		t.Fatal(err)
	}
	if n := s.one(t, "SELECT count(*) FROM shadow_calls WHERE text IS NOT NULL"); n != "0" {
		t.Errorf("%s calls of the ended window keep their text", n)
	}
}

// REQ-H1.14: the sample is drawn once, at random and from what was logged by
// then, the window's counts kept as they stood.
func TestTheSampleIsDrawnOnce(t *testing.T) {
	s := open(t, options(t))
	for range 40 {
		s.unread(t, "x")
	}
	sw, err := s.change(t, SwitchWrite{Sample: 10})
	if err != nil {
		t.Fatal(err)
	}
	if n := len(sw.Window.Draw.Calls); n != 10 {
		t.Fatalf("drew %d calls, want 10", n)
	}
	first := s.one(t, "SELECT group_concat(id) FROM (SELECT id FROM shadow_calls ORDER BY rowid LIMIT 10)")
	drawn := s.one(t, "SELECT group_concat(id) FROM (SELECT id FROM shadow_calls WHERE drawn=1 ORDER BY rowid)")
	if first == drawn {
		t.Error("the sample is the first calls logged, not a random one")
	}
	s.unread(t, "later")
	if _, err := s.change(t, SwitchWrite{Sample: 10}); err == nil {
		t.Error("a second sample was drawn")
	}
	if sw, err = s.change(t, SwitchWrite{}); err != nil {
		t.Fatal(err)
	}
	if w := sw.Window; w.Draw.Unread["headless-worker"] != 40 || w.Draw.Shell["headless-worker"] != 40 || w.Unread()["headless-worker"] != 41 || len(w.Draw.Calls) != 10 {
		t.Errorf("after a later call: drawn at %v of %v, %d calls, %v now", w.Draw.Unread, w.Draw.Shell, len(w.Draw.Calls), w.Unread())
	}
}

// REQ-H1.14: the first verdict and the first ruling on a call stand, only a
// drawn call takes either, and a difference joins the window.
func TestADrawnCallKeepsItsFirstVerdict(t *testing.T) {
	s := open(t, options(t))
	s.unread(t, "one")
	sw, err := s.change(t, SwitchWrite{Sample: 1, Turn: "runner"})
	if err != nil {
		t.Fatal(err)
	}
	id := sw.Window.Draw.Calls[0].ID
	if _, err := s.change(t, SwitchWrite{Settle: []Settled{{ID: "0000000000000000", Verdict: "harmless", Reader: "r"}}}); err == nil {
		t.Error("a call that was not drawn took a verdict")
	}
	for _, v := range []Settled{
		{ID: id, Verdict: "unsure", Reader: "r1", Shown: true},
		{ID: id, Verdict: "harmless", Reader: "r2"},
		{ID: id, Ruling: "floor", RuledBy: "op", Differs: "floor"},
		{ID: id, Ruling: "harmless", RuledBy: "op2"},
	} {
		if sw, err = s.change(t, SwitchWrite{Settle: []Settled{v}}); err != nil {
			t.Fatal(err)
		}
	}
	c := sw.Window.Draw.Calls[0]
	if c.Verdict != "unsure" || c.Reader != "r1" || c.Ruling != "floor" || !c.Shown.Equal(epoch) {
		t.Errorf("the call reads %+v; want its first verdict and ruling", c)
	}
	if !slices.Contains(sw.Window.Tallies, Tally{SessionType: "headless-worker", Differs: "floor", Seen: 1}) {
		t.Errorf("tallies %+v hold no difference from the ruling", sw.Window.Tallies)
	}
	if !slices.Equal(sw.Window.Draw.Turns, []string{"runner"}) {
		t.Errorf("turns by %v, want the one runner", sw.Window.Draw.Turns)
	}
}

// REQ-H1.13: a window is opened under the check recorded then, and the ones
// ended since the switch was last on everywhere are read with it.
func TestEndedWindowsAreReadUntilTheSwitchGoesOn(t *testing.T) {
	s := open(t, options(t))
	set := func(w SwitchWrite) Switch {
		t.Helper()
		if err := s.UpdateSwitch(t.Context(), sandboxed, nil, func(Switch, time.Time) (*SwitchWrite, error) { return &w, nil }); err != nil {
			t.Fatal(err)
		}
		sw, err := s.ReadSwitch(t.Context(), sandboxed)
		if err != nil {
			t.Fatal(err)
		}
		return sw
	}
	set(SwitchWrite{State: SwitchOff, Version: "v1", Judging: "j1"})
	s.unread(t, "one")
	sw := set(SwitchWrite{State: SwitchOff, Version: "v2", EndWindow: true})
	if sw.Window != nil || len(sw.Ended) != 1 || sw.Ended[0].Version != "v1" || sw.Ended[0].Judging != "j1" || sw.Ended[0].Ended.IsZero() || len(sw.Ended[0].Tallies) != 1 {
		t.Fatalf("after the end: %+v", sw)
	}
	if sw.Version != "v2" || sw.Judging != "" {
		t.Errorf("recorded %q, %q; want v2 and no judging digest", sw.Version, sw.Judging)
	}
	s.unread(t, "two")
	if sw = set(SwitchWrite{State: SwitchOn}); len(sw.Ended) != 0 || sw.Window == nil {
		t.Errorf("once on: %+v; want no ended window left to show", sw)
	}
	if sw = set(SwitchWrite{State: SwitchOff, EndWindow: true}); len(sw.Ended) != 0 {
		t.Errorf("the window the switch was on with is shown as ended since: %+v", sw.Ended)
	}
	if version, judging, stale, err := s.SwitchCheck(t.Context(), sandboxed); version != "v2" || judging != "" || stale || err != nil {
		t.Errorf("the check reads %q, %q, stale %v, %v", version, judging, stale, err)
	}
}

// REQ-H1.14: a sandbox proof answers for its own host, slice and version.
func TestASandboxProofIsForItsHostAndVersion(t *testing.T) {
	s := open(t, options(t))
	if err := s.ProveSandbox(t.Context(), "h", sandboxed, "v1", nil); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		host, slice, version string
		want                 bool
	}{{"h", sandboxed, "v1", true}, {"other", sandboxed, "v1", false}, {"h", "engine", "v1", false}, {"h", sandboxed, "v2", false}, {"", sandboxed, "v1", false}} {
		if got, err := s.SandboxProven(t.Context(), c.host, c.slice, c.version); err != nil || got != c.want {
			t.Errorf("%+v: proven %v, %v", c, got, err)
		}
	}
	if err := s.ProveSandbox(t.Context(), "", sandboxed, "v1", nil); err == nil {
		t.Error("a proof naming no host was recorded")
	}
}

// REQ-H1.13: a window open when its check began to be kept with it holds the
// recorded check only where that was recorded before it opened.
func TestAnOpenWindowTakesTheCheckRecordedBeforeIt(t *testing.T) {
	const adds = "ALTER TABLE live_switches ADD COLUMN judging TEXT"
	before := slices.IndexFunc(migrations, func(m string) bool { return strings.Contains(m, adds) })
	o := options(t)
	old, err := openWith(t.Context(), o, migrations[:before])
	if err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{
		"INSERT INTO live_switches (slice, state, held, reported, version, at) VALUES ('early','off',0,0,'v1',10), ('late','off',0,0,'v1',30)",
		"INSERT INTO shadow_windows (slice, opened) VALUES ('early',20), ('late',20)",
	} {
		if _, err := old.db.ExecContext(t.Context(), q); err != nil {
			t.Fatal(err)
		}
	}
	if err := old.Close(); err != nil {
		t.Fatal(err)
	}
	s := open(t, o)
	for slice, want := range map[string]bool{"early": false, "late": true} {
		if _, _, stale, err := s.SwitchCheck(t.Context(), slice); err != nil || stale != want {
			t.Errorf("%s: its window reads as opened under another check: %v, %v; want %v", slice, stale, err, want)
		}
	}
}

// REQ-H1.14: once the review and every ruling are recorded the window needs no
// text, so a call logged after that is counted and its text is not kept.
func TestACallAfterTheReviewKeepsNoText(t *testing.T) {
	s := open(t, options(t))
	s.unread(t, "one")
	if _, err := s.change(t, SwitchWrite{Sample: 1}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.change(t, SwitchWrite{Reviewer: "reader"}); err != nil {
		t.Fatal(err)
	}
	s.unread(t, "while a ruling is awaited")
	if n := s.one(t, "SELECT count(text) FROM shadow_calls"); n != "2" {
		t.Errorf("%s texts kept while one is awaited, want both", n)
	}
	if _, err := s.change(t, SwitchWrite{Forget: true}); err != nil {
		t.Fatal(err)
	}
	s.unread(t, "later")
	if n := s.one(t, "SELECT count(text) || ' of ' || count(*) FROM shadow_calls"); n != "0 of 3" {
		t.Errorf("%s calls keep their text after the review", n)
	}
}
