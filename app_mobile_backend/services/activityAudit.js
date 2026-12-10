'use strict';
const {ApiError} = require('./pairingService');

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const modules = new Set(['account', 'profile', 'connections', 'devices', 'navigation', 'safety']);
const invalid = () => new ApiError(400, 'invalid_activity_filter', 'Check your activity log filters.');

function parseFilters(query) {
  const {search, module, status, from, until, before} = query;
  if ([search, module, status, from, until, before].some(value =>
    value !== undefined && (typeof value !== 'string' || value.length > 160))) throw invalid();
  if (module && !modules.has(module)) throw invalid();
  if (status && !/^[a-z_]{1,40}$/.test(status)) throw invalid();
  const toDate = value => {
    if (!value) return null;
    const parsed = new Date(value);
    if (!/^\d{4}-\d{2}-\d{2}T/.test(value) || Number.isNaN(parsed.getTime())) throw invalid();
    return parsed;
  };
  const fromDate = toDate(from);
  const untilDate = toDate(until);
  if (fromDate && untilDate && fromDate >= untilDate) throw invalid();
  let cursor;
  if (before) {
    try {
      cursor = JSON.parse(Buffer.from(before, 'base64url').toString('utf8'));
      if (!Array.isArray(cursor) || cursor.length !== 2 ||
          typeof cursor[0] !== 'string' || Number.isNaN(Date.parse(cursor[0])) ||
          typeof cursor[1] !== 'string' || !uuid.test(cursor[1])) throw invalid();
    } catch (_) { throw invalid(); }
  }
  return {search: search?.trim(), module, status, fromDate, untilDate, cursor};
}

async function recordActivity(db, {
  actorId, actorRole, navigatorId, recipientId, shared = false, action, recordId, module,
  description, status = 'completed', eventKey, occurredAt,
}) {
  const result = await db.query(
    `INSERT INTO akay_audit_events(actor_id,actor_role,navigator_id,recipient_id,share_with_caregivers,
      action,record_id,module,description,status,event_key,created_at)
     VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,COALESCE($12,clock_timestamp()))
     ON CONFLICT(event_key) DO NOTHING RETURNING id`,
    [actorId, actorRole, navigatorId, recipientId, shared, action,
      recordId && uuid.test(recordId) ? recordId : null, module, description, status, eventKey,
      occurredAt == null ? null : new Date(occurredAt)],
  );
  if (result.rows[0] || !eventKey) return result.rows[0]?.id;
  const existing = await db.query('SELECT id FROM akay_audit_events WHERE event_key=$1', [eventKey]);
  return existing.rows[0]?.id;
}

function createActivityAudit({pool, usersTable}) {
  return {
    async list(actor, query) {
      const {search, module, status, fromDate, untilDate, cursor} = parseFilters(query);
      const size = 30;
      const {rows} = await pool.query(
        `SELECT e.id,e.actor_id,u.name AS actor_name,e.actor_role,e.action,e.record_id,
          e.module,e.description,e.status,e.created_at,e.created_at::text AS cursor_time
         FROM akay_audit_events e LEFT JOIN ${usersTable()} u ON u.user_id=e.actor_id
         WHERE (
           e.actor_id=$1
           OR ($2='visually_impaired' AND e.navigator_id=$1)
           OR ($2='caregiver' AND e.share_with_caregivers AND (e.recipient_id IS NULL OR e.recipient_id=$1)
             AND EXISTS (SELECT 1 FROM akay_connections c WHERE c.caregiver_id=$1
               AND c.navigator_id=e.navigator_id AND c.status='active'))
         )
         AND ($3::text IS NULL OR strpos(lower(concat_ws(' ',u.name,e.actor_role,replace(e.action,'_',' '),
           e.module,e.description,replace(e.status,'_',' '),e.actor_id::text)),lower($3))>0)
         AND ($4::text IS NULL OR e.module=$4)
         AND ($5::text IS NULL OR e.status=$5)
         AND ($6::timestamptz IS NULL OR e.created_at >= $6)
         AND ($7::timestamptz IS NULL OR e.created_at < $7)
         AND ($8::timestamptz IS NULL OR (e.created_at,e.id) < ($8,$9::uuid))
         ORDER BY e.created_at DESC,e.id DESC LIMIT $10`,
        [actor.id, actor.role, search || null, module || null, status || null,
          fromDate, untilDate, cursor?.[0] ?? null, cursor?.[1] ?? null, size + 1],
      );
      const page = rows.slice(0, size);
      const last = page.at(-1);
      const next = rows.length > size
        ? Buffer.from(JSON.stringify([last.cursor_time, last.id])).toString('base64url') : null;
      return {events: page.map(({cursor_time, ...row}) => row), next};
    },
  };
}

module.exports = {createActivityAudit, recordActivity};
