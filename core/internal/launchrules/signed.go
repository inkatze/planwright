package launchrules

import (
	"context"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"unicode"
)

// TaskInput is the input's name in a refusal and an event.
const TaskInput = "signed task"

var (
	specName  = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,63}$`)
	taskID    = regexp.MustCompile(`^[0-9]{1,9}(\.[0-9]{1,9})?$`)
	taskScope = regexp.MustCompile(`^([a-z0-9][a-z0-9-]{0,63}):task-([0-9.]+(?:-[0-9.]+)*)$`)
	taskUnit  = regexp.MustCompile(`^planwright/([a-z0-9][a-z0-9-]{0,63})/task-[0-9.]+(?:-[0-9.]+)*$`)
	taskLine  = regexp.MustCompile(`^/(?:planwright:)?execute-task(?:\s+(.*))?$`)
	ventureID = regexp.MustCompile(`^T-[0-9]+$`)
)

// TaskFact is what the rules know of the task a launch would start.
type TaskFact string

// The facts. NoTask is also a launch that is not asked.
const (
	NoTask         TaskFact = ""
	NotHeld        TaskFact = "finished-or-unsigned"
	Dispatched     TaskFact = "dispatched"
	OpenPull       TaskFact = "open-pull-request"
	Undispatched   TaskFact = "undispatched"
	TaskUnreadable TaskFact = "unreadable"
)

// Task is one task of a plan.
type Task struct{ Spec, ID string }

// ValidTask says whether both names have the form planwright gives them, which
// they must before either is part of a path or a reference.
func ValidTask(t Task) bool {
	return specName.MatchString(t.Spec) && t.Spec != "flight" && taskID.MatchString(t.ID)
}

// Unit is the one task a scope names, and the branch its dispatch is for.
func Unit(scope string) (t Task, branch string, ok bool) {
	m := taskScope.FindStringSubmatch(scope)
	if m == nil {
		return Task{}, "", false
	}
	t = Task{m[1], m[2]}
	return t, "planwright/" + t.Spec + "/task-" + t.ID, ValidTask(t)
}

// Work is where the rules look for the task a launch would start: its scope,
// the opening line of its brief or ask, and its branch.
type Work struct {
	Scope, Opening, Branch string
	// Unread is why the opening line could not be read, if it could not.
	Unread error
}

// Tasks are the tasks the scope or the opening line names. An error is a line
// that starts one without saying which.
func (w Work) Tasks() ([]Task, error) {
	if w.Unread != nil {
		return nil, w.Unread
	}
	var tasks []Task
	add := func(spec string, ids []string) error {
		for _, id := range ids {
			t := Task{spec, id}
			if !ValidTask(t) {
				return errors.New("it names a task in a form no plan has")
			}
			if !slices.Contains(tasks, t) {
				tasks = append(tasks, t)
			}
		}
		return nil
	}
	if m := taskScope.FindStringSubmatch(w.Scope); m != nil {
		if err := add(m[1], strings.Split(m[2], "-")); err != nil {
			return nil, err
		}
	}
	m := taskLine.FindStringSubmatch(strings.TrimSpace(w.Opening))
	if m == nil {
		return tasks, nil
	}
	spec := ""
	var ids []string
	for word := range strings.FieldsSeq(m[1]) {
		if strings.HasPrefix(word, "--") {
			break
		}
		switch {
		case ventureID.MatchString(word) && spec == "" && len(ids) == 0:
			return tasks, nil
		case taskID.MatchString(word):
			ids = append(ids, word)
		case spec == "":
			spec = strings.TrimSuffix(word, "/")
			spec = spec[strings.LastIndexByte(spec, '/')+1:]
		default:
			return nil, errors.New("its opening line names more than one plan")
		}
	}
	if len(ids) == 0 {
		return nil, errors.New("its opening line starts a task and names none")
	}
	if spec == "" {
		unit := taskUnit.FindStringSubmatch(w.Branch)
		if unit == nil {
			return nil, fmt.Errorf("its opening line starts task %s of no plan it names", ids[0])
		}
		spec = unit[1]
	}
	return tasks, add(spec, ids)
}

// TaskReads is where the rule reads from, each asked only where the answer
// turns on it, the forge last.
type TaskReads struct {
	// Dispatched is whether the task's dispatch is on record for the launch's
	// branch.
	Dispatched func(context.Context, Task) (bool, error)
	// Unfinished is whether the plan is signed and the task not finished, by
	// the default branch.
	Unfinished func(context.Context, Task) (bool, error)
	// OpenPull is whether the launch goes onto a pull request already open.
	OpenPull func(context.Context) (bool, error)
}

// JudgeTask adds the signed-task rule's answer to a judgement. Neither a
// purpose nor the operator's ask is read for it.
func (j *Judgement) JudgeTask(ctx context.Context, w Work, r TaskReads) {
	if !j.Facts.Asked {
		return
	}
	tasks, err := w.Tasks()
	if err != nil {
		j.task(TaskUnreadable, err.Error()+"; a signed plan's task starts with /orchestrate, its launch brief naming the task")
		return
	}
	asked, open := false, false
	var openErr error
	for _, t := range tasks {
		var fact TaskFact
		why := ""
		recorded, err := r.Dispatched(ctx, t)
		if err == nil && recorded {
			j.Tasks = append(j.Tasks, t)
			j.task(Dispatched, "")
			continue
		}
		unfinished, uerr := r.Unfinished(ctx, t)
		if uerr == nil && !unfinished {
			j.task(NotHeld, "")
			continue
		}
		j.Tasks = append(j.Tasks, t)
		if !asked {
			asked = true
			open, openErr = r.OpenPull(ctx)
		}
		name := t.Spec + " task " + t.ID
		switch {
		case openErr == nil && open:
			fact = OpenPull
		case err != nil:
			fact, why = TaskUnreadable, name+"'s dispatch record: "+err.Error()
		case uerr != nil:
			fact, why = TaskUnreadable, name+": "+uerr.Error()
		case openErr != nil:
			fact, why = TaskUnreadable, name+"'s pull request: "+openErr.Error()
		default:
			branch := w.Branch
			if branch == "" {
				branch = "a launch on no branch"
			}
			fact = Undispatched
			why = fmt.Sprintf("%s is unfinished and was not dispatched for %s; start it with /orchestrate %s, its launch brief naming task %s", name, branch, t.Spec, t.ID)
		}
		if fact == TaskUnreadable {
			why += fmt.Sprintf("; it starts with /orchestrate %s, its launch brief naming task %s", t.Spec, t.ID)
		}
		j.task(fact, why)
	}
}

// RefuseWord holds a launch that gives another host's word where none is taken.
func (j *Judgement) RefuseWord(why string) {
	j.task(Undispatched, "another host says it dispatched this launch's task, which counts only on a host that takes launches from others: "+why)
}

// task keeps the fact, the one that holds before one that does not, and holds
// the launch where the rule does.
func (j *Judgement) task(fact TaskFact, why string) {
	v := taskVerdict(Facts{Asked: true, Task: fact})
	if j.Facts.Task == NoTask || v != passes || slices.Contains([]TaskFact{Undispatched, TaskUnreadable}, fact) {
		j.Facts.Task = fact
	}
	if v != passes {
		j.Holds = append(j.Holds, Hold{Input: TaskInput, Unreadable: v == unreadable, Why: why})
	}
}

// Opening is the first line of a text that shows something, as the rule reads
// it: a space of any kind is a plain one, and a character that shows nothing is
// left out.
func Opening(text string) string {
	for line := range strings.Lines(text) {
		if s := strings.TrimSpace(strings.Map(shown, line)); s != "" {
			return s
		}
	}
	return ""
}

func shown(r rune) rune {
	switch {
	case unsent(r):
		return -1
	case unicode.IsSpace(r):
		return ' '
	case ShowsNothing(r):
		return -1
	}
	return r
}

// ShowsNothing says whether a character is blank: a space, one that only
// formats what is beside it, or one the session is not sent.
func ShowsNothing(r rune) bool {
	return unsent(r) || unicode.IsSpace(r) || unicode.Is(unicode.Cf, r)
}

// unsent says whether scripts/fleet-streamjson.sh leaves a character out of the
// prompt it sends: keep it in step with json_escape there.
func unsent(r rune) bool {
	return r >= 0 && r <= 0x08 || r == 0x0b || r == 0x0c || r >= 0x0e && r <= 0x1f || r == 0x7f
}
