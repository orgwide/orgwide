#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2027 Orgwide Contributors

set -euo pipefail

source scripts/platforms.sh
source scripts/host/windows/package.sh

die() {
  printf 'package: %s\n' "$1" >&2
  exit 1
}

require() {
  local tool
  for tool; do
    command -v "$tool" >/dev/null || die "missing command: $tool"
  done
}

export CARGO=${CARGO:-cargo}
CARGO_ZIGBUILD=${CARGO_ZIGBUILD:-cargo-zigbuild}
OBJDUMP=${OBJDUMP:-objdump}
host=$(uname -s)
case $host in
  Darwin) CONTAINER=${CONTAINER:-container} ;;
  *) CONTAINER=${CONTAINER:-docker} ;;
esac
require git tar shasum jq "$CARGO"

[[ ${PLATFORMS:-} != *$'\n'* ]] || die 'expected space-separated platforms'
read -r -a selected <<<"${PLATFORMS:-${platforms[*]}}"
((${#selected[@]})) || die 'expected at least one platform'
seen=' '
for platform in "${selected[@]}"; do
  [[ " ${platforms[*]} " == *" $platform "* ]] || die "unknown platform: $platform"
  [[ $seen != *" $platform "* ]] || die "duplicate platform: $platform"
  seen+="$platform "
  case $platform in
    darwin-*)
      [[ $host == Darwin ]] || die 'Darwin packages require macOS'
      require perl make codesign lipo otool ;;
    linux-*) require "$CONTAINER" ;;
    win32-*)
      require curl gpg gpgv zstd "$OBJDUMP" "$CARGO_ZIGBUILD" "${ZIG:-zig}"
      CARGO_ZIGBUILD_ZIG_PATH=$(command -v "${ZIG:-zig}")
      export CARGO_ZIGBUILD_ZIG_PATH ;;
  esac
done
if ((${#selected[@]} == ${#platforms[@]})); then
  NODE=${NODE:-node}
  require "$NODE" "${NPM:-npm}"
fi

commit=$(git rev-parse HEAD)
epoch=$(git show -s --format=%ct "$commit")
status=$(git status --porcelain)
[[ -z $status ]] || die 'working tree is not clean'
root=$PWD
work=$(mktemp -d "${TMPDIR:-/tmp}/orgwide.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/src" "$work/out" "$work/docs"
git archive "$commit" | tar -xf - -C "$work/src"
cd "$work/src"
export CARGO_TARGET_DIR=$work/target LIBZ_SYS_STATIC=1 OPENSSL_NO_VENDOR=0
build=(--release --locked --bin orgwide)
"$CARGO" metadata --format-version 1 --locked --features vendored >"$work/metadata.json"
version=$(jq -er '.packages[] | select(.name == "orgwide") | .version' "$work/metadata.json")

crate_dir() {
  jq -er --arg name "$1" '.packages[] | select(.name == $name) |
    .manifest_path | rtrimstr("/Cargo.toml")' "$work/metadata.json"
}

curl_src=$(crate_dir curl-sys)
zlib_src=$(crate_dir libz-sys)
openssl_src=$(crate_dir openssl-src)
cp LICENSE-APACHE LICENSE-MIT man/man1/orgwide.1 "$work/docs/"
cp "$curl_src/curl/COPYING" "$work/docs/LICENSE-libcurl.txt"
cp "$zlib_src/src/zlib/LICENSE" "$work/docs/LICENSE-zlib.txt"

for platform in "${selected[@]}"; do
  printf 'Packaging %s %s (%s)\n' "$version" "$platform" "$commit"
  case $platform in
    *-x64) arch=x86_64 ;;
    *-arm64) arch=aarch64 ;;
  esac
  asset=orgwide-$version-$platform
  if [[ $platform == linux-* ]]; then
    image=orgwide-package-$platform:local
    "$CONTAINER" build --build-arg "CPU=$arch" -t "$image" \
      -f scripts/host/linux/Containerfile scripts/host/linux
    asset+=.AppImage
    "$CONTAINER" run --rm --memory 4G -u "$(id -u):$(id -g)" \
      -e "SOURCE_DATE_EPOCH=$epoch" -v "$PWD:/src:ro" -v "$work/out:/out" \
      "$image" bash scripts/host/linux/make-appimage.sh "$version" "$asset"
  else
    bundle=$work/$platform
    cp -R "$work/docs" "$bundle"
    case $platform in
      win32-*) build_windows "$work" "$arch" "$bundle" "${build[@]}" ;;
      darwin-*)
        target=$arch-apple-darwin
        "$CARGO" build "${build[@]}" --target "$target" --features vendored
        cp "$CARGO_TARGET_DIR/$target/release/orgwide" "$bundle/"
        cp "$openssl_src/openssl/LICENSE.txt" "$bundle/LICENSE-OpenSSL.txt"
        lipo -verify_arch "${arch/aarch64/arm64}" "$bundle/orgwide"
        codesign --force --sign - "$bundle/orgwide"
        codesign --verify "$bundle/orgwide"
        otool -L "$bundle/orgwide" | awk '
          NR == 1 { next }
          $1 ~ /^\/(System\/Library|usr\/lib)\// && $1 !~ /\/lib(curl|ssl|crypto)/ { next }
          { print "Unexpected dependency: " $1 > "/dev/stderr"; exit 1 }
        ' ;;
    esac
    asset+=.tar.gz
    (cd "$bundle" && COPYFILE_DISABLE=1 tar -czf "$work/out/$asset" LICENSE-* orgwide*)
  fi
  (
    cd "$work/out"
    shasum -a 256 "$asset" >"$asset.sha256"
    printf '%s\n' "$commit" >"$asset.commit"
    shasum -a 256 -c "$asset.sha256"
  )
done

cd "$root"
[[ $(git rev-parse HEAD) == "$commit" ]] || die 'HEAD changed during packaging'
mkdir -p artifacts
mv "$work/out/"* artifacts/
if ((${#selected[@]} == ${#platforms[@]})); then
  "$NODE" scripts/npm.mjs "${platforms[@]}"
fi
