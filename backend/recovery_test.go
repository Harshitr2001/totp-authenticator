package main

import (
	"context"
	"strings"
	"testing"
	"time"
)

// enrolledUser registers, enables 2FA and returns the client (signed out),
// the TOTP secret and the recovery codes.
func enrolledUser(t *testing.T, srv *Server, name string) (*client, string, []string, map[string]string) {
	t.Helper()
	c := &client{t: t, h: srv.routes()}
	creds := map[string]string{"username": name, "password": "password123"}
	_, out := c.do("POST", "/api/register", creds)
	c.token = out["token"].(string)
	_, setup := c.do("POST", "/api/totp/setup", nil)
	secret := setup["secret"].(string)
	status, en := c.do("POST", "/api/totp/enable", map[string]string{"code": codeFor(t, secret, time.Now().Add(-30*time.Second))})
	if status != 200 {
		t.Fatalf("enable: %d %v", status, en)
	}
	raw := en["recovery_codes"].([]any)
	codes := make([]string, len(raw))
	for i, v := range raw {
		codes[i] = v.(string)
	}
	c.token = ""
	return c, secret, codes, creds
}

func (c *client) mfaLogin(creds map[string]string, code string) (int, map[string]any) {
	_, login := c.do("POST", "/api/login", creds)
	return c.do("POST", "/api/login/totp", map[string]string{"mfa_challenge": login["mfa_challenge"].(string), "code": code})
}

func TestRecoveryCodeLogin(t *testing.T) {
	srv := newTestServer(t)
	c, _, codes, creds := enrolledUser(t, srv, "dave")
	if len(codes) != recoveryCodeCount {
		t.Fatalf("got %d codes", len(codes))
	}

	// Upper case with spaces still works, and the response says how many are left.
	typed := strings.ToUpper(strings.ReplaceAll(codes[0], "-", " "))
	status, out := c.mfaLogin(creds, typed)
	if status != 200 || out["used_recovery_code"] != true || out["recovery_codes_remaining"] != float64(9) {
		t.Fatalf("recovery login: %d %v", status, out)
	}
	if status, _ := c.mfaLogin(creds, codes[0]); status != 401 {
		t.Fatalf("used recovery code must not work twice, got %d", status)
	}
	if status, _ := c.mfaLogin(creds, "zzzzz-zzzzz"); status != 401 {
		t.Fatalf("unknown recovery code accepted: %d", status)
	}

	c.token = out["token"].(string)
	_, me := c.do("GET", "/api/me", nil)
	if me["recovery_codes_remaining"] != float64(9) {
		t.Fatalf("me: %v", me)
	}
}

func TestRegenerateAndDisable(t *testing.T) {
	srv := newTestServer(t)
	c, secret, oldCodes, creds := enrolledUser(t, srv, "erin")
	_, out := c.mfaLogin(creds, codeFor(t, secret, time.Now()))
	c.token = out["token"].(string)

	if status, _ := c.do("POST", "/api/recovery-codes/regenerate", map[string]string{"code": "000000"}); status != 400 {
		t.Fatalf("regenerate needs a valid code, got %d", status)
	}
	// Regenerate using an old recovery code as proof; all old codes then die.
	status, regen := c.do("POST", "/api/recovery-codes/regenerate", map[string]string{"code": oldCodes[1]})
	if status != 200 || len(regen["recovery_codes"].([]any)) != recoveryCodeCount {
		t.Fatalf("regenerate: %d %v", status, regen)
	}
	newCode := regen["recovery_codes"].([]any)[0].(string)
	session := c.token
	c.token = ""
	if status, _ := c.mfaLogin(creds, oldCodes[2]); status != 401 {
		t.Fatalf("old recovery code still works after regenerate: %d", status)
	}

	// Lost phone: turn 2FA off with a recovery code. Codes are deleted.
	c.token = session
	if status, out := c.do("POST", "/api/totp/disable", map[string]string{"code": newCode}); status != 200 {
		t.Fatalf("disable with recovery code: %d %v", status, out)
	}
	_, me := c.do("GET", "/api/me", nil)
	if me["totp_enabled"] != false || me["recovery_codes_remaining"] != float64(0) {
		t.Fatalf("after disable: %v", me)
	}
}

func TestSecretsEncryptedAtRest(t *testing.T) {
	srv := newTestServer(t)
	_, secret, codes, _ := enrolledUser(t, srv, "frank")
	ctx := context.Background()

	var enc []byte
	var pending *[]byte
	if err := srv.store.db.QueryRow(ctx,
		`SELECT totp_secret_enc, pending_secret_enc FROM users WHERE username = 'frank'`).Scan(&enc, &pending); err != nil {
		t.Fatal(err)
	}
	if len(enc) == 0 || strings.Contains(string(enc), secret) || pending != nil {
		t.Fatalf("secret not encrypted as expected (len=%d pending=%v)", len(enc), pending)
	}
	var plaintextHits int
	if err := srv.store.db.QueryRow(ctx,
		`SELECT count(*) FROM recovery_codes WHERE encode(code_hash, 'escape') LIKE '%' || $1 || '%'`,
		normalizeRecoveryCode(codes[0])).Scan(&plaintextHits); err != nil {
		t.Fatal(err)
	}
	if plaintextHits != 0 {
		t.Fatal("recovery code stored in plain text")
	}
}

// A database from before encryption: plaintext columns get encrypted and dropped.
func TestMigratePlaintextSecrets(t *testing.T) {
	srv := newTestServer(t)
	ctx := context.Background()
	db := srv.store.db
	if _, err := db.Exec(ctx, `ALTER TABLE users ADD COLUMN totp_secret TEXT, ADD COLUMN pending_secret TEXT`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(ctx, `INSERT INTO users (username, password_salt, password_hash, totp_enabled, totp_secret)
		VALUES ('legacy', '\x00', '\x00', true, 'JBSWY3DPEHPK3PXP')`); err != nil {
		t.Fatal(err)
	}
	if err := srv.store.migratePlaintextSecrets(ctx); err != nil {
		t.Fatal(err)
	}
	u, err := srv.store.GetUser(ctx, "legacy")
	if err != nil || u.TOTPSecret != "JBSWY3DPEHPK3PXP" || !u.TOTPEnabled {
		t.Fatalf("after migration: %+v %v", u, err)
	}
	var cols int
	_ = db.QueryRow(ctx, `SELECT count(*) FROM information_schema.columns
		WHERE table_name = 'users' AND column_name IN ('totp_secret', 'pending_secret')`).Scan(&cols)
	if cols != 0 {
		t.Fatal("plaintext columns not dropped")
	}
}
