package parsertier

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/verb"
)

var row = &call.Session{ID: "s-1", Type: call.HeadlessWorker, Program: "planwright", Branch: "planwright/x/task-7", Worktree: "/w"}

func unsandboxed(*call.Session) bool { return false }

func bash(cmd string) call.Call {
	b, err := json.Marshal(map[string]string{"command": cmd})
	if err != nil {
		panic(err)
	}
	return call.Call{Tool: "Bash", Input: b, Cwd: "/w"}
}

const home = "/home/u"

// asWritten resolves no link, so a test's paths need not exist on the host.
func asWritten(p string) (string, bool) { return p, true }

func newTier(t *testing.T, cfg Config) engine.Tier {
	t.Helper()
	if cfg.Resolve == nil {
		cfg.Resolve = asWritten
	}
	tr, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	return tr
}

func judge(t *testing.T, cmd string) *engine.Verdict {
	t.Helper()
	return newTier(t, Config{Sandboxed: unsandboxed, Home: home}).Judge(row, bash(cmd))
}

func judgeIn(t *testing.T, cwd, cmd string) *engine.Verdict {
	t.Helper()
	c := bash(cmd)
	c.Cwd = cwd
	return newTier(t, Config{Sandboxed: unsandboxed, Home: home}).Judge(row, c)
}

func outcome(v *engine.Verdict) engine.Outcome {
	if v == nil {
		return ""
	}
	return v.Outcome
}

// REQ-D1.8: a word that is not literal after quote removal asks, in a
// command position and in a judged argument.
func TestEveryNonLiteralWordAsks(t *testing.T) {
	for _, cmd := range []string{
		// command position
		`$CMD README.md`, `${CMD} x`, `$(echo cat) x`, "`echo cat` x", `$((1)) x`, `c{at,} x`, `ca* x`, `ca? x`,
		`ca[t] x`, `~/bin/cat x`, `$'cat' x`, `<(cat) x`,
		// a judged argument
		`cat $F`, `cat "$F"`, `cat ${F:-x}`, `cat $(echo x)`, "cat `echo x`", `cat $((1+1))`, `cat {a,b}`, `cat a{1..3}`,
		`cat *.go`, `cat a?`, `cat [ab]`, `cat ~/x`, `cat ~root/x`, `cat <(echo x)`, `cat $'\x41'`, `cat @(a|b)`,
		`grep -e $P f`, `head -n $N f`, `git log --format=$F`, `git show "$REV"`,
		// a redirection target, a here-document and a here-string
		`cat < $F`, `cat <"$F"`, "cat <<EOF\nx\nEOF", "cat <<'EOF'\nx\nEOF", "cat <<-EOF\n\tx\nEOF", `cat <<< x`,
		`cat a > out`, `cat a >> out`, `ls &> out`, `ls > $F`,
		// eval, source, an alias and a function
		`eval ls`, `source x.sh`, `. x.sh`, `alias ls='rm -rf'`, `f() { ls; }; f`, `function f { ls; }`,
		`builtin cat x`, `command cat x`, `exec cat x`, `env cat x`, `xargs cat`,
	} {
		v := judge(t, cmd)
		if outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
}

// REQ-D1.8: the allow-list names each command's permitted options; an option
// it does not name asks, as does a command it does not hold.
func TestAnOptionTheListDoesNotNameAsks(t *testing.T) {
	for _, cmd := range []string{
		`grep -P x f`, `ls --hyperlink=always`, `git log --output=x`, `git diff --ext-diff`, `sort -o out f`,
		`git log -n`, `head -n`, `git --git-dir=x status`, `git -C sub status`, `git -c core.pager=x log`,
		`git status --porcelain=v2`, `cat -n --bogus x`,
		`rm -rf build`, `touch x`, `mkdir d`, `curl https://example.com`, `git branch new`, `git tag v1`, `git remote add o u`,
		`gh pr view --web`, `gh api repos/o/r`, `gh pr`, `git`, `git worktree add x`,
	} {
		v := judge(t, cmd)
		if outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
}

// REQ-D1.8: running a file the session wrote asks: a path to a file, an
// interpreter given one, and every build, test or task runner, which runs
// files the session may have written.
func TestRunningAFileTheSessionWroteAsks(t *testing.T) {
	for _, cmd := range []string{
		`./build.sh`, `scripts/x.sh`, `/w/x.sh`, `bash build.sh`, `sh -c 'ls'`, `python3 x.py`, `node x.js`,
		`go test ./...`, `go run .`, `mise run check`, `make`, `npm test`, `git commit -m x`, `git add x`,
		`lefthook run pre-commit`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
}

// REQ-D1.8: literal allow-list commands are allowed, through quotes,
// escapes, pipes and lists.
func TestLiteralAllowListCommandsAreAllowed(t *testing.T) {
	for _, cmd := range []string{
		`ls -la`, `cat README.md`, `cat 'a b'`, `cat "a b"`, `cat 'a*'`, `cat "a*"`, `cat a\*`, `cat '$F'`,
		`git status --short`, `git status --untracked-files=no`, `git status -u no`, `git log --oneline -n 5`,
		`git log --format=%H -n 1`, `git diff --stat origin/main...HEAD`, `git show --stat HEAD`,
		`grep -n foo a.go | head -n 5`, `grep -rn --include='*.go' foo .`, `grep -r -n foo .`, `grep -e '-x' f`,
		`git rev-parse HEAD && git status -s`, `ls || pwd`, `ls; pwd`, `cat a 2>&1`, `cat a 2>&1 | wc -l`,
		`cat < README.md`, `echo "done"`, `git worktree list --porcelain`, `gh pr view 12 --json state`,
		`gh pr list -R o/r --state open`, `cat -- -n`, "ls\n# a comment\npwd",
	} {
		if v := judge(t, cmd); outcome(v) != engine.Allow {
			t.Errorf("%q: %v, want allow", cmd, v)
		}
	}
}

// REQ-D1.11: on a host with no sandbox an outward act in shell text is
// refused, not parsed; the refusal names the verb that performs it.
func TestAnOutwardActInShellTextIsRefused(t *testing.T) {
	for cmd, want := range map[string]string{
		`git push origin planwright/x/task-7`:  verb.Push,
		`git push`:                             verb.Push,
		`git -C . push origin x`:               verb.Push,
		`git push $REMOTE "$BRANCH"`:           verb.Push,
		`ls && git push origin x`:              verb.Push,
		`gh pr create --title x --body y`:      verb.PRWrite,
		`gh pr edit 12 --add-label x`:          verb.PRWrite,
		`gh pr ready 12`:                       verb.ReadyFlip,
		`gh pr merge 12 --squash`:              verb.MergeAdmit,
		`gh pr review 12 --comment -b x`:       verb.PRReview,
		`gh pr comment 12 --body x`:            verb.Message,
		`gh issue comment 3 --body x`:          verb.Message,
		`gh release create v1.0.0 --notes x`:   verb.ReleaseCreate,
		`gh api -X POST repos/o/r/issues -f x`: "",
		`gh api repos/o/r/labels -f name=x`:    "",
		`gh issue create --title x`:            "",
		`git send-email x.patch`:               "",
	} {
		v := judge(t, cmd)
		if outcome(v) != engine.Deny || v.Class != ClassOutward {
			t.Errorf("%q: %v, want an outward deny", cmd, v)
			continue
		}
		if want != "" && !strings.Contains(v.Reason, "`"+want+"`") {
			t.Errorf("%q: the reason names no %s verb: %s", cmd, want, v.Reason)
		}
	}
	for _, w := range VerbsNamed() {
		if !verb.Known(w) {
			t.Errorf("an outward refusal names %q, which the core has no verb of", w)
		}
		if err := verb.Check(verb.Refuse("parser", verb.ByVerb, w, "outward"), nil); err != nil {
			t.Error(err)
		}
	}
	// A command it cannot read far enough to find the act asks instead.
	if v := judge(t, `git $SUB origin x`); outcome(v) != engine.Ask {
		t.Errorf("a subcommand that is an expansion: %v", v)
	}
}

func TestOnlyAnUnsandboxedShellCallIsJudged(t *testing.T) {
	sandboxed := newTier(t, Config{Sandboxed: func(*call.Session) bool { return true }, Home: home})
	if v := sandboxed.Judge(row, bash("rm -rf /")); v != nil {
		t.Errorf("a sandboxed session's call: %v", v)
	}
	tr := newTier(t, Config{Sandboxed: unsandboxed, Home: home})
	if v := tr.Judge(row, call.Call{Tool: "Read", Input: json.RawMessage(`{"file_path":"/w/x"}`)}); v != nil {
		t.Errorf("a file tool's call: %v", v)
	}
	for name, in := range map[string]string{
		"no command": `{}`, "a command that is no string": `{"command":1}`, "not JSON": `{`, "an empty command": `{"command":""}`,
		"no parse": `{"command":"if then"}`,
	} {
		if v := tr.Judge(row, call.Call{Tool: "Bash", Input: json.RawMessage(in)}); outcome(v) != engine.Ask {
			t.Errorf("%s: %v", name, v)
		}
	}
	// A shell construct the tier does not read asks.
	for _, cmd := range []string{
		`(ls)`, `{ ls; }`, `ls &`, `! ls`, `if true; then ls; fi`, `for f in a; do cat a; done`, `while true; do ls; done`,
		`case x in x) ls;; esac`, `[[ -f x ]]`, `(( 1 ))`, `FOO=1 ls`, `export X=1`, `X=1`, `declare -x X=1`, `time ls`,
		`coproc ls`, `ls |& cat`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
}

// The floor stays first: a floor act is denied with the parser tier behind
// it, and an ordinary read passes to the parser tier's allow.
func TestTheFloorStillDecidesFirst(t *testing.T) {
	e := engine.New(engine.FloorTier(floor.New()), newTier(t, Config{Sandboxed: unsandboxed, Home: home}))
	if d := e.Decide(row, bash("git push --force origin main")); d.Outcome != engine.Deny || d.Tier != engine.TierFloor {
		t.Errorf("a forced push to main: %+v", d)
	}
	if d := e.Decide(row, bash("cat README.md")); d.Outcome != engine.Allow || d.Tier != engine.TierParser {
		t.Errorf("a read: %+v", d)
	}
	// A read of a forge credential source is not ordinary reading: with no
	// sandbox to hide it, the tier does not allow it.
	for _, cmd := range []string{
		"cat /home/u/.ssh/id_ed25519", "cat /home/u/.config/gh/hosts.yml", "grep -r token /home/u/.config/gh",
		"cat /home/u/.git-credentials", "cat /home/u/.netrc", "cat /proc/self/environ", "cat /proc/1/environ",
		"head -n 1 ../../.ssh/id_rsa",
	} {
		if d := e.Decide(row, bash(cmd)); d.Outcome == engine.Allow {
			t.Errorf("%q: %+v", cmd, d)
		}
	}
}

func TestTheAllowListParses(t *testing.T) {
	if len(allowList()) == 0 {
		t.Fatal("the committed allow-list is empty")
	}
	for name, text := range map[string]string{
		"no tab": "cat -n\n", "a fourth column": "cat\t-\t-n\tx\n", "an option with no dash": "cat\t-\tn\n",
		"a bad command": "c$t\t-\t\n", "a bad subcommand": "git\tst$tus\t\n", "a blank option": "cat\t-\t-n  -b\n",
		"a duplicate": "cat\t-\t-n\ncat\t-\t-b\n",
	} {
		if _, err := parseAllow(text); err == nil {
			t.Errorf("%s was read", name)
		}
	}
}

func TestTheTierRefusesAConfigurationItCannotPlace(t *testing.T) {
	for name, cfg := range map[string]Config{
		"no sandbox reading":        {Home: home},
		"no home":                   {Sandboxed: unsandboxed},
		"a relative home":           {Sandboxed: unsandboxed, Home: "home/u"},
		"a moved directory unknown": {Sandboxed: unsandboxed, Home: home, ConfigEnv: map[string]string{"HOME": "/x"}},
		"a relative moved directory": {Sandboxed: unsandboxed, Home: home,
			ConfigEnv: map[string]string{"GH_CONFIG_DIR": "gh"}},
		"an unclean home":        {Sandboxed: unsandboxed, Home: "/home/u/"},
		"a home with a dot part": {Sandboxed: unsandboxed, Home: "/home/./u"},
	} {
		if _, err := New(cfg); err == nil {
			t.Errorf("%s: a tier was built", name)
		}
	}
}

// An option git takes an optional value for never takes the next word: that
// word is judged on its own, as an option or an operand.
func TestAnOptionalValueIsNeverTheNextWord(t *testing.T) {
	for _, cmd := range []string{
		`git diff -U --output=/p`, `git diff --unified --output=/p`, `git show --format --output=/p`,
		`git log --pretty --output=/p`, `git status -u --output=/p`, `git status --untracked-files --output=/p`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
	for _, cmd := range []string{
		`git diff -U5`, `git diff --unified=5`, `git diff -U`, `git show --format=%H`, `git log --pretty=oneline`,
		`git status -uno`, `git status --untracked-files=no`, `git status -u no`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Allow {
			t.Errorf("%q: %v, want allow", cmd, v)
		}
	}
}

// uniq's second operand is a file it writes.
func TestUniqIsNotOnTheList(t *testing.T) {
	for _, cmd := range []string{`uniq a /home/u/.bashrc`, `uniq -c a`} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
}

// git compares two files outside any repository on its own: an absolute or
// climbing operand, or any operand from outside the worktree, asks.
func TestAGitOperandOutsideTheWorktreeAsks(t *testing.T) {
	for _, cmd := range []string{
		`git diff /dev/null /home/u/.ssh/id_rsa`, `git diff ../x`, `git log -- ../../etc`, `git show HEAD -- /etc/passwd`,
		`git diff --stat a/../../b`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
	for _, cwd := range []string{"/home/u", "", "/wx"} {
		if v := judgeIn(t, cwd, `git diff a b`); outcome(v) != engine.Ask {
			t.Errorf("git diff a b from %q: %v, want ask", cwd, v)
		}
	}
	for _, cmd := range []string{`git log main..HEAD`, `git diff origin/main...HEAD`, `git diff -- a/b.go`, `git status`} {
		if v := judge(t, cmd); outcome(v) != engine.Allow {
			t.Errorf("%q: %v, want allow", cmd, v)
		}
	}
	if v := judgeIn(t, "/w/sub", `git diff a b`); outcome(v) != engine.Allow {
		t.Errorf("git diff a b from inside the worktree: %v", v)
	}
}

// A read at or under a credential source the sandbox catalog names asks, as
// does a recursive read of a directory holding one.
func TestACredentialSourceReadAsks(t *testing.T) {
	for _, cmd := range []string{
		`cat /home/u/.config/glab-cli/config.yml`, `cat /home/u/.docker/config.json`, `ls /home/u/.ssh`,
		`cat /home/u/.config/github-copilot/hosts.json`, `cat < /home/u/.config/hub`,
		`grep -r token /home/u`, `grep -rn token /home`, `grep -R token /`, `ls -R /home/u/.config`,
		`diff -r /home/u/.config x`, `grep -r -e token /home/u/.config`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
	for _, cmd := range []string{`grep -r token`, `grep -r token .`, `ls -R`, `cat .netrc`, `cat .config/gh/hosts.yml`} {
		if v := judgeIn(t, home, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q from the home: %v, want ask", cmd, v)
		}
	}
	moved := newTier(t, Config{Sandboxed: unsandboxed, Home: home, ConfigEnv: map[string]string{"GH_CONFIG_DIR": "/opt/gh"}})
	if v := moved.Judge(row, bash(`cat /opt/gh/hosts.yml`)); outcome(v) != engine.Ask {
		t.Errorf("a read of the moved gh directory: %v", v)
	}
	for _, cmd := range []string{
		`grep -r token src`, `cat /home/u/notes.txt`, `grep -rn .ssh src`, `ls /home/u`, `grep -e .netrc README.md`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Allow {
			t.Errorf("%q: %v, want allow", cmd, v)
		}
	}
	if v := judgeIn(t, "", `cat README.md`); outcome(v) != engine.Ask {
		t.Errorf("a relative read with no working directory: %v", v)
	}
}

// gh's repository is OWNER/REPO: a host or a URL sends the forge token to
// another server.
func TestGhNamesOnlyARepositoryOnTheForge(t *testing.T) {
	for _, cmd := range []string{
		`gh pr view 1 -R ghe.example.com/o/r`, `gh pr view 1 --repo=ghe.example.com/o/r`, `gh pr list -R o`,
		`gh pr view https://ghe.example.com/o/r/pull/1`, `gh issue view git@ghe.example.com:o/r`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
	for _, cmd := range []string{`gh pr list -R o/r`, `gh pr view 1 --repo=o/r`, `gh pr view feature/x/y`} {
		if v := judge(t, cmd); outcome(v) != engine.Allow {
			t.Errorf("%q: %v, want allow", cmd, v)
		}
	}
}

// An outward act behind a path, a wrapper, a repository option or an
// attached field is still refused.
func TestAWrappedOutwardActIsRefused(t *testing.T) {
	for _, cmd := range []string{
		`/usr/bin/git push`, `env git push`, `env A=1 git push`, `env -u X git push`, `command git push`,
		`timeout 10 git push`, `timeout -s KILL 10 git push`, `xargs git push`, `xargs -n 1 git push`,
		`xargs -I{} git push`, `nice -n 5 gh pr merge 1`, `sudo -u x git push`, `nohup git push`,
		`env timeout 5 git push`, `/usr/local/bin/gh pr merge 1`, `gh pr --repo o/r create`, `gh pr -R o/r merge 1`,
		`gh api -ftitle=x repos/o/r/issues`, `gh api -Fx=1 repos/o/r/issues`,
		`gh api --method=POST x`, `gh api -XPATCH x`, `gh api --field=a=b x`, `gh api --raw-field a=b x`,
		`gh api --input f x`,
		// inside a subshell, a block, a substitution and a later pipe part
		`(git push)`, `{ git push; }`, `echo $(git push)`, "echo `gh pr merge 1`", `ls | (gh pr ready 1)`,
		`cat <(git push)`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Deny || v.Class != ClassOutward {
			t.Errorf("%q: %v, want an outward deny", cmd, v)
		}
	}
	if v := judge(t, `env $X git push`); outcome(v) != engine.Deny {
		t.Errorf("a push behind a word the tier cannot read: %v", v)
	}
	for _, cmd := range []string{`gh api -X $M x`, `gh api $P`, `gh api --method=GET x`} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
}

// Every part of a list or a pipe is judged: an allowed first part does not
// carry the rest.
func TestEveryPartOfAListIsJudged(t *testing.T) {
	for _, cmd := range []string{
		`ls; rm -rf build`, `ls && rm -rf build`, `ls || rm -rf build`, `ls | xargs rm`, `ls && cat a > out`,
		`cat a >&out`, `ls | tee out`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
}

// diff prints a file only one side has in full, so a directory operand holding
// a credential source asks, recursive or not.
func TestDiffOfADirectoryHoldingACredentialAsks(t *testing.T) {
	for _, cmd := range []string{`diff -N /home/u /var/empty`, `diff -N /w /home/u/.docker`, `diff /home/u x`} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
	if v := judge(t, `diff -u a b`); outcome(v) != engine.Allow {
		t.Errorf("a diff of two files in the worktree: %v", v)
	}
}

// gh's --jq reads the process environment, token variables included.
func TestGhJqIsNotOnTheList(t *testing.T) {
	for _, cmd := range []string{`gh pr list --json number --jq env.GH_TOKEN`, `gh pr view 1 --json title --jq .title`} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
}

// A path that reaches a source through /proc, a link, a firmlink or another
// letter case asks too.
func TestACredentialReachedAnotherWayAsks(t *testing.T) {
	for _, cmd := range []string{
		`cat /proc/self/root/home/u/.docker/config.json`, `cat /proc/1/cwd/x`, `cat /proc/self/root/etc/hostname`,
		`cat /dev/fd/3`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
	linked := newTier(t, Config{Sandboxed: unsandboxed, Home: home, Resolve: func(p string) (string, bool) {
		switch {
		case strings.HasPrefix(p, "/w/link"):
			return "/home/u/.config/gh" + strings.TrimPrefix(p, "/w/link"), true
		case strings.HasPrefix(p, "/w/loop"):
			return "", false
		}
		return p, true
	}})
	for _, cmd := range []string{`cat link/hosts.yml`, `cat /w/link/hosts.yml`, `cat loop/x`} {
		if v := linked.Judge(row, bash(cmd)); outcome(v) != engine.Ask {
			t.Errorf("%q through a link: %v, want ask", cmd, v)
		}
	}
	if v := linked.Judge(row, bash(`cat README.md`)); outcome(v) != engine.Allow {
		t.Errorf("a read through no link: %v", v)
	}
	onHost := func(fold bool) tier {
		tr, ok := newTier(t, Config{Sandboxed: unsandboxed, Home: home}).(tier)
		if !ok {
			t.Fatal("the tier is not this package's")
		}
		tr.foldCase = fold
		return tr
	}
	for _, cmd := range []string{`cat /home/u/.Docker/config.json`, `cat /System/Volumes/Data/home/u/.netrc`} {
		if v := onHost(true).Judge(row, bash(cmd)); outcome(v) != engine.Ask {
			t.Errorf("%q on a case-insensitive host: %v, want ask", cmd, v)
		}
	}
	// New sets foldCase from the host it runs on, so this half pins it rather
	// than relying on the test host being case-sensitive.
	if v := onHost(false).Judge(row, bash(`cat /home/u/.Docker/config.json`)); outcome(v) != engine.Allow {
		t.Errorf("another letter case on a case-sensitive host is another file: %v", v)
	}
}

// The tier's own resolver follows a real link on the host.
func TestTheDefaultResolverFollowsALink(t *testing.T) {
	root := t.TempDir()
	h, w := filepath.Join(root, "home"), filepath.Join(root, "w")
	for _, d := range []string{filepath.Join(h, ".config", "gh"), w} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(filepath.Join(h, ".config", "gh"), filepath.Join(w, "link")); err != nil {
		t.Fatal(err)
	}
	tr, err := New(Config{Sandboxed: unsandboxed, Home: h})
	if err != nil {
		t.Fatal(err)
	}
	r := &call.Session{ID: "s-1", Type: call.HeadlessWorker, Worktree: w}
	c := bash(`cat link/hosts.yml`)
	c.Cwd = w
	if v := tr.Judge(r, c); outcome(v) != engine.Ask {
		t.Errorf("a read through a real link: %v", v)
	}
	c = bash(`cat notes/plain.txt`)
	c.Cwd = w
	if v := tr.Judge(r, c); outcome(v) != engine.Allow {
		t.Errorf("a read of a path that does not exist yet: %v", v)
	}
}

// A command that never reads its operands needs no directory to place them.
func TestACommandThatReadsNothingNeedsNoDirectory(t *testing.T) {
	for _, cmd := range []string{`echo hello`, `basename a/b`, `dirname a/b`, `pwd`} {
		if v := judgeIn(t, "", cmd); outcome(v) != engine.Allow {
			t.Errorf("%q with no working directory: %v, want allow", cmd, v)
		}
	}
}

// An outward act behind any wrapper spelling, a gh alias, a combined gh api
// flag or a git alias is refused, and a refusal anywhere in the command wins
// over an ask before it.
func TestEverySpellingOfAnOutwardActIsRefused(t *testing.T) {
	for _, cmd := range []string{
		// long wrapper options and command strings
		`timeout --signal KILL 10 git push`, `nice --adjustment 5 git push`, `env --unset X git push`,
		`xargs --max-args 1 git push`, `sudo --user x git push`, `env -S 'git push'`,
		`env --split-string='git push origin x'`, `flock -c 'git push' /tmp/l`, `script -c 'git push' /dev/null`,
		// wrappers each spelled once
		`builtin git push`, `exec git push`, `doas git push`, `stdbuf -oL git push`, `ionice -c 3 git push`,
		`setsid git push`, `/usr/bin/time git push`, `chronic git push`, `taskset -c 0 git push`,
		`taskset 0x1 git push`, `chrt -f 10 git push`, `flock /tmp/l git push`, `unbuffer git push`,
		// gh's spellings
		`gh pr new --title x`, `gh api -iX POST x`, `gh api -if k=v x`, `gh --repo=o/r pr merge 1`, `gh -Ro/r pr merge 1`,
		// git aliases
		`git -c alias.p=push p origin x`, `git -c 'alias.p=!git push' p`,
		// an ask earlier in the command
		`git "$X" log | git push origin x`, `cat $F; git push origin x`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Deny || v.Class != ClassOutward {
			t.Errorf("%q: %v, want an outward deny", cmd, v)
		}
	}
	if v := judge(t, `git -c 'alias.p=!sh x.sh' p`); outcome(v) != engine.Ask {
		t.Errorf("a shell alias the tier cannot read: %v", v)
	}
	if v := judge(t, `env -S $CMD`); outcome(v) != engine.Ask {
		t.Errorf("a command string that is not literal: %v", v)
	}
	if v := judge(t, `echo git push`); outcome(v) != engine.Allow {
		t.Errorf("words that only name a push: %v", v)
	}
}

// A climb after a link leaves from where the link leads, not from the link's
// own directory, so a path that climbs asks.
func TestAClimbAfterALinkAsks(t *testing.T) {
	linked := newTier(t, Config{Sandboxed: unsandboxed, Home: home, Resolve: func(p string) (string, bool) {
		if r, ok := strings.CutPrefix(p, "/w/b"); ok {
			return "/home/u/.docker/buildx" + r, true
		}
		return p, true
	}})
	for _, cmd := range []string{`cat b/../config.json`, `cat /w/b/../config.json`, `diff a b/..`} {
		if v := linked.Judge(row, bash(cmd)); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
}

// On a case-insensitive host the data volume's spelling is folded with the
// rest of the path, and only a whole leading component is dropped.
func TestTheDataVolumeSpellingFoldsWithItsCase(t *testing.T) {
	folded, ok := newTier(t, Config{Sandboxed: unsandboxed, Home: home}).(tier)
	if !ok {
		t.Fatal("the tier is not this package's")
	}
	folded.foldCase = true
	for _, cmd := range []string{`cat /system/volumes/data/home/u/.netrc`, `cat /SYSTEM/Volumes/DATA/home/u/.git-credentials`} {
		if v := folded.Judge(row, bash(cmd)); outcome(v) != engine.Ask {
			t.Errorf("%q on a case-insensitive host: %v, want ask", cmd, v)
		}
	}
	if v := folded.Judge(row, bash(`cat /System/Volumes/Datastore/home/u/.netrc`)); outcome(v) != engine.Allow {
		t.Errorf("a component that only starts with the data volume's name: %v", v)
	}
}

// Under /proc a process's root, working directory, descriptors and
// environment lie at any depth, and a recursive read there or of a directory
// holding /proc reaches them all.
func TestEveryWayIntoAProcessAsks(t *testing.T) {
	for _, cmd := range []string{
		`grep -r -s -c --include=environ GH_TOKEN=ghp_a /proc/self`, `cat /proc/self/task/1/root/home/u/.netrc`,
		`cat /proc/self/environ`, `cat /proc/1/task/1/environ`, `cat /proc/self/task/1/fd/3`, `grep -r token /`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
	if v := judge(t, `cat /proc/self/status`); outcome(v) != engine.Allow {
		t.Errorf("a process's status: %v", v)
	}
}

// A link into /proc meets the same checks where it leads.
func TestALinkIntoAProcessAsks(t *testing.T) {
	linked := newTier(t, Config{Sandboxed: unsandboxed, Home: home, Resolve: func(p string) (string, bool) {
		switch p {
		case "/w/e":
			return "/proc/self/environ", true
		case "/w/r":
			return "/proc/self/root/home/u/.netrc", true
		case "/w/d":
			return "/dev/fd/3", true
		case "/w/p":
			return "/proc/self", true
		case "/w/s":
			return "/proc/self/status", true
		}
		return p, true
	}})
	for _, cmd := range []string{`cat /w/e`, `cat r`, `cat /w/d`, `grep -r x /w/p`} {
		if v := linked.Judge(row, bash(cmd)); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
	if v := linked.Judge(row, bash(`cat /w/s`)); outcome(v) != engine.Allow {
		t.Errorf("a link to a process's status: %v", v)
	}
}

// A recursive read follows links inside the tree it reads, which the tier
// cannot place, so a tree holding a link asks.
func TestARecursiveReadOfATreeHoldingALinkAsks(t *testing.T) {
	linked := newTier(t, Config{Sandboxed: unsandboxed, Home: home, Links: func(p string) bool { return p == "/w/a" }})
	for _, cmd := range []string{`grep -R SECRET a`, `diff -N a e`, `grep -r SECRET /w/a`} {
		if v := linked.Judge(row, bash(cmd)); outcome(v) != engine.Ask {
			t.Errorf("%q: %v, want ask", cmd, v)
		}
	}
	if v := linked.Judge(row, bash(`grep -R SECRET e`)); outcome(v) != engine.Allow {
		t.Errorf("a tree holding no link: %v", v)
	}
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "plain", "d"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(root, "linked"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(root, "plain"), filepath.Join(root, "linked", "l")); err != nil {
		t.Fatal(err)
	}
	switch {
	case !treeLinks(filepath.Join(root, "linked")):
		t.Error("the host walk missed a link in the tree")
	case treeLinks(filepath.Join(root, "plain")):
		t.Error("the host walk found a link in a tree holding none")
	case treeLinks(filepath.Join(root, "absent")):
		t.Error("a tree that does not exist holds no link")
	}
}

// A run of wrappers is read in time that grows with its length, not
// doubling with each wrapper. A test may not time it on the real clock, so
// allocations bound it: twice the wrappers cost about twice as many.
func TestARunOfWrappersIsReadOnce(t *testing.T) {
	tr := newTier(t, Config{Sandboxed: unsandboxed, Home: home})
	allocs := func(n int) float64 {
		c := bash(strings.Repeat("nice env ", n/2) + "git status")
		return testing.AllocsPerRun(3, func() {
			if v := tr.Judge(row, c); outcome(v) == engine.Deny {
				t.Fatalf("%d wrappers of a status: %v", n, v)
			}
		})
	}
	if short, long := allocs(8), allocs(16); long > 4*short {
		t.Errorf("16 wrappers cost %.0f allocations against %.0f for 8", long, short)
	}
}

// The spellings a later review found are refused too: a command-string
// option clustered with others, a shell's command string, an alias led by a
// global option or reached through another alias, and gh's other create
// aliases.
func TestTheReviewsOutwardSpellingsAreRefused(t *testing.T) {
	for _, cmd := range []string{
		`env -iS 'git push'`, `script -qc 'git push' /dev/null`, `flock -xc 'git push' /tmp/l`,
		`bash -c 'git push'`, `sh -c 'gh pr merge 1'`, `zsh -c 'git push origin x'`,
		`git -c 'alias.p=--no-pager push' p`, `git -c alias.a=push -c alias.b=a b`,
		`gh issue new --title x`, `gh release new v1`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Deny || v.Class != ClassOutward {
			t.Errorf("%q: %v, want an outward deny", cmd, v)
		}
	}
	if v := judge(t, `git -c alias.a=b -c alias.b=a a`); outcome(v) == engine.Allow {
		t.Errorf("an alias loop: %v", v)
	}
}

// A shell's -c is a flag: the command string is the first operand after the
// options, wherever the c sits in a cluster.
func TestAShellsCommandStringIsItsFirstOperand(t *testing.T) {
	for _, cmd := range []string{
		`sh -ce 'git push'`, `bash -cx 'git push'`, `bash -c -e 'git push'`, `bash -c -- 'git push'`,
		`bash -eo pipefail -c 'git push'`, `bash -O extglob -c 'gh pr merge 1'`, `zsh -xc 'git push' name`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Deny || v.Class != ClassOutward {
			t.Errorf("%q: %v, want an outward deny", cmd, v)
		}
	}
	if v := judge(t, `bash -c "$cmd"`); outcome(v) == engine.Allow {
		t.Errorf("a command string the tier cannot read: %v", v)
	}
}

// git's --attr-source takes the next word, which is then not the subcommand.
func TestAnAttrSourceValueIsNoSubcommand(t *testing.T) {
	for _, cmd := range []string{`git --attr-source HEAD push`, `git -c 'alias.p=--attr-source HEAD push' p`} {
		if v := judge(t, cmd); outcome(v) != engine.Deny || v.Class != ClassOutward {
			t.Errorf("%q: %v, want an outward deny", cmd, v)
		}
	}
}

// A wrapper name that is only the value of an outer wrapper's option still
// leaves the outer wrapper's command string read.
func TestAnOuterWrappersCommandStringIsReadPastAnInnerName(t *testing.T) {
	for _, cmd := range []string{
		`env -u nice -S 'git push'`, `flock nice -c 'git push'`, `script time -c 'git push'`,
		`bash --rcfile nice -c 'git push'`,
	} {
		if v := judge(t, cmd); outcome(v) != engine.Deny || v.Class != ClassOutward {
			t.Errorf("%q: %v, want an outward deny", cmd, v)
		}
	}
}
