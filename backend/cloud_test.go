package main

import (
	"bytes"
	"context"
	"net/http"
	"testing"
)

const (
	secretA = "JBSWY3DPEHPK3PXP"
	secretB = "KRSXG5CTMVRXEZLU"
)

func entry(id, issuer, secret string, at int64) map[string]any {
	return map[string]any{"id": id, "issuer": issuer, "account": "alice", "secret": secret,
		"algorithm": "SHA1", "digits": 6, "period": 30, "updated_at": at}
}

func appSignIn(t *testing.T, h http.Handler, path string, wantStatus int) *client {
	t.Helper()
	c := &client{t: t, h: h}
	st, out := c.do("POST", path, map[string]string{"email": "Alice@Example.com", "password": "correct horse"})
	if st != wantStatus {
		t.Fatalf("%s: status %d, body %v", path, st, out)
	}
	c.token, _ = out["token"].(string)
	return c
}

func syncIDs(t *testing.T, c *client, changes ...map[string]any) []string {
	t.Helper()
	if changes == nil {
		changes = []map[string]any{}
	}
	st, out := c.do("POST", "/api/app/sync", map[string]any{"changes": changes})
	if st != http.StatusOK {
		t.Fatalf("sync: status %d, body %v", st, out)
	}
	var ids []string
	for _, a := range out["accounts"].([]any) {
		ids = append(ids, a.(map[string]any)["id"].(string))
	}
	return ids
}

func TestAppSyncAcrossDevices(t *testing.T) {
	srv := newTestServer(t)
	h := srv.routes()

	phone1 := appSignIn(t, h, "/api/app/register", http.StatusCreated)
	if got := syncIDs(t, phone1, entry("entry-0001", "GitHub", secretA, 1000)); len(got) != 1 {
		t.Fatalf("after first sync: %v", got)
	}

	// Email is case-insensitive; a second phone sees phone1's entry and adds one.
	phone2 := appSignIn(t, h, "/api/app/login", http.StatusOK)
	if got := syncIDs(t, phone2, entry("entry-0002", "Google", secretB, 2000)); len(got) != 2 {
		t.Fatalf("phone2 should see both entries, got %v", got)
	}

	// phone2 deletes entry-0001; phone1 then pushes an older edit of it,
	// which must not resurrect it.
	syncIDs(t, phone2, map[string]any{"id": "entry-0001", "deleted": true, "updated_at": 3000})
	got := syncIDs(t, phone1, entry("entry-0001", "GitHub (old edit)", secretA, 1500))
	if len(got) != 1 || got[0] != "entry-0002" {
		t.Fatalf("stale edit resurrected a deleted entry: %v", got)
	}

	// A newer re-add with the same id does win.
	if got := syncIDs(t, phone1, entry("entry-0001", "GitHub", secretA, 4000)); len(got) != 2 {
		t.Fatalf("newer re-add should win: %v", got)
	}
}

func TestAppSecretsEncryptedAndTombstonesWiped(t *testing.T) {
	srv := newTestServer(t)
	h := srv.routes()
	c := appSignIn(t, h, "/api/app/register", http.StatusCreated)
	syncIDs(t, c, entry("entry-0001", "GitHub", secretA, 1000))

	ctx := context.Background()
	var enc []byte
	if err := srv.store.db.QueryRow(ctx, `SELECT secret_enc FROM app_accounts WHERE id = 'entry-0001'`).Scan(&enc); err != nil {
		t.Fatal(err)
	}
	if len(enc) == 0 || bytes.Contains(enc, []byte(secretA)) {
		t.Fatal("secret is not encrypted at rest")
	}

	syncIDs(t, c, map[string]any{"id": "entry-0001", "deleted": true, "updated_at": 2000})
	if err := srv.store.db.QueryRow(ctx, `SELECT secret_enc FROM app_accounts WHERE id = 'entry-0001'`).Scan(&enc); err != nil {
		t.Fatal(err)
	}
	if enc != nil {
		t.Fatal("deleted entry still holds its secret")
	}
}

func TestAppAuthIsSeparateFromWebsite(t *testing.T) {
	srv := newTestServer(t)
	h := srv.routes()

	app := appSignIn(t, h, "/api/app/register", http.StatusCreated)
	if st, _ := app.do("GET", "/api/me", nil); st != http.StatusUnauthorized {
		t.Fatalf("app token accepted by website: %d", st)
	}

	web := &client{t: t, h: h}
	_, out := web.do("POST", "/api/register", map[string]string{"username": "alice", "password": "password123"})
	web.token = out["token"].(string)
	if st, _ := web.do("POST", "/api/app/sync", map[string]any{"changes": []any{}}); st != http.StatusUnauthorized {
		t.Fatalf("website token accepted by app cloud: %d", st)
	}

	appSignIn(t, h, "/api/app/register", http.StatusConflict) // duplicate email
	bad := &client{t: t, h: h}
	if st, _ := bad.do("POST", "/api/app/login", map[string]string{"email": "alice@example.com", "password": "wrong-pass"}); st != http.StatusUnauthorized {
		t.Fatalf("wrong password: %d", st)
	}

	if st, _ := app.do("POST", "/api/app/logout", nil); st != http.StatusNoContent {
		t.Fatalf("logout: %d", st)
	}
	if st, _ := app.do("GET", "/api/app/me", nil); st != http.StatusUnauthorized {
		t.Fatalf("token still works after logout: %d", st)
	}
}

func TestAppSyncRejectsBadEntries(t *testing.T) {
	srv := newTestServer(t)
	c := appSignIn(t, srv.routes(), "/api/app/register", http.StatusCreated)
	bad := []map[string]any{
		entry("x", "GitHub", secretA, 1000),                // id too short
		entry("entry-0001", "GitHub", "not base32!", 1000), // bad secret
		entry("entry-0001", "GitHub", secretA, 0),          // no timestamp
		{"id": "entry-0001", "issuer": "X", "secret": secretA, "algorithm": "MD5", "digits": 6, "period": 30, "updated_at": 1},
	}
	for i, e := range bad {
		if st, out := c.do("POST", "/api/app/sync", map[string]any{"changes": []any{e}}); st != http.StatusBadRequest {
			t.Errorf("case %d: status %d, body %v", i, st, out)
		}
	}
	if got := syncIDs(t, c); len(got) != 0 {
		t.Fatalf("rejected changes were stored: %v", got)
	}
}
