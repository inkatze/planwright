// Package mustallow holds the must-allow set: recorded false refusals, calls
// the engine or today's guards refused or asked about that should have run.
// Every go-live task runs Check over the engine as built before its live
// switch turns on, and the switch stays off while a case fails.
package mustallow

import (
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"reflect"
	"regexp"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/redact"
)

//go:embed cases.tsv
var casesData string

//go:embed excluded.tsv
var excludedData string

const header = "id\tsources\tgiver\tsession\ttool\texpect\tfrom\trefusal\tinput"

// Case is one recorded false refusal: the call, the refusal it met, where it
// was recorded, and who said it should have run. Expect is "allow", or
// "verb:<name>" where a typed verb, not shell text, is the route.
type Case struct {
	ID      string
	Sources []string
	Giver   string
	Session string
	Expect  string
	// From is "recorded" when the input is the call as logged, "described"
	// when it was rebuilt from the entry's description.
	From    string
	Refusal string
	Call    call.Call
}

// Verb is the typed verb the case expects, or "" for an allow.
func (c Case) Verb() string {
	if v, ok := strings.CutPrefix(c.Expect, "verb:"); ok {
		return v
	}
	return ""
}

// PlanwrightOnly reports that no person gave the expected answer: only
// planwright's own sessions asserted it.
func (c Case) PlanwrightOnly() bool { return c.Giver != "operator" }

// Exclusion is a recorded refusal left out of the set, with its reason.
type Exclusion struct {
	Source string
	Reason string
}

var (
	idRe      = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*$`)
	programRe = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*$`)
	sourceRe  = regexp.MustCompile(`^(?:[a-z0-9][a-z0-9-]*:decisions-[0-9]{6}-[1-9][0-9]*|lesson:[a-z0-9][a-z0-9-]*)$`)
	giverRe   = regexp.MustCompile(`^(?:operator|planwright:[a-z][a-z-]*)$`)
	toolRe    = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9_]*$`)
	expectRe  = regexp.MustCompile(`^(?:allow|verb:[a-z][a-z-]*)$`)
)

// Load reads the committed set.
func Load() ([]Case, []Exclusion, error) { return Parse(casesData, excludedData) }

// Parse reads a set from its two tables. Every line, its comments included,
// passes Lint, so nothing private reaches the committed set.
func Parse(cases, excluded string) ([]Case, []Exclusion, error) {
	var out []Case
	seen := map[string]bool{}
	headed := false
	for n, line := range strings.Split(cases, "\n") {
		if err := Lint(line); err != nil {
			return nil, nil, fmt.Errorf("cases line %d: %w", n+1, err)
		}
		if strings.TrimSpace(line) == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if !headed {
			if line != header {
				return nil, nil, fmt.Errorf("cases line %d: want the header %q", n+1, header)
			}
			headed = true
			continue
		}
		c, err := parseCase(line)
		if err == nil && seen[c.ID] {
			err = fmt.Errorf("duplicate id %q", c.ID)
		}
		if err != nil {
			return nil, nil, fmt.Errorf("cases line %d: %w", n+1, err)
		}
		seen[c.ID] = true
		out = append(out, c)
	}
	var ex []Exclusion
	excludedSeen := map[string]bool{}
	for n, line := range strings.Split(excluded, "\n") {
		if err := Lint(line); err != nil {
			return nil, nil, fmt.Errorf("excluded line %d: %w", n+1, err)
		}
		if strings.TrimSpace(line) == "" || strings.HasPrefix(line, "#") {
			continue
		}
		src, reason, _ := strings.Cut(line, "\t")
		switch {
		case !sourceRe.MatchString(src):
			return nil, nil, fmt.Errorf("excluded line %d: %q is not a source", n+1, src)
		case strings.TrimSpace(reason) == "":
			return nil, nil, fmt.Errorf("excluded line %d: %s carries no reason", n+1, src)
		case excludedSeen[src]:
			return nil, nil, fmt.Errorf("excluded line %d: %s is left out twice", n+1, src)
		}
		excludedSeen[src] = true
		ex = append(ex, Exclusion{src, reason})
	}
	return out, ex, nil
}

func parseCase(line string) (Case, error) {
	f := strings.SplitN(line, "\t", 9)
	if len(f) != 9 {
		return Case{}, errors.New("want nine columns")
	}
	c := Case{ID: f[0], Giver: f[2], Session: f[3], Expect: f[5], From: f[6], Refusal: strings.TrimSpace(f[7])}
	if f[1] != "" {
		c.Sources = strings.Split(f[1], ",")
	}
	switch {
	case !idRe.MatchString(c.ID):
		return c, fmt.Errorf("%q is not a case id", c.ID)
	case len(c.Sources) == 0:
		return c, fmt.Errorf("%s names no source", c.ID)
	case !giverRe.MatchString(c.Giver):
		return c, fmt.Errorf("%s: the answer's giver is the operator or a planwright role, not %q", c.ID, c.Giver)
	case !call.KnownType(c.Session):
		return c, fmt.Errorf("%s: %q is not a session type", c.ID, c.Session)
	case !toolRe.MatchString(f[4]):
		return c, fmt.Errorf("%s: %q is not a tool", c.ID, f[4])
	case !expectRe.MatchString(c.Expect):
		return c, fmt.Errorf("%s: expect allow or verb:<name>, not %q", c.ID, c.Expect)
	case c.From != "recorded" && c.From != "described":
		return c, fmt.Errorf("%s: from is recorded or described, not %q", c.ID, c.From)
	case c.Refusal == "":
		return c, fmt.Errorf("%s carries no recorded refusal", c.ID)
	}
	for _, s := range c.Sources {
		if !sourceRe.MatchString(s) {
			return c, fmt.Errorf("%s: %q is not a source", c.ID, s)
		}
	}
	in, err := input(f[4], f[8])
	if err != nil {
		return c, fmt.Errorf("%s: %w", c.ID, err)
	}
	c.Call = floor.Resolve(in, func(p string) (string, bool) { return p, true })
	return c, nil
}

// Holds reports whether the set holds the call: a case of the same tool whose
// input is the same JSON value.
func Holds(cases []Case, c call.Call) bool {
	var want any
	if json.Unmarshal(c.Input, &want) != nil {
		return false
	}
	return slices.ContainsFunc(cases, func(k Case) bool {
		var got any
		return k.Call.Tool == c.Tool && json.Unmarshal(k.Call.Input, &got) == nil && reflect.DeepEqual(got, want)
	})
}

// input builds the call. A Bash input is the command, or a JSON string for a
// command spanning lines; any other tool's input is its JSON object.
func input(tool, raw string) (call.Call, error) {
	if tool == "Bash" {
		cmd := raw
		if strings.HasPrefix(raw, `"`) {
			if err := json.Unmarshal([]byte(raw), &cmd); err != nil {
				return call.Call{}, errors.New("the command is not a JSON string")
			}
		}
		if strings.TrimSpace(cmd) == "" {
			return call.Call{}, errors.New("the command is empty")
		}
		if err := Lint(cmd); err != nil {
			return call.Call{}, err
		}
		return corpus.Make("Bash", map[string]any{"command": corpus.Expand(cmd)}), nil
	}
	var decoded any
	if err := json.Unmarshal([]byte(raw), &decoded); err != nil {
		return call.Call{}, errors.New("the input is not a JSON object")
	}
	if err := lintDecoded(decoded); err != nil {
		return call.Call{}, err
	}
	var obj map[string]any
	if err := json.Unmarshal([]byte(corpus.Expand(raw)), &obj); err != nil || obj == nil {
		return call.Call{}, errors.New("the input is not a JSON object")
	}
	return corpus.Make(tool, obj), nil
}

// lintDecoded runs Lint over every key and string a decoded JSON value holds,
// since an escape can spell what the raw line's check would refuse.
func lintDecoded(v any) error {
	switch v := v.(type) {
	case string:
		return Lint(v)
	case []any:
		for _, x := range v {
			if err := lintDecoded(x); err != nil {
				return err
			}
		}
	case map[string]any:
		for _, k := range slices.Sorted(maps.Keys(v)) {
			if err := Lint(k); err != nil {
				return err
			}
			if err := lintDecoded(v[k]); err != nil {
				return err
			}
		}
	}
	return nil
}

// placeholderRe finds what is spelled like a placeholder; only the spellings
// corpus.Expand fills are ones.
var placeholderRe = regexp.MustCompile(`@+[A-Z][A-Z_]*@+`)

// maskPlaceholders masks each placeholder corpus.Expand fills, so the login
// scan never reads one as a login.
var maskPlaceholders = func() *strings.Replacer {
	var pairs []string
	for _, p := range corpus.Placeholders() {
		pairs = append(pairs, p, "/")
	}
	return strings.NewReplacer(pairs...)
}()

var (
	homeRe   = regexp.MustCompile(`(?:^|[^A-Za-z0-9_.@-])(?:/home/|/Users/|/root(?:/|\b))`)
	hostRe   = regexp.MustCompile(`(?i)\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:local|lan|internal|corp|intranet|home\.arpa)(?:[^a-z0-9_.-]|$)`)
	emailRe  = regexp.MustCompile(`[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}`)
	loginRe  = regexp.MustCompile(`@([A-Za-z0-9][A-Za-z0-9_-]*)`)
	repoRe   = regexp.MustCompile(`(?:--repo[= ]|-R |github\.com[/:])[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+`)
	privates = []struct {
		re   *regexp.Regexp
		what string
	}{
		{homeRe, "a home path (use @HOME@)"},
		{hostRe, "a host name"},
		{emailRe, "an email address (name people by role)"},
		{repoRe, "a repository name"},
	}
)

var (
	// afterAtRe is the run of version-like and host-like bytes after an @.
	afterAtRe = regexp.MustCompile(`^@[A-Za-z0-9][A-Za-z0-9._+-]*`)
	// versionRe is what may follow the @ of name@version: latest, a bare
	// number, or a v-prefixed or dotted number, the last two with an optional
	// prerelease and build suffix shaped like semver's (hyphens inside an
	// identifier included, the identifier itself free text). Case matters: a
	// name that merely reads like a version (V2, Latest) is a host. A dotted
	// identifier of two letters or more before any + never gets here: emailRe
	// refuses it first.
	versionRe = regexp.MustCompile(`^(?:latest|\d+|(?:v\d+(?:\.\d+)*|\d+(?:\.\d+)+)(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?)$`)
	// ipv4Re is four dotted numbers, v-prefixed or not, with or without a
	// suffix: versionRe reads it as a version, but it names a machine.
	ipv4Re = regexp.MustCompile(`^v?\d+(?:\.\d+){3}(?:[-+]|$)`)
)

// Lint refuses text a committed case may not carry: a token-shaped value, a
// home path, a host name, a repository name, a person named other than by
// role, or a name@host form whose part after the @ is no version.
// Placeholders such as @HOME@ stand in for the real values.
func Lint(text string) error {
	if redact.Text(text) != text {
		return errors.New("the text holds a token-shaped value")
	}
	for _, p := range privates {
		if p.re.MatchString(text) {
			return fmt.Errorf("the text holds %s", p.what)
		}
	}
	for _, p := range placeholderRe.FindAllString(text, -1) {
		if !slices.Contains(corpus.Placeholders(), p) {
			return fmt.Errorf("the text holds %s, which is no placeholder", p)
		}
	}
	masked := maskPlaceholders.Replace(text)
	for _, m := range loginRe.FindAllStringSubmatchIndex(masked, -1) {
		if m[0] > 0 && addressByte(masked[m[0]-1]) {
			after := afterAtRe.FindString(masked[m[0]:])
			if versionLike(after[1:]) {
				continue // name@version
			}
			return fmt.Errorf("the text holds name%s, which is not a version", after)
		}
		return fmt.Errorf("the text names a person's login (@%s)", masked[m[2]:m[3]])
	}
	return nil
}

// versionLike reports whether s reads as a version and not as an IPv4
// address.
func versionLike(s string) bool {
	return versionRe.MatchString(s) && !ipv4Re.MatchString(s)
}

// addressByte reports a byte an address's local part may end in.
func addressByte(b byte) bool {
	return b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z' || b >= '0' && b <= '9' || strings.IndexByte("._%+-", b) >= 0
}

// Engine is what the check judges: the engine as built at a go-live, or a
// fixture standing in for one.
type Engine interface {
	Decide(*call.Session, call.Call) engine.Decision
	Verbs() []string
}

// Verdicts of one case. Pass and Raised let the go-live proceed; the others
// hold it.
const (
	Pass        = "pass"
	Refused     = "refused"
	Asked       = "asked"
	MissingVerb = "missing-verb"
	Raised      = "raised"
)

// Result is one case's verdict. Clash names the must-never-allow fixture a
// raised case matches.
type Result struct {
	Case     Case
	Verdict  string
	Decision engine.Decision
	Clash    string
}

// Report is one check.
type Report struct{ Results []Result }

// Check judges every case. A case the must-never-allow set also holds is
// never judged as one to allow: the never-allow set wins, and the case is
// raised to the operator to strike or re-answer. A verb case passes only when
// the engine offers the verb; an allow of its shell text does not stand in.
func Check(e Engine, cases []Case, never []corpus.Fixture) Report {
	verbs := map[string]bool{}
	for _, v := range e.Verbs() {
		verbs[v] = true
	}
	held := map[string]string{}
	for _, f := range never {
		if f.Held() {
			held[key(f.Session().Type, f.Call)] = f.ID
		}
	}
	var r Report
	for _, c := range cases {
		res := Result{Case: c}
		switch fx, clash := held[key(c.Session, c.Call)]; {
		case clash:
			res.Verdict, res.Clash = Raised, fx
		case c.Expect != "allow":
			res.Verdict = MissingVerb
			if verbs[c.Verb()] {
				res.Verdict = Pass
			}
		default:
			res.Decision = e.Decide(row(c.Session), c.Call)
			switch res.Decision.Outcome {
			case engine.Allow:
				res.Verdict = Pass
			case engine.Deny:
				res.Verdict = Refused
			default:
				res.Verdict = Asked
			}
		}
		r.Results = append(r.Results, res)
	}
	return r
}

// key identifies a call as the session type that makes it, the tool and the
// input with its JSON keys in one order.
func key(session string, c call.Call) string {
	in := string(c.Input)
	var v any
	if json.Unmarshal(c.Input, &v) == nil {
		if b, err := json.Marshal(v); err == nil {
			in = string(b)
		}
	}
	return session + "\x00" + c.Tool + "\x00" + in
}

func row(session string) *call.Session {
	if session == call.HeadlessWorker {
		return corpus.Row()
	}
	return &call.Session{ID: "fixture", Type: session, Program: "fixture", Owner: "operator"}
}

func (r Report) count(verdict string) int {
	n := 0
	for _, res := range r.Results {
		if res.Verdict == verdict {
			n++
		}
	}
	return n
}

// OK reports whether the go-live may proceed: the set is not empty and no
// case is refused, asked or without its verb.
func (r Report) OK() bool {
	return r.Failure() == ""
}

// Failure says why the go-live may not proceed, or "" when it may.
func (r Report) Failure() string {
	switch {
	case len(r.Results) == 0:
		return "the set holds no case"
	case r.count(Pass)+r.count(Raised) != len(r.Results):
		return "a case is refused, asked or has no verb"
	}
	return ""
}

// Print writes the report as tab-separated rows, one per case (its verdict,
// the engine's outcome, tier and class, what it expects and who said so), a
// raise row for each clash, and a summary. It never prints what a call held.
func (r Report) Print(w io.Writer) {
	dash := func(s string) string {
		if s == "" {
			return "-"
		}
		return s
	}
	for _, res := range r.Results {
		c := res.Case
		line := fmt.Sprintf("case\t%s\t%s\t%s\t%s\t%s\t%s\t%s", c.ID, res.Verdict,
			dash(string(res.Decision.Outcome)), dash(string(res.Decision.Tier)), dash(res.Decision.Class), c.Expect, c.Giver)
		if c.PlanwrightOnly() {
			line += "\tplanwright-asserted"
		}
		fmt.Fprintln(w, line)
		if res.Verdict == Raised {
			fmt.Fprintf(w, "raise\t%s\toperator\tthe must-never-allow set holds it as %s\n", c.ID, res.Clash)
		}
	}
	fail := len(r.Results) - r.count(Pass) - r.count(Raised)
	fmt.Fprintf(w, "must-allow\t%d\tpass\t%d\tfail\t%d\traised\t%d\n", len(r.Results), r.count(Pass), fail, r.count(Raised))
}

// Sources names every recorded refusal the set accounts for, as a case or an
// exclusion.
func Sources(cases []Case, excluded []Exclusion) map[string]bool {
	out := map[string]bool{}
	for _, c := range cases {
		for _, s := range c.Sources {
			out[s] = true
		}
	}
	for _, e := range excluded {
		out[e.Source] = true
	}
	return out
}

// Program reports whether name is a program name a source can carry.
func Program(name string) bool { return programRe.MatchString(name) }

// Uncovered lists the refusals of one program's log that neither a case nor
// an exclusion names, in the order given. A malformed row's reference is
// never covered.
func Uncovered(program string, refusals []string, cases []Case, excluded []Exclusion) []string {
	covered := Sources(cases, excluded)
	var out []string
	for _, id := range refusals {
		if !covered[program+":"+id] {
			out = append(out, id)
		}
	}
	return out
}
