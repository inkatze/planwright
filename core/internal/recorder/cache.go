package recorder

import (
	"bytes"
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/store"
)

// The record cache is <worktree>/.claude/steps/<run>/, one file a record.
// These are the names the retained bodies give its entries.
var (
	runID      = regexp.MustCompile(`^[0-9]{6}$`)
	recordName = regexp.MustCompile(`^([0-9]{3})-(step-.+|done-.+|fix-.+|suite)\.rec$`)
	oid        = regexp.MustCompile(`^([0-9a-f]{40}|[0-9a-f]{64})$`)
)

// stamp is how a record writes a time.
const stamp = "2006-01-02T15:04:05Z"

// foreign prefixes a record file, or a run directory, the core set aside
// because the store holds no record of it: no reader of the cache takes it
// for a record.
const foreign = ".foreign-"

func (c *call) cache() string { return filepath.Join(c.worktree, ".claude", "steps") }

// record is one record file read.
type record struct {
	store.StepRecord
	Type     string
	Kind     string
	RefireOf string
}

// parseRecord reads a record file's lines, each a key, a tab and a value.
func parseRecord(name string, body []byte) (record, error) {
	m := recordName.FindStringSubmatch(name)
	if m == nil {
		return record{}, fmt.Errorf("%w: %s is no record file name", steps.ErrUnreadable, name)
	}
	rec := record{Name: name, Body: body}
	rec.Seq, _ = strconv.Atoi(m[1])
	if len(body) == 0 || body[len(body)-1] != '\n' {
		return rec, fmt.Errorf("%w: record %s ends inside a line", steps.ErrUnreadable, name)
	}
	for line := range strings.Lines(string(body)) {
		key, val, ok := strings.Cut(strings.TrimSuffix(line, "\n"), "\t")
		if !ok {
			return rec, fmt.Errorf("%w: record %s holds a line with no tab", steps.ErrUnreadable, name)
		}
		switch key {
		case "type":
			rec.Type = val
		case "kind":
			rec.Kind = val
		case "point":
			rec.Point = val
		case "step":
			rec.Step = val
		case "outcome":
			rec.Outcome = val
		case "refire-of":
			rec.RefireOf = val
		}
	}
	if rec.Type == "" {
		return rec, fmt.Errorf("%w: record %s names no type", steps.ErrUnreadable, name)
	}
	return rec, nil
}

// named checks a record against its file name, which says its kind and
// point: a step record, a point's completion, or a full-suite record. Any
// other record, a supersede among them, is none the machine takes.
func (rec record) named() error {
	kind := recordName.FindStringSubmatch(rec.Name)[2]
	want, point := "full-suite", ""
	if p, ok := strings.CutPrefix(kind, "step-"); ok {
		want, point = "step", p
	} else if p, ok := strings.CutPrefix(kind, "done-"); ok {
		want, point = "completion", p
	} else if kind != "suite" {
		want = ""
	}
	if want == "" || rec.Type != want || rec.Point != point {
		return fmt.Errorf("%w: %s holds a %s record of point %q, which its name does not", steps.ErrUnreadable, rec.Name, rec.Type, rec.Point)
	}
	return nil
}

// restamp returns body with the value of each named key replaced.
func restamp(body []byte, set map[string]string) []byte {
	var out bytes.Buffer
	for line := range bytes.Lines(body) {
		key, _, _ := bytes.Cut(line, []byte("\t"))
		if v, ok := set[string(key)]; ok {
			fmt.Fprintf(&out, "%s\t%s\n", key, v)
			continue
		}
		out.Write(line)
	}
	return out.Bytes()
}

// makeCache creates the record cache inside the worktree, refusing a link on
// the way that leads out of it.
func (c *call) makeCache() error {
	wt, err := os.OpenRoot(c.worktree)
	if err != nil {
		return err
	}
	return errors.Join(wt.MkdirAll(filepath.Join(".claude", "steps"), 0o700), wt.Close())
}

// cacheRoot opens the call's record cache once, refusing one reached through
// a link. Every later read, write and rename in the cache goes through it,
// so a body that swaps a directory for a link after this cannot move them
// outside the cache.
func (c *call) cacheRoot() (*os.Root, error) {
	if c.dir != nil {
		return c.dir, nil
	}
	path := c.cache()
	var before os.FileInfo
	for _, p := range []string{filepath.Dir(path), path} {
		info, err := os.Lstat(p)
		if err != nil {
			return nil, err
		}
		if !info.IsDir() {
			return nil, fmt.Errorf("%w: %s is a link or no directory; the record cache is never reached through one", steps.ErrUnreadable, p)
		}
		before = info
	}
	r, err := os.OpenRoot(path)
	if err != nil {
		return nil, err
	}
	if after, err := r.Stat("."); err != nil || !os.SameFile(before, after) {
		return nil, errors.Join(fmt.Errorf("%w: %s changed while it was opened", steps.ErrUnreadable, path), err, r.Close())
	}
	c.dir = r
	return r, nil
}

// sameCache refuses a cache path that no longer leads, through real
// directories, to the cache the call opened: a body that moved the cache
// aside and made another in its place must not have that one go unread.
func (c *call) sameCache() error {
	path := c.cache()
	var now os.FileInfo
	for _, p := range []string{filepath.Dir(path), path} {
		info, err := os.Lstat(p)
		if err != nil {
			return fmt.Errorf("%w: %w", steps.ErrUnreadable, err)
		}
		if !info.IsDir() {
			return fmt.Errorf("%w: %s became a link or no directory while the call ran", steps.ErrUnreadable, p)
		}
		now = info
	}
	opened, err := c.dir.Stat(".")
	if err != nil {
		return err
	}
	if !os.SameFile(opened, now) {
		return fmt.Errorf("%w: %s was replaced while the call ran; nothing in it was taken", steps.ErrUnreadable, path)
	}
	return nil
}

// holdTree remembers which directory the worktree is before a body runs.
func (c *call) holdTree() error {
	info, err := os.Lstat(c.worktree)
	if err == nil && !info.IsDir() {
		err = fmt.Errorf("%w: the worktree %s is no directory", steps.ErrUnreadable, c.worktree)
	}
	c.tree = info
	return err
}

// sameTree refuses a worktree path that no longer names the directory
// holdTree found: what stands there now belongs to no one this call may
// touch.
func (c *call) sameTree() error {
	info, err := os.Lstat(c.worktree)
	if err != nil {
		return fmt.Errorf("%w: %w", steps.ErrUnreadable, err)
	}
	if c.tree == nil || !os.SameFile(c.tree, info) {
		return fmt.Errorf("%w: the worktree %s was replaced while the call ran; nothing there was touched", steps.ErrUnreadable, c.worktree)
	}
	return nil
}

// recordFiles reads the record files of a run directory of the cache in
// sequence order. A missing directory holds none.
func recordFiles(r *os.Root, run string) (map[string][]byte, []string, error) {
	if err := unlinked(r, run); err != nil {
		return nil, nil, err
	}
	entries, err := fs.ReadDir(r.FS(), run)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil, nil
	}
	if err != nil {
		return nil, nil, err
	}
	files := map[string][]byte{}
	var names []string
	for _, e := range entries {
		if !recordName.MatchString(e.Name()) {
			continue
		}
		if !e.Type().IsRegular() {
			return nil, nil, fmt.Errorf("%w: %s/%s is no regular file", steps.ErrUnreadable, run, e.Name())
		}
		body, err := r.ReadFile(filepath.Join(run, e.Name()))
		if err != nil {
			return nil, nil, err
		}
		files[e.Name()] = body
		names = append(names, e.Name())
	}
	slices.Sort(names)
	return files, names, nil
}

// runDirs lists the run directories of the cache.
func (c *call) runDirs() ([]string, error) {
	entries, err := fs.ReadDir(c.dir.FS(), ".")
	if err != nil {
		return nil, err
	}
	var runs []string
	for _, e := range entries {
		if runID.MatchString(e.Name()) && e.IsDir() {
			runs = append(runs, e.Name())
		}
	}
	return runs, nil
}

// put writes a record file, named within the cache, through the call's
// writer.
func (c *call) put(name string, body []byte) error {
	if c.putFile != nil {
		return c.putFile(name, body)
	}
	return put(c.dir, name, body)
}

// unlinked refuses a cache entry that is a link.
func unlinked(r *os.Root, name string) error {
	if info, err := r.Lstat(name); err == nil && info.Mode()&os.ModeSymlink != 0 {
		return fmt.Errorf("%w: %s is a link; the record cache is never reached through one", steps.ErrUnreadable, name)
	}
	return nil
}

// createTemp creates a fresh file in a directory of the cache.
func createTemp(r *os.Root, dir, prefix string) (*os.File, string, error) {
	name := filepath.Join(dir, prefix+rand.Text())
	f, err := r.OpenFile(name, os.O_RDWR|os.O_CREATE|os.O_EXCL, 0o600)
	return f, name, err
}

// put writes a file of the cache whole or not at all, never into a
// directory that is a link.
func put(r *os.Root, name string, body []byte) error {
	if err := unlinked(r, filepath.Dir(name)); err != nil {
		return err
	}
	f, tmp, err := createTemp(r, filepath.Dir(name), ".core-")
	if err != nil {
		return err
	}
	_, err = f.Write(body)
	if err = errors.Join(err, f.Close()); err == nil {
		err = r.Rename(tmp, name)
	}
	if err != nil {
		return errors.Join(err, r.Remove(tmp))
	}
	return nil
}

// fsNow reads the filesystem's clock where the cache lies.
func (c *call) fsNow() (time.Time, error) {
	f, tmp, err := createTemp(c.dir, ".", ".core-mark-")
	if err != nil {
		return time.Time{}, err
	}
	info, statErr := f.Stat()
	if err := errors.Join(statErr, f.Close(), c.dir.Remove(tmp)); err != nil {
		return time.Time{}, err
	}
	return info.ModTime(), nil
}

// mark starts the span in which the entries a writer changes read as
// another call's.
func (c *call) mark() error {
	at, err := c.fsNow()
	if err == nil {
		c.since = at
	}
	return err
}

// markPast marks once the filesystem's clock has moved past its first
// reading, so no write made before the mark shares the mark's tick.
func (c *call) markPast() error {
	first, err := c.fsNow()
	if err != nil {
		return err
	}
	for range tickTries {
		at, err := c.fsNow()
		if err != nil {
			return err
		}
		if at.After(first) {
			c.since = at
			return nil
		}
		runtime.Gosched()
	}
	return errors.New("the filesystem's clock did not move where the record cache lies")
}

// tickTries bounds the wait for the filesystem's clock to move: a second's
// tick, on the coarsest filesystem a cache lies on, is well inside it.
const tickTries = 1 << 20

// newer reports whether a cache entry is spared: one changed after the mark
// and no later than the reconcile reading it (an entry dated past that no
// call wrote), or one another call already set aside.
func (c *call) newer(name string) (bool, error) {
	info, err := c.dir.Lstat(name)
	if errors.Is(err, fs.ErrNotExist) {
		// Another call set it aside since the listing: nothing is left here.
		return true, nil
	}
	if err != nil {
		return false, err
	}
	if c.since.IsZero() || info.ModTime().Before(c.since) {
		return false, nil
	}
	if !info.ModTime().After(c.until) {
		return true, nil
	}
	// Written while the reconcile ran, or dated ahead: only a fresh reading
	// tells them apart, and with none another call's record is not set aside.
	now, err := c.fsNow()
	if err != nil {
		return false, err
	}
	c.until = now
	return !info.ModTime().After(now), nil
}

// setAside renames an entry of a cache directory so no reader takes it for a
// record or a run, keeping what it held. An entry gone by the rename was set
// aside by another call first, so it is already aside.
func setAside(r *os.Root, dir, name string) error {
	from := filepath.Join(dir, name)
	for i := 0; ; i++ {
		to := filepath.Join(dir, foreign+name)
		if i > 0 {
			to += "." + strconv.Itoa(i)
		}
		if _, err := r.Lstat(to); errors.Is(err, fs.ErrNotExist) {
			err = r.Rename(from, to)
			if errors.Is(err, fs.ErrNotExist) {
				if _, lerr := r.Lstat(from); errors.Is(lerr, fs.ErrNotExist) {
					return nil
				}
			}
			return err
		} else if err != nil {
			return err
		}
	}
}

// reconcile makes the cache the store's export: each stored record's file
// holds the stored bytes, and a record file or a run the store does not hold
// is set aside, unless it changed between the call's last mark and this
// reconcile: another call's body may have written it for that call to take.
// The mark waits out the filesystem's tick, so nothing this call's own body
// wrote can share it.
func (c *call) reconcile(ctx context.Context) error {
	_, runs, err := c.st.StepCache(ctx, c.worktree)
	if err != nil {
		return err
	}
	if c.until, err = c.fsNow(); err != nil {
		return err
	}
	stored := map[string]bool{}
	for _, r := range runs {
		stored[r.Run] = true
		if err := c.export(r); err != nil {
			return err
		}
	}
	dirs, err := c.runDirs()
	if err != nil {
		return err
	}
	for _, d := range dirs {
		if stored[d] {
			continue
		}
		if fresh, err := c.newer(d); err != nil {
			return err
		} else if fresh {
			continue
		}
		// A run directory with no record yet is one new-run just made.
		if _, names, err := recordFiles(c.dir, d); err != nil || len(names) == 0 {
			continue
		}
		if err := setAside(c.dir, ".", d); err != nil {
			return err
		}
	}
	return nil
}

func (c *call) export(r store.StepRun) error {
	files, names, err := recordFiles(c.dir, r.Run)
	if err != nil {
		return err
	}
	held := map[string]bool{}
	for _, rec := range r.Records {
		held[rec.Name] = true
		if bytes.Equal(files[rec.Name], rec.Body) && files[rec.Name] != nil {
			continue
		}
		if err := c.dir.MkdirAll(r.Run, 0o700); err != nil {
			return err
		}
		if err := c.put(filepath.Join(r.Run, rec.Name), rec.Body); err != nil {
			return err
		}
	}
	for _, name := range names {
		if held[name] {
			continue
		}
		fresh, err := c.newer(filepath.Join(r.Run, name))
		if err != nil {
			return err
		}
		if !fresh {
			if err := setAside(c.dir, r.Run, name); err != nil {
				return err
			}
		}
	}
	return nil
}

// found reads the cache's runs as they stand, for the machine to adopt: a
// record it cannot read is kept by its name and bytes alone.
func (c *call) found() ([]store.StepRun, error) {
	dirs, err := c.runDirs()
	if err != nil {
		return nil, err
	}
	var runs []store.StepRun
	for _, d := range dirs {
		files, names, err := recordFiles(c.dir, d)
		if err != nil {
			return nil, err
		}
		r := store.StepRun{Worktree: c.worktree, Run: d, Origin: store.StepAdopted}
		for _, name := range names {
			rec, _ := parseRecord(name, files[name])
			r.Records = append(r.Records, rec.StepRecord)
		}
		runs = append(runs, r)
	}
	return runs, nil
}

// replay walks a run's cache through the machine in the order its records
// were written, up to the completion of the point just written, and gives the
// reasons the machine refuses that completion for, none when it agrees. A
// record refused since the completion before it counts with it; one refused
// earlier counted with its own, and is taken here as the shell took it. A
// correction is left out of the walk and is a reason of its own, and a record
// its file name does not describe is left out as an unlisted one. It judges
// nothing it cannot read whole, and no point whose resolve the runner did not
// keep.
func replay(r *os.Root, run, completed string, last steps.LastPass) (refused []steps.Reason, judged bool) {
	files, names, err := recordFiles(r, run)
	if err != nil {
		return nil, false
	}
	sr := &store.StepRun{Run: run, Origin: store.StepOff}
	at := time.Unix(0, 0)
	tick := func() time.Time {
		at = at.Add(time.Second)
		return at
	}
	resolved := map[string]bool{}
	resolve := func(point string) bool {
		if point == "" || resolved[point] {
			return true
		}
		out, err := r.ReadFile(filepath.Join(run, "runner-rows-"+point))
		if err != nil {
			return false
		}
		rows, err := steps.ParseRows(string(out), point)
		if err != nil || steps.ResolvePoint(sr, point, rows, tick()) != nil {
			return false
		}
		resolved[point] = true
		return true
	}
	corrected := false
	for _, name := range names {
		rec, err := parseRecord(name, files[name])
		if err != nil {
			return nil, false
		}
		if !rec.correction() && rec.named() != nil {
			refused = append(refused, steps.Unlisted)
			continue
		}
		if !resolve(rec.Point) || !resolve(rec.RefireOf) {
			return nil, false
		}
		if rec.correction() {
			corrected = true
			continue
		}
		if rec.Type == "completion" && rec.Point == completed {
			own, err := steps.Refused(sr, rec.Point, last)
			refused = append(refused, own...)
			// No loop could excuse an unlisted refusal, read or not.
			if err != nil && !slices.Contains(refused, steps.Unlisted) {
				return nil, false
			}
			if corrected {
				refused = append(refused, steps.Corrected)
			}
			return refused, true
		}
		if _, err := apply(sr, rec, nil, true, tick(), "", tick()); err != nil {
			refused = append(refused, steps.Unlisted)
			steps.Accept(sr, rec.StepRecord, tick())
		} else {
			sr.Records[len(sr.Records)-1].Body = rec.Body
		}
		if rec.Type == "completion" {
			refused = nil
		}
	}
	return nil, false
}

// correction reports whether the record is a supersede, by its type, its file
// name and the point both give.
func (rec record) correction() bool {
	return rec.Type == "supersede" && recordName.FindStringSubmatch(rec.Name)[2] == "fix-"+rec.Point
}

// apply moves the machine as one record file says, and returns the stamps
// the record carries. begins says the record's pass has no begin of its own
// yet, so it begins at began on head.
func apply(sr *store.StepRun, rec record, last steps.LastPass, begins bool, began time.Time, head string, now time.Time) (steps.Stamps, error) {
	switch {
	case rec.Type == "completion":
		_, err := steps.CompletePoint(sr, rec.Point, last, now)
		return steps.Stamps{}, err
	case rec.Type == "full-suite":
		// A full-suite record moves no step: it is kept as it is.
		sr.Records = append(sr.Records, store.StepRecord{})
		return steps.Stamps{}, nil
	case rec.Type != "step":
		return steps.Stamps{}, fmt.Errorf("%w: %s is a %s record, none the machine takes", steps.ErrUnreadable, rec.Name, rec.Type)
	case rec.Outcome == steps.OutcomeSkipped:
		return steps.Stamps{Start: now, End: now}, steps.SkipStep(sr, rec.Point, rec.Step, now)
	}
	if begins {
		if err := steps.BeginStep(sr, rec.Point, rec.Step, rec.RefireOf, began, head); err != nil {
			return steps.Stamps{}, err
		}
	}
	return steps.EndStep(sr, rec.Point, rec.Step, rec.Outcome, now)
}
