#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(/usr/bin/dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
BUILD_DIR="$ROOT_DIR/.build/package"
APP_PATH="$BUILD_DIR/Build/Products/Release/LMStudioStatus.app"
ZIP_PATH="$DIST_DIR/LMStudioStatus-macOS.zip"

cd "$ROOT_DIR"

/opt/homebrew/bin/xcodegen generate
/usr/bin/xcodebuild \
  -project LMStudioStatus.xcodeproj \
  -scheme LMStudioStatus \
  -configuration Release \
  -derivedDataPath "$BUILD_DIR" \
  build

/bin/rm -rf "$DIST_DIR"
/bin/mkdir -p "$DIST_DIR"
/usr/bin/ditto -c -k --keepParent "$APP_PATH" "$ZIP_PATH"

echo "Packaged $ZIP_PATH"