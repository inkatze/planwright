package sandbox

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

const day = 24 * time.Hour

var epoch = time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)

type switchFixture struct {
	t   *testing.T
	m   *liveswitch.Mechanism
	st  *store.Store
	clk *clock.Fake
}

// prove records a run on the fixture's host that showed the real sandbox
// refusing the writes this version of the profile denies.
func (f *switchFixture) prove() {
	f.t.Helper()
	version, _ := Slice.Checks("")
	if err := f.st.ProveSandbox(context.Background(), "host", Slice.Name, version, nil); err != nil {
		f.t.Fatal(err)
	}
}

func newSwitch(t *testing.T) *switchFixture {
	t.Helper()
	clk := clock.NewFake(epoch)
	st, err := store.Open(context.Background(), store.Options{
		Dir: filepath.Join(t.TempDir(), "core"), BusyTimeout: 100 * time.Millisecond, Snapshots: 1, Clock: clk,
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	m, err := liveswitch.New(st, liveswitch.Options{
		Slices: []liveswitch.Slice{Slice},
		Window: func(_ context.Context, key string) (time.Duration, error) {
			if key != liveswitch.WindowSandboxProfile {
				t.Errorf("the profile's window read the setting %s", key)
			}
			return 3 * day, nil
		},
		EarlyGoLive: func(context.Context) (string, error) { return liveswitch.EarlyByRecord, nil },
		MustAllow:   func() (string, error) { return "", nil },
		Rules:       liveswitch.NoRules,
		Host:        "host",
	})
	if err == nil {
		err = m.Rebase(context.Background(), Slice.Name, "")
	}
	if err != nil {
		t.Fatal(err)
	}
	return &switchFixture{t: t, m: m, st: st, clk: clk}
}

func (f *switchFixture) see(differs string, types ...string) {
	f.t.Helper()
	for _, typ := range types {
		if err := f.m.Observe(context.Background(), Slice.Name, liveswitch.Observation{SessionType: typ, Differs: differs}); err != nil {
			f.t.Fatal(err)
		}
	}
}

func (f *switchFixture) flips() []liveswitch.Flip {
	f.t.Helper()
	out, err := f.m.Evaluate(context.Background(), Slice.Name)
	if err != nil {
		f.t.Fatal(err)
	}
	return out.Flips
}

func (f *switchFixture) profile(program string) ([]byte, bool) {
	f.t.Helper()
	b, ok, err := ForLaunch(context.Background(), f.m.Live, program, worker, capable)
	if err != nil {
		f.t.Fatal(err)
	}
	return b, ok
}

// REQ-H1.5: the profile's switch is registered as the sandbox-profile slice,
// judged as a permission slice on its own window, two-step on one program.
func TestTheProfileIsItsOwnPermissionSlice(t *testing.T) {
	if Slice.Name != "sandbox-profile" || Slice.GoLive != "7.1" || Slice.Kind != liveswitch.Permission ||
		Slice.WindowKey != liveswitch.WindowSandboxProfile || Slice.Program == "" {
		t.Errorf("the registration: %+v", Slice)
	}
}

// REQ-H1.5: with the live switch off no session's outcome changes: no launch
// gets the profile, on any program.
func TestWithTheSwitchOffNoLaunchGetsTheProfile(t *testing.T) {
	f := newSwitch(t)
	for _, program := range []string{Slice.Program, "dotfiles", ""} {
		if b, ok := f.profile(program); ok || b != nil {
			t.Errorf("program %q got a profile with the switch off: %s", program, b)
		}
	}
	never := func(context.Context, string, string) bool { return false }
	if b, ok, err := ForLaunch(context.Background(), never, Slice.Program, worker, capable); ok || b != nil || err != nil {
		t.Errorf("a switch reading off: %s, %v, %v", b, ok, err)
	}
	// A switch the launch cannot place still gives no profile.
	if b, ok, err := ForLaunch(context.Background(), nil, Slice.Program, worker, capable); ok || b != nil || err == nil {
		t.Errorf("no switch to read: %s, %v, %v", b, ok, err)
	}
	// With the switch on, a session the profile cannot place gives no profile.
	always := func(context.Context, string, string) bool { return true }
	unplaced := worker
	unplaced.Scratch = "relative"
	if b, ok, err := ForLaunch(context.Background(), always, Slice.Program, unplaced, capable); ok || b != nil || err == nil {
		t.Errorf("a session it cannot place: %s, %v, %v", b, ok, err)
	}
}

// REQ-H1.5: the switch refuses to turn on with no closed window, or with a
// window holding a floor disagreement.
func TestTheSwitchRefusesAnOpenOrUncleanWindow(t *testing.T) {
	f := newSwitch(t)
	f.prove()
	if got := f.flips(); len(got) != 0 {
		t.Errorf("no window at all: %v", got)
	}
	f.see("", call.Types()...)
	f.clk.Advance(3*day - time.Second)
	if got := f.flips(); len(got) != 0 {
		t.Errorf("a window still open: %v", got)
	}
	if _, ok := f.profile(Slice.Program); ok {
		t.Error("a launch got the profile before its window closed")
	}

	g := newSwitch(t)
	g.prove()
	g.see("", call.Types()...)
	g.see(liveswitch.FloorDisagreement, call.HeadlessWorker)
	g.clk.Advance(4 * day)
	if got := g.flips(); len(got) != 0 {
		t.Errorf("a window holding a floor disagreement: %v", got)
	}
	if _, ok := g.profile(Slice.Program); ok {
		t.Error("a launch got the profile over an unclean window")
	}
}

// REQ-H1.14: once the window closes clean, a run on its host having shown the
// real sandbox refusing the writes, the core turns it on for its one program
// first: that program's launches get the profile, no other's do.
func TestACleanClosedWindowTurnsItOnForOneProgram(t *testing.T) {
	f := newSwitch(t)
	f.see("", call.Types()...)
	f.clk.Advance(3 * day)
	if got := f.flips(); len(got) != 0 {
		t.Fatalf("flips %v with no run recorded, want none", got)
	}
	if _, ok := f.profile(Slice.Program); ok {
		t.Error("a launch got the profile with no run recorded")
	}
	f.prove()
	got := f.flips()
	if len(got) != 1 || got[0].Program != Slice.Program {
		t.Fatalf("flips %v, want one for %s", got, Slice.Program)
	}
	b, ok := f.profile(Slice.Program)
	if !ok {
		t.Fatal("the program's launch got no profile once live")
	}
	if findings := Check(b, worker, capable); len(findings) != 0 {
		t.Errorf("the live profile: %q", findings)
	}
	if _, ok := f.profile("dotfiles"); ok {
		t.Error("another program's launch got the profile on the first step")
	}
}
