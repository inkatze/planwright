package recorder

import (
	"embed"

	"github.com/inkatze/planwright/core/internal/slicecode"
)

//go:embed *
var files embed.FS

// Code is the digest of this package's own files. A change to any of them but
// a test ends the window of each live-switch slice whose differences this
// package judges.
var Code = slicecode.Digest(files)
