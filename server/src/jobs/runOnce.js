import { logger } from '../config/logger.js';
import { runJobs, SHARED_JOBS } from './scheduler.js';

const TIMEOUT_MS = 10 * 60 * 1000;

/**
 * Runs the shared jobs once and returns the process exit code: 0 only if every job
 * succeeded within the time limit. A scheduled container that hangs would otherwise
 * keep costing money until someone noticed.
 *
 * The `event` field is a contract with CloudWatch: an alarm in infra/live counts
 * "jobs_run_succeeded" log lines and emails when they stop coming. Don't rename it alone.
 */
export async function runOnce({ jobs = SHARED_JOBS, timeoutMs = TIMEOUT_MS } = {}) {
  const started = Date.now();
  let timer;
  const timeout = new Promise((resolve) => {
    timer = setTimeout(resolve, timeoutMs, 'timeout');
  });

  const outcome = await Promise.race([runJobs(jobs), timeout]);
  clearTimeout(timer);
  const ms = Date.now() - started;

  if (outcome === 'timeout') {
    logger.error({ event: 'jobs_run_failed', ms }, 'Jobs run timed out');
    return 1;
  }
  if (outcome.length > 0) {
    logger.error({ event: 'jobs_run_failed', failedJobs: outcome, ms }, 'Jobs run failed');
    return 1;
  }
  logger.info({ event: 'jobs_run_succeeded', ms }, 'Jobs run succeeded');
  return 0;
}
