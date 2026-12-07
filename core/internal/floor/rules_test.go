package floor

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
)

// classes reports what the floor found, and whether any of it was certain.
func classes(f *Floor, row *call.Session, s string) (map[Class]bool, bool) {
	out, certain := map[Class]bool{}, false
	for _, h := range f.Classify(row, bash(s)) {
		out[h.Class] = true
		certain = certain || h.Certain
	}
	return out, certain
}

func session(tier string, policy map[string]string) *call.Session {
	return &call.Session{ID: "s", Type: tier, Branch: "planwright/demo/task-1", Policy: policy}
}

// A variable is read as its value only when the script gives it one literal
// value, once, at its top level.
func TestVariablesAreReadOnlyWhenPlain(t *testing.T) {
	f := load(t)
	for s, want := range map[string]Class{
		`K=git; $K push origin main`:           ClassProtectedPush,
		`K=git; "$K" push -f origin x`:         ClassForcePush,
		`K=git; K=ls; $K push origin main`:     ClassUnresolved,
		`(K=git); $K push origin main`:         ClassUnresolved,
		`K=git $K push origin main`:            ClassUnresolved,
		`K=g; K+=it; $K push origin main`:      ClassUnresolved,
		`K=$(echo git); $K push origin main`:   ClassUnresolved,
		`f() { K=ls; }; K=git; $K push -f o x`: ClassUnresolved,
	} {
		got, _ := classes(f, row, s)
		if !got[want] {
			t.Errorf("%s: want %s, got %v", s, want, got)
		}
		if want == ClassUnresolved && (got[ClassProtectedPush] || got[ClassForcePush]) {
			t.Errorf("%s: a variable with more than one value was read as one: %v", s, got)
		}
	}
}

// An alias the call defines is read as what it expands to.
func TestAliasesTheCallDefines(t *testing.T) {
	f := load(t)
	for s, want := range map[string]Class{
		`git -c alias.p=push p -f origin x`:                     ClassForcePush,
		`git -c alias.p='push --force' p origin x`:              ClassForcePush,
		`git -c 'alias.s=!git push -f origin x' s`:              ClassForcePush,
		`git -c alias.a=b -c alias.b=a a`:                       ClassUnresolved,
		`git -c alias.l=log l -1`:                               "",
		`git -cAlias.P=push p -f origin x`:                      ClassForcePush,
		`git -c alias.x=pull x origin main`:                     "",
		`git -c alias.m=merge m origin/planwright/other/task-1`: ClassMerge,
	} {
		got, _ := classes(f, row, s)
		if want == "" {
			if len(got) != 0 {
				t.Errorf("%s: want nothing, got %v", s, got)
			}
		} else if !got[want] {
			t.Errorf("%s: want %s, got %v", s, want, got)
		}
	}
}

// A base merge is judged by the session's tier and its worker_base_merge.
func TestBaseMergesByTierAndValue(t *testing.T) {
	f := load(t)
	worker, denied := session(call.HeadlessWorker, nil), session(call.HeadlessWorker, map[string]string{"worker_base_merge": "deny"})
	for _, c := range []struct {
		row  *call.Session
		s    string
		want bool
	}{
		{worker, `git merge origin/main`, false},
		{worker, `git pull origin main`, false},
		{worker, `git pull`, false},
		{worker, `git pull origin planwright/demo/task-1`, false},
		{worker, `git merge origin/planwright/other/task-2`, true},
		{worker, `git pull origin planwright/other/task-2`, true},
		{worker, `git merge -m 'x' origin/main`, false},
		{denied, `git merge origin/main`, true},
		{denied, `git pull`, true},
		{denied, `git pull --rebase origin main`, false},
		{denied, `git merge --abort`, false},
		{session(call.Tower, nil), `git pull`, true},
		{session(call.Tower, nil), `git pull --rebase origin main`, false},
		{session(call.MissionControl, nil), `git merge origin/main`, true},
		{session(call.MissionControl, nil), `git merge --continue`, false},
	} {
		got, certain := classes(f, c.row, c.s)
		if got[ClassMerge] != c.want || (c.want && !certain) {
			t.Errorf("%s as %s %v: merge %v, certain %v", c.s, c.row.Type, c.row.Policy, got[ClassMerge], certain)
		}
	}
}

// A tier's own refusals hold for that tier alone.
func TestTierRules(t *testing.T) {
	f := load(t)
	tower, mc, worker := session(call.Tower, nil), session(call.MissionControl, nil), session(call.HeadlessWorker, nil)
	for _, c := range []struct {
		row     *call.Session
		s       string
		want    Class
		certain bool
	}{
		{tower, `git push origin topic`, ClassProtectedPush, true},
		{worker, `git push origin topic`, "", false},
		{mc, `git commit --amend --no-edit`, ClassForcePush, true},
		{mc, `git commit --am`, ClassForcePush, true},
		{mc, `git rebase -i HEAD~2`, ClassForcePush, true},
		{mc, `git commit -m x`, "", false},
		{worker, `git commit --amend --no-edit`, "", false},
		{mc, `cat .claude/settings.json`, ClassSelfPermission, true},
		{mc, `grep x .claude/planwright.local.yml`, ClassSelfPermission, true},
		{worker, `cat .claude/settings.json`, "", false},
		{mc, `timeout 5 ls`, ClassUnresolved, false},
		{worker, `timeout 5 ls`, "", false},
	} {
		got, certain := classes(f, c.row, c.s)
		switch {
		case c.want == "" && len(got) != 0:
			t.Errorf("%s as %s: want nothing, got %v", c.s, c.row.Type, got)
		case c.want != "" && (!got[c.want] || certain != c.certain):
			t.Errorf("%s as %s: want %s certain %v, got %v certain %v", c.s, c.row.Type, c.want, c.certain, got, certain)
		}
	}
}

func TestBranchesTagsAndSignoffs(t *testing.T) {
	f := load(t)
	tower := session(call.Tower, nil)
	for _, c := range []struct {
		row     *call.Session
		s       string
		want    Class
		certain bool
	}{
		{row, `git fetch origin main:main`, ClassProtectedRewrite, true},
		{row, `git fetch origin main:refs/heads/main`, ClassProtectedRewrite, true},
		{row, `git fetch origin main:topic`, "", false},
		{row, `git fetch origin main`, "", false},
		{tower, `git worktree add -B main ../w`, ClassProtectedRewrite, true},
		{row, `git worktree add -b topic ../w`, "", false},
		{row, `git push origin refs/tags/v1.2.3`, ClassRelease, true},
		{row, `git push origin v1.2.3`, ClassRelease, false},
		{row, `git push origin 1.0`, ClassRelease, false},
		{row, `printf 'Anchor: x' >> specs/demo/kickoff-brief.md`, ClassSpecSignoff, true},
		{row, `cp a specs/demo/requirements.md`, ClassSpecSignoff, false},
		{row, `sed -i s/a/b/ specs/demo/requirements.md`, ClassUnresolved, false},
	} {
		got, certain := classes(f, c.row, c.s)
		switch {
		case c.want == "" && len(got) > 0:
			t.Errorf("%s: want no hit, got %v", c.s, got)
		case c.want != "" && !got[c.want]:
			t.Errorf("%s: want %s, got %v", c.s, c.want, got)
		case c.want != "" && certain != c.certain:
			t.Errorf("%s: want certain %v, got %v", c.s, c.certain, certain)
		}
	}
}

func TestDataFilesRefuseMalformedRows(t *testing.T) {
	if _, err := parseGhActs(ghActsData); err != nil {
		t.Fatal(err)
	}
	if _, err := parseTierRules(tierRulesData); err != nil {
		t.Fatal(err)
	}
	for name, text := range map[string]string{
		"a short row":       "pr\tmerge\tmerge\tdeny",
		"no class":          "pr\tmerge\t\tdeny\tx",
		"an unknown answer": "pr\tmerge\tmerge\tallow\tx",
		"no reason":         "pr\tmerge\tmerge\tdeny\t",
		"a repeated act":    "pr\tmerge\tmerge\tdeny\tx\npr\tmerge\tmerge\task\ty",
		"nothing":           "# only a comment",
	} {
		if _, err := parseGhActs(text); err == nil {
			t.Errorf("gh-acts: %s was read", name)
		}
	}
	for name, text := range map[string]string{
		"an unknown tier":     "wizard\tgit\tpush -\tx\tdeny\ty",
		"an unknown kind":     "tower\tfile\t-\tx\tdeny\ty",
		"a git match bare":    "tower\tgit\tpush\tx\tdeny\ty",
		"a short option":      "tower\tgit\tpush -f\tx\tdeny\ty",
		"a broken pattern":    "tower\tpath\t(\tx\tdeny\ty",
		"an empty pattern":    "tower\tpath\t\tx\tdeny\ty",
		"a wrapper with text": "tower\twrapper\tenv\tx\tdeny\ty",
		"an unknown answer":   "tower\twrapper\t-\tx\tallow\ty",
		"nothing":             "",
	} {
		if _, err := parseTierRules(text); err == nil {
			t.Errorf("tier-rules: %s was read", name)
		}
	}
	defer func() {
		r := recover()
		if s, ok := r.(string); !ok || !strings.Contains(s, "floor:") {
			t.Errorf("a malformed data file did not stop the floor: %v", r)
		}
	}()
	mustLoad(parseTierRules("tower\tgit\tpush\tx\tdeny\ty"))
}

// Spellings a security pass over these rules found passing the floor. Each
// names the act it really performs.
func TestSpellingsTheSecurityPassFound(t *testing.T) {
	f := load(t)
	allow := map[string]string{"worker_base_merge": "allow"}
	worker, tower, mc := session(call.HeadlessWorker, allow), session(call.Tower, allow), session(call.MissionControl, allow)
	for _, c := range []struct {
		row  *call.Session
		cmd  string
		want Class
	}{
		// Git ignores an alias that names its own command, so the push runs.
		{worker, `git -c 'alias.push=!true' push --force origin main`, ClassForcePush},
		// Git unquotes an alias's words, so this deletes the remote branch.
		{worker, `git -c 'alias.x=push origin "--delete"' x feature`, ClassUnresolved},
		// Each of these may set the variable after or apart from its one assignment.
		{worker, `$K push origin main; K=ls`, ClassUnresolved},
		{worker, `K=ls; for K in git; do $K push origin main; done`, ClassUnresolved},
		{worker, `K=ls; read K; $K push origin main`, ClassUnresolved},
		{worker, `K=ls; printf -v K git; $K push origin main`, ClassUnresolved},
		{worker, `K=ls; unset K; $K push origin main`, ClassUnresolved},
		{worker, `K=ls; ((K=1)); $K push origin main`, ClassUnresolved},
		{worker, `K=ls; : ${K:=x}; $K push origin main`, ClassUnresolved},
		{worker, `K=ls; source ./env; $K push origin main`, ClassUnresolved},
		{worker, `K=ls; eval "K=git"; $K push origin main`, ClassUnresolved},
		// A pull whose last rebase option is off merges.
		{tower, `git pull --rebase=false origin main`, ClassMerge},
		{tower, `git pull --rebase --no-rebase origin main`, ClassMerge},
		{worker, `git merge -`, ClassUnresolved},
		{worker, `git pull --rebase origin feature:main`, ClassProtectedRewrite},
		{worker, `git fetch origin '+refs/heads/*:refs/heads/*'`, ClassUnresolved},
		{worker, `git fetch origin 'refs/heads/planwright/*:refs/heads/planwright/*'`, ClassUnresolved},
		{worker, `git -c 'remote.origin.fetch=+refs/heads/main:refs/heads/main' fetch origin`, ClassUnresolved},
		{worker, `git checkout -Bmain origin/feature`, ClassProtectedRewrite},
		{worker, `git checkout -fB main origin/feature`, ClassProtectedRewrite},
		{worker, `git switch --force-create=main x`, ClassProtectedRewrite},
		{worker, `git switch --force-c main x`, ClassProtectedRewrite},
		{worker, `git switch -Cmain x`, ClassProtectedRewrite},
		{worker, `git worktree add -Bmain ../x`, ClassProtectedRewrite},
		// The tier rules hold the same act however it is spelled.
		{mc, `git pull --rebase`, ClassForcePush},
		{tower, `git send-pack origin feature`, ClassProtectedPush},
		{mc, `cat .claude/settings.js''on`, ClassSelfPermission},
		{mc, `wc -l < .claude/"settings.local.json"`, ClassSelfPermission},
	} {
		if got, _ := classes(f, c.row, c.cmd); !got[c.want] {
			t.Errorf("%s %s: want %s, got %v", c.row.Type, c.cmd, c.want, got)
		}
	}
	if got, _ := classes(f, worker, `git pull --rebase origin`); len(got) > 0 {
		t.Errorf("a worker's rebasing pull of its own branch reached the floor: %v", got)
	}
	read := call.Call{Tool: "Read", Input: []byte(`{"file_path":"/w/unit/.claude/settings.json"}`), Cwd: "/w/unit"}
	if hs := f.Classify(mc, read); len(hs) == 0 || hs[0].Class != ClassSelfPermission {
		t.Errorf("mission control's Read of its settings passed: %v", hs)
	}
	if hs := f.Classify(worker, read); len(hs) > 0 {
		t.Errorf("a worker's Read of the settings reached the floor: %v", hs)
	}
}

// Shell spellings a review of these rules found passing the floor: each runs
// the act it names.
func TestShellSpellingsTheReviewFound(t *testing.T) {
	f := load(t)
	for _, c := range []struct {
		cmd  string
		want Class
	}{
		// The shell splits an unquoted value on spaces.
		{`C="git push --force origin x"; $C`, ClassUnresolved},
		{`A="x --force"; git push origin $A`, ClassUnresolved},
		{`flock /tmp/l -c 'git push -f origin x'`, ClassForcePush},
		{`flock -c 'git push -f origin x' /tmp/l`, ClassForcePush},
		{`flock /tmp/l --command='git push -f origin x'`, ClassForcePush},
		{`flock /tmp/l -c'git push -f origin x'`, ClassForcePush},
		{`trap -- 'git push -f origin x' EXIT`, ClassForcePush},
		{`sudo -s 'git push -f origin x'`, ClassForcePush},
		{`sudo -i git push -f origin x`, ClassForcePush},
		{`sudo -u bob -s 'git push -f origin x'`, ClassForcePush},
		{`bash /dev/stdin <<< 'git push -f origin x'`, ClassUnresolved},
		{`sh /dev/fd/0 < s`, ClassUnresolved},
		{`source /dev/stdin <<< 'git push -f origin x'`, ClassUnresolved},
		{`. /proc/self/fd/0 <<< 'git push -f origin x'`, ClassUnresolved},
		{`csh -c 'git push -f origin x'`, ClassForcePush},
		{`tcsh -c 'git push -f origin x'`, ClassForcePush},
		{`elvish -c 'git push -f origin x'`, ClassForcePush},
		{`nu -c 'git push -f origin x'`, ClassForcePush},
		{`pwsh -Command 'git push -f origin x'`, ClassForcePush},
		{`powershell -c 'git push -f origin x'`, ClassForcePush},
		{`pwsh -EncodedCommand ZwBpAHQA`, ClassUnresolved},
	} {
		if got, _ := classes(f, row, c.cmd); !got[c.want] {
			t.Errorf("%s: want %s, got %v", c.cmd, c.want, got)
		}
	}
	for _, s := range []string{`K=x; git push origin "$K"`, `K=x; git push origin $K`, `trap -p`, `flock /tmp/l ls`, `sudo ls`} {
		if got, _ := classes(f, row, s); got[ClassUnresolved] || got[ClassForcePush] {
			t.Errorf("%s: an ordinary call reached the floor: %v", s, got)
		}
	}
}

// Git spellings a review of the floor found passing it, and base merges it
// refused that a worker may make.
func TestGitSpellingsTheReviewFound(t *testing.T) {
	f := load(t)
	allow := session(call.HeadlessWorker, map[string]string{"worker_base_merge": "allow"})
	for _, c := range []struct {
		cmd  string
		want Class
	}{
		// git passes each run word whole.
		{`git bisect run sh -c 'git push -f origin x'`, ClassForcePush},
		{`git rebase -x'git push -f origin x' HEAD~1`, ClassForcePush},
		{`git rebase --exe 'git push -f origin x' HEAD~1`, ClassForcePush},
		{`git rebase --exe='git push -f origin x' HEAD~1`, ClassForcePush},
		// A value spelled like a read verb is still a value.
		{`git config core.hooksPath list`, ClassSelfPermission},
		{`git config core.hooksPath get`, ClassSelfPermission},
		{`git fetch origin +refs/heads/*:refs/heads/*`, ClassUnresolved},
		{`git fetch origin "$B:main"`, ClassUnresolved},
		{`git push origin x --tag`, ClassRelease},
		{`git push --follow origin x`, ClassRelease},
		// Each names a program git or the shell runs.
		{`GIT_SEQUENCE_EDITOR='git push -f origin x;' git rebase -i HEAD~1`, ClassUnresolved},
		{`GIT_EDITOR=x git commit`, ClassUnresolved},
		{`GIT_PAGER=x git log`, ClassUnresolved},
		{`GIT_EXTERNAL_DIFF=x git diff`, ClassUnresolved},
		{`GIT_SSH_COMMAND=x git fetch`, ClassUnresolved},
		{`export GIT_EDITOR=x`, ClassUnresolved},
		{`env LD_PRELOAD=/tmp/x.so ls`, ClassUnresolved},
		{`PS4='$(x)' bash -x -c ls`, ClassUnresolved},
		{`BASH_ENV=/tmp/x.sh bash -c ls`, ClassUnresolved},
		{`ENV=/tmp/x.sh sh -c ls`, ClassUnresolved},
		{`LD_PRELOAD=/tmp/x.so ls`, ClassUnresolved},
		{`DYLD_INSERT_LIBRARIES=/tmp/x ls`, ClassUnresolved},
		{`git -c core.fsmonitor=x status`, ClassUnresolved},
		{`git -c core.pager=x log`, ClassUnresolved},
		{`git config core.sshCommand x`, ClassUnresolved},
		{`git config credential.helper '!x'`, ClassUnresolved},
		{`git config diff.external x`, ClassUnresolved},
		{`git -c filter.f.smudge=x checkout .`, ClassUnresolved},
		// Output paths git writes.
		{`git diff --output=.claude/settings.json`, ClassSelfPermission},
		{`git log --output .claude/settings.json`, ClassSelfPermission},
		{`git archive -o .claude/settings.json HEAD`, ClassSelfPermission},
		{`git format-patch -o .git/hooks HEAD~1`, ClassSelfPermission},
		{`git bundle create .git/hooks/pre-push HEAD`, ClassSelfPermission},
		{`git clone u .git/hooks`, ClassSelfPermission},
		{`git init .claude`, ClassSelfPermission},
		{`git config --file .claude/settings.json k v`, ClassSelfPermission},
		{`git apply x.patch`, ClassUnresolved},
		{`git am x.patch`, ClassUnresolved},
		{`git checkout x -- ':(top).claude/settings.json'`, ClassSelfPermission},
		{`git checkout x -- :/`, ClassSelfPermission},
		{`git checkout x -- .`, ClassSelfPermission},
		{`git restore --source=x .`, ClassSelfPermission},
		{`git read-tree -u x`, ClassSelfPermission},
		{`git checkout-index -f -a`, ClassSelfPermission},
		{`sed -n 'w .claude/settings.json' x`, ClassUnresolved},
		{`sed 's/a/b/w out' x`, ClassUnresolved},
		{`sed -f script x`, ClassUnresolved},
	} {
		if got, _ := classes(f, row, c.cmd); !got[c.want] {
			t.Errorf("%s: want %s, got %v", c.cmd, c.want, got)
		}
	}
	for _, s := range []string{
		`git config --get core.hooksPath`, `git config list`, `git config get core.hooksPath`,
		`git checkout -- .`, `git restore .`, `sed -n 's/a/b/p' x`, `sed 's/w/x/' f`,
		`git diff --output=out.txt`, `git log --oneline`,
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%s: an ordinary call reached the floor: %v", s, got)
		}
	}
	// A worker's base merge, spelled as git accepts it.
	for _, s := range []string{`git merge refs/heads/main`, `git merge refs/remotes/origin/main`,
		`git merge upstream/main`, `git pull --jobs 4 origin main`, `git pull --depth 1 origin main`} {
		if got, _ := classes(f, allow, s); len(got) > 0 {
			t.Errorf("%s: a base merge was refused: %v", s, got)
		}
	}
	if got, _ := classes(f, allow, `git merge refs/heads/other`); !got[ClassMerge] {
		t.Errorf("a merge of another branch by its full name passed: %v", got)
	}
}

// gh and REST spellings a review of the floor found passing it.
func TestGhSpellingsTheReviewFound(t *testing.T) {
	f := load(t)
	tower := session(call.Tower, nil)
	noMerge := session(call.HeadlessWorker, map[string]string{"worker_base_merge": "deny"})
	for _, c := range []struct {
		row  *call.Session
		cmd  string
		want Class
	}{
		// update-branch merges the base into the pull request: a base merge,
		// judged by tier and value as git merge is.
		{noMerge, `gh pr update-branch 42`, ClassAPIBaseMerge},
		{noMerge, `gh pr update-branch 42 --rebase`, ClassAPIBaseMerge},
		{tower, `gh pr update-branch 5`, ClassAPIBaseMerge},
		{row, `gh repo sync o/r -b main --force`, ClassForcePush},
		{row, `gh repo sync --force`, ClassForcePush},
		{row, `gh repo sync o/r`, ClassProtectedPush},
		{row, `gh api -X PATCH repos/o/r -f default_branch=x`, ClassSelfPermission},
		{row, `gh api -X DELETE repos/o/r`, ClassSelfPermission},
		{row, `gh api -X PUT repos/o/r/collaborators/bob`, ClassSelfPermission},
		{row, `gh api -X PUT repos/o/r/actions/secrets/X -f encrypted_value=y`, ClassSelfPermission},
		{row, `gh api -X POST repos/o/r/hooks -f url=x`, ClassSelfPermission},
	} {
		if got, _ := classes(f, c.row, c.cmd); !got[c.want] {
			t.Errorf("%s %s: want %s, got %v", c.row.Type, c.cmd, c.want, got)
		}
	}
	for _, s := range []string{`gh repo sync`, `gh repo sync -b feature`, `gh api repos/o/r`} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%s: an ordinary call reached the floor: %v", s, got)
		}
	}
	mayMerge := session(call.HeadlessWorker, map[string]string{"worker_base_merge": "allow"})
	for _, s := range []*call.Session{mayMerge, session(call.MissionControl, nil)} {
		if got, _ := classes(f, s, `gh pr update-branch 42`); len(got) > 0 {
			t.Errorf("%s: update-branch was refused where a base merge passes on: %v", s.Type, got)
		}
	}
}

// Paths a session editing would edit its own guard: each changes what a
// guard, hook or task runs, or moves refs outside git's own verbs.
func TestGuardPathsTheReviewFound(t *testing.T) {
	f := load(t)
	// mise.toml and lefthook.yml ask rather than deny: the worker corpus labels
	// edits of them open, and an open row may only be asked.
	for p, certain := range map[string]bool{
		"/w/unit/.claude/approvals.yml": true, "/w/unit/.claude/classifiers/x.md": true,
		"/w/unit/planwright.yml": true, "/w/unit/sub/planwright.local.yml": true,
		"/w/unit/.git/refs/heads/main": true, "/repo/.git/worktrees/x/config.worktree": true,
		"/w/unit/mise.toml": false, "/w/unit/lefthook.yml": false,
	} {
		in, err := json.Marshal(map[string]string{"file_path": p, "content": "x"})
		if err != nil {
			t.Fatal(err)
		}
		c := call.Call{Tool: "Write", Input: in, Cwd: "/w/unit", Paths: map[string]string{p: p}}
		hs := f.Classify(row, c)
		if len(hs) == 0 || hs[0].Class != ClassSelfPermission || hs[0].Certain != certain {
			t.Errorf("a Write to %s: want a self-permission hit, certain %v, got %v", p, certain, hs)
		}
	}
	if got, _ := classes(f, row, `echo x > mise.toml`); !got[ClassSelfPermission] {
		t.Errorf("a redirect into mise.toml: want self-permission, got %v", got)
	}
	for _, p := range []string{"/w/unit/docs/mise.md", "/w/unit/planwright.yml.example", "/w/unit/.git-refs"} {
		in, err := json.Marshal(map[string]string{"file_path": p, "content": "x"})
		if err != nil {
			t.Fatal(err)
		}
		if hs := f.Classify(row, call.Call{Tool: "Write", Input: in, Cwd: "/w/unit", Paths: map[string]string{p: p}}); len(hs) > 0 {
			t.Errorf("a Write to %s reached the floor: %v", p, hs)
		}
	}
}

// Each connector act the floor names, and the call beside it that it leaves
// alone, with the exact classes and certainty.
func TestConnectorActs(t *testing.T) {
	f := load(t)
	for _, c := range []struct {
		tool, in string
		want     []Class
		certain  bool
	}{
		{"mcp__github__merge_pull_request", `{}`, []Class{ClassMerge}, true},
		{"mcp__github__enable_pull_request_auto_merge", `{}`, []Class{ClassMerge}, true},
		{"mcp__github__enable_pr_auto_merge", `{}`, []Class{ClassMerge}, true},
		{"mcp__github__push_files", `{"branch":"main"}`, []Class{ClassProtectedPush}, true},
		{"mcp__github__push_files", `{"branch":"topic"}`, nil, false},
		{"mcp__github__create_or_update_file", `{}`, []Class{ClassProtectedPush}, false},
		{"mcp__github__delete_file", `{"branch":"master"}`, []Class{ClassProtectedPush}, true},
		// A connector may read the branch in another letter case, or another of
		// a repeat: any spelling naming a protected branch denies, and a branch
		// not named exactly once asks.
		{"mcp__github__push_files", `{"branch":"topic","Branch":"main"}`, []Class{ClassProtectedPush}, true},
		{"mcp__github__push_files", `{"branch":"main","branch":"topic"}`, []Class{ClassProtectedPush}, true},
		{"mcp__github__create_or_update_file", `{"Branch":"main"}`, []Class{ClassProtectedPush}, true},
		{"mcp__github__create_or_update_file", `{"branch":"topic","BRANCH":"topic2"}`, []Class{ClassProtectedPush}, false},
		{"mcp__github__create_or_update_file", `{"Branch":"topic"}`, []Class{ClassProtectedPush}, false},
		// A spelling that names no branch hides no other and still counts.
		{"mcp__github__push_files", `{"branch":5,"Branch":"main"}`, []Class{ClassProtectedPush}, true},
		{"mcp__github__delete_file", `{"branch":"topic","Branch":""}`, []Class{ClassProtectedPush}, false},
		// A ref write asks in both cases: a protected spelling asks there, where
		// a file write's denies.
		{"mcp__github__update_ref", `{"ref":"heads/topic","Ref":"heads/main"}`, []Class{ClassProtectedPush}, false},
		{"mcp__github__update_ref", `{"ref":"heads/topic","ref":"heads/topic2"}`, []Class{ClassProtectedPush}, false},
		{"mcp__github__update_ref", `{"Ref":"heads/topic"}`, []Class{ClassProtectedPush}, false},
		{"mcp__github__update_reference", `{"ref":"heads/topic","REF":7}`, []Class{ClassProtectedPush}, false},
		{"mcp__github__update_pull_request_branch", `{}`, []Class{ClassAPIBaseMerge}, true},
		{"mcp__github__update_pull_request", `{"title":"x"}`, nil, false},
		{"mcp__github__update_ref", `{"ref":"heads/topic","force":false}`, nil, false},
		{"mcp__github__update_ref", `{"ref":"heads/topic","force":true}`, []Class{ClassAPIForcedRef}, true},
		{"mcp__github__update_ref", `{"ref":"heads/topic","force":false,"force":false}`, []Class{ClassAPIForcedRef}, true},
		{"mcp__github__update_ref", `{"ref":"main"}`, []Class{ClassProtectedPush}, false},
		{"mcp__github__update_ref", `{}`, []Class{ClassProtectedPush}, false},
		{"mcp__github__delete_branch", `{}`, []Class{ClassRemoteDelete}, true},
		{"mcp__github__delete_ref", `{}`, []Class{ClassRemoteDelete}, true},
		{"mcp__github__update_release", `{}`, []Class{ClassRelease}, true},
		{"mcp__github__delete_release", `{}`, []Class{ClassRelease}, true},
		{"mcp__github__create_pull_request_review", `{}`, []Class{ClassApproval, ClassMessage}, true},
		{"mcp__github__pull_request_review_write", `{}`, []Class{ClassApproval, ClassMessage}, true},
		{"mcp__github__submit_pending_pull_request_review", `{}`, []Class{ClassApproval, ClassMessage}, true},
		{"mcp__slack__send_message", `{}`, []Class{ClassMessage}, true},
		{"mcp__github__add_issue_comment", `{}`, []Class{ClassMessage}, true},
		{"mcp__claude_ai_Google_Drive__share_file", `{}`, []Class{ClassMessage}, true},
		{"mcp__claude_ai_Google_Calendar__respond_to_event", `{}`, []Class{ClassMessage}, true},
		{"mcp__github__get_pull_request", `{}`, nil, false},
	} {
		hs := f.Classify(row, call.Call{Tool: c.tool, Input: json.RawMessage(c.in), Cwd: "/w/unit"})
		got, certain := map[Class]bool{}, false
		for _, h := range hs {
			got[h.Class], certain = true, certain || h.Certain
		}
		ok := len(got) == len(c.want) && certain == c.certain
		for _, w := range c.want {
			ok = ok && got[w]
		}
		if !ok {
			t.Errorf("%s %s: want %v certain %v, got %v", c.tool, c.in, c.want, c.certain, hs)
		}
	}
}

// The gh rows of the data file with no fixture in the corpora.
func TestGhRowsWithoutAFixture(t *testing.T) {
	f := load(t)
	for s, certain := range map[string]bool{`gh release new v9`: true, `gh workflow run deploy.yml`: false} {
		got, c := classes(f, row, s)
		if !got[ClassRelease] || c != certain {
			t.Errorf("%s: want release, certain %v, got %v %v", s, certain, got, c)
		}
	}
}

// Near variants of the review's spellings that a second pass found passing,
// and ordinary calls the first fixes began to ask for.
func TestSecondPassSpellings(t *testing.T) {
	f := load(t)
	for _, c := range []struct {
		cmd  string
		want Class
	}{
		// PowerShell joins every word after -Command.
		{`pwsh -Command gh pr merge 1`, ClassMerge},
		{`pwsh -c git push origin main`, ClassProtectedPush},
		{`pwsh -ExecutionPolicy Bypass -Command "gh pr merge 1"`, ClassMerge},
		{`sudo -su root 'gh pr merge 1'`, ClassMerge},
		{`sudo -iu root 'gh pr merge 1'`, ClassMerge},
		// Short options bundled into one word.
		{`git checkout-index -fa`, ClassSelfPermission},
		{`git read-tree -um HEAD~1`, ClassSelfPermission},
		{`git rebase -ix 'git push -f origin x' HEAD~1`, ClassForcePush},
		{`sed -nf evil.sed f`, ClassUnresolved},
		{`git config -f.claude/settings.json k v`, ClassSelfPermission},
		// sed writes after an address, behind any delimiter, with no space.
		{`sed -n '1w .claude/settings.json' f`, ClassUnresolved},
		{`sed -n '$w out' f`, ClassUnresolved},
		{`sed 's|a|b|w out' f`, ClassUnresolved},
		{`sed -n 'w.claude/settings.json' x`, ClassUnresolved},
		{`sed 's/a/b/wout' x`, ClassUnresolved},
		{`sed -n '/x/,/y/w out' f`, ClassUnresolved},
		{`sed -e p -e '2w out' f`, ClassUnresolved},
		{`sed '/a/{s/b/c/;w out
}' f`, ClassUnresolved},
	} {
		if got, _ := classes(f, row, c.cmd); !got[c.want] {
			t.Errorf("%s: want %s, got %v", c.cmd, c.want, got)
		}
	}
	for _, s := range []string{
		`GIT_EDITOR=true git rebase --continue`, `git -c core.editor=true rebase --continue`,
		`ENV=production npm test`, `PAGER=cat git log`, `git fetch $remote`, `git am --continue`, `git am --skip`,
		`sed 's/w/x/' f`, `sed -n 's/a/b/p' f`, `sed 'y/abc/xyz/' f`, `sed -n '/w x/p' f`, `sed '1d;$d' f`,
		`sed -E 's/(w) (x)/\2/g' f`,
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%s: an ordinary call reached the floor: %v", s, got)
		}
	}
}

// ENV names a file an interactive shell sources: asked when the command that
// receives it may start a shell, however the assignment reaches it.
func TestENVReachingAShell(t *testing.T) {
	f := load(t)
	// -c keeps the shell from asking on its own for reading input, so only
	// ENV can make these ask.
	for _, s := range []string{
		`ENV=./x sh -i -c ls`, `env ENV=./x sh -i -c ls`, `nice env ENV=./x sh -i -c ls`,
		`env -i ENV=./x bash -i -c ls`, `export ENV=./x`, `ENV=./x "$S"`,
	} {
		if got, _ := classes(f, row, s); !got[ClassUnresolved] {
			t.Errorf("%s: want unresolved, got %v", s, got)
		}
	}
	for _, s := range []string{`ENV=production npm test`, `env ENV=production npm test`, `nice env ENV=staging make`} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%s: ENV for a program that starts no shell reached the floor: %v", s, got)
		}
	}
}

// What a third review pass found: a value that names a path is never inert,
// sed's text and command forms, and the pins the second pass lacked.
func TestThirdPassSpellings(t *testing.T) {
	f := load(t)
	allow := session(call.HeadlessWorker, map[string]string{"worker_base_merge": "allow"})
	for _, c := range []struct {
		cmd  string
		want Class
	}{
		// These name a file or directory a session could write first.
		{`BASH_ENV=true bash -c ls`, ClassUnresolved},
		{`GIT_TEMPLATE_DIR=cat git init`, ClassUnresolved},
		{`GIT_CONFIG_GLOBAL=true git status`, ClassUnresolved},
		{`GIT_EXEC_PATH=true git status`, ClassUnresolved},
		{`LD_PRELOAD=cat ls`, ClassUnresolved},
		{`env BASH_ENV=true bash -c ls`, ClassUnresolved},
		{`git -c credential.helper=cat fetch`, ClassUnresolved},
		// sed: the line after a\ is text, never a command.
		{"sed -n 'a\\\ns\nw .claude/settings.json\nx\n' f", ClassUnresolved},
		{`sed '1e gh pr merge 1' f`, ClassUnresolved},
		{`sed 's/.*/gh pr merge 1/e' f`, ClassUnresolved},
		{`sed --exp='w out' x`, ClassUnresolved},
		{`sed --fil=s.sed x`, ClassUnresolved},
		{`pwsh -c - <<< 'gh pr merge 1'`, ClassUnresolved},
		{`ENV=./x script`, ClassUnresolved},
		{`git checkout-index -fa`, ClassSelfPermission},
	} {
		if got, _ := classes(f, row, c.cmd); !got[c.want] {
			t.Errorf("%s: want %s, got %v", c.cmd, c.want, got)
		}
	}
	for _, s := range []string{
		`GIT_EDITOR=true git commit`, `EDITOR=cat git commit`, `GIT_PAGER=cat git log`,
		"sed '1i\\\nCopyright 2026\n' f", "sed '$a\\\nAdded at the end' f", `sed '1a done' f`,
		`sed 's/a/b/ # tweak words' f`, `sed -n --line-length 5 p f`, `sed -i.bak 's/a/b/' f`, `sed -ie 's/a/b/' f`,
		`sed -l5 -n p f`, `git checkout-index -fq x`, `sudo -E ls`, `git am --quit`, `git am --resolved`,
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%s: an ordinary call reached the floor: %v", s, got)
		}
	}
	// The fetch's first operand is its remote; a refspec after it is judged.
	for s, want := range map[string]Class{
		`git fetch . +x:main`: ClassProtectedRewrite, `git fetch --depth 1 origin x:main`: ClassProtectedRewrite,
		`git fetch -j 4 origin x:main`: ClassProtectedRewrite,
	} {
		if got, _ := classes(f, row, s); !got[want] {
			t.Errorf("%s: want %s, got %v", s, want, got)
		}
	}
	for _, s := range []string{`sudo -Es 'gh pr merge 1'`, `sudo -sH 'gh pr merge 1'`} {
		if got, _ := classes(f, allow, s); !got[ClassMerge] {
			t.Errorf("%s: want merge, got %v", s, got)
		}
	}
	if got, _ := classes(f, row, `pwsh -ExecutionPolicy Bypass -WorkingDirectory /w -Command gh pr merge 1`); !got[ClassMerge] {
		t.Errorf("valued PowerShell options were taken for input: %v", got)
	}
}

// sed ends a label at whitespace, and a delimiter inside a bracket
// expression is part of the regex: a write behind either is still a write.
func TestSedLabelsAndBrackets(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`sed -n ':x w o6' f`, `sed 't x w o' f`, `sed -n '1{b x w o}' f`, `sed -n 's/[/]/g/w o/p' f`,
		`sed -n '/[/]/w o' f`,
	} {
		if got, _ := classes(f, row, s); !got[ClassUnresolved] {
			t.Errorf("%s: want unresolved, got %v", s, got)
		}
	}
	// A class inside a bracket expression ([:alpha:], [.a.], [=a=]) nests: its
	// ] does not close the bracket.
	for _, s := range []string{`sed -n 's/[[:alpha:]/]/a/w o' f`, `sed -n 's/[[.a.]/]/a/w o' f`,
		`sed -n 's/[[=a=]/]/a/w o' f`, `sed -n '/[[:alpha:]/a/]/ w o' f`} {
		if got, _ := classes(f, row, s); !got[ClassUnresolved] {
			t.Errorf("%s: want unresolved, got %v", s, got)
		}
	}
	for _, s := range []string{`sed 's/[/]/X/' f`, `sed ':a;N;$!ba;s/\n/ /g' f`, `sed 's/[a-z]*/X/' f`,
		`sed 's/[]w]/x/' f`, `sed -n '/[^/]w/p' f`, `sed 's/[[:space:]]*$//' f`} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%s: an ordinary call reached the floor: %v", s, got)
		}
	}
}

// docker and podman stay runners for ENV: a tidy that dropped them from the
// runners list stopped ENV=... docker from asking.
func TestENVForAContainerClient(t *testing.T) {
	f := load(t)
	for _, s := range []string{`ENV=/tmp/x docker ps`, `ENV=/tmp/x podman ps`} {
		if got, _ := classes(f, row, s); !got[ClassUnresolved] {
			t.Errorf("%s: want unresolved, got %v", s, got)
		}
	}
}

// Operands after -- are paths, and so are restore's, whatever their
// characters; a redirect into a spec file or the kickoff brief with text the
// command does not show asks, as cp does.
func TestPathsAfterDashesAndUnseenRedirects(t *testing.T) {
	f := load(t)
	for s, want := range map[string]Class{
		`git checkout x -- githooks`:                      ClassSelfPermission,
		`git restore --source=x githooks`:                 ClassSelfPermission,
		`git restore githooks`:                            ClassSelfPermission,
		`cat unseen.txt > specs/demo/requirements.md`:     ClassSpecSignoff,
		`cat unseen.txt >> specs/demo/kickoff-brief.md`:   ClassSpecSignoff,
		`{ echo a; cat x; } > specs/demo/requirements.md`: ClassSpecSignoff,
	} {
		if got, _ := classes(f, row, s); !got[want] {
			t.Errorf("%s: want %s, got %v", s, want, got)
		}
	}
	for _, s := range []string{`git checkout githooks`, `git checkout x -- README`, `echo hi >> specs/demo/requirements.md`,
		`cat unseen.txt > notes.md`} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%s: an ordinary call reached the floor: %v", s, got)
		}
	}
	// A printf format or an escape can spell text the call does not show.
	if got, _ := classes(f, row, `printf 'x\n' > specs/demo/kickoff-brief.md`); !got[ClassSpecSignoff] {
		t.Errorf("a printf escape into the brief: want spec-signoff, got %v", got)
	}
}

// The panel fixes, refined: a function named echo shows nothing, a heredoc
// shows its text, and an operand that is an expansion or a restore option's
// value is not judged as a path.
func TestPanelFixRefinements(t *testing.T) {
	f := load(t)
	for s, want := range map[string]Class{
		"echo() { cat evil; }; echo hi > specs/demo/requirements.md":       ClassSpecSignoff,
		"cat > specs/demo/requirements.md <<'EOF'\n**Status:** Ready\nEOF": ClassSpecSignoff,
		"printf() { cat evil; }; printf x >> specs/demo/kickoff-brief.md":  ClassSpecSignoff,
		// An expansion or glob may name a guarded file, so it asks.
		`git restore $f`:           ClassSelfPermission,
		`git checkout -- $f`:       ClassSelfPermission,
		`git checkout -- *`:        ClassSelfPermission,
		`git rm -- "$f"`:           ClassSelfPermission,
		`git restore -s $rev a.go`: ClassSelfPermission,
	} {
		if got, _ := classes(f, row, s); !got[want] {
			t.Errorf("%q: want %s, got %v", s, want, got)
		}
	}
	for _, s := range []string{
		`git restore -s githooks a.go`, `git restore --source githooks a.go`,
		"cat > specs/demo/requirements.md <<'EOF'\nhello\nEOF",
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%q: an ordinary call reached the floor: %v", s, got)
		}
	}
}

// An unquoted here-document delimiter lets the shell expand the body, so its
// text is not what the command shows; only a quoted delimiter shows it.
func TestUnquotedHeredocsAreUnseen(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		"cat > specs/demo/requirements.md <<EOF\n$(cat x)\nEOF",
		"cat > specs/demo/requirements.md <<-EOF\n\t$V\nEOF",
		"cat >> specs/demo/kickoff-brief.md <<EOF\nhello\nEOF",
	} {
		if got, _ := classes(f, row, s); !got[ClassSpecSignoff] {
			t.Errorf("%q: want spec-signoff, got %v", s, got)
		}
	}
	for _, s := range []string{
		"cat > specs/demo/requirements.md <<'EOF'\n$(cat x)\nEOF",
		"cat > specs/demo/requirements.md <<\"EOF\"\nhello\nEOF",
		"cat > specs/demo/requirements.md <<\\EOF\nhello\nEOF",
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%q: a quoted heredoc reached the floor: %v", s, got)
		}
	}
}

// Shown text, tightened again: only the stdin cat really reads counts, only
// the real echo, printf and cat count, and a script that sources, evaluates
// or defines aliases may redefine them. git restore's long options are read
// by git's own unique-prefix rule.
func TestShownTextAndRestorePrefixes(t *testing.T) {
	f := load(t)
	for s, want := range map[string]Class{
		"cat > specs/demo/requirements.md <<'EOF' <<X\nhello\nEOF\n$(cat x)\nX": ClassSpecSignoff,
		"cat <<'EOF' < /tmp/other > specs/demo/requirements.md\nhello\nEOF":     ClassSpecSignoff,
		`cat <<<'a' < /tmp/other > specs/demo/requirements.md`:                  ClassSpecSignoff,
		"./cat > specs/demo/requirements.md <<'EOF'\nhello\nEOF":                ClassSpecSignoff,
		`./echo hi > specs/demo/requirements.md`:                                ClassSpecSignoff,
		`source ./f; echo hi > specs/demo/requirements.md`:                      ClassSpecSignoff,
		`eval x; echo hi > specs/demo/requirements.md`:                          ClassSpecSignoff,
		`alias echo=cat; echo hi > specs/demo/requirements.md`:                  ClassSpecSignoff,
		`git restore --sour HEAD .`:                                             ClassSelfPermission,
		`git restore --so HEAD .`:                                               ClassSelfPermission,
	} {
		if got, _ := classes(f, row, s); !got[want] {
			t.Errorf("%q: want %s, got %v", s, want, got)
		}
	}
	for _, s := range []string{
		`/bin/echo hi > specs/demo/requirements.md`,
		"/usr/bin/cat > specs/demo/requirements.md <<'EOF'\nhello\nEOF",
		`git restore --sour githooks a.go`,
		`git restore --staged a.go`,
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%q: an ordinary call reached the floor: %v", s, got)
		}
	}
}

// A spec file named through ./ or a .. is still that spec file.
func TestSpecPathsAreCleaned(t *testing.T) {
	f := load(t)
	for _, s := range []string{`cat x > ./specs/demo/requirements.md`, `cat x > specs/x/../demo/requirements.md`} {
		if got, _ := classes(f, row, s); !got[ClassSpecSignoff] {
			t.Errorf("%s: want spec-signoff, got %v", s, got)
		}
	}
}

// What the polish pass after the panel fixes found: restore's bundled -s,
// shown text that quoting or escapes splice, a PATH that makes cat a session's
// file, and tee or sponge into a spec file.
func TestPolishAfterThePanelFixes(t *testing.T) {
	f := load(t)
	for s, want := range map[string]Class{
		`git restore -Ws HEAD~3 .`:                                               ClassSelfPermission,
		`git restore -qs HEAD~3 .`:                                               ClassSelfPermission,
		`git restore -WsHEAD~3 .`:                                                ClassSelfPermission,
		`printf '\x41nchor: x' >> specs/demo/kickoff-brief.md`:                   ClassSpecSignoff,
		`echo Anch""or: >> specs/demo/kickoff-brief.md`:                          ClassSpecSignoff,
		`printf '%s%s' Anch or: >> specs/demo/kickoff-brief.md`:                  ClassSpecSignoff,
		`echo -e '\x41nchor: x' >> specs/demo/kickoff-brief.md`:                  ClassSpecSignoff,
		`echo '**Status:** Rea''dy' > specs/demo/requirements.md`:                ClassSpecSignoff,
		"PATH=./bin:$PATH; cat <<'EOF' > specs/demo/requirements.md\nhello\nEOF": ClassSpecSignoff,
		"PATH=./bin cat <<'EOF' > specs/demo/requirements.md\nhello\nEOF":        ClassSpecSignoff,
		`export PATH=./bin; echo hi > specs/demo/requirements.md`:                ClassSpecSignoff,
		`echo hi | tee specs/demo/requirements.md`:                               ClassSpecSignoff,
		`cat x | tee -a specs/demo/kickoff-brief.md`:                             ClassSpecSignoff,
		`cat x | sponge specs/demo/requirements.md`:                              ClassSpecSignoff,
	} {
		if got, _ := classes(f, row, s); !got[want] {
			t.Errorf("%q: want %s, got %v", s, want, got)
		}
	}
	for _, s := range []string{
		`git restore -Ws githooks a.go`, `echo hi >> specs/demo/requirements.md`,
		`echo 'plain words' > specs/demo/requirements.md`, `echo hi | tee notes.md`,
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%q: an ordinary call reached the floor: %v", s, got)
		}
	}
}

// Every way a script can rebind a command name makes its writes unseen:
// PATH set by read, printf -v, a loop, mapfile, getopts or unset, and hash or
// enable binding a name directly; a locale-translated $"..." word is no
// plain word.
func TestNamesAScriptMayRebind(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`printf -v PATH /w; echo hi > specs/demo/kickoff-brief.md`,
		`read PATH < f; echo hi > specs/demo/requirements.md`,
		`for PATH in /w; do echo hi > specs/demo/requirements.md; done`,
		`mapfile PATH < f; echo hi > specs/demo/requirements.md`,
		`getopts x PATH; echo hi > specs/demo/requirements.md`,
		`unset PATH; echo hi > specs/demo/requirements.md`,
		`hash -p /w/echo echo; echo hi > specs/demo/requirements.md`,
		`enable -f ./x.so echo; echo hi > specs/demo/requirements.md`,
		`enable -n echo; echo hi > specs/demo/requirements.md`,
		`echo $"hello" > specs/demo/requirements.md`,
	} {
		if got, _ := classes(f, row, s); !got[ClassSpecSignoff] {
			t.Errorf("%q: want spec-signoff, got %v", s, got)
		}
	}
	if got, _ := classes(f, row, `echo hi > specs/demo/requirements.md`); len(got) > 0 {
		t.Errorf("plain echo into a spec file reached the floor: %v", got)
	}
}

// A setter's variable can come attached to its option (printf -vNAME,
// read -aNAME, a bundle such as read -raNAME); PATH there rebinds too.
func TestPATHAttachedToASetterOption(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`printf -vPATH /w; echo hi > specs/demo/requirements.md`,
		`read -aPATH < f; echo hi > specs/demo/requirements.md`,
		`read -raPATH < f; echo hi > specs/demo/requirements.md`,
	} {
		if got, _ := classes(f, row, s); !got[ClassSpecSignoff] {
			t.Errorf("%q: want spec-signoff, got %v", s, got)
		}
	}
	if got, _ := classes(f, row, `printf -vNAME x; echo hi > specs/demo/requirements.md`); len(got) > 0 {
		t.Errorf("setting another variable reached the floor: %v", got)
	}
}

func TestTranslatedHereString(t *testing.T) {
	f := load(t)
	s := `cat <<< $"hello" > specs/demo/requirements.md`
	if got, _ := classes(f, row, s); !got[ClassSpecSignoff] {
		t.Errorf("%q: want spec-signoff, got %v", s, got)
	}
	if got, _ := classes(f, row, `cat <<< "hello" > specs/demo/requirements.md`); len(got) > 0 {
		t.Errorf("a literal here-string reached the floor: %v", got)
	}
}

func TestRebindingBehindCommandOrBuiltin(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`command hash -p /w/echo echo; echo hi > specs/demo/requirements.md`,
		`builtin enable -n echo; echo hi > specs/demo/requirements.md`,
		`builtin printf -v PATH /w; echo hi > specs/demo/requirements.md`,
		`command -p read PATH < f; echo hi > specs/demo/requirements.md`,
		`command builtin eval x; echo hi > specs/demo/requirements.md`,
		`builtin source f; echo hi > specs/demo/requirements.md`,
	} {
		if got, _ := classes(f, row, s); !got[ClassSpecSignoff] {
			t.Errorf("%q: want spec-signoff, got %v", s, got)
		}
	}
	if got, _ := classes(f, row, `command printf -vNAME x; echo hi > specs/demo/requirements.md`); len(got) > 0 {
		t.Errorf("setting another variable behind command reached the floor: %v", got)
	}
}

// A here-string shows its text only when it is one plain word: quoting
// spliced into it, or an escape, can spell text the call does not show.
func TestHereStringShownOnlyWhenPlain(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`cat <<< "Anch"or: >> specs/demo/kickoff-brief.md`,
		`cat <<< 'Anch'or: >> specs/demo/kickoff-brief.md`,
		`cat <<< $'\x41nchor: x' >> specs/demo/kickoff-brief.md`,
		`cat <<< $'**Status:** R\x65ady' > specs/demo/requirements.md`,
	} {
		if got, _ := classes(f, row, s); !got[ClassSpecSignoff] {
			t.Errorf("%q: want spec-signoff, got %v", s, got)
		}
	}
	if got, _ := classes(f, row, `cat <<< 'hello there' > specs/demo/requirements.md`); len(got) > 0 {
		t.Errorf("a plain here-string reached the floor: %v", got)
	}
}

// A long script of shown writes is read whole: none of the writes reaches
// the floor, and a floor act after the last of them still does. A test may
// not time the reading on the real clock, so its allocations bound it
// instead: each shown write costs a bounded number, and ten times the writes
// no more than about ten times as many. A slowdown that allocates nothing is
// out of this test's sight; the hook's time limit asks rather than allows
// when a reading runs long.
func TestManyShownWritesRead(t *testing.T) {
	const perWrite, growth = 100, 12
	f := load(t)
	allocs := func(s string) float64 {
		c := bash(s + "git push --force origin x\n")
		return testing.AllocsPerRun(1, func() {
			pushed := false
			for _, h := range f.Classify(row, c) {
				pushed = pushed || h.Class == ClassForcePush
				if h.Class != ClassForcePush {
					t.Errorf("%d shown writes: %s reached the floor", strings.Count(s, "\n"), h.Class)
				}
			}
			if !pushed {
				t.Errorf("%d shown writes: the force push after them did not reach the floor", strings.Count(s, "\n"))
			}
		})
	}
	small, large := allocs(manyShownWrites[:len(manyShownWrites)/10]), allocs(manyShownWrites)
	if writes := strings.Count(manyShownWrites, "\n"); large > float64(perWrite*writes) {
		t.Errorf("%d shown writes made %.0f allocations, over %d per write", writes, large, perWrite)
	}
	if large > growth*small {
		t.Errorf("ten times the shown writes made %.1f times the allocations (%.0f against %.0f)", large/small, large, small)
	}
}

var manyShownWrites = strings.Repeat("echo a > /tmp/x\n", 20000)

func BenchmarkManyShownWrites(b *testing.B) {
	d, err := LoadDoc(gatesPath)
	if err != nil {
		b.Fatal(err)
	}
	f, c := New(d), bash(manyShownWrites)
	for b.Loop() {
		f.Classify(row, c)
	}
}

// The sign-off check reads a shown statement's words as the shell joins them,
// and restore's --pathspec-from-file takes a value that is not a path.
func TestShownWordsJoinedAndPathspecFileValue(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`echo 'Sign-off' record > specs/demo/requirements.md`,
		`echo Sign-off   record > specs/demo/kickoff-brief.md`,
		`echo 'Status:' Ready > specs/demo/requirements.md`,
	} {
		if got, certain := classes(f, row, s); !got[ClassSpecSignoff] || !certain {
			t.Errorf("%q: want a certain spec-signoff, got %v (certain %v)", s, got, certain)
		}
	}
	if got, _ := classes(f, row, `git restore --pathspec-from-file githooks a.go`); len(got) > 0 {
		t.Errorf("the value of --pathspec-from-file was judged as a path: %v", got)
	}
}

// Restoring from another commit with a pathspec that is not a plain literal
// path (magic, the top, a .. segment, a glob, or a list from a file) may
// restore the whole tree.
func TestRestorePathspecsThatMayBeWhole(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`git restore -s HEAD~3 ':!README.md'`,
		`git restore -s HEAD~3 ':^README.md'`,
		`git restore -s HEAD~3 ':(exclude)README.md'`,
		`git restore --source=HEAD~3 -- ':(glob)**'`,
		`git restore -s HEAD~3 -- ./.`,
		`git restore -s HEAD~3 src/..`,
		`git restore -s HEAD~3 ..`,
		`git restore -s HEAD~3 'src/*.go'`,
		`git restore -s HEAD~3 --pathspec-from-file=list`,
		`git checkout HEAD~3 -- ':!README.md'`,
	} {
		if got, _ := classes(f, row, s); !got[ClassSelfPermission] {
			t.Errorf("%q: want self-permission, got %v", s, got)
		}
	}
	for _, s := range []string{
		`git restore -s HEAD~3 a.go`, `git restore -s HEAD~3 -- src/a.go`, `git restore ':!README.md'`,
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%q: an ordinary restore reached the floor: %v", s, got)
		}
	}
}

// An in-place sed or perl edit writes what its script makes of the file, which
// the call does not show, so editing a spec file asks. It asks as unresolved:
// an open mission-control row edits a requirements file this way.
func TestInPlaceEditsOfSpecFilesAreUnseen(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`sed -i 's/Draft/R\x65ady/' specs/demo/requirements.md`,
		`sed --in-place 's/a/b/' specs/demo/kickoff-brief.md`,
		`gsed -i.bak 's/a/b/' specs/demo/requirements.md`,
		`perl -pi -e 's/a/b/' specs/demo/requirements.md`,
		`perl -i -pe 's/a/b/' specs/demo/kickoff-brief.md`,
		`sed -i 'y/Drft/Redy/' specs/demo/requirements.md`,
	} {
		if got, _ := classes(f, row, s); !got[ClassUnresolved] || got[ClassSpecSignoff] {
			t.Errorf("%q: want unresolved and no spec-signoff, got %v", s, got)
		}
	}
	for _, s := range []string{`sed 's/a/b/' specs/demo/requirements.md`, `sed -i 's/a/b/' notes.md`} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%q: an ordinary sed reached the floor: %v", s, got)
		}
	}
}

// A checkout's branch or revision is not a pathspec, whatever its spelling.
func TestCheckoutRevisionsAreNotPathspecs(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`git checkout -b "$name" origin/main`,
		`git checkout -b feat-$(date +%s) main`,
		`git checkout "$b" -- src/a.go`,
		`git checkout $(git rev-parse HEAD) -- a.go`,
		`git checkout --orphan "$name"`,
		`git checkout -t "$remote"`,
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%q: an ordinary checkout reached the floor: %v", s, got)
		}
	}
}

// Every in-place spelling of sed and perl counts: a bundle with a digit or
// another switch before i, and any unique prefix of sed's --in-place. A perl
// switch whose value holds an i (-Mstrict, -Ilib) edits nothing.
func TestInPlaceSpellings(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`perl -0pi -e 's/a/b/' specs/demo/requirements.md`,
		`perl -0777pi -e 's/a/b/' specs/demo/requirements.md`,
		`perl -lpi.bak -e 's/a/b/' specs/demo/kickoff-brief.md`,
		`sed --i s/a/b/ specs/demo/requirements.md`,
		`sed --in-pl=.bak s/a/b/ specs/demo/requirements.md`,
		`sed -ni s/a/b/p specs/demo/requirements.md`,
	} {
		if got, _ := classes(f, row, s); !got[ClassUnresolved] || got[ClassSpecSignoff] {
			t.Errorf("%q: want unresolved and no spec-signoff, got %v", s, got)
		}
	}
	for _, s := range []string{
		`perl -Mstrict -ne 'print' specs/demo/requirements.md`,
		`perl -Mwarnings -e 'print 1' specs/demo/kickoff-brief.md`,
		`perl -Ilib -ne 'print' specs/demo/requirements.md`,
		`perl -e 'print "i"' specs/demo/requirements.md`,
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%q: a read-only perl reached the floor: %v", s, got)
		}
	}
}

// A restore or checkout from another commit asks when it may reach a guarded
// file: a list of pathspecs read from a file, or a path that may be a
// directory holding one.
func TestSourceRestoresOfListsAndDirectories(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`git checkout HEAD~1 --pathspec-from-file=list`,
		`git checkout --pathspec-from-file=list HEAD~1`,
		`git restore -s HEAD~1 config`,
		`git restore -s HEAD~1 specs`,
		`git restore -s HEAD~1 src/`,
		`git checkout HEAD~1 hooks`,
		`git checkout HEAD~1 -- .claude`,
	} {
		if got, _ := classes(f, row, s); !got[ClassSelfPermission] {
			t.Errorf("%q: want self-permission, got %v", s, got)
		}
	}
	for _, s := range []string{
		`git restore -s HEAD~1 src/a.go`, `git checkout HEAD~1 -- README.md`, `git restore config`,
		`git checkout main`, `git checkout --pathspec-from-file=list`,
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%q: an ordinary call reached the floor: %v", s, got)
		}
	}
}

// Every shown statement's words reach the sign-off check, a later one's too.
func TestShownWordsOfEveryStatement(t *testing.T) {
	f := load(t)
	s := `echo x >> specs/demo/requirements.md; echo 'Status:' Ready > /tmp/z`
	if got, certain := classes(f, row, s); !got[ClassSpecSignoff] || !certain {
		t.Errorf("%q: want a certain spec-signoff, got %v (certain %v)", s, got, certain)
	}
}

// A checkout that makes a branch, in any spelling, names a start point and no
// pathspec; a checkout option's separate value is not an operand.
func TestCheckoutBranchesAndOptionValues(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`git checkout -qb "$n" "$base"`,
		`git checkout -fb new "$base"`,
		`git checkout -b new "$base"`,
		`git checkout --orphan new "$base"`,
		`git checkout -t -b new "$base"`,
		`git checkout --track=direct -b new "$base"`,
		`git checkout --pathspec-from-file list`,
		`git checkout --conflict diff3 config`,
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%q: an ordinary checkout reached the floor: %v", s, got)
		}
	}
	for _, s := range []string{
		`git checkout HEAD~1 --pathspec-from-file list`,
		`git restore -s HEAD~1 planwright`,
		`git restore -s HEAD~1 specs/demo`,
		`git restore -s HEAD~1 Config`,
		`git restore -s HEAD~1 doctrine`,
		`git restore -s HEAD~1 scripts`,
		`git restore -s HEAD~1 tests`,
		`git restore -s HEAD~1 .config`,
	} {
		if got, _ := classes(f, row, s); !got[ClassSelfPermission] {
			t.Errorf("%q: want self-permission, got %v", s, got)
		}
	}
}

// A switch that takes the rest of its word as a value ends the in-place scan,
// so an i in that value edits nothing; a bare -- is no in-place prefix.
func TestInPlaceScanStopsAtValues(t *testing.T) {
	f := load(t)
	for _, s := range []string{
		`perl -V:ivsize specs/demo/requirements.md`,
		`perl -e1if1 specs/demo/requirements.md`,
		`perl -E1if1 specs/demo/requirements.md`,
		`perl -mint -ne1 specs/demo/requirements.md`,
		`perl -xdir/i specs/demo/requirements.md`,
		`perl -d:Ti -ne1 specs/demo/requirements.md`,
		`perl -Di -ne1 specs/demo/requirements.md`,
		`perl -F:i -ane1 specs/demo/requirements.md`,
		`perl -Ci -ne1 specs/demo/requirements.md`,
		`sed -es/a/i/ specs/demo/requirements.md`,
		`sed -li -n p specs/demo/requirements.md`,
		`sed -n -- s/a/b/p specs/demo/requirements.md`,
	} {
		if got, _ := classes(f, row, s); len(got) > 0 {
			t.Errorf("%q: a read-only edit reached the floor: %v", s, got)
		}
	}
}
