// Decides WHAT a deploy run does. No AWS here: the live versions and git come in as
// arguments, so every case is tested in .github/tests/release-plan.test.mjs.
import { execFileSync } from 'node:child_process';

// Everything that ends up in the two Docker images (must match .dockerignore; tested).
export const API_FILES = [
  '.dockerignore',
  'package.json',
  'package-lock.json',
  'client/package.json',
  'server/package.json',
  'server/prisma.config.js',
  'server/prisma',
  'server/src',
  'server/docker/extract-rds-ca.mjs',
  'server/Dockerfile',
];

// Everything that ends up in the web app's build.
export const WEB_FILES = [
  'package.json',
  'package-lock.json',
  'client',
  ':(exclude,glob)client/src/**/*.test.*',
  ':(exclude)client/src/test-utils',
];

// Older images have no src/run-jobs.js, so the hourly jobs task would fail with them.
const OLDEST_ROLLBACK = 'e43bb55';

const MIGRATIONS = ['server/prisma/migrations'];

/** An image tag: the first 7 characters of a commit. Throws on anything else. */
export function checkTag(tag) {
  if (!/^[0-9a-f]{7}$/.test(tag)) {
    throw new Error(
      'The image tag must be exactly 7 characters, 0-9 and a-f (a short commit, like e43bb55).',
    );
  }
  return tag;
}

export function createGit(cwd = process.cwd()) {
  // Exit code 0 = yes, 1 = no; anything else is a real error.
  const ask = (...args) => {
    try {
      execFileSync('git', args, { cwd, stdio: 'pipe' });
      return true;
    } catch (err) {
      if (err.status === 1) return false;
      throw new Error(`git ${args[0]}: ${err.stderr}`, { cause: err });
    }
  };
  return {
    knows: (commit) => ask('rev-parse', '--verify', '--quiet', `${commit}^{commit}`),
    /** Is `older` the same commit as `newer`, or part of its history? */
    contains: (newer, older) => ask('merge-base', '--is-ancestor', older, newer),
    changed: (from, to, paths) => !ask('diff', '--quiet', from, to, '--', ...paths),
  };
}

/**
 * @param commit       short commit of this run (the newest one on main)
 * @param rollbackTag  set = put this existing API image back; nothing else changes
 * @param live         { image, web }: the short commits that are live now
 */
export function makePlan({ commit, rollbackTag, live, git, oldestRollback = OLDEST_ROLLBACK }) {
  checkTag(commit);
  checkTag(live.image);
  checkTag(live.web);
  // Compares with what is LIVE, not with the previous commit: a deploy that was rejected or
  // failed is simply part of the next one.
  const changedSince = (from, to, paths) => !git.knows(from) || git.changed(from, to, paths);
  const notes = [];

  if (rollbackTag) {
    checkTag(rollbackTag);
    if (!git.knows(rollbackTag) || !git.contains(commit, rollbackTag)) {
      throw new Error(`${rollbackTag} is not a commit of the main branch.`);
    }
    if (!git.contains(rollbackTag, oldestRollback)) {
      throw new Error(
        `${rollbackTag} is too old: the hourly jobs need ${oldestRollback} or newer. Nothing was changed.`,
      );
    }
    const otherMigrations = changedSince(live.image, rollbackTag, MIGRATIONS);
    const goingBack = git.knows(live.image) && git.contains(live.image, rollbackTag);
    if (otherMigrations && goingBack) {
      notes.push(
        `The database keeps the newer migrations (they are never undone): make sure ${rollbackTag} works with them.`,
      );
    }
    // Only when main's API differs from the tag (not when going back to what main holds).
    if (git.changed(rollbackTag, commit, API_FILES)) {
      notes.push(
        `main has other API code than ${rollbackTag}. Revert it there, or the next deploy brings it back.`,
      );
    }
    // "Rolling back" to something newer than the live version may need its migrations.
    const migrate = otherMigrations && !goingBack;
    return {
      rollback: true,
      tag: rollbackTag,
      api: true,
      migrate,
      web: false,
      needed: true,
      notes,
    };
  }

  for (const version of [live.image, live.web]) {
    if (version !== commit && git.knows(version) && git.contains(version, commit)) {
      throw new Error(
        `${commit} is older than the live version ${version} (an old run started again?). ` +
          'To go back on purpose, run the workflow by hand with a rollback tag.',
      );
    }
  }
  const api = changedSince(live.image, commit, API_FILES);
  const migrate = api && changedSince(live.image, commit, MIGRATIONS);
  const web = changedSince(live.web, commit, WEB_FILES);
  return { rollback: false, tag: commit, api, migrate, web, needed: api || web, notes };
}

/** The plan as Markdown, shown on the run's page: read it before clicking Approve. */
export function describePlan(plan, live) {
  if (!plan.needed) return '### Nothing to deploy\n\nNeither the API nor the web app changed.\n';
  const row = (name, yes, from, to) =>
    `| ${name} | ${yes ? `\`${from}\` → \`${to}\`` : `stays \`${from}\``} |`;
  return [
    plan.rollback ? '### Rollback plan' : '### Deploy plan',
    '',
    '| Part | Change |',
    '| --- | --- |',
    row('API + hourly jobs', plan.api, live.image, plan.tag),
    `| Database migrations | ${plan.migrate ? '**run before the new API**' : 'none'} |`,
    row('Web app', plan.web, live.web, plan.tag),
    '',
    ...plan.notes.map((note) => `> **Note:** ${note}\n`),
  ].join('\n');
}
