import { logger } from '../config/logger.js';
import { cleanupStaleUploads } from './cleanupStaleUploads.js';
import { cleanupTempFiles } from './cleanupTempFiles.js';
import { purgeAuthRecords } from './purgeAuthRecords.js';
import { purgeTrash } from './purgeTrash.js';

const MINUTE_MS = 60 * 1000;

/** Work on the shared database and file storage: it has to run only once, anywhere. */
export const SHARED_JOBS = { cleanupStaleUploads, purgeTrash, purgeAuthRecords };

/**
 * Work on this machine's own disk. Every API process must do it itself: on AWS each
 * container has a private temp folder that no other task can see.
 */
export const LOCAL_JOBS = { cleanupTempFiles };

/**
 * The jobs the API process runs on its timer. With JOBS_ENABLED=false (AWS) a separate
 * scheduled task runs the shared ones (src/run-jobs.js), so only the local ones are left.
 */
export function jobsForApi(jobsEnabled) {
  return jobsEnabled ? { ...SHARED_JOBS, ...LOCAL_JOBS } : LOCAL_JOBS;
}

/**
 * Runs the jobs one after the other. One failing job doesn't stop the others.
 * Returns the names of the jobs that failed, including those that finished but reported
 * items they couldn't process (`failed` in their result).
 */
export async function runJobs(jobs) {
  const failedJobs = [];
  for (const [name, job] of Object.entries(jobs)) {
    const started = Date.now();
    try {
      const result = await job();
      const ok = !(result?.failed > 0);
      if (!ok) failedJobs.push(name);
      logger[ok ? 'info' : 'error'](
        { job: name, result, ms: Date.now() - started },
        ok ? 'Job finished' : 'Job finished with failures',
      );
    } catch (err) {
      failedJobs.push(name);
      logger.error({ err, job: name }, 'Job failed');
    }
  }
  return failedJobs;
}

/**
 * Runs the jobs now and then, inside the API process (a simple in-process timer).
 * They're written to be safe if two processes run them at once (conditional updates,
 * idempotent deletes), but with several API servers that would be wasted work.
 */
export function startJobs({ jobs, intervalMs = 15 * MINUTE_MS, firstRunMs = MINUTE_MS }) {
  let current = null;

  function tick() {
    if (current) return; // previous run still going: skip rather than pile up
    current = runJobs(jobs).finally(() => {
      current = null;
    });
  }

  // unref: these timers alone don't keep the process alive (clean shutdown).
  const first = setTimeout(tick, firstRunMs).unref();
  const timer = setInterval(tick, intervalMs).unref();
  logger.info({ intervalMs, jobs: Object.keys(jobs) }, 'Background jobs scheduled');

  /** Stops the timers and waits for a run in progress to finish (graceful shutdown). */
  return async function stop() {
    clearTimeout(first);
    clearInterval(timer);
    await current;
  };
}
