package tiers

import (
	"context"
	"errors"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// settings answers each setting from a map, else with the caller's fallback,
// and refuses a value the caller does not take, as the resolver does.
type settings map[string]string

func (s settings) read(_ context.Context, key, fallback string, values []string) (string, error) {
	v, ok := s[key]
	if !ok {
		return fallback, nil
	}
	if !slices.Contains(values, v) {
		return "", &RefusedError{Code: 4, Err: errors.New(key + " is malformed")}
	}
	return v, nil
}

func shipped() settings {
	return settings{"allocation_model_step_polish": "sonnet", "allocation_model_step_self_review": "sonnet"}
}

func (s settings) with(kv ...string) settings {
	for i := 0; i < len(kv); i += 2 {
		s[kv[i]] = kv[i+1]
	}
	return s
}

func answer(s settings, args ...string) (string, error) {
	return (&Resolver{Read: s.read}).Answer(context.Background(), args...)
}

func TestTheTableResolvesByKey(t *testing.T) {
	for _, tc := range []struct {
		name string
		set  settings
		args string
		want string
	}{
		{"a unit's work", shipped(), "select execution", "opus\thigh\texecute-task\n"},
		{"bookkeeping", shipped(), "select bookkeeping", "sonnet\tmedium\torchestrate\n"},
		{"the drain", shipped(), "select drain", "sonnet\tlow\tdrain\n"},
		{"a surface that inherits", shipped(), "select offload", "inherit\tinherit\t-\n"},
		{"one column", shipped(), "resolve execution effort", "high\n"},
		{"the older setting", shipped().with("fleet_model_execution", "haiku"), "resolve execution model", "haiku\n"},
		{"the general one over it", shipped().with("fleet_model_execution", "haiku", "allocation_model_execution", "sonnet"), "resolve execution model", "sonnet\n"},
		{"the general one unset", shipped().with("fleet_model_execution", "haiku", "allocation_model_execution", "unset"), "resolve execution model", "haiku\n"},
		{"a surface given a tier", shipped().with("allocation_model_offload", "sonnet"), "select offload", "sonnet\tinherit\t-\n"},
		{"a step", shipped(), "step-tier polish", "sonnet\tinherit\n"},
		{"a step named with a hyphen", shipped(), "step-tier self-review", "sonnet\tinherit\n"},
		{"a step nobody configured", shipped(), "step-tier my-step", "inherit\tinherit\n"},
		{"every step", shipped(), "list-steps", "implementation\tinherit\tinherit\npolish\tsonnet\tinherit\nself-review\tsonnet\tinherit\n"},
		{"every key", shipped(), "list", "execution\topus\thigh\texecute-task\nbookkeeping\tsonnet\tmedium\torchestrate\ndrain\tsonnet\tlow\tdrain\n" +
			"orchestrate_dispatch\tinherit\tinherit\t-\nexecute_step\tinherit\tinherit\t-\noffload\tinherit\tinherit\t-\n"},
	} {
		if got, err := answer(tc.set, strings.Fields(tc.args)...); err != nil || got != tc.want {
			t.Errorf("%s: %q, %v, want %q", tc.name, got, err, tc.want)
		}
	}
}

func TestAMalformedCallOrSettingIsRefused(t *testing.T) {
	for _, tc := range []struct {
		name string
		set  settings
		args []string
		code int
	}{
		{"no verb", shipped(), nil, 2},
		{"another verb", shipped(), []string{"choose"}, 2},
		{"no key", shipped(), []string{"select"}, 2},
		{"another key", shipped(), []string{"select", "review"}, 2},
		{"another column", shipped(), []string{"resolve", "execution", "colour"}, 2},
		{"a column the key lacks", shipped(), []string{"resolve", "offload", "command"}, 2},
		{"a step that is no name", shipped(), []string{"step-tier", "../x"}, 2},
		{"a step too long", shipped(), []string{"step-tier", strings.Repeat("a", 65)}, 2},
		{"one word too many", shipped(), []string{"list", "all"}, 2},
		{"another launch kind", shipped(), []string{"kind", "helper"}, 2},
		{"a model the roster keeps for escalation", shipped().with("allocation_model_execution", "fable"), []string{"select", "execution"}, 4},
		{"inherit where there is nothing to inherit", shipped().with("allocation_model_execution", "inherit"), []string{"select", "execution"}, 4},
		{"a last row that is malformed prints none", shipped().with("allocation_effort_offload", "max"), []string{"list"}, 4},
	} {
		got, err := answer(tc.set, tc.args...)
		var r *RefusedError
		if got != "" || !errors.As(err, &r) || r.Code != tc.code {
			t.Errorf("%s: %q, %v, want exit %d", tc.name, got, err, tc.code)
		}
	}
}

// core-rewrite REQ-G1.6: each launch kind, alone and with a step. A step
// applies only where its whole tier is strictly cheaper than the kind's.
func TestATierIsResolvedPerLaunchKindAndStep(t *testing.T) {
	for _, tc := range []struct {
		name       string
		set        settings
		kind, step string
		want       string
	}{
		{"worker", shipped(), "worker", "", "opus\thigh\n"},
		{"tower", shipped(), "tower", "", "inherit\tinherit\n"},
		{"orchestrator", shipped(), "orchestrator", "", "sonnet\tmedium\n"},
		{"reviewer", shipped(), "reviewer", "", "inherit\tinherit\n"},
		{"ad-hoc", shipped(), "ad-hoc", "", "inherit\tinherit\n"},
		{"mission-control", shipped(), "mission-control", "", "inherit\tinherit\n"},
		{"a cheaper step", shipped(), "worker", "polish", "sonnet\thigh\n"},
		{"a step that inherits", shipped(), "worker", "implementation", "opus\thigh\n"},
		{"an equal step", shipped().with("allocation_model_step_polish", "opus"), "worker", "polish", "opus\thigh\n"},
		{"a dearer step", shipped().with("allocation_model_step_polish", "opus"), "orchestrator", "polish", "sonnet\tmedium\n"},
		{"a step of less effort", shipped().with("allocation_model_step_polish", "inherit", "allocation_effort_step_polish", "low"), "worker", "polish", "opus\tlow\n"},
		{"a cheaper model with more effort", shipped().with("allocation_model_step_polish", "haiku", "allocation_effort_step_polish", "high"), "orchestrator", "polish", "haiku\thigh\n"},
		{"a step where the kind inherits", shipped(), "reviewer", "polish", "inherit\tinherit\n"},
		{"a kind given a tier", shipped().with("allocation_model_execute_step", "opus", "allocation_effort_execute_step", "medium"), "reviewer", "self-review", "sonnet\tmedium\n"},
	} {
		args := []string{"kind", tc.kind}
		if tc.step != "" {
			args = append(args, tc.step)
		}
		if got, err := answer(tc.set, args...); err != nil || got != tc.want {
			t.Errorf("%s: %q, %v, want %q", tc.name, got, err, tc.want)
		}
	}
}

// The launch script's own table is the other statement of which key a kind
// launches under; the two must name the same kinds and keys.
func TestTheLaunchKindsAreTheLaunchScripts(t *testing.T) {
	script, err := filepath.Abs("../../../scripts/mission-control-launch.sh")
	if err != nil {
		t.Fatal(err)
	}
	out, err := exec.CommandContext(t.Context(), "/bin/sh", script, "kinds").Output()
	if err != nil {
		t.Fatal(err)
	}
	seen := map[string]string{}
	for line := range strings.Lines(string(out)) {
		f := strings.Split(strings.TrimSpace(line), "\t")
		if len(f) != 3 {
			t.Fatalf("the script printed %q", line)
		}
		seen[f[0]] = f[2]
	}
	if len(seen) != len(kindKeys) {
		t.Errorf("the script names %v, the core %v", seen, kindKeys)
	}
	for kind, key := range kindKeys {
		if seen[kind] != key {
			t.Errorf("%s launches under %q in the script, %q in the core", kind, seen[kind], key)
		}
	}
}

func TestTheScriptsAnswerIsCompared(t *testing.T) {
	const tier = "opus\thigh\tdrain"
	for _, tc := range []struct {
		what         string
		script, core Side
		differs      string
		compared     bool
	}{
		{"the same tier, its last newline dropped", Side{0, tier}, Side{0, tier + "\n"}, "", true},
		{"another effort", Side{0, "opus\tlow\tdrain"}, Side{0, tier + "\n"}, effort, true},
		{"both refuse", Side{4, ""}, Side{4, ""}, "", true},
		{"each refuses its own way", Side{4, ""}, Side{5, ""}, model, true},
		{"a key only the script knows", Side{0, tier}, Side{2, ""}, model, true},
		{"a column empty", Side{0, "opus\t\tdrain"}, Side{0, tier + "\n"}, "", false},
		{"nothing printed", Side{0, ""}, Side{0, tier + "\n"}, "", false},
		{"its reader exited 2", Side{2, ""}, Side{0, tier + "\n"}, "", false},
		{"killed", Side{137, ""}, Side{0, tier + "\n"}, "", false},
	} {
		if differs, compared := Compare([]string{"select", "execution"}, tc.script, tc.core); differs != tc.differs || compared != tc.compared {
			t.Errorf("%s: differs on %q, compared %v", tc.what, differs, compared)
		}
	}
}

func TestTheDifferingFieldIsNamed(t *testing.T) {
	for _, tc := range []struct {
		args        string
		shell, core string
		want        string
	}{
		{"select execution", "opus\thigh\tdrain\n", "opus\thigh\tdrain\n", ""},
		{"select execution", "opus\thigh\tdrain\n", "opus\tlow\tdrain\n", "effort"},
		{"select execution", "opus\thigh\tdrain\n", "opus\thigh\texecute-task\n", "command"},
		{"step-tier polish", "opus\thigh\n", "haiku\thigh\n", "model"},
		{"resolve execution effort", "high\n", "low\n", "effort"},
		{"list", "a\topus\thigh\t-\nb\topus\thigh\t-\n", "a\topus\thigh\t-\nb\topus\tlow\t-\n", "effort"},
		{"list-steps", "a\topus\thigh\n", "a\topus\thigh\nb\topus\thigh\n", "model"},
		{"select execution", "", "opus\thigh\tdrain\n", "model"},
	} {
		if got := Differs(strings.Fields(tc.args), tc.shell, tc.core); got != tc.want {
			t.Errorf("%s: %q against %q differs on %q, want %q", tc.args, tc.shell, tc.core, got, tc.want)
		}
	}
}
