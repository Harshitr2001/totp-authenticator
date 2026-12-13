# TOTP Authenticator

A Google Authenticator–style two-factor setup in three parts:

| Folder     | What it is                                                                 | Stack      |
| ---------- | -------------------------------------------------------------------------- | ---------- |
| `app/`     | The **authenticator app**: scans QR codes, shows rolling 6-digit codes     | Flutter    |
| `backend/` | The **consumer service** (accounts, TOTP enrollment, code checks) and the **authenticator cloud** (optional backup & sync for the app) | Go + PostgreSQL |
| `web/`     | The **consumer website**: sign up, turn on 2FA (QR code), log in with code | Next.js    |

```
 ┌────────────┐  /api/* proxy   ┌──────────────────────────┐
 │  web (3000)│ ──────────────► │ backend (8080)           │ ──► PostgreSQL
 └─────┬──────┘                 │  /api/*     website      │
       │ shows QR               │  /api/app/* app cloud    │
       ▼ (otpauth://...)        └────────────▲─────────────┘
 ┌────────────┐   optional backup & sync     │
 │ Flutter app│ ─────────────────────────────┘
 └────────────┘   codes are always made on the phone, offline
```

Like Google Authenticator, codes never come from a server. The phone and the
website share one secret (via the QR code) and each computes
`HMAC(secret, floor(unix_time / 30))` → 6 digits (RFC 6238). Codes match as long
as both clocks are roughly right.

Also like Google Authenticator, the app works without any account, and you can
optionally **sign in to back up and sync** your accounts across phones. That
sign-in is to the *authenticator cloud* (`/api/app/*`), a separate identity
from the website's users, the way a Google account is separate from the GitHub
account whose codes it backs up. The cloud only stores the account list; it
never generates codes.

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

On a server, put the config in a `.env` file next to the binary (or point
`ENV_FILE` at one). It is read on startup; variables already set in the real
environment win over the file:

```bash
cp .env.example .env && chmod 600 .env     # then fill in TOTP_ENC_KEY etc.
./backend                                  # logs "loaded config from .env"
```

`.env` is gitignored, and the backend warns if it is readable by other users.
For now the keys live in this local file; a secrets manager or KMS can replace
it later without code changes elsewhere, since everything reads the environment.

Variables:

| Variable       | Default                                               | Notes |
| -------------- | ----------------------------------------------------- | ----- |
| `TOTP_ENC_KEY` | none (required unless `DEBUG=1`)                      | base64 32-byte master key: `openssl rand -base64 32` |
| `DATABASE_URL` | `postgres://localhost:5432/totp_authenticator?sslmode=disable`  | |
| `ADDR`         | `:8080`                                               | |
| `TOTP_ISSUER`  | `TOTP Demo`                                           | name shown in the app |
| `DEBUG`        | off                                                   | `1` shows the server's current code on the dashboard |
| `ENV_FILE`     | `./.env` if present                                   | path of the env file; must exist if set |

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

Set `BACKEND_URL` (in `web/.env.local`, see `web/.env.example`) if the backend
isn't on `http://localhost:8080`.

**4. App** (on a real phone, since scanning needs a camera)

```bash
cd app
flutter pub get
flutter run               # with a phone connected
```

The phone does not need to reach your laptop to scan and show codes. For
**backup & sync** it does: on the sign-in screen set the server address to your
computer's LAN address (e.g. `http://192.168.1.20:8080`). The Android emulator
uses `http://10.0.2.2:8080` and the iOS simulator `http://localhost:8080` by default.

## Try the flow

1. Open http://localhost:3000 → **Create account**.
2. On the dashboard click **Set up authenticator**. A QR code appears.
3. In the app tap **+ → Scan a QR code** and point it at the screen
   (or **Enter a setup key** and type the key shown under the QR).
4. Type the app's 6-digit code into the site → **Verify and enable**.
5. **Sign out** → sign in with username + password → enter the code from the app.

Each code works only once, so after enabling, wait for the next code before signing in.

**Backup & sync:** in the app tap the cloud icon → **Create account** (any
email + password) → your accounts upload. On a second phone or emulator, sign
in with the same email: the accounts come back and show the same codes. Adding
or removing an account on one phone shows up on the other after a sync (pull
down on the list, or reopen the app). Changes made offline are queued and sent
later. **Sign out** keeps the accounts on the phone and stops syncing.

**Transfer accounts** (offline, like Google Authenticator): on the old phone
tap ⇄ → **Export accounts**, pick accounts, and QR codes appear (10 accounts
per code) after you unlock with fingerprint, face or PIN. On the new phone tap ⇄ → **Import accounts** and scan each one.
It uses Google Authenticator's `otpauth-migration://` format, so you can also
move accounts between this app and Google Authenticator in either direction.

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
- Authenticator cloud (`cloud.go`): `app_users`, `app_sessions` (30 days),
  `app_accounts`. `POST /api/app/sync` takes the app's queued changes and
  returns the merged list; per entry the newest `updated_at` wins. Deletes are
  kept as tombstones with the secret wiped, so a stale phone can't bring an
  entry back. Secrets are AES-256-GCM encrypted, bound to (app user, entry).
  App and website tokens don't work on each other's routes.

**App** (`app/`)
- QR scanning (`mobile_scanner`) and manual key entry.
- Secrets in the iOS Keychain / Android encrypted storage (`flutter_secure_storage`), this device only.
- Live codes with a countdown ring (red in the last 5 s). Tap to copy, long-press to remove.
- Handles the `issuer`, `algorithm`, `digits` and `period` URI parameters. Rejects HOTP and bad secrets with a clear message.
- Optional backup & sync (cloud icon in the app bar): every change is saved on
  the device first, queued, and synced on add/remove, app resume and pull to
  refresh. An expired session shows a banner and keeps queuing changes.
- Transfer accounts: export to / import from QR codes in Google
  Authenticator's `otpauth-migration://` format (protobuf, multi-code
  batches, checked against a real Google Authenticator export). Duplicates are
  skipped on import. The format has no period field and only 6/8 digits, so
  other accounts are left out of an export with a note.
  Before showing export codes the app asks for the phone's screen lock
  (fingerprint, face or PIN, via `local_auth`); a phone with no screen lock
  gets a warning and must confirm.

## Tests

```bash
cd backend && go test ./...     # RFC vectors, HTTP flows, replay, lockout, encryption, recovery codes, migration, cloud sync, .env parsing (needs totp_authenticator_test)
cd app && flutter test          # RFC vectors, base32, otpauth parsing, backup & sync (fake server), transfer QR format
```

## Not production-ready (on purpose)

No HTTPS (the app allows plain `http://` to reach a local backend; remove
`usesCleartextTraffic` and serve over TLS for a release), no rate limit on
password attempts, no migration tool (just an
idempotent schema file plus one startup migration), no key rotation (the
ciphertext has a version byte ready for it), the session token is kept in
`localStorage`, and the cloud backup is encrypted with the server's key rather
than end-to-end (the same model Google Authenticator launched sync with; an
optional sync passphrase would close that). In production, load `TOTP_ENC_KEY` from a secrets manager or
KMS and put the site behind TLS.
