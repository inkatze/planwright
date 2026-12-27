package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	corehook "github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/store"
)

// questionsOf is the question check over the hook's switches on s.
func questionsOf(b budget, root string, s *store.Store) (*corehook.Questions, error) {
	m, err := hookSwitches(root, s, nil)
	if err != nil {
		return nil, err
	}
	return questions(b, root, m), nil
}

// Task 7.1: the hook holds the profile's switch, as the slice Task 7
// declared, so a shadow window can open for it.
func TestTheProfileIsRegistered(t *testing.T) {
	t.Parallel()
	for _, s := range registered {
		if s.Name == sandbox.Slice.Name {
			if s.GoLive != sandbox.Slice.GoLive || s.Kind != sandbox.Slice.Kind || s.Program != sandbox.Slice.Program ||
				s.WindowKey != sandbox.Slice.WindowKey || s.Code != sandbox.Code {
				t.Errorf("registered %+v, want %+v", s, sandbox.Slice)
			}
			return
		}
	}
	t.Errorf("no slice %s is registered", sandbox.Slice.Name)
}

// A shell call is logged twice: the engine's decision and the profile's
// would-be one, and the harness hears nothing.
func TestTheHookLogsTheProfilesShadow(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	freshStore(t, dir, fixed, 1)
	rc, out, errw := hook(t, mergeCall, "pretooluse", "--store", dir, "--root", settingsRoot(t))
	if rc != exitOK || out != "" || errw != "" {
		t.Fatalf("exit %d, stdout %q, stderr %q; want a silent success", rc, out, errw)
	}
	var events []string
	for _, l := range allLogLines(t, dir) {
		var e store.DecisionEntry
		if err := json.Unmarshal([]byte(l), &e); err != nil {
			t.Fatal(err)
		}
		events = append(events, e.Event+"/"+e.Tier)
	}
	if strings.Join(events, " ") != "pretooluse/floor sandbox/"+corehook.TierSandbox {
		t.Errorf("logged %v, want the engine's entry then the profile's", events)
	}
}

// The executable reads a session's layout from the working directory's
// repository, with the home and the core's data home beside the store.
func TestTheHookLayout(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "core", "store")
	s := profileLayout(dir, func() (string, error) { return "/home/w", nil })(sandbox.Worker, t.TempDir())
	if s.Home != "/home/w" || s.CoreHome != filepath.Dir(dir) || s.Worktree != "" {
		t.Errorf("layout %+v", s)
	}
	// Reached through links, the homes are laid out resolved, as the work
	// tree Discover finds is.
	target, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(target, "data", "core"), 0o700); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(t.TempDir(), "link")
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}
	s = profileLayout(filepath.Join(link, "data", "core", "store"), func() (string, error) { return link, nil })(sandbox.Worker, t.TempDir())
	if s.Home != target || s.CoreHome != filepath.Join(target, "data", "core") {
		t.Errorf("through links, layout %+v", s)
	}
}

// REQ-H1.14: an unread call reaches the store with its text, so its reader can
// judge it, and with its credentials masked; one holding a token's own shape is
// a floor act and keeps no text. No file the hook wrote holds either secret.
func TestTheHookKeepsAnUnreadCallWithItsCredentialsMasked(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	token, password := "ghp_"+strings.Repeat("a", 36), "hunter2-and-more"
	worker(t, dir)
	root := settingsRoot(t)
	for _, command := range []string{
		`\"$TOOL\" pr merge 12 --token ` + token,
		`API_SECRET=` + password + ` \"$TOOL\" pr merge 12`,
	} {
		rc, out, errw := hook(t, payload("Bash", `{"command":"`+command+`"}`), "pretooluse", "--store", dir, "--root", root)
		if rc != exitOK || out != "" || errw != "" {
			t.Fatalf("exit %d, stdout %q, stderr %q; want a silent success", rc, out, errw)
		}
	}
	var n int
	var text string
	err := switchDB(t, dir).QueryRowContext(t.Context(), "SELECT count(*), max(text) FROM shadow_calls").Scan(&n, &text)
	if err != nil || n != 1 || !strings.HasSuffix(text, ` "$TOOL" pr merge 12`) {
		t.Errorf("kept %d calls, %q, %v; want the unread one with its text", n, text, err)
	}
	files := 0
	err = filepath.WalkDir(filepath.Dir(dir), func(p string, d os.DirEntry, err error) error {
		if err != nil || !d.Type().IsRegular() {
			return err
		}
		files++
		b, err := os.ReadFile(p)
		if strings.Contains(string(b), token) || strings.Contains(string(b), password) {
			t.Errorf("%s holds a secret", p)
		}
		return err
	})
	if err != nil || files == 0 {
		t.Errorf("read %d files, %v", files, err)
	}
}
