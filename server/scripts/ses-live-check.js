// Opt-in check of SesEmailProvider against real SES (Phase 8). Not part of `npm test`
// and never run in CI. Uses your own AWS CLI login (default profile); no keys anywhere.
//
//   SES_TEST_FROM=<verified sender> npm run test:ses -w server
//
// Sends ONE test email from the verified address to itself (the SES sandbox only
// delivers to verified addresses), then checks that an unverified recipient is refused.
// Cost: $0.0001.
import assert from 'node:assert/strict';
import { SesEmailProvider } from '../src/email/SesEmailProvider.js';

const from = process.env.SES_TEST_FROM;
if (!from) {
  console.log('SES_TEST_FROM is not set: skipping the live SES check.');
  process.exit(0);
}

const region = process.env.AWS_REGION ?? 'ap-south-1';
const email = new SesEmailProvider({ from, region });
const sentAt = new Date().toISOString();

console.log(`▶ SES in ${region}, sender = recipient = the verified address`);
const { messageId } = await email.send({
  to: from,
  subject: `CloudDrive SES live check ${sentAt}`,
  text: `This is a test email from the CloudDrive SES live check.\nSent at ${sentAt}.\n\nIt may be in the spam folder (no custom domain yet).`,
});
assert.match(messageId, /\S+/);
console.log(`  ✔ accepted by SES (MessageId ${messageId}): check the inbox AND the spam folder`);

// The SES sandbox refuses unverified recipients. example.com never receives mail.
const refused = await email.send({ to: 'sandbox-check@example.com', subject: 'x', text: 'x' }).then(
  () => null,
  (err) => err,
);
assert.ok(refused, 'an unverified recipient was accepted: is the account out of the sandbox?');
assert.equal(refused.code, 'MessageRejected');
assert.ok(!refused.message.includes('example.com'), 'the error must not contain the address');
console.log(
  '  ✔ sandbox: an unverified recipient is refused (MessageRejected, no address in the error)',
);

console.log('✔ live SES check passed');
