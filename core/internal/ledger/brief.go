package ledger

import (
	"context"
	"errors"
	"fmt"
	"regexp"
	"strings"

	"github.com/inkatze/planwright/core/internal/store"
)

// The refusals of a launch.
var (
	// ErrServesNothing is a launch by a session that names no record.
	ErrServesNothing = errors.New("ledger: a session's launch names the record it serves, as a request:, follow-up:, spec:, duty:, release: or program: and its id")
	// ErrNotNamed is a text about a request that does not name it, so nothing
	// can set the request's words into it.
	ErrNotNamed = errors.New("ledger: the text does not name the request it is about, so it would carry a paraphrase alone")
)

// Launches holds a session's launch to the record it serves.
type Launches struct {
	Store *store.Store
	// Elsewhere finds the records the store does not hold itself, by kind: a
	// spec or a unit of one, a release, and the program of a mission control.
	Elsewhere map[string]func(ctx context.Context, id string) (bool, error)
}

// Brief gives a launch's brief with the words of each request it names set in.
// It refuses a launch by a session that names no record, or one that is not
// there, and one for a request its brief does not name. A launch by no session
// may name none.
func (l *Launches) Brief(ctx context.Context, launcher, program, serves, brief string) (string, error) {
	if launcher != "" {
		row, err := l.Store.Session(ctx, launcher)
		if err != nil {
			return "", err
		}
		if row != nil {
			program = row.Program
		}
		if serves == "" {
			return "", ErrServesNothing
		}
	}
	if serves != "" {
		if err := l.held(ctx, program, serves); err != nil {
			return "", err
		}
		if id, is := strings.CutPrefix(serves, "request:"); is && !Names(brief, id) {
			return "", fmt.Errorf("%w: %s", ErrNotNamed, id)
		}
	}
	return l.Store.SetWords(ctx, program, brief)
}

func (l *Launches) held(ctx context.Context, program, serves string) error {
	kind, id, _ := strings.Cut(serves, ":")
	find, elsewhere := l.Elsewhere[kind]
	var has bool
	var err error
	if elsewhere && id != "" {
		has, err = find(ctx, id)
	} else {
		has, err = l.Store.HasRecord(ctx, program, serves)
	}
	if err == nil && !has {
		err = fmt.Errorf("ledger: no record %s is there to launch a session for", serves)
	}
	return err
}

// Names reports whether a text names a request by its id.
func Names(text, id string) bool {
	return regexp.MustCompile(`\b` + regexp.QuoteMeta(id) + `\b`).MatchString(text)
}
