package proc

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// ticks is the unit of a process's start time in /proc, which the kernel
// fixes at 100 a second for every program.
const ticks = 100

// thisBoot is a boot's id and start: a start time counts from it, so alone it
// would repeat after a restart.
type thisBoot struct {
	id string
	at time.Time
}

var boot = sync.OnceValues(func() (thisBoot, error) {
	id, err := os.ReadFile("/proc/sys/kernel/random/boot_id")
	if err != nil {
		return thisBoot{}, err
	}
	stat, err := os.ReadFile("/proc/stat")
	if err != nil {
		return thisBoot{}, err
	}
	for line := range strings.Lines(string(stat)) {
		if v, ok := strings.CutPrefix(line, "btime "); ok {
			sec, err := strconv.ParseInt(strings.TrimSpace(v), 10, 64)
			return thisBoot{id: strings.TrimSpace(string(id)), at: time.Unix(sec, 0)}, err
		}
	}
	return thisBoot{}, errors.New("proc: /proc/stat names no boot time")
})

func dirOf(pid int) string { return "/proc/" + strconv.Itoa(pid) }

// record reads one of a process's files, ErrGone when the process has ended.
func record(pid int, name string) ([]byte, error) {
	b, err := os.ReadFile(filepath.Join(dirOf(pid), name)) //nolint:gosec // G304: a process id and a fixed name
	if ended(err) {
		return nil, fmt.Errorf("%w: %d", ErrGone, pid)
	}
	return b, err
}

func ended(err error) bool {
	return errors.Is(err, fs.ErrNotExist) || errors.Is(err, syscall.ESRCH)
}

func read(pid int) (Info, error) {
	stat, err := record(pid, "stat")
	if err != nil {
		return Info{}, err
	}
	// The name is in parentheses and may hold any byte, a parenthesis too.
	end := bytes.LastIndexByte(stat, ')')
	f := strings.Fields(string(stat[end+1:]))
	const state, ppid, pgid, start = 0, 1, 2, 19
	if end < 0 || len(f) <= start {
		return Info{}, fmt.Errorf("%w: /proc/%d/stat", ErrUnclear, pid)
	}
	b, err := boot()
	if err != nil {
		return Info{}, err
	}
	at, err := strconv.ParseInt(f[start], 10, 64)
	if err != nil {
		return Info{}, err
	}
	in := Info{
		PID: pid, Start: b.id + ":" + f[start], Zombie: f[state] == "Z" || f[state] == "X",
		Started: b.at.Add(time.Duration(at) * time.Second / ticks),
	}
	if in.PPID, err = strconv.Atoi(f[ppid]); err != nil {
		return Info{}, err
	}
	if in.PGID, err = strconv.Atoi(f[pgid]); err != nil {
		return Info{}, err
	}
	in.UID, err = owner(pid)
	return in, err
}

// owner reads the real user of a process. The owner of its /proc directory
// is root for one that shows no memory, whoever runs it.
func owner(pid int) (int, error) {
	status, err := record(pid, "status")
	if err != nil {
		return 0, err
	}
	for line := range strings.Lines(string(status)) {
		if v, ok := strings.CutPrefix(line, "Uid:"); ok {
			if f := strings.Fields(v); len(f) > 0 {
				return strconv.Atoi(f[0])
			}
		}
	}
	return 0, fmt.Errorf("%w: /proc/%d/status names no user", ErrUnclear, pid)
}

func list() ([]Info, error) {
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return nil, err
	}
	var out []Info
	for _, e := range entries {
		pid, err := strconv.Atoi(e.Name())
		if err != nil || pid <= 1 {
			continue
		}
		in, err := read(pid)
		if errors.Is(err, ErrGone) {
			continue
		}
		if err != nil {
			return nil, err
		}
		if in.UID == os.Getuid() {
			out = append(out, in)
		}
	}
	return out, nil
}

func environ(pid int) ([]string, bool) {
	b, err := record(pid, "environ")
	if err != nil {
		return nil, false
	}
	return strings.Split(string(b), "\x00"), true
}

func holding(ctx context.Context, dir string, since time.Time) ([]int, error) {
	all, err := list()
	if err != nil {
		return nil, err
	}
	var out []int
	for _, p := range all {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if p.Zombie {
			continue
		}
		holds, err := opens(p.PID, dir)
		switch {
		case holds:
			out = append(out, p.PID)
		case err != nil && !p.Started.Before(since):
			return nil, fmt.Errorf("%w: what pid %d has open: %w", ErrUnclear, p.PID, err)
		}
	}
	return out, nil
}

// opens reports whether the process has its working directory or an open file
// inside dir. A process that ended meanwhile has neither.
func opens(pid int, dir string) (bool, error) {
	fds := filepath.Join(dirOf(pid), "fd")
	entries, err := os.ReadDir(fds)
	if ended(err) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	links := []string{filepath.Join(dirOf(pid), "cwd")}
	for _, e := range entries {
		links = append(links, filepath.Join(fds, e.Name()))
	}
	for _, l := range links {
		p, err := os.Readlink(l)
		if ended(err) {
			continue
		}
		if err != nil {
			return false, err
		}
		if inside(p, dir) {
			return true, nil
		}
	}
	return false, nil
}

// send holds the process open while it checks and signals it, so its pid
// cannot be reused between the two.
func send(id ID, sig syscall.Signal) error {
	fd, err := unix.PidfdOpen(id.PID, 0)
	if errors.Is(err, unix.ESRCH) {
		return fmt.Errorf("%w: %d", ErrGone, id.PID)
	}
	if err != nil {
		return checked(id, sig, syscall.Kill)
	}
	defer unix.Close(fd)
	return checked(id, sig, func(_ int, sig syscall.Signal) error {
		return unix.PidfdSendSignal(fd, sig, nil, 0)
	})
}
