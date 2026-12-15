#!/bin/bash
# Builds "OPTCGSim Updater.app" into ./build. Pass --install to copy it to /Applications and launch it.
set -euo pipefail
cd "$(dirname "$0")"
# Fall back to the Command Line Tools if the selected Xcode's compiler is broken.
if ! swiftc --version >/dev/null 2>&1 && [[ -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
APP="build/OPTCGSim Updater.app"
./test.sh
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
  -o "$APP/Contents/MacOS/OPTCGSimUpdater" Sources/*.swift
cp Info.plist "$APP/Contents/Info.plist"
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
echo "Built $APP"
if [[ "${1:-}" == "--install" ]]; then
  pkill -x OPTCGSimUpdater || true
  rm -rf "/Applications/OPTCGSim Updater.app"
  cp -R "$APP" /Applications/
  open "/Applications/OPTCGSim Updater.app" --args --show
  echo "Installed to /Applications and launched"
fi
