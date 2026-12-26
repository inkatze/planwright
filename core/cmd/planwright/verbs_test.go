package main

import (
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/act"
	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/push"
)

// hermeticGit keeps the user's and the system's git configuration out of a
// test's pushes.
func hermeticGit(t *testing.T) {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	t.Setenv("GIT_CONFIG_GLOBAL", filepath.Join(t.TempDir(), "absent"))
}

// pair makes a checkout with one commit on branch and a bare origin.
func pair(t *testing.T, branch string) (dir, origin string) {
	t.Helper()
	base := t.TempDir()
	dir, origin = filepath.Join(base, "work"), filepath.Join(base, "origin.git")
	gitT(t, base, "init", "-q", "--bare", origin)
	gitT(t, base, "init", "-q", dir)
	if err := os.WriteFile(filepath.Join(dir, "f"), []byte("f\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	gitT(t, dir, "add", "f")
	gitT(t, dir, "commit", "-q", "-m", "c")
	gitT(t, dir, "checkout", "-q", "-B", branch)
	gitT(t, dir, "remote", "add", "origin", origin)
	return dir, origin
}

func onOrigin(t *testing.T, origin, ref string) bool {
	t.Helper()
	cmd := exec.CommandContext(t.Context(), "git", "rev-parse", "--verify", "--quiet", ref)
	cmd.Dir = origin
	return cmd.Run() == nil
}

// The pre-push check the push verb installs runs as the core's own command:
// a push of the unit's own branch passes it, and one git resolves onto main
// is refused there, before anything reaches the remote.
func TestThePrePushCheckCommandJudgesTheResolvedRefs(t *testing.T) {
	hermeticGit(t)
	bin := compile(t, "")
	dir, origin := pair(t, "planwright/demo/task-1")
	head := strings.TrimSpace(gitT(t, dir, "rev-parse", "HEAD"))
	row := &call.Session{ID: "s-1", Type: call.HeadlessWorker, Branch: "planwright/demo/task-1"}
	in := push.Intent{Verb: "push", Branch: "planwright/demo/task-1", Head: head}
	var out, errw bytes.Buffer
	p := act.GitPusher(dir, nil, []string{bin, "pre-push-check"}, &out, &errw)
	if err := p(t.Context(), "origin", "refs/heads/planwright/demo/task-1:refs/heads/planwright/demo/task-1", act.Check{Row: row, Intent: in, URL: origin, Remote: "origin", Home: os.Getenv("HOME")}); err != nil {
		t.Fatalf("the unit's own branch was refused: %v\n%s", err, errw.String())
	}
	if !onOrigin(t, origin, "refs/heads/planwright/demo/task-1") {
		t.Error("the unit's own branch did not reach the remote")
	}
	errw.Reset()
	if err := p(t.Context(), "origin", "refs/heads/planwright/demo/task-1:refs/heads/main", act.Check{Row: row, Intent: in, URL: origin, Remote: "origin", Home: os.Getenv("HOME")}); err == nil {
		t.Fatal("a push git resolves onto main passed the check")
	}
	if onOrigin(t, origin, "refs/heads/main") {
		t.Error("a refused push reached the remote")
	}
	if !strings.Contains(errw.String(), "refused") {
		t.Errorf("the refusal does not say so: %q", errw.String())
	}
}

func TestThePrePushCheckCommandRefusesABadCall(t *testing.T) {
	t.Parallel()
	for _, args := range [][]string{
		{"pre-push-check"},
		{"pre-push-check", filepath.Join(t.TempDir(), "absent.json"), "origin", "/x"},
	} {
		var out, errw bytes.Buffer
		if rc := run(t.Context(), args, fixed, &out, &errw); rc == exitOK {
			t.Errorf("%v passed", args)
		}
	}
}

// fakeRules is a forge whose only answers are each repository's default
// branch and the rules on it.
type fakeRules struct {
	forge.Forge
	rules map[string]forge.Rules
	bad   map[string]bool
}

var errUnreadable = errors.New("the forge could not be read")

func (f fakeRules) DefaultBranch(_ context.Context, repo string) (string, error) {
	if f.bad[repo] {
		return "", errUnreadable
	}
	return "main", nil
}

func (f fakeRules) Rules(_ context.Context, repo, _ string) (forge.Rules, error) {
	if repo == "o/norules" {
		return forge.Rules{}, errUnreadable
	}
	return f.rules[repo], nil
}

// REQ-D1.11: the doctor prints each repository whose default branch lacks one
// of the three holds, or whose rules cannot be read, and nothing for one
// holding all three. Every line has the same fields, and a line printed is a
// finding.
func TestTheDoctorPrintsARepositoryMissingAForgeHold(t *testing.T) {
	t.Parallel()
	all := forge.Rules{DirectPush: true, ForcePush: true, Deletion: true}
	f := fakeRules{
		rules: map[string]forge.Rules{
			"o/held":    all,
			"o/nopush":  {ForcePush: true, Deletion: true},
			"o/noforce": {DirectPush: true, Deletion: true},
			"o/nodel":   {DirectPush: true, ForcePush: true},
		},
		bad: map[string]bool{"o/unread": true},
	}
	var out bytes.Buffer
	if !doctorForgeRules(t.Context(), f, []string{"o/held", "o/nopush", "o/noforce", "o/nodel", "o/unread", "o/norules"}, &out) {
		t.Error("the doctor found nothing")
	}
	got := out.String()
	for _, want := range []string{
		"forge-rules\to/nopush\tmain\tmissing\ta direct push\n",
		"forge-rules\to/noforce\tmain\tmissing\ta force-push\n",
		"forge-rules\to/nodel\tmain\tmissing\ta deletion\n",
		"forge-rules\to/unread\t-\tunreadable\t",
		"forge-rules\to/norules\tmain\tunreadable\t",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("the doctor does not print %q:\n%s", want, got)
		}
	}
	for line := range strings.SplitSeq(strings.TrimSuffix(got, "\n"), "\n") {
		if n := len(strings.Split(line, "\t")); n != 5 {
			t.Errorf("%q has %d fields, want 5", line, n)
		}
	}
	if strings.Contains(got, "o/held") {
		t.Errorf("the doctor prints a repository holding all three:\n%s", got)
	}
	out.Reset()
	if doctorForgeRules(t.Context(), f, []string{"o/held"}, &out) || out.Len() > 0 {
		t.Errorf("a repository holding all three is a finding: %q", out.String())
	}
}

func TestTheDoctorNeedsARepository(t *testing.T) {
	t.Parallel()
	for _, args := range [][]string{{"doctor"}, {"doctor", "forge-rules"}, {"doctor", "nothing"}, {"doctor", "forge-rules", "--repo", "not a repo"}} {
		var out, errw bytes.Buffer
		if rc := run(t.Context(), args, fixed, &out, &errw); rc != exitUsage {
			t.Errorf("%v exited %d, want %d", args, rc, exitUsage)
		}
	}
}

// The verbs stay dark until a session has a row: the command says so, and a
// verb call is read against its schema and then refused.
func TestTheVerbsAreDark(t *testing.T) {
	t.Parallel()
	var out, errw bytes.Buffer
	if rc := run(t.Context(), []string{"verbs-live"}, fixed, &out, &errw); rc != exitOK || out.String() != "dark\n" {
		t.Errorf("verbs-live exited %d printing %q, want 0 and dark", rc, out.String())
	}
	for _, c := range []struct {
		args []string
		rc   int
	}{
		{[]string{"verb"}, exitUsage},
		{[]string{"verb", "frobnicate"}, exitUsage},
		{[]string{"verb", "push", "--repo", "o/r"}, exitUsage},
		{[]string{"verb", "push", "--repo", "o/r", "--branch", "b", "--bogus", "x"}, exitUsage},
		{[]string{"verb", "push", "--repo", "o/r", "--branch", "b"}, exitFailed},
	} {
		out.Reset()
		errw.Reset()
		if rc := run(t.Context(), c.args, fixed, &out, &errw); rc != c.rc {
			t.Errorf("%v exited %d, want %d: %s", c.args, rc, c.rc, errw.String())
		}
	}
	if !strings.Contains(errw.String(), "dark") {
		t.Errorf("a well-formed verb call is not refused as dark: %q", errw.String())
	}
}

// kickoff runs the kickoff publish in dir under scope.
func kickoff(t *testing.T, dir, scope string, args ...string) (int, string) {
	t.Helper()
	t.Chdir(dir)
	t.Setenv("PLANWRIGHT_WORKER_SCOPE", scope)
	var out, errw bytes.Buffer
	rc := run(t.Context(), append([]string{"kickoff-publish"}, args...), fixed, &out, &errw)
	return rc, errw.String()
}

// The core's kickoff publish, the shell original's port while the verbs are
// dark, refuses what the shell original refuses with the same message.
func TestTheKickoffPublishRefusesAsTheShellOriginal(t *testing.T) {
	hermeticGit(t)
	long := strings.Repeat("a", 65)
	notRepo := t.TempDir()
	for _, c := range []struct {
		args []string
		want string
	}{
		{nil, "kickoff-spec-push: usage: kickoff-spec-push.sh <spec>"},
		{[]string{"a", "b"}, "kickoff-spec-push: usage: kickoff-spec-push.sh <spec>"},
		{[]string{"Bad"}, "kickoff-spec-push: 'Bad' is not a spec name (lowercase letters, digits and hyphens)"},
		{[]string{"-x"}, "kickoff-spec-push: '-x' is not a spec name"},
		{[]string{"a_b"}, "kickoff-spec-push: 'a_b' is not a spec name"},
		{[]string{""}, "kickoff-spec-push: '' is not a spec name"},
		{[]string{long}, "kickoff-spec-push: '" + long + "' is longer than 64 characters"},
		{[]string{"flight"}, "kickoff-spec-push: 'flight' is the flight namespace, not a spec"},
		{[]string{"demo"}, "kickoff-spec-push: HEAD is detached; check out planwright/demo/spec"},
	} {
		rc, errs := kickoff(t, notRepo, "", c.args...)
		if rc != exitFailed || !strings.HasPrefix(errs, c.want) {
			t.Errorf("%q exited %d printing %q, want 1 and %q", c.args, rc, errs, c.want)
		}
	}
}

func TestTheKickoffPublishHoldsTheBranchAndScope(t *testing.T) {
	hermeticGit(t)
	for _, c := range []struct {
		branch, scope, want string
	}{
		{"main", "", "this checkout is on 'main', not planwright/demo/spec or planwright/demo/amendment-<n>; run as"},
		{"planwright/demo/amendment-x", "", "this checkout is on 'planwright/demo/amendment-x', not planwright/demo/spec or planwright/demo/amendment-<n> (digits only)"},
		{"planwright/demo/spec", "flight-1", "this session is not the kickoff for demo (launch scope 'flight-1')"},
		{"planwright/demo/spec", "kickoff-demo-ax", "this session is not the kickoff for demo"},
		{"planwright/demo/spec", "kickoff-demo-a1-B", "this session is not the kickoff for demo"},
		{"planwright/demo/amendment-3", "kickoff-demo-a2", "amendment 2's kickoff for demo pushes only planwright/demo/amendment-2"},
	} {
		dir, origin := pair(t, c.branch)
		rc, errs := kickoff(t, dir, c.scope, "demo")
		if rc != exitFailed || !strings.Contains(errs, c.want) {
			t.Errorf("%s under %q exited %d printing %q, want 1 and %q", c.branch, c.scope, rc, errs, c.want)
		}
		if onOrigin(t, origin, "refs/heads/"+c.branch) {
			t.Errorf("%s under %q reached the remote", c.branch, c.scope)
		}
	}
}

// The publish's git environment carries no variable that points git at
// other configuration, a numbered GIT_CONFIG pair included.
func TestTheKickoffGitEnvironmentDropsConfigVariables(t *testing.T) {
	for _, k := range []string{"GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GIT_CONFIG_KEY_12", "GIT_DIR"} {
		t.Setenv(k, "x")
	}
	for _, kv := range gitEnv() {
		if k, _, _ := strings.Cut(kv, "="); strings.HasPrefix(k, "GIT_CONFIG_KEY_") || strings.HasPrefix(k, "GIT_CONFIG_VALUE_") || k == "GIT_CONFIG_COUNT" || k == "GIT_DIR" {
			t.Errorf("the publish's environment carries %s", k)
		}
	}
}

// The operator's home is the user database's entry for the account, never
// $HOME: with no entry, or an empty one, there is none, and the publish
// refuses naming the user database rather than any setting.
func TestTheOperatorsHomeIsTheUserDatabases(t *testing.T) {
	t.Setenv("HOME", "/call/home")
	if got, err := homeOf(func(string) (*user.User, error) { return nil, errors.New("no entry") }); got != "" || err == nil {
		t.Errorf("no entry gave the home %q, %v", got, err)
	}
	if got, err := homeOf(func(string) (*user.User, error) { return &user.User{}, nil }); got != "" || err == nil {
		t.Errorf("an entry with no home gave %q, %v", got, err)
	}
	asked := ""
	if got, err := homeOf(func(uid string) (*user.User, error) {
		asked = uid
		return &user.User{HomeDir: "/home/op"}, nil
	}); got != "/home/op" || err != nil {
		t.Errorf("the entry's home read as %q, %v", got, err)
	}
	if want := strconv.Itoa(os.Getuid()); asked != want {
		t.Errorf("the database was asked for uid %q, want the account's %q", asked, want)
	}

	home := forgeWorld(t)
	dir, origin := pair(t, "planwright/demo/spec")
	onForge(t, home, dir, origin, forgeURL)
	operatorHome = func() (string, error) { return "", errors.New("no entry") }
	rc, errs := kickoff(t, dir, "", "demo")
	if rc == exitOK || !strings.Contains(errs, "user database") {
		t.Errorf("a publish with no home in the user database: %d, %s", rc, errs)
	}
}

// A spec branch with no commit yet is refused as having none to publish,
// not as a branch git cannot read.
func TestTheKickoffPublishRefusesABranchWithNoCommit(t *testing.T) {
	home := forgeWorld(t)
	dir, origin := pair(t, "main")
	onForge(t, home, dir, origin, forgeURL)
	gitT(t, dir, "checkout", "-q", "--orphan", "planwright/demo/spec")
	rc, errs := kickoff(t, dir, "", "demo")
	if want := "kickoff-spec-push: the branch planwright/demo/spec has no commit to publish\n"; rc != exitFailed || errs != want {
		t.Errorf("exited %d printing %q, want 1 and %q", rc, errs, want)
	}
}

// A push URL holding a space is one URL, so the publish pushes to it.
func TestTheKickoffPublishPushesToAURLWithASpace(t *testing.T) {
	home := forgeWorld(t)
	dir, _ := pair(t, "planwright/demo/spec")
	spaced := filepath.Join(t.TempDir(), "my origin.git")
	gitT(t, dir, "init", "-q", "--bare", spaced)
	onForge(t, home, dir, spaced, forgeURL)
	if rc, errs := kickoff(t, dir, "", "demo"); rc != exitOK {
		t.Fatalf("exited %d: %s", rc, errs)
	}
	if !onOrigin(t, spaced, "refs/heads/planwright/demo/spec") {
		t.Error("the publish did not reach the remote")
	}
}

const forgeURL = "https://github.com/acme/widgets.git"

// forgeWorld is a hermetic git whose user file is the operator's own, and a
// call environment carrying nothing that redirects a push.
func forgeWorld(t *testing.T) string {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", "")
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	// A variable the transport check refuses is unset, not blanked: set but
	// empty, it still refuses.
	for _, kv := range os.Environ() {
		k, _, _ := strings.Cut(kv, "=")
		if k != "GIT_CONFIG_NOSYSTEM" && (strings.HasPrefix(k, "GIT_") || push.RedirectingVar(k)) {
			t.Setenv(k, "")
			if err := os.Unsetenv(k); err != nil {
				t.Fatal(err)
			}
		}
	}
	was, wasCheck := operatorHome, selfCheck
	operatorHome = func() (string, error) { return home, nil }
	bin := compile(t, "")
	selfCheck = func() ([]string, error) { return []string{bin, "pre-push-check"}, nil }
	t.Cleanup(func() { operatorHome, selfCheck = was, wasCheck })
	return home
}

// onForge names the forge repository as dir's origin, which the operator's
// own file rewrites to the local bare origin.
func onForge(t *testing.T, home, dir, origin, remote string) {
	t.Helper()
	gitT(t, dir, "remote", "set-url", "origin", remote)
	rewrite := "[url \"" + origin + "\"]\n\tinsteadOf = " + remote + "\n"
	if err := os.WriteFile(filepath.Join(home, ".gitconfig"), []byte(rewrite), 0o600); err != nil {
		t.Fatal(err)
	}
}

// The kickoff publish holds its remote as the push verb does: the call
// redirects nothing, and origin is a repository on the forge's host.
func TestTheKickoffPublishHoldsTheRemote(t *testing.T) {
	const local, inRepo = "", "repo"
	for _, c := range []struct {
		name, want, remote, rewrite, envKey, envValue string
		pushURL                                       bool
	}{
		{name: "a local path", want: "is not a repository on github.com", remote: local},
		{name: "another host", want: "is not a repository on github.com", remote: "https://example.com/acme/widgets.git"},
		{name: "not owner/name", want: "is not a repository on github.com", remote: "https://github.com/acme/widgets/extra.git"},
		{name: "an ssh command from the call", want: "GIT_SSH_COMMAND", remote: forgeURL, envKey: "GIT_SSH_COMMAND", envValue: "ssh -v"},
		{name: "a proxy from the call", want: "HTTPS_PROXY", remote: forgeURL, envKey: "HTTPS_PROXY", envValue: "http://proxy.invalid:3128"},
		{name: "a rewrite in the repository", want: "url.", remote: forgeURL, rewrite: inRepo},
		{name: "a push URL in the repository", want: "remote.origin.pushurl", remote: forgeURL, pushURL: true},
	} {
		t.Run(c.name, func(t *testing.T) {
			home := forgeWorld(t)
			dir, origin := pair(t, "planwright/demo/spec")
			switch {
			case c.rewrite == inRepo:
				gitT(t, dir, "remote", "set-url", "origin", c.remote)
				gitT(t, dir, "config", "url."+origin+".insteadOf", c.remote)
			case c.remote != local:
				onForge(t, home, dir, origin, c.remote)
			}
			if c.envKey != "" {
				t.Setenv(c.envKey, c.envValue)
			}
			if c.pushURL {
				gitT(t, dir, "config", "remote.origin.pushurl", origin)
			}
			rc, errs := kickoff(t, dir, "", "demo")
			if rc != exitFailed || !strings.HasPrefix(errs, "kickoff-spec-push: ") || !strings.Contains(errs, c.want) {
				t.Errorf("exited %d printing %q, want 1 and %q", rc, errs, c.want)
			}
			if onOrigin(t, origin, "refs/heads/planwright/demo/spec") {
				t.Error("the push reached the remote")
			}
		})
	}
}

func TestTheKickoffPublishPushesTheSpecBranch(t *testing.T) {
	home := forgeWorld(t)
	for _, c := range []struct{ branch, scope string }{
		{"planwright/demo/spec", ""},
		{"planwright/demo/spec", "kickoff-demo"},
		{"planwright/demo/amendment-3", "kickoff-demo-a3"},
		{"planwright/demo/amendment-3", "kickoff-demo-a3b"},
		{"planwright/demo/amendment-3", "kickoff-demo-a3-r2"},
	} {
		dir, origin := pair(t, c.branch)
		onForge(t, home, dir, origin, forgeURL)
		// An origin push mapping is not followed: the refspec is full.
		gitT(t, dir, "config", "remote.origin.push", "refs/heads/planwright/demo/amendment-3:refs/heads/planwright/demo/spec")
		rc, errs := kickoff(t, dir, c.scope, "demo")
		if rc != exitOK {
			t.Errorf("%s under %q exited %d: %s", c.branch, c.scope, rc, errs)
			continue
		}
		if !onOrigin(t, origin, "refs/heads/"+c.branch) {
			t.Errorf("%s under %q did not reach the remote", c.branch, c.scope)
		}
		// The push writes nothing to the configuration its worktrees share.
		upstream := exec.CommandContext(t.Context(), "git", "config", "--local", "--get", "branch."+c.branch+".remote")
		upstream.Dir = dir
		if out, err := upstream.Output(); err == nil {
			t.Errorf("%s under %q set an upstream: %s", c.branch, c.scope, out)
		}
	}
}

// The publish pushes through the core's own pre-push check, given the push's
// context, the remote and the URL git resolved: one that refuses stops the
// push.
func TestTheKickoffPublishPushesThroughTheCheck(t *testing.T) {
	home := forgeWorld(t)
	scratch := t.TempDir()
	refuse, marker := filepath.Join(scratch, "refuse"), filepath.Join(scratch, "args")
	if err := os.WriteFile(refuse, []byte("#!/bin/sh\nprintf '%s\\n' \"$@\" > "+marker+"\nexit 1\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	selfCheck = func() ([]string, error) { return []string{refuse}, nil }
	dir, origin := pair(t, "planwright/demo/spec")
	onForge(t, home, dir, origin, forgeURL)
	if rc, errs := kickoff(t, dir, "", "demo"); rc == exitOK {
		t.Errorf("a push the check refused passed: %s", errs)
	}
	if onOrigin(t, origin, "refs/heads/planwright/demo/spec") {
		t.Error("a push the check refused reached the remote")
	}
	b, err := os.ReadFile(marker)
	if err != nil {
		t.Fatalf("the check never ran: %v", err)
	}
	args := strings.Split(strings.TrimSuffix(string(b), "\n"), "\n")
	if len(args) != 3 || filepath.Base(args[0]) != "context.json" || args[1] != "origin" || args[2] != origin {
		t.Errorf("the check ran with %q, want the context file, origin and %s", args, origin)
	}
}

// The publish pushes to origin at exactly one URL: two push URLs from the
// operator's own file, trusted as settings, still refuse it.
func TestTheKickoffPublishRefusesSeveralPushURLs(t *testing.T) {
	home := forgeWorld(t)
	dir, origin := pair(t, "planwright/demo/spec")
	onForge(t, home, dir, origin, forgeURL)
	second := filepath.Join(t.TempDir(), "second.git")
	gitT(t, dir, "init", "-q", "--bare", second)
	extra := "[remote \"origin\"]\n\tpushurl = " + origin + "\n\tpushurl = " + second + "\n"
	f, err := os.OpenFile(filepath.Join(home, ".gitconfig"), os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteString(extra); err != nil {
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	rc, errs := kickoff(t, dir, "", "demo")
	if rc != exitFailed || !strings.Contains(errs, "at 2 URLs") {
		t.Errorf("exited %d printing %q, want 1 and the URL count", rc, errs)
	}
	if onOrigin(t, origin, "refs/heads/planwright/demo/spec") || onOrigin(t, second, "refs/heads/planwright/demo/spec") {
		t.Error("the push reached a remote")
	}
}

// The repository's own pre-push hook runs under the caller's locale, C.UTF-8
// when the caller sets none; git's own failure is the publish's status.
func TestTheKickoffPublishKeepsTheCallersLocaleForHooks(t *testing.T) {
	home := forgeWorld(t)
	for _, c := range []struct{ lcAll, lang, want string }{
		{"", "", "C.UTF-8"},
		{"", "en_US.UTF-8", ""},
		{"de_DE.UTF-8", "", "de_DE.UTF-8"},
	} {
		dir, origin := pair(t, "planwright/demo/spec")
		onForge(t, home, dir, origin, forgeURL)
		seen := filepath.Join(t.TempDir(), "seen")
		hook := "#!/bin/sh\nprintf '%s' \"${LC_ALL-}\" >'" + seen + "'\nexit 3\n"
		if err := os.WriteFile(filepath.Join(dir, ".git", "hooks", "pre-push"), []byte(hook), 0o700); err != nil {
			t.Fatal(err)
		}
		t.Setenv("LC_ALL", c.lcAll)
		t.Setenv("LC_CTYPE", "")
		t.Setenv("LANG", c.lang)
		rc, _ := kickoff(t, dir, "", "demo")
		if rc == exitOK {
			t.Errorf("LC_ALL=%q LANG=%q: a push its hook refused passed", c.lcAll, c.lang)
		}
		got, err := os.ReadFile(seen)
		if err != nil {
			t.Fatalf("the hook did not run: %v", err)
		}
		if string(got) != c.want {
			t.Errorf("LC_ALL=%q LANG=%q: the hook saw LC_ALL=%q, want %q", c.lcAll, c.lang, got, c.want)
		}
	}
}
