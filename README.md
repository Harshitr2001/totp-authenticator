# TOTP Authenticator

A Google Authenticator–style two-factor setup in three parts:

| Folder     | What it is                                                                 | Stack      |
| ---------- | -------------------------------------------------------------------------- | ---------- |
| `app/`     | The **authenticator app**: scans QR codes, shows rolling 6-digit codes     | Flutter    |
| `backend/` | The **consumer service**: accounts, TOTP enrollment, code checks           | Go + PostgreSQL |
| `web/`     | The **consumer website**: sign up, turn on 2FA (QR code), log in with code | Next.js    |

```
 ┌────────────┐  /api/* proxy   ┌─────────────┐
 │  web (3000)│ ──────────────► │backend(8080)│ ──► PostgreSQL (users, encrypted
 └─────┬──────┘                 └─────────────┘     secrets, sessions, recovery codes)
       │ shows QR (otpauth://totp/...?secret=...)
       ▼
 ┌────────────┐
 │ Flutter app│   scans once, stores the secret on the device,
 └────────────┘   then works fully offline (no network calls)
```

Like Google Authenticator, the app never talks to the backend. The phone and
the server share one secret (via the QR code) and each computes
`HMAC(secret, floor(unix_time / 30))` → 6 digits (RFC 6238). Codes match as long
as both clocks are roughly right.

## Run it

**1. Database** (local PostgreSQL)

```bash
createdb totp_authenticator        # app data
createdb totp_authenticator_test     # used (and wiped) by go test
```

Tables are created automatically on startup from [backend/schema.sql](backend/schema.sql).

**2. Backend**

```bash
cd backend
DEBUG=1 go run .          # :8080. DEBUG=1 shows the server's current code on the dashboard
```

Env:

| Variable       | Default                                               | Notes |
| -------------- | ----------------------------------------------------- | ----- |
| `TOTP_ENC_KEY` | none (required unless `DEBUG=1`)                      | base64 32-byte master key: `openssl rand -base64 32` |
| `DATABASE_URL` | `postgres://localhost:5432/totp_authenticator?sslmode=disable`  | |
| `ADDR`         | `:8080`                                               | |
| `TOTP_ISSUER`  | `TOTP Demo`                                           | name shown in the app |
| `DEBUG`        | off                                                   | `1` shows the server's current code on the dashboard |

With `DEBUG=1` and no `TOTP_ENC_KEY`, a key is generated on first run into
`backend/.dev_totp_enc_key` (gitignored) and reused after. **Keep the key:
without it every stored TOTP secret is unreadable** and those users can only
get in with a recovery code.

**3. Website**

```bash
cd web
npm install
npm run dev               # http://localhost:3000, proxies /api/* to the backend
```

Set `BACKEND_URL` if the backend isn't on `http://localhost:8080`.

**4. App** (on a real phone, since scanning needs a camera)

```bash
cd app
flutter pub get
flutter run               # with a phone connected
```

The phone does not need to reach your laptop: it only scans the QR code on the screen.

## Try the flow

1. Open http://localhost:3000 → **Create account**.
2. On the dashboard click **Set up authenticator**. A QR code appears.
3. In the app tap **+ → Scan a QR code** and point it at the screen
   (or **Enter a setup key** and type the key shown under the QR).
4. Type the app's 6-digit code into the site → **Verify and enable**.
5. **Sign out** → sign in with username + password → enter the code from the app.

Each code works only once, so after enabling, wait for the next code before signing in.

**Recovery codes:** after step 4 the site shows 10 one-time codes (copy or
download them). To test: at the code prompt click **Lost your phone? Use a
recovery code**. A code works once; the dashboard shows how many are left and
can generate a new set, which cancels the old ones. Recovery codes also work
for turning 2FA off (e.g. after losing the phone).

## What's implemented

**Backend** (`backend/`)
- PostgreSQL via `pgx`: `users`, `sessions`, `mfa_challenges`. Session and challenge
  tokens are stored only as SHA-256 hashes; expired rows are cleaned up every 10 min.
- TOTP secrets encrypted at rest with AES-256-GCM. Subkeys come from
  `TOTP_ENC_KEY` via HKDF. Each ciphertext is bound to its user ID and column
  (GCM additional data), so a secret copied onto another row won't decrypt.
  Plaintext secrets from older versions are encrypted on startup and the
  plaintext columns dropped.
- Recovery codes: 10 per user, ~49.5 bits each (`xxxxx-xxxxx`, no look-alike
  characters), stored as HMAC-SHA256 with a server key, so a database dump
  alone can't be brute-forced. Each code is single-use (atomic `UPDATE`). They
  are accepted wherever a TOTP code is (login, disable, regenerate) and are
  deleted when 2FA is turned off.
- `totp/`: RFC 6238 / RFC 4226 from scratch (SHA1/256/512, 6–8 digits), checked against the RFC test vectors.
- 160-bit random secrets, `otpauth://` URI in Google's Key URI format.
- Enrollment needs a correct code before 2FA turns on, so a failed scan can't lock anyone out.
- ±1 step (±30 s) clock-drift window, constant-time comparison.
- Replay protection: each time step is accepted only once per user (`last_step`, checked under a `SELECT … FOR UPDATE` row lock so parallel requests can't both use one code).
- Two-step login: the password gives a 5-minute challenge, which dies after 5 wrong codes (counted with one atomic `UPDATE`).
- Turning off 2FA requires a current code. Passwords are hashed with PBKDF2-SHA256 (600k rounds).

**App** (`app/`)
- QR scanning (`mobile_scanner`) and manual key entry.
- Secrets in the iOS Keychain / Android encrypted storage (`flutter_secure_storage`), this device only.
- Live codes with a countdown ring (red in the last 5 s). Tap to copy, long-press to remove.
- Handles the `issuer`, `algorithm`, `digits` and `period` URI parameters. Rejects HOTP and bad secrets with a clear message.

## Tests

```bash
cd backend && go test ./...     # RFC vectors, HTTP flows, replay, lockout, encryption, recovery codes, migration (needs totp_authenticator_test)
cd app && flutter test          # RFC vectors, base32, otpauth parsing
```

## Not production-ready (on purpose)

No HTTPS, no rate limit on password attempts, no migration tool (just an
idempotent schema file plus one startup migration), no key rotation (the
ciphertext has a version byte ready for it), and the session token is kept in
`localStorage`. In production, load `TOTP_ENC_KEY` from a secrets manager or
KMS and put the site behind TLS.
