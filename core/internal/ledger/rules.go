package ledger

import (
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/store"
)

// The refusals of a rule's write.
var (
	ErrUnmarked   = errors.New("ledger: a rule carries --review <date> or --standing, not both")
	ErrUndeclared = errors.New("ledger: an added rule says what it replaces: --replaces <id> of a rule in force, or --replaces nothing")
	// ErrNotInForce is a declaration that names no rule in force there.
	ErrNotInForce = errors.New("ledger: no such rule is in force in this program's store")
)

// RuleWrite is a call of scripts/mc-rules.sh that writes an entry.
type RuleWrite struct {
	Verb, Program, Target, Review, Replaces string
	Standing, Withdraw                      bool
}

// ruleValues are the options that take a value.
var ruleValues = []string{"--text", "--subject", "--source", "--date", "--scope", "--review", "--replaces"}

// ReadRuleWrite reads the call's own part in a write, false for any other call
// and for one the script refuses by its usage.
func ReadRuleWrite(args []string) (RuleWrite, bool) {
	if len(args) < 2 {
		return RuleWrite{}, false
	}
	w := RuleWrite{Verb: args[0], Program: args[1]}
	rest := args[2:]
	switch w.Verb {
	case "add":
	case "supersede":
		if len(rest) == 0 {
			return w, false
		}
		w.Target, rest = rest[0], rest[1:]
	default:
		return w, false
	}
	for ; len(rest) > 0; rest = rest[1:] {
		switch opt := rest[0]; {
		case opt == "--withdraw":
			w.Withdraw = true
		case opt == "--standing":
			w.Standing = true
		case slices.Contains(ruleValues, opt) && len(rest) > 1:
			rest = rest[1:]
			switch opt {
			case "--review":
				w.Review = rest[0]
			case "--replaces":
				w.Replaces = rest[0]
			}
		default:
			return w, false
		}
	}
	return w, true
}

// Check refuses a write with no mark, or one that does not say what it
// replaces among the rules in force. It gives what the entry declares.
func (w RuleWrite) Check(inForce []store.Rule) (declares string, err error) {
	if w.Withdraw {
		return "", nil
	}
	if w.Standing == (w.Review != "") {
		return "", ErrUnmarked
	}
	declares = w.Target
	if w.Verb == "add" {
		declares = w.Replaces
	}
	switch {
	case declares == "":
		return "", ErrUndeclared
	case w.Verb == "add" && declares == store.ReplacesNothing:
		return declares, nil
	case !slices.ContainsFunc(inForce, func(r store.Rule) bool { return r.ID == declares }):
		return "", fmt.Errorf("%w: %s", ErrNotInForce, declares)
	}
	return declares, nil
}

// ReadRules reads what the script's list prints.
func ReadRules(listed string) ([]store.Rule, error) {
	var out []store.Rule
	for line := range strings.SplitSeq(listed, "\n") {
		if line == "" {
			continue
		}
		f := strings.Split(line, "\t")
		if len(f) != 8 {
			return nil, fmt.Errorf("ledger: %q is no line of the rule list", line)
		}
		r := store.Rule{ID: f[0], Day: f[2], Scope: f[3], Subject: f[4], Text: f[5], Source: f[6], Supersedes: f[7]}
		if r.Withdrawn = f[1] == "withdrawal"; r.Withdrawn {
			r.Text = ""
		}
		if r.Supersedes == "-" {
			r.Supersedes = ""
		}
		out = append(out, r)
	}
	return out, nil
}

var ruleWritten = regexp.MustCompile(`^rule (r-[0-9]+) `)

// WrittenRule is the id of the entry a write said it made, "" for none.
func WrittenRule(said string) string {
	if m := ruleWritten.FindStringSubmatch(said); m != nil {
		return m[1]
	}
	return ""
}

// Reversal gives what a write said, its undo command carrying the marks the
// reversal itself needs: those of the rule it brings back, where that had one.
func Reversal(said string, was *store.Rule) string {
	if was == nil {
		return said
	}
	lines := strings.Split(strings.TrimRight(said, "\n"), "\n")
	for i, line := range lines {
		if !strings.HasPrefix(line, "undo\t") {
			continue
		}
		mark := " --standing"
		if was.Review != "" {
			mark = " --review " + was.Review
		}
		if strings.HasPrefix(line, "undo\trule-withdraw\t") {
			mark += " --replaces " + store.ReplacesNothing
		}
		lines[i] = line + mark
	}
	return strings.Join(lines, "\n") + "\n"
}
