package tiers

import (
	"slices"
	"strings"
)

// The exits by which the settings' resolver answers without a value: a broken
// shared setting, and a broken install. Any other is of a shell that could not
// run it, or of something it ran that died.
const (
	resolverRefused = 4
	resolverBroken  = 5
)

// Side is how one side of a comparison ended: its exit code and what it
// printed.
type Side struct {
	Code int
	Text string
}

// Answered says whether a side answered: with a whole tier, or with one of the
// resolver's refusals.
func (s Side) Answered() bool {
	switch s.Code {
	case 0:
		for line := range strings.SplitSeq(strings.TrimSuffix(s.Text, "\n"), "\n") {
			if slices.Contains(strings.Split(line, "\t"), "") {
				return false
			}
		}
		return true
	case resolverRefused, resolverBroken:
		return true
	}
	return false
}

// Compare names the first column on which the script's answer to a call and the
// core's disagree, empty where they are the same. compared is false where the
// script gave no answer. The core's side has answered: its own refusal of a
// call, whatever its code, is an answer too.
func Compare(args []string, script, core Side) (differs string, compared bool) {
	if !script.Answered() {
		return "", false
	}
	// The script's text comes through a shell substitution, which drops the
	// last newline.
	differs = Differs(args, strings.TrimSuffix(script.Text, "\n"), strings.TrimSuffix(core.Text, "\n"))
	if differs == "" && script.Code != core.Code {
		differs = Slice.Fields[0]
	}
	return differs, true
}
