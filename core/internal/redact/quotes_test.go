package redact

import (
	"strings"
	"testing"
)

// A name is inside a quote when the shell would read it there: plain text
// line by line, JSON within its string and through its escapes.
func TestInsideQuotesReadsTheShellQuoteState(t *testing.T) {
	for _, c := range []struct {
		s      string
		inJSON bool
		want   []bool
	}{
		{`echo "TOKEN=x"`, false, []bool{true}},
		{`echo 'a' TOKEN=x`, false, []bool{false}},
		{`echo \"TOKEN=x`, false, []bool{false}},
		{`echo '\'TOKEN=x`, false, []bool{false}},
		{"echo \"a\nTOKEN=x", false, []bool{false}},
		{`echo "a" TOKEN=x "TOKEN=y`, false, []bool{false, true}},
		{`{"c":"echo \u0022TOKEN=x"}`, true, []bool{true}},
		{`{"c":"echo \u0027TOKEN=x"}`, true, []bool{true}},
		{`{"c":"echo \u005C\u0022TOKEN=x"}`, true, []bool{false}},
		{`{"c":"echo \u0041\"TOKEN=x"}`, true, []bool{true}},
		{`{"c":"\\\"TOKEN=x"}`, true, []bool{false}},
		{`{"c":"echo \"x","d":"TOKEN=x"}`, true, []bool{false}},
		{`{"c":"echo \"x"} TOKEN=x`, true, []bool{false}},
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
		got := insideQuotes(c.s, names, c.inJSON)
		if len(got) != len(c.want) {
			t.Fatalf("%s: %d names, want %d", c.s, len(got), len(c.want))
		}
		for i := range got {
			if got[i] != c.want[i] {
				t.Errorf("%s: name %d inside a quote is %v, want %v", c.s, i, got[i], c.want[i])
			}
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
