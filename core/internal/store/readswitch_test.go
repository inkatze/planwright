package store

import (
	"context"
	"errors"
	"reflect"
	"testing"
	"time"
)

// A switch and its open window read back whole without the write lock, so
// the core's turn can pick the slices worth judging while another writer
// holds the store.
func TestReadSwitchReadsWithoutTheWriteLock(t *testing.T) {
	o := options(t)
	s := openFresh(t, o)
	ctx := context.Background()
	if got, err := s.ReadSwitch(ctx, "question-check"); err != nil || !reflect.DeepEqual(got, Switch{State: SwitchOff}) {
		t.Fatalf("a slice with no row read %+v, %v; want off with no window", got, err)
	}
	for _, typ := range []string{"headless-worker", "headless-worker", "kickoff"} {
		if err := s.ObserveShadow(ctx, "question-check", Observed{SessionType: typ}); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.ObserveShadow(ctx, "question-check", Observed{SessionType: "kickoff", Differs: "must-allow"}); err != nil {
		t.Fatal(err)
	}
	if err := s.UpdateSwitch(ctx, "question-check", nil, func(Switch, time.Time) (*SwitchWrite, error) {
		return &SwitchWrite{State: SwitchProgram, Reported: true, Version: "v1", Raise: true}, nil
	}); err != nil {
		t.Fatal(err)
	}
	want := Switch{State: SwitchProgram, Reported: true, Version: "v1", Window: &Window{Opened: epoch, Raised: true, Tallies: []Tally{
		{SessionType: "headless-worker", Seen: 2},
		{SessionType: "kickoff", Seen: 1},
		{SessionType: "kickoff", Differs: "must-allow", Seen: 1},
	}}}

	holder := openFresh(t, o)
	conn, err := holder.db.Conn(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if _, err := conn.ExecContext(ctx, "BEGIN IMMEDIATE"); err != nil {
		t.Fatal(err)
	}
	defer func() {
		if _, err := conn.ExecContext(ctx, "ROLLBACK"); err != nil {
			t.Error(err)
		}
	}()
	got, err := s.ReadSwitch(ctx, "question-check")
	if err != nil || !reflect.DeepEqual(got, want) {
		t.Errorf("read %+v (window %+v), %v; want %+v (window %+v)", got, got.Window, err, want, want.Window)
	}
}

// A cancelled read returns the turn's error, not a switch.
func TestACancelledReadSwitchReadsNothing(t *testing.T) {
	s := open(t, options(t))
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if got, err := s.ReadSwitch(ctx, "question-check"); !errors.Is(err, context.Canceled) || !reflect.DeepEqual(got, Switch{}) {
		t.Errorf("a cancelled read returned %+v, %v; want nothing and the cancel", got, err)
	}
}
