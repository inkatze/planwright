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

// A tower entry row of the harness act is a profile-floor deny the harness's
// rule holds alone, so it is no floor fixture; any other act with no mapping,
// and a harness spelling row, are still refused.
func TestATowerHarnessEntryIsNoFixture(t *testing.T) {
	l := &loader{classes: map[string]mapping{}, overrides: map[string]mapping{}, used: map[string]bool{}, labels: map[string][]label{}}
	if err := l.tower("entry\tRead(~/.netrc)\tharness\t~/.netrc"); err != nil || len(l.out) != 0 {
		t.Errorf("a harness entry row: %v, %d fixtures", err, len(l.out))
	}
	for _, row := range []string{
		"entry\tBash(git push -d *)\tharnes\tgit push -d origin topic",
		"spelling\tharness\tform\tgit push -d origin topic",
	} {
		if err := l.tower(row); err == nil {
			t.Errorf("the row %q was read", row)
		}
	}
}
