// Package ledger keeps the request ledger from what the harness hands its
// hooks: each message as a session receives it, and at a turn's end what
// became of the operator's asks, shown to them.
//
// While its live switch is off it shows, raises and refuses nothing: it keeps
// the messages of the sessions that have a row as the rows of a trial, and
// counts whether it could.
package ledger

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/store"
)

// Slice is the ledger's live switch: off when merged.
var Slice = liveswitch.Slice{
	Name:      "request-ledger",
	GoLive:    "13.2",
	Kind:      liveswitch.NoPath,
	WindowKey: liveswitch.WindowAfterEngine,
	Package:   "core/internal/ledger",
	Code:      Code,
}

// ErrUnreadable is a payload of the harness the ledger cannot read.
var ErrUnreadable = errors.New("ledger: the hook's payload cannot be read")

// The modes of the hold on a turn that ends over an open request.
const (
	HoldShadow  = "shadow"
	HoldEnforce = "enforce"
)

// StreamJSON is the backend of a session no operator types into.
const StreamJSON = "stream-json"

// Switch is the live switch as the ledger uses it.
type Switch interface {
	Rebase(ctx context.Context, slice, rules string) error
	Observe(ctx context.Context, slice string, o liveswitch.Observation) error
	Live(ctx context.Context, slice, program string) bool
}

// Settings are what the ledger runs by once live.
type Settings struct {
	Ledger  store.Ledger
	Routing store.Routing
	// Hold is the mode of the turn-end hold, and Refusal of the refusal of a
	// take over what its successor has not acknowledged.
	Hold, Refusal string
	// Cached is how long a prompt cache lives: a longer wait ends its worker.
	Cached time.Duration
}

// Keeper keeps the ledger for one hook call.
type Keeper struct {
	Store  *store.Store
	Switch Switch
	Clock  clock.Clock
	// Started refuses a call the harness did not start.
	Started func() error
	// Launched reports a session something other than a person started, and
	// Backend what it runs under.
	Launched bool
	Backend  string
	Aside    Aside
	// Settings reads the settings, which the trial never needs.
	Settings func(context.Context) (Settings, error)
}

type payload struct {
	Session    string `json:"session_id"`
	Event      string `json:"hook_event_name"`
	Agent      string `json:"agent_id"`
	Transcript string `json:"transcript_path"`
	Prompt     string `json:"prompt"`
	Held       bool   `json:"stop_hook_active"`
	Reply      string `json:"last_assistant_message"`
}

func read(input []byte, event string) (payload, error) {
	var p payload
	if json.Unmarshal(input, &p) != nil || p.Event != event || p.Session == "" {
		return p, ErrUnreadable
	}
	return p, nil
}

// arrival is the message a prompt brings its session, nil for none: what the
// harness writes itself, the brief of a launch, and what planwright steers a
// session with that nobody types into.
func (k *Keeper) arrival(input []byte) (*store.Arrival, error) {
	p, err := read(input, "UserPromptSubmit")
	if err != nil || p.Agent != "" {
		return nil, err
	}
	m := sortOut(p.Prompt)
	if m.kind == "" {
		return nil, nil //nolint:nilnil // no message is an answer, not a failure
	}
	if m.kind == store.FromOperator && k.Launched {
		if k.Backend == StreamJSON {
			return nil, nil //nolint:nilnil // no message is an answer, not a failure
		}
		if first, err := firstMessage(p.Transcript); err != nil || first {
			return nil, err
		}
	}
	return &store.Arrival{Session: p.Session, Sender: m.sender, Kind: m.kind, Words: m.words}, nil
}

// live rebases the switch on this build and asks it for the session's
// program.
func (k *Keeper) live(ctx context.Context, session string) (bool, *store.Session, error) {
	if err := k.Switch.Rebase(ctx, Slice.Name, ""); err != nil {
		return false, nil, err
	}
	row, err := k.Store.Session(ctx, session)
	if err != nil {
		return false, nil, err
	}
	program := ""
	if row != nil {
		program = row.Program
	}
	return k.Switch.Live(ctx, Slice.Name, program), row, nil
}

// Arrived stores the message a session is about to receive. One the store
// cannot take is kept aside, and the error says so.
func (k *Keeper) Arrived(ctx context.Context, input []byte) error {
	a, err := k.arrival(input)
	if err != nil || a == nil {
		return err
	}
	if err := k.Started(); err != nil {
		return err
	}
	live, row, err := k.live(ctx, a.Session)
	if err != nil {
		return errors.Join(err, k.Aside.Keep(*a, k.Clock.Now()))
	}
	if !live {
		return k.try(ctx, row, a)
	}
	if row == nil {
		if k.Launched {
			return fmt.Errorf("ledger: the launched session %q has no row, so its messages are not kept", a.Session)
		}
		if err := k.Store.RegisterSelf(ctx, store.Session{ID: a.Session, Type: call.TmuxSession}); err != nil {
			return errors.Join(err, k.Aside.Keep(*a, k.Clock.Now()))
		}
	}
	return k.keep(ctx, a)
}

// keep stores a live message, and before it those kept aside.
func (k *Keeper) keep(ctx context.Context, a *store.Arrival) error {
	begun := k.Aside.Begin()
	set, err := k.Settings(ctx)
	if err != nil {
		return errors.Join(begun, err, k.Aside.Keep(*a, k.Clock.Now()))
	}
	late := k.TakeIn(ctx, set)
	if a.Kind == store.FromSession {
		if id, err := k.Store.NamedSession(ctx, a.Sender); err == nil && id != "" {
			a.Sender = id
		}
	}
	if _, err := k.Store.Capture(ctx, set.Routing, set.Ledger, *a); err != nil {
		return errors.Join(begun, late, err, k.Aside.Keep(*a, k.Clock.Now()))
	}
	return errors.Join(begun, late)
}

// TakeIn stores the messages kept aside, and tells their sessions' owner that
// the store had refused them. One that waits for its session to register is no
// failure of the call that finds it.
func (k *Keeper) TakeIn(ctx context.Context, set Settings) error {
	waiting, err := k.Aside.Waiting()
	errs := []error{err}
	for _, a := range waiting {
		r, err := k.Store.Capture(ctx, set.Routing, set.Ledger, a)
		if errors.Is(err, store.ErrMayRegister) {
			continue
		}
		if err == nil {
			_, err = k.Store.Record(ctx, "kept-aside:"+r.ID, store.KindFailure, r.Owner, "", r.Program,
				fmt.Sprintf("The store could not take the message %s when it arrived at %s; it has it now.", r.ID, r.At.Format(time.RFC3339)), r.ID)
		}
		if err == nil {
			err = k.Aside.Done(a.ID)
		}
		if err != nil {
			errs = append(errs, fmt.Errorf("ledger: the message %s kept aside: %w", a.ID, err))
		}
	}
	return errors.Join(errs...)
}

// try is Arrived in the trial. A thrown kill switch stops the trial.
func (k *Keeper) try(ctx context.Context, row *store.Session, a *store.Arrival) error {
	if thrown, err := k.Store.KillSwitchThrown(ctx); err != nil || thrown {
		return err
	}
	kind, differs := "", ""
	var failed error
	if row != nil {
		kind = row.Type
		if _, failed = k.Store.Capture(ctx, store.Routing{}, store.Ledger{Mode: store.LedgerTrial}, *a); failed != nil {
			differs = liveswitch.MustAllowRefusal
		}
	}
	return errors.Join(failed, k.Switch.Observe(ctx, Slice.Name, liveswitch.Observation{SessionType: kind, Differs: differs}))
}

// Selected gives each answer the operator gave in a selector its row, the
// question with it. The answer record is the arrival, so nothing is kept
// aside: it holds the words.
func (k *Keeper) Selected(ctx context.Context, given []store.AnswerRecord) error {
	var errs []error
	for _, a := range given {
		live, _, err := k.live(ctx, a.GivenIn)
		set := Settings{Ledger: store.Ledger{Mode: store.LedgerTrial}}
		if err == nil && live {
			set, err = k.Settings(ctx)
		}
		if err == nil {
			_, err = k.Store.CaptureSelection(ctx, set.Routing, set.Ledger, a)
		}
		errs = append(errs, err)
	}
	return errors.Join(errs...)
}

// Unstored keeps a session's message aside when the store itself could not be
// opened.
func (k *Keeper) Unstored(input []byte) error {
	a, err := k.arrival(input)
	if err != nil || a == nil {
		return err
	}
	if err := k.Started(); err != nil {
		return err
	}
	if err := k.Aside.Keep(*a, k.Clock.Now()); !errors.Is(err, errNotKept) {
		return err
	}
	return nil
}

// Ended ends a session's turn and gives the answer its hook prints, "" for
// none: the outcomes to show the operator there and what the session closed
// without one, or a hold on a turn that would end over an open request, where
// the operator has set one.
func (k *Keeper) Ended(ctx context.Context, input []byte) (string, error) {
	p, err := read(input, "Stop")
	if err != nil || p.Agent != "" {
		return "", err
	}
	if err := k.Started(); err != nil {
		return "", err
	}
	live, row, err := k.live(ctx, p.Session)
	if err != nil || row == nil {
		return "", err
	}
	if !live {
		return "", k.Store.EndTurn(ctx, store.Routing{}, store.Ledger{Mode: store.LedgerTrial}, p.Session, 0, "")
	}
	set, err := k.Settings(ctx)
	if err != nil {
		return "", err
	}
	late := k.TakeIn(ctx, set)
	thrown, err := k.Store.KillSwitchThrown(ctx)
	if err != nil {
		return "", errors.Join(late, err)
	}
	if !thrown {
		open, err := k.Store.HoldTurn(ctx, p.Session, set.Hold)
		if err != nil {
			return "", errors.Join(late, err)
		}
		if set.Hold == HoldEnforce && !p.Held && len(open) > 0 {
			return hold(open), late
		}
	}
	pointer := fmt.Sprintf("%s at %s", p.Transcript, k.Clock.Now().UTC().Format(time.RFC3339))
	if err := k.Store.EndTurn(ctx, set.Routing, set.Ledger, p.Session, utf8.RuneCountInString(p.Reply), pointer); err != nil {
		return "", errors.Join(late, err)
	}
	if k.Backend == StreamJSON {
		return "", late
	}
	text, err := k.show(ctx, set, p.Session)
	return say(text), errors.Join(late, err)
}

func (k *Keeper) show(ctx context.Context, set Settings, session string) (string, error) {
	line, err := k.Store.ClosedLine(ctx, session)
	var parts []string
	if line != "" {
		parts = append(parts, line)
	}
	outcomes, failed := k.Store.ShowOutcomes(ctx, set.Routing, set.Ledger, session)
	for _, it := range outcomes {
		parts = append(parts, it.Body)
	}
	return strings.Join(parts, "\n\n"), errors.Join(err, failed)
}

func hold(open []string) string {
	return `{"decision":"block","reason":"` + plain("These requests arrived in this turn and are still open: "+strings.Join(open, ", ")+
		". Close each one, record its asks, or end the turn again to leave it open.") + `"}`
}

func say(text string) string {
	if text == "" {
		return ""
	}
	return `{"systemMessage":"` + plain(text) + `"}`
}

// plain is text as the inside of a JSON string that holds no quote and no
// escaped one, so what reads the answer finds its end at the first quote.
func plain(text string) string {
	b, err := json.Marshal(text)
	if err != nil {
		return ""
	}
	s := string(b[1 : len(b)-1])
	return strings.NewReplacer(`\\`, `\u005c`, `\"`, `\u0022`).Replace(s)
}
