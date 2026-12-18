package push

import (
	"errors"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/verb"
)

const (
	own  = "planwright/demo/task-1"
	spec = "planwright/demo/spec"
	a1   = "1111111111111111111111111111111111111111"
	a2   = "2222222222222222222222222222222222222222"
	a3   = "3333333333333333333333333333333333333333"
)

func worker() *call.Session {
	return &call.Session{
		ID: "s-1", Type: call.HeadlessWorker, Repo: "acme/widgets", Branch: own, PR: "7",
		Protected: []string{"release/*"},
	}
}

func releaser() *call.Session {
	return &call.Session{ID: "s-2", Type: call.HeadlessWorker, Repo: "acme/widgets", Release: "1.4.0"}
}

// descends says a2 descends from a1, and nothing else from anything.
func descends(old, tip string) (bool, error) { return old == a1 && tip == a2, nil }

func up(local, localSHA, remote, remoteSHA string) Update {
	return Update{LocalRef: local, LocalSHA: localSHA, RemoteRef: remote, RemoteSHA: remoteSHA}
}

func approvalActs(act string) bool { return act == verb.KickoffPublish }

func TestUpdatesAreReadAsGitHandsThem(t *testing.T) {
	ups, err := ParseUpdates(strings.NewReader("refs/heads/x " + a2 + " refs/heads/main " + a1 + "\n(delete) " + Zero + " refs/heads/y " + a1 + "\n"))
	if err != nil || len(ups) != 2 || ups[0] != up("refs/heads/x", a2, "refs/heads/main", a1) || !ups[1].Deletes() {
		t.Fatalf("%+v, %v", ups, err)
	}
	if ups, err := ParseUpdates(strings.NewReader("")); err != nil || len(ups) != 0 {
		t.Errorf("an empty push: %+v, %v", ups, err)
	}
	for _, bad := range []string{"refs/heads/x " + a2 + " refs/heads/main\n", "a b c d e\n", "refs/heads/x zz refs/heads/x " + a1 + "\n", "x " + a1 + " y short\n"} {
		if _, err := ParseUpdates(strings.NewReader(bad)); err == nil {
			t.Errorf("%q was read", bad)
		}
	}
}

// REQ-D1.15: the unit's own branch pushes, new or as a fast-forward.
func TestTheUnitsOwnBranchPushes(t *testing.T) {
	in := Intent{Verb: verb.Push, Branch: own, Head: a2}
	for name, u := range map[string]Update{
		"a new branch":   up("refs/heads/"+own, a2, "refs/heads/"+own, Zero),
		"a fast-forward": up("refs/heads/"+own, a2, "refs/heads/"+own, a1),
		"from HEAD":      up("HEAD", a2, "refs/heads/"+own, a1),
	} {
		if r := Judge(worker(), in, []Update{u}, descends); r != nil {
			t.Errorf("%s: %v", name, r)
		}
	}
	if r := Judge(worker(), in, nil, descends); r != nil {
		t.Errorf("a push with nothing to send: %v", r)
	}
}

// The push is pinned to what the verb judged: the commit it read, and the
// forge's head when it read one. A verb that read no commit pins nothing, so
// its push is refused.
func TestThePushIsPinnedToWhatTheVerbJudged(t *testing.T) {
	ff := up("refs/heads/"+own, a2, "refs/heads/"+own, a1)
	for name, in := range map[string]Intent{
		"another commit":       {Verb: verb.Push, Branch: own, Head: a3},
		"no commit":            {Verb: verb.Push, Branch: own},
		"the forge moved":      {Verb: verb.Push, Branch: own, Head: a2, Remote: a3},
		"a tag with no object": {Verb: verb.Push, Tag: "v1.4.0"},
	} {
		u, row := ff, worker()
		if in.Tag != "" {
			u, row = up("refs/tags/v1.4.0", a2, "refs/tags/v1.4.0", Zero), releaser()
		}
		if r := Judge(row, in, []Update{u}, descends); r == nil || r.Path == nil || *r.Path != (verb.Path{Kind: verb.ByVerb, Name: verb.Push}) {
			t.Errorf("%s: %+v", name, r)
		}
	}
	if r := Judge(worker(), Intent{Verb: verb.Push, Branch: own, Head: a2, Remote: a1}, []Update{ff}, descends); r != nil {
		t.Errorf("the forge's head the verb read: %v", r)
	}
}

// REQ-D1.15: whatever the command said, the destination git resolved is what
// is judged: a protected or foreign branch is refused, each with its path.
func TestAProtectedOrForeignDestinationIsRefused(t *testing.T) {
	in := Intent{Verb: verb.Push, Branch: own}
	for dest, want := range map[string]verb.Path{
		"refs/heads/main":                        {Kind: verb.ByVerb, Name: verb.PRWrite},
		"refs/heads/master":                      {Kind: verb.ByVerb, Name: verb.PRWrite},
		"refs/heads/release/2":                   {Kind: verb.ByVerb, Name: verb.PRWrite},
		"refs/heads/" + spec:                     {Kind: verb.ByVerb, Name: verb.KickoffPublish},
		"refs/heads/planwright/demo/amendment-2": {Kind: verb.ByVerb, Name: verb.KickoffPublish},
		"refs/heads/planwright/demo/spec-rework": {Kind: verb.BySession, Name: call.HeadlessWorker},
		"refs/heads/planwright/demo/task-2":      {Kind: verb.BySession, Name: call.HeadlessWorker},
		"refs/heads/topic":                       {Kind: verb.BySession, Name: call.HeadlessWorker},
		"refs/notes/commits":                     {Kind: verb.ByVerb, Name: verb.Push},
		"refs/pull/7/head":                       {Kind: verb.ByVerb, Name: verb.Push},
		"refs/tags/v1.4.0":                       {Kind: verb.BySession, Name: call.HeadlessWorker},
		"refs/tags/anything":                     {Kind: verb.BySession, Name: call.HeadlessWorker},
	} {
		for _, old := range []string{Zero, a1} {
			r := Judge(worker(), in, []Update{up("refs/heads/"+own, a2, dest, old)}, descends)
			if r == nil || r.Path == nil || *r.Path != want {
				t.Errorf("%s (was %s): %+v", dest, old, r)
				continue
			}
			if err := verb.Check(r, approvalActs); err != nil {
				t.Error(err)
			}
		}
	}
	// One refused destination among several refuses the push.
	ups := []Update{up("refs/heads/"+own, a2, "refs/heads/"+own, a1), up("refs/heads/"+own, a2, "refs/heads/main", a1)}
	if r := Judge(worker(), in, ups, descends); r == nil {
		t.Error("a push to the unit branch and to main passed")
	}
	if r := Judge(nil, in, ups[:1], descends); r == nil {
		t.Error("a push from a session with no row passed")
	}
}

// REQ-D1.10: a rewrite or a deletion of another branch is the floor's, a spec
// branch always; the unit's own goes the tower's way.
func TestARewriteOrDeletionIsHeld(t *testing.T) {
	in := Intent{Verb: verb.Push, Branch: own}
	boom := func(string, string) (bool, error) { return false, errors.New("unreadable") }
	for name, c := range map[string]struct {
		u     Update
		anc   Ancestry
		floor bool
	}{
		"a rewrite of main":             {up("refs/heads/"+own, a3, "refs/heads/main", a1), descends, true},
		"a deletion of main":            {up("(delete)", Zero, "refs/heads/main", a1), descends, true},
		"a deletion of another unit's":  {up("(delete)", Zero, "refs/heads/planwright/demo/task-2", a1), descends, true},
		"a rewrite of a spec branch":    {up("refs/heads/"+spec, a3, "refs/heads/"+spec, a1), descends, true},
		"ancestry that cannot be read":  {up("refs/heads/topic", a2, "refs/heads/topic", a1), boom, true},
		"a rewrite of the unit's own":   {up("refs/heads/"+own, a3, "refs/heads/"+own, a1), descends, false},
		"a deletion of the unit's own":  {up("(delete)", Zero, "refs/heads/"+own, a1), descends, false},
		"its own, ancestry unreadable":  {up("refs/heads/"+own, a2, "refs/heads/"+own, a1), boom, false},
		"a deletion spelled by its sha": {up("refs/heads/x", Zero, "refs/heads/main", a1), descends, true},
	} {
		r := Judge(worker(), in, []Update{c.u}, c.anc)
		switch {
		case r == nil:
			t.Errorf("%s passed", name)
		case c.floor && r.Kind != floor.ClassBranch:
			t.Errorf("%s: not held by the floor: %+v", name, r)
		case !c.floor && (r.Path == nil || *r.Path != verb.Path{Kind: verb.BySession, Name: call.Tower}):
			t.Errorf("%s: path %+v", name, r.Path)
		}
	}
	// A kickoff session's row names its spec branch, which still always counts.
	kick := &call.Session{ID: "k", Type: call.HeadlessWorker, Repo: "acme/widgets", Branch: spec}
	r := Judge(kick, Intent{Verb: verb.KickoffPublish, Branch: spec}, []Update{up("refs/heads/"+spec, a3, "refs/heads/"+spec, a1)}, descends)
	if r == nil || r.Kind != floor.ClassBranch {
		t.Errorf("a rewrite of the session's own spec branch: %+v", r)
	}
}

// REQ-D1.15: the kickoff publish sends its one spec branch and nothing else.
func TestTheKickoffPublishSendsItsOneBranch(t *testing.T) {
	in := Intent{Verb: verb.KickoffPublish, Branch: spec, Head: a2}
	for name, u := range map[string]Update{
		"new":            up("refs/heads/"+spec, a2, "refs/heads/"+spec, Zero),
		"a fast-forward": up("refs/heads/"+spec, a2, "refs/heads/"+spec, a1),
	} {
		if r := Judge(worker(), in, []Update{u}, descends); r != nil {
			t.Errorf("%s: %v", name, r)
		}
	}
	for _, dest := range []string{"refs/heads/main", "refs/heads/planwright/demo/amendment-1", "refs/heads/planwright/other/spec", "refs/heads/" + own, "refs/tags/v1.4.0"} {
		r := Judge(worker(), in, []Update{up("refs/heads/"+spec, a2, dest, Zero)}, descends)
		if r == nil {
			t.Errorf("a kickoff publish resolved to %s passed", dest)
			continue
		}
		if err := verb.Check(r, approvalActs); err != nil {
			t.Error(err)
		}
	}
}

// REQ-D1.14: a release worker's push sends its version's tag, once, and no
// other ref; a branch push is judged as before.
func TestOnlyTheReleaseTagIsPushed(t *testing.T) {
	in := Intent{Verb: verb.Push, Tag: "v1.4.0", Head: a2}
	if r := Judge(releaser(), in, []Update{up("refs/tags/v1.4.0", a2, "refs/tags/v1.4.0", Zero)}, descends); r != nil {
		t.Errorf("the release tag: %v", r)
	}
	for name, c := range map[string]struct {
		row *call.Session
		in  Intent
		u   Update
	}{
		"another tag":                    {releaser(), in, up("refs/tags/v1.5.0", a2, "refs/tags/v1.5.0", Zero)},
		"a tag that exists":              {releaser(), in, up("refs/tags/v1.4.0", a2, "refs/tags/v1.4.0", a1)},
		"a tag's deletion":               {releaser(), in, up("(delete)", Zero, "refs/tags/v1.4.0", a1)},
		"a tag sent to a branch":         {releaser(), in, up("refs/tags/v1.4.0", a2, "refs/heads/main", a1)},
		"a tag from a worker":            {worker(), in, up("refs/tags/v1.4.0", a2, "refs/tags/v1.4.0", Zero)},
		"a tag nobody meant":             {releaser(), Intent{Verb: verb.Push, Branch: own}, up("refs/tags/v1.4.0", a2, "refs/tags/v1.4.0", Zero)},
		"a release worker's branch push": {releaser(), Intent{Verb: verb.Push, Branch: "main"}, up("refs/heads/main", a2, "refs/heads/main", a1)},
	} {
		r := Judge(c.row, c.in, []Update{c.u}, descends)
		if r == nil {
			t.Errorf("%s passed", name)
			continue
		}
		if err := verb.Check(r, approvalActs); err != nil {
			t.Error(err)
		}
	}
}
