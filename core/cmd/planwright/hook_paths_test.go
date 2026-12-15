package main

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
)

// resolved is dir with its links resolved, as a temporary directory's own path
// may run through one.
func resolved(t *testing.T, dir string) string {
	t.Helper()
	r, err := filepath.EvalSymlinks(dir)
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func installAt(t *testing.T, exe string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(exe), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(exe, nil, 0o700); err != nil {
		t.Fatal(err)
	}
	old := executablePath
	executablePath = func() (string, error) { return exe, nil }
	t.Cleanup(func() { executablePath = old })
}

// With no --store the hook logs to the store beside the executable the
// launcher installed, and an executable anywhere else has none.
func TestTheStoreSitsBesideTheInstalledExecutable(t *testing.T) {
	home := resolved(t, t.TempDir())
	installAt(t, filepath.Join(home, "1.2.3", runtime.GOOS+"-"+runtime.GOARCH, "planwright"))
	if rc, _, errw := hook(t, mergeCall, "pretooluse", "--root", settingsRoot(t)); rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	if n := len(logLines(t, filepath.Join(home, "store"))); n != 1 {
		t.Errorf("the installed executable's store holds %d decisions, want 1", n)
	}

	installAt(t, filepath.Join(home, "bin", "planwright"))
	rc, _, errw := hook(t, mergeCall, "pretooluse", "--root", settingsRoot(t))
	if rc != exitFailed || !strings.Contains(errw, "--store") {
		t.Errorf("an executable outside an install: exit %d, %q; want a failure naming --store", rc, errw)
	}

	executablePath = func() (string, error) { return "", errors.New("no executable path") }
	if rc, _, errw := hook(t, mergeCall, "pretooluse", "--root", settingsRoot(t)); rc != exitFailed || errw == "" {
		t.Errorf("an executable with no path: exit %d, %q", rc, errw)
	}
}

// The engine judges a write by where it lands, so a path is resolved through
// its links as far as it exists, and one that cannot be followed is left
// unresolved for the engine to ask about.
func TestAWritePathIsFollowedToWhereItLands(t *testing.T) {
	dir := resolved(t, t.TempDir())
	target := filepath.Join(dir, "target")
	if err := os.Mkdir(target, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(target, "notes.md"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, filepath.Join(dir, "link")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(dir, "nowhere"), filepath.Join(dir, "dangling")); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", dir)
	for name, c := range map[string]struct {
		path, want string
		ok         bool
	}{
		"a file through a linked directory": {filepath.Join(dir, "link", "notes.md"), filepath.Join(target, "notes.md"), true},
		"a file not there yet":              {filepath.Join(dir, "link", "new", "draft.md"), filepath.Join(target, "new", "draft.md"), true},
		"a path under the home":             {"~/link/notes.md", filepath.Join(target, "notes.md"), true},
		"the home itself":                   {"~", dir, true},
		"a link to nothing":                 {filepath.Join(dir, "dangling"), "", false},
		"a path under a link to nothing":    {filepath.Join(dir, "dangling", "x"), "", false},
		"a path under a file":               {filepath.Join(target, "notes.md", "x"), "", false},
		"a relative path":                   {"notes.md", "", false},
		"another user's home":               {"~other/notes.md", "", false},
	} {
		got, ok := landing(c.path)
		if ok != c.ok || got != c.want {
			t.Errorf("%s: %s lands at %q (%v), want %q (%v)", name, c.path, got, ok, c.want, c.ok)
		}
	}
	t.Setenv("HOME", "")
	if got, ok := landing("~/notes.md"); ok {
		t.Errorf("a home path with no home known lands at %q", got)
	}
}

// A write through a link to a file that sets what the session may do is
// logged as the floor judges where it lands, and a plain file's links are
// resolved, so the engine does not ask about them.
func TestTheHookJudgesAWriteWhereItLands(t *testing.T) {
	dir := resolved(t, t.TempDir())
	if err := os.Mkdir(filepath.Join(dir, ".claude"), 0o700); err != nil {
		t.Fatal(err)
	}
	guarded := filepath.Join(dir, ".claude", "settings.json")
	if err := os.WriteFile(guarded, []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(guarded, filepath.Join(dir, "notes.md")); err != nil {
		t.Fatal(err)
	}
	store := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	write := func(file string) string {
		return `{"session_id":"0ad12689-b3de-45f7-9020-92a59831d172","tool_name":"Write","cwd":"` + dir +
			`","tool_input":{"file_path":"` + filepath.Join(dir, file) + `","content":"x"}}`
	}
	for _, file := range []string{"notes.md", "plain.md"} {
		if rc, _, errw := hook(t, write(file), "pretooluse", "--store", store, "--root", root); rc != exitOK {
			t.Fatalf("%s: exit %d: %s", file, rc, errw)
		}
	}
	lines := logLines(t, store)
	if len(lines) != 2 {
		t.Fatalf("the log holds %d decisions, want 2", len(lines))
	}
	if !strings.Contains(lines[0], `"outcome":"deny"`) || !strings.Contains(lines[0], `"tier":"floor"`) {
		t.Errorf("a write through a link to the session's settings logged %s, want a floor refusal", lines[0])
	}
	if strings.Contains(lines[1], `"tier":"floor"`) {
		t.Errorf("a write to a plain file was held by the floor, so its links were not resolved: %s", lines[1])
	}
}

// The resolver reads a repository's layers, so a hook's settings are scoped to
// the repository it runs in. Outside one there is no such layer, and every
// directory shares one scope: a session moving between plain directories
// does not pay the resolver in each.
func TestSettingsAreScopedToTheRepository(t *testing.T) {
	t.Setenv("GIT_DIR", "")
	if got := scope(); got != repo(t) {
		t.Errorf("inside this repository the scope is %s, want its top %s", got, repo(t))
	}
	dir := resolved(t, t.TempDir())
	t.Chdir(dir)
	if got := scope(); got != "" {
		t.Errorf("outside a repository the scope is %q, want none", got)
	}
	t.Setenv("GIT_DIR", "/elsewhere/.git")
	if got := scope(); !strings.Contains(got, dir) || !strings.Contains(got, "/elsewhere/.git") {
		t.Errorf("with a GIT_DIR the scope is %q, want the directory and the GIT_DIR", got)
	}
}

// The bound on the settings lookup is kept on the core's clock.
func TestTheSettingsBoundRunsOnTheClock(t *testing.T) {
	clk := clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC))
	bounded, stop := within(t.Context(), clk, time.Second)
	defer stop()
	clk.Advance(time.Second / 2)
	// The bound's watcher runs apart; yielding gives one that wrongly ended
	// early the turns it needs to show it.
	for range 1000 {
		runtime.Gosched()
	}
	if bounded.Err() != nil {
		t.Fatal("the bound ended before its limit")
	}
	clk.Advance(2 * time.Second)
	<-bounded.Done()
	if !errors.Is(bounded.Err(), context.Canceled) {
		t.Errorf("past its limit the bound ended with %v", bounded.Err())
	}
	early, stop := within(t.Context(), clk, time.Hour)
	stop()
	<-early.Done()
}
