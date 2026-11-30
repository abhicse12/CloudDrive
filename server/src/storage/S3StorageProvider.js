import { createReadStream } from 'node:fs';
import {
  DeleteObjectCommand,
  GetObjectCommand,
  HeadBucketCommand,
  HeadObjectCommand,
  S3Client,
} from '@aws-sdk/client-s3';
import { Upload } from '@aws-sdk/lib-storage';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';
import { contentDisposition } from '../utils/contentDisposition.js';
import { inlineContentType, isInlineSafe } from '../utils/fileTypes.js';
import { assertValidKey } from './keys.js';
import { StorageProvider } from './StorageProvider.js';

/**
 * Keeps files in a private S3 bucket.
 *
 * Credentials are NOT configured here: the AWS SDK's default chain finds them (the CLI
 * login on a laptop, the ECS task role in AWS). No access keys exist anywhere.
 *
 * Downloads use S3 pre-signed URLs: the browser fetches the bytes straight from S3, so
 * they never pass through the API. The response headers S3 sends (Content-Type,
 * Content-Disposition) are part of the signature, so nobody can change them.
 */
export class S3StorageProvider extends StorageProvider {
  /** `client` is for tests; normally one is created for the region. */
  constructor({ bucket, region, client }) {
    super();
    this.bucket = bucket;
    this.client = client ?? new S3Client({ region });
  }

  async upload({ key, sourcePath, contentType }) {
    // lib-storage streams the temp file in parts (multipart upload for big files), so a
    // 5 GB file never sits in memory. A failed upload aborts its parts, leaving nothing
    // half-written behind. Encryption at rest comes from the bucket's default (SSE-S3).
    const upload = new Upload({
      client: this.client,
      params: {
        Bucket: this.bucket,
        Key: assertValidKey(key),
        Body: createReadStream(sourcePath),
        ContentType: contentType,
      },
    });
    await upload.done();
  }

  async download(key) {
    const result = await this.client.send(
      new GetObjectCommand({ Bucket: this.bucket, Key: assertValidKey(key) }),
    );
    return result.Body; // a Node.js Readable stream
  }

  async delete(key) {
    // S3 deletes are idempotent already: deleting a missing key succeeds.
    await this.client.send(
      new DeleteObjectCommand({ Bucket: this.bucket, Key: assertValidKey(key) }),
    );
  }

  async getMetadata(key) {
    try {
      const head = await this.client.send(
        new HeadObjectCommand({ Bucket: this.bucket, Key: assertValidKey(key) }),
      );
      return { size: head.ContentLength, lastModified: head.LastModified };
    } catch (err) {
      // Only "not found" means missing. Anything else (AccessDenied, network) must
      // surface, not look like a deleted file. S3 only answers 404 (instead of 403)
      // for a missing key when the caller may list the bucket: the IAM policy grants
      // s3:ListBucket for exactly this reason.
      if (isNotFound(err)) return null;
      throw err;
    }
  }

  async checkHealth() {
    // Proves the bucket exists and our credentials can reach it.
    await this.client.send(new HeadBucketCommand({ Bucket: this.bucket }));
  }

  async getSignedUrl(key, { expiresIn, disposition, filename, contentType }) {
    // Defence in depth, same rule as the local route: only safe types display inline.
    // S3 can't add CSP or nosniff headers to a pre-signed response; what keeps inline
    // files harmless is that only safe types are inline, sent with a safe Content-Type,
    // from a different origin than the app (no cookies there).
    const inline = disposition === 'inline' && isInlineSafe(contentType);
    const command = new GetObjectCommand({
      Bucket: this.bucket,
      Key: assertValidKey(key),
      ResponseContentDisposition: contentDisposition(inline ? 'inline' : 'attachment', filename),
      ResponseContentType: inline
        ? inlineContentType(contentType)
        : contentType || 'application/octet-stream',
    });
    return getSignedUrl(this.client, command, { expiresIn });
  }
}

function isNotFound(err) {
  return (
    err?.name === 'NotFound' || err?.name === 'NoSuchKey' || err?.$metadata?.httpStatusCode === 404
  );
}
