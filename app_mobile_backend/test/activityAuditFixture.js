'use strict';

// Persistence tests that cover one isolated module do not install the full
// pairing/navigation schema used by the audit migration.
async function createActivityAuditFixture(db) {
  await db.query(`CREATE TABLE akay_audit_events(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(), actor_id uuid, actor_role text,
    navigator_id uuid, recipient_id uuid, share_with_caregivers boolean,
    action text NOT NULL, record_id uuid, module text, description text, status text,
    event_key text UNIQUE, created_at timestamptz NOT NULL
  )`);
}

module.exports = {createActivityAuditFixture};
