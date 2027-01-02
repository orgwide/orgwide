// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

mod automerge;
mod cli;
mod config;
mod git;
mod github;
mod host;
mod publish;

#[cfg(windows)]
extern crate openssl_sys;

use anyhow::{Context, Result};
use cli::Command;
use github::Query;
use std::{env, process::ExitCode};

fn run() -> Result<ExitCode> {
    let cli = cli::parse();
    env::set_current_dir(&cli.directory).with_context(|| cli.directory.display().to_string())?;
    let workspace = config::load(&cli.config)?;
    let peers = &workspace.peers;
    let command = cli.command;
    match command {
        Command::Issues(_) | Command::Prs(_) => {
            let query = if matches!(command, Command::Issues(_)) {
                Query::Issues
            } else {
                Query::Prs
            };
            github::print(query, &github::query(peers, query, cli.gh_auth)?)
        }
        Command::Automerge(_) => automerge::run(peers, cli.gh_auth),
        Command::Release(args) => workspace.coordinate(&cli.config, "release", &args.version),
        Command::Push(cli::Push {
            version: Some(version),
        }) => workspace.coordinate(&cli.config, "push", &version),
        Command::Publish(args) if workspace.coordinator.is_some() => {
            workspace.coordinate(&cli.config, "publish", &args.version)
        }
        Command::Publish(args) => publish::run(peers, &workspace.publish, &args.version),
        _ => {
            let mut status = ExitCode::SUCCESS;
            for peer in peers {
                if let Err(err) = peer.run(&command) {
                    eprintln!("orgwide: {}: {err:#}", peer.name);
                    status = ExitCode::FAILURE;
                }
            }
            return Ok(status);
        }
    }?;
    Ok(ExitCode::SUCCESS)
}

fn main() -> ExitCode {
    match run() {
        Ok(status) => status,
        Err(err) => {
            eprintln!("orgwide: {err:#}");
            ExitCode::FAILURE
        }
    }
}
