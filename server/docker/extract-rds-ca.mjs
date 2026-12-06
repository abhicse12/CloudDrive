// Build-time helper (server/Dockerfile, "certs" stage): writes the ONE root certificate
// named by RDS_CA_NAME out of the RDS global bundle.
//
//   node extract-rds-ca.mjs <global-bundle.pem> <output.pem>
//
// Why: Prisma's migration engine reads only the FIRST certificate of a PEM file. Handed
// the 114-certificate global bundle, it would verify against some other region's CA and
// fail. (The app's `pg` driver reads the whole bundle and uses that directly.)
import { X509Certificate } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';

const [bundlePath, outputPath] = process.argv.slice(2);
const wanted = process.env.RDS_CA_NAME;
if (!bundlePath || !outputPath || !wanted) {
  console.error('usage: RDS_CA_NAME="<CN>" node extract-rds-ca.mjs <bundle.pem> <output.pem>');
  process.exit(2);
}

const pems = readFileSync(bundlePath, 'utf8').match(
  /-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----/g,
);
const matches = (pems ?? []).filter((pem) =>
  new X509Certificate(pem).subject.split('\n').includes(`CN=${wanted}`),
);
if (matches.length !== 1) {
  console.error(`Expected exactly one certificate with CN="${wanted}", found ${matches.length}.`);
  process.exit(1);
}

const cert = new X509Certificate(matches[0]);
if (!cert.ca || new Date(cert.validTo) < new Date()) {
  console.error(
    `"${wanted}" is not a valid CA certificate (ca=${cert.ca}, validTo=${cert.validTo}).`,
  );
  process.exit(1);
}
writeFileSync(outputPath, `${matches[0]}\n`);
console.log(
  `Extracted "${wanted}" (valid until ${cert.validTo}) from ${pems.length} certificates.`,
);
