package mask

import "testing"

func TestOnlyTheValuesAreMasked(t *testing.T) {
	token := "ghp_" + "abcdefghijklmnopqrstuvwxyz0123456789"
	for in, want := range map[string]string{
		"mail ana.b+x@example.co.uk, please":              "mail [email], please",
		"call +52 (999) 123-4567 tomorrow":                "call [phone] tomorrow",
		"call 999 123 45 67.":                             "call [phone].",
		"9991234567":                                      "[phone]",
		"+4915112345678 and (555) 123-4567":               "[phone] and [phone]",
		"on 2026-12-24 at 10:30, #1339":                   "on 2026-12-24 at 10:30, #1339",
		"2026-12-24 10 items, 1.96.0, 12 345":             "2026-12-24 10 items, 1.96.0, 12 345",
		"commit 745107685abc, 4111 of 5000":               "commit 745107685abc, 4111 of 5000",
		"sha 0123456789abcdef0123456789abcdef":            "sha 0123456789abcdef0123456789abcdef",
		"see @ana and a@b":                                "see @ana and a@b",
		"héllo\nwörld":                                    "héllo\nwörld",
		"tel:+529991234567 or WhatsApp:9991234567":        "tel:[phone] or WhatsApp:[phone]",
		"9991234567 9997654321":                           "[phone]",
		"999 123 4567 999 765 4321":                       "[phone]",
		"call 9991234567 3pm":                             "call [phone] 3pm",
		"on 2026-12-24 9991234567":                        "on 2026-12-24 [phone]",
		"2026-12-24 2026-12-25, 2026-12-24-093015":        "2026-12-24 2026-12-25, 2026-12-24-093015",
		"run 123456789012345678, sha256:01234567890123ab": "run 123456789012345678, sha256:01234567890123ab",
	} {
		if got := Text(in); got != want {
			t.Errorf("Text(%q) = %q, want %q", in, got, want)
		}
		if Shaped(Text(in)) {
			t.Errorf("the masked form of %q still reads as holding a value", in)
		}
	}
	if got := Text("use " + token); got == "use "+token || Shaped(got) || !Shaped("use "+token) {
		t.Errorf("a token stayed: %q", got)
	}
}
