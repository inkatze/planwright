package store

import (
	"bufio"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"regexp"
	"slices"
	"strings"
	"testing"
)

func sum(step string) string {
	h := sha256.Sum256([]byte(step))
	return hex.EncodeToString(h[:])
}

func appended(name string) []string {
	return append(append([]string{}, migrations...), "CREATE TABLE "+name+" (id TEXT) STRICT;")
}

// REQ-B1.10: the store records a digest of every migration it applied.
func TestEachAppliedMigrationRecordsItsDigest(t *testing.T) {
	s := openFresh(t, options(t))
	rows, err := s.db.QueryContext(t.Context(), "SELECT position, digest FROM applied_migrations ORDER BY position")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var got []string
	for rows.Next() {
		var p int
		var d string
		if err := rows.Scan(&p, &d); err != nil {
			t.Fatal(err)
		}
		got = append(got, fmt.Sprintf("%d %s", p, d))
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	var want []string
	for i, m := range migrations {
		want = append(want, fmt.Sprintf("%d %s", i+1, sum(m)))
	}
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Errorf("recorded\n%s\nwant\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
}

// REQ-B1.10: a store migrated by one build refuses to open under a build
// whose entry at the same position differs, whether that entry is the newest
// or an older one, and is left as it was.
func TestADifferentEntryAtAnAppliedPositionRefuses(t *testing.T) {
	ctx := context.Background()
	o := options(t)
	a, err := openWith(ctx, o, appended("from_a"))
	if err != nil {
		t.Fatal(err)
	}
	a.Close()
	_, err = openWith(ctx, o, appended("from_b"))
	if !errors.Is(err, ErrMigrationDiffers) {
		t.Fatalf("a build with another entry %d opened: %v", len(migrations)+1, err)
	}
	if !strings.Contains(err.Error(), fmt.Sprintf("migration %d", len(migrations)+1)) {
		t.Errorf("%q does not name the position", err)
	}

	edited := appended("from_a")
	edited[0] += "\n"
	if _, err := openWith(ctx, o, edited); !errors.Is(err, ErrMigrationDiffers) || !strings.Contains(err.Error(), "migration 1") {
		t.Errorf("a build with an edited first entry opened, or named no position: %v", err)
	}

	s, err := openWith(ctx, o, appended("from_a"))
	if err != nil {
		t.Fatalf("the build that migrated the store no longer opens it: %v", err)
	}
	defer s.Close()
	if s.one(t, "SELECT count(*) FROM sqlite_master WHERE name='from_b'") != "0" {
		t.Error("the refusing build changed the store")
	}
}

// REQ-B1.10: an appended entry migrates and records its digest.
func TestAnAppendedEntryMigrates(t *testing.T) {
	ctx := context.Background()
	o := options(t)
	openFresh(t, o).Close()
	next := appended("later")
	s, err := openWith(ctx, o, next)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if got := s.one(t, "SELECT digest FROM applied_migrations WHERE position=?", len(next)); got != sum(next[len(next)-1]) {
		t.Errorf("appended entry recorded %q", got)
	}
}

// REQ-F1.1: a store from before the registry line's time was kept opens with
// every row, and a line still due stays due, its time not known.
func TestALineDueStaysDueThroughTheUpgrade(t *testing.T) {
	o := options(t)
	s, err := openWith(t.Context(), o, migrations[:12])
	if err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{
		"INSERT INTO sessions (id,type,protected,policy,attended,state,created,updated,registered,scope) VALUES ('w','headless-worker','[]','',0,'live',10,10,10,'alpha')",
		"INSERT INTO registry_exports_due (session) VALUES ('w')",
	} {
		if _, err := s.db.ExecContext(t.Context(), q); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	s = openFresh(t, o)
	defer s.Close()
	if due, err := s.RegistryDue(t.Context()); err != nil || !slices.Equal(due, []string{"w"}) {
		t.Errorf("lines due after the upgrade: %v, %v", due, err)
	}
	if line, err := s.RegistryLine(t.Context(), "w"); err != nil || line != 0 {
		t.Errorf("the line's time is %d, %v, want none known", line, err)
	}
	if w, err := s.Worker(t.Context(), "w"); err != nil || w == nil || w.State != LiveState || w.Scope != "alpha" || w.Registered.Unix() != 10 {
		t.Errorf("the worker's row is %+v, %v", w, err)
	}
}

// REQ-B1.10, REQ-A1.3: a store whose applied migrations carry no digest
// cannot be shown to match, and refuses.
func TestAStoreWithoutDigestsRefuses(t *testing.T) {
	for n := 1; n <= len(migrations); n++ {
		o := options(t)
		if err := os.MkdirAll(o.Dir, 0o700); err != nil {
			t.Fatal(err)
		}
		db, err := sql.Open("sqlite", filepath.Join(o.Dir, dbName))
		if err != nil {
			t.Fatal(err)
		}
		for _, m := range append(migrations[:n:n], fmt.Sprintf("PRAGMA user_version = %d", n)) {
			if _, err := db.ExecContext(t.Context(), m); err != nil {
				t.Fatal(err)
			}
		}
		db.Close()
		if err := os.Chmod(filepath.Join(o.Dir, dbName), 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := Open(context.Background(), o); !errors.Is(err, ErrMigrationDiffers) {
			t.Errorf("a store at schema %d with no recorded digests opened: %v", n, err)
		}
	}
}

// REQ-B1.10: a store whose record of applied migrations is short, or skips a
// position, cannot be shown to match, and refuses.
func TestAnIncompleteDigestRecordRefuses(t *testing.T) {
	if len(migrations) < 2 {
		t.Skip("needs two migrations")
	}
	n := len(migrations)
	for _, c := range []struct{ drop, want string }{
		{fmt.Sprintf("DELETE FROM applied_migrations WHERE position = %d", n), fmt.Sprintf("records a digest for %d of its %d", n-1, n)},
		{"DELETE FROM applied_migrations WHERE position = 1", "skips position 1"},
	} {
		o := options(t)
		s, err := Open(context.Background(), o)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := s.db.ExecContext(t.Context(), c.drop); err != nil {
			t.Fatal(err)
		}
		s.Close()
		_, err = Open(context.Background(), o)
		if !errors.Is(err, ErrMigrationDiffers) || !strings.Contains(err.Error(), c.want) {
			t.Errorf("after %q: want %q, got %v", c.drop, c.want, err)
		}
	}
}

// REQ-B1.10: a build that is not a release build never opens the operator's
// store, through a link or not, and creates nothing there; a release build
// does, and a non-release build opens a store anywhere else.
func TestANonReleaseBuildNeverOpensTheOperatorStore(t *testing.T) {
	home, data, config := t.TempDir(), t.TempDir(), t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("CLAUDE_PLUGIN_DATA", filepath.Join(data, "planwright-planwright"))
	t.Setenv("CLAUDE_CONFIG_DIR", config)
	t.Setenv("CLAUDE_DIR", "")
	link := filepath.Join(t.TempDir(), "link")
	if err := os.MkdirAll(filepath.Join(home, ".claude", "plugins", "data"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(home, ".claude", "plugins", "data"), link); err != nil {
		t.Fatal(err)
	}
	operator := []string{
		filepath.Join(home, ".claude", "plugins", "data", "planwright-planwright", "core"),
		filepath.Join(home, ".claude", "planwright", "planwright", "core"),
		filepath.Join(data, "planwright-planwright", "core"),
		filepath.Join(config, "plugins", "data", "planwright-planwright", "core"),
		filepath.Join(link, "planwright-planwright", "core"),
		filepath.Join(home, ".Claude", "plugins", "data", "planwright-planwright", "core"),
		// Lexically outside, but the file system takes the .. after the link.
		link + "/../core",
	}
	for _, dir := range operator {
		o := options(t)
		o.Dir = dir
		if _, err := Open(context.Background(), o); !errors.Is(err, ErrNotRelease) {
			t.Errorf("a non-release build opened %s: %v", dir, err)
		}
		if _, err := os.Stat(filepath.Join(dir, dbName)); !errors.Is(err, os.ErrNotExist) {
			t.Errorf("a refused open left %s behind: %v", filepath.Join(dir, dbName), err)
		}
	}
	t.Run("release", func(t *testing.T) {
		stamp(t, "true")
		for _, dir := range operator[:len(operator)-1] {
			o := options(t)
			o.Dir = dir
			openFresh(t, o).Close()
		}
	})
	openFresh(t, options(t)).Close()

	t.Setenv("HOME", "")
	t.Setenv("CLAUDE_CONFIG_DIR", "")
	if _, err := Open(context.Background(), options(t)); !errors.Is(err, ErrNotRelease) {
		t.Errorf("a non-release build opened a store with no Claude directory to tell it from: %v", err)
	}
}

// REQ-B1.10: CLAUDE_DIR names a Claude directory too, and alone is enough to
// tell a store from the operator's.
func TestANonReleaseBuildNeverOpensAStoreInClaudeDir(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("HOME", "")
	t.Setenv("CLAUDE_CONFIG_DIR", "")
	t.Setenv("CLAUDE_PLUGIN_DATA", "")
	t.Setenv("CLAUDE_DIR", dir)
	o := options(t)
	o.Dir = filepath.Join(dir, "planwright", "core")
	if _, err := Open(context.Background(), o); !errors.Is(err, ErrNotRelease) {
		t.Errorf("a non-release build opened %s: %v", o.Dir, err)
	}
	openFresh(t, options(t)).Close()
}

// REQ-B1.10: PLANWRIGHT_CORE_HOME, the override of the launcher's data home,
// names a home of the operator's store too, wherever it points.
func TestANonReleaseBuildNeverOpensAStoreInTheCoreHomeOverride(t *testing.T) {
	core := t.TempDir()
	t.Setenv("HOME", t.TempDir())
	t.Setenv("CLAUDE_CONFIG_DIR", "")
	t.Setenv("CLAUDE_PLUGIN_DATA", "")
	t.Setenv("CLAUDE_DIR", "")
	t.Setenv("PLANWRIGHT_CORE_HOME", core)
	o := options(t)
	o.Dir = filepath.Join(core, "store")
	if _, err := Open(context.Background(), o); !errors.Is(err, ErrNotRelease) {
		t.Errorf("a non-release build opened %s: %v", o.Dir, err)
	}
	openFresh(t, options(t)).Close()
}

// stamp sets the release recipe's link-time stamp for one test.
func stamp(t *testing.T, v string) {
	t.Helper()
	was := release
	release = v
	t.Cleanup(func() { release = was })
}

// REQ-B1.10: only the release recipe's exact link-time stamp makes a release
// build; nothing a caller passes does.
func TestOnlyTheLinkTimeStampMakesAReleaseBuild(t *testing.T) {
	claude := t.TempDir()
	t.Setenv("HOME", "")
	t.Setenv("CLAUDE_CONFIG_DIR", "")
	t.Setenv("CLAUDE_PLUGIN_DATA", "")
	t.Setenv("CLAUDE_DIR", claude)
	for _, v := range []string{"", "1", "yes", "TRUE", "true "} {
		t.Run(fmt.Sprintf("%q", v), func(t *testing.T) {
			stamp(t, v)
			o := options(t)
			o.Dir = filepath.Join(claude, "planwright", "core")
			if _, err := Open(context.Background(), o); !errors.Is(err, ErrNotRelease) {
				t.Errorf("stamp %q opened the operator's store: %v", v, err)
			}
		})
	}
	stamp(t, "true")
	o := options(t)
	o.Dir = filepath.Join(claude, "planwright", "core")
	openFresh(t, o).Close()
}

const stampProbe = "PLANWRIGHT_STORE_STAMP_PROBE"

// REQ-B1.10: a build linked with the release recipe's flags for this package
// is a release build. The linker skips a flag naming a package or variable
// that does not exist, so only linking with them shows they take.
func TestTheReleaseRecipeStampsTheStore(t *testing.T) {
	if os.Getenv(stampProbe) != "" {
		if release != "true" {
			t.Errorf("linked with the release recipe's flags, release is %q", release)
		}
		return
	}
	b, err := os.ReadFile(filepath.Join("..", "..", "..", "scripts", "core-dist.sh"))
	if err != nil {
		t.Fatal(err)
	}
	pkg := regexp.QuoteMeta(reflect.TypeFor[Options]().PkgPath())
	flags := regexp.MustCompile(`-X `+pkg+`\.[^ "]+`).FindAllString(string(b), -1)
	if len(flags) == 0 {
		t.Fatal("scripts/core-dist.sh stamps nothing in this package")
	}
	cmd := exec.CommandContext(t.Context(), "go", "test", "-count=1", "-run", "^TestTheReleaseRecipeStampsTheStore$", "-ldflags", strings.Join(flags, " "), ".")
	cmd.Env = append(slices.Clip(hostEnv), stampProbe+"=1")
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Errorf("a build linked with %q is not a release build: %v\n%s", flags, err, out)
	}
}

// REQ-B1.10: migrations.sum, the list CI holds to appending, is the digest of
// each migration in order.
func TestTheMigrationListMatchesItsSums(t *testing.T) {
	f, err := os.Open("migrations.sum")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	var got []string
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		if line := sc.Text(); line != "" && !strings.HasPrefix(line, "#") {
			got = append(got, line)
		}
	}
	if err := sc.Err(); err != nil {
		t.Fatal(err)
	}
	var want []string
	for i, m := range migrations {
		want = append(want, fmt.Sprintf("%d %s", i+1, sum(m)))
	}
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Errorf("core/internal/store/migrations.sum is stale; its entry lines must be:\n%s", strings.Join(want, "\n"))
	}
}
