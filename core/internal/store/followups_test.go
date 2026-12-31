package store

import (
	"errors"
	"strings"
	"testing"
	"time"
)

func (s *Store) follows(t *testing.T, p WorkProduct) {
	t.Helper()
	p.Kind = FollowUp
	if p.Program == "" {
		p.Program = "alpha"
	}
	if p.Text == "" {
		p.Text = "Look at the build again."
	}
	if err := s.OpenProduct(t.Context(), p); err != nil {
		t.Fatal(err)
	}
}

func (s *Store) falls(t *testing.T) {
	t.Helper()
	if err := s.RaiseFollowUps(t.Context(), routing("hub")); err != nil {
		t.Fatal(err)
	}
}

func (s *Store) delivers(t *testing.T) map[string]string {
	t.Helper()
	ds, err := s.Deliveries(t.Context(), routing("hub"))
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, d := range ds {
		if d.Item.Kind == KindFollowUp {
			out[d.Item.Refers] = d.To
		}
	}
	return out
}

const followItems = "SELECT count(*) FROM inbox_items WHERE kind='follow-up'"

// REQ-E1.18: a follow-up whose day has come, or whose event is recorded, is
// one inbox item for its program's mission control; one a day early, one whose
// event is not recorded and one closed before are none.
func TestADueFollowUpIsOneItem(t *testing.T) {
	s := desk(t)
	now := s.clock.Now()
	if err := s.AddEvent(t.Context(), "w", "release-cut", "an earlier one"); err != nil {
		t.Fatal(err)
	}
	clk := fake(s)
	clk.Advance(time.Hour)
	s.follows(t, WorkProduct{ID: "day", Day: now.Add(24 * time.Hour)})
	s.follows(t, WorkProduct{ID: "event", Event: "release-cut"})
	s.follows(t, WorkProduct{ID: "subject", Event: "ci pr:12"})
	s.follows(t, WorkProduct{ID: "closed", Day: now.Add(24 * time.Hour)})
	s.follows(t, WorkProduct{ID: "none"})
	if err := s.CloseProduct(t.Context(), FollowUp, "closed", "pull:acme/widgets#7"); err != nil {
		t.Fatal(err)
	}
	s.falls(t)
	if n := s.one(t, followItems); n != "0" {
		t.Fatalf("%s items before anything is due", n)
	}
	if err := s.AddEvent(t.Context(), "w", "release-cut", "cut"); err != nil {
		t.Fatal(err)
	}
	s.gate(t, Event{Session: "w", Kind: "ci", Subject: "pr:12", Version: "a", Seq: 1, Class: "routine", Body: "green"}, deliver)
	clk.Advance(23 * time.Hour)
	s.falls(t)
	s.falls(t)
	got := s.delivers(t)
	if len(got) != 3 || got["day"] != "mc" || got["event"] != "mc" || got["subject"] != "mc" {
		t.Errorf("delivered %v", got)
	}
	if n := s.one(t, followItems); n != "3" {
		t.Errorf("%s items for three due", n)
	}
	it, err := s.Item(t.Context(), "follow-up:day:1")
	if err != nil || !it.At.Equal(now.Add(24*time.Hour)) || !strings.Contains(it.Body, "Look at the build again.") {
		t.Errorf("%+v, %v: its time runs from when it fell due", it, err)
	}
}

// REQ-E1.18: the item closes with the follow-up, or when its trigger moves to
// one not yet met, which raises a new item once met. A message that names it
// does neither.
func TestADueFollowUpEndsWithItsTriggerOrItsClose(t *testing.T) {
	s := desk(t)
	clk := fake(s)
	day := s.clock.Now().Add(time.Hour)
	s.follows(t, WorkProduct{ID: "f-1", Day: day})
	s.follows(t, WorkProduct{ID: "f-2", Day: day})
	clk.Advance(time.Hour)
	s.falls(t)
	if _, err := s.Send(t.Context(), "m", "mc", "w", "Take follow-up:f-1 from here."); err != nil {
		t.Fatal(err)
	}
	s.falls(t)
	open := "SELECT coalesce(group_concat(id),'') FROM (SELECT id FROM inbox_items WHERE kind='follow-up' AND state IN ('queued','delivered') ORDER BY id)"
	if got := s.one(t, open); got != "follow-up:f-1:1,follow-up:f-2:1" {
		t.Fatalf("open items %q", got)
	}
	if err := s.SetTrigger(t.Context(), "f-1", day, ""); err == nil {
		t.Error("a trigger already met was taken")
	}
	later := s.clock.Now().Add(24 * time.Hour)
	if err := s.SetTrigger(t.Context(), "f-1", later, ""); err != nil {
		t.Fatal(err)
	}
	if err := s.CloseProduct(t.Context(), FollowUp, "f-2", "pull:acme/widgets#7"); err != nil {
		t.Fatal(err)
	}
	s.falls(t)
	if got := s.one(t, open); got != "" {
		t.Errorf("open items %q", got)
	}
	if err := s.SetTrigger(t.Context(), "f-2", later, ""); err == nil {
		t.Error("a closed follow-up took a trigger")
	}
	clk.Advance(24 * time.Hour)
	s.falls(t)
	if got := s.one(t, open); got != "follow-up:f-1:2" {
		t.Errorf("open items %q", got)
	}
}

// REQ-E1.18, REQ-E1.14: it goes to whoever holds the program's name when it is
// delivered, and with nobody there to the next in the owner order.
func TestADueFollowUpFollowsTheName(t *testing.T) {
	s := desk(t)
	p := people{t, s}
	p.mc("hubmc", "hub")
	s.follows(t, WorkProduct{ID: "held", Day: s.clock.Now()})
	s.follows(t, WorkProduct{ID: "nobody", Program: "beta", Text: "Beta's own words.", Day: s.clock.Now()})
	s.falls(t)
	if got := s.delivers(t); got["held"] != "mc" || got["nobody"] != "hubmc" {
		t.Errorf("delivered %v", got)
	}
	if err := s.exec(t.Context(), "UPDATE sessions SET holds=NULL WHERE id='mc'"); err != nil {
		t.Fatal(err)
	}
	p.attended("mc2", "mission-control")
	fake(s).Advance(routing("hub").Redeliver)
	s.falls(t)
	if got := s.delivers(t); got["held"] != "mc2" {
		t.Errorf("after the handover: %v", got)
	}
	fake(s).Advance(routing("hub").Timer)
	if _, err := s.Escalate(t.Context(), routing("hub")); err != nil {
		t.Fatal(err)
	}
	seen, err := s.Listing(t.Context(), routing("hub"), "hubmc")
	if err != nil {
		t.Fatal(err)
	}
	for _, l := range seen {
		if l.Item.Program == "alpha" && strings.Contains(l.Item.Body, "Look at the build") {
			t.Errorf("the escalation hub is shown %q", l.Item.Body)
		}
	}
}

// entry logs one decision and returns its number.
func (s *Store) entry(t *testing.T, d DecisionEntry) int64 {
	t.Helper()
	d.Digest = "sha256:row"
	if err := s.LogDecision(t.Context(), d); err != nil {
		t.Fatal(err)
	}
	var id int64
	if err := s.db.QueryRowContext(t.Context(), "SELECT max(id) FROM decisions").Scan(&id); err != nil {
		t.Fatal(err)
	}
	return id
}

// REQ-E1.16: what was opened over a refusal closes as fixed only on a later
// allowing entry of this host for the same call that the harness did not then
// refuse, or on an operator record.
func TestARefusalClosesAsFixedOnItsReplay(t *testing.T) {
	s := desk(t)
	ctx := t.Context()
	allow := DecisionEntry{Session: "w", Kind: "worker", Outcome: "allow", Tier: "parser", Call: "sha256:call", ToolUse: "u-0"}
	early := s.entry(t, allow)
	refusal := s.entry(t, DecisionEntry{Session: "w", Kind: "worker", Outcome: "deny", Tier: "floor", Call: "sha256:call", ToolUse: "u-1"})
	for name, over := range map[string]int64{"an allowing entry": early, "no entry": 999} {
		if err := s.OpenProduct(ctx, WorkProduct{Kind: FollowUp, ID: "f-x", Program: "alpha", Text: "x", Over: over}); err == nil {
			t.Errorf("a follow-up was opened over %s", name)
		}
	}
	s.follows(t, WorkProduct{ID: "f-1", Over: refusal})
	s.follows(t, WorkProduct{ID: "f-2", Over: refusal})
	s.follows(t, WorkProduct{ID: "plain"})
	other := allow
	other.Call, other.ToolUse = "sha256:other", "u-2"
	refused := allow
	refused.ToolUse = "u-3"
	unnamed := allow
	unnamed.ToolUse = ""
	for name, ref := range map[string]string{
		"a session's word":              "it works now",
		"a merged pull request":         "pull:acme/widgets#7",
		"an earlier entry":              entryRef(early),
		"another call":                  entryRef(s.entry(t, other)),
		"an entry that names no call":   entryRef(s.entry(t, unnamed)),
		"one the harness then refused":  entryRef(func() int64 { id := s.entry(t, refused); s.entry(t, harnessRefused("u-3")); return id }()),
		"the refusal itself":            entryRef(refusal),
		"a record nobody gave":          "approval:none",
		"an entry that is not a number": "decision:x",
	} {
		if err := s.CloseProduct(ctx, FollowUp, "f-1", ref); !errors.Is(err, ErrNotReplayed) && !errors.Is(err, ErrNoApproval) {
			t.Errorf("closed on %s: %v", name, err)
		}
	}
	allow.ToolUse = "u-4"
	later := entryRef(s.entry(t, allow))
	if err := s.exec(ctx, "UPDATE opened_over SET host='elsewhere' WHERE subject='follow-up:f-2'"); err != nil {
		t.Fatal(err)
	}
	if err := s.CloseProduct(ctx, FollowUp, "f-2", later); !errors.Is(err, ErrNotReplayed) {
		t.Errorf("closed on another host's log: %v", err)
	}
	if err := s.CloseProduct(ctx, FollowUp, "f-1", later); err != nil {
		t.Error(err)
	}
	if err := s.exec(ctx, "INSERT INTO approvals (id,act,target,commit_sha,words,source,at) VALUES ('a-1',?,'follow-up:f-2','','Leave it.','mc',0)", ActCloseFixed); err != nil {
		t.Fatal(err)
	}
	if err := s.CloseProduct(ctx, FollowUp, "f-2", "approval:a-1"); err != nil {
		t.Error(err)
	}
	if used := s.one(t, "SELECT used IS NOT NULL FROM approvals WHERE id='a-1'"); used != "1" {
		t.Error("the operator record can be used again")
	}
	if err := s.CloseProduct(ctx, FollowUp, "plain", "pull:acme/widgets#7"); err != nil {
		t.Errorf("one opened over no entry: %v", err)
	}
}

// REQ-E1.16: one call has other entries beside the engine's own: what a trial
// would have answered and what a shell guard did. None is a refusal to open
// over, or an allowing entry to close on.
func TestOnlyTheEnginesAndTheHarnessesEntriesCount(t *testing.T) {
	s := desk(t)
	ctx := t.Context()
	of := func(outcome, tier, use string) int64 {
		return s.entry(t, DecisionEntry{Session: "w", Kind: "worker", Outcome: outcome, Tier: tier, Call: "sha256:call", ToolUse: use})
	}
	beside := []string{"sandbox-profile", "shell-guard", "question-check"}
	for _, tier := range beside {
		if err := s.OpenProduct(ctx, WorkProduct{Kind: FollowUp, ID: "f-x", Program: "alpha", Text: "x", Over: of("deny", tier, "u-0")}); err == nil {
			t.Errorf("opened over a %s entry", tier)
		}
	}
	refusal := of("deny", "floor", "u-1")
	s.follows(t, WorkProduct{ID: "f-1", Over: refusal})
	for _, use := range []string{"u-1", "u-2"} {
		for _, tier := range beside {
			if err := s.CloseProduct(ctx, FollowUp, "f-1", entryRef(of("allow", tier, use))); !errors.Is(err, ErrNotReplayed) {
				t.Errorf("closed on a %s entry of %s: %v", tier, use, err)
			}
		}
	}
	allowed := of("allow", "parser", "u-3")
	if got, err := s.Refusals(ctx, "alpha", 0, 9); err != nil || len(got) != 1 || got[0].ID != refusal {
		t.Errorf("refusals %+v, %v", got, err)
	}
	if got, err := s.Refusals(ctx, "alpha", refusal, 9); err != nil || len(got) != 1 || got[0].ID != allowed {
		t.Errorf("later entries %+v, %v", got, err)
	}
	if err := s.CloseProduct(ctx, FollowUp, "f-1", entryRef(allowed)); err != nil {
		t.Error(err)
	}
}

func harnessRefused(use string) DecisionEntry {
	return DecisionEntry{Session: "w", Kind: "worker", Outcome: "deny", Tier: "harness", Call: "sha256:call", ToolUse: use}
}

// REQ-E1.16: a request opened over a refusal closes on the same terms.
func TestARequestOverARefusalClosesOnItsReplay(t *testing.T) {
	s := desk(t)
	call := DecisionEntry{Session: "w", Outcome: "deny", Tier: "floor", Call: "sha256:call", ToolUse: "u-1"}
	r := s.types(t, "mc", "The push is refused.")
	if err := s.OpenOver(t.Context(), routing("hub"), r.ID, "mc", s.entry(t, call)); err != nil {
		t.Fatal(err)
	}
	o := done(r.ID, "mc")
	if err := s.closes(t, o); !errors.Is(err, ErrNotReplayed) {
		t.Errorf("closed with no fix named: %v", err)
	}
	o.Problem, o.Fix = true, "pull:acme/widgets#7"
	if err := s.closes(t, o); !errors.Is(err, ErrNotReplayed) {
		t.Errorf("closed on a pull request: %v", err)
	}
	call.Outcome, call.Tier, call.ToolUse = "allow", "parser", "u-2"
	o.Fix = entryRef(s.entry(t, call))
	if err := s.closes(t, o); err != nil {
		t.Error(err)
	}
	other := s.types(t, "mc", "Another thing.")
	if err := s.MarkOwn(t.Context(), routing("hub"), other.ID, "mc"); err != nil {
		t.Fatal(err)
	}
	o = done(other.ID, "mc")
	o.Problem, o.Fix = true, "decision:3"
	if err := s.closes(t, o); err == nil {
		t.Error("a request opened over no refusal closed on a log entry")
	}
}

// A store filled from another host's exports holds that host's refusals, and
// none of its own allowing entries settle them.
func TestARestoredRefusalIsAnotherHosts(t *testing.T) {
	s := desk(t)
	call := DecisionEntry{Session: "w", Outcome: "deny", Tier: "floor", Call: "sha256:call", ToolUse: "u-1"}
	s.follows(t, WorkProduct{ID: "f-1", Over: s.entry(t, call)})
	call.Outcome, call.Tier, call.ToolUse = "allow", "parser", "u-2"
	s.entry(t, call)
	// A copied store would be the same host's.
	next := openFresh(t, options(t))
	if err := next.Restore(t.Context(), s.opts.Dir); err != nil {
		t.Fatal(err)
	}
	for _, id := range []int64{2, next.entry(t, call)} {
		if err := next.CloseProduct(t.Context(), FollowUp, "f-1", entryRef(id)); !errors.Is(err, ErrNotReplayed) {
			t.Errorf("closed on entry %d: %v", id, err)
		}
	}
}

// REQ-E1.18, REQ-E1.19: a follow-up is one item for each trigger and a request
// one for each opening, however long it stays open after the item was read.
func TestWhatIsOpenIsNotRaisedAgain(t *testing.T) {
	s, ctx := desk(t), t.Context()
	s.follows(t, WorkProduct{ID: "f-1", Day: s.clock.Now().Add(time.Hour)})
	r := s.types(t, "mc", "Show the total.")
	fake(s).Advance(time.Hour)
	s.falls(t)
	s.raises(t)
	s.delivers(t)
	if err := errors.Join(s.MarkRead(ctx, "follow-up:f-1:1", "mc"), s.MarkRead(ctx, "request:"+r.ID, "mc")); err != nil {
		t.Fatal(err)
	}
	const month = 30 * 24 * time.Hour
	fake(s).Advance(month + time.Hour)
	prune := func() {
		t.Helper()
		if _, err := s.Prune(ctx, "inbox_items", Limit{MaxAge: month}); err != nil {
			t.Fatal(err)
		}
	}
	prune()
	s.falls(t)
	s.raises(t)
	for _, id := range []string{"follow-up:f-1:1", "request:" + r.ID} {
		if it, err := s.Item(ctx, id); err != nil || it.State != "read" {
			t.Errorf("%s is %q, %v", id, it.State, err)
		}
	}
	if err := s.CloseProduct(ctx, FollowUp, "f-1", "pull:acme/widgets#7"); err != nil {
		t.Fatal(err)
	}
	prune()
	if n := s.one(t, followItems); n != "0" {
		t.Errorf("%s items kept once it closed", n)
	}
}
