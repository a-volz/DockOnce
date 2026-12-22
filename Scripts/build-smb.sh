#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Vendor work
archive=work/libsmb2-7.tar.gz
if [[ ! -f "$archive" ]]; then
  curl -fsSL https://codeload.github.com/sahlberg/libsmb2/tar.gz/refs/tags/libsmb2-7.0.0 -o "$archive.tmp"
  mv "$archive.tmp" "$archive"
fi
echo "494c238c7b067781d5ceaa89bb588add88d3e6ad3733fb1f65d296ac23fc5590  $archive" | shasum -a 256 -c -
if [[ Vendor/libsmb2.dylib -nt "$archive" && Vendor/libsmb2.dylib -nt "$0" && -f Vendor/SMBHeaders/smb2/libsmb2.h ]]; then exit 0; fi
src=$(mktemp -d work/libsmb2.XXXXXX)
tar -xzf "$archive" -C "$src" --strip-components=1
(
 cd "$src"
 xcrun clang -dynamiclib -Os -arch arm64 -arch x86_64 -mmacosx-version-min=15.0 \
   -Wl,-install_name,@rpath/libsmb2.dylib -DHAVE_CONFIG_H=1 '-D_U_=__attribute__((unused))' \
   -Iinclude -Iinclude/apple -Iinclude/smb2 -Ilib lib/*.c -o libsmb2.dylib
)
mkdir -p Vendor/SMBHeaders
ditto "$src/include/smb2" Vendor/SMBHeaders/smb2
mv "$src/libsmb2.dylib" Vendor/libsmb2.dylib
