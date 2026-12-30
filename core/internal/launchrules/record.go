package launchrules

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

// tier names these records in the decision log, where no permission tier
// decided.
const tier = "launch"

// The outcomes of a purpose record, by what it holds.
const (
	forGoal    = "goal"
	forReason  = "reason"
	forHeld    = "reason-held"
	forNothing = "none"
)

// Launch names a launch and the work it is for.
type Launch struct {
	Program, Name string
	// Repo and Branch are the work, both empty for a launch on no branch of its
	// own.
	Repo, Branch string
}

// keys are the digests a launch's purpose is kept under, the work's first.
func (l Launch) keys() []string {
	var keys []string
	if l.Repo != "" && l.Branch != "" {
		keys = append(keys, digest("work", strings.ToLower(l.Repo), l.Branch))
	}
	if l.Name != "" {
		keys = append(keys, digest("launch", l.Name))
	}
	return keys
}

func digest(parts ...string) string {
	sum := sha256.Sum256([]byte(strings.Join(parts, "\x00")))
	return "sha256:" + hex.EncodeToString(sum[:])
}

// purposeDetail is what a purpose record, and a launch's own, holds beside the
// reason's words.
type purposeDetail struct {
	Goal   string `json:"goal,omitempty"`
	HeldBy string `json:"held_by,omitempty"`
	// Listed says that any launch made here for this purpose has a record of its
	// own.
	Listed bool `json:"listed,omitempty"`
	// Tasks are a launch's own, as <plan>/<id>.
	Tasks []string `json:"tasks,omitempty"`
}

func (p Purpose) outcome() string {
	switch {
	case p.HeldBy != "":
		return forHeld
	case p.Reason != "":
		return forReason
	case p.Goal != "":
		return forGoal
	}
	return forNothing
}

// RecordPurpose writes what a launch is for under its name and its work, both
// or neither. One already standing is not written again.
func RecordPurpose(ctx context.Context, st *store.Store, l Launch, p Purpose) error {
	if err := p.Check(); err != nil {
		return err
	}
	keys := l.keys()
	if p = p.Worded(); p.None() || len(keys) == 0 {
		return errors.New("a purpose record needs a purpose and a launch")
	}
	detail, err := json.Marshal(purposeDetail{Goal: p.Goal, HeldBy: p.HeldBy, Listed: true})
	if err != nil {
		return err
	}
	records := make([]store.DecisionEntry, 0, len(keys))
	for _, key := range keys {
		records = append(records, store.DecisionEntry{Session: l.Name, Program: l.Program, Outcome: p.outcome(), Tier: tier,
			Class: store.LaunchPurpose, Reason: p.Reason, Detail: string(detail), Digest: key})
	}
	return st.LogLaunch(ctx, records...)
}

// RecordedPurpose is the last purpose recorded for a launch's work, else for
// its name, else none.
func RecordedPurpose(ctx context.Context, st *store.Store, l Launch) (Purpose, error) {
	for _, key := range l.keys() {
		d, err := st.LatestLaunch(ctx, store.LaunchPurpose, key)
		if err != nil {
			return Purpose{}, fmt.Errorf("the purpose recorded for this work: %w", err)
		}
		if d == nil {
			continue
		}
		var more purposeDetail
		if err := json.Unmarshal([]byte(d.Detail), &more); err != nil {
			return Purpose{}, fmt.Errorf("the purpose recorded for this work: %w", err)
		}
		p := Purpose{Goal: more.Goal, Reason: d.Reason, HeldBy: more.HeldBy}.Worded()
		if p.None() {
			return Purpose{}, errors.New("the purpose recorded for this work says nothing")
		}
		return p, nil
	}
	return Purpose{}, nil
}

// Start is one launch, whether or not it says what it is for.
type Start struct {
	Program, Name string
	// Kind is the launch's kind or settings profile, empty for none.
	Kind string
	// Tasks are the tasks of signed plans it is for, but for those known to be
	// finished. One whose dispatch is on record is not looked up.
	Tasks []Task
	Purpose
	At time.Time
	// Partial says that only its purpose is on record, from before launches had
	// records of their own: its kind and its tasks are not known.
	Partial bool
	// Unread says what of its record could not be read, empty for nothing. Lost
	// says that this is all but its name and time.
	Unread string
	Lost   bool
}

// What of a launch's record may not be read. The log masks what looks like a
// secret, a plan's name included.
const (
	noRecord  = "its record cannot be read"
	noTask    = "its record does not name every task it was for"
	noPurpose = "a purpose recorded under its name cannot be read, so it may be no launch or one with a record of its own"
)

// RecordStart writes a launch's own record, one more each time it is made. No
// relaunch takes a purpose from it.
func RecordStart(ctx context.Context, st *store.Store, s Start) error {
	if err := s.Check(); err != nil {
		return err
	}
	if s.Name == "" {
		return errors.New("a launch's record needs its name")
	}
	p := s.Worded()
	more := purposeDetail{Goal: p.Goal, HeldBy: p.HeldBy}
	for _, t := range s.Tasks {
		if !ValidTask(t) {
			return errors.New("a launch's record needs its tasks by plan and id")
		}
		more.Tasks = append(more.Tasks, t.Spec+"/"+t.ID)
	}
	detail, err := json.Marshal(more)
	if err != nil {
		return err
	}
	return st.LogDecision(ctx, store.DecisionEntry{Session: s.Name, Kind: s.Kind, Program: s.Program, Outcome: p.outcome(), Tier: tier,
		Class: store.LaunchPurpose, Reason: p.Reason, Detail: string(detail), Digest: digest("start", s.Name)})
}

// Starts are the launches on record since a time, oldest first, each with what
// of it cannot be read.
func Starts(ctx context.Context, st *store.Store, since time.Time) ([]Start, error) {
	records, err := st.LaunchRecords(ctx, store.LaunchPurpose, since)
	if err != nil {
		return nil, fmt.Errorf("the records of launches: %w", err)
	}
	var starts []Start
	for _, r := range records {
		whole := r.Digest == digest("start", r.Session)
		if !whole && r.Digest != digest("launch", r.Session) {
			continue
		}
		at, err := time.Parse(time.RFC3339, r.At)
		if err != nil {
			return nil, fmt.Errorf("the record of the launch %s: %w", r.Session, err)
		}
		s := Start{Program: r.Program, Name: r.Session, Kind: r.Kind, At: at, Partial: !whole, Lost: r.Outcome == ""}
		var more purposeDetail
		if json.Unmarshal([]byte(r.Detail), &more) != nil {
			if s.Unread = noRecord; !whole {
				s.Unread = noPurpose
			}
			starts = append(starts, s)
			continue
		}
		if !whole && more.Listed {
			continue
		}
		s.Purpose = Purpose{Goal: more.Goal, Reason: r.Reason, HeldBy: more.HeldBy}
		for _, name := range more.Tasks {
			plan, id, _ := strings.Cut(name, "/")
			t := Task{plan, id}
			if !ValidTask(t) {
				s.Unread = noTask
				continue
			}
			s.Tasks = append(s.Tasks, t)
		}
		starts = append(starts, s)
	}
	return starts, nil
}

// The outcomes of a dispatch record.
const (
	dispatched = "dispatched"
	ended      = "ended"
)

// Dispatch is a task's start through /orchestrate, on the branch it was
// started for.
type Dispatch struct {
	Program, Repo string
	Task
	Branch string
	// From is the host that dispatched it, where that is another.
	From string
}

// session is what a task's dispatch records are logged under.
func (t Task) session() string { return t.Spec + ":task-" + t.ID }

func (d Dispatch) entry(outcome string) (store.DecisionEntry, error) {
	if d.Repo == "" || d.Branch == "" || !ValidTask(d.Task) {
		return store.DecisionEntry{}, errors.New("a dispatch record needs a repository, a plan's task and a branch")
	}
	detail := ""
	if d.From != "" {
		detail = "by " + d.From
	}
	return store.DecisionEntry{Detail: detail, Session: d.session(), Program: d.Program, Outcome: outcome, Tier: tier,
		Class: store.LaunchDispatch, Reason: outcome + " for " + d.Branch, Digest: digest("dispatch", strings.ToLower(d.Repo), d.Spec, d.ID, d.Branch)}, nil
}

// RecordDispatch writes that tasks were dispatched, every one or none.
func RecordDispatch(ctx context.Context, st *store.Store, ds ...Dispatch) error {
	records := make([]store.DecisionEntry, 0, len(ds))
	for _, d := range ds {
		e, err := d.entry(dispatched)
		if err != nil {
			return err
		}
		records = append(records, e)
	}
	return st.LogLaunch(ctx, records...)
}

// EndDispatch ends the records of tasks whose launch failed. One with none is
// left alone.
func EndDispatch(ctx context.Context, st *store.Store, ds ...Dispatch) error {
	var records []store.DecisionEntry
	for _, d := range ds {
		e, err := d.entry(ended)
		if err != nil {
			return err
		}
		on, err := OnRecord(ctx, st, d)
		if err != nil {
			return err
		}
		if on {
			records = append(records, e)
		}
	}
	return st.LogLaunch(ctx, records...)
}

// EndTaken ends the record of a dispatch taken on another host's word, and says
// whether there was one. A dispatch of this host's own stands.
func EndTaken(ctx context.Context, st *store.Store, d Dispatch) (bool, error) {
	e, err := d.entry(dispatched)
	if err != nil {
		return false, err
	}
	was, err := st.LatestLaunch(ctx, store.LaunchDispatch, e.Digest)
	if err != nil || was == nil || was.Outcome != dispatched {
		return false, err
	}
	from, ok := strings.CutPrefix(was.Detail, "by ")
	if !ok {
		return false, nil
	}
	d.From = from
	return true, EndDispatch(ctx, st, d)
}

// Standing are a task's dispatches that stand in any of the repositories named.
// A record holds its repository as a digest alone, so one made in another is not
// among them. Where the record of one that may stand does not tell its branch, it
// fails and gives the others.
func Standing(ctx context.Context, st *store.Store, t Task, repos ...string) ([]Dispatch, error) {
	records, err := st.LaunchRecords(ctx, store.LaunchDispatch, time.Time{})
	if err != nil {
		return nil, fmt.Errorf("the dispatch records: %w", err)
	}
	latest := map[string]int{}
	for i, r := range records {
		latest[r.Digest] = i
	}
	var ds []Dispatch
	for i, r := range records {
		if r.Session != t.session() || latest[r.Digest] != i || r.Outcome == ended {
			continue
		}
		branch, ok := strings.CutPrefix(r.Reason, dispatched+" for ")
		// No branch's name has a bracket, and what the log puts for a secret does.
		if !ok || strings.Contains(branch, "[") {
			err = fmt.Errorf("a dispatch record of %s does not tell its branch", r.Session)
			continue
		}
		for _, repo := range repos {
			d := Dispatch{Repo: strings.ToLower(repo), Task: t, Branch: branch}
			if e, err := d.entry(dispatched); err == nil && e.Digest == r.Digest {
				ds = append(ds, d)
				break
			}
		}
	}
	return ds, err
}

// OnRecord says whether a task's dispatch for a branch stands.
func OnRecord(ctx context.Context, st *store.Store, d Dispatch) (bool, error) {
	e, err := d.entry(dispatched)
	if err != nil {
		return false, err
	}
	was, err := st.LatestLaunch(ctx, store.LaunchDispatch, e.Digest)
	if err != nil || was == nil {
		return false, err
	}
	return was.Outcome == dispatched, nil
}
