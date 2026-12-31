// Package question is the check every question bound for the operator passes
// before it is shown. It applies the rules interaction-style's rule block
// names it as the code home of, read through the shared rule-block parser
// under the installed planwright root, so a change to that block changes the
// check. Whether a question's words are plain stays the asking session's.
package question

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	// Tool is the harness tool a session asks the operator through: in an
	// attended session it is the operator's selector, in a launched one the
	// question mission control relays.
	Tool = "AskUserQuestion"
	// Slice is the check's live switch.
	Slice = "question-check"
	// GoLive is the task the check goes live under.
	GoLive = "5.2"
	// CodeHome is this file, as a rule block's test arm names it: the check
	// applies exactly the rules whose arm does.
	CodeHome = "core/internal/question/question.go"
	// RulesFile is the rule block the check reads, under the planwright root.
	RulesFile = "doctrine/interaction-style.rules"
)

// The rules this check can judge.
const (
	NoIdentifiers     = "selector-no-identifiers"
	NoSectionTags     = "selector-no-section-tags"
	OneAsk            = "selector-one-ask"
	OptionConsequence = "selector-option-consequence"
)

var judges = map[string]func(q Question, at string) []string{
	NoIdentifiers:     noIdentifiers,
	NoSectionTags:     noSectionTags,
	OneAsk:            oneAsk,
	OptionConsequence: optionConsequence,
}

var (
	// A task is named by its number, in English or Spanish, and several by a
	// decimal one, a range or a list. The groups are what amount reads: a range's
	// sign, a decimal and the unit after several; then a word before one task,
	// its noun, its number and the unit. "The task 5 attempts" names a task, so
	// "the" is no such word.
	identifier = regexp.MustCompile(pattern.Replace(
		`\bREQ-[A-Z]+[0-9]*(?:\.[0-9]+)*\b|\bD-[0-9]+\b|\bT-[0-9]+\b|` +
			`\b(?i:tasks|tareas)_+(?:#(~)#|#(?:_*&_*|,_+(?:(?:and|y)_+)?|_+(?:and|y)_+)#|(\x23?[0-9]+[.,][0-9]+))\b((?:_|-)(?i:at a time|a la vez|` + units + `)\b|` + percent + `)?|` +
			`\b(?:((?i:each|every|cada)_+)((?i:task|tarea))_+(#(?:(?:~)#)?)|((?i:la|esta)_+)?((?i:task|tarea))_+(#))\b((?:_|-)(?i:` + units + `)\b|` + percent + `)?`))
	// A number of thousands after a task is an amount, and so is a share. An
	// English "task 5.100" is a task's number, never thousands.
	thousands = regexp.MustCompile(pattern.Replace(`(?i)^(?:\D+_[0-9]{1,3}(?:,[0-9]{3})+|\D*(?:tasks|tareas?)_+(?:[0-9]{1,3}(?:\.[0-9]{3})+|[0-9.]+(?:~)[0-9]{1,3}(?:,[0-9]{3})+)|` +
		`\D*tareas?_+[0-9]+(?:~)[0-9]{1,3}(?:\.[0-9]{3})+)(?:\D|$)`))
	share = regexp.MustCompile(`(?i)%|percent|ciento`)
	// A noun and a unit in the singular: "every task 5 week report" names a task.
	lone = regexp.MustCompile(pattern.Replace(`(?i)^(?:(?:task|tarea)(?:_(?:vez|attempt|intento|(?:milli)?second|minute|hour|day|week|month|year|` +
		`(?:mili)?segundo|minuto|hora|d[ií]a|semana|mes|año)|-(?:attempt|intento))|task_min)$`))
	// What follows a unit that is a part of a longer word.
	joined = regexp.MustCompile(`^[-\x{2010}\x{2011}]?[\p{L}\p{M}]`)
	// What follows a match that a unit with no space cut at its decimal sign.
	glued = regexp.MustCompile(pattern.Replace(`^[.,][0-9]+(?i:` + units + `)\b`))
	// A tag is bracketed text holding a letter or digit and not opening a
	// markdown link; a checkbox, empty or ticked, is none.
	tag      = regexp.MustCompile(`\[[^\[\]\n]*[\p{L}\p{N}][^\[\]\n]*\](\()?`)
	checkbox = regexp.MustCompile(`^\[[xX]\]$`)
	// An ask ends a sentence. An ASCII question mark run before a letter or a
	// digit is a link's; a full-width or an Arabic one is an ask whatever follows
	// it, as the next sentence often does with no space.
	asks = regexp.MustCompile(`[?？؟]*[？؟][?？؟]*|\?+(?:$|[^\p{L}\p{N}])`)
	// A quoted title's own question mark is no ask where the sentence plainly goes
	// on after the quote: at a small letter after a space, a comma, a question
	// mark, or a letter that joins a Japanese quote. Anywhere else it is one. Only
	// a » may stand apart from its mark, and a quote before a letter opens.
	titleMark = regexp.MustCompile(`[?？؟]+((?:[\t\p{Zs}]*»|[` + closing + `])[` + closing + `]*[)\]*_]*` +
		`(?:[\t\p{Zs}]+\p{Ll}|[\t\p{Zs}]*[,，、،?？؟])|[」』]\p{Lo})`)
	// A markdown link's address is no part of the sentence; its text is.
	linkAddress = regexp.MustCompile(`(\[[^\[\]\n]*[^\[\]\s][^\[\]\n]*\])\([^()\s]*\)`)
	// A bare address whose question mark opens a query: a path holding a slash,
	// the mark, and a query holding a word and an equals sign.
	query = regexp.MustCompile(`(` + inAddress + `/` + inAddress + `)\?(` + inAddress + `=` + inAddress + `\w` + inAddress + `|` + inAddress + `\w` + inAddress + `=` + inAddress + `)`)
)

// pattern writes out the signs the patterns on tasks share: "_" is a space, "#"
// a task's number and "~" what joins a range.
var pattern = strings.NewReplacer("_", `[\s\p{Z}]`, "#", `\x23?[0-9]+(?:[.,][0-9]+)?`,
	"~", `[\s\p{Z}]*[–-][\s\p{Z}]*|[\s\p{Z}]+(?:or|to|through|o|a)[\s\p{Z}]+`)

// units can make the number before them an amount.
const units = `(?:more_)?times|vez|veces|percent|por_ciento|attempts?|tries|retries|intentos?|[kmgt]b|ms|` +
	`(?:milli)?seconds?|min|mins|minutes?|hours?|days?|weeks?|months?|years?|` +
	`(?:mili)?segundos?|minutos?|horas?|d[ií]as?|semanas?|mes(?:es)?|años?`

// percent is a percent sign that ends its word. One that text follows is a
// format's or an address's.
const percent = `_?%(?:[\s\p{Z};:!?)\]"'”’»*\x60—]|[.,](?:[^\p{L}\p{N}]|$)|[–-][0-9]+_?%|$)`

// inAddress is what a link's address is made of, save its question mark.
const inAddress = `[\w.~:/%!$&+,;=@#-]*`

// openers are the quotes that open a title each closing quote ends, as each
// language writes them.
var openers = map[rune]string{
	'"': `"`, '”': `“„”`, '“': `„`, '»': `«»`, '«': `»`, '\'': `'`, '’': `‘‚’`, '‘': `‚`, '」': `「`, '』': `『`,
}

// closing are the quotes that close a title.
const closing = `"”“»«'’‘」』`

// Question is one question of a call, as far as the check reads it.
type Question struct {
	Question string   `json:"question"`
	Options  []Option `json:"options"`
}

// Option is one offered answer.
type Option struct {
	Label       string `json:"label"`
	Description string `json:"description"`
}

// Rules are the rules the block names this check for, and their digest: what
// the check was, so a changed check can be told from the one a window judged.
type Rules struct {
	ids []string
	// Unknown lists the rules the block names this check for that this build
	// has no judge for, sorted. They count toward the digest.
	Unknown []string
	Digest  string
}

// IDs lists the rules applied, sorted.
func (r Rules) IDs() []string { return slices.Clone(r.ids) }

// Verdict is the check's answer: the reasons a question is returned to its
// session, none when it passes.
type Verdict struct {
	Reasons []string
}

// Refused reports whether the question is returned to its session.
func (v Verdict) Refused() bool { return len(v.Reasons) > 0 }

// FromEntries reads the rules from `rule-block.sh entries` output: every rule
// whose test arm names CodeHome. One this build has no judge for (a block
// newer than the executable) is listed in Unknown and judged by none; the
// caller keeps such a check in shadow.
func FromEntries(out string) (Rules, error) {
	checks := map[string]string{}
	for n, line := range strings.Split(strings.TrimRight(out, "\n"), "\n") {
		f := strings.Split(line, "\t")
		switch {
		case f[0] == "exempt":
			continue
		case f[0] != "rule" || len(f) != 7:
			return Rules{}, fmt.Errorf("question: rule block line %d is not an entry", n+1)
		case f[3] != "test" || f[4] != CodeHome:
			continue
		}
		checks[f[1]] = f[6]
	}
	r := Rules{}
	sum := sha256.New()
	for id := range checks {
		if judges[id] == nil {
			r.Unknown = append(r.Unknown, id)
		} else {
			r.ids = append(r.ids, id)
		}
	}
	slices.Sort(r.ids)
	slices.Sort(r.Unknown)
	for _, id := range r.ids {
		fmt.Fprintf(sum, "%s\t%s\n", id, checks[id])
	}
	for _, id := range r.Unknown {
		fmt.Fprintf(sum, "unknown\t%s\t%s\n", id, checks[id])
	}
	r.Digest = "sha256:" + hex.EncodeToString(sum.Sum(nil))
	return r, nil
}

// Load reads the rules from the rule block under root through the shared
// parser, so the core keeps no second reading of the block.
func Load(ctx context.Context, root string) (Rules, error) {
	if root == "" {
		return Rules{}, errors.New("question: no planwright root to read the rule block under")
	}
	//nolint:gosec // G204: the shared parser under the root the operator's install names, over a fixed file there.
	cmd := exec.CommandContext(ctx, "/bin/sh", filepath.Join(root, "scripts", "rule-block.sh"), "entries", filepath.Join(root, RulesFile))
	// Its own process group, killed whole on a cancel, as the settings
	// resolver runs.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	cmd.WaitDelay = time.Second
	var out, errw bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errw
	if err := cmd.Run(); err != nil {
		return Rules{}, fmt.Errorf("question: reading %s: %w: %s", RulesFile, err, strings.TrimSpace(errw.String()))
	}
	return FromEntries(out.String())
}

// Check judges one call's input. Input the check cannot parse is refused.
func (r Rules) Check(input json.RawMessage) Verdict {
	qs, err := Parse(input)
	if err != nil {
		return Verdict{Reasons: []string{"the check cannot parse the question: " + err.Error()}}
	}
	var v Verdict
	listed := false
	for i, q := range qs {
		at := ""
		if len(qs) > 1 {
			at = fmt.Sprintf("question %d: ", i+1)
		}
		for _, id := range r.ids {
			for _, why := range judges[id](q, at) {
				// The words are listed once a call and first, so that a long
				// answer cut at its end still holds them.
				place := len(v.Reasons)
				if short, asked := strings.CutSuffix(why, limitAsk); asked && listed {
					why = short + "say it with one of the words listed above"
				} else if asked {
					listed, place = true, 0
				}
				v.Reasons = slices.Insert(v.Reasons, place, id+": "+why)
			}
		}
	}
	return v
}

// Parse reads the questions of a call's input. An input that is no question
// call, holds no question, or holds one with no text or no option is an error.
func Parse(input json.RawMessage) ([]Question, error) {
	var in struct {
		Questions []Question `json:"questions"`
	}
	if err := json.Unmarshal(input, &in); err != nil {
		return nil, errors.New("its input is not a question call")
	}
	if len(in.Questions) == 0 {
		return nil, errors.New("it holds no question")
	}
	for i, q := range in.Questions {
		switch {
		case strings.TrimSpace(q.Question) == "":
			return nil, fmt.Errorf("question %d has no text", i+1)
		case len(q.Options) == 0:
			return nil, fmt.Errorf("question %d offers no option", i+1)
		}
	}
	return in.Questions, nil
}

// Texts are the places of a question the operator reads, each named.
func Texts(q Question) [][2]string {
	out := [][2]string{{"the question", q.Question}}
	for i, o := range q.Options {
		n := i + 1
		out = append(out, [2]string{fmt.Sprintf("option %d's label", n), o.Label},
			[2]string{fmt.Sprintf("option %d's description", n), o.Description})
	}
	return out
}

func noIdentifiers(q Question, at string) []string {
	var out []string
	for _, t := range Texts(q) {
		for _, held := range identifier.FindAllStringSubmatchIndex(t[1], -1) {
			m := make([]string, len(held)/2)
			for i := range m {
				if held[2*i] >= 0 {
					m[i] = t[1][held[2*i]:held[2*i+1]]
				}
			}
			if !amount(m, t[1][held[1]:]) {
				out = append(out, fmt.Sprintf("%s%s holds the identifier %q; say what it means instead", at, t[0], m[0]))
			}
		}
	}
	return out
}

// amount reports whether m, a match of identifier that rest follows, counts
// something for a task and names none.
func amount(m []string, rest string) bool {
	counts, noun, number, unit := m[1]+m[2]+m[4]+m[7], m[5]+m[8], m[6]+m[9], m[3]+m[10]
	switch {
	case thousands.MatchString(m[0]):
		return true
	case unit != "" && !strings.Contains(unit, "%") && joined.MatchString(rest):
		return false
	case strings.EqualFold(noun, "task") && strings.ContainsAny(number+strings.TrimRightFunc(unit, unicode.IsSpace), "\n\v\f\r\u0085\u2028\u2029"):
		return false // A line ends within the amount, so its parts are read apart.
	case share.MatchString(unit):
		return true
	case counts == "":
		return false
	case unit == "":
		return !strings.EqualFold(noun, "task") && glued.MatchString(rest)
	}
	return number == "1" || !lone.MatchString(noun+unit)
}

func noSectionTags(q Question, at string) []string {
	var out []string
	for _, t := range Texts(q) {
		// Code within a tag is a part of its text.
		read := strings.ReplaceAll(masked(t[1]), "\x00", "x")
		for _, m := range tag.FindAllStringSubmatchIndex(read, -1) {
			held := t[1][m[0]:m[1]]
			if m[2] >= 0 || checkbox.MatchString(held) {
				continue
			}
			out = append(out, fmt.Sprintf("%s%s holds the bracketed tag %q; drop it", at, t[0], held))
		}
	}
	return out
}

func oneAsk(q Question, at string) []string {
	read := linkAddress.ReplaceAllString(masked(q.Question), "$1")
	read = untitled(query.ReplaceAllString(read, "$1$2"))
	if n := len(asks.FindAllString(read, -1)); n > 1 {
		return []string{fmt.Sprintf("%sthe question holds %d asks; ask one", at, n)}
	}
	return nil
}

// untitled is s with no question mark that closes a quoted title.
func untitled(s string) string {
	var out strings.Builder
	at := 0
	for _, m := range titleMark.FindAllStringSubmatchIndex(s, -1) {
		quote, _ := utf8.DecodeRuneInString(strings.TrimLeftFunc(s[m[2]:], unicode.IsSpace))
		if opened(s[:m[0]], quote) {
			out.WriteString(s[at:m[0]])
			at = m[2]
		}
	}
	out.WriteString(s[at:])
	return out.String()
}

// opened reports whether the last quote in s that the closing one could belong
// with opens a title. A sign that both opens and closes opens where a word
// follows it and none stands before it; within a word it is an apostrophe.
func opened(s string, closes rune) bool {
	next := ' '
	for s != "" {
		r, size := utf8.DecodeLastRuneInString(s)
		s = s[:len(s)-size]
		before, _ := utf8.DecodeLastRuneInString(s)
		if s == "" {
			before = ' '
		}
		inWord := unicode.IsLetter(before) && unicode.IsLetter(next)
		switch {
		case r != closes && strings.ContainsRune(openers[closes], r):
			return true
		case r == closes && !(inWord && strings.ContainsRune(`'’`, r)):
			return strings.ContainsRune(openers[closes], r) &&
				!unicode.IsLetter(before) && !unicode.IsDigit(before) && !strings.ContainsRune(".,;:!?)]%…؟？", before) &&
				(unicode.IsLetter(next) || unicode.IsDigit(next) || strings.ContainsRune("¿¡*_`([/$\"'“‘«\x00", next))
		}
		next = r
	}
	return false
}

func optionConsequence(q Question, at string) []string {
	var out, unlimited []string
	for i, o := range q.Options {
		switch d := strings.TrimSpace(o.Description); {
		case d == "":
			out = append(out, fmt.Sprintf("%soption %d has no consequence; say what choosing it does", at, i+1))
		case !statesLimit(d):
			unlimited = append(unlimited, fmt.Sprintf("option %d", i+1))
		}
	}
	if len(unlimited) > 0 {
		out = append(out, fmt.Sprintf("%sno word stating a limit in %s; %s", at, strings.Join(unlimited, ", "), limitAsk))
	}
	return out
}
