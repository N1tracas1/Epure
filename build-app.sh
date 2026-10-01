#!/bin/zsh
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJECT_ROOT/build"
APP_BUNDLE="$PROJECT_ROOT/outputs/Epure.app"
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"

mkdir -p "$APP_BUNDLE/Contents/MacOS" "$BUILD_DIR/ModuleCache"
swiftc -parse-as-library \
  -target arm64-apple-macosx14.0 \
  -sdk "$SDK_PATH" \
  -module-cache-path "$BUILD_DIR/ModuleCache" \
  -framework SwiftUI -framework AppKit \
  -o "$APP_BUNDLE/Contents/MacOS/Epure" \
  "$PROJECT_ROOT"/Sources/Epure/*.swift
cp "$PROJECT_ROOT/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
mkdir -p "$APP_BUNDLE/Contents/Resources"
cp "$PROJECT_ROOT/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
xattr -cr "$APP_BUNDLE"
codesign --force --deep --sign - "$APP_BUNDLE"
xattr -cr "$APP_BUNDLE"
printf 'Application compilée : %s\n' "$APP_BUNDLE"
