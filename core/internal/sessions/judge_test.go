package sessions

import (
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/proc"
)

func tree(clean, pushed, free Fact) *Tree { return &Tree{Clean: clean, Pushed: pushed, Free: free} }

// REQ-F1.5: work is dead only on positive evidence. Age and load are not
// inputs at all, and an answer that could not be had is never a yes.
func TestWorkIsDeadOnlyOnProof(t *testing.T) {
	ok := tree(Yes, Yes, Yes)
	for name, c := range map[string]struct {
		ev   Evidence
		want Verdict
		why  string
	}{
		"exited, pushed":                      {Evidence{Process: proc.Exited, Owner: OwnerLive, Tree: ok}, Dead, "exited"},
		"exited, no worktree":                 {Evidence{Process: proc.Exited, Owner: OwnerUnclear}, Dead, "exited"},
		"exited, worktree already gone":       {Evidence{Process: proc.Exited, Owner: OwnerLive, Tree: &Tree{Gone: true}}, Dead, "exited"},
		"exited, not pushed":                  {Evidence{Process: proc.Exited, Owner: OwnerLive, Tree: tree(Yes, No, Yes)}, Left, "not pushed"},
		"exited, changes":                     {Evidence{Process: proc.Exited, Owner: OwnerLive, Tree: tree(No, Yes, Yes)}, Left, "uncommitted"},
		"exited, held open":                   {Evidence{Process: proc.Exited, Owner: OwnerLive, Tree: tree(Yes, Yes, No)}, Dead, "exited"},
		"exited, push unclear":                {Evidence{Process: proc.Exited, Owner: OwnerLive, Tree: tree(Yes, Unknown, Yes)}, Left, "pushed"},
		"alive, owner live":                   {Evidence{Process: proc.Alive, Owner: OwnerLive, Tree: ok}, Left, "runs"},
		"alive, owner unclear":                {Evidence{Process: proc.Alive, Owner: OwnerUnclear, Tree: ok}, Left, "runs"},
		"alive, owner gone, tree let go":      {Evidence{Process: proc.Alive, Owner: OwnerGone, Tree: ok}, Dead, "owner"},
		"alive, owner gone, in its tree":      {Evidence{Process: proc.Alive, Owner: OwnerGone, Tree: tree(Yes, Yes, No)}, Left, "holds"},
		"alive, owner gone, no worktree":      {Evidence{Process: proc.Alive, Owner: OwnerGone}, Left, "runs"},
		"unclear, owner gone, tree let go":    {Evidence{Process: proc.Unclear, Owner: OwnerGone, Tree: ok}, Dead, "owner"},
		"unclear, owner gone, holder unclear": {Evidence{Process: proc.Unclear, Owner: OwnerGone, Tree: tree(Yes, Yes, Unknown)}, Left, "holds"},
		"unclear, owner gone, worktree gone":  {Evidence{Process: proc.Unclear, Owner: OwnerGone, Tree: &Tree{Gone: true}}, Left, "unclear"},
		"unclear, owner live":                 {Evidence{Process: proc.Unclear, Owner: OwnerLive, Tree: ok}, Left, "unclear"},
		"nothing known":                       {Evidence{}, Left, "unclear"},
	} {
		got := Judge(c.ev)
		if got.Verdict != c.want || !strings.Contains(got.Reason, c.why) {
			t.Errorf("%s: %s (%s), want %s (%s)", name, got.Verdict, got.Reason, c.want, c.why)
		}
	}
}
