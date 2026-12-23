#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift test
CONFIGURATION=Debug Scripts/build.sh
app=work/Derived/Build/Products/Debug/DockOnce.app
codesign --verify --deep --strict "$app"
for language in de en; do
  "$app/Contents/MacOS/DockOnce" --self-check -AppleLanguages "($language)"
done
xcrun clang -fobjc-arc -framework Foundation -IVendor/MacSMBHeaders -LVendor -lsmb2 \
  -Wl,-rpath,"$PWD/Vendor" Scripts/test-smb.m -o work/test-smb
work/test-smb
