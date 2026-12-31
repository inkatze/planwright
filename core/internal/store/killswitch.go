package store

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
)

// The kill switch's acts, as an approval record names them, and the target
// the record names.
const (
	ActKillSwitch      = "kill-switch-throw"
	ActKillSwitchReset = "kill-switch-reset"
	KillSwitchTarget   = "core"
)

// TierKillSwitch is the decision log tier a throw or reset is logged under.
const TierKillSwitch = "kill-switch"

// KillSwitchThrown reports whether the kill switch is thrown: every session
// on the shell path, the engine in shadow whatever its live switch says.
func (s *Store) KillSwitchThrown(ctx context.Context) (bool, error) {
	var thrown bool
	err := s.db.QueryRowContext(ctx, "SELECT thrown FROM kill_switch WHERE id=1").Scan(&thrown)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	return thrown, busy(err)
}

// ThrowKillSwitch throws the kill switch, only on the approval record named,
// which must name the throw and the commit; the throw is logged and reported.
func (s *Store) ThrowKillSwitch(ctx context.Context, approval, commit string) error {
	return s.setKillSwitch(ctx, true, approval, commit)
}

// ResetKillSwitch returns the switch to its rest, on its own approval record.
func (s *Store) ResetKillSwitch(ctx context.Context, approval, commit string) error {
	return s.setKillSwitch(ctx, false, approval, commit)
}

func (s *Store) setKillSwitch(ctx context.Context, thrown bool, approval, commit string) error {
	act, word := ActKillSwitch, "thrown"
	if !thrown {
		act, word = ActKillSwitchReset, "reset"
	}
	if approval == "" {
		return fmt.Errorf("%w: no approval record is named", ErrNoApproval)
	}
	now := s.clock.Now().UTC()
	return s.write(ctx, func(tx *sql.Tx) error {
		use := ApprovalUse{ID: approval, Act: act, Target: KillSwitchTarget, Commit: commit}
		single, err := matchApproval(ctx, tx, use, now)
		if err != nil {
			return err
		}
		var was bool
		err = tx.QueryRowContext(ctx, "SELECT thrown FROM kill_switch WHERE id=1").Scan(&was)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		if was == thrown {
			return fmt.Errorf("store: the kill switch is already %s", map[bool]string{true: "thrown", false: "at rest"}[thrown])
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO kill_switch (id, thrown, approval, at) VALUES (1,?,?,?)
			ON CONFLICT (id) DO UPDATE SET thrown=excluded.thrown, approval=excluded.approval, at=excluded.at`,
			thrown, approval, now.Unix()); err != nil {
			return err
		}
		if single {
			if _, err := tx.ExecContext(ctx, "UPDATE approvals SET used=? WHERE id=?", now.Unix(), approval); err != nil {
				return err
			}
		}
		text := fmt.Sprintf("the kill switch was %s on approval record %s", word, approval)
		if thrown {
			text += ": every session is on the shell path, the engine runs in shadow and the floor still denies"
		}
		if _, err := tx.ExecContext(ctx, "INSERT INTO events (kind, body, at) VALUES (?,?,?)", OperatorReport, text, now.Unix()); err != nil {
			return err
		}
		sum := sha256.Sum256([]byte(act + "\x00" + approval))
		return s.appendDecision(ctx, tx, DecisionEntry{Outcome: word, Tier: TierKillSwitch, Class: act, Reason: text,
			Digest: "sha256:" + hex.EncodeToString(sum[:])}, now)
	})
}
