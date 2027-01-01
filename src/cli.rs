// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

use argh::FromArgs;
use std::{env, path::PathBuf, process};

/// Manage a group of Git repositories.
#[derive(FromArgs)]
pub struct Cli {
    /// directory containing peer checkouts (default: current directory)
    #[argh(option, short = 'C', default = "PathBuf::from(\".\")")]
    pub directory: PathBuf,
    /// workspace file relative to the checkout directory (default: orgwide.kdl)
    #[argh(option, default = "PathBuf::from(\"orgwide.kdl\")")]
    pub config: PathBuf,
    /// use gh auth token for GitHub requests
    #[argh(switch)]
    pub gh_auth: bool,
    /// print the version and exit
    #[argh(switch)]
    version: bool,
    #[argh(subcommand)]
    command: Option<Command>,
}

#[derive(FromArgs)]
#[argh(subcommand)]
pub enum Command {
    Init(Init),
    Status(Status),
    Verify(Verify),
    Pull(Pull),
    Push(Push),
    Publish(Publish),
    Issues(Issues),
    Prs(Prs),
    Automerge(Automerge),
}

/// Clone missing repositories.
#[derive(FromArgs)]
#[argh(subcommand, name = "init")]
pub struct Init {}

/// Show branch status and local changes.
#[derive(FromArgs)]
#[argh(subcommand, name = "status")]
pub struct Status {}

/// Check origins, branches, upstreams and clean checkouts.
#[derive(FromArgs)]
#[argh(subcommand, name = "verify")]
pub struct Verify {}

/// Fast-forward configured branches.
#[derive(FromArgs)]
#[argh(subcommand, name = "pull")]
pub struct Pull {}

/// Push configured branches without tags.
#[derive(FromArgs)]
#[argh(subcommand, name = "push")]
pub struct Push {}

/// Publish a signed release in the configured order.
#[derive(FromArgs)]
#[argh(subcommand, name = "publish")]
pub struct Publish {
    /// release tag (X.Y.Z)
    #[argh(positional)]
    pub version: String,
}

/// List open GitHub issues.
#[derive(FromArgs)]
#[argh(subcommand, name = "issues")]
pub struct Issues {}

/// List open GitHub pull requests.
#[derive(FromArgs)]
#[argh(subcommand, name = "prs")]
pub struct Prs {}

/// Apply eligible Dependabot pull requests locally.
#[derive(FromArgs)]
#[argh(subcommand, name = "automerge")]
pub struct Automerge {}

fn usage(message: &str) -> ! {
    eprintln!("orgwide: {message}\nTry 'orgwide --help'.");
    process::exit(2)
}

pub fn parse() -> (Cli, Command) {
    let args: Vec<_> = env::args_os()
        .skip(1)
        .map(|s| {
            s.into_string()
                .unwrap_or_else(|_| usage("invalid UTF-8 argument"))
        })
        .collect();
    let args: Vec<_> = args.iter().map(String::as_str).collect();
    let mut cli = Cli::from_args(&["orgwide"], &args).unwrap_or_else(|exit| {
        if exit.status.is_err() {
            usage(&exit.output);
        }
        println!("{}", exit.output);
        process::exit(0)
    });
    if cli.version {
        if args.len() != 1 {
            usage("--version takes no other arguments");
        }
        println!("orgwide {}", env!("CARGO_PKG_VERSION"));
        process::exit(0);
    }
    let command = cli
        .command
        .take()
        .unwrap_or_else(|| usage("missing command"));
    if cli.gh_auth
        && !matches!(
            command,
            Command::Issues(_) | Command::Prs(_) | Command::Automerge(_)
        )
    {
        usage("--gh-auth requires issues, prs or automerge");
    }
    (cli, command)
}
