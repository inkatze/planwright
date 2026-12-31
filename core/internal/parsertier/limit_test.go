package parsertier

import (
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/shellparse"
)

// A command, or a command string another command runs, past the parsing limit
// is asked about.
func TestACommandPastTheParsingLimitAsks(t *testing.T) {
	word := "x" + strings.Repeat("#x", shellparse.Limit+1)
	if v := judge(t, "echo "+word[:len(word)/2]); outcome(v) != engine.Allow {
		t.Fatalf("a command within the limit: %+v, want it allowed", v)
	}
	if v := judge(t, "echo "+word); outcome(v) != engine.Ask || !strings.Contains(v.Reason, "parsing limit") {
		t.Errorf("a command past the limit: %+v, want an ask", v)
	}
	if v := inString("echo " + word); outcome(v) != engine.Ask || !strings.Contains(v.Reason, "parsing limit") {
		t.Errorf("a command string past the limit: %+v, want an ask", v)
	}
}
