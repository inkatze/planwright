// Package credsrc is the one catalog of forge credential sources: the sandbox
// profile hides each, the parser tier asks before a read reaches one, and the
// floor judges a path by their names.
package credsrc

import (
	_ "embed"
	"fmt"
	"maps"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

//go:embed credentials.tsv
var committed string

// Kind is what kind of credential source a catalog line names.
type Kind string

// The kinds of forge credential source.
const (
	File   Kind = "file"
	Socket Kind = "socket"
	Env    Kind = "env"
)

// Source is one forge credential source.
type Source struct {
	Kind  Kind
	Value string
}

// Rendered is the source as a profile names it: a path under home, or a
// variable's name.
func (s Source) Rendered(home string) string {
	if s.Kind == Env {
		return s.Value
	}
	return filepath.Join(home, strings.TrimPrefix(s.Value, "~/"))
}

var (
	homePath  = regexp.MustCompile(`^~/[A-Za-z0-9._/-]+$`)
	varName   = regexp.MustCompile(`^[A-Z_][A-Z0-9_]*$`)
	plainPath = regexp.MustCompile(`^/[^*?\[\]{}~$\x00-\x1f\x7f]*$`)
)

// Parse reads a catalog: one `<kind><TAB><source>` a line.
func Parse(text string) ([]Source, error) {
	var out []Source
	for i, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		kind, value, ok := strings.Cut(line, "\t")
		bad := !ok || strings.Contains(value, "\t")
		switch Kind(kind) {
		case File, Socket:
			rest := strings.TrimPrefix(value, "~/")
			bad = bad || !homePath.MatchString(value) || strings.Contains(value, "..") ||
				filepath.IsAbs(rest) || filepath.Clean(rest) != rest
		case Env:
			bad = bad || !varName.MatchString(value)
		default:
			bad = true
		}
		if bad {
			return nil, fmt.Errorf("credential source line %d is not a kind and a home path or variable", i+1)
		}
		out = append(out, Source{Kind(kind), value})
	}
	return out, nil
}

// Sources returns the committed catalog.
func Sources() []Source {
	s, err := Parse(committed)
	if err != nil {
		panic("credsrc: the committed credential sources do not parse: " + err.Error())
	}
	return s
}

// mover is how a variable moves a credential source: every source under
// reroot to the directory it names, or the one source at the path it names
// (joined with file, where the source is a file inside that directory).
type mover struct{ reroot, file string }

var movers = map[string]mover{
	"GH_CONFIG_DIR": {}, "GLAB_CONFIG_DIR": {}, "HUB_CONFIG": {}, "GCM_PLAINTEXT_STORE_PATH": {},
	"DOCKER_CONFIG":   {file: "config.json"},
	"XDG_CONFIG_HOME": {reroot: "~/.config/"},
	"XDG_CACHE_HOME":  {reroot: "~/.cache/"},
}

// Movers lists the variables that move a credential source, sorted.
func Movers() []string { return slices.Sorted(maps.Keys(movers)) }

// Files is every credential file and socket a launch hides: the catalog's
// under home, and wherever env, the launch's values of the variables that
// move one, moved them.
func Files(home string, env map[string]string) ([]string, error) {
	sources := Sources()
	var out []string
	add := func(p string) {
		if !slices.Contains(out, p) {
			out = append(out, p)
		}
	}
	for _, src := range sources {
		if src.Kind != Env {
			add(src.Rendered(home))
		}
	}
	for _, k := range slices.Sorted(maps.Keys(env)) {
		v := env[k]
		m, known := movers[k]
		switch {
		case !known:
			return nil, fmt.Errorf("credsrc: %s does not move a forge credential source", k)
		case !plainPath.MatchString(v) || filepath.Clean(v) != v || v == "/":
			return nil, fmt.Errorf("credsrc: %s=%q is not a plain absolute path below the root", k, v)
		case m.reroot == "":
			add(filepath.Join(v, m.file))
			continue
		}
		for _, src := range sources {
			if rest, ok := strings.CutPrefix(src.Value, m.reroot); ok && src.Kind != Env {
				add(filepath.Join(v, rest))
			}
		}
	}
	return out, nil
}

// Names is each file and socket source's path below the home, as lowercase
// segments: what a path names a source by wherever the home is.
func Names() [][]string {
	var out [][]string
	for _, src := range Sources() {
		if src.Kind != Env {
			out = append(out, strings.Split(strings.ToLower(strings.TrimPrefix(src.Value, "~/")), "/"))
		}
	}
	return out
}
