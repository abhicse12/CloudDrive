import { randomUUID } from 'node:crypto';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { Readable } from 'node:stream';
import {
  AbortMultipartUploadCommand,
  CompleteMultipartUploadCommand,
  CreateMultipartUploadCommand,
  DeleteObjectCommand,
  GetObjectCommand,
  HeadBucketCommand,
  HeadObjectCommand,
  NotFound,
  PutObjectCommand,
  S3Client,
  S3ServiceException,
  UploadPartCommand,
} from '@aws-sdk/client-s3';
import { mockClient } from 'aws-sdk-client-mock';
import request from 'supertest';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { parseEnv } from '../src/config/env.js';
import { S3StorageProvider } from '../src/storage/S3StorageProvider.js';
import { contentDisposition } from '../src/utils/contentDisposition.js';

// No network in this file. S3 calls go to a mocked client; pre-signing is pure local
// cryptography, so it runs against a real client with made-up credentials. These strings
// are test fixtures, not AWS credentials. The real-bucket check is a separate opt-in script.
const FAKE_CREDENTIALS = {
  accessKeyId: 'AKIATESTONLYNOTREAL',
  secretAccessKey: 'test-only-secret',
};
const BUCKET = 'clouddrive-files-test';
const REGION = 'ap-south-1';
const newClient = () => new S3Client({ region: REGION, credentials: FAKE_CREDENTIALS });
const newKey = () => `users/${randomUUID()}/${randomUUID()}`;

let client;
let s3; // the mock: records every command sent and decides the answers
let provider;
let tmpDir;

beforeAll(async () => {
  tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'clouddrive-s3-test-'));
});
afterAll(() => fs.rm(tmpDir, { recursive: true, force: true }));

beforeEach(() => {
  client = newClient();
  s3 = mockClient(client);
  provider = new S3StorageProvider({ bucket: BUCKET, client });
});
afterEach(() => s3.restore());

async function tempFile(content) {
  const file = path.join(tmpDir, randomUUID());
  await fs.writeFile(file, content);
  return file;
}

const commands = (Command) => s3.commandCalls(Command).map((call) => call.args[0].input);

describe('S3StorageProvider: upload', () => {
  it('stores the temp file under the key, with its content type', async () => {
    s3.on(PutObjectCommand).resolves({});
    const key = newKey();
    const sourcePath = await tempFile('hello from s3');

    await provider.upload({ key, sourcePath, contentType: 'text/plain' });

    const [put] = commands(PutObjectCommand);
    expect(put).toMatchObject({ Bucket: BUCKET, Key: key, ContentType: 'text/plain' });
    expect(Buffer.from(put.Body).toString()).toBe('hello from s3');
    // No ACL: the bucket is private and stays that way (Object Ownership: owner enforced).
    expect(put.ACL).toBeUndefined();
  });

  it('streams big files as a multipart upload instead of reading them into memory', async () => {
    s3.on(CreateMultipartUploadCommand).resolves({ UploadId: 'u-1' });
    s3.on(UploadPartCommand).resolves({ ETag: '"etag"' });
    s3.on(CompleteMultipartUploadCommand).resolves({});
    const sourcePath = await tempFile(Buffer.alloc(11 * 1024 * 1024, 1)); // 11 MB = 3 parts

    await provider.upload({ key: newKey(), sourcePath, contentType: 'video/mp4' });

    expect(commands(UploadPartCommand)).toHaveLength(3);
    expect(commands(CompleteMultipartUploadCommand)).toHaveLength(1);
    expect(commands(PutObjectCommand)).toHaveLength(0);
  });

  it('aborts a failed multipart upload, so no half-written parts are left (and billed)', async () => {
    s3.on(CreateMultipartUploadCommand).resolves({ UploadId: 'u-2' });
    s3.on(UploadPartCommand).rejects(new Error('network down'));
    s3.on(AbortMultipartUploadCommand).resolves({});
    const sourcePath = await tempFile(Buffer.alloc(11 * 1024 * 1024, 1));

    await expect(
      provider.upload({ key: newKey(), sourcePath, contentType: 'video/mp4' }),
    ).rejects.toThrow();
    expect(commands(AbortMultipartUploadCommand)).toEqual([
      expect.objectContaining({ Bucket: BUCKET, UploadId: 'u-2' }),
    ]);
  });
});

describe('S3StorageProvider: download, delete, metadata, health', () => {
  it('download returns the object body as a stream', async () => {
    s3.on(GetObjectCommand).resolves({ Body: Readable.from([Buffer.from('bytes')]) });
    const stream = await provider.download('users/a/b');
    const chunks = [];
    for await (const chunk of stream) chunks.push(chunk);
    expect(Buffer.concat(chunks).toString()).toBe('bytes');
    expect(commands(GetObjectCommand)).toEqual([{ Bucket: BUCKET, Key: 'users/a/b' }]);
  });

  it('delete sends a DeleteObject (S3 deletes are idempotent: a missing key is fine)', async () => {
    s3.on(DeleteObjectCommand).resolves({});
    await provider.delete('users/a/b');
    await provider.delete('users/a/b');
    expect(commands(DeleteObjectCommand)).toEqual([
      { Bucket: BUCKET, Key: 'users/a/b' },
      { Bucket: BUCKET, Key: 'users/a/b' },
    ]);
  });

  it('getMetadata returns size and date, or null when the object does not exist', async () => {
    const lastModified = new Date('2026-11-20T10:00:00Z');
    s3.on(HeadObjectCommand, { Key: 'users/a/here' }).resolves({
      ContentLength: 42,
      LastModified: lastModified,
    });
    s3.on(HeadObjectCommand, { Key: 'users/a/gone' }).rejects(
      new NotFound({ message: 'Not Found', $metadata: { httpStatusCode: 404 } }),
    );

    expect(await provider.getMetadata('users/a/here')).toEqual({ size: 42, lastModified });
    expect(await provider.getMetadata('users/a/gone')).toBeNull();
  });

  it('getMetadata does NOT hide other errors: "access denied" is not "file missing"', async () => {
    s3.on(HeadObjectCommand).rejects(
      new S3ServiceException({
        name: 'AccessDenied',
        $fault: 'client',
        message: 'Access Denied',
        $metadata: { httpStatusCode: 403 },
      }),
    );
    await expect(provider.getMetadata('users/a/b')).rejects.toThrow('Access Denied');
  });

  it('checkHealth asks for the bucket, and throws when S3 is unreachable', async () => {
    s3.on(HeadBucketCommand).resolvesOnce({}).rejectsOnce(new Error('connect ETIMEDOUT'));
    await expect(provider.checkHealth()).resolves.toBeUndefined();
    await expect(provider.checkHealth()).rejects.toThrow('ETIMEDOUT');
    expect(commands(HeadBucketCommand)[0]).toEqual({ Bucket: BUCKET });
  });
});

describe('S3StorageProvider: keys we did not generate never reach S3', () => {
  const badKeys = [
    '',
    '../users/x',
    'users/../../etc',
    'users//x',
    '/users/x',
    'users/x y',
    'users/ä',
    null,
  ];

  it.each(badKeys)('refuses %j on every method', async (key) => {
    const sourcePath = await tempFile('x');
    const options = {
      expiresIn: 60,
      disposition: 'attachment',
      filename: 'a',
      contentType: 'text/plain',
    };

    await expect(provider.upload({ key, sourcePath, contentType: 'text/plain' })).rejects.toThrow(
      /Invalid storage key/,
    );
    await expect(provider.download(key)).rejects.toThrow(/Invalid storage key/);
    await expect(provider.delete(key)).rejects.toThrow(/Invalid storage key/);
    await expect(provider.getMetadata(key)).rejects.toThrow(/Invalid storage key/);
    await expect(provider.getSignedUrl(key, options)).rejects.toThrow(/Invalid storage key/);
    expect(s3.calls()).toHaveLength(0);
  });
});

describe('S3StorageProvider: pre-signed download URLs', () => {
  // Pre-signing needs no network: a real client, no mock.
  const signer = new S3StorageProvider({ bucket: BUCKET, client: newClient() });
  const sign = (options) =>
    signer
      .getSignedUrl('users/u1/f1', {
        expiresIn: 300,
        disposition: 'attachment',
        filename: 'report.pdf',
        contentType: 'application/pdf',
        ...options,
      })
      .then((url) => new URL(url));

  it('points at the object in the bucket, in our region, valid for the requested time', async () => {
    const url = await sign();
    expect(url.protocol).toBe('https:');
    expect(url.host).toBe(`${BUCKET}.s3.${REGION}.amazonaws.com`);
    expect(url.pathname).toBe('/users/u1/f1');
    expect(url.searchParams.get('X-Amz-Expires')).toBe('300');
    expect(url.searchParams.get('X-Amz-Credential')).toContain(`/${REGION}/s3/aws4_request`);
    expect(url.searchParams.get('X-Amz-Signature')).toMatch(/^[0-9a-f]{64}$/);
  });

  it('signs the response headers: attachment + exact filename (Hindi, emoji, quotes)', async () => {
    const filename = 'रिपोर्ट "final" 🚀.pdf';
    const url = await sign({ filename });
    expect(url.searchParams.get('response-content-disposition')).toBe(
      contentDisposition('attachment', filename),
    );
    expect(url.searchParams.get('response-content-type')).toBe('application/pdf');
    // Both are covered by the signature (they are query parameters of the signed URL).
    expect(url.searchParams.get('X-Amz-SignedHeaders')).toBe('host');
  });

  it('inline only for safe types, and text goes out as text/plain', async () => {
    const image = await sign({
      disposition: 'inline',
      filename: 'a.png',
      contentType: 'image/png',
    });
    expect(image.searchParams.get('response-content-disposition')).toMatch(/^inline;/);
    expect(image.searchParams.get('response-content-type')).toBe('image/png');

    const text = await sign({
      disposition: 'inline',
      filename: 'a.md',
      contentType: 'text/markdown',
    });
    expect(text.searchParams.get('response-content-type')).toBe('text/plain; charset=utf-8');
  });

  it('never inline for types a browser could run (HTML, SVG), even if asked', async () => {
    for (const contentType of ['text/html', 'image/svg+xml']) {
      const url = await sign({ disposition: 'inline', filename: 'x', contentType });
      expect(url.searchParams.get('response-content-disposition')).toMatch(/^attachment;/);
      expect(url.searchParams.get('response-content-type')).toBe(contentType);
    }
  });

  it('a changed URL is a different request: the signature covers the key and headers', async () => {
    const a = await sign({ filename: 'a.pdf' });
    const b = await sign({ filename: 'b.pdf' });
    // Same moment, same key, different filename → different signature.
    expect(a.searchParams.get('X-Amz-Signature')).not.toBe(b.searchParams.get('X-Amz-Signature'));
  });
});

describe('configuration for the S3 driver', () => {
  const base = {
    NODE_ENV: 'development',
    DATABASE_URL: 'postgresql://u:p@db:5432/clouddrive',
    JWT_ACCESS_SECRET: 'j'.repeat(40),
  };

  it('needs a bucket, but no signing secret and no access keys', () => {
    expect(() => parseEnv({ ...base, STORAGE_DRIVER: 's3' })).toThrow(/S3_BUCKET/);
    const cfg = parseEnv({ ...base, STORAGE_DRIVER: 's3', S3_BUCKET: 'clouddrive-files-dev' });
    expect(cfg).toMatchObject({ S3_BUCKET: 'clouddrive-files-dev', AWS_REGION: 'ap-south-1' });
  });

  it('refuses something that is not a bucket name', () => {
    expect(() => parseEnv({ ...base, STORAGE_DRIVER: 's3', S3_BUCKET: 'My_Bucket' })).toThrow(
      /S3_BUCKET/,
    );
  });

  it('still needs the signing secret for the local driver', () => {
    expect(() => parseEnv(base)).toThrow(/STORAGE_SIGNING_SECRET/);
    expect(parseEnv({ ...base, STORAGE_SIGNING_SECRET: 's'.repeat(40) }).STORAGE_DRIVER).toBe(
      'local',
    );
  });
});

describe('the app with STORAGE_DRIVER=s3', () => {
  beforeEach(() => {
    vi.resetModules();
    vi.stubEnv('STORAGE_DRIVER', 's3');
    vi.stubEnv('S3_BUCKET', BUCKET);
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.resetModules();
  });

  it('uses the S3 provider', async () => {
    const { storage } = await import('../src/storage/index.js');
    const { S3StorageProvider: Fresh } = await import('../src/storage/S3StorageProvider.js');
    expect(storage).toBeInstanceOf(Fresh);
    expect(storage.bucket).toBe(BUCKET);
  });

  it('does not expose the local /api/storage route at all', async () => {
    const { createApp } = await import('../src/app.js');
    const { prisma } = await import('../src/config/prisma.js');
    const res = await request(createApp()).get('/api/storage/anything.sig');
    expect(res.status).toBe(404);
    // Not mounted at all (the local route would answer 403 INVALID_SIGNED_URL).
    expect(res.body.error.code).toBe('ROUTE_NOT_FOUND');
    await prisma.$disconnect();
  }, 20_000); // a fresh import of the whole app
});
