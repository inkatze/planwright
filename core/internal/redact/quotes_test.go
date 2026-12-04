package redact

import (
	"strings"
	"testing"
)

// A name is inside a quote when the shell would read it there, read both
// carrying quotes across lines and afresh at each line, and JSON within its
// string and through its escapes. want holds the quote per name, - for none.
func TestOpenQuotesReadsTheShellQuoteState(t *testing.T) {
	for _, c := range []struct {
		s      string
		inJSON bool
		want   string
	}{
		{`echo "TOKEN=x"`, false, `"`},
		{`echo 'TOKEN=x`, false, `'`},
		{`echo 'a' TOKEN=x`, false, `-`},
		{`echo \"TOKEN=x`, false, `-`},
		{`echo '\'TOKEN=x`, false, `-`},
		{`echo $'it\'s' TOKEN=x`, false, `-`},
		{`echo $'it\'s TOKEN=x`, false, `'`},
		{`echo \$'a' TOKEN=x`, false, `-`},
		{`echo "$'a" TOKEN=x`, false, `-`},
		{"echo \"a\nTOKEN=x", false, `-`},
		{"echo 'a\nb' TOKEN=x", false, `-`},
		{"echo \"a\"\n\"TOKEN=x", false, `"`},
		{`echo "a" TOKEN=x "TOKEN=y`, false, `-"`},
		{`{"c":"echo \u0022TOKEN=x"}`, true, `"`},
		{`{"c":"echo \u0027TOKEN=x"}`, true, `'`},
		{`{"c":"echo \u005C\u0022TOKEN=x"}`, true, `-`},
		{`{"c":"echo \u0041\"TOKEN=x"}`, true, `"`},
		{`{"c":"it's\u000ATOKEN=x"}`, true, `-`},
		{`{"c":"it's\nTOKEN=x"}`, true, `-`},
		{`{"c":"\\\"TOKEN=x"}`, true, `-`},
		{`{"c":"echo \"x","d":"TOKEN=x"}`, true, `-`},
		{`{"c":"echo \"x"} TOKEN=x`, true, `-`},
	} {
		var names [][]int
		for at := 0; ; {
			i := strings.Index(c.s[at:], "TOKEN")
			if i < 0 {
				break
			}
			names = append(names, []int{at + i, at + i + len("TOKEN")})
			at += i + 1
		}
		got := openQuotes(c.s, names, c.inJSON)
		if len(got) != len(c.want) {
			t.Fatalf("%s: %d names, want %d", c.s, len(got), len(c.want))
		}
		for i, q := range got {
			want := c.want[i]
			if want == '-' {
				want = 0
			}
			if q != want {
				t.Errorf("%s: name %d sits inside %q, want %q", c.s, i, q, want)
			}
		}
	}
}

// A word shields its name only by holding the quote that would close it.
func TestClosesReadsTheWordAsTheShellDoes(t *testing.T) {
	for _, c := range []struct {
		word   string
		q      byte
		inJSON bool
		want   bool
	}{
		{`ab"cd`, 0, false, false},
		{`ab"cd`, '"', false, true},
		{`ab"cd`, '\'', false, false},
		{`ab\u0027cd`, '\'', true, true},
		{`ab\"cd`, '"', true, true},
		{`ab\qcd`, '"', true, true},
	} {
		if got := closes(c.word, c.q, c.inJSON); got != c.want {
			t.Errorf("%s closing %q is %v, want %v", c.word, c.q, got, c.want)
		}
	}
}

// A JSON word that does not decode is no joined word.
func TestJoinedRefusesAWordJSONCannotDecode(t *testing.T) {
	if joined(`ab"cd\qefgh"`, true) {
		t.Error("an undecodable JSON word was read as joined")
	}
	if !joined(`ab"cd\qefgh"`, false) {
		t.Error("the same plain word was not read as joined")
	}
}
