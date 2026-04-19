#!/bin/sh
set -eu

swift build -c release

APP_DIR="dist/TinyMouseJiggler.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"

cp ".build/release/TinyMouseJiggler" "$MACOS_DIR/TinyMouseJiggler"
cp "Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
codesign --force --deep --sign - "$APP_DIR"

echo "Built $APP_DIR"
