package ledger

import (
	"bufio"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"regexp"
	"strings"

	"github.com/inkatze/planwright/core/internal/store"
)

// message is a prompt read for who wrote it; a zero one is nobody's message.
type message struct{ kind, sender, words string }

var (
	// between is how the harness hands a session another session's message.
	between  = regexp.MustCompile(`(?s)^(?:Another Claude session sent a message[^\n]*\n\s*)?<cross-session-message\b([^>]*)>\n?(.*)$`)
	senderOf = regexp.MustCompile(`\bfrom-name="([^"]*)"`)
	fromAt   = regexp.MustCompile(`\bfrom="([^"]*)"`)
)

const betweenEnd = "</cross-session-message>"

// notices begin what the harness and planwright themselves write to a session
// as a prompt: a wake of scripts/mc-wake.sh and an item the daemon delivers
// among them.
var notices = regexp.MustCompile(`^(?:<task-notification|<system-reminder|\[Cross-session |planwright inbox: an? |mission control \([a-z0-9-]+\): [0-9]+ event\(s\) pending)`)

func sortOut(prompt string) message {
	text := strings.TrimSpace(prompt)
	if text == "" || notices.MatchString(text) {
		return message{}
	}
	m := between.FindStringSubmatch(text)
	if m == nil {
		return message{store.FromOperator, store.Operator, prompt}
	}
	words := m[2]
	if i := strings.LastIndex(words, betweenEnd); i >= 0 {
		words = words[:i]
	}
	for _, re := range []*regexp.Regexp{senderOf, fromAt} {
		if who := re.FindStringSubmatch(m[1]); len(who) > 1 && who[1] != "" {
			return message{store.FromSession, who[1], strings.TrimSpace(words)}
		}
	}
	return message{store.FromSession, "a session", strings.TrimSpace(words)}
}

// firstMessage reports whether a session's transcript holds no message to it
// yet, one that does not exist included.
func firstMessage(transcript string) (bool, error) {
	f, err := os.Open(transcript) //nolint:gosec // G304: the transcript the harness names
	if errors.Is(err, fs.ErrNotExist) {
		return true, nil
	}
	if err != nil {
		return false, err
	}
	defer func() { _ = f.Close() }()
	for r := bufio.NewReader(f); ; {
		line, err := r.ReadBytes('\n')
		var entry struct {
			Type string `json:"type"`
		}
		if json.Unmarshal(line, &entry) == nil && entry.Type == "user" {
			return false, nil
		}
		if errors.Is(err, io.EOF) {
			return true, nil
		}
		if err != nil {
			return false, err
		}
	}
}
