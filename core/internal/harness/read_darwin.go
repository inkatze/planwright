package harness

import (
	"context"
	"errors"
	"os/exec"
	"strconv"
	"strings"
)

// Read is the process pid as the kernel records it now.
func Read(pid int) (Process, error) {
	//nolint:gosec // G204: a fixed command and a process id.
	b, err := exec.CommandContext(context.Background(), "/bin/ps", "-ww", "-o", "ppid=,command=", "-p", strconv.Itoa(pid)).Output()
	if err != nil {
		return Process{}, err
	}
	parent, command, ok := strings.Cut(strings.TrimSpace(string(b)), " ")
	if !ok {
		return Process{}, errors.New("harness: an unreadable process record")
	}
	id, err := strconv.Atoi(parent)
	return Process{id, strings.TrimLeft(command, " ")}, err
}
