package service

import (
	"context"
	"net"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
)

// The local socket level and its peer-process option, which the standard
// library does not name.
const (
	solLocal     = 0
	localPeerPID = 2
)

// ownUser holds nothing more here: the socket and the directory it sits in
// are the user's alone, which macOS enforces on connect.
func ownUser(*net.UnixConn) error { return nil }

func peerPID(c *net.UnixConn) (int, error) {
	var pid int
	err := control(c, func(fd int) (err error) {
		pid, err = syscall.GetsockoptInt(fd, solLocal, localPeerPID)
		return err
	})
	return pid, err
}

func parentOf(pid int) (int, error) {
	//nolint:gosec // G204: a fixed command and a process id.
	b, err := exec.CommandContext(context.Background(), "/bin/ps", "-o", "ppid=", "-p", strconv.Itoa(pid)).Output()
	if err != nil {
		return 0, err
	}
	return strconv.Atoi(strings.TrimSpace(string(b)))
}

// scopeOf is empty: macOS has no control groups.
func scopeOf(int) (string, error) { return "", nil }
