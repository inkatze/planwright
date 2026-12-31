package engine

import (
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/questioncommands"
	"github.com/inkatze/planwright/core/internal/verb"
)

// ClassQuestionCommand is the class of a question returned to its session
// for holding a command the session may run itself.
const ClassQuestionCommand = "question-command"

type parserTier struct {
	p *policy.Policy
	f *floor.Floor
}

// ParserTier allows the calls the routine classes name, after returning to
// its session a question bound for the operator that holds a command the
// floor does not hold for that session. A nil policy allows nothing.
func ParserTier(p *policy.Policy, f *floor.Floor) Tier { return parserTier{p, f} }

func (parserTier) Name() TierName { return TierParser }

func (t parserTier) Judge(row *call.Session, c call.Call) *Verdict {
	if c.Tool == question.Tool {
		if v := t.question(row, c); v != nil {
			return v
		}
	}
	if class, ok := t.p.Match(row, c); ok {
		return &Verdict{Outcome: Allow, Class: class, Reason: "the routine class " + class + " allows it"}
	}
	return nil
}

// question returns the question when a command it holds is one the floor
// does not hold for the asking session: the session runs it itself.
func (t parserTier) question(row *call.Session, c call.Call) *Verdict {
	back := func(format string, args ...any) *Verdict {
		return &Verdict{Outcome: Deny, Class: ClassQuestionCommand, Reason: fmt.Sprintf(format, args...),
			Path: &verb.Path{Kind: verb.BySession, Name: row.Type}}
	}
	cmds, err := questioncommands.Commands(c.Input)
	if err != nil {
		return back("the commands this question holds cannot be worked out (%v), so it does not reach the operator", err)
	}
	for _, cmd := range cmds {
		in, err := json.Marshal(map[string]string{"command": cmd})
		if err != nil {
			return back("the command %q cannot be read", cmd)
		}
		hits := t.f.Classify(row, call.Call{Tool: "Bash", Input: in, Cwd: c.Cwd})
		if !slices.ContainsFunc(hits, func(h floor.Hit) bool { return h.Certain }) {
			return back("the question holds a command this session may run itself, so run it rather than ask: %s", strings.TrimSpace(cmd))
		}
	}
	return nil
}

// CheckRefusal fails a deny that carries no reason to read where the act
// goes instead: a floor deny that names none of the floor's kinds, and any
// other that carries no path, or a path naming a verb, a kind of session or
// an approval act the core does not have.
func CheckRefusal(d Decision, approval func(act string) bool) error {
	if d.Outcome != Deny {
		return nil
	}
	if d.Tier == TierFloor {
		for c := range strings.SplitSeq(d.Class, ",") {
			if slices.Contains(floor.Kinds, floor.Class(c)) {
				return nil
			}
		}
		return errors.New("a floor deny names none of the floor's kinds: " + d.Class)
	}
	return verb.Check(&verb.Refusal{Verb: string(d.Tier), Reason: d.Reason, Path: d.Path}, approval)
}
