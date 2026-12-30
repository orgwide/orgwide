// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2026 Orgwide Contributors

import { createHash } from "node:crypto";
import { readFileSync, readdirSync, writeFileSync } from "node:fs";

const [version, dir] = process.argv.slice(2);
const files = readdirSync(dir).filter(name => name.endsWith(".tgz"));
if (files.length !== 8) throw new Error("expected eight Landstrip packages");

const packages = files.map(file => {
  const name = file.replace(/^landstrip-/, "@landstrip/").slice(0, -(`-${version}.tgz`.length));
  const integrity = "sha512-" + createHash("sha512").update(readFileSync(`${dir}/${file}`)).digest("base64");
  return { name, integrity };
});

for (const repo of ["landstrip-node", "pi-landstrip", "opencode-landstrip"]) {
  const file = `${repo}/package-lock.json`;
  const lock = JSON.parse(readFileSync(file, "utf8"));
  for (const { name, integrity } of packages) {
    const entry = lock.packages[`node_modules/${name}`];
    if (entry.link) continue;
    if (entry.version !== version) throw new Error(`${file}: wrong version for ${name}`);
    entry.integrity = integrity;
  }
  writeFileSync(file, JSON.stringify(lock, null, 2) + "\n");
}
