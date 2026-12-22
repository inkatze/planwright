package knobs

import (
	"bufio"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
)

// snapshotLifetimes is how many lifetimes a snapshot stays on disk after it
// was taken before a later write removes it.
const snapshotLifetimes = 24

const snapshotMagic = "planwright-settings\t1"

// programShape is a program's name as scripts/mc-lib.sh holds it, its length
// checked apart.
var programShape = regexp.MustCompile(`^[a-z][a-z0-9]*(-[a-z0-9]+)*$`)

var snapshotName = regexp.MustCompile(`^[0-9a-f]{32}\.tsv$`)

// SnapshotOptions names a set of settings to read through a snapshot file.
type SnapshotOptions struct {
	// Root is the planwright root whose resolver reads the settings.
	Root string
	// Dir holds the snapshot files. It must be absolute.
	Dir string
	// Scope names what else the layers depend on (the repository the caller
	// works in), so two scopes never share a snapshot.
	Scope string
	// TTL is how long a snapshot is read before the resolver runs again.
	TTL time.Duration
	// Keys maps each setting to its type: "duration", "posint", or "name" for
	// a setting naming one program.
	Keys map[string]string
	// Base reads the core and adopter layers alone, for settings that rule
	// the whole host: no checkout may then choose them, and Scope is not read.
	Base bool
}

// Snapshot reads the settings in o.Keys. The resolver is too slow to run at
// every hook call, so a round of it is kept in a file of the user's own and
// read from there until it is older than o.TTL. A file that is damaged,
// incomplete, not the user's alone or from the clock's future is never read:
// the settings are resolved again. A setting that cannot be resolved is an
// error and leaves no snapshot.
func Snapshot(ctx context.Context, clk clock.Clock, o SnapshotOptions) (map[string]string, error) {
	switch {
	case o.TTL <= 0:
		return nil, errors.New("a settings snapshot needs a lifetime")
	case len(o.Keys) == 0:
		return nil, errors.New("a settings snapshot needs settings to hold")
	case !filepath.IsAbs(o.Dir):
		return nil, fmt.Errorf("the settings snapshot directory %q is not absolute", o.Dir)
	}
	for key, kind := range o.Keys {
		if !keyShape.MatchString(key) {
			return nil, fmt.Errorf("setting name %q is malformed", key)
		}
		if kind != "duration" && kind != "posint" && kind != "name" {
			return nil, fmt.Errorf("setting %s: a snapshot holds no %q", key, kind)
		}
	}
	scope := o.Scope
	if o.Base {
		scope = "\x00base"
	}
	head := snapshotMagic + "\t" + strconv.Quote(o.Root) + "\t" + strconv.Quote(scope)
	sum := sha256.Sum256([]byte(head))
	file := filepath.Join(o.Dir, hex.EncodeToString(sum[:16])+".tsv")
	now := clk.Now()
	if got, ok := readSnapshot(file, head, now, o); ok {
		return got, nil
	}
	got, err := resolveAll(ctx, o)
	if err != nil {
		return nil, err
	}
	// The values are good whether or not they can be kept: a snapshot that
	// cannot be written costs the next call a round of the resolver, no more.
	if writeSnapshot(file, head, now, got) == nil {
		pruneSnapshots(o.Dir, filepath.Base(file), now, snapshotLifetimes*o.TTL)
	}
	return got, nil
}

func resolveAll(ctx context.Context, o SnapshotOptions) (map[string]string, error) {
	type result struct {
		key, value string
		err        error
	}
	results := make(chan result, len(o.Keys))
	var wg sync.WaitGroup
	for key, kind := range o.Keys {
		wg.Go(func() {
			// The resolver has no type for one name; its list type checks the
			// value's characters and checkValue the rest.
			as := kind
			if kind == "name" {
				as = "globlist"
			}
			v, err := resolveAt(ctx, o.Root, layers{none: o.Base}, key, as)
			if err == nil {
				err = checkValue(key, kind, v)
			}
			results <- result{key, v, err}
		})
	}
	wg.Wait()
	close(results)
	out := map[string]string{}
	var errs []error
	for r := range results {
		if r.err != nil {
			errs = append(errs, r.err)
		}
		out[r.key] = r.value
	}
	if len(errs) > 0 {
		sort.Slice(errs, func(i, j int) bool { return errs[i].Error() < errs[j].Error() })
		return nil, errors.Join(errs...)
	}
	return out, nil
}

func checkValue(key, kind, v string) error {
	switch kind {
	case "duration":
		if _, err := ParseDuration(v); err != nil {
			return fmt.Errorf("setting %s: %w", key, err)
		}
	case "posint":
		_, err := posInt(key, v)
		return err
	case "name":
		if len(v) > 64 || !programShape.MatchString(v) {
			return fmt.Errorf("setting %s does not name one program", key)
		}
	}
	return nil
}

// snapshotTaken reads a snapshot's first line, which must end in head's own
// text after the time it was taken.
func snapshotTaken(line, head string) (time.Time, bool) {
	rest, ok := strings.CutPrefix(line, snapshotMagic+"\t")
	if !ok {
		return time.Time{}, false
	}
	at, rest, ok := strings.Cut(rest, "\t")
	if !ok || (head != "" && snapshotMagic+"\t"+rest != head) {
		return time.Time{}, false
	}
	sec, err := strconv.ParseInt(at, 10, 64)
	if err != nil {
		return time.Time{}, false
	}
	return time.Unix(sec, 0), true
}

func readSnapshot(file, head string, now time.Time, o SnapshotOptions) (map[string]string, bool) {
	// O_NOFOLLOW and the checks on the open file keep a link, or a file
	// another user can write, from choosing the settings.
	//nolint:gosec // G304: the snapshot's own name under the directory the caller keeps it in, opened without following a link.
	f, err := os.OpenFile(file, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, false
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() || fi.Mode().Perm() != 0o600 || fi.Size() > 1<<16 {
		return nil, false
	}
	if st, ok := fi.Sys().(*syscall.Stat_t); !ok || int(st.Uid) != os.Getuid() {
		return nil, false
	}
	b, err := io.ReadAll(io.LimitReader(f, 1<<16))
	if err != nil || !strings.HasSuffix(string(b), "\n") {
		return nil, false
	}
	lines := strings.Split(strings.TrimSuffix(string(b), "\n"), "\n")
	taken, ok := snapshotTaken(lines[0], head)
	if !ok || taken.After(now) || now.Sub(taken) >= o.TTL {
		return nil, false
	}
	out := map[string]string{}
	for _, line := range lines[1:] {
		key, value, ok := strings.Cut(line, "\t")
		kind, wanted := o.Keys[key]
		if !ok || !wanted || checkValue(key, kind, value) != nil {
			return nil, false
		}
		out[key] = value
	}
	if len(out) != len(o.Keys) {
		return nil, false
	}
	return out, true
}

func writeSnapshot(file, head string, now time.Time, values map[string]string) error {
	dir := filepath.Dir(file)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	keys := make([]string, 0, len(values))
	for k := range values {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	_, rest, _ := strings.Cut(head, snapshotMagic+"\t")
	var b strings.Builder
	fmt.Fprintf(&b, "%s\t%d\t%s\n", snapshotMagic, now.Unix(), rest)
	for _, k := range keys {
		fmt.Fprintf(&b, "%s\t%s\n", k, values[k])
	}
	// Written whole under another name and renamed, so a reader never sees a
	// part of one; CreateTemp makes the file the user's alone.
	tmp, err := os.CreateTemp(dir, ".snapshot-*")
	if err != nil {
		return err
	}
	_, err = tmp.WriteString(b.String())
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		err = os.Rename(tmp.Name(), file)
	}
	if err != nil {
		os.Remove(tmp.Name())
	}
	return err
}

// pruneSnapshots removes every other snapshot in dir taken more than keep
// ago or more than keep ahead, or that says no time at all, and every write
// a killed process left behind that is older than keep. A scope nobody works
// in any more would otherwise leave its file for good.
func pruneSnapshots(dir, own string, now time.Time, keep time.Duration) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, e := range entries {
		if e.Name() == own || !e.Type().IsRegular() {
			continue
		}
		path := filepath.Join(dir, e.Name())
		switch {
		case snapshotName.MatchString(e.Name()):
			// A peer's snapshot written during this call's resolver round is
			// newer than now, so only one dated further ahead than keep is the
			// clock's future.
			if taken, ok := firstLineTaken(path); !ok || now.Sub(taken) > keep || taken.Sub(now) > keep {
				os.Remove(path)
			}
		case strings.HasPrefix(e.Name(), ".snapshot-"):
			if fi, err := e.Info(); err == nil && now.Sub(fi.ModTime()) > keep {
				os.Remove(path)
			}
		}
	}
}

func firstLineTaken(path string) (time.Time, bool) {
	//nolint:gosec // G304: a directory entry whose name has a snapshot's shape, opened without following a link.
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return time.Time{}, false
	}
	defer f.Close()
	line, err := bufio.NewReader(io.LimitReader(f, 1<<16)).ReadString('\n')
	if err != nil {
		return time.Time{}, false
	}
	return snapshotTaken(strings.TrimSuffix(line, "\n"), "")
}
