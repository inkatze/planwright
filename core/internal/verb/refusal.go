package verb

import (
	"errors"
	"fmt"
	"slices"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
)

// PathKind is what a refusal's path names.
type PathKind string

// The three things a path may name.
const (
	// ByVerb names the typed verb that performs the act.
	ByVerb PathKind = "verb"
	// BySession names the kind of session that may perform it.
	BySession PathKind = "session"
	// ByApproval names the act an operator approval record must carry.
	ByApproval PathKind = "approval"
)

// Path is where a refused act goes instead: a field of the refusal, never a
// command for the operator to run.
type Path struct {
	Kind PathKind `json:"kind"`
	Name string   `json:"name"`
}

// Refusal is a verb's or the engine's no. Kind is set when the act is one of
// the floor's four kinds; every other refusal carries a Path.
type Refusal struct {
	Verb   string      `json:"verb"`
	Reason string      `json:"reason"`
	Kind   floor.Class `json:"floor,omitempty"`
	Path   *Path       `json:"path,omitempty"`
}

// String is the refusal in one line, for a log or a person.
func (r *Refusal) String() string { return r.Verb + ": " + r.Reason }

// Refuse builds a refusal outside the floor, carrying its path.
func Refuse(verb string, kind PathKind, name, format string, args ...any) *Refusal {
	return &Refusal{Verb: verb, Reason: fmt.Sprintf(format, args...), Path: &Path{Kind: kind, Name: name}}
}

// Held builds a refusal of an act the floor holds.
func Held(verb string, kind floor.Class, format string, args ...any) *Refusal {
	return &Refusal{Verb: verb, Reason: fmt.Sprintf(format, args...), Kind: kind}
}

// Check fails a refusal outside the floor's four kinds that carries no path,
// and one whose path names a verb, a kind of session or an approval act the
// core does not have. approval reports whether an act is one the gate list
// holds by an approval record.
func Check(r *Refusal, approval func(act string) bool) error {
	if r == nil {
		return errors.New("no refusal")
	}
	if r.Kind != "" {
		if !slices.Contains(floor.Kinds, r.Kind) {
			return fmt.Errorf("%s: %q is not one of the floor's kinds", r.Verb, r.Kind)
		}
		return nil
	}
	if r.Path == nil || r.Path.Name == "" {
		return fmt.Errorf("%s: a refusal outside the floor carries no path: %s", r.Verb, r.Reason)
	}
	switch r.Path.Kind {
	case ByVerb:
		if !Known(r.Path.Name) {
			return fmt.Errorf("%s: the path names the verb %q, which the core does not have", r.Verb, r.Path.Name)
		}
	case BySession:
		if !call.KnownType(r.Path.Name) {
			return fmt.Errorf("%s: the path names the kind of session %q, which the core does not have", r.Verb, r.Path.Name)
		}
	case ByApproval:
		if approval == nil || !approval(r.Path.Name) {
			return fmt.Errorf("%s: the path names an approval record for %q, which the gate list does not hold by one", r.Verb, r.Path.Name)
		}
	default:
		return fmt.Errorf("%s: the path is of the unknown kind %q", r.Verb, r.Path.Kind)
	}
	return nil
}
