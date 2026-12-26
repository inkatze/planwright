package supervisor

// groupEnded is asked of a group that refused a signal. Linux signals a group
// of unreaped processes without error, so a refusal is a live process's.
func groupEnded(int) bool { return false }
