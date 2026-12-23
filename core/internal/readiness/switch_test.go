package readiness

import (
	"context"
	"path/filepath"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/store"
)

func mechanism(t *testing.T) (*liveswitch.Mechanism, *store.Store, *clock.Fake) {
	t.Helper()
	clk := clock.NewFake(time.Date(2026, 12, 18, 0, 0, 0, 0, time.UTC))
	st, err := store.Open(context.Background(), store.Options{Dir: filepath.Join(t.TempDir(), "core"), BusyTimeout: 100 * time.Millisecond, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	// The slice records no version of its check yet, and none goes live without
	// one, so the fixture gives it a digest and records it.
	coded := Slice
	coded.Code = "sha256:c"
	m, err := liveswitch.New(st, liveswitch.Options{
		Slices: []liveswitch.Slice{coded},
		Window: func(_ context.Context, key string) (time.Duration, error) {
			if key != liveswitch.WindowAfterEngine {
				t.Errorf("the window read from %s", key)
			}
			return 24 * time.Hour, nil
		},
		EarlyGoLive: func(context.Context) (string, error) { return liveswitch.EarlyByRecord, nil },
		MustAllow:   func() (string, error) { return "", nil },
		Rules:       liveswitch.NoRules,
	})
	if err == nil {
		err = m.Rebase(context.Background(), Slice.Name, "")
	}
	if err != nil {
		t.Fatal(err)
	}
	return m, st, clk
}

// The slice merges off, and the core turns it on only once a window has
// closed clean: never with no window, an open one, or one that saw the
// computation disagree with the shell on a compared field.
func TestTheSwitchTurnsOnOnlyAfterACleanClosedWindow(t *testing.T) {
	ctx := context.Background()
	m, st, clk := mechanism(t)
	if m.Live(ctx, Slice.Name, "planwright") {
		t.Fatal("the slice merged live")
	}
	evaluate := func() {
		t.Helper()
		if _, err := m.Evaluate(ctx, Slice.Name); err != nil {
			t.Fatal(err)
		}
	}
	clk.Advance(72 * time.Hour)
	evaluate()
	if m.Live(ctx, Slice.Name, "") {
		t.Error("on with no window")
	}
	if err := m.Observe(ctx, Slice.Name, liveswitch.Observation{SessionType: call.HeadlessWorker}); err != nil {
		t.Fatal(err)
	}
	clk.Advance(time.Hour)
	if err := m.Observe(ctx, Slice.Name, liveswitch.Observation{SessionType: call.Tower, Differs: "cadence"}); err != nil {
		t.Fatal(err)
	}
	clk.Advance(12 * time.Hour)
	evaluate()
	if m.Live(ctx, Slice.Name, "") {
		t.Error("on with its window open")
	}
	clk.Advance(48 * time.Hour)
	evaluate()
	if m.Live(ctx, Slice.Name, "") {
		t.Error("on after an unclean window")
	}
	if err := m.Observe(ctx, Slice.Name, liveswitch.Observation{Differs: "verdict"}); err == nil {
		t.Error("a field the slice does not compare was observed")
	}
	if state, err := st.SwitchState(ctx, Slice.Name); err != nil || state == store.SwitchOn {
		t.Errorf("the switch reads %q, %v", state, err)
	}
}

// A clean window closing turns it on, which the judge then reads.
func TestACleanClosedWindowTurnsItOn(t *testing.T) {
	ctx := context.Background()
	m, _, clk := mechanism(t)
	if err := m.Observe(ctx, Slice.Name, liveswitch.Observation{SessionType: call.HeadlessWorker}); err != nil {
		t.Fatal(err)
	}
	clk.Advance(25 * time.Hour)
	if _, err := m.Evaluate(ctx, Slice.Name); err != nil {
		t.Fatal(err)
	}
	if !m.Live(ctx, Slice.Name, "planwright") {
		t.Error("still off after a clean closed window")
	}
}

// A switch whose state cannot be read is no answer, never off.
func TestAnUnreadableSwitchIsNoAnswer(t *testing.T) {
	ctx := context.Background()
	m, st, _ := mechanism(t)
	if state, live, err := m.Deciding(ctx, Slice.Name, "planwright"); err != nil || live || state != store.SwitchOff {
		t.Errorf("merged: %q, live %v, %v", state, live, err)
	}
	if _, _, err := m.Deciding(ctx, "no-such-slice", "planwright"); err == nil {
		t.Error("a slice the switch does not know read as off")
	}
	// The judge tells a switch on for one program from one off by the state.
	for _, c := range []struct {
		state string
		live  bool
	}{{store.SwitchProgram, false}, {store.SwitchOn, true}} {
		if err := st.UpdateSwitch(ctx, Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
			return &store.SwitchWrite{State: c.state}, nil
		}); err != nil {
			t.Fatal(err)
		}
		if state, live, err := m.Deciding(ctx, Slice.Name, "planwright"); err != nil || live != c.live || state != c.state {
			t.Errorf("%s: %q, live %v, %v", c.state, state, live, err)
		}
	}
	st.Close()
	if _, _, err := m.Deciding(ctx, Slice.Name, "planwright"); err == nil {
		t.Error("an unreadable switch read as off")
	}
}
