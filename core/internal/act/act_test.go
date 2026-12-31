package act

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/gatelist"
	"github.com/inkatze/planwright/core/internal/verb"
)

var approvalActs = gatelist.ApprovalAct

const sha = "c0ffee0000000000000000000000000000000000"

// fakeForge answers from its maps and records each act.
type fakeForge struct {
	pulls    map[string]forge.Pull
	pullsFor map[string][]forge.Pull
	tags     map[string]string
	thread   *forge.Thread
	def      string
	fail     error
	acts     []string
}

func (f *fakeForge) Pull(_ context.Context, _, n string) (forge.Pull, error) {
	p, ok := f.pulls[n]
	if !ok || f.fail != nil {
		return forge.Pull{}, errors.Join(f.fail, errors.New("no such pull request"))
	}
	return p, nil
}

func (f *fakeForge) PullsFor(_ context.Context, _, s string) ([]forge.Pull, error) {
	return f.pullsFor[s], f.fail
}

func (f *fakeForge) TagCommit(_ context.Context, _, t string) (string, error) {
	s, ok := f.tags[t]
	if !ok {
		return "", errors.New("no such tag")
	}
	return s, f.fail
}

func (f *fakeForge) Thread(context.Context, string) (forge.Thread, error) {
	if f.thread == nil {
		return forge.Thread{}, errors.New("no such thread")
	}
	return *f.thread, nil
}

func (f *fakeForge) DefaultBranch(context.Context, string) (string, error) {
	if f.def == "" {
		return "", errors.New("unreadable")
	}
	return f.def, nil
}

func (f *fakeForge) Rules(context.Context, string, string) (forge.Rules, error) {
	return forge.Rules{}, nil
}

func (f *fakeForge) act(name string) error {
	f.acts = append(f.acts, name)
	return nil
}

func (f *fakeForge) OpenPull(_ context.Context, _, head, base, title, body string) error {
	return f.act("open " + head + " " + base + " " + title + " " + body)
}

func (f *fakeForge) EditPull(_ context.Context, _, n string, e forge.Edit) error {
	s := "edit " + n
	if e.Title != nil {
		s += " title=" + *e.Title
	}
	if e.Body != nil {
		s += " body=" + *e.Body
	}
	return f.act(s + " add=" + strings.Join(e.Add, ",") + " remove=" + strings.Join(e.Remove, ","))
}

func (f *fakeForge) Review(_ context.Context, _, n, body string, comments json.RawMessage) error {
	return f.act("review " + n + " " + body + " " + string(comments))
}

func (f *fakeForge) Ready(_ context.Context, _, n string) error { return f.act("ready " + n) }

func (f *fakeForge) Merge(_ context.Context, _, n, method, head string) error {
	return f.act("merge " + n + " " + method + " " + head)
}

func (f *fakeForge) Reply(_ context.Context, thread, body string) error {
	return f.act("reply " + thread + " " + body)
}

func (f *fakeForge) Comment(_ context.Context, _, issue, body string) error {
	return f.act("comment " + issue + " " + body)
}

func (f *fakeForge) Record(_ context.Context, _ string, s forge.Status) error {
	return f.act("record " + s.SHA + " " + s.Context + " " + s.State)
}

func (f *fakeForge) Release(_ context.Context, _, tag, title, notes string) error {
	return f.act("release " + tag + " " + title + " " + notes)
}

// records are fixture approval records, each spent once.
type records map[string]Approval

func (r records) Use(_ context.Context, a Approval) error {
	got, ok := r[a.ID]
	if !ok || got != a {
		return errors.New("no record matches")
	}
	delete(r, a.ID)
	return nil
}

func files(t *testing.T, m map[string]string) func(string) ([]byte, error) {
	t.Helper()
	dir := t.TempDir()
	for name, text := range m {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	return func(p string) ([]byte, error) { return os.ReadFile(filepath.Join(dir, p)) }
}

// anything may leave the host.
func anything(context.Context, string) error { return nil }

func runner(t *testing.T, row *call.Session, f *fakeForge, recs records) *Runner {
	t.Helper()
	return &Runner{Row: row, Forge: f, Approvals: recs, Remote: "origin", Leaves: anything,
		ReadFile: files(t, map[string]string{"body": "the body", "notes": "the notes", "comments": `[{"path":"a","line":1,"body":"x"}]`})}
}

func run(t *testing.T, r *Runner, v string, argv ...string) (*verb.Refusal, error) {
	t.Helper()
	return r.Run(t.Context(), v, argv)
}

func wantRefused(t *testing.T, name string, refusal *verb.Refusal, err error) {
	t.Helper()
	if refusal == nil || err != nil {
		t.Errorf("%s: %v, %v", name, refusal, err)
		return
	}
	if err := verb.Check(refusal, approvalActs); err != nil {
		t.Errorf("%s: %v", name, err)
	}
}

// REQ-D1.11: the review verb posts a comment review from a file on the unit's
// own pull request, and on a person's pull request only with an approval
// record for that exact text.
func TestTheReviewVerb(t *testing.T) {
	f := &fakeForge{pulls: map[string]forge.Pull{
		"7": {Number: "7", Author: "op"}, "9": {Number: "9", Author: "octocat"}, "10": {Number: "10", Author: "bot[bot]", Automated: true},
	}}
	body := "the body"
	recs := records{"a-1": {ID: "a-1", Act: verb.PRReview, Target: repoArg + "#9", Text: Digest(body + "\x00")}}
	r := runner(t, workerRow(), f, recs)
	if refusal, err := run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "7", "--event", "comment", "--body-file", "body", "--comments-file", "comments"); refusal != nil || err != nil {
		t.Errorf("own pull request: %v, %v", refusal, err)
	}
	if len(f.acts) != 1 || !strings.HasPrefix(f.acts[0], "review 7 the body [") {
		t.Errorf("acts %q", f.acts)
	}
	refusal, err := run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "9", "--event", "comment", "--body-file", "body")
	wantRefused(t, "a person's pull request, no record", refusal, err)
	if refusal != nil && refusal.Kind != floor.ClassMessage {
		t.Errorf("a review of a person's pull request is held as %q, not the floor's message kind", refusal.Kind)
	}
	refusal, err = run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "9", "--event", "comment", "--body-file", "body", "--approval", "a-2")
	wantRefused(t, "a record that does not exist", refusal, err)
	if refusal, err := run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "9", "--event", "comment", "--body-file", "body", "--approval", "a-1"); refusal != nil || err != nil {
		t.Errorf("with the record: %v, %v", refusal, err)
	}
	refusal, err = run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "9", "--event", "comment", "--body-file", "body", "--approval", "a-1")
	wantRefused(t, "a used record", refusal, err)
	if refusal, err := run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "10", "--event", "comment", "--body-file", "body", "--approval", "x"); refusal != nil || err != nil {
		t.Errorf("a bot's pull request: %v, %v", refusal, err)
	}
	if refusal, err := run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "10", "--event", "comment", "--body-file", "body"); refusal != nil || err != nil {
		t.Errorf("a bot's pull request, no record named: %v, %v", refusal, err)
	}
	for _, event := range []string{"approve", "request-changes", "APPROVE"} {
		refusal, err := run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "7", "--event", event, "--body-file", "body")
		wantRefused(t, event, refusal, err)
	}
	refusal, err = run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "7", "--event", "comment", "--body-file", "absent")
	wantRefused(t, "a body file that cannot be read", refusal, err)
	refusal, err = run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "11", "--event", "comment", "--body-file", "body", "--approval", "a-1")
	wantRefused(t, "a pull request the forge cannot read", refusal, err)
}

// An approval record names the row's repository, so a call spelling it in
// another case answers to the same record, for a review, a message and a
// thread reply alike.
func TestAnApprovalTargetNamesTheRowsRepository(t *testing.T) {
	f := &fakeForge{
		pulls:  map[string]forge.Pull{"9": {Number: "9", Author: "octocat"}},
		thread: &forge.Thread{Repo: repoArg, Pull: "7", People: []string{"octocat"}},
	}
	recs := records{
		"a-1": {ID: "a-1", Act: verb.PRReview, Target: repoArg + "#9", Text: Digest("the body\x00")},
		"a-2": {ID: "a-2", Act: verb.Message, Target: repoArg + "#7:octocat", Text: Digest("the body")},
		"a-3": {ID: "a-3", Act: verb.Message, Target: repoArg + "#7:octocat", Text: Digest("the body")},
	}
	r := runner(t, workerRow(), f, recs)
	if refusal, err := run(t, r, verb.PRReview, "--repo", "ACME/Widgets", "--pr", "9", "--event", "comment", "--body-file", "body", "--approval", "a-1"); refusal != nil || err != nil {
		t.Errorf("a review: %v, %v", refusal, err)
	}
	if refusal, err := run(t, r, verb.Message, "--repo", "ACME/Widgets", "--issue", "7", "--to", "octocat", "--body-file", "body", "--approval", "a-2"); refusal != nil || err != nil {
		t.Errorf("a message: %v, %v", refusal, err)
	}
	if refusal, err := run(t, r, verb.ThreadReply, "--repo", "ACME/Widgets", "--pr", "7", "--thread", "T1", "--body-file", "body", "--approval", "a-3"); refusal != nil || err != nil {
		t.Errorf("a thread reply: %v, %v", refusal, err)
	}
}

// A person's pull request takes a review with comments on the record for the
// body and comments together; comments that are not a list are refused before
// the record is spent.
func TestAReviewWithCommentsOnAPersonsPullRequest(t *testing.T) {
	f := &fakeForge{pulls: map[string]forge.Pull{"9": {Number: "9", Author: "octocat"}}}
	good, bad := `[{"path":"a","line":1,"body":"x"}]`, `{"path":"a"}`
	recs := records{
		"a-1": {ID: "a-1", Act: verb.PRReview, Target: repoArg + "#9", Text: Digest("the body\x00" + bad)},
		"a-2": {ID: "a-2", Act: verb.PRReview, Target: repoArg + "#9", Text: Digest("the body\x00" + good)},
	}
	r := &Runner{Row: workerRow(), Forge: f, Approvals: recs, Leaves: anything,
		ReadFile: files(t, map[string]string{"body": "the body", "good": good, "bad": bad})}
	refusal, err := run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "9", "--event", "comment", "--body-file", "body", "--comments-file", "bad", "--approval", "a-1")
	wantRefused(t, "comments that are not a list", refusal, err)
	for _, text := range []string{`null`, `[]`, `[null]`, `[{}]`, `[{"path":"a"}]`, `[{"path":1,"body":"x"}]`, `[{"path":"a","body":""}]`} {
		shaped := &Runner{Row: workerRow(), Forge: f, Approvals: recs, Leaves: anything, ReadFile: files(t, map[string]string{"body": "the body", "c": text})}
		refusal, err := run(t, shaped, verb.PRReview, "--repo", repoArg, "--pr", "9", "--event", "comment", "--body-file", "body", "--comments-file", "c", "--approval", "a-1")
		wantRefused(t, text, refusal, err)
		if refusal == nil || !strings.Contains(refusal.Reason, "comments file") {
			t.Errorf("%s is not refused by the comments check: %v", text, refusal)
		}
	}
	if _, kept := recs["a-1"]; !kept {
		t.Error("a refused review spent its record")
	}
	if refusal, err := run(t, r, verb.PRReview, "--repo", repoArg, "--pr", "9", "--event", "comment", "--body-file", "body", "--comments-file", "good", "--approval", "a-2"); refusal != nil || err != nil {
		t.Errorf("with the record: %v, %v", refusal, err)
	}
	if len(f.acts) != 1 || !strings.HasPrefix(f.acts[0], "review 9 the body [") {
		t.Errorf("acts %q", f.acts)
	}
}

func TestTheMessageAndReplyVerbs(t *testing.T) {
	f := &fakeForge{thread: &forge.Thread{Repo: repoArg, Pull: "7"}}
	recs := records{
		"m-1": {ID: "m-1", Act: verb.Message, Target: repoArg + "#7:octocat", Text: Digest("the body")},
		"t-1": {ID: "t-1", Act: verb.Message, Target: repoArg + "#7:octocat", Text: Digest("the body")},
	}
	r := runner(t, workerRow(), f, recs)
	if refusal, err := run(t, r, verb.Message, "--repo", repoArg, "--issue", "7", "--to", "review[bot]", "--body-file", "body"); refusal != nil || err != nil {
		t.Errorf("a bot on the own pull request: %v, %v", refusal, err)
	}
	refusal, err := run(t, r, verb.Message, "--repo", repoArg, "--issue", "7", "--to", "octocat", "--body-file", "body")
	if refusal == nil || refusal.Kind == "" {
		t.Errorf("a person with no record: %+v, %v", refusal, err)
	}
	if refusal, err := run(t, r, verb.Message, "--repo", repoArg, "--issue", "7", "--to", "octocat", "--body-file", "body", "--approval", "m-1"); refusal != nil || err != nil {
		t.Errorf("a person with the record: %v, %v", refusal, err)
	}
	if refusal, err := run(t, r, verb.ThreadReply, "--repo", repoArg, "--pr", "7", "--thread", "T1", "--body-file", "body"); refusal != nil || err != nil {
		t.Errorf("a thread only bots wrote in: %v, %v", refusal, err)
	}
	f.thread.People = []string{"octocat"}
	refusal, err = run(t, r, verb.ThreadReply, "--repo", repoArg, "--pr", "7", "--thread", "T1", "--body-file", "body")
	wantRefused(t, "a thread a person wrote in", refusal, err)
	if refusal, err := run(t, r, verb.ThreadReply, "--repo", repoArg, "--pr", "7", "--thread", "T1", "--body-file", "body", "--approval", "t-1"); refusal != nil || err != nil {
		t.Errorf("a person's thread with the record: %v, %v", refusal, err)
	}
	f.thread.Pull = "8"
	refusal, err = run(t, r, verb.ThreadReply, "--repo", repoArg, "--pr", "7", "--thread", "T1", "--body-file", "body")
	wantRefused(t, "a thread on another pull request", refusal, err)
	f.thread = nil
	refusal, err = run(t, r, verb.ThreadReply, "--repo", repoArg, "--pr", "7", "--thread", "T1", "--body-file", "body")
	wantRefused(t, "an unreadable thread", refusal, err)
	if got := strings.Join(f.acts, "|"); got != "comment 7 @review[bot] the body|comment 7 @octocat the body|reply T1 the body|reply T1 the body" {
		t.Errorf("acts %q", got)
	}
}

func releaser() *call.Session {
	return &call.Session{ID: "r-1", Type: call.HeadlessWorker, Repo: repoArg, Release: "1.4.0"}
}

// REQ-D1.14: a release is created only by its release worker, once the forge
// shows that release's pull request merged.
func TestTheReleaseVerb(t *testing.T) {
	merged := forge.Pull{Number: "12", Title: "chore(main): release 1.4.0", Merged: true}
	open := forge.Pull{Number: "12", Title: "chore(main): release 1.4.0", Open: true}
	other := forge.Pull{Number: "13", Title: "chore(main): release 1.3.9", Merged: true}
	argv := []string{"--repo", repoArg, "--tag", "v1.4.0", "--notes-file", "notes"}
	f := &fakeForge{tags: map[string]string{"v1.4.0": sha}, pullsFor: map[string][]forge.Pull{sha: {other, merged}}}
	if refusal, err := run(t, runner(t, releaser(), f, nil), verb.ReleaseCreate, argv...); refusal != nil || err != nil {
		t.Fatalf("%v, %v", refusal, err)
	}
	if len(f.acts) != 1 || f.acts[0] != "release v1.4.0 v1.4.0 the notes" {
		t.Errorf("acts %q", f.acts)
	}
	for name, c := range map[string]struct {
		row *call.Session
		f   *fakeForge
		tag string
	}{
		"another session kind":     {workerRow(), f, "v1.4.0"},
		"an open release pull":     {releaser(), &fakeForge{tags: f.tags, pullsFor: map[string][]forge.Pull{sha: {open}}}, "v1.4.0"},
		"another version's merge":  {releaser(), &fakeForge{tags: f.tags, pullsFor: map[string][]forge.Pull{sha: {other}}}, "v1.4.0"},
		"another version":          {releaser(), f, "v1.5.0"},
		"the forge unreadable":     {releaser(), &fakeForge{tags: f.tags, fail: errors.New("down")}, "v1.4.0"},
		"a tag the forge lacks":    {releaser(), &fakeForge{}, "v1.4.0"},
		"a mission control's call": {&call.Session{ID: "mc", Type: call.MissionControl, Repo: repoArg}, f, "v1.4.0"},
	} {
		refusal, err := run(t, runner(t, c.row, c.f, nil), verb.ReleaseCreate, "--repo", repoArg, "--tag", c.tag, "--notes-file", "notes")
		wantRefused(t, name, refusal, err)
	}
	refusal, err := run(t, runner(t, releaser(), f, nil), verb.ReleaseCreate, "--repo", repoArg, "--tag", "v1.4.0", "--notes-file", "absent")
	wantRefused(t, "notes that cannot be read", refusal, err)
}

func TestThePullRequestWriteVerb(t *testing.T) {
	f := &fakeForge{pulls: map[string]forge.Pull{
		"12": {Number: "12", Title: "chore(main): release 1.4.0", Merged: true},
		"13": {Number: "13", Title: "chore(main): release 1.4.0", Open: true},
	}}
	r := runner(t, workerRow(), f, nil)
	for _, argv := range [][]string{
		{"--repo", repoArg, "--branch", own, "--base", "main", "--title", "feat: x", "--body-file", "body"},
		{"--repo", repoArg, "--pr", "7", "--title", "feat: y", "--body-file", "body", "--add-label", "bot-review", "--remove-label", "wip"},
	} {
		if refusal, err := run(t, r, verb.PRWrite, argv...); refusal != nil || err != nil {
			t.Errorf("%q: %v, %v", argv, refusal, err)
		}
	}
	if got := strings.Join(f.acts, "|"); got != "open "+own+" main feat: x the body|edit 7 title=feat: y body=the body add=bot-review remove=wip" {
		t.Errorf("acts %q", got)
	}
	refusal, err := run(t, r, verb.PRWrite, "--repo", repoArg, "--branch", own, "--base", "main", "--title", "x", "--body-file", "absent")
	wantRefused(t, "a body that cannot be read", refusal, err)

	rel := runner(t, releaser(), f, nil)
	f.acts = nil
	if refusal, err := run(t, rel, verb.PRWrite, "--repo", repoArg, "--pr", "12", "--add-label", releaseTagged, "--remove-label", releasePending); refusal != nil || err != nil {
		t.Errorf("the release relabel: %v, %v", refusal, err)
	}
	for name, argv := range map[string][]string{
		"an open release pull":  {"--repo", repoArg, "--pr", "13", "--add-label", releaseTagged},
		"another label":         {"--repo", repoArg, "--pr", "12", "--add-label", "lgtm"},
		"another removal":       {"--repo", repoArg, "--pr", "12", "--add-label", releaseTagged, "--remove-label", "wip"},
		"an unreadable pull":    {"--repo", repoArg, "--pr", "14", "--add-label", releaseTagged},
		"a title from releaser": {"--repo", repoArg, "--pr", "12", "--title", "x", "--add-label", releaseTagged},
	} {
		refusal, err := run(t, rel, verb.PRWrite, argv...)
		wantRefused(t, name, refusal, err)
	}
	if len(f.acts) != 1 {
		t.Errorf("acts %q", f.acts)
	}

	owner := releaser()
	owner.PR = "13"
	refusal, err = run(t, runner(t, owner, f, nil), verb.PRWrite, "--repo", repoArg, "--pr", "13", "--add-label", "automerge")
	wantRefused(t, "a release worker's own pull request", refusal, err)
	if len(f.acts) != 1 {
		t.Errorf("acts %q", f.acts)
	}
}

func TestTheFlipMergeAndRecordVerbs(t *testing.T) {
	f := &fakeForge{pulls: map[string]forge.Pull{"7": {Number: "7", Open: true, Head: own, HeadSHA: sha}}}
	row := workerRow()
	row.Policy = map[string]string{"merge_policy": "policy-class"}
	r := runner(t, row, f, nil)
	for v, argv := range map[string][]string{
		verb.ReadyFlip:  {"--repo", repoArg, "--pr", "7"},
		verb.MergeAdmit: {"--repo", repoArg, "--pr", "7"},
		verb.Record:     {"--repo", repoArg, "--sha", sha, "--context", "planwright/review", "--state", "success"},
	} {
		if refusal, err := run(t, r, v, argv...); refusal != nil || err != nil {
			t.Errorf("%s: %v, %v", v, refusal, err)
		}
	}
	if len(f.acts) != 3 {
		t.Errorf("acts %q", f.acts)
	}
	f.pulls["7"] = forge.Pull{Number: "7", Open: true, Draft: true, Head: own, HeadSHA: sha}
	refusal, err := run(t, r, verb.MergeAdmit, "--repo", repoArg, "--pr", "7")
	wantRefused(t, "a draft", refusal, err)
	delete(f.pulls, "7")
	refusal, err = run(t, r, verb.MergeAdmit, "--repo", repoArg, "--pr", "7")
	wantRefused(t, "an unreadable pull request", refusal, err)
	refusal, err = run(t, runner(t, workerRow(), f, nil), verb.MergeAdmit, "--repo", repoArg, "--pr", "7")
	if refusal == nil || refusal.Kind == "" || err != nil {
		t.Errorf("a merge no setting admits: %+v, %v", refusal, err)
	}
	refusal, err = run(t, r, "rewrite", "--repo", repoArg)
	if refusal == nil || err != nil {
		t.Errorf("an unknown verb: %v, %v", refusal, err)
	}
	refusal, err = run(t, runner(t, nil, f, nil), verb.ReadyFlip, "--repo", repoArg, "--pr", "7")
	wantRefused(t, "a session with no row", refusal, err)
}

// REQ-E1.13: a verb that completes its act is reported as a success, which
// closes that verb's failure for the session's kind; a refusal or a failed act
// is no success.
func TestOnlyACompletedVerbIsASuccess(t *testing.T) {
	var succeeded []string
	note := func(_ context.Context, v string) error { succeeded = append(succeeded, v); return nil }
	f := &fakeForge{pulls: map[string]forge.Pull{"7": {Number: "7", Open: true, Head: own, HeadSHA: sha}}}
	r := runner(t, workerRow(), f, nil)
	r.Succeeded = note
	if refusal, err := run(t, r, verb.ReadyFlip, "--repo", repoArg, "--pr", "7"); refusal != nil || err != nil {
		t.Fatal(refusal, err)
	}
	if refusal, _ := run(t, r, verb.MergeAdmit, "--repo", repoArg, "--pr", "7"); refusal == nil {
		t.Fatal("a merge no setting admits passed")
	}
	failed := &Runner{Row: workerRow(), Forge: &failing{}, Remote: "origin", Succeeded: note}
	if _, err := run(t, failed, verb.ReadyFlip, "--repo", repoArg, "--pr", "7"); err == nil {
		t.Fatal("a failed act passed")
	}
	if len(succeeded) != 1 || succeeded[0] != verb.ReadyFlip {
		t.Errorf("successes %q, want only the flip", succeeded)
	}
}

// failing is a forge whose every act fails.
type failing struct{ fakeForge }

func (f *failing) Ready(context.Context, string, string) error { return errors.New("refused") }

func TestAFailedActIsReportedAsOne(t *testing.T) {
	r := &Runner{Row: workerRow(), Forge: &failing{}, Remote: "origin"}
	if _, err := run(t, r, verb.ReadyFlip, "--repo", repoArg, "--pr", "7"); !errors.Is(err, ErrAct) {
		t.Errorf("a flip the forge refused: %v", err)
	}
	refusal, err := run(t, &Runner{Row: workerRow(), Forge: &fakeForge{}}, verb.PRWrite, "--repo", repoArg, "--pr", "7", "--body-file", "b")
	wantRefused(t, "a runner that reads no file", refusal, err)
	refusal, err = run(t, &Runner{Row: workerRow(), Forge: &fakeForge{}}, verb.Push, "--repo", repoArg, "--branch", own)
	wantRefused(t, "a runner with no checkout", refusal, err)
}
