package main

import (
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/recorder"
)

// A release executable keeps its store beside its installed versions; one
// anywhere else, and any build that is not a release, has none of its own.
func TestWhereTheStoreIs(t *testing.T) {
	platform := runtime.GOOS + "-" + runtime.GOARCH
	home := filepath.Join(t.TempDir(), "core")
	if got, err := releaseStore(filepath.Join(home, version, platform, "planwright")); err != nil || got != filepath.Join(home, "store") {
		t.Errorf("an installed executable's store: %q, %v", got, err)
	}
	for _, exe := range []string{
		filepath.Join(home, "0.0.1", platform, "planwright"),
		filepath.Join(home, version, "plan9-mips", "planwright"),
		filepath.Join(home, "planwright"),
	} {
		if _, err := releaseStore(exe); !errors.Is(err, recorder.ErrNoStore) {
			t.Errorf("%s has a store: %v", exe, err)
		}
	}
	t.Setenv(storeOverride, "")
	if _, err := storeDir(); !errors.Is(err, recorder.ErrNoStore) {
		t.Errorf("a build that is no release has a store of its own: %v", err)
	}
	if _, err := openRecorderStore(t.Context(), clock.NewFake(time.Unix(1, 0))); !errors.Is(err, recorder.ErrNoStore) {
		t.Errorf("a store opened with nowhere to keep it: %v", err)
	}
	t.Setenv(storeOverride, "/somewhere")
	if got, err := storeDir(); err != nil || got != "/somewhere" {
		t.Errorf("a test's store: %q, %v", got, err)
	}
	if err := mustAllowHolds(""); !errors.Is(err, errNoRoot) {
		t.Errorf("the must-allow check with no root: %v", err)
	}
}

// The two recorder verbs reach the retained bodies under the root the
// launcher names, with the caller's streams.
func TestTheRecorderVerbs(t *testing.T) {
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	wt := filepath.Join(base, "wt")
	git := exec.CommandContext(t.Context(), "git", "init", "-q", wt)
	if out, err := git.CombinedOutput(); err != nil {
		t.Fatalf("git init: %v: %s", err, out)
	}
	t.Setenv("PLANWRIGHT_ROOT", repo(t))
	t.Setenv(storeOverride, filepath.Join(base, "core"))
	t.Chdir(wt)
	replace := replaceProcess
	replaceProcess = nil
	t.Cleanup(func() { replaceProcess = replace })

	clk := clock.NewFake(time.Date(2026, 1, 5, 12, 0, 7, 0, time.UTC))
	var out, errw bytes.Buffer
	if rc := run(context.Background(), []string{"step-record", "new-run"}, clk, &out, &errw); rc != exitOK || out.String() != "000001\n" {
		t.Errorf("step-record new-run: exit %d, %q, %q", rc, out.String(), errw.String())
	}
	out.Reset()
	if rc := run(context.Background(), []string{"step-run", "no-such-verb"}, clk, &out, &errw); rc != exitUsage || !strings.Contains(errw.String(), "step-run.sh") {
		t.Errorf("step-run with no verb of its own: exit %d, %q", rc, errw.String())
	}
	if _, err := os.Stat(filepath.Join(base, "core")); err != nil {
		t.Errorf("the store was not opened where the test keeps it: %v", err)
	}
	t.Setenv("PLANWRIGHT_ROOT", "")
	errw.Reset()
	if rc := run(context.Background(), []string{"step-record", "list"}, clk, &out, &errw); rc != exitFailed || !strings.Contains(errw.String(), "PLANWRIGHT_ROOT") {
		t.Errorf("a recorder with no root: exit %d, %q", rc, errw.String())
	}
}
