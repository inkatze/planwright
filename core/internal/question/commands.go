package question

import (
	"encoding/json"
	"errors"
	"strings"

	"mvdan.cc/sh/v3/syntax"
)

const fence = "```"

// Commands are the commands a question's text holds, in the order the
// operator reads them: each fenced code block's body, and each code span the
// shell parser reads as a command with an argument. A question that cannot
// be parsed, or holds a fence that never closes, is an error: what it holds
// cannot be worked out.
func Commands(input json.RawMessage) ([]string, error) {
	qs, err := parse(input)
	if err != nil {
		return nil, err
	}
	var out []string
	for _, q := range qs {
		for _, t := range texts(q) {
			cmds, err := commandsIn(t[1])
			if err != nil {
				return nil, errors.New(t[0] + ": " + err.Error())
			}
			out = append(out, cmds...)
		}
	}
	return out, nil
}

// commandsIn reads one text: fenced blocks first, then the spans in what lies
// outside them.
func commandsIn(text string) ([]string, error) {
	var out []string
	var prose strings.Builder
	for {
		start := strings.Index(text, fence)
		if start < 0 {
			prose.WriteString(text)
			break
		}
		prose.WriteString(text[:start])
		rest := text[start+len(fence):]
		// The fence's own line names a language, never a command.
		_, body, ok := strings.Cut(rest, "\n")
		if !ok {
			return nil, errors.New("a code fence never closes")
		}
		block, after, ok := strings.Cut(body, fence)
		if !ok {
			return nil, errors.New("a code fence never closes")
		}
		out = append(out, block)
		text = after
	}
	for _, span := range spans(prose.String()) {
		if commandWithArgument(span) {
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
// given at least one argument. Text it cannot parse is no command.
func commandWithArgument(s string) bool {
	f, err := syntax.NewParser().Parse(strings.NewReader(s), "")
	if err != nil {
		return false
	}
	found := false
	syntax.Walk(f, func(n syntax.Node) bool {
		if c, ok := n.(*syntax.CallExpr); ok && len(c.Args) >= 2 {
			found = true
		}
		return !found
	})
	return found
}
