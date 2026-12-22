#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Vendor work
src=Vendor/MacSMB
if [[ ! -f "$src/macos-arm64_x86_64/libOrylioKerberos.a" ]]; then
  echo 'Missing macOS SMB dependency bundle in Vendor/MacSMB. See README.md.' >&2
  exit 1
fi
(cd "$src" && shasum -a 256 -c ../../Scripts/MacSMB.sha256 > /dev/null)
if [[ Vendor/libsmb2.dylib -nt Scripts/MacSMB.sha256 && Vendor/libsmb2.dylib -nt Scripts/build-smb.sh && -f Vendor/MacSMBHeaders/smb2/libsmb2.h ]]; then exit 0; fi
out=$(mktemp -d work/smb.XXXXXX)
(
 cd "$src/libsmb2"
 xcrun clang -dynamiclib -Os -arch arm64 -arch x86_64 -mmacosx-version-min=15.0 \
   -Wl,-install_name,@rpath/libsmb2.dylib -Wl,-dead_strip -DHAVE_CONFIG_H=1 '-D_U_=__attribute__((unused))' \
   -DHAVE_LIBKRB5=1 -DORYLIO_MIT_KRB5=1 -I../KerberosHeaders \
   -Iinclude -Iinclude/apple -Iinclude/smb2 -Ilib lib/*.c ../macos-arm64_x86_64/libOrylioKerberos.a \
   -lresolv -framework Security -o "../../../$out/libsmb2.dylib"
)
ditto "$src/libsmb2/include/smb2" Vendor/MacSMBHeaders/smb2
mv "$out/libsmb2.dylib" Vendor/libsmb2.dylib
