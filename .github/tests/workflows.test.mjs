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
  for (const { file, text } of workflows) {
    assert.equal(text.match(/NODE_VERSION: (\S+)/)[1], production, file);
  }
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

// The same for a workflow with AWS access (its name and job must be on the allowed list).
const GOOD_AWS = `name: Sample deploy
on:
  push:
    branches: [main]

permissions:
  contents: read

concurrency:
  group: deploy
  cancel-in-progress: false

jobs:
  deploy:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    environment:
      name: production
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: aws-actions/configure-aws-credentials@${SHA}
        with:
          role-to-assume: arn:aws:iam::1:role/gha-deploy
      - run: node deploy.mjs
`;

// Each entry: [text, replacement], tried on the first sample that contains the text.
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
  'no GitHub secrets: there are no keys to store': [
    ['run: npm ci', 'run: npm ci\n        env:\n          KEY: ${{ secrets.AWS_KEY }}'],
    ['run: npm ci', 'uses: ./x.yml\n        secrets: inherit'],
  ],
  'workflows with AWS access never run for pull requests': [
    ['  push:\n    branches: [main]', '  pull_request:'],
  ],
  'workflows with AWS access run one at a time and are never cancelled': [
    ['cancel-in-progress: false', 'cancel-in-progress: true'],
    ['concurrency:\n  group: deploy\n  cancel-in-progress: false\n', ''],
  ],
  'jobs with AWS access never run npm packages': [
    ['run: node deploy.mjs', 'run: npm ci && node deploy.mjs'],
    ['run: node deploy.mjs', 'run: npx something'],
  ],
  'only the approved environment gets the deploy role': [
    ['    environment:\n      name: production\n', ''],
    ['name: production', 'name: testing'],
  ],
};

const SAMPLES = [
  ['sample.yml', GOOD],
  ['deploy.yml', GOOD_AWS],
];

test('the good samples pass every rule', () => {
  for (const sample of SAMPLES) {
    for (const rule of Object.values(RULES)) rule(parse(...sample));
  }
});

for (const [name, rule] of Object.entries(RULES)) {
  test(`rejects a break of: ${name}`, () => {
    assert.ok(BREAKS[name]?.length > 0, 'every rule needs a sample that breaks it');
    for (const [from, to] of BREAKS[name]) {
      const [file, good] = SAMPLES.find(([, text]) => text.includes(from));
      const bad = parse(file, good.replace(from, to));
      assert.throws(() => rule(bad), assert.AssertionError, `not caught: ${to}`);
    }
  });
}

test('an AWS job is only allowed under its listed name', () => {
  const rule = RULES['only the listed jobs get more permissions, and only id-token'];
  assert.throws(() => rule(parse('other.yml', GOOD_AWS)), assert.AssertionError);
});
