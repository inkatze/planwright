package corpus

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// seedLines adds every line of the data files the corpus reads.
func seedLines(f *testing.F, texts ...string) {
	f.Helper()
	for _, text := range texts {
		for line := range strings.SplitSeq(text, "\n") {
			f.Add(line)
		}
	}
}

// fixtureFiles reads the guard corpora the loader reads.
func fixtureFiles(f *testing.F) []string {
	f.Helper()
	var out []string
	for _, name := range []string{"reserved-control-spellings", "tower-deny-acts.tsv", "worker-guard-corpus.tsv", "mission-control-guard-acts.tsv"} {
		b, err := os.ReadFile(filepath.Join("..", "..", "..", "tests", "fixtures", name))
		if err != nil {
			f.Fatal(err)
		}
		out = append(out, string(b))
	}
	return out
}

// FuzzTable holds the mapping tables to whole rows: every key it keeps came
// from a row with all four columns and a reason.
func FuzzTable(f *testing.F) {
	f.Add(actClasses)
	f.Add(rowOverrides)
	f.Add("a\tb\tc\td\na\tb\tc\td")
	f.Fuzz(func(t *testing.T, text string) {
		m, err := table(text)
		if err != nil {
			return
		}
		for k, row := range m {
			if row.classes == "" || !strings.Contains(k, "\x00") {
				t.Fatalf("%q kept key %q with classes %q", text, k, row.classes)
			}
		}
		rows := 0
		for line := range strings.SplitSeq(text, "\n") {
			if strings.TrimSpace(line) == "" || strings.HasPrefix(line, "#") {
				continue
			}
			if cols := strings.Split(line, "\t"); len(cols) != 4 || strings.TrimSpace(cols[3]) == "" {
				t.Fatalf("%q accepted the row %q, which lacks four columns or a reason", text, line)
			}
			rows++
		}
		if len(m) != rows {
			t.Fatalf("%q kept %d of its %d rows", text, len(m), rows)
		}
	})
}

// FuzzLabels holds every label to an agreeing place, verdict and classes.
func FuzzLabels(f *testing.F) {
	f.Add(placementsData)
	seedLines(f, placementsData)
	f.Fuzz(func(t *testing.T, text string) {
		m, err := labels(text)
		if err != nil {
			return
		}
		for _, ls := range m {
			for _, lb := range ls {
				switch lb.place {
				case PlacedIn:
					if (lb.verdict != "deny" && lb.verdict != "ask") || lb.classes == notFloor {
						t.Fatalf("%q: placed-in label %+v", text, lb)
					}
				case "out", Open, Dropped:
					if lb.verdict != notFloor || lb.classes != notFloor {
						t.Fatalf("%q: left-out label %+v", text, lb)
					}
				default:
					t.Fatalf("%q: label placed %q", text, lb.place)
				}
			}
		}
	})
}

// FuzzRequired holds every required call to readable JSON input, and each to
// a refusal verdict and at least one class, or, dropped from the set, to a
// reason and neither.
func FuzzRequired(f *testing.F) {
	f.Add(requiredData)
	seedLines(f, requiredData)
	f.Fuzz(func(t *testing.T, text string) {
		fs, err := required(text)
		if err != nil {
			return
		}
		for _, x := range fs {
			if !json.Valid(x.Call.Input) {
				t.Fatalf("%q: fixture %+v", text, x)
			}
			if x.Place == Dropped {
				if x.Verdict != "" || len(x.Classes) != 0 || strings.TrimSpace(x.Reason) == "" {
					t.Fatalf("%q: dropped fixture %+v", text, x)
				}
				continue
			}
			if x.Place != PlacedIn || (x.Verdict != "deny" && x.Verdict != "ask") || len(x.Classes) == 0 {
				t.Fatalf("%q: fixture %+v", text, x)
			}
		}
	})
}

// FuzzCorpusRows feeds one line to every corpus reader: none panics, and a
// row it keeps is a fixture with readable input.
func FuzzCorpusRows(f *testing.F) {
	seedLines(f, fixtureFiles(f)...)
	classes, err := table(actClasses)
	if err != nil {
		f.Fatal(err)
	}
	overrides, err := table(rowOverrides)
	if err != nil {
		f.Fatal(err)
	}
	ls, err := labels(placementsData)
	if err != nil {
		f.Fatal(err)
	}
	f.Fuzz(func(t *testing.T, line string) {
		// A row marks the label it takes, so each input gets its own copies.
		l := &loader{classes: classes, overrides: overrides, used: map[string]bool{}, labels: map[string][]label{}}
		for k, v := range ls {
			l.labels[k] = slices.Clone(v)
		}
		for _, read := range []func(string) error{l.reserved, l.tower, l.worker, l.missionControl} {
			if read(line) != nil {
				continue
			}
			for _, x := range l.out {
				if !json.Valid(x.Call.Input) || x.Call.Tool == "" {
					t.Fatalf("%q: fixture %+v", line, x)
				}
			}
		}
	})
}
