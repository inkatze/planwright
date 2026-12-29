package admission

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/readiness"
)

func unreadable(format string, args ...any) Reading {
	return Reading{State: Unreadable, Why: fmt.Sprintf(format, args...)}
}

// ReadUsage reads the usage hold from what its script prints, run giving the
// output and exit code. The script exits 1 both when nothing holds and when it
// fails, so only the printed word is clear.
func ReadUsage(run func(ctx context.Context, program string) (out string, code int, err error)) func(context.Context, Ask) Reading {
	return func(ctx context.Context, a Ask) Reading {
		out, code, err := run(ctx, a.Program)
		if err != nil {
			return unreadable("%v", err)
		}
		if code == 1 && strings.TrimSpace(out) == "clear" {
			return Reading{State: Clear}
		}
		line, _, _ := strings.Cut(out, "\n")
		f := strings.Split(line, "\t")
		switch {
		case code != 0 || len(f) < 3 || f[0] != "held":
			return unreadable("the usage hold's script exited %d with no reading", code)
		case f[1] == "quota":
			return Reading{State: Held, Why: "a session stopped on the claude usage limit"}
		}
		return Reading{State: Held, Why: "the " + f[1] + " usage window is at " + f[2] + "%"}
	}
}

// parseLimit reads a setting that is a positive number or off.
func parseLimit(key, v string) (n int, off bool, err error) {
	if v == "off" {
		return 0, true, nil
	}
	n, err = strconv.Atoi(v)
	if err != nil || n < 1 {
		return 0, false, fmt.Errorf("%s is %q, neither a positive number nor off", key, v)
	}
	return n, false, nil
}

// BoundKey is the setting of the host-wide bound.
const BoundKey = "fleet_host_max_live_workers"

// rowFormat is the registry row form this reader knows.
const rowFormat = "1"

type sessionRow struct {
	program, kind string
	waiting       bool
	launched, seq int64
}

func digits(s string) bool {
	return s != "" && strings.Trim(s, "0123456789") == ""
}

// readRow reads one registry row. A field that is no number reads as none,
// as in a row written before the field was. Of a row it cannot read whole it
// gives what it could, naming a program only where the row names a session.
func readRow(path string) (sessionRow, error) {
	b, err := os.ReadFile(path) //nolint:gosec // G304: a file the registry's own listing named.
	if err != nil {
		return sessionRow{}, err
	}
	fields := map[string]string{}
	for line := range strings.Lines(string(b)) {
		k, v, _ := strings.Cut(strings.TrimSuffix(line, "\n"), "\t")
		if _, seen := fields[k]; !seen {
			fields[k] = v
		}
	}
	if fields["format"] != rowFormat {
		return sessionRow{}, fmt.Errorf("its format is %q", fields["format"])
	}
	r := sessionRow{program: fields["program"], kind: fields["kind"], waiting: fields["waiting"] != ""}
	if r.program == "" || r.kind == "" {
		err = errors.New("it names no program or no kind")
	}
	for key, into := range map[string]*int64{"launched": &r.launched, "seq": &r.seq} {
		if !digits(fields[key]) {
			continue
		}
		// One out of size reads as the largest there is, after every launch.
		n, bad := strconv.ParseInt(fields[key], 10, 64)
		*into, err = n, cmp.Or(err, bad)
	}
	return r, err
}

// before says whether a row reserved its place before the launch: by the
// reservation sequence when both have one, else by the launch time, where one
// of the same second counts.
func (r sessionRow) before(a Ask) bool {
	if r.seq > 0 && a.Seq > 0 {
		return r.seq < a.Seq
	}
	return r.launched <= a.Launched
}

// rowError is a session row that could not be read.
type rowError struct {
	row string
	err error
}

func (e *rowError) Error() string { return fmt.Sprintf("the session row %s: %v", e.row, e.err) }
func (e *rowError) Unwrap() error { return e.err }

type count struct{ working, waiting int }

// countSessions counts each program's sessions registered before the launch,
// a mission control never. A row that cannot be read fails the count, which
// then holds what the other rows and that one name; one removed while it runs
// is a session that ended.
func countSessions(reg string, a Ask) (map[string]count, error) {
	entries, err := os.ReadDir(reg)
	if errors.Is(err, fs.ErrNotExist) {
		return map[string]count{}, nil
	}
	if err != nil {
		return nil, err
	}
	counts := map[string]count{}
	var bad error
	for _, e := range entries {
		file := e.Name()
		if !strings.HasPrefix(file, "mc-") || strings.Contains(file, ".tmp.") || file == a.Name {
			continue
		}
		if !e.Type().IsRegular() {
			bad = cmp.Or(bad, error(&rowError{file, errors.New("it is no plain file")}))
			continue
		}
		r, err := readRow(filepath.Join(reg, file))
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			bad = cmp.Or(bad, error(&rowError{file, err}))
		}
		if r.program == "" || r.kind == "mission-control" || !r.before(a) {
			continue
		}
		c := counts[r.program]
		if r.waiting {
			c.waiting++
		} else {
			c.working++
		}
		counts[r.program] = c
	}
	return counts, bad
}

// ReadBound reads the host-wide bound over the session registry at reg. The
// load it holds on is the sessions at work, and limit is how many may be.
func ReadBound(reg string, limit func(context.Context) (string, error)) func(context.Context, Ask) Reading {
	return func(ctx context.Context, a Ask) Reading {
		v, err := limit(ctx)
		if err != nil {
			return unreadable("%v", err)
		}
		most, off, err := parseLimit(BoundKey, v)
		if err != nil {
			return unreadable("%v", err)
		}
		if off {
			return Reading{State: Off}
		}
		counts, err := countSessions(reg, a)
		if err != nil {
			r := unreadable("the sessions on this host cannot be counted: %v", err)
			if bad, ok := errors.AsType[*rowError](err); ok {
				r.Row, r.Rest = bad.row, boundOver(counts, most).State
			}
			return r
		}
		return boundOver(counts, most)
	}
}

func boundOver(counts map[string]count, most int) Reading {
	working, waiting := 0, 0
	var who []string
	for program, c := range counts {
		working += c.working
		waiting += c.waiting
		if c.working > 0 {
			who = append(who, fmt.Sprintf("%s %d", program, c.working))
		}
	}
	if working < most {
		return Reading{State: Clear}
	}
	slices.Sort(who)
	return Reading{State: Held, Why: fmt.Sprintf(
		"this host already runs %d working sessions across programs (%s), at the host-wide bound of %d (%s); %d waiting sessions are not counted",
		working, strings.Join(who, ", "), most, BoundKey, waiting)}
}

// LandingKey is the setting of the landing hold: a positive number, off, or
// ParallelKey, the name of the setting whose number it then takes.
const (
	LandingKey  = "launch_landing_hold"
	ParallelKey = "fleet_max_parallel_units"
)

// LandingReads is where the landing hold reads from.
type LandingReads struct {
	// Limit is the setting: a positive number or off.
	Limit func(ctx context.Context) (string, error)
	// Repos are the program's repositories, owner/name; beside an error, those
	// that could be named.
	Repos func(ctx context.Context, program string) ([]string, error)
	Open  func(ctx context.Context, repo string) ([]forge.OpenPull, error)
	// Ready is what readiness says of an open pull request.
	Ready func(ctx context.Context, repo, n string) (bool, error)
}

type unit struct{ repo, n string }

// openUnits lists the units' open pull requests in the program's
// repositories, or says that the launch's own branch heads one. The error is
// the first repository's that could not be read, and only where none heads one.
func openUnits(ctx context.Context, from LandingReads, repos []string, a Ask) (units []unit, own bool, err error) {
	seen := map[string]bool{}
	for _, repo := range repos {
		pulls, oerr := from.Open(ctx, repo)
		if oerr != nil {
			if err == nil {
				err = fmt.Errorf("the open pull requests of %s: %w", repo, oerr)
			}
			continue
		}
		for _, p := range pulls {
			if !strings.EqualFold(p.HeadRepo, p.BaseRepo) {
				continue
			}
			if a.Branch != "" && p.Head == a.Branch && (strings.EqualFold(a.Repo, repo) || strings.EqualFold(a.Repo, p.BaseRepo)) {
				return nil, true, nil
			}
			key := strings.ToLower(p.BaseRepo) + "#" + p.Number
			if readiness.KindOf(p.Head) != readiness.Other && !seen[key] {
				seen[key] = true
				units = append(units, unit{repo, p.Number})
			}
		}
	}
	return units, false, err
}

// ReadLanding reads the landing hold: whether the program has as many open
// pull requests that are not ready as the setting allows. Only a unit's pull
// request counts, by its branch, and only from the repository itself. A launch
// whose branch already heads an open one opens no new one, so it is clear.
// Readiness is read only while the answer could still be a hold.
func ReadLanding(from LandingReads) func(context.Context, Ask) Reading {
	return func(ctx context.Context, a Ask) Reading {
		v, err := from.Limit(ctx)
		if err != nil {
			return unreadable("%v", err)
		}
		most, off, err := parseLimit(LandingKey, v)
		if err != nil {
			return unreadable("%v", err)
		}
		if off {
			return Reading{State: Off}
		}
		repos, unnamed := from.Repos(ctx, a.Program)
		units, own, err := openUnits(ctx, from, repos, a)
		switch {
		case own:
			return Reading{State: Clear}
		case unnamed != nil:
			return unreadable("the program's repositories: %v", unnamed)
		case err != nil:
			return unreadable("%v", err)
		}
		var waiting []string
		for i, u := range units {
			if len(waiting)+len(units)-i < most {
				break
			}
			ready, err := from.Ready(ctx, u.repo, u.n)
			if err != nil {
				return unreadable("the readiness of %s#%s: %v", u.repo, u.n, err)
			}
			if ready {
				continue
			}
			if waiting = append(waiting, u.repo+"#"+u.n); len(waiting) == most {
				return Reading{State: Held, Why: fmt.Sprintf(
					"the program has %d or more open pull requests that are not ready (%s), at its landing hold of %d (%s)",
					most, strings.Join(waiting, ", "), most, LandingKey)}
			}
		}
		return Reading{State: Clear}
	}
}
