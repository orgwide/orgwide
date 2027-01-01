# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2027 Orgwide Contributors
# shellcheck shell=bash

build_darwin() (
  local work=$1 bundle=$2 jobs=$3 target=aarch64-apple-darwin prefix=$1/darwin/usr/local
  local openssl=openssl-3.5.10
  local digest=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
  shift 3
  export MACOSX_DEPLOYMENT_TARGET=11.0
  (
    cd "$work" || exit 1
    curl -fsSL --retry 3 -o openssl.tar.gz \
      "https://github.com/openssl/openssl/releases/download/$openssl/$openssl.tar.gz"
    printf '%s  openssl.tar.gz\n' "$digest" | shasum -a 256 -c -
    tar -xzf openssl.tar.gz
    cd "$openssl" || exit 1
    perl ./Configure darwin64-arm64 shared no-tests no-apps no-legacy no-module \
      --prefix=/usr/local --openssldir=/etc/ssl --libdir=lib
    make -j "$jobs"
    make install_sw DESTDIR="$work/darwin"
  )
  # Set install names before linking consumers so they inherit sibling paths.
  install_name_tool -id @loader_path/libcrypto.3.dylib "$prefix/lib/libcrypto.3.dylib"
  install_name_tool -id @loader_path/libssl.3.dylib \
    -change /usr/local/lib/libcrypto.3.dylib @loader_path/libcrypto.3.dylib \
    "$prefix/lib/libssl.3.dylib"
  build_curl "$prefix" "$target" AppleSecTrust \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_INSTALL_NAME_DIR=@loader_path \
    -DUSE_APPLE_SECTRUST=ON -DOPENSSL_SSL_LIBRARY="$prefix/lib/libssl.3.dylib" \
    -DOPENSSL_CRYPTO_LIBRARY="$prefix/lib/libcrypto.3.dylib"
  OPENSSL_DIR=$prefix "$CARGO" build "$@" --target "$target" --config "$prefix/cargo.toml"
  cp "$CARGO_TARGET_DIR/$target/release/orgwide" "$bundle/"
  cp "$work/$openssl/LICENSE.txt" "$bundle/LICENSE-OpenSSL.txt"
  cp -L "$prefix/lib/"{libcurl.4,libssl.3,libcrypto.3}.dylib "$bundle/"
  codesign --force --sign - "$bundle/"*.dylib "$bundle/orgwide"
)

verify_darwin() {
  local dir=$1 version=$2 file deps
  for file in "$dir/orgwide" "$dir/"{libcurl.4,libssl.3,libcrypto.3}.dylib; do
    [[ $(lipo -archs "$file") == arm64 ]] || die "expected arm64: $file"
    codesign --verify --strict "$file"
    deps=$(otool -L "$file" | awk 'NR > 1 {print $1}')
    awk '
      /^@loader_path\/lib(curl\.4|ssl\.3|crypto\.3)\.dylib$/ { next }
      /^\/(System\/Library|usr\/lib)\// && !/\/lib(curl|ssl|crypto)/ { next }
      { print "Unexpected dependency: " $0 > "/dev/stderr"; exit 1 }
    ' <<<"$deps"
    case ${file##*/} in
      orgwide) grep -Fxq @loader_path/libcurl.4.dylib <<<"$deps" || die "missing libcurl: $file" ;;
      libcurl.4.dylib)
        grep -Fxq @loader_path/libssl.3.dylib <<<"$deps" || die "missing libssl: $file"
        grep -Fxq @loader_path/libcrypto.3.dylib <<<"$deps" || die "missing libcrypto: $file" ;;
      libssl.3.dylib)
        grep -Fxq @loader_path/libcrypto.3.dylib <<<"$deps" || die "missing libcrypto: $file" ;;
    esac
  done
  if [[ $(uname -m) == arm64 ]]; then
    [[ $("$dir/orgwide" --version) == "orgwide $version" ]] || die 'unexpected macOS version'
  fi
}
