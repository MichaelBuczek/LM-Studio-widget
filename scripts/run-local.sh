#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(/usr/bin/dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/.build/local"
APP_PATH="$BUILD_DIR/Build/Products/Debug/LMStudioStatus.app"

cd "$ROOT_DIR"

if [[ -x /opt/homebrew/bin/xcodegen ]]; then
  /opt/homebrew/bin/xcodegen generate
else
  xcodegen generate
fi

/usr/bin/xcodebuild \
  -project LMStudioStatus.xcodeproj \
  -scheme LMStudioStatus \
  -configuration Debug \
  -derivedDataPath "$BUILD_DIR" \
  build

/usr/bin/pkill -x LMStudioStatus 2>/dev/null || true
/usr/bin/open "$APP_PATH"

echo "Launched $APP_PATH"