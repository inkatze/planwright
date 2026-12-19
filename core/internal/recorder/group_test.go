package recorder

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// A grouped body ended by its call's context takes everything it started
// with it, so a call stalled on a file the session planted leaves nothing
// running.
func TestAGroupedBodyEndsWhole(t *testing.T) {
	dir := t.TempDir()
	pidFile := filepath.Join(dir, "pid")
	var out, errw bytes.Buffer
	c := &call{Recorder: &Recorder{Group: true, Dir: dir, In: strings.NewReader(""), Err: &errw}}
	ctx, cancel := context.WithTimeout(t.Context(), 300*time.Millisecond)
	defer cancel()
	c.child(ctx, "/bin/sh", []string{"-c", `sleep 30 >/dev/null 2>&1 & echo $! >"$1"; wait`, "sh", pidFile}, &out)
	b, err := os.ReadFile(pidFile)
	if err != nil {
		t.Fatal(err)
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(b)))
	if err != nil {
		t.Fatal(err)
	}
	for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
		if syscall.Kill(pid, 0) != nil {
			return
		}
	}
	_ = syscall.Kill(pid, syscall.SIGKILL)
	t.Errorf("the body's background process %d outlived the call", pid)
}
