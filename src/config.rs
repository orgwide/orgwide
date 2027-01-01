// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

use crate::{git::git, host};
use anyhow::{Context, Result, bail, ensure};
use std::{env, fs, path::Path};

pub struct Peer {
    pub name: String,
    pub url: String,
    pub branch: String,
}

pub fn load(path: &Path) -> Result<Vec<Peer>> {
    let path = env::current_dir()?.join(path);
    let meta = fs::symlink_metadata(&path).with_context(|| path.display().to_string())?;
    ensure!(
        meta.is_file() && !host::is_link(&meta),
        "{}: expected a regular file, not a symlink",
        path.display()
    );
    let config = git(".")
        .args(["config", "--file"])
        .arg(&path)
        .args(["--no-includes", "--null", "--list"])
        .output()?;
    ensure!(
        config.status.success(),
        "cannot read {}: {}",
        path.display(),
        String::from_utf8_lossy(&config.stderr)
    );
    let mut peers = Vec::<Peer>::new();
    for entry in std::str::from_utf8(&config.stdout)?.split_terminator('\0') {
        let (key, value) = entry
            .split_once('\n')
            .context("missing configuration value")?;
        let (name, field) = key
            .strip_prefix("peer.")
            .and_then(|s| s.rsplit_once('.'))
            .with_context(|| format!("invalid peer key: {key:?}"))?;
        ensure!(
            name.starts_with(|c: char| c.is_ascii_alphanumeric())
                && name
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b)),
            "invalid peer name: {name:?}"
        );
        ensure!(
            !value.is_empty() && !value.contains(['\n', '\r']),
            "expected a single-line value for {key}"
        );
        let peer = if let Some(p) = peers.iter_mut().find(|p| p.name.eq_ignore_ascii_case(name)) {
            ensure!(p.name == name, "ambiguous peer name: {name}");
            p
        } else {
            peers.push_mut(Peer {
                name: name.into(),
                url: String::new(),
                branch: String::new(),
            })
        };
        let slot = match field {
            "url" => {
                ensure!(
                    !value.starts_with('-')
                        && (Path::new(value).is_absolute() || value.contains(':')),
                    "{key}: expected a URL or absolute path"
                );
                &mut peer.url
            }
            "branch" => {
                ensure!(
                    value != "HEAD"
                        && !value.starts_with('-')
                        && git(".")
                            .args(["check-ref-format", &format!("refs/heads/{value}")])
                            .status()?
                            .success(),
                    "{key}: invalid branch"
                );
                &mut peer.branch
            }
            _ => bail!("invalid peer key: {key}"),
        };
        ensure!(slot.is_empty(), "duplicate {key}");
        *slot = value.into();
    }
    ensure!(!peers.is_empty(), "no peers in {}", path.display());
    for peer in &peers {
        ensure!(
            !peer.url.is_empty() && !peer.branch.is_empty(),
            "{}: need both url and branch",
            peer.name
        );
    }
    Ok(peers)
}
