package ledger

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

var epoch = time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)

// control-plane REQ-J1.3: a message the store could not take is kept beside
// it, masked, and only once the ledger keeps messages at all.
func TestAMessageTheStoreRefusedIsKeptAside(t *testing.T) {
	a := Aside{Dir: filepath.Join(t.TempDir(), "aside")}
	in := store.Arrival{Session: "mc", Sender: store.Operator, Kind: store.FromOperator, Words: "Ask ana@example.com about it."}
	if err := a.Keep(in, epoch); !errors.Is(err, errNotKept) {
		t.Errorf("before the ledger is live: %v", err)
	}
	if err := a.Begin(); err != nil {
		t.Fatal(err)
	}
	for i := range 2 {
		if err := a.Keep(in, epoch.Add(time.Duration(i)*time.Second)); err != nil {
			t.Fatal(err)
		}
	}
	got, err := a.Waiting()
	if err != nil || len(got) != 2 {
		t.Fatalf("%+v, %v", got, err)
	}
	if got[0].Words != "Ask [email] about it." || !got[0].At.Equal(epoch) || !strings.HasPrefix(got[0].ID, "req-") || got[0].ID == got[1].ID {
		t.Errorf("kept %+v", got)
	}
	info, err := os.Stat(filepath.Join(a.Dir, got[0].ID+".json"))
	if err != nil || info.Mode().Perm() != 0o600 {
		t.Errorf("%v, %v", info, err)
	}
	if err := a.Done(got[0].ID); err != nil {
		t.Fatal(err)
	}
	if got, err := a.Waiting(); err != nil || len(got) != 1 {
		t.Errorf("after one came in: %+v, %v", got, err)
	}
}

func TestAFileNobodyCanReadIsAnError(t *testing.T) {
	a := Aside{Dir: t.TempDir()}
	if err := os.WriteFile(filepath.Join(a.Dir, "req-1.json"), []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := a.Waiting(); err == nil || !strings.Contains(err.Error(), "req-1.json") {
		t.Errorf("got %v", err)
	}
}

func TestNoFolderHoldsNothing(t *testing.T) {
	if got, err := (Aside{Dir: filepath.Join(t.TempDir(), "none")}).Waiting(); err != nil || len(got) != 0 {
		t.Errorf("%+v, %v", got, err)
	}
}

// Two calls may take the same message in: the one that comes second finds it
// gone, which is no error.
func TestAMessageAnotherTookInIsGone(t *testing.T) {
	a := Aside{Dir: t.TempDir()}
	if err := a.Keep(store.Arrival{Session: "mc", Sender: store.Operator, Kind: store.FromOperator, Words: "Go."}, epoch); err != nil {
		t.Fatal(err)
	}
	got, err := a.Waiting()
	if err != nil || len(got) != 1 {
		t.Fatalf("%+v, %v", got, err)
	}
	for range 2 {
		if err := a.Done(got[0].ID); err != nil {
			t.Error(err)
		}
	}
	// A name in the listing whose file went before it was read.
	if err := os.Symlink("gone", filepath.Join(a.Dir, "req-2.json")); err != nil {
		t.Fatal(err)
	}
	if got, err := a.Waiting(); err != nil || len(got) != 0 {
		t.Errorf("%+v, %v", got, err)
	}
}
