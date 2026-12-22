#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dest=${1:?Supply the output directory from Scripts/archive.sh}
app="$dest/export/DockOnce.app"
ver=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
[[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ -f "Releases/$ver.md" ]]
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=4 "$app"
codesign --verify --deep --strict "$app"
out="$dest/assets"
mkdir "$out"
zip="$out/DockOnce-$ver.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
cp "Releases/$ver.md" "$out/DockOnce-$ver.md"
account=com.andreasvolz.DockOnce
prefix="https://github.com/a-volz/DockOnce/releases/download/v$ver/"
Vendor/bin/generate_appcast --account "$account" --maximum-deltas 0 --embed-release-notes --download-url-prefix "$prefix" "$out"
sig=$(python3 - "$out/appcast.xml" "$zip" "$prefix" "$app/Contents/Info.plist" <<'PY'
import os,sys,plistlib,xml.etree.ElementTree as ET
feed,archive,prefix,plist=sys.argv[1:]
with open(plist,'rb') as f: info=plistlib.load(f)
item=ET.parse(feed).find('channel/item')
ns='{http://www.andymatuschak.org/xml-namespaces/sparkle}'
assert item.findtext(ns+'version')==info['CFBundleVersion']
assert item.findtext(ns+'shortVersionString')==info['CFBundleShortVersionString']
enc=item.find('enclosure')
assert enc.get('url')==prefix+os.path.basename(archive)
assert int(enc.get('length'))==os.path.getsize(archive)
print(enc.attrib[ns+'edSignature'])
PY
)
Vendor/bin/sign_update --account "$account" --verify "$zip" "$sig"
Vendor/bin/sign_update --account "$account" --verify "$out/appcast.xml"
sourceArchive="DockOnce-SMB-$ver.tar.gz"
(cd Vendor/MacSMB && shasum -a 256 -c ../../Scripts/MacSMB.sha256 > /dev/null)
cut -c 67- Scripts/MacSMB.sha256 > "$dest/smb-files"
COPYFILE_DISABLE=1 tar -czf "$out/$sourceArchive" --no-mac-metadata --uid 0 --gid 0 --uname root --gname wheel -C Vendor/MacSMB -T "$PWD/$dest/smb-files"
(cd "$out" && shasum -a 256 "DockOnce-$ver.zip" "$sourceArchive" > SHA256SUMS)
