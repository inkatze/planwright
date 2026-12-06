package store

import (
	"fmt"
	"os"
	"testing"
)

// hostEnv is the environment the test binary started with, for a child go
// command that needs the caller's build and module caches.
var hostEnv []string

// TestMain keeps the caller's homes out of the tests: every store here opens
// as a non-release build, which refuses any directory under a home these
// variables name, so an inherited one covering the temporary directory would
// refuse them all.
func TestMain(m *testing.M) {
	hostEnv = os.Environ()
	home, err := os.MkdirTemp("", "store-home-")
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	os.Setenv("HOME", home)
	for _, v := range []string{"CLAUDE_CONFIG_DIR", "CLAUDE_DIR", "CLAUDE_PLUGIN_DATA", "PLANWRIGHT_CORE_HOME"} {
		os.Unsetenv(v)
	}
	code := m.Run()
	os.RemoveAll(home)
	os.Exit(code)
}
