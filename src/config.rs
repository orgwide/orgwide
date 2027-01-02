// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

use crate::{git::git, host};
use anyhow::{Context, Result, bail, ensure};
use kdl::{KdlDocument, KdlNode};
use std::{env, fs, path::Path};

pub struct Peer {
    pub name: String,
    pub url: String,
    pub branch: String,
}

pub struct Workspace {
    pub peers: Vec<Peer>,
    pub publish: Vec<usize>,
    pub coordinator: Option<usize>,
}

pub fn load(path: &Path) -> Result<Workspace> {
    let path = env::current_dir()?.join(path);
    let meta = fs::symlink_metadata(&path).with_context(|| path.display().to_string())?;
    ensure!(
        meta.is_file() && !host::is_link(&meta),
        "{}: expected a regular file, not a symlink",
        path.display()
    );
    let text = fs::read_to_string(&path).with_context(|| path.display().to_string())?;
    Parser {
        path: &path,
        text: &text,
    }
    .parse()
}

const NEWLINES: [char; 7] = [
    '\r', '\n', '\u{85}', '\u{b}', '\u{c}', '\u{2028}', '\u{2029}',
];

fn single_line(s: &str) -> bool {
    !s.contains(char::is_control) && !s.contains(['\u{2028}', '\u{2029}'])
}

struct Parser<'a> {
    path: &'a Path,
    text: &'a str,
}

impl Parser<'_> {
    fn position(&self, offset: usize) -> String {
        let before = &self.text[..self.text.floor_char_boundary(offset)];
        let line = before.matches(NEWLINES).count() + 1 - before.matches("\r\n").count();
        let tail = before
            .rsplit_once(NEWLINES)
            .map_or(before, |(_, tail)| tail);
        let column = tail.chars().count() + 1;
        format!("{}:{line}:{column}", self.path.display())
    }

    fn within<T>(&self, node: &KdlNode, check: impl FnOnce() -> Result<T>) -> Result<T> {
        let position = || self.position(node.span().offset());
        ensure!(node.ty().is_none(), "{}: unexpected annotation", position());
        ensure!(
            node.name().repr().is_none_or(single_line),
            "{}: expected a single-line node name",
            position()
        );
        check().with_context(position)
    }

    fn parse(&self) -> Result<Workspace> {
        if let Some(offset) = self.text.find('\0') {
            bail!("{}: unexpected NUL", self.position(offset));
        }
        let document = KdlDocument::parse_v2(self.text).map_err(|error| {
            let Some(d) = error.diagnostics.first().cloned() else {
                return anyhow::Error::new(error).context(self.position(0));
            };
            let position = self.position(d.span.offset());
            anyhow::Error::new(d).context(position)
        })?;
        let mut peers = Vec::new();
        let mut release = None;
        for node in document.nodes() {
            match node.name().value() {
                "peer" => peers.push(self.peer(node, &peers)?),
                "release" => self.within(node, || {
                    ensure!(release.is_none(), "duplicate release");
                    ensure!(node.entries().is_empty(), "release takes no arguments");
                    release = Some(block(node)?);
                    Ok(())
                })?,
                name => {
                    let position = self.position(node.span().offset());
                    bail!("{position}: unknown node {name:?}");
                }
            }
        }
        ensure!(!peers.is_empty(), "{}: no peers", self.position(0));

        let mut publish = Vec::new();
        let mut coordinator = None;
        let fields = release.unwrap_or_default();
        for node in fields {
            self.within(node, || {
                let field = node.name().value();
                ensure!(
                    matches!(field, "publish" | "coordinator"),
                    "unknown release field {field:?}"
                );
                let name = field_value(node)?;
                let index = peers
                    .iter()
                    .position(|peer| peer.name == name)
                    .with_context(|| format!("undefined peer {name:?}"))?;
                if field == "coordinator" {
                    ensure!(
                        coordinator.replace(index).is_none(),
                        "duplicate coordinator"
                    );
                } else {
                    ensure!(!publish.contains(&index), "duplicate publish {name:?}");
                    publish.push(index);
                }
                Ok(())
            })?;
        }
        if let Some(first) = fields.first() {
            ensure!(
                !publish.is_empty(),
                "{}: coordinator requires publishers",
                self.position(first.span().offset())
            );
        }
        Ok(Workspace {
            peers,
            publish,
            coordinator,
        })
    }

    fn peer(&self, node: &KdlNode, peers: &[Peer]) -> Result<Peer> {
        let (name, fields) = self.within(node, || {
            let name = argument(node)?;
            ensure!(
                name.starts_with(|c: char| c.is_ascii_alphanumeric())
                    && name
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b)),
                "invalid peer name: {name:?}"
            );
            if let Some(peer) = peers.iter().find(|p| p.name.eq_ignore_ascii_case(name)) {
                ensure!(peer.name == name, "ambiguous peer name: {name}");
                bail!("duplicate peer {name}");
            }
            Ok((name, block(node)?))
        })?;
        let mut url = None;
        let mut branch = None;
        for field in fields {
            self.within(field, || {
                let key = field.name().value();
                let value = field_value(field)?;
                let slot = match key {
                    "url" => {
                        ensure!(
                            !value.starts_with('-')
                                && (Path::new(value).is_absolute() || value.contains(':')),
                            "expected a URL or absolute path"
                        );
                        &mut url
                    }
                    "branch" => {
                        ensure!(
                            value != "HEAD"
                                && !value.starts_with('-')
                                && git(".")
                                    .args(["check-ref-format", &format!("refs/heads/{value}")])
                                    .status()?
                                    .success(),
                            "invalid branch"
                        );
                        &mut branch
                    }
                    _ => bail!("unknown peer field {key:?}"),
                };
                ensure!(slot.replace(value).is_none(), "duplicate {key}");
                Ok(())
            })?;
        }
        let Some((url, branch)) = url.zip(branch) else {
            let position = self.position(node.span().offset());
            bail!("{position}: {name}: need both url and branch");
        };
        Ok(Peer {
            name: name.into(),
            url: url.into(),
            branch: branch.into(),
        })
    }
}

fn block(node: &KdlNode) -> Result<&[KdlNode]> {
    node.children()
        .map(KdlDocument::nodes)
        .filter(|nodes| !nodes.is_empty())
        .with_context(|| format!("{} requires a nonempty block", node.name().value()))
}

fn field_value(node: &KdlNode) -> Result<&str> {
    ensure!(node.children().is_none(), "unexpected block");
    argument(node)
}

fn argument(node: &KdlNode) -> Result<&str> {
    let name = node.name().value();
    let [entry] = node.entries() else {
        bail!("{name} requires one string");
    };
    ensure!(entry.name().is_none(), "unexpected property");
    ensure!(entry.ty().is_none(), "unexpected annotation");
    let value = entry
        .value()
        .as_string()
        .with_context(|| format!("{name} requires a string"))?;
    ensure!(
        !value.is_empty()
            && single_line(value)
            && entry.format().is_none_or(|f| single_line(&f.value_repr)),
        "{name} requires a nonempty single-line string without control characters"
    );
    Ok(value)
}
