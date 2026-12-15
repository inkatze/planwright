package recorder

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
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

// recordFiles reads the record files of a run directory in sequence order.
// A missing directory holds none.
func recordFiles(dir string) (map[string][]byte, []string, error) {
	if err := unlinked(dir); err != nil {
		return nil, nil, err
	}
	entries, err := os.ReadDir(dir)
	if errors.Is(err, os.ErrNotExist) {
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
			return nil, nil, fmt.Errorf("%w: %s is no regular file", steps.ErrUnreadable, filepath.Join(dir, e.Name()))
		}
		body, err := os.ReadFile(filepath.Join(dir, e.Name())) //nolint:gosec // G304: a record file of the cache, named by its own pattern.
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
	entries, err := os.ReadDir(c.cache())
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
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

// put writes a record file through the call's writer.
func (c *call) put(path string, body []byte) error {
	if c.putFile != nil {
		return c.putFile(path, body)
	}
	return put(path, body)
}

// unlinked refuses a cache directory reached through a link.
func unlinked(dir string) error {
	if info, err := os.Lstat(dir); err == nil && info.Mode()&os.ModeSymlink != 0 {
		return fmt.Errorf("%w: %s is a link; the record cache is never reached through one", steps.ErrUnreadable, dir)
	}
	return nil
}

// put writes a file whole or not at all, never into a directory reached
// through a link, which is checked again here since a body ran since the
// call located its cache.
func put(path string, body []byte) error {
	if err := unlinked(filepath.Dir(path)); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".core-*")
	if err != nil {
		return err
	}
	_, err = f.Write(body)
	if err = errors.Join(err, f.Close()); err == nil {
		err = os.Rename(f.Name(), path)
	}
	if err != nil {
		return errors.Join(err, os.Remove(f.Name()))
	}
	return nil
}

// fsNow reads the filesystem's clock where the cache lies.
func (c *call) fsNow() (time.Time, error) {
	f, err := os.CreateTemp(c.cache(), ".core-mark-*")
	if err != nil {
		return time.Time{}, err
	}
	info, statErr := f.Stat()
	if err := errors.Join(statErr, f.Close(), os.Remove(f.Name())); err != nil {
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

// newer reports whether a cache entry changed after the mark and no later
// than the reconcile reading it: an entry dated past that no call wrote.
func (c *call) newer(path string) bool {
	info, err := os.Lstat(path)
	return err == nil && !c.since.IsZero() && !info.ModTime().Before(c.since) && !info.ModTime().After(c.until)
}

// setAside renames a cache entry so no reader takes it for a record or a
// run, keeping what it held.
func setAside(dir, name string) error {
	for i := 0; ; i++ {
		to := filepath.Join(dir, foreign+name)
		if i > 0 {
			to += "." + strconv.Itoa(i)
		}
		if _, err := os.Lstat(to); errors.Is(err, os.ErrNotExist) {
			return os.Rename(filepath.Join(dir, name), to)
		} else if err != nil {
			return err
		}
	}
}

// reconcile makes the cache the store's export: each stored record's file
// holds the stored bytes, and a record file or a run the store does not hold
// is set aside, unless it changed after the call began: another call's body
// may have written it for that call to take.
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
		if stored[d] || c.newer(filepath.Join(c.cache(), d)) {
			continue
		}
		// A run directory with no record yet is one new-run just made.
		if _, names, err := recordFiles(filepath.Join(c.cache(), d)); err != nil || len(names) == 0 {
			continue
		}
		if err := setAside(c.cache(), d); err != nil {
			return err
		}
	}
	return nil
}

func (c *call) export(r store.StepRun) error {
	dir := filepath.Join(c.cache(), r.Run)
	files, names, err := recordFiles(dir)
	if err != nil {
		return err
	}
	held := map[string]bool{}
	for _, rec := range r.Records {
		held[rec.Name] = true
		if bytes.Equal(files[rec.Name], rec.Body) && files[rec.Name] != nil {
			continue
		}
		if err := os.MkdirAll(dir, 0o700); err != nil {
			return err
		}
		if err := c.put(filepath.Join(dir, rec.Name), rec.Body); err != nil {
			return err
		}
	}
	for _, name := range names {
		if !held[name] && !c.newer(filepath.Join(dir, name)) {
			if err := setAside(dir, name); err != nil {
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
		files, names, err := recordFiles(filepath.Join(c.cache(), d))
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
// were written, and reports whether the machine would have refused any of
// them. It judges nothing it cannot read whole, and no point whose resolve
// the runner did not keep.
func replay(dir, run string) (differs string, judged bool) {
	files, names, err := recordFiles(dir)
	if err != nil {
		return "", false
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
		out, err := os.ReadFile(filepath.Join(dir, "runner-rows-"+point)) //nolint:gosec // G304: the runner's rows file for a point of the vocabulary.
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
	for _, name := range names {
		rec, err := parseRecord(name, files[name])
		if err != nil || !resolve(rec.Point) || !resolve(rec.RefireOf) {
			return "", false
		}
		if _, err := apply(sr, rec, true, tick(), "", tick()); err != nil {
			return steps.Verdict, true
		}
	}
	return "", true
}

// apply moves the machine as one record file says, and returns the stamps
// the record carries. begins says the record's pass has no begin of its own
// yet, so it begins at began on head.
func apply(sr *store.StepRun, rec record, begins bool, began time.Time, head string, now time.Time) (steps.Stamps, error) {
	switch {
	case rec.Type == "completion":
		_, err := steps.CompletePoint(sr, rec.Point, now)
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
