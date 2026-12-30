package sessions

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

const liveRow = "10\tw\talpha:task-1\tmission-control:alpha\tstream-json\t/state/w\tprocess 4242\t-\t-"

func row(t *testing.T, line string) *Row {
	t.Helper()
	if line == "" {
		return nil
	}
	r, err := ParseRow(line)
	if err != nil {
		t.Fatalf("%q: %v", line, err)
	}
	return r
}

// A row reads back as it was written, in every width the registry has had.
func TestARowReadsBackAsWritten(t *testing.T) {
	for _, line := range []string{
		liveRow,
		"10\tw\ts\t-\t-\t-\t-\tpilot\tsock-1",
		"10\tw\ts\t-\t-\t-\tnone\tclosed",
	} {
		if got := row(t, line).String(); got != line {
			t.Errorf("read %q back as %q", line, got)
		}
	}
	for old, want := range map[string]string{
		"10\tw\ts":                 "10\tw\ts\t-\t-\t-\t-\t-\t-",
		"10\tw\ts\to\tb\t/d\tnone": "10\tw\ts\to\tb\t/d\tnone\t-\t-",
	} {
		if got := row(t, old).String(); got != want {
			t.Errorf("read %q as %q, want %q", old, got, want)
		}
	}
	for _, torn := range []string{"", "10\tw", "10\tw\ts\t-", "10\tw\ts\t-\t-\t-\t-\topen", "x\tw\ts", "10\t../w\ts", liveRow + "\tmore"} {
		if r, err := ParseRow(torn); err == nil {
			t.Errorf("read the torn row %q as %+v", torn, r)
		}
	}
	rows := strings.Join([]string{"10\tw\ts", "10\t1e2\ts", "torn", liveRow, "11\t100\ts"}, "\n") + "\n"
	last := Last(rows, "w")
	if last == nil || last.Scope != "alpha:task-1" || Last(rows, "100") == nil || Last(rows, "none") != nil {
		t.Errorf("w's last row is %+v", last)
	}
}

// REQ-F1.1: the registry verbs' own rules, each as the shell script holds it.
func TestTheRegistryVerbsFollowTheScript(t *testing.T) {
	const (
		same   = "register w alpha:task-1 --owner mission-control:alpha --backend stream-json --state-dir /state/w --death-handle process|4242"
		closed = "10\tw\talpha:task-1\tmission-control:alpha\tstream-json\t/state/w\tprocess 4242\tclosed"
	)
	was := strings.TrimPrefix(liveRow, "10\t")
	for name, c := range map[string]struct {
		before, args string
		exit         int
		after        string
	}{
		"a first registration":             {"", same, 0, was},
		"a registration of a live row":     {liveRow, same, 0, was},
		"if-changed, unchanged":            {liveRow, same + " --if-changed", 3, ""},
		"if-changed, changed":              {liveRow, "register w beta --if-changed", 0, "w\tbeta\t-\t-\t-\t-\t-\t-"},
		"if-changed, closed":               {closed, same + " --if-changed", 0, was},
		"a heal of nothing":                {"", same + " --heal", 0, was},
		"a heal of a live row":             {liveRow, "register w beta --heal", 3, ""},
		"a heal of the same closed row":    {closed, same + " --heal", 3, ""},
		"a heal of another closed row":     {closed, "register w beta --heal", 0, "w\tbeta\t-\t-\t-\t-\t-\t-"},
		"a retire":                         {liveRow, strings.Replace(same, "register", "retire", 1), 0, "w\talpha:task-1\tmission-control:alpha\tstream-json\t/state/w\tprocess 4242\tclosed"},
		"a retire of another record":       {liveRow, "retire w alpha:task-1", 3, ""},
		"a retire of nothing":              {"", "retire w alpha:task-1", 3, ""},
		"an amend":                         {liveRow, "amend w --name pilot", 0, "w\talpha:task-1\tmission-control:alpha\tstream-json\t/state/w\tprocess 4242\tpilot\t-"},
		"an amend that changes nothing":    {liveRow, "amend w --clear-inbox", 0, ""},
		"an amend of a row of old":         {"10\tw\ts\to\tb\t/d\tnone", "amend w --clear-inbox", 0, "w\ts\to\tb\t/d\tnone\t-\t-"},
		"if-changed over a bare row":       {"10\tw\ts", "register w s --if-changed", 0, "w\ts\t-\t-\t-\t-\t-\t-"},
		"an amend of nothing":              {"", "amend w --name pilot", 3, ""},
		"an amend of a closed row":         {closed, "amend w --inbox sock", 3, ""},
		"two conditions":                   {"", same + " --heal --if-changed", 2, ""},
		"a condition on a retire":          {"", "retire w s --heal", 2, ""},
		"no scope":                         {"", "register w", 2, ""},
		"a third word":                     {"", "register w s x", 2, ""},
		"a flag with no value":             {"", "register w s --owner", 2, ""},
		"a flag given twice":               {"", "register w s --owner a/b --owner c", 0, "w\ts\tc\t-\t-\t-\t-\t-"},
		"an unknown flag":                  {"", "register w s --as x", 2, ""},
		"a worker that is a path":          {"", "register ../w s", 2, ""},
		"an owner the readers reserve":     {"", "register w s --owner unknown-owner", 2, ""},
		"a relative state directory":       {"", "register w s --state-dir state", 2, ""},
		"a state directory that climbs":    {"", "register w s --state-dir /a/../b", 2, ""},
		"a death handle that is no proof":  {"", "register w s --death-handle timeout", 2, ""},
		"a pid with a leading zero":        {"", "register w s --death-handle process|042", 2, ""},
		"a tmux window":                    {"", "register w s --death-handle tmux-window|a|@3", 0, "w\ts\t-\t-\t-\ttmux-window a @3\t-\t-"},
		"a pinned tmux window":             {"", "register w s --death-handle tmux-window|a|@3|12.34|name", 0, "w\ts\t-\t-\t-\ttmux-window a @3 12.34 name\t-\t-"},
		"a tmux window pinned to nonsense": {"", "register w s --death-handle tmux-window|a|@3|x|name", 2, ""},
		"an amend of nothing named":        {liveRow, "amend w", 2, ""},
		"an inbox given and cleared":       {liveRow, "amend w --inbox a --clear-inbox", 2, ""},
	} {
		words := strings.Fields(c.args)
		for i := range words {
			words[i] = strings.ReplaceAll(words[i], "|", " ")
		}
		got := Decide(row(t, c.before), words[0], words[1:])
		if got.Exit != c.exit {
			t.Errorf("%s: exit %d, want %d", name, got.Exit, c.exit)
		}
		after := ""
		if got.Row != nil {
			_, after, _ = strings.Cut(got.Row.String(), "\t")
		}
		if after != c.after {
			t.Errorf("%s: wrote %q, want %q", name, after, c.after)
		}
	}
	// An amend keeps the row's own time; every other write takes a new one.
	if got := Decide(row(t, liveRow), "amend", []string{"w", "--name", "pilot"}); !got.KeepsTime {
		t.Error("an amend takes a new time")
	}
}

// text is the registry as it stands, and put adds a line to it.
func (b *booth) text() string {
	b.t.Helper()
	text, err := readRegistry(b.home)
	if err != nil {
		b.t.Fatal(err)
	}
	return text
}

func (b *booth) put(line string) {
	b.t.Helper()
	text := b.text()
	if err := os.WriteFile(filepath.Join(b.home, "registry"), []byte(text+line+"\n"), 0o600); err != nil {
		b.t.Fatal(err)
	}
}

// tornRows are last rows of the worker w no reader takes, whose fields are
// those of a register of w in alpha.
var tornRows = map[string]string{
	"ten columns":               "10\tw\talpha\t-\t-\t-\t-\t-\t-\tmore",
	"ten columns, closed":       "10\tw\talpha\t-\t-\t-\t-\tclosed\t-\t-",
	"eight columns, not closed": "10\tw\talpha\t-\t-\t-\t-\topen",
	"four columns":              "10\tw\talpha\t-",
	"two columns":               "10\tw",
	"a time that is no number":  "x\tw\talpha\t-\t-\t-\t-\t-\t-",
	"a time past counting":      "9999999999999999999\tw\talpha\t-\t-\t-\t-\t-\t-",
	"a time with a sign":        "+10\tw\talpha\t-\t-\t-\t-\t-\t-",
	"a time of twenty digits":   "00000000000000000010\tw\talpha\t-\t-\t-\t-\t-\t-",
	"a scope that is a path":    "10\tw\ta/b\t-\t-\t-\t-\t-\t-",
	"closed, with no scope":     "10\tw\t\t-\t-\t-\t-\tclosed",
	"closed, with no time":      "x\tw\talpha\t-\t-\t-\t-\tclosed",
}

// REQ-F1.6: with the switch on, a retire over a row that cannot be read closes
// nothing, and the worker's unread item stands.
func TestARowThatCannotBeReadIsNotRetired(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha")
	b.unreadItem()
	for name, line := range tornRows {
		b.put(line)
		before := b.text()
		b.want(3, "retire", "w", "alpha")
		if got := b.text(); got != before || b.worker("w").State != store.LiveState {
			t.Errorf("%s: the row is %s, the registry:\n%s", name, b.worker("w").State, got)
		}
	}
}

// REQ-F1.1, REQ-F1.6: with a last row that cannot be read, a line still due
// stays due and nothing is written after that row, until a register writes a
// whole one.
func TestATornRowKeepsTheLineDue(t *testing.T) {
	for name, change := range map[string]func(b *booth) error{
		"retired": func(b *booth) error { return b.st.Retire(b.t.Context(), "w") },
		"live":    func(b *booth) error { return b.st.Recover(b.t.Context(), "w") },
	} {
		t.Run(name, func(t *testing.T) {
			b := newBooth(t)
			b.turnOn()
			for torn, line := range tornRows {
				b.want(0, "register", "w", "alpha")
				if err := change(b); err != nil {
					t.Fatal(err)
				}
				b.put(line)
				before, state := b.text(), b.worker("w").State
				b.want(3, "retire", "w", "alpha")
				b.want(3, "register", "w", "alpha", "--heal")
				b.want(2, "amend", "w", "--name", "one")
				b.sync("w")
				b.sync("w")
				if err := b.shim.Export(t.Context(), b.st, "w"); err == nil {
					t.Errorf("%s: an export of its own said nothing", torn)
				}
				if got := b.text(); got != before || b.worker("w").State != state {
					t.Errorf("%s: the row is %s, the registry:\n%s", torn, b.worker("w").State, got)
				}
				if due, err := b.st.RegistryDue(t.Context()); err != nil || !slices.Equal(due, []string{"w"}) {
					t.Errorf("%s: lines due: %v, %v", torn, due, err)
				}
				b.want(0, "register", "w", "alpha")
				if r, w := b.line(), b.worker("w"); r == nil || r.Closed || w.State != store.LiveState {
					t.Errorf("%s: registered, the line is %+v, the row %s", torn, r, w.State)
				}
				if due, err := b.st.RegistryDue(t.Context()); err != nil || len(due) != 0 {
					t.Errorf("%s: registered, lines still due: %v, %v", torn, due, err)
				}
			}
		})
	}
}

// REQ-F1.1: a register whose line could not be written says to register the
// worker again, which writes it also after a row that cannot be read. Any other
// call's line is written at a later one, and it says so.
func TestARegisterThatCouldNotFinishSaysToRegisterAgain(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha")
	root, only := b.shim.Root, t.TempDir()
	body := fmt.Sprintf("#!/bin/sh\n[ \"$1\" = root ] || exit 2\nexec '%s' \"$@\"\n", filepath.Join(root, "scripts", FleetState+"-shell.sh"))
	if err := errors.Join(os.Mkdir(filepath.Join(only, "scripts"), 0o700),
		os.WriteFile(filepath.Join(only, "scripts", FleetState+"-shell.sh"), []byte(body), 0o700)); err != nil {
		t.Fatal(err)
	}
	const again, later = "register it again", "written at a later call"
	b.shim.Root = only
	b.want(2, "amend", "w", "--name", "one")
	if said := b.errs.String(); !strings.Contains(said, later) || strings.Contains(said, again) {
		t.Errorf("an amend said %q", said)
	}
	b.shim.Root = root
	b.sync()
	if r := b.line(); r == nil || r.Name != "one" {
		t.Errorf("after a later look the line is %+v", r)
	}
	b.put("10\tw\talpha\t-")
	b.shim.Root = only
	b.want(2, "register", "w", "alpha")
	if said := b.errs.String(); !strings.Contains(said, again) || strings.Contains(said, later) {
		t.Errorf("a register said %q", said)
	}
	b.shim.Root = root
	b.sync("w")
	b.want(0, "register", "w", "alpha")
	b.sync()
	if r := b.line(); r == nil || r.Closed {
		t.Errorf("registered again, the line is %+v", r)
	}
}

// REQ-F1.1: a register writes a line of its own also after a last row with no
// newline, and leaves that row as it was.
func TestARegisterAfterARowWithNoNewline(t *testing.T) {
	for _, live := range []bool{false, true} {
		for _, last := range []string{"10\tw\talpha\t-", "10\tv\talpha", "10\tv\talpha\t-\x00\x00"} {
			b := newBooth(t)
			if live {
				b.turnOn()
			}
			if err := os.WriteFile(filepath.Join(b.home, "registry"), []byte(last), 0o600); err != nil {
				t.Fatal(err)
			}
			b.want(0, "register", "w", "alpha")
			if r := b.line(); r == nil || r.Closed || !strings.HasPrefix(b.text(), last+"\n") {
				t.Errorf("live %t: the line is %+v, the registry:\n%s", live, r, b.text())
			}
		}
	}
}

// REQ-F1.5: a process that has exited and is not reaped yet is recorded as the
// one it is, and as never seen to run. One on record already as the worker's own
// keeps the time it was seen.
func TestAnExitedProcessIsRecordedAsItself(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	s := start(t, t.TempDir(), "w", alone)
	s.exit(t)
	if in, err := (proc.System{}).Read(s.pids[0]); err != nil || !in.Zombie {
		t.Fatalf("the process is %+v, %v", in, err)
	}
	b.want(0, "register", "w", "alpha", "--death-handle", process(s.pids[0]))
	ps := b.worker("w").Processes
	if len(ps) != 1 || ps[0].ID != s.ids[0] || ps[0].Seen.Unix() != 0 {
		t.Fatalf("recorded %+v", ps)
	}
	if err := b.st.SeenProcess(t.Context(), ps[0].Number); err != nil {
		t.Fatal(err)
	}
	seen := b.worker("w").Processes[0].Seen
	b.want(0, "amend", "w", "--name", "one")
	if ps = b.worker("w").Processes; len(ps) != 1 || seen.Unix() == 0 || !ps[0].Seen.Equal(seen) {
		t.Errorf("then recorded %+v, want it seen at %s", ps, seen)
	}
}

// REQ-F1.5: what a row's process that has exited and is not reaped yet says of
// others: its group is the worker's, what another session runs under stays
// left, and one that started after the row was written says nothing.
func TestWhatAnExitedProcessOfARowSpeaksFor(t *testing.T) {
	exited := proc.Info{PID: 100, Start: "s100", PPID: 1, PGID: 100, Zombie: true, Started: epoch.Add(-time.Minute)}
	under := exited
	under.PPID = 300
	at := func(pid, pgid int) proc.Info {
		return proc.Info{PID: pid, Start: "a", PPID: 1, PGID: pgid, Started: epoch.Add(-time.Minute)}
	}
	h := &staged{}
	read := func(row time.Time) *store.Process {
		t.Helper()
		p, err := (&desk{Shim: &Shim{Host: h}}).recorded("w", 100, row)
		if err != nil {
			t.Fatal(err)
		}
		return p
	}
	h.all = []proc.Info{exited, at(101, 100)}
	if p := read(epoch.Add(-time.Hour)); p != nil {
		t.Errorf("one that started after its row was written is recorded as %+v", p)
	}
	p := read(epoch)
	if p == nil {
		t.Fatal("the exited process is not recorded")
	}
	earlier := store.Process{PID: 100, Start: "earlier", PGID: 100, Seen: epoch.Add(-time.Hour)}
	for name, recorded := range map[string][]store.Process{"alone": {*p}, "after an earlier life's": {earlier, *p}, "before it": {*p, earlier}} {
		if b := belonging(h, h.all, "w", recorded, nil, nil, nil, nil); !slices.Equal(pidsOf(b.ours), []int{101}) || len(b.unsure) != 0 {
			t.Errorf("%s: ours are %v, unsure %v", name, pidsOf(b.ours), pidsOf(b.unsure))
		}
	}
	h.all, h.markers = []proc.Info{at(300, 300), under}, map[int]string{300: "v"}
	b := belonging(h, h.all, "v", nil, nil, nil, map[proc.ID]bool{read(epoch).ID: true}, nil)
	if len(b.ours) != 0 || !slices.Equal(pidsOf(b.unsure), []int{300}) {
		t.Errorf("what another session's runs under: ours are %v, unsure %v", pidsOf(b.ours), pidsOf(b.unsure))
	}
}

// mirrored is a store that takes rows in from a host whose table is written.
func mirrored(t *testing.T) (*yard, *staged, func(worker, scope string)) {
	t.Helper()
	y, h := newYard(t, nil), &staged{}
	y.c.Host = h
	d := &desk{Shim: &Shim{Host: h, Root: "/plugin/1"}, st: y.s, live: true}
	return y, h, func(worker, scope string) {
		t.Helper()
		y.must(d.mirror(t.Context(), &Row{Worker: worker, Scope: scope, Owner: "mission-control:alpha", Backend: absent, StateDir: absent,
			Death: "process 100", Name: absent, Inbox: absent}))
	}
}

// aged is a process of a written table that started a minute before epoch.
func aged(pid, pgid int, start string, exited bool) proc.Info {
	return proc.Info{PID: pid, Start: start, PPID: 1, PGID: pgid, Zombie: exited, Started: epoch.Add(-time.Minute)}
}

// REQ-F1.5: an exited process that has the pid of the one on record and another
// start time is not taken for the worker's, and what it left is named.
func TestAnExitedStrangerIsNotTakenIn(t *testing.T) {
	y, h, mirror := mirrored(t)
	h.all = []proc.Info{aged(100, 100, "s100", false)}
	mirror("w", "alpha:task-1")
	was := y.processes("w")
	h.all = []proc.Info{aged(100, 100, "later", true), aged(101, 100, "s101", false)}
	mirror("w", "alpha:task-2")
	if now := y.processes("w"); len(was) != 1 || !slices.Equal(now, was) {
		t.Errorf("the record is %+v, want %+v", now, was)
	}
	if b := belonging(h, h.all, "w", y.processes("w"), nil, nil, nil, nil); len(b.ours) != 0 || !slices.Equal(pidsOf(b.unsure), []int{101}) {
		t.Errorf("ours are %v, unsure %v", pidsOf(b.ours), pidsOf(b.unsure))
	}
}

// REQ-F1.5: where the one on record was gone before it was read, an exited
// process with its pid is recorded as itself.
func TestAnExitedProcessIsRecordedBesideOneThatWasGone(t *testing.T) {
	y, h, mirror := mirrored(t)
	mirror("w", "alpha:task-1")
	h.all = []proc.Info{aged(100, 100, "s100", true)}
	mirror("w", "alpha:task-2")
	ps := y.processes("w")
	if len(ps) != 2 || ps[0].Start != unrecorded+"w" || ps[1].Start != "s100" || ps[1].Seen.Unix() != 0 {
		t.Errorf("recorded %+v", ps)
	}
}

// REQ-F1.5: an exited process on record as told to end, or for another worker,
// stays on record as it is when a row names it. The row's worker is judged, and
// what runs in that process's group is no more its own than before.
func TestAnExitedProcessOnRecordStaysAsItIs(t *testing.T) {
	for name, put := range map[string]func(y *yard, h *staged, mirror func(worker, scope string)){
		"for another worker": func(_ *yard, h *staged, mirror func(worker, scope string)) {
			h.all[0].Zombie = false
			mirror("v", "alpha:task-1")
			h.all[0].Zombie = true
		},
		"for another worker, never seen": func(_ *yard, _ *staged, mirror func(worker, scope string)) { mirror("v", "alpha:task-1") },
		"as told to end": func(y *yard, _ *staged, _ func(worker, scope string)) {
			y.worker("w", "mc", "", nil)
			y.must(y.s.RecordTold(t.Context(), "w", []store.Process{{PID: 100, Start: "s100", PGID: 100, Root: "/"}}))
		},
	} {
		t.Run(name, func(t *testing.T) {
			y, h, mirror := mirrored(t)
			h.all = []proc.Info{aged(100, 100, "s100", true), aged(101, 100, "s101", false)}
			put(y, h, mirror)
			on := func() store.Process {
				all, err := y.s.Processes(t.Context(), store.ProcessQuery{})
				y.must(err)
				i := slices.IndexFunc(all, func(p store.Process) bool { return p.Start == "s100" })
				if i < 0 {
					t.Fatalf("on record are %+v", all)
				}
				return all[i]
			}
			was := on()
			others := map[proc.ID]bool{was.ID: was.Session != "w"}
			y.clock.Advance(time.Minute)
			for _, scope := range []string{"alpha:task-2", "alpha:task-3"} {
				mirror("w", scope)
				if b := belonging(h, h.all, "w", y.processes("w"), nil, nil, others, nil); len(b.ours) != 0 || !slices.Equal(pidsOf(b.unsure), []int{101}) {
					t.Errorf("ours are %v, unsure %v", pidsOf(b.ours), pidsOf(b.unsure))
				}
				if was.Session != "w" {
					mirror(was.Session, scope)
				}
				if now := on(); now != was {
					t.Errorf("the record is %+v, want %+v", now, was)
				}
				for _, id := range []string{"w", was.Session} {
					w, err := y.s.Worker(t.Context(), id)
					y.must(err)
					if state, err := y.c.process(t.Context(), *w); err != nil || state != proc.Exited {
						t.Errorf("the process of %s is %v, %v", id, state, err)
					}
				}
			}
		})
	}
}

// REQ-H1.7: the body and the core give one answer over a row that cannot be
// read, whichever of them decides.
func TestATornRowIsAnsweredAlike(t *testing.T) {
	off, on := newBooth(t), newBooth(t)
	on.turnOn()
	judged, differed := 0, 0
	for name, line := range tornRows {
		for _, c := range []struct {
			rc   int
			args []string
		}{
			{3, []string{"retire", "w", "alpha"}},
			{3, []string{"register", "w", "alpha", "--heal"}},
			{3, []string{"register", "w", "beta", "--heal"}},
			{2, []string{"amend", "w", "--name", "one"}},
			{0, []string{"register", "w", "alpha", "--if-changed"}},
			{0, []string{"register", "w", "alpha", "--owner", "--heal", "--owner", "x"}},
		} {
			for _, b := range []*booth{off, on} {
				b.put(line)
				before := b.text()
				if got := b.run(FleetState, c.args...); got != c.rc {
					t.Errorf("%s, live %t, %v: exit %d, want %d: %s", name, b == on, c.args, got, c.rc, b.errs.String())
				}
				if wrote := strings.TrimPrefix(b.text(), before); (wrote != "") != (c.rc == 0) {
					t.Errorf("%s, live %t, %v: wrote %q", name, b == on, c.args, wrote)
				}
			}
			all, differ := off.tally()
			if all != judged+1 || differ != differed {
				t.Errorf("%s, %v: %d calls judged, %d differ, after %d and %d", name, c.args, all, differ, judged, differed)
			}
			judged, differed = all, differ
		}
	}
}

// REQ-F1.6: a retire the store has nothing to close for closes no line written
// since it looked.
func TestARetireOfNothingClosesNoLaterLine(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	bodies := b.shim.Root
	b.shim.Root = t.TempDir()
	later := "10\tw\talpha\t-\t-\t-\t-\t-\t-"
	body := fmt.Sprintf("#!/bin/sh\n[ \"$1\" != retire ] || printf '%%s\\n' '%s' >>'%s'\nexec '%s' \"$@\"\n",
		later, filepath.Join(b.home, "registry"), filepath.Join(bodies, "scripts", FleetState+"-shell.sh"))
	if err := errors.Join(os.Mkdir(filepath.Join(b.shim.Root, "scripts"), 0o700),
		os.WriteFile(filepath.Join(b.shim.Root, "scripts", FleetState+"-shell.sh"), []byte(body), 0o700)); err != nil {
		t.Fatal(err)
	}
	b.want(3, "retire", "w", "alpha")
	if r := b.line(); r != nil && r.Closed {
		t.Errorf("the line is %+v", r)
	}
}

// REQ-F1.1: the export of a retire takes in the line a shell body registered
// the worker with since, and does not close it.
func TestAnExportTakesInAnotherRegistration(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha", "--owner", "one", "--backend", "tmux")
	b.age()
	if err := b.st.Retire(t.Context(), "w"); err != nil {
		t.Fatal(err)
	}
	if rc := b.shim.child(t.Context(), FleetState, []string{"register", "w", "alpha", "--owner", "one", "--backend", "stream-json"}, &b.out, &b.errs); rc != 0 {
		t.Fatalf("exit %d: %s", rc, b.errs.String())
	}
	if err := b.shim.Export(t.Context(), b.st, "w"); err != nil {
		t.Fatal(err)
	}
	if r, w := b.line(), b.worker("w"); r.Closed || w.State != store.LiveState || w.Backend != "stream-json" {
		t.Errorf("the line is %+v, the row %+v", r, w)
	}
	if due, err := b.st.RegistryDue(t.Context()); err != nil || len(due) != 0 {
		t.Errorf("lines still due: %v, %v", due, err)
	}
	// What the body writes of that worker from then on holds.
	if rc := b.shim.child(t.Context(), FleetState, []string{"retire", "w", "alpha", "--owner", "one", "--backend", "stream-json"}, &b.out, &b.errs); rc != 0 {
		t.Fatalf("exit %d: %s", rc, b.errs.String())
	}
	b.sync()
	if r, w := b.line(), b.worker("w"); !r.Closed || w.State != store.RetiredState {
		t.Errorf("retired by the body, the line is %+v, the row %+v", r, w)
	}
}

// Only a line no older than the retire, of other fields than the owner's, and
// not the one the retire is to replace, registers a worker again.
func TestWhatRegistersARetiredWorkerAgain(t *testing.T) {
	retired := store.Worker{ID: "w", Owner: "one", State: store.RetiredState, Updated: epoch, Scope: "alpha", Backend: "tmux"}
	live := retired
	live.State = store.LiveState
	at := func(seconds int64, owner, backend, end string) string {
		return fmt.Sprintf("%d\tw\talpha\t%s\t%s\t-\t-\t%s", epoch.Unix()+seconds, owner, backend, end)
	}
	for name, c := range map[string]struct {
		line string
		w    store.Worker
		want bool
	}{
		"another backend, later":              {at(1, "one", "other", "-\t-"), retired, true},
		"another backend, in the same second": {at(0, "one", "other", "-\t-"), retired, true},
		"another backend, the line replaced":  {at(2, "one", "other", "-\t-"), retired, false},
		"another backend, earlier":            {at(-1, "one", "other", "-\t-"), retired, false},
		"the same, later":                     {at(1, "one", "tmux", "-\t-"), retired, false},
		"the same but named, later":           {at(1, "one", "tmux", "pilot\t-"), retired, false},
		"another owner, later":                {at(1, "two", "tmux", "-\t-"), retired, false},
		"closed, later":                       {at(1, "one", "other", "closed"), retired, false},
		"no line":                             {"", retired, false},
		"another backend, the worker live":    {at(1, "one", "other", "-\t-"), live, false},
	} {
		if got := again(row(t, c.line), &c.w, epoch.Unix()+2); got != c.want {
			t.Errorf("%s: %t, want %t", name, got, c.want)
		}
	}
}

// REQ-F1.1: an export that began while the worker was retired leaves the line
// of a registration that came in meanwhile.
func TestAnExportSparesALineRegisteredMeanwhile(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha", "--backend", "tmux")
	if err := b.st.Retire(t.Context(), "w"); err != nil {
		t.Fatal(err)
	}
	// Its fields are the retired row's: the row alone says it runs.
	next := *b.line()
	text, registry := b.text()+next.String()+"\n", filepath.Join(b.home, "registry")
	// The export waits at a pipe in the registry's place until it is written.
	if err := errors.Join(os.Remove(registry), syscall.Mkfifo(registry, 0o600)); err != nil {
		t.Fatal(err)
	}
	d := &desk{Shim: b.shim, script: FleetState, st: b.st, live: true}
	done := make(chan error, 1)
	go func() { done <- d.export(t.Context(), b.home, "w", false) }()
	pipe, err := os.OpenFile(registry, os.O_WRONLY|syscall.O_NONBLOCK, 0)
	for ; errors.Is(err, syscall.ENXIO); pipe, err = os.OpenFile(registry, os.O_WRONLY|syscall.O_NONBLOCK, 0) {
		select {
		case err := <-done:
			t.Fatalf("the export ended with the registry unread: %v", err)
		default:
			runtime.Gosched()
		}
	}
	if err != nil {
		t.Fatal(err)
	}
	err = errors.Join(d.mirror(t.Context(), &next), os.Remove(registry), os.WriteFile(registry, []byte(text), 0o600))
	_, wrote := pipe.WriteString(text)
	if err := errors.Join(err, wrote, pipe.Close(), <-done); err != nil {
		t.Fatal(err)
	}
	if r, w := b.line(), b.worker("w"); r.Closed || w.State != store.LiveState {
		t.Errorf("the line is %+v, the row %+v", r, w)
	}
}
