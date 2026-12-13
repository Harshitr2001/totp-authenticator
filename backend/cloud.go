package main

// Authenticator cloud: backup & sync for the Flutter app, like signing in to
// Google Authenticator with a Google account. The app works fully offline
// without it; once signed in, its account list is stored here (secrets
// encrypted at rest) and restored on any device that signs in.
//
// The server never generates codes for the app. Codes are always computed
// on the phone from the secret and the clock.

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"errors"
	"net/http"
	"net/mail"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/Harshitr2001/totp-authenticator/backend/totp"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

const (
	appSessionTTL     = 30 * 24 * time.Hour // phones stay signed in, like GA
	maxSyncChanges    = 500
	maxSyncBodyBytes  = 1 << 20
	maxAccountsPerApp = 1000
)

var (
	errAppUserExists  = clientError("an account with this email already exists")
	errAppBadLogin    = clientError("invalid email or password")
	errTooManyEntries = clientError("too many authenticator entries")
	entryIDRe         = regexp.MustCompile(`^[A-Za-z0-9_-]{8,64}$`)
)

// CloudEntry is one authenticator entry as the app syncs it.
type CloudEntry struct {
	ID        string `json:"id"`
	Issuer    string `json:"issuer"`
	Account   string `json:"account"`
	Secret    string `json:"secret,omitempty"`
	Algorithm string `json:"algorithm"`
	Digits    int    `json:"digits"`
	Period    int    `json:"period"`
	Deleted   bool   `json:"deleted,omitempty"`
	// UpdatedAt is the app's clock in Unix milliseconds when it made the
	// change. The newest write for an entry wins.
	UpdatedAt int64 `json:"updated_at"`
}

// validate checks a change from the app. Tombstones only need id and time.
func (e *CloudEntry) validate() error {
	if !entryIDRe.MatchString(e.ID) {
		return clientError("invalid entry id")
	}
	if e.UpdatedAt <= 0 {
		return clientError("updated_at is required")
	}
	if e.Deleted {
		return nil
	}
	e.Issuer, e.Account = strings.TrimSpace(e.Issuer), strings.TrimSpace(e.Account)
	if len(e.Issuer) > 256 || len(e.Account) > 256 {
		return clientError("issuer and account must be at most 256 characters")
	}
	if _, err := totp.DecodeSecret(e.Secret); err != nil || e.Secret == "" {
		return clientError("invalid secret for entry " + e.ID)
	}
	e.Algorithm = strings.ToUpper(e.Algorithm)
	switch totp.Algorithm(e.Algorithm) {
	case totp.SHA1, totp.SHA256, totp.SHA512:
	case "":
		e.Algorithm = string(totp.SHA1)
	default:
		return clientError("unsupported algorithm " + e.Algorithm)
	}
	if e.Digits < 6 || e.Digits > 8 {
		return clientError("digits must be 6-8")
	}
	if e.Period <= 0 || e.Period > 300 {
		return clientError("period must be 1-300 seconds")
	}
	return nil
}

func entryAAD(appUserID int64, entryID string) []byte {
	return []byte("app_user:" + strconv.FormatInt(appUserID, 10) + "|entry:" + entryID)
}

// ---- store ----

func (s *Store) CreateAppUser(ctx context.Context, email, password string) (int64, error) {
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		return 0, err
	}
	var id int64
	err := s.db.QueryRow(ctx,
		`INSERT INTO app_users (email, password_salt, password_hash) VALUES ($1, $2, $3) RETURNING id`,
		email, salt, hashPassword(password, salt)).Scan(&id)
	var pgErr *pgconn.PgError
	if errors.As(err, &pgErr) && pgErr.Code == "23505" {
		return 0, errAppUserExists
	}
	return id, err
}

func (s *Store) CheckAppPassword(ctx context.Context, email, password string) (int64, error) {
	var id int64
	var salt, hash []byte
	err := s.db.QueryRow(ctx,
		`SELECT id, password_salt, password_hash FROM app_users WHERE email = $1`, email).Scan(&id, &salt, &hash)
	if errors.Is(err, pgx.ErrNoRows) {
		hashPassword(password, make([]byte, 16)) // same timing as a real check
		return 0, errAppBadLogin
	}
	if err != nil {
		return 0, err
	}
	if subtle.ConstantTimeCompare(hashPassword(password, salt), hash) != 1 {
		return 0, errAppBadLogin
	}
	return id, nil
}

func (s *Store) NewAppSession(ctx context.Context, appUserID int64) (string, error) {
	tok, hash := newToken()
	_, err := s.db.Exec(ctx,
		`INSERT INTO app_sessions (token_hash, app_user_id, expires_at) VALUES ($1, $2, $3)`,
		hash, appUserID, time.Now().Add(appSessionTTL))
	return tok, err
}

// AppSessionUser returns the app user id and email for a live session token.
func (s *Store) AppSessionUser(ctx context.Context, tok string) (int64, string, bool) {
	var id int64
	var email string
	err := s.db.QueryRow(ctx,
		`SELECT u.id, u.email FROM app_sessions s JOIN app_users u ON u.id = s.app_user_id
		 WHERE s.token_hash = $1 AND s.expires_at > now()`, hashToken(tok)).Scan(&id, &email)
	return id, email, err == nil
}

func (s *Store) DeleteAppSession(ctx context.Context, tok string) error {
	_, err := s.db.Exec(ctx, `DELETE FROM app_sessions WHERE token_hash = $1`, hashToken(tok))
	return err
}

// SyncEntries applies the app's changes (newest write per entry wins) and
// returns the full live list. One transaction, with the app user's row
// locked, so two devices syncing at once are applied one after the other.
func (s *Store) SyncEntries(ctx context.Context, appUserID int64, changes []CloudEntry) ([]CloudEntry, error) {
	var out []CloudEntry
	err := pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `SELECT 1 FROM app_users WHERE id = $1 FOR UPDATE`, appUserID); err != nil {
			return err
		}
		for _, c := range changes {
			var secret []byte
			if !c.Deleted {
				secret = s.keys.Seal(c.Secret, entryAAD(appUserID, c.ID))
			}
			if _, err := tx.Exec(ctx, `
				INSERT INTO app_accounts (app_user_id, id, issuer, account, secret_enc, algorithm, digits, period, is_active, updated_at)
				VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
				ON CONFLICT (app_user_id, id) DO UPDATE SET
					issuer = EXCLUDED.issuer, account = EXCLUDED.account, secret_enc = EXCLUDED.secret_enc,
					algorithm = EXCLUDED.algorithm, digits = EXCLUDED.digits, period = EXCLUDED.period,
					is_active = EXCLUDED.is_active, updated_at = EXCLUDED.updated_at
				WHERE app_accounts.updated_at < EXCLUDED.updated_at`,
				appUserID, c.ID, c.Issuer, c.Account, secret, c.Algorithm, c.Digits, c.Period, !c.Deleted, c.UpdatedAt); err != nil {
				return err
			}
		}
		var n int
		if err := tx.QueryRow(ctx,
			`SELECT count(*) FROM app_accounts WHERE app_user_id = $1 AND is_active`, appUserID).Scan(&n); err != nil {
			return err
		}
		if n > maxAccountsPerApp {
			return errTooManyEntries
		}
		var err error
		out, err = s.listEntries(ctx, tx, appUserID)
		return err
	})
	return out, err
}

func (s *Store) listEntries(ctx context.Context, tx pgx.Tx, appUserID int64) ([]CloudEntry, error) {
	rows, err := tx.Query(ctx, `
		SELECT id, issuer, account, secret_enc, algorithm, digits, period, updated_at
		FROM app_accounts WHERE app_user_id = $1 AND is_active
		ORDER BY created_at, id`, appUserID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []CloudEntry{}
	for rows.Next() {
		var e CloudEntry
		var enc []byte
		if err := rows.Scan(&e.ID, &e.Issuer, &e.Account, &enc, &e.Algorithm, &e.Digits, &e.Period, &e.UpdatedAt); err != nil {
			return nil, err
		}
		if e.Secret, err = s.keys.Open(enc, entryAAD(appUserID, e.ID)); err != nil {
			return nil, err
		}
		out = append(out, e)
	}
	return out, rows.Err()
}

// ---- handlers ----

type appCredentials struct {
	Email    string `json:"email"`
	Password string `json:"password"`
}

func normalizeEmail(s string) (string, bool) {
	s = strings.ToLower(strings.TrimSpace(s))
	a, err := mail.ParseAddress(s)
	if err != nil || a.Address != s || len(s) > 254 {
		return "", false
	}
	return s, true
}

func (s *Server) appRegister(w http.ResponseWriter, r *http.Request) {
	var c appCredentials
	if !readJSON(w, r, &c) {
		return
	}
	email, ok := normalizeEmail(c.Email)
	if !ok {
		writeErr(w, http.StatusBadRequest, "enter a valid email address")
		return
	}
	if len(c.Password) < 8 {
		writeErr(w, http.StatusBadRequest, "password must be at least 8 characters")
		return
	}
	id, err := s.store.CreateAppUser(r.Context(), email, c.Password)
	if err != nil {
		fail(w, http.StatusConflict, err)
		return
	}
	s.issueAppSession(w, r, id, email, http.StatusCreated)
}

func (s *Server) appLogin(w http.ResponseWriter, r *http.Request) {
	var c appCredentials
	if !readJSON(w, r, &c) {
		return
	}
	email, _ := normalizeEmail(c.Email)
	id, err := s.store.CheckAppPassword(r.Context(), email, c.Password)
	if err != nil {
		fail(w, http.StatusUnauthorized, err)
		return
	}
	s.issueAppSession(w, r, id, email, http.StatusOK)
}

func (s *Server) issueAppSession(w http.ResponseWriter, r *http.Request, id int64, email string, status int) {
	tok, err := s.store.NewAppSession(r.Context(), id)
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, status, map[string]any{"token": tok, "email": email})
}

type appHandler func(w http.ResponseWriter, r *http.Request, appUserID int64, email, token string)

// appAuth requires an app session token. Website session tokens don't work
// here, and app tokens don't work on the website's routes.
func (s *Server) appAuth(next appHandler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tok, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if !ok {
			writeErr(w, http.StatusUnauthorized, "missing bearer token")
			return
		}
		id, email, ok := s.store.AppSessionUser(r.Context(), tok)
		if !ok {
			writeErr(w, http.StatusUnauthorized, "session expired, sign in again")
			return
		}
		next(w, r, id, email, tok)
	}
}

func (s *Server) appMe(w http.ResponseWriter, _ *http.Request, _ int64, email, _ string) {
	writeJSON(w, http.StatusOK, map[string]any{"email": email})
}

func (s *Server) appLogout(w http.ResponseWriter, r *http.Request, _ int64, _, token string) {
	if err := s.store.DeleteAppSession(r.Context(), token); err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// appSync takes the app's pending changes (adds, edits, deletions) and
// returns the merged list, which the app then keeps as its local copy.
func (s *Server) appSync(w http.ResponseWriter, r *http.Request, appUserID int64, _, _ string) {
	var body struct {
		Changes []CloudEntry `json:"changes"`
	}
	if !readJSONMax(w, r, &body, maxSyncBodyBytes) {
		return
	}
	if len(body.Changes) > maxSyncChanges {
		writeErr(w, http.StatusBadRequest, "too many changes in one sync")
		return
	}
	for i := range body.Changes {
		if err := body.Changes[i].validate(); err != nil {
			fail(w, http.StatusBadRequest, err)
			return
		}
	}
	entries, err := s.store.SyncEntries(r.Context(), appUserID, body.Changes)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"accounts": entries, "synced_at": time.Now().UnixMilli()})
}
