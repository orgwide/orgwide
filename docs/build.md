# Build and package Orgwide

## Build from source

Install Git, Rust 1.95 or later, a C compiler, Make, `pkg-config` and the
OpenSSL development files. On Linux, install the development files for
libcurl with the OpenSSL backend.

```sh
make all
target/debug/orgwide --version
make install PREFIX="$HOME/.local"
```

Run `make help` to list the build targets.

## Release

Configure Git to sign tags. From a clean checkout, run
`make release VERSION=0.1.1` for the release after 0.1.0. The target runs
`make ci`, commits the manifest changes if needed and signs a local tag.
The release notes credit each change to its author and list all authors.

## Package

Use macOS with the Xcode command line tools for the five-platform build.
Install Bash, Git, Make, CMake, Ninja, jq, Perl, cargo-zigbuild, Zig, curl,
GnuPG, zstd, shasum and an objdump that supports Windows PE files. Install
the Rust targets with:

```sh
rustup target add aarch64-apple-darwin \
    aarch64-pc-windows-gnullvm x86_64-pc-windows-gnu
```

Run `make package` from a clean checkout to build from HEAD. The target
writes the packages, SHA-256 checksums and source commit IDs to `artifacts/`
without publishing or pushing.

For a full build, install Node.js and npm. `make package` verifies the
five native artifacts and packs the npm launcher and platform packages.
Selecting fewer platforms builds only the native artifacts.

Linux AppImages bundle shared libcurl and OpenSSL. The build uses Apple's
`container` on macOS and `docker` on Linux. Set `CONTAINER` to select another
runtime. To build only the Linux packages, run
`make package PLATFORMS="linux-x64 linux-arm64"`.

macOS and Windows tar archives bundle shared libcurl and OpenSSL. The npm
packages put the same libraries next to the executable. Windows builds use
signed MSYS2 OpenSSL archives.

## Publish

Use GitHub CLI with write access to Orgwide releases and Actions. Install
Node.js 24.24.0 with npm 11.21.3 for provenance verification. Configure the
`npm` environment in GitHub Actions. For all six npm packages, set the
trusted publisher to GitHub Actions, owner `orgwide`, repository `orgwide`,
workflow `publish-npm.yml` and environment `npm`. The workflow must exist
on the default branch and at the release tag.

Once GitHub has the signed tag, run `make publish` from the tagged checkout
with the files from `make package`. It verifies the tag, stages a draft and
uploads the five native packages, six npm tarballs, checksums and commit
IDs. GitHub Actions publishes the platform packages before the launcher
using OIDC. The draft becomes public only after the registry bytes and
provenance match. To resume, rerun `make publish` with the same files.
The target rejects conflicting assets instead of replacing them.

### Recover 0.1.0

From a checkout with the publish target, run `make publish VERSION=0.1.0`
with the original files in `artifacts/`. Do not rebuild them. This checks
the original tag and archives, generates the missing npm checksums and
verifies the six tarballs against npm. It publishes only the GitHub
Release. The existing npm packages lack provenance and cannot be replaced.
The original macOS and Windows builds link libcurl and OpenSSL statically.
