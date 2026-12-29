package ledger

import (
	"bytes"
	"context"
	"errors"
	"image"
	"image/color"
	"image/gif"
	"image/jpeg"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/store"
)

type fakeForge struct{ checks []forge.CheckRun }

func (f fakeForge) Pull(_ context.Context, repo, n string) (forge.Pull, error) {
	if repo != "acme/widgets" || n != "7" {
		return forge.Pull{}, errors.New("no such pull request")
	}
	return forge.Pull{Number: "7", Merged: true, HeadSHA: "c1"}, nil
}

func (f fakeForge) State(ctx context.Context, repo, n string) (forge.State, error) {
	p, err := f.Pull(ctx, repo, n)
	return forge.State{Pull: p, Whole: true, Commits: []forge.CommitState{{SHA: "c0", Checks: []forge.CheckRun{{Name: "old", State: forge.CheckSuccess}}},
		{SHA: "c1", Checks: f.checks}}}, err
}

func proof(checks ...forge.CheckRun) *Proof {
	return &Proof{Forge: fakeForge{checks}, Has: func(_ context.Context, program, name string) (bool, error) {
		return program == "alpha" && name == "rule:r-1", nil
	}}
}

func TestEvidenceIsReadAtItsSource(t *testing.T) {
	dir := t.TempDir()
	shot, note := filepath.Join(dir, "shot.png"), filepath.Join(dir, "note.md")
	for path, body := range map[string]string{shot: "\x89PNG\r\n\x1a\nrest", note: "It is first.", filepath.Join(dir, "empty"): ""} {
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	p := proof(forge.CheckRun{Name: "test", State: forge.CheckSuccess, At: epoch}, forge.CheckRun{Name: "test", State: "FAILURE", At: epoch.Add(time.Hour)},
		forge.CheckRun{Name: "slow", State: forge.CheckPending})
	for _, c := range []struct{ ref, image, kind, found string }{
		{"pull:acme/widgets#7", "", "pull", "merged at c1"},
		{"check:acme/widgets#7:test", "", "check", "FAILURE at c1"},
		{"artifact:" + note, shot, "artifact", "sha256:"},
		{"image:" + shot, "", "image", "sha256:"},
	} {
		e, err := p.Read(t.Context(), c.ref, c.image)
		if err != nil || e.Kind != c.kind || !strings.HasPrefix(e.Found, c.found) || c.image != e.Image && c.kind != "image" || c.kind == "image" && e.Image != shot {
			t.Errorf("%s: %+v, %v", c.ref, e, err)
		}
	}
	for _, c := range [][2]string{
		{"", ""}, {"the worker says it is done", ""}, {"word:done", ""},
		{"pull:acme/widgets#8", ""}, {"pull:acme/widgets", ""},
		{"check:acme/widgets#7:slow", ""}, {"check:acme/widgets#7:old", ""}, {"check:acme/widgets#7", ""},
		{"artifact:" + filepath.Join(dir, "none"), ""}, {"artifact:" + filepath.Join(dir, "empty"), ""}, {"artifact:" + dir, ""}, {"artifact:note.md", ""},
		{"image:" + note, ""}, {"pull:acme/widgets#7", note},
	} {
		if e, err := p.Read(t.Context(), c[0], c[1]); !errors.Is(err, store.ErrNoEvidence) {
			t.Errorf("%q with %q: %+v, %v", c[0], c[1], e, err)
		}
	}
}

// Each kind of picture is told by its first bytes, and nothing else by them.
func TestAPictureIsToldByItsFirstBytes(t *testing.T) {
	dot := image.NewPaletted(image.Rect(0, 0, 1, 1), color.Palette{color.Black})
	encoded := func(encode func(w io.Writer) error) string {
		t.Helper()
		var b bytes.Buffer
		if err := encode(&b); err != nil {
			t.Fatal(err)
		}
		return b.String()
	}
	for name, c := range map[string]struct {
		body    string
		picture bool
	}{
		"png":          {encoded(func(w io.Writer) error { return png.Encode(w, dot) }), true},
		"jpeg":         {encoded(func(w io.Writer) error { return jpeg.Encode(w, dot, nil) }), true},
		"gif":          {encoded(func(w io.Writer) error { return gif.Encode(w, dot, nil) }), true},
		"old gif":      {"GIF87a\x01\x00\x01\x00", true},
		"webp":         {"RIFF\x24\x00\xff\x00WEBPVP8 ", true},
		"bmp":          {"BM\x3a\x00\x00\x00\x00\x00\x00\x00\x36\x00", true},
		"a sound":      {"RIFF\x24\x00\x00\x00WAVEfmt ", false},
		"a short riff": {"RIFF", false},
		"runes":        {"\u0089PNG\r\n\x1a\n", false},
		"text":         {"It shows the panel.", false},
	} {
		path := filepath.Join(t.TempDir(), "shot")
		if err := os.WriteFile(path, []byte(c.body), 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := proof().Read(t.Context(), "image:"+path, ""); (err == nil) != c.picture {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestAFixIsFoundWhereItIsNamed(t *testing.T) {
	p := proof()
	for _, name := range []string{"pull:acme/widgets#7", "rule:r-1"} {
		if err := p.Fix(t.Context(), "alpha", name); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
	for _, name := range []string{"", "pull:acme/widgets#8", "rule:r-2", "request:req-1", "it is fixed"} {
		if err := p.Fix(t.Context(), "alpha", name); err == nil {
			t.Errorf("%q was found", name)
		}
	}
	if err := p.Fix(t.Context(), "beta", "rule:r-1"); err == nil {
		t.Error("another program's record was found")
	}
}
