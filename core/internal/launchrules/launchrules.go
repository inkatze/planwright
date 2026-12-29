// Package launchrules holds what a launch is refused for beside the launch
// check's own inputs: that it does not say what it is for, and that it would
// start a signed plan's task beside /orchestrate. It judges what its caller
// read, and keeps what it judged on in the decision log.
//
// It replaces no path. While its live switch is off a launch is only watched.
package launchrules

import (
	"embed"
	"errors"
	"fmt"
	"slices"

	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/slicecode"
)

//go:embed *
var files embed.FS

// Code is the digest of this package's own files.
var Code = slicecode.Digest(files)

// Slice is the rules' live switch: off when merged.
var Slice = liveswitch.Slice{
	Name:    "launch-rules",
	GoLive:  "15.1",
	Kind:    liveswitch.NoPath,
	Package: "core/internal/launchrules",
	Code:    Code,
}

// Hold is one input that holds a launch.
type Hold struct {
	Input string
	// Unreadable says the input could not be read, which is raised as an
	// event.
	Unreadable bool
	Why        string
}

func (h Hold) String() string {
	if h.Unreadable {
		return h.Input + " could not be read: " + h.Why
	}
	return h.Input + ": " + h.Why
}

// Facts are what the rules decide on, with none of the launch's words.
type Facts struct {
	// Asked is false for a session that changes no repository.
	Asked   bool
	Purpose PurposeFact
	List    ListState
	Task    TaskFact
}

type verdict int

const (
	passes verdict = iota
	held
	unreadable
)

// Judgement is the rules' answer on one launch.
type Judgement struct {
	Facts Facts
	Holds []Hold
	// Purpose is what the launch is recorded for, and Taken says it was
	// recorded before for this work or for the session that starts it.
	Purpose Purpose
	Taken   bool
	// Dropped is a goal the launch gave that is not kept.
	Dropped string
	// Tasks are those the launch names that are dispatched, or not known to be
	// finished or of a plan that is not signed.
	Tasks []Task
}

// Case is a launch the rules let through.
type Case struct {
	Name  string
	Facts Facts
}

// CheckMustAllow says whether every case passes, naming the first that does
// not. No cases is no check.
func CheckMustAllow(cases []Case) error {
	if len(cases) == 0 {
		return errors.New("the launches that must be let through are none")
	}
	for _, c := range cases {
		if c.Facts.refused() {
			return fmt.Errorf("a launch that must be let through is refused: %s", c.Name)
		}
	}
	return nil
}

// Holds says whether cases hold a launch judged on f.
func Holds(cases []Case, f Facts) bool {
	return slices.ContainsFunc(cases, func(c Case) bool { return c.Facts == f })
}

func (f Facts) refused() bool { return purposeVerdict(f) != passes || taskVerdict(f) != passes }
