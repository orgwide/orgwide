// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  chmodSync, copyFileSync, lstatSync, mkdirSync, mkdtempSync, readFileSync,
  renameSync, rmSync, writeFileSync,
} from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { libraries } from './libraries.mjs';

const platforms = process.argv.slice(2);
if (!platforms.length) throw new Error('Usage: node scripts/npm.mjs PLATFORM ...');
for (const platform of platforms) {
  if (!/^(darwin-arm64|(linux|win32)-(arm64|x64))$/.test(platform)) {
    throw new Error(`Invalid platform: ${platform}`);
  }
}
if (new Set(platforms).size !== platforms.length) throw new Error('Duplicate platform');

process.chdir(fileURLToPath(new URL('../', import.meta.url)));
const commit = execFileSync('git', ['rev-parse', '--verify', 'HEAD'], { encoding: 'utf8' }).trim();
if (execFileSync('git', ['status', '--porcelain', '--untracked-files=normal']).length) {
  throw new Error('Packaging requires a clean working tree');
}
const metadata = JSON.parse(execFileSync(process.env.CARGO || 'cargo', [
  'metadata', '--format-version', '1', '--offline', '--locked', '--no-deps',
]));
const pkg = metadata.packages.find((p) => p.manifest_path === resolve('Cargo.toml'));
if (!pkg) throw new Error('Expected a package in Cargo.toml');
const { version, license, repository } = pkg;
const name = '@orgwide/orgwide';
const shared = ['LICENSE-APACHE', 'LICENSE-MIT', 'orgwide.1'];
const notices = ['LICENSE-libcurl.txt', 'LICENSE-zlib.txt', 'LICENSE-OpenSSL.txt'];

function writeManifest(dir, fields) {
  const manifest = {
    ...fields,
    version,
    license,
    homepage: `${repository}#readme`,
    bugs: { url: `${repository}/issues` },
    repository: { type: 'git', url: `git+${repository}.git` },
    publishConfig: { access: 'public' },
    files: ['bin', ...shared, ...(fields.os && fields.os[0] !== 'linux' ? notices : [])],
  };
  writeFileSync(join(dir, 'package.json'), `${JSON.stringify(manifest, null, 2)}\n`);
}

function stagePlatform(dir, platform, launcher) {
  const [os, cpu] = platform.split('-');
  const suffix = os === 'linux' ? 'AppImage' : 'tar.gz';
  const asset = `orgwide-${version}-${platform}.${suffix}`;
  const path = join('artifacts', asset);
  const bytes = readFileSync(path);
  const digest = createHash('sha256').update(bytes).digest('hex');
  if (readFileSync(`${path}.sha256`, 'utf8') !== `${digest}  ${asset}\n`) {
    throw new Error(`Invalid checksum receipt for ${asset}`);
  }
  if (readFileSync(`${path}.commit`, 'utf8') !== `${commit}\n`) {
    throw new Error(`${asset} was not built from ${commit}`);
  }

  const binary = os === 'win32' ? 'orgwide.exe' : 'orgwide';
  const target = join(dir, 'bin', binary);
  mkdirSync(join(dir, 'bin'), { recursive: true });
  if (os === 'linux') {
    const machine = cpu === 'x64' ? 62 : 183;
    if (bytes.length < 64 || bytes.toString('hex', 0, 6) !== '7f454c460201'
        || bytes.toString('hex', 8, 11) !== '414902' || bytes.readUInt16LE(18) !== machine) {
      throw new Error(`Expected a type-2 AppImage for ${platform}: ${asset}`);
    }
    writeFileSync(target, bytes, { mode: 0o755 });
    for (const file of shared) copyFileSync(join(launcher, file), join(dir, file));
  } else {
    const tar = process.env.TAR || 'tar';
    const listing = execFileSync(tar, ['-tzf', '-'], { input: bytes, encoding: 'utf8' });
    const files = listing.replace(/\r?\n$/, '').split(/\r?\n/);
    const runtime = [binary, ...libraries(os, cpu)];
    const required = [...runtime, ...shared, ...notices];
    if (files.length !== required.length || !required.every((file) => files.includes(file))) {
      throw new Error(`Unexpected contents of ${asset}: ${files.join(', ')}`);
    }
    execFileSync(tar, ['-xzf', '-', '-C', dir], { input: bytes });
    for (const file of files) {
      const source = join(dir, file);
      if (!lstatSync(source).isFile()) throw new Error(`Not a regular file in ${asset}: ${file}`);
      if (shared.includes(file) && !readFileSync(source).equals(readFileSync(join(launcher, file)))) {
        throw new Error(`${file} in ${asset} differs from the checkout`);
      }
    }
    for (const file of runtime) renameSync(join(dir, file), join(dir, 'bin', file));
    chmodSync(target, 0o755);
  }
  writeManifest(dir, {
    name: `${name}-${platform}`,
    description: `Orgwide binary for ${platform}`,
    os: [os],
    cpu: [cpu],
  });
}

const stage = mkdtempSync(join('artifacts', '.npm-'));
try {
  const launcher = join(stage, 'launcher');
  mkdirSync(launcher);
  mkdirSync(join(launcher, 'bin'));
  copyFileSync('npm/bin/orgwide.js', join(launcher, 'bin/orgwide.js'));
  copyFileSync('README.md', join(launcher, 'README.md'));
  for (const file of shared) {
    const source = file === 'orgwide.1' ? join('man/man1', file) : file;
    copyFileSync(source, join(launcher, file));
  }
  const optionalDependencies = {};
  for (const platform of platforms) {
    const dir = join(stage, platform);
    stagePlatform(dir, platform, launcher);
    optionalDependencies[`${name}-${platform}`] = version;
  }
  writeManifest(launcher, {
    name,
    description: 'Manage multiple Git repositories',
    bin: { orgwide: 'bin/orgwide.js' },
    man: ['orgwide.1'],
    engines: { node: '>=18' },
    optionalDependencies,
  });

  const packed = join(stage, 'packed');
  mkdirSync(packed);
  const packages = execFileSync(process.env.NPM || 'npm', [
    'pack', '--json', '--offline', '--ignore-scripts', '--pack-destination', 'packed',
    ...platforms.map((platform) => `./${platform}`), './launcher',
  ], { cwd: stage, encoding: 'utf8' });
  const files = JSON.parse(packages).map(({ filename }) => filename);
  const expected = [...Object.keys(optionalDependencies), name].map((pkg) =>
    `${pkg.slice(1).replace('/', '-')}-${version}.tgz`);
  if (files.length !== expected.length || !expected.every((file) => files.includes(file))) {
    throw new Error('npm pack returned an unexpected set of packages');
  }
  for (const file of files) {
    const path = join(packed, file);
    const digest = createHash('sha256').update(readFileSync(path)).digest('hex');
    writeFileSync(`${path}.sha256`, `${digest}  ${file}\n`);
    renameSync(path, join('artifacts', file));
    renameSync(`${path}.sha256`, join('artifacts', `${file}.sha256`));
    console.log(file);
  }
} finally {
  rmSync(stage, { recursive: true, force: true });
}
