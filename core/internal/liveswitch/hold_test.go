package liveswitch

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/store"
)

const holding = "the findings recorded for its go-live are not settled"

// under is the mechanism of a release whose registration of the slice carries
// the hold given, over the fixture's store.
func (f *fixture) under(s Slice, hold string) *Mechanism {
	f.t.Helper()
	s.Hold = hold
	o := f.opts
	o.Slices = []Slice{s}
	m, err := New(f.st, o)
	if err != nil {
		f.t.Fatal(err)
	}
	return m
}

// REQ-H1.15: under a hold in its registration a slice is turned on by no
// turn and by no act, each naming the hold and changing nothing.
func TestAHoldKeepsTheSwitchOff(t *testing.T) {
	ctx := context.Background()
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	held := f.under(engine, holding)

	out, err := held.Evaluate(ctx, engine.Name)
	if err != nil {
		t.Fatal(err)
	}
	f.waits(out, engine, holding)

	f.approve("early", ActOn, engine.Name)
	_, err = held.Act(ctx, Request{Act: ActOn, Slice: engine.Name, Approval: "early", Commit: commit})
	if !errors.Is(err, ErrRefused) || !strings.Contains(err.Error(), holding) {
		t.Errorf("an early go-live under the hold: %v", err)
	}
	if got := f.one("SELECT count(*) FROM approvals WHERE used IS NOT NULL"); got != "0" {
		t.Error("the refused go-live used its approval record")
	}
	if f.live(engine, "") || len(f.logged()) != 0 {
		t.Error("the hold let the switch move")
	}
	if out := f.eval(); len(out.Flips) != 1 || !f.live(engine, "") {
		t.Errorf("with the hold gone the turn did %+v", out)
	}
}

// REQ-H1.15: a switch already on reads as off under a hold, and stays off
// once the hold is removed until a later turn or act turns it on.
func TestASwitchOnUnderAHoldReadsAsOffAndStaysOff(t *testing.T) {
	ctx := context.Background()
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	if out := f.eval(); len(out.Flips) != 1 {
		t.Fatalf("the slice did not go live: %+v", out)
	}
	state, live, err := f.under(engine, holding).Deciding(ctx, engine.Name, "")
	if err != nil || live || state != store.SwitchOff {
		t.Errorf("under the hold the switch reads %q, live %v, %v", state, live, err)
	}
	if f.live(engine, "") {
		t.Error("the switch came back on with the hold gone")
	}
	logs := f.logged()
	if last := logs[len(logs)-1]; last.Outcome != store.SwitchOff || !strings.Contains(last.Reason, holding) {
		t.Errorf("the hold's turn off logged %+v", last)
	}
	if r := f.reports(); !strings.Contains(r[len(r)-1], holding) {
		t.Errorf("the hold's turn off was not reported: %q", r)
	}
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	if f.eval(); !f.live(engine, "") {
		t.Error("a later turn did not turn it on")
	}
}

// A store that cannot be written reads the held switch as off all the same.
func TestAHeldSwitchReadsAsOffWhenItCannotBeWritten(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	f.eval()
	free := f.hold()
	defer free()
	if state, live, err := f.under(engine, holding).Deciding(context.Background(), engine.Name, ""); live || err != nil || state != store.SwitchOff {
		t.Errorf("the held switch reads %q, live %v, %v", state, live, err)
	}
}

// REQ-H1.15: an act turning the switch off still works under a hold.
func TestAnActOffWorksUnderAHold(t *testing.T) {
	f := build(t, engine)
	f.see(engine, "", sessionTypes...)
	f.clk.Advance(3 * day)
	f.eval()
	f.approve("off", ActOff, engine.Name)
	flip, err := f.under(engine, holding).Act(context.Background(), Request{Act: ActOff, Slice: engine.Name, Approval: "off", Commit: commit})
	if err != nil || flip.To != store.SwitchOff {
		t.Fatalf("the act off gave %+v, %v", flip, err)
	}
	if got := f.one("SELECT held FROM live_switches WHERE slice='engine'"); got != "1" {
		t.Error("the act off left no operator's hold")
	}
}
