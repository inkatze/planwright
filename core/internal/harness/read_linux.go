package harness

import (
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"
)

// Read is the process pid as the kernel records it now.
func Read(pid int) (Process, error) {
	stat, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid))
	if err != nil {
		return Process{}, err
	}
	// The command name, in parentheses, can hold anything.
	s := string(stat)
	f := strings.Fields(s[strings.LastIndexByte(s, ')')+1:])
	if len(f) < 2 {
		return Process{}, errors.New("harness: an unreadable process record")
	}
	parent, err := strconv.Atoi(f[1])
	if err != nil {
		return Process{}, err
	}
	line, err := os.ReadFile(fmt.Sprintf("/proc/%d/cmdline", pid))
	if err != nil {
		return Process{}, err
	}
	return Process{parent, strings.ReplaceAll(strings.TrimRight(string(line), "\x00"), "\x00", " ")}, nil
}
