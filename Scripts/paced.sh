#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
cargo build --locked --release
clang -I. -ISources/CoreAudio -O3 -fobjc-arc Tests/Paced.m target/release/libbridge_engine.a -framework Foundation -framework Security -o target/paced
target/paced "$@"
