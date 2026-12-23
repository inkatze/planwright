package service

import (
	"embed"

	"github.com/inkatze/planwright/core/internal/slicecode"
)

//go:embed *
var files embed.FS

// Code is the digest of this package's own files. A change to any of them but
// a test is a changed service mode, which goes back to its trial.
var Code = slicecode.Digest(files)
