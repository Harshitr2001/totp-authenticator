// Command backend runs two services on one server, both stored in PostgreSQL:
//
//   - The demo "consumer" website backend (/api/...): username/password login
//     with optional TOTP two-factor auth. Its only link to the authenticator
//     app is the QR code (otpauth:// URI) shown once during enrollment.
//   - The authenticator cloud (/api/app/...): optional backup & sync of the
//     Flutter app's account list, like Google Authenticator's sign-in. It
//     stores entries; it never generates codes (see cloud.go).
package main

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	envPath, err := loadEnvFile()
	if err != nil {
		log.Fatal(err)
	}
	if envPath != "" {
		log.Printf("loaded config from %s", envPath)
	}

	debug := os.Getenv("DEBUG") == "1"
	keys, err := loadKeys(debug)
	if err != nil {
		log.Fatal(err)
	}

	dbURL := envOr("DATABASE_URL", "postgres://localhost:5432/totp_authenticator?sslmode=disable")
	store, err := NewStore(ctx, dbURL, keys)
	if err != nil {
		log.Fatalf("connect to database: %v", err)
	}
	defer store.Close()
	go store.CleanupLoop(ctx, 10*time.Minute)

	srv := &Server{
		store:  store,
		issuer: envOr("TOTP_ISSUER", "TOTP Demo"),
		// DEBUG=1 exposes /api/debug/totp, which reveals the code the server
		// currently expects. Handy for testing; never enable in production.
		debug: debug,
	}

	httpSrv := &http.Server{
		Addr:              envOr("ADDR", ":8080"),
		Handler:           logRequests(srv.routes()),
		ReadHeaderTimeout: 10 * time.Second,
	}
	go func() {
		<-ctx.Done()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = httpSrv.Shutdown(shutdownCtx)
	}()

	log.Printf("backend listening on %s (issuer=%q debug=%v)", httpSrv.Addr, srv.issuer, srv.debug)
	if err := httpSrv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatal(err)
	}
}

// devKeyFile holds an auto-generated master key for local development, so
// `DEBUG=1 go run .` works without setup. It is gitignored.
const devKeyFile = ".dev_totp_enc_key"

// loadKeys reads the master key from TOTP_ENC_KEY. Without it, DEBUG mode
// uses (and on first run creates) devKeyFile; otherwise startup fails.
// Losing the key makes every stored TOTP secret unreadable.
func loadKeys(debug bool) (*Keys, error) {
	b64 := os.Getenv("TOTP_ENC_KEY")
	if b64 == "" {
		if !debug {
			return nil, errors.New("TOTP_ENC_KEY is required (generate one with: openssl rand -base64 32)")
		}
		data, err := os.ReadFile(devKeyFile)
		switch {
		case err == nil:
			b64 = strings.TrimSpace(string(data))
			log.Printf("WARNING: using dev encryption key from %s (set TOTP_ENC_KEY outside local dev)", devKeyFile)
		case errors.Is(err, os.ErrNotExist):
			key := make([]byte, 32)
			if _, err := rand.Read(key); err != nil {
				return nil, err
			}
			b64 = base64.StdEncoding.EncodeToString(key)
			if err := os.WriteFile(devKeyFile, []byte(b64+"\n"), 0o600); err != nil {
				return nil, err
			}
			log.Printf("WARNING: generated dev encryption key in %s (set TOTP_ENC_KEY outside local dev)", devKeyFile)
		default:
			return nil, err
		}
	}
	master, err := ParseMasterKey(b64)
	if err != nil {
		return nil, err
	}
	return NewKeys(master)
}

func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		log.Printf("%s %s", r.Method, r.URL.Path)
		next.ServeHTTP(w, r)
	})
}
