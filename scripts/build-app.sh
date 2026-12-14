#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product GHubLite
BIN="$(find .build -type f -name GHubLite -path '*elease/GHubLite' -perm +111 | head -1)"
APP="GHub Lite.app"
rm -rf GHub.app GHubLite.app "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/GHubLite"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
echo "built $(pwd)/$APP"
