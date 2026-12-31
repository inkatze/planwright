// Package slicecode digests the code a live switch's trial is keyed on: the
// files of a slice's own package, or of one that judges its differences, which
// that package embeds, so every build of one source tree carries one digest and
// nothing is kept by hand.
package slicecode

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io/fs"
	"strings"
)

// Digest is the digest of every file directly in files but the _test.go ones:
// each one's name and bytes, in name order. It is "" when a file cannot be
// read, which the live switch refuses to record.
func Digest(files fs.FS) string {
	entries, err := fs.ReadDir(files, ".")
	if err != nil {
		return ""
	}
	sum := sha256.New()
	for _, e := range entries {
		if e.IsDir() || strings.HasSuffix(e.Name(), "_test.go") {
			continue
		}
		b, err := fs.ReadFile(files, e.Name())
		if err != nil {
			return ""
		}
		// The length keeps one file's bytes from reading as the next file.
		fmt.Fprintf(sum, "%s\x00%d\x00", e.Name(), len(b))
		sum.Write(b)
	}
	return "sha256:" + hex.EncodeToString(sum.Sum(nil))
}
