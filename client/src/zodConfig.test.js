// Our CSP has no 'unsafe-eval' (infra/live/cloudfront.tf), so no code may turn a string
// into JavaScript. Zod does that (new Function) unless it is configured as jitless.
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, expect, test } from 'vitest';

// Wrap the global Function constructor to record every call, `Function('')` and
// `new Function(...)` alike. Installed before Zod is imported, so its probe goes through it.
const RealFunction = globalThis.Function;
const calls = [];

beforeAll(() => {
  globalThis.Function = new Proxy(RealFunction, {
    apply(target, thisArg, args) {
      calls.push(args);
      return Reflect.apply(target, thisArg, args);
    },
    construct(target, args, newTarget) {
      calls.push(args);
      return Reflect.construct(target, args, newTarget);
    },
  });
});

afterAll(() => {
  globalThis.Function = RealFunction;
});

test('Zod never evaluates strings as code (the CSP has no unsafe-eval)', async () => {
  await import('./zodConfig.js');
  const auth = await import('./features/auth/schemas.js');
  const files = await import('./features/files/schemas.js');
  const admin = await import('./features/admin/schemas.js');

  // Object schemas are what Zod would JIT-compile; parse each one (valid and invalid).
  const cases = [
    [auth.loginSchema, { email: 'a@example.com', password: 'x' }],
    [auth.registerSchema, { name: 'A', email: 'a@example.com', password: 'long-enough-1' }],
    [auth.forgotPasswordSchema, { email: 'a@example.com' }],
    [auth.resetPasswordSchema, { newPassword: 'long-enough-1' }],
    [auth.profileSchema, { name: 'A' }],
    [auth.changePasswordSchema, { currentPassword: 'old-password', newPassword: 'new-password' }],
    [files.nameFormSchema, { name: 'report.pdf' }],
    [admin.editUserSchema, { storageLimitGb: 5 }],
  ];
  for (const [schema, valid] of cases) {
    expect(schema.safeParse(valid).success).toBe(true);
    expect(schema.safeParse({}).success).toBe(false);
  }

  expect(calls).toEqual([]);
});

test('main.jsx imports the Zod config before anything else', () => {
  const main = readFileSync(path.join(import.meta.dirname, 'main.jsx'), 'utf8');
  const firstImport = main.match(/^import .*$/m)?.[0];
  expect(firstImport).toBe("import './zodConfig.js';");
});
