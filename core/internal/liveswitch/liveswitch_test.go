package liveswitch

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"maps"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/prepared"
	"github.com/inkatze/planwright/core/internal/store"
)

const (
	day = 24 * time.Hour
	// commit is the version a fixture's slices record, as an approval record
	// names it.
	commit = "code sha256:c; rules sha256:a"
)

var (
	epoch = time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)

	sessionTypes = call.Types()

	engine   = Slice{Name: "engine", GoLive: "8.1", Kind: Permission, WindowKey: WindowEngine, Code: "sha256:c"}
	sessions = Slice{Name: "session-path", GoLive: "10.1", Kind: Replaces, Fields: []string{"state", "owner"}, WindowKey: WindowAfterEngine, Code: "sha256:c"}
	question = Slice{Name: "question-check", GoLive: "5.2", Kind: NoPath, Code: "sha256:c"}
	profile  = Slice{Name: "sandbox-profile", GoLive: "7.1", Kind: Permission, Program: "planwright", WindowKey: WindowSandboxProfile, Code: "sha256:c"}

	// No two settings share a length, so a mix-up between two keys shows.
	windows = map[string]time.Duration{WindowDefault: 2 * day, WindowSandboxProfile: 4 * day, WindowEngine: 3 * day, WindowAfterEngine: day}
)

// fixture is a mechanism over a store on a fake clock, with the settings and
// the must-allow check a test sets.
type fixture struct {
	t *testing.T
	*Mechanism
	clk       *clock.Fake
	dir       string
	mustAllow error
	early     string
	// rules is the digest every slice's check reads now.
	rules string
}

func build(t *testing.T, registered ...Slice) *fixture {
	t.Helper()
	f := &fixture{t: t, clk: clock.NewFake(epoch), dir: filepath.Join(t.TempDir(), "core"), early: EarlyByRecord, rules: "sha256:a"}
	// Migrating an empty store costs a test more than all else it does.
	prepared.Dir(t, "store", f.dir, func(at string) error {
		s, err := store.Open(context.Background(), store.Options{Dir: at, BusyTimeout: time.Second, Snapshots: 1, Clock: clock.NewFake(epoch)})
		if err != nil {
			return err
		}
		return s.Close()
	})
	st, err := store.Open(context.Background(), store.Options{Dir: f.dir, BusyTimeout: 100 * time.Millisecond, Snapshots: 1, Clock: f.clk})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	f.Mechanism, err = New(st, Options{
		Slices:      registered,
		Window:      func(_ context.Context, key string) (time.Duration, error) { return windows[key], nil },
		EarlyGoLive: func(context.Context) (string, error) { return f.early, nil },
		MustAllow:   func() (string, error) { return f.rules, f.mustAllow },
		Rules:       func(_ context.Context, _, judged string) (string, error) { return judged, nil },
	})
	if err != nil {
		t.Fatal(err)
	}
	return f
}

// recorded records the current version of a slice's check when the store holds
// none.
func (f *fixture) recorded(s Slice) {
	f.t.Helper()
	v, err := f.st.SwitchVersion(context.Background(), s.Name)
	if err != nil {
		f.t.Fatal(err)
	}
	if v == "" {
		f.rebase(s, f.rules)
	}
}

// see records one observation per session type given, or one with no type.
func (f *fixture) see(s Slice, differs string, types ...string) {
	f.t.Helper()
	f.recorded(s)
	if len(types) == 0 {
		types = []string{""}
	}
	for _, typ := range types {
		if err := f.Observe(context.Background(), s.Name, Observation{SessionType: typ, Differs: differs}); err != nil {
			f.t.Fatal(err)
		}
	}
}

// eval runs one turn for each of the fixture's slices, in name order, and
// gives what they did together.
func (f *fixture) eval() Outcome {
	f.t.Helper()
	var all Outcome
	for _, name := range slices.Sorted(maps.Keys(f.slices)) {
		out, err := f.Evaluate(context.Background(), name)
		if err != nil {
			f.t.Fatal(err)
		}
		all.Flips = append(all.Flips, out.Flips...)
		all.Raised = append(all.Raised, out.Raised...)
		all.Waiting = append(all.Waiting, out.Waiting...)
	}
	return all
}

func (f *fixture) live(s Slice, program string) bool {
	return f.Live(context.Background(), s.Name, program)
}

// db opens the store's file beside the mechanism, as no session's call can.
func (f *fixture) db() *sql.DB {
	f.t.Helper()
	u := url.URL{Scheme: "file", Path: filepath.Join(f.dir, "core.db"), RawQuery: "_pragma=busy_timeout(1000)"}
	db, err := sql.Open("sqlite", u.String())
	if err != nil {
		f.t.Fatal(err)
	}
	f.t.Cleanup(func() { db.Close() })
	return db
}

// hold takes the store's write lock from beside the mechanism, and returns
// what frees it.
func (f *fixture) hold() func() {
	f.t.Helper()
	ctx := context.Background()
	conn, err := f.db().Conn(ctx)
	if err != nil {
		f.t.Fatal(err)
	}
	if _, err := conn.ExecContext(ctx, "BEGIN IMMEDIATE"); err != nil {
		f.t.Fatal(err)
	}
	return func() {
		f.t.Helper()
		if _, err := conn.ExecContext(ctx, "ROLLBACK"); err != nil {
			f.t.Fatal(err)
		}
		conn.Close()
	}
}

// approve writes a fixture approval record naming an act and a slice, whose
// check is recorded by then.
func (f *fixture) approve(id, act, target string) {
	f.t.Helper()
	f.recorded(f.slices[target])
	if _, err := f.db().ExecContext(context.Background(), `INSERT INTO approvals (id,act,target,commit_sha,words,source,at) VALUES (?,?,?,?,?,?,?)`,
		id, act, target, commit, "yes", "selector", f.clk.Now().Unix()); err != nil {
		f.t.Fatal(err)
	}
}

// reusable gives a fixture approval record a scope, so one use leaves it
// unused.
func (f *fixture) reusable(id string) {
	f.t.Helper()
	if _, err := f.db().ExecContext(context.Background(), "UPDATE approvals SET scope='fixture', expires=? WHERE id=?",
		f.clk.Now().Add(365*day).Unix(), id); err != nil {
		f.t.Fatal(err)
	}
}

func (f *fixture) act(act string, s Slice, approval string) (Flip, error) {
	return f.Act(context.Background(), Request{Act: act, Slice: s.Name, Approval: approval, Commit: commit})
}

func (f *fixture) one(q string) string {
	f.t.Helper()
	var v sql.NullString
	if err := f.db().QueryRowContext(context.Background(), q).Scan(&v); err != nil {
		f.t.Fatalf("%s: %v", q, err)
	}
	return v.String
}

// logged reads the live switch's lines of the decision log, by the index as
// every reader does: a line no row indexes was never logged.
func (f *fixture) logged() []store.DecisionEntry {
	f.t.Helper()
	b, err := os.ReadFile(filepath.Join(f.dir, "decisions.jsonl"))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		f.t.Fatal(err)
	}
	rows, err := f.db().QueryContext(context.Background(), "SELECT log_offset FROM decisions WHERE tier='live-switch' ORDER BY log_offset")
	if err != nil {
		f.t.Fatal(err)
	}
	defer rows.Close()
	var out []store.DecisionEntry
	for rows.Next() {
		var at int64
		if err := rows.Scan(&at); err != nil {
			f.t.Fatal(err)
		}
		line, _, _ := bytes.Cut(b[min(at, int64(len(b))):], []byte("\n"))
		var d store.DecisionEntry
		if err := json.Unmarshal(line, &d); err != nil {
			f.t.Fatal(err)
		}
		out = append(out, d)
	}
	if err := rows.Err(); err != nil {
		f.t.Fatal(err)
	}
	return out
}

// reports reads what was reported to the operator, oldest first.
func (f *fixture) reports() []string {
	f.t.Helper()
	rows, err := f.db().QueryContext(context.Background(), "SELECT body FROM events WHERE kind='operator-report' ORDER BY id")
	if err != nil {
		f.t.Fatal(err)
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var b string
		if err := rows.Scan(&b); err != nil {
			f.t.Fatal(err)
		}
		out = append(out, b)
	}
	if err := rows.Err(); err != nil {
		f.t.Fatal(err)
	}
	return out
}

// REQ-H1.5: the core turns a switch on itself only once the window closed
// clean and the must-allow set passed.
func TestSwitchStaysOffUntilEveryCheckHolds(t *testing.T) {
	failing := errors.New("a case is refused")
	for _, c := range []struct {
		name    string
		slice   Slice
		prepare func(f *fixture)
		on      bool
	}{
		{"no window", engine, func(f *fixture) { f.clk.Advance(10 * day) }, false},
		{"a window still open", engine, func(f *fixture) {
			f.see(engine, "", sessionTypes...)
			f.clk.Advance(3*day - time.Second)
		}, false},
		{"a session type the window never saw", engine, func(f *fixture) {
			f.see(engine, "", sessionTypes[1:]...)
			f.clk.Advance(3 * day)
		}, false},
		{"a floor disagreement in the window", engine, func(f *fixture) {
			f.see(engine, "", sessionTypes...)
			f.see(engine, FloorDisagreement, call.Tower)
			f.clk.Advance(3 * day)
		}, false},
		{"a differing result on a named field", sessions, func(f *fixture) {
			f.see(sessions, "")
			f.see(sessions, "owner")
			f.clk.Advance(day)
		}, false},
		{"a refusal the must-allow set holds", question, func(f *fixture) {
			f.see(question, "")
			f.see(question, MustAllowRefusal)
			f.clk.Advance(3 * day)
		}, false},
		{"the must-allow check failing", engine, func(f *fixture) {
			f.see(engine, "", sessionTypes...)
			f.clk.Advance(3 * day)
			f.mustAllow = failing
		}, false},
		{"a permission slice with all holding", engine, func(f *fixture) {
			f.see(engine, "", sessionTypes...)
			f.clk.Advance(3 * day)
		}, true},
		{"a path-replacing slice with all holding", sessions, func(f *fixture) {
			f.see(sessions, "")
			f.clk.Advance(day)
		}, true},
		{"a slice replacing no path with all holding", question, func(f *fixture) {
			f.see(question, "")
			f.clk.Advance(3 * day)
		}, true},
	} {
		t.Run(c.name, func(t *testing.T) {
			f := build(t, c.slice)
			if f.live(c.slice, "any") {
				t.Fatal("the switch is on as merged")
			}
			c.prepare(f)
			out := f.eval()
			if got := f.live(c.slice, "any"); got != c.on {
				t.Errorf("live is %v, want %v", got, c.on)
			}
			if c.on != (len(out.Flips) == 1) {
				t.Errorf("flips %+v", out.Flips)
			}
			if c.on && len(out.Flips) == 1 && (out.Flips[0].Slice != c.slice.Name || out.Flips[0].To != "on" || out.Flips[0].Program != "") {
				t.Errorf("flip %+v", out.Flips[0])
			}
		})
	}
}

// REQ-H1.5: the must-allow check failing holds the switch only while it
// fails.
func TestSwitchTurnsOnOnceTheMustAllowCheckPasses(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	f.mustAllow = errors.New("a case is asked")
	f.eval()
	f.mustAllow = nil
	if out := f.eval(); len(out.Flips) != 1 || !f.live(engine, "any") {
		t.Errorf("flips %+v", out.Flips)
	}
	if out := f.eval(); len(out.Flips) != 0 {
		t.Errorf("a switch already on flipped again: %+v", out.Flips)
	}
}

// REQ-H1.5: a two-step switch is on for its one program only until the first
// step's slice report is recorded.
func TestTwoStepSwitch(t *testing.T) {
	f := build(t, profile)
	ctx := context.Background()
	if err := f.RecordReport(ctx, profile.Name, "sha256:r"); err == nil {
		t.Error("a report was recorded before the first step")
	}
	f.see(profile, "", sessionTypes...)
	f.clk.Advance(4 * day)
	out := f.eval()
	if len(out.Flips) != 1 || out.Flips[0].Program != "planwright" || out.Flips[0].To != "on" {
		t.Fatalf("first step: %+v", out.Flips)
	}
	if !f.live(profile, "planwright") || f.live(profile, "dotfiles") || f.live(profile, "") {
		t.Fatal("the first step is not on for its one program only")
	}
	f.clk.Advance(30 * day)
	if out := f.eval(); len(out.Flips) != 0 || f.live(profile, "dotfiles") {
		t.Fatalf("the second step ran with no report: %+v", out.Flips)
	}
	if err := f.RecordReport(ctx, profile.Name, "sha256:r"); err != nil {
		t.Fatal(err)
	}
	out = f.eval()
	if len(out.Flips) != 1 || out.Flips[0].Program != "" || !f.live(profile, "dotfiles") || !f.live(profile, "planwright") {
		t.Errorf("second step: %+v", out.Flips)
	}
}

// REQ-H1.5: a disagreement after the first step holds the second, which goes
// on the same clean window.
func TestSecondStepNeedsTheWindowStillClean(t *testing.T) {
	f := build(t, profile)
	f.see(profile, "", sessionTypes...)
	f.clk.Advance(4 * day)
	f.eval()
	f.see(profile, FloorDisagreement, call.Subagent)
	if err := f.RecordReport(context.Background(), profile.Name, "sha256:r"); err != nil {
		t.Fatal(err)
	}
	if out := f.eval(); len(out.Flips) != 0 || f.live(profile, "dotfiles") {
		t.Errorf("the second step ran over a floor disagreement: %+v", out.Flips)
	}
}

// REQ-H1.5: no session can set a switch. Without an approval record every act
// is refused and nothing changes.
func TestNoSessionSetsASwitch(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	for _, act := range []string{ActOn, ActOff, ActTrial, "on", ""} {
		for _, approval := range []string{"", "a-none"} {
			if _, err := f.act(act, engine, approval); !errors.Is(err, ErrRefused) {
				t.Errorf("act %q on record %q: %v", act, approval, err)
			}
		}
	}
	if f.live(engine, "any") {
		t.Error("the switch is on")
	}
	if n := len(f.logged()); n != 0 {
		t.Errorf("%d flips logged", n)
	}
	f.clk.Advance(3 * day)
	f.eval()
	for _, act := range []string{ActOff, ActTrial} {
		if _, err := f.act(act, engine, ""); !errors.Is(err, ErrRefused) || !f.live(engine, "any") {
			t.Errorf("%s with no record: %v", act, err)
		}
	}
}

// REQ-H1.5: every turn on or off is logged in the decision log and reported
// to the operator.
func TestEveryFlipIsLoggedAndReported(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	f.eval()
	f.approve("a-1", ActOff, engine.Name)
	if _, err := f.act(ActOff, engine, "a-1"); err != nil {
		t.Fatal(err)
	}
	log := f.logged()
	if len(log) != 2 {
		t.Fatalf("logged %+v", log)
	}
	for i, want := range []string{"on", "off"} {
		if log[i].Outcome != want || log[i].Class != engine.Name || log[i].Reason == "" || log[i].Digest == "" {
			t.Errorf("log line %d: %+v", i, log[i])
		}
	}
	if !strings.Contains(log[1].Reason, "a-1") {
		t.Errorf("the turn off does not name its record: %q", log[1].Reason)
	}
	reports := f.reports()
	if len(reports) != 2 {
		t.Fatalf("reported %q", reports)
	}
	for i, want := range []string{"on", "off"} {
		if !strings.Contains(reports[i], engine.Name) || !strings.Contains(reports[i], want) {
			t.Errorf("report %d: %q", i, reports[i])
		}
	}
}

// REQ-H1.5: a window still open at twice its configured length is raised as
// an Awaiting-input entry on the slice's go-live task, once.
func TestWindowOpenAtTwiceItsLengthIsRaised(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", sessionTypes[1:]...)
	f.clk.Advance(6*day - time.Second)
	if out := f.eval(); len(out.Raised) != 0 {
		t.Fatalf("raised early: %+v", out.Raised)
	}
	f.clk.Advance(time.Second)
	out := f.eval()
	if len(out.Raised) != 1 || out.Raised[0].Task != "8.1" {
		t.Fatalf("raised %+v", out.Raised)
	}
	for _, want := range []string{engine.Name, sessionTypes[0]} {
		if !strings.Contains(out.Raised[0].Text, want) {
			t.Errorf("the entry %q does not name %s", out.Raised[0].Text, want)
		}
	}
	if r := f.reports(); len(r) != 1 || !strings.Contains(r[0], "Task 8.1") {
		t.Errorf("reported %q", r)
	}
	f.clk.Advance(day)
	if out := f.eval(); len(out.Raised) != 0 || f.live(engine, "any") {
		t.Errorf("raised again, or on: %+v", out)
	}
	f.see(engine, "", sessionTypes[0])
	if out := f.eval(); len(out.Flips) != 1 {
		t.Errorf("the raised window did not close once it saw every type: %+v", out)
	}
}

// REQ-H1.5: with no override each slice's window reads its default, the
// question check's included, and the early go-live is on a record.
func TestShippedSettingsAreTheDefaults(t *testing.T) {
	repo, err := filepath.Abs(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	window := ConfigWindow(repo)
	for _, c := range []struct {
		slice Slice
		want  time.Duration
	}{{profile, 3 * day}, {engine, 3 * day}, {sessions, day}, {question, 3 * day}, {Slice{Name: "added-later"}, 3 * day}} {
		if d, err := window(t.Context(), c.slice.windowKey()); err != nil || d != c.want {
			t.Errorf("%s: window %v, %v; want %v", c.slice.Name, d, err, c.want)
		}
	}
	if v, err := ConfigEarlyGoLive(repo)(t.Context()); err != nil || v != EarlyByRecord {
		t.Errorf("early go-live reads %q, %v", v, err)
	}
}

// REQ-H1.5: an approval record naming the slice turns it on before its window
// closes when the must-allow check passes, once.
func TestEarlyGoLiveOnARecord(t *testing.T) {
	f := build(t, engine, sessions)
	f.see(engine, "", call.Tower)
	f.approve("a-1", ActOn, engine.Name)
	flip, err := f.act(ActOn, engine, "a-1")
	if err != nil || flip.To != "on" || flip.Slice != engine.Name || !f.live(engine, "any") {
		t.Fatalf("early go-live: %+v, %v", flip, err)
	}
	if f.live(sessions, "any") {
		t.Error("another slice went live on the record")
	}
	if f.one("SELECT used IS NOT NULL FROM approvals WHERE id='a-1'") != "1" {
		t.Error("the record is not marked used")
	}
	f.approve("a-2", ActTrial, engine.Name)
	if _, err := f.act(ActTrial, engine, "a-2"); err != nil {
		t.Fatal(err)
	}
	if _, err := f.act(ActOn, engine, "a-1"); !errors.Is(err, ErrRefused) || f.live(engine, "any") {
		t.Errorf("a used record turned the switch on again: %v", err)
	}
}

// REQ-H1.5: an early go-live is refused when the must-allow check fails, when
// the record names another slice, act or commit, or has expired, and while
// the early go-live setting is off.
func TestEarlyGoLiveRefused(t *testing.T) {
	for _, c := range []struct {
		name    string
		prepare func(f *fixture)
		request Request
	}{
		{"the must-allow check failing", func(f *fixture) {
			f.approve("a-1", ActOn, engine.Name)
			f.mustAllow = errors.New("a case has no verb")
		}, Request{Act: ActOn, Slice: engine.Name, Approval: "a-1", Commit: commit}},
		{"a record naming another slice", func(f *fixture) {
			f.approve("a-1", ActOn, sessions.Name)
		}, Request{Act: ActOn, Slice: engine.Name, Approval: "a-1", Commit: commit}},
		{"a record naming another act", func(f *fixture) {
			f.approve("a-1", ActOff, engine.Name)
		}, Request{Act: ActOn, Slice: engine.Name, Approval: "a-1", Commit: commit}},
		{"a record naming another commit", func(f *fixture) {
			f.approve("a-1", ActOn, engine.Name)
		}, Request{Act: ActOn, Slice: engine.Name, Approval: "a-1", Commit: "fedcba9"}},
		{"an expired record", func(f *fixture) {
			f.approve("a-1", ActOn, engine.Name)
			if _, err := f.db().ExecContext(context.Background(), "UPDATE approvals SET scope='engine', expires=? WHERE id='a-1'", epoch.Unix()); err != nil {
				f.t.Fatal(err)
			}
		}, Request{Act: ActOn, Slice: engine.Name, Approval: "a-1", Commit: commit}},
		{"the early go-live setting off", func(f *fixture) {
			f.approve("a-1", ActOn, engine.Name)
			f.early = EarlyOff
		}, Request{Act: ActOn, Slice: engine.Name, Approval: "a-1", Commit: commit}},
		{"an early go-live setting the mechanism does not know", func(f *fixture) {
			f.approve("a-1", ActOn, engine.Name)
			f.early = "two-person"
		}, Request{Act: ActOn, Slice: engine.Name, Approval: "a-1", Commit: commit}},
	} {
		t.Run(c.name, func(t *testing.T) {
			f := build(t, engine, sessions)
			f.see(engine, "", call.Tower)
			c.prepare(f)
			if _, err := f.Act(context.Background(), c.request); !errors.Is(err, ErrRefused) {
				t.Errorf("not refused: %v", err)
			}
			if f.live(engine, "any") || f.live(sessions, "any") {
				t.Error("a switch is on")
			}
			if f.one("SELECT used IS NULL FROM approvals WHERE id='a-1'") != "1" {
				t.Error("a refused act used the record")
			}
			if n := len(f.logged()); n != 0 {
				t.Errorf("%d flips logged", n)
			}
		})
	}
}

// expired is a turn past its deadline. context.WithDeadline would read the
// real clock, which the core's code, tests included, may not.
type expired struct{ context.Context }

var over = func() chan struct{} { c := make(chan struct{}); close(c); return c }()

func (expired) Done() <-chan struct{} { return over }
func (expired) Err() error            { return context.DeadlineExceeded }

// An early go-live whose turn ends while its setting is read comes back as
// the turn's own error, whatever the reader returned; a setting that cannot
// be read on a live turn is a refusal. Neither uses the record.
func TestEarlyGoLiveOnAnEndedTurnIsNotARefusal(t *testing.T) {
	for name, c := range map[string]struct {
		turn        func() (context.Context, context.CancelFunc)
		want, never error
	}{
		"a turn cancelled during the read": {func() (context.Context, context.CancelFunc) {
			return context.WithCancel(context.Background())
		}, context.Canceled, ErrRefused},
		"a turn past its deadline": {func() (context.Context, context.CancelFunc) {
			return expired{context.Background()}, func() {}
		}, context.DeadlineExceeded, ErrRefused},
		"a live turn": {func() (context.Context, context.CancelFunc) {
			return context.Background(), func() {}
		}, ErrRefused, context.Canceled},
	} {
		t.Run(name, func(t *testing.T) {
			f := build(t, engine)
			f.see(engine, "", call.Tower)
			f.approve("a-1", ActOn, engine.Name)
			ctx, end := c.turn()
			defer end()
			f.opts.EarlyGoLive = func(context.Context) (string, error) {
				end()
				return "", errors.New("signal: killed")
			}
			_, err := f.Act(ctx, Request{Act: ActOn, Slice: engine.Name, Approval: "a-1", Commit: commit})
			if !errors.Is(err, c.want) || errors.Is(err, c.never) {
				t.Errorf("the act came back as %v", err)
			}
			if f.live(engine, "any") {
				t.Error("the switch is on")
			}
			if f.one("SELECT used IS NULL FROM approvals WHERE id='a-1'") != "1" {
				t.Error("an act that was not performed used the record")
			}
			if n := len(f.logged()); n != 0 {
				t.Errorf("%d flips logged", n)
			}
		})
	}
}

// REQ-H1.5: an early go-live of a two-step switch takes the next step, and
// the second still waits for the first step's report.
func TestEarlyGoLiveTakesOneStep(t *testing.T) {
	f := build(t, profile)
	f.see(profile, "", call.Tower)
	f.approve("a-1", ActOn, profile.Name)
	flip, err := f.act(ActOn, profile, "a-1")
	if err != nil || flip.Program != "planwright" || f.live(profile, "dotfiles") || !f.live(profile, "planwright") {
		t.Fatalf("first step: %+v, %v", flip, err)
	}
	f.approve("a-2", ActOn, profile.Name)
	if _, err := f.act(ActOn, profile, "a-2"); !errors.Is(err, ErrRefused) {
		t.Fatalf("the second step ran with no report: %v", err)
	}
	if err := f.RecordReport(context.Background(), profile.Name, "sha256:r"); err != nil {
		t.Fatal(err)
	}
	if flip, err := f.act(ActOn, profile, "a-2"); err != nil || flip.Program != "" || !f.live(profile, "dotfiles") {
		t.Errorf("second step: %+v, %v", flip, err)
	}
}

// REQ-H1.5: a switch-back record turns a switch off, where it stays, or
// restarts its trial on a new window.
func TestSwitchBack(t *testing.T) {
	on := func(t *testing.T) *fixture {
		t.Helper()
		f := build(t, engine)
		f.see(engine, "", sessionTypes...)
		f.clk.Advance(3 * day)
		f.eval()
		if !f.live(engine, "any") {
			t.Fatal("the switch did not turn on")
		}
		return f
	}
	t.Run("off stays off", func(t *testing.T) {
		f := on(t)
		f.approve("a-1", ActOff, engine.Name)
		flip, err := f.act(ActOff, engine, "a-1")
		if err != nil || flip.To != "off" || f.live(engine, "any") {
			t.Fatalf("off: %+v, %v", flip, err)
		}
		f.see(engine, "", sessionTypes...)
		f.clk.Advance(30 * day)
		if out := f.eval(); len(out.Flips) != 0 || len(out.Raised) != 0 || f.live(engine, "any") {
			t.Errorf("a switch the operator turned off moved: %+v", out)
		}
	})
	t.Run("trial restarts on a new window", func(t *testing.T) {
		f := on(t)
		f.approve("a-1", ActTrial, engine.Name)
		flip, err := f.act(ActTrial, engine, "a-1")
		if err != nil || flip.To != "off" || f.live(engine, "any") {
			t.Fatalf("trial: %+v, %v", flip, err)
		}
		if out := f.eval(); len(out.Flips) != 0 {
			t.Fatalf("the old window turned the switch on: %+v", out.Flips)
		}
		f.see(engine, "", sessionTypes...)
		f.clk.Advance(3*day - time.Second)
		if out := f.eval(); len(out.Flips) != 0 {
			t.Fatalf("the new window closed early: %+v", out.Flips)
		}
		f.clk.Advance(time.Second)
		if out := f.eval(); len(out.Flips) != 1 || !f.live(engine, "any") {
			t.Errorf("the new trial did not turn the switch on: %+v", out.Flips)
		}
	})
	t.Run("trial clears an unclean window and an operator's off", func(t *testing.T) {
		f := build(t, engine)
		f.see(engine, FloorDisagreement, sessionTypes...)
		f.approve("a-1", ActOff, engine.Name)
		f.approve("a-2", ActTrial, engine.Name)
		for _, r := range [][2]string{{ActOff, "a-1"}, {ActTrial, "a-2"}} {
			if _, err := f.act(r[0], engine, r[1]); err != nil {
				t.Fatal(err)
			}
		}
		f.see(engine, "", sessionTypes...)
		f.clk.Advance(3 * day)
		if out := f.eval(); len(out.Flips) != 1 {
			t.Errorf("flips %+v", out.Flips)
		}
	})
}

// REQ-H1.5: every turn off is logged and reported, so an act that would change
// nothing is refused: a reusable record replayed logs no second flip and ends
// no window.
func TestSwitchBackThatChangesNothingIsRefused(t *testing.T) {
	on := func(t *testing.T, act string) *fixture {
		t.Helper()
		f := build(t, engine)
		f.see(engine, "", sessionTypes...)
		f.clk.Advance(3 * day)
		f.eval()
		f.approve("a-1", act, engine.Name)
		f.reusable("a-1")
		if _, err := f.act(act, engine, "a-1"); err != nil {
			t.Fatal(err)
		}
		return f
	}
	// unchanged also shows a single-use record survives the refusal unused.
	unchanged := func(t *testing.T, f *fixture, act string) {
		t.Helper()
		f.approve("a-2", act, engine.Name)
		if _, err := f.act(act, engine, "a-2"); !errors.Is(err, ErrRefused) {
			t.Errorf("the act on a single-use record: %v", err)
		}
		if f.one("SELECT used IS NULL FROM approvals WHERE id='a-2'") != "1" {
			t.Error("the refused act used its single-use record")
		}
		if n := len(f.logged()); n != 2 {
			t.Errorf("%d flips logged, want the turn on and the one turn off", n)
		}
		if n := len(f.reports()); n != 2 {
			t.Errorf("%d reports, want 2", n)
		}
	}
	t.Run("a switch the operator already turned off", func(t *testing.T) {
		f := on(t, ActOff)
		if _, err := f.act(ActOff, engine, "a-1"); !errors.Is(err, ErrRefused) {
			t.Errorf("a second switch off: %v", err)
		}
		unchanged(t, f, ActOff)
	})
	t.Run("a trial already running", func(t *testing.T) {
		f := on(t, ActTrial)
		if _, err := f.act(ActTrial, engine, "a-1"); !errors.Is(err, ErrRefused) {
			t.Errorf("a second return to the trial with no window open: %v", err)
		}
		f.see(engine, "", call.Tower)
		if _, err := f.act(ActTrial, engine, "a-1"); !errors.Is(err, ErrRefused) {
			t.Errorf("a second return to the trial over its new window: %v", err)
		}
		if f.one("SELECT count(*) FROM shadow_windows WHERE slice='engine' AND ended IS NULL") != "1" {
			t.Error("the replayed trial ended the window that had just opened")
		}
		unchanged(t, f, ActTrial)
	})
}

// REQ-H1.5: a return to the trial of a slice already in its trial goes
// through once its window turned unclean, on the same reusable record:
// clearing that window is what the act is for.
func TestTrialRestartsOverAnUncleanWindow(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	f.eval()
	f.approve("a-1", ActTrial, engine.Name)
	f.reusable("a-1")
	if _, err := f.act(ActTrial, engine, "a-1"); err != nil {
		t.Fatal(err)
	}
	f.see(engine, FloorDisagreement, call.Tower)
	if _, err := f.act(ActTrial, engine, "a-1"); err != nil {
		t.Fatalf("the return to the trial over an unclean window: %v", err)
	}
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	if out := f.eval(); len(out.Flips) != 1 {
		t.Errorf("the new trial did not turn the switch on: %+v", out.Flips)
	}
}

// REQ-H1.5: a two-step slice switched off part-way on starts over: an early
// go-live takes its first step again, and its second needs a new report.
func TestSwitchOffForgetsTheFirstStepsReport(t *testing.T) {
	f := build(t, profile)
	f.see(profile, "", sessionTypes...)
	f.clk.Advance(4 * day)
	f.eval()
	if err := f.RecordReport(context.Background(), profile.Name, "sha256:r"); err != nil {
		t.Fatal(err)
	}
	for id, act := range map[string]string{"a-off": ActOff, "a-on-1": ActOn, "a-on-2": ActOn} {
		f.approve(id, act, profile.Name)
	}
	if _, err := f.act(ActOff, profile, "a-off"); err != nil || f.live(profile, "planwright") {
		t.Fatalf("switch off part-way on: %v", err)
	}
	flip, err := f.act(ActOn, profile, "a-on-1")
	if err != nil || flip.Program != "planwright" || !f.live(profile, "planwright") || f.live(profile, "dotfiles") {
		t.Fatalf("the early go-live did not take the first step again: %+v, %v", flip, err)
	}
	if _, err := f.act(ActOn, profile, "a-on-2"); !errors.Is(err, ErrRefused) || f.live(profile, "dotfiles") {
		t.Fatalf("the second step ran on the report from before the switch off: %v", err)
	}
	if err := f.RecordReport(context.Background(), profile.Name, "sha256:r"); err != nil {
		t.Fatal(err)
	}
	if flip, err := f.act(ActOn, profile, "a-on-2"); err != nil || flip.Program != "" || !f.live(profile, "dotfiles") {
		t.Errorf("the second step did not run on the new report: %+v, %v", flip, err)
	}
}

// REQ-H1.5: a slice the operator turns off before it saw any input is held
// like any other: the turn off is logged, and no window opens after it.
func TestSwitchOffOfAFreshSwitchHoldsIt(t *testing.T) {
	f := build(t, engine)
	f.approve("a-1", ActOff, engine.Name)
	if flip, err := f.act(ActOff, engine, "a-1"); err != nil || flip.To != "off" {
		t.Fatalf("switch off of a fresh switch: %+v, %v", flip, err)
	}
	if n := len(f.logged()); n != 1 {
		t.Errorf("%d flips logged, want the one turn off", n)
	}
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(30 * day)
	if out := f.eval(); len(out.Flips) != 0 || len(out.Raised) != 0 || f.live(engine, "any") {
		t.Errorf("a switch the operator turned off moved: %+v", out)
	}
	if f.one("SELECT count(*) FROM shadow_windows WHERE slice='engine'") != "0" {
		t.Error("a window opened on a held switch")
	}
}

// REQ-H1.5: what holds a slice from going live never holds it on: a switch
// back goes through with the early go-live off and the must-allow check
// failing.
func TestSwitchBackNeedsNoGoLiveCheck(t *testing.T) {
	for _, act := range []string{ActOff, ActTrial} {
		t.Run(act, func(t *testing.T) {
			f := build(t, engine)
			f.see(engine, "", sessionTypes...)
			f.clk.Advance(3 * day)
			f.eval()
			f.early, f.mustAllow = EarlyOff, errors.New("a case is refused")
			f.approve("a-1", act, engine.Name)
			if flip, err := f.act(act, engine, "a-1"); err != nil || flip.To != "off" || f.live(engine, "any") {
				t.Errorf("switch back: %+v, %v", flip, err)
			}
		})
	}
}

// REQ-H1.5: an early go-live of a slice already live is refused, logs
// nothing and leaves its record unused.
func TestEarlyGoLiveOfALiveSliceIsRefused(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	f.eval()
	f.approve("a-1", ActOn, engine.Name)
	if _, err := f.act(ActOn, engine, "a-1"); !errors.Is(err, ErrRefused) || !f.live(engine, "any") {
		t.Errorf("an early go-live of a live slice: %v", err)
	}
	if f.one("SELECT used IS NULL FROM approvals WHERE id='a-1'") != "1" {
		t.Error("the refused act used the record")
	}
	if n := len(f.logged()); n != 1 {
		t.Errorf("%d flips logged, want the one turn on", n)
	}
}

// REQ-H1.5: a record with a scope is not used up by an act: it carries the
// same act again until it expires.
func TestReusableRecordIsNotUsedUp(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", call.Tower)
	for id, act := range map[string]string{"a-on": ActOn, "a-trial": ActTrial} {
		f.approve(id, act, engine.Name)
		f.reusable(id)
	}
	for round := 1; round <= 2; round++ {
		if _, err := f.act(ActOn, engine, "a-on"); err != nil || !f.live(engine, "any") {
			t.Fatalf("early go-live, round %d: %v", round, err)
		}
		if _, err := f.act(ActTrial, engine, "a-trial"); err != nil || f.live(engine, "any") {
			t.Fatalf("return to the trial, round %d: %v", round, err)
		}
	}
	if f.one("SELECT count(*) FROM approvals WHERE used IS NOT NULL") != "0" {
		t.Error("a record with a scope was used up")
	}
	if n := len(f.logged()); n != 4 {
		t.Errorf("%d flips logged, want 4", n)
	}
	f.clk.Advance(366 * day)
	if _, err := f.act(ActOn, engine, "a-on"); !errors.Is(err, ErrRefused) || f.live(engine, "any") {
		t.Errorf("an expired record with a scope: %v", err)
	}
}

// REQ-H1.5: a two-step slice switched back starts over: its first step's
// report is gone, so its second step waits for a new one.
func TestSwitchBackForgetsTheFirstStepsReport(t *testing.T) {
	f := build(t, profile)
	ctx := context.Background()
	f.see(profile, "", sessionTypes...)
	f.clk.Advance(4 * day)
	f.eval()
	if err := f.RecordReport(ctx, profile.Name, "sha256:r"); err != nil {
		t.Fatal(err)
	}
	f.approve("a-1", ActTrial, profile.Name)
	if _, err := f.act(ActTrial, profile, "a-1"); err != nil || f.live(profile, "planwright") {
		t.Fatalf("return to the trial: %v", err)
	}
	f.see(profile, "", sessionTypes...)
	f.clk.Advance(4 * day)
	if out := f.eval(); len(out.Flips) != 1 || out.Flips[0].Program != "planwright" {
		t.Fatalf("first step of the new trial: %+v", out.Flips)
	}
	if out := f.eval(); len(out.Flips) != 0 || f.live(profile, "dotfiles") {
		t.Fatalf("the second step ran on the report of the trial before: %+v", out.Flips)
	}
	if err := f.RecordReport(ctx, profile.Name, "sha256:r"); err != nil {
		t.Fatal(err)
	}
	if out := f.eval(); len(out.Flips) != 1 || !f.live(profile, "dotfiles") {
		t.Errorf("second step: %+v", out.Flips)
	}
}

// REQ-G1.9: a live slice's report is recorded, logged by its digest and told
// to the operator, on its first step and everywhere alike, and moves no
// switch. Only a first step's is one a second step waits for.
func TestALiveSlicesReportIsRecorded(t *testing.T) {
	f := build(t, profile, engine)
	ctx := context.Background()
	f.see(profile, "", sessionTypes...)
	f.see(engine, "", sessionTypes...)
	for _, s := range []Slice{profile, engine} {
		if err := f.RecordReport(ctx, s.Name, "sha256:r"); err == nil {
			t.Errorf("%s took a report while off", s.Name)
		}
	}
	f.clk.Advance(4 * day)
	f.eval()
	if err := f.RecordReport(ctx, profile.Name, "sha256:r"); err != nil {
		t.Fatal(err)
	}
	f.eval()
	for _, s := range []Slice{profile, engine} {
		if !f.live(s, "any") {
			t.Fatalf("%s is not on everywhere", s.Name)
		}
		if err := f.RecordReport(ctx, s.Name, "sha256:every"); err != nil {
			t.Errorf("%s: %v", s.Name, err)
		}
		if !f.live(s, "any") {
			t.Errorf("the report moved %s", s.Name)
		}
		log := f.logged()
		last := log[len(log)-1]
		if want := "slice " + s.Name + "'s slice report recorded, with the switch on everywhere"; last.Class != s.Name || last.Digest != "sha256:every" || last.Reason != want {
			t.Errorf("the report logged %+v, want %q", last, want)
		}
	}
	if n := f.one("SELECT count(*) FROM events WHERE body LIKE '%slice report recorded%'"); n != "3" {
		t.Errorf("%s reports told to the operator, want 3", n)
	}
	if f.one("SELECT reported FROM live_switches WHERE slice='engine'") != "0" {
		t.Error("a one-step slice holds a report")
	}
}

// REQ-H1.5: each slice's window runs to the length of its own setting,
// whatever the slices evaluated beside it read.
func TestEachSliceClosesAtItsOwnWindowLength(t *testing.T) {
	f := build(t, engine, sessions, question, profile)
	f.see(engine, "", sessionTypes...)
	f.see(profile, "", sessionTypes...)
	f.see(sessions, "")
	f.see(question, "")
	turned := func(out Outcome) string {
		var names []string
		for _, flip := range out.Flips {
			names = append(names, flip.Slice)
		}
		return strings.Join(names, " ")
	}
	f.clk.Advance(day)
	if got := turned(f.eval()); got != sessions.Name {
		t.Fatalf("at the shortest window's length: %q", got)
	}
	for _, next := range []Slice{question, engine, profile} {
		f.clk.Advance(day - time.Second)
		if got := turned(f.eval()); got != "" {
			t.Fatalf("before %s's window length: %q", next.Name, got)
		}
		f.clk.Advance(time.Second)
		if got := turned(f.eval()); got != next.Name {
			t.Fatalf("at %s's window length: %q", next.Name, got)
		}
	}
}

// REQ-H1.12: a slice whose switch cannot be written stays off, the error
// naming it, and holds no other slice's turn.
func TestASwitchThatCannotBeWrittenStaysOff(t *testing.T) {
	f := build(t, engine, question)
	f.see(engine, "", sessionTypes...)
	f.see(question, "")
	f.clk.Advance(3 * day)
	if _, err := f.db().ExecContext(context.Background(), `CREATE TRIGGER unwritable BEFORE INSERT ON live_switches
		WHEN NEW.slice='engine' BEGIN SELECT RAISE(ABORT, 'the row is unwritable'); END`); err != nil {
		t.Fatal(err)
	}
	out, err := f.Evaluate(context.Background(), engine.Name)
	if err == nil || !strings.Contains(err.Error(), "slice "+engine.Name+":") || len(out.Flips) != 0 || f.live(engine, "any") {
		t.Errorf("the slice that cannot be written: %+v, %v", out, err)
	}
	if out, err := f.Evaluate(context.Background(), question.Name); err != nil || len(out.Flips) != 1 || !f.live(question, "any") {
		t.Errorf("the other slice's turn: %+v, %v", out, err)
	}
}

// REQ-H1.12: a store that is busy, or a turn cancelled, moves nothing, and
// the next turn does.
func TestATurnThatCannotWriteMovesNothing(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	free := f.hold()
	if out, err := f.Evaluate(context.Background(), engine.Name); !errors.Is(err, store.ErrBusy) || len(out.Flips) != 0 {
		t.Errorf("with the write lock held: %+v, %v", out, err)
	}
	free()
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if out, err := f.Evaluate(ctx, engine.Name); !errors.Is(err, context.Canceled) || len(out.Flips) != 0 {
		t.Errorf("with its turn cancelled: %+v, %v", out, err)
	}
	if out := f.eval(); len(out.Flips) != 1 {
		t.Errorf("the next turn did not turn it on: %+v", out)
	}
}

// REQ-H1.5: every flip is logged, so a flip whose decision-log line cannot be
// indexed does not happen: the switch stays off, nothing is reported, and no
// line for it is indexed.
func TestAFlipThatCannotBeLoggedDoesNotHappen(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	db := f.db()
	if _, err := db.ExecContext(context.Background(), `CREATE TRIGGER unloggable BEFORE INSERT ON decisions
		BEGIN SELECT RAISE(ABORT, 'the decision is unloggable'); END`); err != nil {
		t.Fatal(err)
	}
	out, err := f.Evaluate(context.Background(), engine.Name)
	if err == nil || len(out.Flips) != 0 || f.live(engine, "any") {
		t.Errorf("flipped with no log line: %+v, %v", out.Flips, err)
	}
	if r, l := f.reports(), f.logged(); len(r) != 0 || len(l) != 0 {
		t.Errorf("an unlogged flip left reports %q, log lines %+v", r, l)
	}
	if _, err := db.ExecContext(context.Background(), "DROP TRIGGER unloggable"); err != nil {
		t.Fatal(err)
	}
	if out := f.eval(); len(out.Flips) != 1 || len(f.logged()) != 1 {
		t.Errorf("once the log takes it: flips %+v, log lines %+v", out.Flips, f.logged())
	}
}

// A shadow record takes only what its slice can be judged on.
func TestObserveRefusesWhatTheSliceDoesNotName(t *testing.T) {
	f := build(t, engine, sessions, question)
	ctx := context.Background()
	for _, c := range []struct {
		slice string
		o     Observation
	}{
		{engine.Name, Observation{SessionType: "robot"}},
		{engine.Name, Observation{}},
		{engine.Name, Observation{SessionType: call.Tower, Differs: "owner"}},
		{sessions.Name, Observation{Differs: "branch"}},
		{sessions.Name, Observation{Differs: FloorDisagreement}},
		{question.Name, Observation{Differs: FloorDisagreement}},
	} {
		if err := f.Observe(ctx, c.slice, c.o); err == nil {
			t.Errorf("%s took %+v", c.slice, c.o)
		}
	}
	if err := f.Observe(ctx, "unregistered", Observation{}); !errors.Is(err, ErrUnknownSlice) {
		t.Errorf("an unregistered slice: %v", err)
	}
	if f.live(Slice{Name: "unregistered"}, "any") {
		t.Error("an unregistered slice is live")
	}
	if _, err := f.act(ActOn, Slice{Name: "unregistered"}, "a-1"); !errors.Is(err, ErrUnknownSlice) {
		t.Errorf("an act on an unregistered slice: %v", err)
	}
}

// A registration the mechanism cannot judge is refused whole.
func TestRegistrationRefusesMalformed(t *testing.T) {
	f := build(t)
	ok := Options{
		Window:      func(context.Context, string) (time.Duration, error) { return day, nil },
		EarlyGoLive: func(context.Context) (string, error) { return EarlyOff, nil },
		MustAllow:   func() (string, error) { return "", nil },
		Rules:       NoRules,
	}
	with := func(edit func(o *Options)) Options {
		o := ok
		o.Slices = []Slice{engine}
		edit(&o)
		return o
	}
	for name, o := range map[string]Options{
		"a name used twice":           with(func(o *Options) { o.Slices = []Slice{engine, engine} }),
		"a malformed name":            with(func(o *Options) { o.Slices = []Slice{{Name: "Engine!", GoLive: "8.1", Kind: Permission}} }),
		"no go-live task":             with(func(o *Options) { o.Slices = []Slice{{Name: "engine", Kind: Permission}} }),
		"a malformed go-live task":    with(func(o *Options) { o.Slices = []Slice{{Name: "engine", GoLive: "eight", Kind: Permission}} }),
		"an unknown kind":             with(func(o *Options) { o.Slices = []Slice{{Name: "engine", GoLive: "8.1", Kind: "other"}} }),
		"a replacing slice no fields": with(func(o *Options) { o.Slices = []Slice{{Name: "s", GoLive: "10.1", Kind: Replaces}} }),
		"an empty field name": with(func(o *Options) {
			o.Slices = []Slice{{Name: "s", GoLive: "10.1", Kind: Replaces, Fields: []string{""}}}
		}),
		"a malformed program": with(func(o *Options) {
			o.Slices = []Slice{{Name: "engine", GoLive: "8.1", Kind: Permission, Program: "a b"}}
		}),
		"a malformed window setting": with(func(o *Options) {
			o.Slices = []Slice{{Name: "engine", GoLive: "8.1", Kind: Permission, WindowKey: "Window"}}
		}),
		"a judging package with no digest": with(func(o *Options) {
			o.Slices = []Slice{judged(engine, "")}
		}),
		"unread calls left out by a slice deciding no permission": with(func(o *Options) {
			o.Slices = []Slice{{Name: "s", GoLive: "5.2", Kind: NoPath, Unread: true}}
		}),
		"an intended difference of a slice replacing no path": with(func(o *Options) {
			s := engine
			s.Intended = []Intended{{Name: "a", Excuses: func(any) bool { return false }}}
			o.Slices = []Slice{s}
		}),
		"an intended difference with no code to match with": with(func(o *Options) {
			s := sessions
			s.Intended = []Intended{{Name: "a"}}
			o.Slices = []Slice{s}
		}),
		"an intended difference listed twice": with(func(o *Options) {
			s := sessions
			one := Intended{Name: "a", Excuses: func(any) bool { return false }}
			s.Intended = []Intended{one, one}
			o.Slices = []Slice{s}
		}),
		"no window reader":        with(func(o *Options) { o.Window = nil }),
		"no early go-live reader": with(func(o *Options) { o.EarlyGoLive = nil }),
		"no must-allow check":     with(func(o *Options) { o.MustAllow = nil }),
		"no rules reader":         with(func(o *Options) { o.Rules = nil }),
	} {
		if _, err := New(f.st, o); err == nil {
			t.Errorf("%s: registered", name)
		}
	}
	if _, err := New(nil, with(func(*Options) {})); err == nil {
		t.Error("registered with no store")
	}
}

// A window setting that cannot be read holds the switch until it reads again.
func TestUnreadableWindowSettingHoldsTheSwitch(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(30 * day)
	read := f.opts.Window
	f.opts.Window = func(context.Context, string) (time.Duration, error) { return 0, errors.New("malformed") }
	if _, err := f.Evaluate(context.Background(), engine.Name); err == nil || f.live(engine, "any") {
		t.Errorf("evaluated with no window length: %v", err)
	}
	f.opts.Window = read
	if out := f.eval(); len(out.Flips) != 1 {
		t.Errorf("flips %+v", out.Flips)
	}
}

// A window length of zero or less is no length: read with no error, it holds
// the switch as an unreadable one does.
func TestWindowLengthMustBePositive(t *testing.T) {
	for name, length := range map[string]time.Duration{"zero": 0, "negative": -time.Hour} {
		t.Run(name, func(t *testing.T) {
			f := build(t, engine)
			f.see(engine, "", sessionTypes...)
			f.opts.Window = func(context.Context, string) (time.Duration, error) { return length, nil }
			out, err := f.Evaluate(context.Background(), engine.Name)
			if err == nil || !strings.Contains(err.Error(), WindowEngine) || len(out.Flips) != 0 || f.live(engine, "any") {
				t.Errorf("evaluated on a window length of %v: %+v, %v", length, out.Flips, err)
			}
		})
	}
}

type turnKey struct{}

// Both settings readers are handed the caller's context, so a cancelled turn
// or act stops the read it is waiting on.
func TestSettingsReadersGetTheCallersContext(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", call.Tower)
	ctx := context.WithValue(context.Background(), turnKey{}, "turn")
	var window, early bool
	read := f.opts.Window
	f.opts.Window = func(c context.Context, key string) (time.Duration, error) {
		window = c.Value(turnKey{}) == "turn"
		return read(c, key)
	}
	f.opts.EarlyGoLive = func(c context.Context) (string, error) {
		early = c.Value(turnKey{}) == "turn"
		return EarlyOff, nil
	}
	if _, err := f.Evaluate(ctx, engine.Name); err != nil {
		t.Fatal(err)
	}
	if _, err := f.Act(ctx, Request{Act: ActOn, Slice: engine.Name, Approval: "a-1", Commit: commit}); !errors.Is(err, ErrRefused) {
		t.Errorf("an early go-live with the setting off: %v", err)
	}
	if !window || !early {
		t.Errorf("the caller's context reached the window reader %v, the early go-live reader %v", window, early)
	}
}

// The shipped settings readers stop on a cancelled context rather than read.
func TestConfigReadersStopOnACancelledContext(t *testing.T) {
	repo, err := filepath.Abs(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if d, err := ConfigWindow(repo)(ctx, WindowDefault); err == nil {
		t.Errorf("a cancelled window read gave %v", d)
	}
	if v, err := ConfigEarlyGoLive(repo)(ctx); err == nil {
		t.Errorf("a cancelled early go-live read gave %q", v)
	}
}
