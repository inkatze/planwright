package service

import (
	"errors"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
	"syscall"
)

func peer(c *net.UnixConn) (*syscall.Ucred, error) {
	var cred *syscall.Ucred
	err := control(c, func(fd int) (err error) {
		cred, err = syscall.GetsockoptUcred(fd, syscall.SOL_SOCKET, syscall.SO_PEERCRED)
		return err
	})
	return cred, err
}

// ownUser refuses a connection whose other end is another user's.
func ownUser(c *net.UnixConn) error {
	cred, err := peer(c)
	if err != nil {
		return err
	}
	if int(cred.Uid) != os.Getuid() {
		return fmt.Errorf("service: the socket's other end belongs to user %d", cred.Uid)
	}
	return nil
}

func peerPID(c *net.UnixConn) (int, error) {
	cred, err := peer(c)
	if err != nil {
		return 0, err
	}
	return int(cred.Pid), nil
}

func parentOf(pid int) (int, error) {
	b, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid))
	if err != nil {
		return 0, err
	}
	// The command name, in parentheses, can hold anything.
	s := string(b)
	f := strings.Fields(s[strings.LastIndexByte(s, ')')+1:])
	if len(f) < 2 {
		return 0, errors.New("service: an unreadable process record")
	}
	return strconv.Atoi(f[1])
}

// scopeOf is the control group a process runs in, which it keeps when it
// leaves its parent. Its user can still move it to another.
func scopeOf(pid int) (string, error) {
	b, err := os.ReadFile(fmt.Sprintf("/proc/%d/cgroup", pid))
	return strings.TrimSpace(string(b)) + "/", err
}
