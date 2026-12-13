// Package totp implements RFC 6238 time-based one-time passwords (on top of
// RFC 4226 HOTP) using only the standard library. The defaults (SHA-1,
// 6 digits, 30 s period) are what Google Authenticator and most other
// authenticator apps expect.
package totp

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"crypto/subtle"
	"encoding/base32"
	"encoding/binary"
	"fmt"
	"hash"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// Algorithm is the HMAC hash used to derive codes.
type Algorithm string

const (
	SHA1   Algorithm = "SHA1"
	SHA256 Algorithm = "SHA256"
	SHA512 Algorithm = "SHA512"
)

func (a Algorithm) hasher() func() hash.Hash {
	switch a {
	case SHA256:
		return sha256.New
	case SHA512:
		return sha512.New
	default:
		return sha1.New
	}
}

// Config describes how codes are generated for one secret.
type Config struct {
	Algorithm Algorithm
	Digits    int
	Period    int // seconds
	// Skew is how many periods before/after the current one are accepted,
	// to tolerate clock drift between the phone and the server.
	Skew int
}

// Default matches Google Authenticator.
var Default = Config{Algorithm: SHA1, Digits: 6, Period: 30, Skew: 1}

var b32 = base32.StdEncoding.WithPadding(base32.NoPadding)

// GenerateSecret returns a random secret of n bytes, base32 encoded without
// padding. RFC 4226 recommends at least 160 bits (20 bytes) for SHA-1.
func GenerateSecret(n int) (string, error) {
	buf := make([]byte, n)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	return b32.EncodeToString(buf), nil
}

// DecodeSecret accepts base32 with or without padding, spaces, or lower case.
func DecodeSecret(secret string) ([]byte, error) {
	s := strings.ToUpper(strings.ReplaceAll(secret, " ", ""))
	s = strings.TrimRight(s, "=")
	key, err := b32.DecodeString(s)
	if err != nil {
		return nil, fmt.Errorf("invalid base32 secret: %w", err)
	}
	return key, nil
}

// HOTP computes the RFC 4226 code for a counter value.
func HOTP(key []byte, counter uint64, cfg Config) string {
	var msg [8]byte
	binary.BigEndian.PutUint64(msg[:], counter)

	mac := hmac.New(cfg.Algorithm.hasher(), key)
	mac.Write(msg[:])
	sum := mac.Sum(nil)

	// Dynamic truncation (RFC 4226 §5.3).
	offset := sum[len(sum)-1] & 0x0f
	bin := binary.BigEndian.Uint32(sum[offset:offset+4]) & 0x7fffffff

	mod := uint32(1)
	for i := 0; i < cfg.Digits; i++ {
		mod *= 10
	}
	return fmt.Sprintf("%0*d", cfg.Digits, bin%mod)
}

// Step returns the time-step counter for t.
func Step(t time.Time, cfg Config) uint64 {
	return uint64(t.Unix()) / uint64(cfg.Period)
}

// Code returns the TOTP code valid at time t.
func Code(key []byte, t time.Time, cfg Config) string {
	return HOTP(key, Step(t, cfg), cfg)
}

// Validate checks code against the window [now-skew, now+skew] and returns
// the matched time step, so callers can reject replays of the same step.
func Validate(key []byte, code string, t time.Time, cfg Config) (uint64, bool) {
	code = strings.TrimSpace(code)
	if len(code) != cfg.Digits {
		return 0, false
	}
	now := Step(t, cfg)
	matched, ok := uint64(0), false
	// Check every candidate so the time taken doesn't reveal which step matched.
	for d := -cfg.Skew; d <= cfg.Skew; d++ {
		step := uint64(int64(now) + int64(d))
		if subtle.ConstantTimeCompare([]byte(HOTP(key, step, cfg)), []byte(code)) == 1 {
			matched, ok = step, true
		}
	}
	return matched, ok
}

// URI builds the otpauth:// key URI that authenticator apps scan as a QR code.
// Format: https://github.com/google/google-authenticator/wiki/Key-Uri-Format
func URI(issuer, account, secret string, cfg Config) string {
	label := url.PathEscape(issuer) + ":" + url.PathEscape(account)
	q := url.Values{}
	q.Set("secret", secret)
	q.Set("issuer", issuer)
	q.Set("algorithm", string(cfg.Algorithm))
	q.Set("digits", strconv.Itoa(cfg.Digits))
	q.Set("period", strconv.Itoa(cfg.Period))
	// %20 rather than "+" for spaces: some apps show a literal "+".
	return "otpauth://totp/" + label + "?" + strings.ReplaceAll(q.Encode(), "+", "%20")
}
