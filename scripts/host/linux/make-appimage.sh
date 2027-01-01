#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2027 Orgwide Contributors

set -euo pipefail
export LC_ALL=C

die() {
  printf 'AppImage: %s\n' "$1" >&2
  exit 1
}

case ${CPU:?} in
  x86_64)
    machine='Advanced Micro Devices X86-64'
    sha=2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d ;;
  aarch64)
    machine=AArch64
    sha=00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444 ;;
  *) die "unsupported CPU: $CPU" ;;
esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/runtime" \
  "https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-$CPU"
printf '%s  %s\n' "$sha" "$work/runtime" | sha256sum -c -

gnu=$CPU-linux-gnu
target=$CPU-unknown-linux-gnu
flags='-C link-arg=-fuse-ld=mold'
if [[ $CPU == x86_64 ]]; then
  flags+=' -C linker-features=-lld'
fi
# DT_RPATH applies to the shared libraries loaded by libcurl as well.
OPENSSL_STATIC=0 TARGET_CC=$gnu-gcc TARGET_AR=$gnu-ar \
  TARGET_PKG_CONFIG_LIBDIR=/usr/lib/$gnu/pkgconfig TARGET_PKG_CONFIG_SYSROOT_DIR=/ \
  RUSTFLAGS="$flags -C linker=$gnu-gcc" \
  cargo rustc --release --locked --target "$target" --target-dir "$work/target" \
    --bin orgwide -- -C "link-arg=-Wl,--disable-new-dtags,-rpath,\$ORIGIN/../lib"

app=$work/Orgwide.AppDir
licenses=$app/usr/share/licenses/orgwide
bin=$app/usr/bin/orgwide
install -Dm755 "$work/target/$target/release/orgwide" "$bin"
install -Dm644 man/man1/orgwide.1 "$app/usr/share/man/man1/orgwide.1"
ln -s usr/bin/orgwide "$app/AppRun"
mkdir -p "$licenses" "$app/usr/lib"
cp LICENSE-APACHE LICENSE-MIT scripts/host/linux/appimage-runtime.LICENSE \
  /usr/share/common-licenses/GPL-3 "$licenses/"
[[ $(readelf -h "$bin") == *"$machine"* ]] || die 'incorrect ELF architecture'
[[ $(readelf -p .comment "$bin") == *'mold '* ]] || die 'expected mold linker'
dynamic=$(readelf -d "$bin")
[[ $dynamic == *'(NEEDED)'*'[libcurl.so.4]'* ]] || die 'expected shared libcurl'
[[ $dynamic == *'(RPATH)'*"[\$ORIGIN/../lib]"* ]] || die 'incorrect library path'

trace=(env LD_TRACE_LOADED_OBJECTS=1)
if [[ $(uname -m) != "$CPU" ]]; then
  trace=("qemu-$CPU" -E LD_TRACE_LOADED_OBJECTS=1)
fi
deps=$("${trace[@]}" "$bin")
[[ $deps != *'not found'* ]] || die "$deps"
while read -r lib arrow path _; do
  [[ $arrow == '=>' ]] || continue
  case $lib in
    libc.so.*|libm.so.*|libdl.so.*|libresolv.so.*|libpthread.so.*|librt.so.*) continue ;;
  esac
  install -m644 "$path" "$app/usr/lib/$lib"
  owner=$(dpkg-query -S "*/$gnu/$(basename "$(realpath "$path")")")
  package=${owner%%:*}
  cp "/usr/share/doc/$package/copyright" "$licenses/$package.copyright"
done <<<"$deps"
for lib in libcurl.so.4 libssl.so.3 libcrypto.so.3; do
  [[ -f $app/usr/lib/$lib ]] || die "missing $lib"
done

cat >"$app/orgwide.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Orgwide
Exec=orgwide
Icon=orgwide
Categories=Development;
Terminal=true
EOF
cat >"$app/orgwide.svg" <<'EOF'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">
  <path d="M8 6v20m0-7Q24 19 24 6" fill="none" stroke="#246" stroke-width="3"/>
  <g fill="#278"><circle cx="8" cy="6" r="4"/><circle cx="24" cy="6" r="4"/>
    <circle cx="8" cy="26" r="4"/></g>
</svg>
EOF
ln -s orgwide.svg "$app/.DirIcon"
image=$work/orgwide.AppImage
env -u SOURCE_DATE_EPOCH mksquashfs "$app" "$work/fs" -comp gzip -noappend \
  -no-progress -all-root -all-time "${SOURCE_DATE_EPOCH:?}" -mkfs-time "$SOURCE_DATE_EPOCH"
cat "$work/runtime" "$work/fs" >"$image"
chmod 755 "$image"
[[ $(od -An -tx1 -j8 -N3 "$image" | tr -d ' ') == 414902 ]] || die 'expected type 2'

# Check the finished image, including the loader's transitive dependencies.
root=$work/extracted
unsquashfs -no-progress -o "$(stat -c %s "$work/runtime")" -d "$root" "$image"
resolved=$("${trace[@]}" "$root/AppRun")
for path in "$root/usr/lib/"*; do
  lib=${path##*/}
  [[ $resolved == *"$lib => $root/usr/bin/../lib/$lib "* ]] || die "not loading bundled $lib"
done
if [[ $(uname -m) == "$CPU" ]]; then
  version=$(APPIMAGE_EXTRACT_AND_RUN=1 "$image" --version)
else
  version=$("qemu-$CPU" "$root/AppRun" --version)
fi
[[ $version == "orgwide $1" ]] || die "unexpected version: $version"
install -m755 "$image" "/out/$2"
