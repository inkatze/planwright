package ledger

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/mask"
	"github.com/inkatze/planwright/core/internal/store"
)

var errNotKept = errors.New("ledger: the ledger keeps no messages here yet, so the message is not kept aside")

// Aside is the folder beside the store that takes a message the store could
// not, a file each, until it can. It exists only once the ledger is live.
type Aside struct{ Dir string }

// Begin makes the folder.
func (a Aside) Begin() error { return os.MkdirAll(a.Dir, 0o700) }

// Keep writes a message to the folder under an id of its own.
func (a Aside) Keep(in store.Arrival, now time.Time) error {
	if _, err := os.Stat(a.Dir); errors.Is(err, fs.ErrNotExist) {
		return errNotKept
	}
	in.Words = mask.Text(in.Words)
	if mask.Shaped(in.Words) {
		in.Words = "[words that could not be masked]"
	}
	in.At = now
	for id := now.UnixNano(); ; id++ {
		in.ID = fmt.Sprintf("req-%d", id)
		body, err := json.Marshal(in)
		if err != nil {
			return err
		}
		f, err := os.CreateTemp(a.Dir, ".new-*")
		if err != nil {
			return err
		}
		_, err = f.Write(body)
		if err = errors.Join(err, f.Sync(), f.Close()); err == nil {
			// A link takes no name another message has.
			err = os.Link(f.Name(), a.file(in.ID))
		}
		if gone := os.Remove(f.Name()); gone != nil {
			err = errors.Join(err, gone)
		}
		if !errors.Is(err, fs.ErrExist) {
			return err
		}
	}
}

// Waiting are the messages in the folder, oldest first. A file that cannot be
// read is an error beside the ones that can.
func (a Aside) Waiting() ([]store.Arrival, error) {
	entries, err := os.ReadDir(a.Dir)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var out []store.Arrival
	var errs []error
	for _, e := range entries {
		id, ok := strings.CutSuffix(e.Name(), ".json")
		if !ok || strings.HasPrefix(e.Name(), ".") {
			continue
		}
		var in store.Arrival
		body, err := os.ReadFile(filepath.Join(a.Dir, e.Name()))
		if errors.Is(err, fs.ErrNotExist) {
			// Another call took it in since the folder was listed.
			continue
		}
		if err == nil {
			err = json.Unmarshal(body, &in)
		}
		if err == nil && in.ID != id {
			err = errors.New("it holds another message's id")
		}
		if err != nil {
			errs = append(errs, fmt.Errorf("ledger: the message kept in %s: %w", e.Name(), err))
			continue
		}
		out = append(out, in)
	}
	return out, errors.Join(errs...)
}

// Done removes a message the store has taken, which another call may have done.
func (a Aside) Done(id string) error {
	if err := os.Remove(a.file(id)); !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}

func (a Aside) file(id string) string { return filepath.Join(a.Dir, id+".json") }
