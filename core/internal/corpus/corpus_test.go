package corpus

import "testing"

// A row whose columns are split by whitespace other than spaces and tabs is
// malformed, refused by name rather than read past the end of the line.
func TestAReservedRowWithOtherWhitespaceIsRefused(t *testing.T) {
	l := &loader{classes: map[string]mapping{}, overrides: map[string]mapping{}, used: map[string]bool{}, labels: map[string][]label{}}
	defer func() {
		if r := recover(); r != nil {
			t.Errorf("the loader panicked: %v", r)
		}
	}()
	if err := l.reserved("a\vb\vc\vd\ve\vf\vg\vh\vi\vj\vk"); err == nil {
		t.Error("a row split by vertical tabs was read")
	}
}
