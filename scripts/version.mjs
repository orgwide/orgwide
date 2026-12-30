// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2026 Orgwide Contributors

import { readFileSync, writeFileSync } from "node:fs";

try {
  const [current, next] = process.argv.slice(2);
  if (process.argv.length !== 4 || !current || !next) {
    throw new Error("usage: node version.mjs CURRENT NEXT");
  }

  const cargo = "landstrip/Cargo.toml";
  const pins = readFileSync(cargo, "utf8").replace(
    /^((?:landstrip-[\w-]+ = \{ )?version = ")([^"]+)"/gm,
    (_, prefix, version) => {
      if (version !== current) throw new Error(`${cargo}: expected ${current}, got ${version}`);
      return `${prefix}${next}"`;
    },
  );
  const manual = "landstrip/man/man1/landstrip.1";
  const date = new Date().toISOString().slice(0, 10);
  const page = readFileSync(manual, "utf8").replace(
    /^\.TH LANDSTRIP 1 .*$/m,
    `.TH LANDSTRIP 1 ${date} "landstrip ${next}"`,
  );

  const files = new Map();
  const json = (file) => {
    const pkg = JSON.parse(readFileSync(file, "utf8"));
    pkg.version = next;
    files.set(file, pkg);
    return pkg;
  };
  const node = "landstrip-node";
  const cli = json(`${node}/packages/landstrip-cli/package.json`);
  const api = json(`${node}/packages/landstrip-api/package.json`);
  api.dependencies[cli.name] = next;
  const platforms = Object.keys(cli.optionalDependencies);
  for (const name of platforms) {
    const target = name.slice(cli.name.length + 1);
    json(`${node}/npm/${target}/package.json`);
    cli.optionalDependencies[name] = next;
  }

  for (const project of [node, "pi-landstrip", "opencode-landstrip"]) {
    const root = json(`${project}/package.json`);
    const { packages } = json(`${project}/package-lock.json`);
    packages[""].version = next;
    if (project !== node) {
      root.dependencies[api.name] = `^${next}`;
      packages[""].dependencies[api.name] = `^${next}`;
    }

    for (const name of [cli.name, api.name, ...platforms]) {
      const entry = packages[`node_modules/${name}`];
      const pkg = entry.link ? packages[entry.resolved] : entry;
      pkg.version = next;
      if (name === cli.name) pkg.optionalDependencies = cli.optionalDependencies;
      if (name === api.name) pkg.dependencies[cli.name] = next;
      if (entry.link) continue;

      const filename = `${name.split("/")[1]}-${next}.tgz`;
      pkg.resolved = new URL(filename, pkg.resolved).href;
      delete pkg.integrity;
    }
  }

  writeFileSync(cargo, pins);
  writeFileSync(manual, page);
  for (const [file, pkg] of files) writeFileSync(file, `${JSON.stringify(pkg, null, 2)}\n`);
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
