package knobs

import (
	"context"
	"os"
	"path/filepath"
	"syscall"
	"testing"
)

const goalsKey = "launch_goals_file"

// core-rewrite REQ-G1.16: a setting no repository's own settings can give.
func TestAPersonalPathIsReadFromTheOperatorsLayerAlone(t *testing.T) {
	repo := shippedOnly(t)
	checkout := t.TempDir()
	if err := os.MkdirAll(filepath.Join(checkout, ".claude"), 0o700); err != nil {
		t.Fatal(err)
	}
	theirs := []byte(goalsKey + ": /theirs\n")
	named := filepath.Join(checkout, "named.yml")
	for _, p := range []string{filepath.Join(checkout, ".claude", "planwright.yml"), filepath.Join(checkout, ".claude", "planwright.local.yml"),
		named, filepath.Join(checkout, "planwright.yml")} {
		if err := os.WriteFile(p, theirs, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	t.Chdir(checkout)
	t.Setenv("PLANWRIGHT_REPO_ROOT", checkout)
	t.Setenv("PLANWRIGHT_LOCAL_CONFIG", named)
	t.Setenv("PLANWRIGHT_ADOPTER_OVERLAY", checkout)
	t.Setenv("HOME", "/home/u")

	claude := t.TempDir()
	installedAt(t, filepath.Join(claude, "plugins", "cache", "acme", "planwright", "9.9.9", "libexec", "planwright"))
	if got, err := PersonalPath(t.Context(), repo, goalsKey); err != nil || got != "" {
		t.Errorf("no layer of the operator's: %q, %v", got, err)
	}
	overlay := filepath.Join(claude, "plugins", "data", "planwright-acme", "overlay")
	if err := os.MkdirAll(overlay, 0o700); err != nil {
		t.Fatal(err)
	}
	own := filepath.Join(overlay, "planwright.yml")
	for text, want := range map[string]string{
		"other: x\n": "", goalsKey + ":\n": "", goalsKey + ": \"\"\n": "",
		goalsKey + ": /mine/goals\n": "/mine/goals", goalsKey + ": ~/goals # mine\n": "/home/u/goals",
	} {
		if err := os.WriteFile(own, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
		if got, err := PersonalPath(t.Context(), repo, goalsKey); err != nil || got != want {
			t.Errorf("%q: %q, %v", text, got, err)
		}
	}
	for _, text := range []string{
		"- a list\n", goalsKey + " : /mine\n", goalsKey + ": /mine\n" + goalsKey + ": /other\n", goalsKey + ": /mi\x1bne\n",
		goalsKey + ": goals\n", goalsKey + ": ~other/goals\n", goalsKey + ": ~\n",
	} {
		if err := os.WriteFile(own, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
		if got, err := PersonalPath(t.Context(), repo, goalsKey); err == nil {
			t.Errorf("%q was read as %q", text, got)
		}
	}
	if err := os.WriteFile(own, []byte(goalsKey+": ~/goals\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, home := range []string{"", "home/u"} {
		t.Setenv("HOME", home)
		if got, err := PersonalPath(t.Context(), repo, goalsKey); err == nil {
			t.Errorf("under the home %q it was read as %q", home, got)
		}
	}
	for _, key := range []string{"", "../" + goalsKey, goalsKey + " --all"} {
		if got, err := PersonalPath(t.Context(), repo, key); err == nil {
			t.Errorf("the setting %q was read as %q", key, got)
		}
	}
	if err := os.Chmod(overlay, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(overlay, 0o700) })
	if got, err := PersonalPath(t.Context(), repo, goalsKey); err == nil {
		t.Errorf("a layer that cannot be looked at was read as %q", got)
	}
}

func TestAReaderThatGivesNoAnswerOfThatLayerGivesNoPath(t *testing.T) {
	root := t.TempDir()
	reader := func(body string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Join(root, "scripts"), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(root, "scripts", "config-get.sh"), []byte(body+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	reader(`printf 'core\t/shipped\nrepository\t/theirs\n'`)
	if got, err := PersonalPath(t.Context(), root, goalsKey); err != nil || got != "" {
		t.Errorf("another layer's path was taken: %q, %v", got, err)
	}

	begun := filepath.Join(root, "begun")
	if err := syscall.Mkfifo(begun, 0o600); err != nil {
		t.Fatal(err)
	}
	reader(`printf 'adopter\t/mine\n'; echo >"` + begun + `"; exec sleep 600`)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	go func() {
		// It opens once the reader has.
		if _, err := os.ReadFile(begun); err != nil {
			t.Error(err)
		}
		cancel()
	}()
	if got, err := PersonalPath(ctx, root, goalsKey); err == nil {
		t.Errorf("a reader that was stopped gave %q", got)
	}
}
