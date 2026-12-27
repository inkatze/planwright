package supervisor

import "golang.org/x/sys/unix"

// The kernel's process state and flag, from sys/proc.h, of a process that has
// ended and of one on its way out, which runs no more of its program.
const (
	stateZombie = 5
	flagExiting = 0x2000
)

// groupEnded reports whether no process of the group runs any more. macOS
// refuses to signal a group whose processes are all exiting or unreaped with
// the EPERM it gives for another user's live process, so only the process table
// tells the two apart.
func groupEnded(pgid int) bool {
	ks, err := unix.SysctlKinfoProcSlice("kern.proc.pgrp", pgid)
	if err != nil {
		return false
	}
	for i := range ks {
		if !processEnded(&ks[i]) {
			return false
		}
	}
	return true
}

func processEnded(k *unix.KinfoProc) bool {
	return k.Proc.P_stat == stateZombie || k.Proc.P_flag&flagExiting != 0
}
