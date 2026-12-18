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

// A tower harness row is a profile-floor deny the harness's own rule holds,
// left out of the floor fixtures by a label naming it; a harness row with no
// label, and an act with no mapping, are refused.
func TestATowerHarnessRowIsLeftOutByName(t *testing.T) {
	classes, err := table(actClasses)
	if err != nil {
		t.Fatal(err)
	}
	if m, ok := classes["tower\x00harness"]; !ok || m.classes != notFloor {
		t.Fatalf("the tower harness act maps to %+v, %v, not to no floor class", m, ok)
	}
	labelled := map[string][]label{
		labelKey("tower", "harness", "tower", notFloor, "~/.netrc"): {{place: "out", verdict: notFloor, classes: notFloor, note: "held by the harness"}},
	}
	l := &loader{classes: classes, overrides: map[string]mapping{}, used: map[string]bool{}, labels: labelled}
	if err := l.tower("entry\tRead(~/.netrc)\tharness\t~/.netrc"); err != nil || len(l.out) != 0 {
		t.Errorf("a labelled harness row: %v, %d fixtures", err, len(l.out))
	}
	for _, row := range []string{
		"entry\tRead(~/.ssh/**)\tharness\t~/.ssh/id_ed25519",
		"entry\tBash(git push -d *)\tharnes\tgit push -d origin topic",
	} {
		if err := l.tower(row); err == nil {
			t.Errorf("the row %q was read", row)
		}
	}
}
