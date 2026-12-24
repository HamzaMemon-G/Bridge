#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
cargo build --locked --release
clang -I. -ISources/CoreAudio -O3 -c Sources/CoreAudio/units.c -o target/live-units.o
clang -I. -ISources/CoreAudio -O3 -fobjc-arc Tests/LiveLoad.m target/live-units.o -framework AudioToolbox target/release/libbridge_engine.a -framework CoreAudio -framework Foundation -framework Security -o target/live-load
clang -I. -ISources/CoreAudio -O3 Tests/LivePeer.c -o target/live-peer
if [[ "${1:-}" == "--build-only" ]]; then exit 0; fi
python3 Scripts/live_load.py "${1:-20}"
