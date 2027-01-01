// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

mod cli;
mod config;
mod git;
mod host;

use anyhow::{Context, Result};
use std::{env, process::ExitCode};

fn run() -> Result<ExitCode> {
    let (cli, command) = cli::parse();
    env::set_current_dir(&cli.directory).with_context(|| cli.directory.display().to_string())?;
    let peers = config::load(&cli.config)?;
    let mut status = ExitCode::SUCCESS;
    for peer in &peers {
        if let Err(err) = peer.run(&command) {
            eprintln!("orgwide: {}: {err:#}", peer.name);
            status = ExitCode::FAILURE;
        }
    }
    Ok(status)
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
