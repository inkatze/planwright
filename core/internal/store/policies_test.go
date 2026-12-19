package store

import "testing"

// REQ-E1.1: the store keeps the last policy that loaded, so a bad edit
// leaves it in force across restarts.
func TestTheStoreKeepsTheLastPolicyThatLoaded(t *testing.T) {
	o := options(t)
	s := open(t, o)
	ctx := t.Context()
	if d, b, err := s.LastPolicy(ctx); err != nil || d != "" || b != "" {
		t.Fatalf("a new store holds %q, %q, %v", d, b, err)
	}
	for _, p := range [][2]string{{"sha256:a", `{"version":1}`}, {"sha256:b", `{"version":1,"classes":[]}`}} {
		if err := s.KeepPolicy(ctx, p[0], p[1]); err != nil {
			t.Fatal(err)
		}
	}
	s.Close()
	s = open(t, o)
	if d, b, err := s.LastPolicy(ctx); err != nil || d != "sha256:b" || b != `{"version":1,"classes":[]}` {
		t.Errorf("after a restart the store holds %q, %q, %v", d, b, err)
	}
}
