# Orgwide

Orgwide manages the sibling repositories in [peers.config](peers.config).
Manage the `orgwide/` checkout separately.

## Manage checkouts

Install Bash, Git and Make. From the parent directory, run
`make -C orgwide init` to clone missing peers beside `orgwide/`.
Run `make -C orgwide help` for the target list.

From `orgwide/`, run the script directly:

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

## List open issues and pull requests

Install `jq` and the GitHub CLI (`gh`). Use GitHub.com SSH or HTTPS URLs
in `peers.config`. No local clones are required.

```sh
make -C orgwide issues
make -C orgwide prs
```

Both tables sort by class, repository and number. References are clickable
in terminals that support hyperlinks. Redirected output is plain text.

- Issues: the first matching label determines the class: `bug`,
  `dependencies`, `documentation`, `enhancement`, `question`. Other issues
  appear as `unclassified`.
- Pull requests: `draft` comes first, including drafts by Dependabot.
  Other pull requests from Dependabot appear as `dependabot`, followed by
  all remaining pull requests as `regular`.

An empty result produces no output. If a query fails, Orgwide reports the
error on standard error, omits the table and exits with a nonzero status.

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
