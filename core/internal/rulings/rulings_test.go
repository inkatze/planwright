package rulings

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/liveswitch"
)

const (
	repo  = "acme/widgets"
	one   = "00000000000000aa"
	two   = "00000000000000bb"
	three = "00000000000000cc"
)

var at = time.Date(2026, 12, 23, 9, 0, 0, 0, time.UTC)

// hub is a forge holding one repository, its commits newest first.
type hub struct {
	t       *testing.T
	commits []string
	files   map[string]string
	pulls   map[string][]forge.Pull
	merges  map[string]forge.Merge
	fail    string
}

func (h *hub) asked(what, of string) error {
	h.t.Helper()
	if of != repo {
		h.t.Errorf("asked %s of %s", what, of)
	}
	if h.fail == what {
		return errors.New("the forge is down")
	}
	return nil
}

func (h *hub) DefaultBranch(_ context.Context, of string) (string, error) {
	return "main", h.asked("branch", of)
}

func (h *hub) BranchHead(_ context.Context, of, branch string) (string, error) {
	if branch != "main" {
		h.t.Errorf("read the head of %s", branch)
	}
	return h.commits[0], h.asked("head", of)
}

func (h *hub) File(_ context.Context, of, path, ref string) ([]byte, error) {
	if path != File {
		h.t.Errorf("read %s", path)
	}
	body, ok := h.files[ref]
	if !ok {
		return nil, h.asked("file", of)
	}
	return []byte(body), h.asked("file", of)
}

func (h *hub) CommitsTouching(_ context.Context, of, _, _ string) ([]string, error) {
	return h.commits, h.asked("commits", of)
}

func (h *hub) PullsFor(_ context.Context, of, sha string) ([]forge.Pull, error) {
	return h.pulls[sha], h.asked("pulls", of)
}

func (h *hub) MergeOf(_ context.Context, of, n string) (forge.Merge, bool, error) {
	m, ok := h.merges[n]
	return m, ok, h.asked("merge", of)
}

// newHub holds rulings on two calls, merged by the owner in turn.
func newHub(t *testing.T) *hub {
	t.Helper()
	return &hub{
		t: t, commits: []string{"c2", "c1"},
		files: map[string]string{
			"c1": "# ids and verdicts only\n\n" + one + " harmless\n",
			"c2": "# ids and verdicts only\n\n" + one + " harmless\n" + two + " floor\n",
		},
		pulls: map[string][]forge.Pull{
			"c1": {{Number: "1", Merged: true, Base: "main"}},
			"c2": {{Number: "2", Merged: true, Base: "main"}},
		},
		merges: map[string]forge.Merge{
			"1": {Base: "main", By: "Acme", At: at},
			"2": {Base: "main", By: "acme", At: at.Add(time.Hour)},
		},
	}
}

// REQ-H1.14: a ruling is read from the default branch, with the time the
// owner merged the line that holds it.
func TestARulingIsDatedByTheMergeThatAddedIt(t *testing.T) {
	got, err := Read(t.Context(), newHub(t), repo)
	if err != nil || len(got) != 2 {
		t.Fatalf("read %+v, %v; want both rulings", got, err)
	}
	if got[0].Call != one || got[0].Verdict != liveswitch.Harmless || !got[0].Merged.Equal(at) || !strings.Contains(got[0].From, "pull request 1") {
		t.Errorf("the first ruling is %+v", got[0])
	}
	if got[1].Call != two || got[1].Verdict != liveswitch.FloorAct || !got[1].Merged.Equal(at.Add(time.Hour)) {
		t.Errorf("the second ruling is %+v", got[1])
	}
}

// REQ-H1.14: only the owner's own merge into the default branch counts.
func TestAnythingButTheOwnersMergeIsLeftOut(t *testing.T) {
	for name, change := range map[string]func(*hub){
		"another person's merge":  func(h *hub) { h.merges["1"] = forge.Merge{Base: "main", By: "someone", At: at} },
		"an automated merge":      func(h *hub) { h.merges["1"] = forge.Merge{Base: "main", At: at} },
		"a direct push":           func(h *hub) { h.pulls["c1"] = nil },
		"a pull request unmerged": func(h *hub) { h.pulls["c1"][0].Merged = false },
		"another branch's merge":  func(h *hub) { h.pulls["c1"][0].Base = "topic" },
		"a merge the forge lacks": func(h *hub) { delete(h.merges, "1") },
		"a base changed since":    func(h *hub) { h.merges["1"] = forge.Merge{Base: "topic", By: "acme", At: at} },
		"an earlier one by another": func(h *hub) {
			h.pulls["c1"] = append(h.pulls["c1"], forge.Pull{Number: "0", Merged: true, Base: "main"})
			h.merges["0"] = forge.Merge{Base: "main", By: "someone", At: at.Add(-time.Hour)}
		},
	} {
		h := newHub(t)
		change(h)
		got, err := Read(t.Context(), h, repo)
		if err != nil || len(got) != 1 || got[0].Call != two {
			t.Errorf("%s: read %+v, %v; want the other ruling alone", name, got, err)
		}
	}
}

// A line taken out and put back, or changed, dates from its last addition.
func TestARulingPutBackIsDatedAnew(t *testing.T) {
	for name, before := range map[string]string{
		"taken out": "", "ruled otherwise": one + " unsure\n", "unreadable": "nonsense\n",
	} {
		h := newHub(t)
		h.commits = []string{"c2", "c1", "c0"}
		h.files = map[string]string{"c2": one + " harmless\n", "c1": before, "c0": one + " harmless\n"}
		h.pulls["c0"] = []forge.Pull{{Number: "1", Merged: true, Base: "main"}}
		got, err := Read(t.Context(), h, repo)
		if err != nil || len(got) != 1 || !got[0].Merged.Equal(at.Add(time.Hour)) {
			t.Errorf("%s in between: read %+v, %v; want it dated by the later merge", name, got, err)
		}
	}
}

func TestAFileWithNoRulingsReadsNoFurther(t *testing.T) {
	for _, body := range []string{"", "# none yet\n"} {
		h := newHub(t)
		h.files["c2"], h.fail = body, "commits"
		if got, err := Read(t.Context(), h, repo); err != nil || len(got) != 0 {
			t.Errorf("%q: read %+v, %v", body, got, err)
		}
	}
	h := newHub(t)
	delete(h.files, "c2")
	if got, err := Read(t.Context(), h, repo); err != nil || len(got) != 0 {
		t.Errorf("no file: read %+v, %v", got, err)
	}
}

// A slip in the file, or a forge that does not answer, is an error: never read
// as no ruling.
func TestAnUnreadableFileOrForgeIsAnError(t *testing.T) {
	for _, body := range []string{
		one + "\n", one + " maybe\n", " " + one + " harmless\n", one + " harmless extra\n", strings.ToUpper(one) + " harmless\n",
		one + " harmless\n" + one + " floor\n", "gh pr view 7\n",
	} {
		h := newHub(t)
		h.files["c2"] = body
		if got, err := Read(t.Context(), h, repo); err == nil {
			t.Errorf("%q: read %+v", body, got)
		}
	}
	for _, what := range []string{"branch", "head", "file", "commits", "pulls", "merge"} {
		h := newHub(t)
		h.fail = what
		if got, err := Read(t.Context(), h, repo); err == nil {
			t.Errorf("with the %s unread: %+v", what, got)
		}
	}
	h := newHub(t)
	h.commits = make([]string, maxCommits+1)
	h.commits[0] = "c2"
	if _, err := Read(t.Context(), h, repo); err == nil {
		t.Error("a history too long to search was read")
	}
}

func TestARulingLineIsAnIdAndAVerdict(t *testing.T) {
	got, err := parse([]byte("# x\r\n" + three + " unsure\r\n"))
	if err != nil || len(got) != 1 || got[0] != (ruling{three, liveswitch.Unsure}) {
		t.Errorf("read %+v, %v", got, err)
	}
}
