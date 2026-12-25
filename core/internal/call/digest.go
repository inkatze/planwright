package call

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"strings"
)

// Digest identifies the call itself, apart from who made it and where: the
// session's kind, the tool and the input the engine judges. A shell tool's
// description and limits are left out, so a call made again with others is the
// same call, though the floor still refuses a credential in any of them.
func Digest(kind string, c Call) string {
	in := string(c.Input)
	var fields map[string]any
	dec := json.NewDecoder(strings.NewReader(in))
	dec.UseNumber()
	if json.Valid(c.Input) && dec.Decode(&fields) == nil && fields != nil {
		if c.Tool == "Bash" || c.Tool == "Monitor" || c.Tool == "PowerShell" {
			for _, k := range []string{"description", "timeout", "timeout_ms", "run_in_background"} {
				delete(fields, k)
			}
		}
		if b, err := json.Marshal(fields); err == nil {
			in = string(b)
		}
	}
	s := sha256.Sum256([]byte(kind + "\x00" + c.Tool + "\x00" + in))
	return "call:sha256:" + hex.EncodeToString(s[:])
}
