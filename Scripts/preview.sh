#!/bin/bash
# Local only. Rebuild from the exact staged tree, even before the first commit.
set -euo pipefail
cd "$(dirname "$0")/.."
git diff --quiet || { echo "Review and stage remaining tracked edits first." >&2; exit 1; }
tree=$(git write-tree)
mkdir -p target
tmp=$(mktemp -d "$PWD/target/preview.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
out="$tmp/files"
mkdir "$out"
git archive --format=zip --prefix=Bridge/ "$tree" > "$out/Bridge-Source.zip"
unzip -q "$out/Bridge-Source.zip" -d "$tmp"
cd "$tmp/Bridge"
python3 Installer/audit.py
cargo fmt --check
bash Scripts/verify.sh
cp target/Bridge-Setup.zip PREVIEW.md RELEASE_NOTES.md "$out/"
mkdir -p "$tmp/mixer/Drivers"
cp Drivers/UPSTREAM-LICENSE "$tmp/mixer/Drivers/"
ditto target/Bridge.app "$tmp/mixer/Bridge.app"
cp LICENSE NOTICE.md SECURITY.md PREVIEW.md RELEASE_NOTES.md "$tmp/mixer/"
ditto --noextattr --norsrc -c -k "$tmp/mixer" "$out/Bridge-Mac.zip"
cd "$out"
for archive in Bridge-*.zip; do unzip -tq "$archive"; done
ditto -x -k Bridge-Mac.zip "$tmp/portable"
codesign --verify --strict "$tmp/portable/Bridge.app"
for file in Drivers/UPSTREAM-LICENSE LICENSE NOTICE.md SECURITY.md PREVIEW.md RELEASE_NOTES.md; do
  cmp "$tmp/Bridge/$file" "$tmp/portable/$file"
done
printf 'Bridge source tree %s\n' "$tree" > Bridge-Build.txt
shasum -a 256 Bridge-Mac.zip Bridge-Setup.zip > SHA256.txt
shasum -a 256 -c SHA256.txt
destination="$(dirname "$tmp")/preview-$tree"
if [[ -e "$destination" ]]; then
  destination="$destination-${tmp##*.}"
fi
mv "$out" "$destination"
echo "Local preview ready in $destination"
