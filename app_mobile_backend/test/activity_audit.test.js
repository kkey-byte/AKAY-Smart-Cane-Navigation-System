'use strict';
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const {test} = require('node:test');
const {createActivityAudit, recordActivity} = require('../services/activityAudit');

const postgresModule = process.env.AKAY_AUDIT_TEST_PGLITE;
const nav = {id:'11111111-1111-4111-8111-111111111111', role:'visually_impaired'};
const caregiver = {id:'22222222-2222-4222-8222-222222222222', role:'caregiver'};
const other = {id:'33333333-3333-4333-8333-333333333333', role:'caregiver'};
const incident = '44444444-4444-4444-8444-444444444444';

test('invalid search filters are rejected before querying records', async () => {
  const service = createActivityAudit({pool:{query:() => assert.fail('query called')}, usersTable:()=> 'users'});
  for (const input of [
    {search:'x'.repeat(161)}, {module:'other'}, {status:['accepted']},
    {before:'illegal'}, {from:'invalid'}, {from:'2026-12-03T00:00:00Z',until:'2026-12-01T00:00:00Z'},
  ]) {
    await assert.rejects(service.list(nav,input), {status:400});
  }
});

test('migration protects original and new records and scopes searchable activity by role', {skip:!postgresModule}, async t => {
  const {PGlite} = require(postgresModule);
  const db = new PGlite();
  t.after(() => db.close());
  await db.exec(`
    CREATE ROLE akay_runtime;
    CREATE TABLE users(user_id uuid PRIMARY KEY, name text, role text, firebase_uid text);
    CREATE TABLE navigationsessions(sessionid uuid PRIMARY KEY, user_id uuid, status text);
    CREATE TABLE akay_alerts(id uuid PRIMARY KEY,navigator_id uuid,kind text);
    GRANT SELECT ON users TO akay_runtime;
  `);
  const migration = name => readFileSync(join(__dirname,'../database/migrations',name+'.sql'),'utf8')
    .replaceAll('__USERS_TABLE__','users');
  await db.exec(migration('004_accessible_pairing'));
  await db.query('INSERT INTO users VALUES ($1,$2,$3,$4)',[nav.id,'Alex',nav.role,'nav-uid']);
  await db.query(
    "INSERT INTO akay_audit_events(actor_id,action,record_id) VALUES($1,'device_claimed',$1)",[nav.id],
  );
  await db.exec(migration('011_activity_audit'));
  await db.query('INSERT INTO users VALUES ($1,$2,$3,$4),($5,$6,$7,$8)',
    [caregiver.id,'Morgan',caregiver.role,'caregiver-uid',other.id,'Other',other.role,'other-uid']);
  const invite = (await db.query(
    "INSERT INTO akay_invitations(navigator_id,code_hash,expires_at) VALUES($1,'synthetic',now()) RETURNING id",
    [nav.id],
  )).rows[0].id;
  await db.query(
    `INSERT INTO akay_connections(navigator_id,caregiver_id,status,invitation_id,expires_at)
     VALUES($1,$2,'active',$4,now()),($1,$3,'active',$4,now())`,
    [nav.id,caregiver.id,other.id,invite],
  );
  const decision = {
    actorId:nav.id,navigatorId:nav.id,recipientId:caregiver.id,shared:true,action:'destination_responded',
    description:'Accepted a walking destination request.',module:'navigation',status:'accepted',
    eventKey:'synthetic-decision',occurredAt:Date.parse('2026-12-10T12:00:00Z'),
  };
  const id = await recordActivity(db,decision);
  assert.equal(await recordActivity(db,decision),id);
  await recordActivity(db,{actorId:nav.id,action:'profile_updated',module:'profile',description:'Updated profile information.'});
  await db.query("INSERT INTO akay_alerts VALUES ($1,$2,'sos')",[incident,nav.id]);
  await db.query("INSERT INTO navigationsessions VALUES ($1,$2,'Active')",[incident,nav.id]);
  await db.query("UPDATE navigationsessions SET status='Completed' WHERE sessionid=$1",[incident]);
  await db.exec(migration('011_activity_audit'));

  await db.exec('GRANT SELECT ON akay_connections TO akay_runtime; SET ROLE akay_runtime');
  const service = createActivityAudit({pool:db,usersTable:()=> 'users'});
  const linked = await service.list(caregiver,{search:'walking',module:'navigation',status:'accepted',
    from:'2026-12-10T00:00:00Z',until:'2026-12-11T00:00:00Z'});
  assert.deepEqual(linked.events.map(event=>[event.id,event.actor_name,event.actor_role]),[[id,'Alex','visually_impaired']]);
  assert.equal((await service.list(caregiver,{search:'ALEX',status:'accepted'})).events[0].id,id);
  assert.equal((await service.list(other,{search:'walking'})).events.length,0);
  assert.equal((await service.list(caregiver,{module:'profile'})).events.length,0);
  assert.equal((await service.list(nav,{module:'profile'})).events[0].action,'profile_updated');
  assert.equal((await service.list(nav,{module:'devices'})).events[0].actor_role,nav.role);
  assert.equal((await service.list(caregiver,{module:'safety'})).events[0].record_id,incident);
  assert.equal((await service.list(caregiver,{status:'completed'})).events
    .some(event=>event.action==='navigation_status_changed'),true);
  assert.equal((await service.list(caregiver,{module:'account'})).events[0].action,'account_registered');
  await assert.rejects(db.query('DELETE FROM akay_audit_events'),{code:'42501'});
  await db.exec('RESET ROLE');
  await assert.rejects(db.query("UPDATE akay_audit_events SET description='changed'"),{code:'42501'});
  await assert.rejects(db.query('TRUNCATE akay_audit_events'),{code:'42501'});
  await db.query("UPDATE akay_connections SET status='revoked' WHERE caregiver_id=$1",[caregiver.id]);
  assert.equal((await service.list(caregiver,{module:'safety'})).events.length,0);
  assert.equal((await service.list(caregiver,{search:'walking'})).events.length,0);

  await db.query(`INSERT INTO akay_audit_events(actor_id,action,module,description,created_at)
    SELECT $1,'page_test','account','Pagination test', '2026-12-10T12:00:00.000001Z' FROM generate_series(1,34)`,[nav.id]);
  const first = await service.list(nav,{search:'Pagination test'});
  const second = await service.list(nav,{search:'Pagination test',before:first.next});
  assert.equal(first.events.length,30);
  assert.equal(second.events.length,4);
  assert.equal(new Set([...first.events,...second.events].map(event=>event.id)).size,34);
});
