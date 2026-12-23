package wfstep

import (
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/shellparse"
)

// A command block past the parsing limit fails its step.
func TestABlockPastTheParsingLimitFails(t *testing.T) {
	word := "x" + strings.Repeat("#x", shellparse.Limit+1)
	step := func(arg string) string { return "      - run: scripts/check.sh " + arg + "\n" }
	if got := judged(t, step(word[:len(word)/2])); len(got) != 0 {
		t.Fatalf("a block within the limit: %+v", got)
	}
	if got := judged(t, step(word)); len(got) != 1 {
		t.Errorf("a block past the limit gave %d findings, want one", len(got))
	}
}
