'use strict';
const assert = require('node:assert/strict');
const {once} = require('node:events');
const {setTimeout: sleep} = require('node:timers/promises');
const {test} = require('node:test');
const express = require('express');
const {SMTPServer} = require('smtp-server');
const {getAuth} = require('firebase-admin/auth');
const {initializeApp, deleteApp} = require('firebase-admin/app');

const emulator = process.env.FIREBASE_AUTH_EMULATOR_HOST;
const databaseEmulator = process.env.FIREBASE_DATABASE_EMULATOR_HOST;
const projectId = 'demo-akay-email-verification';

test('both roles verify and recover accounts with branded SMTP mail and Firebase action links', {
  skip: !emulator,
}, async t => {
  assert.match(emulator, /^(127\.0\.0\.1|localhost):9099$/);
  if (databaseEmulator) assert.match(databaseEmulator, /^(127\.0\.0\.1|localhost):9009$/);
  const firebase = initializeApp({projectId});
  t.after(() => deleteApp(firebase));

  const received = [];
  const smtp = new SMTPServer({
    disabledCommands: ['AUTH', 'STARTTLS'],
    onData(stream, session, done) {
      const chunks = [];
      stream.on('data', chunk => chunks.push(chunk));
      stream.on('end', () => {
        received.push({to: session.envelope.rcptTo[0].address, mime: Buffer.concat(chunks).toString('utf8')});
        done(null, 'Stored in synthetic test inbox');
      });
    },
  });
  await new Promise(resolve => smtp.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => smtp.close(resolve)));
  Object.assign(process.env, {
    NODE_ENV: 'test', SMTP_HOST: '127.0.0.1',
    SMTP_PORT: String(smtp.server.address().port), SMTP_SECURE: 'false',
    SMTP_USER: '', SMTP_PASSWORD: '', AKAY_EMAIL_FROM: 'AKAY <verify@example.test>',
  });

  const profiles = new Map();
  const counts = new Map();
  const dbId = require.resolve('../database/db');
  require.cache[dbId] = {
    id: dbId, filename: dbId, loaded: true, exports: {
      async query(sql, values) {
        if (sql.startsWith('INSERT INTO akay_audit_events')) return {rows:[{id:'synthetic-activity'}]};
        if (sql.startsWith('INSERT INTO akay_rate_limits')) {
          const key = `${values[1]}:${values[0]}`;
          const attempts = (counts.get(key) ?? 0) + 1;
          counts.set(key, attempts);
          return {rows: [{attempts}]};
        }
        if (sql.startsWith('INSERT INTO users(')) {
          const [uid, email, role] = values;
          if (!profiles.has(uid)) {
            profiles.set(uid, {uid, id: uid, user_id: uid, firebase_uid: uid, email, role});
          }
          return {rows: [profiles.get(uid)]};
        }
        if (sql.includes('WHERE LOWER(email)=$1')) {
          return {rows: [...profiles.values()].filter(profile => profile.email === values[0])};
        }
        assert.match(sql, /FROM users WHERE firebase_uid=\$1/);
        return {rows: profiles.has(values[0]) ? [profiles.get(values[0])] : []};
      },
    },
  };
  const {verifyFirebase, requireProfile} = require('../middleware/identity');
  const app = express();
  app.use(express.json());
  app.use('/auth', require('../routes/auth'));
  app.get('/protected', verifyFirebase, requireProfile, (req, res) => res.json({role: req.actor.role}));
  const server = app.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => {
    server.closeAllConnections();
    return new Promise(resolve => server.close(resolve));
  });
  const base = 'http://127.0.0.1:' + server.address().port;
  const authApi = async (action, body) => {
    const response = await fetch('http://' + emulator + '/identitytoolkit.googleapis.com/v1/accounts:' + action + '?key=fake-key', {
      method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body),
    });
    return {status: response.status, body: await response.json()};
  };
  const request = async (path, token, body) => {
    const response = await fetch(base + path, {
      method: body ? 'POST' : 'GET',
      headers: {
        ...(token ? {Authorization: 'Bearer ' + token} : {}),
        'Content-Type': 'application/json',
      },
      body: body ? JSON.stringify(body) : undefined,
    });
    return {status: response.status, body: await response.json()};
  };

  // The first MIME part is plain text. Decode soft wraps and quoted-printable
  // escapes to extract the actual link received over SMTP.
  function deliveredLink(message, mode = 'verifyEmail') {
    const subject = mode === 'verifyEmail'
      ? 'Subject: Verify your AKAY email address'
      : 'Subject: Reset your AKAY password';
    assert.ok(message.mime.includes(subject));
    assert.match(message.mime, /Content-ID: <akay-logo>/);
    assert.match(message.mime, /Content-Type: image\/png/);
    const unfolded = message.mime.replace(/=\r?\n/g, '').replace(/=([0-9A-F]{2})/g,
      (_, hex) => String.fromCharCode(parseInt(hex, 16)));
    const match = unfolded.match(new RegExp(`^http\\S+mode=${mode}\\S+`, 'm'));
    assert.ok(match, 'Plain-text email must contain the Firebase action link');
    return new URL(match[0]);
  }

  async function waitForMail(index) {
    const deadline = Date.now() + 6000;
    while (!received[index] && Date.now() < deadline) await sleep(25);
    assert.ok(received[index], 'SMTP test inbox did not receive the expected message');
    return received[index];
  }

  assert.equal((await request('/auth/forgot-password', null, {email: 'invalid'})).status, 400);
  const unknown = await request('/auth/forgot-password', null, {email: 'unknown@example.test'});
  assert.equal(unknown.status, 202);

  async function ownLocationStatus(uid, token) {
    const location = new URL('http://' + databaseEmulator + '/phone_location/' + uid + '.json');
    location.searchParams.set('ns', projectId + '-default-rtdb');
    location.searchParams.set('auth', token);
    const response = await fetch(location);
    await response.text();
    return response.status;
  }

  for (const role of ['visually_impaired', 'caregiver']) {
    const email = role + '@example.test';
    const password = 'Synthetic-password1!';
    const credentials = {email, password, returnSecureToken: true};
    const signup = await authApi('signUp', credentials);
    assert.equal(signup.status, 200);
    const token = signup.body.idToken;
    assert.equal((await request('/auth/register', token, {role, password})).body.user.role, role);
    if (databaseEmulator) assert.equal(await ownLocationStatus(signup.body.localId, token), 401);
    assert.equal((await request('/auth/login', token, {})).body.code, 'email_not_verified');
    assert.equal((await request('/protected', token)).body.code, 'email_not_verified');
    assert.equal((await request('/auth/change-password', token, {})).body.code, 'email_not_verified');
    assert.deepEqual((await request('/auth/email-verification', token, {email: 'other@example.test'})).body, {status: 'sent'});
    assert.equal(received.at(-1).to, email);
    const originalLink = deliveredLink(received.at(-1));
    assert.equal((await authApi('update', {oobCode: 'invalid-code'})).status, 400);

    assert.deepEqual((await request('/auth/email-verification', token, {})).body, {status: 'sent'});
    assert.equal(received.at(-1).to, email);
    const newLink = deliveredLink(received.at(-1));
    const code = newLink.searchParams.get('oobCode');
    assert.ok(code && code !== originalLink.searchParams.get('oobCode'));
    assert.equal((await request('/auth/email-verification', token, {})).status, 200);
    assert.equal((await request('/auth/email-verification', token, {})).status, 429);
    assert.equal((await authApi('update', {oobCode: code})).status, 200);
    assert.equal((await authApi('update', {oobCode: code})).status, 400);
    assert.equal((await getAuth(firebase).getUser(signup.body.localId)).emailVerified, true);
    assert.equal((await request('/protected', token)).status, 403);
    const login = await authApi('signInWithPassword', credentials);
    assert.equal(login.status, 200);
    if (databaseEmulator) assert.equal(await ownLocationStatus(signup.body.localId, login.body.idToken), 200);
    assert.deepEqual((await request('/protected', login.body.idToken)).body, {role});
    assert.equal((await request('/auth/login', login.body.idToken, {})).body.user.role, role);
    assert.deepEqual((await request('/auth/email-verification', login.body.idToken, {})).body, {status: 'already_verified'});

    const nextMessage = received.length;
    const reset = await request('/auth/forgot-password', null, {email: ' ' + email.toUpperCase() + ' '});
    assert.deepEqual(reset, unknown);
    const message = await waitForMail(nextMessage);
    assert.equal(message.to, email);
    const resetCode = deliveredLink(message, 'resetPassword').searchParams.get('oobCode');
    assert.ok(resetCode);
    const newPassword = 'Synthetic-recovery2!';
    assert.equal((await authApi('resetPassword', {oobCode: 'invalid-code', newPassword})).status, 400);
    assert.equal((await authApi('resetPassword', {oobCode: resetCode, newPassword})).status, 200);
    assert.equal((await authApi('resetPassword', {oobCode: resetCode, newPassword})).status, 400);
    assert.equal((await authApi('signInWithPassword', credentials)).status, 400);
    const recovered = await authApi('signInWithPassword', {...credentials, password: newPassword});
    assert.equal(recovered.status, 200);
    assert.deepEqual((await request('/protected', recovered.body.idToken)).body, {role});
    assert.equal((await request('/auth/login', recovered.body.idToken, {})).body.user.role, role);
  }
  assert.equal(received.length, 8);
  assert.equal(received.some(message => message.to === 'unknown@example.test'), false);
});
