#!/usr/bin/env node
// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors
'use strict';

const { spawn } = require('node:child_process');
const { constants } = require('node:os');
const { dirname, join } = require('node:path');
const launcher = require('../package.json');

function binaryPath() {
  const platform = `${process.platform}-${process.arch}`;
  const name = `${launcher.name}-${platform}`;
  if (!Object.hasOwn(launcher.optionalDependencies, name)) {
    throw new Error(`Unsupported orgwide platform: ${platform}`);
  }

  let manifest;
  try {
    manifest = require.resolve(`${name}/package.json`);
  } catch (error) {
    if (error.code !== 'MODULE_NOT_FOUND') throw error;
    throw new Error(`Missing ${name}. Reinstall ${launcher.name} with optional dependencies.`);
  }
  const pkg = require(manifest);
  if (pkg.name !== name || pkg.version !== launcher.version) {
    throw new Error(`Expected ${name}@${launcher.version} at ${manifest}`);
  }
  return join(dirname(manifest), 'bin', process.platform === 'win32' ? 'orgwide.exe' : 'orgwide');
}

let child;
try {
  child = spawn(binaryPath(), process.argv.slice(2), { stdio: 'inherit' });
} catch (error) {
  console.error(error.message);
  process.exit(1);
}

child.on('error', (error) => {
  console.error(error.message);
  if (child.pid === undefined) process.exitCode = 1;
});

// Supervisors may signal the launcher alone rather than the process group.
const signals = process.platform === 'win32' ? [] : ['SIGINT', 'SIGTERM', 'SIGHUP', 'SIGQUIT'];
const forward = (signal) => child.kill(signal);
for (const signal of signals) process.on(signal, forward);
child.on('exit', (code, signal) => {
  for (const name of signals) process.off(name, forward);
  process.exitCode = code ?? 1;
  if (signal && process.platform !== 'win32') {
    process.exitCode = 128 + constants.signals[signal];
    process.kill(process.pid, signal);
  }
});
