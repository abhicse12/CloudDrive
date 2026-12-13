/**
 * Entry point of the scheduled jobs task: `node src/run-jobs.js` runs the shared cleanup
 * jobs once and exits. On AWS, EventBridge Scheduler starts it as its own ECS task, from
 * the same image as the API.
 */
import { logger } from './config/logger.js';
import { prisma } from './config/prisma.js';
import { runOnce } from './jobs/runOnce.js';

const DISCONNECT_TIMEOUT_MS = 5_000;

// Node is PID 1 in the container and would ignore SIGTERM without a handler. Stopping at
// any point is safe: the jobs are idempotent and the next run picks up what's left.
for (const signal of ['SIGTERM', 'SIGINT']) {
  process.on(signal, () => {
    logger.warn({ signal }, 'Jobs run interrupted');
    process.exit(1);
  });
}

const exitCode = await runOnce();

// After a timeout a query may still be hanging: don't wait for it forever.
setTimeout(() => process.exit(1), DISCONNECT_TIMEOUT_MS).unref();
await prisma.$disconnect();
process.exit(exitCode);
