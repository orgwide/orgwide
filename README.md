# Orgwide

Orgwide manages the sibling repositories in [peers.config](peers.config).
Manage the `orgwide/` checkout separately.

## Manage checkouts

Install Bash, Git and Make. From the parent directory, start with
`make -C orgwide init`. Run `make -C orgwide help` to list targets.

For branch updates, use `make -C orgwide pull` or `make -C orgwide push`.
You can also run the script directly from `orgwide/`:

- `./orgwide init` clones missing repositories beside `orgwide/`.
- `./orgwide status` lists missing checkouts and runs
  `git status --short --branch` in each clone. It works offline.
- `./orgwide verify` checks the configured branches, origins, upstreams
  and working trees without fetching or merging.
- `./orgwide pull` (also `./orgwide update`) fetches each configured branch
  and fast-forwards the local branch.
- Without `VERSION`, `./orgwide push` pushes only the configured branch to
  `origin`. It leaves tags alone and rejects non-fast-forward updates.
  It refuses to send a prepared release without its tag. Use a
  [versioned push](landstrip.md#push-and-publish) instead.

Each clone must have one `origin` URL that matches `peers.config` exactly.
For pushes and verification, the effective push URL must also match.
Before pulling or pushing, check out the configured branch and make sure it
tracks `origin/<branch>`. The working tree must be clean, including untracked
files.

Ordinary branch operations continue after a peer fails and return a nonzero
status. Release operations stop at the first error. Completed updates stay
in place. Orgwide rejects symlinked checkouts.

## Configure peers

See [Landstrip repositories](landstrip.md) for the default peers and how
to prepare and publish a release.
Edit `peers.config` using Git configuration syntax.
Give each `[peer "name"]` section exactly one `url` (a network URL or an
absolute local path) and one `branch`.

Each name is a single directory component starting with an ASCII letter or
digit. Use only ASCII letters, digits, hyphens, periods and underscores.

## License

Use Orgwide under either the [Apache License 2.0](LICENSE-APACHE) or the
[MIT License](LICENSE-MIT), at your option (`Apache-2.0 OR MIT`).
