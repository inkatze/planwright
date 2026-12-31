package reviewloop

import (
	"slices"
	"strings"
	"testing"
	"time"
)

// excusedBy names the listed differences that excuse a finished loop.
func excusedBy(t *testing.T, l Loop) (names []string, c Comparison) {
	t.Helper()
	c, judged := Shadow(l, cfg)
	if !judged || c.Differs == "" {
		t.Fatalf("the loop is compared as %q, judged %v; want one that differs", c.Differs, judged)
	}
	for _, d := range Slice.Intended {
		if d.Excuses(c) {
			names = append(names, d.Name)
		}
	}
	return names, c
}

// REQ-H1.14, REQ-G1.1: a loop that differs only in later passes' fixes outside
// what the narrowed review would have looked at is excused, each such fix and
// no other file named; one that also ends on another head is not.
func TestAFixOutsideTheNarrowedReviewIsExcused(t *testing.T) {
	wide := func(more bool) Loop {
		r := start(t, false)
		r.begin("h0", "a.go", "b.go", "c.go")
		r.end("h1", 1, "a.go")
		r.begin("h1", "a.go", "b.go", "c.go")
		r.end("h2", 1, "a.go", "b.go")
		r.begin("h2", "a.go", "b.go", "c.go")
		r.end("h3", 1, "a.go", "c.go", "odd\n name.go")
		r.begin("h3", "a.go", "b.go", "c.go")
		if more {
			r.end("h3", 1) // applies nothing: the new rule stops here
			r.begin("h3", "a.go", "b.go", "c.go")
			r.end("h4", 1, "a.go")
			r.begin("h4", "a.go", "b.go", "c.go")
			r.end("h4", 0)
			r.begin("h4", "a.go", "b.go", "c.go")
			return *r.l
		}
		r.end("h3", 0)
		r.begin("h3", "a.go", "b.go", "c.go")
		return *r.l
	}
	names, c := excusedBy(t, wide(false))
	if !slices.Equal(names, []string{"scope"}) || c.Differs != FieldScope {
		t.Errorf("a loop differing only in scope: excused by %q, differs on %q", names, c.Differs)
	}
	if got, want := c.Detail(), `pass 2: "b.go"; pass 3: "c.go", "odd\n name.go"`; got != want {
		t.Errorf("its fixes read %s, want %s", got, want)
	}
	names, c = excusedBy(t, wide(true))
	if len(names) != 0 || c.Differs != FieldEndHead || c.Detail() != "" {
		t.Errorf("the same loop ending on another head: excused by %q, differs on %q, %q", names, c.Differs, c.Detail())
	}
}

// REQ-H1.14, REQ-G1.2: a review recorded after it was done is known by its
// first pass: begun past the budget, on a head moved since the loop started,
// changing nothing, over within five seconds. One missing any single sign, or
// stored with no start head, is not excused.
func TestAReviewRecordedLateIsExcused(t *testing.T) {
	type late struct {
		started      string
		waited, took time.Duration
		end          string
		changed      []string
		left         Tree
	}
	base := late{started: "h0", waited: cfg.Budget + time.Second, took: 5 * time.Second, end: "h1", left: Tree{Clean: true}}
	loop := func(change func(*late)) Loop {
		c := base
		change(&c)
		r := start(t, false)
		r.l.StartHead = c.started
		r.now = epoch.Add(c.waited)
		r.begin("h1", "a.go")
		r.now = r.now.Add(c.took)
		r.leave(c.left, c.end, 1, c.changed...)
		r.now = r.now.Add(time.Minute)
		r.begin(c.end, "a.go")
		r.end("h9", 1, "a.go")
		r.begin("h9", "a.go")
		r.end("h9", 0)
		r.begin("h9", "a.go")
		return *r.l
	}
	for _, took := range []time.Duration{base.took, 0} {
		if names, c := excusedBy(t, loop(func(c *late) { c.took = took })); !slices.Equal(names, []string{"late-record"}) || c.Differs != FieldEndHead {
			t.Errorf("every sign there, over in %v: excused by %q, differs on %q", took, names, c.Differs)
		}
	}
	for name, change := range map[string]func(*late){
		"begun a second before the budget": func(c *late) { c.waited = cfg.Budget - time.Second },
		"begun as the budget is reached":   func(c *late) { c.waited = cfg.Budget },
		"on the head the loop started on":  func(c *late) { c.started = "h1" },
		"with no start head stored":        func(c *late) { c.started = "" },
		"a first pass that committed":      func(c *late) { c.end, c.changed = "h2", []string{"a.go"} },
		"a first pass that left an edit":   func(c *late) { c.left = Tree{Uncommitted: []string{"a.go"}} },
		"a first pass whose tree is unread": func(c *late) {
			c.left = Tree{}
		},
		"a first pass a second over": func(c *late) { c.took = 6 * time.Second },
		"a first pass just over":     func(c *late) { c.took = 5*time.Second + time.Nanosecond },
		"a clock set back":           func(c *late) { c.took = -time.Second },
	} {
		if names, _ := excusedBy(t, loop(change)); len(names) != 0 {
			t.Errorf("%s: excused by %q", name, names)
		}
	}
}

// Every listed difference holds on its own cases, and none excuses what is no
// comparison.
func TestTheListedDifferencesHold(t *testing.T) {
	if len(Slice.Intended) != 2 {
		t.Fatalf("%d differences are listed, want two", len(Slice.Intended))
	}
	asks := map[string]string{"scope": "REQ-G1.1", "late-record": "REQ-G1.2"}
	for _, d := range Slice.Intended {
		if d.Requirement != asks[d.Name] {
			t.Errorf("%s names %s", d.Name, d.Requirement)
		}
		if err := d.Check(func(r string) bool { return strings.HasPrefix(r, "REQ-G1.") }); err != nil {
			t.Error(err)
		}
		if d.Excuses(nil) || d.Excuses("scope") {
			t.Errorf("%s excuses what is no comparison", d.Name)
		}
	}
	// The late record's near miss on the budget lacks that sign alone: begun a
	// moment later, it is excused.
	late := Slice.Intended[1]
	c, ok := late.NearMiss[0].(Comparison)
	if !ok {
		t.Fatalf("the near miss is a %T", late.NearMiss[0])
	}
	c.Loop.Passes = slices.Clone(c.Loop.Passes)
	c.Loop.Passes[0].Began = c.Loop.Passes[0].Began.Add(time.Nanosecond)
	if !late.Excuses(c) {
		t.Error("the near miss begun as the budget is reached lacks another sign too")
	}
}
