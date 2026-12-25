// Package records writes the operator's answers and approvals from what the
// harness hands its hooks: the selector a session is about to show, and the
// answer the operator gave there.
//
// While its live switch is off it writes no record: it reads the same
// payloads and counts in its trial whether it could have.
package records

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/store"
)

// Slice is the records' live switch: off when merged.
var Slice = liveswitch.Slice{
	Name:      store.RecordsSlice,
	GoLive:    "13.1",
	Kind:      liveswitch.NoPath,
	WindowKey: liveswitch.WindowAfterEngine,
	Package:   "core/internal/records",
	Code:      Code,
}

// ErrUnreadable is a selector payload that holds no question or no answer the
// recorder can read.
var ErrUnreadable = errors.New("records: the selector's payload cannot be read")

// Switch is the live switch as the recorder uses it.
type Switch interface {
	Rebase(ctx context.Context, slice, rules string) error
	Observe(ctx context.Context, slice string, o liveswitch.Observation) error
	Live(ctx context.Context, slice, program string) bool
}

// Recorder writes the records of one hook call.
type Recorder struct {
	Store  *store.Store
	Switch Switch
	// Started refuses a call the harness did not start.
	Started func() error
	// Launched reports a session something other than a person started.
	Launched bool
	// Kind is the session's type where it is known, "" otherwise.
	Kind string
}

type payload struct {
	Session string `json:"session_id"`
	Event   string `json:"hook_event_name"`
	Agent   string `json:"agent_id"`
	Tool    string `json:"tool_name"`
	ToolUse string `json:"tool_use_id"`
	Input   struct {
		Questions []json.RawMessage `json:"questions"`
	} `json:"tool_input"`
	Response struct {
		Answers map[string]string `json:"answers"`
	} `json:"tool_response"`
}

// answerEvent is registered for the selector alone, so a payload there that
// does not parse is taken for an answer lost.
const answerEvent = "PostToolUse"

// read gives a selector's payload, nil for any other call and for one a
// subagent made.
func read(input []byte, event string) (*payload, error) {
	var head struct {
		Tool  string `json:"tool_name"`
		Agent string `json:"agent_id"`
	}
	if json.Unmarshal(input, &head) != nil {
		if event == answerEvent {
			return nil, ErrUnreadable
		}
		return nil, nil //nolint:nilerr,nilnil // before a call it can be any tool's
	}
	if head.Tool != question.Tool || head.Agent != "" {
		return nil, nil //nolint:nilnil // no selector is an answer, not a failure
	}
	var p payload
	if json.Unmarshal(input, &p) != nil || p.Event != event || p.Session == "" || p.ToolUse == "" {
		return nil, ErrUnreadable
	}
	return &p, nil
}

// stopped refuses a call the harness did not start, and reports a thrown kill
// switch, under which nothing is recorded or counted.
func (r *Recorder) stopped(ctx context.Context) (bool, error) {
	if err := r.Started(); err != nil {
		return true, err
	}
	return r.Store.KillSwitchThrown(ctx)
}

// live rebases the switch on this build and asks it for the session's program.
func (r *Recorder) live(ctx context.Context, session string) (bool, error) {
	if err := r.Switch.Rebase(ctx, Slice.Name, ""); err != nil {
		return false, err
	}
	row, err := r.Store.Session(ctx, session)
	if err != nil {
		return false, err
	}
	program := ""
	if row != nil {
		program = row.Program
	}
	return r.Switch.Live(ctx, Slice.Name, program), nil
}

// Shown records the questions of a selector the harness is about to show, and
// does nothing in the trial. A session a person started is given its row here
// if it has none.
func (r *Recorder) Shown(ctx context.Context, input []byte) error {
	p, err := read(input, "PreToolUse")
	if err != nil || p == nil {
		return err
	}
	live, err := r.live(ctx, p.Session)
	if err != nil || !live {
		return err
	}
	if stopped, err := r.stopped(ctx); err != nil || stopped {
		return err
	}
	if len(p.Input.Questions) == 0 {
		return ErrUnreadable
	}
	if !r.Launched {
		kind := r.Kind
		if kind == "" {
			kind = call.TmuxSession
		}
		if err := r.Store.RegisterSelf(ctx, store.Session{ID: p.Session, Type: kind}); err != nil {
			return err
		}
	}
	return r.Store.ShowAsks(ctx, store.Shown{Session: p.Session, ToolUse: p.ToolUse, Questions: p.Input.Questions})
}

// Answered writes the records of the answers the harness returned from a
// selector, or counts them in the trial. An answer in a launched session is
// its supervisor's and is neither.
func (r *Recorder) Answered(ctx context.Context, input []byte) ([]store.AnswerRecord, error) {
	p, unread := read(input, answerEvent)
	if unread == nil && p == nil || r.Launched {
		return nil, nil
	}
	if stopped, err := r.stopped(ctx); err != nil || stopped {
		return nil, err
	}
	if unread == nil && len(p.Response.Answers) == 0 {
		unread = ErrUnreadable
	}
	session := ""
	if p != nil {
		session = p.Session
	}
	live, err := r.live(ctx, session)
	if err != nil {
		return nil, errors.Join(unread, err)
	}
	if !live {
		// The operator's own answer, which the recorder would have lost.
		differs := ""
		if unread != nil {
			differs = liveswitch.MustAllowRefusal
		}
		return nil, errors.Join(unread, r.Switch.Observe(ctx, Slice.Name, liveswitch.Observation{SessionType: r.Kind, Differs: differs}))
	}
	if unread != nil {
		return nil, unread
	}
	return r.Store.GiveAnswers(ctx, store.Given{Session: p.Session, ToolUse: p.ToolUse, Answers: p.Response.Answers})
}
