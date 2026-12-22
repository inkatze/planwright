package policy

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
)

const root = "/opt/planwright"

func shipped(t *testing.T) []byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("..", "..", "..", "config", "routine-classes.json"))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func load(t *testing.T, b []byte) *Policy {
	t.Helper()
	p, err := Parse(b, root)
	if err != nil {
		t.Fatal(err)
	}
	if err := p.Validate(floor.New()); err != nil {
		t.Fatal(err)
	}
	return p
}

var row = &call.Session{
	ID: "w", Type: call.HeadlessWorker, Program: "alpha", Repo: "acme/widgets", PR: "7",
	Branch: "planwright/alpha/task-1", Worktree: "/work/tree", Scratch: "/tmp/scratch-w",
}

func input(fields map[string]string) json.RawMessage {
	in, err := json.Marshal(fields)
	if err != nil {
		panic(err)
	}
	return in
}

func bash(cmd string) call.Call {
	return call.Call{Tool: "Bash", Input: input(map[string]string{"command": cmd}), Cwd: "/work/tree"}
}

func write(tool, path, landed string) call.Call {
	in := input(map[string]string{"file_path": path, "content": "x"})
	c := call.Call{Tool: tool, Input: in, Cwd: "/work/tree", Paths: map[string]string{}}
	if landed != "" {
		c.Paths[path] = landed
	}
	return c
}

func reply(posters ...string) call.Call {
	c := bash(root + "/libexec/planwright verb thread-reply --repo acme/widgets --pr 7 --thread PRRT_1 --body-file body.md")
	c.Posters = posters
	return c
}

// REQ-E1.1: each routine class allows its calls with no model turn, and its
// near misses are not allowed.
func TestEachRoutineClassAndItsNearMisses(t *testing.T) {
	p := load(t, shipped(t))
	elsewhere := bash("mise run test")
	elsewhere.Cwd = "/somewhere/else"
	twoCommands := call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":"rm -rf /work/tree","command":"git status"}`), Cwd: "/work/tree"}
	foldedTwice := call.Call{Tool: "Bash", Input: json.RawMessage(`{"Command":"rm -rf /work/tree","command":"git status"}`), Cwd: "/work/tree"}
	for class, cases := range map[string]struct{ allow, miss []call.Call }{
		"read-only-git": {
			allow: []call.Call{bash("git status --short"), bash("git log --oneline -n 5"), bash("git diff --stat origin/main...HEAD"),
				bash("git log --format=%H -n1 -- core"), bash("git rev-parse HEAD && git status"), bash(`git log --grep 'fix: a thing'`)},
			miss: []call.Call{bash("git log --output=/etc/motd"), bash("git branch -D topic"), bash("git status; rm -rf /tmp/x"),
				bash("git -c core.pager=less log"), bash("git log $(cat evil)"), bash("git status > out.txt"),
				bash("git log *"), bash("FOO=1 git status"), bash("git status &"), bash("! git status"),
				bash("git status || rm -rf /tmp/x"), bash("git log | sh"), bash("git log ~"), bash(`git log "$HOME"`),
				bash("git log -n"), bash("git status; git log"), bash("git status;"), bash("git status && git log;"), twoCommands, foldedTwice, bash("git status\nrm -rf /tmp/x"), bash("(git status)")},
		},
		"read-only-gh": {
			allow: []call.Call{bash("gh pr view 12 --json state --jq .state"), bash("gh pr list --state open --limit 5"), bash("gh run view 99 --log-failed")},
			miss:  []call.Call{bash("gh pr merge 12"), bash("gh api repos/acme/widgets"), bash("gh pr view 12 --web"), bash("gh pr list 12")},
		},
		"worktree-writes": {
			allow: []call.Call{write("Write", "/work/tree/a.go", "/work/tree/a.go"), write("Edit", "/tmp/scratch-w/n.md", "/tmp/scratch-w/n.md")},
			miss: []call.Call{write("Write", "/etc/passwd", "/etc/passwd"), write("Write", "/work/tree/.git/config", "/work/tree/.git/config"),
				write("Write", "/work/tree/.GIT/HEAD", "/work/tree/.GIT/HEAD"), write("Write", "/work/tree/sub/.Git/config", "/work/tree/sub/.Git/config"),
				write("Write", "/work/tree/a.go", ""), write("Write", "/work/tree/link", "/home/op/.profile"),
				write("Write", "/work/tree-other/a.go", "/work/tree-other/a.go"), write("Write", "/work/tree/../x", "/work/x")},
		},
		"planwright-records": {
			allow: []call.Call{bash(root + "/scripts/step-record.sh new-run"),
				bash(root + "/scripts/step-record.sh write --run 000001 --point pre-ci --step wire-githooks --outcome passed"),
				bash(root + "/scripts/obs-record.sh --slug skill-drift --scope planwright --text 'a drift'"),
				bash(root + "/libexec/planwright verb record --repo acme/widgets --sha " + strings.Repeat("a", 40) + " --context planwright/review --state success")},
			miss: []call.Call{bash("/elsewhere/scripts/step-record.sh new-run"), bash(root + "/libexec/planwright verb record --repo acme/widgets"),
				bash(root + "/libexec/planwright verb record --repo other/repo --sha " + strings.Repeat("a", 40) + " --context planwright/review --state success"),
				bash(root + "/libexec/planwright verb merge-admit --repo acme/widgets --pr 7")},
		},
		"project-checks": {
			allow: []call.Call{bash("mise run test"), bash("mise run lint")},
			miss:  []call.Call{bash("mise run deploy"), elsewhere, bash("mise run test --force")},
		},
		"bot-thread-replies": {
			allow: []call.Call{reply("cubic-dev-ai[bot]"), reply("copilot-pull-request-reviewer[bot]", "cubic-dev-ai[bot]")},
			// A reply on a thread a person posted in asks.
			miss: []call.Call{reply("octocat", "cubic-dev-ai[bot]"), reply(),
				bash(root + "/libexec/planwright verb thread-reply --repo acme/widgets --pr 8 --thread PRRT_1 --body-file body.md")},
		},
		"operator-questions": {
			allow: []call.Call{{Tool: "AskUserQuestion", Input: json.RawMessage(`{"questions":[]}`)}},
			miss:  []call.Call{{Tool: "WebFetch", Input: json.RawMessage(`{"url":"https://example.com"}`)}},
		},
	} {
		for _, c := range cases.allow {
			if got, ok := p.Match(row, c); !ok || got != class {
				t.Errorf("%s: %s %s matched %q, %v", class, c.Tool, c.Input, got, ok)
			}
		}
		for _, c := range cases.miss {
			if got, ok := p.Match(row, c); ok {
				t.Errorf("%s: the near miss %s %s matched %q", class, c.Tool, c.Input, got)
			}
		}
	}
	if _, ok := p.Match(nil, bash("git status")); ok {
		t.Error("a session with no row matched a routine class")
	}
}

// REQ-E1.1: a valued option given bare never takes an option-led word as its
// value, and git's output and external-command options match nothing, even
// in a git command that checks no word.
func TestAValuedOptionNeverSwallowsAnOption(t *testing.T) {
	p := load(t, shipped(t))
	for _, cmd := range []string{
		"git log --pretty --output=/tmp/x --format=%B -n 1",
		"git log --format --output=/tmp/x -n 1",
		"git log --date --output /tmp/x",
		"git diff -U --output=/tmp/x",
		"git diff --unified --ext-diff",
		"git show --pretty --textconv HEAD",
		"git log -n --output-directory=/tmp/x",
		// Options the class allows, so only the rule on values refuses them.
		"git log --pretty --all",
		"git diff -U --stat",
		"gh pr list --search --draft",
	} {
		if got, ok := p.Match(row, bash(cmd)); ok {
			t.Errorf("%q matched %q", cmd, got)
		}
	}
	for _, cmd := range []string{"git log --pretty oneline", "git log -n 5 --format %H"} {
		if _, ok := p.Match(row, bash(cmd)); !ok {
			t.Errorf("%q did not match", cmd)
		}
	}
	unchecked := load(t, []byte(`{"version":1,"classes":[{"name":"x","commands":[{"argv":["git","log"],"args":"unchecked"}]}]}`))
	for _, cmd := range []string{"git log --output=/tmp/x", "git log --ext-diff", "git log --textconv", "git log --output-directory /tmp/x"} {
		if got, ok := unchecked.Match(row, bash(cmd)); ok {
			t.Errorf("unchecked: %q matched %q", cmd, got)
		}
	}
	for _, opt := range []string{"--output=", "--output-directory=", "--ext-diff", "--textconv"} {
		text := `{"version":1,"classes":[{"name":"x","commands":[{"argv":["git","diff"],"options":["` + opt + `"],"args":"any"}]}]}`
		if _, err := Parse([]byte(text), root); err == nil {
			t.Errorf("a git class allowing %s parsed", opt)
		}
	}
}

// REQ-E1.1: changing the policy data changes the decision, with no code
// change.
func TestThePolicyIsData(t *testing.T) {
	without := load(t, []byte(`{"version":1,"classes":[{"name":"read-only-git","commands":[{"argv":["git","status"],"args":"none"}]}]}`))
	with := load(t, []byte(`{"version":1,"classes":[{"name":"checks","commands":[{"argv":["mise","run","test"],"args":"none"}]}]}`))
	if _, ok := without.Match(row, bash("mise run test")); ok {
		t.Error("a policy without the class matched")
	}
	if got, ok := with.Match(row, bash("mise run test")); !ok || got != "checks" {
		t.Errorf("the policy naming the class matched %q, %v", got, ok)
	}
}

// REQ-E1.1: an entry naming a floor act is rejected at load.
func TestAnEntryNamingAFloorActIsRejected(t *testing.T) {
	for name, text := range map[string]string{
		"a force-push":           `{"version":1,"classes":[{"name":"x","commands":[{"argv":["git","push","--force","origin","main"],"args":"any"}]}]}`,
		"an option that forces":  `{"version":1,"classes":[{"name":"x","commands":[{"argv":["git","push"],"options":["--force"],"args":"any"}]}]}`,
		"a merge":                `{"version":1,"classes":[{"name":"x","commands":[{"argv":["gh","pr","merge"],"args":"any"}]}]}`,
		"a notification":         `{"version":1,"classes":[{"name":"x","tools":["PushNotification"]}]}`,
		"a merge verb":           `{"version":1,"classes":[{"name":"x","verbs":["merge-admit"]}]}`,
		"a message verb":         `{"version":1,"classes":[{"name":"x","verbs":["message"]}]}`,
		"a write outside":        `{"version":1,"classes":[{"name":"x","writes":["home"]}]}`,
		"a write tool as a tool": `{"version":1,"classes":[{"name":"x","tools":["Write"]}]}`,
		"a reading of a secret":  `{"version":1,"classes":[{"name":"x","commands":[{"argv":["cat","/home/op/.config/gh/hosts.yml"],"args":"none"}]}]}`,
	} {
		p, err := Parse([]byte(text), root)
		if err == nil {
			err = p.Validate(floor.New())
		}
		if err == nil {
			t.Errorf("%s: the policy loaded", name)
		}
	}
	for name, text := range map[string]string{
		"unknown field":   `{"version":1,"classes":[{"name":"x","sudo":true}]}`,
		"no name":         `{"version":1,"classes":[{"tools":["Read"]}]}`,
		"two of a name":   `{"version":1,"classes":[{"name":"x","tools":["Read"]},{"name":"x","tools":["Grep"]}]}`,
		"a version":       `{"version":2,"classes":[]}`,
		"not json":        `{`,
		"an args value":   `{"version":1,"classes":[{"name":"x","commands":[{"argv":["ls"],"args":"some"}]}]}`,
		"an empty argv":   `{"version":1,"classes":[{"name":"x","commands":[{"argv":[],"args":"any"}]}]}`,
		"trailing value":  `{"version":1,"classes":[]} {"version":1,"classes":[]}`,
		"an empty class":  `{"version":1,"classes":[{"name":"x"}]}`,
		"a bare option":   `{"version":1,"classes":[{"name":"x","commands":[{"argv":["ls"],"options":["merge"],"args":"none"}]}]}`,
		"a within value":  `{"version":1,"classes":[{"name":"x","commands":[{"argv":["ls"],"args":"none","within":"home"}]}]}`,
		"an unknown verb": `{"version":1,"classes":[{"name":"x","verbs":["frobnicate"]}]}`,
	} {
		if _, err := Parse([]byte(text), root); err == nil {
			t.Errorf("%s: parsed", name)
		}
	}
}

// keeper is a store's record of the last policy that loaded.
type keeper struct{ digest, body string }

func (k *keeper) LastPolicy(context.Context) (digest, body string, err error) {
	return k.digest, k.body, nil
}
func (k *keeper) KeepPolicy(_ context.Context, digest, body string) error {
	k.digest, k.body = digest, body
	return nil
}

// REQ-E1.1: a failed load keeps the previous policy.
func TestAFailedLoadKeepsThePreviousPolicy(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "routine-classes.json")
	k := &keeper{}
	good := `{"version":1,"classes":[{"name":"checks","commands":[{"argv":["mise","run","test"],"args":"none"}]}]}`
	if err := os.WriteFile(file, []byte(good), 0o600); err != nil {
		t.Fatal(err)
	}
	p, err := Load(t.Context(), floor.New(), k, root, file)
	if err != nil {
		t.Fatal(err)
	}
	if k.body != "" {
		t.Error("loading wrote the policy, which waits for Keep")
	}
	if err := p.Keep(t.Context(), k); err != nil {
		t.Fatal(err)
	}
	if _, ok := p.Match(row, bash("mise run test")); !ok || k.body != good {
		t.Fatal("the good policy did not load, or was not kept")
	}
	for name, bad := range map[string]string{
		"a floor act": `{"version":1,"classes":[{"name":"x","tools":["PushNotification"]}]}`,
		"not json":    `{"version":`,
	} {
		if err := os.WriteFile(file, []byte(bad), 0o600); err != nil {
			t.Fatal(err)
		}
		p, err := Load(t.Context(), floor.New(), k, root, file)
		if err == nil || p == nil {
			t.Fatalf("%s: loaded %v, %v", name, p, err)
		}
		if _, ok := p.Match(row, bash("mise run test")); !ok {
			t.Errorf("%s: the previous policy was not kept", name)
		}
		if err := p.Keep(t.Context(), k); err != nil || k.body != good {
			t.Errorf("%s: the bad policy replaced the kept one", name)
		}
	}
	if err := os.Remove(file); err != nil {
		t.Fatal(err)
	}
	if p, err := Load(t.Context(), floor.New(), k, root, file); err == nil || p == nil {
		t.Errorf("a missing file: %v, %v", p, err)
	}
	if p, err := Load(t.Context(), floor.New(), &keeper{}, root, file); !errors.Is(err, os.ErrNotExist) || p == nil || len(p.Classes) != 0 {
		t.Errorf("no file and nothing kept: %+v, %v", p, err)
	}
}

// The operator's file replaces the shipped one whole.
func TestTheOperatorsFileReplacesTheShippedOne(t *testing.T) {
	home := t.TempDir()
	if got := File(root, home); got != filepath.Join(root, "config", "routine-classes.json") {
		t.Errorf("with no operator file: %s", got)
	}
	own := filepath.Join(home, "routine-classes.json")
	if err := os.WriteFile(own, []byte(`{"version":1,"classes":[]}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := File(root, home); got != own {
		t.Errorf("with an operator file: %s", got)
	}
}

// The policy's digest is its text's alone: two installs reading the same file
// keep it once, and judge the engine by one version.
func TestThePolicyDigestIgnoresTheInstallRoot(t *testing.T) {
	file := filepath.Join(t.TempDir(), "routine-classes.json")
	if err := os.WriteFile(file, shipped(t), 0o600); err != nil {
		t.Fatal(err)
	}
	k := &counting{}
	a, err := Load(t.Context(), floor.New(), k, "/opt/planwright-a", file)
	if err != nil {
		t.Fatal(err)
	}
	if err := a.Keep(t.Context(), k); err != nil {
		t.Fatal(err)
	}
	b, err := Load(t.Context(), floor.New(), k, "/opt/planwright-b", file)
	if err != nil {
		t.Fatal(err)
	}
	if err := errors.Join(a.Keep(t.Context(), k), b.Keep(t.Context(), k)); err != nil {
		t.Fatal(err)
	}
	if a.Digest != b.Digest || k.kept != 1 {
		t.Errorf("digests %s and %s, kept %d times", a.Digest, b.Digest, k.kept)
	}
	if _, ok := b.Match(row, bash("/opt/planwright-b/scripts/step-record.sh new-run")); !ok {
		t.Error("the policy kept under another root is not read against this one")
	}
}

// A policy the store would not take is reported, and still kept by a later
// Keep.
func TestAPolicyNotKeptIsReportedAndKeptLater(t *testing.T) {
	file := filepath.Join(t.TempDir(), "routine-classes.json")
	if err := os.WriteFile(file, shipped(t), 0o600); err != nil {
		t.Fatal(err)
	}
	k := &refusing{err: errors.New("the store is busy")}
	p, err := Load(t.Context(), floor.New(), k, root, file)
	if err != nil {
		t.Fatal(err)
	}
	if err := p.Keep(t.Context(), k); !errors.Is(err, k.err) {
		t.Errorf("a refused write returned %v", err)
	}
	k.err = nil
	if err := p.Keep(t.Context(), k); err != nil || k.digest != p.Digest {
		t.Errorf("the second try kept %q, %v", k.digest, err)
	}
}

// refusing is a store that fails to take a policy while err is set.
type refusing struct {
	keeper
	err error
}

func (k *refusing) KeepPolicy(ctx context.Context, digest, body string) error {
	if k.err != nil {
		return k.err
	}
	return k.keeper.KeepPolicy(ctx, digest, body)
}

type counting struct {
	keeper
	kept int
}

func (k *counting) KeepPolicy(ctx context.Context, digest, body string) error {
	k.kept++
	return k.keeper.KeepPolicy(ctx, digest, body)
}
