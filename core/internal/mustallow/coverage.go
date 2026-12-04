package mustallow

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

var entryRe = regexp.MustCompile(`^decisions-[0-9]{6}-[1-9][0-9]*$`)

// Refusals lists the refusal entries a mission-control program's decisions
// log holds for the window [since, until): the entries whose grounds open with
// "denial", by id, in log order. A row it cannot read is listed by file and
// line, so it is never left out unseen. The log's layout is
// scripts/mc-kb.sh's.
func Refusals(kb string, since, until time.Time) ([]string, error) {
	segments, err := filepath.Glob(filepath.Join(kb, "decisions-*.log"))
	if err != nil {
		return nil, err
	}
	if _, err := os.Stat(kb); err != nil {
		return nil, err
	}
	sort.Strings(segments)
	var out []string
	for _, seg := range segments {
		b, err := os.ReadFile(seg)
		if err != nil {
			return nil, err
		}
		for n, line := range strings.Split(string(b), "\n") {
			if strings.TrimSpace(line) == "" || strings.HasPrefix(line, "#") {
				continue
			}
			f := strings.Split(line, "\t")
			var at time.Time
			if len(f) >= 6 {
				at, err = time.Parse(time.RFC3339, f[1])
			}
			if len(f) < 6 || err != nil || !entryRe.MatchString(f[0]) {
				out = append(out, fmt.Sprintf("%s:%d", filepath.Base(seg), n+1))
				continue
			}
			if at.Before(since) || !at.Before(until) || !strings.HasPrefix(f[5], "denial") {
				continue
			}
			out = append(out, f[0])
		}
	}
	return out, nil
}
