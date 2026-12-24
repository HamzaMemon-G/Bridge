#!/bin/bash
# Assemble from the already built, verified app and driver package.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/root" "$tmp/packages" "$tmp/resources"
app=target/Bridge.app
codesign --verify --strict "$app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")
ditto --noextattr --norsrc "$app" "$tmp/root/Bridge.app"
pkgbuild --analyze --root "$tmp/root" "$tmp/components.plist"
python3 - "$tmp/components.plist" <<'PY'
import plistlib, sys
from pathlib import Path
p = Path(sys.argv[1])
items = plistlib.loads(p.read_bytes())
if len(items) != 1 or items[0]['RootRelativeBundlePath'] != 'Bridge.app':
    raise SystemExit('Unexpected app package contents')
items[0].update(BundleIsRelocatable=False, BundleHasStrictIdentifier=True,
                BundleIsVersionChecked=True, BundleOverwriteAction='upgrade')
p.write_bytes(plistlib.dumps(items))
PY
pkgbuild --root "$tmp/root" --component-plist "$tmp/components.plist" \
  --identifier local.audio.BridgeTwo.mixer --version "$version" --ownership recommended \
  --install-location /Applications "$tmp/packages/Mixer.pkg"
cp target/BridgeDevices.pkg "$tmp/packages/Devices.pkg"
cp Installer/Resources/*.html "$tmp/resources/"
cat NOTICE.md LICENSE > "$tmp/resources/License.txt"
productbuild --distribution Installer/Distribution.xml --resources "$tmp/resources" \
  --package-path "$tmp/packages" "$tmp/Bridge.pkg"
mv "$tmp/Bridge.pkg" target/Bridge.pkg
bash Installer/tools.sh
