# Orgwide

Orgwide manages a group of Git repositories. It checks local branches,
lists open GitHub issues and pull requests, and applies Dependabot updates
for review. Each project supplies its own peer list and release policy.

## Install

Source builds require Git, Rust 1.95 or later, a C compiler, OpenSSL
development files, pkg-config and Make. On Linux, install the development
files for libcurl with the OpenSSL backend.
Run `make install PREFIX="$HOME/.local"`.
Run `make help` to list the build targets.

## Configure a workspace

Create `peers.config` in the directory that will contain the checkouts:

```ini
[peer "orgwide"]
    url = https://github.com/orgwide/orgwide.git
    branch = main
```

Give each checkout its own section. Use an absolute local path or a Git
URL. Existing clones must have exactly one matching origin URL. Only use
trusted configuration files and repositories.

```sh
orgwide init
orgwide status
orgwide verify
orgwide pull
```

For a project’s versioned peer file, use a workspace-relative path:

```sh
orgwide -C ~/work --config project/peers.config status
```

See [orgwide(1)](man/man1/orgwide.1) for configuration rules, checkout
requirements and command behavior. The
[Landstrip example](examples/landstrip/README.md) keeps release operations
in a separate Makefile.

## Work with GitHub

Use GitHub.com SSH or HTTPS URLs. Public queries work anonymously.
For authentication, set `GH_TOKEN` or `GITHUB_TOKEN`, or use the GitHub CLI:

```sh
orgwide --gh-auth issues
orgwide --gh-auth prs
orgwide --gh-auth automerge
```

Listings require no checkout and sort by class, repository and number.
Failed queries report errors instead of partial results.

`automerge` requires Git 2.45 or later and clean checkouts at the remote
branch tips. It cherry-picks eligible Dependabot updates locally and
protects ignored files. Review and test the signed-off commits before
pushing.

## License

Use Orgwide under either the [Apache License 2.0](LICENSE-APACHE) or the
[MIT License](LICENSE-MIT), at your option (`Apache-2.0 OR MIT`).
