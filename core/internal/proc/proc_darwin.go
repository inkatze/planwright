package proc

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// zombie is SZOMB in the kernel's process states.
const zombie = 5

func read(pid int) (Info, error) {
	k, err := unix.SysctlKinfoProc("kern.proc.pid", pid)
	// The kernel answers an unknown pid with an empty record, which the
	// wrapper reports as an input error.
	if errors.Is(err, unix.EIO) || errors.Is(err, unix.ESRCH) {
		return Info{}, fmt.Errorf("%w: %d", ErrGone, pid)
	}
	if err != nil {
		return Info{}, err
	}
	in := infoOf(k)
	if in.PID != pid {
		return Info{}, fmt.Errorf("%w: %d", ErrGone, pid)
	}
	return in, nil
}

func infoOf(k *unix.KinfoProc) Info {
	at := k.Proc.P_starttime
	return Info{
		PID: int(k.Proc.P_pid), Start: fmt.Sprintf("%d.%06d", at.Sec, at.Usec),
		PPID: int(k.Eproc.Ppid), PGID: int(k.Eproc.Pgid), UID: int(k.Eproc.Pcred.P_ruid),
		Zombie: k.Proc.P_stat == zombie, Started: time.Unix(at.Sec, int64(at.Usec)*int64(time.Microsecond)),
	}
}

func list() ([]Info, error) {
	ks, err := unix.SysctlKinfoProcSlice("kern.proc.ruid", os.Getuid())
	if err != nil {
		return nil, err
	}
	var out []Info
	for i := range ks {
		if in := infoOf(&ks[i]); in.PID > 1 {
			out = append(out, in)
		}
	}
	return out, nil
}

// environ reads a process's starting environment. The system leaves it out for
// its own programs, which reads as not shown.
func environ(pid int) ([]string, bool) {
	b, err := unix.SysctlRaw("kern.procargs2", pid)
	if err != nil || len(b) < 4 {
		return nil, false
	}
	argc := int(binary.NativeEndian.Uint32(b))
	b = b[4:]
	end := bytes.IndexByte(b, 0)
	if end < 0 {
		return nil, false
	}
	// The executable's path is padded with zero bytes before the arguments.
	f := strings.Split(string(bytes.TrimLeft(b[end:], "\x00")), "\x00")
	if argc >= len(f) || strings.Join(f[argc:], "") == "" {
		return nil, false
	}
	return f[argc:], true
}

func holding(ctx context.Context, dir string, _ time.Time) ([]int, error) {
	cmd := exec.CommandContext(ctx, "/usr/sbin/lsof", "-n", "-P", "-w", "-u", strconv.Itoa(os.Getuid()), "-F", "pn") //nolint:gosec // G204: a fixed command and this user's id
	out, err := cmd.Output()
	// lsof exits 1 when any one process would not answer, with the rest
	// listed; it always lists this process.
	if !bytes.Contains(out, []byte("p"+strconv.Itoa(os.Getpid())+"\n")) {
		return nil, fmt.Errorf("%w: lsof did not list this process: %w", ErrUnclear, errors.Join(err, ctx.Err()))
	}
	var pids []int
	pid := 0
	for line := range strings.Lines(string(out)) {
		line = strings.TrimSuffix(line, "\n")
		switch {
		case strings.HasPrefix(line, "p"):
			if pid, err = strconv.Atoi(line[1:]); err != nil {
				return nil, fmt.Errorf("%w: lsof wrote %q", ErrUnclear, line)
			}
		case strings.HasPrefix(line, "n") && inside(line[1:], dir):
			if len(pids) == 0 || pids[len(pids)-1] != pid {
				pids = append(pids, pid)
			}
		}
	}
	return pids, nil
}

func send(id ID, sig syscall.Signal) error { return checked(id, sig, syscall.Kill) }
