// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

use crate::{
    config::Peer,
    github::{self, Query, Row},
    host,
};
use anyhow::{Context, Result, bail, ensure};
use std::{
    fs,
    io::{self, Write},
    path::{Component, Path},
    process::Stdio,
};

fn absent(path: &Path) -> Result<bool> {
    match fs::symlink_metadata(path) {
        Ok(_) => Ok(false),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(true),
        Err(e) => Err(e.into()),
    }
}

fn verify_checkout(peer: &Peer) -> Result<()> {
    peer.verify()?;
    let dir = Path::new(&peer.name).join(".git");
    for marker in [
        "MERGE_HEAD",
        "CHERRY_PICK_HEAD",
        "REVERT_HEAD",
        "rebase-apply",
        "rebase-merge",
        "sequencer",
        "BISECT_START",
    ] {
        ensure!(
            absent(&dir.join(marker))?,
            "operation in progress (.git/{marker})"
        );
    }
    Ok(())
}

// Check the actual merge result, including ignored files and symlink ancestors.
fn check_additions(peer: &Peer, head: &str, tree: &str) -> Result<()> {
    let added = peer.bytes(&[
        "diff-tree",
        "-r",
        "-z",
        "--name-only",
        "--no-renames",
        "--diff-filter=A",
        head,
        tree,
        "--",
    ])?;
    for item in added.split(|&b| b == 0).filter(|s| !s.is_empty()) {
        let path = Path::new(std::str::from_utf8(item).context("cannot check non-UTF-8 path")?);
        let mut current = Path::new(&peer.name).to_owned();
        let mut parts = path.components().peekable();
        while let Some(part) = parts.next() {
            ensure!(
                matches!(part, Component::Normal(_)),
                "unexpected path: {path:?}"
            );
            current.push(part);
            let meta = match fs::symlink_metadata(&current) {
                Ok(meta) => meta,
                Err(e) if e.kind() == io::ErrorKind::NotFound => break,
                Err(e) => return Err(e.into()),
            };
            ensure!(
                parts.peek().is_some() && meta.is_dir() && !host::is_link(&meta),
                "local path would be overwritten: {path:?}"
            );
        }
    }
    Ok(())
}

struct Checkout<'a> {
    peer: &'a Peer,
    base: String,
    head: String,
}

impl<'a> Checkout<'a> {
    fn open(peer: &'a Peer) -> Result<Self> {
        verify_checkout(peer)?;
        let base = peer.read(&["rev-parse", "--verify", "HEAD"])?;
        Ok(Self {
            peer,
            head: base.clone(),
            base,
        })
    }

    fn check_remote(&self) -> Result<()> {
        let reference = format!("refs/heads/{}", self.peer.branch);
        let remote =
            self.peer
                .read(&["ls-remote", "--exit-code", "--refs", "origin", &reference])?;
        ensure!(
            remote == format!("{}\t{reference}", self.base),
            "HEAD does not match origin/{}",
            self.peer.branch
        );
        Ok(())
    }

    fn pick(&mut self, row: &Row) -> Result<Option<&'static str>> {
        let peer = self.peer;
        let sha = row.head.as_deref().context("missing pull request head")?;
        peer.check(&[
            "fetch",
            "--quiet",
            "--no-tags",
            "--no-prune",
            "--no-recurse-submodules",
            "--refmap=",
            "origin",
            &format!("refs/pull/{}/head", row.number),
        ])?;
        ensure!(
            peer.read(&["rev-parse", "--verify", "FETCH_HEAD^{commit}"])? == sha,
            "pull request head changed"
        );
        let commits = peer.read(&[
            "rev-list",
            "--parents",
            "--max-count=2",
            &format!("{}..{sha}", self.base),
        ])?;
        if commits.split_ascii_whitespace().count() != 2 || !commits.starts_with(&format!("{sha} "))
        {
            return Ok(None);
        }
        let merge = peer
            .git()
            .args([
                "merge-tree",
                "--write-tree",
                "--no-messages",
                &format!("--merge-base={sha}^"),
                &self.head,
                sha,
            ])
            .stderr(Stdio::inherit())
            .output()?;
        if merge.status.code() == Some(1) {
            return Ok(Some("conflict"));
        }
        ensure!(merge.status.success(), "git merge-tree failed");
        let tree = std::str::from_utf8(&merge.stdout)?.trim_end();
        check_additions(peer, &self.head, tree)?;
        verify_checkout(peer)?;
        ensure!(
            peer.read(&["rev-parse", "HEAD"])? == self.head,
            "checkout changed during automerge"
        );
        if peer.read(&["rev-parse", "HEAD^{tree}"])? == tree {
            return Ok(Some("empty"));
        }
        let pick = peer
            .git()
            .args([
                "-c",
                "rerere.enabled=false",
                "cherry-pick",
                "--signoff",
                "--empty=drop",
                sha,
            ])
            .output()?;
        let after = peer.read(&["rev-parse", "HEAD"])?;
        if pick.status.success() {
            if after == self.head {
                return Ok(Some("empty"));
            }
            self.head = after;
            return Ok(Some("applied"));
        }
        // Never abort a different operation or roll back an earlier pick.
        if after == self.head
            && !absent(&Path::new(&peer.name).join(".git/CHERRY_PICK_HEAD"))?
            && peer.read(&["rev-parse", "CHERRY_PICK_HEAD"])? == sha
        {
            let conflict = !peer.bytes(&["ls-files", "--unmerged"])?.is_empty();
            peer.check(&["cherry-pick", "--abort"])?;
            if pick.status.code() == Some(1) && conflict {
                return Ok(Some("conflict"));
            }
        }
        io::stderr().write_all(&pick.stdout)?;
        io::stderr().write_all(&pick.stderr)?;
        bail!("cherry-pick failed ({})", pick.status)
    }
}

pub fn run(peers: &[Peer], gh_auth: bool) -> Result<()> {
    let mut checkouts = peers
        .iter()
        .map(|p| Checkout::open(p).with_context(|| p.name.clone()))
        .collect::<Result<Vec<_>>>()?;
    let rows = github::query(peers, Query::Automerge, gh_auth)?;
    // The base SHA in GitHub's response may be stale. Check every live tip first.
    for checkout in &checkouts {
        checkout
            .check_remote()
            .with_context(|| checkout.peer.name.clone())?;
    }
    let mut done = Vec::new();
    for mut row in rows {
        match checkouts[row.peer].pick(&row) {
            Ok(None) => continue,
            Ok(Some(class)) => {
                row.class = class;
                done.push(row);
            }
            Err(err) => {
                github::print(Query::Automerge, &done)?;
                return Err(err).context(row.reference);
            }
        }
    }
    github::print(Query::Automerge, &done)
}
