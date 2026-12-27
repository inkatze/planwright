package main

import (
	"os"

	"github.com/inkatze/planwright/core/internal/admission"
	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/credsrc"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	corehook "github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/launchrules"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/readiness"
	"github.com/inkatze/planwright/core/internal/recorder"
	"github.com/inkatze/planwright/core/internal/records"
	"github.com/inkatze/planwright/core/internal/redact"
	"github.com/inkatze/planwright/core/internal/reviewloop"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/sessions"
	stepmachine "github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/tiers"
)

// registered are the slices whose live switches the mechanism holds, one list
// for every command. The hook runs the sandbox profile in shadow only: nothing
// there asks its switch.
var registered = []liveswitch.Slice{
	{
		Name: question.Slice, GoLive: question.GoLive, Kind: liveswitch.NoPath,
		Package: "core/internal/question", Code: question.Code, RuleFiles: []string{question.RulesFile},
	},
	{
		Name: corehook.EngineSlice, GoLive: engineGoLive, Kind: liveswitch.Permission, WindowKey: liveswitch.WindowEngine,
		Package: "core/internal/engine", Code: engine.Code, Judging: floorJudges, RuleFiles: []string{"config/" + policy.Name}, Hold: engineHold,
	},
	judgedBy(sandbox.Slice, floorJudges...),
	service.Slice,
	judgedBy(stepmachine.Slice, liveswitch.Package{Path: "core/internal/recorder", Code: recorder.Code}),
	readiness.Slice,
	reviewloop.Slice,
	sessions.Slice,
	admission.Slice,
	tiers.Slice,
	records.Slice,
	launchrules.Slice,
}

// floorJudges are the packages that judge a floor disagreement: the floor, the
// hook that asks it, and what the floor reads a call, a credential's place and
// a token's shape with.
var floorJudges = []liveswitch.Package{
	{Path: "core/internal/floor", Code: floor.Code},
	{Path: "core/internal/hook", Code: corehook.Code},
	{Path: "core/internal/call", Code: call.Code},
	{Path: "core/internal/credsrc", Code: credsrc.Code},
	{Path: "core/internal/redact", Code: redact.Code},
}

// judgedBy registers s with the packages that judge its differences and that
// its own cannot name, since they import it.
func judgedBy(s liveswitch.Slice, judges ...liveswitch.Package) liveswitch.Slice {
	s.Judging = judges
	return s
}

// engineGoLive is the task that turns the engine's switch on.
const engineGoLive = "8.1"

// engineHold keeps the engine's switch off until the change that settles the
// last finding recorded for its go-live task removes it.
const engineHold = "the findings recorded for Task " + engineGoLive + " are not all settled"

// hostName names this host, "" where the system does not say, on which no
// sandbox proof answers.
func hostName() string {
	h, err := os.Hostname()
	if err != nil {
		return ""
	}
	return h
}
