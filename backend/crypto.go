package main

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"strconv"
)

// Keys holds the subkeys derived from the single master key (TOTP_ENC_KEY).
// Deriving separate keys means the encryption key is never also used as an
// HMAC key.
type Keys struct {
	aead        cipher.AEAD // AES-256-GCM for TOTP secrets
	recoveryMAC []byte      // HMAC-SHA256 key for recovery code hashes
}

// cipherVersion is the first byte of every ciphertext. Bump it (and keep the
// old key around for decryption) when rotating the master key.
const cipherVersion byte = 1

// ParseMasterKey decodes a base64 32-byte key, e.g. from `openssl rand -base64 32`.
func ParseMasterKey(b64 string) ([]byte, error) {
	key, err := base64.StdEncoding.DecodeString(b64)
	if err != nil {
		return nil, fmt.Errorf("TOTP_ENC_KEY is not valid base64: %w", err)
	}
	if len(key) != 32 {
		return nil, fmt.Errorf("TOTP_ENC_KEY must decode to 32 bytes, got %d", len(key))
	}
	return key, nil
}

func NewKeys(master []byte) (*Keys, error) {
	encKey, err := hkdf.Key(sha256.New, master, nil, "totp-authenticator/totp-secret-encryption/v1", 32)
	if err != nil {
		return nil, err
	}
	macKey, err := hkdf.Key(sha256.New, master, nil, "totp-authenticator/recovery-code-hmac/v1", 32)
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(encKey)
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	return &Keys{aead: aead, recoveryMAC: macKey}, nil
}

// secretAAD binds a ciphertext to one user and one column, so an attacker
// with database write access can't copy an encrypted secret onto another
// account or from pending_secret into totp_secret.
func secretAAD(userID int64, column string) []byte {
	return []byte("user:" + strconv.FormatInt(userID, 10) + "|col:" + column)
}

// Seal encrypts plaintext. Output: version(1) | nonce(12) | ciphertext+tag.
func (k *Keys) Seal(plaintext string, aad []byte) []byte {
	nonce := make([]byte, k.aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		panic(err)
	}
	out := append([]byte{cipherVersion}, nonce...)
	return k.aead.Seal(out, nonce, []byte(plaintext), aad)
}

var errDecrypt = errors.New("cannot decrypt TOTP secret (wrong TOTP_ENC_KEY or tampered data)")

func (k *Keys) Open(blob []byte, aad []byte) (string, error) {
	ns := k.aead.NonceSize()
	if len(blob) < 1+ns+k.aead.Overhead() || blob[0] != cipherVersion {
		return "", errDecrypt
	}
	pt, err := k.aead.Open(nil, blob[1:1+ns], blob[1+ns:], aad)
	if err != nil {
		return "", errDecrypt
	}
	return string(pt), nil
}

// HashRecoveryCode is a keyed hash. Recovery codes have ~50 bits of entropy:
// fine against online guessing (attempts are capped) but a plain SHA-256
// could be brute-forced offline from a database dump. Without the HMAC key
// that dump is useless.
func (k *Keys) HashRecoveryCode(normalized string) []byte {
	m := hmac.New(sha256.New, k.recoveryMAC)
	m.Write([]byte(normalized))
	return m.Sum(nil)
}
