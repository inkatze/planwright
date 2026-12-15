package verb

import (
	"slices"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
)

func worker() *call.Session {
	return &call.Session{
		ID: "s-1", Type: call.HeadlessWorker, Owner: "mc", Repo: "acme/widgets",
		Branch: "planwright/demo/task-1", PR: "7", Protected: []string{"release/*"},
	}
}

func releaser() *call.Session {
	r := worker()
	r.Branch, r.PR, r.Release = "", "", "1.4.0"
	return r
}

// admitting is a worker whose operator turned on a merge class.
func admitting() *call.Session {
	r := worker()
	r.Policy = map[string]string{"merge_policy": "policy-class"}
	return r
}

// approvalActs stands in for the gate list's approval-record rows.
func approvalActs(act string) bool { return act == "kickoff-publish" || act == "ready-flip" }

// good is one well-formed call of every verb, made by the session it belongs to.
var good = map[string]struct {
	row  *call.Session
	argv []string
}{
	Push:           {worker(), []string{"--repo", "acme/widgets", "--branch", "planwright/demo/task-1"}},
	KickoffPublish: {worker(), []string{"demo"}},
	PRWrite:        {worker(), []string{"--repo", "acme/widgets", "--pr", "7", "--title", "feat: a thing", "--body-file", "body.md"}},
	PRReview:       {worker(), []string{"--repo", "acme/widgets", "--pr", "7", "--event", "comment", "--body-file", "review.md"}},
	ReadyFlip:      {worker(), []string{"--repo", "acme/widgets", "--pr", "7"}},
	MergeAdmit:     {admitting(), []string{"--repo", "acme/widgets", "--pr", "7"}},
	ThreadReply:    {worker(), []string{"--repo", "acme/widgets", "--pr", "7", "--thread", "PRRT_kwDOabc", "--body-file", "reply.md"}},
	Message:        {worker(), []string{"--repo", "acme/widgets", "--issue", "7", "--to", "review-bot[bot]", "--body-file", "note.md"}},
	Record:         {worker(), []string{"--repo", "acme/widgets", "--sha", strings.Repeat("a", 40), "--context", "planwright/steps", "--state", "success"}},
	ReleaseCreate:  {releaser(), []string{"--repo", "acme/widgets", "--tag", "v1.4.0", "--notes-file", "notes.md"}},
}

// REQ-D1.11: every outward act the requirement names has a verb.
func TestEveryOutwardActHasAVerb(t *testing.T) {
	want := []string{KickoffPublish, MergeAdmit, Message, PRReview, PRWrite, Push, ReadyFlip, Record, ReleaseCreate, ThreadReply}
	if got := Names(); !slices.Equal(got, want) {
		t.Fatalf("verbs %v, want %v", got, want)
	}
	for _, v := range want {
		if _, ok := good[v]; !ok {
			t.Errorf("%s has no well-formed fixture call", v)
		}
		if !Known(v) {
			t.Errorf("%s is not known", v)
		}
	}
	if Known("force-push") {
		t.Error("a verb the core does not have is known")
	}
}

// REQ-D1.11: a well-formed call from the session its identifiers name passes.
func TestAWellFormedCallFromItsOwnSessionPasses(t *testing.T) {
	for v, c := range good {
		a, r := Parse(v, c.argv)
		if r != nil {
			t.Errorf("%s: parse refused: %v", v, r)
			continue
		}
		if r := Validate(c.row, a); r != nil {
			t.Errorf("%s: refused: %v", v, r)
		}
	}
	// The forge names a repository case-insensitively, as every other layer
	// compares it.
	a, r := Parse(Push, []string{"--repo", "ACME/Widgets", "--branch", "planwright/demo/task-1"})
	if r != nil {
		t.Fatal(r)
	}
	if r := Validate(worker(), a); r != nil {
		t.Errorf("the row's repository in another case: %v", r)
	}
}

// REQ-D1.11: arguments outside a verb's fixed schema are refused, and the
// refusal carries a path (REQ-D1.16).
func TestArgumentsOutsideTheSchemaAreRefused(t *testing.T) {
	for v, c := range good {
		for name, argv := range map[string][]string{
			"an unknown option":      append(slices.Clone(c.argv), "--force", "yes"),
			"a repeated option":      append(slices.Clone(c.argv), "--approval", "a-1", "--approval", "a-1"),
			"a repeated identifier":  append(slices.Clone(c.argv), "--repo", "acme/widgets"),
			"a stray word":           append(slices.Clone(c.argv), "extra", "words"),
			"an option with no word": append(slices.Clone(c.argv), "--approval"),
			"an attached value":      append(slices.Clone(c.argv), "--approval=a-1"),
			"nothing":                nil,
		} {
			_, r := Parse(v, argv)
			if r == nil {
				t.Errorf("%s with %s parsed", v, name)
				continue
			}
			if err := Check(r, approvalActs); err != nil {
				t.Errorf("%s with %s: %v", v, name, err)
			}
		}
	}
	if _, r := Parse("force-push", nil); r == nil {
		t.Error("an unknown verb parsed")
	}
}

// REQ-D1.15: no spelling of a ref reaches git from the push verb's argument;
// the 2026-11-27 bypass forms among them.
func TestThePushVerbTakesOnlyAPlainBranchName(t *testing.T) {
	for _, ref := range []string{
		"--force", "-f", "+planwright/demo/task-1", "planwright/demo/task-1:main", "HEAD:main", ":main",
		"ma{in,ster}", "m*n", "ma?n", "[m]ain", "$BRANCH", "`id`", "main main", "main\n", "",
		"refs/heads/main:refs/heads/main", "-omain", "--repo=elsewhere", "main..", "a//b", "main.lock", "main/", "/main", "~main", "main^",
	} {
		if _, r := Parse(Push, []string{"--repo", "acme/widgets", "--branch", ref}); r == nil {
			t.Errorf("the branch %q parsed", ref)
		}
	}
	for _, repo := range []string{"acme", "acme/widgets/x", "../widgets", "-o/x", "acme/wid gets", "https://example.com/acme/widgets", "acme/widgets.git"} {
		if _, r := Parse(Push, []string{"--repo", repo, "--branch", "planwright/demo/task-1"}); r == nil {
			t.Errorf("the repository %q parsed", repo)
		}
	}
	for _, tag := range []string{"v1", "1.4.0", "v1.4.0:refs/heads/main", "v1.4.*", "latest", "-v1.4.0"} {
		if _, r := Parse(Push, []string{"--repo", "acme/widgets", "--tag", tag}); r == nil {
			t.Errorf("the tag %q parsed", tag)
		}
	}
	if _, r := Parse(Push, []string{"--repo", "acme/widgets", "--branch", "planwright/demo/task-1", "--tag", "v1.4.0"}); r == nil {
		t.Error("a push of both a branch and a tag parsed")
	}
}

// REQ-D1.11: a verb given an identifier outside its row is refused, with a
// path that names something the core has (REQ-D1.16).
func TestAnIdentifierOutsideTheRowIsRefused(t *testing.T) {
	swap := func(argv []string, flag, value string) []string {
		out := slices.Clone(argv)
		i := slices.Index(out, flag)
		if i < 0 {
			t.Fatalf("%v has no %s", argv, flag)
		}
		out[i+1] = value
		return out
	}
	type variant struct {
		verb, flag, value string
		path              Path
		floor             floor.Class
	}
	cases := []variant{
		{Push, "--branch", "planwright/demo/task-2", Path{BySession, call.HeadlessWorker}, ""},
		{Push, "--branch", "main", Path{ByVerb, PRWrite}, ""},
		{Push, "--branch", "master", Path{ByVerb, PRWrite}, ""},
		{Push, "--branch", "release/9", Path{ByVerb, PRWrite}, ""},
		{Push, "--branch", "planwright/demo/spec", Path{ByVerb, KickoffPublish}, ""},
		{Push, "--branch", "planwright/demo/amendment-3", Path{ByVerb, KickoffPublish}, ""},
		{Push, "--branch", "planwright/demo/spec-rework", Path{BySession, call.HeadlessWorker}, ""},
		{Push, "--branch", "planwright/demo/amendment-x", Path{BySession, call.HeadlessWorker}, ""},
		{Push, "--branch", "planwright/Demo/spec", Path{BySession, call.HeadlessWorker}, ""},
		// The kickoff publish refuses the flight namespace and a name past 64.
		{Push, "--branch", "planwright/flight/spec", Path{BySession, call.HeadlessWorker}, ""},
		{Push, "--branch", "planwright/" + strings.Repeat("a", 65) + "/spec", Path{BySession, call.HeadlessWorker}, ""},
		{Push, "--branch", "planwright/" + strings.Repeat("a", 64) + "/amendment-1", Path{ByVerb, KickoffPublish}, ""},
		{PRWrite, "--pr", "8", Path{BySession, call.HeadlessWorker}, ""},
		{ReadyFlip, "--pr", "8", Path{BySession, call.HeadlessWorker}, ""},
		{MergeAdmit, "--pr", "8", Path{}, floor.ClassMerge},
		{ThreadReply, "--pr", "8", Path{BySession, call.HeadlessWorker}, ""},
		{Message, "--to", "octocat", Path{}, floor.ClassMessage},
	}
	for v := range good {
		cases = append(cases, variant{verb: v, flag: "--repo", value: "acme/gadgets", path: Path{BySession, call.HeadlessWorker}})
	}
	for _, c := range cases {
		if c.verb == KickoffPublish {
			continue // it names a spec, judged where the branch is read
		}
		a, r := Parse(c.verb, swap(good[c.verb].argv, c.flag, c.value))
		if r != nil {
			t.Errorf("%s %s %s: parse refused: %v", c.verb, c.flag, c.value, r)
			continue
		}
		r = Validate(good[c.verb].row, a)
		switch {
		case r == nil:
			t.Errorf("%s with %s %s passed", c.verb, c.flag, c.value)
		case c.floor != "" && r.Kind != c.floor:
			t.Errorf("%s with %s %s: held as %q, want %q", c.verb, c.flag, c.value, r.Kind, c.floor)
		case c.floor == "" && (r.Path == nil || *r.Path != c.path):
			t.Errorf("%s with %s %s: path %+v, want %+v", c.verb, c.flag, c.value, r.Path, c.path)
		}
		if r != nil {
			if err := Check(r, approvalActs); err != nil {
				t.Error(err)
			}
		}
	}
}

// REQ-A1.3: a call from a session with no row, or a row that names nothing to
// match, is refused, never passed for want of something to compare.
func TestASessionWithNoRowIsRefused(t *testing.T) {
	bare := &call.Session{ID: "s-2", Type: call.TmuxSession}
	for v, c := range good {
		a, r := Parse(v, c.argv)
		if r != nil {
			t.Fatal(r)
		}
		for name, row := range map[string]*call.Session{"no row": nil, "an empty row": bare, "an unknown type": {ID: "s", Type: "robot", Repo: "acme/widgets"}} {
			if v == KickoffPublish && row != nil && call.KnownType(row.Type) {
				continue
			}
			r := Validate(row, a)
			if r == nil {
				t.Errorf("%s from %s passed", v, name)
				continue
			}
			if err := Check(r, approvalActs); err != nil {
				t.Error(err)
			}
		}
	}
}

// REQ-D1.11: the review verb posts comment reviews only; approving or
// requesting changes stays the operator's.
func TestTheReviewVerbPostsCommentReviewsOnly(t *testing.T) {
	base := good[PRReview].argv
	for _, event := range []string{"approve", "request-changes", "APPROVE", "REQUEST_CHANGES", "dismiss", ""} {
		argv := slices.Clone(base)
		argv[slices.Index(argv, "--event")+1] = event
		a, r := Parse(PRReview, argv)
		if r == nil {
			r = Validate(worker(), a)
		}
		if r == nil {
			t.Errorf("a review with the event %q passed", event)
			continue
		}
		if err := Check(r, approvalActs); err != nil {
			t.Error(err)
		}
	}
	// A person's pull request is outside the row: it passes here only naming
	// an approval record, which the verb then holds to the exact text.
	argv := append(slices.Clone(base), "--approval", "a-1")
	argv[slices.Index(argv, "--pr")+1] = "8"
	a, r := Parse(PRReview, argv)
	if r != nil {
		t.Fatal(r)
	}
	if r := Validate(worker(), a); r != nil {
		t.Errorf("a review of another pull request naming an approval record was refused before the record was read: %v", r)
	}
	// Whether it needs one turns on the pull request's author, which the verb
	// reads from the forge where it runs: an automated reviewer's needs none.
	a, r = Parse(PRReview, argv[:len(argv)-2])
	if r != nil {
		t.Fatal(r)
	}
	if r := Validate(worker(), a); r != nil {
		t.Errorf("a review of another pull request was refused before its author was read: %v", r)
	}
}

// Opening a pull request takes the row's own branch with its base, title and
// body file, and nothing else.
func TestOpeningAPullRequestTakesItsOwnBranchOnly(t *testing.T) {
	open := []string{"--repo", "acme/widgets", "--branch", "planwright/demo/task-1", "--base", "main", "--title", "feat: x", "--body-file", "b.md"}
	if a, r := Parse(PRWrite, open); r != nil || Validate(worker(), a) != nil {
		t.Fatalf("the row's own branch: %v", r)
	}
	for name, argv := range map[string][]string{
		"another unit's branch": {"--repo", "acme/widgets", "--branch", "planwright/demo/task-2", "--base", "main", "--title", "feat: x", "--body-file", "b.md"},
		"main":                  {"--repo", "acme/widgets", "--branch", "main", "--base", "main", "--title", "feat: x", "--body-file", "b.md"},
		"no title":              {"--repo", "acme/widgets", "--branch", "planwright/demo/task-1", "--base", "main", "--body-file", "b.md"},
		"no base":               {"--repo", "acme/widgets", "--branch", "planwright/demo/task-1", "--title", "feat: x", "--body-file", "b.md"},
		"a label":               append(slices.Clone(open), "--add-label", "x"),
		"a base on an edit":     {"--repo", "acme/widgets", "--pr", "7", "--base", "main"},
	} {
		a, r := Parse(PRWrite, argv)
		if r == nil {
			r = Validate(worker(), a)
		}
		if r == nil {
			t.Errorf("%s passed", name)
		}
	}
}

// A ready flip rests on the row and the operator's policy, never on an
// approval record, so the verb takes none.
func TestTheReadyFlipTakesNoApproval(t *testing.T) {
	if _, r := Parse(ReadyFlip, []string{"--repo", "acme/widgets", "--pr", "7", "--approval", "a-1"}); r == nil {
		t.Error("a ready flip naming an approval record was read")
	}
}

// REQ-D1.11: the message verb refuses a person as recipient without an
// approval record, and takes an automated reviewer on the row's own pull
// request.
func TestTheMessageVerbRefusesAPersonWithoutARecord(t *testing.T) {
	to := func(login string, extra ...string) *Refusal {
		argv := slices.Clone(good[Message].argv)
		argv[slices.Index(argv, "--to")+1] = login
		a, r := Parse(Message, append(argv, extra...))
		if r != nil {
			return r
		}
		return Validate(worker(), a)
	}
	if r := to("octocat"); r == nil || r.Kind != floor.ClassMessage {
		t.Errorf("a message to a person without a record: %+v", r)
	}
	if r := to("octocat", "--approval", "a-1"); r != nil {
		t.Errorf("a message to a person naming a record was refused before the record was read: %v", r)
	}
	if r := to("review-bot[bot]"); r != nil {
		t.Errorf("a message to an automated reviewer was refused: %v", r)
	}
}

// REQ-D1.14: only a release worker pushes a tag or creates a release, and
// only for the version its launch record names.
func TestOnlyAReleaseWorkerPublishesItsVersion(t *testing.T) {
	tagPush := func(tag string) Args {
		a, r := Parse(Push, []string{"--repo", "acme/widgets", "--tag", tag})
		if r != nil {
			t.Fatal(r)
		}
		return a
	}
	create := func(tag string) Args {
		a, r := Parse(ReleaseCreate, []string{"--repo", "acme/widgets", "--tag", tag, "--notes-file", "n.md"})
		if r != nil {
			t.Fatal(r)
		}
		return a
	}
	for name, a := range map[string]Args{"a tag push": tagPush("v1.4.0"), "a release": create("v1.4.0")} {
		if r := Validate(releaser(), a); r != nil {
			t.Errorf("%s by its release worker was refused: %v", name, r)
		}
		for who, row := range map[string]*call.Session{
			"a task worker":   worker(),
			"mission control": {ID: "m", Type: call.MissionControl, Repo: "acme/widgets", Release: "1.4.0"},
			"a tower":         {ID: "t", Type: call.Tower, Repo: "acme/widgets", Release: "1.4.0"},
		} {
			r := Validate(row, a)
			if r == nil {
				t.Errorf("%s by %s passed", name, who)
				continue
			}
			if err := Check(r, approvalActs); err != nil {
				t.Error(err)
			}
		}
	}
	for name, a := range map[string]Args{"a tag push": tagPush("v1.5.0"), "a release": create("v1.5.0")} {
		if r := Validate(releaser(), a); r == nil {
			t.Errorf("%s of another version passed", name)
		}
	}
	// A release worker's row names no unit branch: it pushes no branch.
	a, _ := Parse(Push, []string{"--repo", "acme/widgets", "--branch", "main"})
	if r := Validate(releaser(), a); r == nil {
		t.Error("a release worker pushed main")
	}
}

// The protected set reads as scripts/protected-branch.sh reads it: a
// refs/heads/ prefix in any case is stripped from the name and each entry,
// both compare case-folded, and a glob matches segment by segment.
func TestTheProtectedSetMatchesAsTheShellHelper(t *testing.T) {
	row := worker()
	row.Protected = []string{"release/*", "REFS/HEADS/Hotfix", "planwright/*/spec"}
	for _, b := range []string{"Main", "MASTER", "refs/heads/main", "Refs/Heads/release/2", "RELEASE/2", "hotfix", "refs/heads/HOTFIX", "planwright/x/spec"} {
		if !Protected(row, b) {
			t.Errorf("%s is not protected", b)
		}
	}
	for _, b := range []string{"release/2/x", "planwright/a/b/spec", "topic", "mainline", "refs/heads/topic"} {
		if Protected(row, b) {
			t.Errorf("%s is protected", b)
		}
	}
}

// A spec branch is what the policy guard takes for one: the floor's
// planwright/*/spec, or an amendment-* or spec-rework* branch outside the
// flight namespace, in any case.
func TestASpecBranchIsWhatThePolicyGuardTakesForOne(t *testing.T) {
	for _, b := range []string{"planwright/demo/spec", "planwright/demo/amendment-3", "planwright/demo/amendment-x", "planwright/demo/spec-rework",
		"planwright/demo/spec-rework-2", "planwright/Demo/Spec", "planwright/demo_x/amendment-1", "planwright/flight/spec"} {
		if !SpecBranch(b) {
			t.Errorf("%s is not a spec branch", b)
		}
	}
	for _, b := range []string{"planwright/demo/task-1", "planwright/flight/amendment-1", "planwright/Flight/amendment-1", "planwright/demo/x/spec", "planwright//spec", "demo/spec", "planwright/demo/specs"} {
		if SpecBranch(b) {
			t.Errorf("%s is a spec branch", b)
		}
	}
}

// REQ-D1.16: a refusal outside the floor's four kinds carries a path naming
// something the core has; a floor refusal is not held to it.
func TestTheRefusalPathCheck(t *testing.T) {
	for name, c := range map[string]struct {
		r    *Refusal
		pass bool
	}{
		"no refusal":                 {nil, false},
		"no path":                    {&Refusal{Verb: Push, Reason: "no"}, false},
		"an empty path":              {&Refusal{Verb: Push, Reason: "no", Path: &Path{Kind: ByVerb}}, false},
		"a verb the core has":        {Refuse(Push, ByVerb, KickoffPublish, "no"), true},
		"a verb it does not have":    {Refuse(Push, ByVerb, "force-push", "no"), false},
		"a session kind it has":      {Refuse(Push, BySession, call.Tower, "no"), true},
		"a session kind it lacks":    {Refuse(Push, BySession, "release-worker", "no"), false},
		"the operator as the path":   {Refuse(Push, BySession, "operator", "no"), false},
		"a gate's approval record":   {Refuse(Push, ByApproval, "kickoff-publish", "no"), true},
		"an approval of no gate":     {Refuse(Push, ByApproval, "anything", "no"), false},
		"a path of an unknown kind":  {Refuse(Push, "command", "git push", "no"), false},
		"a floor refusal":            {Held(MergeAdmit, floor.ClassMerge, "no"), true},
		"a floor kind it lacks":      {Held(MergeAdmit, "everything", "no"), false},
		"a floor refusal, no reader": {Held(Message, floor.ClassMessage, "no"), true},
	} {
		if err := Check(c.r, approvalActs); (err == nil) != c.pass {
			t.Errorf("%s: %v", name, err)
		}
	}
	if err := Check(Refuse(Push, ByApproval, "kickoff-publish", "no"), nil); err == nil {
		t.Error("an approval path passed with no gate list to hold it to")
	}
	if got := Refuse(Push, ByVerb, PRWrite, "to %s", "main").String(); got != "push: to main" {
		t.Errorf("a refusal reads %q", got)
	}
}
