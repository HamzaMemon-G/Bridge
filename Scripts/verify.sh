#!/bin/bash
# Build and check local distribution files. Never install or start a device.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -B Tools/test_reporting.py
bash Scripts/test.sh
bash Scripts/live_load.sh --build-only
bash Drivers/build.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app=target/Bridge.app
codesign --verify --strict "$app"
resources="$app/Contents/Resources"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$app/Contents/Info.plist")" = Bridge
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$app/Contents/Info.plist")" = Bridge.icns
for size in 20 40 64; do
  img="$resources/Splice$size.png"
  sips -g pixelWidth -g pixelHeight -g hasAlpha "$img" > "$tmp/size"
  grep -q "pixelWidth: $size$" "$tmp/size"
  grep -q "pixelHeight: $size$" "$tmp/size"
  grep -q 'hasAlpha: yes' "$tmp/size"
done
iconutil -c iconset "$resources/Bridge.icns" -o "$tmp/Bridge.iconset"
for size in 16 32 128 256 512; do
  for suffix in '' '@2x'; do
    test -s "$tmp/Bridge.iconset/icon_${size}x${size}${suffix}.png"
  done
done
pkgutil --expand-full target/BridgeDevices.pkg "$tmp/pkg"
for name in Main Aux Mix Voice Extra Stream; do
  driver="$tmp/pkg/Payload/Bridge2$name.driver"
  codesign --verify --strict "$driver"
  cmp "$resources/Bridge.icns" "$driver/Contents/Resources/Bridge.icns"
done
echo 'PASS • app, template masks, icon sizes and six signed driver bundles'
bash Installer/package.sh
python3 Installer/check.py
swiftc -D TEST_REMOVAL Installer/Uninstall.swift -o "$tmp/removal-test"
ditto -x -k target/Bridge-Setup.zip "$tmp/setup"
kit="$tmp/setup/Bridge Setup"
cmp target/Bridge.pkg "$kit/Bridge.pkg"
pkgutil --expand-full "$kit/Bridge.pkg" "$tmp/removal-payload"
swift Installer/DestinationTest.swift "$tmp/removal-payload/Distribution"
"$tmp/removal-test" "$tmp/removal-payload"
codesign --verify --strict "$kit/Uninstall Bridge.app"
cmp Drivers/UPSTREAM-LICENSE "$kit/Drivers/UPSTREAM-LICENSE"
for file in LICENSE NOTICE.md SECURITY.md PREVIEW.md RELEASE_NOTES.md; do
  cmp "$file" "$kit/$file"
done
python3 - "$kit/Uninstall Bridge.app/Contents/MacOS/Uninstall" <<'PY'
from pathlib import Path
import sys
if b'/Users/' in Path(sys.argv[1]).read_bytes():
    raise SystemExit("Local path in uninstaller")
PY
