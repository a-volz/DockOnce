#!/bin/bash
set -euo pipefail
out=work/icon-agent
mkdir -p "$out/icons"
xcrun actool Resources/AppIcon.icon --platform macosx --minimum-deployment-target 15.0 --app-icon AppIcon --output-partial-info-plist "$out/icons/Info.plist" --compile "$out/icons" > "$out/actool.log" 2>&1 || { tail -30 "$out/actool.log"; exit 1; }
iconutil -c iconset "$out/icons/AppIcon.icns" -o "$out/check.iconset"
