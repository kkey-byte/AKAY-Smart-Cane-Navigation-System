# AKAY mobile backend

Node.js / Express API for the AKAY Flutter app, backed by PostgreSQL.

GPS trip history and permanent archives now use PostgreSQL. RTDB holds latest
GPS, cane status and urgent signals. Apply the reviewed history migration before
deploying this backend; see [storage rollout](../docs/postgres_realtime_storage.md)
for existing Firestore imports and validation.

## Setup

1. Install Node.js and PostgreSQL.
2. From this folder, run `npm ci`.
3. Copy `.env.example` to `.env` and set your PostgreSQL credentials and a strong `JWT_SECRET`.
4. Create the PostgreSQL database specified by `DB_NAME`.
5. Run `npm start`, or `npm run dev` for automatic restarts during development.

The server defaults to port 5000 and prepares the Users, PatientProfiles, and places tables at startup. Additional SQL and database inspection utilities are in `database/` and `scripts/`.

API route prefixes: `/api/auth`, `/api/search`, `/api/navigation`, and `/api/profile`.

Configure the Flutter app to use this server's reachable address. For a physical device, use the host computer's LAN address and allow the configured port through its firewall.

Local secrets, installed dependencies, and uploaded files are excluded from Git.

## Account verification

Configure `SMTP_HOST`, `SMTP_PORT`, `SMTP_SECURE`, `SMTP_USER`,
`SMTP_PASSWORD`, and `AKAY_EMAIL_FROM` in the backend environment. Use a sender
address approved by the SMTP provider. Port 587 uses STARTTLS and port 465 uses
TLS from connection when `SMTP_SECURE=true`. Firebase Admin generates and
validates the one-time links, including expiration. Apply the existing pairing
migrations so the verification endpoint can use the shared rate-limit table.

Deploy the updated app, API and Realtime Database rules together. Both account
roles, including existing accounts with an unverified email, need a verified
Firebase email to sign in and access protected account data. Users can request
another email from the verification screen, with up to three requests per
15-minute rate-limit window.

From the repository root, run the local Firebase and SMTP integration test.
The test uses a loopback SMTP inbox and a demo Firebase project.

```powershell
firebase emulators:exec --only auth,database --project demo-akay-email-verification --config firebase/emulator.json "node --test app_mobile_backend/test/email_verification.integration.test.js"
```

## Password recovery

Both account roles can use **Forgot Password** from sign-in. The reset email
uses the same SMTP sender. Its link opens Firebase’s hosted password reset
screen, where Firebase applies the project’s password policy, expires the
code, and prevents reuse. Configure the Firebase Authentication password
policy to match AKAY’s password requirements before production rollout.

The public request returns the same confirmation for matching and unknown
addresses. Requests are limited by IP and email. Password recovery changes
the Firebase credential used for sign-in and preserves the linked PostgreSQL
account and role. The integration test above also checks email delivery and
sign-in after reset for both roles.
