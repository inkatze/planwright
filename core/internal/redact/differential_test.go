package redact

import (
	"encoding/json"
	"math/rand/v2"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"unicode/utf8"
)

// Main's redaction, frozen in mainText, is the floor this one never goes
// below: on the fuzz seeds, the fuzz corpus and the probes below, no byte
// main redacts shows in Text's output.
func TestNothingMainRedactedShows(t *testing.T) {
	var corpus []string
	for _, k := range fuzzKinds() {
		corpus = append(corpus, k.plant)
		for _, sd := range fuzzSeeds {
			corpus = append(corpus, sd.before+k.plant+sd.after)
		}
	}
	corpus = append(corpus, fuzzCorpus(t)...)
	corpus = append(corpus, mainProbes...)
	for _, in := range corpus {
		if msg := belowMain(in); msg != "" {
			t.Error(msg)
		}
	}
}

// belowMain describes where Text's output of in shows a byte main's
// redaction hides, or is "" where it shows none.
func belowMain(in string) string {
	hidden, ok := redactedBytes(in, mainText(in))
	shown, ok2 := redactedBytes(in, Text(in))
	if !ok || !ok2 {
		return printable(in) + ": an output does not align with its input"
	}
	for i := range hidden {
		if hidden[i] && !shown[i] && !strings.ContainsRune(" \t\r\n", rune(in[i])) {
			return printable(in) + " shows byte " + strconv.Itoa(i) + ", which main redacts"
		}
	}
	return ""
}

// Inputs built at random from the pieces credentials, their separators and
// the text around them are made of meet in ways no list of probes covers.
func TestNothingMainRedactedShowsOnRandomInputs(t *testing.T) {
	n := 5000
	if raceEnabled {
		n = 500
	}
	rng := rand.New(rand.NewPCG(1236, 2026))
	failed := 0
	for range n {
		in := randomInput(rng)
		if msg := belowMain(in); msg != "" {
			failed++
			if failed <= 5 {
				t.Error(msg)
			}
		}
	}
	if failed > 5 {
		t.Errorf("%d of %d random inputs show a byte main redacts", failed, n)
	}
}

// Hiding what either of two readings hides leaves every byte both show, so
// the text around a credential stays, and valid JSON stays valid.
func TestHideBothHidesWhatEitherReadingHides(t *testing.T) {
	n := 1000
	if raceEnabled {
		n = 100
	}
	rng := rand.New(rand.NewPCG(1314, 2026))
	inputs := append(fuzzCorpus(t), mainProbes...)
	for range n {
		in := randomInput(rng)
		inputs = append(inputs, in, `{"c":`+strconv.Quote(in)+`}`)
	}
	shows := func(d draft, size int) []bool {
		out := make([]bool, size)
		if len(d.from) != len(d.s) {
			t.Fatalf("a draft of %d bytes traces %d", len(d.s), len(d.from))
		}
		for _, at := range d.from {
			if at != written {
				out[at] = true
			}
		}
		return out
	}
	for _, in := range inputs {
		floor, own := read(floorDraft(traced(in))), read(traced(in))
		if own.s != text(in) || floor.s != text(floorText(in)) {
			t.Fatalf("%s: tracing a reading changed it", printable(in))
		}
		both := hideBoth(floor, own, len(in))
		a, b, got := shows(floor, len(in)), shows(own, len(in)), shows(both, len(in))
		for i := range got {
			if got[i] != (a[i] && b[i]) {
				t.Errorf("%s: byte %d shown %v, by the readings %v and %v", printable(in), i, got[i], a[i], b[i])
				break
			}
		}
		if json.Valid([]byte(in)) && json.Valid([]byte(floor.s)) && !json.Valid([]byte(both.s)) {
			t.Errorf("%s is JSON and became %q", printable(in), both.s)
		}
	}
}

// bs is a backslash, for the escapes JSON and the shell write.
const bs = "\\"

// pieces are what randomInput joins: credentials' openings, schemes, names,
// separators raw, escaped and encoded, URL parts, key markers and shell
// punctuation.
var pieces = []string{
	"ghp_", "sk-", "sk-ant-", "AKIA", "AIza", "eyJ", ".eyJ", "xoxb-", "glpat-",
	"Bearer", "bearer", "Basic", "token", "Token", "to" + string(rune(kelvin)) + "en", "ba" + string(rune(longS)) + "ic",
	"password=", "PASSWORD=", "api_key=", "secret=", "DB_PASSWORD=", "token=",
	" ", "\t", "\n", bs + "t", bs + "n", "%20", "%2C", "%41", bs + "/", bs + "u0041", bs + `"`,
	"https://u:", "://", ":" + bs + "/" + bs + "/u:", "@", "@host",
	"-----BEGIN " + "RSA PRIVATE KEY-----", "-----END " + "RSA PRIVATE KEY-----", "-----", "MIIE",
	";", "|", "$(", ")", "`", `"`, "'", "&", "-", ".", "=", ":", "(", ",", "/", "_",
}

// randomInput joins a few pieces and runs of letters and digits, long and
// short, as a credential's text and the words around it are.
func randomInput(rng *rand.Rand) string {
	const alnum = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
	var b strings.Builder
	for range 2 + rng.IntN(12) {
		if rng.IntN(5) < 2 {
			for range 1 + rng.IntN(40) {
				b.WriteByte(alnum[rng.IntN(len(alnum))])
			}
			continue
		}
		b.WriteString(pieces[rng.IntN(len(pieces))])
	}
	return b.String()
}

// mainProbes are inputs where the two redactions read a value differently.
var mainProbes = []string{
	"bash -c 'TOKEN=ab(1)cd$(id) rm'",
	"{\"c\":\"bash -c 'TOKEN=abcPASSWORD=x(1)secretTail rm'\"}\n{\"c\":\"x\"}",
	"bash -c \"PASSWORD=ab`x`hunter2xyz$(id) rest\"",
	"bash -c $'PASSWORD=ab`x`hunter2xyz rest'",
	"bash -c \"TOKEN=ab`x`hunter2xyzPASSWORD=q rest\"",
	"bash -c \"PASSWORD=ab`x`cd'e f'$(id) rest\"",
	"I don't know\nDB_PASSWORD=Pa55w0rd|Zq9Xk2Lm7Rt4Vb8",
	"git -c \"user.password=Abc(123)xyzSECRET\" push",
	"curl 'https://h/x?password=Abc(123)xyzSECRET&u=1' -o out",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1\n-----secret2\nsecret3",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1-----ENsecret2\nsecret3",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1-----ENDsecret2\nsecret3",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1\n-----END\nsecret3",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIE\n-----ENDx\nsecret\n-----END RSA PRIVATE KEY-----",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1\n-----BEGIN CERTIFICATE-----\nCERTDATA",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1-----EN-secret2",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1-----B-secret2\nsecret3",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1- rest",
	`{"k":"-----BEGIN ` + `RSA PRIVATE KEY-----\nMIIEsecret1-"}`,
	`{"c":"echo\nghp_abcdefghijklPASSWORD=hunter2hunter2"}`,
	"x%41sk-abcdefghijklmnopqrstPASSWORD=hunter2hunter2",
	`{"c":"echo\ntoken password=abcdefghijklmnopqrst|tail"}`,
	"Authorization: Bearer abcdefgh\u212aijklmnopqrstu",
	"Authorization: Bearer abcdefgh\u017fijklmnopqrstu",
	"Authorization: Bearer aaaaaaaaaaaaaaaaaaaapassword=Xy9",
	`{"h":"Bearer aaaaaaaaaaaaaaaaaaaapassword=Xy9"}`,
	"Basic dXNlcjpwYXNzd29yZA==token=abc",
	"Token aaaaaaaaaaaaaaaaaaaa/secret=ab/c",
	"Bearer passwordaaaaaaaaaaaaaaaaaaaa=Xy9",
	"Authorization: Bearer aaaaaaaaaaaaaaaaaaaapassword==",
	"Authorization: Bearer AAAAAAAAAAAAAAAAAAAAsecret=a|b",
	`{"c":"echo\nAKIAQQQQQQQQQQQQPASSWORD=hunter2xyz"}`,
	"q=x%3DAKIAQQQQQQQQQQQQSECRET=hunter2xyz",
	`{"c":"echo\nAIzaabcdefghijklmnopqrstuvwxyzABCDpasswordX=hunter2xyz"}`,
	`{"c":"echo\nghp_a1B2a1B2a1B2to` + "\u212a" + `en=hunter2xyz"}`,
	"%2Csk-abcdefghijklmnopqrstpa\u017f\u017fword=hunter2xyz",
	"TOKEN=Bearer%20a1B2a1B2a1B2a1B2a1B2a1B2|tailSecretPart",
	`{"u":"https:\/\/u:token=hunter2@hostpart"}`,
	`{"u":"https:\/\/u:abcpassword=xy@hostpart"}`,
	"x ghp_abcdefghijpasswordSECRETTAIL\u017fghp_zzzzzzzzzzzz=hunter2xyz",
	"sk-aaaaaaaaaaaaaaaaaaaatokenSECRETTAIL\u212aAKIAQQQQQQQQQQQQQQQQ=v",
	`\tsk-fghij--oauth2-bearer a1B2a1B2a1B2a1B2a1B2a1B2`,
	`Bearer AAAAAAAAAAAAA\/Bearer a1B2a1B2a1B2a1B2a1B2a1B2`,
	"Bearer%20word=--oauth2-bearer a1B2a1B2a1B2a1B2a1B2a1B2",
	"%2Csk-fghij--oauth2-bearer a1B2a1B2a1B2a1B2a1B2a1B2",
	`\u0041sk-fghij--oauth2-bearer a1B2a1B2a1B2a1B2a1B2a1B2`,
	`{"c":"echo\nghp_abcdefghij-bearer a1B2a1B2a1B2a1B2a1B2a1B2"}`,
	"x%41AIzaabcdefghijklmnopqrstuvwxyzABCD-bearer a1B2a1B2a1B2a1B2a1B2a1B2",
	"%2Csk-fghijklmn--oauth2-to\u212aen a1B2a1B2a1B2a1B2a1B2a1B2",
	"%2Csk-fghijklmn--oauth2-ba\u017fic a1B2a1B2a1B2a1B2a1B2a1B2",
	`\tsk-fghij--oauth2-bearer abcdefghijpassword=a1B2a1B2a1B2a1B2`,
	"AIza" + strings.Repeat("b", 34) + "-AIza" + strings.Repeat("c", 35),
	"x AIza" + strings.Repeat("b", 34) + "-AIza" + strings.Repeat("c", 34) + "-AIza" + strings.Repeat("d", 35),
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIE\\/ghp_aaaaaaaaaa",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIE\\/sk-ant-api_keyapi_key",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIE\\/passwd=abcdefghij.~",
	"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIE\\/https:\\/\\/u:Token=" + strings.Repeat("b", 35) + "to\u212aen",
	"-----BEGIN " + "RSA PRIVATE KEY----------BEGIN " + "RSA PRIVATE KEY-----ghp_QQQQQQQQQQQQQQQQ",
	"-----BEGIN " + "RSA PRIVATE KEY----------BEGIN " + "RSA PRIVATE KEY-----api_key=api_key",
	"-----BEGIN " + "RSA PRIVATE KEY----------BEGIN " + "RSA PRIVATE KEY-----https://u:(@",
}

// placeholder is what either redaction puts in a credential's place, with
// the space a scheme's rule writes before it, which need not be the input's,
// or what is left of one a later rule took the rest of.
var placeholder = regexp.MustCompile(` ?\[redacted(?::[a-z-]+\]|:|\])`)

// redactedBytes marks the bytes of in that out replaced, reading out as in's
// text with placeholders standing for runs of it; false when out does not
// read so.
func redactedBytes(in, out string) ([]bool, bool) {
	kept := placeholder.Split(out, -1)
	var b strings.Builder
	b.WriteString(`(?s)^` + regexp.QuoteMeta(kept[0]))
	for _, k := range kept[1:] {
		b.WriteString(`(.*?)` + regexp.QuoteMeta(k))
	}
	b.WriteString(`$`)
	m := regexp.MustCompile(b.String()).FindStringSubmatchIndex(in)
	if m == nil {
		return nil, false
	}
	hidden := make([]bool, len(in))
	for g := 2; g < len(m); g += 2 {
		for i := m[g]; i < m[g+1]; i++ {
			hidden[i] = true
		}
	}
	return hidden, true
}

// fuzzCorpus is each input in FuzzText's committed corpus, its credential
// planted.
func fuzzCorpus(t *testing.T) []string {
	t.Helper()
	files, err := filepath.Glob(filepath.Join("testdata", "fuzz", "FuzzText", "*"))
	if err != nil {
		t.Fatal(err)
	}
	kinds := fuzzKinds()
	var out []string
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		lines := strings.Split(strings.TrimSpace(string(b)), "\n")
		if len(lines) != 4 {
			t.Fatalf("%s: want a version line and three values", f)
		}
		// A byte is written as the character of its value.
		which, err := strconv.Unquote(strings.TrimSuffix(strings.TrimPrefix(lines[1], "byte("), ")"))
		r, n := utf8.DecodeRuneInString(which)
		if err != nil || n != len(which) || r > 0xff {
			t.Fatalf("%s: %q is no byte", f, lines[1])
		}
		var parts [2]string
		for i, l := range lines[2:] {
			if parts[i], err = strconv.Unquote(strings.TrimSuffix(strings.TrimPrefix(l, "string("), ")")); err != nil {
				t.Fatalf("%s: %q is no string", f, l)
			}
		}
		out = append(out, parts[0]+kinds[int(r)%len(kinds)].plant+parts[1])
	}
	return out
}

// printable is in quoted for a failure message, or only its length when it
// holds a private key, whose lines are never printed.
func printable(in string) string {
	if strings.Contains(in, "PRIVATE"+" KEY") {
		return "a " + strconv.Itoa(len(in)) + "-byte input holding a key"
	}
	return strconv.Quote(in)
}
