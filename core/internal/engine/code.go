package engine

import (
	"embed"

	"github.com/inkatze/planwright/core/internal/slicecode"
)

//go:embed *
var files embed.FS

// Code is the digest of this package's own files. A change to any of them but
// a test is a changed engine, which goes back to its trial. The packages it
// decides through, the floor's and the routine classes' among them, are not
// counted.
var Code = slicecode.Digest(files)
