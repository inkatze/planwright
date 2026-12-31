package ledger

import (
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/inkatze/planwright/core/internal/store"
)

// excerpt is how much of a request's words a list line holds.
const excerpt = 120

// List is a program's open requests as a wake carries them: how many, then a
// line each, oldest first, no more than most, and how many wait beside the
// store for it to take them. With no line allowed it is the count alone.
func List(open []store.OpenRequest, aside, most int) string {
	var b strings.Builder
	fmt.Fprintf(&b, "%d open", len(open))
	if aside > 0 {
		fmt.Fprintf(&b, ", %d more not in the store yet", aside)
	}
	b.WriteByte('\n')
	if most == 0 {
		return b.String()
	}
	for i, r := range open {
		if i == most {
			fmt.Fprintf(&b, "and %d more\n", len(open)-i)
			break
		}
		who := "the operator"
		if r.Kind == store.FromSession {
			who = "session " + r.Sender
		}
		fmt.Fprintf(&b, "%s, %s, %s ago, work: %s", r.ID, who, age(r.Wait), r.Work)
		if r.Thread != "" {
			b.WriteString(", part of " + r.Thread)
		}
		if !r.Due.IsZero() {
			b.WriteString(", due " + r.Due.UTC().Format(time.RFC3339))
		}
		if r.PastTurn {
			b.WriteString(", open past its turn")
		}
		fmt.Fprintf(&b, ": %s\n", short(r.Words))
	}
	return b.String()
}

func age(d time.Duration) string {
	switch {
	case d >= 48*time.Hour:
		return fmt.Sprintf("%dd", int(d.Hours())/24)
	case d >= time.Hour:
		return fmt.Sprintf("%dh", int(d.Hours()))
	}
	return fmt.Sprintf("%dm", int(d.Minutes()))
}

func short(words string) string {
	line := strings.Join(strings.Fields(words), " ")
	if utf8.RuneCountInString(line) > excerpt {
		line = string([]rune(line)[:excerpt-1]) + "…"
	}
	return line
}

// FollowUp is one line for an open follow-up: when it is due, what it was
// opened over, and its text.
func FollowUp(f store.WorkProduct) string {
	when := "no trigger"
	switch {
	case f.Event != "":
		when = "on " + f.Event
	case !f.Day.IsZero():
		when = "on " + f.Day.Format("2006-01-02 15:04 UTC")
	}
	line := f.ID + ", " + when
	if f.Over != 0 {
		line += fmt.Sprintf(", over decision:%d", f.Over)
	}
	return line + ": " + strings.Join(strings.Fields(f.Text), " ")
}
