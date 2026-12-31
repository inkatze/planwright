package forge

import (
	"strings"
	"testing"
)

const openPage = `[{"number":7,"user":{"login":"octocat","type":"User"},"draft":true,"state":"open",
 "head":{"ref":"planwright/demo/task-1","sha":"` + sha + `","repo":{"full_name":"acme/widgets"}},"base":{"ref":"main","repo":{"full_name":"acme/gadgets"}},"title":"a"},
 {"number":8,"user":{"login":"octocat","type":"User"},"state":"open",
 "head":{"ref":"planwright/demo/task-2","sha":"` + sha + `","repo":null},"base":{"ref":"main","repo":{"full_name":"acme/gadgets"}},"title":"b"}]`

func TestOpenPullRequestsAreListedAcrossPages(t *testing.T) {
	f := &fake{answers: map[string]string{"/pulls?state=open": openPage + "\n" + strings.ReplaceAll(openPage, `"number":`, `"number":1`)}}
	got, err := NewGH(f.run).OpenPulls(t.Context(), repo)
	if err != nil {
		t.Fatal(err)
	}
	var ns []string
	for _, p := range got {
		ns = append(ns, p.Number+"@"+p.HeadRepo+">"+p.BaseRepo)
	}
	if want := "7@acme/widgets>acme/gadgets 8@>acme/gadgets 17@acme/widgets>acme/gadgets 18@>acme/gadgets"; strings.Join(ns, " ") != want {
		t.Errorf("listed %q, want %q", ns, want)
	}
	if !strings.Contains(f.last().args, "--paginate") {
		t.Errorf("asked %q", f.last().args)
	}
}

func TestNoOpenPullRequestIsAnAnswerAndNoAnswerIsNot(t *testing.T) {
	if got, err := NewGH((&fake{answers: map[string]string{"/pulls": "[]"}}).run).OpenPulls(t.Context(), repo); err != nil || len(got) != 0 {
		t.Errorf("an empty list: %v, %v", got, err)
	}
	for what, f := range map[string]*fake{
		"a refusal":           {fail: map[string]bool{"/pulls": true}},
		"nothing":             {answers: map[string]string{"/pulls": ""}},
		"another form":        {answers: map[string]string{"/pulls": `{"message":"x"}`}},
		"a null page":         {answers: map[string]string{"/pulls": "null"}},
		"one into nowhere":    {answers: map[string]string{"/pulls": strings.Replace(openPage, `"repo":{"full_name":"acme/gadgets"}`, `"repo":null`, 1)}},
		"a nameless one":      {answers: map[string]string{"/pulls": `[{"number":7}]`}},
		"one that has closed": {answers: map[string]string{"/pulls": strings.Replace(openPage, `"state":"open"`, `"state":"closed"`, 1)}},
	} {
		if got, err := NewGH(f.run).OpenPulls(t.Context(), repo); err == nil {
			t.Errorf("%s: listed %v", what, got)
		}
	}
	f := &fake{}
	if _, err := NewGH(f.run).OpenPulls(t.Context(), "acme/../x"); err == nil || len(f.sent) != 0 {
		t.Errorf("a malformed repository: %v, sent %v", err, f.sent)
	}
}
