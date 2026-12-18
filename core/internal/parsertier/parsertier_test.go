package parsertier

import (
	"encoding/json"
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

func judge(t *testing.T, cmd string) *engine.Verdict {
	t.Helper()
	return New(unsandboxed).Judge(row, bash(cmd))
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
	sandboxed := New(func(*call.Session) bool { return true })
	if v := sandboxed.Judge(row, bash("rm -rf /")); v != nil {
		t.Errorf("a sandboxed session's call: %v", v)
	}
	if v := New(unsandboxed).Judge(row, call.Call{Tool: "Read", Input: json.RawMessage(`{"file_path":"/w/x"}`)}); v != nil {
		t.Errorf("a file tool's call: %v", v)
	}
	for name, in := range map[string]string{
		"no command": `{}`, "a command that is no string": `{"command":1}`, "not JSON": `{`, "an empty command": `{"command":""}`,
		"no parse": `{"command":"if then"}`,
	} {
		if v := New(unsandboxed).Judge(row, call.Call{Tool: "Bash", Input: json.RawMessage(in)}); outcome(v) != engine.Ask {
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
	e := engine.New(engine.FloorTier(floor.New()), New(unsandboxed))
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
