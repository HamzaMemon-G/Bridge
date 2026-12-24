#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash Scripts/build.sh
bash Drivers/build.sh
bash Installer/package.sh
echo "Installer and uninstaller ready at target/Bridge-Setup.zip"
