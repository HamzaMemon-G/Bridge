#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
cargo test --locked --release
bash Scripts/build.sh
clang -I. -ISources/CoreAudio -O2 -fblocks Tests/DriverTest.c -framework CoreAudio -framework CoreFoundation -framework Accelerate -o target/driverTest
target/driverTest
clang -I. -ISources/CoreAudio -O3 Tests/UnitTest.c target/units.o -framework AudioToolbox -framework CoreFoundation -o target/unitTest
target/unitTest
bash Scripts/editor-tests.sh
clang -I. -ISources/CoreAudio -O3 Tests/PatchTest.c -framework CoreAudio -framework CoreFoundation -o target/patchtest
target/patchtest
clang -I. -ISources/CoreAudio -O3 Tests/CompositeTest.c target/release/libbridge_engine.a -framework Security -framework CoreFoundation -o target/compositeTest
target/compositeTest
clang -I. -ISources/CoreAudio -O3 Tests/NetworkTest.c target/release/libbridge_engine.a -framework Security -framework CoreFoundation -o target/networkTest
target/networkTest
clang -I. -ISources/CoreAudio -O3 Tests/Bench.c target/release/libbridge_engine.a -framework Security -framework CoreFoundation -o target/bench
target/bench
swiftc -j 4 -D SMOKE -parse-as-library -import-objc-header Sources/CoreAudio/mixer.h @Sources/App/SwiftSources.txt -framework CoreAudioKit target/units.o -framework AudioToolbox Tests/Test.swift target/hal.o target/release/libbridge_engine.a -framework CoreAudio -framework Security -o target/smoke
target/smoke
