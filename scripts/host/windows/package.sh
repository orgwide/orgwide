# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2027 Orgwide Contributors
# shellcheck shell=bash

# openssl-src has no aarch64-pc-windows-gnullvm configuration. Use the same
# signed MSYS2 release for both CPUs, extracting only the static libraries.
windows_openssl() (
  local work=$1 arch=$2 repo=$3 digest=$4 url
  local keyring=d3ca882336e9c7ee6d2d81d03d732d5aa87406aa
  local key_sha=19565816a475b948c05d9cee76063f84b3b19de98015a950827ab2a896ab839f
  cd "$work" || exit 1
  if [[ ! -f signer.gpg ]]; then
    curl -fsSL --retry 3 -o signer.asc \
      "https://raw.githubusercontent.com/msys2/msys2-keyring/$keyring/packager/lazka.asc"
    printf '%s  signer.asc\n' "$key_sha" | shasum -a 256 -c -
    gpg --no-options --batch --homedir "$work" --dearmor -o signer.gpg signer.asc
  fi
  url=https://repo.msys2.org/mingw/$repo/mingw-w64-clang-$arch-openssl-3.6.3-1-any.pkg.tar.zst
  curl -fsSL --retry 3 -o openssl.zst "$url"
  printf '%s  openssl.zst\n' "$digest" | shasum -a 256 -c -
  curl -fsSL --retry 3 -o openssl.sig "$url.sig"
  gpgv --keyring "$work/signer.gpg" openssl.sig openssl.zst
  zstd -dc openssl.zst | tar -xf - "$repo/include/openssl" \
    "$repo/lib/libssl.a" "$repo/lib/libcrypto.a" "$repo/share/licenses/openssl/LICENSE"
)

build_windows() (
  local work=$1 arch=$2 bundle=$3 target repo digest
  shift 3
  case $arch in
    x86_64)
      target=x86_64-pc-windows-gnu
      repo=clang64
      digest=ed9141278dad21269d8694a7504a6d0bcf24141db4d9fe37e7612bf2f930404b ;;
    aarch64)
      target=aarch64-pc-windows-gnullvm
      repo=clangarm64
      digest=e46e21bd5f1a3c36e391dbb0c7e5cf4fb6a35b2acd52e1992bfdd90fa415a310 ;;
  esac
  windows_openssl "$work" "$arch" "$repo" "$digest"
  export OPENSSL_STATIC=1 OPENSSL_LIB_DIR=$work/$repo/lib OPENSSL_INCLUDE_DIR=$work/$repo/include
  # curl-sys does not depend on openssl-sys on Windows.
  export "CFLAGS_${target//-/_}=-I$OPENSSL_INCLUDE_DIR"
  if [[ $arch == aarch64 ]]; then
    # The gnullvm target needs an explicit unwinder when linked by Zig.
    "$CARGO_ZIGBUILD" rustc "$@" --target "$target" -- -C link-arg=-lunwind
  else
    "$CARGO_ZIGBUILD" zigbuild "$@" --target "$target"
  fi
  cp "$work/$repo/share/licenses/openssl/LICENSE" "$bundle/LICENSE-OpenSSL.txt"
  cp "$CARGO_TARGET_DIR/$target/release/orgwide.exe" "$bundle/"
  "$OBJDUMP" -p "$bundle/orgwide.exe" | awk '
    /DLL Name:/ {
      dll = tolower($3)
      if (dll == "kernel32.dll") kernel = 1
      if (dll ~ /^(lib|zlib|curl|ssl|crypto)/) {
        print "Unexpected DLL: " dll > "/dev/stderr"
        bad = 1
      }
    }
    END { exit bad || !kernel }
  '
)
