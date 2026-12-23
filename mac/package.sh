#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/DB MCP.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$ROOT/mac/Resources/Info.plist")"
DMG="$ROOT/build/DB-MCP-$VERSION.dmg"
STAGE="$ROOT/build/dmg"

"$ROOT/mac/build.sh"

echo "Making installer"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/DB MCP.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "DB MCP" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

echo "Done: $DMG"
