#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIGURATION=Release Scripts/build.sh "$@"
src=work/Derived/Build/Products/Release/DockOnce.app
codesign --verify --strict --deep "$src"
for f in "$src/Contents/MacOS/DockOnce" "$src/Contents/Frameworks/Sparkle.framework/Sparkle" "$src/Contents/Frameworks/libsmb2.dylib"; do
  archs=" $(lipo -archs "$f") "
  [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]] || exit 1
done
mkdir -p Build
if [[ -d Build/DockOnce.app ]]; then
  mv Build/DockOnce.app "work/DockOnce-$(date +%Y%m%d-%H%M%S).app"
fi
ditto "$src" Build/DockOnce.app
codesign --verify --deep --strict Build/DockOnce.app
