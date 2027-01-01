// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

use std::collections::BTreeMap;
use std::env;
use std::io::{self, IsTerminal, Write};
use std::process::Command;
use std::time::Duration;

use anyhow::{Context, Result, bail, ensure};
use curl::easy::{Easy, List, SslOpt};
use serde::Deserialize;

use crate::config::Peer;

const MAX_PAGES: usize = 100;
const MAX_PAGE_BYTES: usize = 16 * 1024 * 1024;
const ISSUE_CLASSES: [&str; 6] = [
    "bug",
    "dependencies",
    "documentation",
    "enhancement",
    "question",
    "unclassified",
];
const PR_CLASSES: [&str; 3] = ["draft", "dependabot", "regular"];

#[derive(Clone, Copy, PartialEq)]
pub enum Query {
    Issues,
    Prs,
    Automerge,
}

pub struct Row {
    pub peer: usize,
    pub number: u64,
    pub head: Option<String>,
    pub class: &'static str,
    pub reference: String,
    repo: String,
    title: String,
}

fn repository(url: &str) -> Option<String> {
    let url = url.to_ascii_lowercase();
    let path = [
        "git@github.com:",
        "ssh://git@github.com/",
        "https://github.com/",
    ]
    .iter()
    .find_map(|prefix| url.strip_prefix(prefix))?;
    let path = path.strip_suffix('/').unwrap_or(path);
    let path = path
        .strip_suffix(".git")
        .filter(|p| !p.ends_with('/'))
        .unwrap_or(path);
    let (owner, name) = path.split_once('/')?;
    let valid = |b: u8| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-');
    if owner.is_empty()
        || !owner.bytes().all(valid)
        || matches!(name, "" | "." | "..")
        || !name.bytes().all(|b| valid(b) || b == b'.')
    {
        return None;
    }
    Some(path.to_owned())
}

fn token(gh_auth: bool) -> Result<Option<String>> {
    if gh_auth {
        let output = Command::new("gh")
            .args(["auth", "token", "--hostname", "github.com"])
            .output()
            .context("cannot run gh auth token")?;
        ensure!(
            output.status.success(),
            "gh auth token failed: {}",
            output.status
        );
        let mut token = String::from_utf8(output.stdout).context("invalid gh auth token")?;
        token.truncate(token.trim_end_matches(['\r', '\n']).len());
        ensure!(!token.is_empty(), "gh auth token returned an empty token");
        return Ok(Some(token));
    }
    for key in ["GH_TOKEN", "GITHUB_TOKEN"] {
        if let Some(value) = env::var_os(key).filter(|s| !s.is_empty()) {
            let token = value
                .into_string()
                .ok()
                .with_context(|| format!("invalid {key}"))?;
            return Ok(Some(token));
        }
    }
    Ok(None)
}

struct Client {
    easy: Easy,
    rate_limited: bool,
}

impl Client {
    fn new(gh_auth: bool) -> Result<Self> {
        let mut easy = Easy::new();
        let version = curl::Version::get();
        let backend = version.ssl_version().unwrap_or("none");
        ensure!(
            backend.starts_with("OpenSSL/"),
            "libcurl requires OpenSSL, found {backend}"
        );
        easy.ssl_options(SslOpt::new().native_ca(cfg!(any(windows, target_os = "macos"))))?;
        easy.ssl_version(curl::easy::SslVersion::Tlsv12)?;
        easy.connect_timeout(Duration::from_secs(10))?;
        easy.timeout(Duration::from_secs(60))?;
        easy.useragent("orgwide")?;
        let mut headers = List::new();
        headers.append("Accept: application/vnd.github+json")?;
        if let Some(token) = token(gh_auth)? {
            ensure!(
                token.bytes().all(|b| b.is_ascii_graphic()),
                "invalid GitHub token"
            );
            headers.append(&format!("Authorization: Bearer {token}"))?;
        }
        easy.http_headers(headers)?;
        Ok(Self {
            easy,
            rate_limited: false,
        })
    }
}

#[derive(Default)]
struct Headers {
    next: bool,
    exhausted: bool,
    reset: Option<u64>,
    retry_after: Option<u64>,
}

impl Headers {
    fn read(&mut self, line: &[u8]) {
        let Ok(line) = std::str::from_utf8(line) else {
            return;
        };
        if line.starts_with("HTTP/") {
            *self = Self::default();
        }
        let Some((name, value)) = line.split_once(':') else {
            return;
        };
        let value = value.trim();
        match name.to_ascii_lowercase().as_str() {
            "link" => self.next |= value.contains("rel=\"next\""),
            "x-ratelimit-remaining" => self.exhausted = value == "0",
            "x-ratelimit-reset" => self.reset = value.parse().ok(),
            "retry-after" => self.retry_after = value.parse().ok(),
            _ => {}
        }
    }
}

impl Client {
    fn page(&mut self, url: &str) -> Result<(Vec<Item>, bool)> {
        self.easy.url(url)?;
        let mut body = Vec::new();
        let mut headers = Headers::default();
        let mut oversized = false;
        let result = {
            let mut transfer = self.easy.transfer();
            transfer.header_function(|line| {
                headers.read(line);
                true
            })?;
            transfer.write_function(|data| {
                if body.len() + data.len() > MAX_PAGE_BYTES {
                    oversized = true;
                    return Ok(0);
                }
                body.extend_from_slice(data);
                Ok(data.len())
            })?;
            transfer.perform()
        };
        ensure!(!oversized, "GitHub page exceeds {MAX_PAGE_BYTES} bytes");
        result?;
        let status = self.easy.response_code()?;
        self.rate_limited = status == 429
            || (status == 403
                && (headers.exhausted
                    || headers.retry_after.is_some()
                    || String::from_utf8_lossy(&body)
                        .to_ascii_lowercase()
                        .contains("rate limit")));
        if self.rate_limited {
            let wait = match (headers.retry_after, headers.reset) {
                (Some(seconds), _) => format!("; retry after {seconds} seconds"),
                (_, Some(reset)) => format!("; resets at Unix time {reset}"),
                _ => String::new(),
            };
            bail!("GitHub API rate limit exceeded (HTTP {status}){wait}");
        }
        ensure!(status == 200, "GitHub API returned HTTP {status}");
        let items: Vec<Item> = serde_json::from_slice(&body).context("invalid GitHub page")?;
        ensure!(items.len() <= 100, "more than 100 items on a GitHub page");
        Ok((items, headers.next))
    }

    fn fetch(
        &mut self,
        query: Query,
        repo: &str,
        name: &str,
        peer: usize,
        branch: &str,
    ) -> Result<BTreeMap<u64, Row>> {
        let endpoint = match query {
            Query::Issues => "issues",
            Query::Prs | Query::Automerge => "pulls",
        };
        let mut rows = BTreeMap::new();
        for n in 1..=MAX_PAGES {
            // Never send the bearer token to a URL supplied by a Link header.
            let url = format!(
                "https://api.github.com/repos/{repo}/{endpoint}?state=open&per_page=100&page={n}"
            );
            let (items, next) = self.page(&url).with_context(|| format!("page {n}"))?;
            for item in items {
                if let Some(row) = item.row(query, peer, repo, name, branch)? {
                    rows.insert(row.number, row);
                }
            }
            if !next {
                return Ok(rows);
            }
        }
        bail!("exceeded {MAX_PAGES} GitHub pages")
    }
}

#[derive(Deserialize)]
struct Item {
    number: Option<u64>,
    title: Option<String>,
    #[serde(default, deserialize_with = "present")]
    pull_request: bool,
    labels: Option<Vec<Label>>,
    draft: Option<bool>,
    user: Option<User>,
    head: Option<Head>,
    base: Option<Base>,
}

fn present<'de, D: serde::Deserializer<'de>>(field: D) -> Result<bool, D::Error> {
    serde::de::IgnoredAny::deserialize(field)?;
    Ok(true)
}

#[derive(Deserialize)]
struct Label {
    name: String,
}

#[derive(Deserialize)]
struct User {
    login: String,
}

#[derive(Deserialize)]
struct Head {
    repo: Option<Source>,
    sha: Option<String>,
}

#[derive(Deserialize)]
struct Source {
    full_name: String,
}

#[derive(Deserialize)]
struct Base {
    r#ref: String,
}

impl Item {
    fn class(&self, query: Query) -> Result<&'static str> {
        if query == Query::Issues {
            let labels = self.labels.as_ref().context("missing issue labels")?;
            for class in ISSUE_CLASSES {
                if labels
                    .iter()
                    .any(|label| label.name.eq_ignore_ascii_case(class))
                {
                    return Ok(class);
                }
            }
            return Ok("unclassified");
        }
        let author = self.user.as_ref().map(|user| user.login.as_str());
        Ok(match (self.draft, author) {
            (Some(true), _) => "draft",
            (_, Some("dependabot[bot]")) => "dependabot",
            _ => "regular",
        })
    }

    fn row(
        self,
        query: Query,
        peer: usize,
        repo: &str,
        name: &str,
        branch: &str,
    ) -> Result<Option<Row>> {
        if query == Query::Issues && self.pull_request {
            return Ok(None);
        }
        let number = self.number.context("missing number")?;
        ensure!(
            (1..=9_007_199_254_740_991).contains(&number),
            "invalid number"
        );
        let class = self.class(query)?;
        let mut head = None;
        if query == Query::Automerge {
            let source = self.head.as_ref().and_then(|h| h.repo.as_ref());
            if self.draft != Some(false)
                || class != "dependabot"
                || !source.is_some_and(|s| s.full_name.eq_ignore_ascii_case(repo))
                || !self.base.is_some_and(|b| b.r#ref == branch)
            {
                return Ok(None);
            }
            head = self.head.and_then(|h| h.sha);
            ensure!(
                head.as_ref().is_some_and(|sha| matches!(sha.len(), 40 | 64)
                    && sha.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))),
                "#{number}: invalid head"
            );
        }
        let title = self.title.context("missing title")?.replace(
            |c: char| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}'),
            " ",
        );
        Ok(Some(Row {
            peer,
            number,
            head,
            class,
            reference: format!("{name}#{number}"),
            repo: repo.to_owned(),
            title,
        }))
    }
}

pub fn query(peers: &[Peer], query: Query, gh_auth: bool) -> Result<Vec<Row>> {
    let mut repos = BTreeMap::new();
    for (i, peer) in peers.iter().enumerate() {
        let repo = repository(&peer.url).with_context(|| {
            format!("{}: expected a GitHub.com SSH or HTTPS peer URL", peer.name)
        })?;
        repos.entry(repo).or_insert(i);
    }
    ensure!(
        query != Query::Automerge || repos.len() == peers.len(),
        "duplicate automerge repository"
    );
    let mut owners = repos.keys().filter_map(|repo| repo.split('/').next());
    let full = owners
        .next()
        .is_some_and(|first| owners.any(|owner| owner != first));
    let mut client = Client::new(gh_auth)?;
    let mut rows = Vec::new();
    let mut errors = Vec::new();
    for (repo, i) in repos {
        let name = if full {
            &repo
        } else {
            repo.split_once('/').unwrap().1
        };
        match client.fetch(query, &repo, name, i, &peers[i].branch) {
            Ok(found) => rows.extend(found.into_values()),
            Err(error) => {
                errors.push(format!("{repo}: query failed: {error:#}"));
                if client.rate_limited {
                    break;
                }
            }
        }
    }
    ensure!(errors.is_empty(), "{}", errors.join("\n"));
    let classes = if query == Query::Issues {
        &ISSUE_CLASSES[..]
    } else {
        &PR_CLASSES[..]
    };
    // Stable sort preserves repository and numeric order within each class.
    rows.sort_by_key(|row| classes.iter().position(|&class| class == row.class));
    Ok(rows)
}

pub fn print(query: Query, rows: &[Row]) -> Result<()> {
    if rows.is_empty() {
        return Ok(());
    }
    let (heading, path, column) = match query {
        Query::Issues => ("ISSUE", "issues", "CLASS"),
        Query::Prs => ("PR", "pull", "CLASS"),
        Query::Automerge => ("PR", "pull", "RESULT"),
    };
    let mut width = heading.len();
    let mut class_width = column.len();
    for row in rows {
        width = width.max(row.reference.len());
        class_width = class_width.max(row.class.len());
    }
    let mut out = io::stdout().lock();
    let terminal = out.is_terminal();
    let header = format!("{heading:<width$}  {column:<class_width$}  TITLE");
    if terminal {
        writeln!(out, "\x1b[1m{header}\x1b[0m")?;
    } else {
        writeln!(out, "{header}")?;
    }
    for row in rows {
        if terminal {
            write!(
                out,
                "\x1b]8;;https://github.com/{}/{path}/{}\x1b\\{}\x1b]8;;\x1b\\",
                row.repo, row.number, row.reference
            )?;
        } else {
            write!(out, "{}", row.reference)?;
        }
        let gap = width - row.reference.len() + 2;
        writeln!(out, "{:gap$}{:<class_width$}  {}", "", row.class, row.title)?;
    }
    out.flush()?;
    Ok(())
}
