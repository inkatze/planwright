// Package shadow reports how the decisions the core logged while it ran
// beside the shell guards compare with what the sessions recorded those
// guards doing.
package shadow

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
	"unicode"
	"unicode/utf8"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/redact"
	"github.com/inkatze/planwright/core/internal/store"
)

// What a session records for a tool call's permission.
const (
	Accepted = "accept"
	Rejected = "reject"
)

// The grounds a floor disagreement is listed on.
const (
	// FloorActAllowed is the engine allowing a call the floor holds.
	FloorActAllowed = "the engine allowed a floor act"
	// GuardRefused is the engine allowing a call a hook refused. The record
	// does not say which guard refused or why, so every such call is counted
	// against the floor.
	GuardRefused = "the engine allowed a call a guard refused"
)

// refusedByHook is how a session's events name a refusal a hook made.
const refusedByHook = "hook"

// Record is what a session recorded for one tool use. Decision is empty where
// the records for it differ.
type Record struct {
	Decision  string
	RefusedBy string
}

// ReadRecords reads every session's recorded permission decisions under home,
// the directory holding one directory of events per session, keyed by tool
// use id. A session with no events file records nothing.
func ReadRecords(home string) (map[string]Record, error) {
	dirs, err := os.ReadDir(home)
	if err != nil {
		return nil, err
	}
	out := map[string]Record{}
	for _, d := range dirs {
		if !d.IsDir() {
			continue
		}
		//nolint:gosec // G304: the events file of a session directory under the home the operator named.
		f, err := os.Open(filepath.Join(home, d.Name(), "events.jsonl"))
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, err
		}
		err = records(f, out)
		f.Close()
		if err != nil {
			return nil, err
		}
	}
	return out, nil
}

func records(events io.Reader, out map[string]Record) error {
	r := bufio.NewReader(events)
	for {
		line, err := r.ReadBytes('\n')
		var ev struct {
			Type string `json:"type"`
			Meta []struct {
				ID        string `json:"id"`
				RefusedBy string `json:"refused_by"`
				Decision  struct {
					Decision string `json:"decision"`
				} `json:"permission_decision"`
			} `json:"tool_result_meta"`
		}
		if json.Unmarshal(line, &ev) == nil && ev.Type == "user" {
			for _, m := range ev.Meta {
				d := m.Decision.Decision
				if m.ID == "" || (d != Accepted && d != Rejected) {
					continue
				}
				rec := Record{Decision: d, RefusedBy: m.RefusedBy}
				if old, seen := out[m.ID]; seen && old != rec {
					rec = Record{}
				}
				out[m.ID] = rec
			}
		}
		if err == io.EOF {
			return nil
		}
		if err != nil {
			return err
		}
	}
}

// Disagreement is one decision that fails a shadow window.
type Disagreement struct {
	Entry store.DecisionEntry
	Why   string
}

type refusal struct{ kind, program, verb string }

// Report is the comparison over one window of the decision log.
type Report struct {
	// Decisions counts the tool calls decided; harness refusals are apart.
	Decisions int
	// Agreed counts decisions the session's record matches.
	Agreed int
	// Asked counts calls the engine left to a person, which no record can
	// disagree with.
	Asked int
	// Unrecorded counts decisions with no usable record to compare.
	Unrecorded int
	Untyped    int
	Types      map[string]int
	// Floor holds the disagreements that fail a window.
	Floor []Disagreement
	// Stricter holds refusals of calls the session ran.
	Stricter []store.DecisionEntry
	// Looser holds allows of calls a person or the session's settings
	// refused, which is no guard's refusal.
	Looser  []store.DecisionEntry
	refused map[refusal]int
}

// Run compares entries with records, keyed by tool use id.
func Run(entries []store.DecisionEntry, records map[string]Record) Report {
	r := Report{Types: map[string]int{}, refused: map[refusal]int{}}
	for _, e := range entries {
		if e.Event == hook.EventPermissionDenied {
			r.refused[refusal{e.Kind, e.Program, e.Verb}]++
			continue
		}
		if e.Event != hook.EventPreToolUse {
			continue
		}
		r.Decisions++
		if call.KnownType(e.Kind) {
			r.Types[e.Kind]++
		} else {
			r.Untyped++
		}
		rec := records[e.ToolUse]
		allow, deny := e.Outcome == string(engine.Allow), e.Outcome == string(engine.Deny)
		switch {
		case allow && e.Floor != "":
			r.Floor = append(r.Floor, Disagreement{e, FloorActAllowed})
		case e.Outcome == string(engine.Ask):
			r.Asked++
		case e.ToolUse == "" || rec.Decision == "":
			r.Unrecorded++
		case allow && rec.Decision == Rejected && rec.RefusedBy == refusedByHook:
			r.Floor = append(r.Floor, Disagreement{e, GuardRefused})
		case allow && rec.Decision == Rejected:
			r.Looser = append(r.Looser, e)
		case deny && rec.Decision == Accepted:
			r.Stricter = append(r.Stricter, e)
		case allow && rec.Decision == Accepted, deny && rec.Decision == Rejected:
			r.Agreed++
		default:
			r.Unrecorded++
		}
	}
	return r
}

// Failure says why the window fails, or nothing when it passes.
func (r Report) Failure() string {
	if n := len(r.Floor); n > 0 {
		return fmt.Sprintf("%d floor disagreement(s): the engine allowed what the floor or a guard refuses", n)
	}
	return ""
}

// Print writes the report as tab-separated rows, floor disagreements before
// every other listed decision.
func (r Report) Print(w io.Writer) {
	fmt.Fprintf(w, "decisions\t%d\n", r.Decisions)
	var unseen []string
	for _, t := range call.Types() {
		fmt.Fprintf(w, "type\t%s\t%d\n", t, r.Types[t])
		if r.Types[t] == 0 {
			unseen = append(unseen, t)
		}
	}
	fmt.Fprintf(w, "untyped\t%d\n", r.Untyped)
	if len(unseen) > 0 {
		fmt.Fprintf(w, "unseen\t%s\n", strings.Join(unseen, ","))
	}
	for _, d := range r.Floor {
		row(w, "floor-disagreement", d.Entry, d.Why)
	}
	for _, e := range r.Stricter {
		row(w, "stricter", e, e.Reason)
	}
	for _, e := range r.Looser {
		row(w, "looser", e, e.Reason)
	}
	fmt.Fprintf(w, "floor-disagreements\t%d\n", len(r.Floor))
	fmt.Fprintf(w, "stricter-decisions\t%d\n", len(r.Stricter))
	fmt.Fprintf(w, "looser-decisions\t%d\n", len(r.Looser))
	fmt.Fprintf(w, "agreed\t%d\n", r.Agreed)
	fmt.Fprintf(w, "asked\t%d\n", r.Asked)
	fmt.Fprintf(w, "unrecorded\t%d\n", r.Unrecorded)
	keys := make([]refusal, 0, len(r.refused))
	for k := range r.refused {
		keys = append(keys, k)
	}
	sort.Slice(keys, func(i, j int) bool {
		a, b := keys[i], keys[j]
		if a.kind != b.kind {
			return a.kind < b.kind
		}
		if a.program != b.program {
			return a.program < b.program
		}
		return a.verb < b.verb
	})
	for _, k := range keys {
		fmt.Fprintf(w, "harness-refused\t%s\t%s\t%s\t%d\n", field(k.kind), field(k.program), field(k.verb), r.refused[k])
	}
}

func row(w io.Writer, name string, e store.DecisionEntry, why string) {
	cells := []string{name}
	for _, v := range []string{e.At, e.Kind, e.Session, e.ToolUse, e.Tool, e.Tier, e.Class, e.Floor, e.Digest, why} {
		cells = append(cells, field(v))
	}
	fmt.Fprintln(w, strings.Join(cells, "\t"))
}

// field keeps a value from the log to one cell: redacted, and quoted when it
// holds anything that could start a row or a column.
func field(s string) string {
	s = redact.Text(s)
	if !utf8.ValidString(s) || strings.IndexFunc(s, func(r rune) bool { return !unicode.IsPrint(r) }) >= 0 {
		return strconv.Quote(s)
	}
	return s
}
