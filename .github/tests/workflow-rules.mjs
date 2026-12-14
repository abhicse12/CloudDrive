// Security rules for the GitHub Actions workflows, used by workflows.test.mjs. The
// repository is public, so a small mistake in a workflow could hand a stranger our AWS
// access.
//
// Workflows are read as text, without a YAML library: Prettier (checked in CI) guarantees
// the two-space indentation this relies on.
import assert from 'node:assert/strict';

// Jobs that may ask GitHub for an identity token (and with it, an AWS role), as
// "file/job". Everything else must not be able to.
const MAY_USE_OIDC = ['deploy.yml/build', 'deploy.yml/deploy'];

const usesOidc = (text) => /id-token:\s*write\b/.test(text);

/** One workflow: its text without comments, the part before `jobs:`, and each job's text. */
export function parse(file, source) {
  const text = source.replace(/(^|\s)#.*$/gm, '');
  const [head, body] = text.split(/^jobs:\s*$/m);
  assert.ok(body, `${file}: no jobs found`);
  const jobs = {};
  for (const part of body.split(/^(?= {2}[\w-]+:\s*$)/m)) {
    const name = part.match(/^ {2}([\w-]+):/)?.[1];
    if (name) jobs[name] = part;
  }
  assert.ok(Object.keys(jobs).length > 0, `${file}: no jobs found`);
  return { file, text, head, jobs };
}

/** Each rule throws if the workflow breaks it. */
export const RULES = {
  'pull_request_target and workflow_run are never used'({ file, text }) {
    // Both run with our permissions while handling something a stranger can control.
    assert.doesNotMatch(text, /pull_request_target|workflow_run/, file);
  },

  'the default token can only read the code'({ file, head }) {
    assert.match(head, /^permissions:\n {2}contents: read\n(?! )/m, file);
  },

  'only the listed jobs get more permissions, and only id-token'({ file, text, jobs }) {
    assert.doesNotMatch(text, /write-all|read-all/, file);
    for (const [name, job] of Object.entries(jobs)) {
      const writes = [...job.matchAll(/([\w-]+):\s*write\b/g)].map((match) => match[1]);
      const allowed = MAY_USE_OIDC.includes(`${file}/${name}`) ? ['id-token'] : [];
      assert.deepEqual(writes, allowed, `${file}: job ${name}`);
    }
  },

  'every action is pinned to a full commit SHA'({ file, text }) {
    for (const [, action] of text.matchAll(/\buses:\s*(\S+)/g)) {
      if (action.startsWith('./')) continue; // our own files, from the same commit
      assert.match(action, /@[0-9a-f]{40}$/, `${file}: ${action}`);
    }
  },

  'every job has a time limit'({ file, jobs }) {
    for (const [name, job] of Object.entries(jobs)) {
      if (/^ {4}uses: \.\//m.test(job)) continue; // calls another workflow: its jobs have limits
      assert.match(job, /^ {4}timeout-minutes: \d+$/m, `${file}: job ${name}`);
    }
  },

  'checkouts leave no token behind in .git/config'({ file, text }) {
    const checkouts = text.match(/uses: actions\/checkout@/g)?.length ?? 0;
    const safe = text.match(/persist-credentials: false/g)?.length ?? 0;
    assert.equal(safe, checkouts, file);
  },

  'expressions are never pasted into a shell script'({ file, text }) {
    // `run: echo ${{ github.event.pull_request.title }}` would execute a title like
    // "$(...)". Such values must go through `env:`.
    const scripts = text.matchAll(/^( *)(?:- )?run:(.*(?:\n(?:\1 {2,}.*|\s*))*)/gm);
    for (const [, , script] of scripts) assert.doesNotMatch(script, /\$\{\{/, file);
  },

  'no GitHub secrets: there are no keys to store'({ file, text }) {
    assert.doesNotMatch(text, /\bsecrets\b/, file);
  },

  'workflows with AWS access never run for pull requests'({ file, text, head }) {
    if (usesOidc(text)) assert.doesNotMatch(head, /pull_request/, file);
  },

  'workflows with AWS access run one at a time and are never cancelled'({ file, text, head }) {
    if (!usesOidc(text)) return;
    assert.match(head, /^concurrency:\n {2}group: \S+\n {2}cancel-in-progress: false$/m, file);
    assert.doesNotMatch(text, /cancel-in-progress: true/, file);
  },

  'jobs with AWS access never run npm packages'({ file, jobs }) {
    // A hijacked package could use the job's AWS login. (Inside `docker build` it can't.)
    for (const [name, job] of Object.entries(jobs)) {
      if (usesOidc(job)) assert.doesNotMatch(job, /\b(npm|npx|yarn|pnpm)\b/, `${file}: ${name}`);
    }
  },

  'only the approved environment gets the deploy role'({ file, jobs }) {
    for (const [name, job] of Object.entries(jobs)) {
      if (!job.includes('gha-deploy')) continue;
      assert.match(job, /^ {4}environment:\n {6}name: production$/m, `${file}: ${name}`);
    }
  },
};
