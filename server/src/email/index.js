import { env } from '../config/env.js';
import { logger } from '../config/logger.js';

// Picks the email provider from configuration. The rest of the app imports only this.
// Each provider is imported only when chosen, so local development and the tests never
// load the AWS SDK.
async function createEmailProvider() {
  switch (env.EMAIL_PROVIDER) {
    case 'console': {
      const { ConsoleEmailProvider } = await import('./ConsoleEmailProvider.js');
      return new ConsoleEmailProvider(logger);
    }
    case 'ses': {
      const { SesEmailProvider } = await import('./SesEmailProvider.js');
      return new SesEmailProvider({ from: env.EMAIL_FROM, region: env.AWS_REGION });
    }
  }
}

export const emailProvider = await createEmailProvider();
