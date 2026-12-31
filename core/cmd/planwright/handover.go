package main

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"syscall"

	"github.com/inkatze/planwright/core/internal/service"
)

// handoverName is the file, beside the store, that carries a daemon's workers
// across its exec.
const handoverName = "daemon.handover"

// handover is that file's text. The process and the nonce tie it to one exec:
// a file a killed daemon left names descriptors that are no longer its own.
type handover struct {
	PID     int                `json:"pid"`
	Nonce   string             `json:"nonce"`
	Workers []service.Handover `json:"workers"`
}

func leaveHandover(dir string, workers []service.Handover) (string, error) {
	if err := dropHandover(dir); err != nil {
		return "", err
	}
	h := handover{PID: os.Getpid(), Nonce: rand.Text(), Workers: workers}
	b, err := json.Marshal(h)
	if err != nil {
		return "", err
	}
	//nolint:gosec // G304: a fixed name in the store's own directory.
	f, err := os.OpenFile(filepath.Join(dir, handoverName), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return "", err
	}
	_, err = f.Write(b)
	return h.Nonce, errors.Join(err, f.Close())
}

func dropHandover(dir string) error {
	err := os.Remove(filepath.Join(dir, handoverName)) //nolint:gosec // G703: a fixed name in the store's own directory.
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	return err
}

// takeHandover reads the handover left for this process under nonce and
// removes it.
func takeHandover(dir, nonce string) ([]service.Handover, error) {
	//nolint:gosec // G304: a fixed name in the store's own directory, no link followed.
	f, err := os.OpenFile(filepath.Join(dir, handoverName), os.O_RDONLY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return nil, err
	}
	b, rerr := io.ReadAll(f)
	if err := errors.Join(rerr, f.Close(), dropHandover(dir)); err != nil {
		return nil, err
	}
	var h handover
	if err := json.Unmarshal(b, &h); err != nil {
		return nil, fmt.Errorf("the handover cannot be read: %w", err)
	}
	if h.PID != os.Getpid() || h.Nonce != nonce {
		return nil, errors.New("the handover was not left for this process")
	}
	return h.Workers, nil
}
