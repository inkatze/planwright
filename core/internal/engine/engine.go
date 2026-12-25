// Package engine is the decision engine: a pure function from a session row
// and a tool call to allow, deny or ask, with the floor first.
package engine

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"sort"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/verb"
)

// Outcome is what a decision does with a call.
type Outcome string

// The outcomes a decision can have.
const (
	Allow Outcome = "allow"
	Deny  Outcome = "deny"
	Ask   Outcome = "ask"
)

// TierName names a tier of the engine.
type TierName string

// The engine's tiers; TierOrder is the order they apply in.
const (
	TierFloor   TierName = "floor"
	TierVerb    TierName = "verb"
	TierSandbox TierName = "sandbox"
	TierParser  TierName = "parser"
	TierAsk     TierName = "ask"
)

// TierOrder is the order tiers are applied in.
var TierOrder = []TierName{TierFloor, TierVerb, TierSandbox, TierParser, TierAsk}

// Decision is the engine's answer, carrying the digest of what it judged.
type Decision struct {
	Outcome Outcome  `json:"outcome"`
	Tier    TierName `json:"tier"`
	Class   string   `json:"class,omitempty"`
	Reason  string   `json:"reason"`
	Owner   string   `json:"owner,omitempty"`
	Digest  string   `json:"digest"`
	// Path is where a refusal outside the floor sends the act instead.
	Path *verb.Path `json:"path,omitempty"`
}

// Verdict is one tier's answer; a tier with no opinion returns nil.
type Verdict struct {
	Outcome Outcome
	Class   string
	Reason  string
	Path    *verb.Path
}

// Tier judges one call. The row may be nil for the floor only.
type Tier interface {
	Name() TierName
	Judge(row *call.Session, c call.Call) *Verdict
}

// Engine applies its tiers in order.
type Engine struct {
	tiers []Tier
}

// New builds an engine over tiers given in any order; a tier outside
// TierOrder, or two of one name, is a programming error and panics.
func New(tiers ...Tier) *Engine {
	e := &Engine{}
	byName := map[TierName]Tier{}
	for _, t := range tiers {
		if _, dup := byName[t.Name()]; dup {
			panic("engine: duplicate tier " + string(t.Name()))
		}
		byName[t.Name()] = t
	}
	for _, n := range TierOrder {
		if t, ok := byName[n]; ok {
			e.tiers = append(e.tiers, t)
			delete(byName, n)
		}
	}
	for n := range byName {
		panic("engine: unknown tier " + string(n))
	}
	return e
}

// Verbs names the typed verbs the engine's tiers provide, sorted: a tier
// offers them by a Verbs method.
func (e *Engine) Verbs() []string {
	var out []string
	for _, t := range e.tiers {
		if v, ok := t.(interface{ Verbs() []string }); ok {
			out = append(out, v.Verbs()...)
		}
	}
	sort.Strings(out)
	return out
}

// Digest identifies the inputs of one decision.
func Digest(row *call.Session, c call.Call) string {
	b, err := json.Marshal(struct {
		Row     *call.Session     `json:"row"`
		Tool    string            `json:"tool"`
		In      string            `json:"input"`
		Cwd     string            `json:"cwd"`
		Paths   map[string]string `json:"paths"`
		Targets map[string]string `json:"targets,omitempty"`
		Posters []string          `json:"posters,omitempty"`
	}{row, c.Tool, string(c.Input), c.Cwd, c.Paths, c.Targets, c.Posters})
	if err != nil {
		b = []byte(c.Tool + "\x00" + string(c.Input))
	}
	s := sha256.Sum256(b)
	return "sha256:" + hex.EncodeToString(s[:])
}

// CallDigest identifies the call itself, apart from who made it and where:
// the session's kind, the tool and the input the engine judges. A shell
// tool's description and limits decide nothing, so a call made again with
// others is the same call.
func CallDigest(kind string, c call.Call) string {
	in := string(c.Input)
	var fields map[string]any
	dec := json.NewDecoder(strings.NewReader(in))
	dec.UseNumber()
	if json.Valid(c.Input) && dec.Decode(&fields) == nil && fields != nil {
		if c.Tool == "Bash" || c.Tool == "Monitor" || c.Tool == "PowerShell" {
			for _, k := range []string{"description", "timeout", "timeout_ms", "run_in_background"} {
				delete(fields, k)
			}
		}
		if b, err := json.Marshal(fields); err == nil {
			in = string(b)
		}
	}
	s := sha256.Sum256([]byte(kind + "\x00" + c.Tool + "\x00" + in))
	return "call:sha256:" + hex.EncodeToString(s[:])
}

func ownerOf(row *call.Session) string {
	if row != nil && row.Owner != "" {
		return row.Owner
	}
	return "operator"
}
