package store

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"testing"
	"time"
)

// record writes the operator approval record a fixture act names.
func (s *Store) record(t *testing.T, id, act, target, words string) {
	t.Helper()
	err := s.write(t.Context(), func(tx *sql.Tx) error {
		_, err := tx.ExecContext(t.Context(), `INSERT INTO approvals (id,act,target,commit_sha,words,source,at)
			VALUES (?,?,?,'c0ffee',?,'fixture',?)`, id, act, target, words, s.clock.Now().Unix())
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
}

// REQ-B1.4: service mode is enabled only by a recorded operator yes, whose
// words and time the capability row carries.
func TestACapabilityNeedsTheOperatorsRecord(t *testing.T) {
	s := open(t, options(t))
	ctx := t.Context()
	enabled := func() bool {
		t.Helper()
		c, err := s.Capability(ctx, CapabilityService)
		if err != nil {
			t.Fatal(err)
		}
		return c.Enabled
	}
	s.record(t, "other", ActHostEnable, "another-capability", "yes")
	s.record(t, "off", ActHostDisable, CapabilityService, "stop it")
	for name, id := range map[string]string{"no record": "", "an unknown record": "none", "a record for another capability": "other", "a record for the other act": "off"} {
		if err := s.SetCapability(ctx, CapabilityService, true, id, "c0ffee"); !errors.Is(err, ErrNoApproval) {
			t.Errorf("%s: %v, want a refusal for want of an approval", name, err)
		}
	}
	if enabled() {
		t.Fatal("a refused enable left the capability enabled")
	}
	s.record(t, "yes", ActHostEnable, CapabilityService, "yes, run the service here")
	if err := s.SetCapability(ctx, CapabilityService, true, "yes", "decade"); !errors.Is(err, ErrNoApproval) {
		t.Errorf("a record for another commit: %v", err)
	}
	if err := s.SetCapability(ctx, "teleport", true, "yes", "c0ffee"); err == nil {
		t.Error("an unknown capability was enabled")
	}
	given := s.clock.Now().UTC()
	fake(s).Advance(time.Hour)
	if err := s.SetCapability(ctx, CapabilityService, true, "yes", "c0ffee"); err != nil {
		t.Fatal(err)
	}
	c, err := s.Capability(ctx, CapabilityService)
	if err != nil || !c.Enabled || c.Words != "yes, run the service here" || !c.At.Equal(given.Truncate(time.Second)) {
		t.Errorf("the row is %+v, %v; want the operator's words and the time they were given", c, err)
	}
	if err := s.SetCapability(ctx, CapabilityService, true, "yes", "c0ffee"); !errors.Is(err, ErrNoApproval) {
		t.Errorf("a used record enabled again: %v", err)
	}
	if err := s.SetCapability(ctx, CapabilityService, false, "off", "c0ffee"); err != nil || enabled() {
		t.Errorf("the operator's off: %v, enabled %v", err, enabled())
	}
}

func (s *Store) waiting(t *testing.T) []string {
	t.Helper()
	ps, err := s.Notifications(t.Context(), routing(""))
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	for _, p := range ps {
		if strings.Contains(p.Text, "secret body") || p.Item.Body != "" {
			t.Errorf("a push to the operator carries the item's text: %+v", p)
		}
		ids = append(ids, p.Item.ID)
	}
	return ids
}

// REQ-E1.15: a push the notification seam did not take is still owed, and one
// it took is not made again; an item the operator owns is pushed when it is
// delivered and again at its timer.
func TestAPushIsOwedUntilTheSeamTakesIt(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.attended("lead", "tower")
	p.worker("w", "alpha", "lead")
	p.worker("orphan", "beta", "")
	rt := routing("")
	s.raise(t, rt, "owned", KindPrompt, "w", "secret body")
	s.raise(t, rt, "unowned", KindPrompt, "orphan", "secret body")
	s.delivered(t, rt)
	if got := s.waiting(t); len(got) != 1 || got[0] != "unowned" {
		t.Fatalf("after delivery the pushes owed are %v, want the operator's own item", got)
	}
	if got := s.waiting(t); len(got) != 0 {
		t.Fatalf("a push just claimed was claimed again: %v", got)
	}
	fake(s).Advance(redeliver)
	if got := s.waiting(t); len(got) != 1 {
		t.Fatalf("a push the seam did not take is not owed again: %v", got)
	}
	if err := s.Notified(t.Context(), "unowned"); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(redeliver)
	if got := s.waiting(t); len(got) != 0 {
		t.Fatalf("a push the seam took is still owed: %v", got)
	}
	fake(s).Advance(timer)
	if _, err := s.Escalate(t.Context(), rt); err != nil {
		t.Fatal(err)
	}
	if got := s.waiting(t); len(got) != 2 {
		t.Fatalf("at the timer the pushes owed are %v, want both items", got)
	}
	if err := s.Notified(t.Context(), "owned"); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(redeliver)
	if err := s.MarkRead(t.Context(), "unowned", Operator); err != nil {
		t.Fatal(err)
	}
	if got := s.waiting(t); len(got) != 0 {
		t.Errorf("a push is owed for an item since read, or one the seam took: %v", got)
	}
}

// Due is a read that says whether a pass has work, so a core call with none
// takes no write lock.
func TestDueSaysWhetherAPassHasWork(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.attended("lead", "tower")
	p.worker("w", "alpha", "lead")
	rt := routing("")
	due := func(want bool, when string) {
		t.Helper()
		if got, err := s.Due(t.Context(), rt); err != nil || got != want {
			t.Errorf("%s: due %v, %v; want %v", when, got, err, want)
		}
	}
	due(false, "with an empty inbox")
	s.raise(t, rt, "p", KindPrompt, "w", "body")
	due(true, "with an item queued")
	s.delivered(t, rt)
	due(false, "just delivered")
	fake(s).Advance(redeliver)
	due(true, "at the redelivery interval")
	s.delivered(t, rt)
	due(false, "just redelivered")
	fake(s).Advance(timer - redeliver)
	s.delivered(t, rt)
	due(true, "at the timer")
	if _, err := s.Escalate(t.Context(), rt); err != nil {
		t.Fatal(err)
	}
	due(true, "with a push owed")
	if got := s.waiting(t); len(got) != 1 {
		t.Fatalf("claimed %v", got)
	}
	due(false, "with the push claimed")
	if err := s.Notified(t.Context(), "p"); err != nil {
		t.Fatal(err)
	}
	due(false, "with the push made")
}

// REQ-F1.4: a live session on a superseded root is raised to its owner, once
// for each install it is behind.
func TestASessionOnASupersededRootIsRaisedToItsOwner(t *testing.T) {
	s := open(t, options(t))
	ctx := context.WithoutCancel(t.Context())
	p := people{t, s}
	p.attended("lead", "tower")
	launch := func(id, root string) {
		t.Helper()
		if err := s.LaunchSession(ctx, Session{ID: id, Type: "headless-worker", Program: "alpha"}, Launch{Launcher: "lead", Root: root}); err != nil {
			t.Fatal(err)
		}
	}
	launch("old", "/roots/1.0.0")
	launch("current", "/roots/2.0.0")
	launch("ended", "/roots/1.0.0")
	launch("unknown", "")
	if err := s.Collect(ctx, "ended"); err != nil {
		t.Fatal(err)
	}
	if err := s.SeenRoot(ctx, "lead", "/roots/1.0.0"); err != nil {
		t.Fatal(err)
	}
	rt := routing("")
	raised := func(installed string) map[string]string {
		t.Helper()
		its, err := s.RaiseStaleRoots(ctx, rt, installed)
		if err != nil {
			t.Fatal(err)
		}
		got := map[string]string{}
		for _, it := range its {
			if it.Kind != KindFailure || !strings.Contains(it.Body, installed) || strings.Count(it.Body, "/roots/") != 2 {
				t.Errorf("the raise does not name both roots: %+v", it)
			}
			got[it.Source] = it.Owner
		}
		return got
	}
	got := raised("/roots/2.0.0")
	if len(got) != 2 || got["old"] != SessionOwner("lead") || got["lead"] != Operator {
		t.Fatalf("raised %v, want old to its launcher and lead to the operator", got)
	}
	if got := raised("/roots/2.0.0"); len(got) != 0 {
		t.Errorf("raised again for the same install: %v", got)
	}
	if err := s.SeenRoot(ctx, "old", "/roots/2.0.0"); err != nil {
		t.Fatal(err)
	}
	if got := raised("/roots/3.0.0"); len(got) != 3 {
		t.Errorf("after the next install raised %v, want every session on a root before it", got)
	}
	roots, err := s.SessionRoots(ctx)
	if err != nil || roots["old"] != "/roots/2.0.0" || roots["unknown"] != "" || len(roots) != 4 {
		t.Errorf("the live sessions' roots are %v, %v", roots, err)
	}
	if err := s.SeenRoot(ctx, "nobody", "/roots/2.0.0"); err != nil {
		t.Errorf("a session with no row: %v", err)
	}
}
