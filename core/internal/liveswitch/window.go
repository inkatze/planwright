package liveswitch

import (
	"context"
	"fmt"
	"maps"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"

	"github.com/inkatze/planwright/core/internal/store"
)

// longDigest is a whole digest, which a line shows by its start.
var longDigest = regexp.MustCompile(`(sha256:[0-9a-f]{12})[0-9a-f]{52}`)

// plain is s as one line with nothing in it that does not print.
func plain(s string) string { return printing(strings.Join(strings.Fields(s), " ")) }

// printing is s without what does not print, its spaces kept.
func printing(s string) string {
	return strings.Map(func(r rune) rune {
		if !unicode.IsPrint(r) {
			return -1
		}
		return r
	}, s)
}

func short(s string) string { return longDigest.ReplaceAllString(s, "$1") }

// describe says a window's dates, what it counted and the digests it was
// opened under.
func describe(w store.Window) string {
	var b strings.Builder
	b.WriteString("opened " + w.Opened.Format(time.RFC3339))
	if !w.Ended.IsZero() {
		b.WriteString(", ended " + w.Ended.Format(time.RFC3339))
	}
	var inputs int64
	differ, apart := map[string]int64{}, map[string]int64{}
	for _, t := range w.Tallies {
		inputs += t.Seen
		switch {
		case t.Differs != "":
			differ[t.Differs] += t.Seen
		case t.Uncounted != "":
			apart[t.Uncounted] += t.Seen
		}
	}
	plural := "s"
	if inputs == 1 {
		plural = ""
	}
	fmt.Fprintf(&b, ": %d input%s, ", inputs, plural)
	if len(differ) == 0 {
		b.WriteString("clean")
	} else {
		b.WriteString("unclean (" + counts(differ) + ")")
	}
	if len(apart) > 0 {
		b.WriteString(", uncounted (" + counts(apart) + ")")
	}
	b.WriteString(", check " + orNone(short(w.Version)))
	if w.Judging != "" {
		b.WriteString(", judged by " + short(w.Judging))
	}
	return b.String()
}

func orNone(s string) string {
	if s == "" {
		return "none"
	}
	return s
}

func counts(n map[string]int64) string {
	var parts []string
	for _, k := range slices.Sorted(maps.Keys(n)) {
		parts = append(parts, fmt.Sprintf("%s %d", k, n[k]))
	}
	return strings.Join(parts, ", ")
}

// Checks are what the slice's shadow record is judged by with rules, the
// digest of the rules it reads: its version, and the packages outside its own
// that judge its differences, "" for none.
func (s Slice) Checks(rules string) (version, judging string) { return s.version(rules), s.judging() }

// Report says where the slice's switch and its trial stand: the state, the
// present window with what it counted, its unread share and its sample, each
// window ended since the switch was last on everywhere, and every excused
// difference logged for the slice that says what it held. It changes nothing.
func (m *Mechanism) Report(ctx context.Context, slice string) (string, error) {
	s, err := m.slice(slice)
	if err != nil {
		return "", err
	}
	sw, err := m.st.ReadSwitch(ctx, s.Name)
	if err != nil {
		return "", err
	}
	var b strings.Builder
	state := sw.State
	switch {
	case s.Hold != "":
		state = store.SwitchOff + ", " + s.held()
	case sw.Held:
		state += ", turned off by the operator"
	case sw.State == store.SwitchProgram:
		state = "on for program " + s.Program + " only"
	}
	fmt.Fprintf(&b, "%s: %s\n", s.Name, state)
	if sw.Window == nil {
		b.WriteString("window: none open\n")
	} else {
		fmt.Fprintf(&b, "window: %s\n", describe(*sw.Window))
		if s.Unread {
			fmt.Fprintf(&b, "%s\n", shareOf(sw.Window))
			fmt.Fprintf(&b, "sample: %s\n", sampled(sw.Window))
		}
	}
	for _, w := range sw.Ended {
		fmt.Fprintf(&b, "earlier window: %s\n", describe(w))
	}
	excused, err := m.st.ExcusedBy(ctx, s.Name)
	if err != nil {
		return "", err
	}
	for _, e := range excused {
		if e.Detail != "" {
			fmt.Fprintf(&b, "%s, %s: %s\n", printing(e.Uncounted), printing(e.At), printing(e.Detail))
		}
	}
	return b.String(), nil
}

// sampled says what became of the window's drawn calls.
func sampled(w *store.Window) string {
	d := w.Draw
	if d == nil {
		return "not drawn"
	}
	verdicts := map[string]int64{}
	for _, c := range d.Calls {
		word := c.Verdict
		if word == "" {
			word = "unread by its reviewer"
		}
		if c.Ruling != "" {
			word += ", ruled " + c.Ruling
		}
		verdicts[word]++
	}
	out := fmt.Sprintf("%d drawn %s (%s)", len(d.Calls), d.At.Format(time.RFC3339), counts(verdicts))
	if d.Reviewed.IsZero() {
		return out + ", not reviewed"
	}
	// The name comes from the reviewing session's environment.
	name := strings.Trim(strconv.QuoteToASCII(d.Reviewer), `"`)
	return out + ", reviewed " + d.Reviewed.Format(time.RFC3339) + " by session " + name
}

// endedWindows says each window ended since the switch was last on everywhere, to follow
// what is said of the present one.
func endedWindows(ended []store.Window) string {
	var b strings.Builder
	for _, w := range ended {
		b.WriteString("; an earlier window " + describe(w))
	}
	return b.String()
}

// uncounted says what a closing window left out of its differences, and for a
// slice that leaves unread calls out the share they made.
func uncounted(s Slice, w *store.Window) string {
	apart := map[string]int64{}
	for _, t := range w.Tallies {
		if t.Uncounted != "" {
			apart[t.Uncounted] += t.Seen
		}
	}
	out := ""
	if len(apart) > 0 {
		out = "; uncounted: " + counts(apart)
	}
	if s.Unread {
		out += "; " + shareOf(w).String()
	}
	return out
}

// share is the unread calls among the shell calls a window's slice allowed,
// by session type: as they stood at the draw, once the sample is drawn.
type share struct{ unread, shell map[string]int64 }

func shareOf(w *store.Window) share {
	if w.Draw != nil {
		return share{w.Draw.Unread, w.Draw.Shell}
	}
	return share{w.Unread(), w.Shell}
}

func total(n map[string]int64) int64 {
	var sum int64
	for _, v := range n {
		sum += v
	}
	return sum
}

// over reports whether more than limit in 100 are unread.
func (s share) over(limit int) bool { return total(s.unread)*100 > int64(limit)*total(s.shell) }

func (s share) String() string {
	types := map[string]bool{}
	for _, n := range []map[string]int64{s.unread, s.shell} {
		for typ := range n {
			types[typ] = true
		}
	}
	out := fmt.Sprintf("unread share %d of %d allowed shell calls", total(s.unread), total(s.shell))
	if len(types) == 0 {
		return out
	}
	var by []string
	for _, typ := range slices.Sorted(maps.Keys(types)) {
		by = append(by, fmt.Sprintf("%s %d of %d", typ, s.unread[typ], s.shell[typ]))
	}
	return out + " (" + strings.Join(by, ", ") + ")"
}

// changes names each digest that is not the one the window held.
func changes(w store.Window, version, judging string) []string {
	var out []string
	add := func(was, is string, name func(string) string) {
		old, now := digests(was), digests(is)
		both := maps.Clone(old)
		maps.Copy(both, now)
		for _, k := range slices.Sorted(maps.Keys(both)) {
			if old[k] != now[k] {
				out = append(out, fmt.Sprintf("%s (%s to %s)", name(k), orNone(short(old[k])), orNone(short(now[k]))))
			}
		}
	}
	add(w.Version, version, func(k string) string {
		if k == "code" {
			return "its own code"
		}
		return "its " + k
	})
	add(w.Judging, judging, func(k string) string { return "the judging package " + k })
	return out
}

// digests reads a list of digests, each after its name.
func digests(list string) map[string]string {
	out := map[string]string{}
	for part := range strings.SplitSeq(list, "; ") {
		if name, digest, ok := strings.Cut(part, " "); ok {
			out[name] = digest
		}
	}
	return out
}
