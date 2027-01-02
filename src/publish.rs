// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

use crate::{
    config::{Peer, Workspace},
    git::{command, release_version},
    host,
};
use anyhow::{Context, Result, ensure};
use std::{env, fs, path::Path, process::Command};

fn verify(peer: &Peer, version: &str) -> Result<String> {
    peer.verify()?;
    peer.verify_push_url()?;
    let tag = format!("refs/tags/{version}");
    let object = peer.read(&["rev-parse", "--verify", &tag])?;
    ensure!(
        peer.read(&["verify-tag", "--format=%(tag)", &object])? == version,
        "signed tag name differs from {version}"
    );
    let commit = peer.read(&["rev-parse", "--verify", &format!("{object}^{{commit}}")])?;
    ensure!(
        peer.read(&["rev-parse", "HEAD"])? == commit,
        "HEAD differs from {version}"
    );
    let branch = format!("refs/heads/{}", peer.branch);
    let remote = peer.read(&["ls-remote", "--refs", "origin", &tag, &branch])?;
    let mut refs = remote.lines().filter_map(|line| line.split_once('\t'));
    ensure!(
        refs.clone().any(|(oid, name)| name == tag && oid == object),
        "missing or conflicting tag {version} on origin"
    );
    let (tip, _) = refs
        .find(|(_, name)| *name == branch)
        .with_context(|| format!("missing {branch} on origin"))?;
    peer.check(&["merge-base", "--is-ancestor", &commit, tip])
        .with_context(|| {
            format!(
                "fetch and verify that origin/{} includes {version}",
                peer.branch
            )
        })?;
    check_makefile(peer, "Makefile")?;
    Ok(object)
}

fn check_makefile(peer: &Peer, path: &str) -> Result<()> {
    peer.read(&["ls-files", "--error-unmatch", "--", path])?;
    let meta = fs::symlink_metadata(Path::new(&peer.name).join(path))?;
    ensure!(
        meta.is_file() && !host::is_link(&meta),
        "expected a regular {path}"
    );
    Ok(())
}

fn make_command(peer: &Peer) -> Command {
    let mut make = command("make", &peer.name);
    for name in ["MAKEFLAGS", "GNUMAKEFLAGS", "MAKEFILES", "MFLAGS"] {
        make.env_remove(name);
    }
    make
}

impl Workspace {
    pub fn coordinate(&self, config: &Path, target: &str, version: &str) -> Result<()> {
        ensure!(release_version(version), "expected version X.Y.Z");
        let index = self
            .coordinator
            .context("no release coordinator configured")?;
        for peer in &self.peers {
            peer.verify()
                .and_then(|()| peer.verify_push_url())
                .with_context(|| peer.name.clone())?;
        }
        let peer = &self.peers[index];
        let dir = Path::new(&peer.name).join("release");
        let meta = fs::symlink_metadata(&dir)?;
        ensure!(
            meta.is_dir() && !host::is_link(&meta),
            "expected a regular release directory"
        );
        check_makefile(peer, "release/Makefile")?;
        let publishers = self
            .publish
            .iter()
            .map(|&i| self.peers[i].name.as_str())
            .collect::<Vec<_>>();
        let root = env::current_dir()?;
        let mut make = make_command(peer);
        make.current_dir(dir)
            .env("WORKSPACE", &root)
            .env("ORGWIDE", env::current_exe()?)
            .env("ORGWIDE_CONFIG", root.join(config))
            .env("ORGWIDE_PUBLISHERS", publishers.join(" "));
        run_make(make, target, version).with_context(|| peer.name.clone())
    }
}

fn run_make(mut make: Command, target: &str, version: &str) -> Result<()> {
    let status = make
        .args(["-f", "Makefile", target, &format!("VERSION={version}")])
        .status()
        .context("cannot run make")?;
    ensure!(status.success(), "make {target} failed ({status})");
    Ok(())
}

pub fn run(peers: &[Peer], order: &[usize], version: &str) -> Result<()> {
    ensure!(release_version(version), "expected version X.Y.Z");
    ensure!(!order.is_empty(), "no publishers configured");
    let mut releases = Vec::new();
    for &index in order {
        let peer = &peers[index];
        let object = verify(peer, version).with_context(|| peer.name.clone())?;
        releases.push((peer, object));
    }
    for (peer, _) in &releases {
        run_make(make_command(peer), "publish-check", version)
            .with_context(|| peer.name.clone())?;
    }
    for (peer, object) in releases {
        ensure!(
            verify(peer, version).with_context(|| peer.name.clone())? == object,
            "{}: tag changed during publication",
            peer.name
        );
        run_make(make_command(peer), "publish", version).with_context(|| peer.name.clone())?;
    }
    Ok(())
}
