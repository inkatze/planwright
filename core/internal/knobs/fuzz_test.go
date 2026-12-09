package knobs

import (
	"path/filepath"
	"strings"
	"testing"
)

// FuzzParseDuration holds every duration the reader accepts to the
// resolver's form and to a positive, representable length.
func FuzzParseDuration(f *testing.F) {
	for _, s := range []string{"0", "1", "90s", "1.5h", "250ms", "7d", "0.000001ms", "1e3", "-1s", "01s", "9999999999d"} {
		f.Add(s)
	}
	f.Fuzz(func(t *testing.T, v string) {
		d, err := ParseDuration(v)
		if err != nil {
			return
		}
		if d <= 0 {
			t.Fatalf("%q read as %v", v, d)
		}
		if !durationShape.MatchString(v) {
			t.Fatalf("%q is not in the resolver's form but read as %v", v, d)
		}
	})
}

// FuzzPersonalLayer holds the overlay path found from an install path to the
// plugin data layout, under the same directory the install sits in.
func FuzzPersonalLayer(f *testing.F) {
	for _, s := range []string{
		"/home/u/.claude/plugins/cache/m/planwright/0.1.0/bin/planwright",
		"/plugins/cache/m/planwright/1/x", "plugins/cache/m/planwright/1/x", "/usr/local/bin/planwright", "plugins/cache//planwright/1/x",
		"/a/plugins/cache/m/planwright/1/plugins/cache/n/planwright/2/x", "",
	} {
		f.Add(s)
	}
	f.Fuzz(func(t *testing.T, exe string) {
		layer, ok := personalLayer(exe)
		if !ok {
			if layer != "" {
				t.Fatalf("%q names no layer but returned %q", exe, layer)
			}
			return
		}
		if filepath.Base(layer) != "overlay" || !strings.HasPrefix(filepath.Base(filepath.Dir(layer)), "planwright-") {
			t.Fatalf("%q led to %q", exe, layer)
		}
		if filepath.IsAbs(exe) != filepath.IsAbs(layer) {
			t.Fatalf("%q led to %q, which changed whether the path is absolute", exe, layer)
		}
	})
}
