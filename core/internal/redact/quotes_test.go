package redact

import (
	"encoding/json"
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
		{`echo $$'a\' TOKEN=x`, false, `-`},
		{`echo $$$'a\' TOKEN=x`, false, `'`},
		{`echo "$'a" TOKEN=x`, false, `-`},
		{"echo \"a\nTOKEN=x", false, `-`},
		{"echo 'a\nb' TOKEN=x", false, `-`},
		{"echo \"a\"\n\"TOKEN=x", false, `"`},
		{`echo "a" TOKEN=x "TOKEN=y`, false, `-"`},
		{`{"c":"echo \u0022TOKEN=x"}`, true, `"`},
		{`{"c":"echo \u0027TOKEN=x"}`, true, `'`},
		{`{"c":"echo \u005C\u0022TOKEN=x"}`, true, `-`},
		{`{"c":"echo \u0041\"TOKEN=x"}`, true, `"`},
		{`{"c":"echo \u0122\"TOKEN=x"}`, true, `"`},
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
		got, _ := openQuotes(c.s, names, c.inJSON)
		if len(got) != len(c.want) {
			t.Fatalf("%s: %d names, want %d", c.s, len(got), len(c.want))
		}
		for i, st := range got {
			q, want := st.open(), c.want[i]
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
	single, double := quoteState{single: true}, quoteState{double: true}
	for _, c := range []struct {
		word   string
		q      quoteState
		inJSON bool
		want   bool
	}{
		{`ab"cd`, quoteState{}, false, false},
		{`ab"cd`, double, false, true},
		{`ab"cd`, single, false, false},
		{`ab\"cd`, double, false, false},
		{`ab\"cd"x`, double, false, true},
		{`ab\'cd`, single, false, true},
		{`ab\'cd`, quoteState{single: true, ansi: true}, false, false},
		{`ab\u0027cd`, single, true, true},
		{`ab\"cd`, double, true, true},
		{`ab\\\"cd`, double, true, false},
		{`ab\qcd`, double, true, true},
	} {
		if got := closes(c.word, c.q, c.inJSON); got != c.want {
			t.Errorf("%s closing %+v is %v, want %v", c.word, c.q, got, c.want)
		}
	}
}

// A quoted name's value in a command string is read as the shell handed the
// string reads it. want is the value's text, - for one it leaves to the other
// shapes.
func TestNestedValueReadsAsTheNestedShellDoes(t *testing.T) {
	single, double := quoteState{single: true, command: true}, quoteState{double: true, command: true}
	for _, c := range []struct {
		s      string
		q      quoteState
		inJSON bool
		want   string
	}{
		{`ab'cd ef`, double, false, `ab'cd ef`},
		{`abc def`, double, false, `abc`},
		{`ab"cd`, double, false, `ab`},
		{`ab\"cd ef\"gh x`, double, false, `ab\"cd ef\"gh`},
		{`ab\ cd x`, double, false, `ab\ cd`},
		{`ab;cd`, double, false, `ab`},
		{"ab\ncd", double, false, `ab`},
		{`ab cd`, single, false, `ab`},
		{`ab"c d"e'f`, single, false, `ab"c d"e`},
		{`ab\'cd' x`, quoteState{single: true, ansi: true}, false, `-`},
		{`ab$(id)`, double, false, `-`},
		{"ab`id`", double, false, "ab`id`"},
		{`ab'$(id)'`, double, false, `-`},
		{`$GH_TOKEN x`, double, false, `-`},
		{`"`, double, false, `-`},
		{`ab\u0027cd ef\u0027gh\" x`, double, true, `ab\u0027cd ef\u0027gh`},
		{`ab\u0060id\u0060`, double, true, `ab\u0060id\u0060`},
		{`ab\tcd`, double, true, `ab`},
		{`ab\"cd`, double, true, `ab`},
		{`ab"cd`, single, true, `ab`},
		{"ab\rcd x", double, false, "ab\rcd"},
		{`ab\\\$cd x`, double, false, `ab\\\$cd`},
		{`ab\\\$(cd) x`, double, false, `-`},
		{`ab\ncd x`, quoteState{single: true, ansi: true}, false, `-`},
	} {
		if got := readNested(c.s, c.q, quoteState{}, c.inJSON); got != c.want {
			t.Errorf("%s inside %+v reads %s, want %s", c.s, c.q, got, c.want)
		}
	}
	// A name inside a quote the nested shell opened ends its value at that
	// quote's close, or at any quote, which may be a deeper shell's.
	for _, c := range []struct {
		s        string
		q, inner quoteState
		inJSON   bool
		want     string
	}{
		{`abc' && rm x`, double, single, false, `abc`},
		{`ab\"c d\" && rm x`, double, double, false, `ab`},
		{`ab cd" && rm x`, single, double, false, `ab`},
		{`a\"b c\"d e' x`, double, single, false, `-`},
		{`ab\\\"c d\\\" && rm x`, double, double, true, `ab`},
		{`ab\' cd' x`, double, quoteState{single: true, ansi: true}, false, `-`},
		{`ab`, double, single, false, `ab`},
		{`ab\`, double, single, false, `ab`},
	} {
		if got := readNested(c.s, c.q, c.inner, c.inJSON); got != c.want {
			t.Errorf("%s inside %+v, then %+v, reads %s, want %s", c.s, c.q, c.inner, got, c.want)
		}
	}
}

// A value in a quote no shell reads again, the innermost quote its name sits
// in, is read to that quote's close.
func TestAValueNoShellReadsAgainRunsToItsClose(t *testing.T) {
	single, double := quoteState{single: true}, quoteState{double: true}
	command := quoteState{double: true, command: true}
	for _, c := range []struct {
		s        string
		q, inner quoteState
		inJSON   bool
		want     string
	}{
		{`ab(1)c|d e&f" x`, double, quoteState{}, false, `ab(1)c|d e&f`},
		{`ab"c d' x`, single, quoteState{}, false, `ab"c d`},
		{`ab\"c d" x`, double, quoteState{}, false, `ab\"c d`},
		{`ab(1) c\" x`, double, quoteState{}, true, `ab(1) c`},
		{`ab(1) c' && rm x" y`, command, single, false, `ab(1) c`},
		{`ab(1) c' && rm x" y`, double, single, false, `ab(1) c`},
		// Left: a substitution the string expands, a string with no close
		// before a line break or the end, variables alone, nothing.
		{`ab$(id)c" x`, double, quoteState{}, false, `-`},
		{"ab`id`c\" x", double, quoteState{}, false, `-`},
		{"ab c\nd\" x", double, quoteState{}, false, `-`},
		{`ab c`, double, quoteState{}, false, `-`},
		{`$GH_TOKEN" x`, double, quoteState{}, false, `-`},
		{`" x`, double, quoteState{}, false, `-`},
		// A single quote expands nothing.
		{`ab$(id)c' x`, single, quoteState{}, false, `ab$(id)c`},
	} {
		if got := readNested(c.s, c.q, c.inner, c.inJSON); got != c.want {
			t.Errorf("%s inside %+v, then %+v, reads %s, want %s", c.s, c.q, c.inner, got, c.want)
		}
	}
}

// A name inside a value quotedNames leaves is part of that value, so it is
// left too, whatever its own reading.
func TestQuotedNamesLeavesANameInsideALeftValue(t *testing.T) {
	s := `echo "TOKEN=ab'PASSWORD=cd ef'$(id)"`
	names := nameEnd.FindAllStringIndex(s, -1)
	if out, changed := quotedNames(draft{s: s}, names, false, ""); changed {
		t.Errorf("%s became %s", s, out.s)
	}
}

// A placeholder's mark is a noncharacter the text does not hold; text holding
// them all gets none, and holding a name is redacted whole, since the shapes
// alone would leave part of a quoted value.
func TestFreeMarkIsANoncharacterTheTextLacks(t *testing.T) {
	first := string(rune(0xFDD0))
	if got := freeMark("echo hi"); got != first {
		t.Errorf("mark %q, want %q", got, first)
	}
	if got := freeMark("a" + first); got != string(rune(0xFDD1)) {
		t.Errorf("mark %q for text holding the first", got)
	}
	var all strings.Builder
	for r := rune(0xFDD0); r <= 0xFDEF; r++ {
		all.WriteRune(r)
	}
	if got := freeMark(all.String()); got != "" {
		t.Errorf("mark %q for text holding every one", got)
	}
	for _, in := range []string{
		` echo "password=abcdefghij"`, ` echo "password=abc defghij"`, ` bash -c "echo PASSWORD=\"a b\"cdefgh"`,
		` bash -c "echo TOKEN=ab\ cd PASSWORD=abcdefghij"`, ` bash -c "echo 'PASSWORD=ab'cd'ef gh'"`,
	} {
		if out := Text(all.String() + in); out != "[redacted]" {
			t.Errorf("text holding every mark and %q became %q", in, out)
		}
	}
	// The second holds a name's keyword and an assignment, but no name.
	for _, in := range []string{` echo hi`, ` echo password a=b`} {
		if in = all.String() + in; Text(in) != in {
			t.Errorf("text holding every mark and no name became %q", Text(in))
		}
	}
	js, err := json.Marshal(map[string]string{"c": all.String() + ` echo "password=abc defghij"`})
	if err != nil {
		t.Fatal(err)
	}
	if out := Text(string(js)); out != `"[redacted]"` {
		t.Errorf("JSON holding every mark became %q", out)
	}
}

// readNested is the text of the value nestedValue reads at the start of s,
// - for one it leaves.
func readNested(s string, q, inner quoteState, inJSON bool) string {
	end, ok := nestedValue(s, 0, q, inner, inJSON)
	if !ok {
		return "-"
	}
	return s[:end]
}

// A quote is a command string when it is an `eval` argument, or the argument
// of an option cluster ending in c, read at the shell's level and the nested
// shell's alike.
func TestOpenQuotesMarksACommandString(t *testing.T) {
	for _, c := range []struct {
		s             string
		outer, nested bool
	}{
		{`bash -c "TOKEN=x`, true, false},
		{`bash -lc 'TOKEN=x`, true, false},
		{`x;eval "TOKEN=x`, true, false},
		{`eval "a"'TOKEN=x`, true, false},
		{`echo "TOKEN=x`, false, false},
		{`curl "https://h/?TOKEN=x`, false, false},
		{`bash -c x "TOKEN=x`, false, false},
		{`bash -c "x" ; echo "TOKEN=x`, false, false},
		{`bash -1c "TOKEN=x`, false, false},
		// A JSON string's end ends the words read in it.
		{`{"a":"bash -c ","b":"\"TOKEN=x"}`, false, false},
		{`git -c "TOKEN=x`, false, false},
		{`grep -lc "TOKEN=x`, false, false},
		{`env A=1 bash -c "TOKEN=x`, true, false},
		{`bash x | grep -c "TOKEN=x`, false, false},
		{"bash x\ngrep -c \"TOKEN=x", false, false},
		{`bash -c "git -c 'TOKEN=x`, true, false},
		{`bash -c "sh -c 'TOKEN=x`, true, true},
		{`{"c":"\/bin\/bash -c \"TOKEN=x"}`, true, false},
		{`bash -c "eval 'TOKEN=x`, true, true},
		{`bash -c "echo 'TOKEN=x`, true, false},
		{`echo "bash -c 'TOKEN=x`, false, true},
		{`{"c":"bash -c \"TOKEN=x"}`, true, false},
		{`{"c":"sh -c \"eval 'TOKEN=x"}`, true, true},
	} {
		at := strings.Index(c.s, "TOKEN")
		outer, inner := openQuotes(c.s, [][]int{{at, at + len("TOKEN")}}, strings.HasPrefix(c.s, "{"))
		if outer[0].command != c.outer || inner[0].command != c.nested {
			t.Errorf("%s: command string %v, nested %v; want %v, %v", c.s, outer[0].command, inner[0].command, c.outer, c.nested)
		}
	}
}

// The innermost quote a name sits in decides whether it is in a command
// string.
func TestCommandStringIsTheInnermostQuotes(t *testing.T) {
	command, plain := quoteState{double: true, command: true}, quoteState{double: true}
	for _, c := range []struct {
		q, inner quoteState
		want     bool
	}{
		{command, quoteState{}, true},
		{plain, quoteState{}, false},
		{plain, quoteState{single: true, command: true}, true},
		{command, quoteState{single: true}, false},
		{quoteState{}, quoteState{}, false},
	} {
		if got := commandString(c.q, c.inner); got != c.want {
			t.Errorf("%+v then %+v: command string %v, want %v", c.q, c.inner, got, c.want)
		}
	}
}

// The nested shell's quote state at a name is read through the outer quote.
func TestOpenQuotesReadsTheNestedShellsQuotes(t *testing.T) {
	for s, want := range map[string]byte{
		`bash -c "echo 'TOKEN=x`:            '\'',
		`bash -c "echo \"TOKEN=x`:           '"',
		`bash -c "echo 'a' TOKEN=x`:         0,
		`sh -c 'echo "TOKEN=x`:              '"',
		`echo 'TOKEN=x`:                     0,
		`{"c":"bash -c \"echo 'TOKEN=x\""}`: '\'',
		// Quoted parts joined into one word reach the nested shell as one.
		`bash -c "echo 'x""' TOKEN=x`:     0,
		`bash -c 'echo "'"$X"'TOKEN=x`:    '"',
		`bash -c "echo '"x"TOKEN=x`:       '\'',
		`bash -c "echo 'x" "echo TOKEN=x`: 0,
	} {
		at := strings.Index(s, "TOKEN")
		_, inner := openQuotes(s, [][]int{{at, at + len("TOKEN")}}, strings.HasPrefix(s, "{"))
		if got := inner[0].open(); got != want {
			t.Errorf("%s: the nested shell's quote is %q, want %q", s, got, want)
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
