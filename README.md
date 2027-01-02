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

Create `orgwide.kdl` in the directory where you want the checkouts. Add
one KDL v2 node per repository. The peer name is its checkout directory:

```kdl
peer "orgwide" {
    url "https://github.com/orgwide/orgwide.git"
    branch "main"
}
```

Run these commands in the same directory:

```sh
orgwide orgwide.kdl status
orgwide orgwide.kdl init
orgwide orgwide.kdl verify
```

In an empty workspace, `status` reports `orgwide: missing`. `init` clones
the `main` branch into `orgwide/`. `verify` checks the remote URLs, branch,
upstream and working tree without contacting the remote.

Run `orgwide orgwide.kdl pull` to fast-forward configured branches.
Orgwide does not merge divergent branches or stash local changes.

Use only trusted configuration files and repositories. Each URL can also
be an absolute local path. Existing checkouts must have a single matching
origin URL.

If a project tracks its own peer list, specify the file relative to the
workspace:

```sh
orgwide -C ~/work project/orgwide.kdl status
```

To migrate from `peers.config`, replace each `[peer "name"]` section with a
`peer "name" { ... }` block as above. Remove the equals signs and quote the
URL and branch. Always pass the KDL file before the command.

## Coordinate a release

If a peer owns the workspace release process, name it as the coordinator.
For example, to run the targets in `library/release/Makefile`:

```kdl
release {
    coordinator "library"
    publish "library"
    publish "app"
}
```

Run each step separately from the directory containing the checkouts:

```sh
orgwide library/orgwide.kdl verify
orgwide library/orgwide.kdl release 1.2.3
orgwide library/orgwide.kdl push 1.2.3
orgwide library/orgwide.kdl publish 1.2.3
```

Orgwide checks every checkout before running the matching target with
`VERSION=1.2.3`. The coordinator prepares and signs the release, pushes
branches with their tags, and publishes in the configured order. Review
the local release before pushing. Without a version, `push` sends only
branches and refuses to split a prepared release from its tag.

## Publish without a coordinator

If your peers provide `publish-check` and `publish` Makefile targets, add a
`release` block to the workspace file. List only the peers to publish, in
dependency order. For example, with peers named `library` and `app`:

```kdl
release {
    publish "library"
    publish "app"
}
```

Run `orgwide orgwide.kdl publish 1.2.3` after pushing each signed tag and
branch. Each checkout must be clean at the tagged commit. Orgwide
checks the signatures and remote refs, runs `make publish-check VERSION=1.2.3`
in both checkouts, then runs `make publish VERSION=1.2.3` in the same order.
Each project owns its checks, artifacts and publication credentials.

Only `publish` runs these targets. A failure stops the sequence without
rolling back completed publications. The command never pushes Git refs.

## GitHub

List open issues and pull requests without cloning the repositories.
Use GitHub.com SSH or HTTPS URLs. Public queries work anonymously.
For authentication, set `GH_TOKEN` or `GITHUB_TOKEN`, or use the GitHub CLI:

```sh
orgwide --gh-auth orgwide.kdl issues
orgwide --gh-auth orgwide.kdl prs
orgwide --gh-auth orgwide.kdl automerge
```

Orgwide sorts listings by category, repository and number. If a query
fails, it reports the error instead of showing partial results.

`automerge` cherry-picks eligible Dependabot updates locally and protects
ignored files. It requires Git 2.45 or later and clean checkouts at the
remote branch tips. Review and test the signed-off commits before pushing.

See [orgwide(1)](man/man1/orgwide.1) for configuration and command details.

## License

Use Orgwide under either the [Apache License 2.0](LICENSE-APACHE) or the
[MIT License](LICENSE-MIT), at your option (`Apache-2.0 OR MIT`).

[releases]: https://github.com/orgwide/orgwide/releases
