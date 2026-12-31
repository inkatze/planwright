package sandbox

import (
	"context"
	"errors"

	"github.com/inkatze/planwright/core/internal/liveswitch"
)

// Slice is the profile's live switch: off when merged, turned on by the core
// once the profile's own shadow window closes clean, on its one program
// first and then everywhere.
var Slice = liveswitch.Slice{
	Name:      "sandbox-profile",
	GoLive:    "7.1",
	Kind:      liveswitch.Permission,
	Program:   "planwright",
	WindowKey: liveswitch.WindowSandboxProfile,
	Package:   "core/internal/sandbox",
	Code:      Code,
	Unread:    true,
}

// ForLaunch is the profile a launch of program runs under, or none while the
// switch is off for that program: a launch with no profile keeps the
// settings it ran with before this slice merged. live reads the switch, as
// the live-switch mechanism's Live does.
func ForLaunch(ctx context.Context, live func(ctx context.Context, slice, program string) bool,
	program string, s Session, h Host) ([]byte, bool, error) {
	if live == nil {
		return nil, false, errors.New("sandbox: no live switch to read")
	}
	if !live(ctx, Slice.Name, program) {
		return nil, false, nil
	}
	b, err := Render(s, h)
	if err != nil {
		return nil, false, err
	}
	return b, true, nil
}
