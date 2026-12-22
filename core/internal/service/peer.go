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
	owned := d.owned()
	if len(owned) == 0 {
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
	pgid, err := syscall.Getpgid(pid)
	if err != nil {
		return "", errors.New("the calling process ended before the daemon could place it")
	}
	for _, w := range owned {
		if w.pid == pgid || (scope != "" && strings.Contains(scope, "/"+scopeName(w.session)+".scope")) {
			return w.session, nil
		}
	}
	for at, n := pid, 0; at > 1 && n < maxAncestors; n++ {
		for _, w := range owned {
			if w.pid == at {
				return w.session, nil
			}
		}
		if at, err = parentOf(at); err != nil {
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
