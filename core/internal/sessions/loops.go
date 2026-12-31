package sessions

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"slices"

	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// Loops keeps the long-lived processes planwright starts that are no
// session's: a program's runner, and its duties' loops.
type Loops struct {
	Store *store.Store
	Host  proc.Host
	Ender *Ender
}

// Kept lists a store's running long-lived processes that are no session's,
// for an Ender.
func Kept(st *store.Store) func(context.Context) ([]store.Process, error) {
	return func(ctx context.Context) ([]store.Process, error) {
		return long(ctx, st, "")
	}
}

// Recorded lists a store's running processes of sessions, for an Ender.
func Recorded(st *store.Store) func(context.Context) ([]store.Process, error) {
	return func(ctx context.Context) ([]store.Process, error) {
		ps, err := st.Processes(ctx, store.ProcessQuery{Running: true})
		return slices.DeleteFunc(ps, func(p store.Process) bool {
			return p.Kind != store.ProcessSession && p.Kind != store.ProcessTold
		}), err
	}
}

func long(ctx context.Context, st *store.Store, program string) ([]store.Process, error) {
	ps, err := st.Processes(ctx, store.ProcessQuery{Program: program, Running: true})
	var out []store.Process
	for _, p := range ps {
		if p.Kind != store.ProcessSession && p.Kind != store.ProcessTold {
			out = append(out, p)
		}
	}
	return out, err
}

// Record records a process just started, as the process table has it. A start
// time given must be the one the pid has.
func (l *Loops) Record(ctx context.Context, p store.Process) error {
	if p.Kind != store.ProcessRunner && p.Kind != store.ProcessLoop {
		return fmt.Errorf("sessions: %q is no kind of long-lived process", p.Kind)
	}
	if p.Program == "" || p.Name == "" {
		return errors.New("sessions: a long-lived process is recorded with its program and name")
	}
	in, err := l.Host.Read(p.PID)
	if err != nil {
		return err
	}
	if in.Zombie || (p.Start != "" && p.Start != in.Start) {
		return fmt.Errorf("sessions: pid %d: %w", p.PID, proc.ErrGone)
	}
	p.ID, p.PGID, p.Root = in.ID, in.PGID, landed(p.Root)
	if _, err = l.Store.RecordProcess(ctx, p); err != nil {
		return err
	}
	_, err = l.running(ctx, p.Program)
	return err
}

// running are a program's recorded processes, or every program's for "", less
// the ones that have exited, which are recorded as ended.
func (l *Loops) running(ctx context.Context, program string) ([]store.Process, error) {
	ps, err := long(ctx, l.Store, program)
	if err != nil {
		return nil, err
	}
	var out []store.Process
	for _, p := range ps {
		if proc.Check(l.Host, p.ID) == proc.Exited {
			err = errors.Join(err, l.Store.EndProcess(ctx, p.Number, store.ProcessEnded))
			continue
		}
		out = append(out, p)
	}
	return out, err
}

// Move ends every recorded process of a program that runs from a root other
// than the one given, with all it started, before anything replaces it. It
// gives them as it left them: each one it could not end is stuck, and raised
// as a failure.
func (l *Loops) Move(ctx context.Context, program, root string) ([]store.Process, error) {
	if program == "" {
		return nil, errors.New("sessions: a move names its program")
	}
	ps, err := long(ctx, l.Store, program)
	if err != nil {
		return nil, err
	}
	var moved []store.Process
	for _, p := range ps {
		if landed(p.Root) == landed(root) {
			continue
		}
		left, one := l.Ender.End(ctx, "", []store.Process{p})
		p.State = store.ProcessEnded
		if one != nil || len(left) > 0 {
			p.State = store.ProcessStuck
			why := "could not be ended"
			if one != nil {
				why += ": " + one.Error()
			} else {
				why += ": " + list(left)
			}
			err = errors.Join(err, l.fail(ctx, "stuck", p, why))
		}
		moved = append(moved, p)
		err = errors.Join(err, l.Store.EndProcess(ctx, p.Number, p.State))
	}
	return moved, err
}

// Strays raises every recorded process that still runs from a root other than
// the installed one, and records the ones that have ended.
func (l *Loops) Strays(ctx context.Context, installed string) error {
	ps, err := l.running(ctx, "")
	for _, p := range ps {
		if proc.Check(l.Host, p.ID) == proc.Alive && landed(p.Root) != landed(installed) {
			err = errors.Join(err, l.fail(ctx, "stray", p, "runs from "+p.Root+", which is not the installed planwright, "+installed))
		}
	}
	return err
}

func (l *Loops) fail(ctx context.Context, what string, p store.Process, why string) error {
	return l.Store.RaiseFailure(ctx, fmt.Sprintf("process:%s:%d", what, p.Number), p.Program,
		fmt.Sprintf("The %s %s of %s (pid %d) %s.", p.Kind, p.Name, p.Program, p.PID, why))
}

// landed is a path through its links, or cleaned where it is there no more: an
// update may have removed the old install.
func landed(path string) string {
	if at, err := filepath.EvalSymlinks(path); err == nil {
		return at
	}
	return filepath.Clean(path)
}
