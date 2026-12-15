package call

import "testing"

// The list and the membership test are one set: a type is known exactly when
// it is listed, and a caller's edit to its copy changes neither.
func TestTypesAreTheKnownTypes(t *testing.T) {
	listed := Types()
	if len(listed) == 0 {
		t.Fatal("no session type is listed")
	}
	for _, typ := range listed {
		if !KnownType(typ) {
			t.Errorf("%q is listed and not known", typ)
		}
	}
	for _, typ := range []string{"", "robot", "Tower"} {
		if KnownType(typ) {
			t.Errorf("%q is known", typ)
		}
	}
	first := listed[0]
	listed[0] = "robot"
	if KnownType("robot") || !KnownType(first) || Types()[0] != first {
		t.Error("a caller's copy changed the list")
	}
}
