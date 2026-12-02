package floor

import (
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
		{row, `sed -i s/a/b/ specs/demo/requirements.md`, "", false},
	} {
		got, certain := classes(f, c.row, c.s)
		switch {
		case c.want == "" && (got[ClassProtectedRewrite] || got[ClassRelease] || got[ClassSpecSignoff]):
			t.Errorf("%s: want none of the three, got %v", c.s, got)
		case c.want != "" && !got[c.want]:
			t.Errorf("%s: want %s, got %v", c.s, c.want, got)
		case c.want != "" && c.certain && !certain:
			t.Errorf("%s: want certain", c.s)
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
		if r := recover(); r == nil || !strings.Contains(r.(string), "floor:") {
			t.Errorf("a malformed data file did not stop the floor: %v", r)
		}
	}()
	mustLoad(parseTierRules("tower\tgit\tpush\tx\tdeny\ty"))
}
