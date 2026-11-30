import { env } from '../config/env.js';

// Picks the storage backend from configuration. The rest of the app imports only this.
// Each provider is imported only when chosen, so local development and the tests never
// load the AWS SDK.
async function createStorageProvider() {
  switch (env.STORAGE_DRIVER) {
    case 'local': {
      const { LocalStorageProvider } = await import('./LocalStorageProvider.js');
      return new LocalStorageProvider({
        root: env.STORAGE_LOCAL_ROOT,
        signingSecret: env.STORAGE_SIGNING_SECRET,
      });
    }
    case 's3': {
      const { S3StorageProvider } = await import('./S3StorageProvider.js');
      return new S3StorageProvider({ bucket: env.S3_BUCKET, region: env.AWS_REGION });
    }
  }
}

export const storage = await createStorageProvider();
