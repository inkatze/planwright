package policy

import (
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/shellparse"
)

// A command past the parsing limit matches no routine class.
func TestACommandPastTheParsingLimitMatchesNoClass(t *testing.T) {
	p := load(t, shipped(t))
	word := "x" + strings.Repeat("#x", shellparse.Limit+1)
	if name, ok := p.Match(row, bash("git status "+word[:len(word)/2])); !ok {
		t.Fatalf("a command within the limit matched %q, %v; want a class", name, ok)
	}
	if name, ok := p.Match(row, bash("git status "+word)); ok {
		t.Errorf("the routine class %s allows a command past the limit", name)
	}
}
