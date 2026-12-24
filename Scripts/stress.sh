#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
cargo build --locked --release
sed 's/int m=0;m<3/int m=2;m<3/;s/int load=0;load<6/int load=1;load<2/' Tests/Bench.c > target/stress.c
clang -I. -ISources/CoreAudio -O3 target/stress.c target/release/libbridge_engine.a -framework Security -framework CoreFoundation -o target/stress
for ((j=0;j<10;j++));do target/stress;done
