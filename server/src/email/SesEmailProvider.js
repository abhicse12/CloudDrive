import { SESv2Client, SendEmailCommand } from '@aws-sdk/client-sesv2';
import { EmailProvider } from './EmailProvider.js';

/**
 * Sends email through Amazon SES (API v2).
 *
 * Credentials are NOT configured here: the AWS SDK's default chain finds them (the CLI
 * login on a laptop, the ECS task role in AWS). The sender must be a verified SES
 * identity; in the SES sandbox, every RECIPIENT must be verified too.
 */
export class SesEmailProvider extends EmailProvider {
  /** `client` is for tests; normally one is created for the region. */
  constructor({ from, fromName = 'CloudDrive', region, client }) {
    super();
    this.from = from;
    this.fromName = fromName;
    this.client = client ?? new SESv2Client({ region });
  }

  async send({ to, subject, text }) {
    const command = new SendEmailCommand({
      // A display name, so the inbox shows "CloudDrive", not just the address. The name
      // is ours (no user input), so no quoting or header injection concerns.
      FromEmailAddress: `${this.fromName} <${this.from}>`,
      Destination: { ToAddresses: [to] },
      Content: {
        Simple: {
          Subject: { Data: subject, Charset: 'UTF-8' },
          Body: { Text: { Data: text, Charset: 'UTF-8' } },
        },
      },
    });

    try {
      const result = await this.client.send(command);
      return { messageId: result.MessageId };
    } catch (err) {
      // SDK errors carry the raw HTTP response, and SES messages list addresses (e.g.
      // "identities failed the check: user@example.com"). Rethrow a clean error with
      // only safe fields, so a log line never holds a user's email address, and the
      // email body (a password reset link) can never end up there either.
      throw sesError(err);
    }
  }
}

/** A plain error with only what's safe and useful to log: name, HTTP status, request ID. */
function sesError(err) {
  const name = err?.name ?? 'Error';
  const status = err?.$metadata?.httpStatusCode;
  const error = new Error(`SES SendEmail failed: ${name}${status ? ` (HTTP ${status})` : ''}`);
  error.name = 'EmailSendError';
  error.code = name; // e.g. MessageRejected (sandbox: unverified recipient), Throttling
  error.requestId = err?.$metadata?.requestId;
  return error;
}
