'use strict';
const {ApiError} = require('./pairingService');
const {createAccountMailer} = require('./accountEmail');

function createEmailVerification({auth, limit, env = process.env}) {
  let sender;
  return {
    async send(identity) {
      const admin = auth();
      const user = await admin.getUser(identity.uid);
      if (!user.email || user.email.toLowerCase() !== identity.email?.toLowerCase() || user.disabled) {
        throw new ApiError(403, 'session_invalid', 'The Firebase email no longer matches the session.');
      }
      if (user.emailVerified) return {status: 'already_verified'};
      sender ??= createAccountMailer(env);
      await limit(identity.uid, 'email_verification', 3, 900);
      const link = await admin.generateEmailVerificationLink(user.email);
      await sender('verification', user.email, link);
      return {status: 'sent'};
    },
  };
}

module.exports = {createEmailVerification};
