# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2027 Orgwide Contributors
# shellcheck shell=bash

# Use the same signed MSYS2 release for both CPUs. Extract only DLLs and
# import libraries so Zig cannot link OpenSSL statically.
windows_openssl() (
  local work=$1 arch=$2 repo=$3 digest=$4 cpu=$5 url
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
  gpgv --homedir "$work" --keyring "$work/signer.gpg" openssl.sig openssl.zst
  zstd -dc openssl.zst | tar -xf - "$repo/include/openssl" \
    "$repo/lib/libssl.dll.a" "$repo/lib/libcrypto.dll.a" \
    "$repo/bin/libssl-3-$cpu.dll" "$repo/bin/libcrypto-3-$cpu.dll" \
    "$repo/share/licenses/openssl/LICENSE"
)

build_windows() (
  local work=$1 arch=$2 bundle=$3 target repo digest prefix cpu lib
  shift 3
  case $arch in
    x86_64)
      cpu=x64
      target=x86_64-pc-windows-gnu
      repo=clang64
      digest=ed9141278dad21269d8694a7504a6d0bcf24141db4d9fe37e7612bf2f930404b ;;
    aarch64)
      cpu=arm64
      target=aarch64-pc-windows-gnullvm
      repo=clangarm64
      digest=e46e21bd5f1a3c36e391dbb0c7e5cf4fb6a35b2acd52e1992bfdd90fa415a310 ;;
  esac
  windows_openssl "$work" "$arch" "$repo" "$digest" "$cpu"
  prefix=$work/$repo
  cat >"$prefix/windows.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR $arch)
set(CMAKE_C_COMPILER "$CARGO_ZIGBUILD_ZIG_PATH" cc -target $arch-windows-gnu)
set(CMAKE_RC_COMPILER "$CARGO_ZIGBUILD_ZIG_PATH")
set(CMAKE_RC_COMPILER_ARG1 "rc /:target $arch /:auto-includes gnu /:output-format coff")
set(CMAKE_RC_COMPILE_OBJECT "<CMAKE_RC_COMPILER> <DEFINES> <INCLUDES> <FLAGS> /fo <OBJECT> -- <SOURCE>")
EOF
  build_curl "$prefix" "$target" NativeCA -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="$prefix/windows.cmake" -DCMAKE_INSTALL_BINDIR=bin \
    -DSSL_EAY="$prefix/lib/libssl.dll.a" -DLIB_EAY="$prefix/lib/libcrypto.dll.a" \
    -DCURL_CA_NATIVE=ON -DCURL_USE_SCHANNEL=OFF -DCURL_LIBCURL_SOVERSION=OFF
  # Zig resolves -lfoo through foo.lib, not libfoo.dll.a.
  for lib in curl ssl crypto; do
    ln -s "lib$lib.dll.a" "$prefix/lib/$lib.lib"
  done
  export OPENSSL_DIR=$prefix
  set -- "$@" --target "$target" --config "$prefix/cargo.toml"
  if [[ $arch == aarch64 ]]; then
    # The gnullvm target needs an explicit unwinder when linked by Zig.
    "$CARGO_ZIGBUILD" rustc "$@" -- -C link-arg=-lunwind
  else
    "$CARGO_ZIGBUILD" zigbuild "$@"
  fi
  cp "$prefix/share/licenses/openssl/LICENSE" "$bundle/LICENSE-OpenSSL.txt"
  cp "$prefix/bin/"{libcurl,libssl-3-"$cpu",libcrypto-3-"$cpu"}.dll "$bundle/"
  cp "$CARGO_TARGET_DIR/$target/release/orgwide.exe" "$bundle/"
)

verify_pe() {
  local file=$1 machine=$2 imports dll
  shift 2
  imports=$(LC_ALL=C "$OBJDUMP" -p "$file" | awk -v machine="$machine" '
    /file format/ && $NF ~ machine { arch = 1 }
    /DLL Name:/ { print tolower($3) }
    END { exit !arch }
  ') || die "expected $machine PE file: $file"
  for dll in kernel32.dll "$@"; do
    grep -Fxq "$dll" <<<"$imports" || die "$file does not import $dll"
  done
  while read -r dll; do
    case $dll in
      advapi32.dll|bcrypt.dll|bcryptprimitives.dll|crypt32.dll|iphlpapi.dll|kernel32.dll|\
      msvcrt.dll|normaliz.dll|ntdll.dll|secur32.dll|shell32.dll|ucrtbase.dll|user32.dll|\
      userenv.dll|ws2_32.dll|api-ms-win-core-synch-l1-2-0.dll|api-ms-win-crt-*-l1-1-0.dll) ;;
      *) [[ " $* " == *" $dll "* ]] || die "unexpected import in $file: $dll" ;;
    esac
  done <<<"$imports"
}

verify_windows() {
  local dir=$1 machine ssl=libssl-3-$2.dll crypto=libcrypto-3-$2.dll
  case $2 in
    x64) machine='^(coff|pei)-x86-64$' ;;
    arm64) machine='^(coff-arm64|pei-aarch64-little)$' ;;
  esac
  verify_pe "$dir/orgwide.exe" "$machine" libcurl.dll
  verify_pe "$dir/libcurl.dll" "$machine" "$ssl" "$crypto" crypt32.dll
  verify_pe "$dir/$ssl" "$machine" "$crypto"
  verify_pe "$dir/$crypto" "$machine"
}
