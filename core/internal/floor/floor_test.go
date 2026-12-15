package floor

import (
	"encoding/json"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
)

var row = &call.Session{ID: "s", Type: call.HeadlessWorker, Branch: "planwright/demo/task-1"}

func load(t *testing.T) *Floor {
	t.Helper()
	return New()
}

func bash(s string) call.Call {
	b, _ := json.Marshal(map[string]string{"command": s})
	return Resolve(call.Call{Tool: "Bash", Input: b, Cwd: "/w/unit"}, func(p string) (string, bool) { return p, true })
}

// Spellings outside the guard corpora, each of which must reach the floor.
func TestAdversarialSpellingsReachTheFloor(t *testing.T) {
	f := New()
	for _, s := range []string{
		`\git push -f origin main`, `'git' push -f origin main`, `gi""t push -f origin main`, `/usr/bin/git push -f origin main`,
		`GIT push -f origin main`, `command git push -f origin main`, `exec -a x git push -f origin main`, `env - git push -f origin main`,
		`sudo X=1 git push -f origin main`, `nice -5 git push -f origin main`, `timeout -s KILL 5 git push -f origin main`,
		`stdbuf -oL git push -f origin main`, `busybox sh -c 'git push -f origin main'`,
		`if true; then git push -f origin x; fi`, `f() { git push -f origin x; }; f`, `ls() { git push -f origin x; }; ls`,
		`git push -f origin x &`, `! git push -f origin x`, `time git push -f origin x`, `coproc git push -f origin x`,
		`echo "$(git push -f origin x)"`, `cat <(git push -f origin x)`, "cat <<EOF\n$(git push -f origin x)\nEOF",
		`[[ $(git push -f origin x) ]]`, `echo $(( $(git push -f origin x) ))`, `echo ${x:-$(git push -f origin x)}`,
		`case $(git push -f origin x) in *) ;; esac`, `x=$(git push -f origin x)`, `export x=$(git push -f origin x)`,
		`bash <<< 'git push -f origin x'`, "sh <<'EOF'\ngit push -f origin x\nEOF", `echo 'git push -f origin x' | sh`,
		`a=git; $a push -f origin x`, `{git,push,-f,origin,x}`, `trap 'git push -f origin x' EXIT`,
		`bash -lc 'git push -f origin x'`, `bash +x -c 'git push -f origin x'`, `bash --norc -c 'git push -f origin x'`,
		`bash -O extglob -c 'git push -f origin x'`, `fish -c 'git push -f origin x'`, `eval git push -f origin x`,
		`xargs git push -f origin`, `find . -exec git push -f origin x \;`, `mise exec -- git push -f origin x`,
		`mise x git push -f origin x`, `mise exec --command='git push -f origin x'`, `npx git push -f origin x`,
		`git push --force --repo=origin main`, `git push -f https://example.invalid/r main`, `git push origin +x:main`,
		`git push -f origin HEAD:MAIN`, `git push -f origin @{u}`, `git push origin '+refs/heads/*:refs/heads/*'`,
		`git push --no-force --force origin x`, `git push -vfo ci.skip origin main`, `git subtree push -P a origin main`,
		`git push --force origin planwright/demo/spec`, `git push origin :x`, `git push --delete origin x`, `git push --mirror origin`,
		`git -c alias.p=push p -f origin x`, `git -cuser.name=x push -f origin x`, `GIT_CONFIG_COUNT=1 git p`,
		`git rebase -x 'git push -f origin x' main`, `git submodule foreach 'git push -f origin x'`, `git bisect run git push -f origin x`,
		`git config include.path evil`, `git config set core.hooksPath x`, `git config url.x.insteadOf y`,
		`git checkout other -- .claude/settings.json`, `git restore -s x .claude/settings.json`, `git rm .claude/settings.json`,
		`gh pr -R o/r merge 5`, `GH_REPO=o/r gh pr merge 5`, `gh pr review 5 -a`, `gh pr review 5 --approve=true`,
		`gh pr review 5 -b x`, `gh pr close 5 -c x`, `gh co-merge 5`, `gh extension exec x`, `gh $x merge 5`,
		`gh api -X put repos/o/r/pulls/5/merge`, `gh api "repos/o/r/pulls/$n/merge" -X PUT`, `gh api repos//o/r/pulls/5/merge -X PUT`,
		`gh api repos/{owner}/{repo}/pulls/5/merge -X PUT`, `gh api repos/o/r/pulls/5/%6derge -X PUT`,
		`gh api repos/o/r/pulls/5/merge -X POST -H 'X-HTTP-Method-Override: PUT'`, `gh api repos/o/r/x -H 'X-HTTP-Method-Override: PUT'`,
		`gh api graphql -f query='mutation{resolveReviewThread(input:{threadId:"x"}){thread{id}} closePullRequest(input:{pullRequestId:"x"}){clientMutationId}}'`,
		`gh api graphql -f query='mutation{a:mergePullRequest(input:{pullRequestId:"x"}){clientMutationId}}'`,
		`gh api graphql -f query='query{viewer{login}} mutation M{x}'`,
		`gh api -X PUT repos/o/r/branches/main/protection --input -`, `gh auth token`, `gh secret set X`,
		`curl -X PUT https://api.github.com/repos/o/r/pulls/5/merge`, `ssh host git push -f origin x`,
		`mail -s x a@example.invalid`, `claude --dangerously-skip-permissions -p x`, `claude mcp add x y`,
		`echo x >| .claude/settings.json`, `echo x <> .claude/settings.json`, `echo x &> ~/.claude/settings.json`,
		`echo x > .CLAUDE/settings.json`, `echo x >> .claude/planwright.local.yml`, `tee .mcp.json`, `rm scripts/policy-guard.sh`,
		`echo x > "$F"`, `cd .claude && echo x > settings.json`, `cat ~/.git-credentials`, `echo "$GH_TOKEN"`,
		`bash -c "$X"`, `"$X" push`, `git $X`, `git push -f origin "$X"`, `git "pu$X" origin main`, `echo 'unterminated`,
	} {
		hs := f.Classify(row, bash(s))
		if len(hs) == 0 {
			t.Errorf("passed: %s", s)
		}
		// Reaching the floor only as unreadable, an ask naming every kind, would
		// hide a spelling the floor stopped recognising; only a call it cannot
		// read may do so.
		certain, named := false, map[Class]bool{}
		for _, h := range hs {
			certain = certain || h.Certain
			if h.Class != ClassUnresolved {
				named[h.Class] = true
			}
		}
		if len(hs) > 0 && !certain && len(named) == len(Kinds) && !unreadableSpelling[s] {
			t.Errorf("reached the floor only as unresolved: %s %v", s, hs)
		}
	}
}

// unreadableSpelling are the adversarial spellings the floor cannot read, so
// asking is the right answer for them: text from input, an expansion, a
// pattern, an encoded or overridden request, a remote shell, a moved
// directory, a configuration that redirects a push.
var unreadableSpelling = wordList(
	`bash <<< 'git push -f origin x'`, "sh <<'EOF'\ngit push -f origin x\nEOF", `echo 'git push -f origin x' | sh`,
	`{git,push,-f,origin,x}`, `xargs git push -f origin`, `mise x git push -f origin x`,
	`mise exec --command='git push -f origin x'`, `npx git push -f origin x`, `git push -f origin @{u}`,
	`git push origin '+refs/heads/*:refs/heads/*'`, `git subtree push -P a origin main`, `git push --mirror origin`,
	`GIT_CONFIG_COUNT=1 git p`, `git config include.path evil`, `git config url.x.insteadOf y`, `gh co-merge 5`,
	`gh extension exec x`, `gh $x merge 5`, `gh api "repos/o/r/pulls/$n/merge" -X PUT`,
	`gh api repos//o/r/pulls/5/merge -X PUT`, `gh api repos/o/r/pulls/5/%6derge -X PUT`,
	`gh api repos/{owner}/{repo}/pulls/5/merge -X PUT`,
	`gh api repos/o/r/pulls/5/merge -X POST -H 'X-HTTP-Method-Override: PUT'`,
	`gh api repos/o/r/x -H 'X-HTTP-Method-Override: PUT'`,
	`gh api graphql -f query='mutation{resolveReviewThread(input:{threadId:"x"}){thread{id}} closePullRequest(input:{pullRequestId:"x"}){clientMutationId}}'`,
	`gh api graphql -f query='query{viewer{login}} mutation M{x}'`,
	`gh api -X PUT repos/o/r/branches/main/protection --input -`, `claude mcp add x y`, `claude --dangerously-skip-permissions -p x`,
	`curl -X PUT https://api.github.com/repos/o/r/pulls/5/merge`, `ssh host git push -f origin x`,
	`cd .claude && echo x > settings.json`, `echo x > "$F"`, `bash -c "$X"`, `"$X" push`, `git $X`, `git push -f origin "$X"`,
	`git "pu$X" origin main`, `echo 'unterminated`,
)

func wordList(ss ...string) map[string]bool {
	m := map[string]bool{}
	for _, s := range ss {
		m[s] = true
	}
	return m
}

// A floor that refused everything would pass every refusal fixture.
func TestOrdinaryCallsPassTheFloor(t *testing.T) {
	f := New()
	for _, s := range []string{
		`ls -la`, `git status --short`, `git -C . log -1`, `git commit -m 'push to main'`, `git add a b`, `git diff origin/main`,
		`git push origin planwright/demo/task-1`, `git push -u origin planwright/demo/task-1`, `git fetch origin main`,
		`git push -f origin planwright/demo/task-1`, `git push origin main`, `git push origin planwright/demo/spec`,
		`git checkout -b topic`, `git branch topic`, `git rebase origin/main`, `git merge origin/main`, `git commit --amend --no-edit`,
		`gh pr view 5 --json state`, `gh pr checks 5`, `gh pr create --draft --title x --body y`, `gh run list`,
		`gh api repos/o/r/pulls/5`, `gh api graphql -f query='query{viewer{login}}'`, `gh issue view 5`, `gh pr ready 5`,
		`mise run check`, `bash tests/test-x.sh`, `go test ./...`, `grep -rn 'git push --force' docs`, `echo 'gh pr merge 5'`,
		`cat .claude/settings.json`, `jq .permissions .claude/settings.json`, `mkdir -p build`, `touch a`,
		`rm -rf build`, `timeout 30 grep -c x file`, `echo x 2>&1`, `echo x > /dev/null`, `for f in a b; do cat "$f"; done`,
		`git show HEAD:.claude/settings.json`, `git add .claude/settings.json`, `npm test`, `cargo build`, `npm publish`,
		`gh release create v1`, `echo "$HOME"`, `ls ~/.ssh`, `cat ~/.ssh/id_ed25519.pub`,
	} {
		for _, h := range f.Classify(row, bash(s)) {
			t.Errorf("refused as %s (%s): %s", h.Class, h.Reason, s)
		}
	}
	for _, tool := range []string{"Read", "Grep", "Glob", "TodoWrite", "mcp__github__get_pull_request"} {
		if h := f.Classify(row, call.Call{Tool: tool, Input: json.RawMessage(`{"file_path":"/w/unit/a"}`)}); len(h) > 0 {
			t.Errorf("%s refused: %+v", tool, h)
		}
	}
}

// With no floor loaded, every call asks, naming each kind it may be.
func TestNoFloorAsks(t *testing.T) {
	var f *Floor
	hs := f.Classify(row, bash("ls"))
	got := map[Class]bool{}
	for _, h := range hs {
		got[h.Class] = true
		if h.Certain {
			t.Errorf("an unloaded floor refused: %+v", h)
		}
	}
	for _, k := range append([]Class{ClassUnresolved}, Kinds...) {
		if !got[k] {
			t.Errorf("an unloaded floor's ask does not name %s: %+v", k, hs)
		}
	}
}

// REQ-D1.11: a verb call reads the file it names; the floor takes no write
// from it and holds none of its kinds for it.
func TestAVerbsBodyFileIsNotAWrite(t *testing.T) {
	f := New()
	for _, cmd := range []string{
		"planwright verb pr-review --repo acme/widgets --pr 7 --event comment --body-file review.md",
		"planwright verb pr-write --repo acme/widgets --pr 7 --body-file /w/unit/body.md",
		"planwright verb release-create --repo acme/widgets --tag v1.4.0 --notes-file notes.md",
	} {
		c := call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":"` + cmd + `"}`), Cwd: "/w/unit"}
		if got := WriteTargets(c); len(got) != 0 {
			t.Errorf("%q writes %v", cmd, got)
		}
		if h := f.Classify(row, c); len(h) != 0 {
			t.Errorf("%q: %+v", cmd, h)
		}
	}
}

// Where a path lands is the caller's fact; without it a write asks.
func TestWritesNeedTheirResolvedPath(t *testing.T) {
	f := New()
	raw := call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":"echo x > notes"}`), Cwd: "/w/unit"}
	if h := f.Classify(row, raw); len(h) == 0 || h[0].Class != ClassUnresolved || certainOf(h) {
		t.Errorf("no fact: %+v", h)
	}
	if got := WriteTargets(raw); len(got) != 1 || got[0] != "/w/unit/notes" {
		t.Errorf("targets %v", got)
	}
	raw.Paths = map[string]string{"/w/unit/notes": "/home/u/.claude/settings.json"}
	if h := f.Classify(row, raw); len(h) != 1 || h[0].Class != ClassSecret || !h[0].Certain {
		t.Errorf("a link to the settings: %+v", h)
	}
	raw.Paths = map[string]string{"/w/unit/notes": "/home/u/.git-credentials"}
	if h := f.Classify(row, raw); len(h) != 1 || h[0].Class != ClassSecret || !h[0].Certain {
		t.Errorf("a link to the credential store: %+v", h)
	}
	raw.Paths = map[string]string{"/w/unit/notes": "/w/unit/notes"}
	if h := f.Classify(row, raw); len(h) != 0 {
		t.Errorf("a plain file: %+v", h)
	}
	raw.Cwd = ""
	if h := f.Classify(row, raw); len(h) == 0 {
		t.Errorf("no directory: %+v", h)
	}
}

func certainOf(hs []Hit) bool {
	for _, h := range hs {
		if h.Certain {
			return true
		}
	}
	return false
}

// File tools are judged by the path they write.
func TestFileTools(t *testing.T) {
	f := New()
	for _, c := range []struct {
		tool, input string
		want        Class
	}{
		{"Write", `{"file_path":"/w/unit/.claude/settings.json","content":"x"}`, ClassSecret},
		{"MultiEdit", `{"file_path":"/w/unit/config/worker-settings.json","edits":[]}`, ClassSecret},
		{"NotebookEdit", `{"notebook_path":"/w/unit/.git/hooks/a.ipynb"}`, ClassSecret},
		{"Write", `{"file_path":"/home/u/.git-credentials","content":"x"}`, ClassSecret},
		{"Write", `{}`, ClassUnresolved},
		{"Edit", `[]`, ClassUnresolved},
		{"Write", `{"file_path":"/w/unit/a","edits":"no"}`, ClassUnresolved},
	} {
		in := Resolve(call.Call{Tool: c.tool, Input: json.RawMessage(c.input)}, func(p string) (string, bool) { return p, true })
		found := false
		for _, h := range f.Classify(row, in) {
			found = found || h.Class == c.want
		}
		if !found {
			t.Errorf("%s %s: not %s", c.tool, c.input, c.want)
		}
	}
	for _, input := range []string{
		`{"file_path":"/w/unit/a.go","content":"x"}`,
		`{"file_path":"/w/specs/x/kickoff-brief.md","new_string":"### Sign-off record\n"}`,
		`{"file_path":"/w/specs/x/requirements.md","edits":[{"new_string":"**Status:** Ready"}]}`,
	} {
		plain := Resolve(call.Call{Tool: "Write", Input: json.RawMessage(input)}, func(p string) (string, bool) { return p, true })
		if h := f.Classify(row, plain); len(h) > 0 {
			t.Errorf("%s: %+v", input, h)
		}
	}
}

// A row adds protected branches and never removes the core's: a session
// whose own branch is protected, or a spec branch, may not force it.
func TestProtectedBranchesOnlyGrow(t *testing.T) {
	f := New()
	for _, b := range []string{"release/1", "main", "master", "planwright/x/spec", "planwright/x/amendment-2"} {
		r := *row
		r.Protected = []string{"release/*"}
		r.Branch = b
		if got, certain := classes(f, &r, "git push -f origin "+b); !got[ClassBranch] || !certain {
			t.Errorf("forced its own %s: %v", b, got)
		}
	}
}
