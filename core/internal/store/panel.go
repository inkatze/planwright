package store

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// ErrOlderStore is a store not yet migrated to this executable's schema.
var ErrOlderStore = errors.New("the store is older than this executable")

// PanelWorker is an open worker session, one marked done included, and the
// points of its newest step run.
type PanelWorker struct {
	Worker
	// Unplaced is a worker no program is known for.
	Unplaced bool
	// Launched is a worker the core launched. Only such a worker's prompts
	// are in the store.
	Launched bool
	// Points are nil when the store holds no point of the worker's own.
	Points []StepPoint
	// Records are that run's, and Opened is when it was opened.
	Records []StepRecord
	Opened  time.Time
	// Others are the other sessions of the worktree that were there when that
	// run was opened: the store does not say which of them opened it.
	Others []string
}

// PanelQuestion is one open question put to the operator, and the session
// that asked it. Ended is a session that has ended since: the question can
// still be answered.
type PanelQuestion struct {
	Session, Text string
	Ended         bool
}

// PanelHeld is an open item a live session's row holds, which is the
// operator's once that session no longer runs. Questions are the open ones of
// a prompt, less those among PanelRecords.Questions.
type PanelHeld struct {
	Item
	Holder    Worker
	Questions []PanelQuestion
}

// PanelSwitch is a slice's switch that is on: the version of its recorded
// check, and since when it is counted on: the later of when it was turned on
// for that check and when the kill switch was released.
type PanelSwitch struct {
	Version string
	At      time.Time
}

// PanelRecords are the records of one program the mission-control panel's
// lines are written from, all read at one moment. A record no program is known
// for is every program's: no other panel would show it.
type PanelRecords struct {
	Workers   []PanelWorker
	Questions []PanelQuestion
	// Waiting are the unread prompts, questions, results, failures, requests
	// and follow-ups that the operator owns or was pushed, or whose owner is no
	// live session, or for a prompt none but its asker; each unseen outcome a push was owed for; and, by the
	// same owners, a prompt read and not answered. A prompt whose session was
	// retired is not among them, nor one whose questions are among Questions.
	Waiting []Item
	// Held are the items of those kinds that a live session holds and no push
	// was owed for, less a retired session's prompt and one whose open
	// questions are all among Questions.
	Held []PanelHeld
	// Ready are the readiness items, oldest first, each naming its pull
	// request and commit in Refers and holding its title in Body. A closed one
	// is among them: a pull request is what its newest item says. That one is
	// here whatever its program when it is closed, so no line shows its title.
	// One the operator only read is not closed.
	Ready []Item
	// Names are the ids and names of the sessions on record.
	Names []string
	// Live are the switches that are on everywhere, by slice; none while the
	// kill switch is thrown.
	Live map[string]PanelSwitch
	// Shadowed says a worker's row is kept by a session path that did not
	// decide, so nothing else about the worker is on record.
	Shadowed bool
}

// ReadPanel reads a program's panel records from the store at dir. It changes
// no record, and neither makes nor migrates a store.
func ReadPanel(ctx context.Context, dir string, wait time.Duration, program string) (r *PanelRecords, err error) {
	db, err := openPanel(ctx, dir, wait)
	if err != nil {
		return nil, err
	}
	defer func() { err = errors.Join(err, db.Close()) }()
	return readRecords(ctx, db, program)
}

// readRecords reads everything at one moment.
func readRecords(ctx context.Context, db *sql.DB, program string) (*PanelRecords, error) {
	tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, busy(err)
	}
	defer func() { _ = tx.Rollback() }()
	p := &panelRead{tx: tx, program: program, sessions: map[string]panelSession{}}
	for _, read := range []func(context.Context) error{p.unmigrated, p.readSessions, p.readLive, p.readWorkers, p.readItems, p.readQuestions} {
		if err := read(ctx); err != nil {
			return nil, busy(err)
		}
	}
	return &p.out, nil
}

func openPanel(ctx context.Context, dir string, wait time.Duration) (*sql.DB, error) {
	// The path that is checked is the one that is opened.
	dir = filepath.Clean(dir)
	file := filepath.Join(dir, dbName)
	if err := Admits(dir); err != nil {
		return nil, err
	}
	if err := Present(dir); err != nil {
		return nil, err
	}
	for _, p := range []string{dir, file} {
		if err := userOnly(p); err != nil {
			return nil, err
		}
	}
	// Not mode=ro: a reader of a WAL store nobody has open must be able to
	// make its shared-memory file.
	q := url.Values{"mode": {"rw"}, "_pragma": {fmt.Sprintf("busy_timeout(%d)", wait.Milliseconds()), "query_only(1)"}}
	db, err := sql.Open(driverName, (&url.URL{Scheme: "file", Path: file, RawQuery: q.Encode()}).String())
	if err != nil {
		return nil, err
	}
	if err := panelSchema(ctx, db); err != nil {
		return nil, errors.Join(fmt.Errorf("store %s: %w", file, busy(err)), db.Close())
	}
	return db, nil
}

func panelSchema(ctx context.Context, db *sql.DB) error {
	have, recorded, err := (&Store{db: db}).applied(ctx)
	switch {
	case err != nil:
		return err
	case have > len(migrations):
		return ErrNewerStore
	case have < len(migrations):
		return ErrOlderStore
	case len(recorded) != have:
		return ErrMigrationDiffers
	}
	for i, d := range recorded {
		if d != digest(migrations[i]) {
			return ErrMigrationDiffers
		}
	}
	return nil
}

type panelSession struct {
	program, owner, holds string
	live, retired         bool
}

type panelRead struct {
	tx       *sql.Tx
	program  string
	sessions map[string]panelSession
	out      PanelRecords
}

// unmigrated refuses a store another process has migrated since its schema was
// checked. A schema only grows.
func (p *panelRead) unmigrated(ctx context.Context) error {
	var have int
	err := p.tx.QueryRowContext(ctx, "PRAGMA user_version").Scan(&have)
	if err == nil && have != len(migrations) {
		err = ErrNewerStore
	}
	return err
}

func (p *panelRead) readSessions(ctx context.Context) error {
	rows, err := p.tx.QueryContext(ctx, `SELECT id, coalesce(nullif(program,''), owner_role, ''), coalesce(owner,''),
		coalesce(holds,''), coalesce(name,''), state FROM sessions ORDER BY id`)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var id, name, state string
		var s panelSession
		if err := rows.Scan(&id, &s.program, &s.owner, &s.holds, &name, &state); err != nil {
			return err
		}
		s.live, s.retired = state == LiveState, state == RetiredState
		p.sessions[id] = s
		p.out.Names = append(p.out.Names, id)
		if name != "" {
			p.out.Names = append(p.out.Names, name)
		}
	}
	return rows.Err()
}

// programOf is the program a session's row names, itself, by the role that
// owns it or by the nearest of its owners that names one; "" when none does.
func (p *panelRead) programOf(id string) string {
	for seen := map[string]bool{}; !seen[id]; {
		seen[id] = true
		s, ok := p.sessions[id]
		if !ok || s.program != "" {
			return s.program
		}
		id = s.owner
	}
	return ""
}

// itemProgram is the program an item names, itself, by its source or by the
// session that owns it; "" when none does. The role that owns it names none: an
// item that finds no owner goes to the escalation hub's. Nor does the core as
// the source, but of a prompt or a result: a session can have that id, and
// those two always come from one.
func (p *panelRead) itemProgram(it Item) string {
	named := it.Program
	if it.Source != CoreSource || it.Kind == KindPrompt || it.Kind == KindResult {
		named = cmp.Or(named, p.programOf(it.Source))
	}
	if owner, ok := strings.CutPrefix(it.Owner, sessionPrefix); ok {
		return cmp.Or(named, p.programOf(owner))
	}
	return named
}

func (p *panelRead) shows(program string) bool { return program == "" || program == p.program }

// holder is the session whose row says it is there to act on an item: the live
// one the item's owner names, or the one holding the role it names; "" for
// none. No session answers a prompt of its own.
func (p *panelRead) holder(it Item) string {
	for id, s := range p.sessions {
		if !s.live || (it.Kind == KindPrompt && it.Source == id) {
			continue
		}
		if it.Owner == SessionOwner(id) || (s.holds != "" && it.Owner == RoleOwner(s.holds)) {
			return id
		}
	}
	return ""
}

func (p *panelRead) readLive(ctx context.Context) error {
	p.out.Live = map[string]PanelSwitch{}
	rows, err := p.tx.QueryContext(ctx, `SELECT slice, coalesce(version,''), max(at, coalesce((SELECT max(at) FROM kill_switch), 0)) FROM live_switches
		WHERE state=? AND NOT EXISTS (SELECT 1 FROM kill_switch WHERE thrown<>0)`, SwitchOn)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var slice, version string
		var at int64
		if err := rows.Scan(&slice, &version, &at); err != nil {
			return err
		}
		p.out.Live[slice] = PanelSwitch{Version: version, At: time.Unix(at, 0)}
	}
	return rows.Err()
}

func (p *panelRead) readWorkers(ctx context.Context) error {
	shadows, err := texts(ctx, p.tx, "SELECT id FROM sessions WHERE state=?", ShadowState)
	if err != nil {
		return err
	}
	p.out.Shadowed = slices.ContainsFunc(shadows, func(id string) bool { return p.shows(p.programOf(id)) })
	ids, err := texts(ctx, p.tx, `SELECT id FROM sessions WHERE state=? AND attended=0
		AND type IN ('headless-worker','tmux-session') ORDER BY created, id`, LiveState)
	if err != nil {
		return err
	}
	for _, id := range ids {
		program := p.programOf(id)
		if !p.shows(program) {
			continue
		}
		w, err := workerOf(ctx, p.tx, id)
		if err != nil {
			return err
		}
		out := PanelWorker{Worker: *w, Unplaced: program == ""}
		if err := p.tx.QueryRowContext(ctx, "SELECT launcher IS NOT NULL FROM sessions WHERE id=?", id).Scan(&out.Launched); err != nil {
			return err
		}
		if err := panelRun(ctx, p.tx, &out); err != nil {
			return err
		}
		p.out.Workers = append(p.out.Workers, out)
	}
	return nil
}

// panelRun reads the newest run opened in the worker's worktree. A worktree can
// serve one session or branch after another, so a run opened before the session
// was last registered is not the worker's, and one of another branch says that
// the worktree has moved on; an adopted run names no branch.
func panelRun(ctx context.Context, tx *sql.Tx, w *PanelWorker) error {
	if w.Worktree == "" {
		return nil
	}
	var run, opened int64
	var branch string
	err := tx.QueryRowContext(ctx, `SELECT r.id, r.opened, coalesce(u.branch,'') FROM step_runs r LEFT JOIN step_units u ON u.id=r.unit
		WHERE r.worktree=? ORDER BY r.opened DESC, r.id DESC LIMIT 1`, w.Worktree).Scan(&run, &opened, &branch)
	if errors.Is(err, sql.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	if opened < max(w.Created.UnixNano(), w.Registered.UnixNano()) || (w.Branch != "" && branch != "" && branch != w.Branch) {
		return nil
	}
	w.Opened = time.Unix(0, opened)
	if w.Points, err = readStepPoints(ctx, tx, run); err != nil {
		return err
	}
	if w.Records, err = readStepRecords(ctx, tx, run); err != nil {
		return err
	}
	// The rows' times are whole seconds.
	w.Others, err = texts(ctx, tx, `SELECT id FROM sessions WHERE worktree=? AND id<>? AND created<=?
		AND (state<>? OR updated>=?) ORDER BY id`, w.Worktree, w.ID, time.Unix(0, opened).Unix(), RetiredState, time.Unix(0, opened).Unix())
	return err
}

func (p *panelRead) readItems(ctx context.Context) error {
	// A prompt read and not answered still holds its worker. An outcome is for
	// sessions to show, and waits on the operator once a push is owed for it. A
	// thread's message is not read here: one the operator owns is pushed.
	waiting, err := items(ctx, p.tx, `(state IN ('queued','delivered') AND (kind IN ('prompt','question','result','failure','request','follow-up')
		OR (kind='outcome' AND pushed IS NOT NULL)))
		OR (state='read' AND kind='prompt')`)
	if err != nil {
		return err
	}
	pushed, err := texts(ctx, p.tx, "SELECT id FROM inbox_items WHERE pushed IS NOT NULL")
	if err != nil {
		return err
	}
	for _, it := range waiting {
		ended := it.Kind == KindPrompt && p.sessions[it.Source].retired
		if ended || !p.shows(p.itemProgram(it)) {
			continue
		}
		holder := p.holder(it)
		if it.Owner == Operator || slices.Contains(pushed, it.ID) || holder == "" {
			p.out.Waiting = append(p.out.Waiting, it)
			continue
		}
		w, err := workerOf(ctx, p.tx, holder)
		if err != nil {
			return err
		}
		p.out.Held = append(p.out.Held, PanelHeld{Item: it, Holder: *w})
	}
	return p.readReady(ctx)
}

func (p *panelRead) readReady(ctx context.Context) error {
	ready, err := items(ctx, p.tx, "kind='readiness'")
	if err != nil {
		return err
	}
	ids, err := texts(ctx, p.tx, "SELECT id FROM inbox_items WHERE kind='readiness' ORDER BY at, rowid")
	if err != nil {
		return err
	}
	// Times are whole seconds, so only the rowid orders those of one.
	at := map[string]int{}
	for i, id := range ids {
		at[id] = i
	}
	slices.SortFunc(ready, func(a, b Item) int { return at[a.ID] - at[b.ID] })
	pull := func(it Item) string {
		name, _, _ := strings.Cut(strings.ToLower(it.Refers), "@")
		return name
	}
	newest := map[string]string{}
	for _, it := range ready {
		newest[pull(it)] = it.ID
	}
	for _, it := range ready {
		if p.shows(p.itemProgram(it)) || (it.State == "answered" && newest[pull(it)] == it.ID) {
			p.out.Ready = append(p.out.Ready, it)
		}
	}
	return nil
}

// readQuestions reads the open asks that wait on the operator: one a session
// put, one on a live session's screen, and one of a prompt that is the
// operator's to answer. One of a prompt a session holds is read with it. A
// session shows one selector at a time, so only its last is on its screen.
func (p *panelRead) readQuestions(ctx context.Context) error {
	// Nothing deletes what was shown, so each session's last is found only once.
	shown, err := textPairs(ctx, p.tx, `WITH last AS MATERIALIZED (SELECT max(rowid) AS id FROM asks_shown GROUP BY session)
		SELECT w.ask, w.session FROM last JOIN asks_shown l ON l.rowid=last.id
		JOIN asks_shown w ON w.session=l.session AND w.tool_use=l.tool_use`)
	if err != nil {
		return err
	}
	onScreen := map[string]bool{}
	for _, s := range shown {
		onScreen[s[0]] = onScreen[s[0]] || !p.sessions[s[1]].retired
	}
	rows, err := p.tx.QueryContext(ctx, `SELECT id, session, question, origin, coalesce(prompt,'') FROM asks
		WHERE state='open' ORDER BY at, coalesce(prompt,id), position, id`)
	if err != nil {
		return err
	}
	defer rows.Close()
	asked := map[string]bool{}
	for rows.Next() {
		var id, origin, prompt string
		var q PanelQuestion
		if err := rows.Scan(&id, &q.Session, &q.Text, &origin, &prompt); err != nil {
			return err
		}
		waits := onScreen[id]
		switch origin {
		case originAsked:
			waits = true
			q.Ended = p.sessions[q.Session].retired
		case originPrompt:
			waits = waits || slices.ContainsFunc(p.out.Waiting, func(it Item) bool { return it.ID == prompt })
		}
		if !p.shows(p.programOf(q.Session)) {
			continue
		}
		if waits {
			p.out.Questions = append(p.out.Questions, q)
			asked[prompt] = prompt != ""
		} else if i := slices.IndexFunc(p.out.Held, func(h PanelHeld) bool { return h.ID == prompt }); i >= 0 {
			p.out.Held[i].Questions = append(p.out.Held[i].Questions, q)
		}
	}
	p.out.Waiting = slices.DeleteFunc(p.out.Waiting, func(it Item) bool { return asked[it.ID] })
	p.out.Held = slices.DeleteFunc(p.out.Held, func(h PanelHeld) bool { return asked[h.ID] && h.Questions == nil })
	return rows.Err()
}
