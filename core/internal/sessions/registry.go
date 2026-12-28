package sessions

import (
	"errors"
	"regexp"
	"strconv"
	"strings"
)

// Row is one row of the worker registry, whose last row for a worker is the
// one in force. "-" is an absent value in every column past the scope.
type Row struct {
	Time     int64
	Worker   string
	Scope    string
	Owner    string
	Backend  string
	StateDir string
	Death    string
	Name     string
	Inbox    string
	// Closed is a retired worker's row, which carries no name or inbox.
	Closed bool
	// width is the columns the row was read with, 0 for one made here.
	width int
}

const (
	absent = "-"
	closed = "closed"
	// openWidth and closedWidth are a row's columns as they are written now,
	// bareWidth one from before the owner column and plainWidth one from
	// before the name and the inbox.
	openWidth, closedWidth, plainWidth, bareWidth = 9, 8, 7, 3
)

var (
	timeGrammar    = regexp.MustCompile(`^[0-9]{1,18}$`)
	fieldGrammar   = regexp.MustCompile(`^[A-Za-z0-9._=@:-]{1,128}$`)
	ownerGrammar   = regexp.MustCompile(`^[A-Za-z0-9._:][A-Za-z0-9._:-]{0,127}$`)
	backendGrammar = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,63}$`)
	processGrammar = regexp.MustCompile(`^process ([1-9][0-9]{0,9})$`)
	tmuxGrammar    = regexp.MustCompile(`^tmux-window (\S+) (\S+)( [0-9]+\.[0-9]+ (\S+))?$`)
	tmuxToken      = regexp.MustCompile(`^[A-Za-z0-9._@%][A-Za-z0-9._@%-]{0,127}$`)
	inboxGrammar   = regexp.MustCompile(`^[A-Za-z0-9._][A-Za-z0-9._-]{0,127}$`)
)

func dots(v string) bool { return v == "." || v == ".." }

func validField(v string) bool { return fieldGrammar.MatchString(v) && !dots(v) }

func validName(v string) bool { return validField(v) && v[0] != '-' }

func validInbox(v string) bool { return inboxGrammar.MatchString(v) && !dots(v) }

// unknownOwner is what a reader calls a row with no owner, so no row may
// store it as one.
const unknownOwner = "unknown-owner"

func validOwner(v string) bool {
	return ownerGrammar.MatchString(v) && !dots(v) && v != unknownOwner
}

func validStateDir(v string) bool {
	if !strings.HasPrefix(v, "/") || v == "/" || len(v) > 4096 {
		return false
	}
	return !strings.ContainsFunc(v, func(r rune) bool { return r < ' ' || r == 0x7f }) &&
		!strings.Contains(v+"/", "/../")
}

func validDeath(v string) bool {
	if v == "none" || processGrammar.MatchString(v) {
		return true
	}
	m := tmuxGrammar.FindStringSubmatch(v)
	if len(m) == 0 {
		return false
	}
	return tmuxToken.MatchString(m[1]) && tmuxToken.MatchString(m[2]) &&
		(m[3] == "" || (tmuxToken.MatchString(m[4]) && len(strings.Fields(m[3])[0]) <= 40))
}

// PID is the process a row's death handle names, 0 when it names none.
func (r *Row) PID() int {
	m := processGrammar.FindStringSubmatch(r.Death)
	if m == nil {
		return 0
	}
	pid, err := strconv.Atoi(m[1])
	if err != nil || pid <= 1 {
		return 0
	}
	return pid
}

// ParseRow reads one row, in any of the widths the registry has had.
func ParseRow(line string) (*Row, error) {
	f := strings.Split(line, "\t")
	torn := errors.New("sessions: a torn registry row")
	n := len(f)
	if n != bareWidth && n != plainWidth && n != closedWidth && n != openWidth {
		return nil, torn
	}
	at, err := strconv.ParseInt(f[0], 10, 64)
	if err != nil || !timeGrammar.MatchString(f[0]) || !validField(f[1]) || !validField(f[2]) || (n == closedWidth && f[7] != closed) {
		return nil, torn
	}
	for len(f) < openWidth {
		f = append(f, absent)
	}
	r := &Row{Time: at, Worker: f[1], Scope: f[2], Owner: f[3], Backend: f[4], StateDir: f[5], Death: f[6], Name: f[7], Inbox: f[8],
		Closed: n == closedWidth, width: n}
	if r.Closed {
		r.Name = absent
	}
	return r, nil
}

// String is the row as the registry holds it.
func (r *Row) String() string {
	f := []string{strconv.FormatInt(r.Time, 10), r.Worker, r.Scope, r.Owner, r.Backend, r.StateDir, r.Death}
	if r.Closed {
		return strings.Join(append(f, closed), "\t")
	}
	return strings.Join(append(f, r.Name, r.Inbox), "\t")
}

// Same says whether two rows say the same of a worker, whenever each was
// written.
func (r *Row) Same(o *Row) bool {
	if r == nil || o == nil {
		return r == o
	}
	a, b := *r, *o
	a.Time, b.Time, a.width, b.width = 0, 0, 0, 0
	return a == b
}

// Last is a worker's row in force in a registry's text, nil when it has none
// that can be read.
func Last(registry, worker string) *Row {
	last, _ := lastOf(registry, worker)
	return last
}

// lastOf is Last, and whether the worker's last row is one that cannot be read.
func lastOf(registry, worker string) (last *Row, torn bool) {
	for line := range strings.Lines(registry) {
		line = strings.TrimSuffix(line, "\n")
		if f := strings.SplitN(line, "\t", 3); len(f) < 2 || f[1] != worker {
			continue
		}
		// A torn last row hides the one before it, as it does from the script.
		var err error
		last, err = ParseRow(line)
		torn = err != nil
	}
	return last, torn
}

// Outcome is what a registry call comes to: its exit code, and the row it
// writes, nil when it writes none. KeepsTime says the row takes the time of
// the one before it.
type Outcome struct {
	Exit      int
	Row       *Row
	KeepsTime bool
}

// The exit codes of the registry verbs. Nothing is one that found nothing to
// write.
const (
	exitDone    = 0
	exitHeld    = 1
	exitRefused = 2
	exitNothing = 3
)

// The verbs that write the registry.
const (
	verbRegister = "register"
	verbRetire   = "retire"
	verbAmend    = "amend"
)

// Answer answers one registry call against a registry's text. A last row that
// cannot be read is not a missing one: an amend of it is refused, and a heal
// leaves it as it is.
func Answer(registry, worker, verb string, args []string) Outcome {
	was, torn := lastOf(registry, worker)
	want := Decide(was, verb, args)
	if !torn {
		return want
	}
	if verb == verbAmend {
		return Outcome{Exit: exitRefused}
	}
	if _, condition, ok := registration(verb, args); ok && condition == "--heal" {
		return Outcome{Exit: exitNothing}
	}
	return want
}

// Decide answers one registry call against the worker's row in force.
func Decide(before *Row, verb string, args []string) Outcome {
	refused := Outcome{Exit: exitRefused}
	switch verb {
	case verbRegister, verbRetire:
		want, condition, ok := registration(verb, args)
		if !ok {
			return refused
		}
		return register(before, verb, condition, want)
	case verbAmend:
		a, ok := amendment(args)
		if !ok {
			return refused
		}
		return a.apply(before)
	}
	return refused
}

// registration reads the arguments of a register or a retire.
func registration(verb string, args []string) (want Row, condition string, ok bool) {
	want = Row{Owner: absent, Backend: absent, StateDir: absent, Death: absent, Name: absent, Inbox: absent}
	var words []string
	flags := map[string]struct {
		into  *string
		valid func(string) bool
	}{
		"--owner": {&want.Owner, validOwner}, "--backend": {&want.Backend, validBackend},
		"--state-dir": {&want.StateDir, validStateDir}, "--death-handle": {&want.Death, validDeath},
	}
	for i := 0; i < len(args); i++ {
		f, known := flags[args[i]]
		switch {
		case args[i] == "--if-changed" || args[i] == "--heal":
			if verb == verbRetire || (condition != "" && condition != args[i]) {
				return want, "", false
			}
			condition = args[i]
		case known:
			i++
			if i >= len(args) {
				return want, "", false
			}
			*f.into = args[i]
		case strings.HasPrefix(args[i], "--"):
			return want, "", false
		default:
			words = append(words, args[i])
		}
	}
	// The script judges the value a flag ends with, not each it is given.
	for _, f := range flags {
		if *f.into != absent && !f.valid(*f.into) {
			return want, "", false
		}
	}
	if len(words) != 2 || !validField(words[0]) || !validField(words[1]) {
		return want, "", false
	}
	want.Worker, want.Scope = words[0], words[1]
	return want, condition, true
}

func validBackend(v string) bool { return backendGrammar.MatchString(v) }

// matches says whether the row before says of the worker what want does, a
// name and an inbox aside. A bare row never does.
func (r *Row) matches(want Row) bool {
	want.Time, want.Name, want.Inbox, want.Closed, want.width = r.Time, r.Name, r.Inbox, r.Closed, r.width
	return r.width != bareWidth && *r == want
}

func register(before *Row, verb, condition string, want Row) Outcome {
	live, same := before != nil && !before.Closed, before != nil && before.matches(want)
	if verb == verbRetire {
		if !live || !same {
			return Outcome{Exit: exitNothing}
		}
		want.Closed = true
		return Outcome{Row: &want}
	}
	switch {
	case condition == "--if-changed" && live && same,
		condition == "--heal" && (live || same):
		return Outcome{Exit: exitNothing}
	}
	return Outcome{Row: &want}
}

// amended is an amend's own arguments: nil leaves a column as it is.
type amended struct {
	worker      string
	name, inbox *string
}

func amendment(args []string) (amended, bool) {
	var a amended
	cleared, given := false, false
	none := absent
	for i := 0; i < len(args); i++ {
		switch {
		case args[i] == "--name" || args[i] == "--inbox":
			if i+1 >= len(args) {
				return a, false
			}
			if args[i] == "--name" {
				a.name = &args[i+1]
			} else {
				a.inbox, given = &args[i+1], true
			}
			i++
		case args[i] == "--clear-inbox":
			a.inbox, cleared = &none, true
		case strings.HasPrefix(args[i], "--") || a.worker != "":
			return a, false
		default:
			a.worker = args[i]
		}
	}
	switch {
	case cleared && given, !validField(a.worker), a.name == nil && a.inbox == nil,
		a.name != nil && !validName(*a.name), given && !validInbox(*a.inbox):
		return a, false
	}
	return a, true
}

func (a amended) apply(before *Row) Outcome {
	if before == nil || before.Closed {
		return Outcome{Exit: exitNothing}
	}
	after := *before
	if a.name != nil {
		after.Name = *a.name
	}
	if a.inbox != nil {
		after.Inbox = *a.inbox
	}
	// A row with fewer columns is written again whole.
	if after == *before && (before.width == 0 || before.width == openWidth) {
		return Outcome{}
	}
	after.width = 0
	return Outcome{Row: &after, KeepsTime: true}
}
