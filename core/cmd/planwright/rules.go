package main

import (
	"bytes"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/ledger"
	"github.com/inkatze/planwright/core/internal/store"
)

// mcRules is the rule store's script, whose shell body is kept beside it.
const mcRules = "mc-rules"

// ruleID is a rule's id as the script takes one.
var ruleID = regexp.MustCompile(`^r-[1-9][0-9]{0,8}$`)

// ruleDesk answers the calls of scripts/mc-rules.sh. The body writes and reads
// the program's rule file. Once the request ledger is on, a write is held to
// its mark and its declaration, and the store keeps every entry with both.
type ruleDesk struct {
	clk       clock.Clock
	root, dir string
	in        io.Reader
	out, errw io.Writer
}

func (d ruleDesk) run(ctx context.Context, args []string) int {
	if d.root == "" {
		fmt.Fprintf(d.errw, "%s: %v\n", mcRules, errNoRoot)
		return exitFailed
	}
	w, writes := ledger.ReadRuleWrite(args)
	if !writes {
		return d.body(ctx, d.out, args...)
	}
	s := d.live(ctx, w.Program)
	if s == nil {
		return d.body(ctx, d.out, args...)
	}
	defer func() { _ = s.Close() }()
	return d.write(ctx, s, w, args)
}

// live is the store where the ledger is on for a program, nil otherwise. A
// store that cannot be read leaves the script to its body: what that writes
// comes in at the next call, undeclared.
func (d ruleDesk) live(ctx context.Context, program string) *store.Store {
	if d.dir == "" || store.Present(d.dir) != nil {
		return nil
	}
	_, s, m, err := openLedger(ctx, d.clk, d.root, d.dir)
	if err != nil {
		return nil
	}
	current, err := m.Current(ctx, ledger.Slice.Name, "")
	thrown, unread := s.KillSwitchThrown(ctx)
	if err != nil || unread != nil || thrown || !current || !m.Live(ctx, ledger.Slice.Name, program) {
		_ = s.Close()
		return nil
	}
	return s
}

func (d ruleDesk) write(ctx context.Context, s *store.Store, w ledger.RuleWrite, args []string) int {
	fail := func(err error, rc int) int {
		fmt.Fprintf(d.errw, "%s: %v\n", mcRules, err)
		return rc
	}
	if err := takeRules(ctx, d.clk, s, d.root, w.Program, ledger.RuleWrite{}, ""); err != nil {
		rc := exitFailed
		var refused *exec.ExitError
		if errors.As(err, &refused) && refused.Exited() {
			rc = refused.ExitCode()
		}
		return fail(err, rc)
	}
	inForce, err := s.RulesInForce(ctx, w.Program)
	if err != nil {
		return fail(err, exitFailed)
	}
	declares, err := w.Check(inForce)
	if err != nil {
		rc := exitUsage
		if w.Verb == "supersede" && ruleID.MatchString(w.Target) && errors.Is(err, ledger.ErrNotInForce) {
			rc = exitFailed
		}
		return fail(err, rc)
	}
	if w.Review == "today" {
		w.Review = d.clk.Now().UTC().Format(time.DateOnly)
	}
	var was *store.Rule
	for i, r := range inForce {
		if r.ID == w.Target || r.ID == declares {
			was = &inForce[i]
		}
	}
	var said bytes.Buffer
	if rc := d.body(ctx, &said, args...); rc != exitOK {
		_, _ = said.WriteTo(d.out)
		return rc
	}
	w.Replaces = declares
	if _, err := io.WriteString(d.out, ledger.Reversal(said.String(), was)); err != nil {
		return fail(err, exitFailed)
	}
	id := ledger.WrittenRule(said.String())
	if err := takeRules(ctx, d.clk, s, d.root, w.Program, w, id); err != nil {
		// The entry is written, and a second try would write it twice.
		return fail(fmt.Errorf("warning: %s is written, but the store has not taken it: %w", id, err), exitOK)
	}
	return exitOK
}

// body runs the script's shell body.
func (d ruleDesk) body(ctx context.Context, out io.Writer, args ...string) int {
	c := exec.CommandContext(ctx, filepath.Join(d.root, "scripts", mcRules+"-shell.sh"), args...) //nolint:gosec // G204: a script of the install this executable serves
	c.Stdin, c.Stdout, c.Stderr = d.in, out, d.errw
	err := c.Run()
	if c.ProcessState != nil && c.ProcessState.Exited() {
		return c.ProcessState.ExitCode()
	}
	if err != nil {
		fmt.Fprintf(d.errw, "%s: %v\n", mcRules, err)
		return exitFailed
	}
	return exitOK
}

// listRules reads the rule file a program has for a call made in dir, "" for
// the caller's own directory.
func listRules(ctx context.Context, clk clock.Clock, dir, root, program string) ([]store.Rule, error) {
	listed, err := pathScriptIn(ctx, clk, dir, root, mcRules+"-shell.sh", "list", program)
	if err != nil {
		return nil, err
	}
	return ledger.ReadRules(listed)
}

// takeRules takes a program's rule file into the store, the entry id with the
// mark and the declaration it was written with. What is listed is kept for the
// whole host, so the listing runs from outside every checkout. The script
// writes in the caller's directory, so an entry id that is not the one written
// there takes no mark.
func takeRules(ctx context.Context, clk clock.Clock, s *store.Store, root, program string, w ledger.RuleWrite, id string) error {
	entries, err := listRules(ctx, clk, "/", root, program)
	if err != nil {
		return err
	}
	if id != "" {
		written, err := listRules(ctx, clk, "", root, program)
		if err != nil {
			return err
		}
		at := slices.IndexFunc(entries, func(r store.Rule) bool { return r.ID == id })
		if at < 0 || !slices.Contains(written, entries[at]) {
			return fmt.Errorf("the store reads the rules of %s from another file, which does not hold it", program)
		}
		if !w.Withdraw {
			entries[at].Standing, entries[at].Review, entries[at].Declares = w.Standing, w.Review, w.Replaces
		}
	}
	return s.PutRules(ctx, program, entries)
}

// doctorRules prints, for each program whose rules the store holds, each rule
// past its review date, each undeclared and for what, and how many rules in
// force declare that they replace nothing.
func doctorRules(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	flags := flag.NewFlagSet("doctor rules", flag.ContinueOnError)
	flags.SetOutput(errw)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	if flags.Parse(args) != nil || flags.NArg() > 0 {
		fmt.Fprintln(errw, "usage: planwright doctor rules [--store <dir>] [--root <dir>]")
		return exitUsage
	}
	err := func() (err error) {
		if *root == "" {
			return errNoRoot
		}
		if *dir == "" {
			if *dir, err = storeDir(); err != nil {
				return err
			}
		}
		if err := store.Present(*dir); err != nil {
			return err
		}
		s, _, err := openSessions(ctx, clk, *dir)
		if err != nil {
			return err
		}
		defer func() { _ = s.Close() }()
		programs, err := s.RulePrograms(ctx)
		if err != nil {
			return err
		}
		for _, p := range programs {
			rules, err := s.RulesInForce(ctx, p)
			if err != nil {
				return err
			}
			printRules(out, p, rules, clk.Now())
		}
		return nil
	}()
	if err != nil {
		fmt.Fprintln(errw, "planwright: doctor rules:", err)
		return exitFailed
	}
	return exitOK
}

func printRules(out io.Writer, program string, rules []store.Rule, now time.Time) {
	nothing := 0
	for _, r := range rules {
		if r.Past(now) {
			fmt.Fprintf(out, "rule\t%s\t%s\tpast its review date\t%s\n", program, r.ID, r.Review)
		}
		var lacks []string
		if !r.Marked() {
			lacks = append(lacks, "its mark")
		}
		if r.Declares == "" {
			lacks = append(lacks, "what it replaces")
		}
		if len(lacks) > 0 {
			fmt.Fprintf(out, "rule\t%s\t%s\tundeclared\t%s\n", program, r.ID, strings.Join(lacks, ", "))
		}
		if r.Declares == store.ReplacesNothing {
			nothing++
		}
	}
	fmt.Fprintf(out, "rules\t%s\t%d in force\t%d declare nothing\n", program, len(rules), nothing)
}
