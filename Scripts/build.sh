#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
cargo build --locked --release
d=target/Bridge.app/Contents
bash Assets/icon.sh
mkdir -p "$d/MacOS" "$d/Resources"
cp target/Bridge.icns "$d/Resources/"
for size in 20 40 64; do
  sips -s format png -Z "$size" target/branding/Carbon.svg --out "$d/Resources/Splice$size.png" >/dev/null
done
cp Sources/App/Info.plist "$d/"
clang -I. -ISources/CoreAudio -O3 -c Sources/CoreAudio/hal.c -o target/hal.o
clang -I. -ISources/CoreAudio -O3 -c Sources/CoreAudio/units.c -o target/units.o
swiftc -target arm64-apple-macosx14.0 -O -parse-as-library -import-objc-header Sources/CoreAudio/mixer.h @Sources/App/SwiftSources.txt -framework CoreAudioKit target/units.o -framework AudioToolbox target/hal.o target/release/libbridge_engine.a -framework CoreAudio -framework Security -o "$d/MacOS/Bridge"
# Remove linker debug records containing absolute build paths.
strip -S -x "$d/MacOS/Bridge"
codesign --force -s - target/Bridge.app
codesign --verify --strict target/Bridge.app
