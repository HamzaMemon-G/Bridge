#!/bin/bash
# Package the standalone remover alongside the installer, outside the mixer.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
folder="$tmp/Bridge Setup"
app="$folder/Uninstall Bridge.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp target/Bridge.icns "$app/Contents/Resources/"
python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib, sys
with open("Sources/App/Info.plist", "rb") as source:
    info = plistlib.load(source)
info = {k: v for k, v in info.items() if k.startswith("CFBundle") or k == "LSMinimumSystemVersion"}
info.update(CFBundleIdentifier="local.audio.BridgeTwo.Uninstall",
            CFBundleName="Uninstall Bridge", CFBundleDisplayName="Uninstall Bridge",
            CFBundleExecutable="Uninstall")
with open(sys.argv[1], "wb") as output:
    plistlib.dump(info, output)
PY
swiftc -target arm64-apple-macosx14.0 -Osize -whole-module-optimization \
    Installer/Uninstall.swift -o "$app/Contents/MacOS/Uninstall"
strip -x "$app/Contents/MacOS/Uninstall"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
mkdir -p "$folder/Drivers"
cp Drivers/UPSTREAM-LICENSE "$folder/Drivers/"
cp target/Bridge.pkg LICENSE NOTICE.md SECURITY.md PREVIEW.md RELEASE_NOTES.md "$folder/"
ditto --noextattr --norsrc -c -k --keepParent "$folder" "$tmp/Bridge-Setup.zip"
unzip -tq "$tmp/Bridge-Setup.zip"
mv "$tmp/Bridge-Setup.zip" target/
