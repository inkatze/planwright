package questioncommands

import (
	"errors"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/shellparse"
)

// A question holding a span past the parsing limit is one whose commands
// cannot be worked out, never one that holds no command.
func TestASpanPastTheParsingLimitIsNoAnswer(t *testing.T) {
	word := "x" + strings.Repeat("#x", shellparse.Limit+1)
	if got, err := Commands(asked(t, "May I run `echo "+word[:len(word)/2]+"`?")); err != nil || len(got) != 1 {
		t.Fatalf("a span within the limit gave %d commands, %v", len(got), err)
	}
	if got, err := Commands(asked(t, "May I run `echo "+word+"`?")); !errors.Is(err, shellparse.ErrLimit) || got != nil {
		t.Errorf("a span past the limit gave %d commands, %v; want the limit's error", len(got), err)
	}
}
