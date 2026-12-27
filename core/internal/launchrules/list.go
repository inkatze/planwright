package launchrules

import (
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

// ListLimit is the largest goals list read, in bytes.
const ListLimit = 64 << 10

var (
	goalName  = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,63}$`)
	repoShape = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}$`)
)

// Spec is a spec in its repository, owner/name.
type Spec struct{ Repo, Name string }

// Goal is one goal of the operator's and the specs that serve it.
type Goal struct {
	Name  string
	Specs []Spec
}

// List is the operator's goals, in the file's order.
type List struct{ Goals []Goal }

// ParseList reads a goals list: one goal a line, its name and then each spec
// that serves it as owner/name:spec. A blank line and one opening with # are
// passed over. A line that is anything else leaves no list, never a shorter
// one.
func ParseList(b []byte) (List, error) {
	if len(b) > ListLimit {
		return List{}, fmt.Errorf("it is over %d bytes", ListLimit)
	}
	if !utf8.Valid(b) {
		return List{}, errors.New("it is not UTF-8 text")
	}
	var l List
	n := 0
	for line := range strings.Lines(string(b)) {
		n++
		line = strings.TrimSuffix(line, "\n")
		if strings.ContainsFunc(line, func(r rune) bool { return r != '\t' && unicode.IsControl(r) }) {
			return List{}, fmt.Errorf("line %d holds a control character", n)
		}
		words := strings.Fields(line)
		if len(words) == 0 || strings.HasPrefix(words[0], "#") {
			continue
		}
		g := Goal{Name: words[0]}
		if !goalName.MatchString(g.Name) {
			return List{}, fmt.Errorf("line %d opens with no goal's name", n)
		}
		if slices.Contains(l.Names(), g.Name) {
			return List{}, fmt.Errorf("line %d names a goal that stands above it", n)
		}
		for _, w := range words[1:] {
			repo, spec, _ := strings.Cut(w, ":")
			if !repoShape.MatchString(repo) || strings.HasSuffix(repo, "/..") || strings.HasSuffix(repo, "/.") || !goalName.MatchString(spec) {
				return List{}, fmt.Errorf("line %d names a spec that is not owner/name:spec", n)
			}
			g.Specs = append(g.Specs, Spec{Repo: repo, Name: spec})
		}
		l.Goals = append(l.Goals, g)
	}
	return l, nil
}

// Names are the goals' names.
func (l List) Names() []string {
	names := make([]string, 0, len(l.Goals))
	for _, g := range l.Goals {
		names = append(names, g.Name)
	}
	return names
}

// Serving is the first goal a spec of a repository is listed under.
func (l List) Serving(repo, spec string) (string, bool) {
	for _, g := range l.Goals {
		if slices.ContainsFunc(g.Specs, func(s Spec) bool { return s.Name == spec && strings.EqualFold(s.Repo, repo) }) {
			return g.Name, true
		}
	}
	return "", false
}

func (l List) said() string {
	if len(l.Goals) == 0 {
		return "the list holds no goals"
	}
	return "goals on the list: " + strings.Join(l.Names(), ", ")
}
