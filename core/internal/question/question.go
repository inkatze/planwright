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
	identifier = regexp.MustCompile(`\bREQ-[A-Z]+[0-9]*(?:\.[0-9]+)*\b|\bD-[0-9]+\b|\b[Tt]ask [0-9]+(?:\.[0-9]+)?\b|\bT-[0-9]+\b`)
	// A tag is bracketed text holding a letter or digit and not opening a
	// markdown link; a checkbox, empty or ticked, is none.
	tag      = regexp.MustCompile(`\[[^\[\]\n]*[A-Za-z0-9][^\[\]\n]*\](\()?`)
	checkbox = regexp.MustCompile(`^\[[xX]\]$`)
	// A limit is what an option does not do or protect against, or where it
	// stops: a negation or a bound.
	limit = regexp.MustCompile(`(?i)\b(?:not|no|never|none|nothing|only|unless|except|without|cannot|but|until|still|limit|limits|limited)\b|n['’]t\b`)
	// An ask ends a sentence: an ASCII question mark run a letter or digit
	// follows is a link's query. A full-width one never is, and the next
	// sentence often follows it with no space.
	asks = regexp.MustCompile(`[?？]*？[?？]*|\?+(?:$|[^\p{L}\p{N}])`)
)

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
	qs, err := parse(input)
	if err != nil {
		return Verdict{Reasons: []string{"the check cannot parse the question: " + err.Error()}}
	}
	var v Verdict
	for i, q := range qs {
		at := ""
		if len(qs) > 1 {
			at = fmt.Sprintf("question %d: ", i+1)
		}
		for _, id := range r.ids {
			for _, why := range judges[id](q, at) {
				v.Reasons = append(v.Reasons, id+": "+why)
			}
		}
	}
	return v
}

func parse(input json.RawMessage) ([]Question, error) {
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

// texts are the places of a question the operator reads, each named.
func texts(q Question) [][2]string {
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
	for _, t := range texts(q) {
		for _, m := range identifier.FindAllString(t[1], -1) {
			out = append(out, fmt.Sprintf("%s%s holds the identifier %q; say what it means instead", at, t[0], m))
		}
	}
	return out
}

func noSectionTags(q Question, at string) []string {
	var out []string
	for _, t := range texts(q) {
		for _, m := range tag.FindAllStringSubmatch(t[1], -1) {
			if m[1] != "" || checkbox.MatchString(m[0]) {
				continue
			}
			out = append(out, fmt.Sprintf("%s%s holds the bracketed tag %q; drop it", at, t[0], m[0]))
		}
	}
	return out
}

func oneAsk(q Question, at string) []string {
	if n := len(asks.FindAllString(q.Question, -1)); n > 1 {
		return []string{fmt.Sprintf("%sthe question holds %d asks; ask one", at, n)}
	}
	return nil
}

func optionConsequence(q Question, at string) []string {
	var out []string
	for i, o := range q.Options {
		switch d := strings.TrimSpace(o.Description); {
		case d == "":
			out = append(out, fmt.Sprintf("%soption %d has no consequence; say what choosing it does", at, i+1))
		case !limit.MatchString(d):
			out = append(out, fmt.Sprintf("%soption %d has no stated limit; say what it does not protect against", at, i+1))
		}
	}
	return out
}
