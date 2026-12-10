# Forgot Password

Navigator and Caregiver users can request password recovery from the AKAY sign-in screen using their registered email address. AKAY sends a branded email with an expiring, single-use link. The link opens Firebase’s hosted reset form, where users choose a new password before returning to AKAY to sign in.

The request shows the same confirmation for registered and unknown email addresses. AKAY limits requests by IP address and email. Users can request a fresh link if the original expires or has already been used.

## Verification

Both roles received branded reset emails in a local SMTP test inbox. The Firebase emulator rejected invalid and reused links and rejected sign-in with the old passwords. Both users signed in with their new passwords and retained their account roles. All 13 focused Flutter tests passed, and static analysis found no issues in the changed files.

Production rollout uses the configured AKAY SMTP sender and the deployed Firebase password policy. [Backend setup and test instructions](../app_mobile_backend/README.md#password-recovery)
