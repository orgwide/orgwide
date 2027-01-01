// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash, X509Certificate } from 'node:crypto';
import {
  lstatSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { libraries } from './libraries.mjs';

const [mode, version, directory, commit] = process.argv.slice(2);
const { env } = process;
const registry = 'https://registry.npmjs.org/';
const repository = 'https://github.com/orgwide/orgwide';
const workflow = '.github/workflows/publish-npm.yml';
const ref = `refs/tags/${version}`;
const provenance = 'https://slsa.dev/provenance/v1';
const launcher = '@orgwide/orgwide';
const platforms = ['linux-x64', 'linux-arm64', 'win32-x64', 'win32-arm64', 'darwin-arm64'];
const binaries = platforms.map((platform) => `${launcher}-${platform}`);
const names = [...binaries, launcher];
const npm = env.NPM || 'npm';

function validateRequest() {
  assert(process.argv.length === 6 && ['check', 'legacy', 'publish'].includes(mode) && directory,
    'Usage: node scripts/publish-npm.mjs check|legacy|publish VERSION ASSET_DIRECTORY COMMIT');
  assert.match(commit, /^[0-9a-f]{40}$/, 'Expected a full commit ID');
  if (mode === 'legacy') {
    assert.equal(version, '0.1.0');
    assert.equal(commit, '886221569fc03a19da63092ddf428b3abf0f6141');
    return;
  }
  assert.match(version, /^(0|[1-9]\d*)(\.(0|[1-9]\d*)){2}$/, 'Expected X.Y.Z');
  assert(!version.startsWith('0.0.') && version !== '0.1.0', 'Expected a version after 0.1.0');
  if (mode !== 'publish') return;
  assert.equal(env.GITHUB_EVENT_NAME, 'workflow_dispatch');
  assert.equal(env.GITHUB_WORKFLOW_REF, `orgwide/orgwide/${workflow}@${ref}`);
  assert.equal(env.GITHUB_REF, ref);
  assert.equal(env.GITHUB_SHA, commit);
  assert(env.ACTIONS_ID_TOKEN_REQUEST_URL && env.ACTIONS_ID_TOKEN_REQUEST_TOKEN, 'OIDC unavailable');
  assert.equal(execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim(), commit);
  assert.equal(readFileSync('Cargo.toml', 'utf8').match(/^version = "([^"]+)"$/m)?.[1], version);
}

function asset(file) {
  const path = join(directory, file);
  assert(lstatSync(path).isFile(), `Not a regular file: ${file}`);
  return readFileSync(path);
}

function member(bytes, file) {
  return execFileSync(env.TAR || 'tar', ['-xOzf', '-', file], { input: bytes, maxBuffer: 64 << 20 });
}

function checkRuntime(bytes, platform) {
  const [os, cpu] = platform.split('-');
  const binary = os === 'win32' ? 'orgwide.exe' : 'orgwide';
  const base = `orgwide-${version}-${platform}`;
  if (os === 'linux') {
    assert(member(bytes, 'package/bin/orgwide').equals(asset(`${base}.AppImage`)), base);
    return;
  }
  const archive = asset(`${base}.tar.gz`);
  const libs = mode === 'legacy' ? [] : libraries(os, cpu);
  for (const file of [binary, ...libs]) {
    const payload = member(bytes, `package/bin/${file}`);
    assert(payload.length && payload.equals(member(archive, file)), `${base}: mismatched ${file}`);
  }
}

function packages() {
  const files = names.map((name) => `${name.slice(1).replace('/', '-')}-${version}.tgz`);
  const receipts = files.map((file) => `${file}.sha256`).sort();
  const actual = readdirSync(directory).filter((file) => /\.tgz(\.sha256)?$/.test(file));
  assert.deepEqual(actual.sort(), [...files, ...receipts].sort());
  const sidecars = new Map(receipts.map((file) => [file, asset(file)]));
  if (mode === 'publish') {
    const hash = createHash('sha256');
    for (const bytes of sidecars.values()) hash.update(bytes);
    assert.equal(hash.digest('hex'), env.DIGEST, 'Dispatch digest mismatch');
  }

  return files.map((file, i) => {
    const name = names[i];
    const bytes = asset(file);
    const checksum = createHash('sha256').update(bytes).digest('hex');
    assert.equal(sidecars.get(`${file}.sha256`).toString(), `${checksum}  ${file}\n`,
      `Bad checksum: ${file}`);
    const manifest = JSON.parse(member(bytes, 'package/package.json'));
    assert.equal(manifest.name, name);
    assert.equal(manifest.version, version);
    assert.equal(manifest.repository?.url, `git+${repository}.git`);
    assert.deepEqual(manifest.publishConfig, { access: 'public' });
    if (name === launcher) {
      const expected = Object.fromEntries(binaries.map((n) => [n, version]));
      assert.deepEqual(manifest.bin, { orgwide: 'bin/orgwide.js' });
      const script = execFileSync('git', ['show', `${commit}:npm/bin/orgwide.js`]);
      assert(member(bytes, 'package/bin/orgwide.js').equals(script), 'Launcher differs from tag');
      assert.deepEqual(manifest.optionalDependencies, expected);
    } else {
      const [os, cpu] = platforms[i].split('-');
      assert.deepEqual(manifest.os, [os]);
      assert.deepEqual(manifest.cpu, [cpu]);
      if (mode !== 'publish') checkRuntime(bytes, platforms[i]);
    }
    return { name, path: resolve(directory, file), digest: createHash('sha512').update(bytes).digest() };
  });
}

function verifyProvenance({ name, digest }, verified) {
  const entry = verified.find((p) => p.name === name && p.version === version && p.registry === registry);
  const bundles = entry?.attestationBundles.filter((b) => b.predicateType === provenance);
  assert.equal(bundles?.length, 1, `Expected one verified provenance bundle for ${name}`);
  const { dsseEnvelope, verificationMaterial } = bundles[0].bundle;
  const cert = new X509Certificate(Buffer.from(verificationMaterial.certificate.rawBytes, 'base64'));
  assert.equal(cert.subjectAltName, `URI:${repository}/${workflow}@${ref}`);
  const statement = JSON.parse(Buffer.from(dsseEnvelope.payload, 'base64'));
  assert.equal(statement.predicateType, provenance);
  assert.deepEqual(statement.subject, [{
    name: `pkg:npm/%40${name.slice(1)}@${version}`, digest: { sha512: digest.toString('hex') },
  }]);
  const build = statement.predicate.buildDefinition;
  assert.deepEqual(build.externalParameters.workflow, { repository, path: workflow, ref });
  assert.deepEqual(build.resolvedDependencies, [
    { uri: `git+${repository}@${ref}`, digest: { gitCommit: commit } },
  ]);
}

async function auditSignatures(cwd) {
  for (let attempt = 0; ; attempt++) {
    const result = spawnSync(npm, [
      'audit', 'signatures', '--json', '--include-attestations', '--prefer-online', `--registry=${registry}`,
    ], { cwd, encoding: 'utf8' });
    if (result.error) throw result.error;
    const output = JSON.parse(result.stdout || '{}');
    if (result.status === 0) return output.verified;
    // npm reads the package document, which the CDN caches for five minutes even if asked to
    // revalidate. It can omit a version already served by the URL that present() checks.
    const code = output.error?.code;
    if (!['ETARGET', 'E404'].includes(code) || attempt === 60) {
      console.error(`${result.stderr}${result.stdout}`);
      throw new Error(`npm audit signatures failed: ${code ?? `exit status ${result.status}`}`);
    }
    if (attempt % 6 === 0) console.error(`Waiting for npm signatures: ${code}`);
    await sleep(10_000);
  }
}

async function audit(published) {
  if (!published.length || mode === 'legacy') return;
  // Give npm the exact dependency graph without installing foreign-platform binaries.
  const cwd = mkdtempSync(join(tmpdir(), 'orgwide-audit-'));
  try {
    const dependencies = {};
    for (const { name } of published) {
      dependencies[name] = version;
      const dir = join(cwd, 'node_modules', name);
      mkdirSync(dir, { recursive: true });
      writeFileSync(join(dir, 'package.json'), JSON.stringify({ name, version }));
    }
    writeFileSync(join(cwd, 'package.json'), JSON.stringify({ dependencies }));
    const verified = await auditSignatures(cwd);
    assert(Array.isArray(verified), 'npm 11.12 or later is required to verify provenance');
    for (const pkg of published) verifyProvenance(pkg, verified);
  } finally {
    rmSync(cwd, { recursive: true, force: true });
  }
}

async function download(url, wait) {
  for (let attempt = 0; ; attempt++) {
    const response = await fetch(url, { redirect: 'error', signal: AbortSignal.timeout(30000) });
    if (response.status === 200) return response;
    await response.body?.cancel();
    if (response.status !== 404) throw new Error(`${url}: HTTP ${response.status}`);
    if (!wait) return null;
    // npm may accept a publish several minutes before the registry serves it.
    if (attempt === 60) throw new Error(`Timed out waiting for npm: ${url}`);
    if (attempt % 6 === 0) console.error(`Waiting for npm: ${url}`);
    await sleep(10_000);
  }
}

async function present({ name, digest }, wait = false) {
  const response = await download(`${registry}${name.replace('/', '%2f')}/${version}`, wait);
  if (!response) return false;
  const pkg = await response.json();
  assert.equal(pkg.name, name);
  assert.equal(pkg.version, version);
  assert.equal(pkg.dist.integrity, `sha512-${digest.toString('base64')}`, `Integrity mismatch: ${name}`);
  if (mode !== 'legacy') {
    assert.equal(pkg.dist.attestations?.provenance?.predicateType, provenance,
      `Missing provenance: ${name}`);
  }
  // The CDN can lag the version metadata. Don't release a launcher with unavailable binaries.
  const url = `${registry}${name}/-/${name.split('/')[1]}-${version}.tgz`;
  assert.equal(pkg.dist.tarball, url);
  const tarball = await download(url, wait);
  assert(tarball, `Missing registry tarball: ${url}`);
  const hash = createHash('sha512');
  for await (const chunk of tarball.body) hash.update(chunk);
  assert(hash.digest().equals(digest), `Registry tarball mismatch: ${name}`);
  return true;
}

async function main() {
  validateRequest();
  const published = [];
  const missing = [];
  for (const pkg of packages()) {
    if (await present(pkg)) published.push(pkg);
    else missing.push(pkg);
  }
  await audit(published);
  if (mode !== 'publish') {
    for (const { name } of missing) console.error(`Missing: ${name}@${version}`);
    if (missing.length) process.exitCode = mode === 'check' ? 2 : 1;
    return;
  }
  for (const pkg of missing) {
    const result = spawnSync(npm, [
      'publish', pkg.path, '--access=public', '--provenance', '--ignore-scripts', `--registry=${registry}`,
    ], { stdio: 'inherit' });
    if (result.error) throw result.error;
    // A concurrent publish or lost response is safe only if the registry agrees.
    assert(await present(pkg, result.status === 0), `npm publish failed: ${pkg.name}@${version}`);
    await audit([pkg]);
  }
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
