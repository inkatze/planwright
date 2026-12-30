package question

import (
	"regexp"
	"strings"
)

// limitWords state an option's limit, what it does not do or protect against
// or where it stops: a negation or a bound, in English and in Spanish. The
// check reads this list and prints it, so a returned session can state its
// limit in a word the check knows. A contraction in n't counts beside them.
var limitWords = []string{
	"not", "no", "never", "none", "nothing", "nobody", "neither", "nor", "only", "unless", "except", "without", "cannot", "but", "until", "still",
	"limit", "limits", "limited",
	"nunca", "jamás", "nada", "nadie", "ni", "ningún", "ninguno", "ninguna", "tampoco", "solo", "sólo", "solamente", "únicamente", "sin", "salvo",
	"excepto", "hasta", "pero", "a menos que", "todavía", "límite", "límites", "limita", "limitan", "limitado", "limitada", "limitados", "limitadas",
}

// inWord is what a word is made of. The matcher's own \b knows ASCII letters
// alone, so it would end a word at an accented one.
const inWord = `\p{L}\p{M}\p{N}_`

// written gives each accented letter of the list its three spellings, composed,
// with a combining accent, and with none, as Spanish is often typed. A plain
// letter of the list has one: "salvó" is another word than "salvo".
var written = strings.NewReplacer("á", `(?:á|a\x{0301}?)`, "é", `(?:é|e\x{0301}?)`, "í", `(?:í|i\x{0301}?)`,
	"ó", `(?:ó|o\x{0301}?)`, "ú", `(?:ú|u\x{0301}?)`, " ", `\s+`)

var limit = regexp.MustCompile(`(?:(?:^|[^` + inWord + `])(?:` + written.Replace(strings.Join(limitWords, "|")) +
	`)|n['’]t)(?:$|[^` + inWord + `])`)

// limitAsk is what a session is told to do about a missing limit.
var limitAsk = "say what it does not do or protect against with one of these words: " + strings.Join(limitWords, ", ") + ", or a contraction in n't"

func statesLimit(s string) bool { return limit.MatchString(strings.ToLower(masked(s))) }

// masked is s with what its code spans and fenced blocks hold blanked out,
// byte for byte. Code is quoted: its brackets are no section tag, its question
// marks no ask and its flags no limit. An identifier in it is still one the
// operator would have to look up. A backtick that opens no code hides nothing.
func masked(s string) string {
	out := []byte(s)
	hide := func(from, to int) {
		for i := from; i < to; i++ {
			out[i] = 0
		}
	}
	lines := strings.SplitAfter(s, "\n")
	fences := true
	for i, at := 0, 0; i < len(lines); i++ {
		start := at
		at += len(lines[i])
		ticks, opens := fenceOpen(strings.TrimSuffix(lines[i], "\n"))
		if !opens || !fences {
			for _, span := range spansOf(lines[i]) {
				hide(start+span[0], start+span[1])
			}
			continue
		}
		end, last := at, i+1
		for last < len(lines) && !fenceCloses(strings.TrimSuffix(lines[last], "\n"), ticks) {
			end += len(lines[last])
			last++
		}
		// A fence that never closes leaves the rest read as it stands.
		if fences = last < len(lines); fences {
			hide(at, end)
			i, at = last, end+len(lines[last])
		}
	}
	return string(out)
}

// fenceOpen reads line as a fence's opening, as Markdown does: at most three
// spaces in, three or more backticks, and nothing after them holding one. It
// gives the fence's backticks. The engine reads a question's commands with a
// copy of its own (package questioncommands), so that a change there leaves
// this check's trial alone.
func fenceOpen(line string) (ticks string, ok bool) {
	t := strings.TrimLeft(line, " ")
	info := strings.TrimLeft(t, "`")
	ticks = t[:len(t)-len(info)]
	return ticks, len(line)-len(t) <= 3 && len(ticks) >= 3 && !strings.Contains(info, "`")
}

// fenceCloses reports whether line closes a fence opened with ticks.
func fenceCloses(line, ticks string) bool {
	t := strings.TrimLeft(line, " ")
	return len(line)-len(t) <= 3 && strings.HasPrefix(t, ticks) && strings.TrimSpace(strings.TrimLeft(t, "`")) == ""
}

// spansOf gives where the code of each code span of a line starts and ends: a
// run of backticks up to the next as long, with no space inside either end, so
// that two backticks a sentence names are no span.
func spansOf(line string) [][2]int {
	var runs [][2]int
	for at := 0; at < len(line); at++ {
		if line[at] == '`' {
			from := at
			for at < len(line) && line[at] == '`' {
				at++
			}
			runs = append(runs, [2]int{from, at})
		}
	}
	next := partners(len(runs), func(i int) int { return runs[i][1] - runs[i][0] })
	var out [][2]int
	for i := 0; i < len(runs); i++ {
		if j := next[i]; j > 0 {
			if held := line[runs[i][1]:runs[j][0]]; strings.TrimSpace(held) == held {
				out = append(out, [2]int{runs[i][1], runs[j][0]})
				i = j
			}
		}
	}
	return out
}

// partners gives each of n runs the next one as long, 0 where there is none.
func partners(n int, length func(i int) int) []int {
	next, last := make([]int, n), map[int]int{}
	for i := n - 1; i >= 0; i-- {
		long := length(i)
		next[i], last[long] = last[long], i
	}
	return next
}
