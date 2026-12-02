#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd -P)"
APP_NAME="VideoFrameSampler"
APP_DIR="$ROOT/${APP_NAME}.app"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/VideoFrameSampler-build.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT
STAGED_APP="$BUILD_DIR/${APP_NAME}.app"

mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Helpers" "$STAGED_APP/Contents/Resources"

cp "$ROOT/Info.plist" "$STAGED_APP/Contents/Info.plist"

swiftc \
  -O \
  -parse-as-library \
  -target "$(uname -m)-apple-macosx14.0" \
  "$ROOT"/Sources/VideoFrameSampler/*.swift \
  -o "$STAGED_APP/Contents/MacOS/$APP_NAME" \
  -framework SwiftUI \
  -framework AVFoundation \
  -framework AVKit \
  -framework AppKit \
  -framework UniformTypeIdentifiers

swift build --package-path "$ROOT" -c release --force-resolved-versions --product video-frame-sampler-mcp
MCP_BIN_DIR="$(swift build --package-path "$ROOT" -c release --show-bin-path)"
MCP_HELPER="$STAGED_APP/Contents/Helpers/video-frame-sampler-mcp"
cp "$MCP_BIN_DIR/video-frame-sampler-mcp" "$MCP_HELPER"
codesign --force --sign - "$MCP_HELPER"

for dependency in swift-sdk swift-log swift-system eventsource; do
  notices="$STAGED_APP/Contents/Resources/ThirdPartyLicenses/$dependency"
  mkdir -p "$notices"
  for notice in "$ROOT/.build/checkouts/$dependency"/{LICENSE,NOTICE}*; do
    if [[ -f "$notice" ]]; then cp "$notice" "$notices/"; fi
  done
done

chmod +x "$STAGED_APP/Contents/MacOS/$APP_NAME"
codesign --force --sign - "$STAGED_APP"

# Keep the existing app intact until the new version has compiled and signed.
if [[ -e "$APP_DIR" ]]; then
  mv "$APP_DIR" "$BUILD_DIR/previous.app"
fi
if ! mv "$STAGED_APP" "$APP_DIR"; then
  if [[ -e "$BUILD_DIR/previous.app" ]]; then
    mv "$BUILD_DIR/previous.app" "$APP_DIR"
  fi
  exit 1
fi

echo "Built: $APP_DIR"
