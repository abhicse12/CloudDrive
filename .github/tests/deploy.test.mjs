// The deploy steps, run against a pretend AWS that behaves like ours and can be broken.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import {
  blockedScripts,
  checkImages,
  deploy,
  pushImages,
  readLive,
  runAws,
  withImageTag,
} from '../scripts/deploy.mjs';

const OLD = 'aaaaaaa';
const NEW = 'bbbbbbb';
const REGISTRY = '111111111111.dkr.ecr.ap-south-1.amazonaws.com';
const PAGE = '<html><script>theme()</script><script type="module" src="/a.js"></script></html>';
const hashOf = (script) => `'sha256-${createHash('sha256').update(script).digest('base64')}'`;
const FULL = { rollback: false, tag: NEW, api: true, migrate: true, web: true };

/** `broken` changes one behaviour. `steps` records every call that changes something. */
function fakeAws(broken = {}) {
  const steps = [];
  const definitions = {};
  const define = (family, image, cpu = '256') => {
    const versions = (definitions[family] ??= []);
    const arn = `arn:task-definition/${family}:${versions.length + 1}`;
    versions.push({
      family,
      taskDefinitionArn: arn,
      revision: versions.length + 1,
      status: 'ACTIVE',
      cpu,
      containerDefinitions: [
        { name: 'x', image, environment: [{ name: 'EMAIL_FROM', value: 'me@x' }] },
      ],
    });
    return arn;
  };
  const find = (name) => {
    const [family, revision] = name.split('/').at(-1).split(':');
    return definitions[family].at(revision ? revision - 1 : -1);
  };
  const apiFamily = 'clouddrive-dev-api';
  let running = define(apiFamily, `${REGISTRY}/clouddrive-api:${OLD}`);
  define(apiFamily, `${REGISTRY}/clouddrive-api:broken0`, '1024'); // left over from a failed deploy
  define('clouddrive-dev-jobs', `${REGISTRY}/clouddrive-api:${OLD}`);
  define('clouddrive-dev-migrate', `${REGISTRY}/clouddrive-migrate:${OLD}`);
  let deployment = { taskDefinition: running, rolloutState: 'COMPLETED' };
  let polls = 0;
  const live = { 'image-tag': OLD, 'web-version': OLD };
  const uploaded = [];

  const answers = {
    'ssm get-parameters': () => ({
      Parameters: Object.entries(live).map(([name, Value]) => ({
        Name: `/clouddrive/dev/deployed/${name}`,
        Value,
      })),
    }),
    'ssm put-parameter': (arg) => {
      const name = arg('--name').split('/').at(-1);
      live[name] = arg('--value');
      steps.push(`save ${name}=${live[name]}`);
    },
    'ecr describe-images': (arg) => {
      if (broken.ecr) throw new Error(`aws ecr describe-images: ${broken.ecr}`);
      if (broken.missingImage === arg('--repository-name')) {
        throw new Error('aws ecr describe-images: (ImageNotFoundException)');
      }
      return {};
    },
    'ecs describe-task-definition': (arg) => ({
      taskDefinition: find(arg('--task-definition')),
      tags: [{ key: 'Project', value: 'clouddrive' }],
    }),
    'ecs register-task-definition': (arg) => {
      const input = JSON.parse(
        readFileSync(arg('--cli-input-json').replace('file://', ''), 'utf8'),
      );
      assert.equal(input.taskDefinitionArn, undefined);
      assert.equal(input.revision, undefined);
      assert.equal(input.cpu, '256'); // copied from the running version, not the failed one
      assert.deepEqual(input.tags, [{ key: 'Project', value: 'clouddrive' }]);
      const { image } = input.containerDefinitions[0];
      steps.push(`register ${input.family} ${image.split('/').at(-1)}`);
      return { taskDefinition: { taskDefinitionArn: define(input.family, image) } };
    },
    'ecs describe-services': () => {
      if (deployment.rolloutState === 'IN_PROGRESS' && ++polls > 2) {
        if (broken.unhealthy) {
          deployment = { taskDefinition: running, rolloutState: 'COMPLETED' }; // rolled back
        } else {
          running = deployment.taskDefinition;
          deployment.rolloutState = 'COMPLETED';
        }
      }
      // Right after the update, AWS may still answer with the old state.
      const stale = deployment.rolloutState === 'IN_PROGRESS' && polls === 1;
      const current = stale ? { taskDefinition: running, rolloutState: 'COMPLETED' } : deployment;
      return {
        services: [
          {
            taskDefinition: current.taskDefinition,
            deployments: [{ ...current }],
            networkConfiguration: {
              awsvpcConfiguration: { subnets: ['s'], securityGroups: ['g'] },
            },
          },
        ],
      };
    },
    'ecs update-service': (arg) => {
      deployment = { taskDefinition: arg('--task-definition'), rolloutState: 'IN_PROGRESS' };
      steps.push('update api');
    },
    'ecs run-task': (arg) => {
      assert.deepEqual(JSON.parse(arg('--network-configuration')).awsvpcConfiguration.subnets, [
        's',
      ]);
      const { family, containerDefinitions } = find(arg('--task-definition'));
      steps.push(`run ${family} ${containerDefinitions[0].image.split('/').at(-1)}`);
      if (broken.noCapacity) return { tasks: [], failures: [{ reason: 'RESOURCE:CPU' }] };
      return { tasks: [{ taskArn: 'task/1' }] };
    },
    'ecs describe-tasks': () => {
      if (broken.migrationHangs) return { tasks: [{ lastStatus: 'RUNNING' }] };
      const exitCode = 'migrationExit' in broken ? broken.migrationExit : 0;
      return { tasks: [{ lastStatus: 'STOPPED', containers: [{ exitCode }] }] };
    },
    's3 sync': (arg, args) => {
      uploaded.push(args);
      steps.push(`upload ${args[3].replace('s3://', '')}`);
    },
    'cloudfront create-invalidation': () => {
      steps.push('invalidate');
      return { Invalidation: { Id: 'I1' } };
    },
    'cloudfront get-invalidation': () => ({ Invalidation: { Status: 'Completed' } }),
  };
  const aws = (args) => {
    const answer = answers[`${args[0]} ${args[1]}`] ?? assert.fail(`unexpected: ${args.join(' ')}`);
    return answer((name) => args[args.indexOf(name) + 1], args) ?? null;
  };

  const get = async (url) => {
    const page = (body, headers = {}) => ({ status: 200, headers, body });
    if (url.endsWith('/api/health/ready')) return { ...page(''), status: broken.ready ?? 200 };
    if (url.endsWith('/api/health')) {
      const real = find(running).containerDefinitions[0].image.split(':').at(-1);
      const version = 'version' in broken ? broken.version : real;
      return page(JSON.stringify({ data: { status: 'ok', version } }));
    }
    const allowed = broken.csp ? 'something-else' : hashOf('theme()');
    const body = broken.oldPage ? 'old page' : PAGE;
    return page(body, { 'content-security-policy': `script-src 'self' ${allowed}` });
  };
  const tools = {
    aws,
    get,
    sleep: async () => {},
    log: () => {},
    readPage: () => PAGE,
    dist: 'dist',
  };
  return { tools, aws, steps, live, uploaded };
}

const deployWith = async (plan, broken) => {
  const fake = fakeAws(broken);
  const error = await deploy({ plan, account: '1', ...fake.tools }).then(
    () => null,
    (err) => err,
  );
  return { ...fake, error };
};

test('a full deploy does everything in the right order', async () => {
  const { steps, error, uploaded } = await deployWith(FULL);
  assert.equal(error, null);
  assert.deepEqual(steps, [
    `register clouddrive-dev-migrate clouddrive-migrate:${NEW}`,
    `run clouddrive-dev-migrate clouddrive-migrate:${NEW}`,
    `register clouddrive-dev-api clouddrive-api:${NEW}`,
    'update api',
    `register clouddrive-dev-jobs clouddrive-api:${NEW}`,
    `save image-tag=${NEW}`,
    'upload clouddrive-spa-dev-1/assets',
    'upload clouddrive-spa-dev-1',
    'invalidate',
    `save web-version=${NEW}`,
  ]);
  // Old hashed files must survive for open tabs.
  assert.ok(!uploaded[0].includes('--delete'));
  assert.equal(uploaded[1][uploaded[1].indexOf('--exclude') + 1], 'assets/*');
});

test('API only, without migrations: they do not run, but stay at the same version', async () => {
  const { steps, error } = await deployWith({ ...FULL, migrate: false, web: false });
  assert.equal(error, null);
  assert.ok(!steps.some((step) => step.startsWith('run') || step.startsWith('upload')));
  assert.ok(steps.includes(`register clouddrive-dev-migrate clouddrive-migrate:${NEW}`));
});

test('web app only: the API is left alone', async () => {
  const { steps, error } = await deployWith({ ...FULL, api: false, migrate: false });
  assert.equal(error, null);
  assert.ok(!steps.some((step) => /register|run|update|image-tag/.test(step)));
});

// [what is broken, expected error, the only steps that may have happened]
const migrated = [
  `register clouddrive-dev-migrate clouddrive-migrate:${NEW}`,
  `run clouddrive-dev-migrate clouddrive-migrate:${NEW}`,
];
const apiReplaced = [
  ...migrated,
  `register clouddrive-dev-api clouddrive-api:${NEW}`,
  'update api',
];
const FAILURES = {
  'an image is missing': [{ missingImage: 'clouddrive-migrate' }, /No image with tag/, []],
  'ECR cannot be asked': [{ ecr: '(AccessDeniedException)' }, /AccessDenied/, []],
  'the CSP would block the new page': [{ csp: true }, /terraform apply/, []],
  'the migration task cannot start': [{ noCapacity: true }, /RESOURCE:CPU/, migrated],
  'the migration fails': [{ migrationExit: 1 }, /exit code 1.*API was not touched/, migrated],
  'the migration never ran': [{ migrationExit: undefined }, /never started/, migrated],
  'the migration hangs': [{ migrationHangs: true }, /Gave up waiting for the migration/, migrated],
  'the new API is unhealthy': [{ unhealthy: true }, /keeps the old one/, apiReplaced],
  'the app is not ready': [{ ready: 503 }, /HTTP 503.*IS live: roll back/, apiReplaced],
  'another version answers': [{ version: OLD }, /running version is aaaaaaa/, apiReplaced],
  'no version is reported': [{ version: undefined }, /version is undefined/, apiReplaced],
};
for (const [name, [broken, message, expected]] of Object.entries(FAILURES)) {
  test(`stops when ${name}`, async () => {
    const { error, steps, live } = await deployWith(FULL, broken);
    assert.match(String(error), message);
    assert.deepEqual(steps, expected);
    assert.deepEqual(live, { 'image-tag': OLD, 'web-version': OLD }); // nothing marked as live
  });
}

test('a web app that does not arrive is not saved as live; the API stays saved', async () => {
  const { error, live } = await deployWith(FULL, { oldPage: true });
  assert.match(String(error), /CloudFront to serve the new app/);
  assert.deepEqual(live, { 'image-tag': NEW, 'web-version': OLD });
});

test('a rollback accepts an old image without a version, but not a wrong version', async () => {
  const plan = { rollback: true, tag: 'ccccccc', api: true, migrate: false, web: false };
  assert.equal((await deployWith(plan, { version: undefined })).error, null);
  assert.match(String((await deployWith(plan, { version: NEW })).error), /running version is/);
});

test('rollback: a tag that is not in ECR changes nothing', async () => {
  const { aws, steps } = fakeAws({ missingImage: 'clouddrive-api' });
  assert.throws(
    () => checkImages(aws, 'ccccccc'),
    /No image with tag ccccccc.*Nothing was changed/,
  );
  assert.deepEqual(steps, []);
  // A wrongly written tag is never even sent to AWS.
  const noAws = () => assert.fail('AWS was called');
  assert.throws(() => checkImages(noAws, 'latest'), /exactly 7 characters/);
});

test('a new task definition differs only in the image tag', () => {
  const source = {
    family: 'f',
    cpu: '256',
    revision: 4,
    registeredBy: 'someone',
    containerDefinitions: [
      { name: 'api', image: `${REGISTRY}/clouddrive-api:${OLD}`, user: 'node' },
    ],
  };
  assert.deepEqual(withImageTag({ taskDefinition: source, tags: [] }, NEW), {
    family: 'f',
    cpu: '256',
    containerDefinitions: [
      { name: 'api', image: `${REGISTRY}/clouddrive-api:${NEW}`, user: 'node' },
    ],
  });
  source.containerDefinitions[0].image = 'docker.io/stranger/clouddrive-api:1';
  assert.throws(() => withImageTag({ taskDefinition: source }, NEW), /Unexpected image/);
});

test('AWS errors never show the arguments', () => {
  const fail = (stderr) => () => {
    throw Object.assign(new Error('Command failed: aws ecs x me@example.com'), { stderr });
  };
  for (const stderr of ['(AccessDenied)', '']) {
    assert.throws(
      () => runAws(['ecs', 'x', 'me@example.com'], fail(stderr)),
      (err) => /^aws ecs x: /.test(err.message) && !err.stack.includes('me@example') && !err.cause,
    );
  }
});

test('live versions: a missing parameter is an error, not "nothing is live"', () => {
  assert.deepEqual(readLive(fakeAws().aws), { image: OLD, web: OLD });
  assert.throws(() => readLive(() => ({ Parameters: [] })), /image-tag not found/);
});

test('the real page: its inline script is found and compared with the CSP', () => {
  const html = readFileSync(new URL('../../client/index.html', import.meta.url), 'utf8');
  const [script] = html.match(/(?<=<script>)[\s\S]*?(?=<\/script>)/);
  assert.deepEqual(blockedScripts(html, `script-src ${hashOf(script)}`), []);
  assert.equal(
    blockedScripts(html.replace('dark', 'light'), `script-src ${hashOf(script)}`).length,
    1,
  );
});

// ─── images ──────────────────────────────────────────────────────────────────
async function push(existing) {
  const calls = [];
  const aws = ([, command, ...args]) => {
    if (command === 'describe-images') {
      if (existing.includes(args[1])) return {};
      throw new Error('(ImageNotFoundException)');
    }
    if (command === 'get-authorization-token') {
      const authorizationToken = Buffer.from('AWS:secret').toString('base64');
      return { authorizationData: [{ authorizationToken }] };
    }
    return {
      imageScanStatus: { status: 'COMPLETE' },
      imageScanFindings: { findingSeverityCounts: { HIGH: 2 } },
    };
  };
  const docker = (args, input) => calls.push({ args: args.join(' '), input });
  const options = { sleep: async () => {}, log: () => {}, tag: NEW, account: '1' };
  return { summary: await pushImages({ aws, docker, ...options }), calls };
}

test('both images are built for ARM64, pushed and scanned; the password is never an argument', async () => {
  const { calls, summary } = await push([]);
  assert.equal(calls.length, 3);
  assert.equal(calls[0].input, 'secret');
  assert.ok(!calls[0].args.includes('secret'));
  assert.match(
    calls[1].args,
    new RegExp(`linux/arm64.*runtime --build-arg APP_VERSION=${NEW} .*clouddrive-api:${NEW}`),
  );
  assert.match(calls[2].args, new RegExp(`--target migrate .*clouddrive-migrate:${NEW}`));
  assert.match(summary, /clouddrive-api`: HIGH 2/);
});

test('an image that exists is not pushed again (tags are immutable)', async () => {
  assert.equal((await push(['clouddrive-api'])).calls.length, 2); // login + the other one
  assert.equal((await push(['clouddrive-api', 'clouddrive-migrate'])).calls.length, 0);
});
