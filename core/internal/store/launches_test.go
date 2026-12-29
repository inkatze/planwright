package store

import (
	"bytes"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"
)

func launched(digest, outcome, reason string) DecisionEntry {
	return DecisionEntry{Session: "mc-alpha-worker-1", Outcome: outcome, Tier: "launch", Class: LaunchPurpose, Reason: reason, Digest: digest}
}

func latest(t *testing.T, s *Store, digest string) string {
	t.Helper()
	d, err := s.LatestLaunch(t.Context(), LaunchPurpose, digest)
	switch {
	case err != nil:
		return "unreadable"
	case d == nil:
		return "none"
	}
	return d.Outcome + " " + d.Reason
}

func TestTheLatestLaunchRecordIsTheOneRead(t *testing.T) {
	s := open(t, options(t))
	if err := s.LogLaunch(t.Context(), launched("sha256:a", "goal", "one"), launched("sha256:b", "goal", "two")); err != nil {
		t.Fatal(err)
	}
	if err := s.LogLaunch(t.Context(), launched("sha256:a", "reason", "three")); err != nil {
		t.Fatal(err)
	}
	for digest, want := range map[string]string{"sha256:a": "reason three", "sha256:b": "goal two", "sha256:c": "none"} {
		if got := latest(t, s, digest); got != want {
			t.Errorf("%s: %q, want %q", digest, got, want)
		}
	}
	if d, err := s.LatestLaunch(t.Context(), LaunchDispatch, "sha256:a"); err != nil || d != nil {
		t.Errorf("another class: %+v, %v", d, err)
	}
	for _, d := range []DecisionEntry{{Class: "ask", Outcome: "x", Digest: "sha256:d"}, launched("", "goal", ""), launched("sha256:d", "", "")} {
		if s.LogLaunch(t.Context(), launched("sha256:d", "goal", "x"), d) == nil {
			t.Errorf("%+v was logged", d)
		}
	}
	if got := latest(t, s, "sha256:d"); got != "none" {
		t.Errorf("a refused call wrote %q", got)
	}
}

func TestARecordAlreadyStandingIsNotWrittenAgain(t *testing.T) {
	o := options(t)
	s := open(t, o)
	var wait sync.WaitGroup
	for range 2 {
		wait.Go(func() {
			if err := s.LogLaunch(t.Context(), launched("sha256:a", "goal", "same")); err != nil {
				t.Error(err)
			}
		})
	}
	wait.Wait()
	for _, digest := range []string{"sha256:b", "sha256:c"} {
		wait.Go(func() {
			if err := s.LogLaunch(t.Context(), launched(digest, "goal", "x")); err != nil {
				t.Error(err)
			}
		})
	}
	wait.Wait()
	b, err := os.ReadFile(filepath.Join(o.Dir, logName))
	if err != nil || bytes.Count(b, []byte("\n")) != 3 || len(s.indexed(t)) != 3 {
		t.Errorf("the log holds %q, %v", b, err)
	}
}

// core-rewrite REQ-G1.17: a store rebuilt from its exports still holds them.
func TestLaunchRecordsOutliveRetentionAndARebuild(t *testing.T) {
	o := options(t)
	s := open(t, o)
	token := "ghp_" + strings.Repeat("a1B2", 9)
	if err := s.LogLaunch(t.Context(), launched("sha256:a", "reason", "with "+token)); err != nil {
		t.Fatal(err)
	}
	if err := s.LogDecision(t.Context(), DecisionEntry{Outcome: "ask", Tier: "ask", Digest: "sha256:old"}); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(31 * 24 * time.Hour)
	for _, l := range []Limit{{MaxAge: 30 * 24 * time.Hour}, {MaxRows: 1}} {
		if _, err := s.Prune(t.Context(), "decisions", l); err != nil {
			t.Fatal(err)
		}
	}
	if n := s.one(t, "SELECT count(*) FROM decisions WHERE digest='sha256:old'"); n != "0" {
		t.Error("an old decision stands")
	}
	got := latest(t, s, "sha256:a")
	if !strings.HasPrefix(got, "reason with ") || strings.Contains(got, token) {
		t.Errorf("read back %q", got)
	}
	rebuilt := open(t, options(t))
	if err := rebuilt.Restore(t.Context(), o.Dir); err != nil {
		t.Fatal(err)
	}
	if again := latest(t, rebuilt, "sha256:a"); again != got {
		t.Errorf("rebuilt: %q, want %q", again, got)
	}
}

func TestADamagedLogLineSpoilsItsOwnRecordAlone(t *testing.T) {
	o := options(t)
	s := open(t, o)
	for _, digest := range []string{"sha256:a", "sha256:b"} {
		if err := s.LogLaunch(t.Context(), launched(digest, "goal", "x")); err != nil {
			t.Fatal(err)
		}
	}
	path := filepath.Join(o.Dir, logName)
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	first := bytes.IndexByte(b, '\n')
	for _, damage := range []string{strings.Repeat("#", first), `{"outcome":"goal"}` + strings.Repeat(" ", first-18)} {
		if err := os.WriteFile(path, append(append([]byte(damage), b[first:]...), `{"at":`...), 0o600); err != nil {
			t.Fatal(err)
		}
		if a, b := latest(t, s, "sha256:a"), latest(t, s, "sha256:b"); a != "unreadable" || b != "goal x" {
			t.Errorf("read %q and %q", a, b)
		}
		at := fake(s).Now().UTC().Format(time.RFC3339)
		whole := launched("sha256:b", "goal", "x")
		whole.At = at
		want := []DecisionEntry{{At: at, Session: whole.Session, Class: LaunchPurpose, Digest: "sha256:a"}, whole}
		if got, err := s.LaunchRecords(t.Context(), LaunchPurpose, time.Time{}); err != nil || !reflect.DeepEqual(got, want) {
			t.Errorf("read %+v, %v", got, err)
		}
	}
	if err := s.LogLaunch(t.Context(), launched("sha256:a", "goal", "x")); err != nil {
		t.Fatal(err)
	}
	if got := latest(t, s, "sha256:a"); got != "goal x" {
		t.Errorf("written again: %q", got)
	}
}

func TestALaunchRecordWhoseLogIsGoneIsAnError(t *testing.T) {
	o := options(t)
	s := open(t, o)
	if err := s.LogLaunch(t.Context(), launched("sha256:a", "goal", "x")); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(o.Dir, logName)
	for what, lose := range map[string]func() error{
		"cut short": func() error { return os.Truncate(path, 0) },
		"not there": func() error { return os.Rename(path, path+".was") },
	} {
		if err := lose(); err != nil {
			t.Fatal(err)
		}
		if got := latest(t, s, "sha256:a"); got != "unreadable" {
			t.Errorf("%s: read %q", what, got)
		}
		if got := latest(t, s, "sha256:b"); got != "none" {
			t.Errorf("%s: of no record it read %q", what, got)
		}
		if err := os.WriteFile(path, nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
}
