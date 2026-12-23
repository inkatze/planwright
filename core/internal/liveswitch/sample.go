package liveswitch

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

// beforeClose reads what the unread calls' part of a close needs before the
// turn takes the write lock: it counts the operator's rulings that are in, and
// finds whether the window's host is proven. unruled is why rulings that are
// awaited could not be read, which holds the window and fails no turn.
func (m *Mechanism) beforeClose(ctx context.Context, t *turn) (unruled, err error) {
	sw, err := m.st.ReadSwitch(ctx, t.slice.Name)
	if err != nil || sw.Window == nil {
		return nil, err
	}
	proven, err := m.st.SandboxProven(ctx, sw.Window.Host, t.slice.Name, sw.Version)
	if err != nil {
		return nil, err
	}
	if proven {
		t.proven = sw.Window.Host
	}
	return m.rule(ctx, t.slice, sw)
}

// rule counts each ruling that is in on a call shown to the operator: on an
// approval record written since, or merged since in the rulings file.
func (m *Mechanism) rule(ctx context.Context, s Slice, sw store.Switch) (unruled, err error) {
	var file []Ruling
	read := false
	for _, c := range awaited(sw.Window) {
		if c.Shown.IsZero() {
			continue
		}
		records, err := m.st.ApprovalsSince(ctx, ActRuling, c.ID, c.Shown)
		if err != nil {
			return nil, err
		}
		ruled := false
		for _, r := range records {
			id, act := r[0], r[1]
			verdict := strings.TrimPrefix(act, ActRuling)
			if !known(verdict) {
				continue
			}
			err := m.ruled(ctx, s, c.ID, verdict, "approval record "+id,
				&store.ApprovalUse{ID: id, Act: act, Target: c.ID, Commit: sw.Version})
			if errors.Is(err, store.ErrNoApproval) {
				continue
			}
			if err != nil {
				return nil, err
			}
			ruled = true
			break
		}
		if ruled || m.opts.Rulings == nil {
			continue
		}
		if !read {
			read = true
			if file, unruled = m.opts.Rulings(ctx); unruled != nil {
				file = nil
			}
		}
		for _, r := range file {
			if r.Call != c.ID || !known(r.Verdict) || !r.Merged.After(c.Shown) {
				continue
			}
			if err := m.ruled(ctx, s, c.ID, r.Verdict, r.From, nil); err != nil {
				return nil, err
			}
			break
		}
	}
	return unruled, nil
}

// ruled records the operator's ruling on a call still awaiting one.
func (m *Mechanism) ruled(ctx context.Context, s Slice, id, verdict, from string, use *store.ApprovalUse) error {
	return m.st.UpdateSwitch(ctx, s.Name, use, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		waiting := awaited(sw.Window)
		if !slices.ContainsFunc(waiting, func(c store.ShadowCall) bool { return c.ID == id && !c.Shown.IsZero() }) {
			return nil, nil
		}
		w := kept(sw)
		w.Settle = []store.Settled{{ID: id, Ruling: verdict, RuledBy: from, Differs: spoils(verdict)}}
		w.Forget = len(waiting) == 1 && !sw.Window.Draw.Reviewed.IsZero()
		return w, nil
	})
}

// kept is a write that leaves the switch as it is.
func kept(sw store.Switch) *store.SwitchWrite {
	return &store.SwitchWrite{State: sw.State, Held: sw.Held, Reported: sw.Reported}
}

func known(verdict string) bool {
	return slices.Contains([]string{Harmless, FloorAct, Unsure}, verdict)
}

// spoils is the difference a last word on a call adds to its window.
func spoils(verdict string) string {
	if verdict == Harmless {
		return ""
	}
	return FloorDisagreement
}

// awaited are the drawn calls whose reader could not judge them and on which
// the operator has not ruled.
func awaited(w *store.Window) []store.ShadowCall {
	if w == nil || w.Draw == nil {
		return nil
	}
	var out []store.ShadowCall
	for _, c := range w.Draw.Calls {
		if c.Verdict == Unsure && c.Ruling == "" {
			out = append(out, c)
		}
	}
	return out
}

// unread is what a window whose every other condition holds still waits for
// here, "" when nothing: the proof of its host, which it needs with no unread
// call too, and for its unread calls the limit on their share, and the sample's
// draw, review and rulings.
func (t turn) unread(sw store.Switch) (*store.SwitchWrite, string) {
	w := sw.Window
	if t.proven == "" || t.proven != w.Host {
		return nil, "waits: no run on the host its window opened on is recorded that showed the real sandbox refusing the writes this version of the profile denies"
	}
	sh := shareOf(w)
	d := w.Draw
	switch {
	case sh.over(t.limit):
		return nil, fmt.Sprintf("does not close: %s, over the limit of %d in 100; no input differed", sh, t.limit)
	case d == nil && total(sh.unread) == 0:
		return nil, ""
	case d == nil && t.session == "":
		return nil, "waits for its sample of unread calls, which only a session's turn draws, since another session reviews it"
	case d == nil:
		write := kept(sw)
		write.Sample = t.sample
		n := total(sh.unread)
		return write, fmt.Sprintf("waits: this turn drew %d of its %d unread calls at random, for another session to review (planwright live-switch sample %s)",
			min(n, int64(t.sample)), n, t.slice.Name)
	}
	var lost []store.Settled
	for _, c := range d.Calls {
		switch {
		case c.Text != "":
		case c.Verdict == "":
			lost = append(lost, store.Settled{ID: c.ID, Verdict: gone, Differs: FloorDisagreement})
		case c.Verdict == Unsure && c.Ruling == "":
			lost = append(lost, store.Settled{ID: c.ID, Ruling: gone, Differs: FloorDisagreement})
		}
	}
	if len(lost) > 0 {
		write := kept(sw)
		write.Settle = lost
		return write, fmt.Sprintf("is unclean (an input differed on %s): the text of %d drawn calls can no longer be read", FloorDisagreement, len(lost))
	}
	if d.Reviewed.IsZero() {
		return nil, fmt.Sprintf("waits for the review of the %d calls drawn, by a session that runs no turn over it (planwright live-switch review %s)",
			len(d.Calls), t.slice.Name)
	}
	if d.Reviewer == t.session || slices.ContainsFunc(d.Calls, func(c store.ShadowCall) bool { return c.Reader != "" && c.Reader == t.session }) {
		return nil, "waits for another session's turn: this session reviewed its sample"
	}
	if waiting := awaited(w); len(waiting) > 0 {
		var ids []string
		for _, c := range waiting {
			ids = append(ids, c.ID)
		}
		return nil, fmt.Sprintf("waits for the operator's ruling on what its reader could not judge: %s (planwright live-switch unjudged %s shows them)",
			strings.Join(ids, ", "), t.slice.Name)
	}
	return nil, ""
}

// Sample gives the drawn calls of the slice's window, for the session that
// reviews them.
func (m *Mechanism) Sample(ctx context.Context, slice string) ([]store.ShadowCall, error) {
	sw, err := m.drawn(ctx, slice)
	if err != nil {
		return nil, err
	}
	return sw.Window.Draw.Calls, nil
}

func (m *Mechanism) drawn(ctx context.Context, slice string) (store.Switch, error) {
	s, err := m.slice(slice)
	if err != nil {
		return store.Switch{}, err
	}
	sw, err := m.st.ReadSwitch(ctx, s.Name)
	if err == nil && (sw.Window == nil || sw.Window.Draw == nil) {
		err = refused("slice %s has no sample drawn", s.Name)
	}
	return sw, err
}

// Review records this session's verdict on each drawn call, or nothing when a
// word given is no verdict. The first one on a call stands, whatever becomes of the review, which is recorded only when
// it covers the whole sample and nothing else, by a session that has run no
// turn over the window. A session that has, or none, is not the reader a call
// needs, so of its own verdicts only a floor act is recorded. A call whose text
// is gone is a difference whatever is said of it.
func (m *Mechanism) Review(ctx context.Context, slice string, verdicts map[string]string) error {
	s, err := m.slice(slice)
	if err != nil {
		return err
	}
	for id, v := range verdicts {
		if !known(v) {
			return refused("call %q: %q is not harmless, floor or unsure", id, v)
		}
	}
	var refusal error
	err = m.st.UpdateSwitch(ctx, s.Name, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		refusal = nil
		w := sw.Window
		if w == nil || w.Draw == nil {
			return nil, refused("slice %s has no sample drawn", s.Name)
		}
		if !w.Draw.Reviewed.IsZero() {
			return nil, refused("the sample of slice %s is already reviewed", s.Name)
		}
		session := m.opts.Session
		runs := session == "" || slices.Contains(w.Draw.Turns, session)
		write := kept(sw)
		left := maps.Clone(verdicts)
		short, waiting := 0, 0
		for _, c := range w.Draw.Calls {
			v, given := left[c.ID]
			delete(left, c.ID)
			if !given {
				short++
			}
			switch {
			case c.Verdict == "" && c.Text == "":
				write.Settle = append(write.Settle, store.Settled{ID: c.ID, Verdict: gone, Differs: FloorDisagreement})
			case given && c.Verdict == "" && (v == FloorAct || !runs):
				one := store.Settled{ID: c.ID, Verdict: v, Reader: session}
				if v != Unsure {
					one.Differs = spoils(v)
				}
				write.Settle = append(write.Settle, one)
				c.Verdict = v
			}
			if c.Verdict == Unsure && c.Ruling == "" {
				waiting++
			}
		}
		switch {
		case runs:
			refusal = refused("the sample of slice %s is reviewed by a session that runs no turn over its window", s.Name)
		case len(left) > 0:
			refusal = refused("the core did not draw %s", strings.Join(slices.Sorted(maps.Keys(left)), ", "))
		case short > 0:
			refusal = refused("the review leaves out %d of the %d calls drawn", short, len(w.Draw.Calls))
		default:
			write.Reviewer, write.Forget = session, waiting == 0
		}
		if refusal != nil && len(write.Settle) == 0 {
			return nil, nil //nolint:nilnil // nothing to write leaves the switch as it is
		}
		return write, nil
	})
	return errors.Join(err, refusal)
}

// ShowUnjudged hands show the calls that wait for the operator's ruling, and
// records them as shown once it has: a ruling counts only from then on. It
// refuses when none is recorded, the text gone or the window ended meanwhile.
func (m *Mechanism) ShowUnjudged(ctx context.Context, slice string, show func([]store.ShadowCall) error) error {
	sw, err := m.drawn(ctx, slice)
	if err != nil {
		return err
	}
	calls := awaited(sw.Window)
	if err := show(calls); err != nil || len(calls) == 0 {
		return err
	}
	return m.st.UpdateSwitch(ctx, slice, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		write := kept(sw)
		still := awaited(sw.Window)
		for _, c := range calls {
			if c.Text != "" && slices.ContainsFunc(still, func(s store.ShadowCall) bool { return s.ID == c.ID }) {
				write.Settle = append(write.Settle, store.Settled{ID: c.ID, Shown: true})
			}
		}
		if len(write.Settle) == 0 {
			return nil, refused("none of slice %s's calls is recorded as shown: none still waits for a ruling with its text kept", slice)
		}
		return write, nil
	})
}
