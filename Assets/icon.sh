#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
python3 generate.py
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
icons="$tmp/Bridge.iconset"
mkdir "$icons"
sips -s format png ../target/branding/Bridge.svg --out "$tmp/full.png" >/dev/null
for n in 16 32 128 256 512; do
  sips -z "$n" "$n" "$tmp/full.png" --out "$icons/icon_${n}x${n}.png" >/dev/null
  sips -z "$((2*n))" "$((2*n))" "$tmp/full.png" --out "$icons/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o ../target/Bridge.icns
