// Package tiers resolves the model and effort a launch starts at, by its
// launch kind and the step it runs, as scripts/allocation-select.sh and the
// step rule of scripts/allocation-adapt.sh do.
//
// While its live switch is off the script's answer stands, and this package
// only compares its own with it.
package tiers

import (
	"context"
	"embed"
	"fmt"
	"regexp"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/slicecode"
)

//go:embed *
var files embed.FS

// Code is the digest of this package's own files.
var Code = slicecode.Digest(files)

// The columns of a tier, by the names the comparison uses.
const (
	model   = "model"
	effort  = "effort"
	command = "command"
)

// Slice is the resolver's live switch: off when merged.
var Slice = liveswitch.Slice{
	Name:      "model-tiers",
	GoLive:    "15.1",
	Kind:      liveswitch.Replaces,
	Fields:    []string{model, effort, command},
	WindowKey: liveswitch.WindowAfterEngine,
	Package:   "core/internal/tiers",
	Code:      Code,
}

const (
	inherit = "inherit"
	unset   = "unset"
	// noColumn marks a column the key does not carry.
	noColumn = "-"

	exitUsage = 2
)

// The rosters, cheapest first. A launch starts at any model but the dearest,
// which escalation alone reaches.
var (
	models  = []string{"haiku", "sonnet", "opus", "fable"}
	efforts = []string{"low", "medium", "high"}
	// commands are what a dispatch can start; none is a step.
	commands = []string{"execute-task", "orchestrate", "drain"}
)

func startModels() []string { return models[:len(models)-1] }

// row is one selection key: its shipped tier, and the command it dispatches,
// empty for a surface that dispatches none. Only such a surface has a model
// and effort of its own to inherit, and only a dispatching one has an older
// fleet_* setting to fall back to.
type row struct{ key, model, effort, command string }

var table = []row{
	{"execution", "opus", "high", "execute-task"},
	{"bookkeeping", "sonnet", "medium", "orchestrate"},
	{"drain", "sonnet", "low", "drain"},
	{"orchestrate_dispatch", inherit, inherit, ""},
	{"execute_step", inherit, inherit, ""},
	{"offload", inherit, inherit, ""},
}

// kindKeys is the selection key each launch kind starts under.
var kindKeys = map[string]string{
	"tower":           "orchestrate_dispatch",
	"orchestrator":    "bookkeeping",
	"worker":          "execution",
	"reviewer":        "execute_step",
	"ad-hoc":          "offload",
	"mission-control": "orchestrate_dispatch",
}

// steps are the step types a listing names. Any other step resolves too, and
// inherits until it is configured.
var steps = []string{"implementation", "polish", "self-review"}

var stepName = regexp.MustCompile(`^[a-z][a-z0-9-]{0,63}$`)

// RefusedError is a call or a setting the resolver refuses, with its exit code.
type RefusedError struct {
	Code int
	Err  error
}

func (r *RefusedError) Error() string { return r.Err.Error() }
func (r *RefusedError) Unwrap() error { return r.Err }

func misused(format string, args ...any) error {
	return &RefusedError{Code: exitUsage, Err: fmt.Errorf(format, args...)}
}

// Resolver reads tiers. Read gives a setting that takes one of values, or
// fallback where no layer sets it.
type Resolver struct {
	Read func(ctx context.Context, key, fallback string, values []string) (string, error)
}

func rowOf(key string) (row, error) {
	i := slices.IndexFunc(table, func(r row) bool { return r.key == key })
	if i < 0 {
		return row{}, misused("unknown selection key %q", key)
	}
	return table[i], nil
}

// column resolves one cell: the general setting, then for a dispatching key
// the older fleet_* one, then what ships.
func (r *Resolver) column(ctx context.Context, w row, col string) (string, error) {
	var values []string
	var ships string
	switch col {
	case model:
		values, ships = startModels(), w.model
	case effort:
		values, ships = efforts, w.effort
	case command:
		if w.command == "" {
			return "", misused("key %q does not carry the column %q", w.key, col)
		}
		values, ships = commands, w.command
	default:
		return "", misused("unknown column %q", col)
	}
	general := append(slices.Clone(values), unset)
	if w.command == "" {
		general = append(general, inherit)
	}
	v, err := r.Read(ctx, "allocation_"+col+"_"+w.key, unset, general)
	switch {
	case err != nil:
		return "", err
	case v != unset:
		return v, nil
	case w.command == "":
		return ships, nil
	}
	return r.Read(ctx, "fleet_"+col+"_"+w.key, ships, values)
}

func (r *Resolver) tier(ctx context.Context, w row) (m, e string, err error) {
	if m, err = r.column(ctx, w, model); err != nil {
		return "", "", err
	}
	e, err = r.column(ctx, w, effort)
	return m, e, err
}

func (r *Resolver) row(ctx context.Context, w row) (string, error) {
	m, e, err := r.tier(ctx, w)
	if err != nil {
		return "", err
	}
	c := noColumn
	if w.command != "" {
		if c, err = r.column(ctx, w, command); err != nil {
			return "", err
		}
	}
	return m + "\t" + e + "\t" + c + "\n", nil
}

// step resolves a step type's own tier, either column inherit where it is not
// configured.
func (r *Resolver) step(ctx context.Context, name string) (m, e string, err error) {
	if !stepName.MatchString(name) {
		return "", "", misused("%q is no step type", name)
	}
	suffix := strings.ReplaceAll(name, "-", "_")
	if m, err = r.Read(ctx, "allocation_model_step_"+suffix, inherit, append(slices.Clone(startModels()), inherit)); err != nil {
		return "", "", err
	}
	e, err = r.Read(ctx, "allocation_effort_step_"+suffix, inherit, append(slices.Clone(efforts), inherit))
	return m, e, err
}

// cheaper says whether the first tier costs strictly less: by its model, and
// by effort within one.
func cheaper(m1, e1, m2, e2 string) bool {
	if m1 != m2 {
		return slices.Index(models, m1) < slices.Index(models, m2)
	}
	return slices.Index(efforts, e1) < slices.Index(efforts, e2)
}

// kind resolves a launch kind's tier, lowered by its step's where that is
// strictly cheaper. A column the step leaves out is the kind's. A step never
// raises a launch, nor gives a tier to a kind that inherits one.
func (r *Resolver) kind(ctx context.Context, name, step string) (m, e string, err error) {
	key, ok := kindKeys[name]
	if !ok {
		return "", "", misused("unknown launch kind %q", name)
	}
	w, err := rowOf(key)
	if err != nil {
		return "", "", err
	}
	if m, e, err = r.tier(ctx, w); err != nil || step == "" {
		return m, e, err
	}
	sm, se, err := r.step(ctx, step)
	if err != nil || m == inherit || e == inherit {
		return m, e, err
	}
	if sm == inherit {
		sm = m
	}
	if se == inherit {
		se = e
	}
	if cheaper(sm, se, m, e) {
		return sm, se, nil
	}
	return m, e, nil
}

// Answer answers one call as scripts/allocation-select.sh does: resolve <key>
// <column>, select <key>, list, step-tier <step> and list-steps; and kind
// <launch kind> [<step>], the tier a launch starts at. An error comes with no
// answer.
func (r *Resolver) Answer(ctx context.Context, args ...string) (string, error) {
	verb := ""
	if len(args) > 0 {
		verb, args = args[0], args[1:]
	}
	pair := func(m, e string, err error) (string, error) {
		if err != nil {
			return "", err
		}
		return m + "\t" + e + "\n", nil
	}
	switch {
	case verb == "resolve" && len(args) == 2:
		w, err := rowOf(args[0])
		if err != nil {
			return "", err
		}
		v, err := r.column(ctx, w, args[1])
		if err != nil {
			return "", err
		}
		return v + "\n", nil
	case verb == "select" && len(args) == 1:
		w, err := rowOf(args[0])
		if err != nil {
			return "", err
		}
		return r.row(ctx, w)
	case verb == "step-tier" && len(args) == 1:
		return pair(r.step(ctx, args[0]))
	case verb == "kind" && len(args) == 1:
		return pair(r.kind(ctx, args[0], ""))
	case verb == "kind" && len(args) == 2:
		return pair(r.kind(ctx, args[0], args[1]))
	case verb == "list" && len(args) == 0:
		var all strings.Builder
		for _, w := range table {
			line, err := r.row(ctx, w)
			if err != nil {
				return "", err
			}
			all.WriteString(w.key + "\t" + line)
		}
		return all.String(), nil
	case verb == "list-steps" && len(args) == 0:
		var all strings.Builder
		for _, s := range steps {
			line, err := pair(r.step(ctx, s))
			if err != nil {
				return "", err
			}
			all.WriteString(s + "\t" + line)
		}
		return all.String(), nil
	}
	return "", misused("usage: tiers resolve <key> <column> | select <key> | list | step-tier <step> | list-steps | kind <launch kind> [<step>]")
}

// Differs names the first column two answers to one call disagree on, empty
// when they are the same. An answer that is missing, or shaped otherwise,
// disagrees on the first.
func Differs(args []string, shell, core string) string {
	if shell == core {
		return ""
	}
	if len(args) == 3 && args[0] == "resolve" && slices.Contains(Slice.Fields, args[2]) {
		return args[2]
	}
	labels := 0
	if len(args) > 0 && strings.HasPrefix(args[0], "list") {
		labels = 1
	}
	a, b := strings.Split(shell, "\n"), strings.Split(core, "\n")
	for i := range min(len(a), len(b)) {
		x, y := strings.Split(a[i], "\t"), strings.Split(b[i], "\t")
		if len(x) != len(y) {
			return model
		}
		for c := range x {
			if x[c] != y[c] && c >= labels && c-labels < len(Slice.Fields) {
				return Slice.Fields[c-labels]
			}
		}
	}
	return model
}
