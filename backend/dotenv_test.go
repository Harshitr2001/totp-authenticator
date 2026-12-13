package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestParseEnv(t *testing.T) {
	in := `
# comment
TOTP_ENC_KEY=q83vEjRWeJq8+/3vEjRWeJq8+/3vEjRWeJq8+/3vEjQ=
export ADDR = :9090
TOTP_ISSUER="Acme \"Demo\"" # trailing comment
LITERAL='a\nb #not-a-comment'
UNQUOTED=hello world # comment
EMPTY=
`
	got, err := parseEnv(strings.NewReader(in))
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]string{
		"TOTP_ENC_KEY": "q83vEjRWeJq8+/3vEjRWeJq8+/3vEjRWeJq8+/3vEjQ=",
		"ADDR":         ":9090",
		"TOTP_ISSUER":  `Acme "Demo"`,
		"LITERAL":      `a\nb #not-a-comment`,
		"UNQUOTED":     "hello world",
		"EMPTY":        "",
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	if len(got) != len(want) {
		t.Errorf("got %d vars, want %d: %v", len(got), len(want), got)
	}
}

func TestParseEnvErrors(t *testing.T) {
	for _, in := range []string{"NO_EQUALS", "1BAD=x", `Q="open`, "Q='open", `Q="x" junk`} {
		if _, err := parseEnv(strings.NewReader(in)); err == nil {
			t.Errorf("%q: expected an error", in)
		}
	}
}

func TestLoadEnvFileRealEnvWins(t *testing.T) {
	path := filepath.Join(t.TempDir(), "backend.env")
	if err := os.WriteFile(path, []byte("DOTENV_T_A=from-file\nDOTENV_T_B=from-file\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("ENV_FILE", path)
	t.Setenv("DOTENV_T_A", "from-env")
	os.Unsetenv("DOTENV_T_B")
	t.Cleanup(func() { os.Unsetenv("DOTENV_T_B") })

	if got, err := loadEnvFile(); err != nil || got != path {
		t.Fatalf("loadEnvFile = %q, %v", got, err)
	}
	if v := os.Getenv("DOTENV_T_A"); v != "from-env" {
		t.Errorf("real env should win, got %q", v)
	}
	if v := os.Getenv("DOTENV_T_B"); v != "from-file" {
		t.Errorf("file value not applied, got %q", v)
	}

	t.Setenv("ENV_FILE", filepath.Join(t.TempDir(), "missing.env"))
	if _, err := loadEnvFile(); err == nil {
		t.Error("an explicit ENV_FILE that doesn't exist should fail")
	}
}
