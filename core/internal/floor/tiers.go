package floor

import (
	_ "embed"
	"fmt"
	"regexp"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
)

//go:embed tier-rules.tsv
var tierRulesData string

type tierRule struct {
	tier, kind, sub, option string
	pattern                 *regexp.Regexp
	act                     namedAct
}

// tierRules is tier-rules.tsv. A malformed row panics at start, since a floor
// that loaded part of its data would pass what it dropped.
var tierRules = mustLoad(parseTierRules(tierRulesData))

var tierNames = map[string]bool{call.HeadlessWorker: true, call.TmuxSession: true, call.Tower: true, call.MissionControl: true, call.Subagent: true}

func parseTierRules(text string) ([]tierRule, error) {
	var out []tierRule
	for _, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		f := strings.Split(line, "\t")
		if len(f) != 6 || !tierNames[f[0]] || (f[4] != "deny" && f[4] != "ask") || f[3] == "" || f[5] == "" {
			return nil, fmt.Errorf("tier-rules.tsv row is malformed: %q", line)
		}
		r := tierRule{tier: f[0], kind: f[1], act: namedAct{Class(f[3]), f[4] == "deny", f[5]}}
		switch r.kind {
		case "git":
			sub, option, ok := strings.Cut(f[2], " ")
			if !ok || sub == "" || (option != "-" && !strings.HasPrefix(option, "--")) {
				return nil, fmt.Errorf("tier-rules.tsv git match is malformed: %q", line)
			}
			r.sub, r.option = sub, option
		case "path":
			p, err := regexp.Compile(f[2])
			if err != nil || f[2] == "" {
				return nil, fmt.Errorf("tier-rules.tsv path pattern is malformed: %q", line)
			}
			r.pattern = p
		case "wrapper":
			if f[2] != "-" {
				return nil, fmt.Errorf("tier-rules.tsv wrapper match is malformed: %q", line)
			}
		default:
			return nil, fmt.Errorf("tier-rules.tsv kind is unknown: %q", line)
		}
		out = append(out, r)
	}
	if len(out) == 0 {
		return nil, fmt.Errorf("tier-rules.tsv holds no row")
	}
	return out, nil
}

func (h *hits) tierHit(r tierRule) {
	h.out = append(h.out, Hit{r.act.class, r.act.certain, r.act.reason})
}

// tierGit applies the session tier's rules for a git subcommand.
func (h *hits) tierGit(sub string, args []word) {
	for _, r := range tierRules {
		if r.tier != h.tier || r.kind != "git" || r.sub != sub {
			continue
		}
		if r.option == "-" {
			h.tierHit(r)
			continue
		}
		for _, a := range args {
			if name, _, _ := strings.Cut(a.text, "="); len(name) > 2 && strings.HasPrefix(r.option, name) {
				h.tierHit(r)
				break
			}
		}
	}
}

// tierText applies the session tier's rules over a command's text.
func (h *hits) tierText(src string) {
	for _, r := range tierRules {
		if r.tier == h.tier && r.kind == "path" && r.pattern.MatchString(src) {
			h.tierHit(r)
		}
	}
}

// tierWrapper applies the session tier's rules for a command behind a wrapper.
func (h *hits) tierWrapper() {
	for _, r := range tierRules {
		if r.tier == h.tier && r.kind == "wrapper" {
			h.tierHit(r)
		}
	}
}
