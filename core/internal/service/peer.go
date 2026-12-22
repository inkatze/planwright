package service

import (
	"encoding/json"
	"errors"
	"net"
	"strings"
	"syscall"

	"github.com/inkatze/planwright/core/internal/store"
)

// maxAncestors bounds the walk from a caller up to the worker it runs under.
const maxAncestors = 128

// control runs f on a connection's descriptor.
func control(c *net.UnixConn, f func(fd int) error) error {
	raw, err := c.SyscallConn()
	if err != nil {
		return err
	}
	var ferr error
	if err := raw.Control(func(fd uintptr) { ferr = f(int(fd)) }); err != nil {
		return err
	}
	return ferr
}

// workerOf is the session of the daemon's own worker the caller runs under,
// "" for none. The daemon started that worker, so its record names the
// session whatever the call says. While the daemon owns workers a caller it
// cannot place is refused: it may be one of theirs.
func (d *Daemon) workerOf(c *net.UnixConn) (string, error) {
	workers := d.owned()
	if len(workers) == 0 {
		return "", nil
	}
	pid, err := peerPID(c)
	if err != nil || pid <= 0 {
		return "", errors.New("the daemon cannot tell which process is calling")
	}
	scope, err := scopeOf(pid)
	if err != nil {
		return "", errors.New("the calling process ended before the daemon could place it")
	}
	group, err := syscall.Getpgid(pid)
	if err != nil {
		return "", errors.New("the calling process ended before the daemon could place it")
	}
	return place(workers, calling{pid: pid, group: group, scope: scope, parent: parentOf})
}

// calling is where the calling process runs, as the kernel tells it.
type calling struct {
	pid, group int
	// scope is its control group, "" on a host that has none.
	scope  string
	parent func(pid int) (int, error)
}

// place is the session of the worker the caller runs under, "" for none. A
// process can join another's group, so one that its scope, its parents and its
// group do not all leave to a single worker is refused.
func place(workers []*owned, c calling) (string, error) {
	named := map[string]bool{}
	under, err := above(workers, c)
	if err != nil {
		return "", err
	}
	if under != "" {
		named[under] = true
	}
	for _, w := range workers {
		if w.pid == c.group || (c.scope != "" && strings.Contains(c.scope, "/"+scopeName(w.session)+".scope")) {
			named[w.session] = true
		}
	}
	if len(named) > 1 {
		return "", errors.New("the calling process runs under two of the daemon's workers, so the daemon cannot tell which one calls")
	}
	for session := range named {
		return session, nil
	}
	return "", nil
}

// above is the session of the worker that is the caller or the nearest of its
// parents, "" for none. One with more parents than the walk takes may be a
// worker's, so it is refused.
func above(workers []*owned, c calling) (string, error) {
	for at, n := c.pid, 0; at > 1; n++ {
		if n == maxAncestors {
			return "", errors.New("the calling process has more parents than the daemon looks through")
		}
		for _, w := range workers {
			if w.pid == at {
				return w.session, nil
			}
		}
		var err error
		if at, err = c.parent(at); err != nil {
			return "", errors.New("the daemon cannot trace the calling process")
		}
	}
	return "", nil
}

// caller is the session a call acts for: the daemon's own worker it runs
// under, or the one the harness's payload names.
func caller(payload []byte, worker string) (string, error) {
	if worker != "" {
		return worker, nil
	}
	return store.SessionID(payload)
}

// asSession is the payload as the harness gives it to session, or as it is
// when session is "" or already the one it names. A payload that cannot be
// read stays so, and is judged as unreadable.
func asSession(payload []byte, session string) []byte {
	if session == "" {
		return payload
	}
	if id, err := store.SessionID(payload); err == nil && id == session {
		return payload
	}
	var fields map[string]json.RawMessage
	if json.Unmarshal(payload, &fields) != nil {
		return payload
	}
	for k := range fields {
		if strings.EqualFold(k, "session_id") {
			delete(fields, k)
		}
	}
	id, err := json.Marshal(session)
	if err != nil {
		return nil
	}
	fields["session_id"] = id
	b, err := json.Marshal(fields)
	if err != nil {
		return nil
	}
	return b
}
