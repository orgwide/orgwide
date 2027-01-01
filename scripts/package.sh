#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2027 Orgwide Contributors

set -euo pipefail

source scripts/platforms.sh
source scripts/host/darwin/package.sh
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
      require curl perl make cmake codesign lipo otool install_name_tool ;;
    linux-*) require "$CONTAINER" ;;
    win32-*)
      require curl gpg gpgv zstd ninja cmake "$OBJDUMP" "$CARGO_ZIGBUILD" "${ZIG:-zig}"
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
export CARGO_TARGET_DIR=$work/target LIBZ_SYS_STATIC=1 OPENSSL_STATIC=0
build=(--release --locked --bin orgwide)
"$CARGO" metadata --format-version 1 --locked >"$work/metadata.json"
version=$(jq -er '.packages[] | select(.name == "orgwide") | .version' "$work/metadata.json")
[[ -z ${VERSION:-} || $VERSION == "$version" ]] || die "expected VERSION=$version"
for platform in "${selected[@]}"; do
  for receipt in "$root/artifacts/orgwide-$version-$platform."*.commit; do
    [[ ! -e $receipt || $(<"$receipt") == "$commit" ]] ||
      die "refusing to replace artifacts from another commit: $receipt"
  done
done

crate_dir() {
  jq -er --arg name "$1" '.packages[] | select(.name == $name) |
    .manifest_path | rtrimstr("/Cargo.toml")' "$work/metadata.json"
}

curl_src=$(crate_dir curl-sys)
zlib_src=$(crate_dir libz-sys)
cp LICENSE-APACHE LICENSE-MIT man/man1/orgwide.1 "$work/docs/"
cp "$curl_src/curl/COPYING" "$work/docs/LICENSE-libcurl.txt"
cp "$zlib_src/src/zlib/LICENSE" "$work/docs/LICENSE-zlib.txt"

jobs=${CARGO_BUILD_JOBS:-4}
build_curl() {
  local prefix=$1 target=$2 trust=$3 dir=$work/curl-$2
  shift 3
  # curl-sys omits the docs directory that CMake adds when it finds Perl.
  cmake -S "$curl_src/curl" -B "$dir" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib \
    -DBUILD_SHARED_LIBS=ON -DBUILD_STATIC_LIBS=OFF -DHTTP_ONLY=ON \
    -DBUILD_CURL_EXE=OFF -DBUILD_TESTING=OFF -DBUILD_EXAMPLES=OFF \
    -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF -DENABLE_CURL_MANUAL=OFF \
    -DCMAKE_DISABLE_FIND_PACKAGE_Perl=TRUE \
    -DCURL_USE_PKGCONFIG=OFF -DCURL_USE_CMAKECONFIG=OFF \
    -DCURL_USE_OPENSSL=ON -DOPENSSL_INCLUDE_DIR="$prefix/include" \
    -DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none -DCURL_CA_FALLBACK=OFF \
    -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF -DUSE_NGHTTP2=OFF \
    -DCURL_ZLIB=OFF -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF -DUSE_LIBIDN2=OFF \
    "$@" | tee "$work/$target.log"
  grep -Eq "^-- Features:.* $trust( |$)" "$work/$target.log" || die "missing $trust"
  cmake --build "$dir" --parallel "$jobs"
  cmake --install "$dir"

  # Override curl-sys only for this package. The normal Cargo features build
  # static libcurl on both platforms to select the OpenSSL backend.
  {
    printf '[target.%s.curl]\n' "$target"
    printf 'rustc-link-lib = ["dylib=curl"]\n'
    printf 'rustc-link-search = '
    jq -cn --arg path "native=$prefix/lib" '[$path]'
  } >"$prefix/cargo.toml"
}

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
      darwin-*) build_darwin "$work" "$bundle" "$jobs" "${build[@]}" ;;
    esac
    asset+=.tar.gz
    (cd "$bundle" && COPYFILE_DISABLE=1 tar -czf "$work/out/$asset" LICENSE-* lib* orgwide*)
    check=$work/check-$platform
    mkdir "$check"
    tar -xzf "$work/out/$asset" -C "$check"
    case $platform in
      win32-*) verify_windows "$check" "${platform#win32-}" ;;
      darwin-*) verify_darwin "$check" "$version" ;;
    esac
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
