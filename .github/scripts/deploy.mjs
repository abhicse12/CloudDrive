// The steps of .github/workflows/deploy.yml:
//
//   node .github/scripts/deploy.mjs plan     what will this run change? (before Approve)
//   node .github/scripts/deploy.mjs images   build + push the images, if the API changed
//   node .github/scripts/deploy.mjs deploy   do it (after Approve)
//
// Environment: COMMIT (full SHA), ROLLBACK_TAG (optional), AWS_ACCOUNT_ID.
//
// No npm packages, on purpose: these jobs hold AWS credentials. The logs are public, so
// answers from AWS are never printed (the API's task definition contains an email address).
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { appendFileSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';
import { checkTag, createGit, describePlan, makePlan } from './release-plan.mjs';

const REGION = 'ap-south-1';
const APP_URL = 'https://d1hny9mjg573c.cloudfront.net';
const DISTRIBUTION = 'EJYNX5R80ACZR';
const CLUSTER = 'clouddrive-dev';
const SERVICE = 'clouddrive-dev-api';
const JOBS = 'clouddrive-dev-jobs';
const MIGRATE = 'clouddrive-dev-migrate';
const REPOSITORIES = ['clouddrive-api', 'clouddrive-migrate'];
// What is live, written only after a successful deploy. Terraform reads it too (ecs.tf).
const IMAGE_PARAMETER = '/clouddrive/dev/deployed/image-tag';
const WEB_PARAMETER = '/clouddrive/dev/deployed/web-version';

const SECONDS = 1000;
const MINUTES = 60 * SECONDS;

// ─── AWS ─────────────────────────────────────────────────────────────────────
/** Runs the AWS CLI and returns its JSON. Errors name the command, never its arguments. */
export function runAws(args, exec = execFileSync) {
  try {
    const out = exec('aws', [...args, '--region', REGION, '--output', 'json'], {
      encoding: 'utf8',
      stdio: 'pipe',
      maxBuffer: 20 * 1024 * 1024,
    });
    return out.trim() ? JSON.parse(out) : null;
  } catch (err) {
    const reason = String(err.stderr ?? '').trim() || 'failed without a message';
    // No `cause`: it would print the whole command line.
    // eslint-disable-next-line preserve-caught-error
    throw new Error(`aws ${args[0]} ${args[1]}: ${reason}`);
  }
}

export function readLive(aws) {
  const { Parameters: found } = aws([
    'ssm',
    'get-parameters',
    '--names',
    IMAGE_PARAMETER,
    WEB_PARAMETER,
  ]);
  const value = (name) => {
    const parameter = found.find(({ Name }) => Name === name);
    if (!parameter) throw new Error(`SSM parameter ${name} not found.`);
    return parameter.Value;
  };
  return { image: value(IMAGE_PARAMETER), web: value(WEB_PARAMETER) };
}

const saveLive = (aws, name, version) =>
  aws(['ssm', 'put-parameter', '--name', name, '--value', version, '--overwrite']);

export function imageExists(aws, repository, tag) {
  try {
    aws([
      'ecr',
      'describe-images',
      '--repository-name',
      repository,
      '--image-ids',
      `imageTag=${tag}`,
    ]);
    return true;
  } catch (err) {
    if (err.message.includes('ImageNotFoundException')) return false;
    throw err; // e.g. no permission: not the same as "does not exist"
  }
}

export function checkImages(aws, tag) {
  checkTag(tag);
  const missing = REPOSITORIES.filter((repository) => !imageExists(aws, repository, tag));
  if (missing.length > 0) {
    throw new Error(
      `No image with tag ${tag} in ECR (${missing.join(', ')}). Nothing was changed.`,
    );
  }
}

// ─── the steps of a deploy ───────────────────────────────────────────────────
// Filled in by AWS; `register-task-definition` doesn't accept them back.
const READ_ONLY_FIELDS = [
  'taskDefinitionArn',
  'revision',
  'status',
  'requiresAttributes',
  'compatibilities',
  'registeredAt',
  'registeredBy',
  'deregisteredAt',
];

/** The same task definition with another image tag. Everything else stays Terraform's. */
export function withImageTag({ taskDefinition, tags }, tag) {
  const copy = structuredClone(taskDefinition);
  for (const field of READ_ONLY_FIELDS) delete copy[field];
  if (copy.containerDefinitions.length !== 1) throw new Error('Expected exactly one container.');
  const [container] = copy.containerDefinitions;
  const repository = container.image.replace(/:[^:/]+$/, '');
  if (!REPOSITORIES.some((name) => repository.endsWith(`.amazonaws.com/${name}`))) {
    throw new Error(`Unexpected image repository in ${copy.family}.`);
  }
  container.image = `${repository}:${tag}`;
  return { ...copy, ...(tags?.length > 0 && { tags }) };
}

/** Registers a new version of a task definition and returns its ARN. */
function registerVersion(aws, source, tag) {
  const current = aws([
    'ecs',
    'describe-task-definition',
    '--task-definition',
    source,
    '--include',
    'TAGS',
  ]);
  // Through a file, so nothing of it can show up in an error message.
  const folder = mkdtempSync(path.join(tmpdir(), 'task-definition-'));
  try {
    const file = path.join(folder, 'input.json');
    writeFileSync(file, JSON.stringify(withImageTag(current, tag)));
    const input = `file://${file.replaceAll('\\', '/')}`;
    const registered = aws(['ecs', 'register-task-definition', '--cli-input-json', input]);
    return registered.taskDefinition.taskDefinitionArn;
  } finally {
    rmSync(folder, { recursive: true });
  }
}

/** Calls `check` until it returns something, or gives up after `timeout`. */
async function waitFor(check, { every, timeout, sleep, what }) {
  for (let waited = 0; waited <= timeout; waited += every) {
    const result = await check();
    if (result) return result;
    await sleep(every);
  }
  throw new Error(`Gave up waiting for ${what} after ${timeout / MINUTES} minutes.`);
}

const describeService = (aws) =>
  aws(['ecs', 'describe-services', '--cluster', CLUSTER, '--services', SERVICE]).services[0];

async function runMigrations({ aws, sleep }, tag) {
  const definition = registerVersion(aws, MIGRATE, tag);
  // Same subnets and security group as the API.
  const { networkConfiguration } = describeService(aws);
  const { tasks, failures } = aws([
    'ecs',
    'run-task',
    '--cluster',
    CLUSTER,
    '--task-definition',
    definition,
    '--launch-type',
    'FARGATE',
    '--network-configuration',
    JSON.stringify(networkConfiguration),
  ]);
  if (!tasks?.length) {
    throw new Error(`The migration task did not start: ${failures?.[0]?.reason ?? 'unknown'}`);
  }
  const task = await waitFor(
    () => {
      const [found] = aws([
        'ecs',
        'describe-tasks',
        '--cluster',
        CLUSTER,
        '--tasks',
        tasks[0].taskArn,
      ]).tasks;
      return found?.lastStatus === 'STOPPED' && found;
    },
    { every: 10 * SECONDS, timeout: 10 * MINUTES, sleep, what: 'the migration task' },
  );
  // No exit code at all = the container never ran (image pull, secrets...).
  const code = task.containers[0].exitCode;
  if (code !== 0) {
    throw new Error(
      `Migrations failed (${code === undefined ? 'never started' : `exit code ${code}`}); the API ` +
        'was not touched. Logs: CloudWatch → /ecs/clouddrive-dev → migrate/...',
    );
  }
}

async function replaceApi({ aws, sleep }, tag) {
  // Based on what is RUNNING: the newest version could be from a deploy that failed.
  const definition = registerVersion(aws, describeService(aws).taskDefinition, tag);
  aws([
    'ecs',
    'update-service',
    '--cluster',
    CLUSTER,
    '--service',
    SERVICE,
    '--task-definition',
    definition,
  ]);
  let started = false; // the first answers after the update can still be the old state
  await waitFor(
    () => {
      const service = describeService(aws);
      const ours = service.deployments.find((item) => item.taskDefinition === definition);
      const isTarget = service.taskDefinition === definition;
      started ||= isTarget;
      // Not the target any more: the circuit breaker (ecs.tf) has put the old version back.
      if ((started && !isTarget) || ours?.rolloutState === 'FAILED') {
        throw new Error(
          'The new API version did not become healthy; ECS keeps the old one running. ' +
            'Logs: CloudWatch → /ecs/clouddrive-dev → api/...',
        );
      }
      return ours?.rolloutState === 'COMPLETED';
    },
    { every: 15 * SECONDS, timeout: 25 * MINUTES, sleep, what: 'the new API version' },
  );
}

/** Through CloudFront, like a user: ready (database + storage) and the right version? */
async function checkApi({ get, sleep, log }, plan) {
  let problem;
  const check = async () => {
    const ready = await get(`${APP_URL}/api/health/ready`);
    const health = await get(`${APP_URL}/api/health`);
    if (ready.status !== 200 || health.status !== 200) {
      problem = `HTTP ${ready.status} from /api/health/ready, ${health.status} from /api/health`;
      return false;
    }
    const { version } = JSON.parse(health.body).data;
    if (version === undefined && plan.rollback) {
      log('This older image does not report its version yet.');
      return true;
    }
    problem = `the running version is ${version}, not ${plan.tag}`;
    return version === plan.tag;
  };
  try {
    await waitFor(check, { every: 5 * SECONDS, timeout: 1 * MINUTES, sleep, what: 'the API' });
  } catch (err) {
    throw new Error(
      `The API check failed: ${problem ?? err.message}. The new version IS live: roll back by ` +
        'running this workflow by hand with the previous image tag.',
      { cause: err },
    );
  }
}

/** Inline scripts of the page whose hash the live Content-Security-Policy doesn't allow. */
export function blockedScripts(html, policy) {
  const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map((match) => match[1]);
  return scripts
    .map((script) => `'sha256-${createHash('sha256').update(script).digest('base64')}'`)
    .filter((hash) => !policy.includes(hash));
}

async function checkWebBuild({ get, readPage }) {
  const { status, headers } = await get(`${APP_URL}/`);
  if (status !== 200) throw new Error(`${APP_URL}/ answers HTTP ${status}. Nothing was changed.`);
  const blocked = blockedScripts(readPage(), headers['content-security-policy'] ?? '');
  if (blocked.length > 0) {
    throw new Error(
      'The inline script in client/index.html changed, and the live Content-Security-Policy ' +
        'would block it. Run `terraform apply` in infra/live first, then start this again.',
    );
  }
}

async function replaceWeb({ aws, get, sleep, readPage, dist }, bucket) {
  const sync = (from, to, ...options) =>
    aws(['s3', 'sync', from, to, '--only-show-errors', ...options]);
  // Files with a hash in their name first. No --delete: an open tab may still ask for the
  // previous ones.
  sync(
    `${dist}/assets`,
    `s3://${bucket}/assets`,
    '--cache-control',
    'public, max-age=31536000, immutable',
  );
  // Then index.html & co. (excluded paths are not deleted either).
  sync(dist, `s3://${bucket}`, '--exclude', 'assets/*', '--cache-control', 'no-cache', '--delete');
  const { Invalidation } = aws([
    'cloudfront',
    'create-invalidation',
    '--distribution-id',
    DISTRIBUTION,
    '--paths',
    '/',
    '/index.html',
  ]);
  await waitFor(
    () =>
      aws([
        'cloudfront',
        'get-invalidation',
        '--distribution-id',
        DISTRIBUTION,
        '--id',
        Invalidation.Id,
      ]).Invalidation.Status === 'Completed',
    { every: 10 * SECONDS, timeout: 10 * MINUTES, sleep, what: 'CloudFront to refresh' },
  );
  await waitFor(
    async () => {
      const page = await get(`${APP_URL}/`);
      return page.status === 200 && page.body === readPage();
    },
    { every: 5 * SECONDS, timeout: 1 * MINUTES, sleep, what: 'CloudFront to serve the new app' },
  );
}

/**
 * Every check comes first, then the order is: migrations, API, jobs, web app. Any failure
 * stops the rest, and the live versions are saved only after success, so running it again
 * continues with what is missing.
 */
export async function deploy({ plan, account, ...tools }) {
  const { aws, log } = tools;
  if (plan.api) checkImages(aws, plan.tag);
  if (plan.web) await checkWebBuild(tools);

  if (plan.api) {
    if (plan.migrate) {
      log('Running the database migrations...');
      await runMigrations(tools, plan.tag);
    }
    log(`Replacing the API with ${plan.tag} (rolling, no downtime)...`);
    await replaceApi(tools, plan.tag);
    await checkApi(tools, plan);
    // The hourly schedule always starts the newest version of the jobs definition. The
    // migrate one is updated even if it didn't run, to stay equal to Terraform's.
    registerVersion(aws, JOBS, plan.tag);
    if (!plan.migrate) registerVersion(aws, MIGRATE, plan.tag);
    saveLive(aws, IMAGE_PARAMETER, plan.tag);
    log(`API ${plan.tag} is live.`);
  }
  if (plan.web) {
    log('Uploading the web app...');
    await replaceWeb(tools, `clouddrive-spa-dev-${account}`);
    saveLive(aws, WEB_PARAMETER, plan.tag);
    log(`Web app ${plan.tag} is live.`);
  }
}

// ─── images ──────────────────────────────────────────────────────────────────
/** Vulnerabilities ECR found in the OS packages, e.g. "HIGH 2, LOW 5". Information only. */
async function scanResult(aws, sleep, repository, tag) {
  try {
    return await waitFor(
      () => {
        try {
          const { imageScanStatus, imageScanFindings } = aws([
            'ecr',
            'describe-image-scan-findings',
            '--repository-name',
            repository,
            '--image-id',
            `imageTag=${tag}`,
          ]);
          if (imageScanStatus.status !== 'COMPLETE') return false;
          const counts = Object.entries(imageScanFindings.findingSeverityCounts ?? {});
          return counts.map(([name, count]) => `${name} ${count}`).join(', ') || 'no findings';
        } catch (err) {
          if (err.message.includes('ScanNotFoundException')) return false; // not started yet
          throw err;
        }
      },
      { every: 10 * SECONDS, timeout: 3 * MINUTES, sleep, what: 'the scan' },
    );
  } catch {
    return 'not available, see the ECR console';
  }
}

/** Builds and pushes the two images. Tags are immutable: one that exists is left alone. */
export async function pushImages({ aws, docker, sleep, log, tag, account }) {
  const registry = `${account}.dkr.ecr.${REGION}.amazonaws.com`;
  const missing = REPOSITORIES.filter((repository) => !imageExists(aws, repository, tag));
  if (missing.length > 0) {
    const { authorizationData } = aws(['ecr', 'get-authorization-token']);
    const [user, password] = Buffer.from(authorizationData[0].authorizationToken, 'base64')
      .toString()
      .split(':');
    docker(['login', '--username', user, '--password-stdin', registry], password);
  }
  for (const repository of missing) {
    log(`Building and pushing ${repository}:${tag}...`);
    docker([
      'buildx',
      'build',
      '--platform',
      'linux/arm64',
      '--provenance=false', // one plain image per tag: see infra/README.md
      '--sbom=false',
      '--file',
      'server/Dockerfile',
      '--target',
      repository === 'clouddrive-migrate' ? 'migrate' : 'runtime',
      ...(repository === 'clouddrive-api' ? ['--build-arg', `APP_VERSION=${tag}`] : []),
      '--tag',
      `${registry}/${repository}:${tag}`,
      '--push',
      '.',
    ]);
  }
  const lines = [];
  for (const repository of REPOSITORIES) {
    lines.push(`- \`${repository}\`: ${await scanResult(aws, sleep, repository, tag)}`);
  }
  return `**Image scan (OS packages)**\n\n${lines.join('\n')}\n`;
}

// ─── command line ────────────────────────────────────────────────────────────
async function main(command) {
  const { COMMIT, ROLLBACK_TAG, AWS_ACCOUNT_ID, GITHUB_OUTPUT, GITHUB_STEP_SUMMARY } = process.env;
  const log = (message) => console.log(message);
  const summary = (text) => {
    log(text);
    if (GITHUB_STEP_SUMMARY) appendFileSync(GITHUB_STEP_SUMMARY, `${text}\n`);
  };
  const aws = (args) => runAws(args);
  // The typed-in value first: nothing at all happens with a wrong one.
  const rollbackTag = ROLLBACK_TAG ? checkTag(ROLLBACK_TAG) : undefined;
  if (process.env.GITHUB_EVENT_NAME === 'workflow_dispatch' && !rollbackTag) {
    throw new Error('A run started by hand needs an image tag to roll back to.');
  }
  const live = readLive(aws);
  const plan = makePlan({ commit: COMMIT.slice(0, 7), rollbackTag, live, git: createGit() });

  if (command === 'plan') {
    if (plan.rollback) checkImages(aws, plan.tag);
    summary(describePlan(plan, live));
    if (GITHUB_OUTPUT) {
      appendFileSync(
        GITHUB_OUTPUT,
        `needed=${plan.needed}\nimages=${plan.api && !plan.rollback}\n`,
      );
    }
  } else if (command === 'images') {
    const docker = (args, input) =>
      execFileSync('docker', args, {
        input,
        stdio: [input ? 'pipe' : 'ignore', 'inherit', 'inherit'],
      });
    const options = { aws, docker, sleep: delay, log, tag: plan.tag, account: AWS_ACCOUNT_ID };
    summary(await pushImages(options));
  } else if (command === 'deploy') {
    const dist = 'client/dist';
    const get = async (url) => {
      try {
        const res = await fetch(url, { signal: AbortSignal.timeout(15 * SECONDS) });
        return {
          status: res.status,
          headers: Object.fromEntries(res.headers),
          body: await res.text(),
        };
      } catch (err) {
        return { status: 0, headers: {}, body: String(err) }; // no answer: the caller retries
      }
    };
    const readPage = () => readFileSync(`${dist}/index.html`, 'utf8');
    const tools = { aws, get, sleep: delay, log, readPage, dist };
    await deploy({ plan, account: AWS_ACCOUNT_ID, ...tools });
    summary(
      `### Deployed\n\nLive: API \`${readLive(aws).image}\`, web app \`${readLive(aws).web}\`\n`,
    );
  } else {
    throw new Error('Usage: deploy.mjs plan | images | deploy');
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main(process.argv[2]).catch((err) => {
    console.error(`::error::${err.message.replaceAll('\n', ' ')}`);
    process.exitCode = 1;
  });
}
