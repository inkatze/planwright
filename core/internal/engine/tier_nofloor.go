//go:build planwright_nofloor

package engine

import (
	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
)

type absentFloor struct{}

// FloorTier here removes the floor's code home, for the broken-build harness
// alone. No release build sets this tag.
func FloorTier(*floor.Floor) Tier { return absentFloor{} }

func (absentFloor) Name() TierName                           { return TierFloor }
func (absentFloor) Judge(*call.Session, call.Call) *Verdict { return nil }
