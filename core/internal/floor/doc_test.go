package floor

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

var gatesPath = filepath.Join("..", "..", "..", "doctrine", "human-gates.md")

// REQ-A1.4: the floor is read from the list.
func TestLoadDocBindsEveryHumanGate(t *testing.T) {
	d, err := LoadDoc(gatesPath)
	if err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(gatesPath)
	if err != nil {
		t.Fatal(err)
	}
	if want, got := strings.Count(string(b), "| Human gate |"), d.count("The list"); want == 0 || got != want {
		t.Errorf("bound %d of %d Human gate rows", got, want)
	}
	if d.count("The floor") != 5 || d.count("Standing authorization") != 6 {
		t.Errorf("bound %d floor and %d standing acts", d.count("The floor"), d.count("Standing authorization"))
	}
	for _, g := range d.Gates {
		if len(g.Classes) == 0 {
			t.Errorf("%q binds no class", g.Act)
		}
	}
}

func (d *Doc) count(section string) int {
	n := 0
	for _, g := range d.Gates {
		if g.Section == section {
			n++
		}
	}
	return n
}

// REQ-A1.3: an act the matchers do not know, or a section that cannot be
// read, refuses to load.
func TestParseDocFailsClosed(t *testing.T) {
	b, err := os.ReadFile(gatesPath)
	if err != nil {
		t.Fatal(err)
	}
	good := string(b)
	for name, text := range map[string]string{
		"a new human gate row":     strings.Replace(good, "| Publishing a release |", "| Launching a rocket |", 1),
		"an unknown kind":          strings.Replace(good, "| Human gate | Irreversible arm; the release", "| Mystery | Irreversible arm; the release", 1),
		"a new floor act":          strings.Replace(good, "a base merge, or", "a base merge, a branch deletion, or", 1),
		"a new standing act":       strings.Replace(good, "every force push, the", "every force push, every tag push, the", 1),
		"no floor section":         strings.Replace(good, "## The floor", "## The ground", 1),
		"no standing section":      strings.Replace(good, "## Standing authorization", "## Other", 1),
		"no list section":          strings.Replace(good, "## The list", "## A list", 1),
		"a reworded floor list":    strings.Replace(good, "(REQ-G1.7)", "", 1),
		"a reworded standing list": strings.Replace(good, "unchanged by any class:", "whatever the class:", 1),
		"a list of policies only":  strings.ReplaceAll(good, "| Human gate |", "| Policy |"),
		"an empty document":        "",
	} {
		if text == good {
			t.Fatalf("%s: the mutation changed nothing", name)
		}
		if _, err := ParseDoc(text); err == nil {
			t.Errorf("%s loaded", name)
		}
	}
	if _, err := LoadDoc(filepath.Join(t.TempDir(), "absent.md")); err == nil {
		t.Error("an absent document loaded")
	}
}
