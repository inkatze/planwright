// Package sessions is the core's session path: the rules the event gate, the
// worker registry and the collection of dead work decide by, and what acts
// on them.
//
// While its live switch is off the shell scripts decide, and this package
// watches: it answers beside them, records where the two differ, keeps a
// shadow copy of the registry no other reader sees, and logs what it would
// collect. It ends nothing, removes nothing and raises nothing.
package sessions

import (
	"embed"

	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/slicecode"
)

//go:embed *
var files embed.FS

// Code is the digest of this package's own files. A change to any of them but
// a test is a changed session path, which goes back to its trial.
var Code = slicecode.Digest(files)

// What the trial compares with the shell scripts: the exit code of a call and
// the state it leaves behind.
const (
	FieldExit  = "exit"
	FieldState = "state"
)

// Slice is the session path's live switch: off when merged.
var Slice = liveswitch.Slice{
	Name:      "session-path",
	GoLive:    "10.1",
	Kind:      liveswitch.Replaces,
	Fields:    []string{FieldExit, FieldState},
	WindowKey: liveswitch.WindowAfterEngine,
	Package:   "core/internal/sessions",
	Code:      Code,
}
