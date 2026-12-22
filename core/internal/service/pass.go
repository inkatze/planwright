package service

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"

	"github.com/inkatze/planwright/core/internal/store"
)

// Notify hands the notification seam one push to the operator, under a key
// that names what it is about.
type Notify func(ctx context.Context, key, text string) error

// Pass is one turn of the inbox, the same in both modes: it delivers what is
// due to its owner, fires the timers due and makes the pushes owed. deliver,
// when set, sees each delivery to a session. The store decides under its
// write lock, so two passes at once deliver, raise and push nothing twice.
func Pass(ctx context.Context, s *store.Store, rt store.Routing, notify Notify, deliver func(store.Delivery)) error {
	due, err := s.Due(ctx, rt)
	if err != nil || !due {
		return err
	}
	ds, err := s.Deliveries(ctx, rt)
	if err != nil {
		return err
	}
	for _, d := range ds {
		if deliver != nil && d.To != store.Operator {
			deliver(d)
		}
	}
	if _, err := s.Escalate(ctx, rt); err != nil {
		return err
	}
	// A raise to the escalation hub is an item of its own, delivered on this
	// turn rather than the next.
	raised, err := s.Deliveries(ctx, rt)
	if err != nil {
		return err
	}
	for _, d := range raised {
		if deliver != nil && d.To != store.Operator {
			deliver(d)
		}
	}
	owed, err := s.Notifications(ctx, rt)
	if err != nil {
		return err
	}
	var errs []error
	for _, p := range owed {
		if err := notify(ctx, pushKey(p.Item.ID), p.Text); err != nil {
			errs = append(errs, fmt.Errorf("pushing %s to the operator: %w", p.Item.ID, err))
			continue
		}
		errs = append(errs, s.Notified(ctx, p.Item.ID))
	}
	return errors.Join(errs...)
}

// pushKey names an item to the notification seam, whose keys take no colon.
func pushKey(id string) string {
	sum := sha256.Sum256([]byte(id))
	return "inbox-" + hex.EncodeToString(sum[:16])
}
