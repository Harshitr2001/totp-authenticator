package main

import (
	"bytes"
	"strings"
	"testing"
)

func TestSealOpen(t *testing.T) {
	k := testKeys(t)
	aad := secretAAD(1, colTOTP)
	blob := k.Seal("JBSWY3DPEHPK3PXP", aad)
	if bytes.Contains(blob, []byte("JBSWY3DPEHPK3PXP")) {
		t.Fatal("ciphertext contains plaintext")
	}
	if got, err := k.Open(blob, aad); err != nil || got != "JBSWY3DPEHPK3PXP" {
		t.Fatalf("round trip: %q %v", got, err)
	}
	// Two seals of the same secret differ (random nonce).
	if bytes.Equal(blob, k.Seal("JBSWY3DPEHPK3PXP", aad)) {
		t.Fatal("nonce reuse")
	}
	// Moved to another user or column: rejected.
	if _, err := k.Open(blob, secretAAD(2, colTOTP)); err == nil {
		t.Fatal("ciphertext accepted for a different user")
	}
	if _, err := k.Open(blob, secretAAD(1, colPending)); err == nil {
		t.Fatal("ciphertext accepted for a different column")
	}
	// Tampered or wrong key: rejected.
	bad := bytes.Clone(blob)
	bad[len(bad)-1] ^= 1
	if _, err := k.Open(bad, aad); err == nil {
		t.Fatal("tampered ciphertext accepted")
	}
	if _, err := testKeys(t).Open(blob, aad); err == nil {
		t.Fatal("opened with the wrong key")
	}
}

func TestParseMasterKey(t *testing.T) {
	if _, err := ParseMasterKey("c2hvcnQ="); err == nil {
		t.Fatal("short key accepted")
	}
	if _, err := ParseMasterKey("not base64!"); err == nil {
		t.Fatal("bad base64 accepted")
	}
}

func TestRecoveryCodeFormat(t *testing.T) {
	codes := newRecoveryCodes()
	seen := map[string]bool{}
	for _, c := range codes {
		if len(c) != 11 || c[5] != '-' {
			t.Fatalf("bad format %q", c)
		}
		if isTOTPFormat(c) || isTOTPFormat(normalizeRecoveryCode(c)) {
			t.Fatalf("recovery code %q looks like a TOTP code", c)
		}
		for _, r := range normalizeRecoveryCode(c) {
			if !strings.ContainsRune(recoveryAlphabet, r) {
				t.Fatalf("unexpected char %q in %q", r, c)
			}
		}
		seen[c] = true
	}
	if len(seen) != recoveryCodeCount {
		t.Fatal("duplicate codes")
	}
	if normalizeRecoveryCode(" K7M2X 9QPWD ") != "k7m2x9qpwd" {
		t.Fatal("normalisation")
	}
}
