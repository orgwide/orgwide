// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

use crate::{cli::Command, config::Peer};
use anyhow::{Context, Result, bail, ensure};
use std::{
    fs,
    io::{self, Write},
    path::Path,
    process::{self, Stdio},
};

pub fn git(dir: &str) -> process::Command {
    command("git", dir)
}

pub fn command(program: &str, dir: &str) -> process::Command {
    let mut cmd = process::Command::new(program);
    cmd.current_dir(dir).env("LC_ALL", "C");
    for name in [
        "GIT_DIR",
        "GIT_WORK_TREE",
        "GIT_COMMON_DIR",
        "GIT_INDEX_FILE",
        "GIT_CONFIG",
        "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    ] {
        cmd.env_remove(name);
    }
    cmd
}

fn plain_directory(path: &Path) -> Result<bool> {
    match fs::symlink_metadata(path) {
        Ok(meta) => {
            ensure!(
                meta.is_dir() && !crate::host::is_link(&meta),
                "{}: expected a directory, not a symlink",
                path.display()
            );
            Ok(true)
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(e) => Err(e.into()),
    }
}

pub fn release_version(version: &str) -> bool {
    version.split('.').count() == 3
        && version
            .split('.')
            .all(|s| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit()))
}

impl Peer {
    pub fn git(&self) -> process::Command {
        git(&self.name)
    }

    pub fn bytes(&self, args: &[&str]) -> Result<Vec<u8>> {
        let output = self
            .git()
            .args(args)
            .stdin(Stdio::null())
            .stderr(Stdio::inherit())
            .output()?;
        ensure!(
            output.status.success(),
            "git {} failed ({})",
            args[0],
            output.status
        );
        Ok(output.stdout)
    }

    pub fn read(&self, args: &[&str]) -> Result<String> {
        let mut result = String::from_utf8(self.bytes(args)?)?;
        if result.ends_with('\n') {
            result.pop();
        }
        Ok(result)
    }

    pub fn check(&self, args: &[&str]) -> Result<()> {
        let status = self.git().args(args).status()?;
        ensure!(status.success(), "git {} failed ({status})", args[0]);
        Ok(())
    }

    fn origin(&self) -> Result<()> {
        let path = Path::new(&self.name);
        ensure!(plain_directory(path)?, "missing checkout");
        ensure!(
            plain_directory(&path.join(".git"))?,
            "expected an independent clone"
        );
        let top = self.read(&["rev-parse", "--show-toplevel"])?;
        ensure!(
            path.canonicalize()? == Path::new(&top).canonicalize()?,
            "unexpected worktree root"
        );
        let urls = self.bytes(&["config", "--null", "--get-all", "remote.origin.url"])?;
        ensure!(
            urls == format!("{}\0", self.url).as_bytes(),
            "expected exactly one matching origin URL"
        );
        Ok(())
    }

    fn clean(&self) -> Result<()> {
        ensure!(
            self.read(&["symbolic-ref", "--quiet", "HEAD"])
                .context("detached HEAD")?
                == format!("refs/heads/{}", self.branch),
            "expected branch {}",
            self.branch
        );
        let upstream = self
            .read(&["rev-parse", "--symbolic-full-name", "@{upstream}"])
            .context("missing upstream")?;
        ensure!(
            upstream == format!("refs/remotes/origin/{}", self.branch)
                && self.read(&[
                    "for-each-ref",
                    "--format=%(upstream:remotename) %(upstream:remoteref)",
                    &format!("refs/heads/{}", self.branch),
                ])? == format!("origin refs/heads/{}", self.branch),
            "expected upstream origin/{}",
            self.branch
        );
        ensure!(
            self.bytes(&[
                "--no-optional-locks",
                "status",
                "--porcelain",
                "--untracked-files=normal",
                "--ignore-submodules=none"
            ])?
            .is_empty(),
            "local changes"
        );
        Ok(())
    }

    pub fn verify(&self) -> Result<()> {
        self.origin()?;
        self.clean()
    }

    pub fn verify_push_url(&self) -> Result<()> {
        ensure!(
            self.read(&["remote", "get-url", "--push", "--all", "origin"])? == self.url,
            "expected exactly one matching origin push URL"
        );
        Ok(())
    }

    fn guard_releases(&self) -> Result<()> {
        let dir = Path::new(&self.name).join(".git/releases");
        if !plain_directory(&dir)? {
            return Ok(());
        }
        for entry in fs::read_dir(dir)? {
            let entry = entry?;
            let Some(version) = entry.file_name().to_str().map(str::to_owned) else {
                continue;
            };
            if !release_version(&version) || !plain_directory(&entry.path())? {
                continue;
            }
            let tag = format!("refs/tags/{version}");
            let oid = self.read(&["rev-parse", "--verify", &tag])?;
            let status = self
                .git()
                .args([
                    "merge-base",
                    "--is-ancestor",
                    &format!("{tag}^{{commit}}"),
                    "HEAD",
                ])
                .status()?;
            if status.code() == Some(1) {
                continue;
            }
            ensure!(status.success(), "cannot verify ancestry of {tag}");
            let remote = self.read(&["ls-remote", "--refs", "origin", &tag])?;
            ensure!(
                remote == format!("{oid}\t{tag}"),
                "prepared release {version}: push the branch and its tag together"
            );
        }
        Ok(())
    }

    pub fn run(&self, command: &Command) -> Result<()> {
        let Self { name, url, branch } = self;
        let reference = format!("refs/heads/{branch}");
        if !plain_directory(Path::new(name))? {
            match command {
                Command::Status(_) => println!("{name}: missing"),
                Command::Init(_) => {
                    ensure!(
                        git(".")
                            .args(["ls-remote", "--exit-code", "--heads", "--", url, &reference])
                            .stdout(Stdio::null())
                            .status()?
                            .success(),
                        "cannot find branch {branch}"
                    );
                    ensure!(
                        git(".")
                            .args([
                                "clone", "--origin", "origin", "--branch", branch, "--", url, name
                            ])
                            .status()?
                            .success(),
                        "clone failed"
                    );
                }
                _ => bail!("missing checkout"),
            }
            return Ok(());
        }
        self.origin()?;
        match command {
            Command::Init(_) => println!("{name}: already present"),
            Command::Status(_) => {
                print!("{name}: ");
                io::stdout().flush()?;
                self.check(&[
                    "--no-optional-locks",
                    "status",
                    "--short",
                    "--branch",
                    "--ahead-behind",
                    "--untracked-files=normal",
                    "--ignore-submodules=none",
                ])?;
            }
            Command::Verify(_) | Command::Push(_) => {
                self.clean()?;
                self.verify_push_url()?;
                if matches!(command, Command::Push(_)) {
                    self.guard_releases()?;
                    println!("{name}: pushing {branch}");
                    self.check(&[
                        "-c",
                        "remote.origin.mirror=false",
                        "push",
                        "--no-force",
                        "--no-follow-tags",
                        "--recurse-submodules=no",
                        "origin",
                        &format!("{reference}:{reference}"),
                    ])?;
                }
            }
            Command::Pull(_) => {
                self.clean()?;
                let upstream = format!("refs/remotes/origin/{branch}");
                println!("{name}: updating {branch}");
                self.check(&[
                    "fetch",
                    "--no-tags",
                    "--no-prune",
                    "--no-recurse-submodules",
                    "--refmap=",
                    "origin",
                    &format!("{reference}:{upstream}"),
                ])?;
                self.check(&[
                    "merge",
                    "--ff-only",
                    "--no-squash",
                    "--no-autostash",
                    "--no-overwrite-ignore",
                    &upstream,
                ])?;
            }
            _ => unreachable!(),
        }
        Ok(())
    }
}
