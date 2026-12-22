package sessions

import "github.com/inkatze/planwright/core/internal/proc"

// Fact is an answer to one question of evidence. Unknown, the zero Fact, is a
// question that could not be answered and never counts as a yes.
type Fact int

// The answers.
const (
	Unknown Fact = iota
	No
	Yes
)

// Owner is what is known of a worker's owner.
type Owner int

// The states of an owner. An owner is gone once its row is retired or its
// recorded process has exited.
const (
	OwnerUnclear Owner = iota
	OwnerLive
	OwnerGone
)

// Tree is the evidence of a worker's worktree.
type Tree struct {
	// Gone is a worktree that is no longer there.
	Gone bool
	// Clean is no uncommitted change to a tracked file, Pushed the remote
	// branch at the local head, and Free no process of the user's with its
	// working directory or an open file inside.
	Clean, Pushed, Free Fact
}

// Evidence is what is known of one worker when it is judged. How old, idle or
// slow it is, and how loaded the host is, are not evidence and have no place
// here.
type Evidence struct {
	Process proc.State
	Owner   Owner
	// Tree is nil for a worker no worktree is recorded for.
	Tree *Tree
}

// Verdict is what becomes of a worker.
type Verdict string

// The verdicts.
const (
	Dead Verdict = "dead"
	Left Verdict = "left running"
)

// Judgement is a verdict and why.
type Judgement struct {
	Verdict Verdict
	Reason  string
}

// Judge says whether the evidence proves the work dead: its process exited
// and nothing in its worktree would be lost, or its owner is gone and its
// worktree is clean, pushed and let go.
func Judge(e Evidence) Judgement {
	lost := ""
	if e.Tree != nil && !e.Tree.Gone {
		lost = e.Tree.keeps()
	}
	switch {
	case e.Process == proc.Exited && lost == "":
		return Judgement{Dead, "its recorded process has exited"}
	case e.Process == proc.Exited:
		return Judgement{Left, "its recorded process has exited, but " + lost}
	case e.Owner == OwnerGone && e.Tree != nil && !e.Tree.Gone && lost == "":
		return Judgement{Dead, "its owner is gone and nothing holds its clean, pushed worktree"}
	case e.Owner == OwnerGone && lost != "":
		return Judgement{Left, "its owner is gone, but " + lost}
	case e.Process == proc.Alive:
		return Judgement{Left, "its recorded process runs"}
	}
	return Judgement{Left, "whether its process runs is unclear"}
}

// keeps says what stands against removing the worktree, "" for nothing.
func (t *Tree) keeps() string {
	switch {
	case t.Clean == No:
		return "its worktree has uncommitted changes"
	case t.Clean != Yes:
		return "whether its worktree has uncommitted changes is unclear"
	case t.Pushed == No:
		return "its branch is not pushed"
	case t.Pushed != Yes:
		return "whether its branch is pushed is unclear"
	case t.Free == No:
		return "a process holds its worktree open"
	case t.Free != Yes:
		return "whether a process holds its worktree open is unclear"
	}
	return ""
}
