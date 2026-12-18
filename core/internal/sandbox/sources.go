package sandbox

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
var committedSources string

// SourceKind is what kind of credential source a catalog line names.
type SourceKind string

// The kinds of forge credential source.
const (
	File   SourceKind = "file"
	Socket SourceKind = "socket"
	Env    SourceKind = "env"
)

// Source is one forge credential source.
type Source struct {
	Kind  SourceKind
	Value string
}

// rendered is the source as the profile names it: a path under home, or a
// variable's name.
func (s Source) rendered(home string) string {
	if s.Kind == Env {
		return s.Value
	}
	return filepath.Join(home, strings.TrimPrefix(s.Value, "~/"))
}

// movers are the variables that move a forge credential directory: each of
// the first two names the directory, and XDG_CONFIG_HOME moves every source
// under ~/.config.
var movers = []string{"GH_CONFIG_DIR", "GLAB_CONFIG_DIR", "XDG_CONFIG_HOME"}

// CredentialFiles is every credential file and socket a launch hides: the
// catalog's under home, and wherever env, the launch's values of the
// variables that move one, moved them.
func CredentialFiles(home string, env map[string]string) ([]string, error) {
	sources := Sources()
	var out []string
	add := func(p string) {
		if !slices.Contains(out, p) {
			out = append(out, p)
		}
	}
	for _, src := range sources {
		if src.Kind != Env {
			add(src.rendered(home))
		}
	}
	for _, k := range slices.Sorted(maps.Keys(env)) {
		v := env[k]
		switch {
		case !slices.Contains(movers, k):
			return nil, fmt.Errorf("sandbox: %s does not move a forge credential directory", k)
		case !plain(v) || v == "/":
			return nil, fmt.Errorf("sandbox: %s=%q is not a plain absolute directory below the root", k, v)
		case k != "XDG_CONFIG_HOME":
			add(v)
			continue
		}
		for _, src := range sources {
			if rest, ok := strings.CutPrefix(src.Value, "~/.config/"); ok && src.Kind != Env {
				add(filepath.Join(v, rest))
			}
		}
	}
	return out, nil
}

var (
	homePath = regexp.MustCompile(`^~/[A-Za-z0-9._/-]+$`)
	varName  = regexp.MustCompile(`^[A-Z_][A-Z0-9_]*$`)
)

func parseSources(text string) ([]Source, error) {
	var out []Source
	for i, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		kind, value, ok := strings.Cut(line, "\t")
		bad := !ok || strings.Contains(value, "\t")
		switch SourceKind(kind) {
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
		out = append(out, Source{SourceKind(kind), value})
	}
	return out, nil
}

// Sources returns the committed catalog of forge credential sources.
func Sources() []Source {
	s, err := parseSources(committedSources)
	if err != nil {
		panic("sandbox: the committed credential sources do not parse: " + err.Error())
	}
	return s
}
