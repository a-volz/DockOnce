#!/bin/bash
set -euo pipefail
tool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
for n in 1024 256 32; do
  "$tool" Resources/AppIcon.icon --export-image --output-file "Docs/AppIcon-$n.png" --platform macOS --rendition Default --width "$n" --height "$n" --scale 1
done
"$tool" Resources/AppIcon.icon --export-image --output-file "Docs/AppIcon-Dark.png" --platform macOS --rendition Dark --width 1024 --height 1024 --scale 1
