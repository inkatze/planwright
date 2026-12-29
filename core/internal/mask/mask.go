// Package mask hides, in the words of a person kept by the core, what must
// not be stored: token-shaped values, email addresses and phone numbers. All
// else stays as it was typed.
package mask

import (
	"regexp"
	"strings"

	"github.com/inkatze/planwright/core/internal/redact"
)

var (
	email = regexp.MustCompile(`[\p{L}\p{N}._%+-]+@[\p{L}\p{N}-]+(\.[\p{L}\p{N}-]+)+`)
	// digits is a run a phone number could be written as, with what stands
	// before it, so one inside a longer word is left alone.
	digits = regexp.MustCompile(`(^|[^\p{L}\p{N}_#./:-])(\+?\(?[0-9][0-9 ().\-]*[0-9])`)
	day    = regexp.MustCompile(`^[0-9]{4}-[0-9]{2}-[0-9]{2}`)
)

// Text is s with those values masked.
func Text(s string) string {
	return phones(email.ReplaceAllString(redact.Text(s), "[email]"))
}

// Shaped reports whether s still holds a value Text would mask.
func Shaped(s string) bool { return redact.Shaped(s) || email.MatchString(s) || phones(s) != s }

func phones(s string) string {
	var b strings.Builder
	last := 0
	for _, m := range digits.FindAllStringSubmatchIndex(s, -1) {
		from, to := m[4], m[5]
		run := s[from:to]
		n := 0
		for _, r := range run {
			if r >= '0' && r <= '9' {
				n++
			}
		}
		// The shortest number a country writes in full with its area has nine
		// digits; a day followed by more digits is no number.
		if n < 9 || n > 15 || day.MatchString(run) || to < len(s) && wordy(s[to]) {
			continue
		}
		b.WriteString(s[last:from])
		b.WriteString("[phone]")
		last = to
	}
	return b.String() + s[last:]
}

func wordy(c byte) bool {
	return c == '_' || c >= 0x80 || 'a' <= c && c <= 'z' || 'A' <= c && c <= 'Z'
}
