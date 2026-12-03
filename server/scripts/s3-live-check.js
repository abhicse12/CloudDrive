// Opt-in check of S3StorageProvider against a REAL bucket (Phase 8). Not part of `npm test`
// and never run in CI. Uses your own AWS CLI login (default profile); no keys anywhere.
//
//   S3_TEST_BUCKET=clouddrive-files-dev-<account-id> npm run test:s3 -w server
//
// Creates one small object under users/live-check/, checks it end to end (including the
// bucket's CORS rule and HTTPS-only policy), then deletes it. Cost: a fraction of a cent.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { S3StorageProvider } from '../src/storage/S3StorageProvider.js';

const bucket = process.env.S3_TEST_BUCKET;
if (!bucket) {
  console.log('S3_TEST_BUCKET is not set: skipping the live S3 check.');
  process.exit(0);
}

const region = process.env.AWS_REGION ?? 'ap-south-1';
const APP_ORIGIN = 'http://localhost:5173'; // allowed by the bucket's CORS rule
const OTHER_ORIGIN = 'https://evil.example';
const storage = new S3StorageProvider({ bucket, region });
const key = `users/live-check/${randomUUID()}`;
const content = `CloudDrive live S3 check ${new Date().toISOString()}\n${'x'.repeat(2000)}`;
const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'clouddrive-s3-live-'));

const ok = (message) => console.log(`  ✔ ${message}`);
const sign = (options = {}) =>
  storage.getSignedUrl(key, {
    expiresIn: 60,
    disposition: 'attachment',
    filename: 'रिपोर्ट "live".txt',
    contentType: 'text/plain',
    ...options,
  });

let uploaded = false;
try {
  console.log(`▶ bucket ${bucket} (${region})`);
  await storage.checkHealth();
  ok('checkHealth (HeadBucket)');

  const source = path.join(tmpDir, 'source.txt');
  await fs.writeFile(source, content);
  await storage.upload({ key, sourcePath: source, contentType: 'text/plain' });
  uploaded = true;
  ok(`upload → ${key}`);

  const meta = await storage.getMetadata(key);
  assert.equal(meta.size, Buffer.byteLength(content));
  ok(`getMetadata: ${meta.size} bytes`);

  const download = await fetch(await sign());
  assert.equal(download.status, 200);
  assert.equal(await download.text(), content);
  assert.match(download.headers.get('content-disposition'), /^attachment; filename=/);
  assert.match(download.headers.get('content-disposition'), /filename\*=UTF-8''%E0%A4%B0/);
  ok('signed download: exact bytes, attachment with the Unicode filename');

  const stream = await storage.download(key);
  const chunks = [];
  for await (const chunk of stream) chunks.push(chunk);
  assert.equal(Buffer.concat(chunks).toString(), content);
  ok('download() stream: exact bytes');

  // What the text preview does: fetch() with a Range header from the app's origin.
  const inlineUrl = await sign({ disposition: 'inline', filename: 'a.txt' });
  const ranged = await fetch(inlineUrl, { headers: { Origin: APP_ORIGIN, Range: 'bytes=0-9' } });
  assert.equal(ranged.status, 206);
  assert.equal(await ranged.text(), content.slice(0, 10));
  assert.equal(ranged.headers.get('access-control-allow-origin'), APP_ORIGIN);
  assert.match(ranged.headers.get('access-control-expose-headers') ?? '', /Content-Range/i);
  assert.equal(ranged.headers.get('content-type'), 'text/plain; charset=utf-8');
  ok('CORS: the app origin may read a Range response (206, Content-Range exposed)');

  const foreign = await fetch(inlineUrl, { headers: { Origin: OTHER_ORIGIN, Range: 'bytes=0-9' } });
  await foreign.arrayBuffer();
  assert.equal(foreign.headers.get('access-control-allow-origin'), null);
  ok('CORS: another origin gets no Access-Control-Allow-Origin');

  const plainHttp = await fetch((await sign()).replace(/^https:/, 'http:'));
  await plainHttp.arrayBuffer();
  assert.equal(plainHttp.status, 403);
  ok('a valid signed URL over plain HTTP is refused (403, HTTPS-only policy)');

  const shortLived = await sign({ expiresIn: 1 });
  await new Promise((resolve) => setTimeout(resolve, 2500));
  const late = await fetch(shortLived);
  await late.arrayBuffer();
  assert.equal(late.status, 403);
  ok('an expired signed URL is refused (403)');

  await storage.delete(key);
  uploaded = false;
  assert.equal(await storage.getMetadata(key), null);
  await storage.delete(key); // idempotent
  ok('delete → getMetadata is null (404, not 403); deleting again is fine');

  console.log('✔ live S3 check passed; nothing left in the bucket');
} finally {
  if (uploaded) await storage.delete(key).catch(() => {});
  await fs.rm(tmpDir, { recursive: true, force: true });
}
