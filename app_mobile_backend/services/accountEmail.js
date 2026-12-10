'use strict';
const {join} = require('node:path');
const nodemailer = require('nodemailer');


const logoId = 'akay-logo';
const logo = join(__dirname, '../assets/akay-logo.png');
const escapeHtml = value => value.replace(/[&<>"']/g, char =>
  ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'})[char]);

const systemName = 'Smart Cane Navigation System with Caregiver Monitoring Using LiDAR Sensor';
const messages = {
  verification: {
    subject: 'Verify your AKAY email address',
    heading: 'Verify your email address',
    instructions: 'Open the link below to confirm your email. Then return to AKAY and select “I’ve verified my email”.',
    action: 'Verify email address',
    expired: 'If the link has expired, select “Resend verification email” in AKAY.',
    unexpected: 'If you did not create this account, you can ignore this email.',
  },
  passwordReset: {
    subject: 'Reset your AKAY password',
    heading: 'Reset your password',
    instructions: 'Open the link below to choose a new password. Then return to AKAY and sign in with your new password.',
    action: 'Reset password',
    expired: 'This link expires and can only be used once. If it is no longer valid, request a new link from Forgot Password in AKAY.',
    unexpected: 'If you did not request this reset, you can ignore this email. Your password stays the same.',
  },
};

function accountMessage(from, to, link, type) {
  const {subject, heading, instructions, action, expired, unexpected} = messages[type];
  const url = escapeHtml(link);
  return {
    from,
    to: {address: to, name: ''},
    subject,
    text: [
      `AKAY · ${systemName}`, heading, instructions, link, expired, unexpected,
    ].join('\n\n'),
    html: `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${subject}</title></head>
<body style="margin:0;background:#eff6ff;color:#123b70;font-family:Arial,sans-serif">
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#eff6ff">
<tr><td align="center" style="padding:24px 12px">
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width:560px;background:#ffffff;border:1px solid #d3e2f5;border-radius:16px">
<tr><td style="padding:28px;font-size:16px;line-height:1.55">
<img src="cid:${logoId}" alt="AKAY logo" width="72" height="72" style="display:block;border:0">
<p style="margin:12px 0 20px;font-weight:bold">AKAY<br><span style="font-weight:normal">${systemName}</span></p>
<h1 style="font-size:25px;line-height:1.2;margin:0 0 14px">${heading}</h1>
<p style="margin:0 0 20px">${instructions}</p>
<p style="margin:0 0 20px"><a href="${url}" style="display:inline-block;background:#2563eb;color:#ffffff;border-radius:8px;padding:12px 20px;text-decoration:none;font-weight:bold">${action}</a></p>
<p>${expired}</p>
<p style="margin-bottom:0">${unexpected}</p>
</td></tr></table></td></tr></table></body></html>`,
    attachments: [{filename: 'akay-logo.png', path: logo, cid: logoId}],
  };
}

function createAccountMailer(env = process.env) {
  const host = env.SMTP_HOST?.trim();
  const from = env.AKAY_EMAIL_FROM?.trim();
  const secure = env.SMTP_SECURE === 'true';
  const port = Number(env.SMTP_PORT || (secure ? 465 : 587));
  if (!host || !from || !Number.isInteger(port) || port < 1 || port > 65535 ||
      Boolean(env.SMTP_USER) !== Boolean(env.SMTP_PASSWORD)) {
    throw new Error('Account email transport is not configured.');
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
  return async (type, to, link) => {
    const result = await transport.sendMail(accountMessage(from, to, link, type));
    if (!result.accepted.includes(to)) throw new Error('SMTP did not accept the message.');
  };
}

module.exports = {createAccountMailer};
