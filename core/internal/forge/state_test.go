package forge

import (
	"reflect"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"
)

const (
	first = "a000000000000000000000000000000000000000"
	head7 = "c0ffee0000000000000000000000000000000000"
)

const statePull = `{"number":7,"user":{"login":"octocat","type":"User"},"draft":true,"state":"open","merged":false,
 "head":{"ref":"planwright/flight/fix-x","sha":"` + head7 + `","repo":{"full_name":"acme/widgets"}},"base":{"ref":"main"},"title":"fix: x","labels":[],
 "changed_files":3}`

// Two pages of the file list, as gh --paginate prints them: one JSON array a
// page, back to back. A rename names the path it came from.
const stateFiles = `[{"filename":"scripts/x.sh","status":"modified"},{"filename":"docs/new.md","status":"renamed","previous_filename":"docs/old.md"}]
[{"filename":"skills/polish/SKILL.md","status":"added"}]`

const stateGraph = `{"data":{"repository":{"pullRequest":{"headRefOid":"` + head7 + `","commits":{"totalCount":2,"nodes":[
 {"commit":{"oid":"` + first + `","status":null,"checkSuites":{"totalCount":1,"nodes":[
   {"workflowRun":{"workflow":{"name":"pr-agent"}},"checkRuns":{"totalCount":1,"nodes":[
     {"name":"PR-Agent","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-12-18T10:01:00Z"}]}}]}}},
 {"commit":{"oid":"` + head7 + `","status":{"contexts":[{"context":"planwright/pre-ready-flip","state":"EXPECTED","createdAt":"2026-12-18T10:05:00Z"}]},
  "checkSuites":{"totalCount":2,"nodes":[
   {"workflowRun":{"workflow":{"name":"ci"}},"checkRuns":{"totalCount":2,"nodes":[
     {"name":"test","status":"IN_PROGRESS","conclusion":null,"startedAt":"2026-12-18T10:06:00Z"},
     {"name":"lint","status":"COMPLETED","conclusion":"failure","startedAt":"2026-12-18T10:06:00Z"}]}},
   {"workflowRun":null,"checkRuns":{"totalCount":1,"nodes":[
     {"name":"cubic","status":"COMPLETED","conclusion":"NEUTRAL","startedAt":null}]}}]}}}]}}}}}`

func stateFake() *fake {
	return &fake{answers: map[string]string{"pulls/7": statePull, "pulls/7/files": stateFiles, "graphql": stateGraph}}
}

func TestAPullRequestsStateIsReadWhole(t *testing.T) {
	f := stateFake()
	g := NewGH(f.run)
	st, err := g.State(t.Context(), repo, "7")
	if err != nil {
		t.Fatal(err)
	}
	if !st.Whole || st.Why != "" {
		t.Errorf("not whole: %q", st.Why)
	}
	if st.HeadSHA != head7 || st.Head != "planwright/flight/fix-x" || !st.Open || !st.Draft {
		t.Errorf("the pull request: %+v", st.Pull)
	}
	if st.HeadRepo != "acme/widgets" {
		t.Errorf("the head's repository: %q", st.HeadRepo)
	}
	f.answers["pulls/7"] = strings.Replace(statePull, `"repo":{"full_name":"acme/widgets"}`, `"repo":null`, 1)
	if gone, err := g.State(t.Context(), repo, "7"); err != nil || gone.HeadRepo != "" {
		t.Errorf("a deleted head repository: %q, %v", gone.HeadRepo, err)
	}
	f.answers["pulls/7"] = statePull
	if want := []string{"scripts/x.sh", "docs/new.md", "docs/old.md", "skills/polish/SKILL.md"}; !reflect.DeepEqual(st.Paths, want) {
		t.Errorf("paths %q", st.Paths)
	}
	ts := func(s string) time.Time { v, _ := time.Parse(time.RFC3339, s); return v }
	want := []CommitState{
		{SHA: first, Checks: []CheckRun{{Name: "PR-Agent", Workflow: "pr-agent", Suite: 1, State: CheckSuccess, At: ts("2026-12-18T10:01:00Z")}}},
		{SHA: head7, Checks: []CheckRun{
			{Name: "planwright/pre-ready-flip", Status: true, State: CheckPending, At: ts("2026-12-18T10:05:00Z")},
			{Name: "test", Workflow: "ci", Suite: 1, State: CheckPending, At: ts("2026-12-18T10:06:00Z")},
			{Name: "lint", Workflow: "ci", Suite: 1, State: "FAILURE", At: ts("2026-12-18T10:06:00Z")},
			{Name: "cubic", Suite: 2, State: CheckNeutral},
		}},
	}
	if !reflect.DeepEqual(st.Commits, want) {
		t.Errorf("commits\n%+v\nwant\n%+v", st.Commits, want)
	}
	var graph string
	for _, s := range f.sent {
		if strings.Contains(s.args, "graphql") {
			graph = s.args
		}
	}
	for _, word := range []string{"owner=acme", "name=widgets", "number=7"} {
		if !strings.Contains(graph, word) {
			t.Errorf("the query does not name %s: %q", word, graph)
		}
	}
}

// core-rewrite REQ-A1.3: a part read short, or read for another head, makes
// the state not whole, naming why; an unreadable part fails the read.
func TestAStateReadShortIsNotWhole(t *testing.T) {
	for name, c := range map[string]struct {
		key, from, to, says string
	}{
		"fewer files than the count": {"pulls/7", `"changed_files":3`, `"changed_files":4`, "file list"},
		"more commits than read":     {"graphql", `"commits":{"totalCount":2`, `"commits":{"totalCount":101`, "commits"},
		"a suite's runs cut short":   {"graphql", `"checkRuns":{"totalCount":2`, `"checkRuns":{"totalCount":102`, "check runs"},
		"suites cut short":           {"graphql", `"checkSuites":{"totalCount":2`, `"checkSuites":{"totalCount":21`, "check suites"},
		"another head":               {"graphql", `"headRefOid":"` + head7, `"headRefOid":"` + first, "head moved"},
	} {
		f := stateFake()
		f.answers[c.key] = strings.Replace(f.answers[c.key], c.from, c.to, 1)
		st, err := NewGH(f.run).State(t.Context(), repo, "7")
		if err != nil || st.Whole || !strings.Contains(st.Why, c.says) {
			t.Errorf("%s: whole %v, why %q, %v", name, st.Whole, st.Why, err)
		}
	}
	for _, key := range []string{"pulls/7/files", "graphql"} {
		f := stateFake()
		f.fail = map[string]bool{key: true}
		if _, err := NewGH(f.run).State(t.Context(), repo, "7"); err == nil {
			t.Errorf("an unreadable %s was read", key)
		}
		f = stateFake()
		f.answers[key] = "<html>"
		if _, err := NewGH(f.run).State(t.Context(), repo, "7"); err == nil {
			t.Errorf("a malformed %s was read", key)
		}
	}
	if _, err := NewGH(stateFake().run).State(t.Context(), "acme", "7"); err == nil {
		t.Error("a malformed repository was asked about")
	}
	for name, c := range map[string]struct{ key, from, to string }{
		"an answer for another pull request": {"pulls/7", `"number":7`, `"number":8`},
		"no pull request in the graph":       {"graphql", `"pullRequest":{`, `"pullRequest":null,"x":{`},
	} {
		f := stateFake()
		f.answers[c.key] = strings.Replace(f.answers[c.key], c.from, c.to, 1)
		if _, err := NewGH(f.run).State(t.Context(), repo, "7"); err == nil {
			t.Errorf("%s was read", name)
		}
	}
}

// The forge refuses, before running it, a query whose nested pages could
// hold more than 500,000 nodes: each connection counts its page size times
// the page sizes of the connections it sits in.
func TestTheStateQueryStaysUnderTheForgesNodeLimit(t *testing.T) {
	sizes := regexp.MustCompile(`\((?:first|last):([0-9]+)\)`).FindAllStringSubmatch(stateQuery, -1)
	if len(sizes) != 3 {
		t.Fatalf("the query nests %d connections, the count below reads three in a chain", len(sizes))
	}
	nodes, product := 0, 1
	var pages []int
	for _, m := range sizes {
		n, err := strconv.Atoi(m[1])
		if err != nil {
			t.Fatal(err)
		}
		pages = append(pages, n)
		product *= n
		nodes += product
	}
	if nodes > 500000 {
		t.Errorf("the query may return %d nodes", nodes)
	}
	if want := []int{commitCap, suiteCap, runCap}; !reflect.DeepEqual(pages, want) {
		t.Errorf("the query's pages %v are not the caps %v", pages, want)
	}
}

func TestACommitsFilesAreRead(t *testing.T) {
	f := &fake{answers: map[string]string{"commits/" + first: `{"sha":"` + first + `","files":[{"filename":"a.go"},{"filename":"b.go","previous_filename":"c.go"}]}
{"sha":"` + first + `","files":[{"filename":"d.go"}]}`}}
	paths, err := NewGH(f.run).CommitPaths(t.Context(), repo, first)
	if err != nil || !reflect.DeepEqual(paths, []string{"a.go", "b.go", "c.go", "d.go"}) {
		t.Errorf("%q, %v", paths, err)
	}
	if got := f.last().args; got != "api --paginate repos/acme/widgets/commits/"+first {
		t.Errorf("asked %q", got)
	}
	f.answers["commits/"+first] = `{"sha":"` + head7 + `","files":[]}`
	if _, err := NewGH(f.run).CommitPaths(t.Context(), repo, first); err == nil {
		t.Error("another commit's files were taken")
	}
	// A clean merge lists no files against its parents, which is not "it
	// changes nothing".
	f.answers["commits/"+first] = `{"sha":"` + first + `","parents":[{"sha":"` + head7 + `"},{"sha":"` + head7 + `"}],"files":[]}`
	if _, err := NewGH(f.run).CommitPaths(t.Context(), repo, first); err == nil {
		t.Error("a merge commit's files were taken")
	}
	if _, err := NewGH(f.run).CommitPaths(t.Context(), repo, "HEAD"); err == nil {
		t.Error("a name that is no commit was asked about")
	}
}

// The repository's settings layer is read as a commit holds it, named by its
// id alone, never a branch or tag name; a commit holding none reads as nil,
// and any other failure is an error.
func TestTheSettingsLayerIsReadAsACommitHoldsIt(t *testing.T) {
	f := &fake{answers: map[string]string{"contents/.claude/planwright.yml": "operator_facing_paths: docs/*\n"}}
	g := NewGH(f.run)
	body, err := g.SettingsLayer(t.Context(), repo, head7)
	if err != nil || string(body) != "operator_facing_paths: docs/*\n" {
		t.Errorf("%q, %v", body, err)
	}
	if got := f.last().args; got != "api -H Accept: application/vnd.github.raw+json repos/acme/widgets/contents/.claude/planwright.yml?ref="+head7 {
		t.Errorf("asked %q", got)
	}
	f.answers["contents/.claude/planwright.yml"] = ""
	if body, err := g.SettingsLayer(t.Context(), repo, head7); err != nil || body == nil || len(body) != 0 {
		t.Errorf("an empty committed file: %q, %v", body, err)
	}
	f.hidden = map[string]bool{"contents/.claude": true}
	f.answers["contents?ref="] = "[]"
	if body, err := g.SettingsLayer(t.Context(), repo, head7); err != nil || body != nil {
		t.Errorf("a ref committing none: %q, %v", body, err)
	}
	if got := f.last().args; got != "api repos/acme/widgets/contents?ref="+head7 {
		t.Errorf("the ref's readability was asked as %q", got)
	}
	f.hidden = map[string]bool{"contents": true}
	if body, err := g.SettingsLayer(t.Context(), repo, head7); err == nil {
		t.Errorf("a 404 for a ref whose contents cannot be read either was read as no layer: %q", body)
	}
	f.hidden, f.fail = map[string]bool{"contents/.claude": true}, map[string]bool{"contents?ref=": true}
	if body, err := g.SettingsLayer(t.Context(), repo, head7); err == nil {
		t.Errorf("a 404 whose ref could not be proven readable was read as no layer: %q", body)
	}
	f.hidden, f.fail = nil, map[string]bool{"contents/": true}
	if _, err := g.SettingsLayer(t.Context(), repo, head7); err == nil {
		t.Error("a failed read was read as no layer")
	}
	f.fail = nil
	for _, ref := range []string{"", "main", "release/2026", "../main", "-x"} {
		if _, err := g.SettingsLayer(t.Context(), repo, ref); err == nil {
			t.Errorf("ref %q, no commit id, was asked about", ref)
		}
	}
}

// A branch's head is read through the branch's own ref, which no tag of the
// same name can answer for, and must name a commit.
func TestABranchHeadIsReadThroughItsOwnRef(t *testing.T) {
	f := &fake{answers: map[string]string{"git/ref/heads/main": `{"ref":"refs/heads/main","object":{"sha":"` + head7 + `","type":"commit"}}`}}
	g := NewGH(f.run)
	if sha, err := g.BranchHead(t.Context(), repo, "main"); err != nil || sha != head7 {
		t.Errorf("%q, %v", sha, err)
	}
	if got := f.last().args; got != "api repos/acme/widgets/git/ref/heads/main" {
		t.Errorf("asked %q", got)
	}
	for name, answer := range map[string]string{
		"a tag object":       `{"ref":"refs/heads/main","object":{"sha":"` + head7 + `","type":"tag"}}`,
		"another ref":        `{"ref":"refs/tags/main","object":{"sha":"` + head7 + `","type":"commit"}}`,
		"no commit id":       `{"ref":"refs/heads/main","object":{"sha":"main","type":"commit"}}`,
		"a list of prefixes": `[{"ref":"refs/heads/main-x","object":{"sha":"` + head7 + `","type":"commit"}}]`,
	} {
		f.answers["git/ref/heads/main"] = answer
		if sha, err := g.BranchHead(t.Context(), repo, "main"); err == nil {
			t.Errorf("%s: read %q", name, sha)
		}
	}
	for _, branch := range []string{"", "../main", "-x"} {
		if _, err := g.BranchHead(t.Context(), repo, branch); err == nil {
			t.Errorf("branch %q was asked about", branch)
		}
	}
}

// A file is read only at a commit and only by a plain path.
func TestAFileIsReadOnlyByAPlainPath(t *testing.T) {
	f := &fake{answers: map[string]string{"contents/config/x": "a\n"}}
	g := NewGH(f.run)
	if b, err := g.File(t.Context(), repo, "config/x", head7); err != nil || string(b) != "a\n" {
		t.Errorf("%q, %v", b, err)
	}
	asked := len(f.sent)
	for _, path := range []string{"", "/etc/passwd", "../x", "a//b", "a b", "-x", "config/x?ref=main"} {
		if _, err := g.File(t.Context(), repo, path, head7); err == nil {
			t.Errorf("path %q was asked about", path)
		}
		if _, err := g.CommitsTouching(t.Context(), repo, path, head7); err == nil {
			t.Errorf("the commits of path %q were asked about", path)
		}
	}
	if _, err := g.CommitsTouching(t.Context(), repo, "config/x", "main"); err == nil || len(f.sent) != asked {
		t.Error("a name that is no commit was asked about")
	}
}

func TestTheCommitsTouchingAFileAreReadNewestFirst(t *testing.T) {
	f := &fake{answers: map[string]string{"commits?": `[{"sha":"` + head7 + `"}][{"sha":"` + sha + `"}]`}}
	g := NewGH(f.run)
	got, err := g.CommitsTouching(t.Context(), repo, "config/x", head7)
	if err != nil || len(got) != 2 || got[0] != head7 || got[1] != sha {
		t.Errorf("%q, %v", got, err)
	}
	if want := "api --paginate repos/acme/widgets/commits?per_page=100&path=config%2Fx&sha=" + head7; f.last().args != want {
		t.Errorf("asked %q, want %q", f.last().args, want)
	}
	f.answers["commits?"] = `[{"sha":"main"}]`
	if _, err := g.CommitsTouching(t.Context(), repo, "config/x", head7); err == nil {
		t.Error("an answer naming no commit was read")
	}
}

// A merge is who merged a pull request and when; an automated account's names
// nobody, and one that is open or answers for another is no merge.
func TestAMergeIsReadWithWhoMadeIt(t *testing.T) {
	answer := func(who, kind, at string) string {
		return `{"number":7,"merged":true,"merged_at":"` + at + `","merged_by":{"login":"` + who + `","type":"` + kind + `"},"base":{"ref":"main"}}`
	}
	const at = "2026-01-02T03:04:05Z"
	for _, c := range []struct {
		answer, by string
		merged     bool
	}{
		{answer("octocat", "User", at), "octocat", true},
		{answer("robot", "Bot", at), "", true},
		{answer("robot[bot]", "User", at), "", true},
		{`{"number":7,"merged":true,"merged_at":"` + at + `","merged_by":null,"base":{"ref":"main"}}`, "", true},
		{answer("octocat", "User", "soon"), "", false},
		{`{"number":7,"merged":false,"merged_at":null,"base":{"ref":"main"}}`, "", false},
	} {
		f := &fake{answers: map[string]string{"pulls/7": c.answer}}
		m, ok, err := NewGH(f.run).MergeOf(t.Context(), repo, "7")
		if err != nil || ok != c.merged || m.By != c.by || ok && (m.Base != "main" || m.At.Format(time.RFC3339) != at) {
			t.Errorf("%s: read %+v, %v, %v", c.answer, m, ok, err)
		}
	}
	f := &fake{answers: map[string]string{"pulls/8": answer("octocat", "User", at)}}
	if _, _, err := NewGH(f.run).MergeOf(t.Context(), repo, "8"); err == nil {
		t.Error("an answer for another pull request was read")
	}
}
