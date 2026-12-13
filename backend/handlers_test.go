package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
	"time"

	"github.com/Harshitr2001/totp-authenticator/backend/totp"
)

// newTestServer connects to TEST_DATABASE_URL (default: local totp_authenticator_test)
// and empties the tables. Tests are skipped if the database isn't reachable.
func newTestServer(t *testing.T) *Server {
	t.Helper()
	url := os.Getenv("TEST_DATABASE_URL")
	if url == "" {
		url = "postgres://localhost:5432/totp_authenticator_test?sslmode=disable"
	}
	ctx := context.Background()
	store, err := NewStore(ctx, url, testKeys(t))
	if err != nil {
		t.Skipf("no test database (%v); create it with: createdb totp_authenticator_test", err)
	}
	t.Cleanup(store.Close)
	if _, err := store.db.Exec(ctx, `TRUNCATE users, sessions, mfa_challenges, recovery_codes, app_users, app_sessions, app_accounts RESTART IDENTITY CASCADE`); err != nil {
		t.Fatal(err)
	}
	return &Server{store: store, issuer: "Test"}
}

func testKeys(t *testing.T) *Keys {
	t.Helper()
	master := make([]byte, 32)
	if _, err := rand.Read(master); err != nil {
		t.Fatal(err)
	}
	k, err := NewKeys(master)
	if err != nil {
		t.Fatal(err)
	}
	return k
}

type client struct {
	t     *testing.T
	h     http.Handler
	token string
}

func (c *client) do(method, path string, body any) (int, map[string]any) {
	c.t.Helper()
	var buf bytes.Buffer
	if body != nil {
		_ = json.NewEncoder(&buf).Encode(body)
	}
	req := httptest.NewRequest(method, path, &buf)
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	rec := httptest.NewRecorder()
	c.h.ServeHTTP(rec, req)
	out := map[string]any{}
	_ = json.Unmarshal(rec.Body.Bytes(), &out)
	return rec.Code, out
}

func codeFor(t *testing.T, secret string, at time.Time) string {
	key, err := totp.DecodeSecret(secret)
	if err != nil {
		t.Fatal(err)
	}
	return totp.Code(key, at, totp.Default)
}

func TestFullTOTPFlow(t *testing.T) {
	srv := newTestServer(t)
	c := &client{t: t, h: srv.routes()}
	creds := map[string]string{"username": "alice", "password": "correct horse"}

	if code, out := c.do("POST", "/api/register", creds); code != 201 {
		t.Fatalf("register: %d %v", code, out)
	} else {
		c.token = out["token"].(string)
	}

	_, setup := c.do("POST", "/api/totp/setup", nil)
	secret := setup["secret"].(string)
	if setup["otpauth_uri"] == "" {
		t.Fatal("missing otpauth_uri")
	}

	if code, _ := c.do("POST", "/api/totp/enable", map[string]string{"code": "000000"}); code != 400 {
		t.Fatalf("wrong code should fail enable, got %d", code)
	}
	// Use the previous step's code for enrollment so the current step stays
	// free for the login below (each step is single use).
	prevCode := codeFor(t, secret, time.Now().Add(-30*time.Second))
	if code, out := c.do("POST", "/api/totp/enable", map[string]string{"code": prevCode}); code != 200 {
		t.Fatalf("enable: %d %v", code, out)
	}

	c.token = ""
	_, login := c.do("POST", "/api/login", creds)
	if login["mfa_required"] != true {
		t.Fatalf("expected mfa_required, got %v", login)
	}
	challenge := login["mfa_challenge"].(string)

	// Replaying the code already used for enrollment must fail.
	if code, _ := c.do("POST", "/api/login/totp", map[string]string{"mfa_challenge": challenge, "code": prevCode}); code != 401 {
		t.Fatalf("replayed code should be rejected, got %d", code)
	}
	nowCode := codeFor(t, secret, time.Now())
	code, out := c.do("POST", "/api/login/totp", map[string]string{"mfa_challenge": challenge, "code": nowCode})
	if code != 200 || out["token"] == nil {
		t.Fatalf("login/totp: %d %v", code, out)
	}
	// The challenge is spent once it succeeds.
	if code, _ := c.do("POST", "/api/login/totp", map[string]string{"mfa_challenge": challenge, "code": nowCode}); code != 401 {
		t.Fatalf("challenge reuse should fail, got %d", code)
	}
}

func TestChallengeLocksAfterMaxAttempts(t *testing.T) {
	srv := newTestServer(t)
	c := &client{t: t, h: srv.routes()}
	creds := map[string]string{"username": "bob", "password": "password123"}
	_, out := c.do("POST", "/api/register", creds)
	c.token = out["token"].(string)
	_, setup := c.do("POST", "/api/totp/setup", nil)
	secret := setup["secret"].(string)
	c.do("POST", "/api/totp/enable", map[string]string{"code": codeFor(t, secret, time.Now().Add(-30*time.Second))})

	c.token = ""
	_, login := c.do("POST", "/api/login", creds)
	ch := login["mfa_challenge"].(string)
	for i := 0; i < maxMFAAttempts; i++ {
		c.do("POST", "/api/login/totp", map[string]string{"mfa_challenge": ch, "code": "000000"})
	}
	// Even the right code fails now: the challenge is burned.
	code, _ := c.do("POST", "/api/login/totp", map[string]string{"mfa_challenge": ch, "code": codeFor(t, secret, time.Now())})
	if code != 401 {
		t.Fatalf("expected locked challenge, got %d", code)
	}
}

// Two requests racing with the same valid code: the row lock in WithUser
// must let exactly one of them through.
func TestConcurrentReplayRejected(t *testing.T) {
	srv := newTestServer(t)
	c := &client{t: t, h: srv.routes()}
	creds := map[string]string{"username": "carol", "password": "password123"}
	_, out := c.do("POST", "/api/register", creds)
	c.token = out["token"].(string)
	_, setup := c.do("POST", "/api/totp/setup", nil)
	secret := setup["secret"].(string)
	c.do("POST", "/api/totp/enable", map[string]string{"code": codeFor(t, secret, time.Now().Add(-30*time.Second))})

	c.token = ""
	code := codeFor(t, secret, time.Now())
	const n = 5
	results := make(chan int, n)
	for i := 0; i < n; i++ {
		_, login := c.do("POST", "/api/login", creds)
		ch := login["mfa_challenge"].(string)
		go func() {
			status, _ := c.do("POST", "/api/login/totp", map[string]string{"mfa_challenge": ch, "code": code})
			results <- status
		}()
	}
	ok := 0
	for i := 0; i < n; i++ {
		if <-results == 200 {
			ok++
		}
	}
	if ok != 1 {
		t.Fatalf("expected exactly 1 success for one code, got %d", ok)
	}
}
