// Zod settings for the whole app. Imported FIRST in main.jsx, before any schema is used.
//
// jitless: Zod can compile object schemas into fast parsers with `new Function`, which our
// Content-Security-Policy forbids (no 'unsafe-eval', infra/live/cloudfront.tf). Without
// this, Zod still works under the CSP (it falls back after a failed probe), but the probe
// itself makes the browser report a CSP violation. jitless skips the probe and the JIT.
// Tested by zodConfig.test.js.
import { z } from 'zod';

z.config({ jitless: true });
