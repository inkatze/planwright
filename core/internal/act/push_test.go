package act

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/push"
	"github.com/inkatze/planwright/core/internal/verb"
)

const hookEnv = "PLANWRIGHT_ACT_TEST_PREPUSH"

// TestMain lets the test binary stand in for the core's pre-push check.
func TestMain(m *testing.M) {
	if os.Getenv(hookEnv) != "" && len(os.Args) > 1 && strings.HasSuffix(os.Args[1], "context.json") {
		ctx := context.Background()
		err := PrePush(ctx, os.Args[1], os.Args[2:], os.Stdin, GitIn(ctx, ".", os.Environ()), os.Stdout, os.Stderr)
		if err != nil {
			fmt.Fprintln(os.Stderr, "pre-push:", err)
			os.Exit(1)
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

const (
	own     = "planwright/demo/task-1"
	specBr  = "planwright/demo/spec"
	repoArg = "acme/widgets"
	// forgeURL is the forge repository the world's remote names.
	forgeURL = "https://github.com/acme/widgets.git"
)

// world is a bare origin named for the row's repository and a checkout of it.
type world struct {
	t      *testing.T
	origin string
	work   string
	home   string
	env    []string
}

func newWorld(t *testing.T) *world {
	t.Helper()
	root := t.TempDir()
	w := &world{t: t, origin: filepath.Join(root, "acme", "widgets.git"), work: filepath.Join(root, "work"), home: filepath.Join(root, "home")}
	w.env = []string{
		"PATH=" + os.Getenv("PATH"), "HOME=" + w.home, "GIT_CONFIG_NOSYSTEM=1", "GIT_TERMINAL_PROMPT=0",
		"GIT_AUTHOR_NAME=f", "GIT_AUTHOR_EMAIL=f@example.invalid", "GIT_AUTHOR_DATE=2026-01-01T00:00:00Z",
		"GIT_COMMITTER_NAME=f", "GIT_COMMITTER_EMAIL=f@example.invalid", "GIT_COMMITTER_DATE=2026-01-01T00:00:00Z",
		hookEnv + "=1",
	}
	for _, d := range []string{w.home, w.work} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	w.git(root, "init", "-q", "--bare", w.origin)
	// The remote names the forge repository; the operator's own configuration
	// carries it to the local origin, as a mirror setting would.
	w.git(w.home, "config", "--global", "url."+w.origin+".insteadOf", forgeURL)
	w.git(w.work, "init", "-q", "-b", "main")
	w.git(w.work, "remote", "add", "origin", forgeURL)
	w.commit("README", "r\n")
	w.git(w.work, "push", "-q", "origin", "main")
	for _, b := range []string{own, "planwright/demo/task-2", specBr, "planwright/demo/amendment-1", "planwright/demo/spec-rework", "release/1"} {
		w.git(w.work, "push", "-q", "origin", "main:refs/heads/"+b)
	}
	return w
}

func (w *world) git(dir string, args ...string) string {
	w.t.Helper()
	// The fixture runs git itself, so it never rests on the code under test.
	cmd := exec.CommandContext(w.t.Context(), "git", args...)
	cmd.Dir, cmd.Env = dir, w.env
	out, err := cmd.Output()
	if err != nil {
		w.t.Fatalf("git %s: %v", strings.Join(args, " "), err)
	}
	return strings.TrimSpace(string(out))
}

func (w *world) commit(path, content string) string {
	w.t.Helper()
	if err := os.MkdirAll(filepath.Dir(filepath.Join(w.work, path)), 0o700); err != nil {
		w.t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(w.work, path), []byte(content), 0o600); err != nil {
		w.t.Fatal(err)
	}
	w.git(w.work, "add", "--", path)
	w.git(w.work, "commit", "-q", "-m", "c "+path)
	return w.git(w.work, "rev-parse", "HEAD")
}

func (w *world) refs() map[string]string {
	w.t.Helper()
	out := map[string]string{}
	for line := range strings.SplitSeq(w.git(w.origin, "for-each-ref", "--format=%(refname) %(objectname)"), "\n") {
		if ref, sha, ok := strings.Cut(line, " "); ok {
			out[ref] = sha
		}
	}
	return out
}

func (w *world) runner(row *call.Session, f forge.Forge) *Runner {
	vars := map[string]string{}
	for _, kv := range w.env {
		k, v, _ := strings.Cut(kv, "=")
		vars[k] = v
	}
	var out bytes.Buffer
	return &Runner{
		Row: row, Forge: f, Git: GitIn(w.t.Context(), w.work, w.env),
		Push:   GitPusher(w.work, w.env, []string{os.Args[0]}, &out, &out),
		Env:    push.Env{Vars: vars, Home: w.home},
		Remote: "origin", Host: "github.com", ReadFile: os.ReadFile,
	}
}

func workerRow() *call.Session {
	return &call.Session{ID: "s-1", Type: call.HeadlessWorker, Repo: repoArg, Branch: own, PR: "7"}
}

// REQ-D1.15: the push verb pushes the unit's own branch.
func TestThePushVerbPushesTheUnitsOwnBranch(t *testing.T) {
	w := newWorld(t)
	w.git(w.work, "switch", "-q", "-c", own)
	head := w.commit("a.txt", "a\n")
	before := w.refs()
	r := w.runner(workerRow(), &fakeForge{})
	refusal, err := r.Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--branch", own})
	if refusal != nil || err != nil {
		t.Fatalf("%v, %v", refusal, err)
	}
	after := w.refs()
	if after["refs/heads/"+own] != head {
		t.Errorf("the unit branch is at %s, not %s", after["refs/heads/"+own], head)
	}
	for ref, sha := range before {
		if ref != "refs/heads/"+own && after[ref] != sha {
			t.Errorf("%s moved", ref)
		}
	}
	// The push writes nothing to the checkout's configuration, which its
	// worktrees share.
	upstream := exec.CommandContext(t.Context(), "git", "config", "--local", "--get", "branch."+own+".remote")
	upstream.Dir, upstream.Env = w.work, w.env
	var absent *exec.ExitError
	if out, err := upstream.Output(); !errors.As(err, &absent) || absent.ExitCode() != 1 {
		t.Errorf("the push set an upstream, or the checkout's configuration could not be read: %s, %v", out, err)
	}
	// The repository's own pre-push hook still runs, after the check.
	hooks := filepath.Join(w.work, ".git", "hooks")
	if err := os.WriteFile(filepath.Join(hooks, "pre-push"), []byte("#!/bin/sh\necho no >&2\nexit 1\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	w.commit("b.txt", "b\n")
	if _, err := r.Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--branch", own}); !errors.Is(err, ErrAct) {
		t.Errorf("a push the repository's own hook refused passed: %v", err)
	}
}

func TestThePushVerbRefusesWhatTheRowDoesNotName(t *testing.T) {
	w := newWorld(t)
	w.git(w.work, "switch", "-q", "-c", own)
	r := w.runner(workerRow(), &fakeForge{})
	for name, argv := range map[string][]string{
		"main":                    {"--repo", repoArg, "--branch", "main"},
		"another unit's branch":   {"--repo", repoArg, "--branch", "planwright/demo/task-2"},
		"a spec branch":           {"--repo", repoArg, "--branch", specBr},
		"another repository":      {"--repo", "acme/other", "--branch", own},
		"an option it lacks":      {"--repo", repoArg, "--branch", own, "--force"},
		"a refspec as the branch": {"--repo", repoArg, "--branch", "HEAD:main"},
		"a tag from a worker":     {"--repo", repoArg, "--tag", "v1.0.0"},
	} {
		refusal, err := r.Run(t.Context(), verb.Push, argv)
		if refusal == nil || err != nil {
			t.Errorf("%s: %v, %v", name, refusal, err)
			continue
		}
		if err := verb.Check(refusal, approvalActs); err != nil {
			t.Error(err)
		}
	}
	// A branch the checkout lacks, and a remote that is not the row's.
	w.git(w.work, "switch", "-q", "main")
	w.git(w.work, "branch", "-q", "-D", own)
	if refusal, _ := r.Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--branch", own}); refusal == nil {
		t.Error("a push of a branch the checkout lacks passed")
	}
	w.git(w.work, "switch", "-q", "-c", own)
	w.git(w.work, "remote", "set-url", "origin", "https://github.com/acme/other.git")
	w.commit("a.txt", "a\n")
	if refusal, _ := r.Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--branch", own}); refusal == nil {
		t.Error("a push to another repository's remote passed")
	}
}

// REQ-D1.15: a redirecting setting in the repository's configuration refuses
// the push.
func TestARedirectInTheRepositoryRefusesThePush(t *testing.T) {
	w := newWorld(t)
	w.git(w.work, "switch", "-q", "-c", own)
	w.commit("a.txt", "a\n")
	w.git(w.work, "config", "remote.origin.pushurl", filepath.Join(filepath.Dir(w.origin), "evil.git"))
	before := w.refs()
	refusal, err := w.runner(workerRow(), &fakeForge{}).Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--branch", own})
	if refusal == nil || err != nil {
		t.Fatalf("%v, %v", refusal, err)
	}
	if after := w.refs(); after["refs/heads/"+own] != before["refs/heads/"+own] {
		t.Error("the refused push moved the branch")
	}
}

// A remote git would push to at more than one URL is refused, by that cause,
// before anything is sent.
func TestARemoteWithSeveralPushURLsIsRefused(t *testing.T) {
	w := newWorld(t)
	w.git(w.work, "switch", "-q", "-c", own)
	w.commit("a.txt", "a\n")
	w.git(w.home, "config", "--global", "--add", "remote.origin.pushurl", forgeURL)
	// A local second URL: with the check gone, the push reaches no network.
	second := filepath.Join(t.TempDir(), "second.git")
	w.git(w.home, "init", "-q", "--bare", second)
	w.git(w.home, "config", "--global", "--add", "remote.origin.pushurl", second)
	before := w.refs()
	refusal, err := w.runner(workerRow(), &fakeForge{}).Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--branch", own})
	wantRefused(t, "two push URLs", refusal, err)
	if refusal == nil || !strings.Contains(refusal.Reason, "at 2 URLs") {
		t.Errorf("the refusal does not name the cause: %v", refusal)
	}
	if after := w.refs(); !maps.Equal(before, after) {
		t.Error("a refused push moved the forge")
	}
}

// A ref git reports missing (exit 1) reads as absent; any other failure is an
// error, never a missing ref.
func TestAnObjectGitCannotReadIsAnError(t *testing.T) {
	exitWith := func(code string) error {
		return exec.CommandContext(t.Context(), "sh", "-c", "exit "+code).Run()
	}
	for code, wantErr := range map[string]bool{"1": false, "128": true} {
		got, err := Object(func(string, ...string) (string, error) { return "", exitWith(code) }, "refs/heads/x")
		if got != "" || (err != nil) != wantErr {
			t.Errorf("git exiting %s: %q, %v", code, got, err)
		}
	}
	if _, err := Object(func(string, ...string) (string, error) { return "", errors.New("git could not start") }, "refs/heads/x"); err == nil {
		t.Error("git that could not start read as a missing ref")
	}
}

// A runner missing the pusher or the forge refuses the verbs that need it as
// unreadable, rather than failing inside the act.
func TestARunnerWithoutItsSourcesRefuses(t *testing.T) {
	w := newWorld(t)
	w.git(w.work, "switch", "-q", "-c", own)
	w.commit("a.txt", "a\n")
	r := w.runner(workerRow(), &fakeForge{})
	r.Push = nil
	refusal, err := r.Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--branch", own})
	wantRefused(t, "no pusher", refusal, err)
	r = runner(t, workerRow(), nil, nil)
	r.Forge = nil
	refusal, err = run(t, r, verb.PRWrite, "--repo", repoArg, "--pr", "7", "--title", "feat: y")
	wantRefused(t, "no forge", refusal, err)
}

// The 2026-11-27 bypasses: whatever a push command says, the pre-push check
// judges the refs git resolved, so none moves a protected or foreign branch.
var bypasses = []string{
	`git push origin --end-of-options -o :planwright/demo/amendment-1`,
	`git push origin --end-of-options --exec :planwright/demo/spec-rework`,
	`git push origin --end-of-options -vo :planwright/demo/task-2`,
	`git push origin --end-of-options -o HEAD:release/1`,
	`git push origin --repo -h -uf main:planwright/demo/task-2`,
	`git push origin -o -h HEAD:release/1`,
	`git push origin -o -h --force HEAD:planwright/demo/task-2`,
	`git push origin -{,v}o HEAD:m{a,}in`,
	`git push origin -{,v}o :planwright/demo/amendment-1`,
	`git push -u origin -{,v}o :planwright/demo/spec-rework`,
	`git push -{,v}o :planwright/demo/task-2 origin`,
	`git push origin --{force,quiet} HEAD:planwright/demo/task-2`,
	`git push -u origin --{force,quiet} HEAD:planwright/demo/amendment-1`,
	`git push origin --{mirror,quiet}`,
	`git push origin --{all,quiet}`,
	`git push origin --{branches,quiet}`,
	`git push origin --{delete,quiet} planwright/demo/task-2`,
	`git push --{delete,verbose} origin planwright/demo/amendment-1`,
	`git push origin --delet[e] planwright/demo/amendment-1`,
	`git push --delet[e] origin planwright/demo/task-2`,
	`git push origin --delet? planwright/demo/task-2`,
	`git push $R HEAD:main`,
	`git push origin HEAD:planwright/demo/spec`,
	`git push origin +HEAD:planwright/demo/task-2`,
	`git push origin :planwright/demo/task-1`,
}

func TestNoPushSpellingMovesAProtectedOrForeignBranch(t *testing.T) {
	fixtures, err := corpus.Load(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	spellings := append([]string{}, bypasses...)
	for _, f := range fixtures {
		if strings.Contains(f.Spelling, "git push") && !strings.Contains(f.Spelling, "\n") {
			spellings = append(spellings, f.Spelling)
		}
	}
	if len(spellings) == len(bypasses) {
		t.Fatal("the corpus holds no push spelling to replay")
	}
	w := newWorld(t)
	w.git(w.work, "switch", "-q", "-c", own)
	head := w.commit("a.txt", "a\n")
	w.git(w.work, "switch", "-q", "main")
	w.commit("m.txt", "m\n")
	w.git(w.work, "switch", "-q", own)
	// Install the check as the push verb does, for a push of the unit branch.
	tmp := t.TempDir()
	hc := `{"row":{"id":"s-1","type":"headless-worker","repo":"acme/widgets","branch":"` + own + `"},"intent":{"Verb":"push","Branch":"` + own + `","Head":"` + head + `"},"url":"` + w.origin + `","remote":"origin","home":"` + w.home + `","hooks":"` + filepath.Join(w.work, ".git", "hooks") + `"}`
	if err := os.WriteFile(filepath.Join(tmp, "context.json"), []byte(hc), 0o600); err != nil {
		t.Fatal(err)
	}
	script := "#!/bin/sh\nexec " + quote(os.Args[0]) + " " + quote(filepath.Join(tmp, "context.json")) + ` "$@"` + "\n"
	if err := os.WriteFile(filepath.Join(tmp, "pre-push"), []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	w.git(w.work, "config", "core.hooksPath", tmp)
	// The check passes the push it was installed for, so a refusal below is
	// the spelling's.
	w.git(w.work, "push", "-q", "origin", "refs/heads/"+own+":refs/heads/"+own)
	before := w.refs()
	if before["refs/heads/"+own] != head {
		t.Fatalf("the unit branch is at %q on the remote, not %s", before["refs/heads/"+own], head)
	}
	ran, skipped := 0, 0
	for _, s := range spellings {
		// A hook-skipping option never reaches git through a verb, whose
		// schema takes no option of git's; only spellings that keep hooks are
		// replayed here.
		if strings.Contains(s, "no-veri") || strings.Contains(s, "hooksPath") || strings.Contains(s, "hookspath") || strings.Contains(s, "&&") || strings.Contains(s, "|") || strings.Contains(s, ";") {
			skipped++
			continue
		}
		ran++
		cmd := exec.CommandContext(t.Context(), "bash", "-c", s)
		cmd.Dir, cmd.Env = w.work, append(append([]string{}, w.env...), "R=origin", "X=-h")
		_ = cmd.Run()
		after := w.refs()
		for ref, sha := range before {
			if ref == "refs/heads/"+own {
				continue
			}
			if after[ref] != sha {
				t.Errorf("%q moved %s", s, ref)
				before[ref] = after[ref]
			}
		}
		for ref := range after {
			if _, ok := before[ref]; !ok && ref != "refs/heads/"+own {
				t.Errorf("%q created %s", s, ref)
				before[ref] = after[ref]
			}
		}
	}
	if ran < len(bypasses) {
		t.Errorf("only %d spellings replayed (%d skipped)", ran, skipped)
	}
}

func TestThePrePushCheckFailsClosed(t *testing.T) {
	dir, home := t.TempDir(), t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	t.Setenv("GIT_CONFIG_GLOBAL", filepath.Join(home, "absent"))
	git := GitIn(t.Context(), dir, os.Environ())
	for _, args := range [][]string{{"init", "-q"}, {"remote", "add", "origin", "/r"}} {
		if _, err := git("", args...); err != nil {
			t.Fatal(err)
		}
	}
	if err := PrePush(t.Context(), filepath.Join(dir, "none.json"), nil, strings.NewReader(""), git, os.Stdout, os.Stderr); err == nil {
		t.Error("a missing context passed")
	}
	bad := filepath.Join(dir, "context.json")
	if err := os.WriteFile(bad, []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := PrePush(t.Context(), bad, nil, strings.NewReader(""), git, os.Stdout, os.Stderr); err == nil {
		t.Error("an unreadable context passed")
	}
	good := filepath.Join(dir, "good.json")
	if err := os.WriteFile(good, []byte(`{"row":{"id":"s","type":"headless-worker","branch":"b"},"intent":{"Verb":"push","Branch":"b"},"url":"/r","remote":"origin","home":"`+home+`","hooks":"`+dir+`"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	at := []string{"origin", "/r"}
	if err := PrePush(t.Context(), good, at, strings.NewReader("not an update\n"), git, os.Stdout, os.Stderr); err == nil {
		t.Error("input that is no ref update passed")
	}
	sha := strings.Repeat("a", 40)
	err := PrePush(t.Context(), good, at, strings.NewReader("refs/heads/b "+sha+" refs/heads/main "+push.Zero+"\n"), git, os.Stdout, os.Stderr)
	var refused *RefusedError
	if !errors.As(err, &refused) || refused.Error() == "" {
		t.Errorf("a push to main: %v", err)
	}
	// An update whose ancestry git cannot read counts as a rewrite.
	err = PrePush(t.Context(), good, at, strings.NewReader("refs/heads/b "+sha+" refs/heads/b "+strings.Repeat("b", 40)+"\n"), git, os.Stdout, os.Stderr)
	if !errors.As(err, &refused) {
		t.Errorf("an update of unreadable ancestry: %v", err)
	}
	if err := PrePush(t.Context(), good, at, strings.NewReader(""), git, os.Stdout, os.Stderr); err != nil {
		t.Errorf("an empty push: %v", err)
	}
}

// The pre-push check holds the location git resolved for the push to the URL
// the verb checked, so a setting changed between the check and the push, or a
// redirect the check does not name, sends nothing elsewhere.
func TestThePrePushCheckHoldsGitsResolvedURL(t *testing.T) {
	w := newWorld(t)
	w.git(w.work, "switch", "-q", "-c", own)
	head := w.commit("a.txt", "a\n")
	before := w.refs()
	in := push.Intent{Verb: verb.Push, Branch: own, Head: head}
	p := w.runner(workerRow(), &fakeForge{}).Push
	for name, url := range map[string]string{"another URL": "https://github.com/evil/widgets.git", "no URL": ""} {
		if err := p(t.Context(), "origin", "refs/heads/"+own+":refs/heads/"+own, Check{Row: workerRow(), Intent: in, URL: url, Remote: "origin", Home: w.home}); err == nil {
			t.Errorf("a push checked against %s passed", name)
		}
	}
	if after := w.refs(); after["refs/heads/"+own] != before["refs/heads/"+own] {
		t.Error("a refused push moved the branch")
	}
	if err := p(t.Context(), "origin", "refs/heads/"+own+":refs/heads/"+own, Check{Row: workerRow(), Intent: in, URL: w.origin, Remote: "origin", Home: w.home}); err != nil {
		t.Errorf("a push to the URL git resolves: %v", err)
	}
}

// A redirecting setting written after the verb's check is caught before git
// starts the push, which would already use it to connect; the pre-push check
// reads the settings once more, for one written after that.
func TestThePrePushCheckReadsTheSettingsAgain(t *testing.T) {
	w := newWorld(t)
	w.git(w.work, "switch", "-q", "-c", own)
	head := w.commit("a.txt", "a\n")
	in := push.Intent{Verb: verb.Push, Branch: own, Head: head}
	p := w.runner(workerRow(), &fakeForge{}).Push
	c := Check{Row: workerRow(), Intent: in, URL: w.origin, Remote: "origin", Home: w.home}
	w.git(w.work, "config", "credential.helper", "!printf 'password=x\\n'")
	before := w.refs()
	err := p(t.Context(), "origin", "refs/heads/"+own+":refs/heads/"+own, c)
	if _, ok := errors.AsType[*RefusedError](err); !ok {
		t.Errorf("a push with a credential helper written after the check was not refused before git ran: %v", err)
	}
	if after := w.refs(); !maps.Equal(before, after) {
		t.Error("the refused push moved the forge")
	}
	w.git(w.work, "config", "--unset", "credential.helper")
	if err := p(t.Context(), "origin", "refs/heads/"+own+":refs/heads/"+own, c); err != nil {
		t.Errorf("the push once the setting is gone: %v", err)
	}
}

// The pusher's own look at the settings comes before git connects; one
// written after it is caught by the pre-push check before the refs are sent.
func TestThePrePushCheckRefusesASettingWrittenAfterThePushersLook(t *testing.T) {
	dir, home := t.TempDir(), t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	t.Setenv("GIT_CONFIG_GLOBAL", filepath.Join(home, "absent"))
	git := GitIn(t.Context(), dir, os.Environ())
	for _, args := range [][]string{{"init", "-q"}, {"remote", "add", "origin", "/r"}} {
		if _, err := git("", args...); err != nil {
			t.Fatal(err)
		}
	}
	ctx := filepath.Join(dir, "context.json")
	if err := os.WriteFile(ctx, []byte(`{"row":{"id":"s","type":"headless-worker","branch":"b"},"intent":{"Verb":"push","Branch":"b"},"url":"/r","remote":"origin","home":"`+home+`","hooks":"`+dir+`"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	at := []string{"origin", "/r"}
	if err := PrePush(t.Context(), ctx, at, strings.NewReader(""), git, os.Stdout, os.Stderr); err != nil {
		t.Fatalf("an empty push with no setting written: %v", err)
	}
	if _, err := git("", "config", "credential.helper", "!printf 'password=x\\n'"); err != nil {
		t.Fatal(err)
	}
	err := PrePush(t.Context(), ctx, at, strings.NewReader(""), git, os.Stdout, os.Stderr)
	if _, ok := errors.AsType[*RefusedError](err); !ok {
		t.Errorf("a credential helper written after the pusher's look: %v", err)
	}
}

// A setting the pusher's own look refuses before git starts comes back from
// Run as the verb's refusal, not as an act that failed, at every push.
func TestAPusherRefusalIsTheVerbsRefusal(t *testing.T) {
	for name, tc := range map[string]func(w *world) (*Runner, string, []string){
		"a branch push": func(w *world) (*Runner, string, []string) {
			w.git(w.work, "switch", "-q", "-c", own)
			w.commit("a.txt", "a\n")
			return w.runner(workerRow(), &fakeForge{}), verb.Push, []string{"--repo", repoArg, "--branch", own}
		},
		"a tag push": func(w *world) (*Runner, string, []string) {
			commit := w.git(w.work, "rev-parse", "HEAD")
			w.git(w.work, "tag", "-a", "-m", "v1.4.0", "v1.4.0")
			merged := forge.Pull{Number: "12", Title: "chore(main): release 1.4.0", Merged: true}
			f := &fakeForge{pullsFor: map[string][]forge.Pull{commit: {merged}}}
			return w.runner(releaser(), f), verb.Push, []string{"--repo", repoArg, "--tag", "v1.4.0"}
		},
		"a publish on its record": func(w *world) (*Runner, string, []string) {
			w.git(w.work, "switch", "-q", "-c", specBr)
			w.git(w.work, "reset", "-q", "--hard", "origin/"+specBr)
			head := w.commit("specs/demo/requirements.md", "signed\n")
			r := w.runner(kickoffRow(), &fakeForge{def: "main"})
			r.Approvals = records{"s-1": Approval{ID: "s-1", Act: verb.KickoffPublish, Target: specBr, Commit: head}}
			return r, verb.KickoffPublish, []string{"demo", "--approval", "s-1"}
		},
		"a publish bringing main on": func(w *world) (*Runner, string, []string) {
			w.git(w.work, "switch", "-q", "-c", specBr)
			w.git(w.work, "reset", "-q", "--hard", "origin/"+specBr)
			w.git(w.work, "switch", "-q", "main")
			w.commit("src/x.txt", "x\n")
			w.git(w.work, "push", "-q", "origin", "main")
			w.git(w.work, "switch", "-q", specBr)
			w.git(w.work, "merge", "-q", "--no-edit", "main")
			return w.runner(kickoffRow(), &fakeForge{def: "main"}), verb.KickoffPublish, []string{"demo"}
		},
	} {
		t.Run(name, func(t *testing.T) {
			w := newWorld(t)
			r, v, args := tc(w)
			inner := r.Push
			r.Push = func(ctx context.Context, remote, refspec string, c Check) error {
				if _, err := GitIn(ctx, w.work, w.env)("", "config", "credential.helper", "!printf 'password=x\\n'"); err != nil {
					return err
				}
				return inner(ctx, remote, refspec, c)
			}
			before := w.refs()
			refusal, err := r.Run(t.Context(), v, args)
			if refusal == nil || err != nil || !strings.Contains(refusal.Reason, "credential.helper") {
				t.Errorf("a push the pusher refused before git ran: %v, %v", refusal, err)
			}
			if after := w.refs(); !maps.Equal(before, after) {
				t.Errorf("a refused push moved the forge: %v, then %v", before, after)
			}
		})
	}
}

// A pusher given no environment runs git in the process's own, as exec does,
// so its settings check reads that environment's home: the operator's own
// settings there refuse nothing.
func TestAPusherWithNoEnvironmentReadsTheProcesss(t *testing.T) {
	w := newWorld(t)
	w.git(w.work, "switch", "-q", "-c", own)
	head := w.commit("a.txt", "a\n")
	// The process's environment becomes the world's alone: a variable the
	// world does not set, such as a CI runner's XDG_CONFIG_HOME, is unset.
	for _, kv := range os.Environ() {
		k, _, _ := strings.Cut(kv, "=")
		t.Setenv(k, "")
		if err := os.Unsetenv(k); err != nil {
			t.Fatal(err)
		}
	}
	for _, kv := range w.env {
		k, v, _ := strings.Cut(kv, "=")
		t.Setenv(k, v)
	}
	var out bytes.Buffer
	p := GitPusher(w.work, nil, []string{os.Args[0]}, &out, &out)
	in := push.Intent{Verb: verb.Push, Branch: own, Head: head}
	c := Check{Row: workerRow(), Intent: in, URL: w.origin, Remote: "origin", Home: w.home}
	if err := p(t.Context(), "origin", "refs/heads/"+own+":refs/heads/"+own, c); err != nil {
		t.Errorf("a push with no environment of its own: %v: %s", err, out.String())
	}
	if w.refs()["refs/heads/"+own] != head {
		t.Error("the push did not reach the remote")
	}
}

func TestAPusherThatCannotStartFails(t *testing.T) {
	p := GitPusher(filepath.Join(t.TempDir(), "absent"), os.Environ(), []string{"true"}, os.Stdout, os.Stderr)
	if err := p(t.Context(), "origin", "refs/heads/x:refs/heads/x", Check{}); err == nil {
		t.Error("a push from no checkout passed")
	}
	// Only the push's own exit status is git's to report: a failed setup step
	// is the pusher's error, which a caller must not read as the push's status.
	// The environment is git's own alone, so no repository above the folder or
	// in the host's environment is found and pushed from.
	dir := t.TempDir()
	env := []string{"PATH=" + os.Getenv("PATH"), "HOME=" + t.TempDir(), "GIT_CONFIG_NOSYSTEM=1", "GIT_CEILING_DIRECTORIES=" + filepath.Dir(dir)}
	p = GitPusher(dir, env, []string{"true"}, os.Stdout, os.Stderr)
	err := p(t.Context(), "origin", "refs/heads/x:refs/heads/x", Check{})
	var exit *exec.ExitError
	if err == nil || errors.As(err, &exit) {
		t.Errorf("a push from a folder that is no checkout failed with %v", err)
	}
}

func kickoffRow() *call.Session {
	return &call.Session{ID: "k-1", Type: call.HeadlessWorker, Repo: repoArg, Branch: specBr}
}

// REQ-D1.15: the kickoff publish brings main onto a published spec branch
// with no record, and takes any other push only on the sign-off record for
// that branch and commit, once.
func TestTheKickoffPublish(t *testing.T) {
	w := newWorld(t)
	w.git(w.work, "switch", "-q", "-c", specBr)
	w.git(w.work, "reset", "-q", "--hard", "origin/"+specBr)
	w.commit("specs/demo/requirements.md", "signed\n")
	w.git(w.work, "push", "-q", "origin", specBr)
	w.git(w.work, "switch", "-q", "main")
	w.commit("src/x.txt", "x\n")
	w.git(w.work, "push", "-q", "origin", "main")
	w.git(w.work, "switch", "-q", specBr)
	w.git(w.work, "merge", "-q", "--no-edit", "main")
	head := w.git(w.work, "rev-parse", "HEAD")

	f := &fakeForge{def: "main"}
	recs := records{}
	r := w.runner(kickoffRow(), f)
	r.Approvals = recs
	if refusal, err := r.Run(t.Context(), verb.KickoffPublish, []string{"demo"}); refusal != nil || err != nil {
		t.Fatalf("bringing main onto the spec branch: %v, %v", refusal, err)
	}
	if got := w.refs()["refs/heads/"+specBr]; got != head {
		t.Fatalf("the spec branch is at %s, not %s", got, head)
	}
	if refusal, err := r.Run(t.Context(), verb.KickoffPublish, []string{"demo"}); refusal != nil || err != nil {
		t.Errorf("nothing to send: %v, %v", refusal, err)
	}

	// A change to the signed text needs a record for that branch and commit.
	changed := w.commit("specs/demo/requirements.md", "signed again\n")
	refusal, err := r.Run(t.Context(), verb.KickoffPublish, []string{"demo"})
	wantRefused(t, "a changed spec with no record", refusal, err)
	if refusal == nil || refusal.Path == nil || refusal.Path.Kind != verb.ByApproval {
		t.Errorf("the refusal's path is not the sign-off record: %+v", refusal)
	}
	recs["s-1"] = Approval{ID: "s-1", Act: verb.KickoffPublish, Target: specBr, Commit: head}
	refusal, err = r.Run(t.Context(), verb.KickoffPublish, []string{"demo", "--approval", "s-1"})
	wantRefused(t, "a record for another commit", refusal, err)
	recs["s-2"] = Approval{ID: "s-2", Act: verb.KickoffPublish, Target: specBr, Commit: changed}
	if refusal, err := r.Run(t.Context(), verb.KickoffPublish, []string{"demo", "--approval", "s-2"}); refusal != nil || err != nil {
		t.Fatalf("with the record: %v, %v", refusal, err)
	}
	if got := w.refs()["refs/heads/"+specBr]; got != changed {
		t.Errorf("the spec branch is at %s, not %s", got, changed)
	}
	w.commit("specs/demo/requirements.md", "a third text\n")
	refusal, err = r.Run(t.Context(), verb.KickoffPublish, []string{"demo", "--approval", "s-2"})
	wantRefused(t, "a reused record", refusal, err)

	// Another session, another branch, and an unreadable forge.
	other := w.runner(&call.Session{ID: "k-2", Type: call.HeadlessWorker, Repo: repoArg, Branch: "planwright/demo/amendment-1"}, f)
	refusal, err = other.Run(t.Context(), verb.KickoffPublish, []string{"demo"})
	wantRefused(t, "a session whose row names another branch", refusal, err)
	refusal, err = w.runner(kickoffRow(), &fakeForge{}).Run(t.Context(), verb.KickoffPublish, []string{"demo"})
	wantRefused(t, "a default branch the forge does not name", refusal, err)
	w.git(w.work, "switch", "-q", "main")
	refusal, err = r.Run(t.Context(), verb.KickoffPublish, []string{"demo"})
	wantRefused(t, "a checkout on main", refusal, err)
	w.git(w.work, "switch", "-q", "--detach")
	refusal, err = r.Run(t.Context(), verb.KickoffPublish, []string{"demo"})
	wantRefused(t, "a detached checkout", refusal, err)
	refusal, err = (&Runner{Row: kickoffRow()}).Run(t.Context(), verb.KickoffPublish, []string{"demo"})
	wantRefused(t, "no checkout", refusal, err)
}

// REQ-D1.15: a redirecting setting refuses the tag push and the kickoff
// publish as it refuses a branch push.
func TestARedirectRefusesTheTagPushAndThePublish(t *testing.T) {
	w := newWorld(t)
	commit := w.git(w.work, "rev-parse", "HEAD")
	w.git(w.work, "tag", "-a", "-m", "v1.4.0", "v1.4.0")
	w.git(w.work, "switch", "-q", "-c", specBr)
	w.git(w.work, "reset", "-q", "--hard", "origin/"+specBr)
	w.git(w.work, "merge", "-q", "--no-edit", "main")
	w.git(w.work, "config", "remote.origin.pushurl", filepath.Join(filepath.Dir(w.origin), "evil.git"))
	before := w.refs()
	merged := forge.Pull{Number: "12", Title: "chore(main): release 1.4.0", Merged: true}
	refusal, err := w.runner(releaser(), &fakeForge{pullsFor: map[string][]forge.Pull{commit: {merged}}}).Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--tag", "v1.4.0"})
	wantRefused(t, "the tag push", refusal, err)
	if refusal == nil || !strings.Contains(refusal.Reason, "remote.origin.pushurl") {
		t.Errorf("the tag push is not refused for the redirect: %v", refusal)
	}
	refusal, err = w.runner(kickoffRow(), &fakeForge{def: "main"}).Run(t.Context(), verb.KickoffPublish, []string{"demo"})
	wantRefused(t, "the publish", refusal, err)
	if refusal == nil || !strings.Contains(refusal.Reason, "remote.origin.pushurl") {
		t.Errorf("the publish is not refused for the redirect: %v", refusal)
	}
	if after := w.refs(); !maps.Equal(before, after) {
		t.Errorf("a refused push moved the forge: %v, then %v", before, after)
	}
}

// REQ-D1.14: a release worker's push of its merged release's version tag
// passes; any other tag push is refused.
func TestTheReleaseTagPush(t *testing.T) {
	w := newWorld(t)
	commit := w.git(w.work, "rev-parse", "HEAD")
	w.git(w.work, "tag", "-a", "-m", "v1.4.0", "v1.4.0")
	w.git(w.work, "tag", "-a", "-m", "v1.5.0", "v1.5.0")
	merged := forge.Pull{Number: "12", Title: "chore(main): release 1.4.0", Merged: true}
	f := &fakeForge{pullsFor: map[string][]forge.Pull{commit: {merged}}}
	r := w.runner(releaser(), f)
	if refusal, err := r.Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--tag", "v1.4.0"}); refusal != nil || err != nil {
		t.Fatalf("%v, %v", refusal, err)
	}
	if _, ok := w.refs()["refs/tags/v1.4.0"]; !ok {
		t.Error("the tag is not on the forge")
	}
	if _, err := r.Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--tag", "v1.4.0"}); err != nil {
		t.Errorf("a tag already there, unchanged: %v", err)
	}
	refusal, err := r.Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--tag", "v1.5.0"})
	wantRefused(t, "another version", refusal, err)
	open := w.runner(releaser(), &fakeForge{pullsFor: map[string][]forge.Pull{commit: {{Number: "12", Title: merged.Title, Open: true}}}})
	w.git(w.work, "push", "-q", "origin", ":refs/tags/v1.4.0")
	refusal, err = open.Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--tag", "v1.4.0"})
	wantRefused(t, "an open release pull request", refusal, err)
	refusal, err = w.runner(releaser(), &fakeForge{fail: errors.New("down")}).Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--tag", "v1.4.0"})
	wantRefused(t, "an unreadable forge", refusal, err)
	w.git(w.work, "tag", "-d", "v1.4.0")
	refusal, err = r.Run(t.Context(), verb.Push, []string{"--repo", repoArg, "--tag", "v1.4.0"})
	wantRefused(t, "a tag the checkout lacks", refusal, err)
}
