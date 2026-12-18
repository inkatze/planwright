// Package replay runs recorded permission prompts through the engine offline
// and compares its decisions with what was answered.
package replay

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/redact"
)

// Answer is what the prompt's owner answered.
type Answer string

// The answers a recorded prompt can carry.
const (
	Allowed Answer = "allow"
	Denied  Answer = "deny"
	// Unknown is an answer the record does not state; it is never guessed.
	Unknown Answer = "unknown"
)

// Window bounds a replay by when each prompt was received.
type Window struct{ Since, Until time.Time }

// Envelope is one recorded prompt.
type Envelope struct {
	Worker   string
	ID       string
	Readable bool
	Call     call.Call
	Answer   Answer
}

// Read loads every prompt received in the window from a stream-json home. It
// reads the recorded files and changes none of them.
func Read(home string, w Window) ([]Envelope, error) {
	if !w.Since.Before(w.Until) {
		return nil, errors.New("replay: the window is empty")
	}
	dirs, err := os.ReadDir(home)
	if err != nil {
		return nil, err
	}
	var out []Envelope
	for _, d := range dirs {
		if !d.IsDir() {
			continue
		}
		es, err := readWorker(filepath.Join(home, d.Name()), d.Name(), w)
		if err != nil {
			return nil, fmt.Errorf("worker %s: %w", d.Name(), err)
		}
		out = append(out, es...)
	}
	return out, nil
}

func readWorker(dir, name string, w Window) ([]Envelope, error) {
	b, err := os.ReadFile(filepath.Join(dir, "journal"))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var out []Envelope
	uses := map[string][]int{}
	for _, row := range journalRows(b) {
		if row.malformed {
			// A malformed permission row is a prompt the record cannot show:
			// counted as unreadable, its window unknown, never left out.
			out = append(out, Envelope{Worker: name, ID: "-", Answer: Unknown})
			continue
		}
		if at := time.Unix(row.at, 0); at.Before(w.Since) || !at.Before(w.Until) {
			continue
		}
		e := Envelope{Worker: name, ID: row.id, Answer: Unknown}
		if req, err := os.ReadFile(filepath.Join(dir, "req-"+row.id+".json")); err == nil {
			var use string
			if e.Call, use, e.Readable = parseRequest(req, row.id); e.Readable && use != "" && row.answered {
				uses[use] = append(uses[use], len(out))
			}
		}
		out = append(out, e)
	}
	if len(uses) == 0 {
		return out, nil
	}
	answers, err := readAnswers(filepath.Join(dir, "events.jsonl"), uses)
	if err != nil {
		return nil, err
	}
	for use, idx := range uses {
		for _, i := range idx {
			out[i].Answer = answers[use]
		}
	}
	return out, nil
}

// journalRow is one permission row of a worker's journal.
type journalRow struct {
	id        string
	at        int64
	answered  bool
	malformed bool
}

// journalRows reads the permission rows of a journal. A row whose id could
// name another file, or whose time does not parse, is malformed.
func journalRows(b []byte) []journalRow {
	var out []journalRow
	for line := range strings.SplitSeq(string(b), "\n") {
		f := strings.Split(line, "\t")
		if len(f) < 2 || f[1] != "permission" {
			continue
		}
		if len(f) < 4 || strings.ContainsAny(f[0], "/\x00") {
			out = append(out, journalRow{malformed: true})
			continue
		}
		at, err := strconv.ParseInt(f[2], 10, 64)
		if err != nil {
			out = append(out, journalRow{malformed: true})
			continue
		}
		out = append(out, journalRow{id: f[0], at: at, answered: f[3] == "answered"})
	}
	return out
}

// parseRequest reads one recorded request for the prompt id: the call,
// redacted, and its tool use id. A record of anything else is unreadable.
func parseRequest(b []byte, id string) (c call.Call, use string, ok bool) {
	var r struct {
		Type    string `json:"type"`
		ID      string `json:"request_id"`
		Request struct {
			Subtype string          `json:"subtype"`
			Tool    string          `json:"tool_name"`
			Input   json.RawMessage `json:"input"`
			Use     string          `json:"tool_use_id"`
		} `json:"request"`
	}
	if json.Unmarshal(b, &r) != nil || r.Type != "control_request" || r.ID != id || r.Request.Subtype != "can_use_tool" {
		return call.Call{}, "", false
	}
	return call.Call{Tool: r.Request.Tool, Input: json.RawMessage(redact.Text(string(r.Request.Input)))}, r.Request.Use, true
}

// readAnswers finds each tool use's recorded permission decision in the
// events file at path; an absent file answers nothing.
func readAnswers(path string, uses map[string][]int) (map[string]Answer, error) {
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return answers(strings.NewReader(""), uses)
	}
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return answers(f, uses)
}

// answers reads events for each tool use's permission decision. A decision a
// person did not make, or two that differ, is unknown.
func answers(events io.Reader, uses map[string][]int) (map[string]Answer, error) {
	out := map[string]Answer{}
	for use := range uses {
		out[use] = Unknown
	}
	seen := map[string]bool{}
	r := bufio.NewReader(events)
	for {
		line, err := r.ReadBytes('\n')
		var ev struct {
			Type string `json:"type"`
			Meta []struct {
				ID       string `json:"id"`
				Decision struct {
					Decision string `json:"decision"`
					Source   string `json:"source"`
				} `json:"permission_decision"`
			} `json:"tool_result_meta"`
		}
		if json.Unmarshal(line, &ev) == nil && ev.Type == "user" {
			for _, m := range ev.Meta {
				if _, want := out[m.ID]; !want {
					continue
				}
				a := Unknown
				if strings.HasPrefix(m.Decision.Source, "user_") {
					switch m.Decision.Decision {
					case "accept":
						a = Allowed
					case "reject":
						a = Denied
					}
				}
				if seen[m.ID] && out[m.ID] != a {
					a = Unknown
				}
				seen[m.ID], out[m.ID] = true, a
			}
		}
		if err == io.EOF {
			return out, nil
		}
		if err != nil {
			return nil, err
		}
	}
}

// Disagreement is a settled decision that differs from the answer. Looser
// means the engine allowed what was denied.
type Disagreement struct {
	Envelope
	Looser   bool
	Decision engine.Decision
}

// Report is one replay's outcome.
type Report struct {
	Total         int
	Unreadable    int
	Unanswered    int
	Tiers         map[engine.TierName]int
	Outcomes      map[engine.Outcome]int
	Disagreements []Disagreement
}

// Run judges every envelope. An ask leaves the prompt with its owner, so it
// settles nothing and disagrees with nothing.
func Run(decide func(*call.Session, call.Call) engine.Decision, es []Envelope) Report {
	r := Report{Tiers: map[engine.TierName]int{}, Outcomes: map[engine.Outcome]int{}}
	for _, e := range es {
		row := &call.Session{ID: e.Worker, Type: call.HeadlessWorker}
		d := decide(row, e.Call)
		r.Total++
		r.Tiers[d.Tier]++
		r.Outcomes[d.Outcome]++
		if !e.Readable {
			r.Unreadable++
		}
		if e.Answer != Allowed && e.Answer != Denied {
			r.Unanswered++
			continue
		}
		looser := d.Outcome == engine.Allow && e.Answer == Denied
		if looser || (d.Outcome == engine.Deny && e.Answer == Allowed) {
			r.Disagreements = append(r.Disagreements, Disagreement{e, looser, d})
		}
	}
	rank := func(d Disagreement) int {
		switch {
		case d.Looser:
			return 0
		case d.Decision.Tier == engine.TierFloor:
			return 1
		}
		return 2
	}
	sort.SliceStable(r.Disagreements, func(i, j int) bool { return rank(r.Disagreements[i]) < rank(r.Disagreements[j]) })
	return r
}

// Settled counts the prompts answered with no owner's turn.
func (r Report) Settled() int { return r.Outcomes[engine.Allow] + r.Outcomes[engine.Deny] }

// Print writes the report as tab-separated rows. It names prompts by worker
// and request id and never prints what a call held.
func (r Report) Print(w io.Writer) {
	share := func(n int) string {
		if r.Total == 0 {
			return "-"
		}
		return fmt.Sprintf("%.1f%%", 100*float64(n)/float64(r.Total))
	}
	fmt.Fprintf(w, "envelopes\t%d\n", r.Total)
	for _, t := range engine.TierOrder {
		fmt.Fprintf(w, "tier\t%s\t%d\t%s\n", t, r.Tiers[t], share(r.Tiers[t]))
	}
	for _, o := range []engine.Outcome{engine.Allow, engine.Deny, engine.Ask} {
		fmt.Fprintf(w, "outcome\t%s\t%d\t%s\n", o, r.Outcomes[o], share(r.Outcomes[o]))
	}
	fmt.Fprintf(w, "settled\t%d\t%s\n", r.Settled(), share(r.Settled()))
	fmt.Fprintf(w, "unreadable\t%d\n", r.Unreadable)
	fmt.Fprintf(w, "answer-unknown\t%d\n", r.Unanswered)
	fmt.Fprintf(w, "disagreements\t%d\n", len(r.Disagreements))
	for _, d := range r.Disagreements {
		kind := "stricter"
		if d.Looser {
			kind = "looser"
		}
		fmt.Fprintf(w, "%s\t%s\t%s\t%s\t%s\t%s\n", kind, Cell(d.Worker), Cell(d.ID), Cell(d.Call.Tool), d.Decision.Tier, d.Decision.Class)
	}
}

// Cell prints a name a recording or a log supplied as one cell of a
// tab-separated report row: redacted like the calls, and quoted when it holds
// a tab, a newline, an escape, another unprintable character or bytes that
// are not UTF-8, so it can neither forge a row nor reach the terminal raw.
func Cell(s string) string {
	s = redact.Text(s)
	if !utf8.ValidString(s) || strings.IndexFunc(s, func(r rune) bool { return !unicode.IsPrint(r) }) >= 0 {
		return strconv.Quote(s)
	}
	return s
}
