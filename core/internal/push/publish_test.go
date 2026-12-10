package push

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/verb"
)

const (
	gone    = "\x00gone"
	specDir = "specs/demo"
	req     = specDir + "/requirements.md"
	brief   = specDir + "/kickoff-brief.md"
)

// tree is a fixture repository built from plumbing alone: no checkout, no
// refs, and no clock.
type tree struct {
	t   *testing.T
	dir string
	n   int
}

func newTree(t *testing.T) *tree {
	t.Helper()
	r := &tree{t: t, dir: t.TempDir()}
	r.git("", "init", "-q", ".")
	return r
}

func (r *tree) run(env []string, stdin string, args ...string) (string, error) {
	cmd := exec.Command("git", args...)
	cmd.Dir = r.dir
	cmd.Env = append([]string{
		"PATH=" + os.Getenv("PATH"), "HOME=" + r.dir, "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1",
		"GIT_AUTHOR_NAME=f", "GIT_AUTHOR_EMAIL=f@example.invalid", "GIT_AUTHOR_DATE=2026-01-01T00:00:00Z",
		"GIT_COMMITTER_NAME=f", "GIT_COMMITTER_EMAIL=f@example.invalid", "GIT_COMMITTER_DATE=2026-01-01T00:00:00Z",
	}, env...)
	cmd.Stdin = strings.NewReader(stdin)
	var out, errOut bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errOut
	if err := cmd.Run(); err != nil {
		return "", fmt.Errorf("git %s: %w: %s", strings.Join(args, " "), err, errOut.String())
	}
	return out.String(), nil
}

// Git is the runner the collector takes.
func (r *tree) Git(stdin string, args ...string) (string, error) { return r.run(nil, stdin, args...) }

func (r *tree) git(stdin string, args ...string) string {
	r.t.Helper()
	out, err := r.Git(stdin, args...)
	if err != nil {
		r.t.Fatal(err)
	}
	return strings.TrimSpace(out)
}

// commit builds a commit whose files are base's with edit applied, a path set
// to gone being removed.
func (r *tree) commit(base string, edit map[string]string, parents ...string) string {
	r.t.Helper()
	r.n++
	index := []string{"GIT_INDEX_FILE=" + filepath.Join(r.dir, "index-"+strings.Repeat("i", r.n))}
	must := func(stdin string, args ...string) string {
		out, err := r.run(index, stdin, args...)
		if err != nil {
			r.t.Fatal(err)
		}
		return strings.TrimSpace(out)
	}
	if base != "" {
		must("", "read-tree", base)
	}
	paths := make([]string, 0, len(edit))
	for p := range edit {
		paths = append(paths, p)
	}
	sort.Strings(paths)
	for _, p := range paths {
		if edit[p] == gone {
			must("", "update-index", "--force-remove", p)
			continue
		}
		blob := must(edit[p], "hash-object", "-w", "--stdin")
		must("", "update-index", "--add", "--cacheinfo", "100644,"+blob+","+p)
	}
	args := []string{"commit-tree", must("", "write-tree"), "-m", "c" + strings.Repeat("i", r.n)}
	for _, p := range parents {
		args = append(args, "-p", p)
	}
	return must("", args...)
}

func kickoff() *call.Session {
	return &call.Session{ID: "k-1", Type: call.HeadlessWorker, Repo: "acme/widgets", Branch: spec}
}

func (r *tree) judge(row *call.Session, head, forge, def string) *verb.Refusal {
	r.t.Helper()
	p, err := Facts(r.Git, spec, specDir, head, forge, def)
	if err != nil {
		r.t.Fatal(err)
	}
	return JudgePublish(row, p)
}

func wantPath(t *testing.T, name string, r *verb.Refusal, want verb.Path) {
	t.Helper()
	if r == nil || r.Path == nil || *r.Path != want {
		t.Errorf("%s: %+v", name, r)
		return
	}
	if err := verb.Check(r, approvalActs); err != nil {
		t.Errorf("%s: %v", name, err)
	}
}

var (
	bySignOff = verb.Path{Kind: verb.ByApproval, Name: verb.KickoffPublish}
	byRepair  = verb.Path{Kind: verb.ByVerb, Name: verb.KickoffPublish}
)

// REQ-D1.15: a fast-forward bringing the default branch's tip onto a spec
// branch already on the forge passes with no record.
func TestAPublishedSpecBranchFollowsTheDefaultBranch(t *testing.T) {
	r := newTree(t)
	root := r.commit("", map[string]string{"README": "r\n"})
	m0 := r.commit(root, map[string]string{"src/a.txt": "a\n"}, root)

	// A new spec, whose folder the default branch does not hold.
	s1 := r.commit(m0, map[string]string{req: "v1\n", brief: "signed\n"}, m0)
	m1 := r.commit(m0, map[string]string{"src/b.txt": "b\n"}, m0)
	h1 := r.commit(m1, map[string]string{req: "v1\n", brief: "signed\n"}, s1, m1)
	if x := r.judge(kickoff(), h1, s1, m1); x != nil {
		t.Errorf("a new spec's branch taking main: %v", x)
	}
	// A second one on top of the first.
	m2 := r.commit(m1, map[string]string{"src/a.txt": "a2\n", "src/b.txt": gone}, m1)
	h2 := r.commit(m2, map[string]string{req: "v1\n", brief: "signed\n"}, h1, m2)
	if x := r.judge(kickoff(), h2, h1, m2); x != nil {
		t.Errorf("a second merge on top of the first: %v", x)
	}
	// Nothing to send.
	if x := r.judge(kickoff(), h2, h2, m2); x != nil {
		t.Errorf("a head already on the forge: %v", x)
	}

	// An amendment: the default branch holds the folder and never touched it.
	held := r.commit(m0, map[string]string{req: "v1\n", brief: "signed\n"}, m0)
	a1 := r.commit(held, map[string]string{req: "v2\n", brief: "signed again\n"}, held)
	n1 := r.commit(held, map[string]string{"src/b.txt": "b\n"}, held)
	ha := r.commit(n1, map[string]string{req: "v2\n", brief: "signed again\n"}, a1, n1)
	if x := r.judge(kickoff(), ha, a1, n1); x != nil {
		t.Errorf("a default branch that never touched the spec's directory: %v", x)
	}

	// The default branch deleted a folder the branch's history also once
	// lacked, and the signed text is kept.
	n2 := r.commit(held, map[string]string{req: gone, brief: gone}, held)
	hd := r.commit(n2, map[string]string{req: "v2\n", brief: "signed again\n"}, a1, n2)
	if x := r.judge(kickoff(), hd, a1, n2); x != nil {
		t.Errorf("a default branch that deleted the folder: %v", x)
	}

	// The 2026-12-04 history: the merge conflicted in the spec's directory,
	// the signed side was kept, and the default branch's spec directory is
	// the one at an earlier commit of the branch.
	d1 := r.commit(m0, map[string]string{req: "draft\n", brief: "draft\n"}, m0)
	d2 := r.commit(d1, map[string]string{req: "signed\n", brief: "signed\n"}, d1)
	main := r.commit(m0, map[string]string{req: "draft\n", brief: "draft\n", "src/c.txt": "c\n"}, m0)
	hs := r.commit(main, map[string]string{req: "signed\n", brief: "signed\n"}, d2, main)
	if x := r.judge(kickoff(), hs, d2, main); x != nil {
		t.Errorf("the 2026-12-04 history: %v", x)
	}
}

// REQ-D1.15: who may not, and the three cases that refuse it.
func TestAPublishedSpecBranchIsNotMovedOtherwise(t *testing.T) {
	r := newTree(t)
	m0 := r.commit("", map[string]string{"src/a.txt": "a\n", "src/d.txt": "d\n"})
	s1 := r.commit(m0, map[string]string{req: "v1\n", brief: "b1\n"}, m0)
	s2 := r.commit(s1, map[string]string{req: "v2\n", brief: "b2\n"}, s1)
	signed := map[string]string{req: "v2\n", brief: "b2\n"}
	m1 := r.commit(m0, map[string]string{"src/b.txt": "b\n"}, m0)
	merged := func(def string, edit map[string]string) string {
		all := map[string]string{}
		for k, v := range signed {
			all[k] = v
		}
		for k, v := range edit {
			all[k] = v
		}
		return r.commit(def, all, s2, def)
	}
	h := merged(m1, nil)
	if x := r.judge(kickoff(), h, s2, m1); x != nil {
		t.Fatalf("the passing merge: %v", x)
	}

	wantPath(t, "a session whose row names another branch", r.judge(worker(), h, s2, m1),
		verb.Path{Kind: verb.BySession, Name: call.HeadlessWorker})
	if x := r.judge(nil, h, s2, m1); x == nil {
		t.Error("a session with no row passed")
	}

	// The default branch moved after the merge.
	m2 := r.commit(m1, map[string]string{"src/e.txt": "e\n"}, m1)
	wantPath(t, "a default branch that moved after the merge", r.judge(kickoff(), h, s2, m2), byRepair)
	wantPath(t, "a default tip the repository does not hold", r.judge(kickoff(), h, s2, a3), byRepair)
	wantPath(t, "no merge at all", r.judge(kickoff(), r.commit(s2, nil, s2), s2, m1), byRepair)

	// The branch is not on the forge, or the push is no fast-forward.
	wantPath(t, "a branch the forge does not hold", r.judge(kickoff(), h, Zero, m1), bySignOff)
	if x := r.judge(kickoff(), m1, s2, m1); x == nil || x.Kind != floor.ClassBranch {
		t.Errorf("a rewrite of the branch on the forge: %+v", x)
	}

	// First: the spec's directory under the pushed head differs.
	wantPath(t, "a changed spec file", r.judge(kickoff(), merged(m1, map[string]string{req: "v3\n"}), s2, m1), bySignOff)
	wantPath(t, "an added spec file", r.judge(kickoff(), merged(m1, map[string]string{specDir + "/design.md": "new\n"}), s2, m1), bySignOff)

	// Second: a path outside it differs from both sides.
	wantPath(t, "changed content outside the spec", r.judge(kickoff(), merged(m1, map[string]string{"src/a.txt": "mine\n"}), s2, m1), byRepair)
	wantPath(t, "a deletion outside the spec", r.judge(kickoff(), merged(m1, map[string]string{"src/d.txt": gone}), s2, m1), byRepair)
	wantPath(t, "a new file outside the spec", r.judge(kickoff(), merged(m1, map[string]string{"specs/demo2/x.md": "x\n"}), s2, m1), byRepair)

	// A path both sides changed: their merge is refused, the default
	// branch's side passes.
	own := r.commit(s2, map[string]string{"src/a.txt": "branch\n"}, s2)
	m3 := r.commit(m0, map[string]string{"src/a.txt": "main\n"}, m0)
	both := r.commit(m3, map[string]string{req: "v2\n", brief: "b2\n", "src/a.txt": "branch\nmain\n"}, own, m3)
	wantPath(t, "a merge of a path both sides changed", r.judge(kickoff(), both, own, m3), byRepair)
	theirs := r.commit(m3, signed, own, m3)
	if x := r.judge(kickoff(), theirs, own, m3); x != nil {
		t.Errorf("the default branch's side of a path both changed: %v", x)
	}

	// Third: the default branch's spec directory is one the branch was not
	// built on.
	m4 := r.commit(m0, map[string]string{req: "v2\nand a line\n", brief: "b2\n"}, m0)
	wantPath(t, "a line the default branch added to the spec", r.judge(kickoff(), merged(m4, nil), s2, m4), bySignOff)
	m5 := r.commit(m0, map[string]string{req: "v1\n", brief: "b2\n"}, m0)
	wantPath(t, "a directory whose files each match a commit and whose whole matches none", r.judge(kickoff(), merged(m5, nil), s2, m5), bySignOff)
}

func TestFactsFailOnAnUnreadableRepository(t *testing.T) {
	r := newTree(t)
	m0 := r.commit("", map[string]string{"a": "a\n"})
	if _, err := Facts(r.Git, spec, specDir, a3, m0, m0); err == nil {
		t.Error("a head the repository does not hold was read")
	}
	if _, err := Facts(r.Git, spec, specDir, m0, a3, m0); err == nil {
		t.Error("a forge head the repository does not hold was read")
	}
	broken := func(string, ...string) (string, error) { return "", os.ErrNotExist }
	if _, err := Facts(broken, spec, specDir, m0, m0, m0); err == nil {
		t.Error("a repository git cannot read was read")
	}
	for _, bad := range []string{"", "../x", "/abs", "a//b", "a/./b", "specs/demo/"} {
		if _, err := Facts(r.Git, spec, bad, m0, m0, m0); err == nil {
			t.Errorf("the directory %q was taken", bad)
		}
	}
}
