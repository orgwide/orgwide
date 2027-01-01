// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

use crate::{
    config::Peer,
    git::{command, release_version},
    host,
};
use anyhow::{Context, Result, ensure};
use std::{fs, path::Path};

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
    peer.read(&["ls-files", "--error-unmatch", "--", "Makefile"])?;
    let meta = fs::symlink_metadata(Path::new(&peer.name).join("Makefile"))?;
    ensure!(
        meta.is_file() && !host::is_link(&meta),
        "expected a regular Makefile"
    );
    Ok(object)
}

fn make(peer: &Peer, target: &str, version: &str) -> Result<()> {
    let status = command("make", &peer.name)
        .env_remove("MAKEFLAGS")
        .env_remove("GNUMAKEFLAGS")
        .env_remove("MAKEFILES")
        .env_remove("MFLAGS")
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
        make(peer, "publish-check", version).with_context(|| peer.name.clone())?;
    }
    for (peer, object) in releases {
        ensure!(
            verify(peer, version).with_context(|| peer.name.clone())? == object,
            "{}: tag changed during publication",
            peer.name
        );
        make(peer, "publish", version).with_context(|| peer.name.clone())?;
    }
    Ok(())
}
