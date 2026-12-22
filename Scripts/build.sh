#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -d Vendor/Sparkle.xcframework ]]; then
  mkdir -p work Vendor
  curl -fsSL https://github.com/sparkle-project/Sparkle/releases/download/2.10.0/Sparkle-for-Swift-Package-Manager.zip -o work/Sparkle.zip
  echo '17e28312b8e18ab7cdbbe09a6fb28cc55a5479ec6c371dbc07cdecd2a14fd959  work/Sparkle.zip' | shasum -c -
  unzip -qo work/Sparkle.zip -d Vendor
fi
Scripts/build-smb.sh
xcodebuild -project DockOnce.xcodeproj -scheme DockOnce -configuration "${CONFIGURATION:-Debug}" -derivedDataPath "$PWD/work/Derived" -destination 'generic/platform=macOS' "$@" build
