# Email verification

Navigator and Caregiver signup sends a branded AKAY email with a one-time Firebase verification link. After opening the link, users return to AKAY and select **I’ve verified my email**. If a link expires, users can request a new one from the verification screen.

The dashboard, protected API endpoints, and direct Realtime Database access require a verified email. This also applies to existing accounts whose email addresses are unverified.

## Verification

Both roles received branded messages through a local SMTP test inbox. The Firebase emulators confirmed that invalid and reused links were rejected and that verified accounts gained access. All 21 focused Flutter tests passed, and static analysis found no issues in the changed files.

Production delivery requires an authorized SMTP sender and a coordinated deployment of the app, backend, and Firebase rules. [Backend setup and test instructions](../app_mobile_backend/README.md#account-verification)
