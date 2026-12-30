// Package questioncommands reads the commands a question bound for the operator
// holds, for the engine, which returns a question whose command its session may
// run itself. It is no part of the question check, whose trial is keyed on that
// check's own package.
package questioncommands

import (
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"

	"mvdan.cc/sh/v3/syntax"

	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/shellparse"
)

const fence = "```"

// Commands are the commands a question's texts hold, each text's blocks and
// then its spans: the body of each backtick-fenced code block that is
// untagged or tagged with one of shellTags, and each code span the shell
// parser reads as a command with an argument. A question that cannot be
// parsed, holds a fence that never closes, or a span past the parsing limit,
// is an error: what it holds cannot be worked out.
func Commands(input json.RawMessage) ([]string, error) {
	qs, err := question.Parse(input)
	if err != nil {
		return nil, err
	}
	var out []string
	for _, q := range qs {
		for _, t := range question.Texts(q) {
			cmds, err := commandsIn(t[1])
			if err != nil {
				return nil, fmt.Errorf("%s: %w", t[0], err)
			}
			out = append(out, cmds...)
		}
	}
	return out, nil
}

// shellTags are the info strings of a fenced block that shows commands; an
// untagged block shows them too.
var shellTags = []string{"", "sh", "bash", "shell", "console"}

// fenceOpen reads line as a fence's opening, as Markdown does: at most three
// spaces in, three or more backticks, and an info string holding none. It
// gives the fence's backticks and the info string's first word.
func fenceOpen(line string) (ticks, tag string, ok bool) {
	t := strings.TrimLeft(line, " ")
	if len(line)-len(t) > 3 || !strings.HasPrefix(t, fence) {
		return "", "", false
	}
	info := strings.TrimLeft(t, "`")
	if strings.Contains(info, "`") {
		return "", "", false
	}
	tag, _, _ = strings.Cut(strings.TrimSpace(info), " ")
	return t[:len(t)-len(info)], strings.ToLower(tag), true
}

// fenceCloses reports whether line closes a fence opened with ticks.
func fenceCloses(line, ticks string) bool {
	t := strings.TrimLeft(line, " ")
	return len(line)-len(t) <= 3 && strings.HasPrefix(t, ticks) && strings.TrimSpace(strings.TrimLeft(t, "`")) == ""
}

// commandsIn reads one text: fenced blocks in a shell language or untagged
// first, then the spans in what lies outside every block. Backticks that
// open no fence, such as a triple-backtick span within a line, are prose.
func commandsIn(text string) ([]string, error) {
	var out []string
	var prose strings.Builder
	lines := strings.SplitAfter(text, "\n")
	for i := 0; i < len(lines); i++ {
		ticks, tag, ok := fenceOpen(strings.TrimSuffix(lines[i], "\n"))
		if !ok {
			prose.WriteString(lines[i])
			continue
		}
		var block strings.Builder
		closed := false
		for i++; i < len(lines); i++ {
			if fenceCloses(strings.TrimSuffix(lines[i], "\n"), ticks) {
				closed = true
				break
			}
			block.WriteString(lines[i])
		}
		if !closed {
			return nil, errors.New("a code fence never closes")
		}
		if slices.Contains(shellTags, tag) {
			out = append(out, block.String())
		}
	}
	for _, span := range spans(prose.String()) {
		held, err := commandWithArgument(span)
		if err != nil {
			return nil, err
		}
		if held {
			out = append(out, span)
		}
	}
	return out, nil
}

// spans are the single-backtick code spans of text.
func spans(text string) []string {
	var out []string
	for {
		start := strings.IndexByte(text, '`')
		if start < 0 {
			return out
		}
		end := strings.IndexByte(text[start+1:], '`')
		if end < 0 {
			return out
		}
		out = append(out, text[start+1:start+1+end])
		text = text[start+1+end+1:]
	}
}

// commandWithArgument reports whether the shell parser reads s as a command
// given at least one argument. Text it cannot parse is no command, but text
// past the parsing limit is an error: what it is cannot be worked out.
func commandWithArgument(s string) (bool, error) {
	f, err := shellparse.Parse(s)
	if err != nil {
		if !errors.Is(err, shellparse.ErrLimit) {
			err = nil
		}
		return false, err
	}
	found := false
	syntax.Walk(f, func(n syntax.Node) bool {
		if c, ok := n.(*syntax.CallExpr); ok && len(c.Args) >= 2 {
			found = true
		}
		return !found
	})
	return found, nil
}
