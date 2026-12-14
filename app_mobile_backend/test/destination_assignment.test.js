'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {createDestinationAssignment} = require('../services/destinationAssignment');

const caregiver = {id: 'caregiver-db', uid: 'caregiver-uid', role: 'caregiver', name: 'Morgan'};
const navigator = {id: 'navigator-db', uid: 'navigator-uid', role: 'visually_impaired'};
const body = {
  navigator_id: navigator.uid,
  destination: {name: 'Health center', address: 'Test address', latitude: 10, longitude: 20},
};

function setup() {
  const values = new Map();
  const decisions = new Map();
  const started = [];
  let allowed = true;
  let failDelivery = false;
  const service = createDestinationAssignment(async (actor, uid) => {
    assert.equal(actor.id, caregiver.id);
    assert.equal(uid, navigator.uid);
    if (!allowed) throw Object.assign(new Error('Access revoked'), {status: 403});
    return navigator;
  }, {
    database: () => ({
      ref: path => ({
        get: async () => ({val: () => values.get(path) ?? null}),
        transaction: async fn => {
          const proposal = fn(null);
          const value = proposal !== undefined && values.has(path) ? fn(values.get(path)) : proposal;
          if (value === null) values.delete(path);
          else if (value !== undefined) values.set(path, value);
          return {committed: value !== undefined, snapshot: {val: () => values.get(path) ?? null}};
        },
      }),
    }),
  }, {
    async recordDecision(request) {
      if (failDelivery) throw new Error('Unavailable');
      decisions.set(request.id, {status: request.status, caregiver: request.caregiver_id});
    },
    async start(request) {
      started.push(request.id);
    },
  });
  return {service, decisions, started, values, revoke: () => { allowed = false; },
    deliveryFails: value => { failDelivery = value; }};
}

test('sending creates an unread Navigator request; the route is gated on acceptance', async () => {
  const {service, decisions, started} = setup();
  const {assignment} = await service.send(caregiver, navigator.uid, body);
  const {id} = assignment;
  const {request} = await service.current(navigator);
  assert.equal(request.caregiverName, 'Morgan');
  assert.equal(request.status, 'pending');
  assert.equal(request.isRead, false);
  assert.equal(request.caregiver_id, undefined);
  assert.equal((await service.pending(navigator)).assignment, null);
  await service.acknowledge(navigator, id);
  assert.deepEqual(started, []);
  assert.equal(decisions.size, 0);
  await service.respond(navigator, id, 'accept');
  assert.equal((await service.pending(navigator)).assignment.id, id);
  assert.deepEqual(decisions.get(id), {status: 'accepted', caregiver: caregiver.id});
  assert.deepEqual(started, []);
  await service.acknowledge(navigator, id);
  assert.deepEqual(started, [id]);
  assert.equal((await service.pending(navigator)).assignment, null);
});

test('decline sends only a decision; duplicate and competing decisions cannot start a route', async () => {
  const {service, decisions, started} = setup();
  const {assignment: {id}} = await service.send(caregiver, navigator.uid, body);
  const first = await service.respond(navigator, id, 'decline');
  const retry = await service.respond(navigator, id, 'decline');
  assert.deepEqual(first, retry);
  await assert.rejects(service.respond(navigator, id, 'accept'), {status: 409});
  assert.equal((await service.pending(navigator)).assignment, null);
  await service.acknowledge(navigator, id);
  assert.deepEqual(started, []);
  assert.deepEqual([...decisions], [[id, {status: 'declined', caregiver: caregiver.id}]]);
});

test('pending requests can be replaced and an unrelated or revoked account cannot decide', async () => {
  const {service, decisions, revoke} = setup();
  const {assignment: first} = await service.send(caregiver, navigator.uid, body);
  const {assignment: latest} = await service.send(caregiver, navigator.uid, body);
  await assert.rejects(service.respond(navigator, first.id, 'accept'), {status: 404});
  await assert.rejects(service.respond(caregiver, latest.id, 'accept'), {status: 403});
  await assert.rejects(service.respond({...navigator, id: 'foreign'}, latest.id, 'accept'), {status: 404});
  await assert.rejects(service.send(caregiver, navigator.uid, {...body, navigator_id: caregiver.uid}), {status: 400});
  await assert.rejects(service.send(caregiver, navigator.uid, {
    ...body, destination: {...body.destination, latitude: NaN},
  }), {status: 400});
  revoke();
  assert.equal((await service.current(navigator)).request, null);
  await assert.rejects(service.respond(navigator, latest.id, 'decline'), {status: 404});
  assert.equal(decisions.size, 0);
});

test('read and replaced requests remain until deleted and cannot start navigation', async () => {
  const {service, revoke} = setup();
  const {assignment: first} = await service.send(caregiver, navigator.uid, body);
  await service.respond(navigator, first.id, 'read');
  const {assignment: second} = await service.send(caregiver, navigator.uid, body);
  await service.respond(navigator, second.id, 'decline');
  const {assignment: third} = await service.send(caregiver, navigator.uid, body);
  const {history} = await service.current(navigator);
  assert.deepEqual(history.map(item => item.status).sort(), ['declined', 'replaced']);
  assert.ok(history.every(item => item.isRead && !item.caregiver_id));
  await assert.rejects(service.respond(navigator, first.id, 'accept'), {status: 404});
  await service.respond(navigator, first.id, 'unread');
  assert.equal((await service.current(navigator)).history.find(item => item.id === first.id).isRead, false);
  await service.respond(navigator, first.id, 'dismiss');
  await service.respond(navigator, third.id, 'accept');
  await service.respond(navigator, third.id, 'dismiss');
  assert.equal((await service.pending(navigator)).assignment.id, third.id);
  const feed = await service.current(navigator);
  assert.equal(feed.request, null);
  assert.deepEqual(feed.history.map(item => item.id), [second.id]);
  revoke();
  assert.deepEqual((await service.current(navigator)).history, []);
});

test('bulk receipts affect only the chosen navigator notifications', async () => {
  const {service} = setup();
  const ids = [];
  for (let i = 0; i < 3; i++) ids.push((await service.send(caregiver, navigator.uid, body)).assignment.id);
  await assert.rejects(service.receipts(caregiver, ids, 'dismiss'), {status: 403});
  const read = await service.receipts(navigator, ids, 'read');
  assert.ok(read.request.isRead && read.history.every(item => item.isRead));
  const cleared = await service.receipts(navigator, ids.slice(0, 2), 'dismiss');
  assert.equal(cleared.request.id, ids[2]);
  assert.deepEqual(cleared.history, []);
});

test('watching the latest request recovers a recorded decision after a publish failure', async () => {
  const {service, decisions, deliveryFails} = setup();
  const {assignment: {id}} = await service.send(caregiver, navigator.uid, body);
  deliveryFails(true);
  await assert.rejects(service.respond(navigator, id, 'decline'), /Unavailable/);
  deliveryFails(false);
  assert.equal((await service.current(navigator)).request.status, 'declined');
  assert.equal(decisions.get(id).status, 'declined');
  const unread = await service.respond(navigator, id, 'unread');
  assert.equal(unread.request.isRead, false);
  assert.equal(decisions.size, 1);
});
