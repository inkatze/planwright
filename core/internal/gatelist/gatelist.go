// Package gatelist names every human gate of the human-gates list with the
// mechanism that holds it, and checks the list against that document.
package gatelist

import (
	_ "embed"
	"fmt"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/verb"
)

//go:embed gates.tsv
var committed string

// What may hold a gate.
const (
	// ByFloor: the gate is one of the floor's four kinds.
	ByFloor = "floor"
	// ByForge: the forge's own rules refuse the act.
	ByForge = "forge"
	// ByVerb: a typed verb's validation refuses it.
	ByVerb = "verb"
	// ByApproval: the act rests on an operator approval record.
	ByApproval = "approval"
	// Gap: nothing holds it yet; the row names its intended home.
	Gap = "gap"
)

// The forge rules a gate may be held by.
var forgeRules = []string{"direct-push", "force-push", "deletion"}

// Row is one gate and what holds it. Name is the floor's kind, the forge
// rule, the verb, the act an approval record carries, or a gap's intended
// home.
type Row struct {
	Act, Holder, Name, Note string
}

// Parse reads a gate list: one `<act><TAB><holder><TAB><name><TAB><note>` row
// a line, `#` lines and blank ones aside.
func Parse(text string) ([]Row, error) {
	var rows []Row
	for i, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		f := strings.Split(line, "\t")
		if len(f) != 4 || f[0] == "" || f[2] == "" || f[3] == "" {
			return nil, fmt.Errorf("gate list line %d is not act, holder, name and note", i+1)
		}
		rows = append(rows, Row{Act: f[0], Holder: f[1], Name: f[2], Note: f[3]})
	}
	return rows, nil
}

// Rows returns the committed gate list.
func Rows() []Row {
	rows, err := Parse(committed)
	if err != nil {
		panic("gatelist: the committed list does not parse: " + err.Error())
	}
	return rows
}

// ApprovalAct reports whether the committed list holds a gate by an approval
// record carrying act: the acts a refusal's path may name a record for.
func ApprovalAct(act string) bool {
	return slices.ContainsFunc(Rows(), func(r Row) bool { return r.Holder == ByApproval && r.Name == act })
}

// OpenGaps lists the rows nothing holds yet. The shell guards stay while
// there is one.
func OpenGaps(rows []Row) []Row {
	var out []Row
	for _, r := range rows {
		if r.Holder == Gap {
			out = append(out, r)
		}
	}
	return out
}

// Gates reads the acts the human-gates document lists as human gates: the
// rows of its table whose kind is "Human gate".
func Gates(doc string) []string {
	var acts []string
	for line := range strings.SplitSeq(doc, "\n") {
		cells := strings.Split(line, "|")
		if len(cells) < 4 || strings.TrimSpace(cells[0]) != "" {
			continue
		}
		if strings.TrimSpace(cells[2]) == "Human gate" {
			acts = append(acts, strings.TrimSpace(cells[1]))
		}
	}
	return acts
}

// Check holds a gate list to the human-gates document: every gate there has
// one row, no row names a gate it lacks, and each row's holder is a mechanism
// the core has. It returns one line a finding.
func Check(rows []Row, doc string) []string {
	var out []string
	gates := Gates(doc)
	if len(gates) == 0 {
		out = append(out, "the human-gates document lists no human gate, so the list cannot be held to it")
	}
	seen := map[string]int{}
	for _, r := range rows {
		seen[r.Act]++
		if seen[r.Act] == 2 {
			out = append(out, fmt.Sprintf("%q has more than one row", r.Act))
		}
		if !slices.Contains(gates, r.Act) {
			out = append(out, fmt.Sprintf("%q is not a human gate the human-gates document lists", r.Act))
		}
		if why := unheld(r); why != "" {
			out = append(out, fmt.Sprintf("%q: %s", r.Act, why))
		}
	}
	for _, g := range gates {
		if seen[g] == 0 {
			out = append(out, fmt.Sprintf("%q is a human gate with no row: name what holds it, or record an open gap with its intended home", g))
		}
	}
	return out
}

// unheld says why a row's holder is not a mechanism the core has.
func unheld(r Row) string {
	switch r.Holder {
	case ByFloor:
		if !slices.Contains(floor.Kinds, floor.Class(r.Name)) {
			return fmt.Sprintf("%q is not one of the floor's kinds", r.Name)
		}
	case ByForge:
		if !slices.Contains(forgeRules, r.Name) {
			return fmt.Sprintf("%q is not a forge rule the core reads", r.Name)
		}
	case ByVerb, ByApproval:
		if !verb.Known(r.Name) {
			return fmt.Sprintf("%q is not a verb the core has", r.Name)
		}
	case Gap:
	default:
		return fmt.Sprintf("%q is not a holder: the floor, the forge, a verb, an approval record or an open gap", r.Holder)
	}
	return ""
}
