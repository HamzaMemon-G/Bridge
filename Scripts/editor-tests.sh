#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
for fixture in EditorTest ExtensionTest; do
 swiftc -parse-as-library -import-objc-header Sources/CoreAudio/mixer.h "Tests/$fixture.swift" target/units.o -framework AudioToolbox -framework CoreAudioKit -o "target/$fixture"
 "target/$fixture"
done
