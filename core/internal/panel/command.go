package panel

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/mustallow"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// storeWait is short: the panel asks again within seconds.
const storeWait = 2 * time.Second

// Why no line could be written, as the command's exit code.
const (
	exitFailed  = 1
	exitUsage   = 2
	exitNoStore = 3
	exitVersion = 4
	exitBusy    = 5
	exitExposed = 6
)

// Command is `planwright panel`.
type Command struct {
	Clock    clock.Clock
	Zone     *time.Location
	Host     proc.Reader
	Unjoined Unjoined
	// StoreDir is where the running executable keeps its store.
	StoreDir func() (string, error)
	Out, Err io.Writer
}

// Run prints the form's version, then one tab-separated row a line: its kind,
// its text and, for a ready pull request, which one; an unknown row has the
// kind it is about before its text. When the lines cannot be written it prints
// no row and exits by the reason.
func (c *Command) Run(ctx context.Context, args []string) int {
	flags := flag.NewFlagSet("panel", flag.ContinueOnError)
	flags.SetOutput(c.Err)
	program := flags.String("program", "", "the program whose lines to print")
	dir := flags.String("store", "", "the store's directory; default the installed executable's own")
	if flags.Parse(args) != nil || flags.NArg() > 0 || !mustallow.Program(*program) {
		fmt.Fprintln(c.Err, "usage: planwright panel --program <name> [--store <dir>]")
		return exitUsage
	}
	fail := func(rc int, err error) int {
		fmt.Fprintln(c.Err, "planwright: panel:", err)
		return rc
	}
	if *dir == "" {
		var err error
		if *dir, err = c.StoreDir(); err != nil {
			return fail(exitNoStore, err)
		}
	}
	lines, err := (&Lines{Dir: *dir, Wait: storeWait, Clock: c.Clock, Zone: c.Zone, Host: c.Host, Unjoined: c.Unjoined}).Read(ctx, *program)
	if err != nil {
		return fail(reason(err), err)
	}
	var b strings.Builder
	b.WriteString("format\t1\n")
	for _, l := range lines {
		b.WriteString(string(l.Kind) + "\t")
		if l.Of != "" {
			b.WriteString(string(l.Of) + "\t")
		}
		b.WriteString(l.Text)
		if l.Ref != "" {
			b.WriteString("\t" + l.Ref)
		}
		b.WriteString("\n")
	}
	if _, err := io.WriteString(c.Out, b.String()); err != nil {
		return fail(exitFailed, err)
	}
	return 0
}

func reason(err error) int {
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return exitNoStore
	case errors.Is(err, store.ErrOlderStore), errors.Is(err, store.ErrNewerStore), errors.Is(err, store.ErrMigrationDiffers):
		return exitVersion
	case errors.Is(err, store.ErrBusy):
		return exitBusy
	case errors.Is(err, store.ErrPermissions):
		return exitExposed
	}
	return exitFailed
}
