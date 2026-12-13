package totp

import (
	"testing"
	"time"
)

// Test vectors from RFC 6238 Appendix B (8-digit codes).
func TestRFC6238Vectors(t *testing.T) {
	seeds := map[Algorithm][]byte{
		SHA1:   []byte("12345678901234567890"),
		SHA256: []byte("12345678901234567890123456789012"),
		SHA512: []byte("1234567890123456789012345678901234567890123456789012345678901234"),
	}
	cases := []struct {
		unix int64
		alg  Algorithm
		want string
	}{
		{59, SHA1, "94287082"}, {59, SHA256, "46119246"}, {59, SHA512, "90693936"},
		{1111111109, SHA1, "07081804"}, {1111111109, SHA256, "68084774"}, {1111111109, SHA512, "25091201"},
		{1111111111, SHA1, "14050471"}, {1111111111, SHA256, "67062674"}, {1111111111, SHA512, "99943326"},
		{1234567890, SHA1, "89005924"}, {1234567890, SHA256, "91819424"}, {1234567890, SHA512, "93441116"},
		{2000000000, SHA1, "69279037"}, {2000000000, SHA256, "90698825"}, {2000000000, SHA512, "38618901"},
		{20000000000, SHA1, "65353130"}, {20000000000, SHA256, "77737706"}, {20000000000, SHA512, "47863826"},
	}
	for _, c := range cases {
		cfg := Config{Algorithm: c.alg, Digits: 8, Period: 30}
		got := Code(seeds[c.alg], time.Unix(c.unix, 0), cfg)
		if got != c.want {
			t.Errorf("%s @ %d: got %s want %s", c.alg, c.unix, got, c.want)
		}
	}
}

func TestValidateSkewAndStep(t *testing.T) {
	secret, err := GenerateSecret(20)
	if err != nil {
		t.Fatal(err)
	}
	key, err := DecodeSecret(secret)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Unix(1_700_000_000, 0)
	prev := Code(key, now.Add(-30*time.Second), Default)
	if step, ok := Validate(key, prev, now, Default); !ok || step != Step(now, Default)-1 {
		t.Fatalf("previous-step code should validate with skew 1 (ok=%v step=%d)", ok, step)
	}
	old := Code(key, now.Add(-90*time.Second), Default)
	if _, ok := Validate(key, old, now, Default); ok {
		t.Fatal("code three steps old must be rejected")
	}
	if _, ok := Validate(key, "12345", now, Default); ok {
		t.Fatal("wrong-length code must be rejected")
	}
}

func TestURI(t *testing.T) {
	got := URI("TOTP Demo", "alice@example.com", "JBSWY3DPEHPK3PXP", Default)
	want := "otpauth://totp/TOTP%20Demo:alice@example.com?algorithm=SHA1&digits=6&issuer=TOTP%20Demo&period=30&secret=JBSWY3DPEHPK3PXP"
	if got != want {
		t.Fatalf("got  %s\nwant %s", got, want)
	}
}
