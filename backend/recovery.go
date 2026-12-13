package main

import (
	"crypto/rand"
	"strings"
)

const (
	recoveryCodeCount = 10
	// 10 chars from a 31-char alphabet: about 49.5 bits per code.
	recoveryCodeLen = 10
	// No 0/o, 1/l/i: easy to read back from paper.
	recoveryAlphabet = "23456789abcdefghjkmnpqrstuvwxyz"
)

// newRecoveryCodes returns codes formatted for display, like "k7m2x-9qpwd".
func newRecoveryCodes() []string {
	codes := make([]string, recoveryCodeCount)
	for i := range codes {
		var b strings.Builder
		for j := 0; j < recoveryCodeLen; j++ {
			if j == recoveryCodeLen/2 {
				b.WriteByte('-')
			}
			b.WriteByte(recoveryAlphabet[randIndex(len(recoveryAlphabet))])
		}
		codes[i] = b.String()
	}
	return codes
}

// randIndex returns a uniform random int in [0, n) using rejection sampling
// (a plain byte % n would favour some characters).
func randIndex(n int) int {
	limit := 256 - 256%n
	var b [1]byte
	for {
		if _, err := rand.Read(b[:]); err != nil {
			panic(err)
		}
		if int(b[0]) < limit {
			return int(b[0]) % n
		}
	}
}

// normalizeRecoveryCode makes "K7M2X 9QPWD" and "k7m2x-9qpwd" equal.
func normalizeRecoveryCode(s string) string {
	s = strings.ToLower(s)
	return strings.Map(func(r rune) rune {
		if r == '-' || r == ' ' || r == '\t' {
			return -1
		}
		return r
	}, s)
}

// isTOTPFormat says whether input looks like an authenticator code (6 digits)
// rather than a recovery code. Recovery codes always contain a letter or are
// 10 chars long, so the two never overlap.
func isTOTPFormat(s string) bool {
	s = strings.TrimSpace(s)
	if len(s) != 6 {
		return false
	}
	for _, r := range s {
		if r < '0' || r > '9' {
			return false
		}
	}
	return true
}
