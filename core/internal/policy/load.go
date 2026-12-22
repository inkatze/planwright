package policy

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"

	"github.com/inkatze/planwright/core/internal/floor"
)

// Name is the routine-classes file's name, in the install's config directory
// and, as the operator's replacement for it, in the data home.
const Name = "routine-classes.json"

// Keeper holds the last policy that loaded, so a bad edit leaves it in force.
type Keeper interface {
	LastPolicy(ctx context.Context) (digest, body string, err error)
	KeepPolicy(ctx context.Context, digest, body string) error
}

// File is the policy file in force: the operator's in the data home when
// there is one, which replaces the shipped one whole, else the shipped one.
func File(root, dataHome string) string {
	if dataHome != "" {
		own := filepath.Join(dataHome, Name)
		if _, err := os.Stat(own); err == nil {
			return own
		}
	}
	return filepath.Join(root, "config", Name)
}

func digest(body []byte) string {
	s := sha256.Sum256(body)
	return "sha256:" + hex.EncodeToString(s[:])
}

// Load reads and validates the policy file; Keep then keeps it. A file that
// does not load returns the error with the policy kept before it, or with an
// empty policy, which allows nothing, when none was kept. A file whose text
// the keeper already holds is not judged again.
func Load(ctx context.Context, f *floor.Floor, k Keeper, root, file string) (*Policy, error) {
	keptDigest, keptBody, err := k.LastPolicy(ctx)
	if err != nil {
		return &Policy{Version: 1, root: root}, fmt.Errorf("routine classes: reading the kept policy: %w", err)
	}
	fallback := func(cause error) (*Policy, error) {
		if keptBody != "" {
			if p, err := Parse([]byte(keptBody), root); err == nil {
				p.Digest = keptDigest
				return p, cause
			}
		}
		return &Policy{Version: 1, root: root}, cause
	}
	body, err := os.ReadFile(file) //nolint:gosec // the path is the install's or the operator's own
	if err != nil {
		return fallback(fmt.Errorf("routine classes: %w", err))
	}
	d := digest(body)
	p, err := Parse(body, root)
	if err != nil {
		return fallback(err)
	}
	p.Digest = d
	if d == keptDigest {
		return p, nil
	}
	if err := p.Validate(f); err != nil {
		return fallback(err)
	}
	p.unkept = string(body)
	return p, nil
}

// Keep keeps a policy Load read that k does not hold yet, and is a no-op for
// any other. It writes, so a caller answering a call keeps the policy once
// the answer is out and logged.
func (p *Policy) Keep(ctx context.Context, k Keeper) error {
	if p.unkept == "" {
		return nil
	}
	if err := k.KeepPolicy(ctx, p.Digest, p.unkept); err != nil {
		return fmt.Errorf("routine classes: keeping the policy: %w", err)
	}
	p.unkept = ""
	return nil
}
