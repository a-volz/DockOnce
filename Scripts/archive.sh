#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dest=${1:?Specify a fresh output directory under work}
[[ "$dest" == work/* && ! -e "$dest" ]] || exit 1
mkdir -p "$dest"
key='nyz8Hsy4LR8FFZNZcZc8il8pl9ImgAK0HEtBwFKZ+aE='
feed='https://github.com/a-volz/DockOnce/releases/latest/download/appcast.xml'
[[ "$(Vendor/bin/generate_keys --account com.andreasvolz.DockOnce -p)" == "$key" ]]
Scripts/build-smb.sh
xcodebuild -project DockOnce.xcodeproj -scheme DockOnce -configuration Release -destination 'generic/platform=macOS' -derivedDataPath "$PWD/work/Derived" -archivePath "$dest/DockOnce.xcarchive" -allowProvisioningUpdates UPDATE_FEED="$feed" UPDATE_KEY="$key" archive
xcodebuild -exportArchive -archivePath "$dest/DockOnce.xcarchive" -exportPath "$dest/export" -exportOptionsPlist Scripts/ExportOptions.plist -allowProvisioningUpdates
app="$dest/export/DockOnce.app"
codesign --verify --deep --strict "$app"
codesign -dv --verbose=4 "$app" 2>&1 | grep 'Authority=Developer ID Application:'
[[ "$(plutil -extract SUFeedURL raw "$app/Contents/Info.plist")" == "$feed" ]]
[[ "$(plutil -extract SUPublicEDKey raw "$app/Contents/Info.plist")" == "$key" ]]
for file in "$app/Contents/MacOS/DockOnce" "$app/Contents/Frameworks/Sparkle.framework/Sparkle" "$app/Contents/Frameworks/libsmb2.dylib"; do
    archs=" $(lipo -archs "$file") "
    [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]]
done
ditto -c -k --sequesterRsrc --keepParent "$app" "$dest/notary.zip"
