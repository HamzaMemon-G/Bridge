#!/bin/bash
set -eu
cd "$(dirname "$0")"
bash ../Assets/icon.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for name in Main Aux Mix Voice Extra Stream; do
 d="$tmp/Bridge2$name.driver/Contents"
 mkdir -p "$d/MacOS" "$d/Resources"
 cp ../target/Bridge.icns "$d/Resources/"
 uuid=$(uuidgen)
 sed -e 's/${EXECUTABLE_NAME}/Bridge/g;s/${PRODUCT_NAME}/Bridge/g;s/$(MARKETING_VERSION)/1.1/g' -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/local.bridge2.$name/g;s/e395c745-4eea-4d94-bb92-46224221047c/$uuid/g" BlackHole.plist > "$d/Info.plist"
 clang -target arm64-apple-macosx14.0 -O -bundle -fblocks -DkDriver_Name="\"Bridge2$name\"" -DkDevice_Name="\"Bridge $name %ich\"" -DkPlugIn_BundleID="\"local.bridge2.$name\"" -DkSampleRates=44100,48000,96000 BlackHole.c -framework CoreAudio -framework CoreFoundation -framework Accelerate -o "$d/MacOS/Bridge"
 codesign -s - "$tmp/Bridge2$name.driver"
done
pkgbuild --root "$tmp" --ownership recommended --install-location /Library/Audio/Plug-Ins/HAL --identifier local.bridge2.devices --version 6 ../target/BridgeDevices.pkg
