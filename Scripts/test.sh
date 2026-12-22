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
