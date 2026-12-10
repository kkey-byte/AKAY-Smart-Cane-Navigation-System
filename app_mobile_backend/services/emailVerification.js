'use strict';
const {join} = require('node:path');
const nodemailer = require('nodemailer');
const {ApiError} = require('./pairingService');

const logoId = 'akay-logo';
const logo = join(__dirname, '../assets/akay-logo.png');
const escapeHtml = value => value.replace(/[&<>"']/g, char =>
  ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'})[char]);

function verificationMessage(from, to, link) {
  const verifyUrl = escapeHtml(link);
  return {
    from,
    to: {address: to, name: ''},
    subject: 'Verify your AKAY email address',
    text: [
      'Verify your email address for AKAY, a Smart Cane Navigation System with Caregiver Monitoring Using LiDAR Sensor.',
      'Open this link to verify your email:', link,
      'Then return to AKAY and select “I’ve verified my email”.',
      'If the link has expired, select “Resend verification email” in AKAY.',
      'If you did not create this account, you can ignore this email.',
    ].join('\n\n'),
    html: `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Verify your AKAY email</title></head>
<body style="margin:0;background:#eff6ff;color:#123b70;font-family:Arial,sans-serif">
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#eff6ff">
<tr><td align="center" style="padding:24px 12px">
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width:560px;background:#ffffff;border:1px solid #d3e2f5;border-radius:16px">
<tr><td style="padding:28px;font-size:16px;line-height:1.55">
<img src="cid:${logoId}" alt="AKAY logo" width="72" height="72" style="display:block;border:0">
<p style="margin:12px 0 20px;font-weight:bold">AKAY<br><span style="font-weight:normal">Smart Cane Navigation System with Caregiver Monitoring Using LiDAR Sensor</span></p>
<h1 style="font-size:25px;line-height:1.2;margin:0 0 14px">Verify your email address</h1>
<p style="margin:0 0 20px">Open the link below to confirm your email. Then return to AKAY and select <strong>I’ve verified my email</strong>.</p>
<p style="margin:0 0 20px"><a href="${verifyUrl}" style="display:inline-block;background:#2563eb;color:#ffffff;border-radius:8px;padding:12px 20px;text-decoration:none;font-weight:bold">Verify email address</a></p>
<p>If the link has expired, select <strong>Resend verification email</strong> in AKAY.</p>
<p style="margin-bottom:0">If you did not create this account, you can ignore this email.</p>
</td></tr></table></td></tr></table></body></html>`,
    attachments: [{filename: 'akay-logo.png', path: logo, cid: logoId}],
  };
}

function smtpTransport(env) {
  const host = env.SMTP_HOST?.trim();
  const from = env.AKAY_EMAIL_FROM?.trim();
  const secure = env.SMTP_SECURE === 'true';
  const port = Number(env.SMTP_PORT || (secure ? 465 : 587));
  if (!host || !from || !Number.isInteger(port) || port < 1 || port > 65535 ||
      Boolean(env.SMTP_USER) !== Boolean(env.SMTP_PASSWORD)) {
    throw new Error('Verification email transport is not configured.');
  }
  const localTest = env.NODE_ENV === 'test' && ['localhost', '127.0.0.1', '::1'].includes(host);
  const transport = nodemailer.createTransport({
    host, port, secure,
    requireTLS: !secure && !localTest,
    auth: env.SMTP_USER ? {user: env.SMTP_USER, pass: env.SMTP_PASSWORD} : undefined,
    connectionTimeout: 5000,
    greetingTimeout: 5000,
    socketTimeout: 10000,
  });
  return {from, transport};
}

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
      sender ??= smtpTransport(env);
      await limit(identity.uid, 'email_verification', 3, 900);
      const link = await admin.generateEmailVerificationLink(user.email);
      const result = await sender.transport.sendMail(verificationMessage(sender.from, user.email, link));
      if (!result.accepted.includes(user.email)) throw new Error('SMTP did not accept the message.');
      return {status: 'sent'};
    },
  };
}

module.exports = {createEmailVerification};
