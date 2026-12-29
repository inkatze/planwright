package admission

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/forge"
)

func TestTheUsageHoldIsReadFromItsScript(t *testing.T) {
	for _, tc := range []struct {
		name, out string
		code      int
		err       error
		want      State
		why       string
	}{
		{"clear", "clear\n", 1, nil, Clear, ""},
		{"a window", "held\tweekly\t95\t1790000000\n", 0, nil, Held, "the weekly usage window is at 95%"},
		{"a quota stop", "held\tquota\t-\t1790000000\n", 0, nil, Held, "a session stopped on the claude usage limit"},
		{"a failure that exits as clear does", "", 1, nil, Unreadable, ""},
		{"a failure that prints", "mc-usage: torn\n", 1, nil, Unreadable, ""},
		{"another exit", "clear\n", 2, nil, Unreadable, ""},
		{"held with no window", "", 0, nil, Unreadable, ""},
		{"clear, exiting as held does", "clear\n", 0, nil, Unreadable, ""},
		{"a script that cannot start", "", -1, errors.New("no such file"), Unreadable, "no such file"},
	} {
		r := ReadUsage(func(_ context.Context, program string) (string, int, error) {
			if program != "alpha" {
				t.Errorf("%s: asked for %q", tc.name, program)
			}
			return tc.out, tc.code, tc.err
		})(t.Context(), worker())
		if r.State != tc.want || !strings.Contains(r.Why, tc.why) || (r.State != Clear) != (r.Why != "") {
			t.Errorf("%s: %+v, want %s %q", tc.name, r, tc.want, tc.why)
		}
	}
}

func limitOf(v string) func(context.Context) (string, error) {
	return func(context.Context) (string, error) { return v, nil }
}

// row writes a registry row from "key=value" words.
func row(t *testing.T, reg, file string, fields ...string) {
	t.Helper()
	var b strings.Builder
	for _, f := range fields {
		k, v, _ := strings.Cut(f, "=")
		fmt.Fprintf(&b, "%s\t%s\n", k, v)
	}
	if err := os.WriteFile(filepath.Join(reg, file), []byte(b.String()), 0o600); err != nil {
		t.Fatal(err)
	}
}

func boundAt(t *testing.T, reg, limit string, a Ask) Reading {
	t.Helper()
	return ReadBound(reg, limitOf(limit))(t.Context(), a)
}

func TestTheBoundCountsTheWorkingSessionsReservedBefore(t *testing.T) {
	reg := t.TempDir()
	row(t, reg, name, "format=1", "program=alpha", "kind=worker", "launched=100", "seq=5")
	row(t, reg, "mc-alpha-a", "format=1", "program=alpha", "kind=worker", "launched=90", "seq=1")
	row(t, reg, "mc-beta-b", "format=1", "program=beta", "kind=tower", "launched=95")
	row(t, reg, "mc-beta-later", "format=1", "program=beta", "kind=worker", "launched=90", "seq=9")
	row(t, reg, "mc-beta-newer", "format=1", "program=beta", "kind=worker", "launched=101")
	row(t, reg, "mc-beta-waits", "format=1", "program=beta", "kind=worker", "launched=90", "seq=2", "waiting=ci", "waited=99")
	row(t, reg, "mc-beta-mc", "format=1", "program=beta", "kind=mission-control", "launched=90", "seq=3")
	row(t, reg, "mc-beta-b.tmp.77", "format=1", "program=beta", "kind=worker", "launched=90", "seq=1")
	row(t, reg, "other", "format=1", "program=beta", "kind=worker", "launched=90", "seq=1")
	a := worker()
	a.Launched, a.Seq = 100, 5
	if r := boundAt(t, reg, "3", a); r.State != Clear {
		t.Errorf("two working sessions under a bound of 3: %+v", r)
	}
	r := boundAt(t, reg, "2", a)
	if r.State != Held {
		t.Fatalf("two working sessions at a bound of 2: %+v", r)
	}
	for _, want := range []string{"2 working sessions", "alpha 1, beta 1", "bound of 2", "fleet_host_max_live_workers", "1 waiting"} {
		if !strings.Contains(r.Why, want) {
			t.Errorf("no %q in %q", want, r.Why)
		}
	}
	if r := boundAt(t, reg, "off", a); r.State != Off {
		t.Errorf("a bound set off: %+v", r)
	}
}

func TestAHostWithNoRegistryHasNoSessions(t *testing.T) {
	if r := boundAt(t, filepath.Join(t.TempDir(), "sessions"), "1", worker()); r.State != Clear {
		t.Errorf("%+v", r)
	}
}

// core-rewrite REQ-A1.3: a count that cannot be made is never zero.
func TestABoundThatCannotBeCountedIsUnreadable(t *testing.T) {
	reg := t.TempDir()
	for _, limit := range []string{"", "0", "-1", "many"} {
		if r := boundAt(t, reg, limit, worker()); r.State != Unreadable {
			t.Errorf("a limit of %q: %+v", limit, r)
		}
	}
	failing := func(context.Context) (string, error) { return "", errors.New("malformed overlay") }
	if r := ReadBound(reg, failing)(t.Context(), worker()); r.State != Unreadable || !strings.Contains(r.Why, "malformed overlay") {
		t.Errorf("a limit that does not resolve: %+v", r)
	}
	for what, fields := range map[string][]string{
		"an empty row":           nil,
		"a row of another form":  {"format=2", "program=beta", "kind=worker", "launched=1"},
		"a row with no program":  {"format=1", "kind=worker", "launched=1"},
		"a row with no kind":     {"format=1", "program=beta", "launched=1"},
		"a sequence out of size": {"format=1", "program=beta", "kind=worker", "launched=1", "seq=99999999999999999999"},
	} {
		reg := t.TempDir()
		row(t, reg, "mc-beta-torn", fields...)
		a := worker()
		a.Launched = 100
		if r := boundAt(t, reg, "9", a); r.State != Unreadable || !strings.Contains(r.Why, "mc-beta-torn") {
			t.Errorf("%s: %+v", what, r)
		}
	}
	file := filepath.Join(reg, "registry")
	if err := os.WriteFile(file, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if r := boundAt(t, file, "9", worker()); r.State != Unreadable {
		t.Errorf("a registry that is no directory: %+v", r)
	}
}

// land is a program with one repository and its open pull requests.
type land struct {
	limit              string
	pulls              []forge.OpenPull
	notReady           map[string]bool
	limitErr, reposErr error
	pullsErr, readErr  error
	read               []string
	repos              []string
	// gone is a repository whose pull requests cannot be read.
	gone string
}

func (l *land) landing() func(context.Context, Ask) Reading {
	return ReadLanding(LandingReads{
		Limit: func(context.Context) (string, error) { return l.limit, l.limitErr },
		Repos: func(context.Context, string) ([]string, error) { return l.repos, l.reposErr },
		Open: func(_ context.Context, repo string) ([]forge.OpenPull, error) {
			if repo == l.gone {
				return nil, errors.New("not read")
			}
			return l.pulls, l.pullsErr
		},
		Ready: func(_ context.Context, _ string, n string) (bool, error) {
			l.read = append(l.read, n)
			return !l.notReady[n], l.readErr
		},
	})
}

func open(n, head string) forge.OpenPull {
	return forge.OpenPull{Number: n, Head: head, Open: true, HeadRepo: "example/alpha", BaseRepo: "example/alpha"}
}

func landing() *land {
	return &land{
		limit: "2", repos: []string{"example/alpha"},
		pulls: []forge.OpenPull{open("1", "planwright/demo/task-1"), open("2", "planwright/demo/task-2"),
			open("3", "planwright/flight/a-fix"), open("4", "release-please--main")},
		notReady: map[string]bool{"1": true, "3": true, "4": true},
	}
}

// core-rewrite REQ-G1.11, REQ-G1.16.
func TestTheLandingHoldCountsTheProgramsPullsNotReady(t *testing.T) {
	l := landing()
	r := l.landing()(t.Context(), worker())
	if r.State != Held || !strings.Contains(r.Why, "example/alpha#1") || !strings.Contains(r.Why, "example/alpha#3") || strings.Contains(r.Why, "#4") {
		t.Errorf("two not ready at a hold of 2: %+v", r)
	}
	l = landing()
	l.notReady = map[string]bool{"1": true}
	if r := l.landing()(t.Context(), worker()); r.State != Clear {
		t.Errorf("one not ready at a hold of 2: %+v", r)
	}
	l = landing()
	l.pulls[2].HeadRepo = "someone/alpha"
	if r := l.landing()(t.Context(), worker()); r.State != Clear {
		t.Errorf("a fork's pull request was counted: %+v", r)
	}
}

func TestTheLandingHoldReadsNoMoreThanItNeeds(t *testing.T) {
	l := landing()
	l.limit = "9"
	if r := l.landing()(t.Context(), worker()); r.State != Clear || len(l.read) != 0 {
		t.Errorf("fewer pull requests than the hold: %+v, read %q", r, l.read)
	}
	l = landing()
	l.limit = "1"
	if r := l.landing()(t.Context(), worker()); r.State != Held || len(l.read) != 1 {
		t.Errorf("a hold reached at the first: %+v, read %q", r, l.read)
	}
	l = landing()
	l.limit, l.reposErr = "off", errors.New("unused")
	if r := l.landing()(t.Context(), worker()); r.State != Off {
		t.Errorf("a hold set off: %+v", r)
	}
}

func TestALaunchWhoseBranchHeadsAnOpenPullIsNotHeld(t *testing.T) {
	l := landing()
	a := worker()
	a.Repo, a.Branch = "example/alpha", "planwright/demo/task-1"
	if r := l.landing()(t.Context(), a); r.State != Clear {
		t.Errorf("%+v", r)
	}
	a.Repo = "example/beta"
	if r := l.landing()(t.Context(), a); r.State != Held {
		t.Errorf("another repository's branch of that name: %+v", r)
	}
	a.Repo, a.Branch = "example/alpha", "planwright/demo/task-9"
	if r := l.landing()(t.Context(), a); r.State != Held {
		t.Errorf("a branch with no pull request: %+v", r)
	}
}

func TestALandingInputThatCannotBeReadIsUnreadable(t *testing.T) {
	gone := errors.New("gone")
	for what, spoil := range map[string]func(*land){
		"the setting":   func(l *land) { l.limitErr = gone },
		"its value":     func(l *land) { l.limit = "gone" },
		"the program":   func(l *land) { l.reposErr = gone },
		"the pulls":     func(l *land) { l.pullsErr = gone },
		"the readiness": func(l *land) { l.readErr = gone },
	} {
		l := landing()
		spoil(l)
		if r := l.landing()(t.Context(), worker()); r.State != Unreadable || !strings.Contains(r.Why, "gone") {
			t.Errorf("%s: %+v", what, r)
		}
	}
}

// A launch onto its own pull request opens no new one, whichever of the
// program's repositories cannot be read.
func TestALaunchsOwnPullIsFoundBesideAnUnreadableRepository(t *testing.T) {
	for _, repos := range [][]string{{"example/alpha", "example/gone"}, {"example/gone", "example/alpha"}} {
		l := landing()
		l.repos, l.gone = repos, "example/gone"
		a := worker()
		a.Repo, a.Branch = "example/alpha", "planwright/demo/task-1"
		if r := l.landing()(t.Context(), a); r.State != Clear {
			t.Errorf("%q, onto its own pull request: %+v", repos, r)
		}
		if r := l.landing()(t.Context(), worker()); r.State != Unreadable || !strings.Contains(r.Why, "example/gone") {
			t.Errorf("%q, onto none: %+v", repos, r)
		}
	}
}

// A repository renamed on the forge answers to its old name with its new one,
// so its own branches are told from a fork's by what the answer says of both.
func TestARenamedRepositorysPullsAreItsOwn(t *testing.T) {
	l := landing()
	for i := range l.pulls {
		l.pulls[i].HeadRepo, l.pulls[i].BaseRepo = "example/renamed", "example/renamed"
	}
	if r := l.landing()(t.Context(), worker()); r.State != Held {
		t.Errorf("two not ready at a hold of 2: %+v", r)
	}
	a := worker()
	a.Branch = "planwright/demo/task-1"
	for _, a.Repo = range []string{"example/alpha", "Example/Renamed"} {
		if r := l.landing()(t.Context(), a); r.State != Clear {
			t.Errorf("onto its own pull request in %s: %+v", a.Repo, r)
		}
	}
}

// A registry entry that is no plain file may stand for a session at work.
func TestASessionRowThatIsNoFileIsUnreadable(t *testing.T) {
	for what, put := range map[string]func(string) error{
		"a link": func(p string) error {
			row(t, filepath.Dir(p), "elsewhere", "format=1", "program=beta", "kind=worker", "launched=1")
			return os.Symlink("elsewhere", p)
		},
		"a directory": func(p string) error { return os.Mkdir(p, 0o700) },
	} {
		reg := t.TempDir()
		if err := put(filepath.Join(reg, "mc-beta-odd")); err != nil {
			t.Fatal(err)
		}
		a := worker()
		a.Launched = 100
		if r := boundAt(t, reg, "9", a); r.State != Unreadable || !strings.Contains(r.Why, "mc-beta-odd") {
			t.Errorf("%s: %+v", what, r)
		}
	}
}

// A program may name one repository twice, in two spellings or by a name it
// had before.
func TestAPullRequestListedTwiceIsCountedOnce(t *testing.T) {
	l := landing()
	l.limit = "3"
	for _, l.repos = range [][]string{{"example/alpha", "Example/Alpha"}, {"example/alpha", "example/once"}} {
		if r := l.landing()(t.Context(), worker()); r.State != Clear {
			t.Errorf("two not ready at a hold of 3, listed as %q: %+v", l.repos, r)
		}
	}
}
