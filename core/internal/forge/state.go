package forge

import "time"

// Check states as State reports them: a run that has not finished is
// Pending whatever the forge calls it, and a finished one carries the
// forge's conclusion.
const (
	CheckSuccess = "SUCCESS"
	CheckNeutral = "NEUTRAL"
	CheckSkipped = "SKIPPED"
	CheckPending = "PENDING"
)

// CheckRun is one run of a check, or one commit status, on a commit.
type CheckRun struct {
	Name string
	// Workflow names the workflow a check run belongs to; empty for a
	// commit status and for a check run no workflow made.
	Workflow string
	// Suite tells a check run's suite from the commit's other suites, by its
	// place among them from 1; zero for a commit status. Two triggers of one
	// workflow, a push and a pull request, run in two suites.
	Suite int
	// Status marks a commit status, as against a check run.
	Status bool
	State  string
	// At is when the run started, or the status was set; zero when the
	// forge did not say.
	At time.Time
}

// CommitState is one commit of a pull request as the forge has it.
type CommitState struct {
	SHA    string
	Checks []CheckRun
	// Paths are the files the commit changes against its parent, read only
	// once PathsRead says so; a merge commit's are never read.
	Paths     []string
	PathsRead bool
}

// State is a pull request's current state on the forge: what it changes, its
// commits oldest first and the checks on each. Whole is false when any part
// of it could not be read entire, and Why then says which.
type State struct {
	Pull
	// HeadRepo is the repository the head branch is in, owner/name: a
	// fork's for a fork's pull request, and empty when that is gone.
	HeadRepo string
	Paths    []string
	Commits  []CommitState
	Whole    bool
	Why      string
}
