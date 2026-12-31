package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/ledger"
	"github.com/inkatze/planwright/core/internal/store"
)

const handoverUsage = `usage: planwright handover <verb> --program <p> [--store <dir>] [--root <dir>]
  live                       print live
  brief [--session <name>] [--predecessor <name>] [--out <file>]
                             write the program's brief from the store, and print what changed since the last
  is-brief --file <file>     pass that brief alone
  ack request:<id> commitment:<id>...
                             the calling session has them
  take [--check]             take the program's name; --check moves nothing
Each says nothing and passes while the request ledger is off.`

var errSessionBrief = errors.New("the brief of a mission control's successor is generated from the store, and takes no text of a session's: record what it should carry (planwright request)")

// sessionName is a session's handle as scripts/mc-lib.sh takes one, or - for
// none.
var sessionName = regexp.MustCompile(`^[A-Za-z0-9._=@:][A-Za-z0-9._=@:-]{0,127}$|^-?$`)

func namesSession(name string) bool {
	return sessionName.MatchString(name) && name != "." && name != ".."
}

func handleOf(name string) string {
	if name == "-" {
		return ""
	}
	return name
}

// succession is one call of the handover command over the live ledger.
type succession struct {
	s       *store.Store
	clk     clock.Clock
	root    string
	set     ledger.Settings
	program string
	out     io.Writer
	errw    io.Writer
}

func handoverCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	usage := func() int {
		fmt.Fprintln(errw, handoverUsage)
		return exitUsage
	}
	if len(args) == 0 {
		return usage()
	}
	verb := args[0]
	takes, known := map[string][]string{"live": {}, "brief": {"session", "predecessor", "out"}, "is-brief": {"file"}, "ack": {}, "take": {"check"}}[verb]
	flags := flag.NewFlagSet("handover", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "")
	dir := flags.String("store", "", "")
	program := flags.String("program", "", "")
	to, from := flags.String("session", "", ""), flags.String("predecessor", "", "")
	file, given := flags.String("out", "", ""), flags.String("file", "", "")
	check := flags.Bool("check", false, "")
	var names []string
	rest := args[1:]
	for len(rest) > 0 {
		if flags.Parse(rest) != nil {
			return usage()
		}
		if rest = flags.Args(); len(rest) > 0 {
			names, rest = append(names, rest[0]), rest[1:]
		}
	}
	flags.Visit(func(f *flag.Flag) {
		known = known && (slices.Contains([]string{"root", "store", "program"}, f.Name) || slices.Contains(takes, f.Name))
	})
	if !known || *program == "" || (verb == "ack") != (len(names) > 0) || (verb == "is-brief") != (*given != "") ||
		!namesSession(*to) || !namesSession(*from) {
		return usage()
	}
	err := func() (err error) {
		c, done, err := liveSuccession(ctx, clk, *root, *dir, *program, out, errw)
		if err != nil || c == nil {
			return err
		}
		defer func() { err = errors.Join(err, done()) }()
		switch verb {
		case "live":
			_, err := fmt.Fprintln(out, "live")
			return err
		case "brief":
			return c.brief(ctx, ledger.Succession{Program: *program, Successor: handleOf(*to), Predecessor: handleOf(*from)}, *file)
		case "is-brief":
			return c.isBrief(ctx, *given)
		case "ack":
			return c.s.Acknowledge(ctx, *program, os.Getenv("CLAUDE_CODE_SESSION_ID"), names)
		}
		return c.take(ctx, os.Getenv("CLAUDE_CODE_SESSION_ID"), *check)
	}()
	if err != nil {
		fmt.Fprintf(errw, "planwright: handover %s: %v\n", verb, err)
		return exitFailed
	}
	return exitOK
}

// liveSuccession is the command over the ledger once it is on for a program,
// nil while it is off. The store and then its switch are read first, and a
// store that cannot be read is an error: the ledger may be on.
func liveSuccession(ctx context.Context, clk clock.Clock, root, dir, program string, out, errw io.Writer) (*succession, func() error, error) {
	if dir == "" {
		dir, _ = installedStore()
	}
	if dir == "" {
		return nil, nil, nil
	}
	if err := store.Present(dir); errors.Is(err, fs.ErrNotExist) {
		return nil, nil, nil
	} else if err != nil {
		return nil, nil, err
	}
	p, s, m, err := openLedger(ctx, clk, root, dir)
	if err != nil {
		return nil, nil, err
	}
	c := &succession{s: s, clk: clk, root: root, program: program, out: out, errw: errw}
	current, err := m.Current(ctx, ledger.Slice.Name, "")
	if err != nil || !current || !m.Live(ctx, ledger.Slice.Name, program) {
		return nil, nil, errors.Join(err, s.Close())
	}
	if c.set, err = readLedger(ctx, clk, root, p.dir); err != nil {
		return nil, nil, errors.Join(err, s.Close())
	}
	return c, s.Close, nil
}

// programBrief writes a program's brief once its rule file is taken in, and
// gives what changed since the last. A brief that cannot be made is raised to
// whoever holds the program's name.
func programBrief(ctx context.Context, clk clock.Clock, s *store.Store, root string, to ledger.Succession) (text, changed string, err error) {
	err = takeRules(ctx, clk, s, root, to.Program, ledger.RuleWrite{}, "")
	if err != nil {
		err = fmt.Errorf("the rules of %s cannot be read, and no brief goes without them: %w", to.Program, err)
	} else if text, err = (&ledger.Briefs{Store: s, Clock: clk}).Program(ctx, to); err == nil {
		var was string
		if was, err = s.PutBrief(ctx, ledger.ProgramSubject(to.Program), text); err == nil {
			if was == "" {
				return text, "There is no brief before it.\n", nil
			}
			return text, ledger.Diff(was, text), nil
		}
	}
	id := fmt.Sprintf("brief-refused:%s:%d", to.Program, clk.Now().Unix())
	_, raised := s.Record(ctx, id, store.KindFailure, store.RoleOwner(to.Program), "", to.Program,
		"The handover brief of "+to.Program+" was refused: "+err.Error(), "")
	return "", "", errors.Join(err, raised)
}

func (c *succession) brief(ctx context.Context, to ledger.Succession, file string) error {
	if file != "" {
		abs, err := filepath.Abs(file)
		if err != nil {
			return err
		}
		// The brief holds the operator's words, which stay out of every
		// repository.
		if err := store.Admits(filepath.Dir(abs)); err != nil {
			return err
		}
	}
	text, changed, err := programBrief(ctx, c.clk, c.s, c.root, to)
	if err != nil {
		return err
	}
	if file == "" {
		_, err = io.WriteString(c.out, text+"\n# What changed since the last brief\n\n"+changed)
		return err
	}
	// Printed whatever becomes of the file: the store holds this brief, and the
	// next one's changes are told from it.
	err = os.WriteFile(file, []byte(text), 0o600) //nolint:gosec // G304,G703: the file the caller names for its own brief
	_, said := io.WriteString(c.out, changed)
	return errors.Join(err, said)
}

func (c *succession) isBrief(ctx context.Context, file string) error {
	got, err := os.ReadFile(file) //nolint:gosec // G304: the brief the caller is about to launch on
	if err != nil {
		return err
	}
	want, err := c.s.Brief(ctx, ledger.ProgramSubject(c.program))
	if err == nil && (want == "" || string(got) != want) {
		err = errSessionBrief
	}
	return err
}

// take prints who the name came from, what was not acknowledged, and the
// items the predecessor never read. A check that refuses nothing holds up no
// session the store cannot judge.
func (c *succession) take(ctx context.Context, by string, check bool) error {
	mode := c.set.Refusal
	thrown, err := c.s.KillSwitchThrown(ctx)
	if err != nil {
		return err
	}
	if thrown {
		mode = store.TakeOff
	}
	take := c.s.TakeOver
	if check {
		take = c.s.CheckTake
	}
	got, err := take(ctx, c.program, by, mode)
	if err != nil && check && mode != store.TakeEnforce {
		fmt.Fprintf(c.errw, "planwright: handover take: not judged: %v\n", err)
		return nil
	}
	if err != nil {
		return err
	}
	for _, name := range got.Left {
		fmt.Fprintf(c.out, "left\t%s\n", name)
	}
	if got.Moved {
		pred := got.Predecessor
		if pred == "" {
			pred = "-"
		}
		fmt.Fprintf(c.out, "took\t%s\t%s\n", by, pred)
	}
	for _, it := range got.Unread {
		fmt.Fprintf(c.out, "unread\t%s\t%s from %s: %s\n", it.ID, it.Kind, it.Source, oneLine(it.Body))
	}
	return nil
}
