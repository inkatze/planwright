//go:build !planwright_allowall

package launchrules

// purposeVerdict judges the purpose. A list or a setting that cannot be read
// is no answer to a launch that turns on it.
func purposeVerdict(f Facts) verdict {
	switch {
	case !f.Asked, f.List == NoList:
		return passes
	case f.Purpose == Stated, f.Purpose == Taken, f.Purpose == Replayed:
		return passes
	case f.List == SettingUnreadable, f.Purpose == TakenUnreadable:
		return unreadable
	case f.List == ListUnreadable && f.Purpose != Without:
		return unreadable
	case f.List == ListRead && f.Purpose == OnList:
		return passes
	}
	return held
}

// taskVerdict judges the task a launch would start.
func taskVerdict(f Facts) verdict {
	switch {
	case !f.Asked, f.Task == NoTask, f.Task == NotHeld, f.Task == Dispatched, f.Task == OpenPull:
		return passes
	case f.Task == Undispatched:
		return held
	}
	return unreadable
}
