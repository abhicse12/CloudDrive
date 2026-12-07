// Runs the CloudFront Function's code in Node (npm run test:infra).
// CloudFront Functions are plain scripts with a global `handler`, not modules, so the file
// is evaluated in a fresh VM context.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const code = readFileSync(new URL('./spa-routing.js', import.meta.url), 'utf8');
const context = vm.createContext({});
vm.runInContext(code, context);

const route = (uri) =>
  context.handler({ request: { uri, method: 'GET', querystring: {}, headers: {} } }).uri;

test('app routes are served by index.html', () => {
  for (const uri of [
    '/',
    '/files',
    '/files/4f9c2b1e-0d1a-4c6b-9f1e-2a7d8e3c5b10',
    '/trash',
    '/s/AbC_dEf-123',
    '/settings/',
  ]) {
    assert.equal(route(uri), '/index.html', uri);
  }
});

test('real files pass through unchanged', () => {
  for (const uri of [
    '/assets/index-DcLmsIY8.js',
    '/assets/index-vV_6HE_o.css',
    '/favicon.svg',
    '/index.html',
  ]) {
    assert.equal(route(uri), uri);
  }
});

test('keeps the rest of the request intact', () => {
  const request = {
    uri: '/trash',
    method: 'GET',
    querystring: { a: { value: '1' } },
    headers: { x: { value: 'y' } },
  };
  const out = context.handler({ request });
  assert.deepEqual(out.querystring, request.querystring);
  assert.deepEqual(out.headers, request.headers);
});
