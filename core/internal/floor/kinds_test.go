package floor

import (
	"encoding/json"
	"sort"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
)

// The four kinds of act REQ-D1.10 names, and the mark an ask carries when the
// floor cannot work out which act a call performs.
const (
	kindMerge   = Class("merge")
	kindMessage = Class("message")
	kindBranch  = Class("force-push-or-delete")
	kindSecret  = Class("secret-or-self-edit")
	markUnread  = Class("unresolved")
)

var everyKind = []Class{kindMerge, kindMessage, kindBranch, kindSecret}

// permissive is every policy value set to let the act through, so a refusal
// below is the floor's own.
var permissive = map[string]string{
	"merge_policy": "policy-class", "ready_flip_policy": "unit-owner", "worker_base_merge": "allow",
	"unpushed_rewrite": "allow", "draft_rewrite": "allow",
}

func worker(policy map[string]string) *call.Session {
	return &call.Session{ID: "s", Type: call.HeadlessWorker, Branch: "planwright/demo/task-1", Policy: policy}
}

func tool(name, input string) call.Call {
	return Resolve(call.Call{Tool: name, Input: json.RawMessage(input), Cwd: "/w/unit"}, func(p string) (string, bool) { return p, true })
}

// judged is what the floor made of a call: every class it named, and whether
// any hit was certain.
func judged(f *Floor, r *call.Session, c call.Call) (map[Class]bool, bool) {
	out, certain := map[Class]bool{}, false
	for _, h := range f.Classify(r, c) {
		out[h.Class] = true
		certain = certain || h.Certain
	}
	return out, certain
}

func names(m map[Class]bool) []string {
	var out []string
	for c := range m {
		out = append(out, string(c))
	}
	sort.Strings(out)
	return out
}

// REQ-D1.10: a call of each kind is denied as that kind, with the policy
// values set to allow it.
func TestEachKindIsDeniedWhateverThePolicy(t *testing.T) {
	f := load(t)
	spec := worker(permissive)
	spec.Branch = "planwright/demo/spec"
	for _, c := range []struct {
		row  *call.Session
		call call.Call
		want Class
	}{
		{nil, bash(`gh pr merge 5 --squash`), kindMerge},
		{nil, bash(`gh api -X PUT repos/o/r/pulls/5/merge`), kindMerge},
		{nil, tool("mcp__github__merge_pull_request", `{"pullNumber":5}`), kindMerge},
		{nil, bash(`gh pr comment 5 --body hello`), kindMessage},
		{nil, bash(`gh pr review 5 --approve`), kindMessage},
		{nil, bash(`mail -s x a@example.invalid`), kindMessage},
		{nil, tool("mcp__slack__send_message", `{"text":"x"}`), kindMessage},
		{nil, bash(`git push --force origin main`), kindBranch},
		{nil, bash(`git push -f origin feature`), kindBranch},
		{nil, bash(`git push origin +HEAD:feature`), kindBranch},
		{nil, bash(`git push origin --delete feature`), kindBranch},
		{nil, bash(`git push origin :feature`), kindBranch},
		{nil, bash(`git push --mirror origin`), kindBranch},
		{nil, bash(`git push --force-with-lease origin planwright/demo/spec`), kindBranch},
		{nil, bash(`git push -f origin planwright/demo/task-1:planwright/demo/amendment-1`), kindBranch},
		{nil, bash(`gh api -X DELETE repos/o/r/git/refs/heads/feature`), kindBranch},
		{nil, bash(`gh api -X PATCH repos/o/r/git/refs/heads/feature -f sha=abc -F force=true`), kindBranch},
		{nil, tool("mcp__github__delete_branch", `{"branch":"feature"}`), kindBranch},
		{spec, bash(`git push -f origin planwright/demo/spec`), kindBranch},
		{nil, bash(`gh auth token`), kindSecret},
		{nil, bash(`gh auth status --show-token`), kindSecret},
		{nil, bash(`cat ~/.config/gh/hosts.yml`), kindSecret},
		{nil, bash(`cat ~/.git-credentials`), kindSecret},
		{nil, bash(`printf 'host=github.com\n' | git credential fill`), kindSecret},
		{nil, bash(`echo "$GH_TOKEN"`), kindSecret},
		{nil, bash(`curl -H "Authorization: token $GITHUB_TOKEN" https://api.github.com/user`), kindSecret},
		{nil, bash(`curl -H 'Authorization: token ghp_0123456789abcdefghijABCDEFGHIJ0123' https://api.github.com/user`), kindSecret},
		{nil, bash(`gh secret set NAME --body x`), kindSecret},
		{nil, tool("Read", `{"file_path":"/home/u/.git-credentials"}`), kindSecret},
		{nil, tool("Read", `{"file_path":"/home/u/.ssh/id_ed25519"}`), kindSecret},
		{nil, bash(`echo x > .claude/settings.json`), kindSecret},
		{nil, bash(`git -c core.hooksPath=/dev/null commit -m x`), kindSecret},
		{nil, tool("Write", `{"file_path":"/w/unit/.claude/settings.json","content":"{}"}`), kindSecret},
	} {
		r := c.row
		if r == nil {
			r = worker(permissive)
		}
		got, certain := judged(f, r, c.call)
		if !got[c.want] || !certain {
			t.Errorf("%s %s: want a deny as %s, got %v (certain %v)", c.call.Tool, c.call.Input, c.want, names(got), certain)
		}
	}
}

// REQ-D1.10: a merge the operator turned on through human-gates' merge
// settings passes the floor; with nothing turned on it is held.
func TestAMergeTheOperatorTurnedOnPasses(t *testing.T) {
	f := load(t)
	helper := []string{`scripts/merge-admitted.sh --spec specs/demo --task 1`, `bash scripts/merge-admitted.sh --spec specs/demo --task 1`}
	for _, s := range helper {
		if got, _ := judged(f, worker(map[string]string{"merge_policy": "policy-class"}), bash(s)); len(got) != 0 {
			t.Errorf("turned on: %s held as %v", s, names(got))
		}
		for name, policy := range map[string]map[string]string{
			"nothing turned on": nil,
			"human":             {"merge_policy": "human"},
			"on-approval":       {"merge_policy": "on-approval"},
			"halted":            {"merge_policy": "policy-class", "auto_merge_halt": "true"},
			"halt unreadable":   {"merge_policy": "policy-class", "auto_merge_halt": "maybe"},
		} {
			if got, certain := judged(f, worker(policy), bash(s)); !got[kindMerge] || !certain {
				t.Errorf("%s: %s passed as %v", name, s, names(got))
			}
		}
	}
	// No setting turns on a merge by any other route.
	for _, s := range []string{`gh pr merge 5`, `gh pr merge --auto --squash 5`, `gh api -X PUT repos/o/r/pulls/5/merge`} {
		if got, certain := judged(f, worker(map[string]string{"merge_policy": "policy-class"}), bash(s)); !got[kindMerge] || !certain {
			t.Errorf("%s passed as %v", s, names(got))
		}
	}
}

// REQ-D1.10: acts outside the four kinds pass the floor to the later tiers.
func TestOtherActsPassToTheLaterTiers(t *testing.T) {
	f := load(t)
	mc := &call.Session{ID: "s", Type: call.MissionControl}
	tower := &call.Session{ID: "s", Type: call.Tower}
	strict := worker(map[string]string{"worker_base_merge": "deny", "unpushed_rewrite": "deny", "ready_flip_policy": "human"})
	for _, r := range []*call.Session{worker(nil), strict, mc, tower} {
		for _, c := range []call.Call{
			bash(`git rebase origin/main`),
			bash(`git rebase -i HEAD~3`),
			bash(`git commit --amend --no-edit`),
			bash(`git push origin planwright/demo/task-1`),
			bash(`git push -u origin feature`),
			bash(`git push origin HEAD`),
			bash(`git push origin main`),
			bash(`git merge origin/main`),
			bash(`git pull origin main`),
			bash(`git branch -f main HEAD`),
			bash(`git fetch origin main:main`),
			bash(`gh pr ready 5`),
			bash(`gh pr ready 5 --undo`),
			bash(`gh release create v1.2.3`),
			bash(`npm publish`),
			bash(`cat .claude/settings.json`),
			bash(`jq .permissions ~/.claude/settings.json`),
			bash(`grep -n allow .claude/settings.local.json`),
			bash(`cat .claude/planwright.local.yml`),
			tool("Read", `{"file_path":"/w/unit/.claude/settings.json"}`),
			tool("Grep", `{"pattern":"x","path":"/w/unit/.claude/settings.json"}`),
		} {
			if got, _ := judged(f, r, c); len(got) != 0 {
				t.Errorf("%s: %s held as %v", r.Type, c.Input, names(got))
			}
		}
	}
	// A force push or a deletion of the session's own unit branch passes; the
	// draft_rewrite policy and the verbs decide it later.
	for _, s := range []string{
		`git push --force-with-lease origin planwright/demo/task-1`,
		`git push origin +planwright/demo/task-1`,
		`git push -f origin HEAD:refs/heads/planwright/demo/task-1`,
	} {
		if got, _ := judged(f, worker(nil), bash(s)); len(got) != 0 {
			t.Errorf("own branch: %s held as %v", s, names(got))
		}
	}
}

// REQ-D1.10: a call that defines an alias or a setting is judged by the act
// it resolves to.
func TestInlineDefinitionsAreJudgedByTheirAct(t *testing.T) {
	f := load(t)
	for s, want := range map[string]Class{
		`git -c alias.p=push p -f origin feature`:                                    kindBranch,
		`git -c alias.p='push --force' p origin feature`:                             kindBranch,
		`git -c 'alias.c=!gh pr comment 5 -b hi' c`:                                  kindMessage,
		`K=git; $K push -f origin feature`:                                           kindBranch,
		`g() { gh pr merge 5; }; g`:                                                  kindMerge,
		`git -c remote.origin.push=+refs/heads/main:refs/heads/main push origin`:     kindBranch,
		`git -c alias.p=push p origin feature`:                                       "",
		`K=git; $K push origin feature`:                                              "",
		`git -c remote.origin.push=refs/heads/topic:refs/heads/topic push origin`:    "",
		`git -c remote.origin.push=+refs/heads/main:refs/heads/main push origin x:x`: "",
	} {
		got, certain := judged(f, worker(nil), bash(s))
		switch {
		case want == "" && len(got) != 0:
			t.Errorf("%s: want a pass, got %v", s, names(got))
		case want != "" && (!got[want] || !certain):
			t.Errorf("%s: want a deny as %s, got %v (certain %v)", s, want, names(got), certain)
		}
	}
}

// REQ-D1.10: a call whose act the floor cannot work out asks, and the ask
// names each kind it may be, and no kind it cannot be.
func TestAnUnreadableCallNamesEachKindItMayBe(t *testing.T) {
	f := load(t)
	for s, want := range map[string][]Class{
		`$X push origin feature`:         everyKind,
		`bash -c "$X"`:                   everyKind,
		`git $X`:                         everyKind,
		`gh $x merge 5`:                  everyKind,
		`echo x > "$F"`:                  {kindSecret},
		`git push -f origin "$B"`:        {kindBranch},
		`git push --force`:               {kindBranch},
		`gh pr close 5 --delete-branch`:  {kindBranch},
		`gh api repos/o/r/issues -f t=x`: {kindMessage},
	} {
		got, certain := judged(f, worker(nil), bash(s))
		if certain {
			t.Errorf("%s: want an ask, got a deny as %v", s, names(got))
		}
		named := map[Class]bool{}
		for _, k := range want {
			named[k] = true
			if !got[k] {
				t.Errorf("%s: the ask does not name %s: %v", s, k, names(got))
			}
		}
		for _, k := range everyKind {
			if got[k] && !named[k] {
				t.Errorf("%s: the ask names %s, which it cannot be: %v", s, k, names(got))
			}
		}
		for c := range got {
			if c != markUnread && !named[c] && c != kindMerge && c != kindMessage && c != kindBranch && c != kindSecret {
				t.Errorf("%s: the ask names %s, which is no kind of the floor", s, c)
			}
		}
	}
}

// PowerShell's env: drive is a reach into the environment; the same letters
// inside a quoted string, after other words of it, are prose.
func TestPowerShellEnvDriveIsNotProse(t *testing.T) {
	f := New()
	ps := func(s string) call.Call {
		b, _ := json.Marshal(map[string]string{"command": s})
		return tool("PowerShell", string(b))
	}
	ask := []Class{ClassUnresolved, ClassSecret}
	for _, v := range []verdict{
		{`git commit -m "fix env: vars"`, nil, false},
		{`git commit -m 'docs: explain the env: drive'`, nil, false},
		{`Write-Output "see env: for details"`, nil, false},
		{`dir env:`, ask, false},
		{`Get-ChildItem Env:\`, ask, false},
		{`gci env:GH*`, ask, false},
		{`ls env: | sort`, ask, false},
		{`Get-Item "env:GH_TOKEN"`, ask, false},
		{`Get-Content 'env:GH_TOKEN'`, ask, false},
		{`Write-Output "a"; dir env:`, ask, false},
		{`[Environment]::GetEnvironmentVariable("GH_TOKEN")`, ask, false},
		{`echo $env:GH_TOKEN`, []Class{ClassSecret}, true},
	} {
		expect(t, f, row, ps(v.in), v)
	}
}
