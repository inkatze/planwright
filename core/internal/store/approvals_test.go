package store

import (
	"context"
	"errors"
	"reflect"
	"testing"
	"time"
)

const commitA = "c0ffee0000000000000000000000000000000000"

func (s *Store) approval(t *testing.T, id, act, target, commit string) {
	t.Helper()
	if _, err := s.db.ExecContext(t.Context(), `INSERT INTO approvals (id,act,target,commit_sha,words,source,at)
		VALUES (?,?,?,?,'yes','selector',0)`, id, act, target, commit); err != nil {
		t.Fatal(err)
	}
}

// A session row keeps the repository it works in and the release it
// publishes, and is read by the id the harness gives the session.
func TestSessionRowKeepsItsRepositoryAndRelease(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	want := Session{ID: "s", Type: "headless-worker", Repo: "acme/widgets", Release: "1.4.0", Branch: "b",
		Protected: []string{}, Policy: map[string]string{}}
	if err := s.PutSession(ctx, want); err != nil {
		t.Fatal(err)
	}
	for name, read := range map[string]func() (*Session, error){
		"by its id":         func() (*Session, error) { return s.Session(ctx, "s") },
		"by the hook input": func() (*Session, error) { return s.SessionFor(ctx, []byte(`{"session_id":"s"}`)) },
	} {
		got, err := read()
		if err != nil || got == nil || !reflect.DeepEqual(*got, want) {
			t.Errorf("%s: wrote %+v, read %+v, %v", name, want, got, err)
		}
	}
	if got, err := s.Session(ctx, "another"); got != nil || err != nil {
		t.Errorf("a session with no row: %+v, %v", got, err)
	}
	if got, err := s.Session(ctx, ""); got != nil || err != nil {
		t.Errorf("no session id: %+v, %v", got, err)
	}
	if _, err := s.db.ExecContext(ctx, "UPDATE sessions SET state='ended' WHERE id='s'"); err != nil {
		t.Fatal(err)
	}
	if got, err := s.Session(ctx, "s"); got != nil || err != nil {
		t.Errorf("an ended session: %+v, %v", got, err)
	}
	for _, bad := range []Session{
		{ID: "x", Type: "headless-worker", Repo: "acme"},
		{ID: "x", Type: "headless-worker", Repo: "acme/widgets\n"},
		{ID: "x", Type: "headless-worker", Repo: "acme/widgets.git"},
		{ID: "x", Type: "headless-worker", Release: "v1.4.0"},
		{ID: "x", Type: "headless-worker", Release: "1.4"},
	} {
		if err := s.PutSession(ctx, bad); err == nil {
			t.Errorf("%+v was written", bad)
		}
	}
}

// The reader the verbs match against: a record answers for its own act,
// target and commit, once, and until it expires.
func TestTheApprovalReaderHoldsARecordToItsAct(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	s.approval(t, "a-1", "kickoff-publish", "planwright/demo/spec", commitA)
	use := ApprovalUse{ID: "a-1", Act: "kickoff-publish", Target: "planwright/demo/spec", Commit: commitA}

	for name, other := range map[string]ApprovalUse{
		"no such record": {ID: "a-2", Act: use.Act, Target: use.Target, Commit: use.Commit},
		"another act":    {ID: "a-1", Act: "message", Target: use.Target, Commit: use.Commit},
		"another branch": {ID: "a-1", Act: use.Act, Target: "planwright/demo/amendment-1", Commit: use.Commit},
		"another commit": {ID: "a-1", Act: use.Act, Target: use.Target, Commit: "deadbeef00000000000000000000000000000000"},
		"another text":   {ID: "a-1", Act: use.Act, Target: use.Target, Commit: use.Commit, Text: "sha256:1"},
		"no id":          {Act: use.Act, Target: use.Target, Commit: use.Commit},
	} {
		for how, read := range map[string]func(context.Context, ApprovalUse) error{"matched": s.MatchApproval, "used": s.UseApproval} {
			if err := read(ctx, other); !errors.Is(err, ErrNoApproval) {
				t.Errorf("%s, %s: %v", name, how, err)
			}
		}
	}

	// Matching reads the record and leaves it; using it spends it.
	for range 2 {
		if err := s.MatchApproval(ctx, use); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.UseApproval(ctx, use); err != nil {
		t.Fatal(err)
	}
	if got := s.one(t, "SELECT used IS NOT NULL FROM approvals WHERE id='a-1'"); got != "1" {
		t.Error("the record was not marked used")
	}
	for how, read := range map[string]func(context.Context, ApprovalUse) error{"matched": s.MatchApproval, "used": s.UseApproval} {
		if err := read(ctx, use); !errors.Is(err, ErrNoApproval) {
			t.Errorf("a used record, %s again: %v", how, err)
		}
	}
}

// A record for an exact text answers only for that text; a standing record
// answers until it expires and is not spent.
func TestAnApprovalRecordIsHeldToItsTextAndItsExpiry(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	s.approval(t, "t-1", "pr-review", "acme/widgets#12", "")
	if _, err := s.db.ExecContext(ctx, "UPDATE approvals SET text_sha='sha256:aa' WHERE id='t-1'"); err != nil {
		t.Fatal(err)
	}
	use := ApprovalUse{ID: "t-1", Act: "pr-review", Target: "acme/widgets#12", Text: "sha256:aa"}
	for name, other := range map[string]ApprovalUse{
		"another text": {ID: "t-1", Act: use.Act, Target: use.Target, Text: "sha256:bb"},
		"no text":      {ID: "t-1", Act: use.Act, Target: use.Target},
	} {
		if err := s.UseApproval(ctx, other); !errors.Is(err, ErrNoApproval) {
			t.Errorf("%s: %v", name, err)
		}
	}
	if err := s.UseApproval(ctx, use); err != nil {
		t.Error(err)
	}

	s.approval(t, "st-1", "message", "acme/widgets#12:octocat", "")
	if _, err := s.db.ExecContext(ctx, "UPDATE approvals SET scope='run', expires=? WHERE id='st-1'", epoch.Add(time.Hour).Unix()); err != nil {
		t.Fatal(err)
	}
	standing := ApprovalUse{ID: "st-1", Act: "message", Target: "acme/widgets#12:octocat"}
	for range 2 {
		if err := s.UseApproval(ctx, standing); err != nil {
			t.Fatal(err)
		}
	}
	if got := s.one(t, "SELECT used IS NULL FROM approvals WHERE id='st-1'"); got != "1" {
		t.Error("a standing record was spent")
	}
	fake(s).Set(epoch.Add(time.Hour))
	for how, read := range map[string]func(context.Context, ApprovalUse) error{"matched": s.MatchApproval, "used": s.UseApproval} {
		if err := read(ctx, standing); !errors.Is(err, ErrNoApproval) {
			t.Errorf("an expired record, %s: %v", how, err)
		}
	}
}
