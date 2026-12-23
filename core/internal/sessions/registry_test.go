package sessions

import (
	"strings"
	"testing"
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
