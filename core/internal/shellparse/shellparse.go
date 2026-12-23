// Package shellparse is the one way the core parses shell text: Bash, within a
// parsing limit.
package shellparse

import (
	"errors"
	"regexp"
	"strings"

	"mvdan.cc/sh/v3/syntax"
)

// Limit is the parsing limit.
const Limit = 5_000

// ErrLimit is returned for text past the parsing limit, which is not parsed:
// what it does cannot be worked out.
var ErrLimit = errors.New("the text passes a parsing limit")

// Parse reads text as Bash, or returns ErrLimit past the parsing limit.
func Parse(text string) (*syntax.File, error) { return parse(text, Limit) }

// What counts toward the parsing limit.
const (
	marks     = "({[`&|#\x00"
	operators = "!~+-*%/^<>,?:="
)

var (
	reserved = regexp.MustCompile(`\\\r?\n|\b(?:if|elif|else|while|until|for|select|case|time|coproc|function)\b`)
	opening  = regexp.MustCompile(`[({[\x00]|\\\r?\n|\blet\b`)
)

// count is what the limit bounds in text, counted no further than just past limit.
func count(text string, limit int) int {
	n := len(reserved.FindAllStringIndex(text, limit+1))
	opened := len(text)
	if at := opening.FindStringIndex(text); at != nil {
		opened = at[0]
	}
	for i := 0; i < len(text) && n <= limit; i++ {
		if strings.IndexByte(marks, text[i]) >= 0 || i >= opened && strings.IndexByte(operators, text[i]) >= 0 {
			n++
		}
	}
	return n
}

func parse(text string, limit int) (*syntax.File, error) {
	if count(text, limit) > limit {
		return nil, ErrLimit
	}
	return syntax.NewParser(syntax.Variant(syntax.LangBash)).Parse(strings.NewReader(text), "")
}
