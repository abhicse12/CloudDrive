import { Router } from 'express';
import { env } from '../config/env.js';
import { prisma } from '../config/prisma.js';
import { storage } from '../storage/index.js';
import { AppError } from '../utils/AppError.js';

export const healthRouter = Router();

// Liveness: "is the process up?" Deliberately checks nothing else, so a database
// outage doesn't make the load balancer think the app itself needs restarting.
healthRouter.get('/', (_req, res) => {
  res.json({
    success: true,
    data: {
      status: 'ok',
      version: env.APP_VERSION, // which commit is live (the deploy checks it too)
      uptimeSeconds: Math.round(process.uptime()),
      timestamp: new Date().toISOString(),
    },
  });
});

// Readiness: "can this instance serve real traffic right now?" An AWS ALB stops routing
// requests to an instance whose readiness check fails, until it passes again.
healthRouter.get('/ready', async (req, res) => {
  const [database, fileStorage] = await Promise.all([
    checkDatabase(req.log),
    checkStorage(req.log),
  ]);
  const checks = { database, storage: fileStorage };
  const ready = Object.values(checks).every((check) => check.status === 'ok');

  if (!ready) {
    throw new AppError(503, 'SERVICE_UNAVAILABLE', 'Service is not ready.', { checks });
  }

  res.json({ success: true, data: { status: 'ready', checks } });
});

async function checkDatabase(log) {
  const startedAt = performance.now();
  try {
    await prisma.$queryRaw`SELECT 1`;
    return { status: 'ok', latencyMs: Math.round(performance.now() - startedAt) };
  } catch (err) {
    // Details go to the logs only; the public response just says "error".
    log.error({ err }, 'Readiness check: database unreachable');
    return { status: 'error' };
  }
}

async function checkStorage(log) {
  try {
    await storage.checkHealth();
    return { status: 'ok' };
  } catch (err) {
    log.error({ err }, 'Readiness check: file storage unavailable');
    return { status: 'error' };
  }
}
