#!/bin/bash
# Local macOS 14.2+ check. Only taps the two silent fixture processes.
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=target/HelperFixture.app
mkdir -p "$fixture/Contents/MacOS"
cat >"$fixture/Contents/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.bridge.fixture.helper</string>
<key>CFBundleExecutable</key><string>HelperFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
swiftc -parse-as-library Sources/App/AppCapture.swift Tests/HelperChanges.swift -o target/helper-changes
cp target/helper-changes "$fixture/Contents/MacOS/HelperFixture"
codesign -s - --force "$fixture"
target/helper-changes
