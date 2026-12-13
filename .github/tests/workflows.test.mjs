// Checks every workflow against workflow-rules.mjs (npm run test:infra), and checks the
// rules themselves: each one must reject a workflow that breaks it.
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { test } from 'node:test';
import { parse, RULES } from './workflow-rules.mjs';

const DIR = new URL('../workflows/', import.meta.url);
const workflows = readdirSync(DIR)
  .filter((file) => /\.ya?ml$/.test(file))
  .map((file) => parse(file, readFileSync(new URL(file, DIR), 'utf8')));

for (const [name, rule] of Object.entries(RULES)) {
  test(name, () => {
    assert.ok(workflows.length > 0);
    workflows.forEach(rule);
  });
}

test('CI: "CI passed" waits for every job, and Node matches production', () => {
  const ci = workflows.find(({ file }) => file === 'ci.yml');
  const needs = ci.jobs['ci-ok'].match(/needs: \[(.*)\]/)[1].split(', ');
  const others = Object.keys(ci.jobs).filter((name) => name !== 'ci-ok');
  assert.deepEqual(needs.sort(), others.sort());

  const dockerfile = readFileSync(new URL('../../server/Dockerfile', import.meta.url), 'utf8');
  const [, production] = dockerfile.match(/^ARG NODE_VERSION=(\S+)$/m);
  assert.equal(ci.text.match(/NODE_VERSION: (\S+)/)[1], production);
});

// ─── the rules reject bad workflows ──────────────────────────────────────────
// A made-up workflow that follows every rule, and one change that breaks each of them.
const SHA = '0123456789abcdef0123456789abcdef01234567';
const GOOD = `name: Sample
on:
  pull_request:

permissions:
  contents: read

jobs:
  check:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - uses: actions/checkout@${SHA}
        with:
          persist-credentials: false
      - run: npm ci
      - name: Several lines
        run: |
          echo one
          echo two
`;

const BREAKS = {
  'pull_request_target and workflow_run are never used': [
    ['  pull_request:', '  pull_request_target:'],
  ],
  'the default token can only read the code': [
    ['contents: read', 'contents: write'],
    ['  contents: read\n', '  contents: read\n  packages: read\n'],
    ['permissions:\n  contents: read\n', ''],
  ],
  'only the listed jobs get more permissions, and only id-token': [
    ['    steps:', '    permissions:\n      id-token: write\n    steps:'],
    ['    steps:', '    permissions: write-all\n    steps:'],
  ],
  'every action is pinned to a full commit SHA': [[`@${SHA}`, '@v7']],
  'every job has a time limit': [['    timeout-minutes: 5\n', '']],
  'checkouts leave no token behind in .git/config': [
    ['persist-credentials: false', 'persist-credentials: true'],
  ],
  'expressions are never pasted into a shell script': [
    ['run: npm ci', 'run: echo ${{ github.head_ref }}'],
    ['echo two', 'echo ${{ github.event.pull_request.title }}'],
  ],
};

test('a good sample passes every rule', () => {
  for (const rule of Object.values(RULES)) rule(parse('sample.yml', GOOD));
});

for (const [name, rule] of Object.entries(RULES)) {
  test(`rejects a break of: ${name}`, () => {
    assert.ok(BREAKS[name]?.length > 0, 'every rule needs a sample that breaks it');
    for (const [from, to] of BREAKS[name]) {
      assert.ok(GOOD.includes(from));
      const bad = parse('sample.yml', GOOD.replace(from, to));
      assert.throws(() => rule(bad), assert.AssertionError, `not caught: ${to}`);
    }
  });
}
