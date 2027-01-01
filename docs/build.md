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
`make release VERSION=0.1.0` for the first release. It runs `make ci` and
signs a local tag at HEAD without creating a commit. Later releases require
a newer version and changes since the previous tag. The target updates and
commits the manifests if the version changes. The tag credits each change
to its author and lists all authors by name.

## Package

Use macOS with the Xcode command line tools for the five-platform build.
Install Bash, Git, Make, jq, Perl, cargo-zigbuild, Zig, curl, GnuPG, zstd,
shasum and an objdump that supports Windows PE files. Install the Rust
targets with:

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

macOS and Windows builds produce tar archives. Windows builds use signed
MSYS2 OpenSSL archives.
