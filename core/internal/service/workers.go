package service

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/supervisor"
)

// maxQueued is how many messages wait for one worker. One past it is left to
// the inbox, which delivers it again.
const maxQueued = 64

// owned is one worker the daemon runs, with the one goroutine that writes to
// it: a worker that stops reading holds up its own messages, not the daemon.
type owned struct {
	session string
	pid     int
	w       *supervisor.Worker
	say     chan string
	answers chan struct{}
	quit    chan struct{}
	// idle is closed once the writer has stopped.
	idle chan struct{}
	// sent are the answers written to it and not yet marked so in the store,
	// which are not written again. Its writer alone touches them.
	sent map[string]bool
	over sync.Once
}

// Handover is a worker as one daemon gives it to the next across an exec,
// with the messages not yet written to it and the answers already written.
type Handover struct {
	supervisor.State
	Queue []string `json:"queue,omitempty"`
	Sent  []string `json:"sent,omitempty"`
	// Started is how it was started, and Waiting that it waits with no
	// process.
	Started *Started `json:"started,omitempty"`
	Waiting bool     `json:"waiting,omitempty"`
}

// Launch is a worker to start.
type Launch struct {
	// Row is the session's row; its id is given when empty.
	Row store.Session
	// Launcher is the launching session, as the harness names it.
	Launcher string
	Scratch  string
	Dir      string
	// Args are the launch's own arguments, beside those the supervisor's
	// protocol needs.
	Args   []string
	Env    []string
	Prompt string
	// Serves is the record the worker is launched for, as kind:id.
	Serves string
}

// protocol is how the supervisor talks to a worker: whole JSON lines both
// ways, its permission prompts among them.
var protocol = []string{"-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
	"--replay-user-messages", "--permission-prompt-tool", "stdio"}

var sessionShape = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$`)

// RootVars name a planwright root in a process's environment.
var RootVars = []string{"PLANWRIGHT_ROOT", "CLAUDE_PLUGIN_ROOT"}

// Launch starts a worker on the installed root, records its row and returns
// its session id. It starts none while the live switch is off, or while the
// daemon gives its workers up.
func (d *Daemon) Launch(ctx context.Context, l Launch) (string, error) {
	if live, err := d.o.Live(ctx); err != nil || !live {
		return "", errors.Join(errors.New("service: the live switch is not on, so the daemon launches no session"), err)
	}
	d.gate.RLock()
	defer d.gate.RUnlock()
	if d.closed {
		return "", errors.New("service: the daemon is moving or stopping, so it launches no session")
	}
	if l.Row.ID == "" {
		l.Row.ID = newSession()
	}
	// The id names the worker's scope and its session file, and the operator is
	// no session.
	if !sessionShape.MatchString(l.Row.ID) || l.Row.ID == store.Operator {
		return "", fmt.Errorf("service: %q is not a session id", l.Row.ID)
	}
	if d.o.Brief != nil {
		var err error
		if l.Prompt, err = d.o.Brief(ctx, l); err != nil {
			return "", err
		}
	}
	root := d.install().Root
	if err := d.o.Store.LaunchSession(ctx, l.Row, store.Launch{Launcher: l.Launcher, Scratch: l.Scratch, Root: root, Serves: l.Serves}); err != nil {
		return "", err
	}
	if err := d.startWorker(ctx, l.Row.ID, root, Started{Scratch: l.Scratch, Dir: l.Dir, Args: l.Args, Env: l.Env}, l.Prompt); err != nil {
		return "", errors.Join(err, d.o.Store.Collect(context.WithoutCancel(ctx), l.Row.ID))
	}
	return l.Row.ID, nil
}

// onRoot is env with every name of a planwright root naming root.
func onRoot(env []string, root string) []string {
	out := slices.DeleteFunc(slices.Clone(env), func(v string) bool {
		name, _, _ := strings.Cut(v, "=")
		return slices.Contains(RootVars, name)
	})
	for _, name := range RootVars {
		out = append(out, name+"="+root)
	}
	return out
}

// newSession is a random session id, in the UUID form claude takes.
func newSession() string {
	var b [16]byte
	// Read never fails: the runtime ends the process first.
	_, _ = rand.Read(b[:])
	b[6], b[8] = b[6]&0x0f|0x40, b[8]&0x3f|0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
}

// supervised are the options every worker is supervised with, one launched
// here or taken over.
func (d *Daemon) supervised(session string) supervisor.Options {
	o := supervisor.Options{Session: session, Items: items{d}, Grace: d.o.Grace, Clock: d.o.Clock, Stderr: os.Stderr}
	if d.o.Scope != nil {
		o.Scope = d.o.Scope(session)
	}
	return o
}

// items stores what a worker raises under the settings in force then, and
// tells the doctor of an item it could not store.
type items struct{ d *Daemon }

// raiseTries is how often a busy store is asked, each for its busy timeout.
const raiseTries = 3

func (i items) Raise(ctx context.Context, _ store.Routing, id string, kind store.Kind, source, body string) (it store.Item, err error) {
	for range raiseTries {
		var set Settings
		if set, err = i.d.settings(ctx); err == nil {
			it, err = i.d.o.Store.Raise(ctx, set.Routing, id, kind, source, body)
		}
		if err == nil || !errors.Is(err, store.ErrBusy) {
			break
		}
	}
	i.d.report("items of "+source, err)
	return it, err
}

// own takes a running worker into the daemon, with the messages waiting for
// it and the answers already written to it.
func (d *Daemon) own(ctx context.Context, w *supervisor.Worker, queue, sent []string) {
	o := &owned{session: w.Session(), pid: w.PID(), w: w, say: make(chan string, maxQueued), sent: map[string]bool{}}
	for _, text := range queue[:min(len(queue), maxQueued)] {
		o.say <- text
	}
	for _, id := range sent {
		o.sent[id] = true
	}
	d.begin(ctx, o, nil)
}

// begin starts the worker's writer, once the one before it, if any, is done
// with the write it was in.
func (d *Daemon) begin(ctx context.Context, o *owned, before <-chan struct{}) {
	o.answers, o.quit, o.idle = make(chan struct{}, 1), make(chan struct{}), make(chan struct{})
	d.mu.Lock()
	d.workers[o.session], d.ran[o.session] = o, true
	d.mu.Unlock()
	ctx = context.WithoutCancel(ctx)
	w := o.w
	go func() {
		defer close(o.idle)
		if before != nil {
			<-before
		}
		for {
			// Told to quit, it takes nothing more, whatever else is ready.
			select {
			case <-o.quit:
				return
			default:
			}
			select {
			case <-o.quit:
				return
			case <-w.Done():
				d.ended(ctx, o)
				return
			case text := <-o.say:
				d.report("message to "+o.session, w.Say(text))
			case <-o.answers:
				d.report("answer to "+o.session, d.forward(ctx, o))
			}
		}
	}()
}

// ended drops a worker whose process the daemon saw end, with whatever is left
// in its scope, and retires its row, which one that waits keeps. Its items
// outlive all three.
func (d *Daemon) ended(ctx context.Context, o *owned) {
	o.over.Do(func() {
		if err := o.w.Stop(); err != nil {
			d.o.Log("ending what " + o.session + " left: " + err.Error())
		}
		if !d.o.Waits.isParked(o.session) {
			d.o.Waits.forget(o.session)
			d.mu.Lock()
			d.unretired[o.session] = true
			d.mu.Unlock()
		}
		d.retire(ctx)
		d.report("message to "+o.session, nil)
		d.report("answer to "+o.session, nil)
		d.report("items of "+o.session, nil)
		d.mu.Lock()
		delete(d.workers, o.session)
		d.mu.Unlock()
	})
}

// retire retires the rows of the workers that ended, trying again at each
// turn one the store would not take. A row retired already needs nothing. Each
// is one call's to retire: two at once would find it live, and one fail.
func (d *Daemon) retire(ctx context.Context) {
	d.mu.Lock()
	left := slices.Collect(maps.Keys(d.unretired))
	clear(d.unretired)
	d.mu.Unlock()
	for _, session := range left {
		at, err := d.o.Store.Place(ctx, session)
		if err == nil && at != "" {
			err = d.o.Store.Collect(ctx, session)
		}
		d.report("retiring "+session, err)
		if err != nil {
			d.mu.Lock()
			d.unretired[session] = true
			d.mu.Unlock()
		}
	}
}

// sessions are the sessions of the workers the daemon runs or has run.
func (d *Daemon) sessions() []string {
	d.mu.Lock()
	defer d.mu.Unlock()
	return slices.Sorted(maps.Keys(d.ran))
}

// asker reports whether the item is one of a worker the daemon has run, and
// whether that worker's process is still there to read an answer.
func (d *Daemon) asker(ctx context.Context, item string) (ours, there bool, err error) {
	it, err := d.o.Store.Item(ctx, item)
	if err != nil {
		return false, false, err
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	if o := d.workers[it.Source]; o != nil {
		select {
		case <-o.w.Done():
		default:
			there = true
		}
	}
	return d.ran[it.Source], there, nil
}

func (d *Daemon) owned() []*owned {
	d.mu.Lock()
	defer d.mu.Unlock()
	out := make([]*owned, 0, len(d.workers))
	for _, o := range d.workers {
		out = append(out, o)
	}
	return out
}

// deliver writes an item to its owner's session when the daemon runs it. Any
// other session finds it in its inbox, and so does one that raised the item
// itself and has since come to own it: told of a turn's result, it would end
// another turn with one more.
func (d *Daemon) deliver(due store.Delivery) {
	if due.Item.Source == due.To {
		return
	}
	d.mu.Lock()
	o := d.workers[due.To]
	d.mu.Unlock()
	if o == nil {
		return
	}
	it := due.Item
	select {
	case o.say <- fmt.Sprintf("planwright inbox: a %s from session %s, item %s:\n\n%s", it.Kind, it.Source, it.ID, it.Body):
	default:
	}
}

// answerWorkers tells each worker's writer to look for answers.
func (d *Daemon) answerWorkers() {
	for _, o := range d.owned() {
		o.wake()
	}
}

func (o *owned) wake() {
	select {
	case o.answers <- struct{}{}:
	default:
	}
}

// forward writes every answer stored for a worker's prompts to it, whole and
// once. One that fails holds back no other.
func (d *Daemon) forward(ctx context.Context, o *owned) error {
	its, err := d.o.Store.Answers(ctx, o.session)
	if err != nil {
		return err
	}
	var errs []error
	for _, it := range its {
		request, ok := strings.CutPrefix(it.ID, o.session+":")
		if !ok {
			continue
		}
		if !o.sent[it.ID] {
			if err := o.w.Respond(request, json.RawMessage(it.Answer)); err != nil {
				errs = append(errs, err)
				continue
			}
			o.sent[it.ID] = true
		}
		if err := d.o.Store.AnswerSent(ctx, it.ID); err != nil {
			errs = append(errs, err)
			continue
		}
		delete(o.sent, it.ID)
	}
	return errors.Join(errs...)
}

// takeAnswer stores an owner's answer for the worker that asked. What the
// worker's channel cannot carry whole, anything but one JSON value of valid
// text or one past MaxAnswer, is refused and nothing is stored.
func (d *Daemon) takeAnswer(ctx context.Context, item, by, text string) error {
	if !json.Valid([]byte(text)) || !utf8.ValidString(text) {
		return errors.New("an answer to a prompt is one JSON value, which this is not, so it was not delivered")
	}
	if err := d.o.Store.Answer(ctx, item, by, text, MaxAnswer); err != nil {
		return err
	}
	d.answerWorkers()
	return nil
}

// Suspend gives every worker up for the process that follows this one across
// an exec, and launches none until Adopt takes them back. When one cannot be, a
// worker reading nothing while a message is written to it among them, those
// already given up are taken back.
func (d *Daemon) Suspend(ctx context.Context) ([]Handover, error) {
	d.shut(true)
	var out []Handover
	for _, o := range d.owned() {
		close(o.quit)
		var st supervisor.State
		err := fmt.Errorf("service: worker %s is part way through reading a message", o.session)
		select {
		case <-o.idle:
			st, err = o.w.Suspend()
		case <-d.o.Clock.After(d.o.Grace):
		}
		switch {
		case err == nil:
			d.mu.Lock()
			delete(d.workers, o.session)
			d.mu.Unlock()
			h := Handover{State: st, Queue: o.queued(), Sent: slices.Sorted(maps.Keys(o.sent))}
			if how, ok := d.o.Waits.how(o.session); ok {
				h.Started = &how
			}
			out = append(out, h)
		case errors.Is(err, supervisor.ErrEnded):
			d.ended(ctx, o)
		default:
			d.begin(ctx, &owned{session: o.session, pid: o.pid, w: o.w, say: o.say, sent: o.sent}, o.idle)
			return nil, errors.Join(err, d.Adopt(ctx, out))
		}
	}
	return append(out, d.o.Waits.waiting()...), nil
}

// queued takes the messages not yet written to the worker.
func (o *owned) queued() []string {
	var out []string
	for {
		select {
		case text := <-o.say:
			out = append(out, text)
		default:
			return out
		}
	}
}

// shut closes the daemon to launches, once those under way are over, or opens
// it again.
func (d *Daemon) shut(closed bool) {
	d.gate.Lock()
	defer d.gate.Unlock()
	d.closed = closed
}

// Adopt takes over the workers another daemon gave up. One it cannot is ended,
// not left to run with no one reading it.
func (d *Daemon) Adopt(ctx context.Context, given []Handover) error {
	defer d.shut(false)
	var errs []error
	for _, h := range given {
		if d.o.Waits.takeBack(h) {
			continue
		}
		o := d.supervised(h.Session)
		w, err := supervisor.Adopt(ctx, o, h.State)
		if err != nil {
			errs = append(errs, err, supervisor.End(h.State, d.o.Grace, d.o.Clock, o.Scope))
			d.mu.Lock()
			d.unretired[h.Session], d.ran[h.Session] = true, true
			d.mu.Unlock()
			continue
		}
		d.own(ctx, w, h.Queue, h.Sent)
	}
	return errors.Join(errs...)
}

// Abandon ends the workers handed over to a daemon that cannot start.
func Abandon(given []Handover, grace time.Duration, clk clock.Clock, scope func(session string) supervisor.Scope) error {
	var errs []error
	for _, h := range given {
		if h.Waiting {
			continue
		}
		var s supervisor.Scope
		if scope != nil {
			s = scope(h.Session)
		}
		errs = append(errs, supervisor.End(h.State, grace, clk, s))
	}
	return errors.Join(errs...)
}

// StopWorkers ends every worker the daemon runs, and launches no other. It
// retires too what a turn cut short by the stop put back, ctx's end among what
// may have stopped it.
func (d *Daemon) StopWorkers(ctx context.Context) error {
	d.shut(true)
	var wg sync.WaitGroup
	owned := d.owned()
	errs := make([]error, len(owned))
	for i, o := range owned {
		wg.Go(func() {
			errs[i] = o.w.Stop()
			<-o.idle
		})
	}
	wg.Wait()
	ctx = context.WithoutCancel(ctx)
	d.retire(ctx)
	return errors.Join(errors.Join(errs...), d.giveUpAll(ctx))
}
