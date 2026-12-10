'use strict';
const {createHash} = require('node:crypto');
const {createAccountMailer} = require('./accountEmail');
const {ApiError} = require('./pairingService');
const {recordActivity} = require('./activityAudit');

const digest = value => createHash('sha256').update(value).digest('hex');
const windowSeconds = 900;

function createPasswordReset({auth, pool, usersTable, limit, env = process.env}) {
  let sendMail;

  async function deliver(email) {
    const {rows} = await pool.query(
      `SELECT user_id, firebase_uid FROM ${usersTable()}
       WHERE LOWER(email)=$1 AND role IN ('caregiver', 'visually_impaired') LIMIT 2`,
      [email],
    );
    if (rows.length !== 1 || !rows[0].firebase_uid) return;

    const admin = auth();
    const user = await admin.getUser(rows[0].firebase_uid);
    if (user.disabled || user.email?.toLowerCase() !== email) return;
    await recordActivity(pool,{actorId:rows[0].user_id,action:'password_reset_requested',
      module:'account',description:'Requested a password recovery email.'});
    const link = await admin.generatePasswordResetLink(user.email);
    await sendMail('passwordReset', user.email, link);
  }

  return async function requestReset(input, ip) {
    const email = typeof input === 'string' ? input.trim().toLowerCase() : '';
    if (email.length > 254 || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) {
      throw new ApiError(400, 'invalid_email', 'Enter a valid email address.');
    }
    await limit(digest(ip), 'password_reset_ip', 10, windowSeconds);
    sendMail ??= createAccountMailer(env);
    try {
      await limit(digest(email), 'password_reset_email', 3, windowSeconds);
    } catch (error) {
      if (error.status === 429) return;
      throw error;
    }

    // Keep account lookup and recipient-specific delivery failures out of the
    // public response, including the time it takes to return.
    void deliver(email).catch(error => {
      if (error.code !== 'auth/user-not-found') {
        console.warn('AKAY password reset email could not be delivered.');
      }
    });
  };
}

module.exports = {createPasswordReset};
