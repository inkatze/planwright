package supervisor

import (
	"io"
	"os/exec"
	"syscall"
	"testing"

	"golang.org/x/sys/unix"
)

// A group with a live process is never taken for an ended one: this process's
// own, launchd's, which another user owns, and one whose leader is a zombie
// beside a live member.
func TestAGroupWithALiveProcessHasNotEnded(t *testing.T) {
	leader, endLeader := inGroup(t, 0)
	pgid := leader.Process.Pid
	member, endMember := inGroup(t, pgid)
	if err := endLeader.Close(); err != nil {
		t.Fatal(err)
	}
	unreaped(t, pgid)
	for name, id := range map[string]int{"this process's": syscall.Getpgrp(), "launchd's": 1, "a zombie leader's with a live member": pgid} {
		if groupEnded(id) {
			t.Errorf("%s group, %d, was taken for ended", name, id)
		}
	}

	if err := endMember.Close(); err != nil {
		t.Fatal(err)
	}
	if err := member.Wait(); err != nil {
		t.Fatal(err)
	}
	if !groupEnded(pgid) {
		t.Error("a group left with its zombie leader was not taken for ended")
	}
	if err := leader.Wait(); err != nil {
		t.Error(err)
	}
}

// inGroup starts a process in the group pgid, or leading its own for 0, that
// ends once its input is closed, by the test or by the test's own end.
func inGroup(t *testing.T, pgid int) (*exec.Cmd, io.Closer) {
	t.Helper()
	c := exec.CommandContext(t.Context(), "/bin/cat")
	c.SysProcAttr = &syscall.SysProcAttr{Setpgid: true, Pgid: pgid}
	in, err := c.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	return c, in
}

// A process on its way out keeps a running state for a moment, and is told by
// its flag; one that is stopped or sleeping is still there.
func TestAProcessHasEndedOnceItIsExiting(t *testing.T) {
	const running, sleeping, stopped = 2, 3, 4
	for name, c := range map[string]struct {
		stat  int8
		flag  int32
		ended bool
	}{
		"running":  {stat: running},
		"sleeping": {stat: sleeping},
		"stopped":  {stat: stopped},
		"exiting":  {stat: running, flag: 0x2000, ended: true},
		"zombie":   {stat: 5, ended: true},
	} {
		var k unix.KinfoProc
		k.Proc.P_stat, k.Proc.P_flag = c.stat, c.flag
		if got := processEnded(&k); got != c.ended {
			t.Errorf("a %s process: ended %v, want %v", name, got, c.ended)
		}
	}
}
