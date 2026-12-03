import { MessageRejected, SendEmailCommand, SESv2Client } from '@aws-sdk/client-sesv2';
import { mockClient } from 'aws-sdk-client-mock';
import pino from 'pino';
import { afterAll, afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createApp } from '../src/app.js';
import { parseEnv } from '../src/config/env.js';
import { logger } from '../src/config/logger.js';
import { prisma } from '../src/config/prisma.js';
import { emailProvider } from '../src/email/index.js';
import { SesEmailProvider } from '../src/email/SesEmailProvider.js';
import { resetRateLimits } from '../src/middleware/rateLimits.js';
import { resetDb } from './helpers/db.js';
import { api } from './helpers/http.js';

// No network: SES calls go to a mocked client. Made-up credentials (test fixtures).
const FAKE_CREDENTIALS = {
  accessKeyId: 'AKIATESTONLYNOTREAL',
  secretAccessKey: 'test-only-secret',
};
const FROM = 'sender@example.com';

let ses;
let provider;

beforeEach(() => {
  const client = new SESv2Client({ region: 'ap-south-1', credentials: FAKE_CREDENTIALS });
  ses = mockClient(client);
  provider = new SesEmailProvider({ from: FROM, client });
});
afterEach(() => {
  ses.restore();
  vi.restoreAllMocks();
});
afterAll(() => prisma.$disconnect());

/** What SES answers in the sandbox for a recipient that isn't verified. */
const sandboxRejection = (address) =>
  new MessageRejected({
    message: `Email address is not verified. The following identities failed the check in region AP-SOUTH-1: ${address}`,
    $metadata: { httpStatusCode: 400, requestId: 'req-123' },
  });

/** Exactly what would reach the log: pino's standard error serializer, as JSON. */
const asLogged = (err) => JSON.stringify(pino.stdSerializers.err(err));

describe('SesEmailProvider.send', () => {
  it('sends a UTF-8 plain-text email from the verified sender, with a display name', async () => {
    ses.on(SendEmailCommand).resolves({ MessageId: 'msg-1' });

    const result = await provider.send({
      to: 'priya@example.com',
      subject: 'Reset your CloudDrive password — प्रिया',
      text: 'Hello 👋\nhttps://app.example/reset-password?token=abc',
    });

    expect(result).toEqual({ messageId: 'msg-1' });
    const [input] = ses.commandCalls(SendEmailCommand).map((call) => call.args[0].input);
    expect(input).toEqual({
      FromEmailAddress: `CloudDrive <${FROM}>`,
      Destination: { ToAddresses: ['priya@example.com'] },
      Content: {
        Simple: {
          Subject: { Data: 'Reset your CloudDrive password — प्रिया', Charset: 'UTF-8' },
          Body: {
            Text: {
              Data: 'Hello 👋\nhttps://app.example/reset-password?token=abc',
              Charset: 'UTF-8',
            },
          },
        },
      },
    });
  });

  it('turns an SES error into a clean one: code + request ID, no address', async () => {
    ses.on(SendEmailCommand).rejects(sandboxRejection('priya@example.com'));

    const err = await provider
      .send({ to: 'priya@example.com', subject: 's', text: 't' })
      .catch((e) => e);

    expect(err).toMatchObject({
      name: 'EmailSendError',
      code: 'MessageRejected',
      requestId: 'req-123',
      message: 'SES SendEmail failed: MessageRejected (HTTP 400)',
    });
    expect(asLogged(err)).not.toContain('priya@example.com');
    expect(err.$response).toBeUndefined();
  });

  it('handles errors without AWS metadata (e.g. network failures)', async () => {
    ses.on(SendEmailCommand).rejects(new Error('getaddrinfo ENOTFOUND'));
    await expect(provider.send({ to: 'a@example.com', subject: 's', text: 't' })).rejects.toThrow(
      'SES SendEmail failed: Error',
    );
  });
});

describe('a password reset when SES refuses the email (sandbox)', () => {
  const app = createApp();
  const http = api(app);
  const dana = { name: 'Dana', email: 'dana@example.com', password: 'dana-password-123' };

  beforeEach(async () => {
    await resetDb();
    await resetRateLimits();
    await http.post('/api/auth/register').send(dana);
  });

  it('answers like any other request, and logs the failure without the address or link', async () => {
    ses.on(SendEmailCommand).callsFake((input) => {
      throw sandboxRejection(input.Destination.ToAddresses[0]);
    });
    const send = vi.spyOn(emailProvider, 'send').mockImplementation((msg) => provider.send(msg));
    const logError = vi.spyOn(logger, 'error');

    const res = await http.post('/api/auth/forgot-password').send({ email: dana.email });

    expect(res.status).toBe(202); // same answer as for an unknown address
    await vi.waitFor(() => expect(logError).toHaveBeenCalled());
    const resetLink = send.mock.calls[0][0].text.match(/https?:\/\/\S+/)[0];
    const logged = logError.mock.calls
      .map(([fields, message]) => asLogged(fields.err) + message)
      .join('\n');
    expect(logged).toContain('MessageRejected');
    expect(logged).not.toContain(dana.email);
    expect(logged).not.toContain(new URL(resetLink).searchParams.get('token'));
  });
});

describe('configuration for the SES provider', () => {
  const base = {
    NODE_ENV: 'production',
    DATABASE_URL: 'postgresql://u:p@db:5432/clouddrive',
    JWT_ACCESS_SECRET: 'j'.repeat(40),
    COOKIE_SECURE: 'true',
    STORAGE_DRIVER: 's3',
    S3_BUCKET: 'clouddrive-files-dev',
  };

  it('needs a valid sender address, and then satisfies the production rules', () => {
    expect(() => parseEnv({ ...base, EMAIL_PROVIDER: 'ses' })).toThrow(/EMAIL_FROM/);
    expect(() => parseEnv({ ...base, EMAIL_PROVIDER: 'ses', EMAIL_FROM: 'not-an-email' })).toThrow(
      /EMAIL_FROM/,
    );
    const cfg = parseEnv({ ...base, EMAIL_PROVIDER: 'ses', EMAIL_FROM: FROM });
    expect(cfg).toMatchObject({
      EMAIL_PROVIDER: 'ses',
      EMAIL_FROM: FROM,
      AWS_REGION: 'ap-south-1',
    });
  });

  it('production still refuses the console provider', () => {
    expect(() => parseEnv({ ...base, EMAIL_PROVIDER: 'console' })).toThrow(/EMAIL_PROVIDER/);
  });
});

describe('the app with EMAIL_PROVIDER=ses', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.resetModules();
  });

  it('uses the SES provider with the configured sender and region', async () => {
    vi.resetModules();
    vi.stubEnv('EMAIL_PROVIDER', 'ses');
    vi.stubEnv('EMAIL_FROM', FROM);
    const { emailProvider: fresh } = await import('../src/email/index.js');
    const { SesEmailProvider: FreshClass } = await import('../src/email/SesEmailProvider.js');
    expect(fresh).toBeInstanceOf(FreshClass);
    expect(fresh.from).toBe(FROM);
    expect(await fresh.client.config.region()).toBe('ap-south-1');
  }, 20_000);
});
