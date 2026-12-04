package redact

import (
	"encoding/json"
	"regexp"
	"strings"
	"testing"
)

// FuzzText plants a credential of a fuzz-chosen kind in arbitrary text.
// Wherever one may begin, it is redacted, and redaction never turns valid
// JSON invalid.
func FuzzText(f *testing.F) {
	long := strings.Repeat("a1B2", 9)
	kinds := []struct{ name, plant, secret string }{
		{"github", "ghp_" + long, "ghp_" + long},
		{"github fine-grained", "github_pat_" + long, "github_pat_" + long},
		{"anthropic", "sk-ant-" + long, "sk-ant-" + long},
		{"openai", "sk-" + long, "sk-" + long},
		{"aws", "AKIA" + strings.Repeat("Q", 16), "AKIA" + strings.Repeat("Q", 16)},
		{"google", "AIza" + strings.Repeat("b", 35), "AIza" + strings.Repeat("b", 35)},
		{"jwt", "eyJ" + long + "." + long + "." + long, "eyJ" + long + "." + long + "." + long},
		{"bearer", "Bearer " + long, long},
		{"bearer escaped", "Bearer\\n" + long, long},
		{"bearer encoded", "Bearer%20%2B" + long, long},
		{"assigned", "PASSWORD=" + long, long},
		{"assigned quoted", `PASSWORD="` + long + ` x"`, long},
		{"assigned single", "PASSWORD='" + long + " x'", long},
		{"assigned escaped", `PASSWORD=\"` + long + ` x\"`, long},
		{"assigned joined", `PASSWORD=ab"` + long + ` x"`, long},
		{"assigned ansi", "PASSWORD=$'" + long + "'", long},
		{"url", "https://u:" + long + "@h", long},
		{"url escaped", `https:\/\/u:` + long + "@h", long},
		{"key", "-----BEGIN RSA PRIVATE KEY-----\\n" + long + "\\n-----END RSA PRIVATE KEY-----", long},
		{"key cr", "-----BEGIN RSA PRIVATE KEY-----\r" + long + "\r-----END RSA PRIVATE KEY-----", long},
	}
	kind := func(name string) byte {
		for i, k := range kinds {
			if k.name == name {
				return byte(i)
			}
		}
		f.Fatalf("no credential kind %q", name)
		return 0
	}
	for i := range kinds {
		f.Add(byte(i), "", "")
	}
	f.Add(kind("github"), "echo ", " done")
	f.Add(kind("bearer"), `{"command":"echo hi\n`, `"}`)
	f.Add(kind("bearer escaped"), `{"command":"x\u000a`, `\nEOF"}`)
	f.Add(kind("github"), "Authorization: Bearer ", "")
	f.Add(kind("url"), "curl ", "/path")
	f.Add(kind("url escaped"), `{"u":"`, `\/x"}`)
	f.Add(kind("key"), `{"content":"`, `\nnext"}`)
	f.Add(kind("key cr"), "key: ", "\rnext")
	f.Add(kind("assigned"), "DB_", " run")
	f.Add(kind("github"), "q=x%3D", "")
	f.Add(kind("assigned"), `{"command":"export `, ` && run"}`)
	f.Add(kind("assigned single"), `{"command":"`, ` run"}`)
	f.Add(kind("assigned joined"), `{"command":"`, ` run"}`)
	f.Add(kind("assigned single"), "PASSWD=", "0")
	f.Add(kind("assigned quoted"), `"PASSWD="'`, "0")
	f.Add(kind("bearer escaped"), "ſ", "0")
	f.Add(kind("assigned joined"), "cat <<EOF\nit's done\nEOF\n", " run")
	f.Add(kind("assigned ansi"), `{"command":"echo hi # don't\n`, ` run"}`)
	f.Add(kind("assigned ansi"), `{"command":"echo $'it\\'s' `, ` run"}`)
	f.Add(kind("assigned joined"), `echo "$(echo "it's")" `, " run")
	f.Add(kind("assigned joined"), "echo \"line one\nline two\" ", " run")
	f.Add(kind("assigned joined"), "echo '", `'z run`)
	f.Add(kind("assigned"), `bash -c "`, ` gh pr view 5"`)
	f.Add(kind("assigned joined"), `{"c":"echo \"`, `\""}`)
	f.Fuzz(func(t *testing.T, which byte, before, after string) {
		k := kinds[int(which)%len(kinds)]
		in := before + k.plant + after
		out := Text(in)
		if Text(in) != out {
			t.Fatalf("redaction is not deterministic for %q", in)
		}
		// A keyword glued to a private-key marker is redacted as key text, so
		// the credential after it is a bare word: a known limit, since running
		// the keyword rule first could cut a key body short.
		// Likewise a key marker glued to a dash run before it shares those
		// dashes with the earlier match, which takes the marker's BEGIN.
		glued := k.plant != k.secret && strings.Contains(before, "PRIVATE KEY-----") ||
			strings.HasPrefix(k.plant, "-----BEGIN") && strings.HasSuffix(before, "-")
		again := strings.Contains(before, k.secret) || strings.Contains(after, k.secret)
		// Inside a quoted string, a value read as the nested shell reads it may
		// end before the credential. A joined word the nested reading leaves,
		// or one outside quotes, is left to the other shapes, which cannot take
		// it, when it may hold a substitution, however JSON escapes it, or its
		// name sits inside a quoted string the word goes on to close: a known
		// limit, since redacting it would hide the command from the floor or
		// run past that string's close. Where the name sits is read by
		// openQuotes, its value by nestedValue, and the word by the joined-word
		// shape, as the code reads them; the readings have their own tests.
		// A name inside such a left word of an earlier name is skipped with
		// it, a known limit: the other shapes may stop at a quote before it.
		// A name inside the value the other shapes read for an earlier name in a
		// quoted string is swallowed with it, a known limit.
		// Text holding every placeholder mark gets the shapes' reading alone.
		left := false
		isJSON := json.Valid([]byte(in))
		if strings.HasPrefix(k.name, "assigned") {
			left = insideQuotedReach(in, len(before), isJSON)
		}
		if k.name == "assigned joined" || k.name == "assigned ansi" {
			value := len(before) + strings.IndexByte(k.plant, '=') + 1
			outer, inner := openQuotes(in, [][]int{{len(before)}}, isJSON)
			if end, ok := nestedValue(in, value, outer[0], inner[0], isJSON); outer[0].open() != 0 && ok && freeMark(in) != "" {
				left = end <= len(before)+strings.Index(k.plant, k.secret)
			} else {
				word := wholeShape(isJSON).FindStringSubmatch(in[value:])[2]
				left = !joined(word, isJSON) || closes(word, outer[0], isJSON)
			}
			left = left || insideLeftWord(in, len(before), isJSON)
		}
		if mayStart(before) && !glued && !again && !left && strings.Contains(out, k.secret) {
			t.Fatalf("%q kept the credential: %q", in, out)
		}
		if isJSON && !json.Valid([]byte(out)) {
			t.Fatalf("%q is JSON and became %q", in, out)
		}
		for _, s := range []string{before, after} {
			if json.Valid([]byte(s)) && !json.Valid([]byte(Text(s))) {
				t.Fatalf("%q is JSON and became %q", s, Text(s))
			}
		}
	})
}

// mayStart reports whether a token right after before stands apart from
// it, as the rules read it: at the start, after a non-word byte, a JSON
// escape or a URL-encoded byte.
func mayStart(before string) bool {
	if before == "" {
		return true
	}
	c := before[len(before)-1]
	word := c == '_' || c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
	if !word {
		return true
	}
	n := len(before)
	if n >= 3 && before[n-3] == '%' && isHex(before[n-2:]) {
		return true
	}
	if n >= 2 && before[n-2] == '\\' && strings.IndexByte("nrtfb", c) >= 0 {
		return true
	}
	return n >= 6 && before[n-6] == '\\' && before[n-5] == 'u' && isHex(before[n-4:])
}

func isHex(s string) bool {
	for i := range len(s) {
		c := s[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') && (c < 'A' || c > 'F') {
			return false
		}
	}
	return true
}

// wholeShape is the joined-word shape, for JSON or for text.
func wholeShape(isJSON bool) *regexp.Regexp {
	if isJSON {
		return inJSON[0].re
	}
	return inText[0].re
}

// insideQuotedReach reports whether the name at in[at] lies inside the value
// that the other shapes read for an earlier name sitting in a quoted string
// whose value quotedNames leaves them, a known limit: a shape reads that value
// past the close of the quote the earlier name sits in, so a credential glued
// on after the close is left.
func insideQuotedReach(in string, at int, isJSON bool) bool {
	names := nameEnd.FindAllStringIndex(in, -1)
	outer, _ := openQuotes(in, names, isJSON)
	ends := quotedValues(in, names, isJSON)
	for i, n := range names {
		if n[1] > at {
			break
		}
		if outer[i].open() != 0 && ends[i] < 0 && shapeReach(in, n[1], isJSON) > at {
			return true
		}
	}
	return false
}

// insideLeftWord reports whether the name at in[at] lies inside the word of
// an earlier name that the joined-word shape leaves, as assign reads it after
// quotedNames.
func insideLeftWord(in string, at int, isJSON bool) bool {
	mark := freeMark(in)
	names := nameEnd.FindAllStringIndex(in, -1)
	if mark != "" {
		for i, end := range quotedValues(in, names, isJSON) {
			if end >= 0 && end <= at {
				at += len(mark+"[redacted]") - (end - names[i][1])
			}
		}
		in, _ = quotedNames(in, names, isJSON, mark)
		names = nameEnd.FindAllStringIndex(in, -1)
	}
	outer, _ := openQuotes(in, names, isJSON)
	marks := markAt(in, mark)
	whole := wholeShape(isJSON)
	done, skip := 0, 0
	for i, n := range names {
		if n[0] >= at {
			break
		}
		if n[0] < done || n[0] < skip {
			continue
		}
		for len(marks) > 1 && marks[0] < n[1] {
			marks = marks[1:]
		}
		g := whole.FindStringSubmatchIndex(in[n[1]:max(marks[0], n[1])])
		if len(g) < 6 {
			continue
		}
		word := in[n[1]+g[4] : n[1]+g[5]]
		if !joined(word, isJSON) || closes(word, outer[i], isJSON) {
			if n[1]+g[1] > at {
				return true
			}
			skip = n[1] + g[1]
			continue
		}
		done = n[1] + g[1]
	}
	return false
}

// The oracle excuses a leak only where an earlier quoted name's value
// swallowed the credential's name; one just outside that class stays checked.
func TestOracleExemptionEdge(t *testing.T) {
	const secret = "a1B2a1B2a1B2a1B2a1B2"
	for _, tc := range []struct {
		before, after string
		excused       bool
	}{
		{`"PASSWD="'`, ``, true},
		{`"PASSWD="'`, `0`, true},
		{`"PASSWD=\"'`, ``, true},
		// An earlier name outside quotes is not swallowed by the exemption.
		{`PASSWD=x"'`, ``, false},
		{`PASSWD=ab"c'`, ``, false},
		{`echo PASSWD="'`, ``, false},
		// Nor is one in a quoted string whose value the quoted pass takes.
		{`bash -c "PASSWD=ab" `, ``, false},
		{`"PASSWD=ab"sh -c "x`, ``, false},
		{`"PASSWD=a b"'`, ``, false},
		{`bash -c "PASSWD=x "'`, ``, false},
		// Nor is one whose value the quoted pass leaves but the shapes stop
		// short of the credential.
		{`"PASSWD= "'`, ``, false},
		{`"PASSWD=$(x) "'`, ``, false},
		{``, ``, false},
	} {
		in := tc.before + `PASSWORD="` + secret + ` x"` + tc.after
		if got := insideQuotedReach(in, len(tc.before), json.Valid([]byte(in))); got != tc.excused {
			t.Errorf("%q: excused is %v, want %v", in, got, tc.excused)
		}
		if !tc.excused && strings.Contains(Text(in), secret) {
			t.Errorf("%q kept the credential", in)
		}
	}
}
