# Orgwide

Orgwide manages Git repositories that share a workspace. List the repositories
and branches in one file, then check their status, pull changes or review
open GitHub issues and pull requests across the workspace.

## Installation

Install Git and [download Orgwide][releases] for Linux or Windows (x64 or
ARM64) or macOS (Apple Silicon). With Node.js 18 or later, you can install
the same binary through npm:

```sh
npm install --global @orgwide/orgwide
```

On Linux, install FUSE or set `APPIMAGE_EXTRACT_AND_RUN=1` to run the
AppImage without mounting it.
On macOS and Windows, extract the archive and keep the shared libraries
beside the executable.

See [Build and package Orgwide](docs/build.md) to build from source.

## Get started

Create `peers.config` in the directory where you want the checkouts.
Add one section per repository. The section name is the checkout directory:

```ini
[peer "orgwide"]
    url = https://github.com/orgwide/orgwide.git
    branch = main
```

Run these commands in the same directory:

```sh
orgwide status
orgwide init
orgwide verify
```

In an empty workspace, `status` reports `orgwide: missing`. `init` clones
the `main` branch into `orgwide/`. `verify` checks the remote URLs, branch,
upstream and working tree without contacting the remote.

Run `orgwide pull` to fast-forward the configured branches. Orgwide does
not merge divergent branches or stash local changes.

Use only trusted configuration files and repositories. Each URL can also
be an absolute local path. Existing checkouts must have a single matching
origin URL.

If a project tracks its own peer list, specify the file relative to the
workspace:

```sh
orgwide -C ~/work --config project/peers.config status
```

## GitHub

List open issues and pull requests without cloning the repositories.
Use GitHub.com SSH or HTTPS URLs. Public queries work anonymously.
For authentication, set `GH_TOKEN` or `GITHUB_TOKEN`, or use the GitHub CLI:

```sh
orgwide --gh-auth issues
orgwide --gh-auth prs
orgwide --gh-auth automerge
```

Orgwide sorts listings by category, repository and number. If a query
fails, it reports the error instead of showing partial results.

`automerge` cherry-picks eligible Dependabot updates locally and protects
ignored files. It requires Git 2.45 or later and clean checkouts at the
remote branch tips. Review and test the signed-off commits before pushing.

See [orgwide(1)](man/man1/orgwide.1) for configuration and command details.
The [Landstrip example](examples/landstrip/README.md) shows how a project
uses its own peer list and release rules.

## License

Use Orgwide under either the [Apache License 2.0](LICENSE-APACHE) or the
[MIT License](LICENSE-MIT), at your option (`Apache-2.0 OR MIT`).

[releases]: https://github.com/orgwide/orgwide/releases
