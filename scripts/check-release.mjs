// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2026 Orgwide Contributors

import { readFileSync } from "node:fs";
import { isDeepStrictEqual } from "node:util";

try {
  const json = (file) => {
    const text = readFileSync(file, "utf8");
    try {
      return JSON.parse(text);
    } catch (error) {
      throw new Error(`${file || "cargo metadata"}: ${error.message}`);
    }
  };

  const cargo = json(0);
  if (!Array.isArray(cargo?.packages) || !Array.isArray(cargo?.workspace_members)) {
    throw new Error("cargo metadata: expected packages and workspace_members arrays");
  }
  const ids = new Set(cargo.workspace_members);
  const members = cargo.packages.filter(({ id }) => ids.has(id));
  const version = members.find(({ name }) => name === "landstrip")?.version;
  if (!/^\d+\.\d+\.\d+$/.test(version)) {
    throw new Error("landstrip/Cargo.toml: expected workspace package landstrip version X.Y.Z");
  }
  for (const member of members) {
    if (member.version !== version) {
      throw new Error(`${member.manifest_path}: ${member.name} version must be ${version}`);
    }
  }

  const manual = "landstrip/man/man1/landstrip.1";
  const header = readFileSync(manual, "utf8").match(
    /^\.TH LANDSTRIP 1 \d{4}-\d{2}-\d{2} "landstrip ([^"]+)"$/m,
  );
  if (header?.[1] !== version) {
    throw new Error(`${manual}: expected .TH header for landstrip ${version}`);
  }

  const node = "landstrip-node";
  const projects = [node, ...process.argv.slice(2)];
  if (projects.length !== 3 || new Set(projects).size !== 3) {
    throw new Error("expected two distinct extension directories");
  }
  const cli = "@landstrip/landstrip";
  const api = `${cli}-api`;
  const pins = {};
  const platforms = [];
  for (const os of ["darwin", "linux", "win32"]) {
    for (const cpu of ["arm64", "x64"]) {
      const target = `${os}-${cpu}`;
      const name = `${cli}-${target}`;
      pins[name] = version;
      platforms.push([`npm/${target}`, { name, os: [os], cpu: [cpu] }]);
    }
  }
  const manifests = [
    [
      "packages/landstrip-cli",
      {
        name: cli,
        main: "lib/index.js",
        bin: { landstrip: "bin/landstrip.js" },
        optionalDependencies: pins,
      },
    ],
    ["packages/landstrip-api", { name: api, bin: undefined, optionalDependencies: undefined }],
    ...platforms,
  ];

  const checkPackage = (source, pkg, spec) => {
    if (!pkg) throw new Error(`${source}: missing package record`);
    if (pkg.link) throw new Error(`${source}: unexpected link`);
    if (pkg.private && spec.name !== node) throw new Error(`${source}: private package`);
    for (const [field, value] of Object.entries({ version, ...spec })) {
      const actual = pkg[field];
      if (!isDeepStrictEqual(actual, value)) {
        throw new Error(
          `${source}: ${field}: expected ${JSON.stringify(value)}, got ${JSON.stringify(actual)}`,
        );
      }
    }
  };

  const packages = manifests.map(([dir, spec]) => {
    const file = `${node}/${dir}/package.json`;
    const pkg = json(file);
    checkPackage(file, pkg, spec);
    const { name, bin, dependencies, optionalDependencies, os, cpu } = pkg;
    if (name === api && dependencies?.[cli] !== version) {
      throw new Error(`${file}: expected ${cli}@${version}`);
    }
    if (spec.os) {
      const binary = os[0] === "win32" ? "bin/landstrip.exe" : "bin/landstrip";
      if (!Array.isArray(pkg.files) || !pkg.files.includes(binary)) {
        throw new Error(`${file}: files must include ${binary}`);
      }
    }
    return [dir, { name, bin, dependencies, optionalDependencies, os, cpu }];
  });

  for (const project of projects) {
    const manifest = `${project}/package.json`;
    const root = json(manifest);
    checkPackage(manifest, root, { name: project });
    if (project !== node && root.dependencies?.[api] !== `^${version}`) {
      throw new Error(`${manifest}: expected ${api}@^${version}`);
    }
    const file = `${project}/package-lock.json`;
    const lock = json(file);
    checkPackage(file, lock, { name: project });
    checkPackage(`${file}: packages[""]`, lock.packages?.[""], {
      name: project,
      dependencies: root.dependencies,
    });

    for (const [dir, spec] of packages) {
      const key = `node_modules/${spec.name}`;
      const entry = lock.packages[key];
      const source = `${file}: ${key}`;
      if (project === node && dir.startsWith("packages/")) {
        if (entry?.link !== true || entry.resolved !== dir) {
          throw new Error(`${source}: expected link resolved to ${dir}`);
        }
        checkPackage(`${file}: ${dir}`, lock.packages[dir], spec);
        continue;
      }

      checkPackage(source, { name: spec.name, ...entry }, spec);
      const filename = `${spec.name.split("/")[1]}-${version}.tgz`;
      const url = URL.parse(entry.resolved);
      if (
        !url ||
        !["https:", "http:"].includes(url.protocol) ||
        !url.pathname.endsWith(`/${filename}`)
      ) {
        throw new Error(`${source}: resolved must be a registry URL for ${filename}`);
      }
    }
  }
  console.log(version);
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
