# Activity logs and audit trail

Navigator and Caregiver accounts can open **Activity Logs** from Profile to search descriptions, actions, names, roles, or user IDs. The list can be filtered by module, status, and date range.

Users can see their own actions. Navigators can also see entries about them, such as a destination request or a cane incident. Caregivers can see shared entries for actively linked Navigators. Destination activity sent to a specific Caregiver stays scoped to that Caregiver, and disconnecting removes shared access. Profile, health, and credential changes appear as private descriptions without the underlying values.

The trail combines existing pairing and cane custody records with registration, sign-in and sign-out requests, verification and recovery email activity, password changes, profile updates, navigation status and track changes, and emergency events. A Firebase-hosted password reset is recorded when recovery is requested. Sign-in after the reset is a separate event. An offline sign-out still clears the local session.

Destination requests, decisions, and outcomes are recorded before the app exposes the corresponding notifications. Caregiver destination notifications carry the related audit ID. Cane incidents and their audit records commit together in PostgreSQL and use the existing emergency notification flow. The database denies edits, deletes, and truncation of audit records. The application exposes a read-only endpoint.

## Deployment and testing

Apply the reviewed `011_activity_audit` migration after the pairing and emergency migrations and before starting the updated backend. Review it with `node app_mobile_backend/scripts/migratePairing.js --migration=011_activity_audit`. The migration adds metadata to earlier audit records using their recorded actions. New entries capture the additional details at write time.

Run the audit security and search tests against an isolated PostgreSQL runtime. Set `AKAY_AUDIT_TEST_PGLITE` to the absolute path to a local installation of `@electric-sql/pglite`, then run `node --test app_mobile_backend/test/activity_audit.test.js`. Destination notification and Flutter screen tests exercise event linkage and the search and filter controls.
