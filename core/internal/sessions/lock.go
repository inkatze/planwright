package sessions

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// lock answers a call that takes or gives back a lock. The body's link is
// what every version of the scripts on the host respects, so it is taken
// first, and a lease whose token the link no longer carries is void.
func (d *desk) lock(ctx context.Context, verb string, args []string) int {
	path, err := d.lockPath(ctx, args)
	if rc, ended := errors.AsType[signalled](err); ended {
		return int(rc)
	}
	if err != nil {
		return d.replace(d.script, args)
	}
	before := holderOf(path)
	if d.live {
		if err := d.void(ctx, path, before); err != nil {
			return d.refuse(err)
		}
	}
	rc := d.child(ctx, d.script, args, d.Out, d.Err)
	after := holderOf(path)
	taking := verb == "lock" || verb == "acquire"
	if !d.live {
		want, known := d.wanted(before, verb, args[1:])
		if differs := lockDiffers(want, rc, taking, before, after); known && rc < 128 && (rc != exitRefused || want == exitRefused) {
			// A lock just taken is not held longer for a tally that agrees.
			if differs != "" || !taking {
				d.observe(ctx, differs)
			}
		}
		return rc
	}
	if !taking || rc != exitDone || after == "" {
		if err := d.void(ctx, path, after); err != nil {
			fmt.Fprintf(d.Err, "%s: %v\n", d.script, err)
		}
		return rc
	}
	lease := store.Lease{Name: path, Token: after, Holder: after}
	if in, state := d.ownerOf(after); state == proc.Alive {
		lease.ID = in.ID
	}
	if err := d.st.TakeLease(ctx, d.Host, lease); err != nil {
		give := []string{"unlock", after}
		if d.script == OrchestrateLock {
			give = append([]string{"release"}, args[1:]...)
		}
		d.child(ctx, d.script, give, io.Discard, d.Err)
		if errors.Is(err, store.ErrHeld) {
			return exitHeld
		}
		return d.refuse(err)
	}
	return rc
}

// lockPath is the link a call is about.
func (d *desk) lockPath(ctx context.Context, args []string) (string, error) {
	if d.script == FleetState {
		home, err := d.home(ctx)
		return filepath.Join(home, ".fleet.lock"), err
	}
	if len(args) < 2 {
		return "", errors.New("no spec directory")
	}
	dir := args[1]
	if !filepath.IsAbs(dir) {
		dir = filepath.Join(d.Dir, dir)
	}
	dir, err := filepath.Abs(dir)
	if err == nil {
		dir, err = filepath.EvalSymlinks(dir)
	}
	return filepath.Join(dir, ".orchestrate.lock"), err
}

// holderOf is the token a lock's link carries, "" for a free one.
func holderOf(path string) string {
	token, err := os.Readlink(path)
	if errors.Is(err, fs.ErrNotExist) {
		return ""
	}
	if err != nil {
		return "unreadable"
	}
	return token
}

// void drops the lease of a lock whose link does not carry its token.
func (d *desk) void(ctx context.Context, path, token string) error {
	l, err := d.st.Lease(ctx, path)
	if err != nil || l == nil || l.Token == token {
		return err
	}
	if err := d.st.ReleaseLease(ctx, path, l.Token); !errors.Is(err, store.ErrHeld) {
		return err
	}
	return nil
}

// ownerOf reads the process a lock's token names: exited when there is none
// or it started after the token was made, unclear for a hold that names none.
func (d *desk) ownerOf(token string) (proc.Info, proc.State) {
	f := strings.Split(token, "-")
	pid, err := strconv.Atoi(f[0])
	if err != nil || pid <= 1 || len(f) < 2 {
		return proc.Info{}, proc.Unclear
	}
	made, err := strconv.ParseInt(f[1], 10, 64)
	if err != nil {
		return proc.Info{}, proc.Unclear
	}
	in, err := d.Host.Read(pid)
	switch {
	case errors.Is(err, proc.ErrGone):
		return in, proc.Exited
	case err != nil || in.Zombie:
		return in, proc.Unclear
	case !in.Started.After(time.Unix(made, 0)):
		return in, proc.Alive
	case in.Started.After(time.Unix(made, 0).Add(2 * startSlack)):
		return in, proc.Exited
	}
	return in, proc.Unclear
}

// wanted is the exit code the lease rules give a lock call, and whether they
// give one: whose hold a release speaks for is the body's to say.
func (d *desk) wanted(before, verb string, args []string) (exit int, known bool) {
	switch verb {
	case "lock", "acquire":
		if before == "" {
			return exitDone, true
		}
		if strings.HasPrefix(before, "detached-") {
			return exitHeld, true
		}
		_, state := d.ownerOf(before)
		if state == proc.Alive {
			return exitHeld, true
		}
		return exitDone, state == proc.Exited
	case "unlock":
		if len(args) == 0 || args[0] == before || before == "" {
			return exitDone, len(args) == 0 || args[0] != ""
		}
		return exitHeld, args[0] != ""
	case "break":
		return exitDone, true
	}
	return exitDone, before == ""
}

// lockDiffers compares the lease rules' answer with the body's. A lock that
// was held and is taken was given back in between, and one that was free and
// is held was taken in between: neither differs.
func lockDiffers(want, rc int, taking bool, before, after string) string {
	switch {
	case taking && rc != want && after != before:
		return ""
	case rc != want:
		return FieldExit
	case taking && rc == exitDone && after == "",
		!taking && rc == exitDone && after != "" && after == before:
		return FieldState
	}
	return ""
}
