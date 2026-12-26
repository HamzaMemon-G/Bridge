#!/bin/bash
# Local, opt-in probe. An optional exact headset name enables hardware IO.
set -euo pipefail
cd "$(dirname "$0")/.."
reuse=false
if [[ ${1:-} == --reuse ]]; then reuse=true; shift; fi
if [[ $# -gt 1 ]]; then echo 'Usage: bash Scripts/live_routing.sh [--reuse] [headset-name]' >&2; exit 2; fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [[ $reuse == false ]]; then
  bash Scripts/build.sh
  p=target/BridgeProbe.app/Contents
  mkdir -p "$p/MacOS"
  sed 's/local.audio.BridgeTwo/local.audio.BridgeRoutingTest/g;s/>Bridge</>BridgeProbe</g' Sources/App/Info.plist > "$p/Info.plist"
  swiftc -j 4 -D SMOKE -parse-as-library -import-objc-header Sources/CoreAudio/mixer.h @Sources/App/SwiftSources.txt -framework CoreAudioKit target/units.o -framework AudioToolbox Tests/LiveRouting.swift target/hal.o target/release/libbridge_engine.a -framework CoreAudio -framework Security -o "$p/MacOS/BridgeProbe"
  codesign --force -s - target/BridgeProbe.app
  for role in tone other; do
    ditto target/BridgeProbe.app "target/$role-source.app"
    plutil -replace CFBundleIdentifier -string "local.audio.BridgeRoutingTest.$role" "target/$role-source.app/Contents/Info.plist"
    codesign --force -s - "target/$role-source.app"
  done
fi
for role in tone other; do
  open -n -g "target/$role-source.app"
done
sleep 2
open -W -n -g --stdout "$tmp/probe.log" --stderr "$tmp/probe.err" target/BridgeProbe.app --args "$@"
cp "$tmp/probe.log" target/live-routing.log
cat "$tmp/probe.log"
if ! grep -q '^PASS ' "$tmp/probe.log"; then
  cat "$tmp/probe.err" >&2
  exit 1
fi
