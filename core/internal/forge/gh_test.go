package forge

import (
	"context"
	"encoding/json"
	"errors"
	"reflect"
	"strings"
	"testing"
)

const (
	repo = "acme/widgets"
	sha  = "c0ffee0000000000000000000000000000000000"
)

type sent struct {
	args  string
	stdin string
}

// fake answers each request by the first key its words contain, and keeps
// what it was sent.
type fake struct {
	answers  map[string]string
	fail     map[string]bool
	notFound map[string]bool
	hidden   map[string]bool
	gone     map[string]bool
	sent     []sent
}

func (f *fake) run(_ context.Context, stdin []byte, args ...string) ([]byte, error) {
	line := strings.Join(args, " ")
	f.sent = append(f.sent, sent{line, string(stdin)})
	for k := range f.notFound {
		if strings.Contains(line, k) {
			return nil, errors.New("gh: exit status 1: gh: Branch not protected (HTTP 404)")
		}
	}
	for k := range f.gone {
		if strings.Contains(line, k) {
			return nil, errors.New("gh: exit status 1: gh: Label does not exist (HTTP 404)")
		}
	}
	for k := range f.hidden {
		if strings.Contains(line, k) {
			return nil, errors.New("gh: exit status 1: gh: Not Found (HTTP 404)")
		}
	}
	for k := range f.fail {
		if strings.Contains(line, k) {
			return nil, errors.New("exit status 1")
		}
	}
	best := ""
	for k := range f.answers {
		if strings.Contains(line, k) && len(k) > len(best) {
			best = k
		}
	}
	return []byte(f.answers[best]), nil
}

func (f *fake) last() sent {
	if len(f.sent) == 0 {
		return sent{}
	}
	return f.sent[len(f.sent)-1]
}

const pullBody = `{"number":7,"user":{"login":"octocat","type":"User"},"draft":true,"state":"open","merged":false,
 "head":{"ref":"planwright/demo/task-1","sha":"c0ffee0000000000000000000000000000000000"},"base":{"ref":"main"},
 "title":"feat: x","labels":[{"name":"a"},{"name":"autorelease: pending"}]}`

func TestAPullRequestIsReadFromTheForge(t *testing.T) {
	f := &fake{answers: map[string]string{"pulls/7": pullBody}}
	g := NewGH(f.run)
	p, err := g.Pull(t.Context(), repo, "7")
	want := Pull{Number: "7", Author: "octocat", Draft: true, Open: true, Head: "planwright/demo/task-1", HeadSHA: sha,
		Base: "main", Title: "feat: x", Labels: []string{"a", "autorelease: pending"}}
	if err != nil || !reflect.DeepEqual(p, want) {
		t.Errorf("%+v, %v", p, err)
	}
	if f.last().args != "api repos/acme/widgets/pulls/7" {
		t.Errorf("asked %q", f.last().args)
	}
	for name, body := range map[string]string{
		"another pull request": strings.Replace(pullBody, `"number":7`, `"number":8`, 1),
		"no author":            strings.Replace(pullBody, `"user":{"login":"octocat","type":"User"}`, `"user":null`, 1),
		"not JSON":             "<html>",
	} {
		f.answers["pulls/7"] = body
		if _, err := g.Pull(t.Context(), repo, "7"); err == nil {
			t.Errorf("%s was read", name)
		}
	}
	f.fail = map[string]bool{"pulls/7": true}
	if _, err := g.Pull(t.Context(), repo, "7"); err == nil {
		t.Error("an unreadable forge was read")
	}
	for _, bad := range [][2]string{{"acme", "7"}, {repo, "0"}, {repo, "7/../8"}, {"acme/../x", "7"}, {repo, "-7"}} {
		if _, err := g.Pull(t.Context(), bad[0], bad[1]); err == nil {
			t.Errorf("%v was asked about", bad)
		}
	}
}

func TestABotIsToldFromAPerson(t *testing.T) {
	for user, want := range map[string]bool{
		`{"login":"octocat","type":"User"}`:        false,
		`{"login":"review","type":"Bot"}`:          true,
		`{"login":"review[bot]","type":"User"}`:    true,
		`{"login":"an-org","type":"Organization"}`: false,
	} {
		f := &fake{answers: map[string]string{"pulls/7": strings.Replace(pullBody, `{"login":"octocat","type":"User"}`, user, 1)}}
		p, err := NewGH(f.run).Pull(t.Context(), repo, "7")
		if err != nil || p.Automated != want {
			t.Errorf("%s: %v, %v", user, p.Automated, err)
		}
	}
}

func TestACommitsPullRequestsAndATagsCommitAreRead(t *testing.T) {
	merged := strings.Replace(pullBody, `"merged":false`, `"merged_at":"2026-01-01T00:00:00Z"`, 1)
	f := &fake{answers: map[string]string{"commits/" + sha + "/pulls": "[" + merged + "]", "commits/tags/v1.4.0": `{"sha":"` + sha + `"}`}}
	g := NewGH(f.run)
	ps, err := g.PullsFor(t.Context(), repo, sha)
	if err != nil || len(ps) != 1 || !ps[0].Merged {
		t.Errorf("%+v, %v", ps, err)
	}
	if got, err := g.TagCommit(t.Context(), repo, "v1.4.0"); err != nil || got != sha {
		t.Errorf("%q, %v", got, err)
	}
	if f.last().args != "api repos/acme/widgets/commits/tags/v1.4.0" {
		t.Errorf("asked %q", f.last().args)
	}
	f.answers["commits/tags/v1.4.0"] = `{"sha":"short"}`
	if _, err := g.TagCommit(t.Context(), repo, "v1.4.0"); err == nil {
		t.Error("a tag with no commit was read")
	}
	f.answers["commits/"+sha+"/pulls"] = `[{"number":0}]`
	if _, err := g.PullsFor(t.Context(), repo, sha); err == nil {
		t.Error("a list holding no pull request was read")
	}
	f.fail = map[string]bool{"commits/": true}
	if _, err := g.PullsFor(t.Context(), repo, sha); err == nil {
		t.Error("an unreadable forge was read")
	}
	if _, err := g.TagCommit(t.Context(), repo, "v1.4.0"); err == nil {
		t.Error("an unreadable forge was read")
	}
	if _, err := g.PullsFor(t.Context(), repo, "main"); err == nil {
		t.Error("a name that is no commit was asked about")
	}
	if _, err := g.TagCommit(t.Context(), repo, "--x"); err == nil {
		t.Error("an option was asked about as a tag")
	}
}

func thread(authors string, more bool) string {
	next := "false"
	if more {
		next = "true"
	}
	return `{"data":{"node":{"pullRequest":{"number":7,"repository":{"nameWithOwner":"acme/widgets"}},
	 "comments":{"pageInfo":{"hasNextPage":` + next + `},"nodes":[` + authors + `]}}}}`
}

func TestAThreadsPeopleAreRead(t *testing.T) {
	bot := `{"author":{"__typename":"Bot","login":"review"}}`
	person := `{"author":{"__typename":"User","login":"octocat"}}`
	f := &fake{answers: map[string]string{"graphql": thread(bot+","+person+","+person+`,{"author":null},{"author":{"__typename":"User","login":"x[bot]"}}`, false)}}
	g := NewGH(f.run)
	got, err := g.Thread(t.Context(), "PRRT_abc")
	want := Thread{Repo: repo, Pull: "7", People: []string{"octocat", "ghost"}}
	if err != nil || !reflect.DeepEqual(got, want) {
		t.Errorf("%+v, %v", got, err)
	}
	if !strings.HasSuffix(f.last().args, "-f id=PRRT_abc") || !strings.HasPrefix(f.last().args, "api graphql -f query=query(") {
		t.Errorf("asked %q", f.last().args)
	}
	f.answers["graphql"] = thread(bot, false)
	if got, err := g.Thread(t.Context(), "PRRT_abc"); err != nil || len(got.People) != 0 {
		t.Errorf("a thread only a bot wrote in: %+v, %v", got, err)
	}
	for name, body := range map[string]string{
		"a thread with more comments than were read": thread(bot, true),
		"a thread with no comment":                   thread("", false),
		"a node that is no thread":                   `{"data":{"node":{}}}`,
		"no node":                                    `{"data":{"node":null}}`,
	} {
		f.answers["graphql"] = body
		if _, err := g.Thread(t.Context(), "PRRT_abc"); err == nil {
			t.Errorf("%s was read", name)
		}
	}
	if _, err := g.Thread(t.Context(), "a b"); err == nil {
		t.Error("a thread id with a space was asked about")
	}
}

// REQ-D1.14: the forge's rules are read from the forge.
func TestTheRulesOnABranchAreRead(t *testing.T) {
	all := `[{"type":"pull_request"},{"type":"non_fast_forward"},{"type":"deletion"},{"type":"required_signatures"}]`
	f := &fake{answers: map[string]string{"repos/acme/widgets": `{"default_branch":"main"}`, "rules/branches/main": all}}
	g := NewGH(f.run)
	if b, err := g.DefaultBranch(t.Context(), repo); err != nil || b != "main" {
		t.Errorf("%q, %v", b, err)
	}
	r, err := g.Rules(t.Context(), repo, "main")
	if err != nil || len(r.Missing()) != 0 {
		t.Errorf("%+v, %v", r, err)
	}
	if len(f.sent) != 2 {
		t.Errorf("rules that hold all three asked for the protection too: %+v", f.sent)
	}

	// Each hold alone is missed, and the branch's own protection fills in.
	for name, c := range map[string]struct {
		rules, protection string
		missing           []string
	}{
		"no direct-push hold": {`[{"type":"non_fast_forward"},{"type":"deletion"}]`, "", []string{"a direct push"}},
		"no force-push hold":  {`[{"type":"update"},{"type":"deletion"}]`, "", []string{"a force-push"}},
		"no deletion hold":    {`[{"type":"pull_request"},{"type":"non_fast_forward"}]`, "", []string{"a deletion"}},
		"no rule at all":      {`[]`, "", []string{"a direct push", "a force-push", "a deletion"}},
		"the protection holds": {`[]`, `{"required_pull_request_reviews":{},"allow_force_pushes":{"enabled":false},"allow_deletions":{"enabled":false}}`,
			nil},
		"a protection that allows both": {`[]`, `{"allow_force_pushes":{"enabled":true},"allow_deletions":{"enabled":true}}`,
			[]string{"a direct push", "a force-push", "a deletion"}},
	} {
		f := &fake{answers: map[string]string{"rules/branches/main": c.rules, "branches/main/protection": c.protection}}
		if c.protection == "" {
			f.notFound = map[string]bool{"/protection": true}
		}
		r, err := NewGH(f.run).Rules(t.Context(), repo, "main")
		if err != nil || !reflect.DeepEqual(r.Missing(), c.missing) {
			t.Errorf("%s: missing %v, %v", name, r.Missing(), err)
		}
	}

	// A branch with no protection adds nothing; one whose protection cannot
	// be read is unreadable, never missing.
	f = &fake{answers: map[string]string{"rules/branches/main": `[]`}, fail: map[string]bool{"/protection": true}}
	if _, err := NewGH(f.run).Rules(t.Context(), repo, "main"); err == nil {
		t.Error("a protection that cannot be read was taken as none")
	}
	// The forge also answers 404 to a token that may not read protection.
	f = &fake{answers: map[string]string{"rules/branches/main": `[]`}, hidden: map[string]bool{"/protection": true}}
	if _, err := NewGH(f.run).Rules(t.Context(), repo, "main"); err == nil {
		t.Error("a protection hidden from the token was taken as none")
	}

	// Rules that cannot be read are an error, never a pass.
	f = &fake{fail: map[string]bool{"rules/branches": true}}
	if _, err := NewGH(f.run).Rules(t.Context(), repo, "main"); err == nil {
		t.Error("unreadable rules were read")
	}
	f = &fake{answers: map[string]string{"repos/acme/widgets": `{"default_branch":"../x"}`}}
	if _, err := NewGH(f.run).DefaultBranch(t.Context(), repo); err == nil {
		t.Error("a default branch that is no branch name was read")
	}
	f = &fake{fail: map[string]bool{"repos/": true}}
	if _, err := NewGH(f.run).DefaultBranch(t.Context(), repo); err == nil {
		t.Error("an unreadable repository was read")
	}
	if _, err := NewGH(f.run).Rules(t.Context(), repo, "a b"); err == nil {
		t.Error("a branch with a space was asked about")
	}
	if _, err := NewGH(f.run).DefaultBranch(t.Context(), "acme"); err == nil {
		t.Error("a repository with no owner was asked about")
	}
}

// Each act is one request with fixed words; its text travels on standard
// input, never as a word.
func TestEachActIsOneFixedRequest(t *testing.T) {
	title, body := "t", "b"
	for name, c := range map[string]struct {
		act   func(*GH) error
		args  string
		stdin string
	}{
		"open": {func(g *GH) error {
			return g.OpenPull(t.Context(), repo, "planwright/demo/task-1", "main", "feat: x", "the body")
		},
			"pr create --draft --repo acme/widgets --head planwright/demo/task-1 --base main --title feat: x --body-file -", "the body"},
		"edit": {func(g *GH) error { return g.EditPull(t.Context(), repo, "7", Edit{Title: &title, Body: &body}) },
			"api --method PATCH repos/acme/widgets/pulls/7 --input -", `{"body":"b","title":"t"}`},
		"label": {func(g *GH) error { return g.EditPull(t.Context(), repo, "7", Edit{Add: []string{"x"}}) },
			"api --method POST repos/acme/widgets/issues/7/labels --input -", `{"labels":["x"]}`},
		"review": {func(g *GH) error { return g.Review(t.Context(), repo, "7", "looks fine", nil) },
			"api --method POST repos/acme/widgets/pulls/7/reviews --input -", `{"body":"looks fine","event":"COMMENT"}`},
		"review with comments": {func(g *GH) error {
			return g.Review(t.Context(), repo, "7", "see inline", json.RawMessage(`[{"path":"a.go","line":3,"body":"here"}]`))
		}, "api --method POST repos/acme/widgets/pulls/7/reviews --input -",
			`{"body":"see inline","comments":[{"body":"here","line":3,"path":"a.go"}],"event":"COMMENT"}`},
		"ready": {func(g *GH) error { return g.Ready(t.Context(), repo, "7") }, "pr ready 7 --repo acme/widgets", ""},
		"merge": {func(g *GH) error { return g.Merge(t.Context(), repo, "7", "squash", sha) },
			"pr merge 7 --repo acme/widgets --squash --match-head-commit " + sha, ""},
		"reply": {func(g *GH) error { return g.Reply(t.Context(), "PRRT_abc", "done") },
			"api graphql -f query=" + replyMutation + " -f id=PRRT_abc -f body=done", ""},
		"comment": {func(g *GH) error { return g.Comment(t.Context(), repo, "7", "@octocat hello") },
			"api --method POST repos/acme/widgets/issues/7/comments --input -", `{"body":"@octocat hello"}`},
		"record": {func(g *GH) error {
			return g.Record(t.Context(), repo, Status{SHA: sha, Context: "planwright/review", State: "success", Description: "converged"})
		}, "api --method POST repos/acme/widgets/statuses/" + sha + " --input -",
			`{"context":"planwright/review","description":"converged","state":"success"}`},
		"release": {func(g *GH) error { return g.Release(t.Context(), repo, "v1.4.0", "v1.4.0", "notes") },
			"release create v1.4.0 --repo acme/widgets --verify-tag --title v1.4.0 --notes-file -", "notes"},
	} {
		f := &fake{}
		if err := c.act(NewGH(f.run)); err != nil {
			t.Errorf("%s: %v", name, err)
			continue
		}
		if len(f.sent) != 1 || f.last().args != c.args || f.last().stdin != c.stdin {
			t.Errorf("%s sent %+v", name, f.sent)
		}
		f = &fake{fail: map[string]bool{"": true}}
		if err := c.act(NewGH(f.run)); err == nil {
			t.Errorf("%s: a forge that refused passed", name)
		}
	}
}

// A label is removed on its own, so a label another session adds meanwhile
// is kept; a step that fails is named.
func TestALabelIsRemovedOnItsOwn(t *testing.T) {
	f := &fake{answers: map[string]string{"pulls/7": pullBody}}
	g := NewGH(f.run)
	if err := g.EditPull(t.Context(), repo, "7", Edit{Add: []string{"autorelease: tagged"}, Remove: []string{"autorelease: pending"}}); err != nil {
		t.Fatal(err)
	}
	if got := f.last(); got.args != "api --method DELETE repos/acme/widgets/issues/7/labels/autorelease:%20pending" || got.stdin != "" {
		t.Errorf("sent %+v", got)
	}
	f.fail = map[string]bool{"POST repos/acme/widgets/issues/7/labels": true}
	if err := g.EditPull(t.Context(), repo, "7", Edit{Add: []string{"x"}, Remove: []string{"a"}}); err == nil || !strings.Contains(err.Error(), "adding the labels") {
		t.Errorf("a failed label add: %v", err)
	}
	// The forge matches a label's name in any case, and a label already gone
	// is removed; a removal the forge refuses otherwise is named.
	f.fail = nil
	f.sent = nil
	if err := g.EditPull(t.Context(), repo, "7", Edit{Remove: []string{"Autorelease: Pending"}}); err != nil || len(f.sent) != 1 ||
		f.sent[0].args != "api --method DELETE repos/acme/widgets/issues/7/labels/Autorelease:%20Pending" {
		t.Errorf("removing a label in another case sent %+v, %v", f.sent, err)
	}
	f.gone = map[string]bool{"labels/gone": true}
	if err := g.EditPull(t.Context(), repo, "7", Edit{Remove: []string{"gone"}}); err != nil {
		t.Errorf("a label already gone: %v", err)
	}
	f.gone, f.hidden = nil, map[string]bool{"labels/a": true}
	if err := g.EditPull(t.Context(), repo, "7", Edit{Remove: []string{"a"}}); err == nil {
		t.Error("a pull request the token cannot see had its label removed")
	}
	f.hidden, f.fail = nil, map[string]bool{"DELETE": true}
	if err := g.EditPull(t.Context(), repo, "7", Edit{Remove: []string{"a"}}); err == nil || !strings.Contains(err.Error(), `removing the label "a"`) {
		t.Errorf("a refused removal: %v", err)
	}
	// A label that names no single label on the path (empty, or a dot
	// segment the path would resolve) is refused before anything is written.
	for _, l := range []string{"", ".", ".."} {
		f.fail, f.sent = nil, nil
		if err := g.EditPull(t.Context(), repo, "7", Edit{Title: &l, Remove: []string{l}}); err == nil || len(f.sent) != 0 {
			t.Errorf("removing the label %q sent %+v, %v", l, f.sent, err)
		}
	}
}

func TestAnActNamesOnlyWellFormedIdentifiers(t *testing.T) {
	g := NewGH((&fake{}).run)
	ctx := t.Context()
	for name, err := range map[string]error{
		"open":          g.OpenPull(ctx, repo, "--head", "main", "t", "b"),
		"edit":          g.EditPull(ctx, "acme", "7", Edit{}),
		"review":        g.Review(ctx, repo, "x", "b", nil),
		"comments":      g.Review(ctx, repo, "7", "b", json.RawMessage(`{"not":"a list"}`)),
		"ready":         g.Ready(ctx, repo, "7 --undo"),
		"merge":         g.Merge(ctx, repo, "7", "squash", "main"),
		"merge method":  g.Merge(ctx, repo, "7", "admin", sha),
		"reply":         g.Reply(ctx, "a b", "x"),
		"comment":       g.Comment(ctx, repo, "0", "x"),
		"record":        g.Record(ctx, repo, Status{SHA: "x", Context: "planwright/x", State: "success"}),
		"record state":  g.Record(ctx, repo, Status{SHA: sha, Context: "planwright/x", State: "green"}),
		"record's name": g.Record(ctx, repo, Status{SHA: sha, Context: "ci/build", State: "success"}),
		"release":       g.Release(ctx, repo, "-x", "t", "n"),
	} {
		if err == nil {
			t.Errorf("%s: a malformed identifier was sent", name)
		}
	}
}

func TestAReleasePullRequestCarriesItsVersion(t *testing.T) {
	for title, want := range map[string]bool{
		"chore(main): release 1.4.0":            true,
		"chore(main): release v1.4.0":           true,
		"chore: release planwright 1.4.0 (#12)": true,
		"release 1.4.0.":                        true,
		"release 11.4.0":                        false,
		"release 1.4.01":                        false,
		"release 1.4.0-rc1":                     false,
		"release 1.4.0.1":                       false,
		"release 2.1.4.0":                       false,
		"release dev1.4.0":                      false,
		"release":                               false,
	} {
		if got := Carries(title, "1.4.0"); got != want {
			t.Errorf("%q: %v", title, got)
		}
	}
	if Carries("release", "") {
		t.Error("no version was carried")
	}
}
