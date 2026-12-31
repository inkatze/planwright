package main

import (
	"bytes"
	"path/filepath"
	"strings"
	"testing"
)

// REQ-E1.13: the doctor prints a raised failure until its verb next succeeds
// for the session kind it was refused for.
func TestTheDoctorPrintsARefusedVerbUntilItSucceeds(t *testing.T) {
	t.Parallel()
	root := settingsRoot(t)
	dir := filepath.Join(t.TempDir(), "core")
	freshStore(t, dir, fixed, 1)
	s, err := openStore(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if _, err := s.VerbRefused(t.Context(), "dotfiles", "mission-control", "push"); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	doctor := func() string {
		t.Helper()
		var out, errw bytes.Buffer
		if rc := run(t.Context(), []string{"doctor", "failures", "--store", dir, "--root", root}, fixed, &out, &errw); rc != exitOK {
			t.Fatalf("doctor failures exited %d: %s", rc, errw.String())
		}
		return out.String()
	}
	if got, want := doctor(), "failure\tdotfiles\tmission-control\tpush\t2026-12-01T00:00:00Z\t2\n"; got != want {
		t.Errorf("the doctor printed %q, want %q", got, want)
	}
	s, err = openStore(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.VerbSucceeded(t.Context(), "dotfiles", "mission-control", "push"); err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	if got := doctor(); got != "failures\tnone\n" {
		t.Errorf("with the verb succeeded the doctor printed %q", got)
	}
	var out, errw bytes.Buffer
	if rc := run(t.Context(), []string{"doctor", "failures", "--store", filepath.Join(t.TempDir(), "none"), "--root", root}, fixed, &out, &errw); rc != exitFailed || !strings.Contains(errw.String(), "failures") {
		t.Errorf("a store that is not there: %d, %q", rc, errw.String())
	}
}
