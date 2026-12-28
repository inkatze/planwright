package launchrules

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/inkatze/planwright/core/internal/store"
)

// tier names these records in the decision log, where no permission tier
// decided.
const tier = "launch"

// The outcomes of a purpose record, by what it holds.
const (
	forGoal   = "goal"
	forReason = "reason"
	forHeld   = "reason-held"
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

// purposeDetail is what a purpose record holds beside the reason's words.
type purposeDetail struct {
	Goal   string `json:"goal,omitempty"`
	HeldBy string `json:"held_by,omitempty"`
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
	detail, err := json.Marshal(purposeDetail{Goal: p.Goal, HeldBy: p.HeldBy})
	if err != nil {
		return err
	}
	outcome := forGoal
	switch {
	case p.HeldBy != "":
		outcome = forHeld
	case p.Reason != "":
		outcome = forReason
	}
	records := make([]store.DecisionEntry, 0, len(keys))
	for _, key := range keys {
		records = append(records, store.DecisionEntry{Session: l.Name, Program: l.Program, Outcome: outcome, Tier: tier,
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

func (d Dispatch) entry(outcome string) (store.DecisionEntry, error) {
	if d.Repo == "" || d.Branch == "" || !ValidTask(d.Task) {
		return store.DecisionEntry{}, errors.New("a dispatch record needs a repository, a plan's task and a branch")
	}
	detail := ""
	if d.From != "" {
		detail = "by " + d.From
	}
	return store.DecisionEntry{Detail: detail, Session: d.Spec + ":task-" + d.ID, Program: d.Program, Outcome: outcome, Tier: tier,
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
		on, err := OnRecord(ctx, st, d)
		if err != nil {
			return err
		}
		if !on {
			continue
		}
		e, err := d.entry(ended)
		if err != nil {
			return err
		}
		records = append(records, e)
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
