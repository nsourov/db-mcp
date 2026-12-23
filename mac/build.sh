#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/DB MCP.app"

export MACOSX_DEPLOYMENT_TARGET=26.0
export CARGO_TARGET_DIR="$ROOT/core/target"
[[ -f "$HOME/.cargo/env" ]] && source "$HOME/.cargo/env"

echo "Building Rust core"
cargo build --release --manifest-path "$ROOT/core/Cargo.toml"

echo "Building Mac app"
cd "$ROOT/mac"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/DBMCP"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DB MCP"
cp "$ROOT/mac/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/mac/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/mac/Resources/tray.png" "$APP/Contents/Resources/tray.png"
cp -R "$ROOT/mac/Resources/logos" "$APP/Contents/Resources/logos"
SIGN="-"
security find-identity -p codesigning | grep -q "DB MCP Local Signing" && SIGN="DB MCP Local Signing"
codesign --force --sign "$SIGN" --identifier com.narahman.dbmcp "$APP"

echo "Done: $APP"
