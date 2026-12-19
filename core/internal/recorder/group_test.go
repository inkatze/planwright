package recorder

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"testing"
)

// endTries bounds the wait for a killed process to be gone: a kill and its
// reaping are far inside it.
const endTries = 1 << 20

// A grouped body ended by its call's context takes everything it started
// with it, so a call stalled on a file the session planted leaves nothing
// running.
func TestAGroupedBodyEndsWhole(t *testing.T) {
	dir := t.TempDir()
	pidFile := filepath.Join(dir, "pid")
	var out, errw bytes.Buffer
	c := &call{Recorder: &Recorder{Group: true, Dir: dir, In: strings.NewReader(""), Err: &errw}}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	// The call ends once the body has started its background process.
	go func() {
		for {
			if b, err := os.ReadFile(pidFile); err == nil && strings.HasSuffix(string(b), "\n") {
				cancel()
				return
			}
			if ctx.Err() != nil {
				return
			}
			runtime.Gosched()
		}
	}()
	c.child(ctx, "/bin/sh", []string{"-c", `sleep 30 >/dev/null 2>&1 & echo $! >"$1"; wait`, "sh", pidFile}, &out)
	b, err := os.ReadFile(pidFile)
	if err != nil {
		t.Fatal(err)
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(b)))
	if err != nil {
		t.Fatal(err)
	}
	for range endTries {
		if syscall.Kill(pid, 0) != nil {
			return
		}
		runtime.Gosched()
	}
	_ = syscall.Kill(pid, syscall.SIGKILL)
	t.Errorf("the body's background process %d outlived the call", pid)
}
