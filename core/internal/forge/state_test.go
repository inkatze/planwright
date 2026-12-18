package forge

import (
	"reflect"
	"strings"
	"testing"
	"time"
)

const (
	first = "a000000000000000000000000000000000000000"
	head7 = "c0ffee0000000000000000000000000000000000"
)

const statePull = `{"number":7,"user":{"login":"octocat","type":"User"},"draft":true,"state":"open","merged":false,
 "head":{"ref":"planwright/flight/fix-x","sha":"` + head7 + `"},"base":{"ref":"main"},"title":"fix: x","labels":[],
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
	if want := []string{"scripts/x.sh", "docs/new.md", "docs/old.md", "skills/polish/SKILL.md"}; !reflect.DeepEqual(st.Paths, want) {
		t.Errorf("paths %q", st.Paths)
	}
	ts := func(s string) time.Time { v, _ := time.Parse(time.RFC3339, s); return v }
	want := []CommitState{
		{SHA: first, Checks: []CheckRun{{Name: "PR-Agent", Workflow: "pr-agent", State: CheckSuccess, At: ts("2026-12-18T10:01:00Z")}}},
		{SHA: head7, Checks: []CheckRun{
			{Name: "planwright/pre-ready-flip", State: CheckPending, At: ts("2026-12-18T10:05:00Z")},
			{Name: "test", Workflow: "ci", State: CheckPending, At: ts("2026-12-18T10:06:00Z")},
			{Name: "lint", Workflow: "ci", State: "FAILURE", At: ts("2026-12-18T10:06:00Z")},
			{Name: "cubic", State: CheckNeutral},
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
		"suites cut short":           {"graphql", `"checkSuites":{"totalCount":2`, `"checkSuites":{"totalCount":51`, "check suites"},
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
	if _, err := NewGH(f.run).CommitPaths(t.Context(), repo, "HEAD"); err == nil {
		t.Error("a name that is no commit was asked about")
	}
}
