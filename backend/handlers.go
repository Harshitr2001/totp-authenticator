package main

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"regexp"
	"strings"
	"time"

	"github.com/Harshitr2001/totp-authenticator/backend/totp"
	"github.com/jackc/pgx/v5"
)

type Server struct {
	store  *Store
	issuer string
	debug  bool
}

var usernameRe = regexp.MustCompile(`^[a-zA-Z0-9._@-]{3,64}$`)

// clientError is a failure the user caused; its text is safe to show.
// Anything else (database down, etc.) is logged and returned as a 500.
type clientError string

func (e clientError) Error() string { return string(e) }

var errBadCode = clientError("invalid or already used code")

// fail maps err to a response: known user errors get status and message,
// everything else is logged and reported as a generic 500.
func fail(w http.ResponseWriter, status int, err error) {
	var ce clientError
	switch {
	case errors.As(err, &ce),
		errors.Is(err, errUserExists),
		errors.Is(err, errBadLogin),
		errors.Is(err, errChallengeBad),
		errors.Is(err, errNoSuchUser):
		writeErr(w, status, err.Error())
	default:
		log.Printf("internal error: %v", err)
		writeErr(w, http.StatusInternalServerError, "internal server error")
	}
}

func (s *Server) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})

	mux.HandleFunc("POST /api/register", s.register)
	mux.HandleFunc("POST /api/login", s.login)
	mux.HandleFunc("POST /api/login/totp", s.loginTOTP)

	mux.HandleFunc("GET /api/me", s.auth(s.me))
	mux.HandleFunc("POST /api/logout", s.auth(s.logout))
	mux.HandleFunc("POST /api/totp/setup", s.auth(s.totpSetup))
	mux.HandleFunc("POST /api/totp/enable", s.auth(s.totpEnable))
	mux.HandleFunc("POST /api/totp/disable", s.auth(s.totpDisable))
	mux.HandleFunc("POST /api/recovery-codes/regenerate", s.auth(s.regenerateRecoveryCodes))

	// Authenticator cloud: backup & sync for the Flutter app (cloud.go).
	mux.HandleFunc("POST /api/app/register", s.appRegister)
	mux.HandleFunc("POST /api/app/login", s.appLogin)
	mux.HandleFunc("GET /api/app/me", s.appAuth(s.appMe))
	mux.HandleFunc("POST /api/app/logout", s.appAuth(s.appLogout))
	mux.HandleFunc("POST /api/app/sync", s.appAuth(s.appSync))

	if s.debug {
		mux.HandleFunc("GET /api/debug/totp", s.auth(s.debugTOTP))
	}
	return mux
}

// ---- helpers ----

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeErr(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}

func readJSON(w http.ResponseWriter, r *http.Request, v any) bool {
	return readJSONMax(w, r, v, 1<<16)
}

func readJSONMax(w http.ResponseWriter, r *http.Request, v any, limit int64) bool {
	r.Body = http.MaxBytesReader(w, r.Body, limit)
	if err := json.NewDecoder(r.Body).Decode(v); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid JSON body")
		return false
	}
	return true
}

type authedHandler func(w http.ResponseWriter, r *http.Request, username, token string)

// auth requires "Authorization: Bearer <session token>".
func (s *Server) auth(next authedHandler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tok, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if !ok {
			writeErr(w, http.StatusUnauthorized, "missing bearer token")
			return
		}
		user, ok := s.store.SessionUser(r.Context(), tok)
		if !ok {
			writeErr(w, http.StatusUnauthorized, "session expired, sign in again")
			return
		}
		next(w, r, user, tok)
	}
}

// checkCode validates a code against secret and enforces one-time use by
// requiring the matched step to be newer than u.LastStep. Caller holds the lock.
func checkCode(u *User, secret, code string) error {
	key, err := totp.DecodeSecret(secret)
	if err != nil {
		return err
	}
	step, ok := totp.Validate(key, code, time.Now(), totp.Default)
	if !ok || step <= u.LastStep {
		return errBadCode
	}
	u.LastStep = step
	return nil
}

// verifySecondFactor accepts either a 6-digit authenticator code or a
// recovery code (which it uses up). Must run inside WithUser so a failed
// request rolls back and the row lock prevents replays.
func (s *Server) verifySecondFactor(ctx context.Context, tx pgx.Tx, u *User, input string) (usedRecovery bool, err error) {
	if isTOTPFormat(input) {
		return false, checkCode(u, u.TOTPSecret, strings.TrimSpace(input))
	}
	ok, err := s.store.ConsumeRecoveryCode(ctx, tx, u.ID, input)
	if err != nil {
		return false, err
	}
	if !ok {
		return false, errBadCode
	}
	return true, nil
}

// ---- handlers ----

type credentials struct {
	Username string `json:"username"`
	Password string `json:"password"`
}

func (s *Server) register(w http.ResponseWriter, r *http.Request) {
	var c credentials
	if !readJSON(w, r, &c) {
		return
	}
	c.Username = strings.TrimSpace(c.Username)
	if !usernameRe.MatchString(c.Username) {
		writeErr(w, http.StatusBadRequest, "username must be 3-64 chars: letters, digits, . _ @ -")
		return
	}
	if len(c.Password) < 8 {
		writeErr(w, http.StatusBadRequest, "password must be at least 8 characters")
		return
	}
	ctx := r.Context()
	if err := s.store.CreateUser(ctx, c.Username, c.Password); err != nil {
		fail(w, http.StatusConflict, err)
		return
	}
	u, err := s.store.GetUser(ctx, c.Username)
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	tok, err := s.store.NewSession(ctx, u.ID)
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"token": tok, "username": u.Username})
}

// login is step one. Without 2FA it returns a session; with 2FA it returns a
// short-lived challenge token that must be redeemed at /api/login/totp.
func (s *Server) login(w http.ResponseWriter, r *http.Request) {
	var c credentials
	if !readJSON(w, r, &c) {
		return
	}
	ctx := r.Context()
	u, err := s.store.CheckPassword(ctx, strings.TrimSpace(c.Username), c.Password)
	if err != nil {
		fail(w, http.StatusUnauthorized, err)
		return
	}
	if u.TOTPEnabled {
		ch, err := s.store.NewChallenge(ctx, u.ID)
		if err != nil {
			fail(w, http.StatusInternalServerError, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"mfa_required": true, "mfa_challenge": ch})
		return
	}
	tok, err := s.store.NewSession(ctx, u.ID)
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"mfa_required": false, "token": tok, "username": u.Username})
}

func (s *Server) loginTOTP(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Challenge string `json:"mfa_challenge"`
		Code      string `json:"code"`
	}
	if !readJSON(w, r, &body) {
		return
	}
	ctx := r.Context()
	user, err := s.store.UseChallenge(ctx, body.Challenge)
	if err != nil {
		fail(w, http.StatusUnauthorized, err)
		return
	}
	var usedRecovery bool
	err = s.store.WithUser(ctx, user.Username, func(u *User, tx pgx.Tx) error {
		usedRecovery, err = s.verifySecondFactor(ctx, tx, u, body.Code)
		return err
	})
	if err != nil {
		fail(w, http.StatusUnauthorized, err)
		return
	}
	if err := s.store.DeleteChallenge(ctx, body.Challenge); err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	tok, err := s.store.NewSession(ctx, user.ID)
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	resp := map[string]any{"token": tok, "username": user.Username, "used_recovery_code": usedRecovery}
	if usedRecovery {
		left, err := s.store.RecoveryCodesRemaining(ctx, user.ID)
		if err != nil {
			fail(w, http.StatusInternalServerError, err)
			return
		}
		resp["recovery_codes_remaining"] = left
	}
	writeJSON(w, http.StatusOK, resp)
}

func (s *Server) me(w http.ResponseWriter, r *http.Request, username, _ string) {
	u, err := s.store.GetUser(r.Context(), username)
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	left, err := s.store.RecoveryCodesRemaining(r.Context(), u.ID)
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"username":                 username,
		"totp_enabled":             u.TOTPEnabled,
		"recovery_codes_remaining": left,
		"debug":                    s.debug,
	})
}

func (s *Server) logout(w http.ResponseWriter, r *http.Request, _, token string) {
	if err := s.store.DeleteSession(r.Context(), token); err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// totpSetup generates a fresh secret and returns the otpauth:// URI for the
// QR code. 2FA is not active until /api/totp/enable confirms a code.
func (s *Server) totpSetup(w http.ResponseWriter, r *http.Request, username, _ string) {
	secret, err := totp.GenerateSecret(20)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, "could not generate secret")
		return
	}
	err = s.store.WithUser(r.Context(), username, func(u *User, _ pgx.Tx) error {
		if u.TOTPEnabled {
			return clientError("two-factor auth is already enabled")
		}
		u.PendingSecret = secret
		return nil
	})
	if err != nil {
		fail(w, http.StatusConflict, err)
		return
	}
	cfg := totp.Default
	writeJSON(w, http.StatusOK, map[string]any{
		"secret":      secret,
		"otpauth_uri": totp.URI(s.issuer, username, secret, cfg),
		"issuer":      s.issuer,
		"account":     username,
		"algorithm":   cfg.Algorithm,
		"digits":      cfg.Digits,
		"period":      cfg.Period,
	})
}

type codeBody struct {
	Code string `json:"code"`
}

func (s *Server) totpEnable(w http.ResponseWriter, r *http.Request, username, _ string) {
	var body codeBody
	if !readJSON(w, r, &body) {
		return
	}
	ctx := r.Context()
	var codes []string
	err := s.store.WithUser(ctx, username, func(u *User, tx pgx.Tx) error {
		if u.TOTPEnabled {
			return clientError("two-factor auth is already enabled")
		}
		if u.PendingSecret == "" {
			return clientError("start setup first")
		}
		if err := checkCode(u, u.PendingSecret, body.Code); err != nil {
			return err
		}
		u.TOTPSecret, u.PendingSecret, u.TOTPEnabled = u.PendingSecret, "", true
		var err error
		codes, err = s.store.ReplaceRecoveryCodes(ctx, tx, u.ID)
		return err
	})
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	// The only time these codes are ever shown: the server keeps hashes only.
	writeJSON(w, http.StatusOK, map[string]any{"totp_enabled": true, "recovery_codes": codes})
}

// totpDisable requires a current code (or a recovery code, for someone who
// lost their phone) so a stolen session alone can't turn 2FA off.
func (s *Server) totpDisable(w http.ResponseWriter, r *http.Request, username, _ string) {
	var body codeBody
	if !readJSON(w, r, &body) {
		return
	}
	ctx := r.Context()
	err := s.store.WithUser(ctx, username, func(u *User, tx pgx.Tx) error {
		if !u.TOTPEnabled {
			return clientError("two-factor auth is not enabled")
		}
		if _, err := s.verifySecondFactor(ctx, tx, u, body.Code); err != nil {
			return err
		}
		u.TOTPEnabled, u.TOTPSecret = false, ""
		return s.store.DeleteRecoveryCodes(ctx, tx, u.ID)
	})
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"totp_enabled": false})
}

// regenerateRecoveryCodes replaces all recovery codes (old ones stop working).
// Needs a current authenticator code or an unused recovery code.
func (s *Server) regenerateRecoveryCodes(w http.ResponseWriter, r *http.Request, username, _ string) {
	var body codeBody
	if !readJSON(w, r, &body) {
		return
	}
	ctx := r.Context()
	var codes []string
	err := s.store.WithUser(ctx, username, func(u *User, tx pgx.Tx) error {
		if !u.TOTPEnabled {
			return clientError("two-factor auth is not enabled")
		}
		if _, err := s.verifySecondFactor(ctx, tx, u, body.Code); err != nil {
			return err
		}
		var err error
		codes, err = s.store.ReplaceRecoveryCodes(ctx, tx, u.ID)
		return err
	})
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"recovery_codes": codes})
}

// debugTOTP shows what the server expects right now, to compare against the
// phone while testing. Only registered when DEBUG=1.
func (s *Server) debugTOTP(w http.ResponseWriter, r *http.Request, username, _ string) {
	u, err := s.store.GetUser(r.Context(), username)
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	secret := u.TOTPSecret
	if secret == "" {
		secret = u.PendingSecret
	}
	if secret == "" {
		writeErr(w, http.StatusNotFound, "no TOTP secret yet")
		return
	}
	key, _ := totp.DecodeSecret(secret)
	now := time.Now()
	cfg := totp.Default
	writeJSON(w, http.StatusOK, map[string]any{
		"code":              totp.Code(key, now, cfg),
		"seconds_remaining": cfg.Period - int(now.Unix()%int64(cfg.Period)),
		"step":              totp.Step(now, cfg),
	})
}
