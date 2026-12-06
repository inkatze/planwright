package clockcheck

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const fakeTest = `package demo

import (
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
)

func TestWindow(t *testing.T) {
	c := clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC))
	c.Advance(time.Hour)
	c.Set(c.Now().Add(-2 * time.Hour))
	_ = time.Unix(0, 0).Sub(c.Now())
}
`

// REQ-A1.8: a test reading the real clock, in any spelling, fails the check;
// one on the fake clock passes.
func TestARealClockReadInATestFails(t *testing.T) {
	for name, src := range map[string]string{
		"time.Now":                        "package demo\nimport (\"testing\"; \"time\")\nfunc TestX(t *testing.T) { _ = time.Now() }\n",
		"time.Since":                      "package demo\nimport (\"testing\"; \"time\")\nfunc TestX(t *testing.T) { _ = time.Since(time.Time{}) }\n",
		"time.Until":                      "package demo\nimport (\"testing\"; \"time\")\nfunc TestX(t *testing.T) { _ = time.Until(time.Time{}) }\n",
		"time.Sleep":                      "package demo\nimport (\"testing\"; \"time\")\nfunc TestX(t *testing.T) { time.Sleep(1) }\n",
		"time.After":                      "package demo\nimport (\"testing\"; \"time\")\nfunc TestX(t *testing.T) { <-time.After(1) }\n",
		"time.AfterFunc":                  "package demo\nimport (\"testing\"; \"time\")\nfunc TestX(t *testing.T) { time.AfterFunc(1, nil) }\n",
		"time.Tick":                       "package demo\nimport (\"testing\"; \"time\")\nfunc TestX(t *testing.T) { _ = time.Tick(1) }\n",
		"time.NewTimer":                   "package demo\nimport (\"testing\"; \"time\")\nfunc TestX(t *testing.T) { _ = time.NewTimer(1) }\n",
		"time.NewTicker":                  "package demo\nimport (\"testing\"; \"time\")\nfunc TestX(t *testing.T) { _ = time.NewTicker(1) }\n",
		"a value, not a call":             "package demo\nimport (\"testing\"; \"time\")\nvar now = time.Now\nfunc TestX(t *testing.T) { _ = now() }\n",
		"a renamed import":                "package demo\nimport (\"testing\"; tm \"time\")\nfunc TestX(t *testing.T) { _ = tm.Now() }\n",
		"a dot import":                    "package demo\nimport (\"testing\"; . \"time\")\nfunc TestX(t *testing.T) { _ = Now() }\n",
		"a context deadline":              "package demo\nimport (\"context\"; \"testing\")\nfunc TestX(t *testing.T) { context.WithTimeout(context.Background(), 1) }\n",
		"a context date":                  "package demo\nimport (\"context\"; \"testing\"; \"time\")\nfunc TestX(t *testing.T) { context.WithDeadline(context.Background(), time.Time{}) }\n",
		"a context deadline with a cause": "package demo\nimport (\"context\"; \"testing\")\nfunc TestX(t *testing.T) { context.WithTimeoutCause(context.Background(), 1, nil) }\n",
		"a context date with a cause":     "package demo\nimport (\"context\"; \"testing\"; \"time\")\nfunc TestX(t *testing.T) { context.WithDeadlineCause(context.Background(), time.Time{}, nil) }\n",
		"the real clock":                  "package demo\nimport (\"testing\"; \"github.com/inkatze/planwright/core/internal/clock\")\nfunc TestX(t *testing.T) { _ = clock.Real{}.Now() }\n",
	} {
		got, err := Check("demo/x_test.go", []byte(src))
		if err != nil {
			t.Errorf("%s: %v", name, err)
			continue
		}
		if len(got) != 1 {
			t.Errorf("%s: %d findings, want 1: %v", name, len(got), got)
		}
	}
	if got, err := Check("demo/x_test.go", []byte(fakeTest)); err != nil || len(got) > 0 {
		t.Errorf("a test on the fake clock: %v %v", got, err)
	}
}

// The core's own code takes the clock as its time source: only the clock
// package reads the real one, and the core's code may hand the real clock on.
func TestOnlyTheClockPackageReadsTheRealClock(t *testing.T) {
	read := "package x\nimport \"time\"\nfunc f() time.Time { return time.Now() }\n"
	if got, _ := Check("internal/store/store.go", []byte(read)); len(got) == 0 {
		t.Error("core code reading the real clock passed")
	}
	if got, err := Check("internal/clock/clock.go", []byte(read)); err != nil || len(got) > 0 {
		t.Errorf("the clock package: %v %v", got, err)
	}
	if got, _ := Check("internal/clock/clock_test.go", []byte(read)); len(got) == 0 {
		t.Error("the clock package's own test read the real clock and passed")
	}
	hand := "package main\nimport \"github.com/inkatze/planwright/core/internal/clock\"\nvar c clock.Clock = clock.Real{}\n"
	if got, err := Check("cmd/planwright/main.go", []byte(hand)); err != nil || len(got) > 0 {
		t.Errorf("code handing on the real clock: %v %v", got, err)
	}
	for name, src := range map[string]string{
		"a call":                    "package x\nimport \"github.com/inkatze/planwright/core/internal/clock\"\nvar t = clock.Real{}.Now()\n",
		"a method expression":       "package x\nimport \"github.com/inkatze/planwright/core/internal/clock\"\nvar t = clock.Real.Now(clock.Real{})\n",
		"a renamed import":          "package x\nimport c \"github.com/inkatze/planwright/core/internal/clock\"\nvar t = (c.Real{}).After(1)\n",
		"a pointer":                 "package x\nimport \"github.com/inkatze/planwright/core/internal/clock\"\nvar t = (&clock.Real{}).Now()\n",
		"new":                       "package x\nimport \"github.com/inkatze/planwright/core/internal/clock\"\nvar t = new(clock.Real).Now()\n",
		"a conversion":              "package x\nimport \"github.com/inkatze/planwright/core/internal/clock\"\nvar t = clock.Real(struct{}{}).Now()\n",
		"the interface":             "package x\nimport \"github.com/inkatze/planwright/core/internal/clock\"\nvar t = clock.Clock(clock.Real{}).Now()\n",
		"a pointer method":          "package x\nimport \"github.com/inkatze/planwright/core/internal/clock\"\nvar t = (*clock.Real).Now(&clock.Real{})\n",
		"a pointer conversion":      "package x\nimport \"github.com/inkatze/planwright/core/internal/clock\"\nvar r clock.Real\nvar t = (*clock.Real)(&r).Now()\n",
		"a parenthesized interface": "package x\nimport \"github.com/inkatze/planwright/core/internal/clock\"\nvar t = (clock.Clock)(clock.Real{}).Now()\n",
	} {
		if got, _ := Check("internal/store/x.go", []byte(src)); len(got) == 0 {
			t.Errorf("core code reading the real clock through %s passed", name)
		}
	}
	dot := "package x\nimport . \"github.com/inkatze/planwright/core/internal/clock\"\nvar t = Real{}.Now()\n"
	if got, _ := Check("internal/store/x.go", []byte(dot)); len(got) == 0 {
		t.Error("core code reading the real clock through a dot import passed")
	}
	for name, src := range map[string]string{
		"another package's Real": "package x\nimport (\"github.com/inkatze/planwright/core/internal/clock\"; o \"example.com/other\")\nvar c clock.Clock\nvar t = o.Real{}.Now()\n",
		"a Real of its own":      "package x\nimport \"github.com/inkatze/planwright/core/internal/clock\"\nvar c clock.Clock\ntype Real struct{}\nfunc (Real) Now() int { return 0 }\nvar t = Real{}.Now()\n",
	} {
		if got, err := Check("internal/store/x.go", []byte(src)); err != nil || len(got) > 0 {
			t.Errorf("%s: %v %v", name, got, err)
		}
	}
	own := "package clock\nimport \"testing\"\nfunc TestX(t *testing.T) { _ = Real{}.Now() }\n"
	if got, _ := Check("internal/clock/x_test.go", []byte(own)); len(got) == 0 {
		t.Error("the clock package's own test reading Real passed")
	}
	ownNew := "package clock\nimport \"testing\"\nfunc TestX(t *testing.T) { _ = new(Real).Now() }\n"
	if got, _ := Check("internal/clock/x_test.go", []byte(ownNew)); len(got) == 0 {
		t.Error("the clock package's own test reading new(Real) passed")
	}
}

// A file the check cannot read fails it rather than passing unread.
func TestAnUnparseableFileFails(t *testing.T) {
	if _, err := Check("x_test.go", []byte("package demo\nfunc {")); err == nil {
		t.Error("an unparseable file passed")
	}
}

// Scan reads every Go file under the root but those in testdata, vendor and
// directories named with a leading dot or underscore, and names each finding
// by its path from the root.
func TestScanSkipsTestdataVendorAndHiddenDirectories(t *testing.T) {
	root := t.TempDir()
	write := func(rel, src string) {
		p := filepath.Join(root, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(src), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	reads := "package demo\nimport (\"testing\"; \"time\")\nfunc TestX(t *testing.T) { _ = time.Now() }\n"
	write("internal/demo/demo_test.go", reads)
	write("internal/demo/testdata/x_test.go", reads)
	write("internal/demo/_skip/x_test.go", reads)
	write("internal/demo/.hidden/x_test.go", reads)
	write("vendor/example.com/x/x_test.go", reads)
	write("internal/ok/ok_test.go", fakeTest)
	got, err := Scan(root)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 1 || !strings.HasPrefix(got[0].Pos, "internal/demo/demo_test.go:") {
		t.Errorf("findings %v", got)
	}
}

// REQ-A1.8: the core's own suite reads no real clock.
func TestTheCoreReadsNoRealClock(t *testing.T) {
	root := filepath.Join("..", "..")
	// The scan must start at the module, or it passes over nothing.
	if _, err := os.Stat(filepath.Join(root, "go.mod")); err != nil {
		t.Fatalf("the scan's root is not the core module: %v", err)
	}
	got, err := Scan(root)
	if err != nil {
		t.Fatal(err)
	}
	for _, f := range got {
		t.Errorf("%s: %s", f.Pos, f.What)
	}
}
