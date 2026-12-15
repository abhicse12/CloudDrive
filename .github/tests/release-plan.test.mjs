// What a deploy run decides to do, checked against a real (temporary) git repository.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { after, test } from 'node:test';
import {
  API_FILES,
  checkTag,
  createGit,
  describePlan,
  makePlan,
} from '../scripts/release-plan.mjs';

const repo = mkdtempSync(path.join(tmpdir(), 'release-plan-'));
after(() => rmSync(repo, { recursive: true, force: true }));

const run = (...args) =>
  execFileSync(
    'git',
    ['-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'commit.gpgsign=false', ...args],
    { cwd: repo, encoding: 'utf8', stdio: 'pipe' },
  ).trim();
const commit = (...files) => {
  for (const file of files) {
    mkdirSync(path.dirname(path.join(repo, file)), { recursive: true });
    writeFileSync(path.join(repo, file), String(Math.random()));
  }
  run('add', '.');
  run('commit', '-q', '-m', files.join(' '));
  return run('rev-parse', 'HEAD').slice(0, 7);
};

run('init', '-q', '-b', 'main');
const first = commit('server/src/app.js', 'client/src/App.jsx');
const docs = commit('docs/x.md', 'infra/live/x.tf', 'README.md');
const tests = commit('server/tests/x.test.js', 'client/src/App.test.jsx');
const web = commit('client/src/App.jsx');
const api = commit('server/src/app.js');
const migration = commit('server/prisma/migrations/1/migration.sql');
const lockfile = commit('package-lock.json');
run('switch', '-q', '-c', 'side', first);
const side = commit('server/src/side.js');
run('switch', '-q', 'main');

const git = createGit(repo);
const plan = (options) => makePlan({ git, ...options });
const parts = ({ api, migrate, web, needed }) => ({ api, migrate, web, needed });
const push = (to, image, webVersion = image) =>
  parts(plan({ commit: to, live: { image, web: webVersion } }));

test('only the changed part is deployed', () => {
  const nothing = { api: false, migrate: false, web: false, needed: false };
  assert.deepEqual(push(docs, first), nothing);
  assert.deepEqual(push(tests, first), nothing);
  assert.deepEqual(push(first, first), nothing);
  assert.deepEqual(push(web, tests), { ...nothing, web: true, needed: true });
  assert.deepEqual(push(api, web), { ...nothing, api: true, needed: true });
  assert.deepEqual(push(migration, api), { ...nothing, api: true, migrate: true, needed: true });
  assert.deepEqual(push(lockfile, migration), {
    api: true,
    migrate: false,
    web: true,
    needed: true,
  });
});

test('it compares with the live versions, not with the previous commit', () => {
  // The API deploy of `api` was rejected; a later commit still brings it (and its migration).
  assert.deepEqual(push(migration, web), { api: true, migrate: true, web: false, needed: true });
  // Each part has its own live version.
  assert.deepEqual(push(api, api, tests), { api: false, migrate: false, web: true, needed: true });
});

test('a live commit that git does not know counts as changed', () => {
  assert.deepEqual(push(docs, '0123456'), { api: true, migrate: true, web: true, needed: true });
});

test('a push run never goes back to an older commit', () => {
  assert.throws(() => push(web, api), /older than the live version/);
  assert.throws(() => push(web, web, api), /older than the live version/);
});

const rollback = (rollbackTag, image, from = lockfile) =>
  plan({ commit: from, rollbackTag, live: { image, web: lockfile }, oldestRollback: tests });

test('a rollback changes the API only, without migrations', () => {
  const result = rollback(web, api);
  assert.deepEqual(parts(result), { api: true, migrate: false, web: false, needed: true });
  assert.equal(result.tag, web);
  assert.equal(result.rollback, true);
  assert.equal(result.notes.length, 1);
  assert.match(result.notes[0], /Revert it there/);
  // After a migration: they stay, and the plan says so.
  const older = rollback(api, lockfile);
  assert.equal(older.migrate, false);
  assert.match(older.notes[0], /keeps the newer migrations/);
});

test('back to the API code that main holds: no "revert it" note', () => {
  // main is at `lockfile`: back to exactly that code, nothing to revert.
  assert.deepEqual(rollback(lockfile, web).notes, []);
  // `migration` misses the lockfile change, which goes into the image.
  assert.match(rollback(migration, lockfile).notes.join(), /other API code than/);
});

test('rolling back to the "live" tag is possible (its successor failed the last check)', () => {
  assert.equal(rollback(api, api).needed, true);
});

test('a "rollback" to something newer brings its migrations', () => {
  assert.equal(rollback(migration, web).migrate, true);
});

test('rollback tags: the format is checked before anything else', () => {
  const bad = ['e43bb5', 'e43bb555', 'E43BB55', 'latest', 'e43bb5;', '--help1', ' e43bb55'];
  for (const tag of [...bad, 'e43bb55\n', '$(id)aa', '../../a', '']) {
    assert.throws(() => checkTag(tag), /exactly 7 characters/, tag);
  }
  const noGit = new Proxy({}, { get: () => assert.fail('git was used') });
  for (const rollbackTag of bad) {
    const live = { image: api, web };
    assert.throws(() => makePlan({ commit: api, rollbackTag, live, git: noGit }), /exactly 7/);
  }
});

test('rollback tags must be commits of main', () => {
  assert.throws(() => rollback('0123456', api), /not a commit of the main branch/);
  assert.throws(() => rollback(side, api), /not a commit of the main branch/);
});

test('rollback tags must not be older than what the hourly jobs need', () => {
  assert.throws(() => rollback(docs, api), /too old/);
  assert.equal(rollback(tests, api).tag, tests);
});

test('the plan shown before Approve', () => {
  const live = { image: web, web: first };
  const text = describePlan(plan({ commit: migration, live }), live);
  assert.ok(text.includes(`| API + hourly jobs | \`${web}\` → \`${migration}\` |`));
  assert.match(text, /run before the new API/);
  assert.match(describePlan({ needed: false }, live), /Nothing to deploy/);
});

test('API_FILES lists exactly what Docker may copy into the images', () => {
  const source = readFileSync(new URL('../../.dockerignore', import.meta.url), 'utf8');
  const allowed = [...source.matchAll(/^!(.+?)\/?$/gm)].map((match) => match[1]);
  const notCopied = ['.dockerignore', 'server/Dockerfile']; // used by the build itself
  assert.deepEqual(API_FILES.filter((file) => !notCopied.includes(file)).sort(), allowed.sort());
});
