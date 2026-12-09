package mustallow

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

var (
	entryRe   = regexp.MustCompile(`^decisions-[0-9]{6}-[1-9][0-9]*$`)
	segmentRe = regexp.MustCompile(`^decisions-[0-9]{4}-[0-9]{2}\.log$`)
)

// Refusals lists the refusal entries a mission-control program's decisions
// log holds for the window [since, until): the entries whose grounds open with
// "denial", by id, in log order. A row it cannot read is listed as file:line,
// and a segment whose name is not a month's by that name, quoted, so neither is
// left out unseen; a directory holding no log at all is an error, never a log
// with no refusal. The log's layout is scripts/mc-kb.sh's.
func Refusals(kb string, since, until time.Time) ([]string, error) {
	entries, err := os.ReadDir(kb)
	if err != nil {
		return nil, err
	}
	var out []string
	segments := 0
	for _, e := range entries {
		name := e.Name()
		if !strings.HasPrefix(name, "decisions-") || !strings.HasSuffix(name, ".log") {
			continue
		}
		segments++
		if !segmentRe.MatchString(name) {
			out = append(out, strconv.Quote(name))
			continue
		}
		//nolint:gosec // G304: a segment the directory listing named, under the kb directory the operator named.
		b, err := os.ReadFile(filepath.Join(kb, name))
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
				out = append(out, fmt.Sprintf("%s:%d", name, n+1))
				continue
			}
			if at.Before(since) || !at.Before(until) || !strings.HasPrefix(f[5], "denial") {
				continue
			}
			out = append(out, f[0])
		}
	}
	if segments == 0 {
		return nil, fmt.Errorf("%s holds no decisions log", kb)
	}
	return out, nil
}
