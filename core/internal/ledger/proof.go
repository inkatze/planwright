package ledger

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/store"
)

// Forge is what the ledger reads there.
type Forge interface {
	Pull(ctx context.Context, repo, number string) (forge.Pull, error)
	State(ctx context.Context, repo, number string) (forge.State, error)
}

// Proof reads, at its source, what an ask is said to have come to. What a
// session says of it is no source.
type Proof struct {
	Forge Forge
	// Has reports whether the store holds a program's record, by kind:id.
	Has func(ctx context.Context, program, name string) (bool, error)
}

func none(format string, args ...any) error {
	return fmt.Errorf("%w: %s", store.ErrNoEvidence, fmt.Sprintf(format, args...))
}

// Read reads the evidence a reference names: pull:<owner>/<repo>#<n>,
// check:<owner>/<repo>#<n>:<name>, artifact:<absolute path> or
// image:<absolute path>. An image beside it shows what can be seen.
func (p *Proof) Read(ctx context.Context, ref, image string) (store.Evidence, error) {
	kind, at, _ := strings.Cut(ref, ":")
	e := store.Evidence{Kind: kind, Ref: at, Image: image}
	var err error
	switch kind {
	case "pull":
		e.Found, err = p.pull(ctx, at)
	case "check":
		e.Found, err = p.check(ctx, at)
	case "artifact":
		e.Found, err = file(at, false)
	case "image":
		e.Found, err = file(at, true)
		e.Image = at
	default:
		err = none("%q names no source the core reads", ref)
	}
	if err == nil && image != "" {
		_, err = file(image, true)
	}
	return e, err
}

func numbered(at string) (repo, n string, err error) {
	repo, n, ok := strings.Cut(at, "#")
	if !ok || n == "" {
		return "", "", none("%q names no pull request", at)
	}
	return repo, n, nil
}

func (p *Proof) pull(ctx context.Context, at string) (string, error) {
	repo, n, err := numbered(at)
	if err != nil {
		return "", err
	}
	got, err := p.Forge.Pull(ctx, repo, n)
	if err != nil {
		return "", none("the pull request %s: %v", at, err)
	}
	state := "closed"
	switch {
	case got.Merged:
		state = "merged"
	case got.Open:
		state = "open"
	}
	return state + " at " + got.HeadSHA, nil
}

// check is the state of a check's newest run on the pull request's head.
func (p *Proof) check(ctx context.Context, at string) (string, error) {
	repo, rest, err := numbered(at)
	if err != nil {
		return "", err
	}
	n, name, ok := strings.Cut(rest, ":")
	if !ok || name == "" {
		return "", none("%q names no check", at)
	}
	got, err := p.Forge.State(ctx, repo, n)
	if err != nil {
		return "", none("the checks of %s#%s: %v", repo, n, err)
	}
	var last *forge.CheckRun
	for _, c := range got.Commits {
		for i, r := range c.Checks {
			if c.SHA == got.HeadSHA && r.Name == name && (last == nil || r.At.After(last.At)) {
				last = &c.Checks[i]
			}
		}
	}
	if last == nil || last.State == forge.CheckPending {
		return "", none("the check %q has no finished run at the head of %s#%s", name, repo, n)
	}
	return last.State + " at " + got.HeadSHA, nil
}

// isPicture reports whether a file beginning with head is a PNG, JPEG, GIF,
// WebP or BMP. The standard library's own check is in net/http, which the
// executable does not link.
func isPicture(head []byte) bool {
	for _, sign := range []string{"\x89PNG\r\n\x1a\n", "\xff\xd8\xff", "GIF87a", "GIF89a", "BM"} {
		if bytes.HasPrefix(head, []byte(sign)) {
			return true
		}
	}
	return len(head) >= 14 && bytes.HasPrefix(head, []byte("RIFF")) && bytes.HasPrefix(head[8:], []byte("WEBPVP"))
}

// file is the digest of a file that holds something, a picture where one is
// asked for.
func file(path string, picture bool) (string, error) {
	if !filepath.IsAbs(path) {
		return "", none("%q is no absolute path", path)
	}
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() == 0 {
		return "", none("%s is no file that holds anything", path)
	}
	f, err := os.Open(path) //nolint:gosec // G304: the file the session cites, read for its digest alone
	if err != nil {
		return "", none("%v", err)
	}
	defer func() { _ = f.Close() }()
	sum := sha256.New()
	head := make([]byte, 512)
	n, err := io.ReadFull(f, head)
	if n == 0 {
		return "", none("%v", err)
	}
	if picture && !isPicture(head[:n]) {
		return "", none("%s is no picture", path)
	}
	sum.Write(head[:n])
	if _, err := io.Copy(sum, f); err != nil {
		return "", none("%v", err)
	}
	return "sha256:" + hex.EncodeToString(sum.Sum(nil)), nil
}

// Fix refuses unless the record said to carry a problem's fix is there: a pull
// request on the forge, or a rule or a follow-up of the program's store. An
// entry of the decision log and an operator record are the store's to judge.
func (p *Proof) Fix(ctx context.Context, program, name string) error {
	kind, at, _ := strings.Cut(name, ":")
	switch kind {
	case "pull":
		_, err := p.pull(ctx, at)
		return err
	case "decision", "approval":
		// The store reads these where it closes, beside the refusal they answer.
		return nil
	case "rule", "follow-up":
		has, err := p.Has(ctx, program, name)
		if err == nil && !has {
			err = none("the store holds no %s", name)
		}
		return err
	}
	return none("%q names no pull request, rule or follow-up", name)
}
